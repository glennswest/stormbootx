#!/bin/bash
# Build the Rust NIC UEFI drivers stormbootx loads from the rustnic media
# (#26, #29, #34, #75).
#
# Some platforms carry no UEFI driver for their own NICs: the Supermicro X9
# blades (server1-8), an Intel 10G with a legacy `IBA XE` option ROM and a
# ConnectX-3 with legacy `FlexBoot`. With no EFI_SIMPLE_NETWORK stormbootx has
# nothing to run its TCP/IP on (#56). These drivers provide that SNP:
#
#   ixgbe -> stormnic-ixgbe.efi   Intel 82599 / X540 / X552 10G
#   mlx4  -> stormnic-mlx4.efi    Mellanox ConnectX-3
#   virtio -> stormnic-virtio.efi virtio-net (VMs: pve, OVMF), bound only
#                                 with `prefer_media_drivers = virtio` (#108)
#   mlx5  -> stormnic-mlx5.efi    Mellanox ConnectX-4 and later, BlueField
#                                 (#73, #299); in the
#                                 default set since it passed on metal
#                                 (stormnic-mlx5#1: C2NR0Q2, forge1)
#   e1000e -> stormnic-e1000e.efi Intel 82574L, 82579, I217/I218/I219 (#70);
#                                 binds a NIC nothing else drives, and takes one
#                                 only with `prefer_media_drivers = e1000e`
#   igb   -> stormnic-igb.efi     Intel 82575/82576/82580, I350/I354, I210/I211
#                                 (#69); binds a NIC nothing else drives, and
#                                 there is no key to take one
#   realtek -> stormnic-realtek.efi Realtek RTL8125/RTL8126 2.5/5 GbE (#172,
#                                 the Orion O6N); the one driver built for
#                                 aarch64 too, and the arm64 media's only one
#
# No iPXE (owner on #81, 2026-10-02: "I dont want the ipxe code. Move to
# ours."; #91). A machine whose firmware has its own NIC driver boots the
# stormbootx (fw) medium, which carries no drivers at all (#52).
#
#   scripts/build-nic-drivers.sh [OUTDIR]     (default tmp/drivers in the checkout)
#   scripts/build-boot-agent.sh --iso --drivers tmp/drivers
#
# STORMNIC_DRIVERS (default "ixgbe mlx4 virtio e1000e igb mlx5") picks which are built;
# `realtek` is out of the default set, so no x86 medium carries it until one
# names it. STORMNIC_TARGET (default x86_64-unknown-uefi) is the target; with
# aarch64-unknown-uefi only `realtek` may be asked for (#172). What ships is
# inside each rustnic medium (deploy/build-golden.sh); there is no
# nic-drivers golden of the drivers alone (#201).
#
# Runs ON the build box (dev.g8.lo); needs git and cargo with the
# x86_64-unknown-uefi target (aarch64-unknown-uefi for STORMNIC_TARGET).
set -euo pipefail

say() { printf '==> %s\n' "$*"; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }

