#!/usr/bin/env python3
"""The other end of a QEMU UDP-socket NIC (`-netdev dgram`): one Ethernet
frame per datagram. Used by tests/ping-ovmf.sh (#217) and tests/net-ovmf.sh's
portal boots (#271).

- It is 10.9.0.1 and answers ARP for it.
- It leases the guest 10.9.0.10 (DHCP offer and ack, router and server
  10.9.0.1), with option 17 when `--root-path TEXT` is given: the
  reservation's root path, as microdns sends one (#271).
- `--tcp rst` answers every TCP SYN with a RST, so a claim fails at once;
  `--tcp drop` (the default) ignores it, so a connection on this NIC times
  out and another NIC is tried (a RST is an answer; stormbootx then stops).
- `--router A.B.C.D`: option 3 names this router instead of 10.9.0.1; microdns
  sent the X9 blades' second NIC `0.0.0.0` (#286).
- `--far-ping`: from the lease on, an ICMP echo every 0.3 s from 10.77.0.9,
  which is off the guest's subnet, so its answer needs a router (#286).
- `--mtu N`: option 26, the interface MTU, in the offer and the ack (#165).
- `--ping`: once the guest holds its lease, five ICMP echoes to 10.9.0.10,
  then `ping: N/5 replied` in the log and exit (#217).

usage: dhcp-peer.py GUEST_PORT PEER_PORT LOG [--root-path TEXT] [--mtu N] [--router IP]
       [--tcp rst|drop] [--ping] [--far-ping]
"""
import argparse, socket, struct, time

ap = argparse.ArgumentParser()
ap.add_argument("guest_port", type=int)
ap.add_argument("peer_port", type=int)
ap.add_argument("log")
ap.add_argument("--root-path")
ap.add_argument("--mtu", type=int)
ap.add_argument("--router", default="10.9.0.1")
ap.add_argument("--far-ping", action="store_true")
ap.add_argument("--tcp", choices=("rst", "drop"), default="drop")
ap.add_argument("--ping", action="store_true")
args = ap.parse_args()

ME_MAC = bytes.fromhex("525400009901")
ME_IP, GUEST_IP = socket.inet_aton("10.9.0.1"), socket.inet_aton("10.9.0.10")
log = open(args.log, "a", buffering=1)
s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
s.bind(("127.0.0.1", args.peer_port))
s.settimeout(0.2)


