//! stormbootx's own TCP/IP stack: smoltcp directly on each NIC's
//! `EFI_SIMPLE_NETWORK` (#56).
//!
//! Until 0.9 this binary used the firmware's `EFI_TCP4`, which is an optional
//! stack three drivers deep. Some firmware has it, some has it off in setup,
//! and some has it and binds it to nothing. server3 (Supermicro X9, AMI Aptio 4)
//! loaded its NIC driver from the media and then reported `EFI_TCP4 is not
//! present`. Carrying EDK2's own stack was tried on paper and dropped: since
//! edk2-stable202405 its IPv4 drivers refuse to start without `EFI_RNG` (and
//! TcpDxe without `EFI_HASH2`), which firmware of that age does not have. The
//! owner's decision (2026-09-30): **one stack everywhere**. smoltcp runs on the
//! SNP a NIC driver produces, whether the firmware's own, iPXE's or a stormnic
//! driver, and the firmware's TCP4 is never asked for.
//!
//! - **SNP is opened exclusively.** A firmware MNP bound to the same SNP would
//!   also pull frames from it, and a frame it takes never reaches smoltcp.
//!   `EXCLUSIVE` makes the firmware disconnect its MNP/IP4/TCP4 from that NIC.
//!   If the open is refused, the NIC is used shared and the console says so.
//!   `release` gives every NIC back (closes the opens and reconnects them) on
//!   the fall-through, so a later boot option finds the firmware's stack
//!   again. A NIC that fails to start after its open is given back at once
//!   (`SnpOpen`, #231).
//! - **Nothing a poll calls takes the stack again** (#231). The API's answer
//!   runs inside a NIC's poll, with that NIC borrowed; `net()` refuses while
//!   a poll runs, and the poll hands the answer the addresses it reports.
//! - **DHCP** comes from smoltcp's dhcpv4 socket, on every NIC at once. The raw
//!   reply is kept for `dnsname.rs` (options 12/15/6, #23).
//! - **The MTU** (#165) is the SNP's `MaxPacketSize` until a lease, then what
//!   the lease's option 26 offers (1500 with none), capped at that
//!   `MaxPacketSize`. TCP's MSS follows it. The SNP's figure is its driver's,
//!   and `EFI_SIMPLE_NETWORK` has no call to raise it: a jumbo network on a
//!   1500 driver stays at 1500, and the lease line says so.
//! - **UDP** is used for the SNTP request that sets the clock and the DNS
//!   lookup of its server (#77): `udp_exchange`; and for the boot's log,
//!   sent and never answered (#162): `udp_send`.
//! - **ARP** and **TCP** are smoltcp's. A connection goes out on the NIC that
//!   reached the target last time, else the best-ranked NIC with a lease: link
//!   up first, then the larger MTU (the storage port is the jumbo one).
//! - **Randomness** (`entropy.rs`). smoltcp draws the TCP ISN and the DHCP
//!   xid from a generator seeded once per NIC, and each connection's local
//!   port is drawn here. Both come from the first source present: the
//!   firmware's `EFI_RNG`, the CPU (RDSEED/RDRAND), or cycle-counter jitter.
//!   Nothing is installed as `EFI_RNG`, so the next stage (the Linux EFI stub
//!   seeds its RNG from that protocol) never finds a weak one left behind.
//! - **Time** is the cycle counter (the TSC, CNTVCT_EL0 on aarch64, #84),
//!   calibrated against `Stall` at bring-up. There is no
//!   timer protocol to depend on, and every loop here polls anyway.
//!
//! EFI boot services run on one thread and nothing here is reentrant: a
//! BlockIO read from the chain-loaded stage comes back through `nvme.rs` to
//! this module, never concurrently with it. That is what makes the global
//! below sound.

use alloc::format;
use alloc::string::{String, ToString};
use alloc::vec;
use alloc::vec::Vec;
use core::ptr;
use core::sync::atomic::{AtomicBool, Ordering};

use crate::entropy::{self, Entropy};
use crate::snpwatch::{self, Snp};
use smoltcp::iface::{Config, Interface, SocketHandle, SocketSet};
use smoltcp::phy::{Device, DeviceCapabilities, Medium, RxToken, TxToken};
use smoltcp::socket::{dhcpv4, tcp, udp};
use smoltcp::time::{Duration, Instant};
use smoltcp::wire::{EthernetAddress, HardwareAddress, IpAddress, IpCidr, Ipv4Address};
use uefi::boot::{self, SearchType};
use uefi::{Guid, Status, guid};
use uefi_raw::Boolean;
use uefi_raw::protocol::network::snp::{
    InterruptStatus, NetworkMode, NetworkState, ReceiveFlags, SimpleNetworkProtocol,
};

/// EFI_SIMPLE_NETWORK_PROTOCOL: the NIC driver's interface, and the bottom of
/// this stack.
pub const SNP: Guid = guid!("a19832b9-ac25-11d3-9a2d-0090273fc14d");

const OPEN_EXCLUSIVE: u32 = 0x20;

/// Open a protocol by GUID, returning the raw interface.
///
/// The uefi crate's typed wrappers require a `Protocol` impl, which a raw
/// vtable does not have, so this goes through HandleProtocol.
pub fn handle_protocol(handle: uefi_raw::Handle, guid: &Guid) -> Option<*mut core::ffi::c_void> {
    let mut iface = ptr::null_mut();
    let st = unsafe {
        let st_ptr = uefi::table::system_table_raw()?;
        let bs = st_ptr.as_ref().boot_services.as_ref()?;
        (bs.handle_protocol)(handle, guid as *const Guid as *const uefi_raw::Guid, &mut iface)
    };
    (st == Status::SUCCESS && !iface.is_null()).then_some(iface)
}

fn bs() -> Option<&'static uefi_raw::table::boot::BootServices> {
    unsafe { uefi::table::system_table_raw()?.as_ref().boot_services.as_ref() }
}

/// `ConnectController(handle, NULL, NULL, TRUE)`: bind every driver that will
/// bind, recursively. Failures are the normal case (most handles are not
/// controllers) and are not reported.
pub fn connect(handle: uefi_raw::Handle) {
    if let Some(bs) = bs() {
        unsafe {
            let _ = (bs.connect_controller)(handle, ptr::null_mut(), ptr::null(), Boolean::TRUE);
        }
    }
}

/// `ConnectController` over every handle. This is what makes a NIC driver the
/// platform has, but never started, produce its SNP.
pub fn connect_all() {
    if let Ok(handles) = boot::locate_handle_buffer(SearchType::AllHandles) {
        for h in handles.iter() {
            connect(h.as_ptr());
        }
    }
    // A connect over everything can rebuild the consoles (#219).
    crate::ui::rescan();
}

fn snp_handles() -> Vec<uefi_raw::Handle> {
    boot::locate_handle_buffer(SearchType::ByProtocol(&SNP))
        .map(|h| h.iter().map(|h| h.as_ptr()).collect())
        .unwrap_or_default()
}

/// The MAC this machine is known by when nothing has named it (#15), and how
/// many NICs it was chosen from.
///
/// Read from every SNP's permanent address, not only the NIC that reaches the
/// engine: identity is about the machine, not about which port is cabled
/// today. The lowest usable one wins (`universal::better_mac`), so the answer
/// does not depend on the order drivers happened to bind in. Only 6-byte
/// hardware addresses count. Call it after `up`, which is what binds a NIC the
/// firmware left unconnected.
pub fn machine_mac() -> Option<([u8; 6], usize)> {
    let handles = snp_handles();
    let mut best = None;
    for &h in handles.iter() {
        let Some(m) = mode_of(h) else { continue };
        if m.hw_address_size != 6 {
            continue;
        }
        let mut mac = [0u8; 6];
        mac.copy_from_slice(&m.permanent_address.0[..6]);
        best = crate::universal::better_mac(best, mac);
    }
    best.map(|m| (m, handles.len()))
}

fn mode_of(handle: uefi_raw::Handle) -> Option<&'static NetworkMode> {
    let snp = handle_protocol(handle, &SNP)? as *const SimpleNetworkProtocol;
    let mode = unsafe { (*snp).mode };
    (!mode.is_null()).then(|| unsafe { &*mode })
}

fn mac_text(mac: &[u8]) -> String {
    let mut s = String::new();
    for (i, b) in mac.iter().take(6).enumerate() {
        if i > 0 {
            s.push(':');
        }
        s.push_str(&format!("{b:02x}"));
    }
    s
}

fn ip_text(a: [u8; 4]) -> String {
    format!("{}.{}.{}.{}", a[0], a[1], a[2], a[3])
}

