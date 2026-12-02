//! Which UART the serial console is, for a line written after
//! ExitBootServices (#219), when no protocol may be called any more.
//!
//! The UEFI 2.8 `BEFORE_EXIT_BOOT_SERVICES` group is not signalled by older
//! firmware (C2NR0Q2's R230: its serial has the guard's arm line and then
//! stormuefi's, never `ExitBootServices called`), so on those machines the
//! serial said nothing about the handoff. `EXIT_BOOT_SERVICES` is signalled
//! by every firmware; a line written there goes to the UART itself, by port
//! I/O. The port is:
//!
//! 1. the ACPI SPCR table's, when it is in system I/O space (what the OS's
//!    console takes, and stormuefi's `SPCR names the UART at io 0x3f8`);
//! 2. else a serial device's `Acpi(PNP0501, UID)` node, UID 0..3 being the
//!    ISA COM ports 0x3f8, 0x2f8, 0x3e8, 0x2e8.
//!
//! Neither, and nothing is written. Core only, host-tested
//! (`rustc --edition 2021 --test src/spcr.rs`); memory is read through the
//! caller's `read`, so the tests hand it a map.

/// `read(address, buf)`: fill `buf` from physical memory at `address`.
pub type Read<'a> = &'a dyn Fn(u64, &mut [u8]) -> bool;

fn u32_at(b: &[u8], at: usize) -> u32 {
    u32::from_le_bytes([b[at], b[at + 1], b[at + 2], b[at + 3]])
}

fn u64_at(b: &[u8], at: usize) -> u64 {
    let mut a = [0u8; 8];
    a.copy_from_slice(&b[at..at + 8]);
    u64::from_le_bytes(a)
}

/// Tables looked at, at most: a real XSDT lists a few dozen.
const MAX_TABLES: usize = 256;

/// The SPCR's UART when it is an I/O port, from the ACPI RSDP at `rsdp`.
pub fn spcr_io_port(rsdp: u64, read: Read) -> Option<u16> {
    let mut r = [0u8; 36];
    if rsdp == 0 || !read(rsdp, &mut r[..20]) || &r[0..8] != b"RSD PTR " {
        return None;
    }
    // Revision 2 and later: the XSDT, 64-bit entries; before: the RSDT.
    let (root, wide) = if r[15] >= 2 && read(rsdp, &mut r) && u64_at(&r, 24) != 0 {
        (u64_at(&r, 24), true)
    } else {
        (u32_at(&r, 16) as u64, false)
    };
    let mut h = [0u8; 36];
    if root == 0 || !read(root, &mut h) || &h[0..4] != if wide { b"XSDT" } else { b"RSDT" } {
        return None;
    }
    let len = u32_at(&h, 4) as usize;
    let size = if wide { 8 } else { 4 };
    let n = (len.saturating_sub(36) / size).min(MAX_TABLES);
    for i in 0..n {
        let mut e = [0u8; 8];
        if !read(root + 36 + (i * size) as u64, &mut e[..size]) {
            return None;
        }
        let at = if wide { u64_at(&e, 0) } else { u32_at(&e, 0) as u64 };
        let mut t = [0u8; 52];
        if at == 0 || !read(at, &mut t[..4]) || &t[0..4] != b"SPCR" {
            continue;
        }
        // The Generic Address Structure at 40: space 1 is system I/O.
        if !read(at, &mut t) || u32_at(&t, 4) < 52 || t[40] != 1 {
            return None;
        }
        let port = u64_at(&t, 44);
        return (port != 0 && port <= 0xffff).then_some(port as u16);
    }
    None
}

/// `PNP0501` as an EISA ID: a 16550-compatible UART.
pub const PNP0501: u32 = 0x0501_41d0;
/// The ISA COM ports by ACPI UID.
pub const COM: [u16; 4] = [0x3f8, 0x2f8, 0x3e8, 0x2e8];

