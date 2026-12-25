//! The boot medium updates itself from the current release (#83).
//!
//! A stick written once must not stay on that version forever (the X9 blades
//! boot from USB sticks because BMC virtual media is unreliable). So on every
//! boot, once the network is up and before the claim, stormbootx asks
//! stormcentral for the current release of its golden (`update =` in
//! `stormboot.conf`) and, if it is newer, rewrites its own medium. The design
//! is the owner's (2026-10-02, on #83); stormcentral's half is #279.
//!
//! - **Authentic.** The manifest (`manifest.rs`) is signed with Ed25519 by
//!   stormcentral when it promotes a golden, with a key that never leaves the
//!   stormcentral VM. The signature is checked against the public keys
//!   compiled in here **before anything in the manifest is read**, then every
//!   file's size and SHA-256 against the manifest before it is written. Plain
//!   HTTP is fine for that: whoever answers can only serve what was signed.
//!   Verify-only Ed25519 is `ed25519-compact`, not crypto written here.
//! - **Never backwards.** A manifest's `serial` must be above every serial
//!   this medium has carried, at or above the highest one this machine has
//!   passed a trial on (`StormBootMinSerial`, the one non-volatile variable
//!   stormbootx writes), and above any that failed its trial here. A deliberate
//!   rollback is a new serial.
//! - **Good, or put back.** New files are written as `*.new`, then each
//!   current file becomes `*.prev` and the new one takes its name, the
//!   bootloader last; a driver the release no longer carries becomes `*.prev`
//!   too. `\stormboot\state` records the trial, and the machine restarts into
//!   the new set. The new binary counts its starts. It passes its trial once
//!   it has attached an image (or the engine said `local`). A set that has
//!   started twice without that is put back: the `*.prev` files return, the
//!   serial is marked failed on this medium, and the previous binary is
//!   chain-loaded.
//! - **Told.** Linux gets `StormBootUpdate` (`handoff.rs`): `serial:<n>`,
//!   `trial:<n>:<start>`, `good:<n>`, or `failed:<n>`.
//! - **The sticks, when the medium cannot be written (#289).** Started from
//!   an ISO (a BMC's virtual CD) or a RAM disk, the same signed release goes to every
//!   other stormbootx stick in the machine that is older: the same checks,
//!   canaries, trial and rollback, on that stick's own state. It is how a
//!   stick with no NIC driver, or one too old to update itself, is brought up to
//!   date with nobody at the machine. This boot then goes on; the stick's
//!   trial starts when the machine boots from it.
//! - **Only where it can.** With no such stick, a read-only medium is
//!   skipped with one line, `update = off` pins a medium, and no `update =`
//!   at all (media built by hand) checks nothing. A failure anywhere before
//!   the swap leaves the medium as it was; nothing here stops a boot.
//!
//! `local.conf` is the medium's own: an update never writes it, and carries a
//! `name =`/`tag =` there when the release's `stormboot.conf` would drop it.

use alloc::format;
use alloc::string::{String, ToString};
use alloc::vec;
use alloc::vec::Vec;
use core::sync::atomic::{AtomicU64, Ordering};

use uefi::boot::{self, LoadImageSource, ScopedProtocol, SearchType};
use uefi::proto::device_path::build::{self, DevicePathBuilder};
use uefi::proto::device_path::{DeviceSubType, DeviceType};
use uefi::proto::loaded_image::LoadedImage;
use uefi::proto::media::file::{
    Directory, File, FileAttribute, FileInfo, FileMode, FileSystemInfo, FileType, RegularFile,
};
use uefi::proto::media::block::BlockIO;
use uefi::proto::media::fs::SimpleFileSystem;
use uefi::proto::BootPolicy;
use uefi::runtime::VariableAttributes;
use uefi::{cstr16, CStr16, Handle, Identify, Status};

use crate::manifest::{self, Entry, Manifest, Setting, Start, State, Verdict};
use crate::{bootrec, clock, config, handoff, net, sha256};

/// The medium's update state.
pub const STATE_PATH: &str = r"\stormboot\state";

/// The bootloader, which is this binary (`BOOTAA64.EFI` on arm64, #84).
const BOOT_PATH: &str = crate::espboot::BOOTLOADER;

/// The serial on trial in this boot, 0 for none.
static TRIAL: AtomicU64 = AtomicU64::new(0);

/// The serial of the files on the medium, as `at_start` read it; 0 for a
/// medium no update has written (or no state at all).
static SERIAL: AtomicU64 = AtomicU64::new(0);

/// The medium's update serial, for the claim (#90). 0: none.
pub fn medium_serial() -> u64 {
    SERIAL.load(Ordering::Relaxed)
}

/// A key the OVMF test signs with (`tests/update-ovmf.sh`), compiled in only
/// when the build sets `STORMBOOTX_UPDATE_TEST_KEY`. No golden build does.
fn test_key() -> Option<[u8; 32]> {
    option_env!("STORMBOOTX_UPDATE_TEST_KEY").and_then(manifest::hex32)
}

fn keys() -> Vec<[u8; 32]> {
    let mut k = manifest::RELEASE_KEYS.to_vec();
    k.extend(test_key());
    k
}

/// A manifest path as an EFI path: `\EFI\BOOT\BOOTX64.EFI`.
fn efi_path(p: &str) -> String {
    format!("\\{}", p.replace('/', "\\"))
}

fn kb(n: u64) -> u64 {
    n.div_ceil(1024)
}

fn digest(b: &[u8]) -> [u8; 32] {
    *sha256::digest(b).as_bytes()
}

/// The most a payload may be (the manifest's own limit for a file).
const MAX_PAYLOAD: usize = manifest::MAX_FILE as usize;

/// The file this stormbootx was loaded from, as a medium path
/// (`stormboot/payload/9.efi`; `EFI/BOOT/BOOTX64.EFI` on a medium with no
/// launcher): `LoadedImage`'s file path (#229). `None` when it names none.
fn running_path() -> Option<String> {
    let li = boot::open_protocol_exclusive::<LoadedImage>(boot::image_handle()).ok()?;
    let mut p = String::new();
    for n in li.file_path()?.node_iter() {
        if n.device_type() != DeviceType::MEDIA || n.sub_type() != DeviceSubType::MEDIA_FILE_PATH {
            continue;
        }
        let mut part = String::new();
        for c in n.data().chunks_exact(2).map(|c| u16::from_le_bytes([c[0], c[1]])).take_while(|&c| c != 0) {
            part.push(char::from_u32(u32::from(c))?);
        }
        if !p.is_empty() && !p.ends_with('\\') && !part.starts_with('\\') {
            p.push('\\');
        }
        p.push_str(&part);
    }
    let m = p.trim_start_matches('\\').replace('\\', "/");
    (!m.is_empty()).then_some(m)
}

