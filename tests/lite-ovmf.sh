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
#              /proc/cmdline is the pinned line and ` lite.set=storm`
#   tampered   one byte of the kernel changed after pinning: refused
#   nordinit   a pinned cmdline without rdinit=/init: refused
#   nohandoff  no \storm\handoff: refused
#
# and with a second set in \storm\next and \storm\select (#293):
#
#   try        `good = storm`, `try = storm/next`: next starts (a gzip
#              initramfs) with the try line already off the disk
#   try again  the same disk, booted again: storm
#   trypanic   the trial's kernel panics with panic=-1: the machine comes back
#              by itself, on storm
#   next       `good = storm/next`: it starts (a zstd initramfs), and the
#              select file is left as it was
#   trybad     the trial's kernel is not as pinned: storm, in the same boot
#   goodbad    the good set is not as pinned: the other one
#   readonly   the select file cannot be written: next is not tried
#   badselect  a select file that is no such thing: storm
#
# Both builds must carry the text `storm/select`, which Lite's kernel-install
# looks for before it writes a second set.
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

for cmd in qemu-system-x86_64 python3 mkfs.fat mmd mcopy sfdisk rustc sha256sum gzip; do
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
    grep -qaF storm/select "$ARM64_EFI" || die "the arm64 build does not carry the text storm/select"
    say "arm64 build: $got (BOOTAA64.EFI), says storm/select"
fi
got=$(pe_check "$EFI" 8664) || die "the x86-64 build is not an x86-64 EFI application: $got"
grep -qaF storm/select "$EFI" || die "the x86-64 build does not carry the text storm/select"
say "x86-64 build: $got (BOOTX64.EFI), says storm/select"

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
gzip -n -9 -c "$W/initramfs" > "$W/initramfs.gz"
# A zstd frame of raw blocks (RFC 8878), so the build VM needs no zstd: magic,
# one segment with a 4-byte content size, blocks of at most 128 KiB.
python3 - "$W/initramfs" "$W/initramfs.zst" <<'PY'
import struct, sys
b = open(sys.argv[1], "rb").read()
N = 128 << 10
out = b"\x28\xb5\x2f\xfd\xa0" + struct.pack("<I", len(b))
for at in range(0, len(b), N):
    c = b[at:at + N]
    out += struct.pack("<I", (at + N >= len(b)) | len(c) << 3)[:3] + c
open(sys.argv[2], "wb").write(out)
PY

CMD="console=ttyS0 panic=-1 root=PARTUUID=6e2f1a5c-0272-4000-8000-000000000272 rw rdinit=/init init=/sbin/init"

# fill DIR CMDLINE INITRAMFS: one set's four files, pinned.
fill() {
    mkdir -p "$1"
    cp "$KERNEL" "$1/kernel"
    cp "$3" "$1/initramfs"
    printf '%s\n' "$2" > "$1/cmdline"
    {
        echo "# stormbootx-lite's pins (#272), as Lite's assembler writes them"
        echo "schema    = 1"
        local f
        for f in kernel initramfs cmdline; do
            printf '%-9s = %s %s\n' "$f" "$(sha256sum < "$1/$f" | cut -d' ' -f1)" "$(stat -c %s "$1/$f")"
        done
    } > "$1/handoff"
}

# tree NAME [CMDLINE]: the ESP's files, one set.
tree() {
    mkdir -p "$W/$1/EFI/BOOT"
    cp "$EFI" "$W/$1/EFI/BOOT/BOOTX64.EFI"
    fill "$W/$1/storm" "${2:-$CMD}" "$W/initramfs"
}

# two NAME SELECT [NEXT-CMDLINE] [NEXT-INITRAMFS]: two sets and \storm\select.
two() {
    tree "$1"
    fill "$W/$1/storm/next" "${3:-$CMD}" "${4:-$W/initramfs.gz}"
    printf "$2" > "$W/$1/storm/select"
}

# spoil FILE: one byte changed after pinning.
spoil() { printf '\xa5' | dd of="$1" bs=1 seek=4096 conv=notrunc status=none; }

# disk NAME: a GPT disk with one 128 MiB FAT32 ESP (Lite's size) holding the tree.
disk() {
    local t="$W/$1" esp="$W/$1.esp" img="$W/$1.img" f
    mkfs.fat -C -F 32 -n LITEESP "$esp" 131072 >/dev/null
    mmd -i "$esp" ::/EFI ::/EFI/BOOT ::/storm
    [[ ! -d "$t/storm/next" ]] || mmd -i "$esp" ::/storm/next
    while read -r f; do mcopy -i "$esp" "$t/$f" "::/$f"; done < <(cd "$t" && find EFI storm -type f)
    truncate -s 130M "$img"
    sfdisk --quiet --label gpt "$img" <<EOF
start=2048, size=262144, type=C12A7328-F81F-11D2-BA4B-00A0C93EC93B, name="ESP"
EOF
    dd if="$esp" of="$img" bs=1M seek=1 conv=notrunc,sparse status=none
    rm "$esp"
}

# select_is NAME TEXT: what \storm\select on the disk is now, byte for byte.
select_is() {
    rm -f "$W/$1.select"
    mcopy -i "$W/$1.img@@1M" ::/storm/select "$W/$1.select"
    printf "$2" | cmp - "$W/$1.select" || die "[$1] \\storm\\select is not as expected: $(od -c "$W/$1.select")"
    say "[$1] \\storm\\select on the disk is as expected ($(grep -c '^try' "$W/$1.select" || true) try lines)"
}

