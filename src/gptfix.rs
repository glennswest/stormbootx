//! A stick's GPT moved to the stick's end (#179): the disk image is 135,168
//! sectors, written raw onto a 31 GB stick, so its backup header sits at the
//! image's last sector and the kernel says `Alternate GPT header not at the
//! end of the disk` on every boot. `stormbootx-stick` puts the backup
//! entries and header at the device's end, points the primary at them and
//! grows the protective MBR's 0xEE entry, as `sgdisk -e` does. The usable
//! range and every partition stay as they are.
//!
//! Core only, the CRC included, so it is tested on the host
//! (`rustc --edition 2021 --test src/gptfix.rs`) on images `sfdisk` makes.
//! The caller does the I/O, in this order: the new entries and backup
//! header at the end, flushed, then the primary header, then the MBR. A
//! write cut short leaves the old primary naming the old backup, which is
//! still whole: the GPT is never left without a good header.

/// `EFI PART`.
pub const SIGNATURE: &[u8; 8] = b"EFI PART";

/// Where the backup goes, from the primary header (#179).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Plan {
    /// The backup header's LBA now (the image's end).
    pub old_backup: u64,
    /// The device's last LBA: the new backup header.
    pub last_lba: u64,
    /// The primary's partition entries: where they are read from.
    pub entries_lba: u64,
    /// How many blocks the entries take.
    pub entry_blocks: u64,
    /// Where the backup's entries go: just before the new backup header.
    pub new_entries_lba: u64,
}

/// Why a GPT is left alone.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Refusal {
    NotGpt,
    BadHeader(&'static str),
    BadEntries,
    /// The device is smaller than the GPT says: not a stick this image was
    /// written to, or something else. Never shrink.
    Smaller,
    /// The partitions reach into where the backup entries would go.
    NoRoom,
}

impl Refusal {
    pub fn describe(&self) -> &'static str {
        match self {
            Refusal::NotGpt => "no GPT signature at LBA 1",
            Refusal::BadHeader(why) => why,
            Refusal::BadEntries => "the partition entries do not match the header's CRC",
            Refusal::Smaller => "the GPT says the disk is larger than the device",
            Refusal::NoRoom => "the partitions reach into the device's last blocks",
        }
    }
}

fn u32_at(b: &[u8], at: usize) -> u32 {
    u32::from_le_bytes([b[at], b[at + 1], b[at + 2], b[at + 3]])
}

fn u64_at(b: &[u8], at: usize) -> u64 {
    let mut a = [0u8; 8];
    a.copy_from_slice(&b[at..at + 8]);
    u64::from_le_bytes(a)
}

fn put_u32(b: &mut [u8], at: usize, v: u32) {
    b[at..at + 4].copy_from_slice(&v.to_le_bytes());
}

fn put_u64(b: &mut [u8], at: usize, v: u64) {
    b[at..at + 8].copy_from_slice(&v.to_le_bytes());
}

/// CRC-32 (IEEE 802.3, reflected, as the GPT uses).
pub fn crc32(data: &[u8]) -> u32 {
    let mut c = !0u32;
    for &b in data {
        c ^= b as u32;
        for _ in 0..8 {
            c = if c & 1 != 0 { (c >> 1) ^ 0xEDB8_8320 } else { c >> 1 };
        }
    }
    !c
}

fn header_size(hdr: &[u8]) -> Result<usize, Refusal> {
    if hdr.len() < 92 || &hdr[0..8] != SIGNATURE {
        return Err(Refusal::NotGpt);
    }
    let size = u32_at(hdr, 12) as usize;
    if size < 92 || size > hdr.len() {
        return Err(Refusal::BadHeader("the header size is out of range"));
    }
    Ok(size)
}

fn header_crc(hdr: &[u8], size: usize) -> u32 {
    // The CRC over the header with its own CRC field taken as zero.
    let mut c = !0u32;
    for (i, &b) in hdr[..size].iter().enumerate() {
        let b = if (16..20).contains(&i) { 0 } else { b };
        c ^= b as u32;
        for _ in 0..8 {
            c = if c & 1 != 0 { (c >> 1) ^ 0xEDB8_8320 } else { c >> 1 };
        }
    }
    !c
}

fn seal(hdr: &mut [u8], size: usize) {
    let c = header_crc(hdr, size);
    put_u32(hdr, 16, c);
}

