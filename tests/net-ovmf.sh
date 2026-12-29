#!/usr/bin/env bash
# stormbootx's own TCP/IP under OVMF, with no firmware network stack (#56).
#
#   tests/net-ovmf.sh STORMBOOTX.EFI PAYLOAD.EFI
#
# Fedora's OVMF has SNP (virtio-net) and no MNP/IP4/TCP4, and the fw_cfg
# switches below turn the IPv4/IPv6 stacks off on an OVMF that has them, so
# nothing but stormbootx's smoltcp can reach the network. Two stubs run on the
# build box (slirp maps the guest's 10.0.2.2 to the host's loopback):
#
#   - an engine: /api/v1/health answers with a ~120 KB body, so the reply
#     spans many segments and windows. On the first boot claims get 404, so
#     the boot falls back to the target on the media; on the second the
#     default claim answers with the NVMe stub and host `stubhost`, so the
#     claimed name is handed down (#76);
#   - an NVMe/TCP target (the subset nvme.rs speaks) serving a GPT disk at
#     4096-byte blocks whose ESP carries tcp4probe.efi, padded to 96 MiB, as
#     BOOTX64.EFI. The firmware's FAT reads all of it through stormbootx's
#     BlockIO, so the boot moves 96 MiB over smoltcp (and prints blockio's
#     MiB/s line), then starts the payload.
#
#   - an SNTP server (#77) on UDP, named on the media with `ntp =`. On the
#     first boot it answers 2031-05-04 03:02:01 UTC, so stormbootx must set
#     the RTC there and hand `StormBootClock = synced:10.0.2.2` down, and the
#     payload must read the RTC back in 2031. On the second it answers as an
#     unsynchronised server (LI 3), which must not set anything:
#     `StormBootClock = unsynced`.
#
# Seven boots, and three more with stormnic-virtio (#108, below):
#   1. as shipped: `rng : firmware` or `rdrand`; the `timing` line (#168),
#      with the reverse-DNS name and the clock each under a second (the DNS
#      server 10.0.2.3 is ARPed at the lease, not a second after the engine);
#      every claim carries the
#      firmware inventory (#4, #167): the virtio NIC, its driver and MTU,
#      q35's AHCI and the CD's virtio-scsi, the CD as the medium, an NVMe, a
#      SATA and a SCSI drive with their models, serials, WWNs and media
#      types, the NVMe's GPT and its ESP's `\EFI` directories, SMBIOS's
#      system and firmware, and CPU and memory;
#   2. the entropy fallback: `rng = cpu` on the media masks the firmware's
#      EFI_RNG, and the CPU is started without RDRAND and RDSEED, so the
#      boot must say `rng : jitter` and still lease, connect and fetch. This
#      boot's claim succeeds, and the payload (tcp4probe) must read back
#      `StormBootTag = stubhost` and the host NQN at attributes 0x6, the
#      volatile `BOOTSERVICE_ACCESS | RUNTIME_ACCESS` Linux reads (#76).
#   (#100) `depth1`: `nvme_depth = 1`, one read in flight, beside the
#      shipped boot's 8 (the stub must see 2 at once there, never here);
#   3. a new machine (#15): the default claim by MAC answers the
#      provisional host `mac-525400123456`, which is booted and handed down;
#   (#157) `slowclaim`: the stub holds the default claim 40 s, past the 30 s
#      every other read gets; the claim must wait, say so every 10 s, and boot;
#   4. an attach that boots nothing (#54): a blank namespace from a second
#      NVMe stub and a blank local virtio-scsi disk. The fall-through must
#      withdraw the attached disk, count one local disk, and the firmware
#      must try its other boot options for 25 s with no CPU exception.
#   5. a NIC on a dead hub (#88): one `waiting for a lease` line a second,
#      with DHCP out/in and frames in, until the engine's 30 s connect gives
#      up; and every boot names the NIC's driver before its first SNP call.
#   6. the boot intent (#11): the stub engine says `local` for this MAC,
#      and the boot must fall through with no claim POST (boot 2 is told
#      `install` and claims);
#   (#42) `bridge`: `esp = stormbootx` on the media, so stormbootx reads the
#      attached ESP itself, puts its read-only filesystem on the ESP's
#      partition handle, and the payload must find it as its own volume;
#   (#167) `api` and `apirecord` (tests/api-boots.sh): a failed boot holds
#      with its API up, and signed commands from the host and the engine's
#      record are taken, refused, done once, and reported;
#      With a local disk that boots there is no console wait (#189); a failure
#      on that disk keeps its 5 s; a `c` pressed during the boot opens it.
#   7. a fall-through gives the NIC back (#68): the firmware's own IPv4
#      stack is on (with a virtio-rng, which its drivers need), the claim
#      404s and the medium names no fallback namespace, as the goldens don't
#      (#36), so stormbootx falls through with nothing attached
#      and must say `1 of 1 NIC(s) given back`; the next boot option, the
#      firmware's PXE on the same NIC, must then lease from slirp and start
#      the payload over TFTP.
#   (#172) `httpboot`, before 7: UEFI HTTP boot (#172: the Orion O6N's PXE never sends TFTP): no CD;
#      the firmware's IPv4 stack on, a boot option `Uri(http://…/x.iso)`
#      written into the variable store (tests/bootvar.py) and an HTTP stub
#      serving the medium's ISO as `application/vnd.efi-iso`. OVMF's HTTP
#      boot downloads it into a RAM disk and starts its BOOTX64.EFI, which
#      must say `media : a RAM disk`, read the ISO's conf, take the NIC from
#      the firmware's stack, decline the self-update for the RAM disk, claim,
#      attach and start the payload.
#      `httpimg` (#185): the same with the GPT + FAT32 stick image, served as
#      `application/vnd.efi-img`, the other kind of RAM disk EDK2 mounts.
#
# Boots 1 and 2 must show the stack, a lease from slirp, the engine's version from
# the stub, the attach, a blockio progress line and the payload's banner; the
# engine stub must log the health GET and a claim POST.
#
# PAYLOAD is any EFI application that prints; the sc-build command uses
# tcp4probe.efi and looks for its banner.
#
# With ARCH=arm64 (#84) STORMBOOTX.EFI and PAYLOAD.EFI are aarch64 builds and
# the boots are tests/aavmf-boots.sh's, under AAVMF on QEMU's virt machine,
# against the same stubs (the payload as BOOTAA64.EFI).
#
# With UPDATE_KEY set (an Ed25519 PEM whose public half STORMBOOTX.EFI was
# built with, as STORMBOOTX_UPDATE_TEST_KEY), the two boots above are
# replaced by the self-update's boots off a writable disk (#83,
# tests/update-boots.sh; tests/update-ovmf.sh sets it all up).
#
# Needs qemu-system-x86_64, OVMF, python3, mtools, mkfs.fat, xorriso. KVM when
# /dev/kvm is writable, TCG otherwise. Unprivileged; everything is under $TMPDIR
# and deleted on exit.
set -euo pipefail

EFI=${1:?usage: $0 STORMBOOTX.EFI PAYLOAD.EFI}
PAYLOAD=${2:?usage: $0 STORMBOOTX.EFI PAYLOAD.EFI}
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OVMF_CODE=${OVMF_CODE:-/usr/share/edk2/ovmf/OVMF_CODE.fd}
OVMF_VARS=${OVMF_VARS:-/usr/share/edk2/ovmf/OVMF_VARS.fd}
LIMIT=${LIMIT:-240}
VERSION=$(sed -n 's/^version *= *"\(.*\)"/\1/p' "$ROOT/Cargo.toml" | head -1)
export MTOOLS_SKIP_CHECK=1

say() { printf 'net-ovmf: %s\n' "$*"; }
die() { say "FAIL: $*"; exit 1; }

command -v qemu-system-x86_64 >/dev/null || die "qemu-system-x86_64 is not installed"
command -v python3 >/dev/null || die "python3 is not installed"
[[ -r "$OVMF_CODE" ]] || die "no OVMF at $OVMF_CODE"
[[ -s "$EFI" ]] || die "no binary at $EFI"

W=$(mktemp -d "${TMPDIR:-/tmp}/net-ovmf.XXXXXX")
STUB_PID=""
BOOTPORT_PID=""
SILENT_PID=""
NVME_PID=""
BLANK_PID=""
PLAIN_PID=""
OFFER_PID=""
NTP_PID=""
SYSLOG_PID=""
HTTP_PID=""
F1_PID=""
F1NVME_PID=""
cleanup() {
    [[ -n "$HTTP_PID" ]] && kill "$HTTP_PID" 2>/dev/null
    [[ -n "$STUB_PID" ]] && kill "$STUB_PID" 2>/dev/null
    [[ -n "$BOOTPORT_PID" ]] && kill "$BOOTPORT_PID" 2>/dev/null
    [[ -n "$SILENT_PID" ]] && kill "$SILENT_PID" 2>/dev/null
    [[ -n "$NTP_PID" ]] && kill "$NTP_PID" 2>/dev/null
    [[ -n "$SYSLOG_PID" ]] && kill "$SYSLOG_PID" 2>/dev/null
    [[ -n "$NVME_PID" ]] && kill "$NVME_PID" 2>/dev/null
    [[ -n "$BLANK_PID" ]] && kill "$BLANK_PID" 2>/dev/null
    [[ -n "$PLAIN_PID" ]] && kill "$PLAIN_PID" 2>/dev/null
    [[ -n "$OFFER_PID" ]] && kill "$OFFER_PID" 2>/dev/null
    [[ -n "$F1_PID" ]] && kill "$F1_PID" 2>/dev/null
    [[ -n "$F1NVME_PID" ]] && kill "$F1NVME_PID" 2>/dev/null
    rm -rf "$W"
}
trap cleanup EXIT

# The stub engine. Port 0: the kernel picks one, and the stub writes it down.
cat > "$W/stub.py" <<'PY'
import http.server, json, os, sys, time
log = open(sys.argv[1], "a", buffering=1)
W = os.path.dirname(sys.argv[1])
# A second stub, the engine's boot port (#183), marks what it saw.
TAG = sys.argv[3] + ": " if len(sys.argv) > 3 else ""
# The address a claim attaches (#271: forge1's stub answers its own, 10.0.2.50).
TRADDR = open(W + "/traddr").read().strip() if os.path.exists(W + "/traddr") else "10.0.2.2"
class H(http.server.BaseHTTPRequestHandler):
    def reply(self, code, body):
        data = json.dumps(body).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Connection", "close")
        self.end_headers()
        self.wfile.write(data)
    def do_GET(self):
        log.write("%sGET %s\n" % (TAG, self.path))
        # The self-update's boothelper (#83): whatever is published in serve/.
        pre = "/api/v1/boothelpers/stormbootx-test/"
        if self.path.startswith(pre):
            rel = self.path[len(pre):]
            f = os.path.join(W, "serve", rel)
            if ".." in rel or not os.path.isfile(f):
                self.reply(404, {"error": "stub: no release"})
                return
            data = open(f, "rb").read()
            self.send_response(200)
            self.send_header("Content-Type", "application/octet-stream")
            self.send_header("Content-Length", str(len(data)))
            self.send_header("Connection", "close")
            self.end_headers()
            self.wfile.write(data)
            return
        # An engine gone quiet after it was found (#238): the record read
        # is taken and never answered.
        if self.path.endswith("/command") and os.path.exists(W + "/command.hang"):
            time.sleep(120)
            return
        # A command on the host record (#167, stormblock#494): command.json,
        # signed by tests/api-boots.sh, under whatever name it is read.
        if self.path.endswith("/command") and os.path.exists(W + "/command.json"):
            data = open(W + "/command.json", "rb").read()
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.send_header("Content-Length", str(len(data)))
            self.send_header("Connection", "close")
            self.end_headers()
            self.wfile.write(data)
            return
        if self.path == "/api/v1/health":
            self.reply(200, {"version": "19.4.0", "status": "ok", "pad": "x" * 120000})
        # intent.split (#265): two hosts for one machine, as forge had for
        # C2NR0Q2: the MAC's (a name the installed node gave itself) says
        # `auto` and has no image, the serial's says `local`.
        elif (self.path == "/api/v1/synonyms/boothost/525400123456/intent"
              and os.path.exists(W + "/intent.split")):
            self.reply(200, {"host": "stub265b", "intent": "auto",
                             "resolved_from": "525400123456", "updated_at": 1795791487})
        elif (self.path == "/api/v1/synonyms/boothost/STUB265TAG/intent"
              and os.path.exists(W + "/intent.split")):
            self.reply(200, {"host": "STUB265TAG", "intent": "local", "updated_at": 1795791487})
        # intent present (#11): the host this MAC is an alias of has that
        # intent, in stormblock's `intent_body` shape (sorted keys, read by
        # the alias); every other name is the engine's 404.
        elif (self.path == "/api/v1/synonyms/boothost/525400123456/intent"
              and os.path.exists(W + "/intent")):
            self.reply(200, {"host": "stubhost", "intent": open(W + "/intent").read().strip(),
                             "resolved_from": "525400123456", "updated_at": 1790553600})
        else:
            self.reply(404, {"error": "stub: not found"})
    def do_POST(self):
        n = int(self.headers.get("Content-Length", "0"))
        body = self.rfile.read(n).decode(errors="replace")
        log.write("%sPOST %s %s\n" % (TAG, self.path, body))
        if self.path.endswith("/command/done"):
            self.reply(200, {})
            return
        # What the engine keeps (stormblock#177): `inventory` (#4) only as a
        # JSON object of at most 16 KiB. Said here on the bytes as sent.
        if self.path.endswith("/claim"):
            try:
                inv = json.loads(body).get("inventory")
                if isinstance(inv, dict) and len(json.dumps(inv, separators=(",", ":"))) <= 16384:
                    log.write("inventory kept: an object of %d keys\n" % len(inv))
                else:
                    log.write("inventory NOT kept: %r\n" % type(inv))
            except ValueError as e:
                log.write("claim body is NOT JSON: %s\n" % e)
            # The agent likewise (#213: it carries the console now).
            try:
                ag = json.loads(body).get("agent")
                n = len(json.dumps(ag, separators=(",", ":")))
                if isinstance(ag, dict) and n <= 16384:
                    log.write("agent kept: %d bytes\n" % n)
                else:
                    log.write("agent NOT kept: %d bytes\n" % n)
            except ValueError:
                pass
        # The maintenance image (#167, stormblock#497): a claim with
        # `"image":"maint"`, on any claim route. With maint.ok, the host's
        # `maint-<host>` clone (the NVMe stub, intent and image `maint`);
        # without, stormblock's 404 for a forge with no boothost/maint.
        if self.path.endswith("/claim") and '"image":"maint"' in body:
            if not os.path.exists(W + "/maint.ok"):
                self.reply(404, {"error": "no boothost/maint synonym on this engine: set it to the maintenance image"})
                return
            port = int(open(W + "/nvme.port").read())
            self.reply(201, {
                "attach": {"addresses": [{"traddr": TRADDR, "trsvcid": str(port)}],
                           "nqn": "nqn.2026-09.lo.stub:release", "nsid": 1},
                "claimed_from": {"synonym": "boothost/maint"}, "image": "maint", "intent": "maint",
                "host": {"aliases": ["52:54:00:12:34:56"], "claimed_as": "default",
                         "mac": "52:54:00:12:34:56", "name": "mac-525400123456", "new": False,
                         "provisional": True},
                "volume": "maint-mac-525400123456",
            })
            return
        # claim.ok present: the default claim names this machine `stubhost`
        # and attaches the NVMe stub, the shape stormblock's claim reply has.
        # claim.new present (#15): a machine the engine has never seen, so it
        # mints the provisional host `mac-<hex>` from the default.
        new = os.path.exists(W + "/claim.new")
        if self.path.endswith("/default/claim") and (new or os.path.exists(W + "/claim.ok")):
            # claim.slow (#157): the engine takes that many seconds to mint
            # the clone, as forge did for two installs' claims at once.
            if os.path.exists(W + "/claim.slow"):
                secs = int(open(W + "/claim.slow").read())
                log.write("claim held for %d s\n" % secs)
                log.flush()
                time.sleep(secs)
            port = int(open(W + "/nvme.port").read())
            name = "mac-525400123456" if new else "stubhost"
            self.reply(200, {
                "attach": {"addresses": [{"traddr": TRADDR, "trsvcid": str(port)}],
                           "nqn": "nqn.2026-09.lo.stub:release", "nsid": 1},
                "host": {"aliases": ["52:54:00:12:34:56"] if new else [], "claimed_as": "default",
                         "mac": "52:54:00:12:34:56", "name": name, "new": new, "provisional": new},
            })
            return
        self.reply(404, {"error": "stub: no such host"})
    def log_message(self, *a):
        pass
