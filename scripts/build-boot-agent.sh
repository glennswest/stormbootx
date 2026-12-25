#!/bin/bash
# Build the USB boot agent: a GPT image whose ESP holds stormbootx-launch as
# /EFI/BOOT/BOOTX64.EFI (BOOTAA64.EFI with --arch arm64, #84), stormbootx as
# /stormboot/stormbootx.efi, which the launcher starts (#229), and the config
# file that tells it where to attach.
#
# This is the whole first hop. No PXE, no DHCP boot options, no TFTP, no HTTP:
# firmware boots the removable-media path with no NVRAM entry, the agent reads
# the machine's service tag out of SMBIOS, attaches nvme-tcp:// and publishes
# the remote image as EFI_BLOCK_IO_PROTOCOL. There is no kernel on this stick.
#
#   dd if=<output> of=/dev/sdX bs=4M conv=fsync
#
# The stick names the portal — an appliance address — and nothing about which
# image to boot. That is a fleet decision living next to the images: the agent
# claims boothost/default by the machine's MAC (universal boot, #15), and the
# engine gives each machine its own clone, as mac-<hex> until it is named, or
# the image of the name the MAC is an alias of. Engines older than
# stormblock#200 are claimed by service tag. Moving a machine to another
# version is a PUT on its name; the stick never changes, and one stick boots
# every machine.
#
# --probe builds a diagnostic stick that boots tcp4probe instead of the agent.
#
# Runs ON the build box (dev.g8.lo). Output defaults to tmp/images in the
# checkout, which is on the build's own drive and deleted with it: nothing is
# kept on a build box. What ships is a golden (deploy/build-golden.sh, #21).
# Never /tmp, which on dev is a tmpfs sized at half of RAM.
set -euo pipefail

say() { printf '==> %s\n' "$*"; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }

PORTAL="192.168.31.203"                     # forge1 (forge.g16.lo since 2026-12-24; .202 is archived, #289)
PORT="4420"
NQN="nqn.2026-09.lo.g16:stormcos"
NSID="2"
API_PORT="9090"                              # engine API on the portal host
ESP_MIB="4"
FAT=""
OUTDIR="$(cd "$(dirname "$0")/.." && pwd)/tmp/images"
OUTPUT=""
BIN=""
PIN="no"
NOFALLBACK=""
PROBE="no"
ISO="no"
DRIVERS=""
DNS=""
NTP=""
SYSLOG=""
HOLD=""
COMMAND_KEY=""
MEDIA=""
RNG=""
ESP_READER=""
PREFER=""
NIC_VERBOSE=""
UPDATE=""
TREE=""
ARCH="x86_64"
LAUNCHER=""
NO_LAUNCHER=""

