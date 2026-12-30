#!/bin/bash
# Build one of stormbootx's goldens into OUT, and nothing else.
#
#   deploy/build-golden.sh stormbootx         OUT [--drivers DIR]
#   deploy/build-golden.sh stormbootx-rustnic OUT
#   deploy/build-golden.sh stormbootx-disk OUT
#   deploy/build-golden.sh stormbootx-rustnic-disk OUT
#   deploy/build-golden.sh stormbootx-arm64   OUT
#   deploy/build-golden.sh stormbootx-arm64-disk OUT
#   deploy/build-golden.sh stormbootx-stick   OUT
#   deploy/build-golden.sh stormbootx-mlx5test OUT
#
# Everything is a golden (owner, 2026-09-28; #21, stormcentral#126): the boot
# media is a golden. The NIC drivers are not one of their own: every medium
# builds the drivers it carries (#201). This script is the
# repo's half of that. It compiles and writes files into OUT, which the caller
# provides (stormcentral mounts the golden's volume there). It does no platform
# work (stormcentral#128): no forge, no device, no stormblock tool. It leaves
# nothing outside OUT and its own temp dirs, because nothing is kept on a
# build box.
#
# stormbootx-stick golden (#151): bin/stormbootx-stick, the static musl
# Linux binary a running node updates its boot stick with (stormcos#589),
# bin/stormbootx-stick-arm64 the same for an arm64 node's stick (#172:
# BOOTAA64.EFI, the stormbootx-arm64 boothelper), with SHA256SUMS and BUILD. The release keys are the medium's.
#
# stormbootx golden (the fw medium; retired by #202, built only with
# STORMBOOTX_FW_MEDIA=1):
#   bin/stormbootx.efi      the agent (\stormboot\stormbootx.efi on the media)
#   bin/stormbootx-launch.efi  the medium's \EFI\BOOT\BOOTX64.EFI (#229), which
#                           starts the agent the boot record names
#   bin/tcp4probe.efi       the per-model diagnostic
#   boot/stormbootx.iso     El Torito UEFI ISO, for BMC virtual media
#   boot/stormbootx.img     GPT disk image, for a USB stick
#   boot/stormbootx-usb.img GPT + FAT32 stick (#185), what a Dell 14G boots
#   boot/tcp4probe.iso      a diagnostic ISO that boots tcp4probe
#   media/                  the medium's files as a tree (#83): EFI/BOOT/BOOTX64.EFI
#                           (the launcher), stormboot/stormbootx.efi, stormboot/stormboot.conf,
#                           stormboot/drivers/*, startup.nsh
#   media.files             one `<sha256> <size> <path>` line per media/ file: the
#                           `file` lines of the self-update manifest stormcentral
#                           signs when it promotes this golden (stormcentral#279)
#   SHA256SUMS, BUILD       digests of every file above; commit and inputs
#
#   The firmware-drivers medium (#52, owner on #81): no \stormboot\drivers,
#   so every NIC is the firmware's own UEFI driver's (the Dell R230). The
#   console says `media : fw` and `drivers : none on the media`. A --drivers
#   (stormcentral's old nic-drivers input) is ignored. Machines whose
#   firmware has no driver for their NICs (the X9 blades) boot
#   stormbootx-rustnic.
#
# stormbootx-rustnic golden (#45): the same agent with the Rust NIC drivers,
# for machines whose firmware has no UEFI driver for their NICs (the X9 blades):
#   bin/stormbootx.efi
#   boot/stormbootx-rustnic-usb.img  the same medium on a GPT + FAT32 stick (#185)
#   boot/stormbootx-rustnic.iso   carries stormnic-ixgbe.efi (STORMNIC_IXGBE_REF),
#                                 stormnic-mlx4.efi (STORMNIC_MLX4_REF, #34) and
#                                 stormnic-virtio.efi (STORMNIC_VIRTIO_REF, #108),
#                                 stormnic-e1000e.efi (STORMNIC_E1000E_REF, #70),
#                                 stormnic-igb.efi (STORMNIC_IGB_REF, #69), stormnic-mlx5.efi (STORMNIC_MLX5_REF,
#                                 #202: it takes a ConnectX-4 or later from FlexBoot and
#                                 brings it up, speed and FEC), and no iPXE
#   media/, media.files           as above (#83)
#   SHA256SUMS, BUILD
#
#   Built here from the pins in scripts/build-nic-drivers.sh, so the
#   drivers are the commit's. The console says
#   `media : rustnic ixgbe@<sha> mlx4@<sha> virtio@<sha> e1000e@<sha> igb@<sha> mlx5@<sha>`.
#
# stormbootx-mlx5test golden (#131): a test medium, for the master's boot of
# stormnic-mlx5#1 on the Dell, never promoted and never in a release:
#   bin/stormbootx.efi
#   boot/stormbootx-mlx5test-usb.img  the same medium on a stick (#185)
#   boot/stormbootx-mlx5test.iso  the rustnic medium, nic_verbose, and no
#                                 update =
#   media/, media.files, SHA256SUMS, BUILD  as above
#
#   Since #202 the rustnic media carry stormnic-mlx5 too (the master, for the
#   owner, 2026-11-14): the canary promotion is how it reaches C2NR0Q2 and
#   forge1. This medium stays for a verbose boot.
#
# stormbootx-disk and stormbootx-rustnic-disk goldens (#41, owner on #35;
# #97): the USB stick of each family, its own golden beside the ISO:
#   boot/stormbootx-disk.img          the fw medium's tree, as stormbootx's ISO
#   boot/stormbootx-rustnic-disk.img  the rustnic medium's tree, as its ISO
#   SHA256SUMS, BUILD
#
#   A GPT disk with one 64 MiB FAT16 ESP at 512-byte sectors (#33), `dd` it
#   whole onto a stick. 64 MiB, not the ISO's 4: a stick is writable and
#   updates itself, writing the new set beside the old (#83). `update =`
#   names the family's boothelper (`stormbootx`, `stormbootx-rustnic`), so a
#   stick takes the same signed promotion as the ISO, whose media/ tree is
#   the same files.
#
# stormbootx-arm64 golden (#84, owner 2026-10-09): the fw medium for arm64
# hosts, its own golden so an arm64 failure never holds up the x86 ones:
#   bin/stormbootx.efi            the agent built for aarch64-unknown-uefi
#   boot/stormbootx-arm64-usb.img the same medium on a stick (#185)
#   boot/stormbootx-arm64.iso     \EFI\BOOT\BOOTAA64.EFI, \stormboot\ (the
#                                 install-config slot, #79), startup.nsh
#   media/, media.files           as above (#83), BOOTAA64.EFI in place of
#                                 BOOTX64.EFI; `update =` its own boothelper
#   SHA256SUMS, BUILD
#
#   \stormboot\drivers\stormnic-realtek.efi (#172), built for aarch64 from
#   its pin in scripts/build-nic-drivers.sh, the arm64 media's one driver:
#   it takes the O6N's RTL8125/RTL8126 from the board firmware's driver, as
#   every stormnic driver takes its NICs since #202 (no key: the
#   `prefer_media_drivers` it once needed is ignored). Any other NIC stays
#   the firmware's. `media : rustnic arm64 realtek@<pin>`. No tcp4probe ISO. The ISO is also
#   what UEFI HTTP boot serves (#172): EDK2 mounts a downloaded ISO as a RAM
#   disk and boots its BOOTAA64.EFI, so the medium's conf comes with it.
#
# stormbootx-arm64-disk golden (#172, the Orion O6N): the arm64 medium on a
# USB stick, as stormbootx-disk is the fw one's:
#   boot/stormbootx-arm64-disk.img  GPT, 64 MiB FAT16 ESP, BOOTAA64.EFI,
#                                   stormnic-realtek.efi, `update =` the
#                                   stormbootx-arm64 boothelper
#   SHA256SUMS, BUILD Until stormcentral#604 bakes the target into the build template,
#   the aarch64 std is added with rustup when it is missing.
#
# nic-drivers: retired (#201). It was an EFI boothelper of the Rust drivers
# alone; no medium took it as an input since #52, and the owner left it out of
# the release (stormcos#881). Every medium builds its own drivers from the
# pins in scripts/build-nic-drivers.sh, which is the script to run for them.
#
# boot/<golden>-usb.img (#185, #97), beside every ISO: the Dell R6415 (BIOS
# 1.12.2) refuses the hybrid ISO written to a stick and over HTTP boot, and
# boots a GPT disk with one 64 MiB FAT32 ESP. The same files as the ISO, the
# same `update =`. Not the -disk goldens: those are FAT16, which the blades
# boot, and no one has booted FAT16 on that Dell.
#
# Every .efi of ours is built through scripts/cargo-repro.sh (#53), so one
# commit gives the same bytes in every golden whatever path its build drive
# mounts at; tests/repro.sh proves it.
set -euo pipefail