/// Whether this stormbootx was started by the launcher: loaded from a
/// payload file, not from the removable-media path itself.
fn launched(running: &str) -> bool {
    !running.eq_ignore_ascii_case(manifest::BOOTLOADER)
}

/// Name `path` (a payload on the medium) in the boot record (#229): the
/// slot that does not name what boots now, with the next `seq`. The step
/// that changes what the launcher starts, and the only one.
fn activate(vol: &mut Vol, path: &str) -> Result<(), String> {
    let bytes = vol
        .read(&efi_path(path), MAX_PAYLOAD + 1)?
        .ok_or_else(|| format!("{} is not there to name in the boot record", efi_path(path)))?;
    let raw = raw_slots(vol);
    let slots = [
        raw[0].as_deref().and_then(|b| bootrec::parse(b, digest)),
        raw[1].as_deref().and_then(|b| bootrec::parse(b, digest)),
    ];
    let (slot, seq) = bootrec::next_slot(&slots);
    let rec = bootrec::Record { seq, payload: path, sha256: digest(&bytes) };
    let mut buf = [0u8; bootrec::MAX_RECORD];
    let n = bootrec::render(&rec, digest, &mut buf).ok_or_else(|| format!("{path}: not a name a record may carry"))?;
    let file = efi_path(bootrec::SLOTS[slot]);
    vol.write(&file, &buf[..n])?;
    // Read back: the record the launcher will read, whole.
    let back = vol.read(&file, bootrec::MAX_RECORD + 1)?.unwrap_or_default();
    match bootrec::parse(&back, digest) {
        Some(r) if r == rec => Ok(()),
        _ => Err(format!("{file} did not read back as written")),
    }
}

/// Both boot record slots as they are on the medium.
fn raw_slots(vol: &mut Vol) -> [Option<Vec<u8>>; 2] {
    let mut raw: [Option<Vec<u8>>; 2] = [None, None];
    for (slot, file) in raw.iter_mut().zip(bootrec::SLOTS) {
        *slot = vol.read(&efi_path(file), bootrec::MAX_RECORD + 1).ok().flatten();
    }
    raw
}

/// The file `vol` would start stormbootx from (#289), for a medium that is not the
/// one running: what the launcher picks (the newest record whose payload is
/// there and matches its hash, else the older, else `SHIPPED`), or the
/// bootloader itself on a medium with no launcher.
fn would_start(vol: &mut Vol) -> String {
    let raw = raw_slots(vol);
    let slots = [
        raw[0].as_deref().and_then(|b| bootrec::parse(b, digest)),
        raw[1].as_deref().and_then(|b| bootrec::parse(b, digest)),
    ];
    for (path, want) in bootrec::order(&slots).into_iter().flatten() {
        if let Ok(Some(b)) = vol.read(&efi_path(path), MAX_PAYLOAD + 1) {
            if want.map_or(true, |w| digest(&b) == w) {
                return path.to_string();
            }
        }
    }
    manifest::BOOTLOADER.to_string()
}

/// `stormboot/payload/*.efi` and `stormboot/stormbootx.efi` but `keep`: the
/// payloads an update prunes before it writes the next, so a medium holds
/// the one running (last known good) and the new one, never more.
fn stale_payloads(vol: &mut Vol, keep: &str) -> Vec<String> {
    let dir = efi_path(bootrec::PAYLOAD_DIR);
    let mut out: Vec<String> = vol
        .list(&dir)
        .into_iter()
        .map(|n| format!("{}/{n}", bootrec::PAYLOAD_DIR))
        .filter(|p| bootrec::payload_ok(p) && !p.eq_ignore_ascii_case(keep))
        .collect();
    if !keep.eq_ignore_ascii_case(bootrec::SHIPPED) && vol.exists(&efi_path(bootrec::SHIPPED)) {
        out.push(bootrec::SHIPPED.to_string());
    }
    out
}

// ------------------------------------------------------------------- start

/// The first thing a boot does: count a trial's start, or put a set that
/// failed its trial back and chain-load the binary it restored. `Some` is the
/// status to return with (the chain-loaded binary's).
pub fn at_start() -> Option<Status> {
    // Which file this is, when the launcher chose it (#229).
    let running = running_path();
    if let Some(p) = running.as_deref().filter(|p| launched(p)) {
        uefi::println!("payload     : {}, started by the launcher", efi_path(p));
    }
    let mut vol = Vol::mount().ok()?;
    let text = vol.read_text(STATE_PATH).ok()??;
    let state = State::parse(&text);
    SERIAL.store(state.serial, Ordering::Relaxed);
    match manifest::at_start(&state, running.as_deref()) {
        Start::Normal => {
            if state.serial > 0 {
                handoff::set_update(&format!("serial:{}", state.serial), true);
            }
            None
        }
        Start::Trial { serial, start } => {
            let next = State { trial: Some((serial, start)), ..state };
            match vol.write_state(&next) {
                Ok(()) => uefi::println!(
                    "update      : serial {serial} on trial, start {start} of {}; it must reach an attach",
                    manifest::TRIAL_STARTS
                ),
                Err(e) => uefi::println!("update      : serial {serial} on trial, and this start was not recorded ({e})"),
            }
            handoff::set_update(&format!("trial:{serial}:{start}"), false);
            TRIAL.store(serial, Ordering::Relaxed);
            None
        }
        Start::Revert { serial, back_to, resumed } => {
            let passed_over = !resumed
                && !state.payload.is_empty()
                && !running.as_deref().is_some_and(|r| r.eq_ignore_ascii_case(state.payload));
            if passed_over {
                uefi::println!(
                    "update      : serial {serial}'s payload {} did not start (this is {}); putting serial {back_to} back",
                    efi_path(state.payload),
                    running.as_deref().map_or_else(|| String::from("an unnamed file"), efi_path)
                );
            } else if resumed {
                uefi::println!(
                    "update      : putting serial {back_to} back in place of serial {serial} did not finish on an earlier start; finishing it"
                );
            } else {
                uefi::println!(
                    "update      : serial {serial} started {} times and never attached; putting serial {back_to} back",
                    manifest::TRIAL_STARTS
                );
            }
            let (done, failed) = revert(&mut vol, &state);
            for e in &failed {
                uefi::println!("              {e}");
            }
            // The journal of what changed is cleared only once every file of
            // it is back (#229). Until then it stays, the next start finishes
            // the rollback (`revert` is idempotent), and nothing half
            // restored is started: this start goes on as it is.
            let complete = failed.is_empty();
            let after = if complete { state.rolled_back() } else { state.rollback_unfinished() };
            let written = vol.write_state(&after);
            drop(vol);
            if let Err(e) = &written {
                uefi::println!("              state not written ({e})");
            }
            handoff::set_update(&format!("failed:{serial}"), false);
            // The failed trial's last start, for the restored binary's claim
            // (#213). A resumed rollback's previous start was the one that
            // could not finish it, and the trial's log is already kept.
            if !resumed {
                crate::lastlog::keep_trial(serial);
            }
            if !complete {
                uefi::println!(
                    "update      : {done} file(s) put back, {} not; the next start finishes it. Nothing is started from a set half put back: this start goes on",
                    failed.len()
                );
                crate::lastlog::save();
                return None;
            }
            uefi::println!("update      : {done} file(s) put back; starting the restored {BOOT_PATH}");
            crate::lastlog::save();
            Some(chain_load())
        }
    }
}