// ---------------------------------------------------------------- time, seed

fn rdtsc() -> u64 {
    crate::entropy::ticks()
}

/// The cycle counter (TSC, or CNTVCT on aarch64), counted in microseconds
/// from bring-up.
struct Clock {
    base: u64,
    per_ms: u64,
}

impl Clock {
    /// Calibrated against 20 ms of `Stall`. The TSC is invariant on every
    /// server this boots (and under KVM), and CNTVCT is fixed-rate by the
    /// architecture; the error of one calibration only
    /// stretches or shrinks the timeouts a little.
    fn calibrate() -> Self {
        let a = rdtsc();
        boot::stall(core::time::Duration::from_millis(20));
        let b = rdtsc();
        let per_ms = (b.wrapping_sub(a) / 20).max(1);
        Clock { base: b, per_ms }
    }

    fn now(&self) -> Instant {
        let ticks = rdtsc().wrapping_sub(self.base);
        Instant::from_micros((ticks as u128 * 1000 / self.per_ms as u128) as i64)
    }
}

/// A local port from the dynamic range, 49152..=65535.
fn local_port(rng: &mut Entropy) -> u16 {
    49152 + (rng.next_u64() % 16384) as u16
}

// ------------------------------------------------------------ the SNP device

/// Frames handed to `Transmit` and not yet given back by `GetStatus`. The NIC
/// may still be reading them, so they must stay allocated until then.
struct TxQueue {
    snp: *const SimpleNetworkProtocol,
    /// `net.rs`'s index of the NIC, for `snpwatch`.
    nic: usize,
    inflight: Vec<Vec<u8>>,
    /// DHCP messages handed to `Transmit`, for the lease progress line (#88).
    dhcp_out: u32,
}

impl TxQueue {
    fn reclaim(&mut self) {
        for _ in 0..64 {
            let mut ist = InterruptStatus::empty();
            let mut done: *mut core::ffi::c_void = ptr::null_mut();
            let st = {
                let _c = snpwatch::enter(self.nic, Snp::GetStatus);
                unsafe { ((*self.snp).get_status)(self.snp, &mut ist, &mut done) }
            };
            if st != Status::SUCCESS || done.is_null() {
                break;
            }
            if let Some(i) = self.inflight.iter().position(|b| b.as_ptr() as *mut _ == done) {
                self.inflight.swap_remove(i);
            }
        }
        // A driver that never hands buffers back must not grow this without
        // bound. What is dropped from the list is leaked, never freed: the NIC
        // may still own it.
        while self.inflight.len() > 1024 {
            core::mem::forget(self.inflight.remove(0));
        }
    }

    fn send(&mut self, frame: Vec<u8>) {
        self.reclaim();
        if dhcp_frame(&frame, false) {
            self.dhcp_out = self.dhcp_out.saturating_add(1);
        }
        for _ in 0..2000 {
            let _c = snpwatch::enter(self.nic, Snp::Transmit);
            let st = unsafe {
                ((*self.snp).transmit)(
                    self.snp,
                    0,
                    frame.len(),
                    frame.as_ptr() as *const _,
                    ptr::null(),
                    ptr::null(),
                    ptr::null(),
                )
            };
            drop(_c);
            match st {
                Status::SUCCESS => {
                    self.inflight.push(frame);
                    return;
                }
                // The transmit queue is full: take back what has gone out.
                Status::NOT_READY => {
                    self.reclaim();
                    boot::stall(core::time::Duration::from_micros(5));
                }
                // Dropped, as a wire would. TCP retransmits.
                _ => return,
            }
        }
    }
}

struct SnpDevice {
    snp: *const SimpleNetworkProtocol,
    rx: Vec<u8>,
    tx: TxQueue,
    /// Link MTU plus the media header: smoltcp's MTU for an Ethernet medium.
    mtu: usize,
    /// Frames received, and how many were DHCP from a server (#88).
    frames_in: u32,
    dhcp_in: u32,
}

impl SnpDevice {
    fn poll_rx(&mut self) -> Option<usize> {
        let mut header = 0usize;
        let mut size = self.rx.len();
        let mut src: uefi_raw::MacAddress = unsafe { core::mem::zeroed() };
        let mut dst: uefi_raw::MacAddress = unsafe { core::mem::zeroed() };
        let mut proto = 0u16;
        let _c = snpwatch::enter(self.tx.nic, Snp::Receive);
        let st = unsafe {
            ((*self.snp).receive)(
                self.snp,
                &mut header,
                &mut size,
                self.rx.as_mut_ptr() as *mut _,
                &mut src,
                &mut dst,
                &mut proto,
            )
        };
        drop(_c);
        match st {
            Status::SUCCESS => {
                let n = size.min(self.rx.len());
                self.frames_in = self.frames_in.saturating_add(1);
                if dhcp_frame(&self.rx[..n], true) {
                    self.dhcp_in = self.dhcp_in.saturating_add(1);
                }
                Some(n)
            }
            Status::BUFFER_TOO_SMALL => {
                // Taken on the next poll.
                self.rx.resize(size.max(self.rx.len() * 2), 0);
                None
            }
            _ => None,
        }
    }
}

/// Whether an Ethernet frame is an untagged IPv4 UDP datagram from a DHCP
/// server's port 67 (`from_server`) or to it.
fn dhcp_frame(f: &[u8], from_server: bool) -> bool {
    if f.len() < 14 + 20 + 8 || f[12..14] != [0x08, 0x00] || f[14] >> 4 != 4 || f[23] != 17 {
        return false;
    }
    let u = 14 + (f[14] & 0x0f) as usize * 4;
    if f.len() < u + 4 {
        return false;
    }
    let port = if from_server { [f[u], f[u + 1]] } else { [f[u + 2], f[u + 3]] };
    u16::from_be_bytes(port) == 67
}

struct Rx<'a>(&'a [u8]);
struct Tx<'a>(&'a mut TxQueue);

impl RxToken for Rx<'_> {
    fn consume<R, F: FnOnce(&[u8]) -> R>(self, f: F) -> R {
        f(self.0)
    }
}

impl TxToken for Tx<'_> {
    fn consume<R, F: FnOnce(&mut [u8]) -> R>(self, len: usize, f: F) -> R {
        let mut frame = vec![0u8; len];
        let r = f(&mut frame);
        self.0.send(frame);
        r
    }
}

impl Device for SnpDevice {
    type RxToken<'a> = Rx<'a>;
    type TxToken<'a> = Tx<'a>;

    fn receive(&mut self, _: Instant) -> Option<(Rx<'_>, Tx<'_>)> {
        let n = self.poll_rx()?;
        Some((Rx(&self.rx[..n]), Tx(&mut self.tx)))
    }

    fn transmit(&mut self, _: Instant) -> Option<Tx<'_>> {
        Some(Tx(&mut self.tx))
    }

    fn capabilities(&self) -> DeviceCapabilities {
        let mut caps = DeviceCapabilities::default();
        caps.medium = Medium::Ethernet;
        caps.max_transmission_unit = self.mtu;
        caps
    }
}

// ------------------------------------------------------------------ the NICs

/// What a lease gave one NIC.
#[derive(Clone)]
struct Lease {
    address: [u8; 4],
    prefix: u8,
    /// The router, when the lease names a usable one (`usable_router`, #286).
    router: Option<[u8; 4]>,
    /// The DHCP message the lease came from, header onwards (#23).
    reply: Option<Vec<u8>>,
}

/// One NIC's SNP open (#231, 47063dda87c6). Made the moment the open
/// returns, before anything else can fail: an exclusive open has already
/// taken the NIC from the firmware's MNP, and a NIC whose start fails after
/// it must still be given back, or its PXE and HTTP boot are gone on the
/// very fall-through that needs them. Dropped, it closes the open and
/// reconnects the NIC; `release` gives back through it too.
struct SnpOpen {
    index: usize,
    handle: uefi_raw::Handle,
    exclusive: bool,
    given: bool,
}

impl SnpOpen {
    /// Close an exclusive open and reconnect the NIC, once. `None` for a
    /// shared open (nothing was taken) or one already given back.
    fn give_back(&mut self) -> Option<Status> {
        if !self.exclusive || self.given {
            return None;
        }
        self.given = true;
        let bs = bs()?;
        let closed = unsafe {
            (bs.close_protocol)(
                self.handle,
                &SNP as *const Guid as *const uefi_raw::Guid,
                boot::image_handle().as_ptr(),
                ptr::null_mut(),
            )
        };
        connect(self.handle);
        Some(closed)
    }
}