say() { printf '==> %s\n' "$*"; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }

GOLDEN="${1:-}"; OUT="${2:-}"
[[ -n "$GOLDEN" && -n "$OUT" ]] || die "usage: $0 stormbootx|stormbootx-rustnic|stormbootx-disk|stormbootx-rustnic-disk|stormbootx-mlx5test|stormbootx-arm64|stormbootx-arm64-disk|stormbootx-stick OUT [--drivers DIR]"
shift 2
DRIVERS=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        --drivers) DRIVERS="$2"; shift 2 ;;
        *) die "unknown argument: $1" ;;
    esac
done

# The fw medium (no NIC drivers: the firmware's own drive every NIC, #52) is
# retired (#202; the owner, 2026-11-14: "the fw medium should go too, our
# drivers only"). It is kept, off, in case it is wanted later:
# STORMBOOTX_FW_MEDIA=1 builds it as before.
if [[ $GOLDEN == stormbootx || $GOLDEN == stormbootx-disk ]] && [[ -z "${STORMBOOTX_FW_MEDIA:-}" ]]; then
    die "$GOLDEN is the fw medium, retired by #202 (our drivers only): build stormbootx-rustnic or stormbootx-rustnic-disk; STORMBOOTX_FW_MEDIA=1 builds it anyway"
