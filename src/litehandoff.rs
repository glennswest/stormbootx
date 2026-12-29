//! What `stormbootx-lite` (#272) checks before it starts StormKernel: the
//! ESP's `\storm\handoff` manifest, and the three files it pins.
//!
//! StormCOS Lite's assembler lays down, on the image's ESP:
//!
//! ```text
//! EFI/BOOT/BOOTX64.EFI   stormbootx-lite (BOOTAA64.EFI on arm64)
//! storm/kernel           StormKernel, a PE/COFF EFI application (the Linux EFI stub ABI)
//! storm/initramfs        a newc cpio, plain or packed with gzip or zstd
//! storm/cmdline          one line of printable ASCII, a trailing newline allowed
//! storm/handoff          this manifest
//! ```
//!
//! and `storm/handoff` is
//!
//! ```text
//! schema    = 1
//! kernel    = <sha256, 64 lowercase hex> <bytes>
//! initramfs = <sha256> <bytes>
//! cmdline   = <sha256> <bytes>
//! ```
//!
//! `#` starts a comment; every key is required once and no other key is
//! allowed. Each file is read whole and must be exactly that size and digest
//! (as stored on the ESP, the cmdline's newline included). This is integrity,
//! not authenticity: the manifest sits on the same FAT, and what vouches for
//! the kernel's origin is Secure Boot's check in `LoadImage`, when it is on.
//! It is what makes the three files one pinned set, so a half-written update
//! or a stray file cannot start.
//!
//! The command line is handed to the kernel exactly as read, less its
//! newline, and must state `rdinit=/init` and `init=/sbin/init` (StormInit
//! as PID 1 from the initramfs, then from the root) with no other `rdinit=`
//! or `init=` after them to override them.
//!
//! A second set of the same four files may lie in `storm/next/` (#293), and
//! `storm/select` says which one starts:
//!
//! ```text
//! schema = 1
//! good   = storm
//! try    = storm/next
//! ```
//!
//! `try` is optional and is tried once: the loader takes the line out of the
//! file before it starts that set, so the start after it is `good` again
//! unless userspace has named the new set `good`. With no `storm/select`
//! there is one set, `storm/`.
//!
//! `core` only, and no `crate::` item, so it is tested on the host; the
//! digest is handed in (`sha256.rs` in the binary):
//!
//! ```text
//! rustc --edition 2021 --test src/litehandoff.rs -o t/litehandoff-test
//! ```

/// The manifest's name in a set's directory, and the files it pins.
pub const HANDOFF: &str = "handoff";
pub const KERNEL: &str = "kernel";
pub const INITRAMFS: &str = "initramfs";
pub const CMDLINE: &str = "cmdline";

/// Which set starts (#293), its path on the ESP.
pub const SELECT: &str = "storm/select";
/// It must fit one 512-byte sector, so that rewriting it is one write.
pub const MAX_SELECT: usize = 512;

/// One of the two places a kernel, its initramfs and its command line lie.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Set {
    Storm,
    Next,
}

impl Set {
    /// Its directory on the ESP, as `storm/select` and `lite.set=` name it.
    pub fn dir(self) -> &'static str {
        match self {
            Set::Storm => "storm",
            Set::Next => "storm/next",
        }
    }

    /// Its directory as the firmware names it.
    pub fn efi_dir(self) -> &'static str {
        match self {
            Set::Storm => "\\storm",
            Set::Next => "\\storm\\next",
        }
    }

    pub fn other(self) -> Set {
        match self {
            Set::Storm => Set::Next,
            Set::Next => Set::Storm,
        }
    }

    /// What goes at the end of the kernel's command line, so userspace knows
    /// which set started.
    pub fn word(self) -> &'static str {
        match self {
            Set::Storm => " lite.set=storm",
            Set::Next => " lite.set=storm/next",
        }
    }

    /// Whether `cmdline` with `word` is still within what the kernel keeps.
    pub fn word_fits(self, cmdline: &str) -> bool {
        cmdline.len() + self.word().len() <= MAX_CMDLINE
    }

    fn named(s: &str) -> Option<Set> {
        [Set::Storm, Set::Next].into_iter().find(|x| x.dir() == s)
    }
}