/// A device path's `Acpi(PNP0501, UID)` as a COM port: the raw path, its
/// nodes each `type, subtype, length (u16)`, up to the end node.
pub fn isa_uart_port(dp: &[u8]) -> Option<u16> {
    let mut at = 0;
    while at + 4 <= dp.len() {
        let (ty, sub) = (dp[at], dp[at + 1]);
        let len = u16::from_le_bytes([dp[at + 2], dp[at + 3]]) as usize;
        if ty == 0x7f || len < 4 || at + len > dp.len() {
            return None;
        }
        // ACPI device path (2), ACPI_DP (1): HID at 4, UID at 8.
        if ty == 2 && sub == 1 && len >= 12 && u32_at(dp, at + 4) == PNP0501 {
            return COM.get(u32_at(dp, at + 8) as usize).copied();
        }
        at += len;
    }
    None
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::collections::BTreeMap;

    /// Physical memory as a map of regions.
    struct Mem(BTreeMap<u64, Vec<u8>>);

    impl Mem {
        fn read(&self, addr: u64, buf: &mut [u8]) -> bool {
            for (&base, bytes) in &self.0 {
                if addr >= base && addr + buf.len() as u64 <= base + bytes.len() as u64 {
                    let o = (addr - base) as usize;
                    buf.copy_from_slice(&bytes[o..o + buf.len()]);
                    return true;
                }
            }
            false
        }
    }

    fn header(sig: &[u8; 4], len: usize) -> Vec<u8> {
        let mut t = vec![0u8; len];
        t[0..4].copy_from_slice(sig);
        t[4..8].copy_from_slice(&(len as u32).to_le_bytes());
        t
    }

    fn spcr(space: u8, addr: u64) -> Vec<u8> {
        let mut t = header(b"SPCR", 80);
        t[40] = space;
        t[41] = 8;
        t[44..52].copy_from_slice(&addr.to_le_bytes());
        t
    }

    /// RSDP rev 2 at 0x1000 → XSDT at 0x2000 → FACP, then `last` at 0x4000.
    fn machine(last: Vec<u8>) -> Mem {
        let mut rsdp = vec![0u8; 36];
        rsdp[0..8].copy_from_slice(b"RSD PTR ");
        rsdp[15] = 2;
        rsdp[24..32].copy_from_slice(&0x2000u64.to_le_bytes());
        let mut x = header(b"XSDT", 36 + 16);
        x[36..44].copy_from_slice(&0x3000u64.to_le_bytes());
        x[44..52].copy_from_slice(&0x4000u64.to_le_bytes());
        let mut m = BTreeMap::new();
        m.insert(0x1000, rsdp);
        m.insert(0x2000, x);
        m.insert(0x3000, header(b"FACP", 244));
        m.insert(0x4000, last);
        Mem(m)
    }

    #[test]
    fn the_spcr_names_an_io_port() {
        let m = machine(spcr(1, 0x3f8));
        assert_eq!(spcr_io_port(0x1000, &|a, b| m.read(a, b)), Some(0x3f8));
        let m = machine(spcr(1, 0x2f8));
        assert_eq!(spcr_io_port(0x1000, &|a, b| m.read(a, b)), Some(0x2f8));
    }

    #[test]
    fn a_memory_mapped_uart_or_no_spcr_is_none() {
        // A PL011 or an MMIO 16550: no port to write by `out`.
        let m = machine(spcr(0, 0x0900_0000));
        assert_eq!(spcr_io_port(0x1000, &|a, b| m.read(a, b)), None);
        let m = machine(header(b"APIC", 120));
        assert_eq!(spcr_io_port(0x1000, &|a, b| m.read(a, b)), None);
        let m = machine(spcr(1, 0x1_0000));
        assert_eq!(spcr_io_port(0x1000, &|a, b| m.read(a, b)), None);
        assert_eq!(spcr_io_port(0, &|_, _| false), None);
        // Not an RSDP.
        let mut bad = machine(spcr(1, 0x3f8));
        bad.0.get_mut(&0x1000).unwrap()[0] = b'X';
        assert_eq!(spcr_io_port(0x1000, &|a, b| bad.read(a, b)), None);
    }

    #[test]
    fn an_acpi_1_rsdp_goes_through_the_rsdt() {
        let mut rsdp = vec![0u8; 20];
        rsdp[0..8].copy_from_slice(b"RSD PTR ");
        rsdp[16..20].copy_from_slice(&0x2000u32.to_le_bytes());
        let mut r = header(b"RSDT", 36 + 4);
        r[36..40].copy_from_slice(&0x4000u32.to_le_bytes());
        let mut m = BTreeMap::new();
        m.insert(0x1000, rsdp);
        m.insert(0x2000, r);
        m.insert(0x4000, spcr(1, 0x3f8));
        let m = Mem(m);
        assert_eq!(spcr_io_port(0x1000, &|a, b| m.read(a, b)), Some(0x3f8));
    }

    fn node(ty: u8, sub: u8, body: &[u8]) -> Vec<u8> {
        let mut n = vec![ty, sub];
        n.extend_from_slice(&((4 + body.len()) as u16).to_le_bytes());
        n.extend_from_slice(body);
        n
    }

    fn acpi(hid: u32, uid: u32) -> Vec<u8> {
        let mut b = hid.to_le_bytes().to_vec();
        b.extend_from_slice(&uid.to_le_bytes());
        node(2, 1, &b)
    }

    #[test]
    fn a_pnp0501_node_is_its_com_port() {
        // PciRoot(0x0)/Pci(0x1F,0x0)/Serial(0x1)/Uart(115200,8,N,1): OVMF's
        // form, PciRoot being Acpi(PNP0A03,0).
        let mut dp = acpi(0x0a03_41d0, 0);
        dp.extend(node(1, 1, &[0, 0x1f]));
        dp.extend(acpi(PNP0501, 1));
        dp.extend(node(3, 14, &[0u8; 15]));
        dp.extend(node(0x7f, 0xff, &[]));
        assert_eq!(isa_uart_port(&dp), Some(0x2f8));
        let mut dp = acpi(PNP0501, 0);
        dp.extend(node(0x7f, 0xff, &[]));
        assert_eq!(isa_uart_port(&dp), Some(0x3f8));
    }

    #[test]
    fn no_uart_node_or_a_bad_path_is_none() {
        let mut dp = acpi(0x0a03_41d0, 0);
        dp.extend(node(0x7f, 0xff, &[]));
        assert_eq!(isa_uart_port(&dp), None);
        // UID beyond the four ISA ports: no guess.
        let mut dp = acpi(PNP0501, 4);
        dp.extend(node(0x7f, 0xff, &[]));
        assert_eq!(isa_uart_port(&dp), None);
        // A node length of 0 or past the buffer.
        assert_eq!(isa_uart_port(&[2, 1, 0, 0]), None);
        assert_eq!(isa_uart_port(&[2, 1, 40, 0, 0xd0, 0x41]), None);
    }
}
