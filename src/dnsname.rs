//! The machine's DNS name, from the network it booted on (#23).
//!
//! Machines are known to the engine by their DNS name (`server3`,
//! `stormblock1`; stormblock#199), not by an SMBIOS serial that seven
//! MicroCloud nodes share or a service tag nobody wants to type. The name comes
//! from the network the machine is on, in the owner's order:
//!
//! 1. **DHCP option 12** (host name) from the lease on the interface that
//!    reached the engine, with option 15 (domain) for the console line.
//!    microdns sends a reservation's `hostname`.
//! 2. **Reverse DNS**: the PTR of that address, asked of the option 6 DNS
//!    server. **Over TCP**, because TCP4 is the one protocol stack this binary
//!    needs anyway; microdns answers DNS over TCP (checked on g8 and g10,
//!    2026-09-27), and EFI_UDP4 would be another optional stack to refuse.
//!
//! Since #77 there is one more query: the A record of an NTP server named by
//! name (`pool.ntp.org`), for `clock.rs`. That one goes over **UDP**, which
//! smoltcp now carries for SNTP anyway; the PTR stays on TCP, where it was
//! proven against microdns.
//!
//! The engine keys a host on the **first label**, so `server3.g10.lo` claims
//! `boothost/server3`. The full name is printed.
//!
//! This is not the DNS *discovery* that was removed on 2026-09-03: nothing here
//! finds the portal, and a machine on a network that publishes no name boots
//! exactly as before. Every doubt (no option, an invalid label, no DNS server,
//! a DNS error) is "no name from here", never a guess.
//!
//! Same constraints as `intent.rs`, `sha256.rs` and `universal.rs`: `core`
//! only and no `crate::` item, so the tests run on the host:
//!
//! ```text
//! rustc --edition 2021 --test src/dnsname.rs -o t/dnsname-test
//! ```

/// The DHCP magic cookie, in wire order, after the 236-byte BOOTP header.
const MAGIC: [u8; 4] = [99, 130, 83, 99];
const OPTIONS_AT: usize = 236 + 4;

pub const OPT_DNS: u8 = 6;
pub const OPT_HOST_NAME: u8 = 12;
pub const OPT_DOMAIN: u8 = 15;
/// NTP servers (#77): a list of addresses, like option 6.
pub const OPT_NTP: u8 = 42;
/// Interface MTU (#165): two bytes, big-endian (RFC 2132 §5.1).
pub const OPT_MTU: u8 = 26;

/// Root path (RFC 2132 §3.19). A reservation names this machine's own
/// forge in it as `stormboot://a.b.c.d` (#271); any other root path is not
/// ours (an `iscsi:` one for iPXE, say) and is left alone.
pub const OPT_ROOT_PATH: u8 = 17;
/// The scheme that makes a root path a portal (#271).
pub const PORTAL_SCHEME: &str = "stormboot://";

/// What one lease's option 17 says about the portal (#271).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum RootPath {
    /// No option 17.
    Absent,
    /// A root path of another scheme: not a portal, ignored.
    Other,
    /// `stormboot://a.b.c.d`: this machine's forge.
    Portal([u8; 4]),
    /// `stormboot://` followed by anything but a usable IPv4 address: a
    /// choice was made and cannot be read, so nothing may be claimed.
    Bad,
}

/// Read option 17's data (#271). Trailing NULs and blanks are padding; the
/// scheme matches in any case; one trailing `/` is allowed. The address must
/// be four decimal octets and a unicast host: not 0.x, 127.x, or 224 and up.
/// A name is `Bad`, not looked up: the portal is an address, as the
/// medium's `portal =` is.
pub fn root_path(opt: Option<&[u8]>) -> RootPath {
    let Some(raw) = opt else { return RootPath::Absent };
    let mut end = raw.len();
    while end > 0 && matches!(raw[end - 1], 0 | b' ' | b'\t' | b'\r' | b'\n') {
        end -= 1;
    }
    let Ok(s) = core::str::from_utf8(&raw[..end]) else { return RootPath::Other };
    let s = s.trim_start();
    let n = PORTAL_SCHEME.len();
    if s.len() < n || !s.as_bytes()[..n].eq_ignore_ascii_case(PORTAL_SCHEME.as_bytes()) {
        return RootPath::Other;
    }
    let rest = &s[n..];
    let rest = rest.strip_suffix('/').unwrap_or(rest);
    match portal_address(rest) {
        Some(a) => RootPath::Portal(a),
        None => RootPath::Bad,
    }
}

