#!/usr/bin/env bash
# Boot a sealed ARM64 StormBootX USB disk on arm1 with RTL8139 behind a
# PCIe-to-PCI bridge and its network backend attached to a host LAN bridge.
# Run as an unprivileged account allowed to use KVM and QEMU's bridge helper.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
image=${1:?usage: tests/arm1-rtl8139-bridge.sh GOLDEN-DISK.img [BRIDGE]}
lan_bridge=${2:-br0}
helper=${QEMU_BRIDGE_HELPER:-/usr/libexec/qemu-bridge-helper}
firmware_dir=${AAVMF_DIR:-/usr/share/edk2/aarch64}
firmware_code=${AAVMF_CODE:-$firmware_dir/QEMU_EFI-silent-pflash.raw}
firmware_vars=${AAVMF_VARS:-$firmware_dir/vars-template-pflash.raw}
limit=${ARM1_BOOT_LIMIT:-90}

[[ -r $image ]] || { echo "image is not readable: $image" >&2; exit 2; }
[[ -r /dev/kvm && -w /dev/kvm ]] || { echo 'this account cannot use /dev/kvm' >&2; exit 2; }
[[ -x $helper ]] || { echo "QEMU bridge helper is unavailable: $helper" >&2; exit 2; }
[[ -r $firmware_code && -r $firmware_vars ]] || { echo "AAVMF pflash files are unavailable in $firmware_dir" >&2; exit 2; }
ip link show dev "$lan_bridge" >/dev/null || { echo "LAN bridge does not exist: $lan_bridge" >&2; exit 2; }
[[ -d /sys/class/net/$lan_bridge/bridge ]] || { echo "interface is not a Linux bridge: $lan_bridge" >&2; exit 2; }
qemu-system-aarch64 -device help | grep -q 'name "rtl8139"' || { echo 'QEMU has no RTL8139 device' >&2; exit 2; }
qemu-system-aarch64 -device help | grep -q 'name "pcie-pci-bridge"' || { echo 'QEMU has no PCIe-to-PCI bridge' >&2; exit 2; }

mkdir -p "$root/tmp"
work=$(mktemp -d "${TMPDIR:-$root/tmp}/arm1-rtl8139.XXXXXX")
qemu_pid=
cleanup() {
    if [[ -n $qemu_pid ]]; then
        kill "$qemu_pid" 2>/dev/null || true
        wait "$qemu_pid" 2>/dev/null || true
    fi
    rm -rf "$work"
}
trap cleanup EXIT
cp "$firmware_vars" "$work/vars.fd"
find "/sys/class/net/$lan_bridge/brif" -mindepth 1 -maxdepth 1 -printf '%f\n' | sort > "$work/ports.before"
serial=$work/serial.log
qmp=$work/qmp.sock
: > "$serial"

echo "Booting $(basename "$image") with KVM, RTL8139 on a PCI bridge, LAN bridge $lan_bridge"
qemu-system-aarch64 -machine virt,accel=kvm -cpu host -m 1024 \
    -drive if=pflash,format=raw,readonly=on,file="$firmware_code" \
    -drive if=pflash,format=raw,file="$work/vars.fd" \
    -drive if=none,id=stick,format=raw,readonly=on,file="$image" \
    -device qemu-xhci,id=xhci \
    -device usb-storage,bus=xhci.0,drive=stick,removable=on,bootindex=1 \
    -device pcie-root-port,id=rp1,slot=1 \
    -device pcie-pci-bridge,id=pci_bridge1,bus=rp1 \
    -netdev bridge,id=net0,br="$lan_bridge",helper="$helper" \
    -device rtl8139,netdev=net0,bus=pci_bridge1 \
    -qmp unix:"$qmp",server=on,wait=off \
    -display none -serial file:"$serial" -no-reboot >"$work/qemu.log" 2>&1 &
qemu_pid=$!

for ((elapsed=0; elapsed<limit; elapsed++)); do
    [[ -S $qmp ]] && break
    kill -0 "$qemu_pid" 2>/dev/null || { cat "$work/qemu.log" >&2; exit 1; }
    sleep 1
done
[[ -S $qmp ]] || { echo 'QEMU monitor did not start' >&2; cat "$work/qemu.log" >&2; exit 1; }
find "/sys/class/net/$lan_bridge/brif" -mindepth 1 -maxdepth 1 -printf '%f\n' | sort > "$work/ports.after"
tap=$(comm -13 "$work/ports.before" "$work/ports.after")
[[ -n $tap ]] || { echo "QEMU did not attach a new TAP port to $lan_bridge" >&2; cat "$work/qemu.log" >&2; exit 1; }
echo "QEMU TAP on $lan_bridge: $tap"

# QEMU's own PCI tree proves the guest-visible device behind the bridge.
python3 - "$qmp" <<'PY'
import json
import socket
import sys

with socket.socket(socket.AF_UNIX) as sock:
    sock.connect(sys.argv[1])
    stream = sock.makefile('rwb', buffering=0)

    def read():
        while True:
            reply = json.loads(stream.readline())
            if 'event' not in reply:
                return reply

    read()  # greeting
    for command in ({'execute': 'qmp_capabilities'},
                    {'execute': 'human-monitor-command', 'arguments': {'command-line': 'info pci'}}):
        stream.write((json.dumps(command) + '\n').encode())
        reply = read()
        if 'error' in reply:
            raise SystemExit(f'QMP failed: {reply["error"]}')
    pci = reply['return']
    print(pci)
    if '10ec:8139' not in pci.lower():
        raise SystemExit('RTL8139 (10ec:8139) is absent from QEMU PCI tree')
PY

for ((elapsed=0; elapsed<limit; elapsed++)); do
    if grep -q 'NVMe/TCP boot extension' "$serial"; then break; fi
    kill -0 "$qemu_pid" 2>/dev/null || { cat "$work/qemu.log" >&2; exit 1; }
    sleep 1
done
grep -q 'NVMe/TCP boot extension' "$serial" || { cat "$serial" >&2; echo 'StormBootX did not start' >&2; exit 1; }
grep -E 'Booting|stormbootx |NVMe/TCP boot extension|drivers |no NIC here|leased ' "$serial" || true
echo "Passed: ARM64 UEFI USB boot and QEMU RTL8139 PCI enumeration on $lan_bridge"
