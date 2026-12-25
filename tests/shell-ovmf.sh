#!/usr/bin/env bash
# The EFI Shell fallback (#60): boot an EFI Shell under OVMF with a stormbootx
# ISO attached and no boot option for it, and require the ISO's startup.nsh
# to start stormbootx by itself.
#
#   tests/shell-ovmf.sh ISO old|ovmf|SHELL.efi 'EXPECTED LINE' ...
#
# old   the EDK shell (EdkShellBinPkg Shell_Full.efi, "EFI Shell version
#       2.31"), the shell AMI Aptio 4 carries; fetched from edk2-stable201811,
#       the last tag that has it, and checked against its pinned digest
# ovmf  the build box's own UEFI Shell 2.x (Shell.efi beside OVMF)
#
# The shell is the first boot option (bootindex 0). The CD is the second
# only because OVMF connects nothing the boot order leaves out; the shell
# never returns to the boot manager. The shell is BOOTX64.EFI on a disk of
# its own, which is also the decoy, a FAT with \EFI\BOOT\
# BOOTX64.EFI and no \stormboot\stormboot.conf. LAYOUT says where it sorts:
# `cd-first` (default) maps the CD as fs0, as on a blade with no local FAT;
# `cd-last` puts the decoy first. Each EXPECTED is a fixed string the serial
# console must carry; `startup.nsh: starting stormbootx from` is always
# required too.
#
# LOCAL_EFI=FILE (#145) is server1's layout: the shell's disk is removable
# (a stick), and a fixed virtio disk carries FILE as its ESP's
# \EFI\BOOT\BOOTX64.EFI, the installed disk. stormbootx falls through (no
# network) and must start that file itself rather than return to the shell.
#
# STALE_DISK=1 (#191), with LOCAL_EFI: a second fixed disk, on an earlier
# PCI slot, whose ESP carries a bootloader of another OS (no stormcos
# pallet), and the installed disk gains a pallet partition. stormbootx must
# name both and take the installed one: `2 disks carry`, its `->` line the
# one with `stormcos pallets`, and LOCAL_EFI must run. The stale file is not
# an EFI image, so starting it would fail visibly.
# STALE_GUARD=1 (#263): the old guard already set in the variable store.
# MEDIA_DISK=1 boots a writable GPT stick as the media instead of an ISO, so
# a signed update can be checked through the shell as well as by direct boot.
# START_ONLY_BANNER=TEXT stops once the script and that binary's banner have
# appeared. The signed-update check needs no 30-second return countdown.
# SECOND_CD=1 (#180) is server7's layout: a second stormbootx medium mapped
# after the first (its stick and a BMC's old virtual CD). The shell's disk is
# removable here: fixed, it would be the "local disk" stormbootx starts, and
# the shell would run the script again. The first medium returns (no network,
# no local disk) and the script must stop there: exactly one
# `starting stormbootx from`, then `returned to the shell`. SCREEN_PNG=1 prints
# the screen at that moment as a base64 PNG line (`shell-ovmf: png …`).
#
# Needs qemu-system-x86_64, OVMF, mkfs.fat, mtools, sfdisk and curl (old).
# Unprivileged; everything is under $TMPDIR and deleted on exit.
set -euo pipefail

ISO=${1:?usage: $0 ISO old|ovmf|SHELL.efi 'EXPECTED' ...}
SHELL_ARG=${2:?usage: $0 ISO old|ovmf|SHELL.efi 'EXPECTED' ...}
shift 2
OVMF_CODE=${OVMF_CODE:-/usr/share/edk2/ovmf/OVMF_CODE.fd}
OVMF_VARS=${OVMF_VARS:-/usr/share/edk2/ovmf/OVMF_VARS.fd}
LAYOUT=${LAYOUT:-cd-first}
# Plus 30 s (#263): stormbootx waits that long before it returns to a shell.
LIMIT=$(( ${LIMIT:-60} + 30 ))
OLD_SHELL_URL=https://github.com/tianocore/edk2/raw/edk2-stable201811/EdkShellBinPkg/FullShell/X64/Shell_Full.efi
OLD_SHELL_SHA256=ea5e763a8a5f9733dbf7c33ffa16a19e078c6af635b51d8457bc377a22106a8c
export MTOOLS_SKIP_CHECK=1

say() { printf 'shell-ovmf: %s\n' "$*"; }
die() { say "FAIL: $*"; exit 1; }