def csum(b):
    if len(b) % 2:
        b += b"\0"
    t = sum(struct.unpack("!%dH" % (len(b) // 2), b))
    while t >> 16:
        t = (t & 0xffff) + (t >> 16)
    return (~t) & 0xffff


def send(dst_mac, ethertype, payload):
    s.sendto(dst_mac + ME_MAC + struct.pack("!H", ethertype) + payload, ("127.0.0.1", args.guest_port))


def ip(dst, proto, body, src=ME_IP):
    h = struct.pack("!BBHHHBBH4s4s", 0x45, 0, 20 + len(body), 0, 0, 64, proto, 0, src, dst)
    h = h[:10] + struct.pack("!H", csum(h)) + h[12:]
    return h + body


def dhcp_reply(req, kind, guest_mac):
    xid = req[4:8]
    bootp = struct.pack("!BBBB4sHH4s4s4s4s16s64s128s", 2, 1, 6, 0, xid, 0, 0,
                        b"\0" * 4, GUEST_IP, ME_IP, b"\0" * 4, guest_mac + b"\0" * 10, b"", b"")
    opts = b"\x63\x82\x53\x63" + bytes([53, 1, kind]) + bytes([54, 4]) + ME_IP
    opts += bytes([51, 4]) + struct.pack("!I", 3600) + bytes([1, 4]) + socket.inet_aton("255.255.255.0")
    opts += bytes([3, 4]) + socket.inet_aton(args.router)
    if args.root_path is not None:
        rp = args.root_path.encode()
        opts += bytes([17, len(rp)]) + rp
    if args.mtu is not None:
        opts += bytes([26, 2]) + struct.pack("!H", args.mtu)
    opts += b"\xff"
    udp_body = bootp + opts
    udp = struct.pack("!HHHH", 67, 68, 8 + len(udp_body), 0) + udp_body
    send(guest_mac, 0x0800, ip(b"\xff" * 4, 17, udp))


rp_note = " with root path %r" % args.root_path if args.root_path is not None else ""
if args.mtu is not None:
    rp_note += ", MTU %d" % args.mtu
if args.router != "10.9.0.1":
    rp_note += ", router %s" % args.router
guest_mac, leased, sent, replies, seq = None, None, 0, 0, 0
next_ping = None
far_sent, next_far = 0, 0.0
FAR_IP = socket.inet_aton("10.77.0.9")
deadline = time.time() + 900
while time.time() < deadline:
    try:
        f, _ = s.recvfrom(2048)
    except socket.timeout:
        f = None
    if f and len(f) >= 14:
        dst, src, et = f[:6], f[6:12], struct.unpack("!H", f[12:14])[0]
        p = f[14:]
        if et == 0x0806 and len(p) >= 28:
            op, tpa = struct.unpack("!H", p[6:8])[0], p[24:28]
            if op == 1 and tpa == ME_IP:
                arp = struct.pack("!HHBBH6s4s6s4s", 1, 0x0800, 6, 4, 2, ME_MAC, ME_IP, p[8:14], p[14:18])
                send(src, 0x0806, arp)
        elif et == 0x0800 and len(p) >= 20:
            ihl = (p[0] & 15) * 4
            proto, body = p[9], p[ihl:]
            if proto == 17 and len(body) >= 8 and struct.unpack("!H", body[2:4])[0] == 67:
                req = body[8:]
                opts = req[240:]
                kind, i = None, 0
                while i < len(opts) and opts[i] != 255:
                    if opts[i] == 0:
                        i += 1
                        continue
                    if opts[i] == 53:
                        kind = opts[i + 2]
                    i += 2 + opts[i + 1]
                guest_mac = req[28:34]
                if kind == 1:
                    log.write("dhcp: discover from %s; offering 10.9.0.10%s\n" % (guest_mac.hex(":"), rp_note))
                    dhcp_reply(req, 2, guest_mac)
                elif kind == 3:
                    log.write("dhcp: request; ack 10.9.0.10%s\n" % rp_note)
                    dhcp_reply(req, 5, guest_mac)
                    if leased is None:
                        leased = time.time()
                        next_ping = leased + 3
            elif proto == 6 and len(body) >= 20:
                sport, dport, sseq = struct.unpack("!HHI", body[:8])
                flags = body[13]
                if flags & 0x02:
                    if args.tcp == "rst":
                        tcp = struct.pack("!HHIIBBHHH", dport, sport, 0, (sseq + 1) & 0xffffffff, 5 << 4, 0x14, 0, 0, 0)
                        pseudo = ME_IP + p[12:16] + struct.pack("!BBH", 0, 6, len(tcp))
                        tcp = tcp[:16] + struct.pack("!H", csum(pseudo + tcp)) + tcp[18:]
                        send(src, 0x0800, ip(p[12:16], 6, tcp))
                    else:
                        log.write("tcp: SYN to %s:%d dropped\n" % (socket.inet_ntoa(p[16:20]), dport))
            elif proto == 1 and len(body) >= 8 and body[0] == 0 and p[12:16] == GUEST_IP:
                replies += 1
                log.write("ping: reply %d from 10.9.0.10 (seq %d)\n" % (replies, struct.unpack("!H", body[6:8])[0]))
    if args.far_ping and leased and time.time() >= next_far:
        far_sent += 1
        icmp = struct.pack("!BBHHH", 8, 0, 0, 0x286, far_sent & 0xffff) + b"stormbootx#286 far ping"
        icmp = icmp[:2] + struct.pack("!H", csum(icmp)) + icmp[4:]
        send(guest_mac, 0x0800, ip(GUEST_IP, 1, icmp, src=FAR_IP))
        if far_sent == 1:
            log.write("far: echoes from 10.77.0.9, off the subnet, begin\n")
        next_far = time.time() + 0.3
    if args.ping and next_ping and time.time() >= next_ping and sent < 5 and guest_mac:
        seq += 1
        sent += 1
        icmp = struct.pack("!BBHHH", 8, 0, 0, 0x217, seq) + b"stormbootx#217 ping"
        icmp = icmp[:2] + struct.pack("!H", csum(icmp)) + icmp[4:]
        send(guest_mac, 0x0800, ip(GUEST_IP, 1, icmp))
        log.write("ping: echo %d sent to 10.9.0.10\n" % seq)
        next_ping = time.time() + 1
    if args.ping and sent == 5 and time.time() > next_ping + 2:
        log.write("ping: %d/5 replied\n" % replies)
        break