fi

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
mkdir -p "$OUT"
OUT="$(cd "$OUT" && pwd)"
[[ -z "$(ls -A "$OUT")" ]] || die "$OUT is not empty; a golden is written into an empty tree"

COMMIT="$(git -C "$ROOT" rev-parse HEAD)"
git -C "$ROOT" diff --quiet || die "the checkout has uncommitted changes; a golden is built from a commit"
export STORMBOOTX_BUILD="${COMMIT:0:7}"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# The digests and the record, written last, over whatever the golden holds.
seal() {
    ( cd "$OUT" && find . -type f ! -name SHA256SUMS ! -name BUILD | sed 's|^\./||' | sort \
        | xargs -r sha256sum ) > "$WORK/SHA256SUMS"
    mv "$WORK/SHA256SUMS" "$OUT/SHA256SUMS"
    {
        echo "golden   = $GOLDEN"
        echo "repo     = glennswest/stormbootx"
        echo "commit   = $COMMIT"
        echo "version  = $(sed -n 's/^version = "\(.*\)"/\1/p' "$ROOT/Cargo.toml" | head -1)"
        if [[ -n "${1:-}" ]]; then echo "$1"; fi
    } > "$OUT/BUILD"
    say "golden $GOLDEN: $(find "$OUT" -type f | wc -l) files, $(du -sh "$OUT" | cut -f1)"
    cat "$OUT/SHA256SUMS"
}

