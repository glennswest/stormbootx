#!/usr/bin/env bash
# tests/lite-ovmf.sh STORMBOOTX-LITE.EFI [ARM64-STORMBOOTX-LITE.EFI] (#272)
#
# StormCOS Lite's handoff under OVMF: a GPT disk whose ESP carries
# stormbootx-lite as \EFI\BOOT\BOOTX64.EFI and the four files of the
# contract (src/litehandoff.rs): \storm\kernel, \storm\initramfs,
# \storm\cmdline and \storm\handoff.
#
# The kernel is a real Linux EFI-stub kernel, the build VM's own (LITE_KERNEL
# names another): StormKernel's stub speaks the same ABI, and no StormKernel
# image is pinned yet (stormkernel#18). The initramfs is a newc cpio made
# here holding /dev/console and /init, a static musl binary
# (tests/lite-init.rs) that prints its PID and /proc/cmdline and powers off.
# So one boot shows the three inputs reaching the kernel: it started (the
# kernel), /init ran as PID 1 (the initramfs, from LoadFile2 on the Linux
# initrd media path), and /proc/cmdline is \storm\cmdline exactly (the
# LoadOptions).
#
#   good       all four files as pinned: the kernel boots, /init is PID 1,
#              /proc/cmdline is the pinned line
#   tampered   one byte of the kernel changed after pinning: refused
#   nordinit   a pinned cmdline without rdinit=/init: refused
#   nohandoff  no \storm\handoff: refused
#
# With an arm64 build it also checks that binary is a PE32+ EFI application
# for aa64 (QEMU's AAVMF boot needs an aarch64 kernel, which this VM lacks).
set -euo pipefail