impl Drop for SnpOpen {
    /// Reached only when a NIC was not used: `release` forgets the stack.
    fn drop(&mut self) {
        match self.give_back() {
            Some(Status::SUCCESS) => uefi::println!(
                "      nic {}: given back to the firmware (exclusive SNP closed, reconnected)",
                self.index
            ),
            Some(st) => uefi::println!("      nic {}: SNP not closed ({st:?}); reconnected", self.index),
            None => {}
        }
    }
}

struct Nic {
    index: usize,
    handle: uefi_raw::Handle,
    own: SnpOpen,
    mac: [u8; 32],
    mac_len: usize,
    /// The MTU in use: the SNP's until a lease, then `dnsname::link_mtu`.
    link_mtu: u32,
    /// What the SNP carries (`MaxPacketSize`), and whose SNP it is.
    snp_mtu: u32,
    driver: Option<String>,
    dev: SnpDevice,
    iface: Interface,
    sockets: SocketSet<'static>,
    dhcp: SocketHandle,
    lease: Option<Lease>,
    /// Next hops this lease has sent its own ARP request for (#168).
    primed: Vec<[u8; 4]>,
    /// The MAC the interface sends from (the SNP's current address).
    hw: [u8; 6],
    /// stormbootx's own API (#167): listening sockets, served from `poll`.
    api: Vec<ApiConn>,
}

/// One of the API's listening sockets and the request on it (#167).
struct ApiConn {
    handle: SocketHandle,
    inbuf: Vec<u8>,
    out: Vec<u8>,
    sent: usize,
    closing: bool,
    /// When the connection was first seen established.
    since: Option<Instant>,
}

impl ApiConn {
    fn reset(&mut self) {
        self.inbuf.clear();
        self.out = Vec::new();
        self.sent = 0;
        self.closing = false;
        self.since = None;
    }
}

/// Listening sockets per NIC: one request at a time each. With every one
/// taken smoltcp refuses the next connection, and a client that connects and
/// sends nothing has its socket for `API_CONN_SECS`: two such clients made a
/// holding machine refuse (#294).
const API_SOCKETS: usize = 4;
/// A connection that has not finished its request and response by then is
/// dropped.
const API_CONN_SECS: u64 = 15;

impl Nic {
    /// Ask for the MAC of `dest`'s next hop ourselves, once a lease (#168).
    /// smoltcp sends one ARP request a second per interface and silences a
    /// socket for a second when its neighbour is unknown, so a first contact
    /// with a new host in the second after another cost a whole second (the
    /// DNS server after the engine, the NTP server after the DNS server: 1 s
    /// each on the Dell, the X9 blades and pve). The reply fills smoltcp's
    /// cache as its own would, and nothing here waits for it.
    fn prime(&mut self, dest: [u8; 4]) {
        let Some(l) = &self.lease else { return };
        let Some(hop) = crate::dnsname::next_hop(l.address, l.prefix, l.router, dest) else { return };
        if hop == l.address || self.primed.contains(&hop) {
            return;
        }
        let frame = crate::dnsname::arp_request(self.hw, l.address, hop);
        self.primed.push(hop);
        self.dev.tx.send(frame.to_vec());
    }

    /// Whether this NIC's lease has a way to `dest`: on its subnet, or
    /// through its router. Without one no packet can leave (#286).
    fn reaches(&self, dest: [u8; 4]) -> bool {
        self.lease
            .as_ref()
            .is_some_and(|l| crate::dnsname::next_hop(l.address, l.prefix, l.router, dest).is_some())
    }

    /// Why the lease's MTU is what it is, for the lease line (#165).
    fn mtu_reason(&self, offered: Option<u32>) -> String {
        match offered {
            Some(o) if o > self.snp_mtu => format!(
                "DHCP offers {o}; the SNP of {} carries at most {}, and EFI_SIMPLE_NETWORK has no call to raise it",
                self.driver.as_deref().unwrap_or("its driver"),
                self.snp_mtu
            ),
            Some(_) => "DHCP option 26".into(),
            None if self.snp_mtu > crate::dnsname::DEFAULT_MTU => {
                format!("no DHCP option 26; Ethernet's default, though the SNP carries {}", self.snp_mtu)
            }
            None => "no DHCP option 26".into(),
        }
    }

    fn link_up(&self) -> bool {
        mode_of(self.handle).is_some_and(|m| bool::from(m.media_present))
    }

    /// Answer the API's connections (#167): read a request, have `api.rs`
    /// answer it, send that, close. Runs on every poll, so the API answers
    /// whenever stormbootx pumps the stack, from `up` to the chain-load.
    /// `addrs` is every leased address, taken before any NIC was borrowed
    /// (#231, 26ccc36ac667): the answer must not reach the stack again while
    /// this NIC is borrowed, and `net()` refuses it if it tries.
    fn serve(&mut self, now: Instant, addrs: &[[u8; 4]]) {
        let Some(port) = crate::api::port() else { return };
        for c in self.api.iter_mut() {
            let s = self.sockets.get_mut::<tcp::Socket>(c.handle);
            if !s.is_open() {
                c.reset();
                let _ = s.listen(port);
                continue;
            }
            if s.state() == tcp::State::Listen {
                continue;
            }
            let since = *c.since.get_or_insert(now);
            if now - since > Duration::from_secs(API_CONN_SECS) {
                s.abort();
                c.reset();
                continue;
            }
            if c.out.is_empty() {
                while s.can_recv() && c.inbuf.len() <= crate::command::REQUEST_MAX {
                    let room = crate::command::REQUEST_MAX + 1 - c.inbuf.len();
                    let got = s.recv(|d| {
                        let n = d.len().min(room);
                        (n, d[..n].to_vec())
                    });
                    match got {
                        Ok(d) if !d.is_empty() => c.inbuf.extend_from_slice(&d),
                        _ => break,
                    }
                }
                let peer = match s.remote_endpoint() {
                    Some(e) => match e.addr {
                        IpAddress::Ipv4(a) => a.octets(),
                    },
                    None => [0; 4],
                };
                c.out = match crate::command::request(&c.inbuf) {
                    // SYN-RECEIVED: established on the next poll.
                    crate::command::Request::Partial if s.may_recv() || s.state() == tcp::State::SynReceived => {
                        continue
                    }
                    crate::command::Request::Partial => crate::command::error(400, "the request ended early"),
                    crate::command::Request::Bad(why) => crate::command::error(400, why),
                    crate::command::Request::Done { method, path, body } => {
                        crate::api::answer(method, path, body, peer, addrs)
                    }
                };
            }
            if c.sent < c.out.len() && s.can_send() {
                c.sent += s.send_slice(&c.out[c.sent..]).unwrap_or(0);
            }
            if c.sent == c.out.len() && !c.closing {
                s.close();
                c.closing = true;
            }
        }
    }