# Where a medium of this golden updates itself from (#83): stormcentral's
# open boothelper route for the golden, which serves the current promoted,
# signed release (stormcentral#279).
update_url() { echo "http://stormcentral.g8.lo/api/v1/boothelpers/$1"; }

# Where a medium's boot log goes beside the stormcast group (#162):
# stormcentral's syslog receiver, which the blades' subnets cannot reach by
# multicast. Looked up at the lease's DNS server, as the update host is.
SYSLOG_TARGET="stormcentral.g8.lo:5514"
# How long a failed network boot holds with its API up before the local
# disk (#167): two minutes for stormcentral or the laptop app to send a
# command; nothing local that boots holds until one.
HOLD=120
[[ -z "${STORMBOOTX_DIST_TEST_KEY:-}" ]] || die "STORMBOOTX_DIST_TEST_KEY compiles in a test release key: no golden (#198)"
[[ -z "${STORMBOOTX_UPDATE_TEST_KEY:-}" ]] || die "STORMBOOTX_UPDATE_TEST_KEY compiles in a test update key: no golden (#83)"

# media.files: the self-update manifest's file lines, from the media/ tree.
# A media golden names no namespace (#36): `fallback = none`, no nqn/nsid.
no_fallback() {
    local conf="$OUT/media/stormboot/stormboot.conf"
    grep -qx 'fallback = none' "$conf" || die "$conf does not say fallback = none (#36)"
    ! grep -qE '^(nqn|nsid)[[:space:]]*=' "$conf" || die "$conf names a fallback namespace (#36)"
}

media_files() {
    no_fallback
    ( cd "$OUT/media" && find . -type f | sed 's|^\./||' | LC_ALL=C sort | while read -r f; do
        printf '%s %s %s\n' "$(sha256sum < "$f" | cut -d' ' -f1)" "$(stat -c %s "$f")" "$f"
    done ) > "$OUT/media.files"
}

# The Rust NIC drivers a rustnic medium carries, built from the commit's pins
# into $WORK/media-drivers, and its `media =` label in RUSTNIC_LABEL.
# Since #202 every rustnic medium carries stormnic-mlx5, and every stormnic
# driver takes its NICs from the firmware's (src/drivers.rs): the owner,
# 2026-11-14, "we only use our drivers going forward". Since #73 that is
# build-nic-drivers.sh's default set; it is named here so the media do not
# change if the default does.
rustnic_drivers() {
    STORMNIC_DRIVERS="ixgbe mlx4 virtio e1000e igb mlx5" "$ROOT/scripts/build-nic-drivers.sh" "$WORK/drivers"
    for d in stormnic-ixgbe stormnic-mlx4 stormnic-virtio stormnic-e1000e stormnic-igb stormnic-mlx5; do
        [[ -f "$WORK/drivers/$d.efi" ]] || die "no $d.efi was built"
    done
    ! compgen -G "$WORK/drivers/ipxe-*.efi" >/dev/null || die "an iPXE driver reached the rustnic media"
    mkdir -p "$WORK/media-drivers"
    cp "$WORK/drivers/"*.efi "$WORK/drivers/STORMNIC-SOURCE.txt" "$WORK/media-drivers/"
    pin() { sed -n "s/^$1=\"\(.......\).*\"/\1/p" "$ROOT/scripts/build-nic-drivers.sh"; }
    RUSTNIC_LABEL="rustnic ixgbe@$(pin STORMNIC_IXGBE_REF) mlx4@$(pin STORMNIC_MLX4_REF) virtio@$(pin STORMNIC_VIRTIO_REF) e1000e@$(pin STORMNIC_E1000E_REF) igb@$(pin STORMNIC_IGB_REF) mlx5@$(pin STORMNIC_MLX5_REF)"
    [[ $GOLDEN != stormbootx-mlx5test ]] || RUSTNIC_LABEL+=" test"
}