fn portal_address(s: &str) -> Option<[u8; 4]> {
    let mut out = [0u8; 4];
    let mut parts = s.split('.');
    for slot in out.iter_mut() {
        let p = parts.next()?;
        if p.is_empty() || p.len() > 3 || !p.bytes().all(|b| b.is_ascii_digit()) {
            return None;
        }
        *slot = p.parse().ok()?;
    }
    if parts.next().is_some() || out[0] == 0 || out[0] == 127 || out[0] >= 224 {
        return None;
    }
    Some(out)
}

/// Where this boot's engine and NVMe/TCP portal are (#271).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PortalChoice {
    /// No lease names one: the medium's `portal =`, the default forge.
    Medium,
    /// Every lease that names one names this address; `nic` is the first.
    Dhcp { addr: [u8; 4], nic: usize },
    /// Two leases name different forges: no claim from either.
    Conflict { a: (usize, [u8; 4]), b: (usize, [u8; 4]) },
    /// A lease's `stormboot://` cannot be read: no claim at all.
    Bad { nic: usize },
}

/// Decide from every leased NIC's option 17, `(nic index, what it said)`.
/// A stated choice that is unreadable or contradicted is never quietly
/// replaced by the medium's forge: claiming there is what #271 forbids.
pub fn choose_portal(found: &[(usize, RootPath)]) -> PortalChoice {
    if let Some(&(nic, _)) = found.iter().find(|(_, r)| *r == RootPath::Bad) {
        return PortalChoice::Bad { nic };
    }
    let mut chosen: Option<(usize, [u8; 4])> = None;
    for &(nic, r) in found {
        if let RootPath::Portal(a) = r {
            match chosen {
                None => chosen = Some((nic, a)),
                Some((first, b)) if b != a => {
                    return PortalChoice::Conflict { a: (first, b), b: (nic, a) };
                }
                Some(_) => {}
            }
        }
    }
    match chosen {
        Some((nic, addr)) => PortalChoice::Dhcp { addr, nic },
        None => PortalChoice::Medium,
    }
}

/// Whether the chosen portal is an address this machine itself leased: the
/// machine is its own forge, and no engine answers before its OS is up (#289).
pub fn is_own_address(portal: [u8; 4], leased: &[[u8; 4]]) -> bool {
    leased.contains(&portal)
}

/// The MTU an Ethernet interface runs at when DHCP names none (RFC 894).
pub const DEFAULT_MTU: u32 = 1500;

/// Option 26's MTU. Anything but two bytes, or below the 576 every IPv4 host
/// must take (RFC 791), reads as no option.
pub fn interface_mtu(opt: &[u8]) -> Option<u32> {
    let m = u16::from_be_bytes(opt.try_into().ok()?) as u32;
    (m >= 576).then_some(m)
}

/// The MTU a NIC runs at once it holds a lease (#165): what DHCP offered (or
/// 1500 with no offer), never more than its SNP carries. The SNP's
/// `MaxPacketSize` is the driver's and `EFI_SIMPLE_NETWORK` has no call to
/// raise it, so an offer above it is capped, not applied.
pub fn link_mtu(snp_max: u32, offered: Option<u32>) -> u32 {
    offered.unwrap_or(DEFAULT_MTU).min(snp_max)
}

/// One option's data from a whole BOOTP/DHCP message (header onwards).
///
/// Options overloaded into `sname`/`file` (option 52) are not read: microdns
/// does not overload, and a name found by reading the boot file field would be
/// a guess.
pub fn dhcp_option(msg: &[u8], code: u8) -> Option<&[u8]> {
    if msg.len() < OPTIONS_AT || msg[236..OPTIONS_AT] != MAGIC {
        return None;
    }
    let mut i = OPTIONS_AT;
    while i < msg.len() {
        match msg[i] {
            0 => i += 1,
            255 => return None,
            c => {
                let len = *msg.get(i + 1)? as usize;
                let data = msg.get(i + 2..i + 2 + len)?;
                if c == code {
                    return Some(data);
                }
                i += 2 + len;
            }
        }
    }
    None
}

/// The first address in option 6 (or in option 42, which has the same shape).
pub fn first_dns(opt: &[u8]) -> Option<[u8; 4]> {
    let a: [u8; 4] = opt.get(..4)?.try_into().ok()?;
    (a != [0; 4] && a != [255; 4]).then_some(a)
}