/// The parsed `\storm\select`.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Select {
    pub good: Set,
    /// The set to try once. `None` too when `try` names `good`.
    pub trial: Option<Set>,
}

impl Select {
    /// The sets in the order they are started, the second only when the first
    /// does not start. `recorded`: the `try` line is out of the file on the
    /// disk. A trial that cannot be recorded would be tried for ever, so then
    /// `good` goes first.
    pub fn order(&self, recorded: bool) -> [Set; 2] {
        let first = match self.trial {
            Some(t) if recorded => t,
            _ => self.good,
        };
        [first, first.other()]
    }
}

/// Parse `\storm\select`; the error says what is wrong with it.
pub fn parse_select(text: &[u8]) -> Result<Select, &'static str> {
    if text.len() > MAX_SELECT {
        return Err("it is over 512 bytes");
    }
    let text = core::str::from_utf8(text).map_err(|_| "it is not UTF-8")?;
    let (mut schema, mut good, mut trial) = (None, None, None);
    for line in text.lines() {
        let line = line.split('#').next().unwrap_or("").trim();
        if line.is_empty() {
            continue;
        }
        let (k, v) = line.split_once('=').ok_or("a line is not `key = value`")?;
        let (k, v) = (k.trim(), v.trim());
        let set = || Set::named(v).ok_or("a set is not `storm` or `storm/next`");
        let slot_was_set = match k {
            "schema" => schema.replace(v).is_some(),
            "good" => good.replace(set()?).is_some(),
            "try" => trial.replace(set()?).is_some(),
            _ => return Err("it has a key schema 1 does not have"),
        };
        if slot_was_set {
            return Err("it gives a key twice");
        }
    }
    if schema != Some("1") {
        return Err("it does not say `schema = 1`");
    }
    let good = good.ok_or("it names no good set")?;
    Ok(Select { good, trial: trial.filter(|t| *t != good) })
}

/// Take the `try` line out of `\storm\select`'s text: spaces, up to its line
/// ending, so the file keeps its size and only its one data sector changes.
/// Whether there was one.
pub fn blank_try(text: &mut [u8]) -> bool {
    let mut found = false;
    for line in text.split_mut(|&c| c == b'\n') {
        let key = line.split(|&c| c == b'=' || c == b'#').next().unwrap_or(&[]);
        if key.trim_ascii() == b"try" {
            line.iter_mut().filter(|c| **c != b'\r').for_each(|c| *c = b' ');
            found = true;
        }
    }
    found
}

/// The most each file may be, so a corrupt size cannot ask for all memory.
pub const MAX_HANDOFF: usize = 4096;
pub const MAX_KERNEL: u64 = 256 << 20;
pub const MAX_INITRAMFS: u64 = 1 << 30;
/// Linux's `COMMAND_LINE_SIZE` on x86 is 2048 with its NUL; arm64's is larger.
pub const MAX_CMDLINE: usize = 2047;

/// PE machine types (`IMAGE_FILE_MACHINE_*`).
pub const MACHINE_X86_64: u16 = 0x8664;
pub const MACHINE_AARCH64: u16 = 0xaa64;
/// `IMAGE_SUBSYSTEM_EFI_APPLICATION`: what an EFI-stub kernel is.
pub const SUBSYSTEM_EFI_APPLICATION: u16 = 10;

/// One pinned file: its SHA-256 and size.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Pin {
    pub sha256: [u8; 32],
    pub bytes: u64,
}

/// The parsed `\storm\handoff`.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Manifest {
    pub kernel: Pin,
    pub initramfs: Pin,
    pub cmdline: Pin,
}