s = http.server.ThreadingHTTPServer(("127.0.0.1", 0), H)
open(sys.argv[2], "w").write(str(s.server_address[1]))
s.serve_forever()
PY
python3 "$W/stub.py" "$W/stub.log" "$W/stub.port" &
STUB_PID=$!
for _ in $(seq 50); do [[ -s "$W/stub.port" ]] && break; sleep 0.1; done
PORT=$(cat "$W/stub.port" 2>/dev/null) || die "the stub engine did not start"
say "stub engine on 127.0.0.1:$PORT (10.0.2.2:$PORT from the guest)"
# The engine's boot port (#183), the same stub; and a port that takes the
# connection and never answers.
python3 "$W/stub.py" "$W/stub.log" "$W/bootport.port" bootport &
BOOTPORT_PID=$!
python3 -c 'import socket,sys,time
s = socket.socket(); s.bind(("127.0.0.1", 0)); s.listen(8)
open(sys.argv[1], "w").write(str(s.getsockname()[1])); time.sleep(100000)' "$W/silent.port" &
SILENT_PID=$!
for _ in $(seq 50); do [[ -s "$W/bootport.port" && -s "$W/silent.port" ]] && break; sleep 0.1; done
ENGINE_BOOT_PORT=$(cat "$W/bootport.port" 2>/dev/null) || die "the boot-port stub did not start"
SILENT_PORT=$(cat "$W/silent.port" 2>/dev/null) || die "the silent port did not start"

# The disk: a 128 MiB FAT16 at 4096-byte sectors (the shape stormblock lays
# on a 4K release), the payload padded to 96 MiB, in a GPT at 4096-byte blocks.
# ARCH=arm64 (#84): the payload as BOOTAA64.EFI.
PAYLOAD_NAME=BOOTX64.EFI
[[ "${ARCH:-x86_64}" == arm64 ]] && PAYLOAD_NAME=BOOTAA64.EFI
cp "$PAYLOAD" "$W/payload.efi"
truncate -s 96M "$W/payload.efi"
mkfs.fat -C -S 4096 -F 16 -s 1 -n RELEASE "$W/esp4k.img" 131072 >/dev/null
mmd -i "$W/esp4k.img" ::/EFI ::/EFI/BOOT
mcopy -i "$W/esp4k.img" "$W/payload.efi" "::/EFI/BOOT/$PAYLOAD_NAME"
# A stormcos image carries pallets (#236): the panel stays up under its
# bootloader. plain4k.img is the same image with none, an image whose
# bootloader is not stormuefi, for the `plainimg` boots.
python3 "$ROOT/tests/gpt4k.py" "$W/esp4k.img" "$W/disk4k.img" --pallet
python3 "$ROOT/tests/gpt4k.py" "$W/esp4k.img" "$W/plain4k.img"

# The NVMe/TCP target: ICReq, Fabrics Connect, Property Get/Set, Identify
# (namespace and controller) and Read, which is all nvme.rs sends on a boot.
# Reads go back as 32 KiB C2HData PDUs, the last one flagged SUCCESS. Each
# read is answered from its own thread after a delay, as a target reading a
# disk would (#100): 2 ms for an even command id, 0.5 ms for an odd one, so
# commands in flight finish out of order. Each time a connection holds more
# reads at once than before, the stub log says `nvme: N reads in flight`.
cat > "$W/nvme.py" <<'PY'
import os, socket, socketserver, struct, sys, threading
disk = open(sys.argv[1], 'rb').read()
STUBLOG = os.path.join(os.path.dirname(sys.argv[2]), "stub.log")
BS = int(sys.argv[3]) if len(sys.argv) > 3 else 4096
state = {"cc": 0}
def pdu(t, flags, hlen, pdo, body):
    return struct.pack('<BBBBI', t, flags, hlen, pdo, 8 + len(body)) + body
def resp(cid, dw0=0, dw1=0, status=0):
    return pdu(0x05, 0, 24, 0, struct.pack('<IIHHHH', dw0, dw1, 0, 0, cid, status))
def c2h(cid, data):
    out, off, step = b'', 0, 32768
    while True:
        chunk = data[off:off + step]
        last = off + step >= len(data)
        hdr = struct.pack('<HHIII', cid, 0, off, len(chunk), 0)
        out += pdu(0x07, 0x0C if last else 0, 24, 24, hdr + chunk)
        off += step
        if last:
            return out
class H(socketserver.BaseRequestHandler):
    def read(self, n):
        b = b''
        while len(b) < n:
            c = self.request.recv(n - len(b))
            if not c:
                raise EOFError
            b += c
        return b
    def handle(self):
        s = self.request
        s.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
        lock = threading.Lock()
        flight = {"now": 0, "max": 0}
        def answer(cid, data):
            with lock:
                try:
                    s.sendall(c2h(cid, data))
                except OSError:
                    pass
                flight["now"] -= 1
        def send(b):
            with lock:
                s.sendall(b)
        try:
            while True:
                t, flags, hlen, pdo, plen = struct.unpack('<BBBBI', self.read(8))
                rest = self.read(plen - 8)
                if t == 0x00:
                    send(pdu(0x01, 0, 128, 0, struct.pack('<HBBI', 0, 0, 0, 131072).ljust(120, b'\0')))
                    continue
                if t != 0x04:
                    return
                sqe = rest[:64]
                opc, cid, nsid = sqe[0], struct.unpack_from('<H', sqe, 2)[0], struct.unpack_from('<I', sqe, 4)[0]
                if opc == 0x7F:
                    fct = sqe[4]
                    ofst = struct.unpack_from('<I', sqe, 44)[0]
                    if fct == 0x01:
                        send(resp(cid, 1))
                    elif fct == 0x04:
                        v = {0x00: 127 | 1 << 16 | 1 << 24 | 1 << 37, 0x08: 0x10400,
                             0x14: state["cc"], 0x1C: state["cc"] & 1}.get(ofst, 0)
                        send(resp(cid, v & 0xFFFFFFFF, v >> 32))
                    elif fct == 0x00:
                        v = struct.unpack_from('<Q', sqe, 48)[0]
                        if ofst == 0x14:
                            state["cc"] = v
                        send(resp(cid))
                    else:
                        send(resp(cid, status=0x01 << 1))
                elif opc == 0x06:
                    cns = sqe[40]
                    d = bytearray(4096)
                    if cns == 0:
                        n = len(disk) // BS
                        struct.pack_into('<QQQ', d, 0, n, n, n)
                        d[130] = BS.bit_length() - 1
                    else:
                        d[77] = 5
                    send(c2h(cid, bytes(d)))
                elif opc == 0x02:
                    slba = struct.unpack_from('<Q', sqe, 40)[0]
                    nlb = struct.unpack_from('<H', sqe, 48)[0] + 1
                    with lock:
                        flight["now"] += 1
                        if flight["now"] > flight["max"]:
                            flight["max"] = flight["now"]
                            with open(STUBLOG, "a") as f:
                                f.write("nvme: %d reads in flight\n" % flight["max"])
                    threading.Timer(0.002 if cid % 2 == 0 else 0.0005, answer,
                                    (cid, disk[slba * BS:(slba + nlb) * BS])).start()
                else:
                    send(resp(cid, status=0x01 << 1))
        except (EOFError, ConnectionError):
            pass
class S(socketserver.ThreadingTCPServer):
    allow_reuse_address = True
    daemon_threads = True
srv = S(("127.0.0.1", 0), H)
open(sys.argv[2], "w").write(str(srv.server_address[1]))
srv.serve_forever()
PY
python3 "$W/nvme.py" "$W/disk4k.img" "$W/nvme.port" &
NVME_PID=$!
for _ in $(seq 100); do [[ -s "$W/nvme.port" ]] && break; sleep 0.1; done
NVME_PORT=$(cat "$W/nvme.port" 2>/dev/null) || die "the NVMe/TCP stub did not start"
say "NVMe/TCP stub on 127.0.0.1:$NVME_PORT, $(( $(stat -c %s "$W/disk4k.img") / 1048576 )) MiB at 4096-byte blocks"

# A second target serving a blank 64 MiB namespace: an image with no ESP to
# read, so the attach works and nothing boots (#54).
truncate -s 64M "$W/blank4k.img"
python3 "$W/nvme.py" "$W/blank4k.img" "$W/blank.port" &
BLANK_PID=$!
for _ in $(seq 100); do [[ -s "$W/blank.port" ]] && break; sleep 0.1; done
BLANK_PORT=$(cat "$W/blank.port" 2>/dev/null) || die "the blank NVMe/TCP stub did not start"
say "blank NVMe/TCP stub on 127.0.0.1:$BLANK_PORT"

# A third serving the image with no pallet (#236).
python3 "$W/nvme.py" "$W/plain4k.img" "$W/plain.port" &
PLAIN_PID=$!
for _ in $(seq 100); do [[ -s "$W/plain.port" ]] && break; sleep 0.1; done
PLAIN_PORT=$(cat "$W/plain.port" 2>/dev/null) || die "the no-pallet NVMe/TCP stub did not start"
say "no-pallet NVMe/TCP stub on 127.0.0.1:$PLAIN_PORT"

# #271: a second forge, `forge1`, at 10.0.2.50 from the guest: its own
# engine stub (log $W/f1/stub.log, lines `forge1: …`) and its own NVMe/TCP
# stub (the same image; its reads logged in the same file). 10.0.2.50 exists
# only as slirp forwards (F1_FWD) of the medium's api_port and NVMe port to
# them, one tests/tcp-relay.py per connection, so a boot that attaches there
# reached the forge its DHCP reservation named. Its claim answers 10.0.2.50
# and the medium's NVMe port, as forge1 would with forge's ports.
mkdir -p "$W/f1"
python3 "$W/nvme.py" "$W/disk4k.img" "$W/f1/nvme.host.port" &
F1NVME_PID=$!
for _ in $(seq 100); do [[ -s "$W/f1/nvme.host.port" ]] && break; sleep 0.1; done
F1_NVME_PORT=$(cat "$W/f1/nvme.host.port" 2>/dev/null) || die "forge1's NVMe/TCP stub did not start"
printf '%s' "$NVME_PORT" > "$W/f1/nvme.port"
printf '10.0.2.50' > "$W/f1/traddr"
: > "$W/f1/claim.ok"
python3 "$W/stub.py" "$W/f1/stub.log" "$W/f1/stub.port" forge1 &
F1_PID=$!
for _ in $(seq 50); do [[ -s "$W/f1/stub.port" ]] && break; sleep 0.1; done
F1_PORT=$(cat "$W/f1/stub.port" 2>/dev/null) || die "forge1's stub engine did not start"
F1_FWD=",guestfwd=tcp:10.0.2.50:$PORT-cmd:python3 $ROOT/tests/tcp-relay.py 127.0.0.1 $F1_PORT"
F1_FWD+=",guestfwd=tcp:10.0.2.50:$NVME_PORT-cmd:python3 $ROOT/tests/tcp-relay.py 127.0.0.1 $F1_NVME_PORT"
say "forge1 (#271): engine stub 127.0.0.1:$F1_PORT, NVMe/TCP stub 127.0.0.1:$F1_NVME_PORT, both 10.0.2.50 from the guest"

# The shipped boot's local drives (#167), for the inventory: an NVMe disk
# whose GPT holds an ESP (`\EFI\BOOT` and `\EFI\ubuntu`, no bootloader, so
# nothing boots it) and a Linux partition, a SATA SSD with 4096-byte physical
# sectors on q35's AHCI, and a spinning SCSI disk; each with a serial and a
# WWN the inventory must report.
truncate -s 64M "$W/nvme-local.img"
sfdisk --quiet --label gpt "$W/nvme-local.img" <<PARTS
start=2048, size=65536, type=C12A7328-F81F-11D2-BA4B-00A0C93EC93B, name="EFI system"
start=67584, size=61440, type=0FC63DAF-8483-4772-8E79-3D69D8477DE4
PARTS
mkfs.fat -C -F 16 -n LOCALESP "$W/nvme-esp.img" 32768 >/dev/null
mmd -i "$W/nvme-esp.img" ::/EFI ::/EFI/BOOT ::/EFI/ubuntu
printf 'grub\n' > "$W/grub.cfg" && mcopy -i "$W/nvme-esp.img" "$W/grub.cfg" ::/EFI/ubuntu/grub.cfg
dd if="$W/nvme-esp.img" of="$W/nvme-local.img" bs=1M seek=1 conv=notrunc status=none
truncate -s 128M "$W/sata-local.img"
truncate -s 256M "$W/scsi-local.img"
LOCAL_DRIVES=(-drive if=none,id=nvd,format=raw,file="$W/nvme-local.img"
    -device nvme,id=nv0,serial=NVME0167 -device nvme-ns,drive=nvd,bus=nv0,nsid=1,eui64=0x0011223344556677
    -drive if=none,id=sad,format=raw,file="$W/sata-local.img"
    -device ide-hd,drive=sad,bus=ide.2,serial=SATA0167,wwn=0x5000c500a1b2c3d4,rotation_rate=1,physical_block_size=4096
    -drive if=none,id=scd,format=raw,file="$W/scsi-local.img"
    -device scsi-hd,drive=scd,bus=cdscsi.0,serial=SCSI0167,wwn=0x5000c500a1b2c3d5,rotation_rate=7200)

# The SNTP stub (#77): a fixed time, or with ntp.bad present an
# unsynchronised answer (LI 3) that must not set the clock.
cat > "$W/ntp.py" <<'PY'
import os, socket, struct, sys
W = os.path.dirname(sys.argv[1])
log = open(sys.argv[1], "a", buffering=1)
s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
s.bind(("127.0.0.1", 0))
open(sys.argv[2], "w").write(str(s.getsockname()[1]))
T = 1935630121 + 2208988800  # 2031-05-04 03:02:01 UTC
while True:
    q, peer = s.recvfrom(512)
    if len(q) < 48:
        continue
    bad = os.path.exists(W + "/ntp.bad")
    log.write("NTP request from %s:%d%s\n" % (peer[0], peer[1], " (answered LI 3)" if bad else ""))
    first = (0xC0 if bad else 0) | (4 << 3) | 4
    r = struct.pack("!BBbb", first, 2, 0, -20) + b"\0" * 8 + b"STUB"
    r += struct.pack("!II", T, 0) + q[40:48] + struct.pack("!IIII", T, 0, T, 0x80000000)
    s.sendto(r, peer)
PY
python3 "$W/ntp.py" "$W/ntp.log" "$W/ntp.port" &
NTP_PID=$!
for _ in $(seq 50); do [[ -s "$W/ntp.port" ]] && break; sleep 0.1; done
NTP_PORT=$(cat "$W/ntp.port" 2>/dev/null) || die "the SNTP stub did not start"
say "SNTP stub on 127.0.0.1:$NTP_PORT (udp)"

# The syslog collector (#162): a UDP port that writes each datagram down as
# `syslog <frame>`, as stormcentral's [syslog] receiver would take it. The
# group's frames never reach it (slirp drops multicast); each boot's
# filter-dump of the NIC's traffic is read for them instead (`group_frames`).
cat > "$W/syslog.py" <<'PY'
import socket, sys
log = open(sys.argv[1], "a", buffering=1)
s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
s.bind(("127.0.0.1", 0))
open(sys.argv[2], "w").write(str(s.getsockname()[1]))
while True:
    m, _ = s.recvfrom(65535)
    log.write("syslog " + m.decode("utf-8", "replace").replace("\n", " ") + "\n")