/// Put every file the last update changed back: drop its `.new`, and return
/// its `.prev`, or remove it when it was new. Returns how many were put back
/// and what went wrong. Idempotent (#229): a file already back has no `.prev`
/// and is left alone, so a rollback that stopped part way is finished by
/// running it again over the same journal.
fn revert(vol: &mut Vol, state: &State) -> (usize, Vec<String>) {
    let mut done = 0;
    let mut errors = Vec::new();
    // The trial's payload (#229): the boot record names the good one again,
    // and only then is the failed one deleted. Both are safe to repeat.
    if !state.payload.is_empty() {
        let r = activate(vol, state.good).and_then(|()| {
            if state.payload.eq_ignore_ascii_case(state.good) {
                Ok(())
            } else {
                vol.delete(&efi_path(state.payload))
            }
        });
        match r {
            Ok(()) => done += 1,
            Err(e) => errors.push(format!("{}: {e}", state.payload)),
        }
    }
    for (path, new) in state.changed() {
        let p = efi_path(path);
        let prev = format!("{p}.prev");
        let _ = vol.delete(&format!("{p}.new"));
        let r = match vol.exists(&prev) {
            true => vol.delete(&p).and_then(|()| vol.rename(&prev, base(&p))),
            false if new => vol.delete(&p),
            false => continue,
        };
        match r {
            Ok(()) => done += 1,
            Err(e) => errors.push(format!("{path}: {e}")),
        }
    }
    (done, errors)
}

fn base(p: &str) -> &str {
    p.rsplit('\\').next().unwrap_or(p)
}

/// Start `\EFI\BOOT\BOOTX64.EFI` from the boot volume. If it cannot even be
/// loaded, restart, so the firmware boots whatever is there.
fn chain_load() -> Status {
    let loaded = config::boot_volume()
        .and_then(|h| crate::blockio::device_path_of(h.as_ptr()))
        .ok_or_else(|| "the boot volume has no device path".to_string())
        .and_then(|v| load_image(v, BOOT_PATH));
    match loaded {
        Ok(image) => match boot::start_image(image) {
            Ok(()) => Status::SUCCESS,
            Err(e) => e.status(),
        },
        Err(e) => {
            uefi::println!("update      : could not load it ({e}); restarting");
            restart()
        }
    }
}

fn load_image(volume: &uefi::proto::device_path::DevicePath, path: &str) -> Result<Handle, String> {
    let mut buf = [0u16; 256];
    let path16 = CStr16::from_str_with_buf(path, &mut buf).map_err(|_| "path too long")?;
    let mut fbuf = Vec::new();
    let file_dp = DevicePathBuilder::with_vec(&mut fbuf)
        .push(&build::media::FilePath { path_name: path16 })
        .and_then(|b| b.finalize())
        .map_err(|e| format!("file path build failed: {e:?}"))?;
    let full = volume.append_path(file_dp).map_err(|e| format!("append_path failed: {e:?}"))?;
    boot::load_image(
        boot::image_handle(),
        LoadImageSource::FromDevicePath { device_path: &full, boot_policy: BootPolicy::ExactMatch },
    )
    .map_err(|e| format!("LoadImage: {:?}", e.status()))
}

fn restart() -> ! {
    // What led here, to the collectors, before the reset (#162).
    crate::netlog::flush();
    boot::stall(core::time::Duration::from_secs(1));
    uefi::runtime::reset(uefi::runtime::ResetType::WARM, Status::SUCCESS, None)
}

/// The image is attached (or the engine said `local`): a set on trial has
/// proved its network path, and stays. Records the serial on the medium and
/// in the machine's `StormBootMinSerial`. Nothing at all when no trial runs,
/// so an ordinary boot opens nothing on the medium after the attach (#46).
pub fn mark_good(why: &str) {
    let serial = TRIAL.swap(0, Ordering::Relaxed);
    if serial == 0 {
        return;
    }
    let mut vol = match Vol::mount() {
        Ok(v) => v,
        Err(e) => {
            uefi::println!("update      : serial {serial} {why}, and the medium cannot record it ({e})");
            return;
        }
    };
    let text = vol.read_text(STATE_PATH).ok().flatten().unwrap_or_default();
    let state = State::parse(&text);
    if state.trial.map(|t| t.0) != Some(serial) {
        return;
    }
    let next = State {
        serial,
        min: state.min.max(serial),
        trial: None,
        prev: 0,
        files: "",
        payload: "",
        good: "",
        ..state
    };
    let written = vol.write_state(&next);
    drop(vol);
    if serial > nv_min() {
        set_nv_min(serial);
    }
    match written {
        Ok(()) => uefi::println!("update      : serial {serial} passed its trial ({why}); it stays"),
        Err(e) => uefi::println!("update      : serial {serial} {why}, and the state was not written ({e})"),
    }
    handoff::set_update(&format!("good:{serial}"), false);
}

/// `StormBootMinSerial`: the highest serial that passed a trial on this
/// machine, from any medium. 0 when unset.
fn nv_min() -> u64 {
    let mut buf = [0u8; 32];
    match uefi::runtime::get_variable(cstr16!("StormBootMinSerial"), &handoff::VENDOR, &mut buf) {
        Ok((v, _)) => core::str::from_utf8(v).ok().and_then(|s| s.trim().parse().ok()).unwrap_or(0),
        Err(_) => 0,
    }
}

fn set_nv_min(serial: u64) {
    let attrs = VariableAttributes::NON_VOLATILE
        | VariableAttributes::BOOTSERVICE_ACCESS
        | VariableAttributes::RUNTIME_ACCESS;
    let value = format!("{serial}");
    if let Err(e) = uefi::runtime::set_variable(cstr16!("StormBootMinSerial"), &handoff::VENDOR, attrs, value.as_bytes()) {
        uefi::println!("update      : StormBootMinSerial not set ({:?})", e.status());
    }
}