# The arm64 media's NIC driver (#172): stormnic-realtek for aarch64, into
# $WORK/media-drivers, and the medium's `media =` label in ARM64_LABEL.
arm64_drivers() {
    STORMNIC_TARGET=aarch64-unknown-uefi STORMNIC_DRIVERS=realtek \
        "$ROOT/scripts/build-nic-drivers.sh" "$WORK/drivers"
    [[ -f "$WORK/drivers/stormnic-realtek.efi" ]] || die "no stormnic-realtek.efi was built"
    mkdir -p "$WORK/media-drivers"
    cp "$WORK/drivers/stormnic-realtek.efi" "$WORK/drivers/STORMNIC-SOURCE.txt" "$WORK/media-drivers/"
    ARM64_LABEL="rustnic arm64 realtek@$(sed -n 's/^STORMNIC_REALTEK_REF="\(.......\).*"/\1/p' "$ROOT/scripts/build-nic-drivers.sh")"
}

# The aarch64 std, from rustup when the toolchain lacks it (#84; the build
# template gets it with stormcentral#604, and then this does nothing).
aarch64_target() {
    local t=aarch64-unknown-uefi
    [[ -d "$(rustc --print sysroot)/lib/rustlib/$t" ]] && return
    command -v rustup >/dev/null || die "no $t std and no rustup to add it (stormcentral#604)"
    say "adding the $t std with rustup (until stormcentral#604)"
    rustup target add "$t" >/dev/null
}

# The medium just built as an ISO, as a GPT + FAT32 stick (#185). ARGS are the
# ISO's, with no --iso, --tree or --output.
usb_image() {
    "$ROOT/scripts/build-boot-agent.sh" "$@" --size 64 --fat 32 --output "$OUT/boot/$GOLDEN-usb.img"
}

# A disk golden holds the image and nothing else.
only_the_image() {
    local extra
    extra=$(cd "$OUT" && find . -type f ! -path "./boot/$GOLDEN.img" | sed 's|^\./||')
    [[ -z "$extra" ]] || die "a disk golden holds only boot/$GOLDEN.img; also found: $extra"
}

case "$GOLDEN" in
nic-drivers)
    die "nic-drivers is retired (#201): every medium carries its own drivers; scripts/build-nic-drivers.sh builds them"
    ;;
stormbootx)
    say "building stormbootx and tcp4probe for x86_64-unknown-uefi"
    ( cd "$ROOT" && scripts/cargo-repro.sh build --locked --release --target x86_64-unknown-uefi )
    REL="${CARGO_TARGET_DIR:-$ROOT/target}/x86_64-unknown-uefi/release"
    mkdir -p "$OUT/bin" "$OUT/boot"
    cp "$REL/stormbootx.efi" "$REL/stormbootx-launch.efi" "$REL/tcp4probe.efi" "$OUT/bin/"

    # No NIC drivers on this medium (#52): the firmware's own bind every NIC.
    [[ -z "$DRIVERS" ]] || say "ignoring --drivers $DRIVERS: the fw medium carries no NIC drivers (#52)"

    # The portal and the PTR fallback are forge's network, like the compiled
    # defaults. Which image a machine boots is its boothost on the engine,
    # never the media, so one golden boots every machine, and it names no
    # fallback namespace either (#36): no claim, no attach.
    agent=(--binary "$OUT/bin/stormbootx.efi" --dns 192.168.31.252 --no-fallback --syslog "$SYSLOG_TARGET" --hold "$HOLD" --media fw
           --update "$(update_url stormbootx)")
    "$ROOT/scripts/build-boot-agent.sh" --iso "${agent[@]}" --output "$OUT/boot/stormbootx.iso"
    "$ROOT/scripts/build-boot-agent.sh" "${agent[@]}" --tree "$OUT/media" --output "$OUT/boot/stormbootx.img"
    usb_image "${agent[@]}"
    media_files
    "$ROOT/scripts/build-boot-agent.sh" --iso --probe --binary "$OUT/bin/tcp4probe.efi" \
        --output "$OUT/boot/tcp4probe.iso"
    [[ ! -e "$OUT/media/stormboot/drivers" ]] || die "NIC drivers reached the fw medium"
    seal "drivers  = none (the firmware's own, #52)"
    ;;