for cmd in qemu-system-x86_64 mkfs.fat mmd mcopy sfdisk; do
    command -v "$cmd" >/dev/null || die "$cmd is not installed"
done
[[ -r "$OVMF_CODE" ]] || die "no OVMF at $OVMF_CODE"
[[ -s "$ISO" ]] || die "no ISO at $ISO"

W=$(mktemp -d "${TMPDIR:-/tmp}/shell-ovmf.XXXXXX")
trap '{ [[ -z "${qemu:-}" ]] || kill "$qemu" 2>/dev/null || true; }; rm -rf "$W"' EXIT

case "$SHELL_ARG" in
old)
    curl -fsSL --retry 6 --retry-delay 10 --retry-all-errors -o "$W/shell.efi" "$OLD_SHELL_URL" || die "could not fetch $OLD_SHELL_URL"
    echo "$OLD_SHELL_SHA256  $W/shell.efi" | sha256sum -c --quiet - \
        || die "the EDK shell's digest is not $OLD_SHELL_SHA256"
    SHELL_EFI="$W/shell.efi" ;;
ovmf)
    SHELL_EFI=$(find "$(dirname "$OVMF_CODE")" /usr/share/edk2 -name 'Shell*.efi' 2>/dev/null | head -1)
    [[ -n "$SHELL_EFI" ]] || die "no Shell.efi beside OVMF" ;;
*)
    SHELL_EFI="$SHELL_ARG" ;;
esac
[[ -s "$SHELL_EFI" ]] || die "no shell at $SHELL_EFI"

# The shell's disk, and the decoy: BOOTX64.EFI with no stormboot.conf.
truncate -s 8M "$W/shell-esp.img"
mkfs.fat -n EFISHELL "$W/shell-esp.img" >/dev/null
mmd -i "$W/shell-esp.img" ::/EFI ::/EFI/BOOT
mcopy -i "$W/shell-esp.img" "$SHELL_EFI" ::/EFI/BOOT/BOOTX64.EFI
truncate -s 10M "$W/shell.img"
sfdisk --quiet --label gpt "$W/shell.img" <<EOF
start=2048, size=16384, type=C12A7328-F81F-11D2-BA4B-00A0C93EC93B
EOF
dd if="$W/shell-esp.img" of="$W/shell.img" bs=1M seek=1 conv=notrunc status=none

# The installed disk (#145): a GPT ESP with LOCAL_EFI as its bootloader.
ldisk=()
if [[ -n "${LOCAL_EFI:-}" ]]; then
    [[ -s "$LOCAL_EFI" ]] || die "no LOCAL_EFI at $LOCAL_EFI"
    truncate -s 8M "$W/local-esp.img"
    mkfs.fat -n LOCALESP "$W/local-esp.img" >/dev/null
    mmd -i "$W/local-esp.img" ::/EFI ::/EFI/BOOT
    mcopy -i "$W/local-esp.img" "$LOCAL_EFI" ::/EFI/BOOT/BOOTX64.EFI
    truncate -s 10M "$W/local.img"
    # A stormcos pallet's GPT type (esp.rs PALLET_TYPE) with STALE_DISK.
    pallet=
    [[ -z "${STALE_DISK:-}" ]] || pallet="start=18432, size=1024, type=A324B90E-CED9-4019-B338-7A5B98E1B7D2"
    printf '%s\n' "start=2048, size=16384, type=C12A7328-F81F-11D2-BA4B-00A0C93EC93B" "$pallet" \
        | sed '/^$/d' | sfdisk --quiet --label gpt "$W/local.img"
    dd if="$W/local-esp.img" of="$W/local.img" bs=1M seek=1 conv=notrunc status=none
    ldisk=(-drive if=none,id=ld,format=raw,file="$W/local.img"
           -device virtio-blk-pci,drive=ld,addr=0x7,bootindex=2)
    if [[ -n "${STALE_DISK:-}" ]]; then
        truncate -s 8M "$W/stale-esp.img"
        mkfs.fat -n STALEESP "$W/stale-esp.img" >/dev/null
        mmd -i "$W/stale-esp.img" ::/EFI ::/EFI/BOOT
        printf 'another OS: never started by stormbootx (#191)\n' > "$W/stale.efi"
        mcopy -i "$W/stale-esp.img" "$W/stale.efi" ::/EFI/BOOT/BOOTX64.EFI
        truncate -s 10M "$W/stale.img"
        echo "start=2048, size=16384, type=C12A7328-F81F-11D2-BA4B-00A0C93EC93B" \
            | sfdisk --quiet --label gpt "$W/stale.img"
        dd if="$W/stale-esp.img" of="$W/stale.img" bs=1M seek=1 conv=notrunc status=none
        # OVMF connects what its boot order names first, so the stale disk
        # takes the installed disk's bootindex to be first in handle order.
        ldisk=(-drive if=none,id=ld,format=raw,file="$W/local.img"
               -device virtio-blk-pci,drive=ld,addr=0x7,bootindex=3
               -drive if=none,id=stale,format=raw,file="$W/stale.img"
               -device virtio-blk-pci,drive=stale,addr=0x3,bootindex=2)
    fi