// ------------------------------------------------------------------- check

/// How long the check waits for DHCP before giving up on a named host (#148):
/// the claim's own connection budget, which it would otherwise spend next.
const LEASE_SECS: u32 = 30;

/// Ask for the current release and, if it is newer and verifies, write it to
/// the medium and restart into it. Returns when there is nothing to do or it
/// could not be done; every outcome is one console line.
pub fn check(mac: Option<&str>) {
    if let Err(line) = try_update(mac) {
        uefi::println!("update      : {line}");
    }
}

/// Where releases are served, its address known.
struct Served {
    addr: [u8; 4],
    port: u16,
    host: String,
    path: String,
}

impl Served {
    /// Look `host` up. A name is asked at the lease's DNS server, and this
    /// runs straight after `net::up`, before anything has waited for DHCP
    /// (#148).
    fn find(host: &str, port: u16, path: &str, stated_dns: Option<[u8; 4]>) -> Result<Served, String> {
        if config::parse_ipv4(host).is_none() && !net::wait_lease(LEASE_SECS) {
            return Err(format!("no lease after {LEASE_SECS} s to look up {host}; not checked"));
        }
        let lease = net::leased_reply().unwrap_or_default();
        let addr = clock::lookup_with(host, &lease, || stated_dns)?;
        let host = if port == 80 { host.to_string() } else { format!("{host}:{port}") };
        Ok(Served { addr, port, host, path: path.to_string() })
    }

    fn url(&self) -> String {
        format!("http://{}{}", self.host, self.path)
    }

    fn get(&self, what: &str, limit: usize) -> Result<Vec<u8>, String> {
        match http_get(self.addr, self.port, &self.host, &format!("{}/{what}", self.path), limit)? {
            (200, body) => Ok(body),
            (404, _) if what == "current" => Err(format!("no current release at {}", self.url())),
            (status, _) => Err(format!("{}/{what} answered HTTP {status}", self.url())),
        }
    }

    /// The current manifest's text. The signature is checked before a byte
    /// of the manifest is believed.
    fn manifest(&self, keys: &[[u8; 32]]) -> Result<Vec<u8>, String> {
        let url = self.url();
        let text = self.get("current", manifest::MAX_MANIFEST)?;
        let sig = manifest::signature(&self.get("current.sig", 1024)?)
            .ok_or_else(|| format!("{url}/current.sig is not an Ed25519 signature"))?;
        let sig = ed25519_compact::Signature::new(sig);
        if !keys.iter().any(|k| ed25519_compact::PublicKey::new(*k).verify(&text, &sig).is_ok()) {
            return Err(format!(
                "the manifest at {url} does not verify against the {} compiled-in key(s); nothing taken",
                keys.len()
            ));
        }
        Ok(text)
    }
}

/// The keys a release is believed from, a test key named on the console.
fn trusted_keys() -> Result<Vec<[u8; 32]>, String> {
    let keys = keys();
    if keys.is_empty() {
        return Err("no release key compiled in; not checked".to_string());
    }
    if test_key().is_some() {
        uefi::println!("update      : a TEST key is compiled in (STORMBOOTX_UPDATE_TEST_KEY)");
    }
    Ok(keys)
}

/// `Err` is the console line for every outcome but a restart, and but the
/// sticks' (`update_sticks`), which says its own.
fn try_update(mac: Option<&str>) -> Result<(), String> {
    let stated = config::stated_update()
        .ok_or_else(|| format!("not configured (no update = in {})", config::CONF_PATH))?;
    let (host, port, path) = match manifest::setting(&stated) {
        Some(Setting::Off) => return Err(format!("off (update = {stated}); this medium is pinned")),
        Some(Setting::At { host, port, path }) => (host, port, path),
        None => return Err(format!("update = {stated:?} is not http://host[:port]/path; ignored")),
    };
    // `dns =` is a file on this medium, and `Vol` holds the medium
    // exclusively: read it before (#229), for a lease that names no DNS.
    let stated_dns = if config::parse_ipv4(host).is_none() { config::stated_dns() } else { None };
    // An HTTP-booted ISO (#172) is a RAM disk that may even say writable:
    // the next boot downloads the served ISO again, so a written set would
    // be gone and fetched again on every boot. The served ISO is what
    // updates (a new golden at the URL).
    if config::boot_from_ram_disk() {
        let why = "the boot medium is a RAM disk (UEFI HTTP boot); the served image is what updates, not this copy";
        return update_sticks(mac, host, port, path, stated_dns, why);
    }
    let mut vol = Vol::mount().map_err(|e| format!("the boot medium cannot be opened ({e})"))?;
    if vol.fs_info()?.read_only() {
        drop(vol);
        let why = "the boot medium is read-only (an ISO or virtual media); not updated";
        return update_sticks(mac, host, port, path, stated_dns, why);
    }
    let keys = trusted_keys()?;
    let state_text = vol.read_text(STATE_PATH)?.unwrap_or_default();
    let state = State::parse(&state_text);
    if let Some((serial, _)) = state.trial {
        return Err(format!("serial {serial} is on trial; nothing new until it ends"));
    }
    // Which file this stormbootx is (#229): a payload the launcher started,
    // or the bootloader itself on a medium that has no launcher yet.
    let started = running_path()
        .ok_or("LoadedImage names no file this stormbootx was loaded from; not checked")?;
    let from = Served::find(host, port, path, stated_dns)?;
    let text = from.manifest(&keys)?;
    let done = take(&mut vol, &state, &text, &from, env!("CARGO_PKG_VERSION"), &started, mac)?;
    uefi::println!("update      : {done}; restarting into it");
    drop(vol);
    net::release();
    restart()
}

/// The stormbootx sticks in this machine other than the boot medium (#289):
/// the volume and its device path's text, to the disk. A stick is a writable
/// volume on USB or on a removable disk that carries this architecture's
/// bootloader and `\stormboot\stormboot.conf`. A fixed disk never is one.
fn sticks() -> Vec<(Handle, String)> {
    let whole = |h: Handle| -> Option<bool> {
        let bio = crate::blockio::open_get::<BlockIO>(h)?;
        let m = bio.media();
        if !m.is_media_present() || m.is_read_only() || crate::blockio::is_published(h.as_ptr()) {
            return None;
        }
        let path = crate::blockio::path_of(h).and_then(crate::hardware::text).unwrap_or_default();
        let usb = ["USB(", "UsbClass(", "UsbWwid("].iter().any(|n| path.contains(n));
        (usb || m.is_removable_media()).then_some(!m.is_logical_partition())
    };
    // The firmware may have connected only what its boot order names.
    if let Ok(disks) = boot::locate_handle_buffer(SearchType::ByProtocol(&BlockIO::GUID)) {
        for &h in disks.iter().filter(|&&h| whole(h) == Some(true)) {
            let _ = boot::connect_controller(h, &[], None, true);
        }
    }
    let own = config::boot_volume();
    let mut out = Vec::new();
    let Ok(volumes) = boot::locate_handle_buffer(SearchType::ByProtocol(&SimpleFileSystem::GUID)) else { return out };
    for &h in volumes.iter() {
        if Some(h) == own || whole(h).is_none() {
            continue;
        }
        let Ok(mut vol) = Vol::mount_on(h) else { continue };
        if vol.exists(BOOT_PATH) && vol.exists(config::CONF_PATH) {
            let path = crate::blockio::path_of(h).and_then(crate::hardware::text).unwrap_or_default();
            out.push((h, path.split("/HD(").next().unwrap_or_default().to_string()));
        }
    }
    out
}