stormbootx-rustnic)
    [[ -z "$DRIVERS" ]] || die "$GOLDEN builds its own drivers from the commit's pins; no --drivers"
    say "building stormbootx for x86_64-unknown-uefi"
    ( cd "$ROOT" && scripts/cargo-repro.sh build --locked --release --target x86_64-unknown-uefi --bin stormbootx --bin stormbootx-launch )
    REL="${CARGO_TARGET_DIR:-$ROOT/target}/x86_64-unknown-uefi/release"
    mkdir -p "$OUT/bin" "$OUT/boot"
    cp "$REL/stormbootx.efi" "$REL/stormbootx-launch.efi" "$OUT/bin/"

    # stormnic-ixgbe for the Intel 10G, stormnic-mlx4 for the ConnectX-3
    # (#34), stormnic-virtio for VMs, taking their NICs from OVMF's
    # VirtioNetDxe (#108), stormnic-e1000e for an Intel 1G nothing else drives
    # (#70; never taken from the firmware), stormnic-igb likewise for an Intel
    # igb (#69), and no iPXE at all (#91).
    rustnic_drivers
    agent=(--binary "$OUT/bin/stormbootx.efi" --drivers "$WORK/media-drivers"
           --dns 192.168.31.252 --no-fallback --syslog "$SYSLOG_TARGET" --hold "$HOLD" --media "$RUSTNIC_LABEL"
           --update "$(update_url stormbootx-rustnic)")
    "$ROOT/scripts/build-boot-agent.sh" --iso "${agent[@]}" --tree "$OUT/media" \
        --output "$OUT/boot/stormbootx-rustnic.iso"
    usb_image "${agent[@]}"
    media_files
    seal "drivers  = $(cd "$WORK/media-drivers" && ls *.efi | tr '\n' ' ')(built here)
stormnic = $(cat "$WORK/drivers/STORMNIC-SOURCE.txt")"
    ;;
stormbootx-mlx5test)
    [[ -z "$DRIVERS" ]] || die "$GOLDEN builds its own drivers from the commit's pins; no --drivers"
    say "building stormbootx for x86_64-unknown-uefi"
    ( cd "$ROOT" && scripts/cargo-repro.sh build --locked --release --target x86_64-unknown-uefi --bin stormbootx --bin stormbootx-launch )
    REL="${CARGO_TARGET_DIR:-$ROOT/target}/x86_64-unknown-uefi/release"
    mkdir -p "$OUT/bin" "$OUT/boot"
    cp "$REL/stormbootx.efi" "$REL/stormbootx-launch.efi" "$OUT/bin/"
    rustnic_drivers
    # No --update: a test medium never takes a promotion, or is one.
    agent=(--binary "$OUT/bin/stormbootx.efi" --drivers "$WORK/media-drivers"
           --nic-verbose --dns 192.168.31.252 --no-fallback --syslog "$SYSLOG_TARGET" --hold "$HOLD"
           --media "$RUSTNIC_LABEL")
    "$ROOT/scripts/build-boot-agent.sh" --iso "${agent[@]}" --tree "$OUT/media" --output "$OUT/boot/$GOLDEN.iso"
    usb_image "${agent[@]}"
    media_files
    grep -qx 'nic_verbose = true' "$OUT/media/stormboot/stormboot.conf" || die "$GOLDEN is not verbose"
    ! grep -q '^update' "$OUT/media/stormboot/stormboot.conf" || die "$GOLDEN names an update"
    seal "drivers  = $(cd "$WORK/media-drivers" && ls *.efi | tr '\n' ' ')(built here)
stormnic = $(cat "$WORK/drivers/STORMNIC-SOURCE.txt")"
    ;;