PY
python3 "$W/syslog.py" "$W/syslog.log" "$W/syslog.port" &
SYSLOG_PID=$!
for _ in $(seq 50); do [[ -s "$W/syslog.port" ]] && break; sleep 0.1; done
SYSLOG_PORT=$(cat "$W/syslog.port" 2>/dev/null) || die "the syslog stub did not start"
say "syslog stub on 127.0.0.1:$SYSLOG_PORT (udp)"

# The stormcast group's frames (#162) out of a boot's pcap, as `mcast
# ttl=<TTL> <frame>` lines in the syslog log: IPv4 UDP to 239.255.42.1:5514.
group_frames() { # PCAP
    python3 - "$1" >> "$W/syslog.log" <<'PY'
import struct, sys
try:
    d = open(sys.argv[1], "rb").read()
except OSError:
    sys.exit(0)
i = 24
while i + 16 <= len(d):
    n = struct.unpack_from("<I", d, i + 8)[0]
    f = d[i + 16:i + 16 + n]
    i += 16 + n
    if len(f) < 42 or f[12:14] != b"\x08\x00" or f[23] != 17 or f[30:34] != bytes([239, 255, 42, 1]):
        continue
    u = 14 + (f[14] & 0x0f) * 4
    if struct.unpack_from("!H", f, u + 2)[0] != 5514:
        continue
    print("mcast ttl=%d %s" % (f[22], f[u + 8:].decode("utf-8", "replace")))
PY
}

accel=tcg
[[ -w /dev/kvm ]] && accel=kvm

# install-config.yaml (#79), written into a built ISO the way storminstall
# does (its docs/config-slot.md): into the FAT volume the isohybrid MBR's 0xEF
# entry names, with mtools, nothing else touched. 2 KiB, so it takes three of
# stormbootx's 768-byte chunk variables.
IC="$W/install-config.yaml"
{
    printf 'apiVersion: v1\nbaseDomain: stub.lo\nmetadata:\n  name: stubcluster\n'
    printf 'pullSecret: '"'"'{"auths":{"registry.stub.lo":{"auth":"%s"}}}'"'"'\n' "$(head -c 900 /dev/zero | tr '\0' 'A')"
    printf 'sshKey: ssh-ed25519 %s stub@test\n' "$(head -c 1000 /dev/zero | tr '\0' 'B')"
    # The log's collector (#162), for a medium whose stormboot.conf names none.
    printf 'syslog: "10.0.2.2:%s"\n' "$SYSLOG_PORT"
} > "$IC"
IC_LEN=$(stat -c %s "$IC")
IC_SHA=$(sha256sum "$IC" | cut -d' ' -f1)
esp_offset() { # ISO: the byte offset of its 0xEF (ESP) partition
    python3 - "$1" <<'PY'
import struct, sys
mbr = open(sys.argv[1], "rb").read(512)
for i in range(4):
    e = mbr[446 + 16 * i: 462 + 16 * i]
    if e[4] == 0xEF:
        print(struct.unpack_from("<I", e, 8)[0] * 512)
        break
PY
}

# Lines added to the ESP's stormboot.conf (BOOT_CONF).
append_conf() { # ISO TEXT
    local off; off=$(esp_offset "$1")
    [[ -n "$off" ]] || die "no 0xEF partition in $1's MBR"
    mcopy -n -i "$1@@$off" ::/stormboot/stormboot.conf "$W/conf.tmp" || die "could not read $1's stormboot.conf"
    printf '%s\n' "$2" >> "$W/conf.tmp"
    # A fixed time, so the same text makes the same medium (#271's two boots
    # of one ISO): the file's own (-m), and mtools' clock for the rest.
    touch -d @1767225600 "$W/conf.tmp"
    SOURCE_DATE_EPOCH=1767225600 mcopy -m -o -i "$1@@$off" "$W/conf.tmp" ::/stormboot/stormboot.conf \
        || die "could not write $1's stormboot.conf"
    say "stormboot.conf: added $2"
}

write_install_config() { # ISO [FILE]
    local file=${2:-$IC}
    local off; off=$(esp_offset "$1")
    [[ -n "$off" ]] || die "no 0xEF partition in $1's MBR"
    mcopy -o -i "$1@@$off" "$file" ::/stormboot/install-config.yaml || die "could not write install-config.yaml into $1"
    say "install-config.yaml ($(stat -c %s "$file") bytes, sha256 $(sha256sum "$file" | cut -d' ' -f1)) written to the ESP at byte $off"
}

# boot NAME CPU RNG CLAIM NTP EXPECTED...   (CLAIM: 404, ok or new; NTP: good or bad)
# BOOT_PORT names another NVMe target for the media, BOOT_DISK adds a local
# virtio-scsi disk, and BOOT_SETTLE is how long the firmware runs on after
# the stop line (the payload, or a fall-through).
BOOT_PORT=
BOOT_DISK=
BOOT_SETTLE=2
# BOOT_NET=dead puts the only NIC on a hub with nothing else on it (#88), and
# STOP_AT ends a boot at a console line of its own.
BOOT_NET=
STOP_AT=
# #124: seconds a boot may take to start stormbootx (it takes a few).
START_LIMIT=${START_LIMIT:-60}