usage() {
    sed -n '2,20p' "$0" | sed 's/^# \?//'
    cat <<'USAGE'

Options:
  --pin            pin the target: portal, port, nqn, nsid and claim = no
  --api-port N     engine API port on the portal host (default 9090)
  --probe          boot tcp4probe instead of the agent (a diagnostic stick)
                   when one differs (#186); every golden says rs
                   (default|rs|fc|off|autoneg). Absent from a normal stick.
  --drivers DIR    lay DIR's files in \stormboot\drivers; stormbootx loads each
                   *.efi as a NIC driver (#26; scripts/build-nic-drivers.sh)
  --media LABEL    name this media on the console (`media : LABEL`), e.g.
                   normal, or rustnic ixgbe@02fcc5d mlx4@f801f0c virtio@d719f47 e1000e@976f0d5 igb@6990341 (#45, #34)
  --dns ADDR       DNS server for the PTR of the machine's own address, when
                   its DHCP reply names none or cannot be read (#26)
  --ntp SERVER     NTP server (host[:port], or off) when the lease names none
                   in option 42; default pool.ntp.org (#77)
  --syslog TARGET  a unicast syslog collector (host[:port], port 514 when
                   bare, or off) the boot's log goes to beside the stormcast
                   group 239.255.42.1:5514 (#162); `off` sends nothing
  --hold WHEN      how long a failed network boot stays up with its API (#167):
                   seconds, forever or off (the binary's default); the
                   goldens say 120
  --command-key HEX
                   an Ed25519 public key (64 hex digits) whose signed
                   commands this medium's stormbootx takes, beside
                   stormcentral's (#167; the laptop app writes its own)
  --portal ADDR    NVMe/TCP portal, with --pin (default 192.168.31.203)
  --engine ADDR    the portal and engine host, claim still on (tests/net-ovmf.sh)
  --nic-verbose    the stormnic drivers print their whole bring-up trace
                   (`nic_verbose = true`, #80); a debugging medium, never a
                   golden that ships (stormbootx-mlx5test is a test one, #131)
  --prefer-media-drivers FAMILIES
                   obsolete since #202 (every stormnic driver takes its NICs):
                   writes the key, which stormbootx names and ignores; for a
                   test of an older medium only
  --esp READER     who reads the attached ESP (#37): auto (default),
                   firmware or stormbootx (the bridge and its filesystem, #42;
                   tests/net-ovmf.sh)
  --rng FIRST      the first entropy source tried: firmware (default), cpu or
                   jitter (#56); the ones above it are skipped
  --update URL     where the medium updates itself from (#83):
                   http://host[:port]/path to a stormcentral boothelper, or off
  --tree DIR       also lay the ESP's files out in DIR (the golden's media/
                   tree, which stormcentral serves to a self-update)
  --port N         portal port (default 4420)
  --nqn NQN        subsystem NQN (default nqn.2026-09.lo.g16:stormcos)
  --nsid N         namespace (default 2)
  --no-fallback    no nqn/nsid: a claim that finds nothing falls straight
                   through to the local disk (`fallback = none`, #36; the goldens)
  --size MIB       ESP size (default 4; mkfs.fat picks FAT12/16 by size)
  --fat 32         a real FAT32 ESP on a GPT image (#185: the golden's -usb.img);
                   needs --size 34 or more, no --iso
  --arch ARCH      x86_64 (default) or arm64 (#84): the target built and the
                   removable-media name it is laid down as (BOOTX64.EFI or
                   BOOTAA64.EFI); a --binary must be built for it
  --binary PATH    prebuilt .efi (default: build it)
  --launcher PATH  prebuilt stormbootx-launch.efi (#229; default: the one
                   beside --binary, else build it)
  --no-launcher    stormbootx itself as the removable-media bootloader, the
                   layout before #229 (tests/update-boots.sh's migration)
  --output PATH    image path (default tmp/images/stormbootx.img in the checkout)
USAGE
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --pin)    PIN="yes"; shift ;;
        --probe)  PROBE="yes"; shift ;;
        --fec|--fec-pin) die "$1: removed (#202): the FEC is the NIC driver's, stormbootx sets none" ;;
        --iso)    ISO="yes"; shift ;;
        --drivers) DRIVERS="$2"; shift 2 ;;
        --dns)    DNS="$2"; shift 2 ;;
        --ntp)    NTP="$2"; shift 2 ;;
        --syslog) SYSLOG="$2"; shift 2 ;;
        --hold) HOLD="$2"; shift 2 ;;
        --command-key) COMMAND_KEY="$2"; shift 2 ;;
        --media)  MEDIA="$2"; shift 2 ;;
        --api-port) API_PORT="$2"; shift 2 ;;
        --portal) PORTAL="$2"; PIN="yes"; shift 2 ;;
        --engine) PORTAL="$2"; shift 2 ;;
        --rng)    RNG="$2"; shift 2 ;;
        --esp)    ESP_READER="$2"; shift 2 ;;
        --prefer-media-drivers) PREFER="$2"; shift 2 ;;
        --nic-verbose) NIC_VERBOSE=1; shift ;;
        --update) UPDATE="$2"; shift 2 ;;
        --tree)   TREE="$2"; shift 2 ;;
        --port)   PORT="$2"; shift 2 ;;
        --nqn)    NQN="$2"; shift 2 ;;
        --nsid)   NSID="$2"; shift 2 ;;
        --no-fallback) NOFALLBACK=1; shift ;;
        --size)   ESP_MIB="$2"; shift 2 ;;
        --fat)    FAT="$2"; shift 2 ;;
        --binary) BIN="$2"; shift 2 ;;
        --launcher) LAUNCHER="$2"; shift 2 ;;
        --no-launcher) NO_LAUNCHER=1; shift ;;
        --arch)   ARCH="$2"; shift 2 ;;
        --output) OUTPUT="$2"; shift 2 ;;
        -h|--help) usage; exit 0 ;;
        *) die "unknown argument: $1 (--help for usage)" ;;
    esac
