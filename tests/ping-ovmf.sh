#!/usr/bin/env bash
# tests/ping-ovmf.sh STORMBOOTX.EFI (#217): a peer on stormbootx's wire can
# ping it once it holds a lease (smoltcp's `auto-icmp-echo-reply`).
#
# slirp never pings its guest, so the NIC here is QEMU's UDP socket netdev,
# one Ethernet frame per datagram, and the peer at the other end is
# tests/dhcp-peer.py (--tcp rst --ping):
# - it is 10.9.0.1 and answers ARP for it;
# - it leases the guest 10.9.0.10 (DHCP offer and ack, router and server
#   10.9.0.1);
# - it answers every TCP SYN with a RST, so the claim fails at once;
# - then it pings 10.9.0.10 while stormbootx holds (`hold = forever`, nothing
#   local boots).
# Three replies to five echoes pass; none fails, which was #217.
#
# It boots twice, each lease offering DHCP option 26 (#165):
# - `jumbo`: 9000, more than OVMF's virtio SNP carries (1500), so the lease
#   line must say `mtu 1500 (DHCP offers 9000; the SNP of … carries at most
#   1500`: g16's offer under a driver at 1500, the Dell today;
# - `small`: 1400, below the SNP's, so it must say `mtu 1400 (DHCP option
#   26)`: the offer is applied, not only reported.
#
# A third boot, `norouter` (#286, server7): the only NIC's lease names router
# 0.0.0.0, the engine is off the subnet and so is a second pinger. smoltcp
# asserted on 0.0.0.0 at the first packet towards either and the machine
# stopped in a panic. It must say the router is ignored, answer the peer's
# pings all the same, and say there is no route to the engine.
set -euo pipefail

EFI=${1:?usage: $0 STORMBOOTX.EFI}
OVMF_CODE=${OVMF_CODE:-/usr/share/edk2/ovmf/OVMF_CODE.fd}
OVMF_VARS=${OVMF_VARS:-/usr/share/edk2/ovmf/OVMF_VARS.fd}
LIMIT=${LIMIT:-240}
ROOT=$(cd "$(dirname "$0")/.." && pwd)

say() { printf 'ping-ovmf: %s\n' "$*"; }
die() { say "FAIL: $*"; exit 1; }

for cmd in qemu-system-x86_64 python3; do
    command -v "$cmd" >/dev/null || die "$cmd is not installed"
done
[[ -r "$OVMF_CODE" ]] || die "no OVMF at $OVMF_CODE"
[[ -s "$EFI" ]] || die "no stormbootx at $EFI"

W=$(mktemp -d "${TMPDIR:-/tmp}/ping-ovmf.XXXXXX")
trap '{ [[ -z "${qemu:-}" ]] || kill "$qemu" 2>/dev/null || true; [[ -z "${peer:-}" ]] || kill "$peer" 2>/dev/null || true; }; rm -rf "$W"' EXIT

for e in 10.9.0.1 10.77.0.1; do
    "$ROOT/scripts/build-boot-agent.sh" --iso --binary "$EFI" --engine "$e" --api-port 9 \
        --ntp 10.9.0.1:123 --syslog off --hold forever --output "$W/$e.iso" >/dev/null \
        || die "could not build the medium"
done