/// The boot medium cannot be updated (`why`): the current release goes to
/// the older stormbootx sticks in the machine instead (#289). It is the
/// update a stick would make for itself, decided on the stick's own state,
/// version and settings. `Err(why)` when there is no stick, so an ISO alone
/// asks nobody anything.
fn update_sticks(
    mac: Option<&str>,
    host: &str,
    port: u16,
    path: &str,
    stated_dns: Option<[u8; 4]>,
    why: &str,
) -> Result<(), String> {
    let found = sticks();
    if found.is_empty() {
        return Err(why.to_string());
    }
    uefi::println!("update      : {why}");
    let mut wanted = Vec::new();
    for (h, name) in found {
        match stick_conf(h).map(|c| manifest::stick_refusal(&c, path)) {
            Ok(None) => wanted.push((h, name)),
            Ok(Some(no)) => uefi::println!("update      : stick {name}: {no}; left as it is"),
            Err(e) => uefi::println!("update      : stick {name}: {e}; left as it is"),
        }
    }
    if wanted.is_empty() {
        return Ok(());
    }
    let keys = trusted_keys()?;
    let from = Served::find(host, port, path, stated_dns)?;
    let text = from.manifest(&keys)?;
    for (h, name) in wanted {
        match update_stick(h, &text, &from, mac) {
            Ok(done) => uefi::println!("update      : stick {name}: {done}; its trial starts when the machine boots from it"),
            Err(e) => uefi::println!("update      : stick {name}: {e}"),
        }
    }
    Ok(())
}

/// A stick's settings: `local.conf`, which wins, then `stormboot.conf`.
fn stick_conf(h: Handle) -> Result<String, String> {
    let mut vol = Vol::mount_on(h)?;
    let local = vol.read_text(config::LOCAL_CONF_PATH)?.unwrap_or_default();
    Ok(format!("{local}\n{}", vol.read_text(config::CONF_PATH)?.unwrap_or_default()))
}

fn update_stick(h: Handle, text: &[u8], from: &Served, mac: Option<&str>) -> Result<String, String> {
    let mut vol = Vol::mount_on(h)?;
    if vol.fs_info()?.read_only() {
        return Err("read-only; not updated".to_string());
    }
    let state_text = vol.read_text(STATE_PATH)?.unwrap_or_default();
    let state = State::parse(&state_text);
    if let Some((serial, _)) = state.trial {
        return Err(format!("serial {serial} is on trial; nothing new until the machine has booted from it"));
    }
    // The version every medium since v0.19 states (#94); one without it is
    // older than any release that could be offered.
    let conf = vol.read_text(config::CONF_PATH)?.unwrap_or_default();
    let running = manifest::conf_field(&conf, "version").unwrap_or("0.0.0");
    let started = would_start(&mut vol);
    take(&mut vol, &state, text, from, running, &started, mac)
}