/// Read the primary header (`hdr`, the whole LBA 1 block) against a device
/// of `last_lba + 1` blocks of `block` bytes. `Ok(None)`: the backup is at
/// the end already, nothing to do.
pub fn plan(hdr: &[u8], block: u64, last_lba: u64) -> Result<Option<Plan>, Refusal> {
    let size = header_size(hdr)?;
    if u32_at(hdr, 16) != header_crc(hdr, size) {
        return Err(Refusal::BadHeader("the header's CRC does not match"));
    }
    if u64_at(hdr, 24) != 1 {
        return Err(Refusal::BadHeader("the primary header does not say it is at LBA 1"));
    }
    let old_backup = u64_at(hdr, 32);
    let last_usable = u64_at(hdr, 48);
    let entries_lba = u64_at(hdr, 72);
    let count = u32_at(hdr, 80) as u64;
    let esize = u32_at(hdr, 84) as u64;
    if esize < 128 || esize % 8 != 0 || count == 0 || count > 1024 || block < 512 {
        return Err(Refusal::BadHeader("the entry count or size is out of range"));
    }
    if old_backup == last_lba {
        return Ok(None);
    }
    if old_backup > last_lba || last_usable >= old_backup {
        return Err(Refusal::Smaller);
    }
    let entry_blocks = (count * esize).div_ceil(block);
    let new_entries_lba = last_lba - entry_blocks;
    if last_usable >= new_entries_lba || entries_lba < 2 || entries_lba + entry_blocks > old_backup {
        return Err(Refusal::NoRoom);
    }
    Ok(Some(Plan { old_backup, last_lba, entries_lba, entry_blocks, new_entries_lba }))
}

/// Whether `entries` (the `entry_blocks` read at `entries_lba`) match the
/// header's entries CRC. Checked before anything is written.
pub fn entries_ok(hdr: &[u8], entries: &[u8]) -> bool {
    let n = (u32_at(hdr, 80) as usize).saturating_mul(u32_at(hdr, 84) as usize);
    n <= entries.len() && crc32(&entries[..n]) == u32_at(hdr, 88)
}

/// The new primary header, in place: its backup at the device's end.
pub fn primary(hdr: &mut [u8], p: &Plan) {
    let size = u32_at(hdr, 12) as usize;
    put_u64(hdr, 32, p.last_lba);
    seal(hdr, size);
}

/// The backup header, made in place from a copy of the primary (old or
/// new): at the end, naming LBA 1 as its alternate and its own entries.
pub fn backup(hdr: &mut [u8], p: &Plan) {
    let size = u32_at(hdr, 12) as usize;
    put_u64(hdr, 24, p.last_lba);
    put_u64(hdr, 32, 1);
    put_u64(hdr, 72, p.new_entries_lba);
    seal(hdr, size);
}