EFI=${1:?usage: $0 STORMBOOTX-LITE.EFI [ARM64.EFI]}
ARM64_EFI=${2:-}
OVMF_CODE=${OVMF_CODE:-/usr/share/edk2/ovmf/OVMF_CODE.fd}
OVMF_VARS=${OVMF_VARS:-/usr/share/edk2/ovmf/OVMF_VARS.fd}
LIMIT=${LIMIT:-120}
ROOT=$(cd "$(dirname "$0")/.." && pwd)
VERSION="$(sed -n 's/^version *= *"\([^"]*\)".*/\1/p' "$ROOT/Cargo.toml" | head -1)"

say() { printf 'lite-ovmf: %s\n' "$*"; }
die() { say "FAIL: $*"; exit 1; }

for cmd in qemu-system-x86_64 python3 mkfs.fat mmd mcopy sfdisk rustc sha256sum; do
    command -v "$cmd" >/dev/null || die "$cmd is not installed"
done
[[ -r "$OVMF_CODE" ]] || die "no OVMF at $OVMF_CODE"
[[ -s "$EFI" ]] || die "no stormbootx-lite at $EFI"

W=$(mktemp -d "${TMPDIR:-/tmp}/lite-ovmf.XXXXXX")
trap '{ [[ -z "${qemu:-}" ]] || kill "$qemu" 2>/dev/null || true; }; rm -rf "$W"' EXIT

pe_check() { # FILE MACHINE(hex)
    python3 - "$1" "$2" <<'PY'
import struct, sys
b = open(sys.argv[1], "rb").read()
pe = struct.unpack_from("<I", b, 60)[0]
assert b[:2] == b"MZ" and b[pe:pe + 4] == b"PE\0\0", "not PE"
machine = struct.unpack_from("<H", b, pe + 4)[0]
magic, sub = struct.unpack_from("<H", b, pe + 24)[0], struct.unpack_from("<H", b, pe + 24 + 68)[0]
want = int(sys.argv[2], 16)
print("PE machine %#06x, %s, subsystem %d" % (machine, "PE32+" if magic == 0x20b else hex(magic), sub))
sys.exit(0 if (machine, magic, sub) == (want, 0x20b, 10) else 1)
PY
}

if [[ -n "$ARM64_EFI" ]]; then
    [[ -s "$ARM64_EFI" ]] || die "no arm64 stormbootx-lite at $ARM64_EFI"
    got=$(pe_check "$ARM64_EFI" aa64) || die "the arm64 build is not an aa64 EFI application: $got"
    say "arm64 build: $got (BOOTAA64.EFI)"
fi
got=$(pe_check "$EFI" 8664) || die "the x86-64 build is not an x86-64 EFI application: $got"
say "x86-64 build: $got (BOOTX64.EFI)"

# The kernel: a Linux EFI-stub image.
KERNEL=${LITE_KERNEL:-}
if [[ -z "$KERNEL" ]]; then
    for k in "/usr/lib/modules/$(uname -r)/vmlinuz" "/boot/vmlinuz-$(uname -r)" /usr/lib/modules/*/vmlinuz; do
        [[ -r "$k" ]] && { KERNEL=$k; break; }
    done
fi
[[ -n "$KERNEL" && -r "$KERNEL" ]] || die "no readable Linux EFI-stub kernel (set LITE_KERNEL)"
got=$(pe_check "$KERNEL" 8664) || die "$KERNEL is not an x86-64 EFI-stub kernel: $got"
say "kernel: $KERNEL ($(stat -c %s "$KERNEL") bytes, $got)"

# /init.
rustc --edition 2021 --target x86_64-unknown-linux-musl -C panic=abort -C opt-level=s \
    -C target-feature=+crt-static -o "$W/init" "$ROOT/tests/lite-init.rs" \
    || die "could not build tests/lite-init.rs for x86_64-unknown-linux-musl"

# The initramfs: newc, as Lite's assembler writes it.
python3 - "$W/init" "$W/initramfs" <<'PY'
import sys
init = open(sys.argv[1], "rb").read()
def entry(name, body, mode, ino, rdev=(0, 0)):
    n = name.encode() + b"\0"
    h = b"070701" + b"".join(b"%08x" % v for v in (
        ino, mode, 0, 0, 1, 0, len(body), 0, 0, rdev[0], rdev[1], len(n), 0))
    out = h + n
    out += b"\0" * (-len(out) % 4) + body
    return out + b"\0" * (-len(out) % 4)
recs = [(".", b"", 0o040755), ("dev", b"", 0o040755), ("dev/console", b"", 0o020600, (5, 1)),
        ("proc", b"", 0o040755), ("init", init, 0o100755)]
with open(sys.argv[2], "wb") as f:
    for i, r in enumerate(recs, 1):
        f.write(entry(r[0], r[1], r[2], i, *(r[3:] or [])))
    f.write(entry("TRAILER!!!", b"", 0, len(recs) + 1))
PY

CMD="console=ttyS0 panic=-1 root=PARTUUID=6e2f1a5c-0272-4000-8000-000000000272 rw rdinit=/init init=/sbin/init"

# tree NAME: the ESP's files, pinned.
tree() {
    local t="$W/$1"
    mkdir -p "$t/EFI/BOOT" "$t/storm"
    cp "$EFI" "$t/EFI/BOOT/BOOTX64.EFI"
    cp "$KERNEL" "$t/storm/kernel"
    cp "$W/initramfs" "$t/storm/initramfs"
    printf '%s\n' "${2:-$CMD}" > "$t/storm/cmdline"
    {
        echo "# stormbootx-lite's pins (#272), as Lite's assembler writes them"
        echo "schema    = 1"
        for f in kernel initramfs cmdline; do
            printf '%-9s = %s %s\n' "$f" "$(sha256sum < "$t/storm/$f" | cut -d' ' -f1)" "$(stat -c %s "$t/storm/$f")"
        done
    } > "$t/storm/handoff"
}

# disk NAME: a GPT disk with one 64 MiB FAT32 ESP holding the tree.
disk() {
    local t="$W/$1" esp="$W/$1.esp" img="$W/$1.img"
    mkfs.fat -C -F 32 -n LITEESP "$esp" 65536 >/dev/null
    mmd -i "$esp" ::/EFI ::/EFI/BOOT ::/storm
    mcopy -i "$esp" "$t/EFI/BOOT/BOOTX64.EFI" ::/EFI/BOOT/BOOTX64.EFI
    local f
    for f in "$t"/storm/*; do mcopy -i "$esp" "$f" "::/storm/$(basename "$f")"; done
    truncate -s 66M "$img"
    sfdisk --quiet --label gpt "$img" <<EOF
start=2048, size=131072, type=C12A7328-F81F-11D2-BA4B-00A0C93EC93B, name="ESP"
EOF
    dd if="$esp" of="$img" bs=1M seek=1 conv=notrunc status=none
}

accel=tcg
[[ -w /dev/kvm ]] && accel=kvm

# boot NAME 'LINE' … : boot the disk; a LINE is required on the console,
# `not:LINE` must be absent.
boot() {
    local name=$1; shift
    local log="$W/$name.serial" txt="$W/$name.txt" t=0
    cp "$OVMF_VARS" "$W/$name.vars"
    say "[$name] booting under OVMF ($accel, up to ${LIMIT}s)"
    qemu-system-x86_64 -machine q35,accel="$accel" -m 1024 \
        -drive if=pflash,format=raw,readonly=on,file="$OVMF_CODE" \
        -drive if=pflash,format=raw,file="$W/$name.vars" \
        -device virtio-scsi-pci,id=scsi0 \
        -drive if=none,id=d0,format=raw,file="$W/$name.img" -device scsi-hd,drive=d0,bus=scsi0.0,bootindex=1 \
        -nic none -display none -serial file:"$log" -no-reboot &
    qemu=$!
    while kill -0 "$qemu" 2>/dev/null && (( t < LIMIT )); do
        grep -qE "lite-init: powering off|returning to the firmware" "$log" 2>/dev/null && { sleep 2; break; }
        sleep 1; t=$((t + 1))
    done
    local how="stopped at its stop line"
    kill -0 "$qemu" 2>/dev/null || how="qemu exited by itself"
    (( t < LIMIT )) || how="ran the whole ${LIMIT}s"
    kill "$qemu" 2>/dev/null || true; wait "$qemu" 2>/dev/null || true
    qemu=
    tr -d '\r' < "$log" | sed 's/\x1b\[[0-9;?]*[A-Za-z]//g' > "$txt"
    say "[$name] $how after ${t}s; console (stormbootx-lite and /init):"
    grep -E "^(stormbootx-lite|lite|lite-init|\[ *[0-9.]+\] Linux version)" "$txt" | cut -c1-200 | sed 's/^/  | /' || true
    local fail=0 want
    for want in "$@"; do
        if [[ "$want" == not:* ]]; then
            grep -qF -- "${want#not:}" "$txt" && { say "[$name] unexpected: ${want#not:}"; fail=1; } \
                || say "[$name] absent, as it should be: ${want#not:}"
        elif grep -qF -- "$want" "$txt"; then
            say "[$name] found: $want"
        else
            say "[$name] missing: $want"; fail=1
        fi
    done
    if (( fail )); then
        say "[$name] console, last 60 lines:"
        grep -v '^\s*$' "$txt" | tail -60 | sed 's/^/  | /'
        die "[$name] expected lines missing"
    fi
}

tree good && disk good
boot good \
    "stormbootx-lite $VERSION (" \
    "lite        : \\storm\\kernel     $(stat -c %s "$KERNEL") bytes, sha256 " \
    "lite        : \\storm\\initramfs  $(stat -c %s "$W/initramfs") bytes, sha256 " \
    "lite        : \\storm\\cmdline    " \
    "as pinned" \
    "lite        : cmdline           $CMD" \
    "lite        : starting \\storm\\kernel: initramfs $(stat -c %s "$W/initramfs") bytes on the Linux initrd media path (LoadFile2)" \
    "Linux version " \
    "lite-init: pid 1" \
    "lite-init: /proc/cmdline = $CMD" \
    "lite-init: powering off" \
    "not:nothing started" \
    "not:Kernel panic"

tree tampered
printf '\xa5' | dd of="$W/tampered/storm/kernel" bs=1 seek=4096 conv=notrunc status=none
disk tampered
boot tampered \
    "lite        : \\storm\\kernel does not match \\storm\\handoff's sha256" \
    "lite        : nothing started; returning to the firmware in 10 s" \
    "not:Linux version " \
    "not:lite-init:"

tree nordinit "console=ttyS0 panic=-1 rw init=/sbin/init" && disk nordinit
boot nordinit \
    "lite        : \\storm\\cmdline does not leave \`rdinit=/init\` as its rdinit=" \
    "lite        : nothing started; returning to the firmware in 10 s" \
    "not:Linux version " \
    "not:lite-init:"

tree nohandoff
rm "$W/nohandoff/storm/handoff"
disk nohandoff
boot nohandoff \
    "lite        : no \\storm\\handoff on this volume: nothing is pinned, so nothing starts" \
    "not:Linux version " \
    "not:lite-init:"

say "PASS"