stormbootx-disk|stormbootx-rustnic-disk)
    [[ -z "$DRIVERS" ]] || die "$GOLDEN takes no --drivers"
    say "building stormbootx for x86_64-unknown-uefi"
    ( cd "$ROOT" && scripts/cargo-repro.sh build --locked --release --target x86_64-unknown-uefi --bin stormbootx --bin stormbootx-launch )
    REL="${CARGO_TARGET_DIR:-$ROOT/target}/x86_64-unknown-uefi/release"
    cp "$REL/stormbootx.efi" "$REL/stormbootx-launch.efi" "$WORK/"
    mkdir -p "$OUT/boot"
    # The same medium as the family's ISO, on a writable stick.
    disk=(--binary "$WORK/stormbootx.efi" --dns 192.168.31.252 --no-fallback --syslog "$SYSLOG_TARGET" --hold "$HOLD" --size 64)
    if [[ $GOLDEN == stormbootx-disk ]]; then
        disk+=(--media fw --update "$(update_url stormbootx)")
        note="drivers  = none (the firmware's own, #52)"
    else
        rustnic_drivers
        disk+=(--drivers "$WORK/media-drivers" --media "$RUSTNIC_LABEL"
               --update "$(update_url stormbootx-rustnic)")
        note="drivers  = $(cd "$WORK/media-drivers" && ls *.efi | tr '\n' ' ')(built here)
stormnic = $(cat "$WORK/drivers/STORMNIC-SOURCE.txt")"
    fi
    "$ROOT/scripts/build-boot-agent.sh" "${disk[@]}" --output "$OUT/boot/$GOLDEN.img"
    only_the_image
    seal "$note
image    = boot/$GOLDEN.img (GPT, 64 MiB FAT ESP at 512-byte sectors; dd it whole onto a stick)"
    ;;
stormbootx-arm64)
    [[ -z "$DRIVERS" ]] || die "$GOLDEN builds its own driver (stormnic-realtek, aarch64); no --drivers"
    aarch64_target
    arm64_drivers
    say "building stormbootx for aarch64-unknown-uefi"
    ( cd "$ROOT" && scripts/cargo-repro.sh build --locked --release --target aarch64-unknown-uefi --bin stormbootx --bin stormbootx-launch )
    REL="${CARGO_TARGET_DIR:-$ROOT/target}/aarch64-unknown-uefi/release"
    mkdir -p "$OUT/bin" "$OUT/boot"
    cp "$REL/stormbootx.efi" "$REL/stormbootx-launch.efi" "$OUT/bin/"
    agent=(--arch arm64 --binary "$OUT/bin/stormbootx.efi" --dns 192.168.31.252 --no-fallback
           --syslog "$SYSLOG_TARGET" --hold "$HOLD" --drivers "$WORK/media-drivers" --media "$ARM64_LABEL"
           --update "$(update_url stormbootx-arm64)")
    "$ROOT/scripts/build-boot-agent.sh" --iso "${agent[@]}" --tree "$OUT/media" \
        --output "$OUT/boot/stormbootx-arm64.iso"
    usb_image "${agent[@]}"
    media_files
    [[ -f "$OUT/media/EFI/BOOT/BOOTAA64.EFI" && ! -e "$OUT/media/EFI/BOOT/BOOTX64.EFI" ]] \
        || die "the arm64 medium must carry BOOTAA64.EFI and no BOOTX64.EFI"
    [[ "$(cd "$OUT/media/stormboot/drivers" && ls *.efi)" == stormnic-realtek.efi ]] \
        || die "the arm64 medium must carry stormnic-realtek.efi and no other driver"
    ! grep -q '^prefer_media_drivers' "$OUT/media/stormboot/stormboot.conf" \
        || die "the arm64 medium writes prefer_media_drivers (ignored since #202)"
    seal "arch     = arm64 (aarch64-unknown-uefi, \\EFI\\BOOT\\BOOTAA64.EFI)