    /// `addrs`: `Net::addresses`, taken by the caller before this NIC was
    /// borrowed (#231).
    fn poll(&mut self, now: Instant, addrs: &[[u8; 4]]) {
        // Nothing reached from here may take the stack again (#231): a
        // second `&mut Net` would alias this NIC.
        let _busy = Polling::enter();
        self.iface.poll(now, &mut self.dev, &mut self.sockets);
        self.serve(now, addrs);
        // A router that is no address, for the lease line (#286).
        let mut bad_router = None;
        let event = match self.sockets.get_mut::<dhcpv4::Socket>(self.dhcp).poll() {
            None => return,
            Some(dhcpv4::Event::Deconfigured) => None,
            Some(dhcpv4::Event::Configured(c)) => {
                let offered = c.router.map(|r| r.octets());
                let router = crate::dnsname::usable_router(offered);
                bad_router = offered.filter(|_| router.is_none());
                Some(Lease {
                    address: c.address.address().octets(),
                    prefix: c.address.prefix_len(),
                    router,
                    reply: c.packet.map(|p| p.into_inner().to_vec()),
                })
            }
        };
        match event {
            Some(l) => {
                let cidr = IpCidr::new(IpAddress::Ipv4(Ipv4Address::from(l.address)), l.prefix);
                self.iface.update_ip_addrs(|a| {
                    a.clear();
                    let _ = a.push(cidr);
                });
                match l.router {
                    Some(r) => {
                        let _ = self.iface.routes_mut().add_default_ipv4_route(Ipv4Address::from(r));
                    }
                    None => {
                        self.iface.routes_mut().remove_default_ipv4_route();
                    }
                }
                let fresh = self.lease.as_ref().is_none_or(|o| o.address != l.address);
                let offered = l
                    .reply
                    .as_deref()
                    .and_then(|r| crate::dnsname::dhcp_option(r, crate::dnsname::OPT_MTU))
                    .and_then(crate::dnsname::interface_mtu);
                self.link_mtu = crate::dnsname::link_mtu(self.snp_mtu, offered);
                self.dev.mtu = self.link_mtu as usize + 14;
                // The hosts a boot talks to next: the router, the lease's DNS
                // and NTP servers (#168).
                let mut next: Vec<[u8; 4]> = Vec::new();
                if fresh {
                    self.primed.clear();
                    next.extend(l.router);
                    if let Some(r) = l.reply.as_deref() {
                        for code in [crate::dnsname::OPT_DNS, crate::dnsname::OPT_NTP] {
                            if let Some(o) = crate::dnsname::dhcp_option(r, code) {
                                next.extend(crate::dnsname::addresses(o));
                            }
                        }
                    }
                    crate::ui::done_once(
                        crate::ui::Step::Dhcp,
                        &format!("nic {} {}/{}  MTU {}", self.index, ip_text(l.address), l.prefix, self.link_mtu),
                    );
                    uefi::println!(
                        "      nic {}: leased {}/{}{}  mtu {} ({})",
                        self.index,
                        ip_text(l.address),
                        l.prefix,
                        match (l.router, bad_router) {
                            (Some(r), _) => format!(" gw {}", ip_text(r)),
                            (None, Some(b)) => {
                                format!(", no router (DHCP offers {}, which is no address)", ip_text(b))
                            }
                            (None, None) => String::new(),
                        },
                        self.link_mtu,
                        self.mtu_reason(offered)
                    );
                }
                self.lease = Some(l);
                for a in next {
                    self.prime(a);
                }
            }
            None => {
                self.iface.update_ip_addrs(|a| a.clear());
                self.iface.routes_mut().remove_default_ipv4_route();
                if self.lease.take().is_some() {
                    uefi::println!("      nic {}: lease lost", self.index);
                }
            }
        }
    }
}

/// DHCP asks for these: mask, router, DNS, host name, domain (#23), the
/// root path that may name this machine's forge (#271), the interface MTU
/// (#165), NTP servers (#77).
static DHCP_PARAMS: [u8; 8] = [1, 3, 6, 12, 15, 17, 26, 42];

struct Net {
    nics: Vec<Nic>,
    clock: Clock,
    rng: Entropy,
    /// The NIC that reached a target last: tried first next time.
    preferred: Option<usize>,
}

struct Global(core::cell::UnsafeCell<Option<Net>>);
// Boot services are single-threaded, and nothing here is reentrant (see the
// module comment).
unsafe impl Sync for Global {}
static NET: Global = Global(core::cell::UnsafeCell::new(None));

/// Every NIC the stack opened: its SNP handle, its permanent MAC as
/// `aa:bb:…`, whether it has link now, and its MTU (the lease's, #165, else
/// the SNP's). For the inventory (#4, #167); empty before `up`.
pub fn nic_summary() -> Vec<(uefi_raw::Handle, String, bool, u32)> {
    let Ok(n) = net() else { return Vec::new() };
    n.nics
        .iter()
        .map(|c| {
            let mac: Vec<String> = c.mac[..c.mac_len.min(32)].iter().map(|b| format!("{b:02x}")).collect();
            (c.handle, mac.join(":"), c.link_up(), c.link_mtu)
        })
        .collect()
}

/// The stack. Refused while a NIC is being polled (#231, 26ccc36ac667): a
/// callback from the poll (the API's answer) taking it again would hold a
/// second `&mut Net` over the NIC the poll still has borrowed.
fn net() -> Result<&'static mut Net, String> {
    if POLLING.load(Ordering::Relaxed) {
        return Err("the network is being polled; nothing called from a poll may take it again".to_string());
    }
    unsafe { (*NET.0.get()).as_mut() }.ok_or_else(|| "the network is not up".to_string())
}

/// Set while a NIC is polled (#231).
static POLLING: AtomicBool = AtomicBool::new(false);

/// `POLLING` for one poll; cleared when dropped, as the poll returns.
struct Polling(bool);

impl Polling {
    fn enter() -> Self {
        Polling(!POLLING.swap(true, Ordering::Relaxed))
    }
}

impl Drop for Polling {
    fn drop(&mut self) {
        // Only the outermost clears it.
        if self.0 {
            POLLING.store(false, Ordering::Relaxed);
        }
    }
}

/// What `up` found, for the console.
pub struct Up {
    /// `nic 0 52:54:00:12:34:56, nic 1 …`
    pub nics: String,
    /// Where the ISN seed and the ports come from.
    pub rng: entropy::Source,
    /// Milliseconds spent waiting for an SNP to appear.
    pub waited_ms: u64,
    /// NICs the firmware would not let go of (opened shared).
    pub shared: usize,
}

/// What to tell an operator when no NIC has a UEFI driver.
pub const NO_SNP_ADVICE: &str = "no EFI_SIMPLE_NETWORK on any handle: no UEFI driver bound a NIC, even \
after connecting every handle and waiting five seconds. stormbootx needs only that (its TCP/IP is \
its own), so the NIC needs a UEFI driver: the firmware's (a NIC set to UEFI or PXE mode in setup) \
or one on the media in \\stormboot\\drivers (see scripts/build-nic-drivers.sh).";

/// Bring the stack up on every NIC: open each SNP, start it, and begin DHCP on
/// all of them. Returns as soon as that is done. Leases arrive while the first
/// connection waits (`TcpSocket::connect_within`).
///
/// A NIC driver the platform has not dispatched yet produces no SNP, and on a
/// real machine it is not always ready when this runs: on a Dell the first
/// boot option found no network and the second, seconds later, did. So with
/// no SNP this binds every handle and waits up to 5 s before giving up.
pub fn up(rng: entropy::Start) -> Result<Up, String> {
    if let Ok(n) = net() {
        return Ok(summary(n, 0));
    }
    let mut handles = snp_handles();
    let mut waited = 0u64;
    if handles.is_empty() {
        connect_all();
        handles = snp_handles();
    }
    while handles.is_empty() && waited < 5_000 {
        boot::stall(core::time::Duration::from_millis(250));
        waited += 250;
        connect_all();
        handles = snp_handles();
    }
    if handles.is_empty() {
        return Err(NO_SNP_ADVICE.into());
    }

    let clock = Clock::calibrate();
    // Every SNP call from here on is watched (#88).
    if let Err(st) = snpwatch::arm(clock.per_ms) {
        uefi::println!("      snp watch : not armed ({st:?}); a hung NIC driver call will not be named");
    }
    let mut rng = Entropy::new(rng, machine_mac().map(|(m, _)| m));
    let mut nics = Vec::new();
    for (index, &handle) in handles.iter().enumerate() {
        match open_nic(index, handle, &clock, &mut rng) {
            Ok(nic) => {
                uefi::println!(
                    "      nic {index}: mac {}  mtu {}  link {}{}",
                    mac_text(&nic.mac[..nic.mac_len]),
                    nic.link_mtu,
                    if nic.link_up() { "UP" } else { "down/unknown" },
                    if nic.own.exclusive { "" } else { "  (shared: the firmware kept it)" }
                );
                nics.push(nic);
            }
            Err(e) => uefi::println!("      nic {index}: not used ({e})"),
        }
    }
    if nics.is_empty() {
        return Err(format!("{} NIC(s) have an SNP, and none of them would start", handles.len()));
    }
    let n = unsafe { &mut *NET.0.get() }.insert(Net { nics, clock, rng, preferred: None });
    Ok(summary(n, waited))
}

fn summary(n: &Net, waited_ms: u64) -> Up {
    let nics = n
        .nics
        .iter()
        .map(|c| format!("nic {} {}", c.index, mac_text(&c.mac[..c.mac_len])))
        .collect::<Vec<_>>()
        .join(", ");
    Up {
        nics,
        rng: n.rng.source,
        waited_ms,
        shared: n.nics.iter().filter(|c| !c.own.exclusive).count(),
    }
}