/// Every usable address in option 6 or 42 (a list of IPv4 addresses).
pub fn addresses(opt: &[u8]) -> impl Iterator<Item = [u8; 4]> + '_ {
    opt.chunks_exact(4).filter_map(first_dns)
}

/// The router a lease names, if it is an address a packet can be sent to
/// (#286). microdns sent the X9 blades' second NIC `0.0.0.0`, and smoltcp
/// asserts that a next hop is unicast: the first packet off the subnet, an
/// answer to somebody else's included, stopped the machine in a panic. Such a
/// router is no router.
pub fn usable_router(offered: Option<[u8; 4]>) -> Option<[u8; 4]> {
    offered.filter(|r| r[0] != 0 && r[0] != 127 && r[0] < 224)
}

/// The next hop to `dest` from an interface at `addr/prefix`: `dest` itself
/// on the same subnet, else the router (#168). None for a multicast or
/// broadcast address, or off the subnet with no router: no ARP is asked for.
pub fn next_hop(addr: [u8; 4], prefix: u8, router: Option<[u8; 4]>, dest: [u8; 4]) -> Option<[u8; 4]> {
    if dest[0] >= 224 || dest == [0; 4] {
        return None;
    }
    let mask = if prefix == 0 { 0 } else { u32::MAX << (32 - prefix.min(32) as u32) };
    let (a, d) = (u32::from_be_bytes(addr), u32::from_be_bytes(dest));
    if d | mask == u32::MAX && prefix < 31 {
        return None; // the subnet's broadcast
    }
    if a & mask == d & mask {
        Some(dest)
    } else {
        router
    }
}

/// An ARP request (#168) for `target`, from `mac`/`ip`, as a whole Ethernet
/// frame padded to the 60-byte minimum. stormbootx sends these itself because
/// smoltcp asks for one address a second per interface: a first contact with a
/// new host in the second after another (the DNS server after the engine,
/// the NTP server after the DNS server) waited a whole second. smoltcp caches
/// any ARP reply aimed at its address, so the answers fill its cache.
pub fn arp_request(mac: [u8; 6], ip: [u8; 4], target: [u8; 4]) -> [u8; 60] {
    let mut f = [0u8; 60];
    f[0..6].copy_from_slice(&[0xFF; 6]);
    f[6..12].copy_from_slice(&mac);
    f[12..14].copy_from_slice(&[0x08, 0x06]);
    // Ethernet, IPv4, 6 and 4 bytes, a request.
    f[14..22].copy_from_slice(&[0x00, 0x01, 0x08, 0x00, 6, 4, 0x00, 0x01]);
    f[22..28].copy_from_slice(&mac);
    f[28..32].copy_from_slice(&ip);
    f[38..42].copy_from_slice(&target);
    f
}

/// An option's text without the NULs and dots some servers pad it with.
pub fn text(raw: &[u8]) -> Option<&str> {
    let s = core::str::from_utf8(raw).ok()?;
    let s = s.trim_matches(|c: char| c == '\0' || c.is_whitespace()).trim_end_matches('.');
    (!s.is_empty()).then_some(s)
}

/// An RFC 1123 label: 1 to 63 letters, digits and hyphens, not starting or
/// ending with a hyphen.
pub fn valid_label(l: &str) -> bool {
    !l.is_empty()
        && l.len() <= 63
        && l.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'-')
        && !l.starts_with('-')
        && !l.ends_with('-')
}

/// A whole DNS name whose every label is valid.
pub fn valid_name(n: &str) -> bool {
    n.len() <= 253 && n.split('.').all(valid_label)
}

/// The host the engine knows this name by: its first label, when the whole
/// name is valid. `server3.g10.lo` → `server3`.
pub fn host_label(name: &str) -> Option<&str> {
    let name = name.trim_end_matches('.');
    if !valid_name(name) {
        return None;
    }
    name.split('.').next()
}

/// The machine a NIC's name belongs to: `server1a` → `server1`.
///
/// A reservation names the **NIC**, and a machine with two ports has two:
/// `server1a` and `server1b`, `gb10b` beside a machine called `gb10`. The
/// machine is the name without that suffix (owner, #26). The rule is exactly
/// that shape: a single lowercase letter after a digit, at the end of the
/// label. A label with no digit before its last letter (`forge`, `dev`) and
/// one that ends in a digit (`stormblock1`) is already a machine, and comes
/// back unchanged.
pub fn machine_label(host: &str) -> &str {
    let b = host.as_bytes();
    match b {
        [.., d, l] if b.len() >= 3 && d.is_ascii_digit() && l.is_ascii_lowercase() => {
            &host[..host.len() - 1]
        }
        _ => host,
    }
}