# #124: what a boot that never started stormbootx is doing, from the guest
# (the monitor: run state, registers), the firmware (its debug port's last
# lines: PEI, DXE, BDS) and the host (the QEMU process's state, its threads'
# kernel waits, the load, the memory).
start_stall() {
    local name=$1 qemu=$2 attempt=$3
    say "[$name] stormbootx has not started after ${START_LIMIT}s (attempt $attempt; #124); the firmware $(grep -q "DXE IPL Entry" "$W/$name.debug" && echo "reached DXE" || echo "is still in PEI")"
    say "[$name]   its debug port's last lines:"
    { tr -d '\r' < "$W/$name.debug" | grep -v '^\s*$' | tail -40 | sed "s/^/net-ovmf: [$name]   : /"; } || true
    say "[$name]   qemu: $(ps -o stat=,pcpu=,etimes=,wchan:32= -p "$qemu" 2>/dev/null | tr -s ' ')"
    local tid
    for tid in $(ls "/proc/$qemu/task" 2>/dev/null | head -8); do
        say "[$name]     thread $tid $(tr '\0' ' ' < "/proc/$qemu/task/$tid/comm" 2>/dev/null): $(cut -d' ' -f3 "/proc/$qemu/task/$tid/stat" 2>/dev/null) $(cat "/proc/$qemu/task/$tid/wchan" 2>/dev/null)"
    done
    say "[$name]   host: load $(cut -d' ' -f1-3 /proc/loadavg), $(free -m | awk '/^Mem:/{print $7" MB available of "$2}'), $(nproc) CPUs"
    python3 "$ROOT/tests/screen.py" hmp "$W/$name.mon" info status 2>&1 | sed "s/^/net-ovmf: [$name]   /" || true
    python3 "$ROOT/tests/screen.py" hmp "$W/$name.mon" info registers 2>&1 | grep -E "^(RIP|RAX|CR0|EFER)" \
        | sed "s/^/net-ovmf: [$name]   /" || true
}
# BOOT_PXE=1 (#68) turns the firmware's own IPv4 stack on (its drivers need
# an EFI_RNG, so a virtio-rng too) and makes the NIC the second boot option,
# PXE-booting the payload over slirp's TFTP; WAIT_FOR is then the only line
# that ends the boot, so a fall-through goes on to the next option.
BOOT_PXE=
WAIT_FOR=
# BOOT_INTENT (#11) is the intent the stub engine answers for this MAC.
BOOT_INTENT=
# BOOT_SPLIT=1 (#265): the stub's MAC record says `auto`, the serial's
# (BOOT_SERIAL, SMBIOS Type 1) `local`.
BOOT_SPLIT=
BOOT_SERIAL=
# BOOT_SLOW=<s> (#157): the stub answers the default claim that late.
BOOT_SLOW=
# BOOT_DRIVERS (#108) is a directory laid on the media as \stormboot\drivers,
# BOOT_PREFER its `prefer_media_drivers`, BOOT_NICDEV more virtio-net-pci
# properties (disable-legacy=on: a modern-only 1af4:1041).
BOOT_DRIVERS=
BOOT_PREFER=
# BOOT_NIC_VERBOSE=1 (#80) writes `nic_verbose = true` on the media.
BOOT_NIC_VERBOSE=
# BOOT_ESP (#42) is the medium's `esp =`: `stormbootx` runs the bridge.
BOOT_ESP=
# BOOT_NOFALLBACK=1 (#36) builds the medium as the goldens are: no nqn/nsid.
BOOT_NOFALLBACK=
# BOOT_PIN=1 (#234) builds a pinned medium (`--portal`): the stub's address,
# port and nsid 1, and `claim = no`.
BOOT_PIN=
# BOOT_IC (#93): an install-config.yaml of another size for this boot's ESP.
BOOT_IC=
# BOOT_CONF: lines added to the medium's stormboot.conf.
BOOT_CONF=
# BOOT_SYSLOG (#162): the medium's `syslog =` (the shipped boot names the
# stub; `off` sends nothing).
BOOT_SYSLOG=
BOOT_NICDEV=
# BOOT_NIC (#70): the NIC's QEMU model (default virtio-net-pci), and
# BOOT_NIC_ROM=1 keeps QEMU's own option ROM on it (iPXE's EFI driver; e1000e's
# is efi-e1000e.rom). Without it the NIC has none, as every other boot.
BOOT_NIC=
BOOT_NIC_ROM=
# BOOT_HTTP=iso (#172): no CD; the ISO is HTTP-booted by the firmware from
# the HTTP stub, by a URI boot option in the variable store. BOOT_HTTP=img
# (#185): the GPT + FAT32 stick image instead.
BOOT_HTTP=
# BOOT_KEY (#189): a key sent to the keyboard from stormbootx's start.
BOOT_KEY=
# BOOT_TYPE (#235): console command lines, `|` between them, typed once the
# console is up (BOOT_KEY=c), each after the one before has had its prompt.
BOOT_TYPE=
# BOOT_SMBIOS (#219): an SMBIOS OEM string for the payload (`tcp4probe:ebs`,
# `tcp4probe:hang`). BOOT_BAND=1: once the boot stops, read the screen's
# bottom rows and say whether they are the green line stormbootx paints
# after the drivers' ExitBootServices handlers.
BOOT_SMBIOS=
BOOT_BAND=
# BOOT_DEADNICS=<n> (#239): n more NICs ahead of the real one on the bus, each
# leased by a slirp of its own whose router is 10.0.2.4: 10.0.2.2 is on-link
# there and nothing answers its ARP, so a SYN to the engine never leaves (the
# wrong wire: no answer, no reset; `restrict=on` would reset).
BOOT_DEADNICS=
# BOOT_ROOTPATH (#271): a second NIC (nic 1, 52:54:00:12:34:57), a UDP
# socket to tests/dhcp-peer.py, which leases it 10.9.0.10 with this text as
# DHCP option 17 (`none`: no option 17), the reservation microdns would send;
# TCP on it is dropped, so connections go on over slirp. BOOT_FORGE1=1 adds
# forge1's forwards (F1_FWD) to slirp: 10.0.2.50 exists.
BOOT_ROOTPATH=
BOOT_FORGE1=
# BOOT_ROUTER (#286): the router that peer's lease names; with it the peer also
# pings from off the subnet.
BOOT_ROUTER=
# BOOT_STALE (#291): a disk image ahead of BOOT_DISK in the boot order.
BOOT_STALE=
# BOOT_FRESH=1 (#262): the fresh install's drives (`fresh_drives`) beside
# the CD.
BOOT_FRESH=
boot() {
    local name=$1 cpu=$2 rng=$3 claim=$4 ntp=$5; shift 5
    # NET_ONLY=<name>: run that boot alone (a rerun of one failure).
    [[ -z "${NET_ONLY:-}" || "$NET_ONLY" == "$name" ]] || return 0
    rm -f "$W/claim.ok" "$W/claim.new" "$W/claim.slow" "$W/ntp.bad" "$W/intent" "$W/intent.split"
    [[ -n $BOOT_SPLIT ]] && : > "$W/intent.split"
    [[ $claim == ok ]] && : > "$W/claim.ok"
    [[ $claim == new ]] && : > "$W/claim.new"
    [[ -n $BOOT_INTENT ]] && printf '%s\n' "$BOOT_INTENT" > "$W/intent"
    [[ -n $BOOT_SLOW ]] && printf '%s\n' "$BOOT_SLOW" > "$W/claim.slow"
    [[ $ntp == bad ]] && : > "$W/ntp.bad"
    local iso="$W/$name.iso" log="$W/$name.serial" txt="$W/$name.txt"
    local args=(--iso --binary "$EFI" --engine 10.0.2.2 --api-port "$PORT" --port "${BOOT_PORT:-$NVME_PORT}"
                --ntp "10.0.2.2:$NTP_PORT" --output "$iso")
    [[ -n "$rng" ]] && args+=(--rng "$rng")
    [[ -n "$BOOT_DRIVERS" ]] && args+=(--drivers "$BOOT_DRIVERS")
    [[ -n "$BOOT_PREFER" ]] && args+=(--prefer-media-drivers "$BOOT_PREFER")
    [[ -n "$BOOT_NIC_VERBOSE" ]] && args+=(--nic-verbose)
    [[ -n "$BOOT_ESP" ]] && args+=(--esp "$BOOT_ESP")
    if [[ -n "$BOOT_NOFALLBACK" ]]; then args+=(--no-fallback); else args+=(--nsid 1); fi
    [[ -n "$BOOT_PIN" ]] && args=("${args[@]/#--engine/--portal}")
    # The shipped boot's medium names a self-update (#83), which an ISO must
    # skip as read-only; the other names none.
    [[ $name == shipped ]] && args+=(--update "http://10.0.2.2:$PORT/api/v1/boothelpers/stormbootx-test")
    # It also names a media label, which every claim carries (#90).
    [[ $name == shipped ]] && args+=(--media "agent test")
    # And the log's collector (#162).
    [[ $name == shipped ]] && args+=(--syslog "10.0.2.2:$SYSLOG_PORT")
    [[ -n "$BOOT_SYSLOG" ]] && args+=(--syslog "$BOOT_SYSLOG")
    # args[0] is --iso; a later --output wins.
    [[ $BOOT_HTTP == img ]] && { iso="$W/$name.img"; args=("${args[@]:1}" --size 64 --fat 32 --output "$iso"); }
    "$ROOT/scripts/build-boot-agent.sh" "${args[@]}" >/dev/null
    [[ $name == jitter ]] && write_install_config "$iso"
    [[ -n "$BOOT_IC" ]] && write_install_config "$iso" "$BOOT_IC"
    [[ -n "$BOOT_CONF" ]] && append_conf "$iso" "$BOOT_CONF"
    cp "$OVMF_VARS" "$W/$name.vars"
    : > "$W/stub.log"
    : > "$W/ntp.log"
    : > "$W/syslog.log"
    # The ISO on virtio-scsi, not -cdrom: OVMF's ATA PIO path on q35's
    # emulated CD looped on ATAPI PACKET commands and the boot never started
    # stormbootx (#124; shell-ovmf, on virtio-scsi, never did).
    local extra=() net=(-netdev user,id=n0) nicopt= ipv4=no
    local media=(-device virtio-scsi-pci,id=cdscsi
                 -drive if=none,id=cd0,media=cdrom,format=raw,readonly=on,file="$iso"
                 -device scsi-cd,drive=cd0,bus=cdscsi.0,bootindex=1)
    [[ $BOOT_NET == dead ]] && net=(-netdev hubport,id=n0,hubid=7)
    [[ -n $BOOT_FORGE1 ]] && net=(-netdev "user,id=n0$F1_FWD")
    local peer=() peerpid=
    if [[ -n $BOOT_ROOTPATH ]]; then
        local gp pp rp=()
        read -r gp pp < <(python3 -c 'import socket
a=socket.socket(socket.AF_INET,socket.SOCK_DGRAM); a.bind(("127.0.0.1",0))
b=socket.socket(socket.AF_INET,socket.SOCK_DGRAM); b.bind(("127.0.0.1",0))
print(a.getsockname()[1], b.getsockname()[1])')
        [[ $BOOT_ROOTPATH == none ]] || rp=(--root-path "$BOOT_ROOTPATH")
        [[ -z $BOOT_ROUTER ]] || rp+=(--router "$BOOT_ROUTER" --far-ping)
        : > "$W/peer.log"
        python3 "$ROOT/tests/dhcp-peer.py" "$gp" "$pp" "$W/peer.log" "${rp[@]}" &
        peerpid=$!
        peer=(-netdev "dgram,id=r0,local.type=inet,local.host=127.0.0.1,local.port=$gp,remote.type=inet,remote.host=127.0.0.1,remote.port=$pp"
              -device virtio-net-pci,netdev=r0,mac=52:54:00:12:34:57,romfile=)
    fi
    if [[ -n $BOOT_PXE ]]; then
        mkdir -p "$W/tftp" && cp "$PAYLOAD" "$W/tftp/payload.efi"
        net=(-netdev user,id=n0,tftp="$W/tftp",bootfile=payload.efi)
        nicopt=,bootindex=2 ipv4=yes
        extra+=(-device virtio-rng-pci)
    fi
    if [[ -n $BOOT_HTTP ]]; then
        cp "$iso" "$W/http/$name.$BOOT_HTTP"
        media=()
        nicopt=,bootindex=1 ipv4=yes
        extra+=(-device virtio-rng-pci)
    fi
    local dead=() k
    for ((k = 1; k <= ${BOOT_DEADNICS:-0}; k++)); do
        dead+=(-netdev "user,id=dn$k,host=10.0.2.4" -device "virtio-net-pci,netdev=dn$k,romfile=")
    done
    [[ $name == shipped ]] && extra+=("${LOCAL_DRIVES[@]}")
    [[ -n $BOOT_FRESH ]] && extra+=("${FRESH_DRIVES[@]}")
    [[ -n $BOOT_SMBIOS ]] && extra+=(-smbios "type=11,value=$BOOT_SMBIOS")
    [[ -n $BOOT_SERIAL ]] && extra+=(-smbios "type=1,serial=$BOOT_SERIAL")
    [[ -n "$BOOT_DISK" ]] && extra+=(-device virtio-scsi-pci,id=scsi0
        -drive if=none,id=d0,format=raw,file="$BOOT_DISK" -device scsi-hd,drive=d0,bus=scsi0.0,serial=LOCALDISK1,bootindex=3)
    [[ -n "$BOOT_STALE" ]] && extra+=(-drive if=none,id=d1,format=raw,file="$BOOT_STALE"
        -device scsi-hd,drive=d1,bus=scsi0.0,serial=STALEDISK1,bootindex=2)
    say "[$name] booting under OVMF ($accel, cpu $cpu, rng ${rng:-as shipped}, up to ${LIMIT}s)"
    local attempt=1 qemu t
    while :; do
    rm -f "$W/$name.mon" "$W/$name.pcap"
    : > "$log"; : > "$W/$name.debug"
    cp "$OVMF_VARS" "$W/$name.vars"
    if [[ -n $BOOT_HTTP ]]; then
        python3 "$ROOT/tests/bootvar.py" "$W/$name.vars" "http://10.0.2.2:$HTTP_PORT/$name.$BOOT_HTTP" \
            | sed "s/^/net-ovmf: [$name] /" || die "[$name] no URI boot option written"
    fi
    qemu-system-x86_64 -machine q35,accel="$accel" -cpu "$cpu" -m 1024 \
        -drive if=pflash,format=raw,readonly=on,file="$OVMF_CODE" \
        -drive if=pflash,format=raw,file="$W/$name.vars" \
        -fw_cfg name=opt/org.tianocore/IPv4Support,string=$ipv4 \
        -fw_cfg name=opt/org.tianocore/IPv6Support,string=no \
        "${dead[@]}" "${net[@]}" -device "${BOOT_NIC:-virtio-net-pci},netdev=n0$([[ -n $BOOT_NIC_ROM ]] || echo ,romfile=)$nicopt${BOOT_NICDEV:+,$BOOT_NICDEV}" \
        -object filter-dump,id=fd0,netdev=n0,file="$W/$name.pcap" \
        "${peer[@]}" "${media[@]}" "${extra[@]}" \
        -debugcon file:"$W/$name.debug" -global isa-debugcon.iobase=0x402 \
        -monitor unix:"$W/$name.mon",server,nowait \
        -display none -serial file:"$log" -no-reboot &
    qemu=$! t=0
    # BOOT_KEY (#189): a person pressing that key once stormbootx has started,
    # until the console comes up or the VM ends.
    if [[ -n $BOOT_KEY ]]; then
        ( while kill -0 "$qemu" 2>/dev/null && ! grep -q "stormbootx console\." "$log" 2>/dev/null; do
              grep -q "NVMe/TCP boot extension" "$log" 2>/dev/null \
                  && python3 "$ROOT/tests/screen.py" key "$W/$name.mon" "$BOOT_KEY" >/dev/null 2>&1
              sleep 0.2
          done
          if [[ -n $BOOT_TYPE ]] && grep -q "stormbootx console\." "$log" 2>/dev/null; then
              local cmds line n
              # A `c` sent just before the console came up may still be in
              # the keyboard's queue: Enter once, after a second, so it goes
              # as a line of its own (`cpci` was typed once).
              sleep 1
              n=$(grep -o '> ' "$log" | wc -l)
              python3 "$ROOT/tests/screen.py" key "$W/$name.mon" ret >/dev/null 2>&1 || true
              for _ in $(seq 1 50); do
                  (( $(grep -o '> ' "$log" | wc -l) > n )) && break
                  sleep 0.2
              done
              IFS='|' read -ra cmds <<< "$BOOT_TYPE"
              for line in "${cmds[@]}"; do
                  # The prompt this line answers, then the keys.
                  n=$(grep -o '> ' "$log" | wc -l)
                  python3 "$ROOT/tests/screen.py" type "$W/$name.mon" "$line" >/dev/null 2>&1 || break
                  # Its answer: the next prompt, or the console gone.
                  for _ in $(seq 1 150); do
                      (( $(grep -o '> ' "$log" | wc -l) > n )) && break
                      grep -q "continuing\." "$log" 2>/dev/null && break
                      kill -0 "$qemu" 2>/dev/null || break
                      sleep 0.2
                  done
              done
          fi ) &
    fi
    # Stop once the payload has spoken, or at a fall-through.
    local stuck=
    while kill -0 "$qemu" 2>/dev/null && (( t < LIMIT )); do
        grep -qE "${WAIT_FOR:-is there a TCP/IP stack in this firmware|no network boot: ${STOP_AT:+|$STOP_AT}}" "$log" 2>/dev/null \
            && { sleep "$BOOT_SETTLE"; break; }
        # #124: stormbootx starts within seconds. A boot that has not after a
        # minute never did (it ran the whole 240 s each time), so say what the
        # firmware, the guest and the host are doing, and start it once more.
        if (( t == START_LIMIT )) && ! grep -q "NVMe/TCP boot extension" "$log" 2>/dev/null; then
            stuck=1
            break
        fi
        sleep 1; t=$((t + 1))
    done
    if [[ -n $stuck ]]; then
        start_stall "$name" "$qemu" "$attempt"
        kill "$qemu" 2>/dev/null || true; wait "$qemu" 2>/dev/null || true
        if (( attempt == 1 )); then
            attempt=2
            say "[$name] booting it once more (#124)"
            : > "$W/stub.log"; : > "$W/ntp.log"; : > "$W/syslog.log"
            continue
        fi
        say "[$name] stormbootx did not start, twice"
    fi
    break
    done
    local how="stopped at its stop line"
    # SCREEN_PNG=1: the shipped boot's screen as the payload starts, the boot
    # panel with every step done (#144), as a base64 PNG in the log.
    if [[ -n "${SCREEN_PNG:-}" && $name == shipped ]] && kill -0 "$qemu" 2>/dev/null; then
        python3 "$ROOT/tests/screen.py" dump "$W/$name.mon" "$W/$name.ppm" \
            && say "[$name] png $(python3 "$ROOT/tests/screen.py" png "$W/$name.ppm")"
    fi
    # #220: the payload runs under the panel's last frame, the boot
    # screen's first (stormblock-screen-spec), left up for it to draw over.
    local handover=
    # #236: an image with no pallet gets no frame: its bootloader has the
    # firmware's console.
    if [[ $name == shipped || $name == plainimg* ]] && kill -0 "$qemu" 2>/dev/null; then
        python3 "$ROOT/tests/screen.py" dump "$W/$name.mon" "$W/$name.ppm" \
            && handover=$(python3 "$ROOT/tests/screen.py" frame "$W/$name.ppm" || true)
        say "[$name] $handover"
    fi
    local band=
    if [[ -n $BOOT_BAND ]] && kill -0 "$qemu" 2>/dev/null; then
        python3 "$ROOT/tests/screen.py" dump "$W/$name.mon" "$W/$name.ppm" \
            && band=$(python3 -c 'import sys
d = open(sys.argv[1], "rb").read()
parts = d.split(maxsplit=4)
w, h = int(parts[1]), int(parts[2])
px = parts[4]
rows = [px[(y * w) * 3:(y * w + w) * 3] for y in range(h - 8, h)]
green = sum(1 for r in rows for i in range(0, len(r), 3) if r[i] < 0x40 and r[i + 1] > 0x80 and r[i + 2] < 0x40)
print("band        : %s (%d of %d pixels in the bottom 8 rows of %dx%d)" % ("green along the bottom" if green >= 0.9 * 8 * w else "not green", green, 8 * w, w, h))' "$W/$name.ppm")
        say "[$name] $band"
        # #219: the frame after ExitBootServices, the handoff row poked in
        # as done, for a reader of the log.
        say "[$name] png $(python3 "$ROOT/tests/screen.py" png "$W/$name.ppm")"
    fi
    kill -0 "$qemu" 2>/dev/null || how="qemu exited by itself"
    (( t < LIMIT )) || how="ran the whole ${LIMIT}s"
    kill "$qemu" 2>/dev/null || true; wait "$qemu" 2>/dev/null || true
    if [[ -n $peerpid ]]; then
        kill "$peerpid" 2>/dev/null || true; wait "$peerpid" 2>/dev/null || true
        say "[$name] the DHCP peer on nic 1 (#271):"
        sed 's/^/  > /' "$W/peer.log"
    fi
    say "[$name] $how after ${t}s"
    # The firmware's debug port is read too: an exception dump may go there.
    cat "$log" "$W/$name.debug" 2>/dev/null | tr -d '\r' | sed 's/\x1b\[[0-9;]*[A-Za-z]//g' > "$txt"
    [[ -n $band ]] && printf '%s\n' "$band" >> "$txt"
    [[ -n $handover ]] && printf '%s\n' "$handover" >> "$txt"
    [[ $how == "qemu exited by itself" ]] && printf 'net-ovmf    : qemu exited by itself\n' >> "$txt"
    say "[$name] console:"
    grep -v '^\s*$' "$txt" | sed -n '1,90s/^/  | /p'
    say "[$name] stub log:"
    sed 's/^/  > /' "$W/stub.log" "$W/ntp.log"
    group_frames "$W/$name.pcap"
    say "[$name] log frames (#162): $(grep -c '^syslog ' "$W/syslog.log") to the collector, $(grep -c '^mcast ' "$W/syslog.log") to the group; the first and last of each:"
    { grep -m2 '^syslog ' "$W/syslog.log"; grep '^syslog ' "$W/syslog.log" | tail -1
      grep -m2 '^mcast ' "$W/syslog.log"; grep '^mcast ' "$W/syslog.log" | tail -1; } | cut -c1-200 | sed 's/^/  ~ /' || true
    local fail=0 want
    for want in "$@"; do
        if [[ "$want" == log:* ]]; then
            grep -qF -- "${want#log:}" "$W/syslog.log" && say "[$name] log frame: ${want#log:}" \
                || { say "[$name] log frame missing: ${want#log:}"; fail=1; }
        elif [[ "$want" == not-log:* ]]; then
            grep -qF -- "${want#not-log:}" "$W/syslog.log" && { say "[$name] unexpected log frame: ${want#not-log:}"; fail=1; } \
                || say "[$name] no log frame, as it should be: ${want#not-log:}"
        elif [[ "$want" == stub:* ]]; then
            grep -qF -- "${want#stub:}" "$W/stub.log" "$W/ntp.log" && say "[$name] stub saw: ${want#stub:}" \
                || { say "[$name] stub missing: ${want#stub:}"; fail=1; }
        elif [[ "$want" == not-stub:* ]]; then
            grep -qF -- "${want#not-stub:}" "$W/stub.log" && { say "[$name] stub unexpectedly saw: ${want#not-stub:}"; fail=1; } \
                || say "[$name] stub never saw, as it should be: ${want#not-stub:}"
        elif [[ "$want" == not:* ]]; then
            grep -qF -- "${want#not:}" "$txt" && { say "[$name] unexpected: ${want#not:}"; fail=1; } \
                || say "[$name] absent, as it should be: ${want#not:}"
        elif grep -qF -- "$want" "$txt"; then
            say "[$name] found: $want"
        else
            say "[$name] missing: $want"; fail=1
        fi
    done
    if [[ $fail -ne 0 ]]; then
        # The head above is mostly the firmware's debug port; the boot's own
        # console is the serial log's end.
        say "[$name] serial console, last 60 lines:"
        tr -d '\r' < "$log" | sed 's/\x1b\[[0-9;?]*[A-Za-z]//g' | grep -v '^\s*$' | tail -60 | sed 's/^/  | /'
        say "[$name] the firmware's debug port, last 40 lines (#124):"
        { tr -d '\r' < "$W/$name.debug" | grep -v '^\s*$' | tail -40 | sed 's/^/  : /'; } || true
        die "[$name] expected lines missing"
    fi
}

if [[ "${ARCH:-x86_64}" == arm64 ]]; then
    # shellcheck source=tests/aavmf-boots.sh
    source "$ROOT/tests/aavmf-boots.sh"
    say "PASS"
    exit 0
fi

if [[ -n "${UPDATE_KEY:-}" ]]; then
    # shellcheck source=tests/update-boots.sh
    source "$ROOT/tests/update-boots.sh"
    say "PASS"
    exit 0
fi

common=(
    "nic 0: driver Virtio Network Driver"
    "tcp4        : smoltcp over SNP (nic 0 "
    "nic 0: leased 10.0.2.15/24 gw 10.0.2.2  mtu 1500 ("
    "engine      : stormblock 19.4.0  (universal boot)"
    "namespace : "
    "x 4096 bytes"
    "blockio     : published on handle"
    "blockio     : 96 MiB read in all"
    "is there a TCP/IP stack in this firmware"
    "not:no network boot"
    "stub:GET /api/v1/health"
    "stub:POST /api/v1/synonyms/boothost/"
    "stub:{\"agent\":{\"name\":\"stormbootx\",\"version\":\"$VERSION\""
    "not:EFI_TCP4 is not present"
    "stub:NTP request from "
)
host_cpu=max
[[ $accel == kvm ]] && host_cpu=host

# #231 (47063dda87c6): a NIC that fails to start after stormbootx's
# exclusive open is given back at once. tests/nicfail-ovmf.sh builds the
# binary that fails nic 0 there; with the firmware's IPv4 stack on, its PXE
# is the next boot option and must lease and start the payload on that NIC.
# Only that decides: with the IPv4 stack on, OVMF shows a second SNP handle
# (nic 1), which may start once nic 0 is given back, so whether stormbootx
# itself has a network here is not asked. On the old code the PXE option
# said `Not Found` (the NIC still held) and nothing started.
if [[ -n "${NICFAIL:-}" ]]; then
    BOOT_NOFALLBACK=1 BOOT_PXE=1 WAIT_FOR="is there a TCP/IP stack in this firmware" BOOT_SETTLE=3 \
    boot nicfail "$host_cpu" "" 404 good \
        "nic 0: driver Virtio Network Driver" \
        "nic 0: given back to the firmware (exclusive SNP closed, reconnected)" \
        "nic 0: not used (failed on purpose after its exclusive open (STORMBOOTX_NET_TEST_FAIL, a test build))" \
        "is there a TCP/IP stack in this firmware" \
        "not:SNP not closed"
    grep -qE "Start PXE over IPv4|Station IP address is" "$W/nicfail.txt" \
        && say "[nicfail] the firmware's PXE ran on the NIC stormbootx gave back" \
        || say "note: no PXE banner on the console (the payload's banner is the evidence)"
    say "PASS"
    exit 0
fi
boot shipped "$host_cpu" "" 404 good "${common[@]}" "rng         : " \
    "handover    : the spec's frame stays up (" \
    "not:handover    : the firmware's console" \
    "engine      : no boot port at 10.0.2.2:9089 (" \
    "engine      : reached 10.0.2.2:$PORT (api_port)" \
    "handed down : StormBootEngine = 10.0.2.2:$PORT  (attributes 0x6)" \
    "handoff     : StormBootHostNqn = nqn.2026-09.lo.storm:host-" \
    "handed down : StormBootHostNqn = nqn.2026-09.lo.storm:host-" \
    "clock       : was " \
    ", set to 2031-05-04 03:02:0" \
    " UTC from 10.0.2.2:$NTP_PORT (step +" \
    "handoff     : StormBootClock = synced:10.0.2.2" \
    "handed down : StormBootClock = synced:10.0.2.2  (attributes 0x6)" \
    "rtc         : 2031-05-04 03:0" \
    "update      : the boot medium is read-only (an ISO or virtual media); not updated" \
    "timing      : drivers " \
    ", lease+engine " \
    " in all" \
    "not:, name 1." \
    "not:, name 2." \
    "not:, clock 1." \
    "  transfer  : 128 KiB per command, 8 in flight  (controller MDTS 5; " \
    "stub:nvme: 2 reads in flight" \
    "stub:\"media\":\"agent test\",\"api_port\":9180,\"log\":\"stormbootx " \
    "last log    : not kept (the boot medium is read-only)" \
    "stub:agent kept: " \
    "not-stub:\"last_log\":" \
    "inventory   : 1 NIC(s), " \
    "not:nic fec" \
    " disk(s), no BMC; " \
    "  system    : QEMU " \
    "  firmware  : " \
    ": nvme  QEMU NVMe Ctrl  serial NVME0167  fw " \
    "  wwn eui.0011223344556677  64 MiB  512 B sectors  nvme" \
    "/NVMe(0x1," \
    "              gpt: 1 esp 32 MiB \"EFI system\" (EFI: BOOT, ubuntu), 2 linux 30 MiB" \
    ": sata  QEMU HARDDISK  serial SATA0167  fw " \
    "  wwn naa.5000c500a1b2c3d4  128 MiB  512 B sectors (4096 B physical)  ssd" \
    ": scsi  QEMU QEMU HARDDISK  serial SCSI0167  fw " \
    "  wwn naa.5000c500a1b2c3d5  256 MiB  512 B sectors  hdd" \
    ": scsi  QEMU QEMU CD-ROM  " \
    "stub:\"inventory\":{\"v\":2,\"bmc\":false,\"nics\":[{\"mac\":\"52:54:00:12:34:56\",\"link\":true,\"driver\":\"Virtio Network Driver\",\"media_driver\":false,\"pci\":\"0000:00:" \
    "stub:\"id\":\"1af4:1000\",\"mtu\":1500}]" \
    "stub:\"disk_count\":4," \
    "stub:{\"bus\":\"nvme\",\"path\":\"PciRoot(0x0)/" \
    "stub:\"model\":\"QEMU NVMe Ctrl\",\"serial\":\"NVME0167\"," \
    "stub:\"partitions\":[{\"n\":1,\"kind\":\"esp\",\"bytes\":33554432,\"name\":\"EFI system\",\"efi\":[\"BOOT\",\"ubuntu\"]},{\"n\":2,\"kind\":\"linux\"," \
    "stub:\"wwn\":\"naa.5000c500a1b2c3d4\",\"media\":\"ssd\",\"blocks\":262144,\"block_size\":512,\"physical_block_size\":4096," \
    "stub:\"serial\":\"SCSI0167\"," \
    "stub:\"system\":{\"vendor\":\"QEMU\"," \
    "stub:\"firmware\":{" \
    "stub:{\"pci\":\"0000:00:1f.2\",\"id\":\"8086:2922\",\"class\":\"01:06:01\"" \
    "stub:\"removable\":true,\"medium\":true" \
    "stub:\"cpu\":{\"model\":" \
    "stub:\"memory\":{\"mb\":1024,\"dimms\":1}}" \
    "stub:inventory kept: an object of " \
    "not-stub:NOT kept" \
    "not-stub:NOT JSON" \
    "install cfg : none on the media (\\stormboot\\install-config.yaml)" \
    "not:handed down : StormBootInstallConfig" \
    "log         : sent to the stormcast group 239.255.42.1:5514 and to 10.0.2.2:$SYSLOG_PORT (syslog in \\stormboot\\stormboot.conf) as " \
    "log:syslog <134>1 - " \
    "log: stormbootx - - - stormbootx $VERSION (" \
    "log: stormbootx - - - tcp4        : smoltcp over SNP (nic 0 " \
    "log:syslog <134>1 2031-05-04T03:0" \
    "log: stormbootx - - - RESULT: image attached; starting its bootloader." \
    "log:mcast ttl=4 <134>1 - " \
    "log:mcast ttl=4 <134>1 2031-05-04T03:0" \
    "not-log:is there a TCP/IP stack in this firmware"
grep -q "rng         : jitter" "$W/shipped.txt" && say "note: the shipped boot fell back to jitter"
BOOT_INTENT=install \
boot jitter "$host_cpu,-rdrand,-rdseed" cpu ok bad "${common[@]}" "rng         : jitter" \
    "intent      : install" \
    "clock       : NTP unreachable at 10.0.2.2:$NTP_PORT (the server says it is not synchronised (LI 3)); left at " \
    "handed down : StormBootClock = unsynced  (attributes 0x6)" \
    "not:rtc         : 2031" \
    "booting stubhost's image" \
    "handoff     : StormBootTag = stubhost" \
    "handed down : StormBootTag = stubhost  (attributes 0x6)" \
    "handed down : StormBootHostNqn = nqn.2026-09.lo.storm:host-stubhost  (attributes 0x6)" \
    "update      : not configured (no update = in \\stormboot\\stormboot.conf)" \
    "handoff     : StormBootInstallConfig ($IC_LEN bytes in 3 chunk(s)) = v1:$IC_LEN:3:$IC_SHA" \
    "handed down : StormBootInstallConfig = v1:$IC_LEN:3:$IC_SHA  (attributes 0x6)" \
    "install cfg : $IC_LEN bytes reassembled from 3 chunk(s), length and sha256 match" \
    "not:stub@test" \
    "log         : sent to the stormcast group 239.255.42.1:5514 and to 10.0.2.2:$SYSLOG_PORT (syslog in \\stormboot\\install-config.yaml) as " \
    "log:syslog <134>1 - stubhost stormbootx - - - RESULT: image attached" \
    "log:mcast ttl=4 <134>1 - stubhost stormbootx - - - " \
    "not-log:stub@test"

# #100: `nvme_depth = 1` is one read at a time, as before #100: the same
# boot as shipped's, for its blockio MiB/s line beside shipped's.
BOOT_CONF="nvme_depth = 1" \
boot depth1 "$host_cpu" "" 404 good \
    "  transfer  : 128 KiB per command, 1 in flight, nvme_depth  (controller MDTS 5; " \
    "blockio     : 96 MiB read in all" \
    "is there a TCP/IP stack in this firmware" \
    "stub:nvme: 1 reads in flight" \
    "not-stub:nvme: 2 reads in flight" \
    "not:no network boot"
for b in shipped depth1; do
    [[ -f "$W/$b.txt" ]] && say "#100 $b: $(grep -m1 'transfer  :' "$W/$b.txt" | sed 's/^ *//'); $(grep 'blockio     : 96 MiB read in all' "$W/$b.txt" | tail -1)"
done

# #15: a machine nothing has named and the engine has never seen. It must
# claim `boothost/default` by its MAC (the engine is newer than 19.3.0),
# boot the provisional host the engine minted, and hand that name down.
boot newhost "$host_cpu" "" new good \
    "engine      : stormblock 19.4.0  (universal boot)" \
    "name        : none from DHCP or reverse DNS" \
    "claim       : boothost/default as 52:54:00:12:34:56 at " \
    "  booting the default image as mac-525400123456" \
    "handed down : StormBootTag = mac-525400123456  (attributes 0x6)" \
    "handed down : StormBootHostNqn = nqn.2026-09.lo.storm:host-mac-525400123456  (attributes 0x6)" \
    "blockio     : 96 MiB read in all" \
    "is there a TCP/IP stack in this firmware" \
    "stub:POST /api/v1/synonyms/boothost/default/claim {" \
    "stub:\"mac\":\"52:54:00:12:34:56\"" \
    "not:no network boot"

# #157: an engine slow to mint the clone. Two installs' claims at once took
# forge over the 30 s every other read gets, and the empty buffer of that
# timeout read as `no HTTP status line`. A claim waits CLAIM_SECS (90 s),
# saying so every 10 s, so a 40 s claim must boot.
BOOT_SLOW=40 \
boot slowclaim "$host_cpu" "" ok good \
    "stub:claim held for 40 s" \
    "    waiting for the reply (10 s)" \
    "    waiting for the reply (30 s)" \
    "booting stubhost's image" \
    "blockio     : 96 MiB read in all" \
    "is there a TCP/IP stack in this firmware" \
    "not:no reply within" \
    "not:no HTTP status line" \
    "not:no network boot"

# #183: an engine with a boot port takes every request of the boot, and the
# initramfs is told so; the other stub, its api_port, sees nothing. (Every other
# boot here is the engine with none: the default 9089 refused, api_port used.)
BOOT_CONF="boot_port = $ENGINE_BOOT_PORT" \
boot bootport "$host_cpu" "" ok good \
    "engine      : reached 10.0.2.2:$ENGINE_BOOT_PORT (the boot port)" \
    "claim       : boothost/default as 52:54:00:12:34:56 at 10.0.2.2:$ENGINE_BOOT_PORT" \
    "handoff     : StormBootEngine = 10.0.2.2:$ENGINE_BOOT_PORT" \
    "handed down : StormBootEngine = 10.0.2.2:$ENGINE_BOOT_PORT  (attributes 0x6)" \
    "stub:bootport: GET /api/v1/health" \
    "stub:bootport: GET /api/v1/synonyms/boothost/525400123456/intent" \
    "stub:/command" \
    "stub:bootport: POST /api/v1/synonyms/boothost/default/claim" \
    "blockio     : 96 MiB read in all" \
    "is there a TCP/IP stack in this firmware" \
    "not:(api_port)"
# Only when bootport ran: under NET_ONLY=<another boot> the stub log is that
# boot's (#221).
if [[ -z "${NET_ONLY:-}" || "$NET_ONLY" == bootport ]]; then
    grep -qE '^(GET|POST) ' "$W/stub.log" && die "[bootport] api_port was asked too"
    say "[bootport] api_port saw nothing"
fi
# A listener that never answers is not an engine: api_port, within the budget.
BOOT_CONF="boot_port = $SILENT_PORT" \
boot bootport-silent "$host_cpu" "" ok good \
    "engine      : no boot port at 10.0.2.2:$SILENT_PORT (" \
    "engine      : reached 10.0.2.2:$PORT (api_port)" \
    "stub:GET /api/v1/health" \
    "handed down : StormBootEngine = 10.0.2.2:$PORT  (attributes 0x6)" \
    "is there a TCP/IP stack in this firmware"
# #239 (7e4c6aff3459): four leased NICs, only the last on the engine's wire.
# The first three take their 5 s each, the whole 15 s, and the fourth must
# still be asked and reach the boot port, not api_port.
BOOT_DEADNICS=3 BOOT_CONF="boot_port = $ENGINE_BOOT_PORT" STOP_AT="engine      : stormblock 19.4.0" BOOT_SETTLE=1 \
boot bootport-fourth "$host_cpu" "" ok good \
    "    nic 3 (" \
    ") reached 10.0.2.2:$ENGINE_BOOT_PORT" \
    "engine      : reached 10.0.2.2:$ENGINE_BOOT_PORT (the boot port)" \
    "not:no boot port at" \
    "not:(api_port)"
# `off` asks api_port alone.
BOOT_CONF="boot_port = off" STOP_AT="engine      : stormblock 19.4.0" BOOT_SETTLE=1 \
boot bootport-off "$host_cpu" "" ok good \
    "engine      : reached 10.0.2.2:$PORT (api_port)" \
    "not:no boot port at"

# #54: an attach that boots nothing, on a machine with one blank local disk.
# The fall-through must take the attached disk back before returning, or
# the firmware, probing disks for the next boot option, calls into the
# unloaded image (pvetest1: #UD at RIP 0x47FFFFFCA). The firmware gets 25 s
# after the fall-through to try every boot option.
truncate -s 64M "$W/local.img"
BOOT_PORT=$BLANK_PORT BOOT_DISK="$W/local.img" BOOT_SETTLE=25 \
boot noesp "$host_cpu" "" 404 good \
    "blockio     : published on handle" \
    "no network boot: " \
    "blockio     : withdrawn" \
    "RESULT: falling through to the local disk (1 found)" \
    "not:handle(s) an earlier start published are still installed" \
    "not:X64 Exception" \
    "not:!!!!"

# #42: the bridge on the attached image. With `esp = stormbootx` the
# firmware's FAT is not asked: stormbootx reads the ESP over NVMe/TCP, puts
# its own read-only filesystem on the ESP's partition handle in place of
# OVMF's FAT, and starts the 96 MiB BOOTX64.EFI under it. The payload must
# find that filesystem as its own volume, read-only, and be refused a write.
# #236 (89b3587e2182): an image with no stormcos pallet has a bootloader that
# is not stormuefi, which may draw a menu or ask for a key, so it gets the
# firmware's console: stormbootx says so, suspends the panel before it
# starts, and the screen under it is not the panel's frame. Both paths: the
# firmware's FAT, and stormbootx's own read (esp = stormbootx).
for bridge in "" stormbootx; do
    # The firmware's FAT reads all 96 MiB through the BlockIO; on the bridge
    # stormbootx reads the file itself and says so.
    started="blockio     : 96 MiB read in all"
    [[ -n $bridge ]] && started="boot        : starting \\EFI\\BOOT\\BOOTX64.EFI from the attached image (read by stormbootx)"
    BOOT_PORT=$PLAIN_PORT BOOT_ESP=$bridge \
    boot "plainimg${bridge:+-bridge}" "$host_cpu" "" 404 good \
        "handover    : the firmware's console, for a bootloader that is not stormuefi (no stormcos pallet on the image)" \
        "$started" \
        "is there a TCP/IP stack in this firmware" \
        "handover    : no frame: " \
        "not:handover    : the spec's frame stays up"
done

BOOT_ESP=stormbootx \
boot bridge "$host_cpu" "" ok good \
    "boot        : the firmware did not load it (esp = stormbootx); reading the ESP here" \
    "esp fs      : read-only filesystem on the ESP's partition handle, the firmware's FAT disconnected from it" \
    "boot        : starting \\EFI\\BOOT\\BOOTX64.EFI from the attached image (read by stormbootx)" \
    "boot fs     : " \
    ", read-only, label " \
    'boot fs     : \EFI\BOOT lists . | .. | BOOTX64.EFI' \
    "boot fs     : BOOTX64.EFI is 100663296 bytes; not hashed here" \
    "boot fs     : create refused (WRITE_PROTECTED)" \
    "is there a TCP/IP stack in this firmware"

# #219: the handoff's guard. `ebs`: the payload calls ExitBootServices as
# Linux's EFI stub does; stormbootx's line must come before it (the
# BEFORE_EXIT_BOOT_SERVICES group), the payload must get past it, and the
# screen's bottom must be the green line painted after the drivers' handlers.
# `watchdog`: a payload that hangs before ExitBootServices; the UEFI watchdog
# (handoff_watchdog = 15) resets the machine, which ends QEMU (-no-reboot).
# The 15 s is the medium's as read at start (#242, 6406ecfd9ee8): stormbootx
# says so when anything reads the medium with an image attached (#46), and
# that line must not appear. (An ejected CD proves nothing: OVMF's FAT kept
# answering from what it had read.)
BOOT_SMBIOS=tcp4probe:ebs BOOT_BAND=1 WAIT_FOR="tcp4probe   : past ExitBootServices" BOOT_SETTLE=1 \
boot ebs "$host_cpu" "" ok good \
    "handoff     : watchdog 300 s until ExitBootServices; ExitBootServices marked (a console line before, a green line on the " \
    " screen and the handoff row done on 1 screen(s), a serial line at io 0x3f8 (" \
    "tcp4probe   : calling ExitBootServices (SMBIOS OEM string tcp4probe:ebs)" \
    "handoff     : ExitBootServices called by the bootloader; the drivers stop their devices, the kernel is next" \
    "handoff     : every ExitBootServices handler returned; the kernel has the machine" \
    "tcp4probe   : past ExitBootServices" \
    "band        : green along the bottom" \
    "not:ExitBootServices refused four times"
BOOT_SMBIOS=tcp4probe:hang BOOT_CONF="handoff_watchdog = 15" WAIT_FOR="never printed: the watchdog ends this boot" \
boot watchdog "$host_cpu" "" ok good \
    "handoff     : watchdog 15 s until ExitBootServices" \
    "not:read from the boot medium with an image attached" \
    "tcp4probe   : hanging before ExitBootServices (SMBIOS OEM string tcp4probe:hang)" \
    "net-ovmf    : qemu exited by itself" \
    "not:handoff     : ExitBootServices called by the bootloader"

# #88: a NIC nothing answers. The boot must say so once a second (link, DHCP
# out and in, frames in) instead of sitting silent until the engine's 30 s
# connect gives up, and must name the NIC's driver before its first SNP call.
BOOT_NET=dead STOP_AT="engine      : version unknown" BOOT_SETTLE=1 \
boot nolease "$host_cpu" "" 404 good \
    "nic 0: driver Virtio Network Driver" \
    "waiting for a lease (1 s): nic 0 link UP, DHCP " \
    "waiting for a lease (10 s): nic 0 link UP, DHCP " \
    " 0 in, 0 frames in" \
    "engine      : version unknown (no address after 30 s: nothing answered DHCP on any of 1 NIC(s))" \
    "not:nic 0: leased" \
    "not:has not returned after"

# #11: an engine that says `local` for this machine. The intent is read down
# the claim's names (the DNS name, if any, 404s; the MAC is the host's
# alias), and `local` must fall through with no claim made, so no clone is
# minted.
BOOT_INTENT=local BOOT_SYSLOG=off \
boot intent "$host_cpu" "" ok good \
    "log         : not sent over the network (syslog = off)" \
    "not-log:<13" \
    "engine      : stormblock 19.4.0  (universal boot)" \
    "intent      : local" \
    "no network boot: boot intent for 525400123456 is \`local\`: nothing claimed" \
    "stub:GET /api/v1/synonyms/boothost/525400123456/intent" \
    "not-stub:/claim" \
    "not:blockio     : published on handle" \
    "not:claim       : boothost/" \
    "local       : nothing to boot (" \
    "press c for the network console, or wait 5s to continue"

# #265: the intent under the MAC answers `auto` from a host with no image
# (C2NR0Q2's reverse-DNS name after its install), the default claim 404s,
# and the claim moves on to the serial: that record says `local`, so it is
# read before the claim, and nothing is claimed.
BOOT_SPLIT=1 BOOT_SERIAL=STUB265TAG BOOT_SYSLOG=off \
boot intentsplit "$host_cpu" "" 404 good \
    "service tag : STUB265TAG" \
    "intent      : auto" \
    "claim       : boothost/default as 52:54:00:12:34:56" \
    "intent      : local under STUB265TAG, the record this claim reaches (525400123456 said auto): nothing claimed" \
    "no network boot: boot intent for STUB265TAG is \`local\` (525400123456 said auto): nothing claimed" \
    "stub:GET /api/v1/synonyms/boothost/STUB265TAG/intent" \
    "not-stub:/STUB265TAG/claim" \
    "not:claim       : boothost/STUB265TAG" \
    "not:blockio     : published on handle"

# #271: a machine's own forge, named by its DHCP reservation (option 17,
# `stormboot://a.b.c.d`), stormcentral#1452's `forge=forge1`. Every boot here
# has two NICs: slirp (nic 0, the engines) and a peer that leases nic 1 with
# the reservation's root path. The medium is the same in each, its forge
# 10.0.2.2 (`forge`), which answers every claim, so a boot that asked it
# anything would show it.
#
# portal-forge1: the reservation names forge1 (10.0.2.50): its engine is
# asked, its NVMe port checked, the clone claimed there and the image read
# from its NVMe/TCP stub; forge is asked nothing.
f1_lines() { wc -l < "$W/f1/stub.log" 2>/dev/null || echo 0; }
f1_before=$(f1_lines)
BOOT_ROOTPATH="stormboot://10.0.2.50" BOOT_FORGE1=1 BOOT_CONF="boot_port = off" BOOT_SYSLOG=off \
boot portal-forge1 "$host_cpu" "" ok good \
    "nic 1: leased 10.9.0.10/24 gw 10.9.0.1" \
    "portal      : 10.0.2.50 (DHCP option 17 on nic 1: stormboot://10.0.2.50; the medium names 10.0.2.2" \
    "engine      : reached 10.0.2.50:$PORT (api_port)" \
    "portal      : 10.0.2.50:$NVME_PORT takes NVMe/TCP connections" \
    "engine      : stormblock 19.4.0  (universal boot)" \
    "claim       : boothost/default as 52:54:00:12:34:56 at 10.0.2.50:$PORT" \
    "  portal    : 10.0.2.50:$NVME_PORT  nsid 1" \
    "handoff     : StormBootEngine = 10.0.2.50:$PORT" \
    "blockio     : 96 MiB read in all" \
    "is there a TCP/IP stack in this firmware" \
    "not:no network boot" \
    "not-stub:GET /api/v1/health" \
    "not-stub:/claim"
if [[ -z "${NET_ONLY:-}" || "$NET_ONLY" == portal-forge1 ]]; then
    say "[portal-forge1] forge1's log:"
    tail -n +"$(( f1_before + 1 ))" "$W/f1/stub.log" | cut -c1-160 | sed 's/^/  > /'
    tail -n +"$(( f1_before + 1 ))" "$W/f1/stub.log" | grep -qF "forge1: POST /api/v1/synonyms/boothost/default/claim" \
        || die "[portal-forge1] forge1's engine saw no claim"
    tail -n +"$(( f1_before + 1 ))" "$W/f1/stub.log" | grep -q "^nvme: [0-9]* reads in flight" \
        || die "[portal-forge1] forge1's NVMe/TCP stub served no reads"
    say "[portal-forge1] forge1 took the claim and served the reads; forge was asked nothing"
fi

# portal-default: the reservation's root path cleared (`forge=forge`, the
# way back): the same medium, the default forge, and forge1 asked nothing.
f1_before=$(f1_lines)
BOOT_ROOTPATH=none BOOT_FORGE1=1 BOOT_CONF="boot_port = off" BOOT_SYSLOG=off \
boot portal-default "$host_cpu" "" ok good \
    "nic 1: leased 10.9.0.10/24 gw 10.9.0.1" \
    "portal      : 10.0.2.2 (the medium's; no stormboot:// root path in 2 lease(s)" \
    "claim       : boothost/default as 52:54:00:12:34:56 at 10.0.2.2:$PORT" \
    "  portal    : 10.0.2.2:$NVME_PORT  nsid 1" \
    "blockio     : 96 MiB read in all" \
    "is there a TCP/IP stack in this firmware" \
    "not:no network boot" \
    "not:takes NVMe/TCP connections" \
    "stub:POST /api/v1/synonyms/boothost/default/claim"
if [[ -z "${NET_ONLY:-}" || "$NET_ONLY" == portal-default ]]; then
    (( $(f1_lines) == f1_before )) || die "[portal-default] forge1 was asked something"
    say "[portal-default] forge1 was asked nothing"
fi
# Two machines, one ISO: the two media are the same bytes.
if [[ -s "$W/portal-forge1.iso" && -s "$W/portal-default.iso" ]]; then
    cmp -s "$W/portal-forge1.iso" "$W/portal-default.iso" || {
        cmp -l "$W/portal-forge1.iso" "$W/portal-default.iso" | head -8 | sed 's/^/  differs at /'
        die "[portal] the two boots' media differ: not one ISO into two stores"
    }
    say "[portal] one ISO ($(sha256sum < "$W/portal-forge1.iso" | cut -c1-16)…) booted into forge1 and into forge"
fi

# norouter (#286, server1): nic 1's lease names router 0.0.0.0 and a host off
# its subnet pings it. smoltcp asserted on that router. The boot goes on over
# nic 0, to the image.
BOOT_ROOTPATH=none BOOT_ROUTER=0.0.0.0 BOOT_CONF="boot_port = off" BOOT_SYSLOG=off \
boot norouter "$host_cpu" "" ok good \
    "nic 1: leased 10.9.0.10/24, no router (DHCP offers 0.0.0.0, which is no address)" \
    "claim       : boothost/default as 52:54:00:12:34:56 at 10.0.2.2:$PORT" \
    "blockio     : 96 MiB read in all" \
    "is there a TCP/IP stack in this firmware" \
    "not:[PANIC]" \
    "not:no network boot"

# portal-iscsi: a root path of someone else's (iPXE's iSCSI) is not a
# portal: the medium's forge.
BOOT_ROOTPATH="iscsi:10.0.2.2::::iqn.2026-12.lo.test:disk" BOOT_CONF="boot_port = off" BOOT_SYSLOG=off \
STOP_AT="engine      : stormblock 19.4.0" BOOT_SETTLE=1 \
boot portal-iscsi "$host_cpu" "" ok good \
    "portal      : 10.0.2.2 (the medium's; no stormboot:// root path in 2 lease(s)" \
    "engine      : reached 10.0.2.2:$PORT (api_port)" \
    "engine      : stormblock 19.4.0  (universal boot)"

# portal-dead: the reservation names a forge that does not answer. Nothing
# is claimed, from it or from forge.
BOOT_ROOTPATH="stormboot://10.0.2.60" BOOT_CONF="boot_port = off" BOOT_SYSLOG=off \
boot portal-dead "$host_cpu" "" ok good \
    "portal      : 10.0.2.60 (DHCP option 17 on nic 1: stormboot://10.0.2.60; the medium names 10.0.2.2" \
    "no network boot: the forge this machine's DHCP reservation names, 10.0.2.60, did not answer (" \
    "nothing claimed, not even from the medium's 10.0.2.2" \
    "not:claim       : boothost/" \
    "not:blockio     : published on handle" \
    "not-stub:GET /api/v1/health" \
    "not-stub:/claim"

# portal-name: a root path of ours that is no address (a name is not looked
# up): refused before any engine is asked.
BOOT_ROOTPATH="stormboot://forge1.g16.lo" BOOT_CONF="boot_port = off" BOOT_SYSLOG=off \
boot portal-name "$host_cpu" "" ok good \
    "no network boot: DHCP option 17 on nic 1 is \`stormboot://forge1.g16.lo\`, not stormboot://<IPv4 address>: nothing claimed, not even from the medium's 10.0.2.2" \
    "not:engine      : reached" \
    "not:claim       : boothost/" \
    "not-stub:GET /api/v1/health" \
    "not-stub:/claim"

# #262: the fresh install. Five drives beside the boot CD: an NVMe disk with
# a GPT (an ESP and a Linux partition carrying an XFS-like header at its
# start), a blank-tabled SATA disk full of a pattern, a fixed SCSI disk whose
# ESP carries `\stormboot` (a stormbootx stick that says it is fixed), and a
# USB stick. `fresh` must wipe the NVMe and SATA disks (both 64 MiB ends and
# every partition's ends, read back zero), leave a sentinel between them,
# and never touch the CD, the stormbootx stick or the USB stick; a plain
# `install` wipes nothing; `wipe: fresh` in install-config.yaml with a
# `storage: drives:` list wipes only the drive it names.
fresh_drives() {
    rm -f "$W"/fresh-*.img
    python3 - "$W" <<'PY'
import sys
W = sys.argv[1]
for name, mib in (("nvme", 256), ("sata", 160), ("usb", 64)):
    with open(f"{W}/fresh-{name}.img", "wb") as f:
        block = (f"STORMFRESH-{name}-".encode() * 512)[:4096]
        for _ in range(mib * 256):
            f.write(block)
PY
    sfdisk --quiet --label gpt "$W/fresh-nvme.img" <<PARTS
start=2048, size=65536, type=C12A7328-F81F-11D2-BA4B-00A0C93EC93B, name="EFI system"
start=204800, size=307200, type=0FC63DAF-8483-4772-8E79-3D69D8477DE4, name="data"
PARTS
    # A filesystem header at the Linux partition's start (100 MiB), and a
    # sentinel at 130 MiB that no range of the plan reaches.
    printf 'XFSB' | dd of="$W/fresh-nvme.img" bs=1 seek=$((100 << 20)) conv=notrunc status=none
    printf 'SENTINEL-262' | dd of="$W/fresh-nvme.img" bs=1 seek=$((130 << 20)) conv=notrunc status=none
    truncate -s 64M "$W/fresh-stick.img"
    sfdisk --quiet --label gpt "$W/fresh-stick.img" <<PARTS
start=2048, size=65536, type=C12A7328-F81F-11D2-BA4B-00A0C93EC93B
PARTS
    rm -f "$W/fresh-stick-esp.img"
    mkfs.fat -C -F 16 -n STORMBOOT "$W/fresh-stick-esp.img" 32768 >/dev/null
    mmd -i "$W/fresh-stick-esp.img" ::/EFI ::/EFI/BOOT ::/stormboot
    printf 'name = otherstick\n' > "$W/fresh-stick.conf"
    mcopy -i "$W/fresh-stick-esp.img" "$W/fresh-stick.conf" ::/stormboot/stormboot.conf
    dd if="$W/fresh-stick-esp.img" of="$W/fresh-stick.img" bs=1M seek=1 conv=notrunc status=none
    sha256sum "$W/fresh-stick.img" "$W/fresh-usb.img" "$W/fresh-nvme.img" "$W/fresh-sata.img" > "$W/fresh.before"
}
FRESH_DRIVES=(-drive if=none,id=fnv,format=raw,file="$W/fresh-nvme.img"
    -device nvme,id=fnv0,serial=FRESH001 -device nvme-ns,drive=fnv,bus=fnv0,nsid=1
    -drive if=none,id=fsa,format=raw,file="$W/fresh-sata.img"
    -device ide-hd,drive=fsa,bus=ide.3,serial=FRESH002
    -drive if=none,id=fst,format=raw,file="$W/fresh-stick.img"
    -device scsi-hd,drive=fst,bus=cdscsi.0,serial=FRESH003,removable=off
    -device qemu-xhci,id=fxhci
    -drive if=none,id=fus,format=raw,file="$W/fresh-usb.img"
    -device usb-storage,bus=fxhci.0,drive=fus,serial=FRESH004,removable=off)
# fresh_same NAME IMG...: each image as it was before the boot.
fresh_ran() { [[ -z "${NET_ONLY:-}" || "$NET_ONLY" == "$1" ]]; }
fresh_same() {
    local name=$1 img; shift
    fresh_ran "$name" || return 0
    for img in "$@"; do
        grep -F "$W/fresh-$img.img" "$W/fresh.before" | sha256sum -c --quiet - >/dev/null 2>&1 \
            && say "[$name] fresh-$img.img untouched" || die "[$name] fresh-$img.img was written"
    done
}
# fresh_zero NAME IMG OFFSET_MIB LEN_MIB: that range of the image is all zero.
fresh_zero() {
    fresh_ran "$1" || return 0
    python3 - "$W/fresh-$2.img" "$3" "$4" <<'PY' || die "[$1] fresh-$2.img: $3 MiB +$4 MiB is not zero"
import sys
f = open(sys.argv[1], "rb"); f.seek(int(sys.argv[2]) << 20)
d = f.read(int(sys.argv[3]) << 20)
sys.exit(0 if d and not any(d) else 1)
PY
    say "[$1] fresh-$2.img: $3 MiB +$4 MiB zero"
}

fresh_drives
BOOT_INTENT=fresh BOOT_FRESH=1 BOOT_SYSLOG=off \
boot fresh "$host_cpu" "" ok good \
    "intent      : fresh" \
    "wipe        : fresh install: " \
    "FRESH001: wiped (" \
    "FRESH002: wiped (" \
    "FRESH003: skipped: stormbootx media" \
    ": skipped: usb" \
    ": skipped: boot media" \
    "handoff     : StormBootWipe = " \
    "drive(s) wiped; the rest skipped" \
    "not:FAILED" \
    "not:REFUSED" \
    "is there a TCP/IP stack in this firmware"
fresh_same fresh stick usb
for z in "0 64" "192 64" "100 1" "249 1"; do fresh_zero fresh nvme $z; done
for z in "0 64" "96 64"; do fresh_zero fresh sata $z; done
if fresh_ran fresh; then
    python3 -c 'import sys; f=open(sys.argv[1],"rb"); f.seek(130<<20); sys.exit(0 if f.read(12)==b"SENTINEL-262" else 1)' \
        "$W/fresh-nvme.img" && say "[fresh] the sentinel between the ranges is kept" \
        || die "[fresh] the wipe wrote past its ranges (the sentinel at 130 MiB is gone)"
fi

fresh_drives
BOOT_INTENT=install BOOT_FRESH=1 BOOT_SYSLOG=off \
boot freshno "$host_cpu" "" ok good \
    "intent      : install" \
    "not:wipe        : " \
    "not:StormBootWipe" \
    "is there a TCP/IP stack in this firmware"
fresh_same freshno stick usb nvme sata

fresh_drives
printf 'wipe: fresh\nstorage:\n  drives: [FRESH002]\n' > "$W/fresh-ic.yaml"
BOOT_INTENT=install BOOT_FRESH=1 BOOT_SYSLOG=off BOOT_IC="$W/fresh-ic.yaml" \
boot freshic "$host_cpu" "" ok good \
    "intent      : fresh  (install, and wipe: fresh in" \
    "FRESH002: wiped (" \
    "FRESH001: skipped: not in storage.drives" \
    "FRESH003: skipped: stormbootx media" \
    "not:FAILED" \
    "is there a TCP/IP stack in this firmware"
fresh_same freshic stick usb nvme
fresh_zero freshic sata 0 64

# #189: the ordinary reboot: `local`, and a local disk that boots (the payload
# as its BOOTX64.EFI). No wait: `fall-through` under 300 ms in the timing line.
# A `c` pressed during the boot still opens the console. A failure on the same
# disk keeps its 5 s.
truncate -s 40M "$W/localboot.img"
sfdisk --quiet --label gpt "$W/localboot.img" <<PARTS
start=2048, size=32768, type=C12A7328-F81F-11D2-BA4B-00A0C93EC93B
PARTS
rm -f "$W/localboot-esp.img"
mkfs.fat -C -F 16 -n LOCALESP "$W/localboot-esp.img" 16384 >/dev/null
mmd -i "$W/localboot-esp.img" ::/EFI ::/EFI/BOOT
mcopy -i "$W/localboot-esp.img" "$PAYLOAD" ::/EFI/BOOT/BOOTX64.EFI
dd if="$W/localboot-esp.img" of="$W/localboot.img" bs=1M seek=1 conv=notrunc status=none

# fall_through_ms NAME: the `fall-through` of NAME's timing line, in ms.
fall_through_ms() {
    sed -n 's/^timing .*fall-through \([0-9.]*\) \(ms\|s\).*/\1 \2/p' "$W/$1.txt" | head -1 \
        | awk '{ print ($2 == "s") ? int($1 * 1000) : int($1) }'
}
# fall_through_within NAME MIN MAX: it took at least MIN and under MAX ms.
fall_through_within() {
    [[ -z "${NET_ONLY:-}" || "$NET_ONLY" == "$1" ]] || return 0
    local ms; ms=$(fall_through_ms "$1")
    [[ -n $ms ]] || die "[$1] no fall-through in its timing line"
    (( ms >= $2 && ms < $3 )) || die "[$1] fall-through took $ms ms, not $2..$3 ms"
    say "[$1] fall-through $ms ms (wanted $2..$3)"
}
# #234 (ad40f4d4558e): a pinned medium claims nothing. The stub engine is
# up and named (`api_port`, which a pinned medium does not write: without it
# the old code asked 9090 and found nothing), says `local` for this MAC and
# answers the claim, so a medium that asked it anything would fall through or
# attach the engine's answer; the pinned one must attach its own nsid and
# start the payload, the stub asked nothing.
BOOT_PIN=1 BOOT_INTENT=local BOOT_CONF="api_port = $PORT" \
boot pinned "$host_cpu" "" ok good \
    "claim       : disabled by the config file" \
    "not:engine      : " \
    "not:claim       : boothost/" \
    "blockio     : published on handle" \
    "blockio     : 96 MiB read in all" \
    "is there a TCP/IP stack in this firmware" \
    "not:intent      : " \
    "not:no network boot" \
    "not-stub:GET /api/v1/health" \
    "not-stub:/intent" \
    "not-stub:/claim" \
    "not-stub:POST /api/v1/synonyms/boothost/"

BOOT_INTENT=local BOOT_DISK="$W/localboot.img" WAIT_FOR="is there a TCP/IP stack in this firmware" \
boot localdisk "$host_cpu" "" ok good \
    "intent      : local" \
    "console     : no wait, the local disk was asked for" \
    "not:press c for the network console" \
    "not:stormbootx console." \
    "not-stub:/claim" \
    "boot        : starting \\EFI\\BOOT\\BOOTX64.EFI from the local disk" \
    "is there a TCP/IP stack in this firmware"
fall_through_within localdisk 0 300

# own-forge (#289): the reservation names the address this machine itself
# leases, as forge1's does. Nobody is asked (the medium's engine is up and
# would answer), nothing is claimed, and the local disk boots at once.
# own-forge-nodisk: the same with no disk that boots stops with its reason.
BOOT_ROOTPATH="stormboot://10.9.0.10" BOOT_CONF="boot_port = off" BOOT_SYSLOG=off \
BOOT_DISK="$W/localboot.img" WAIT_FOR="is there a TCP/IP stack in this firmware" \
boot own-forge "$host_cpu" "" ok good \
    "portal      : 10.9.0.10 (DHCP option 17 on nic 1: stormboot://10.9.0.10; the medium names 10.0.2.2" \
    "portal      : 10.9.0.10 is this machine's own address; its engine is not up before its OS" \
    "no network boot: the portal 10.9.0.10 is this machine's own address: it is its own forge, nothing claimed" \
    "console     : no wait, the local disk was asked for" \
    "not:did not answer" \
    "not:claim       : boothost/" \
    "not-stub:GET /api/v1/health" \
    "not-stub:/intent" \
    "not-stub:/claim" \
    "boot        : starting \\EFI\\BOOT\\BOOTX64.EFI from the local disk" \
    "is there a TCP/IP stack in this firmware"
fall_through_within own-forge 0 300

BOOT_ROOTPATH="stormboot://10.9.0.10" BOOT_CONF="boot_port = off" BOOT_SYSLOG=off \
boot own-forge-nodisk "$host_cpu" "" ok good \
    "it is its own forge, nothing claimed, and no local disk boots (" \
    "not:claim       : boothost/" \
    "not-stub:GET /api/v1/health" \
    "not-stub:/claim"

BOOT_INTENT=local BOOT_DISK="$W/localboot.img" BOOT_KEY=c WAIT_FOR="stormbootx console\\." \
boot localdisk-key "$host_cpu" "" ok good \
    "console     : no wait, the local disk was asked for" \
    "stormbootx console." \
    "not:press c for the network console"

# #235 (c3c3cbf2d83b): the console's `pci` only looks. It opened each root
# bridge EXCLUSIVE, which may disconnect PciBusDxe and every driver under it
# (the NIC the stack holds, the local disk) or, refused, skip the bridge
# unsaid. Typed into the console: `pci` must list the virtio NIC, `connect`
# to the stub engine must open over the live stack after it, and `boot`
# falls through to the local disk, which must start.
BOOT_INTENT=local BOOT_DISK="$W/localboot.img" BOOT_KEY=c WAIT_FOR="is there a TCP/IP stack in this firmware" \
BOOT_TYPE="pci|connect 10.0.2.2 $PORT|boot" \
boot pcicmd "$host_cpu" "" ok good \
    "stormbootx console." \
    "1 network controller(s) on the bus" \
    "  OPEN — the path works and the port is listening" \
    "continuing." \
    "net         : 1 of 1 NIC(s) given back to the firmware (exclusive SNP closed, reconnected)" \
    "boot        : starting \\EFI\\BOOT\\BOOTX64.EFI from the local disk" \
    "is there a TCP/IP stack in this firmware" \
    "not:not opened (" \
    "not:nothing matched (try" \
    "not:FAILED — "

BOOT_NOFALLBACK=1 BOOT_DISK="$W/localboot.img" WAIT_FOR="is there a TCP/IP stack in this firmware" \
boot localdisk-fail "$host_cpu" "" 404 good \
    "no network boot: no claim gave this machine an image" \
    "press c for the network console, or wait 5s to continue" \
    "not:console     : no wait" \
    "is there a TCP/IP stack in this firmware"
# Its fall-through also holds the failed claims (1.8 s here), so only the floor says much.
fall_through_within localdisk-fail 5000 30000

# #291: a disk that already has what the offered image installs boots. The
# offered image is laid as StormCOS Lite's ISO is attached: 512-byte blocks, a
# GPT with a FAT32 ESP, no pallet, and `\storm\installs` on it. The installed
# disk is Lite's too: no pallet, `\storm\installed`. A stale disk with a
# bootloader that is no program comes first in the boot order.
#   sameimage    the same image: that disk boots, and nothing else is started
#   newimage     another image of the same version: the offered one
#   halfinstall  the installer never finished (zeros): the offered one
#   reinstall    the same image, and the intent is `install`: the offered one
OFFER_SHA=0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef
OTHER_SHA=fedcba9876543210fedcba9876543210fedcba9876543210fedcba9876543210
marker_text() { printf 'schema = 1\nname = lean\nversion = 0.1.0\nimage = %s\n' "$1"; }
rm -f "$W/offer-esp.img"
mkfs.fat -C -F 32 -s 1 -n STORMCOS "$W/offer-esp.img" 65536 >/dev/null
mmd -i "$W/offer-esp.img" ::/EFI ::/EFI/BOOT ::/storm
mcopy -i "$W/offer-esp.img" "$PAYLOAD" ::/EFI/BOOT/BOOTX64.EFI
marker_text "$OFFER_SHA" > "$W/marker"
mcopy -i "$W/offer-esp.img" "$W/marker" ::/storm/installs
truncate -s 80M "$W/offer.img"
sfdisk --quiet --label gpt "$W/offer.img" <<PARTS
start=2048, size=131072, type=C12A7328-F81F-11D2-BA4B-00A0C93EC93B
PARTS
dd if="$W/offer-esp.img" of="$W/offer.img" bs=1M seek=1 conv=notrunc status=none
python3 "$W/nvme.py" "$W/offer.img" "$W/offer.port" 512 &
OFFER_PID=$!
for _ in $(seq 100); do [[ -s "$W/offer.port" ]] && break; sleep 0.1; done
[[ -s "$W/offer.port" ]] || die "the installer image's NVMe/TCP stub did not start"
# The stub engine's claim names the port in this file.
cp "$W/offer.port" "$W/nvme.port"
# installed_disk NAME SHA: localboot.img with a marker naming SHA.
installed_disk() {
    cp "$W/localboot-esp.img" "$W/$1-esp.img"
    marker_text "$2" > "$W/marker"
    mmd -i "$W/$1-esp.img" ::/storm
    mcopy -i "$W/$1-esp.img" "$W/marker" ::/storm/installed
    cp "$W/localboot.img" "$W/$1.img"
    dd if="$W/$1-esp.img" of="$W/$1.img" bs=1M seek=1 conv=notrunc status=none
}
installed_disk lite-same "$OFFER_SHA"
installed_disk lite-other "$OTHER_SHA"
installed_disk lite-half "${OFFER_SHA//?/0}"
cp "$W/localboot-esp.img" "$W/stale-esp.img"
printf 'not a program\n' > "$W/stale.efi"
mcopy -o -i "$W/stale-esp.img" "$W/stale.efi" ::/EFI/BOOT/BOOTX64.EFI
cp "$W/localboot.img" "$W/stale.img"
dd if="$W/stale-esp.img" of="$W/stale.img" bs=1M seek=1 conv=notrunc status=none

BOOT_INTENT=auto BOOT_DISK="$W/lite-same.img" BOOT_STALE="$W/stale.img" WAIT_FOR="is there a TCP/IP stack in this firmware" \
boot sameimage "$host_cpu" "" ok good \
    "intent      : auto" \
    "booting stubhost's image" \
    "x 512 bytes" \
    "installed   : the image installs lean 0.1.0 (image 0123456789ab)" \
    " has no \\storm\\installed" \
    " has lean 0.1.0 (image 0123456789ab): the same" \
    " LOCALDISK1 has lean 0.1.0, the same as the offered image: booting it" \
    "taking the one that has the offered image:" \
    "console     : no wait, the local disk was asked for" \
    "boot        : starting \\EFI\\BOOT\\BOOTX64.EFI from the local disk" \
    "is there a TCP/IP stack in this firmware" \
    "not:blockio     : published on handle" \
    "not:from the attached image" \
    "not:handoff     : StormBootHostNqn"

BOOT_INTENT=auto BOOT_DISK="$W/lite-other.img" BOOT_STALE="$W/stale.img" WAIT_FOR="is there a TCP/IP stack in this firmware" \
boot newimage "$host_cpu" "" ok good \
    "installed   : the image installs lean 0.1.0 (image 0123456789ab)" \
    " has lean 0.1.0 (image fedcba987654): another image" \
    "boot        : starting \\EFI\\BOOT\\BOOTX64.EFI from the attached image" \
    "is there a TCP/IP stack in this firmware" \
    "not:the same as the offered image" \
    "not:from the local disk"

BOOT_INTENT=auto BOOT_DISK="$W/lite-half.img" WAIT_FOR="is there a TCP/IP stack in this firmware" \
boot halfinstall "$host_cpu" "" ok good \
    "its image is all zeros: the installation did not finish" \
    "boot        : starting \\EFI\\BOOT\\BOOTX64.EFI from the attached image" \
    "is there a TCP/IP stack in this firmware" \
    "not:from the local disk"

BOOT_INTENT=install BOOT_DISK="$W/lite-same.img" WAIT_FOR="is there a TCP/IP stack in this firmware" \
boot reinstall "$host_cpu" "" ok good \
    "intent      : install" \
    "installed   : not compared: an install was asked for, so the image is started" \
    "boot        : starting \\EFI\\BOOT\\BOOTX64.EFI from the attached image" \
    "is there a TCP/IP stack in this firmware" \
    "not:the same as the offered image" \
    "not:from the local disk"
printf '%s' "$NVME_PORT" > "$W/nvme.port"

# #108: stormnic-virtio on the media. OVMF's virtio drivers bind the NIC in
# stormbootx's first pass; the media's driver must take it from them (since
# #202 unasked: our drivers only) and carry the whole boot (lease, claim, the
# 96 MiB attach), on a transitional NIC (1af4:1000) and a modern-only one
# (1af4:1041). An older medium's `prefer_media_drivers` is named and ignored.
# VIRTIO_EFI names the driver (scripts/build-nic-drivers.sh); without it these
# boots are skipped.
if [[ -n "${VIRTIO_EFI:-}" ]]; then
    [[ -s "$VIRTIO_EFI" ]] || die "no stormnic-virtio driver at $VIRTIO_EFI"
    mkdir -p "$W/vdrv" && cp "$VIRTIO_EFI" "$W/vdrv/stormnic-virtio.efi"
    virtio=(
        "starting stormnic-virtio.efi"
        "stormnic-virtio.efi started"
        ": taken from "
        "; stormnic-virtio.efi drives it"
        "stormnic-virtio 0.2.2: "
        ", FEC none, link UP"
        "not:nic 0: driver Virtio Network Driver"
        "nic 0: leased 10.0.2.15/24 gw 10.0.2.2"
        "not:given back to"
        "not:would not let go"
        "not:stormnic drivers verbose"
    )
    BOOT_DRIVERS="$W/vdrv" \
    boot virtio "$host_cpu" "" ok good "${virtio[@]}" " 1af4:1000: " \
        "booting stubhost's image" \
        "stub:\"media_driver\":true" \
        "blockio     : 96 MiB read in all" \
        "is there a TCP/IP stack in this firmware"
    BOOT_DRIVERS="$W/vdrv" BOOT_NICDEV=disable-legacy=on,disable-modern=off \
    STOP_AT="engine      : stormblock 19.4.0" BOOT_SETTLE=1 \
    boot virtio-modern "$host_cpu" "" 404 good "${virtio[@]}" " 1af4:1041: "
    # The quiet trace stays out of the boot above; nic_verbose brings it back
    # (#80): StormnicVerbose is set before the driver loads.
    # The driver's trace lines start `stormnic-virtio: `; its one quiet line is
    # `stormnic-virtio 0.2.2: …` (and OVMF's debug port has `…: Supported` of
    # its own).
    grep -qE "stormnic-virtio: .*: Supported" "$W/virtio.txt" && die "[virtio] a quiet boot printed the driver's trace"
    BOOT_DRIVERS="$W/vdrv" BOOT_NIC_VERBOSE=1 \
    STOP_AT="engine      : stormblock 19.4.0" BOOT_SETTLE=1 \
    boot virtio-verbose "$host_cpu" "" 404 good \
        "drivers     : stormnic drivers verbose (nic_verbose in " \
        "StormnicVerbose set until reset)" \
        "; stormnic-virtio.efi drives it" \
        "stormnic-virtio 0.2.2: "
    grep -qE "stormnic-virtio: .*: Supported" "$W/virtio-verbose.txt" \
        && say "[virtio-verbose] found the driver's trace: $(grep -E 'stormnic-virtio: .*: Supported' "$W/virtio-verbose.txt" | head -1)" \
        || die "[virtio-verbose] nic_verbose set, but the driver printed no trace"
    BOOT_DRIVERS="$W/vdrv" BOOT_PREFER=virtio STOP_AT="engine      : stormblock 19.4.0" BOOT_SETTLE=1 \
    boot virtio-oldkey "$host_cpu" "" 404 good \
        "ours      : prefer_media_drivers is ignored since #202" \
        "; stormnic-virtio.efi drives it" \
        "not:nic 0: driver Virtio Network Driver"
else
    say "note: VIRTIO_EFI not set; the stormnic-virtio boots (#108) are skipped"
fi

# #131: stormnic-mlx5. QEMU has no ConnectX, so a boot can't
# bind stormnic-mlx5. What it can do: load the real driver, and run the failure
# the Dell can hit, a take the driver then declines. Under the virtio family's
# file name it declines a virtio NIC, and the firmware must have it back and
# carry the boot. MLX5_EFI names the driver.
if [[ -n "${MLX5_EFI:-}" && -n "${VIRTIO_EFI:-}" ]]; then
    [[ -s "$MLX5_EFI" ]] || die "no stormnic-mlx5 driver at $MLX5_EFI"
    mkdir -p "$W/mdrv" "$W/mback"
    cp "$VIRTIO_EFI" "$W/mdrv/stormnic-virtio.efi"
    cp "$MLX5_EFI" "$W/mdrv/stormnic-mlx5.efi"
    cp "$MLX5_EFI" "$W/mback/stormnic-virtio.efi"
    BOOT_DRIVERS="$W/mback" STOP_AT="engine      : stormblock 19.4.0" BOOT_SETTLE=1 \
    boot mlx5-giveback "$host_cpu" "" 404 good \
        "stormnic-virtio.efi started" \
        ": taking it from " \
        "after the disconnect: " \
        "stormnic-virtio.efi did not bind; given back to " \
        "nic 0: driver Virtio Network Driver" \
        "nic 0: leased 10.0.2.15/24 gw 10.0.2.2" \
        "not:this NIC has no driver"
    # Both families on one medium, as stormbootx-mlx5test: virtio is taken,
    # and mlx5 finds no ConnectX and touches nothing.
    BOOT_DRIVERS="$W/mdrv" STOP_AT="engine      : stormblock 19.4.0" BOOT_SETTLE=1 \
    boot mlx5-none "$host_cpu" "" 404 good \
        "stormnic-mlx5.efi started" \
        "ours      : no NIC here for stormnic-mlx5.efi" \
        "; stormnic-virtio.efi drives it" \
        "nic 0: leased 10.0.2.15/24 gw 10.0.2.2" \
        "not:stormnic-mlx5: "
else
    say "note: MLX5_EFI not set; the stormnic-mlx5 boots (#131) are skipped"
fi

# #70: stormnic-e1000e. QEMU's e1000e is an 82574L (8086:10d3), and OVMF has
# no driver for it. With no option ROM nothing else drives it, so the media's
# driver binds it in the platform's own pass, with no key, and must carry the
# whole boot: lease, claim, the 96 MiB attach, the payload. With QEMU's iPXE
# ROM on it, iPXE's EFI driver holds it first, and the take-over takes it
# from iPXE (#202: our drivers only). E1000E_EFI names the driver.
if [[ -n "${E1000E_EFI:-}" ]]; then
    [[ -s "$E1000E_EFI" ]] || die "no stormnic-e1000e driver at $E1000E_EFI"
    mkdir -p "$W/edrv" && cp "$E1000E_EFI" "$W/edrv/stormnic-e1000e.efi"
    e1000e=(
        "starting stormnic-e1000e.efi"
        "stormnic-e1000e.efi started"
        "stormnic-e1000e 0.2.0: "
        " 8086:10d3 82574L Gigabit Network Connection: MAC "
        ", FEC none, link UP"
        "nic 0: driver stormnic-e1000e.efi"
        "nic 0: leased 10.0.2.15/24 gw 10.0.2.2"
        "not:would not let go"
        "not:nic 0: driver Virtio"
    )
    BOOT_DRIVERS="$W/edrv" BOOT_NIC=e1000e \
    boot e1000e "$host_cpu" "" ok good "${e1000e[@]}" \
        "not:taken from" \
        "booting stubhost's image" \
        "stub:\"media_driver\":true" \
        "blockio     : 96 MiB read in all" \
        "is there a TCP/IP stack in this firmware"
    BOOT_DRIVERS="$W/edrv" BOOT_NIC=e1000e BOOT_NIC_ROM=1 \
    STOP_AT="engine      : stormblock 19.4.0" BOOT_SETTLE=1 \
    boot e1000e-take "$host_cpu" "" 404 good "${e1000e[@]}" \
        " 8086:10d3: taking it from " \
        "; stormnic-e1000e.efi drives it" \
        "not:given back to"
else
    say "note: E1000E_EFI not set; the stormnic-e1000e boots (#70) are skipped"
fi

# #69: stormnic-igb. QEMU's igb is an 82576 (8086:10c9), and OVMF has no driver
# for it. With no option ROM nothing else drives it, so the media's driver
# binds it with no key (there is no igb family) and must carry the whole boot.
# IGB_EFI names the driver.
if [[ -n "${IGB_EFI:-}" ]]; then
    [[ -s "$IGB_EFI" ]] || die "no stormnic-igb driver at $IGB_EFI"
    mkdir -p "$W/idrv" && cp "$IGB_EFI" "$W/idrv/stormnic-igb.efi"
    BOOT_DRIVERS="$W/idrv" BOOT_NIC=igb \
    boot igb "$host_cpu" "" ok good \
        "starting stormnic-igb.efi" \
        "stormnic-igb.efi started" \
        "stormnic-igb 0.2.0: " \
        " 8086:10c9 82576" \
        ", FEC none, link UP" \
        "nic 0: driver stormnic-igb.efi" \
        "nic 0: leased 10.0.2.15/24 gw 10.0.2.2" \
        "not:taken from" \
        "booting stubhost's image" \
        "stub:\"media_driver\":true" \
        "blockio     : 96 MiB read in all" \
        "is there a TCP/IP stack in this firmware"
else
    say "note: IGB_EFI not set; the stormnic-igb boot (#69) is skipped"
fi

# #93: how large an install-config.yaml OVMF's volatile variable store takes.
# Each size is handed down in 768-byte chunks and the payload reassembles it.
# Measured 2026-10-08: OVMF takes every size up to storminstall's 256 KiB cap
# (342 chunks), so each must reassemble here. A store that is full on other
# firmware says how much fit and hands down nothing.
for kb in 64 128 192 256; do
    f="$W/ic-$kb.yaml"
    # Written whole, then cut to size: a `| head -c` would close the pipe on
    # its writer, which pipefail turns into a failed test (#111).
    head -c $((kb * 1024)) /dev/urandom > "$f.raw"
    { printf 'apiVersion: v1\nmetadata:\n  name: size-%s\nfiller: |\n' "$kb"
      base64 -w 76 < "$f.raw" | sed 's/^/  /'
    } > "$f"
    truncate -s $((kb * 1024)) "$f"
    len=$(stat -c %s "$f"); sha=$(sha256sum "$f" | cut -d' ' -f1)
    n=$(( (len + 767) / 768 ))
    BOOT_IC="$f" boot "ic$kb" "$host_cpu" "" ok good "install cfg : " "is there a TCP/IP stack in this firmware"
    [[ -z "${NET_ONLY:-}" || "$NET_ONLY" == "ic$kb" ]] || continue
    if grep -qF "install cfg : $len bytes reassembled from $n chunk(s), length and sha256 match" "$W/ic$kb.txt"; then
        say "[ic$kb] SIZE RESULT: $kb KiB ($len bytes, $n chunks) handed down and reassembled"
    elif grep -qF "install cfg : NOT HANDED DOWN: the firmware's volatile variable store is full" "$W/ic$kb.txt"; then
        die "[ic$kb] OVMF took 256 KiB on 2026-10-08 and now refuses $kb KiB: $(grep -F 'NOT HANDED DOWN' "$W/ic$kb.txt" | head -1)"
    else
        die "[ic$kb] neither reassembled nor refused: $(grep -F 'install cfg' "$W/ic$kb.txt" | tr '\n' ' ')"
    fi
done

# #172: UEFI HTTP boot, the Orion O6N's way in. The stub serves the ISO
# with the type EDK2 mounts as a RAM disk (it also goes by `.iso`).
mkdir -p "$W/http"
cat > "$W/httpstub.py" <<'PY'
import http.server, os, sys
os.chdir(sys.argv[1])
class H(http.server.SimpleHTTPRequestHandler):
    extensions_map = {".iso": "application/vnd.efi-iso", ".img": "application/vnd.efi-img", "": "application/octet-stream"}
    def log_message(self, fmt, *args):
        open(sys.argv[2], "a").write("http: " + (fmt % args) + "\n")
s = http.server.ThreadingHTTPServer(("127.0.0.1", 0), H)
open(sys.argv[3], "w").write(str(s.server_address[1]))
s.serve_forever()
PY
python3 "$W/httpstub.py" "$W/http" "$W/stub.log" "$W/http.port" &
HTTP_PID=$!
for _ in $(seq 50); do [[ -s "$W/http.port" ]] && break; sleep 0.1; done
HTTP_PORT=$(cat "$W/http.port" 2>/dev/null) || die "the HTTP boot stub did not start"
BOOT_HTTP=iso BOOT_CONF="update = http://10.0.2.2:$PORT/api/v1/boothelpers/stormbootx-test" \
boot httpboot "$host_cpu" "" ok good \
    ": ramdisk " \
    "stub:http: \"GET /httpboot.iso" \
    "NVMe/TCP boot extension" \
    "media       : a RAM disk (UEFI HTTP boot): the downloaded image, gone at reset" \
    "tcp4        : smoltcp over SNP (nic 0 " \
    "update      : the boot medium is a RAM disk (UEFI HTTP boot); the served image is what updates, not this copy" \
    "blockio     : 96 MiB read in all" \
    "is there a TCP/IP stack in this firmware" \
    "not:no network boot" \
    "stub:POST /api/v1/synonyms/boothost/"
# #185: the stick image over the same path; a Dell that refuses the ISO boots
# this layout from a stick. Not run: that Dell's HTTP boot.
BOOT_HTTP=img \
boot httpimg "$host_cpu" "" ok good \
    ": ramdisk " \
    "stub:http: \"GET /httpimg.img" \
    "media       : a RAM disk (UEFI HTTP boot): the downloaded image, gone at reset" \
    "blockio     : 96 MiB read in all" \
    "is there a TCP/IP stack in this firmware" \
    "not:no network boot" \
    "stub:POST /api/v1/synonyms/boothost/"
kill "$HTTP_PID" 2>/dev/null || true; HTTP_PID=""  # the EXIT trap kills only what is alive (set -e)
# It claims (`ok`); the release boot after it 404s, which the API boots
# (#167) need the stub left at (#175).

# #68: a fall-through gives the NICs back. The firmware's own IPv4 stack is
# on, so stormbootx's exclusive SNP open first takes the NIC from the
# firmware's MNP; the claim 404s and the media names no fallback, so it
# falls through, and the next boot option is the firmware's PXE on that
# NIC, which must lease and TFTP the payload, which then starts.
# The medium is built as the goldens are (#36): no fallback namespace, so
# the 404 alone falls through, with nothing attached.
BOOT_NOFALLBACK=1 BOOT_PXE=1 WAIT_FOR="is there a TCP/IP stack in this firmware" BOOT_SETTLE=3 \
boot release "$host_cpu" "" 404 good \
    "tcp4        : smoltcp over SNP (nic " \
    "fallback    : none (a claim that finds nothing falls through to the local disk)" \
    "no network boot: no claim gave this machine an image, and the media names no fallback (fallback = none)" \
    "not:attaching   : " \
    "not:blockio     : published on handle" \
    "net         : 1 of 1 NIC(s) given back to the firmware (exclusive SNP closed, reconnected)" \
    "is there a TCP/IP stack in this firmware" \
    "not:SNP not closed"
grep -qE "Start PXE over IPv4|Station IP address is" "$W/release.txt" \
    && say "[release] the firmware's PXE ran on the NIC after the fall-through" \
    || say "note: no PXE banner on the console (the payload's banner is the evidence)"

# #167: stormbootx's own API and the hold, driven from the host.
# shellcheck source=tests/api-boots.sh
source "$ROOT/tests/api-boots.sh"
say "PASS"
