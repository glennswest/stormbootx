//! The test initramfs's `/init` for tests/lite-ovmf.sh (#272): a static
//! musl binary that says it is PID 1, mounts /proc, prints /proc/cmdline
//! (what the kernel was handed through LoadOptions) and powers the VM off.
//! Its being run at all proves the initramfs came through LoadFile2.
//!
//!   rustc --edition 2021 --target x86_64-unknown-linux-musl -C panic=abort \
//!       -C opt-level=s -o init tests/lite-init.rs
use std::ffi::{c_char, c_int, c_ulong, c_void};
use std::io::Write;

extern "C" {
    fn mount(src: *const c_char, target: *const c_char, fstype: *const c_char, flags: c_ulong, data: *const c_void) -> c_int;
    fn reboot(cmd: c_int) -> c_int;
    fn sync();
}

/// LINUX_REBOOT_CMD_POWER_OFF.
const POWER_OFF: c_int = 0x4321_fedcu32 as c_int;

fn main() {
    let mut out: Box<dyn Write> = match std::fs::OpenOptions::new().write(true).open("/dev/console") {
        Ok(f) => Box::new(f),
        Err(_) => Box::new(std::io::stdout()),
    };
    // Each line in one write: the console is unbuffered, and the kernel's
    // last boot messages (`x86/mm: Checked W+X mappings`) land between the
    // pieces of a formatted write. A second's wait lets them finish first.
    let mut line = |s: String| {
        let _ = out.write_all(s.as_bytes());
        let _ = out.flush();
    };
    line(format!("lite-init: pid {}\n", std::process::id()));
    std::thread::sleep(std::time::Duration::from_secs(1));
    let _ = std::fs::create_dir_all("/proc");
    // SAFETY: NUL-terminated literals; no data.
    let r = unsafe { mount(c"proc".as_ptr(), c"/proc".as_ptr(), c"proc".as_ptr(), 0, std::ptr::null()) };
    let cmd = if r == 0 {
        std::fs::read_to_string("/proc/cmdline").unwrap_or_else(|e| format!("(unreadable: {e})"))
    } else {
        String::from("(proc not mounted)")
    };
    line(format!("lite-init: /proc/cmdline = {}\n", cmd.trim_end_matches('\n')));
    // PID 1 going away is a kernel panic: a bad new kernel, as #293's trial
    // sees it.
    if cmd.split_ascii_whitespace().any(|w| w == "lite-init.die") {
        line(String::from("lite-init: dying, as told\n"));
        std::process::exit(1);
    }
    line(String::from("lite-init: powering off\n"));
    // SAFETY: plain syscalls; PID 1 may power off.
    unsafe {
        sync();
        reboot(POWER_OFF);
    }
    loop {
        std::thread::sleep(std::time::Duration::from_secs(1));
    }
}