elif [[ -n "${STALE_DISK:-}" ]]; then
    die "STALE_DISK needs LOCAL_EFI"
fi

# Mappings follow device-path order, so the PCI slot decides which is fs0.
case "$LAYOUT" in
cd-first) CD_ADDR=0x4; SH_ADDR=0x6 ;;
cd-last)  CD_ADDR=0x6; SH_ADDR=0x4 ;;
*) die "LAYOUT: cd-first or cd-last" ;;
esac

if [[ -n "${LOCAL_EFI:-}${SECOND_CD:-}" ]]; then
    # Removable as a stick is, without USB: a USB stick was not always
    # enumerated before BDS looked for it (Boot0002 Not Found).
    shdev=(-device virtio-scsi-pci,id=shscsi,addr="$SH_ADDR"
           -device scsi-hd,drive=sh,bus=shscsi.0,removable=on,bootindex=0)
else
    shdev=(-device virtio-blk-pci,drive=sh,addr="$SH_ADDR",bootindex=0)
fi

cp "$OVMF_VARS" "$W/vars.fd"
# STALE_GUARD=1 (#263): startup.nsh's guard left in the store by an earlier
# run, as server8's AMI shell kept it across a reset: `stormbootx_started =
# yes`, non-volatile, under both shells' environment GUIDs (the EDK shell's
# 47c7b224-…, Shell 2.x's 158def5a-…). The script must still start stormbootx.
if [[ -n "${STALE_GUARD:-}" ]]; then
    for g in 47c7b224-c42a-11d2-8e57-00a0c969723b 158def5a-f656-419c-b027-7a3192c079d2; do
        python3 "$(dirname "$0")/bootvar.py" "$W/vars.fd" --var stormbootx_started "$g" 0x7 u16:yes \
            | sed 's/^/shell-ovmf: /' || die "could not write the stale guard"
    done
fi
accel=tcg
[[ -w /dev/kvm ]] && accel=kvm
say "booting $(basename "$SHELL_EFI") ($SHELL_ARG) with $(basename "$ISO"), $LAYOUT, under OVMF ($accel, up to ${LIMIT}s)"
if [[ -n "${MEDIA_DISK:-}" ]]; then
    [[ -z "${SECOND_CD:-}" ]] || die "MEDIA_DISK and SECOND_CD cannot be combined"
    media_dev=(-drive if=none,id=cd,format=raw,file="$ISO"
               -device virtio-blk-pci,drive=cd,addr="$CD_ADDR",bootindex=1)
else
    media_dev=(-device virtio-scsi-pci,id=scsi,addr="$CD_ADDR"
               -drive if=none,id=cd,media=cdrom,format=raw,readonly=on,file="$ISO"
               -device scsi-cd,drive=cd,bus=scsi.0,scsi-id=0,bootindex=1)
fi
qargs=(-machine q35,accel="$accel" -m 512
    -drive if=pflash,format=raw,readonly=on,file="$OVMF_CODE"
    -drive if=pflash,format=raw,file="$W/vars.fd"
    "${media_dev[@]}"
    -drive if=none,id=sh,format=raw,file="$W/shell.img"
    "${shdev[@]}" "${ldisk[@]}"
    -net none
    -display none -serial file:"$W/serial.log" -no-reboot)