/// The protective MBR (LBA 0) grown to the device, in place, when its first
/// entry is the 0xEE one starting at LBA 1. `false`: left alone (a hybrid
/// MBR or none).
pub fn pmbr(mbr: &mut [u8], last_lba: u64) -> bool {
    if mbr.len() < 512 || mbr[510] != 0x55 || mbr[511] != 0xAA || mbr[446 + 4] != 0xEE || u32_at(mbr, 446 + 8) != 1 {
        return false;
    }
    put_u32(mbr, 446 + 12, last_lba.min(0xFFFF_FFFF) as u32);
    true
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;
    use std::io::{Read, Seek, SeekFrom, Write};
    use std::process::Command;

    const BS: u64 = 512;

    fn read_at(f: &mut fs::File, lba: u64, blocks: u64) -> Vec<u8> {
        let mut b = vec![0u8; (blocks * BS) as usize];
        f.seek(SeekFrom::Start(lba * BS)).unwrap();
        f.read_exact(&mut b).unwrap();
        b
    }

    fn write_at(f: &mut fs::File, lba: u64, b: &[u8]) {
        f.seek(SeekFrom::Start(lba * BS)).unwrap();
        f.write_all(b).unwrap();
    }

    /// What stormbootx-stick does, on a file.
    fn fix(path: &str) -> Result<Option<Plan>, Refusal> {
        let mut f = fs::OpenOptions::new().read(true).write(true).open(path).unwrap();
        let last = f.metadata().unwrap().len() / BS - 1;
        let mut hdr = read_at(&mut f, 1, 1);
        let Some(p) = plan(&hdr, BS, last)? else { return Ok(None) };
        let entries = read_at(&mut f, p.entries_lba, p.entry_blocks);
        if !entries_ok(&hdr, &entries) {
            return Err(Refusal::BadEntries);
        }
        primary(&mut hdr, &p);
        let mut b = hdr.clone();
        backup(&mut b, &p);
        write_at(&mut f, p.new_entries_lba, &entries);
        write_at(&mut f, p.last_lba, &b);
        write_at(&mut f, 1, &hdr);
        let mut mbr = read_at(&mut f, 0, 1);
        assert!(pmbr(&mut mbr, last));
        write_at(&mut f, 0, &mbr);
        Ok(Some(p))
    }

    /// The stick's layout: a 66 MiB image, one ESP, then the file grown as a
    /// bigger stick is (`dd` of the image onto it).
    fn image(dir: &str, grow_to: u64) -> String {
        let _ = fs::create_dir_all(dir);
        let path = format!("{dir}/stick.img");
        let f = fs::File::create(&path).unwrap();
        f.set_len(135_168 * BS).unwrap();
        drop(f);
        let mut c = Command::new("sfdisk")
            .args(["--quiet", "--label", "gpt", &path])
            .stdin(std::process::Stdio::piped())
            .spawn()
            .expect("sfdisk on PATH");
        c.stdin
            .take()
            .unwrap()
            .write_all(b"start=2048, size=131072, type=C12A7328-F81F-11D2-BA4B-00A0C93EC93B\n")
            .unwrap();
        assert!(c.wait().unwrap().success());
        fs::OpenOptions::new().write(true).open(&path).unwrap().set_len(grow_to * BS).unwrap();
        path
    }

    fn sfdisk(args: &[&str], path: &str) -> String {
        let o = Command::new("sfdisk").args(args).arg(path).output().unwrap();
        String::from_utf8_lossy(&o.stdout).into_owned() + &String::from_utf8_lossy(&o.stderr)
    }

    #[test]
    fn crc32_is_ieee() {
        assert_eq!(crc32(b"123456789"), 0xCBF4_3926);
        assert_eq!(crc32(b""), 0);
    }

    #[test]
    fn a_stick_bigger_than_its_image_gets_its_backup_at_the_end() {
        let dir = std::env::temp_dir().join(format!("gptfix-big-{}", std::process::id()));
        let path = image(dir.to_str().unwrap(), 400_000);
        let before = sfdisk(&["--verify"], &path);
        assert!(before.contains("not on the end") && before.contains("135167"), "sfdisk saw nothing wrong first: {before}");
        let dump = sfdisk(&["--dump"], &path);

        let p = fix(&path).unwrap().expect("a plan");
        assert_eq!((p.old_backup, p.last_lba, p.entries_lba, p.entry_blocks), (135_167, 399_999, 2, 32));
        assert_eq!(p.new_entries_lba, 399_967);

        let after = sfdisk(&["--verify"], &path);
        assert!(after.contains("No errors detected") && !after.contains("135167") && !after.contains("not on the end"), "{after}");
        // The partitions are the same, start and size and type and GUIDs;
        // only the header's last-lba line may differ.
        let keep = |d: &str| d.lines().filter(|l| l.contains("start=")).map(String::from).collect::<Vec<_>>();
        assert_eq!(keep(&dump), keep(&sfdisk(&["--dump"], &path)));

        // Done once: the second run has nothing to do.
        assert_eq!(fix(&path), Ok(None));
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn an_image_already_the_device_size_is_left_alone() {
        let dir = std::env::temp_dir().join(format!("gptfix-same-{}", std::process::id()));
        let path = image(dir.to_str().unwrap(), 135_168);
        let before = fs::read(&path).unwrap();
        assert_eq!(fix(&path), Ok(None));
        assert_eq!(before, fs::read(&path).unwrap());
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn refusals_write_nothing() {
        let dir = std::env::temp_dir().join(format!("gptfix-bad-{}", std::process::id()));
        let path = image(dir.to_str().unwrap(), 400_000);
        let mut f = fs::OpenOptions::new().read(true).write(true).open(&path).unwrap();
        let hdr = read_at(&mut f, 1, 1);

        // A device smaller than the GPT says.
        assert_eq!(plan(&hdr, BS, 100_000), Err(Refusal::Smaller));
        // Not a GPT.
        assert_eq!(plan(&[0u8; 512], BS, 399_999), Err(Refusal::NotGpt));
        // A header byte changed under its CRC.
        let mut bad = hdr.clone();
        bad[40] ^= 1;
        assert!(matches!(plan(&bad, BS, 399_999), Err(Refusal::BadHeader(_))));
        // Entries that do not match their CRC.
        let p = plan(&hdr, BS, 399_999).unwrap().unwrap();
        let mut e = read_at(&mut f, p.entries_lba, p.entry_blocks);
        assert!(entries_ok(&hdr, &e));
        e[200] ^= 1;
        assert!(!entries_ok(&hdr, &e));
        // A last usable LBA past the old backup: not this image's GPT.
        let mut wide = hdr.clone();
        put_u64(&mut wide, 48, 200_000);
        seal(&mut wide, 92);
        assert_eq!(plan(&wide, BS, 399_999), Err(Refusal::Smaller));
        // Entries that would run into the old backup: no room to read them.
        let mut room = hdr.clone();
        put_u64(&mut room, 72, 135_150);
        seal(&mut room, 92);
        assert_eq!(plan(&room, BS, 399_999), Err(Refusal::NoRoom));
        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn a_hybrid_mbr_is_left_alone() {
        let mut mbr = [0u8; 512];
        mbr[510] = 0x55;
        mbr[511] = 0xAA;
        mbr[446 + 4] = 0x0C;
        assert!(!pmbr(&mut mbr, 1000));
        mbr[446 + 4] = 0xEE;
        put_u32(&mut mbr, 446 + 8, 1);
        assert!(pmbr(&mut mbr, 1000));
        assert_eq!(u32_at(&mbr, 446 + 12), 1000);
        assert!(pmbr(&mut mbr, 1 << 40));
        assert_eq!(u32_at(&mbr, 446 + 12), 0xFFFF_FFFF);
    }
}