done

# The UEFI removable-media name and the Rust target of each architecture.
case "$ARCH" in
    x86_64|x64)    ARCH=x86_64; EFI_NAME=BOOTX64.EFI;  TARGET=x86_64-unknown-uefi ;;
    arm64|aarch64) ARCH=arm64;  EFI_NAME=BOOTAA64.EFI; TARGET=aarch64-unknown-uefi ;;
    *) die "--arch: x86_64 or arm64" ;;
esac

[[ -z "$NOFALLBACK" || "$PIN" == "no" ]] || die "--no-fallback and --pin: a pinned stick's namespace is its only target"

# FAT32 is decided by the cluster count as well as the label: under 65,525
# clusters a reader may take it for FAT16 (stormcos#188: Aptio 4 misread a
# FAT32-labelled ESP of 16,384). At one sector a cluster, 34 MiB clears that.
if [[ -n "$FAT" ]]; then
    [[ "$FAT" == 32 ]] || die "--fat: only 32 (without it, mkfs.fat picks FAT12/16 by size)"
    [[ "$ISO" == "no" ]] || die "--fat 32 and --iso: the ISO's ESP stays FAT12 (#55)"
    (( ESP_MIB >= 34 )) || die "--fat 32 needs --size 34 or more: under that it is not a real FAT32"
fi

if [[ "$ISO" == "yes" ]]; then
    OUTPUT="${OUTPUT:-$OUTDIR/stormbootx.iso}"
else
    OUTPUT="${OUTPUT:-$OUTDIR/stormbootx.img}"