if [[ -n "${START_ONLY_BANNER:-}" ]]; then
    [[ -z "${SECOND_CD:-}" ]] || die "START_ONLY_BANNER and SECOND_CD cannot be combined"
    qemu-system-x86_64 "${qargs[@]}" &
    qemu=$!
    t=0
    until { grep -qF "startup.nsh: starting stormbootx from" "$W/serial.log" 2>/dev/null &&
            grep -qF "$START_ONLY_BANNER" "$W/serial.log" 2>/dev/null; }; do
        kill -0 "$qemu" 2>/dev/null || break
        (( t < LIMIT )) || break
        sleep 1; t=$((t + 1))
    done
    kill "$qemu" 2>/dev/null || true; wait "$qemu" 2>/dev/null || true
elif [[ -n "${SECOND_CD:-}" ]]; then
    # The first agent's return line ends the wait: goto done must prevent a
    # second medium from starting after it.
    qemu-system-x86_64 "${qargs[@]}" \
        -drive if=none,id=cd2,media=cdrom,format=raw,readonly=on,file="$ISO" \
        -device scsi-cd,drive=cd2,bus=scsi.0,scsi-id=1,bootindex=3 \
        -monitor unix:"$W/mon",server,nowait &
    qemu=$!
    t=0
    until grep -q "startup.nsh: stormbootx on .* returned to the shell" "$W/serial.log" 2>/dev/null; do
        kill -0 "$qemu" 2>/dev/null || break
        (( t < LIMIT )) || break
        sleep 1; t=$((t + 1))
    done
    sleep 2
    if [[ -n "${SCREEN_PNG:-}" ]]; then
        python3 "$(dirname "$0")/screen.py" dump "$W/mon" "$W/end.ppm"
        say "png end $(python3 "$(dirname "$0")/screen.py" png "$W/end.ppm")"
    fi
    kill "$qemu" 2>/dev/null || true; wait "$qemu" 2>/dev/null || true
else
    timeout "$LIMIT" qemu-system-x86_64 "${qargs[@]}" || true
fi

tr -d '\r' < "$W/serial.log" | sed 's/\x1b\[[0-9;?]*[A-Za-z]//g' > "$W/console.txt"
fail=0
if [[ -n "${SECOND_CD:-}" ]]; then
    starts=$(grep -cF "startup.nsh: starting stormbootx from" "$W/console.txt" || true)
    say "startup.nsh started stormbootx $starts time(s)"
    [[ $starts == 1 ]] || { say "it must start one medium only"; fail=1; }
    set -- "$@" "startup.nsh: stormbootx on fs" "returned to the shell"
fi
# The script never reads or writes the stale firmware variable (#263).
# A stormbootx that returns to the shell says why and waits 30 s first
# (#263). Only SECOND_CD's returns: elsewhere the shell's own fixed disk is
# the local disk the fall-through starts (its BOOTX64.EFI is the shell).
[[ -n "${SECOND_CD:-}" ]] && set -- "$@" "to the EFI Shell in 30 s (a key returns now): " "startup.nsh: stormbootx on fs"
if [[ -n "${STALE_DISK:-}" ]]; then
    set -- "$@" "disks carry \\EFI\\BOOT\\BOOTX64.EFI; taking the one carrying a stormcos install:"
    cands=$(grep -E '^ +(->|  ) disk [0-9]+ \(' "$W/console.txt" | head -2 || true)
    say "candidates:"; printf '%s\n' "$cands" | sed 's/^/  | /'
    # The stale disk must come first in the firmware's order, or handle
    # order alone would have picked right and this proves nothing.
    { printf '%s\n' "$cands" | sed -n 1p | grep -qE '^ +   disk .*BOOTX64\.EFI \([0-9]+ bytes\)$' &&
      printf '%s\n' "$cands" | sed -n 2p | grep -qE '^ +-> disk .*, stormcos pallets$'; } \
        || { say "the stale disk first, then the chosen pallet disk: not so"; fail=1; }
fi
for want in "startup.nsh: starting stormbootx from" "$@"; do
    if grep -qF -- "$want" "$W/console.txt"; then
        say "found: $want"
    else
        say "missing: $want"; fail=1
    fi
done
if [[ $fail -ne 0 ]]; then
    say "console (last 80 lines):"
    grep -v '^\s*$' "$W/console.txt" | tail -80
    die "the shell did not start stormbootx"
fi
say "console:"
grep -E 'startup.nsh|Shell|stormbootx|media' "$W/console.txt" | sed -n '1,20s/^/  | /p'
say "PASS"
