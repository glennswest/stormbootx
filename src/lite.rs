//! `stormbootx-lite` (#272): StormCOS Lite's removable-media bootloader.
//!
//! Lite's image carries StormKernel, its initramfs and its command line on
//! the ESP (`litehandoff.rs` has the contract). This reads the four files
//! from the volume it was loaded from, checks them against
//! `\storm\handoff`, and starts StormKernel through the Linux EFI-stub ABI:
//!
//! - the kernel is loaded from the bytes it checked, under its own file path
//!   (`LoadImage` from a buffer; Secure Boot, when on, checks it there);
//! - the command line is the kernel image's `LoadOptions`, UCS-2, exactly as
//!   `\storm\cmdline` has it less its newline;
//! - the initramfs is served from the checked bytes by an
//!   `EFI_LOAD_FILE2_PROTOCOL` on a handle whose device path is the Linux
//!   initrd media path (`LINUX_EFI_INITRD_MEDIA_GUID`), which is how the EFI
//!   stub finds it on x86-64 and arm64 alike.
//!
//! There is no network, no claim and no attach here: Lite's image boots from
//! its own disk. stormbootx itself (stage one) never runs on a Lite image.
//! Anything that does not check out is said on the console and the image
//! returns `LOAD_ERROR` to the firmware after 10 s, so the next boot option
//! runs; nothing is started that was not pinned.

#![cfg_attr(not(test), no_main)]
#![cfg_attr(target_os = "uefi", no_std)]

extern crate alloc;

#[allow(dead_code)]
#[path = "litehandoff.rs"]
mod litehandoff;
#[path = "sha256.rs"]
mod sha256;

use alloc::boxed::Box;
use alloc::format;
use alloc::string::String;
use alloc::vec;
use alloc::vec::Vec;
use core::ffi::c_void;

use litehandoff as lh;
use uefi::boot::{self, LoadImageSource};
use uefi::prelude::*;
use uefi::proto::device_path::build::{self, DevicePathBuilder};
use uefi::proto::device_path::DevicePath;
use uefi::proto::loaded_image::LoadedImage;
use uefi::proto::media::file::{Directory, File, FileAttribute, FileMode, FileType};
use uefi::proto::media::fs::SimpleFileSystem;
use uefi::CStr16;
use uefi_raw::protocol::device_path::DevicePathProtocol;
use uefi_raw::protocol::media::LoadFile2Protocol;
use uefi_raw::Boolean;

#[cfg(target_arch = "aarch64")]
const MACHINE: u16 = lh::MACHINE_AARCH64;
#[cfg(not(target_arch = "aarch64"))]
const MACHINE: u16 = lh::MACHINE_X86_64;

const VERSION: &str = env!("CARGO_PKG_VERSION");

fn say(what: &str) {
    uefi::println!("lite        : {what}");
}

#[entry]
fn main() -> Status {
    if uefi::helpers::init().is_err() {
        return Status::LOAD_ERROR;
    }
    uefi::println!(
        "stormbootx-lite {VERSION} ({}) — StormKernel EFI-stub handoff",
        option_env!("STORMBOOTX_BUILD").unwrap_or("unstamped")
    );
    match handoff() {
        Ok(status) => status,
        Err(e) => {
            say(&e);
            say("nothing started; returning to the firmware in 10 s");
            boot::stall(core::time::Duration::from_secs(10));
            Status::LOAD_ERROR
        }
    }
}

/// `storm/x` as `\storm\x`.
fn efi_path(p: &str) -> String {
    format!("\\{}", p.replace('/', "\\"))
}

/// A file read whole, up to `limit` bytes; `None` when there is none.
fn read(root: &mut Directory, path: &str, limit: u64) -> Result<Option<Vec<u8>>, String> {
    let mut buf = [0u16; 64];
    let p16 = CStr16::from_str_with_buf(&efi_path(path), &mut buf).map_err(|_| format!("{path}: not a usable name"))?;
    let mut f = match root.open(p16, FileMode::Read, FileAttribute::empty()) {
        Ok(h) => match h.into_type() {
            Ok(FileType::Regular(f)) => f,
            Ok(FileType::Dir(_)) => return Err(format!("{} is a directory", efi_path(path))),
            Err(e) => return Err(format!("{}: {:?}", efi_path(path), e.status())),
        },
        Err(e) if e.status() == Status::NOT_FOUND => return Ok(None),
        Err(e) => return Err(format!("open {}: {:?}", efi_path(path), e.status())),
    };
    let mut out = Vec::new();
    let mut chunk = vec![0u8; 1 << 20];
    loop {
        let n = f.read(&mut chunk).map_err(|e| format!("read {}: {:?}", efi_path(path), e.status()))?;
        if n == 0 {
            break;
        }
        if (out.len() + n) as u64 > limit {
            return Err(format!("{} is over {limit} bytes", efi_path(path)));
        }
        out.extend_from_slice(&chunk[..n]);
    }
    Ok(Some(out))
}