fn open_nic(index: usize, handle: uefi_raw::Handle, clock: &Clock, rng: &mut Entropy) -> Result<Nic, String> {
    let bs = bs().ok_or("no boot services")?;
    // Named before anything calls into it, so a driver that hangs in Start is
    // the last line on the console rather than a silence (#88).
    let driver = snpwatch::driver_of(handle);
    uefi::println!("      nic {index}: driver {}", driver.as_deref().unwrap_or("unknown (nothing on the handle names it)"));
    snpwatch::set_name(index, driver.as_deref().unwrap_or(""));
    let mut iface: *mut core::ffi::c_void = ptr::null_mut();
    let st = unsafe {
        (bs.open_protocol)(
            handle,
            &SNP as *const Guid as *const uefi_raw::Guid,
            &mut iface,
            boot::image_handle().as_ptr(),
            ptr::null_mut(),
            OPEN_EXCLUSIVE,
        )
    };
    let exclusive = st == Status::SUCCESS && !iface.is_null();
    // From here every early return gives the NIC back (#231).
    let own = SnpOpen { index, handle, exclusive, given: false };
    if !exclusive {
        iface = handle_protocol(handle, &SNP).ok_or("no SNP interface")?;
    }
    let snp = iface as *const SimpleNetworkProtocol;
    let mode = || unsafe { &*(*snp).mode };
    unsafe {
        if (*snp).mode.is_null() {
            return Err("SNP has no mode".into());
        }
        if mode().state == NetworkState::STOPPED {
            let _c = snpwatch::enter(index, Snp::Start);
            let s = ((*snp).start)(snp);
            if s != Status::SUCCESS && s != Status::ALREADY_STARTED {
                return Err(format!("SNP Start: {s:?}"));
            }
        }
        if mode().state == NetworkState::STARTED {
            let _c = snpwatch::enter(index, Snp::Initialize);
            let s = ((*snp).initialize)(snp, 0, 0);
            if s != Status::SUCCESS {
                return Err(format!("SNP Initialize: {s:?}"));
            }
        }
        let want = ReceiveFlags::UNICAST | ReceiveFlags::BROADCAST;
        let _c = snpwatch::enter(index, Snp::ReceiveFilters);
        let s = ((*snp).receive_filters)(snp, want, ReceiveFlags::empty(), Boolean::FALSE, 0, ptr::null());
        if s != Status::SUCCESS {
            // A driver that cannot filter can usually still be promiscuous.
            let _ = ((*snp).receive_filters)(
                snp,
                want | ReceiveFlags::PROMISCUOUS,
                ReceiveFlags::empty(),
                Boolean::FALSE,
                0,
                ptr::null(),
            );
        }
    }
    // A test build fails this NIC here, after its open and start, as a
    // driver that will not start would (#231: tests/nicfail-ovmf.sh). No
    // golden sets it.
    if option_env!("STORMBOOTX_NET_TEST_FAIL").and_then(|v| v.parse::<usize>().ok()) == Some(index) {
        return Err("failed on purpose after its exclusive open (STORMBOOTX_NET_TEST_FAIL, a test build)".into());
    }
    let m = mode();
    if m.hw_address_size != 6 || m.media_header_size != 14 {
        return Err(format!(
            "not Ethernet (address {} bytes, header {})",
            m.hw_address_size, m.media_header_size
        ));
    }
    let link_mtu = if (576..=65_535).contains(&m.max_packet_size) { m.max_packet_size } else { 1500 };
    let mtu = link_mtu as usize + 14;
    let mut dev = SnpDevice {
        snp,
        rx: vec![0u8; mtu.max(1514) + 64],
        tx: TxQueue { snp, nic: index, inflight: Vec::new(), dhcp_out: 0 },
        mtu,
        frames_in: 0,
        dhcp_in: 0,
    };
    let mut cur = [0u8; 6];
    cur.copy_from_slice(&m.current_address.0[..6]);
    let mut cfg = Config::new(HardwareAddress::Ethernet(EthernetAddress(cur)));
    cfg.random_seed = rng.next_u64();
    let iface = Interface::new(cfg, &mut dev, clock.now());

    let mut sockets = SocketSet::new(Vec::new());
    let mut dhcp = dhcpv4::Socket::new();
    dhcp.set_parameter_request_list(&DHCP_PARAMS);
    // The reply is kept for its options (#23). 'static because the socket is.
    dhcp.set_receive_packet_buffer(alloc::boxed::Box::leak(vec![0u8; 1500].into_boxed_slice()));
    let mut retry = dhcp.get_retry_config();
    // A 25G link takes seconds to train after Initialize, and a DISCOVER sent
    // into a dark link is lost: ask again every 2 s, not every 10.
    retry.discover_timeout = Duration::from_secs(2);
    retry.initial_request_timeout = Duration::from_secs(2);
    dhcp.set_retry_config(retry);
    let dhcp = sockets.add(dhcp);
    let api = (0..API_SOCKETS)
        .map(|_| ApiConn {
            handle: sockets.add(tcp::Socket::new(
                tcp::SocketBuffer::new(vec![0u8; 16 * 1024]),
                tcp::SocketBuffer::new(vec![0u8; 32 * 1024]),
            )),
            inbuf: Vec::new(),
            out: Vec::new(),
            sent: 0,
            closing: false,
            since: None,
        })
        .collect();

    let mut mac = [0u8; 32];
    mac.copy_from_slice(&m.permanent_address.0);
    Ok(Nic {
        index,
        handle,
        own,
        mac,
        mac_len: 6,
        link_mtu,
        snp_mtu: link_mtu,
        driver,
        dev,
        iface,
        sockets,
        dhcp,
        lease: None,
        primed: Vec::new(),
        hw: cur,
        api,
    })
}

impl Net {
    fn poll_all(&mut self) {
        let now = self.clock.now();
        let addrs = self.addresses();
        for nic in self.nics.iter_mut() {
            nic.poll(now, &addrs);
        }
    }

    /// Every leased address, before any NIC is borrowed for a poll (#231).
    fn addresses(&self) -> Vec<[u8; 4]> {
        self.nics.iter().filter_map(|c| c.lease.as_ref().map(|l| l.address)).collect()
    }

    /// Every NIC's link and what DHCP has seen on it, for the line printed
    /// while no NIC holds a lease: `nic 0 link UP, DHCP 2 out 0 in, 14 frames
    /// in`. Frames in with no DHCP in means the wire works and no server
    /// answered; no frames in at all, a dark or unattached wire.
    fn lease_progress(&self) -> String {
        self.nics
            .iter()
            .map(|c| {
                format!(
                    "nic {} link {}, DHCP {} out {} in, {} frames in",
                    c.index,
                    if c.link_up() { "UP" } else { "down" },
                    c.dev.tx.dhcp_out,
                    c.dev.dhcp_in,
                    c.dev.frames_in
                )
            })
            .collect::<Vec<_>>()
            .join("; ")
    }

    /// NIC positions in the order worth trying: the one that worked last,
    /// then link up, then the larger MTU, then enumeration order.
    fn order(&self) -> Vec<usize> {
        let mut o: Vec<usize> = (0..self.nics.len()).collect();
        o.sort_by_key(|&i| {
            let n = &self.nics[i];
            (self.preferred != Some(i), !n.link_up(), u32::MAX - n.link_mtu, i)
        });
        o
    }
}

/// Give every NIC back to the firmware: close the exclusive opens and
/// reconnect, so a boot option after this one finds the firmware's own stack.
/// Called on the fall-through. The stack is gone afterwards.
pub fn release() {
    snpwatch::close();
    let Some(mut n) = (unsafe { (*NET.0.get()).take() }) else { return };
    // Said on the console (#68): on metal, the line is the only evidence a
    // fall-through left the NICs to the next boot option.
    let mut given = 0;
    for nic in n.nics.iter_mut() {
        match nic.own.give_back() {
            Some(uefi_raw::Status::SUCCESS) => given += 1,
            Some(closed) => uefi::println!("net         : nic {}: SNP not closed ({closed:?})", nic.index),
            None => {}
        }
    }
    uefi::println!(
        "net         : {given} of {} NIC(s) given back to the firmware (exclusive SNP closed, reconnected)",
        n.nics.len()
    );
    // Frames still queued stay allocated: the NICs may yet read them.
    core::mem::forget(n);
}

/// The DHCP reply that gave the NIC with this permanent MAC its lease, header
/// onwards, for its options (#23).
pub fn dhcp_reply(mac: &[u8], mac_len: usize) -> Option<Vec<u8>> {
    let n = net().ok()?;
    let nic = n.nics.iter().find(|c| mac_len > 0 && c.mac[..mac_len] == mac[..mac_len])?;
    nic.lease.as_ref()?.reply.clone()
}

/// The NIC a request goes out on when it is not a TCP connection: the one
/// that reached a target last, else the best-ranked NIC with a lease.
fn leased_nic(n: &Net) -> Option<usize> {
    n.preferred
        .filter(|&i| n.nics[i].lease.is_some())
        .or_else(|| n.order().into_iter().find(|&i| n.nics[i].lease.is_some()))
}