drivers  = stormnic-realtek.efi (aarch64, built here)
stormnic = $(cat "$WORK/drivers/STORMNIC-SOURCE.txt")"
    ;;
stormbootx-arm64-disk)
    [[ -z "$DRIVERS" ]] || die "$GOLDEN builds its own driver (stormnic-realtek, aarch64); no --drivers"
    aarch64_target
    arm64_drivers
    say "building stormbootx for aarch64-unknown-uefi"
    ( cd "$ROOT" && scripts/cargo-repro.sh build --locked --release --target aarch64-unknown-uefi --bin stormbootx --bin stormbootx-launch )
    REL="${CARGO_TARGET_DIR:-$ROOT/target}/aarch64-unknown-uefi/release"
    cp "$REL/stormbootx.efi" "$REL/stormbootx-launch.efi" "$WORK/"
    mkdir -p "$OUT/boot"
    # The arm64 medium on a writable stick: the same files as its ISO.
    "$ROOT/scripts/build-boot-agent.sh" --arch arm64 --binary "$WORK/stormbootx.efi" \
        --dns 192.168.31.252 --no-fallback --syslog "$SYSLOG_TARGET" --hold "$HOLD" --size 64 \
        --drivers "$WORK/media-drivers" --media "$ARM64_LABEL" --update "$(update_url stormbootx-arm64)" \
        --output "$OUT/boot/$GOLDEN.img"
    only_the_image
    seal "arch     = arm64 (aarch64-unknown-uefi, \\EFI\\BOOT\\BOOTAA64.EFI)
drivers  = stormnic-realtek.efi (aarch64, built here)
stormnic = $(cat "$WORK/drivers/STORMNIC-SOURCE.txt")
image    = boot/$GOLDEN.img (GPT, 64 MiB FAT ESP at 512-byte sectors; dd it whole onto a stick)"
    ;;
stormbootx-stick)
    [[ -z "$DRIVERS" ]] || die "$GOLDEN takes no --drivers"
    mkdir -p "$OUT/bin"
    # x86_64 as bin/stormbootx-stick (#151); arm64 as bin/stormbootx-stick-arm64
    # (#172), for arm64 nodes' BOOTAA64.EFI sticks, linked with rust-lld (no
    # C cross toolchain: the crate is pure Rust and musl's crt is Rust's own).
    for t in x86_64-unknown-linux-musl aarch64-unknown-linux-musl; do
        if [[ ! -d "$(rustc --print sysroot)/lib/rustlib/$t" ]]; then
            command -v rustup >/dev/null || die "no $t std and no rustup to add it"
            rustup target add "$t" >/dev/null
        fi
        say "building stormbootx-stick for $t"
        ( cd "$ROOT" && CARGO_TARGET_AARCH64_UNKNOWN_LINUX_MUSL_LINKER=rust-lld \
            scripts/cargo-repro.sh build --locked --release -p stormbootx-stick --target "$t" )
        name=stormbootx-stick; [[ $t == aarch64-* ]] && name=stormbootx-stick-arm64
        cp "${CARGO_TARGET_DIR:-$ROOT/target}/$t/release/stormbootx-stick" "$OUT/bin/$name"
    done
    file "$OUT/bin/stormbootx-stick-arm64" | grep -qE 'ARM aarch64.*static(ally|-pie) linked' \
        || die "bin/stormbootx-stick-arm64 is not a static aarch64 binary: $(file -b "$OUT/bin/stormbootx-stick-arm64")"
    seal "target   = x86_64-unknown-linux-musl (bin/stormbootx-stick), aarch64-unknown-linux-musl (bin/stormbootx-stick-arm64); static
keys     = the medium's RELEASE_KEYS (src/manifest.rs)"
    ;;
*)
    die "no golden $GOLDEN (stormbootx, stormbootx-rustnic, stormbootx-disk, stormbootx-rustnic-disk, stormbootx-arm64, stormbootx-arm64-disk, stormbootx-mlx5test or stormbootx-stick)"
    ;;
esac