boot() { # NAME MTU ENGINE PEER-ARGS EXPECTED-TEXT...
local name=$1 mtu=$2 engine=$3 want
local -a extra
read -ra extra <<<"$4"
shift 4
ports=$(python3 -c 'import socket
a=socket.socket(socket.AF_INET,socket.SOCK_DGRAM); a.bind(("127.0.0.1",0))
b=socket.socket(socket.AF_INET,socket.SOCK_DGRAM); b.bind(("127.0.0.1",0))
print(a.getsockname()[1], b.getsockname()[1])')
read -r GUEST_PORT PEER_PORT <<<"$ports"
: > "$W/peer.log"
: > "$W/serial.log"
python3 "$ROOT/tests/dhcp-peer.py" "$GUEST_PORT" "$PEER_PORT" "$W/peer.log" --tcp rst --ping --mtu "$mtu" "${extra[@]}" &
peer=$!

accel=tcg
[[ -w /dev/kvm ]] && accel=kvm
cp "$OVMF_VARS" "$W/vars.fd"
say "[$name] booting stormbootx on a UDP-socket NIC with a peer at 10.9.0.1 offering MTU $mtu ($accel, up to ${LIMIT}s)"
qemu-system-x86_64 -machine q35,accel="$accel" -m 512 \
    -drive if=pflash,format=raw,readonly=on,file="$OVMF_CODE" \
    -drive if=pflash,format=raw,file="$W/vars.fd" \
    -device virtio-scsi-pci,id=cdscsi -device scsi-cd,drive=cd0,bus=cdscsi.0,bootindex=0 \
    -drive if=none,id=cd0,media=cdrom,format=raw,readonly=on,file="$W/$engine.iso" \
    -netdev dgram,id=n0,local.type=inet,local.host=127.0.0.1,local.port="$GUEST_PORT",remote.type=inet,remote.host=127.0.0.1,remote.port="$PEER_PORT" \
    -device virtio-net-pci,netdev=n0,mac=52:54:00:12:34:56,romfile= \
    -display none -serial file:"$W/serial.log" -no-reboot &
qemu=$!

t=0
until grep -q "^ping: [0-9]/5 replied" "$W/peer.log" 2>/dev/null; do
    kill -0 "$qemu" 2>/dev/null || break
    kill -0 "$peer" 2>/dev/null || break
    (( t < LIMIT )) || break
    sleep 1; t=$((t + 1))
done
console() { tr -d '\r' < "$W/serial.log" | sed 's/\x1b\[[0-9;?]*[A-Za-z]//g' > "$W/console.txt"; }
console
# The pings can end before the last expected line is due.
for want in "$@"; do
    until grep -qF -- "$want" "$W/console.txt"; do
        kill -0 "$qemu" 2>/dev/null || break
        ! grep -qF "[PANIC]" "$W/console.txt" || break
        (( t < LIMIT )) || break
        sleep 1; t=$((t + 1)); console
    done
done
say "[$name] peer:"
sed 's/^/  > /' "$W/peer.log"
grep -E "^(nic|dhcp|lease|hold|api) " "$W/console.txt" | head -12 | sed 's/^/  | /' || true
grep -E "nic [0-9]+: leased " "$W/console.txt" | head -2 | sed 's/^/  | /' || true
if grep -F -A3 "[PANIC]" "$W/console.txt" | sed 's/^/  | /'; then
    die "[$name] stormbootx panicked (#286)"
fi
got=$(sed -n 's/^ping: \([0-9]\)\/5 replied$/\1/p' "$W/peer.log")
if [[ -z "$got" ]]; then
    say "console (last 40 lines):"
    grep -v '^\s*$' "$W/console.txt" | tail -40 | sed 's/^/  | /'
    die "[$name] the peer never finished its pings (no lease, or no hold)"
fi
(( got >= 3 )) || die "[$name] only $got of 5 echoes answered: stormbootx does not answer ICMP echo (#217)"
say "[$name] found: $got of 5 echoes answered while stormbootx held its lease"
for want in "$@"; do
    if ! grep -qF -- "$want" "$W/console.txt"; then
        grep -v '^\s*$' "$W/console.txt" | tail -40 | sed 's/^/  | /'
        die "[$name] the console does not say: $want"
    fi
    say "[$name] found: $want"
done
kill "$qemu" 2>/dev/null || true; wait "$qemu" 2>/dev/null || true
kill "$peer" 2>/dev/null || true; wait "$peer" 2>/dev/null || true
qemu= peer=
}

boot jumbo 9000 10.9.0.1 "" "mtu 1500 (DHCP offers 9000; the SNP of "
boot small 1400 10.9.0.1 "" "mtu 1400 (DHCP option 26)"
boot norouter 1500 10.77.0.1 "--router 0.0.0.0 --far-ping" \
    "nic 0: leased 10.9.0.10/24, no router (DHCP offers 0.0.0.0, which is no address)" \
    "nic 0: no route to 10.77.0.1 (its lease has no router)"
say "PASS"