fi
case "$OUTPUT" in
    /tmp/*) die "refusing to write a disk image into /tmp (tmpfs = RAM); use $OUTDIR" ;;
esac

# The ISO wraps the same ESP as an El Torito UEFI boot image (xorriso); the raw
# .img lays it into a GPT partition (sfdisk). Only one of the two is needed.
NEED="sfdisk"
[[ "$ISO" == "yes" ]] && NEED="xorriso"
for tool in mkfs.fat mmd mcopy "$NEED"; do
    command -v "$tool" >/dev/null || die "$tool not installed on the build host"
done

ROOT="$(cd "$(dirname "$0")/.." && pwd)"

WANT="stormbootx"
[[ "$PROBE" == "yes" ]] && WANT="tcp4probe"

if [[ -z "$BIN" ]]; then
# Stamp the build so the console can name itself. Three different stale sticks
# in one machine produced three plausible-looking boot logs during bring-up, and
# nothing on screen said which binary was talking.
STORMBOOTX_BUILD="$(git -C "$(dirname "$0")/.." rev-parse --short HEAD 2>/dev/null || echo unknown)$(git -C "$(dirname "$0")/.." diff --quiet 2>/dev/null || echo -dirty)"
export STORMBOOTX_BUILD

    say "building $WANT for $TARGET"
    ( cd "$ROOT" && scripts/cargo-repro.sh build --locked --release --target "$TARGET" --bin "$WANT" )
    BIN="${CARGO_TARGET_DIR:-$ROOT/target}/$TARGET/release/$WANT.efi"
fi
[[ -f "$BIN" ]] || die "no $WANT.efi at $BIN"
# The launcher (#229): the removable-media bootloader, never rewritten,
# which starts \stormboot\stormbootx.efi (or what the boot record names).
# A probe stick boots tcp4probe itself.
if [[ "$PROBE" == "yes" || -n "$NO_LAUNCHER" ]]; then
    LAUNCHER=""
elif [[ -z "$LAUNCHER" ]]; then
    if [[ -f "$(dirname "$BIN")/stormbootx-launch.efi" ]]; then
        LAUNCHER="$(dirname "$BIN")/stormbootx-launch.efi"
    else
        say "building stormbootx-launch for $TARGET"
        ( cd "$ROOT" && scripts/cargo-repro.sh build --locked --release --target "$TARGET" --bin stormbootx-launch )
        LAUNCHER="${CARGO_TARGET_DIR:-$ROOT/target}/$TARGET/release/stormbootx-launch.efi"
    fi
fi
[[ -z "$LAUNCHER" || -f "$LAUNCHER" ]] || die "no stormbootx-launch.efi at $LAUNCHER"
if [[ -n "$DRIVERS" ]]; then
    compgen -G "$DRIVERS/*.efi" >/dev/null || die "no *.efi in $DRIVERS (run scripts/build-nic-drivers.sh)"
fi
# The PE machine field (COFF header at e_lfanew + 4): 0x8664 x86_64, 0xaa64
# arm64. A binary of the other architecture would be laid down under a name
# this firmware never starts.
# Each NIC driver too (#172): an x86 driver on an arm64 medium never starts.
for pe in "$BIN" ${LAUNCHER:+"$LAUNCHER"} ${DRIVERS:+"$DRIVERS"/*.efi}; do
    PE_AT=$(od -An -tu4 -j60 -N4 "$pe" | tr -d ' ')
    MACHINE=$(od -An -tx2 -j$(( PE_AT + 4 )) -N2 "$pe" | tr -d ' ')
    case "$ARCH:$MACHINE" in
        x86_64:8664|arm64:aa64) ;;
        *) die "$pe is PE machine 0x$MACHINE, not a $ARCH build" ;;
    esac
done
# What the firmware starts, and where stormbootx goes.
if [[ -n "$LAUNCHER" ]]; then
    BOOT_FILE="$LAUNCHER"
    PAYLOAD="$BIN"
else
    BOOT_FILE="$BIN"
    PAYLOAD=""
fi

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

# The stormboot.conf heredocs below are unquoted, so they expand $VARS: never
# put a backquote or $( in their text, which bash would run as a command
# (#275: a backquoted "claim = no" did). tests/pin-conf.sh checks.
if [[ "$PIN" == "yes" ]]; then
    cat > "$WORK/stormboot.conf" <<CONF
# stormbootx — this stick names its portal and nothing else.
#
# No claim: this machine attaches exactly here, on exactly this namespace,
# wherever it is plugged in. That is what --pin is for; the ordinary stick
# claims its image by service tag instead. "claim = no" says so: without it
# the claim is on, and an engine's answer (or a "local" intent) would replace
# the namespace below (#234).
#
# Read from \stormboot\stormboot.conf on the media this booted from, found via
# EFI_LOADED_IMAGE_PROTOCOL, so it is exactly the volume that was booted and
# never a guess at which ESP is ours.
portal = $PORTAL
port   = $PORT
nqn    = $NQN
nsid   = $NSID
claim  = no
CONF
elif [[ -n "$NOFALLBACK" ]]; then
    cat > "$WORK/stormboot.conf" <<CONF
# stormbootx — the portal is an appliance address, the image is this machine's.
#
# Nothing here says which image to boot. That is a fleet decision and it lives
# next to the images: this machine's boothost synonym on the engine, claimed
# at $PORTAL:$API_PORT as boothost/default by its MAC (or by service tag on an
# engine older than stormblock#200), in one request that answers with a
# copy-on-write clone and the address, NQN and NSID reaching it. Moving this machine to another
# version is a PUT on its name — this stick does not change.
#
# No fallback (#36): a machine no claim gives an image to boots its local
# disk. This medium names no namespace, so one golden boots every machine.
#
portal   = $PORTAL
port     = $PORT
api_port = $API_PORT
claim    = yes
fallback = none
CONF
else
    cat > "$WORK/stormboot.conf" <<CONF
# stormbootx — the portal is an appliance address, the image is this machine's.
#
# Nothing here says which image to boot. That is a fleet decision and it lives
# next to the images: this machine's boothost synonym on the engine, claimed
# at $PORTAL:$API_PORT as boothost/default by its MAC (or by service tag on an
# engine older than stormblock#200), in one request that answers with a
# copy-on-write clone and the address, NQN and NSID reaching it. Moving this machine to another
# version is a PUT on its name — this stick does not change.
#
# nqn and nsid below are only the fallback, for a claim that cannot be reached:
# an image nobody assigned beats no image.
#
portal   = $PORTAL
port     = $PORT
nqn      = $NQN
nsid     = $NSID
api_port = $API_PORT
claim    = yes
CONF
fi

# Where the machine asks for its own name when the lease does not say (#26).
if [[ -n "$DNS" ]]; then
    cat >> "$WORK/stormboot.conf" <<CONF

# The DNS server asked for the PTR of this machine's own address, when its
# DHCP reply names none or firmware cannot read the reply back.
dns      = $DNS
CONF
fi

# The NTP server the clock is set from (#77), when the lease has no option 42.
if [[ -n "$NTP" ]]; then
    cat >> "$WORK/stormboot.conf" <<CONF

# The NTP server the hardware clock is set from (host[:port], or off), when
# the DHCP lease names none in option 42. Default pool.ntp.org.
ntp      = $NTP
CONF
fi

# Where the boot's log goes over the network (#162), beside the group.
if [[ -n "$SYSLOG" ]]; then
    cat >> "$WORK/stormboot.conf" <<CONF

# A unicast syslog collector (host[:port], or off) the boot's log is sent to
# once a NIC holds a lease, beside the stormcast group 239.255.42.1:5514.
# \\stormboot\\install-config.yaml's syslog: is read when this is absent.
syslog   = $SYSLOG
CONF
fi

# How long a failed boot holds with its API up (#167).
if [[ -n "$HOLD" ]]; then
    [[ "$HOLD" =~ ^([0-9]+[sm]?|forever|off)$ ]] || die "--hold: seconds, forever or off"
    cat >> "$WORK/stormboot.conf" <<CONF

# How long a failed network boot stays in stormbootx with its API up
# (status, inventory, log, signed commands) before the local disk: seconds,
# forever or off. Nothing local that boots holds until a command.
hold     = $HOLD
CONF
fi

# A key whose signed commands this medium takes (#167).
if [[ -n "$COMMAND_KEY" ]]; then
    [[ "$COMMAND_KEY" =~ ^[0-9a-fA-F]{64}$ ]] || die "--command-key: 64 hex digits"
    cat >> "$WORK/stormboot.conf" <<CONF

# An Ed25519 public key whose signed commands stormbootx takes, beside
# stormcentral's compiled in.
command_key = $COMMAND_KEY
CONF
fi

# Which variant this is (#45): two media of one commit differ only in their
# NIC drivers, and the console says which one booted.
if [[ -n "$MEDIA" ]]; then
    cat >> "$WORK/stormboot.conf" <<CONF

# Which media this is, printed at boot. Set by the golden build.
media    = $MEDIA
CONF
fi

# The first entropy source tried (#56). Absent on ordinary media: the best one
# present is used. The OVMF test states `cpu` to take the firmware's EFI_RNG
# out of the picture.
if [[ -n "$RNG" ]]; then
    [[ "$RNG" == firmware || "$RNG" == cpu || "$RNG" == jitter ]] || die "--rng: firmware, cpu or jitter"
    cat >> "$WORK/stormboot.conf" <<CONF

# The first entropy source tried; the ones above it are skipped.
rng      = $RNG
CONF
fi

# Who reads the attached ESP (#37). Absent on ordinary media: the firmware,
# then stormbootx. The OVMF test states `stormbootx` to run the bridge.
if [[ -n "$ESP_READER" ]]; then
    [[ "$ESP_READER" == auto || "$ESP_READER" == firmware || "$ESP_READER" == stormbootx ]] \
        || die "--esp: auto, firmware or stormbootx"
    cat >> "$WORK/stormboot.conf" <<CONF

# Who reads the attached image's ESP.
esp      = $ESP_READER
CONF
fi

# The stormnic drivers' full trace (#80, #102). Absent on every golden.
if [[ -n "$NIC_VERBOSE" ]]; then
    [[ -n "$DRIVERS" ]] || die "--nic-verbose needs --drivers"
    cat >> "$WORK/stormboot.conf" <<CONF

# The stormnic drivers print their whole bring-up trace (StormnicVerbose).
nic_verbose = true
CONF
fi

# The obsolete key (#108; ignored since #202, when every stormnic driver takes
# its NICs). No golden writes it; net-ovmf does, as an older medium would.
if [[ -n "$PREFER" ]]; then
    cat >> "$WORK/stormboot.conf" <<CONF

# Obsolete since #202: stormbootx ignores it.
prefer_media_drivers = $PREFER
CONF
fi

# Where the medium updates itself from (#83). The golden build names its own
# boothelper on stormcentral; a medium built by hand has none and never checks.
if [[ -n "$UPDATE" ]]; then
    cat >> "$WORK/stormboot.conf" <<CONF

# Self-update (#83): the current release of this medium's golden, a signed
# manifest stormbootx verifies before writing anything. "off" pins this
# medium. Machine-local settings go in \stormboot\local.conf, which is read
# first and never updated.
update   = $UPDATE
CONF
fi

# Which stormbootx this medium carries (#94), for a reader of the FAT that
# never runs the binary: storminstall refuses media older than the
# install-config slot (v0.15.0, storminstall#10). The version is Cargo.toml's
# and must be in the binary laid down, so the line cannot name another build.
# The commit is the stamp the binary carries (STORMBOOTX_BUILD), else
# `unstamped`. stormbootx itself ignores both keys. A self-update (#83)
# replaces this file with the release's, so they stay true.
VERSION="$(sed -n 's/^version *= *"\([^"]*\)".*/\1/p' "$ROOT/Cargo.toml" | head -1)"
[[ -n "$VERSION" ]] || die "no version in $ROOT/Cargo.toml"
grep -aqF "$VERSION" "$BIN" || die "$BIN does not carry version $VERSION (Cargo.toml): built from another checkout?"
STAMP="${STORMBOOTX_BUILD:-$(git -C "$ROOT" rev-parse --short HEAD 2>/dev/null || true)}"
if [[ -z "$STAMP" || "$STAMP" == unknown ]] || ! grep -aqF "$STAMP" "$BIN"; then
    STAMP="unstamped"