/// Bring the medium in `vol` to the release `text` (a manifest whose
/// signature has been checked) describes, if it should take it: write the
/// new set and record its trial. `running` is the version the medium
/// carries, `started` the file it starts stormbootx from. `Ok` is what was
/// done, `Err` why nothing was.
fn take(
    vol: &mut Vol,
    state: &State,
    text: &[u8],
    from: &Served,
    running: &str,
    started: &str,
    mac: Option<&str>,
) -> Result<String, String> {
    let url = from.url();
    let launcher = launched(started);
    let m = manifest::parse(text).map_err(|b| format!("signed manifest refused: {}", b.text()))?;

    match manifest::verdict(m.serial, state, nv_min(), m.for_machine(mac)) {
        Verdict::Current => return Err(format!("current (serial {}, v{})", m.serial, m.version)),
        Verdict::Older { have } if have == m.serial && state.serial != have => {
            return Err(format!(
                "current (running v{running}; serial {} offers v{}, declined here before)",
                m.serial, m.version
            ))
        }
        Verdict::Older { have } => {
            return Err(format!("current (serial {have} here; {url} offers serial {}, which is older)", m.serial))
        }
        Verdict::FailedHere => {
            return Err(format!(
                "serial {} failed its trial on this medium; staying on serial {} until a newer one",
                m.serial, state.serial
            ))
        }
        Verdict::NotACanary => {
            return Err(format!(
                "serial {} is for its {} canaries only; not this machine",
                m.serial,
                m.canaries().len()
            ))
        }
        Verdict::InTrial => return Err("a trial is running".to_string()),
        Verdict::Update => {}
    }
    // A newer serial is not a newer release (#96): a medium written from a
    // newer build than the promotion keeps what it runs. The serial becomes
    // its floor (`min`), so it is not asked again and the next promotion is.
    match manifest::version_ok(m.version, running, m.downgrade) {
        manifest::Version::Ok => {}
        manifest::Version::Older => {
            vol.write_state(&State { min: state.min.max(m.serial), ..*state })?;
            return Err(format!(
                "current (running v{running}; serial {} offers v{}, which is older); not taken",
                m.serial, m.version
            ));
        }
        manifest::Version::Unreadable => {
            return Err(format!(
                "serial {} names version {:?}, which is not MAJOR.MINOR.PATCH; nothing taken",
                m.serial, m.version
            ))
        }
    }
    if m.downgrade && manifest::version_ok(m.version, running, false) == manifest::Version::Older {
        uefi::println!("update      : serial {} is a deliberate rollback to v{} (downgrade true)", m.serial, m.version);
    }

    // What differs from the medium, fetched and checked against the signed
    // manifest before anything is written.
    //
    // With a launcher (#229), its file is never rewritten, and the release's
    // stormbootx (`stormboot/stormbootx.efi`) is compared with the payload
    // that is running, wherever the boot record put it.
    let mut changed: Vec<(&Entry, Vec<u8>, bool)> = Vec::new();
    let mut launcher_differs = false;
    for e in m.files() {
        let is_payload = launcher && e.path.eq_ignore_ascii_case(bootrec::SHIPPED);
        let p = efi_path(if is_payload { started } else { e.path });
        let have = vol.read(&p, e.size as usize + 1)?;
        if have.as_deref().is_some_and(|h| h.len() as u64 == e.size && sha256::digest(h).as_bytes() == &e.sha256) {
            continue;
        }
        if launcher && e.path.eq_ignore_ascii_case(manifest::BOOTLOADER) {
            launcher_differs = true;
            continue;
        }
        let body = from.get(&format!("files/{}", e.path), e.size as usize)?;
        if body.len() as u64 != e.size || sha256::digest(&body).as_bytes() != &e.sha256 {
            return Err(format!(
                "{} from {url} does not match the signed manifest ({} bytes, sha256 {}); nothing written",
                e.path,
                body.len(),
                sha256::digest(&body)
            ));
        }
        changed.push((e, body, have.is_none() && !is_payload));
    }
    if launcher_differs {
        uefi::println!(
            "update      : serial {}'s {BOOT_PATH} differs from this medium's launcher, which an update never rewrites; kept",
            m.serial
        );
    }
    // A loadable driver the release no longer carries is retired, or the
    // media would go on loading it.
    let retired: Vec<String> = vol
        .list(r"\stormboot\drivers")
        .into_iter()
        .filter(|n| n.len() > 4 && n.as_bytes()[n.len() - 4..].eq_ignore_ascii_case(b".efi"))
        .map(|n| format!("stormboot/drivers/{n}"))
        .filter(|p| manifest::path_ok(p) && m.file(p).is_none())
        .collect();

    if changed.is_empty() && retired.is_empty() {
        let next = State { serial: m.serial, ..*state };
        vol.write_state(&next)?;
        return Err(format!("current (the medium already carries serial {}, v{})", m.serial, m.version));
    }
    // The bootloader is swapped last.
    changed.sort_by_key(|(e, _, _)| e.path.eq_ignore_ascii_case(manifest::BOOTLOADER));

    // A new payload goes beside the running one; every other payload goes
    // first (#229: last known good and new, never more).
    let payload = launcher && changed.iter().any(|(e, _, _)| e.path.eq_ignore_ascii_case(bootrec::SHIPPED));
    let prune = if payload { stale_payloads(vol, started) } else { Vec::new() };

    // Room: every new file is written beside the one it replaces, and the
    // `.prev` copies and payloads about to be dropped come back.
    let mut reclaim = 0u64;
    for p in changed.iter().map(|(e, _, _)| e.path).chain(retired.iter().map(String::as_str)) {
        reclaim += vol.size(&format!("{}.prev", efi_path(p))).unwrap_or(0);
    }
    for p in &prune {
        reclaim += vol.size(&efi_path(p)).unwrap_or(0);
    }
    let need: u64 = changed.iter().map(|(e, _, _)| e.size + 8192).sum::<u64>() + 8192;
    let free = vol.fs_info()?.free_space();
    if need > free + reclaim {
        return Err(format!(
            "serial {} needs {} KB and the medium has {} KB free; nothing written",
            m.serial,
            kb(need),
            kb(free + reclaim)
        ));
    }

    let launched_from = if launcher { Some(started) } else { None };
    apply(vol, &m, state, &changed, &retired, launched_from, &prune)?;
    let bytes: u64 = changed.iter().map(|(e, _, _)| e.size).sum();
    Ok(format!(
        "v{running} -> v{} ({}, serial {}), {} file(s), {} KB{}",
        m.version,
        if m.golden.is_empty() { "no golden named" } else { m.golden },
        m.serial,
        changed.len(),
        kb(bytes),
        if retired.is_empty() { String::new() } else { format!(", {} driver(s) retired", retired.len()) }
    ))
}

/// Write the new set beside the old and swap them, recording the trial first
/// so an interrupted swap is put back by the starts that follow.
///
/// `launched_from` is the running payload when a launcher started it
/// (#229): the release's stormbootx is then written as
/// `stormboot/payload/<serial>.efi`, `prune` (every other payload) deleted
/// first, and it takes over by a boot record write, after the trial is
/// recorded and before the other files are swapped. The launcher is never
/// touched. With no launcher, every file is swapped, the bootloader last.
fn apply(
    vol: &mut Vol,
    m: &Manifest,
    state: &State,
    changed: &[(&Entry, Vec<u8>, bool)],
    retired: &[String],
    launched_from: Option<&str>,
    prune: &[String],
) -> Result<(), String> {
    let is_payload = |e: &Entry| launched_from.is_some() && e.path.eq_ignore_ascii_case(bootrec::SHIPPED);
    let others: Vec<&(&Entry, Vec<u8>, bool)> = changed.iter().filter(|(e, _, _)| !is_payload(e)).collect();
    let new_payload = changed.iter().find(|(e, _, _)| is_payload(e));

    for p in others.iter().map(|(e, _, _)| e.path).chain(retired.iter().map(String::as_str)) {
        vol.delete(&format!("{}.prev", efi_path(p)))?;
    }
    for p in prune {
        vol.delete(&efi_path(p))?;
    }
    for (e, body, _) in &others {
        if let Err(err) = vol.write(&format!("{}.new", efi_path(e.path)), body) {
            for (e, _, _) in &others {
                let _ = vol.delete(&format!("{}.new", efi_path(e.path)));
            }
            return Err(format!("{}: {err}; nothing changed", e.path));
        }
    }
    // The new payload, under its own name: nothing points at it yet.
    let payload_path = format!("{}/{}.efi", bootrec::PAYLOAD_DIR, m.serial);
    if let Some((_, body, _)) = new_payload {
        let p = efi_path(&payload_path);
        let written = vol.write(&p, body).and_then(|()| match vol.read(&p, body.len() + 1)? {
            Some(back) if back == *body => Ok(()),
            _ => Err(format!("{p} did not read back as written")),
        });
        if let Err(err) = written {
            let _ = vol.delete(&p);
            for (e, _, _) in &others {
                let _ = vol.delete(&format!("{}.new", efi_path(e.path)));
            }
            return Err(format!("{payload_path}: {err}; nothing changed"));
        }
    }
    // The machine's name, kept before anything records a trial (#237): a
    // failure here stops the update with nothing changed.
    if let Err(err) = carry_identity(vol, changed) {
        if new_payload.is_some() {
            let _ = vol.delete(&efi_path(&payload_path));
        }
        for (e, _, _) in &others {
            let _ = vol.delete(&format!("{}.new", efi_path(e.path)));
        }
        return Err(format!("{err}; nothing changed"));
    }

    let mut files: Vec<String> = retired.to_vec();
    files.extend(others.iter().map(|(e, _, new)| format!("{}{}", if *new { "+" } else { "" }, e.path)));
    let files = files.join(" ");
    let (payload, good) = match (new_payload, launched_from) {
        (Some(_), Some(from)) => (payload_path.as_str(), from),
        _ => ("", ""),
    };
    let trial = State {
        serial: m.serial,
        prev: state.serial,
        trial: Some((m.serial, 0)),
        files: &files,
        payload,
        good,
        ..*state
    };
    vol.write_state(&trial)?;

    let mut swap = || -> Result<(), String> {
        // The step that changes what boots (#229).
        if !payload.is_empty() {
            activate(vol, payload)?;
        }
        for p in retired {
            let p = efi_path(p);
            vol.rename(&p, &format!("{}.prev", base(&p)))?;
        }
        for (e, _, new) in &others {
            let p = efi_path(e.path);
            if !new && vol.exists(&p) {
                vol.rename(&p, &format!("{}.prev", base(&p)))?;
            }
            vol.rename(&format!("{p}.new"), base(&p))?;
        }
        Ok(())
    };
    if let Err(e) = swap() {
        let (_, errors) = revert(vol, &trial);
        if errors.is_empty() {
            return Err(match vol.write_state(state) {
                Ok(()) => format!("the swap failed ({e}); the previous set is back"),
                Err(w) => format!("the swap failed ({e}); the previous set is back, and its state was not written ({w})"),
            });
        }
        // Not all of it came back (#229): the trial's journal stays, marked
        // for the next start to finish putting serial `state.serial` back.
        let next = match vol.write_state(&trial.rollback_unfinished()) {
            Ok(()) => format!("the next start finishes putting serial {} back", state.serial),
            Err(w) => format!("and the state was not written ({w})"),
        };
        return Err(format!("the swap failed ({e}), and {} not put back; {next}", errors.join("; ")));
    }
    Ok(())
}