# Each driver from a pinned commit of its own repo, bumped deliberately in its
# own commit: a driver on boot media changes only when someone changes its pin.
STORMNIC_IXGBE_REPO="https://github.com/glennswest/stormnic-ixgbe.git"
# 4b4813d (#192): jumbo frames (stormnic-ixgbe#33): the SNP reports
# MaxPacketSize 9000, Rings::start sets MAXFRS.MFS 9022 and HLREG0.JUMBOEN,
# and the RX/TX buffers are 9 KB (DMA region 145 pages, was 33), so a g16
# lease offering DHCP option 26 runs the 82599 at 9000 (#165). Also the uefi
# crate's log capped at WARN (INFO when verbose, stormnic-ixgbe#8).
# 728b328 (#101): a quiet console by default (stormnic-ixgbe#22): one line per
# bound NIC (MAC, link speed or `link down after N ms (LINKS, AUTOC, AUTOC2,
# ESDP)`, SNP installed) plus warnings, and the full trace only when the
# volatile `StormnicVerbose` variable is set (stormbootx#102, open);
# link-down diagnostics (stormnic-ixgbe#26); X540/X552/X550/X553 Start says
# "verified in simulation only" (stormnic-ixgbe#17, #23); the DMA check
# listens 3 s for a received frame only when verbose (stormnic-ixgbe#24), so
# a linked boot is 3 s faster. Nothing else changes for the
# 82599 blades.
# 563ea8d: the 82599 MAC reset's EEMNGCTL.CFG_DONE0 wait is logged, not fatal
# (stormnic-ixgbe#21). On server3 (X9SRD-F, 8086:1557) CFG_DONE0 never set
# (EEMNGCTL 0x80000196) and Start failed; EEC.AUTO_RD and EE_PRES already
# confirm the NVM load, so Start continues (#65).
# 8ea722a: Start on AMI Aptio 4 (stormnic-ixgbe#19). PciIo attribute
# Get/Supported failures are no longer fatal; Enable asks only for supported
# bits, then each bit alone; if Memory Space or Bus Master Enable is still
# clear, both are set by a config write to the command register. server3
# (X9SRD-F) refused the attributes with UNSUPPORTED (#63).
# On top of 0dd4267's SNP on a child handle (#4), 2afd319's rings (#3),
# 9476135's PHY and link code (#13, 25 device IDs) and 884cf18's bring-up
# (#2); builds --locked (#47, #48, #51, #63, #65).
# 02fcc5d (#211, stormnic-ixgbe#35; supersedes #194, it carries 232790c): the
# stormnic port contract (#202): one line per port, driver, PCI address, MAC,
# media, speed, the IEEE standard FEC (none at 10G) and link; a port with no
# link is a `link DOWN: error: …` line. DEVICES unchanged. On top of:
STORMNIC_IXGBE_REF="02fcc5da9f26dd8a3802d0767456e7231dda239f"
STORMNIC_MLX4_REPO="https://github.com/glennswest/stormnic-mlx4.git"
# f3d3bc2 (v0.2.8, #195): a ConnectX-3 whose PCI I/O GetLocation fails is
# driven with `?` as its location, the failure printed (stormnic-mlx4#7), and
# Start prints a failed PCI ID read. v0.2.7 (e961b52): the quiet console's one
# line per port really is one (the link coming up during the bring-up wait is
# trace only, stormnic-mlx4#16). v0.2.6: a byte-reproducible image
# (stormnic-mlx4#13). On top of
# 04e7d2c (v0.2.5, #104): a quiet console (stormnic-mlx4#16), one line per
# port (MAC, link up 10G XFI or no link, SNP installed) plus every warning and
# error, the last 16 trace lines replayed ahead of a failure, and the full
# trace only when the volatile `StormnicVerbose` variable is set (stormbootx
# #102, open). v0.2.4 (32083cd): after the link wait and at every link-down,
# each port's module EEPROM through MAD_IFC, its PTYS link-mode masks (one
# read-only ACCESS_REG query) and whether the card offers a forced speed
# (firmware 2.30.8000 does not); nothing new is written (stormnic-mlx4#17).
# 0e50017 (v0.2.3, #66): v0.2.2's link diagnostics (speed, autoneg and
# module from QUERY_PORT at the 5 s link wait and on every link change,
# stormnic-mlx4#15) and a log line for the first own frame the adapter
# loops back (spec §7 item 14, stormnic-mlx4#21). On top of
# cf37f8b (v0.2.1): the UAR's PCI I/O BarIndex is found through
# GetBarAttributes (stormnic-mlx4#15). AMI Aptio 4 numbers BARs, not BAR
# registers, so the hard-coded BarIndex 2 was refused and every doorbell write
# failed UNSUPPORTED (server3); VPI ports are driven as Ethernet. On top of
# 4c2d318's (v0.2.0) SNP on a child handle per Ethernet port with a MAC device
# path (#4): Start keeps the ConnectX-3 (~1.5 s per NIC plus up to 5 s for
# link), no #3 broadcast self-test (cef8dc5 is the pin that checks #1-#3), and
# ExitBootServices stops the device's DMA. Builds --locked (#34, #50, #64).
# 398a1a4 (v0.3.0, #208, stormnic-mlx4#31): the stormnic port contract
# (#202): the driver brings each port up itself and prints one line per port,
# driver, PCI address, MAC, media, speed, FEC and link; a port with no link is
# an `ERROR: … LINK DOWN …` line. ConnectX-3 runs no IEEE FEC at 1G/10G/40G,
# so the FEC is `none` and nothing is written. Its DEVICES are unchanged
# (1003, 1007).
# f801f0c (v0.3.1, #208, stormnic-mlx4#34, P0): a port's child handle is no
# longer freed while its device path is still installed. The same IDs.
STORMNIC_MLX4_REF="f801f0cdcede380e0ca1b175340e9773c8a5fe9e"
STORMNIC_VIRTIO_REPO="https://github.com/glennswest/stormnic-virtio.git"
# 1a04808 (v0.1.0, #75): virtio-net (virtio 1.x PCI, 1af4:1041 and the
# transitional 1af4:1000), verified under OVMF and on pve (stormnic-virtio#1).
# It holds PciIo BY_DRIVER | EXCLUSIVE, so a NIC's iPXE option ROM can't
# force it off, and like the others declines a function already held. Every
# OVMF's VirtioNetDxe holds the NIC before the media drivers load, so it binds
# only where the media says `prefer_media_drivers = virtio` (#108).
# 2dcafd3 (v0.2.0, #210, stormnic-virtio#5): the stormnic port contract: one
# line per port, `media virtual`, speed from VIRTIO_NET_F_SPEED_DUPLEX or
# `unknown`, `FEC none`, link; the same IDs and take-over. Since #202 it takes
# its NICs from OVMF's VirtioNetDxe unasked (our drivers only).
# d719f47 (v0.2.2, #228, stormnic-virtio#7/#8, P0 finding b0a545cc9c24): a
# NIC that would not reset keeps bus mastering off on Stop, on a failed
# Start, and at ExitBootServices (cleared by a config write). The same IDs.
STORMNIC_VIRTIO_REF="d719f47a556e9494794f87ca2fa90d2908d9e09b"
STORMNIC_MLX5_REPO="https://github.com/glennswest/stormnic-mlx5.git"
# 66de545 (#131, #73): the ConnectX-4/4 Lx/5/6 driver, reproducible and
# --locked, not yet seen on a card (stormnic-mlx5#1) and so out of the
# default set; build-golden.sh's rustnic media named it (#202). In the default
# set since #73 (2026-11-14): on 9d86045 C2NR0Q2 and forge1 both took their
# ConnectX-4 Lx from FlexBoot, ran RS on 25GBASE-SR, leased, attached and
# started the bootloader (stormnic-mlx5#1, closed); d11b572 adds only the
# link-down diagnosis.
# 09b0615 (#212, stormnic-mlx5#8): the stormnic port contract: the IEEE
# standard FEC for the media/speed set at bind (PPLM read-modify-write; 25G
# RS), one line per port (driver, PCI address, MAC, media, speed, module, FEC,
# link), no configuration. The same IDs. Since #202 it takes its NICs from
# FlexBoot unasked (our drivers only).
# 32ddb3f (#215, stormnic-mlx5#8): `fec_mode_active` decoded as the adb's
# bitmask (09b0615 read it as an enum and printed `FEC FAILED: … but the link
# runs other` on a port with link, C2NR0Q2/forge1), and a FEC FAILED line
# carries the raw PPLM values. The same IDs. The receive path
# (stormnic-mlx5#1) is not in it.
# 9d86045 (#216, stormnic-mlx5#12): `Receive` and `WaitForPacket` drain the
# EQ and CQs themselves; before, only `GetStatus` did, which stormbootx calls
# just before a transmit, so each DHCP OFFER reached smoltcp after the next
# DISCOVER's new xid and no lease was taken (C2NR0Q2, forge1). Contains
# 32ddb3f. The same IDs.
# d11b572 (#218, stormnic-mlx5#13): under a port with no link once bring-up
# is done, the card's own account of why, one indented line per register
# group (PDDR troubleshooting/operation/last link-down/module monitors and
# latched flags, PTYS, PAOS, PPLM raw, PMLP), all read-only ACCESS_REG
# queries. A linked port stays one line. Contains 9d86045. The same IDs.
# 343c359 (#250): stormnic-mlx5#19: the SNP child published and withdrawn all
# or nothing, kept (never freed) while a consumer holds its SNP, a failed
# BY_CHILD_CONTROLLER open fails Start, the ExitBootServices event made
# before the child, WaitForPacket's notify reads the receive CQ only (no
# firmware command in a notify); #18: MANAGE_PAGES pages kept, not freed,
# when the command times out; #22: Cmdq/Eth DMA buffers all or none,
# optional register reads refused quietly, the FEC judged after the link
# wait at the running speed; #21: the PPLM 25G and 50G FEC admins set as a
# pair. The same IDs. Driver sha256 c84ea2f0… (its repro-check). Not yet on
# a card: a rustnic boot of C2NR0Q2 or forge1 leasing over mlx5 is the proof.
# 4c770f9 (#292, stormnic-mlx5#15): ExitBootServices bounded: each command
# waits at most 1 s (was 60 s, per command and function) by the CPU's
# time-stamp counter, no DISABLE_HCA after an acknowledged panic
# TEARDOWN_HCA, Bus Master off by a config write. The likely cause, not
# proven, of C2NR0Q2's 2 silent minutes in ExitBootServices
# (stormkernel#1167). The same IDs. Driver sha256 7376b398… (its
# repro-check). Not yet on a card: a C2NR0Q2 boot is the proof.
# 6d762b4 (#299, stormnic-mlx5#7, #9): jumbo frames: the SNP reports
# MaxPacketSize up to 9000, what the port and the vport pass (PMTU and the
# vport's MTU raised at bind; a refusal leaves what they had), so a g16 lease
# offering DHCP option 26 runs at 9000 (#165); the port line ends `SNP
# installed, MTU 9000`. Nine more IDs: ConnectX-7 to 10 (1021, 1023, 1025,
# 1027, 2101) and BlueField 1 to 4 (a2d2, a2d6, a2dc, a2df), none of them
# ever run with this driver; MLX5_TAKE_OVER carries them. Driver sha256
# 105999f7… (its repro-check). Not yet on a card.
STORMNIC_MLX5_REF="6d762b4f180c5f8a1fd05e4896dfef1bf2ccb601"
STORMNIC_E1000E_REPO="https://github.com/glennswest/stormnic-e1000e.git"
# d0bc5ec (v0.1.0, #70, stormnic-e1000e#1): SNP for the 82574L and the PCH
# 82579/I217/I218/I219, 67 device IDs listed from pci.ids 2026.11.06
# (src/ids.rs). Holds PciIo BY_DRIVER | EXCLUSIVE and declines a function
# another driver holds, one console line per NIC, quiesced at every exit and
# at ExitBootServices. Verified on QEMU's e1000e (8086:10d3) under OVMF, alone
# and taken from iPXE's ROM; the PCH parts in simulation only (their line says
# so), and Linux's I219 work-arounds (ULP exit, ring flush) are not done.
# Intel's UNDI (or iPXE's ROM) holds these NICs on most machines, so on the
# media it drives only a NIC nothing else does, unless the media says
# `prefer_media_drivers = e1000e`; no golden says it.
# bd67192 (v0.2.0 50829cb plus a README line, #207, stormnic-e1000e#5): the
# stormnic port contract: one line per port with media, speed, `FEC none`
# and link; a port with no link is a `link DOWN: error: …` line. The same 67
# IDs. Since #202 it takes its NICs from UNDI or iPXE unasked.
# 976f0d5 (#227, stormnic-e1000e#9, P0 findings 91bea4b60989 and the
# quiesce one): no MAC reset while bus-master activity has not drained
# (`MasterTimeout` before CTRL.RST), and bus mastering stays off after a
# failed quiesce. Still v0.2.0 by its version line. The same 67 IDs.
STORMNIC_E1000E_REF="976f0d52a26f5c0757c25d2c3c5a9fe668217e04"
STORMNIC_IGB_REPO="https://github.com/glennswest/stormnic-igb.git"
# 80c9ea5 (v0.1.0, #69, stormnic-igb#1): SNP for 36 igb PF IDs (82575, 82576,
# 82580, I350, I354, I210, I211). Declines a function another driver holds
# BY_DRIVER, one console line per NIC. Verified on QEMU's igb (82576,
# 8086:10c9) under OVMF; never on igb silicon (none in the lab), so it drives
# only an igb nothing else does: there is no `prefer_media_drivers = igb`.
# 6990341 (v0.2.0, #209, stormnic-igb#5): the stormnic port contract: one line
# per port, `… port 0: MAC …, media copper, speed 1000 Mb/s full duplex, FEC
# none, link UP`; no link is a `link DOWN: error: …` line. The same 36 IDs.
STORMNIC_IGB_REF="699034193728829e3e6d6c4be29b94793e960ea8"
STORMNIC_REALTEK_REPO="https://github.com/glennswest/stormnic-realtek.git"
# ec56f90 (v0.2.0, tag v0.2.0 resolves to it; #172, stormnic-realtek#2/#5):
# SNP for 10ec:8125, 8126, 3000 and 5000 (RTL8125A/B/D, RTL8126A by TXCFG
# HWREV), for x86_64 and aarch64. Declines a function another driver holds
# (since #202 stormbootx takes its NICs from the firmware's unasked), flow
# control off unless `StormnicRealtekPause` is set, quiesced at
# ExitBootServices in every SNP state and on every Start failure, Shutdown and
# Stop; the stormnic port contract's per-port line (media, speed, FEC none or
# LDPC for BASE-T, link; `error:` with no link). Verified against a simulated
# chip and by its check-driver.sh for both targets; not yet on an O6N
# (stormnic-realtek#2's last step).
STORMNIC_REALTEK_REF="ec56f903b4e122c371d7aaf11048fbea263aa146"
STORMNIC_TARGET="${STORMNIC_TARGET:-x86_64-unknown-uefi}"
case $STORMNIC_TARGET in
    x86_64-unknown-uefi) PE_MACHINE=34404 ;;  # 0x8664
    aarch64-unknown-uefi) PE_MACHINE=43620 ;; # 0xaa64
    *) die "STORMNIC_TARGET: x86_64-unknown-uefi or aarch64-unknown-uefi, not '$STORMNIC_TARGET'" ;;