/// The NIC to send to `dest` from: `leased_nic`'s choice if its lease has a
/// way there, else the first in order whose lease has (#286).
fn nic_to(n: &Net, dest: [u8; 4]) -> Option<usize> {
    let first = leased_nic(n);
    first
        .filter(|&i| n.nics[i].reaches(dest))
        .or_else(|| n.order().into_iter().find(|&i| n.nics[i].reaches(dest)))
        .or(first)
}

/// Whether any NIC holds a lease. Nothing waits for one here: the clock
/// (#77) is set on a network that is already up, or not at all.
pub fn leased() -> bool {
    net().is_ok_and(|n| n.nics.iter().any(|c| c.lease.is_some()))
}

/// Wait up to `secs` for some NIC to hold a lease, pumping the stack, with
/// the #88 progress line once a second. `true` when one does. For a reader
/// of the lease's options that runs before any connection has waited for
/// DHCP: the self-update's DNS server (#148).
pub fn wait_lease(secs: u32) -> bool {
    let Ok(n) = net() else { return false };
    let start = n.clock.now();
    let deadline = start + Duration::from_secs(secs as u64);
    let mut note = start + Duration::from_secs(1);
    loop {
        n.poll_all();
        if n.nics.iter().any(|c| c.lease.is_some()) {
            return true;
        }
        let now = n.clock.now();
        if now >= deadline {
            return false;
        }
        if now >= note {
            uefi::println!("    waiting for a lease ({} s): {}", (now - start).secs(), n.lease_progress());
            note = now + Duration::from_secs(1);
        }
    }
}

/// Bring the stack up if nothing has, and wait for a first lease: what
/// `connect_within` waits for, and the same words when none comes. For a
/// connection whose own budget must not be spent on DHCP (#183).
pub fn lease_within(secs: u32) -> Result<(), String> {
    if net().is_err() {
        up(crate::config::stated_rng())?;
    }
    if wait_lease(secs) {
        return Ok(());
    }
    Err(format!(
        "no address after {secs} s: nothing answered DHCP on any of {} NIC(s)",
        net()?.nics.len()
    ))
}

/// Milliseconds on the stack's clock (the TSC, calibrated at `up`): a
/// monotonic time for deadlines that must count every call between them
/// (#238's hold). 0 before the stack is up.
pub fn now_ms() -> u64 {
    net().map(|n| n.clock.now().total_millis().max(0) as u64).unwrap_or(0)
}

/// Pump the stack for `ms` milliseconds: leases, the log's sends and the
/// API's connections (#167). The hold loop's heartbeat.
pub fn pump(ms: u64) {
    let Ok(n) = net() else {
        boot::stall(core::time::Duration::from_millis(ms));
        return;
    };
    let until = n.clock.now() + Duration::from_millis(ms);
    while n.clock.now() < until {
        n.poll_all();
    }
}

/// Every leased address, `nic N a.b.c.d`, for the line that says where the
/// API answers (#167).
pub fn addresses() -> Vec<[u8; 4]> {
    let Ok(n) = net() else { return Vec::new() };
    n.addresses()
}

/// The leased addresses whose NIC has an API socket open (listening, or with
/// a client on it): where the API can be reached now (#294).
pub fn api_addresses() -> Vec<[u8; 4]> {
    let Ok(n) = net() else { return Vec::new() };
    n.nics
        .iter()
        .filter(|c| c.api.iter().any(|a| c.sockets.get::<tcp::Socket>(a.handle).is_open()))
        .filter_map(|c| c.lease.as_ref().map(|l| l.address))
        .collect()
}

/// Every NIC's DHCP reply, `(nic index, reply)`, for the NICs that hold a
/// lease: where a reservation's own forge is read (#271).
pub fn lease_replies() -> Vec<(usize, Vec<u8>)> {
    let Ok(n) = net() else { return Vec::new() };
    n.nics
        .iter()
        .filter_map(|c| Some((c.index, c.lease.as_ref()?.reply.clone()?)))
        .collect()
}

/// After a first lease, wait up to `secs` more for every NIC with link to
/// hold one too (#271): a reservation's forge may be on the NIC that leases
/// second, and reading only the first would claim from the default forge.
/// Returns the seconds waited. Costs time only on a machine with a NIC that
/// has link and never leases; the link read here only shortens a wait.
pub fn settle_leases(secs: u32) -> u64 {
    let Ok(n) = net() else { return 0 };
    let start = n.clock.now();
    let deadline = start + Duration::from_secs(secs as u64);
    loop {
        n.poll_all();
        if n.nics.iter().all(|c| c.lease.is_some() || !c.link_up()) {
            break;
        }
        if n.clock.now() >= deadline {
            break;
        }
    }
    (n.clock.now() - start).secs()
}

/// The DHCP reply of the NIC `udp_exchange` would use, for its options
/// (42, 6; #77).
pub fn leased_reply() -> Option<Vec<u8>> {
    let n = net().ok()?;
    let i = leased_nic(n)?;
    n.nics[i].lease.as_ref()?.reply.clone()
}

/// 64 random bits from the stack's generator: an SNTP nonce, a DNS id.
pub fn random_u64() -> Option<u64> {
    Some(net().ok()?.rng.next_u64())
}

/// Send one UDP datagram to `server:port` and wait up to `ms` for a reply from
/// that address and port that `accept` takes. Returns the reply and the
/// microseconds from the send to its arrival (half of it is the SNTP path
/// delay, #77).
///
/// One datagram, no retransmission: the caller decides whether to try again.
/// The first send to an address whose MAC is not known yet waits on ARP, and
/// smoltcp holds the datagram meanwhile.
pub fn udp_exchange(
    server: [u8; 4],
    port: u16,
    request: &[u8],
    ms: u64,
    mut accept: impl FnMut(&[u8]) -> bool,
) -> Result<(Vec<u8>, u64), String> {
    let n = net()?;
    let i = nic_to(n, server).ok_or("no NIC holds a lease")?;
    let local = local_port(&mut n.rng);
    let mut s = udp::Socket::new(
        udp::PacketBuffer::new(vec![udp::PacketMetadata::EMPTY; 4], vec![0u8; 4096]),
        udp::PacketBuffer::new(vec![udp::PacketMetadata::EMPTY; 2], vec![0u8; 1024]),
    );
    s.bind(local).map_err(|e| format!("bind: {e:?}"))?;
    let dest = (IpAddress::Ipv4(Ipv4Address::from(server)), port);
    s.send_slice(request, dest).map_err(|e| format!("send: {e:?}"))?;
    n.nics[i].prime(server);
    let h = n.nics[i].sockets.add(s);
    let sent = n.clock.now();
    let deadline = sent + Duration::from_millis(ms);
    let mut buf = vec![0u8; 2048];
    let result = loop {
        n.poll_all();
        let now = n.clock.now();
        let sock = n.nics[i].sockets.get_mut::<udp::Socket>(h);
        let mut got = None;
        while let Ok((k, meta)) = sock.recv_slice(&mut buf) {
            let from_server = meta.endpoint.addr == IpAddress::Ipv4(Ipv4Address::from(server))
                && meta.endpoint.port == port;
            if from_server && accept(&buf[..k]) {
                got = Some(buf[..k].to_vec());
                break;
            }
        }
        if let Some(reply) = got {
            break Ok((reply, (now - sent).total_micros()));
        }
        if now >= deadline {
            break Err(format!("no answer from {}:{port} within {ms} ms", ip_text(server)));
        }
    };
    n.nics[i].sockets.remove(h);
    result
}