/// The release's `stormboot.conf` replaces the medium's. A `name =` or
/// `tag =` the old one set and the new one does not is this machine's, so it
/// moves to `local.conf`, which is read first and never updated.
///
/// `Err` when that cannot be done for certain (#237, 9ddc02f6bbad): a read
/// of either file that fails, or a `local.conf` that is not written and
/// read back. The update then stops, for a new `stormboot.conf` without the
/// name would boot the machine as another.
fn carry_identity(vol: &mut Vol, changed: &[(&Entry, Vec<u8>, bool)]) -> Result<(), String> {
    let Some((_, new, _)) = changed.iter().find(|(e, _, _)| e.path.eq_ignore_ascii_case("stormboot/stormboot.conf")) else {
        return Ok(());
    };
    let Some(old) = vol.read_text(config::CONF_PATH)? else { return Ok(()) };
    let new = String::from_utf8_lossy(new);
    // A carry cut between its renames left `.prev` and the read-back `.new`:
    // the `.new` is the file, and this carry finishes putting it in place.
    let (mut local, cut) = match vol.read_text(config::LOCAL_CONF_PATH)? {
        Some(t) => (t, false),
        None if vol.exists(config::LOCAL_CONF_PREV_PATH) => {
            (vol.read_text(config::LOCAL_CONF_NEW_PATH)?.unwrap_or_default(), true)
        }
        None => (String::new(), false),
    };
    let mut carried = Vec::new();
    for key in ["name", "tag"] {
        if let Some(v) = config::field(&old, key) {
            if config::field(&new, key).is_none() && config::field(&local, key).is_none() {
                if !local.is_empty() && !local.ends_with('\n') {
                    local.push('\n');
                }
                local.push_str(&format!("{key} = {v}\n"));
                carried.push(format!("{key} = {v}"));
            }
        }
    }
    if carried.is_empty() && !cut {
        return Ok(());
    }
    let what = if carried.is_empty() { String::from("the cut carry's local.conf") } else { carried.join(", ") };
    replace_local(vol, &local).map_err(|e| format!("could not keep {what} in {} ({e})", config::LOCAL_CONF_PATH))?;
    uefi::println!("update      : kept {what} in {}", config::LOCAL_CONF_PATH);
    Ok(())
}

/// `local.conf` replaced and never lost (#237): the new text as
/// `local.conf.new`, read back; then the old one aside as `.prev`, the new
/// one in its place, `.prev` gone. A cut between the renames leaves `.prev`
/// and `.new`, and `config::local_conf` reads the `.new`.
fn replace_local(vol: &mut Vol, text: &str) -> Result<(), String> {
    let new = config::LOCAL_CONF_NEW_PATH;
    vol.write(new, text.as_bytes())?;
    match vol.read(new, text.len() + 1)? {
        Some(back) if back == text.as_bytes() => {}
        _ => return Err(format!("{new} did not read back as written")),
    }
    vol.delete(config::LOCAL_CONF_PREV_PATH)?;
    if vol.exists(config::LOCAL_CONF_PATH) {
        vol.rename(config::LOCAL_CONF_PATH, base(config::LOCAL_CONF_PREV_PATH))?;
    }
    vol.rename(new, base(config::LOCAL_CONF_PATH))?;
    vol.delete(config::LOCAL_CONF_PREV_PATH)
}

/// One GET, `Connection: close`; the status and the body, chunking undone.
fn http_get(addr: [u8; 4], port: u16, host: &str, path: &str, limit: usize) -> Result<(u16, Vec<u8>), String> {
    let mut sock = net::TcpSocket::connect_within(addr, port, 10)?;
    let req = format!(
        "GET {path} HTTP/1.1\r\nHost: {host}\r\nUser-Agent: stormbootx/{}\r\nAccept: */*\r\nConnection: close\r\n\r\n",
        env!("CARGO_PKG_VERSION")
    );
    sock.send(req.as_bytes())?;
    let mut raw = sock.read_to_end(limit + 16 * 1024)?;
    let (status, body) =
        manifest::response(&mut raw).ok_or_else(|| format!("GET {path}: not a whole HTTP response"))?;
    Ok((status, body.to_vec()))
}

// ------------------------------------------------------------------ medium

/// The volume this image was loaded from (or a stick's, #289), open for
/// files. Only one at a time, and none of `config`'s readers while it is open: both open the file
/// system exclusively.
pub(crate) struct Vol {
    // Dropped first: the file handle closes before the protocol does.
    root: Directory,
    _fs: ScopedProtocol<SimpleFileSystem>,
}

impl Vol {
    pub(crate) fn mount() -> Result<Vol, String> {
        Vol::mount_on(config::boot_volume().ok_or("LoadedImage names no boot volume")?)
    }