fi
cat >> "$WORK/stormboot.conf" <<CONF

# The stormbootx on this medium, written by the build (#94). Read by tools,
# not by stormbootx.
version  = $VERSION
commit   = $STAMP
CONF
say "medium carries stormbootx $VERSION ($STAMP)"

# mkfs.fat's own geometry: at 4 MiB that is FAT12 with 2 KiB clusters, the
# same as Debian's efi.img. This was FAT16 at 512-byte clusters (-F 16 -s 1)
# until #55: AMI Aptio 4 (server1, X9) read the first 12 KB of that ESP off
# virtual media and hung at POST A2, where Debian's netinst booted.
# An EFI Shell fallback starts the agent by itself (#60): a machine with no
# boot option for this media drops to the firmware's shell, which runs
# \startup.nsh. CRLF, as the old EDK shell's scripts are. On arm64 it looks
# for BOOTAA64.EFI (#84).
sed -e "s/BOOTX64\.EFI/$EFI_NAME/g" -e 's/$/\r/' "$ROOT/media/startup.nsh" > "$WORK/startup.nsh"

# Reproducible media (#130): one commit, one image, byte for byte. Every date
# on the medium is SOURCE_DATE_EPOCH (the commit's time unless the caller set
# it), and every field a tool would make up (the FAT volume ID, the GPT GUIDs,
# the ISO's UUID) follows from what the medium carries. The files are staged
# with that time, so no date comes from the build box's clock.
if [[ -z "${SOURCE_DATE_EPOCH:-}" ]]; then
    SOURCE_DATE_EPOCH="$(git -C "$ROOT" log -1 --format=%ct 2>/dev/null || date +%s)"