esac
read -r -a STORMNIC_DRIVERS <<< "${STORMNIC_DRIVERS:-ixgbe mlx4 virtio e1000e igb mlx5}"
for d in "${STORMNIC_DRIVERS[@]}"; do
    [[ "$d" == ixgbe || "$d" == mlx4 || "$d" == virtio || "$d" == mlx5 || "$d" == e1000e || "$d" == igb || "$d" == realtek ]] \
        || die "STORMNIC_DRIVERS: no Rust driver '$d' (ixgbe, mlx4, virtio, mlx5, e1000e, igb, realtek)"
    [[ $STORMNIC_TARGET == x86_64-unknown-uefi || $d == realtek ]] \
        || die "STORMNIC_DRIVERS: $d is built for x86_64-unknown-uefi only; for $STORMNIC_TARGET only realtek"
done
wanted() { local d; for d in "${STORMNIC_DRIVERS[@]}"; do [[ "$d" == "$1" ]] && return 0; done; return 1; }
OUTDIR="${1:-$(cd "$(dirname "$0")/.." && pwd)/tmp/drivers}"

for tool in git cargo; do
    command -v "$tool" >/dev/null || die "$tool not installed on the build host"
done

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$OUTDIR"

# The Rust drivers: stormnic-ixgbe for the blades' Intel 10G (#29),
# stormnic-mlx4 for their ConnectX-3 (#34), stormnic-virtio for VMs (#75).
# PE Subsystem of an image; 11 is an EFI boot-service driver, 10 an application.
pe_subsystem() {
    local f=$1 pe
    pe=$(od -An -tu4 -j 60 -N4 "$f" | tr -d ' ')
    od -An -tu2 -j $((pe + 4 + 20 + 68)) -N2 "$f" | tr -d ' '
}
# PE COFF Machine of an image: 34404 (0x8664) x86_64, 43620 (0xaa64) aarch64.
pe_machine() {
    local f=$1 pe
    pe=$(od -An -tu4 -j 60 -N4 "$f" | tr -d ' ')
    od -An -tu2 -j $((pe + 4)) -N2 "$f" | tr -d ' '
}
build_stormnic() {
    local name=$1 repo=$2 ref=$3 short=$4 lock sub efi
    if ! wanted "$short"; then
        say "$name: not built (not in STORMNIC_DRIVERS)"
        return
    fi
    say "$name $ref"
    git -C "$WORK" init -q "$name"
    git -C "$WORK/$name" fetch -q --depth 1 "$repo" "$ref"
    git -C "$WORK/$name" checkout -q FETCH_HEAD
    lock=--locked; [[ -f "$WORK/$name/Cargo.lock" ]] || { lock=""; say "  $name has no Cargo.lock: built unlocked"; }
    # shellcheck disable=SC2086
    # The same bytes from every build (#130, as stormbootx's own since #53):
    # the checkout, target dir and CARGO_HOME remapped out of panic strings,
    # and lld-link's time stamp and PDB GUID off. RUSTFLAGS reaches only the
    # target with --target, never a build script; no driver sets rustflags.
    local chome="${CARGO_HOME:-$HOME/.cargo}"
    local flags="--remap-path-prefix=$chome=/cargo --remap-path-prefix=$WORK/$name=/$name"
    flags+=" --remap-path-prefix=$WORK/$name-target=/target -C link-arg=/Brepro -C link-arg=/DEBUG:NONE"
    ( cd "$WORK/$name" && CARGO_TARGET_DIR="$WORK/$name-target" RUSTFLAGS="$flags" \
        cargo build -q --release $lock --target "$STORMNIC_TARGET" ) \
        || die "$name did not build"
    efi="$WORK/$name-target/$STORMNIC_TARGET/release/$name.efi"
    [[ -f "$efi" ]] || die "no $name.efi at $efi"
    # stormbootx loads it with LoadImage/StartImage as a driver; an application
    # image would run and exit, leaving no binding behind.
    sub=$(pe_subsystem "$efi")
    [[ "$sub" == 11 ]] || die "$name.efi has PE subsystem $sub, not 11 (EFI boot-service driver)"
    [[ "$(pe_machine "$efi")" == "$PE_MACHINE" ]] || die "$name.efi has PE machine $(pe_machine "$efi"), not $PE_MACHINE ($STORMNIC_TARGET)"
    cp "$efi" "$OUTDIR/$name.efi"
    say "driver  $(du -h "$efi" | cut -f1)  $OUTDIR/$name.efi  (subsystem $sub, $STORMNIC_TARGET)"
    printf '%s %s %s%s\n' "$name" "$ref" "$(sha256sum "$efi" | cut -d' ' -f1)" "${lock:+ locked}" >> "$OUTDIR/STORMNIC-SOURCE.txt"
    case $short in
        e1000e) same_ids "$name" "$WORK/$name/src/ids.rs" 'device: 0x[0-9a-fA-F]{4}' E1000E_IDS ;;
        ixgbe) same_ids "$name" "$WORK/$name/src/ids.rs" 'device: 0x[0-9a-fA-F]{4}' IXGBE_IDS ;;
        igb) same_ids "$name" "$WORK/$name/src/ids.rs" 'n\(0x[0-9a-fA-F]{4}' IGB_IDS ;;
        mlx4) same_ids "$name" "$WORK/$name/src/main.rs" '^ *\(0x[0-9a-fA-F]{4}, "|\[\(0x[0-9a-fA-F]{4}, "|\), \(0x[0-9a-fA-F]{4}, "' MLX4_IDS ;;
        mlx5) same_ids "$name" "$WORK/$name/src/main.rs" '^ *\(0x[0-9a-fA-F]{4}, "' MLX5_TAKE_OVER ;;
        realtek) same_ids "$name" "$WORK/$name/src/ids.rs" 'device: 0x[0-9a-fA-F]{4}' REALTEK_IDS ;;
    esac
}
# stormbootx's take-over (src/drivers.rs, #202) takes the functions its lists
# name; each driver binds the ones its own list names. A pin that changes one
# must change the other (#70), so the build fails when they differ.
# same_ids NAME FILE PATTERN CONST: PATTERN finds each device id in FILE.
same_ids() {
    local name=$1 file=$2 pat=$3 const=$4 theirs ours
    theirs=$(grep -oE "$pat" "$file" | grep -oE '0x[0-9a-fA-F]{4}' | sed 's/0x//' | tr A-F a-f | LC_ALL=C sort -u)
    ours=$(sed -n "/^const $const/,/^\];/p" "$(dirname "$0")/../src/drivers.rs" \
        | grep -oE '0x(8086|15b3|10ec), 0x[0-9a-fA-F]{4}' | sed 's/.*0x//' | tr A-F a-f | LC_ALL=C sort -u)
    [[ -n "$theirs" && "$theirs" == "$ours" ]] || die "$name's device ids and src/drivers.rs $const differ:
$(diff <(printf '%s\n' "$theirs") <(printf '%s\n' "$ours") | grep '^[<>]')"
    say "  $name: $(wc -l <<< "$theirs") device IDs, the same as src/drivers.rs $const"
}
# An OUTDIR from before #91 may still hold iPXE; nothing here may carry it on.
rm -f "$OUTDIR/STORMNIC-SOURCE.txt" "$OUTDIR/IPXE-SOURCE.txt" "$OUTDIR"/ipxe-*.efi "$OUTDIR"/*.efi.off
build_stormnic stormnic-ixgbe "$STORMNIC_IXGBE_REPO" "$STORMNIC_IXGBE_REF" ixgbe
build_stormnic stormnic-mlx4 "$STORMNIC_MLX4_REPO" "$STORMNIC_MLX4_REF" mlx4
build_stormnic stormnic-virtio "$STORMNIC_VIRTIO_REPO" "$STORMNIC_VIRTIO_REF" virtio
build_stormnic stormnic-mlx5 "$STORMNIC_MLX5_REPO" "$STORMNIC_MLX5_REF" mlx5
build_stormnic stormnic-e1000e "$STORMNIC_E1000E_REPO" "$STORMNIC_E1000E_REF" e1000e
build_stormnic stormnic-igb "$STORMNIC_IGB_REPO" "$STORMNIC_IGB_REF" igb
build_stormnic stormnic-realtek "$STORMNIC_REALTEK_REPO" "$STORMNIC_REALTEK_REF" realtek