    /// Another volume (#289): a stick beside the boot medium.
    fn mount_on(h: Handle) -> Result<Vol, String> {
        let mut fs = config::open_fs(h).ok_or("the volume has no file system")?;
        let root = fs.open_volume().map_err(|e| format!("open_volume: {:?}", e.status()))?;
        Ok(Vol { root, _fs: fs })
    }

    pub(crate) fn fs_info(&mut self) -> Result<alloc::boxed::Box<FileSystemInfo>, String> {
        self.root
            .get_boxed_info::<FileSystemInfo>()
            .map_err(|e| format!("the medium's file system info: {:?}", e.status()))
    }

    /// A regular file, `None` when there is none.
    fn open(&mut self, path: &str, mode: FileMode) -> Result<Option<RegularFile>, String> {
        let mut buf = [0u16; 260];
        let p16 = CStr16::from_str_with_buf(path, &mut buf).map_err(|_| format!("{path}: not a usable name"))?;
        match self.root.open(p16, mode, FileAttribute::empty()) {
            Ok(h) => match h.into_type() {
                Ok(FileType::Regular(f)) => Ok(Some(f)),
                Ok(FileType::Dir(_)) => Err(format!("{path} is a directory")),
                Err(e) => Err(format!("{path}: {:?}", e.status())),
            },
            Err(e) if e.status() == Status::NOT_FOUND => Ok(None),
            Err(e) => Err(format!("open {path}: {:?}", e.status())),
        }
    }

    fn exists(&mut self, path: &str) -> bool {
        matches!(self.open(path, FileMode::Read), Ok(Some(_)))
    }

    fn size(&mut self, path: &str) -> Option<u64> {
        let mut f = self.open(path, FileMode::Read).ok()??;
        Some(f.get_boxed_info::<FileInfo>().ok()?.file_size())
    }

    /// Up to `limit` bytes of a file.
    pub(crate) fn read(&mut self, path: &str, limit: usize) -> Result<Option<Vec<u8>>, String> {
        let Some(mut f) = self.open(path, FileMode::Read)? else { return Ok(None) };
        let mut out = Vec::new();
        let mut chunk = vec![0u8; 64 * 1024];
        while out.len() < limit {
            let n = f.read(&mut chunk).map_err(|e| format!("read {path}: {:?}", e.status()))?;
            if n == 0 {
                break;
            }
            out.extend_from_slice(&chunk[..n]);
        }
        out.truncate(limit);
        Ok(Some(out))
    }

    fn read_text(&mut self, path: &str) -> Result<Option<String>, String> {
        Ok(self.read(path, 64 * 1024)?.map(|b| String::from_utf8_lossy(&b).into_owned()))
    }

    /// Replace a file's contents, making its directories first.
    pub(crate) fn write(&mut self, path: &str, data: &[u8]) -> Result<(), String> {
        let mut dir = String::new();
        let parts: Vec<&str> = path.trim_start_matches('\\').split('\\').collect();
        for d in &parts[..parts.len().saturating_sub(1)] {
            dir.push('\\');
            dir.push_str(d);
            let mut buf = [0u16; 260];
            let d16 = CStr16::from_str_with_buf(&dir, &mut buf).map_err(|_| "path too long")?;
            let _ = self.root.open(d16, FileMode::CreateReadWrite, FileAttribute::DIRECTORY);
        }
        let mut buf = [0u16; 260];
        let p16 = CStr16::from_str_with_buf(path, &mut buf).map_err(|_| "path too long")?;
        let h = self
            .root
            .open(p16, FileMode::CreateReadWrite, FileAttribute::empty())
            .map_err(|e| format!("create {path}: {:?}", e.status()))?;
        let mut f = match h.into_type().map_err(|e| format!("{path}: {:?}", e.status()))? {
            FileType::Regular(f) => f,
            FileType::Dir(_) => return Err(format!("{path} is a directory")),
        };
        f.set_position(0).map_err(|e| format!("seek {path}: {:?}", e.status()))?;
        f.write(data).map_err(|e| format!("write {path}: {:?}", e.status()))?;
        config::truncate(&mut f, data.len() as u64)?;
        f.flush().map_err(|e| format!("flush {path}: {:?}", e.status()))
    }

    /// Remove a file; one that is not there is already removed.
    fn delete(&mut self, path: &str) -> Result<(), String> {
        match self.open(path, FileMode::ReadWrite)? {
            Some(f) => f.delete().map_err(|e| format!("delete {path}: {:?}", e.status())),
            None => Ok(()),
        }
    }

    /// Rename a file within its directory: `SetInfo` with a new `FileName`
    /// (see `config::truncate` for why the rest is carried across).
    fn rename(&mut self, path: &str, to: &str) -> Result<(), String> {
        let mut f = self.open(path, FileMode::ReadWrite)?.ok_or_else(|| format!("{path} is not there"))?;
        let info = f.get_boxed_info::<FileInfo>().map_err(|e| format!("{path}: {:?}", e.status()))?;
        let mut nbuf = [0u16; 128];
        let name = CStr16::from_str_with_buf(to, &mut nbuf).map_err(|_| "name too long")?;
        let mut storage = [0u64; 48];
        let bytes = unsafe {
            core::slice::from_raw_parts_mut(storage.as_mut_ptr().cast::<u8>(), core::mem::size_of_val(&storage))
        };
        let renamed = FileInfo::new(
            bytes,
            info.file_size(),
            0,
            *info.create_time(),
            *info.last_access_time(),
            *info.modification_time(),
            info.attribute(),
            name,
        )
        .map_err(|e| format!("rename {path}: {e:?}"))?;
        f.set_info(renamed).map_err(|e| format!("rename {path} to {to}: {:?}", e.status()))?;
        f.flush().map_err(|e| format!("flush {to}: {:?}", e.status()))
    }

    /// The regular files in a directory.
    fn list(&mut self, path: &str) -> Vec<String> {
        let mut names = Vec::new();
        let mut buf = [0u16; 260];
        let Ok(p16) = CStr16::from_str_with_buf(path, &mut buf) else { return names };
        let Ok(h) = self.root.open(p16, FileMode::Read, FileAttribute::empty()) else { return names };
        let Ok(FileType::Dir(mut dir)) = h.into_type() else { return names };
        while names.len() < 64 {
            match dir.read_entry_boxed() {
                Ok(Some(info)) if !info.attribute().contains(FileAttribute::DIRECTORY) => {
                    names.push(info.file_name().to_string())
                }
                Ok(Some(_)) => {}
                _ => break,
            }
        }
        names
    }

    fn write_state(&mut self, s: &State) -> Result<(), String> {
        let mut buf = vec![0u8; 4096];
        let n = s.render(&mut buf).ok_or("the state does not fit")?;
        self.write(STATE_PATH, &buf[..n])
    }
}