/// Send `frames` to `dest:port`, one datagram each, and expect nothing back:
/// the log (#162). On every NIC with a lease when `every_nic` (the group:
/// each link has its own watchers), else on the one `udp_exchange` would
/// use. `ttl` is the IP TTL (the group's is 4). Gives up after `ms` on a
/// NIC, as a unicast target whose ARP is never answered would hold the
/// datagrams forever.
pub fn udp_send(dest: [u8; 4], port: u16, frames: &[Vec<u8>], every_nic: bool, ttl: Option<u8>, ms: u64) {
    let Ok(n) = net() else { return };
    let nics: Vec<usize> = if every_nic {
        (0..n.nics.len()).filter(|&i| n.nics[i].lease.is_some()).collect()
    } else {
        nic_to(n, dest).into_iter().collect()
    };
    let to = dest;
    let dest = (IpAddress::Ipv4(Ipv4Address::from(dest)), port);
    for i in nics {
        let local = local_port(&mut n.rng);
        let mut s = udp::Socket::new(
            udp::PacketBuffer::new(vec![udp::PacketMetadata::EMPTY; 1], vec![0u8; 64]),
            udp::PacketBuffer::new(vec![udp::PacketMetadata::EMPTY; 64], vec![0u8; 64 * 1024]),
        );
        s.set_hop_limit(ttl);
        if s.bind(local).is_err() {
            continue;
        }
        n.nics[i].prime(to);
        let h = n.nics[i].sockets.add(s);
        let deadline = n.clock.now() + Duration::from_millis(ms);
        let mut queued = 0;
        loop {
            let sock = n.nics[i].sockets.get_mut::<udp::Socket>(h);
            while queued < frames.len() && sock.send_slice(&frames[queued], dest).is_ok() {
                queued += 1;
            }
            n.poll_all();
            let sock = n.nics[i].sockets.get_mut::<udp::Socket>(h);
            if queued == frames.len() && sock.send_queue() == 0 {
                break;
            }
            if n.clock.now() >= deadline {
                break;
            }
        }
        n.nics[i].sockets.remove(h);
    }
}

/// Wait up to `secs` for leases, then print what every NIC holds. The shell's
/// `state` and `dhcp`.
pub fn show(secs: u32) {
    let Ok(n) = net() else {
        uefi::println!("  the stack is not up");
        return;
    };
    let until = n.clock.now() + Duration::from_secs(secs as u64);
    while n.clock.now() < until && n.nics.iter().any(|c| c.lease.is_none()) {
        n.poll_all();
    }
    for c in n.nics.iter() {
        let lease = match &c.lease {
            Some(l) => format!(
                "{}/{}{}",
                ip_text(l.address),
                l.prefix,
                l.router.map(|r| format!(" gw {}", ip_text(r))).unwrap_or_default()
            ),
            None => format!(
                "no lease — nothing answered DHCP (DHCP {} out {} in, {} frames in)",
                c.dev.tx.dhcp_out, c.dev.dhcp_in, c.dev.frames_in
            ),
        };
        uefi::println!(
            "  nic {}: {}  {}  link {}{}",
            c.index,
            mac_text(&c.mac[..c.mac_len]),
            lease,
            if c.link_up() { "UP" } else { "down" },
            if n.preferred == Some(c.index) { "  (reached the last target)" } else { "" }
        );
    }
}

// ------------------------------------------------------------------ sockets

/// A blocking TCP connection. Everything above this wants ordinary blocking
/// reads and writes (the NVMe state machine is hard enough without an
/// executor underneath it), so each call polls the stack until it is done or
/// its time is up.
pub struct TcpSocket {
    nic: usize,
    handle: SocketHandle,
    /// How long one operation may make no progress.
    secs: u32,
    /// `read_to_end` says while the reply has not begun (`patient`).
    progress: bool,
    /// The clock's millisecond (`now_ms`) past which no operation waits on,
    /// progress or none (#238: a hold's record read ends within the hold).
    until: Option<u64>,
}

const RX_BUFFER: usize = 256 * 1024;
const TX_BUFFER: usize = 64 * 1024;

impl TcpSocket {
    /// Connect, waiting up to 30 s on each operation: the NVMe path's budget.
    pub fn connect(remote: [u8; 4], port: u16) -> Result<Self, String> {
        Self::connect_within(remote, port, 30)
    }

    /// Connect within `secs`, which also covers waiting for a lease.
    ///
    /// A server has more than one NIC, and the one with a cable to the target
    /// is not the first handle: a 1 GbE management port sits in front of the
    /// 25 GbE storage port. So every NIC runs DHCP at once, and the connection
    /// is tried on each NIC with a lease in `Net::order`. Each try gets 5 s
    /// while another NIC is left to try. A reset is an answer, not a wrong
    /// wire: the target was reached and nothing listens on that port.
    pub fn connect_within(remote: [u8; 4], port: u16, secs: u32) -> Result<Self, String> {
        Self::connect_on(remote, port, secs, secs, false)
    }

    /// Connect as `connect_within`, but never give up before every NIC with a
    /// lease has had its own bounded try (7e4c6aff3459, #239): `secs` is the
    /// least the connect waits, and past it each leased NIC not yet tried
    /// still gets its 5 s, and a try in flight finishes. With four leased NICs
    /// and only the fourth on the engine's wire, a fixed 15 s went to the
    /// first three and the fourth was never asked. `reply_secs` bounds each
    /// later operation on the socket, apart from the connect.
    pub fn connect_each(remote: [u8; 4], port: u16, secs: u32, reply_secs: u32) -> Result<Self, String> {
        Self::connect_on(remote, port, secs, reply_secs, true)
    }

    fn connect_on(remote: [u8; 4], port: u16, secs: u32, reply_secs: u32, each: bool) -> Result<Self, String> {
        let per_nic = Duration::from_secs(5);
        if net().is_err() {
            up(crate::config::stated_rng())?;
        }
        let n = net()?;
        let start = n.clock.now();
        let deadline = start + Duration::from_secs(secs as u64);
        let mut tried = vec![false; n.nics.len()];
        // Which NICs have had a try at all, never reset by a second round.
        let mut turned = vec![false; n.nics.len()];
        let mut attempt: Option<(usize, SocketHandle, Instant)> = None;
        let mut last = String::new();
        let mut note = start + Duration::from_secs(1);

        loop {
            n.poll_all();
            let now = n.clock.now();
            // A boot waiting for DHCP must not look like a dead console (#88):
            // once a second until some NIC holds a lease.
            if now >= note && n.nics.iter().all(|c| c.lease.is_none()) {
                uefi::println!("    waiting for a lease ({} s): {}", (now - start).secs(), n.lease_progress());
                note = now + Duration::from_secs(1);
            }
            if let Some((i, h, t0)) = attempt {
                let state = n.nics[i].sockets.get::<tcp::Socket>(h).state();
                match state {
                    tcp::State::Established => {
                        if n.preferred != Some(i) {
                            if n.nics.len() > 1 {
                                uefi::println!(
                                    "    nic {i} ({}) reached {}:{port}",
                                    mac_text(&n.nics[i].mac[..6]),
                                    ip_text(remote)
                                );
                            }
                            n.preferred = Some(i);
                        }
                        return Ok(TcpSocket { nic: i, handle: h, secs: reply_secs, progress: false, until: None });
                    }
                    tcp::State::Closed => {
                        n.nics[i].sockets.remove(h);
                        return Err(format!(
                            "{}:{port} refused the connection (reset)",
                            ip_text(remote)
                        ));
                    }
                    _ => {
                        let others = n.nics.iter().enumerate().any(|(j, c)| {
                            j != i && !tried[j] && c.reaches(remote)
                        });
                        // Past the deadline, `each` still lets this try have
                        // its own 5 s; a NIC tried in time keeps the rest.
                        let limit = if others {
                            per_nic
                        } else if each && deadline < t0 + per_nic {
                            per_nic
                        } else {
                            deadline - t0
                        };
                        if now - t0 >= limit || (now >= deadline && !(each && now - t0 < per_nic)) {
                            n.nics[i].sockets.get_mut::<tcp::Socket>(h).abort();
                            let addrs = n.addresses();
                            n.nics[i].poll(now, &addrs);
                            n.nics[i].sockets.remove(h);
                            last = format!("nic {i}: no answer from {}:{port}", ip_text(remote));
                            tried[i] = true;
                            attempt = None;
                        }
                    }
                }
            }
            if now >= deadline {
                // Under `each`, a try in flight finishes, and a leased NIC
                // that has had none still gets one.
                let owed = each
                    && (attempt.is_some()
                        || n.nics.iter().enumerate().any(|(j, c)| c.lease.is_some() && !turned[j]));
                if !owed {
                    break;
                }
                if attempt.is_none() {
                    tried.iter_mut().zip(&turned).for_each(|(t, &u)| *t = u);
                }
            }
            if attempt.is_none() {
                let order = n.order();
                let mut leased = order.iter().filter(|&&i| n.nics[i].lease.is_some()).peekable();
                if leased.peek().is_some() && leased.all(|&i| tried[i]) {
                    // Every NIC with a lease has had its turn: go round again.
                    tried.iter_mut().for_each(|t| *t = false);
                }
                if let Some(&i) = order.iter().find(|&&i| !tried[i] && n.nics[i].lease.is_some()) {
                    turned[i] = true;
                    if !n.nics[i].reaches(remote) {
                        // Not a wire to wait on: nothing could leave (#286).
                        // Another NIC's reason, if there is one, says more.
                        if last.is_empty() {
                            last = format!("nic {i}: no route to {} (its lease has no router)", ip_text(remote));
                        }
                        tried[i] = true;
                        continue;
                    }
                    let local = local_port(&mut n.rng);
                    let nic = &mut n.nics[i];
                    nic.prime(remote);
                    let mut s = tcp::Socket::new(
                        tcp::SocketBuffer::new(vec![0u8; RX_BUFFER]),
                        tcp::SocketBuffer::new(vec![0u8; TX_BUFFER]),
                    );
                    // PDUs and requests go out whole and at once; ACKs go back
                    // at once, or a 128 KiB read waits on delayed ACKs.
                    s.set_nagle_enabled(false);
                    s.set_ack_delay(None);
                    let dest = (IpAddress::Ipv4(Ipv4Address::from(remote)), port);
                    match s.connect(nic.iface.context(), dest, local) {
                        Ok(()) => {
                            let h = nic.sockets.add(s);
                            attempt = Some((i, h, now));
                        }
                        Err(e) => {
                            last = format!("nic {i}: connect: {e:?}");
                            tried[i] = true;
                        }
                    }
                }
            }
        }

        if let Some((i, h, _)) = attempt {
            n.nics[i].sockets.get_mut::<tcp::Socket>(h).abort();
            n.nics[i].sockets.remove(h);
        }
        let leased = n.nics.iter().filter(|c| c.lease.is_some()).count();
        let spent = (n.clock.now() - start).secs();
        if leased == 0 {
            return Err(format!(
                "no address after {spent} s: nothing answered DHCP on any of {} NIC(s)",
                n.nics.len()
            ));
        }
        Err(if last.is_empty() {
            format!("{}:{port} did not answer within {spent} s", ip_text(remote))
        } else {
            format!("{last} — after {spent} s, {leased} of {} NIC(s) leased", n.nics.len())
        })
    }