fi
export SOURCE_DATE_EPOCH
# FAT and ISO 9660 dates are local time: the same instant is the same bytes
# only in one zone.
export TZ=UTC
STAGE="$WORK/stage"
mkdir -p "$STAGE/EFI/BOOT" "$STAGE/stormboot"
cp "$BOOT_FILE" "$STAGE/EFI/BOOT/$EFI_NAME"
[[ -z "$PAYLOAD" ]] || cp "$PAYLOAD" "$STAGE/stormboot/stormbootx.efi"
cp "$WORK/stormboot.conf" "$STAGE/stormboot/stormboot.conf"
cp "$WORK/startup.nsh" "$STAGE/startup.nsh"
# NIC drivers for firmware that has none of its own (#26). Loaded from the
# volume that booted, so on an ISO it is the ESP boot image that must carry
# them; the loose ISO9660 copy below is for reading, not for booting.
if [[ -n "$DRIVERS" ]]; then
    mkdir -p "$STAGE/stormboot/drivers"
    cp "$DRIVERS"/* "$STAGE/stormboot/drivers/"
fi
# Modes as fixed as the times: the build's umask must not reach the ISO.
find "$STAGE" -type d -exec chmod 755 {} +
find "$STAGE" -type f -exec chmod 644 {} +
find "$STAGE" -exec touch -h -d "@$SOURCE_DATE_EPOCH" {} +
# The medium's contents, names and bytes, in a fixed order: the seed of every
# identifier below.
SEED="$( (cd "$STAGE" && find . -type f | LC_ALL=C sort | while read -r f; do
    printf '%s %s\n' "$(sha256sum < "$f" | cut -d' ' -f1)" "$f"; done
    printf 'media %s %s%s\n' "$EFI_NAME" "$ISO" "${FAT:+ fat$FAT}") | sha256sum | cut -d' ' -f1)"
# A GUID from the seed and a name: version 4 and RFC 4122 variant bits, as a
# random one would carry.
seed_guid() {
    local h
    h="$(printf '%s %s' "$SEED" "$1" | sha256sum | cut -c1-32)"
    printf '%s-%s-4%s-%x%s-%s' "${h:0:8}" "${h:8:4}" "${h:13:3}" \
        $(( (16#${h:16:1} & 3) | 8 )) "${h:17:3}" "${h:20:12}"
}

ESP="$WORK/esp.img"
truncate -s "${ESP_MIB}M" "$ESP"
fat=(-n STORMBOOTX -i "${SEED:0:8}")
# One sector a cluster (stated: mkfs.fat's default moves between versions), and
# the hidden sectors the partition starts at, as a FAT made on the stick says.
[[ -n "$FAT" ]] && fat+=(-F 32 -s 1 -h 2048)
# dosfstools 4.2's --invariant also fixes the label entry's time.
help="$(mkfs.fat --help 2>&1 || true)"
[[ $help == *--invariant* ]] && fat+=(--invariant)
mkfs.fat "${fat[@]}" "$ESP" >/dev/null
# -m keeps each file's (staged) time; mtools takes SOURCE_DATE_EPOCH for the
# directories it makes.
mmd   -i "$ESP" ::/EFI ::/EFI/BOOT ::/stormboot
mcopy -m -i "$ESP" "$STAGE/EFI/BOOT/$EFI_NAME" "::/EFI/BOOT/$EFI_NAME"
mcopy -m -i "$ESP" "$STAGE/stormboot/stormboot.conf" ::/stormboot/stormboot.conf
[[ -z "$PAYLOAD" ]] || mcopy -m -i "$ESP" "$STAGE/stormboot/stormbootx.efi" ::/stormboot/stormbootx.efi
mcopy -m -i "$ESP" "$STAGE/startup.nsh" ::/startup.nsh
if [[ -n "$DRIVERS" ]]; then
    mmd -i "$ESP" ::/stormboot/drivers
    (cd "$STAGE/stormboot/drivers" && LC_ALL=C ls) | while read -r f; do
        mcopy -m -i "$ESP" "$STAGE/stormboot/drivers/$f" "::/stormboot/drivers/$f"
    done
fi
touch -d "@$SOURCE_DATE_EPOCH" "$ESP"

# The same files as a tree (#83): what a self-update compares and fetches.
if [[ -n "$TREE" ]]; then
    rm -rf "$TREE"
    mkdir -p "$TREE/EFI/BOOT" "$TREE/stormboot"
    cp "$BOOT_FILE" "$TREE/EFI/BOOT/$EFI_NAME"
    [[ -z "$PAYLOAD" ]] || cp "$PAYLOAD" "$TREE/stormboot/stormbootx.efi"
    cp "$WORK/stormboot.conf" "$TREE/stormboot/stormboot.conf"
    cp "$WORK/startup.nsh" "$TREE/startup.nsh"
    if [[ -n "$DRIVERS" ]]; then
        mkdir -p "$TREE/stormboot/drivers"
        cp "$DRIVERS"/* "$TREE/stormboot/drivers/"
    fi
fi

mkdir -p "$(dirname "$OUTPUT")"
rm -f "$OUTPUT"

if [[ "$ISO" == "yes" ]]; then
    # An El Torito UEFI ISO for iDRAC/BMC virtual media, where a raw GPT disk is
    # awkward to mount. The ESP is the boot image (no emulation); the .efi and
    # conf are also laid loose in the ISO9660 tree, matching the layout the
    # first hand-built ISO used and firmware is happy to read either way.
    ISOROOT="$WORK/iso"
    cp -a "$STAGE" "$ISOROOT"
    cp -p "$ESP" "$ISOROOT/esp.img"
    chmod 644 "$ISOROOT/esp.img"
    find "$ISOROOT" -exec touch -h -d "@$SOURCE_DATE_EPOCH" {} +
    #
    # Isohybrid, the way Debian's netinst is (#55): an MBR whose partition 2
    # (type 0xef) and a GPT that both map the ESP boot image, beside the El
    # Torito catalog. Pure El Torito hung Aptio 4. The MBR template is zeros:
    # the build box has no syslinux, and this media has no BIOS boot code.
    head -c 432 /dev/zero > "$WORK/mbr.bin"
    # SOURCE_DATE_EPOCH (exported above) fixes xorriso's volume dates, its
    # UUID and the hybrid GPT's GUIDs; the file dates are the staged ones.
    # -r: Rock Ridge with owner and group 0 and readable modes, not the build
    # user's: a golden built by stormcentral and the same commit built in an
    # sc-build job differed only there (#130).
    xorriso -as mkisofs -r -V STORMBOOTX -isohybrid-mbr "$WORK/mbr.bin" \
        -e esp.img -no-emul-boot -isohybrid-gpt-basdat \
        -o "$OUTPUT" "$ISOROOT" >/dev/null 2>&1
else
    truncate -s "$(( ESP_MIB + 2 ))M" "$OUTPUT"
    sfdisk --quiet --label gpt "$OUTPUT" <<EOF
label-id: $(seed_guid disk)
start=2048, size=$(( ESP_MIB * 2048 )), type=C12A7328-F81F-11D2-BA4B-00A0C93EC93B, uuid=$(seed_guid esp), name="STORMBOOTX"
EOF
    dd if="$ESP" of="$OUTPUT" bs=1M seek=1 conv=notrunc status=none
fi

if [[ -n "$PAYLOAD" ]]; then
    say "launch  $(du -h "$LAUNCHER" | cut -f1)  $LAUNCHER  (\\EFI\\BOOT\\$EFI_NAME)"
    say "binary  $(du -h "$BIN" | cut -f1)  $BIN  (\\stormboot\\stormbootx.efi)"
else
    say "binary  $(du -h "$BIN" | cut -f1)  $BIN  (\\EFI\\BOOT\\$EFI_NAME)"
fi
[[ -z "$MEDIA" ]] || say "media   $MEDIA"
say "image   $(du -h "$OUTPUT" | cut -f1)  $OUTPUT"
if [[ -n "$DRIVERS" ]]; then
    say "drivers $(cd "$DRIVERS" && ls *.efi | tr '\n' ' ')(\\stormboot\\drivers)"
fi
if [[ "$PROBE" == "yes" ]]; then
    say "boots   tcp4probe — reports whether this firmware carries a TCP/IP stack"
elif [[ "$PIN" == "yes" ]]; then
    say "target  nvme-tcp://$PORTAL:$PORT/$NQN?nsid=$NSID  (pinned, claim = no)"
else
    say "portal  $PORTAL:$PORT  (named, no DNS)"
    say "image   claimed as boothost/default by MAC at $PORTAL:$API_PORT (by service tag on older engines)"
    if [[ -n "$NOFALLBACK" ]]; then
        say "        no fallback: a claim that finds nothing boots the local disk"
    else
        say "        falling back to $NQN?nsid=$NSID if the claim cannot be reached"
    fi
fi
cat <<EOF

  Write it:
    dd if=$OUTPUT of=/dev/sdX bs=4M conv=fsync

  Retarget it without rebuilding — mount the ESP and edit
  \stormboot\stormboot.conf. Which image a machine boots is its
  boothost synonym on the engine, not anything on the media.
EOF