/// A PTR query for `addr`, framed for DNS over TCP (two-byte length first).
/// Returns the bytes written into `out`.
pub fn ptr_query(addr: [u8; 4], id: u16, out: &mut [u8; 64]) -> usize {
    let mut n = 2;
    let mut put = |b: &[u8], n: &mut usize| {
        out[*n..*n + b.len()].copy_from_slice(b);
        *n += b.len();
    };
    // id, flags = RD, one question, no other records.
    put(&id.to_be_bytes(), &mut n);
    put(&[0x01, 0x00, 0, 1, 0, 0, 0, 0, 0, 0], &mut n);
    for octet in addr.iter().rev() {
        let mut digits = [0u8; 3];
        let mut len = 0;
        let mut v = *octet;
        loop {
            digits[len] = b'0' + v % 10;
            len += 1;
            v /= 10;
            if v == 0 {
                break;
            }
        }
        digits[..len].reverse();
        put(&[len as u8], &mut n);
        put(&digits[..len], &mut n);
    }
    put(b"\x07in-addr\x04arpa\x00", &mut n);
    put(&[0, 12, 0, 1], &mut n); // PTR, IN
    let body = (n - 2) as u16;
    out[..2].copy_from_slice(&body.to_be_bytes());
    n
}

/// The name in the first PTR answer of a DNS reply (without the TCP length
/// prefix), written dotted into `out`. `None` for another id, an error rcode,
/// no PTR answer, or anything malformed.
pub fn ptr_answer(msg: &[u8], id: u16, out: &mut [u8; 256]) -> Option<usize> {
    if msg.len() < 12 || msg[..2] != id.to_be_bytes() {
        return None;
    }
    let is_reply = msg[2] & 0x80 != 0;
    let rcode = msg[3] & 0x0f;
    if !is_reply || rcode != 0 {
        return None;
    }
    let qd = u16::from_be_bytes([msg[4], msg[5]]);
    let an = u16::from_be_bytes([msg[6], msg[7]]);
    let mut at = 12;
    for _ in 0..qd {
        at = skip_name(msg, at)? + 4;
    }
    for _ in 0..an {
        at = skip_name(msg, at)?;
        let rr = msg.get(at..at + 10)?;
        let kind = u16::from_be_bytes([rr[0], rr[1]]);
        let rdlen = u16::from_be_bytes([rr[8], rr[9]]) as usize;
        let rdata = at + 10;
        if rdata + rdlen > msg.len() {
            return None;
        }
        if kind == 12 {
            return read_name(msg, rdata, out);
        }
        at = rdata + rdlen;
    }
    None
}

/// An A query for `name`, unframed (for UDP, #77). Returns the bytes written
/// into `out`, or `None` for a name that is not a valid DNS name.
pub fn a_query(name: &str, id: u16, out: &mut [u8; 300]) -> Option<usize> {
    let name = name.trim_end_matches('.');
    if !valid_name(name) {
        return None;
    }
    out[..2].copy_from_slice(&id.to_be_bytes());
    // flags = RD, one question, no other records.
    out[2..12].copy_from_slice(&[0x01, 0x00, 0, 1, 0, 0, 0, 0, 0, 0]);
    let mut n = 12;
    for label in name.split('.') {
        out[n] = label.len() as u8;
        out[n + 1..n + 1 + label.len()].copy_from_slice(label.as_bytes());
        n += 1 + label.len();
    }
    out[n..n + 5].copy_from_slice(&[0, 0, 1, 0, 1]); // root, A, IN
    Some(n + 5)
}

/// The address in the first A answer of a reply to query `id`, past any
/// CNAMEs (`pool.ntp.org` answers with several A records; the first is
/// taken). `None` for another id, an error rcode or no A record.
pub fn a_answer(msg: &[u8], id: u16) -> Option<[u8; 4]> {
    if msg.len() < 12 || msg[..2] != id.to_be_bytes() || msg[2] & 0x80 == 0 || msg[3] & 0x0f != 0 {
        return None;
    }
    let qd = u16::from_be_bytes([msg[4], msg[5]]);
    let an = u16::from_be_bytes([msg[6], msg[7]]);
    let mut at = 12;
    for _ in 0..qd {
        at = skip_name(msg, at)? + 4;
    }
    for _ in 0..an {
        at = skip_name(msg, at)?;
        let rr = msg.get(at..at + 10)?;
        let kind = u16::from_be_bytes([rr[0], rr[1]]);
        let class = u16::from_be_bytes([rr[2], rr[3]]);
        let rdlen = u16::from_be_bytes([rr[8], rr[9]]) as usize;
        let rdata = msg.get(at + 10..at + 10 + rdlen)?;
        if kind == 1 && class == 1 && rdlen == 4 {
            let a: [u8; 4] = rdata.try_into().ok()?;
            return (a != [0; 4]).then_some(a);
        }
        at += 10 + rdlen;
    }
    None
}