accel=tcg
[[ -w /dev/kvm ]] && accel=kvm

# boot NAME 'LINE' … : boot the disk; a LINE is required on the console,
# `end:LINE` at the end of one, `not:LINE` must be absent. RESETS=1 lets the
# machine reset (otherwise QEMU exits), DISK_OPTS adds to the disk's -drive.
boot() {
    local name=$1; shift
    local log="$W/$name.serial" txt="$W/$name.txt" t=0 resets=(-no-reboot)
    [[ -z "${RESETS:-}" ]] || resets=()
    rm -f "$log"
    cp "$OVMF_VARS" "$W/$name.vars"
    say "[$name] booting under OVMF ($accel, up to ${LIMIT}s)"
    qemu-system-x86_64 -machine q35,accel="$accel" -m 1024 \
        -drive if=pflash,format=raw,readonly=on,file="$OVMF_CODE" \
        -drive if=pflash,format=raw,file="$W/$name.vars" \
        -device virtio-scsi-pci,id=scsi0 \
        -drive if=none,id=d0,format=raw,file="$W/$name.img${DISK_OPTS:-}" -device scsi-hd,drive=d0,bus=scsi0.0,bootindex=1 \
        -nic none -display none -serial file:"$log" "${resets[@]}" &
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
        elif [[ "$want" == end:* ]]; then
            if T="${want#end:}" awk 'BEGIN { t = ENVIRON["T"] } substr($0, length($0) - length(t) + 1) == t { f = 1 } END { exit !f }' "$txt"; then
                say "[$name] found at a line's end: ${want#end:}"
            else
                say "[$name] missing at a line's end: ${want#end:}"; fail=1
            fi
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
    "lite        : initramfs         newc" \
    "end:lite        : cmdline           $CMD lite.set=storm" \
    "lite        : starting \\storm\\kernel: initramfs $(stat -c %s "$W/initramfs") bytes on the Linux initrd media path (LoadFile2)" \
    "Linux version " \
    "lite-init: pid 1" \
    "end:lite-init: /proc/cmdline = $CMD lite.set=storm" \
    "lite-init: powering off" \
    "not:storm\\select" \
    "not:nothing started" \
    "not:Kernel panic"

tree tampered
spoil "$W/tampered/storm/kernel"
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

# Two sets (#293).
TRY='schema = 1\ngood = storm\ntry = storm/next\n'
TRIED='schema = 1\ngood = storm\n                \n'
ON_STORM="end:lite-init: /proc/cmdline = $CMD lite.set=storm"
ON_NEXT="end:lite-init: /proc/cmdline = $CMD lite.set=storm/next"

two try "$TRY" && disk try
boot try \
    "lite        : \\storm\\select: trying \\storm\\next once; the start after this one is \\storm" \
    "lite        : \\storm\\next\\kernel $(stat -c %s "$KERNEL") bytes, sha256 " \
    "lite        : initramfs         gzip" \
    "lite        : starting \\storm\\next\\kernel: initramfs $(stat -c %s "$W/initramfs.gz") bytes" \
    "lite-init: pid 1" "$ON_NEXT" "not:did not start"
select_is try "$TRIED"
# The new kernel never said it was good: the next start is the old one.
boot try "lite        : \\storm\\select: \\storm is the good set" "lite-init: pid 1" "$ON_STORM" "not:storm\\next"
select_is try "$TRIED"

two trypanic "$TRY" "$CMD lite-init.die" && disk trypanic
RESETS=1 boot trypanic \
    "lite        : \\storm\\select: trying \\storm\\next once" \
    "end:lite-init: /proc/cmdline = $CMD lite-init.die lite.set=storm/next" \
    "Kernel panic" \
    "lite        : \\storm\\select: \\storm is the good set" \
    "$ON_STORM" "lite-init: powering off"
select_is trypanic "$TRIED"

# Padded to 512 bytes, as docs/lite-handoff.md has userspace write it.
NEXT="schema = 1\ngood = storm/next\n$(printf '\\n%.0s' {1..483})"
two next "$NEXT" "$CMD" "$W/initramfs.zst" && disk next
boot next \
    "lite        : \\storm\\select: \\storm\\next is the good set" \
    "lite        : initramfs         zstd" \
    "lite-init: pid 1" "$ON_NEXT" "not:did not start"
select_is next "$NEXT"

two trybad "$TRY" && spoil "$W/trybad/storm/next/kernel" && disk trybad
boot trybad \
    "lite        : \\storm\\next\\kernel does not match \\storm\\next\\handoff's sha256" \
    "lite        : \\storm\\next did not start: starting \\storm instead" \
    "$ON_STORM" "not:nothing started"
select_is trybad "$TRIED"

two goodbad 'schema = 1\ngood = storm\n' && spoil "$W/goodbad/storm/kernel" && disk goodbad
boot goodbad \
    "lite        : \\storm\\kernel does not match \\storm\\handoff's sha256" \
    "lite        : \\storm did not start: starting \\storm\\next instead" \
    "$ON_NEXT" "not:nothing started"

two readonly "$TRY" && disk readonly
DISK_OPTS=,readonly=on boot readonly \
    "lite        : \\storm\\select cannot be written (" \
    "\\storm\\next is not tried, \\storm starts" \
    "$ON_STORM" "not:starting \\storm\\next"
select_is readonly "$TRY"

two badselect 'schema = 1\ngood = storm/old\n' && disk badselect
boot badselect \
    "lite        : \\storm\\select is not usable (a set is not \`storm\` or \`storm/next\`): \\storm starts" \
    "$ON_STORM"

say "PASS"