/// Read a pinned file and check it against its pin.
fn pinned(root: &mut Directory, path: &'static str, pin: &lh::Pin) -> Result<Vec<u8>, String> {
    // One byte over the pin, so a longer file is a size mismatch, not a cut.
    let b = read(root, path, pin.bytes + 1)?.ok_or_else(|| format!("{} is not there", efi_path(path)))?;
    let d = *sha256::digest(&b).as_bytes();
    lh::check(pin, path, b.len(), &d).map_err(|r| format!("{r}"))?;
    let mut hex = [0u8; 64];
    let n = lh::short_hex(&d, 8, &mut hex);
    say(&format!(
        "{:<17} {} bytes, sha256 {}… as pinned",
        lh::shown(path),
        b.len(),
        core::str::from_utf8(&hex[..n]).unwrap_or("?")
    ));
    Ok(b)
}

/// The initramfs as LoadFile2 serves it. `proto` first, so the protocol
/// pointer the stub passes back is this struct's.
#[repr(C)]
struct Initrd {
    // Read by the firmware and the EFI stub through the installed pointer,
    // never by name here.
    #[allow(dead_code)]
    proto: LoadFile2Protocol,
    data: *const u8,
    len: usize,
}

/// `EFI_LOAD_FILE2_PROTOCOL.LoadFile` for the initrd media path: the whole
/// initramfs, or its size when the buffer is absent or short.
extern "efiapi" fn initrd_load_file(
    this: *mut LoadFile2Protocol,
    _file_path: *const DevicePathProtocol,
    boot_policy: Boolean,
    buffer_size: *mut usize,
    buffer: *mut c_void,
) -> uefi_raw::Status {
    if this.is_null() || buffer_size.is_null() {
        return uefi_raw::Status::INVALID_PARAMETER;
    }
    // LoadFile2 never serves a boot policy request (UEFI 2.10 §13.2).
    if boot_policy.0 != 0 {
        return uefi_raw::Status::UNSUPPORTED;
    }
    // SAFETY: `this` is the `proto` field of a live `Initrd` (installed by
    // `serve_initrd` and uninstalled before it is freed); `buffer_size` and
    // `buffer` are the caller's, as the protocol defines them.
    unsafe {
        let me = &*(this as *const Initrd);
        if buffer.is_null() || *buffer_size < me.len {
            *buffer_size = me.len;
            return uefi_raw::Status::BUFFER_TOO_SMALL;
        }
        core::ptr::copy_nonoverlapping(me.data, buffer as *mut u8, me.len);
        *buffer_size = me.len;
    }
    uefi_raw::Status::SUCCESS
}

/// The handle the EFI stub finds the initramfs on, and what to take off it.
struct Served {
    handle: Handle,
    initrd: *mut Initrd,
}

/// Put the initramfs on a new handle: the Linux initrd media device path and
/// a LoadFile2 that serves `data`, which must outlive `withdraw`.
fn serve_initrd(data: &[u8]) -> Result<Served, String> {
    let initrd = Box::into_raw(Box::new(Initrd {
        proto: LoadFile2Protocol { load_file: initrd_load_file },
        data: data.as_ptr(),
        len: data.len(),
    }));
    let path = lh::INITRD_MEDIA_PATH.as_ptr() as *const c_void;
    // SAFETY: the device path is a static, whole path (vendor node and end);
    // `initrd` is leaked until `withdraw` takes it off and frees it.
    let handle = unsafe { boot::install_protocol_interface(None, &DevicePathProtocol::GUID, path) }
        .map_err(|e| format!("installing the initrd device path: {:?}", e.status()))?;
    if let Err(e) =
        unsafe { boot::install_protocol_interface(Some(handle), &LoadFile2Protocol::GUID, initrd as *const c_void) }
    {
        let _ = unsafe { boot::uninstall_protocol_interface(handle, &DevicePathProtocol::GUID, path) };
        drop(unsafe { Box::from_raw(initrd) });
        return Err(format!("installing the initrd LoadFile2: {:?}", e.status()));
    }
    Ok(Served { handle, initrd })
}