    fn with<R>(&self, f: impl FnOnce(&mut tcp::Socket<'static>, &Clock) -> R) -> Result<R, String> {
        let n = net()?;
        let addrs = n.addresses();
        let nic = &mut n.nics[self.nic];
        nic.poll(n.clock.now(), &addrs);
        Ok(f(nic.sockets.get_mut::<tcp::Socket>(self.handle), &n.clock))
    }

    /// Queue all of `data` for sending. Returns once the stack has taken it,
    /// not once it is acknowledged, as `EFI_TCP4.Transmit` did.
    pub fn send(&mut self, data: &[u8]) -> Result<(), String> {
        let mut off = 0;
        let limit = Duration::from_secs(self.secs as u64);
        let mut last = net()?.clock.now();
        while off < data.len() {
            let (sent, now) = self.with(|s, clock| {
                if !s.may_send() {
                    return (Err("the connection closed while sending".to_string()), clock.now());
                }
                (s.send_slice(&data[off..]).map_err(|e| format!("send: {e:?}")), clock.now())
            })?;
            let k = sent?;
            if k > 0 {
                off += k;
                last = now;
            } else if now - last > limit || self.past(now) {
                return Err("transmit timed out".into());
            }
        }
        // Put it on the wire now rather than at the next read.
        self.with(|_, _| ())
    }

    /// Read exactly `n` bytes. Every PDU header and payload length in NVMe/TCP
    /// is known in advance, so this is the primitive that layer wants.
    pub fn read_exact(&mut self, n: usize) -> Result<Vec<u8>, String> {
        let mut out = vec![0u8; n];
        self.read_into(&mut out)?;
        Ok(out)
    }

    /// Fill `out` exactly: `read_exact` into the caller's buffer, which is
    /// what the NVMe/TCP initiator's `Transport` asks for (#10).
    pub fn read_into(&mut self, out: &mut [u8]) -> Result<(), String> {
        let n = out.len();
        let mut got = 0;
        let limit = Duration::from_secs(self.secs as u64);
        let mut last = net()?.clock.now();
        while got < n {
            let (r, now) = self.with(|s, clock| {
                let r = if s.can_recv() {
                    s.recv_slice(&mut out[got..]).map_err(|e| format!("receive: {e:?}"))
                } else if !s.may_recv() {
                    Err("connection closed mid-read".to_string())
                } else {
                    Ok(0)
                };
                (r, clock.now())
            })?;
            let k = r?;
            if k > 0 {
                got += k;
                last = now;
            } else if now - last > limit || self.past(now) {
                return Err(format!("receive timed out ({got} of {n} bytes)"));
            }
        }
        Ok(())
    }

    /// Wait up to `secs` for each read from now on, and say every 10 s that
    /// the reply has not begun. For a request the far end may take a while
    /// to answer: a claim mints a clone (#157).
    pub fn patient(&mut self, secs: u32) {
        self.secs = secs;
        self.progress = true;
    }

    /// No operation on this socket waits past `ms` on `now_ms`'s clock,
    /// whatever its progress (d5f305f99f7a, #238).
    pub fn until(&mut self, ms: u64) {
        self.until = Some(ms);
    }

    fn past(&self, now: Instant) -> bool {
        self.until.is_some_and(|u| now.total_millis().max(0) as u64 >= u)
    }

    /// Read until the peer closes, or `limit` bytes. Used for one HTTP
    /// response (`Connection: close`); NVMe reads exact lengths instead.
    ///
    /// A reply that never began, or stopped, is an error that says so, and
    /// so is a close before any byte: an empty buffer is never a response
    /// (#157: a claim forge took over 30 s to answer read as `no HTTP status
    /// line`, the same words as a connection forge had closed).
    pub fn read_to_end(&mut self, limit: usize) -> Result<Vec<u8>, String> {
        let mut out = Vec::new();
        let mut buf = vec![0u8; 8192];
        let wait = Duration::from_secs(self.secs as u64);
        let start = net()?.clock.now();
        let mut last = start;
        let mut note = start + Duration::from_secs(10);
        while out.len() < limit {
            let (r, now) = self.with(|s, clock| {
                let r = if s.can_recv() {
                    s.recv_slice(&mut buf).map_err(|e| format!("failed a receive ({e:?})"))
                } else if !s.may_recv() {
                    Err(format!("closed ({})", s.state()))
                } else {
                    Ok(0)
                };
                (r, clock.now())
            })?;
            match r {
                Err(why) if out.is_empty() => {
                    return Err(format!("the connection {why} with no reply after {} s", (now - start).secs()));
                }
                Err(_) => break,
                _ if self.past(now) => {
                    return Err(format!(
                        "no whole reply within its time ({} bytes after {} s)",
                        out.len(),
                        (now - start).secs()
                    ));
                }
                Ok(0) if now - last > wait => {
                    return Err(if out.is_empty() {
                        format!("no reply within {} s (the request was sent)", self.secs)
                    } else {
                        format!("the reply stopped after {} bytes ({} s with nothing more)", out.len(), self.secs)
                    });
                }
                Ok(0) => {
                    if self.progress && out.is_empty() && now >= note {
                        uefi::println!("    waiting for the reply ({} s)", (now - start).secs());
                        note = now + Duration::from_secs(10);
                    }
                }
                Ok(k) => {
                    out.extend_from_slice(&buf[..k]);
                    last = now;
                }
            }
        }
        Ok(out)
    }

    /// The MTU of the NIC this connection runs over, in bytes, excluding the
    /// media header: the lease's (#165), within what its SNP carries.
    pub fn link_mtu(&self) -> Option<u32> {
        Some(net().ok()?.nics.get(self.nic)?.link_mtu)
    }

    /// Which wire this connection is on: its NIC's permanent MAC (and that
    /// address's length) and the address it leased.
    ///
    /// The DHCP name (#23) is read from *this* NIC's lease, because a server
    /// with a management port and a storage port may hold a different
    /// reservation on each, and the one that reached the engine is the one the
    /// machine is booting as.
    pub fn interface(&self) -> Option<([u8; 32], usize, [u8; 4])> {
        let nic = net().ok()?.nics.get(self.nic)?;
        Some((nic.mac, nic.mac_len, nic.lease.as_ref()?.address))
    }
}

impl Drop for TcpSocket {
    fn drop(&mut self) {
        let Ok(n) = net() else { return };
        let now = n.clock.now();
        let addrs = n.addresses();
        let Some(nic) = n.nics.get_mut(self.nic) else { return };
        nic.sockets.get_mut::<tcp::Socket>(self.handle).abort();
        // Once, so the reset goes out.
        nic.poll(now, &addrs);
        nic.sockets.remove(self.handle);
    }
}