/// Why the handoff will not start.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Refusal {
    /// The manifest is not UTF-8, or a line has no `=`.
    ManifestUnreadable,
    /// `schema` is missing or not `1`.
    Schema,
    /// A key this schema does not know.
    UnknownKey,
    /// A key given twice.
    Repeated,
    /// `kernel`, `initramfs` or `cmdline` is missing.
    Missing(&'static str),
    /// A pin is not `<64 lowercase hex> <decimal bytes>`, or over its limit.
    BadPin(&'static str),
    /// A file is not the size its pin says.
    Size(&'static str),
    /// A file's SHA-256 is not its pin's.
    Digest(&'static str),
    /// The kernel is not a PE image (no `MZ`, no `PE\0\0`, no PE32+ header).
    NotPe,
    /// The kernel is a PE image for another machine.
    Machine(u16),
    /// The kernel is not an EFI application.
    Subsystem(u16),
    /// The initramfs starts with none of newc's `070701`, gzip's and zstd's
    /// magic.
    NotInitramfs,
    /// The command line is empty, too long, more than one line, or not
    /// printable ASCII.
    CmdlineText,
    /// The command line does not end with `rdinit=/init` as the one
    /// `rdinit=` that counts.
    Rdinit,
    /// Likewise `init=/sbin/init`.
    Init,
}

/// A refusal of a set's files, for the console.
pub struct Said(pub Set, pub Refusal);

impl core::fmt::Display for Said {
    fn fmt(&self, f: &mut core::fmt::Formatter<'_>) -> core::fmt::Result {
        let d = self.0.efi_dir();
        match self.1 {
            Refusal::ManifestUnreadable => write!(f, "{d}\\handoff is not `key = value` lines of UTF-8"),
            Refusal::Schema => write!(f, "{d}\\handoff does not say `schema = 1`"),
            Refusal::UnknownKey => write!(f, "{d}\\handoff has a key schema 1 does not have"),
            Refusal::Repeated => write!(f, "{d}\\handoff gives a key twice"),
            Refusal::Missing(k) => write!(f, "{d}\\handoff pins no {k}"),
            Refusal::BadPin(k) => write!(f, "{d}\\handoff's {k} is not `<sha256> <bytes>` within its limit"),
            Refusal::Size(n) => write!(f, "{d}\\{n} is not the size {d}\\handoff pins"),
            Refusal::Digest(n) => write!(f, "{d}\\{n} does not match {d}\\handoff's sha256"),
            Refusal::NotPe => write!(f, "{d}\\kernel is not a PE/COFF image (no MZ, PE or PE32+ header)"),
            Refusal::Machine(m) => write!(f, "{d}\\kernel is PE machine {m:#06x}, not this firmware's"),
            Refusal::Subsystem(s) => write!(f, "{d}\\kernel is PE subsystem {s}, not an EFI application (10)"),
            Refusal::NotInitramfs => {
                write!(f, "{d}\\initramfs is not a newc cpio (070701), nor one packed with gzip or zstd")
            }
            Refusal::CmdlineText => {
                write!(f, "{d}\\cmdline is not one line of printable ASCII, 1 to {MAX_CMDLINE} bytes")
            }
            Refusal::Rdinit => write!(f, "{d}\\cmdline does not leave `rdinit=/init` as its rdinit="),
            Refusal::Init => write!(f, "{d}\\cmdline does not leave `init=/sbin/init` as its init="),
        }
    }
}

fn hex32(s: &str) -> Option<[u8; 32]> {
    let b = s.as_bytes();
    if b.len() != 64 {
        return None;
    }
    let mut out = [0u8; 32];
    for (i, o) in out.iter_mut().enumerate() {
        let n = |c: u8| match c {
            b'0'..=b'9' => Some(c - b'0'),
            b'a'..=b'f' => Some(c - b'a' + 10),
            _ => None,
        };
        *o = (n(b[2 * i])? << 4) | n(b[2 * i + 1])?;
    }
    Some(out)
}

fn pin(v: &str, key: &'static str, max: u64) -> Result<Pin, Refusal> {
    let mut it = v.split_ascii_whitespace();
    let (Some(h), Some(n), None) = (it.next(), it.next(), it.next()) else {
        return Err(Refusal::BadPin(key));
    };
    let sha256 = hex32(h).ok_or(Refusal::BadPin(key))?;
    if n.is_empty() || n.len() > 12 || !n.bytes().all(|c| c.is_ascii_digit()) {
        return Err(Refusal::BadPin(key));
    }
    let bytes: u64 = n.parse().map_err(|_| Refusal::BadPin(key))?;
    if bytes == 0 || bytes > max {
        return Err(Refusal::BadPin(key));
    }
    Ok(Pin { sha256, bytes })
}

/// Parse `\storm\handoff`.
pub fn parse(text: &[u8]) -> Result<Manifest, Refusal> {
    let text = core::str::from_utf8(text).map_err(|_| Refusal::ManifestUnreadable)?;
    let (mut schema, mut kernel, mut initramfs, mut cmdline) = (None, None, None, None);
    for line in text.lines() {
        let line = line.split('#').next().unwrap_or("").trim();
        if line.is_empty() {
            continue;
        }
        let (k, v) = line.split_once('=').ok_or(Refusal::ManifestUnreadable)?;
        let (k, v) = (k.trim(), v.trim());
        let slot_was_set = match k {
            "schema" => schema.replace(v).is_some(),
            "kernel" => kernel.replace(pin(v, "kernel", MAX_KERNEL)?).is_some(),
            "initramfs" => initramfs.replace(pin(v, "initramfs", MAX_INITRAMFS)?).is_some(),
            "cmdline" => cmdline.replace(pin(v, "cmdline", MAX_CMDLINE as u64 + 2)?).is_some(),
            _ => return Err(Refusal::UnknownKey),
        };
        if slot_was_set {
            return Err(Refusal::Repeated);
        }
    }
    if schema != Some("1") {
        return Err(Refusal::Schema);
    }
    Ok(Manifest {
        kernel: kernel.ok_or(Refusal::Missing("kernel"))?,
        initramfs: initramfs.ok_or(Refusal::Missing("initramfs"))?,
        cmdline: cmdline.ok_or(Refusal::Missing("cmdline"))?,
    })
}

/// A file read whole against its pin; `digest` is its SHA-256.
pub fn check(pin: &Pin, name: &'static str, len: usize, digest: &[u8; 32]) -> Result<(), Refusal> {
    if len as u64 != pin.bytes {
        return Err(Refusal::Size(name));
    }
    if *digest != pin.sha256 {
        return Err(Refusal::Digest(name));
    }
    Ok(())
}

fn u16_at(b: &[u8], at: usize) -> Option<u16> {
    Some(u16::from_le_bytes([*b.get(at)?, *b.get(at + 1)?]))
}

/// The kernel: a PE32+ EFI application for `machine`.
pub fn check_kernel(b: &[u8], machine: u16) -> Result<(), Refusal> {
    if b.get(..2) != Some(b"MZ") {
        return Err(Refusal::NotPe);
    }
    let pe = u32::from_le_bytes(b.get(60..64).ok_or(Refusal::NotPe)?.try_into().map_err(|_| Refusal::NotPe)?) as usize;
    if b.get(pe..pe + 4) != Some(b"PE\0\0") {
        return Err(Refusal::NotPe);
    }
    let m = u16_at(b, pe + 4).ok_or(Refusal::NotPe)?;
    // The optional header follows the 20-byte COFF header; PE32+ is 0x20b,
    // and its Subsystem field is at offset 68.
    let opt = pe + 24;
    if u16_at(b, opt) != Some(0x20b) {
        return Err(Refusal::NotPe);
    }
    if m != machine {
        return Err(Refusal::Machine(m));
    }
    let s = u16_at(b, opt + 68).ok_or(Refusal::NotPe)?;
    if s != SUBSYSTEM_EFI_APPLICATION {
        return Err(Refusal::Subsystem(s));
    }
    Ok(())
}

/// How an initramfs is packed, by its first bytes: a plain newc archive, or
/// gzip or zstd, which Linux and StormKernel (stormkernel#466) both unpack.
/// What is inside a packed one is the kernel's to judge.
pub fn check_initramfs(b: &[u8]) -> Result<&'static str, Refusal> {
    if b.starts_with(b"070701") {
        Ok("newc")
    } else if b.starts_with(&[0x1f, 0x8b]) {
        Ok("gzip")
    } else if b.starts_with(&[0x28, 0xb5, 0x2f, 0xfd]) {
        Ok("zstd")
    } else {
        Err(Refusal::NotInitramfs)
    }
}

/// The command line handed to the kernel: the file less one trailing `\n`
/// (or `\r\n`), checked as above.
pub fn cmdline(b: &[u8]) -> Result<&str, Refusal> {
    let b = b.strip_suffix(b"\n").map(|b| b.strip_suffix(b"\r").unwrap_or(b)).unwrap_or(b);
    if b.is_empty() || b.len() > MAX_CMDLINE || !b.iter().all(|&c| (0x20..0x7f).contains(&c)) {
        return Err(Refusal::CmdlineText);
    }
    let s = core::str::from_utf8(b).map_err(|_| Refusal::CmdlineText)?;
    // The kernel takes the last of a repeated parameter; so must this check.
    let last = |key: &str| s.split(' ').filter(|t| t.starts_with(key)).last();
    if last("rdinit=") != Some("rdinit=/init") {
        return Err(Refusal::Rdinit);
    }
    if last("init=") != Some("init=/sbin/init") {
        return Err(Refusal::Init);
    }
    Ok(s)
}

/// The command line as `EFI_LOADED_IMAGE_PROTOCOL.LoadOptions`: UCS-2 with a
/// NUL, which the EFI stub converts back. `out` must hold `s.len() + 1`;
/// returns the number of `u16`s written, NUL included. ASCII only (checked
/// by `cmdline`), so each byte is one code unit.
pub fn load_options(s: &str, out: &mut [u16]) -> Option<usize> {
    if out.len() < s.len() + 1 || !s.is_ascii() {
        return None;
    }
    for (o, c) in out.iter_mut().zip(s.bytes()) {
        *o = c as u16;
    }
    out[s.len()] = 0;
    Some(s.len() + 1)
}

/// The Linux initrd media device path (`LINUX_EFI_INITRD_MEDIA_GUID`,
/// 5568e427-68fc-4f3d-ac74-ca555231cc68): a vendor media node and the end
/// node. The EFI stub locates the LoadFile2 on the handle that carries this
/// path and asks it for the initramfs.
pub const INITRD_MEDIA_PATH: [u8; 24] = [
    0x04, 0x03, 0x14, 0x00, // media, vendor, 20 bytes
    0x27, 0xe4, 0x68, 0x55, 0xfc, 0x68, 0x3d, 0x4f, 0xac, 0x74, 0xca, 0x55, 0x52, 0x31, 0xcc, 0x68,
    0x7f, 0xff, 0x04, 0x00, // end of the whole path
];

/// Lowercase hex of a digest's first `n` bytes, for the console.
pub fn short_hex(d: &[u8; 32], n: usize, out: &mut [u8; 64]) -> usize {
    const H: &[u8; 16] = b"0123456789abcdef";
    let n = n.min(32);
    for (i, b) in d[..n].iter().enumerate() {
        out[2 * i] = H[(b >> 4) as usize];
        out[2 * i + 1] = H[(b & 15) as usize];
    }
    2 * n
}

#[cfg(test)]
mod tests {
    use super::*;

    // SHA-256("abc"), FIPS 180-2.
    const ABC: &str = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad";

    fn manifest(k: &str, i: &str, c: &str) -> String {
        format!("# written by the assembler\nschema = 1\nkernel = {k}\ninitramfs = {i}\ncmdline = {c}\n")
    }

    #[test]
    fn a_whole_manifest_parses() {
        let m = parse(manifest(&format!("{ABC} 3"), &format!("{ABC}  1024"), &format!("{ABC} 80")).as_bytes()).unwrap();
        assert_eq!(m.kernel.bytes, 3);
        assert_eq!(m.initramfs.bytes, 1024);
        assert_eq!(m.cmdline.bytes, 80);
        assert_eq!(m.kernel.sha256[0], 0xba);
        assert_eq!(m.kernel.sha256[31], 0xad);
        let mut h = [0u8; 64];
        let n = short_hex(&m.kernel.sha256, 4, &mut h);
        assert_eq!(&h[..n], b"ba7816bf");
    }

    #[test]
    fn a_manifest_is_refused_for_anything_out_of_place() {
        let ok = format!("{ABC} 3");
        let p = |s: String| parse(s.as_bytes());
        assert_eq!(p(manifest(&ok, &ok, &ok).replace("schema = 1", "schema = 2")), Err(Refusal::Schema));
        assert_eq!(p(manifest(&ok, &ok, &ok).replace("schema = 1\n", "")), Err(Refusal::Schema));
        assert_eq!(p(manifest(&ok, &ok, &ok) + "root = PARTUUID=x\n"), Err(Refusal::UnknownKey));
        assert_eq!(p(manifest(&ok, &ok, &ok) + &format!("kernel = {ok}\n")), Err(Refusal::Repeated));
        assert_eq!(p(manifest(&ok, &ok, &ok).replace(&format!("cmdline = {ok}\n"), "")), Err(Refusal::Missing("cmdline")));
        assert_eq!(p(manifest(&ok, &ok, &ok) + "a line\n"), Err(Refusal::ManifestUnreadable));
        assert_eq!(parse(&[0xff, 0xfe]), Err(Refusal::ManifestUnreadable));
        for bad in [
            ABC.to_string(),                                   // no size
            format!("{} 3", ABC.to_uppercase()),               // not lowercase
            format!("{} 3", &ABC[..62]),                       // short digest
            format!("{ABC} 0"),                                // empty file
            format!("{ABC} -3"),                               // not a size
            format!("{ABC} 3 extra"),                          // a third field
            format!("{ABC} {}", MAX_KERNEL + 1),               // over the limit
        ] {
            assert_eq!(p(manifest(&bad, &ok, &ok)), Err(Refusal::BadPin("kernel")), "{bad}");
        }
    }

    #[test]
    fn files_must_match_their_pins() {
        let pin = parse(manifest(&format!("{ABC} 3"), &format!("{ABC} 3"), &format!("{ABC} 3")).as_bytes()).unwrap().kernel;
        let abc = hex32(ABC).unwrap();
        assert_eq!(check(&pin, KERNEL, 3, &abc), Ok(()));
        assert_eq!(check(&pin, KERNEL, 4, &abc), Err(Refusal::Size(KERNEL)));
        let mut other = abc;
        other[5] ^= 1;
        assert_eq!(check(&pin, KERNEL, 3, &other), Err(Refusal::Digest(KERNEL)));
        let said = |s, r| format!("{}", Said(s, r));
        assert_eq!(said(Set::Storm, Refusal::Digest(KERNEL)), "\\storm\\kernel does not match \\storm\\handoff's sha256");
        assert_eq!(
            said(Set::Next, Refusal::Size(INITRAMFS)),
            "\\storm\\next\\initramfs is not the size \\storm\\next\\handoff pins"
        );
    }

    /// The smallest PE32+ header the check reads.
    fn pe(machine: u16, magic: u16, subsystem: u16) -> Vec<u8> {
        let mut b = vec![0u8; 0x200];
        b[..2].copy_from_slice(b"MZ");
        b[60..64].copy_from_slice(&0x80u32.to_le_bytes());
        b[0x80..0x84].copy_from_slice(b"PE\0\0");
        b[0x84..0x86].copy_from_slice(&machine.to_le_bytes());
        b[0x98..0x9a].copy_from_slice(&magic.to_le_bytes());
        b[0x98 + 68..0x98 + 70].copy_from_slice(&subsystem.to_le_bytes());
        b
    }

    #[test]
    fn the_kernel_is_an_efi_application_for_this_machine() {
        assert_eq!(check_kernel(&pe(MACHINE_X86_64, 0x20b, 10), MACHINE_X86_64), Ok(()));
        assert_eq!(check_kernel(&pe(MACHINE_AARCH64, 0x20b, 10), MACHINE_AARCH64), Ok(()));
        assert_eq!(check_kernel(&pe(MACHINE_AARCH64, 0x20b, 10), MACHINE_X86_64), Err(Refusal::Machine(MACHINE_AARCH64)));
        assert_eq!(check_kernel(&pe(MACHINE_X86_64, 0x20b, 3), MACHINE_X86_64), Err(Refusal::Subsystem(3)));
        assert_eq!(check_kernel(&pe(MACHINE_X86_64, 0x10b, 10), MACHINE_X86_64), Err(Refusal::NotPe));
        // An ELF vmlinux is not an EFI-stub kernel.
        assert_eq!(check_kernel(b"\x7fELF\x02\x01\x01", MACHINE_X86_64), Err(Refusal::NotPe));
        let mut short = pe(MACHINE_X86_64, 0x20b, 10);
        short.truncate(0x90);
        assert_eq!(check_kernel(&short, MACHINE_X86_64), Err(Refusal::NotPe));
        let mut far = pe(MACHINE_X86_64, 0x20b, 10);
        far[60..64].copy_from_slice(&u32::MAX.to_le_bytes());
        assert_eq!(check_kernel(&far, MACHINE_X86_64), Err(Refusal::NotPe));
    }

    #[test]
    fn the_initramfs_is_newc_gzip_or_zstd() {
        assert_eq!(check_initramfs(b"07070100000001"), Ok("newc"));
        assert_eq!(check_initramfs(&[0x1f, 0x8b, 8]), Ok("gzip"));
        assert_eq!(check_initramfs(&[0x28, 0xb5, 0x2f, 0xfd, 0]), Ok("zstd"));
        assert_eq!(check_initramfs(b"070707"), Err(Refusal::NotInitramfs)); // odc
        assert_eq!(check_initramfs(&[0xfd, b'7', b'z', b'X', b'Z', 0]), Err(Refusal::NotInitramfs)); // xz
        assert_eq!(check_initramfs(&[0x28, 0xb5, 0x2f]), Err(Refusal::NotInitramfs));
        assert_eq!(check_initramfs(b""), Err(Refusal::NotInitramfs));
    }

    #[test]
    fn select_names_the_good_set_and_the_trial() {
        let p = |s: &str| parse_select(s.as_bytes());
        let sel = |good, trial| Ok(Select { good, trial });
        assert_eq!(p("schema = 1\ngood = storm\n"), sel(Set::Storm, None));
        assert_eq!(p("schema=1\r\ngood=storm/next\r\n"), sel(Set::Next, None));
        assert_eq!(p("# x\nschema = 1\ngood = storm\ntry = storm/next # new\n"), sel(Set::Storm, Some(Set::Next)));
        assert_eq!(p("try = storm\ngood = storm/next\nschema = 1"), sel(Set::Next, Some(Set::Storm)));
        // Padded to the whole sector, as userspace is told to write it.
        assert_eq!(p(&format!("{:\n<512}", "schema = 1\ngood = storm/next\n")), sel(Set::Next, None));
        // Trying the good set is no trial.
        assert_eq!(p("schema = 1\ngood = storm\ntry = storm\n"), sel(Set::Storm, None));
        for bad in [
            "",
            "good = storm\n",
            "schema = 2\ngood = storm\n",
            "schema = 1\ntry = storm/next\n",
            "schema = 1\ngood = storm/\n",
            "schema = 1\ngood = next\n",
            "schema = 1\ngood = storm\ntry =\n",
            "schema = 1\ngood = storm\ngood = storm/next\n",
            "schema = 1\ngood = storm\ntries = 1\n",
            "schema = 1\ngood\n",
        ] {
            assert!(p(bad).is_err(), "{bad:?}");
        }
        assert!(parse_select(&[0xff; 4]).is_err());
        assert!(p(&format!("schema = 1\ngood = storm\n#{}", "x".repeat(MAX_SELECT))).is_err());
    }

    #[test]
    fn a_trial_is_first_only_once_it_is_recorded() {
        let s = Select { good: Set::Storm, trial: Some(Set::Next) };
        assert_eq!(s.order(true), [Set::Next, Set::Storm]);
        assert_eq!(s.order(false), [Set::Storm, Set::Next]);
        let s = Select { good: Set::Next, trial: None };
        assert_eq!(s.order(true), [Set::Next, Set::Storm]);
        assert_eq!(s.order(false), [Set::Next, Set::Storm]);
    }

    #[test]
    fn the_try_line_goes_and_the_file_keeps_its_size() {
        for (text, good) in [
            ("schema = 1\ngood = storm\ntry = storm/next\n", Set::Storm),
            ("schema = 1\r\ntry=storm # once\r\ngood = storm/next\r\n", Set::Next),
            ("  try = storm/next\nschema = 1\n# try = this\ngood = storm", Set::Storm),
            ("schema = 1\ngood = storm\ntry = storm/next", Set::Storm),
        ] {
            let mut b = text.as_bytes().to_vec();
            assert!(blank_try(&mut b), "{text:?}");
            assert_eq!(b.len(), text.len());
            assert_eq!(parse_select(&b), Ok(Select { good, trial: None }), "{text:?}");
            let left = b.clone();
            assert!(!blank_try(&mut b));
            assert_eq!(b, left);
        }
        let mut b = b"schema = 1\ngood = storm # try = no\n".to_vec();
        assert!(!blank_try(&mut b));
    }

    #[test]
    fn the_set_s_word_fits_the_command_line() {
        assert_eq!(Set::Storm.word(), " lite.set=storm");
        assert_eq!(Set::Next.word(), " lite.set=storm/next");
        for s in [Set::Storm, Set::Next] {
            assert_eq!(s.word(), format!(" lite.set={}", s.dir()));
            assert_eq!(s.efi_dir(), format!("\\{}", s.dir().replace('/', "\\")));
            let room = MAX_CMDLINE - s.word().len();
            assert!(s.word_fits(&"x".repeat(room)));
            assert!(!s.word_fits(&"x".repeat(room + 1)));
        }
    }

    #[test]
    fn the_cmdline_goes_through_exactly_and_names_storminit() {
        let lite = "root=PARTUUID=0bd1f2d4-6a1c-4c7e-9a0b-7b5c3a2f1e11 rw rdinit=/init init=/sbin/init";
        assert_eq!(cmdline(format!("{lite}\n").as_bytes()), Ok(lite));
        assert_eq!(cmdline(format!("{lite}\r\n").as_bytes()), Ok(lite));
        assert_eq!(cmdline(lite.as_bytes()), Ok(lite));
        // Spacing and order are the file's own.
        let spaced = "console=ttyS0  rdinit=/init init=/sbin/init quiet";
        assert_eq!(cmdline(spaced.as_bytes()), Ok(spaced));
        assert_eq!(cmdline(b"root=/dev/vda rw init=/sbin/init"), Err(Refusal::Rdinit));
        assert_eq!(cmdline(b"rdinit=/init root=/dev/vda"), Err(Refusal::Init));
        assert_eq!(cmdline(b"rdinit=/init init=/sbin/init rdinit=/bin/sh"), Err(Refusal::Rdinit));
        assert_eq!(cmdline(b"rdinit=/init init=/sbin/init init=/bin/sh"), Err(Refusal::Init));
        assert_eq!(cmdline(b"rdinit=/init init=/sbin/init.old"), Err(Refusal::Init));
        assert_eq!(cmdline(b"rdinit=/init\ninit=/sbin/init"), Err(Refusal::CmdlineText));
        assert_eq!(cmdline(b"rdinit=/init init=/sbin/init\n\n"), Err(Refusal::CmdlineText));
        assert_eq!(cmdline(b"\n"), Err(Refusal::CmdlineText));
        assert_eq!(cmdline("rdinit=/init init=/sbin/init \u{e9}".as_bytes()), Err(Refusal::CmdlineText));
        let long = format!("rdinit=/init init=/sbin/init {}", "x".repeat(MAX_CMDLINE));
        assert_eq!(cmdline(long.as_bytes()), Err(Refusal::CmdlineText));
    }

    #[test]
    fn load_options_are_ucs2_with_a_nul() {
        let mut out = [0xffffu16; 8];
        assert_eq!(load_options("a=1 b", &mut out), Some(6));
        assert_eq!(&out[..6], &[b'a' as u16, b'=' as u16, b'1' as u16, b' ' as u16, b'b' as u16, 0]);
        assert_eq!(load_options("12345678", &mut out), None);
    }

    #[test]
    fn the_initrd_path_is_linux_s() {
        // 5568e427-68fc-4f3d-ac74-ca555231cc68, the GUID's first three
        // fields little-endian, as include/linux/efi.h has it.
        let g = &INITRD_MEDIA_PATH[4..20];
        assert_eq!(u32::from_le_bytes(g[..4].try_into().unwrap()), 0x5568e427);
        assert_eq!(u16::from_le_bytes(g[4..6].try_into().unwrap()), 0x68fc);
        assert_eq!(u16::from_le_bytes(g[6..8].try_into().unwrap()), 0x4f3d);
        assert_eq!(&g[8..], &[0xac, 0x74, 0xca, 0x55, 0x52, 0x31, 0xcc, 0x68]);
        assert_eq!(u16::from_le_bytes([INITRD_MEDIA_PATH[2], INITRD_MEDIA_PATH[3]]), 20);
        assert_eq!(&INITRD_MEDIA_PATH[20..], &[0x7f, 0xff, 0x04, 0x00]);
    }
}