/// Take the initramfs back off (a kernel that returned).
fn withdraw(s: Served) {
    let path = lh::INITRD_MEDIA_PATH.as_ptr() as *const c_void;
    // SAFETY: both interfaces were installed by `serve_initrd` on this handle.
    unsafe {
        let a = boot::uninstall_protocol_interface(s.handle, &LoadFile2Protocol::GUID, s.initrd as *const c_void);
        let _ = boot::uninstall_protocol_interface(s.handle, &DevicePathProtocol::GUID, path);
        if a.is_ok() {
            drop(Box::from_raw(s.initrd));
        }
    }
}

fn handoff() -> Result<Status, String> {
    let volume = {
        let li = boot::open_protocol_exclusive::<LoadedImage>(boot::image_handle())
            .map_err(|e| format!("LoadedImage: {:?}", e.status()))?;
        li.device().ok_or("LoadedImage names no volume")?
    };
    let (image, initramfs, cmd) = {
        let mut fs = boot::open_protocol_exclusive::<SimpleFileSystem>(volume)
            .map_err(|e| format!("the boot volume has no file system ({:?})", e.status()))?;
        let mut root = fs.open_volume().map_err(|e| format!("open_volume: {:?}", e.status()))?;

        let manifest = read(&mut root, lh::HANDOFF, lh::MAX_HANDOFF as u64)?
            .ok_or("no \\storm\\handoff on this volume: nothing is pinned, so nothing starts")?;
        let m = lh::parse(&manifest).map_err(|r| format!("{r}"))?;
        let kernel = pinned(&mut root, lh::KERNEL, &m.kernel)?;
        let initramfs = pinned(&mut root, lh::INITRAMFS, &m.initramfs)?;
        let cmdfile = pinned(&mut root, lh::CMDLINE, &m.cmdline)?;
        lh::check_kernel(&kernel, MACHINE).map_err(|r| format!("{r}"))?;
        lh::check_initramfs(&initramfs).map_err(|r| format!("{r}"))?;
        let cmd = String::from(lh::cmdline(&cmdfile).map_err(|r| format!("{r}"))?);

        let vol_dp = boot::open_protocol_exclusive::<DevicePath>(volume)
            .map_err(|e| format!("the boot volume has no device path ({:?})", e.status()))?;
        let mut nbuf = [0u16; 64];
        let name = CStr16::from_str_with_buf(&efi_path(lh::KERNEL), &mut nbuf).map_err(|_| "path too long")?;
        let mut buf = Vec::new();
        let mut builder = DevicePathBuilder::with_vec(&mut buf);
        for node in vol_dp.node_iter() {
            builder = builder.push(&node).map_err(|e| format!("device path: {e:?}"))?;
        }
        let full = builder
            .push(&build::media::FilePath { path_name: name })
            .and_then(|b| b.finalize())
            .map_err(|e| format!("device path: {e:?}"))?;
        say(&format!("cmdline           {cmd}"));
        // Loaded from the bytes checked above, under its own file path.
        let image = boot::load_image(
            boot::image_handle(),
            LoadImageSource::FromBuffer { buffer: &kernel, file_path: Some(full) },
        )
        .map_err(|e| format!("\\storm\\kernel: LoadImage {:?}", e.status()))?;
        (image, initramfs, cmd)
        // The file system and the volume's device path close here, before
        // the kernel opens them for itself.
    };

    // LoadOptions: the command line, UCS-2 with its NUL, kept until the
    // kernel returns (it never does once it has exited boot services).
    let mut options = vec![0u16; cmd.len() + 1];
    let units = lh::load_options(&cmd, &mut options).ok_or("the command line is not ASCII")?;
    {
        let mut li = boot::open_protocol_exclusive::<LoadedImage>(image)
            .map_err(|e| format!("the kernel's LoadedImage: {:?}", e.status()))?;
        // SAFETY: `options` lives until after StartImage returns.
        unsafe { li.set_load_options(options.as_ptr() as *const u8, (units * 2) as u32) };
    }

    let served = serve_initrd(&initramfs)?;
    say(&format!(
        "starting \\storm\\kernel: initramfs {} bytes on the Linux initrd media path (LoadFile2)",
        initramfs.len()
    ));
    let r = boot::start_image(image);
    withdraw(served);
    let status = match r {
        Ok(()) => Status::SUCCESS,
        Err(e) => e.status(),
    };
    say(&format!("\\storm\\kernel returned {status:?}"));
    drop(options);
    Err(format!("the kernel returned ({status:?}) instead of taking the machine"))
}