/// Past a (possibly compressed) name.
fn skip_name(msg: &[u8], mut at: usize) -> Option<usize> {
    loop {
        let len = *msg.get(at)?;
        match len {
            0 => return Some(at + 1),
            l if l & 0xc0 == 0xc0 => return Some(at + 2),
            l => at += 1 + l as usize,
        }
    }
}

/// A name, following compression pointers (a bounded number of them).
fn read_name(msg: &[u8], mut at: usize, out: &mut [u8; 256]) -> Option<usize> {
    let mut n = 0;
    let mut hops = 0;
    loop {
        let len = *msg.get(at)? as usize;
        if len == 0 {
            return (n > 0).then_some(n);
        }
        if len & 0xc0 == 0xc0 {
            hops += 1;
            if hops > 16 {
                return None;
            }
            at = ((len & 0x3f) << 8) | *msg.get(at + 1)? as usize;
            continue;
        }
        if len > 63 {
            return None;
        }
        let label = msg.get(at + 1..at + 1 + len)?;
        let dot = usize::from(n > 0);
        if n + dot + len > out.len() {
            return None;
        }
        if dot == 1 {
            out[n] = b'.';
        }
        out[n + dot..n + dot + len].copy_from_slice(label);
        n += dot + len;
        at += 1 + len;
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn hex(s: &str) -> std::vec::Vec<u8> {
        (0..s.len()).step_by(2).map(|i| u8::from_str_radix(&s[i..i + 2], 16).unwrap()).collect()
    }

    /// A DHCP ACK with pad, a subnet mask, options 6, 12 and 15, and End.
    fn ack(opts: &[u8]) -> std::vec::Vec<u8> {
        let mut m = std::vec![0u8; 236];
        m[0] = 2;
        m.extend_from_slice(&MAGIC);
        m.extend_from_slice(opts);
        m
    }

    #[test]
    fn root_path_reads_only_our_scheme() {
        let rp = |s: &str| root_path(Some(s.as_bytes()));
        assert_eq!(root_path(None), RootPath::Absent);
        assert_eq!(rp("stormboot://192.168.31.203"), RootPath::Portal([192, 168, 31, 203]));
        assert_eq!(rp("StormBoot://10.0.2.50/"), RootPath::Portal([10, 0, 2, 50]));
        // Padding some servers add.
        assert_eq!(root_path(Some(b"stormboot://10.0.2.50\0\0")), RootPath::Portal([10, 0, 2, 50]));
        // Other schemes are someone else's.
        assert_eq!(rp("iscsi:10.0.2.2::::iqn.2026-12.lo.test:disk"), RootPath::Other);
        assert_eq!(rp("/export/root"), RootPath::Other);
        assert_eq!(rp(""), RootPath::Other);
        assert_eq!(root_path(Some(&[0xff, 0xfe])), RootPath::Other);
        // Ours, but not a usable address.
        for bad in [
            "stormboot://",
            "stormboot://forge1.g16.lo",
            "stormboot://192.168.31",
            "stormboot://192.168.31.203.1",
            "stormboot://192.168.31.256",
            "stormboot://192.168.31.203:9090",
            "stormboot://192.168.031.0203",
            "stormboot://0.0.0.0",
            "stormboot://127.0.0.1",
            "stormboot://224.0.0.1",
            "stormboot://255.255.255.255",
            "stormboot://+1.2.3.4",
            "stormboot://192.168.31.203//",
        ] {
            assert_eq!(rp(bad), RootPath::Bad, "{bad}");
        }
    }

    #[test]
    fn the_portal_is_the_medium_s_unless_a_lease_names_one() {
        use RootPath::*;
        let f1 = [192, 168, 31, 203];
        let f2 = [192, 168, 31, 202];
        assert_eq!(choose_portal(&[]), PortalChoice::Medium);
        assert_eq!(choose_portal(&[(0, Absent), (1, Other)]), PortalChoice::Medium);
        assert_eq!(choose_portal(&[(0, Absent), (1, Portal(f1))]), PortalChoice::Dhcp { addr: f1, nic: 1 });
        assert_eq!(choose_portal(&[(0, Portal(f1)), (2, Portal(f1))]), PortalChoice::Dhcp { addr: f1, nic: 0 });
        assert_eq!(
            choose_portal(&[(0, Portal(f1)), (1, Absent), (2, Portal(f2))]),
            PortalChoice::Conflict { a: (0, f1), b: (2, f2) }
        );
        // A choice nobody can read wins over one that can: never claim.
        assert_eq!(choose_portal(&[(0, Portal(f1)), (1, Bad)]), PortalChoice::Bad { nic: 1 });
    }

    #[test]
    fn a_machine_is_its_own_forge_when_the_portal_is_its_lease() {
        let f1 = [192, 168, 31, 203];
        assert!(is_own_address(f1, &[[192, 168, 16, 7], f1]));
        assert!(!is_own_address(f1, &[[192, 168, 31, 20]]));
        assert!(!is_own_address(f1, &[]));
    }

    #[test]
    fn option_17_is_read_from_a_lease() {
        let v = b"stormboot://192.168.31.203";
        let mut o = std::vec![17u8, v.len() as u8];
        o.extend_from_slice(v);
        o.push(255);
        assert_eq!(root_path(dhcp_option(&ack(&o), OPT_ROOT_PATH)), RootPath::Portal([192, 168, 31, 203]));
        assert_eq!(root_path(dhcp_option(&ack(&[255]), OPT_ROOT_PATH)), RootPath::Absent);
    }

    #[test]
    fn options_are_found_whatever_their_order() {
        let m = ack(&[
            0, 53, 1, 5, 1, 4, 255, 255, 255, 0, 6, 8, 192, 168, 10, 252, 192, 168, 1, 252, 12,
            7, b's', b'e', b'r', b'v', b'e', b'r', b'3', 15, 7, b'g', b'1', b'0', b'.', b'l',
            b'o', 0, 255,
        ]);
        assert_eq!(text(dhcp_option(&m, OPT_HOST_NAME).unwrap()), Some("server3"));
        assert_eq!(text(dhcp_option(&m, OPT_DOMAIN).unwrap()), Some("g10.lo"));
        assert_eq!(first_dns(dhcp_option(&m, OPT_DNS).unwrap()), Some([192, 168, 10, 252]));
        assert_eq!(dhcp_option(&m, 66), None);
    }

    #[test]
    fn option_26_sets_the_mtu_up_to_what_the_snp_carries() {
        // g16's pool (microdns, mtu 9000) on the Dell's 1500 SNP, and on a
        // driver that carries 9000.
        let m = ack(&[53, 1, 5, 26, 2, 0x23, 0x28, 255]);
        let offered = dhcp_option(&m, OPT_MTU).and_then(interface_mtu);
        assert_eq!(offered, Some(9000));
        assert_eq!(link_mtu(1500, offered), 1500);
        assert_eq!(link_mtu(9000, offered), 9000);
        assert_eq!(link_mtu(9600, offered), 9000);
        // No offer: Ethernet's 1500, even on a jumbo-capable driver.
        assert_eq!(link_mtu(9000, None), 1500);
        assert_eq!(link_mtu(1500, None), 1500);
        // A smaller network than the driver.
        assert_eq!(link_mtu(9000, Some(1400)), 1400);
        // Malformed or below 576 is no offer.
        assert_eq!(interface_mtu(&[0x23]), None);
        assert_eq!(interface_mtu(&[0, 0x23, 0x28]), None);
        assert_eq!(interface_mtu(&[0x02, 0x3f]), None);
        assert_eq!(interface_mtu(&[0x02, 0x40]), Some(576));
    }

    #[test]
    fn malformed_dhcp_reads_as_nothing() {
        assert_eq!(dhcp_option(&[0u8; 100], OPT_HOST_NAME), None);
        let mut bad_magic = ack(&[12, 1, b'a', 255]);
        bad_magic[236] = 0;
        assert_eq!(dhcp_option(&bad_magic, OPT_HOST_NAME), None);
        // An option whose length runs past the end.
        assert_eq!(dhcp_option(&ack(&[12, 40, b'a']), OPT_HOST_NAME), None);
        // Past End is not read.
        assert_eq!(dhcp_option(&ack(&[255, 12, 1, b'a']), OPT_HOST_NAME), None);
        assert_eq!(first_dns(&[0, 0, 0, 0]), None);
    }

    #[test]
    fn only_valid_names_become_hosts() {
        assert_eq!(host_label("server3"), Some("server3"));
        assert_eq!(host_label("server3.g10.lo"), Some("server3"));
        assert_eq!(host_label("dev.g8.lo."), Some("dev"));
        for bad in ["", "-x", "x-", "a b", "a_b", "a..b", "ünï", "a/b"] {
            assert_eq!(host_label(bad), None, "{bad:?}");
        }
        assert_eq!(text(b"server3\0\0"), Some("server3"));
        assert_eq!(text(b"\0"), None);
    }

    #[test]
    fn ptr_query_matches_the_wire() {
        // Byte for byte what was sent to microdns on 2026-09-27 (id 0x5342),
        // behind the TCP length prefix.
        let mut q = [0u8; 64];
        let n = ptr_query([192, 168, 10, 31], 0x5342, &mut q);
        let want = hex("534201000001000000000000023331023130033136380331393207696e2d61646472046172706100000c0001");
        assert_eq!(&q[2..n], &want[..]);
        assert_eq!(u16::from_be_bytes([q[0], q[1]]) as usize, want.len());
        let n = ptr_query([192, 168, 8, 150], 0x5342, &mut q);
        assert_eq!(&q[2..n], &hex("534201000001000000000000033135300138033136380331393207696e2d61646472046172706100000c0001")[..]);
    }

    #[test]
    fn ptr_answers_from_microdns() {
        let mut out = [0u8; 256];
        // One answer.
        let r = hex("534285800001000100000000023331023130033136380331393207696e2d61646472046172706100000c0001c00c000c00010000012c000d046762313003673130026c6f00");
        let n = ptr_answer(&r, 0x5342, &mut out).unwrap();
        assert_eq!(&out[..n], b"gb10.g10.lo");
        // Two answers, the second a compression pointer into the first.
        let r = hex("534285800001000200000000033135300138033136380331393207696e2d61646472046172706100000c0001c00c000c00010000012c000b03646576026738026c6f00c00c000c00010000012c0002c038");
        let n = ptr_answer(&r, 0x5342, &mut out).unwrap();
        assert_eq!(&out[..n], b"dev.g8.lo");
        // NXDOMAIN with an SOA in authority.
        let r = hex("53428583000100000001000003323439023130033136380331393207696e2d61646472046172706100000c0001c010000600010000012c0022036e7331c0100561646d696ec01078c3919b00000e100000038400093a800000012c");
        assert_eq!(ptr_answer(&r, 0x5342, &mut out), None);
    }

    #[test]
    fn ptr_answers_that_are_not_ours_or_loop() {
        let mut out = [0u8; 256];
        let r = hex("534285800001000100000000023331023130033136380331393207696e2d61646472046172706100000c0001c00c000c00010000012c000d046762313003673130026c6f00");
        assert_eq!(ptr_answer(&r, 0x1111, &mut out), None);
        assert_eq!(ptr_answer(&r[..40], 0x5342, &mut out), None);
        // A pointer to itself.
        let mut looped = r.clone();
        let rdata = looped.len() - 13;
        looped[rdata] = 0xc0;
        looped[rdata + 1] = rdata as u8;
        assert_eq!(ptr_answer(&looped, 0x5342, &mut out), None);
    }

    #[test]
    fn a_nic_suffix_is_not_the_machine() {
        assert_eq!(machine_label("server1a"), "server1");
        assert_eq!(machine_label("server1b"), "server1");
        assert_eq!(machine_label("gb10b"), "gb10");
        assert_eq!(machine_label("server12a"), "server12");
        // Already a machine.
        assert_eq!(machine_label("stormblock1"), "stormblock1");
        assert_eq!(machine_label("server1"), "server1");
        assert_eq!(machine_label("forge"), "forge");
        assert_eq!(machine_label("dev"), "dev");
        // Too short to be a name plus a suffix, and not lowercase.
        assert_eq!(machine_label("1a"), "1a");
        assert_eq!(machine_label("server1A"), "server1A");
    }

    #[test]
    fn a_query_and_answer() {
        let mut q = [0u8; 300];
        let n = a_query("pool.ntp.org", 0x1234, &mut q).unwrap();
        assert_eq!(&q[..n], &hex("12340100000100000000000004706f6f6c036e7470036f72670000010001")[..]);
        assert_eq!(a_query("bad name", 1, &mut q), None);
        // A CNAME, then two A records, the shape a resolver gives for the pool.
        let r = hex(concat!(
            "123481800001000300000000",
            "04706f6f6c036e7470036f72670000010001",
            "c00c0005000100000e10000704706f6f6cc00c",
            "c02a00010001000000960004a29fc801",
            "c02a00010001000000960004c0a80101",
        ));
        assert_eq!(a_answer(&r, 0x1234), Some([162, 159, 200, 1]));
        assert_eq!(a_answer(&r, 0x1235), None);
        assert_eq!(a_answer(&r[..60], 0x1234), None);
        // NXDOMAIN.
        let mut nx = r.clone();
        nx[3] = 0x83;
        assert_eq!(a_answer(&nx, 0x1234), None);
    }

    #[test]
    fn next_hops() {
        let me = [192, 168, 16, 100];
        let gw = Some([192, 168, 16, 1]);
        // g16 is a /20: the engine and microdns are on the link.
        assert_eq!(next_hop(me, 20, gw, [192, 168, 31, 202]), Some([192, 168, 31, 202]));
        assert_eq!(next_hop(me, 20, gw, [192, 168, 31, 252]), Some([192, 168, 31, 252]));
        // stormcentral on g8 is reached through the router.
        assert_eq!(next_hop(me, 20, gw, [192, 168, 8, 170]), gw);
        assert_eq!(next_hop(me, 20, None, [192, 168, 8, 170]), None);
        // The log's group, the limited and the subnet broadcast: no ARP.
        assert_eq!(next_hop(me, 20, gw, [239, 255, 42, 1]), None);
        assert_eq!(next_hop(me, 20, gw, [255, 255, 255, 255]), None);
        assert_eq!(next_hop(me, 20, gw, [192, 168, 31, 255]), None);
        assert_eq!(next_hop(me, 24, gw, [192, 168, 17, 5]), gw);
        assert_eq!(next_hop([10, 0, 2, 15], 24, Some([10, 0, 2, 2]), [10, 0, 2, 3]), Some([10, 0, 2, 3]));
    }

    #[test]
    fn a_router_that_is_no_address_is_no_router() {
        assert_eq!(usable_router(None), None);
        assert_eq!(usable_router(Some([192, 168, 16, 1])), Some([192, 168, 16, 1]));
        // microdns's answer for server1b and server7b, 2026-12-24.
        assert_eq!(usable_router(Some([0; 4])), None);
        assert_eq!(usable_router(Some([255; 4])), None);
        assert_eq!(usable_router(Some([224, 0, 0, 1])), None);
        assert_eq!(usable_router(Some([127, 0, 0, 1])), None);
        // server7b: forge on g16 is on the link, stormcentral on g8 is not reached.
        let me = [192, 168, 16, 113];
        let r = usable_router(Some([0; 4]));
        assert_eq!(next_hop(me, 20, r, [192, 168, 31, 202]), Some([192, 168, 31, 202]));
        assert_eq!(next_hop(me, 20, r, [192, 168, 8, 170]), None);
    }

    #[test]
    fn an_arp_request() {
        let f = arp_request([0x52, 0x54, 0, 0x12, 0x34, 0x56], [10, 0, 2, 15], [10, 0, 2, 3]);
        assert_eq!(f.len(), 60);
        assert_eq!(&f[0..14], &[0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x52, 0x54, 0, 0x12, 0x34, 0x56, 0x08, 0x06]);
        assert_eq!(&f[14..22], &[0, 1, 8, 0, 6, 4, 0, 1]);
        assert_eq!(&f[22..32], &[0x52, 0x54, 0, 0x12, 0x34, 0x56, 10, 0, 2, 15]);
        assert_eq!(&f[32..38], &[0; 6]);
        assert_eq!(&f[38..42], &[10, 0, 2, 3]);
        assert!(f[42..].iter().all(|&b| b == 0));
    }

    #[test]
    fn address_lists() {
        let opt = [192, 168, 31, 252, 0, 0, 0, 0, 192, 168, 10, 252, 1];
        let got: [[u8; 4]; 2] = {
            let mut it = addresses(&opt);
            [it.next().unwrap(), it.next().unwrap()]
        };
        assert_eq!(got, [[192, 168, 31, 252], [192, 168, 10, 252]]);
        assert_eq!(addresses(&opt).count(), 2);
    }
}
