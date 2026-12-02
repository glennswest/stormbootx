#!/usr/bin/env bash
# stormbootx-stick (#151): a running node updates its boot stick. Builds the
# Linux binary (static musl) with an Ed25519 test key compiled in, serves
# signed releases from a local HTTP stub, and runs it against a fake stick (a
# directory standing in for the mounted ESP, --esp) and a fake machine
# (--sys/--proc/--dev trees with image files for disks):
#
#   update    v0.20.0 stick, serial 5: written as .new, read back, swapped
#             with the bootloader last (.prev kept), the trial in `state`,
#             `name =` carried into local.conf beside the stick's own line
#   launcher  a stick with the launcher (#229): serial 9's stormbootx goes in
#             as stormboot/payload/9.efi, named by boot.a, the launcher and
#             the running payload kept; then serial 10 prunes stormbootx.efi
#             (two payloads at most) and is named by boot.b
#   trial     run again: serial 5 is on trial, nothing new
#   failed    a stick on which serial 6 failed its trial: declined
#   off       `update = off`: left alone
#   nourl     server1's stick (#161): an exe swapped in by hand, a
#             stormboot.conf with no update =, version = or media =, and
#             drivers: takes stormbootx-rustnic's release from --boothelpers
#             (0.0.0, serial 0 is older than any release); with no drivers
#             it asks stormbootx's
#   older     a stick running a newer version than offered: declined, its
#             serial recorded as the floor (`min`)
#   tampered  a manifest changed after signing: refused before any write
#   dryrun    reports what it would write, writes nothing
#   find      the machine: a fixed disk, a removable disk holding a slab, a
#             mounted USB disk and a held one are refused before anything is
#             opened for writing; the clean removable one is the only one it
#             tries to mount (which an unprivileged test cannot)
#
#   tests/stick.sh
#
# Needs cargo with x86_64-unknown-linux-musl (added with rustup if missing),
# openssl, python3. Unprivileged; everything is under $TMPDIR.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
say() { printf 'stick: %s\n' "$*"; }
die() { say "FAIL: $*"; exit 1; }
for c in cargo openssl python3; do command -v "$c" >/dev/null || die "$c is not installed"; done

T=$(mktemp -d "${TMPDIR:-/tmp}/stick.XXXXXX")
trap '{ [[ -z "${srv:-}" ]] || kill "$srv" 2>/dev/null || true; }; rm -rf "$T"' EXIT
TARGET=x86_64-unknown-linux-musl
rustup target list --installed 2>/dev/null | grep -qx "$TARGET" || rustup target add "$TARGET" >/dev/null

openssl genpkey -algorithm ed25519 -out "$T/key.pem"
openssl genpkey -algorithm ed25519 -out "$T/other.pem"
PUB=$(openssl pkey -in "$T/key.pem" -pubout -outform DER | tail -c 32 | od -An -tx1 | tr -d ' \n')
say "building stormbootx-stick ($TARGET) with test key $PUB"
( cd "$ROOT" && STORMBOOTX_UPDATE_TEST_KEY=$PUB CARGO_TARGET_DIR="$T/target" \
    cargo build --locked --release -q -p stormbootx-stick --target "$TARGET" )
BIN="$T/target/$TARGET/release/stormbootx-stick"
file "$BIN" 2>/dev/null | grep -q "statically linked" || say "note: $(file "$BIN" 2>/dev/null)"
VERSION=$(sed -n 's/^version = "\(.*\)"/\1/p' "$ROOT/Cargo.toml" | head -1)

mk_tree() {  # DIR VERSION
    local d=$1 v=$2
    mkdir -p "$d/EFI/BOOT" "$d/stormboot/drivers"
    printf 'MZ stormbootx %s\n' "$v" > "$d/EFI/BOOT/BOOTX64.EFI"
    printf 'MZ driver %s\n' "$v" > "$d/stormboot/drivers/stormnic-ixgbe.efi"
    printf 'MZ old driver\n' > "$d/stormboot/drivers/stormnic-retired.efi"
    printf '@echo -off\r\n' > "$d/startup.nsh"
    cat > "$d/stormboot/stormboot.conf" <<EOF
portal = 192.168.31.202
fallback = none
update = $URL
media = rustnic test
version = $v
commit = test$v
EOF
}

PORT=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])')
URL="http://127.0.0.1:$PORT/api/v1/boothelpers/stormbootx-test"
SERVE="$T/serve"
mkdir -p "$SERVE"
( cd "$SERVE" && exec python3 -m http.server "$PORT" --bind 127.0.0.1 ) >"$T/http.log" 2>&1 &
srv=$!
for _ in $(seq 50); do curl -s "http://127.0.0.1:$PORT/" >/dev/null 2>&1 && break; sleep 0.1; done

# release SERIAL VERSION KEY [canary=MAC] [tamper]: published under $URL.
# LAUNCH=1: the launcher layout (#229), BOOTX64.EFI the launcher (the same
# bytes in every release) and stormbootx in stormboot/stormbootx.efi.
release() {
    local serial=$1 v=$2 key=$3 opt canaries=() tamper=
    shift 3
    for opt in "$@"; do
        case $opt in canary=*) canaries+=("${opt#canary=}") ;; tamper) tamper=1 ;; esac
    done
    local r="$T/rel$serial" at="$SERVE/api/v1/boothelpers/${AT:-stormbootx-test}"
    rm -rf "$r" "$at"
    mkdir -p "$r/EFI/BOOT" "$r/stormboot/drivers" "$at"
    if [[ -n ${LAUNCH:-} ]]; then
        printf 'MZ stormbootx-launch\n' > "$r/EFI/BOOT/BOOTX64.EFI"
        printf 'MZ stormbootx %s serial %s\n' "$v" "$serial" > "$r/stormboot/stormbootx.efi"
    else
        printf 'MZ stormbootx %s serial %s\n' "$v" "$serial" > "$r/EFI/BOOT/BOOTX64.EFI"
    fi
    printf 'MZ driver %s serial %s\n' "$v" "$serial" > "$r/stormboot/drivers/stormnic-ixgbe.efi"
    printf '@echo -off\r\nrem serial %s\r\n' "$serial" > "$r/startup.nsh"
    cat > "$r/stormboot/stormboot.conf" <<EOF
portal = 192.168.31.202
fallback = none
update = $URL
media = rustnic test
version = $v
commit = rel$serial
EOF
    {
        echo "stormbootx-manifest 1"
        echo "version $v"
        echo "commit rel$serial"
        echo "golden golden-stormbootx-test-$serial"
        echo "serial $serial"
        for opt in "${canaries[@]}"; do echo "canary $opt"; done
        ( cd "$r" && find . -type f | sed 's|^\./||' | LC_ALL=C sort | while read -r f; do
            echo "file $(sha256sum < "$f" | cut -d' ' -f1) $(stat -c %s "$f") $f"
        done )
    } > "$at/current"
    openssl pkeyutl -sign -inkey "$key" -rawin -in "$at/current" -out "$at/current.sig"
    [[ -n $tamper ]] && sed -i "s/^serial $serial$/serial $((serial + 100))/" "$at/current"
    cp -r "$r" "$at/files"
}

sums() { (cd "$1" && find . -type f | LC_ALL=C sort | xargs sha256sum); }

# stick NAME EXPECTED_EXIT ARGS... -- EXPECTED LINES: run it and check.
stick() {
    local name=$1 want_rc=$2; shift 2
    local args=()
    while [[ $# -gt 0 && $1 != -- ]]; do args+=("$1"); shift; done
    shift || true
    local rc=0
    "$BIN" --status "$T/$name.json" --efivars "$T/no-efivars" --mac 52:54:00:12:34:56 "${args[@]}" \
        > "$T/$name.out" 2>&1 || rc=$?
    sed 's/^/  | /' "$T/$name.out"
    [[ $rc -eq $want_rc ]] || die "[$name] exit $rc, not $want_rc"
    local want
    for want in "$@"; do
        if [[ $want == not:* ]]; then
            grep -qF -- "${want#not:}" "$T/$name.out" && die "[$name] unexpected: ${want#not:}"
        elif [[ $want == json:* ]]; then
            grep -qF -- "${want#json:}" "$T/$name.json" || die "[$name] status lacks: ${want#json:}"
        else
            grep -qF -- "$want" "$T/$name.out" || die "[$name] missing: $want"
        fi
    done
    say "[$name] ok"
}

# --- update: an old stick takes serial 5.
S="$T/stick"
mk_tree "$S" 0.20.0
printf 'name = server1\n' >> "$S/stormboot/stormboot.conf"
printf 'dns = 192.168.31.252\n' > "$S/stormboot/local.conf"
release 5 "$VERSION-test" "$T/key.pem"
stick update 0 --esp "$S" -- \
    "read   : stormbootx 0.20.0 (commit test0.20.0), media rustnic test, serial 0" \
    "ask    : $URL: serial 5, v$VERSION-test (golden-stormbootx-test-5), signature verified" \
    "decide : update: v0.20.0 -> v$VERSION-test (serial 5), 4 file(s)" \
    "1 driver(s) retired" \
    "apply  : kept name = server1 in stormboot/local.conf" \
    "apply  : state: serial 5 on trial, prev 0" \
    "the stick's next boot runs it on trial" \
    'json:"outcome":"updated"' 'json:"from":"0.20.0"' "json:\"serial\":5"
cmp -s "$S/EFI/BOOT/BOOTX64.EFI" "$T/rel5/EFI/BOOT/BOOTX64.EFI" || die "[update] BOOTX64.EFI is not serial 5's"
grep -q "^MZ stormbootx 0.20.0" "$S/EFI/BOOT/BOOTX64.EFI.prev" || die "[update] no BOOTX64.EFI.prev"
[[ -f "$S/stormboot/drivers/stormnic-retired.efi.prev" && ! -e "$S/stormboot/drivers/stormnic-retired.efi" ]] \
    || die "[update] the retired driver was not moved to .prev"
grep -qx "trial = 5 0" "$S/stormboot/state" || die "[update] state: $(cat "$S/stormboot/state")"
grep -qx "dns = 192.168.31.252" "$S/stormboot/local.conf" || die "[update] local.conf lost its own line"
grep -qx "name = server1" "$S/stormboot/local.conf" || die "[update] name not carried"
[[ -z "$(find "$S" -name '*.new')" ]] || die "[update] a .new is left"
sums "$S" | sed 's/^/  : /'

# --- #237 (9ddc02f6bbad): the machine's name is kept, or the update stops
# with nothing changed. idfail: local.conf.new cannot be written (a
# directory there); idread: local.conf cannot be read. Serial 5 is current.
for case in idfail idread; do
    I="$T/$case"
    mk_tree "$I" 0.20.0
    printf 'name = server1\n' >> "$I/stormboot/stormboot.conf"
    if [[ $case == idfail ]]; then
        printf 'dns = 192.168.31.252\n' > "$I/stormboot/local.conf"
        mkdir "$I/stormboot/local.conf.new"
        why="could not keep name = server1 in stormboot/local.conf"
    else
        mkdir "$I/stormboot/local.conf"
        why="read stormboot/local.conf: "
    fi
    before=$(sums "$I")
    stick "$case" 1 --esp "$I" -- "$why" "not:state: serial 5 on trial" 'json:"outcome":"error"'
    [[ "$(sums "$I")" == "$before" ]] || die "[$case] the stick changed: $(diff <(echo "$before") <(sums "$I"))"
    grep -qx "name = server1" "$I/stormboot/stormboot.conf" || die "[$case] stormboot.conf lost the name"
done
grep -qF "nothing changed" "$T/idfail.out" || die "[idfail] no 'nothing changed'"
# idro: the reviewer's case, a read-only local.conf on a writable volume.
# Before #237 its write failed, was only logged, and the update swapped in
# a stormboot.conf without the name. Now the new local.conf is written as
# .new and renamed into place, and the name is kept.
I="$T/idro"
mk_tree "$I" 0.20.0
printf 'name = server1\n' >> "$I/stormboot/stormboot.conf"
printf 'dns = 192.168.31.252\n' > "$I/stormboot/local.conf"
chmod a-w "$I/stormboot/local.conf"
stick idro 0 --esp "$I" -- \
    "apply  : kept name = server1 in stormboot/local.conf" \
    "not:could not keep" 'json:"outcome":"updated"'
grep -qx "name = server1" "$I/stormboot/local.conf" || die "[idro] name not kept: $(cat "$I/stormboot/local.conf")"
grep -qx "dns = 192.168.31.252" "$I/stormboot/local.conf" || die "[idro] local.conf lost its own line"
[[ ! -e "$I/stormboot/local.conf.new" && ! -e "$I/stormboot/local.conf.prev" ]] || die "[idro] .new or .prev left"
# idcut: a carry cut between its renames, the old local.conf as .prev and
# the read-back new one as .new: the update reads the .new (the name is
# there) and finishes putting it in place.
I="$T/idcut"
mk_tree "$I" 0.20.0
printf 'name = server1\n' >> "$I/stormboot/stormboot.conf"
printf 'dns = 192.168.31.252\n' > "$I/stormboot/local.conf.prev"
printf 'dns = 192.168.31.252\nname = server1\n' > "$I/stormboot/local.conf.new"
stick idcut 0 --esp "$I" -- \
    "apply  : kept the cut carry's local.conf in stormboot/local.conf" \
    "apply  : state: serial 5 on trial, prev 0" 'json:"outcome":"updated"'
grep -qx "name = server1" "$I/stormboot/local.conf" || die "[idcut] local.conf: $(cat "$I/stormboot/local.conf" 2>&1)"
grep -qx "dns = 192.168.31.252" "$I/stormboot/local.conf" || die "[idcut] local.conf lost its own line"
[[ ! -e "$I/stormboot/local.conf.new" && ! -e "$I/stormboot/local.conf.prev" ]] || die "[idcut] .new or .prev left"

# --- launcher (#229): a stick whose BOOTX64.EFI is the launcher takes the
# release's stormbootx as a new payload named by a boot record; the launcher
# and the payload it starts now stay.
L="$T/launch"
mk_tree "$L" 0.20.0
printf 'MZ stormbootx-launch\n' > "$L/EFI/BOOT/BOOTX64.EFI"
printf 'MZ stormbootx 0.20.0\n' > "$L/stormboot/stormbootx.efi"
LAUNCH=1 release 9 "$VERSION-test" "$T/key.pem"
stick launcher 0 --esp "$L" -- \
    "read   : the launcher starts stormboot/stormbootx.efi" \
    "decide :   stormboot/stormbootx.efi as stormboot/payload/9.efi, named in the boot record" \
    "apply  : the boot record names stormboot/payload/9.efi; the old files are .prev; the launcher is as it was" \
    "not:differs from the stick's launcher" 'json:"outcome":"updated"'
cmp -s "$L/stormboot/payload/9.efi" "$T/rel9/stormboot/stormbootx.efi" || die "[launcher] payload/9.efi is not serial 9's"
grep -qx "MZ stormbootx 0.20.0" "$L/stormboot/stormbootx.efi" || die "[launcher] the running payload was not kept"
grep -qx "MZ stormbootx-launch" "$L/EFI/BOOT/BOOTX64.EFI" || die "[launcher] the launcher changed"
[[ ! -e "$L/EFI/BOOT/BOOTX64.EFI.prev" ]] || die "[launcher] the launcher was renamed"
grep -qx "payload stormboot/payload/9.efi" "$L/stormboot/boot.a" || die "[launcher] boot.a: $(cat "$L/stormboot/boot.a" 2>&1)"
grep -qx "payload = stormboot/payload/9.efi" "$L/stormboot/state" || die "[launcher] state: $(cat "$L/stormboot/state")"
grep -qx "good = stormboot/stormbootx.efi" "$L/stormboot/state" || die "[launcher] state: $(cat "$L/stormboot/state")"
# Serial 9 passed its trial (as its boot would write), then serial 10: the
# launcher starts payload/9.efi now, so stormbootx.efi is pruned and the
# record goes to the other slot.
printf 'serial = 9\nmin = 9\nfailed = 0\n' > "$L/stormboot/state"
LAUNCH=1 release 10 "$VERSION-test" "$T/key.pem"
stick launcher2 0 --esp "$L" -- \
    "read   : the launcher starts stormboot/payload/9.efi" \
    "decide :   stormboot/stormbootx.efi pruned (two payloads at most: the one running and the new one)" \
    "apply  : the boot record names stormboot/payload/10.efi"
[[ ! -e "$L/stormboot/stormbootx.efi" ]] || die "[launcher2] stormbootx.efi was not pruned"
cmp -s "$L/stormboot/payload/9.efi" "$T/rel9/stormboot/stormbootx.efi" || die "[launcher2] payload/9.efi changed"
cmp -s "$L/stormboot/payload/10.efi" "$T/rel10/stormboot/stormbootx.efi" || die "[launcher2] payload/10.efi is not serial 10's"
grep -qx "payload stormboot/payload/10.efi" "$L/stormboot/boot.b" || die "[launcher2] boot.b: $(cat "$L/stormboot/boot.b" 2>&1)"
grep -qx "payload stormboot/payload/9.efi" "$L/stormboot/boot.a" || die "[launcher2] boot.a was rewritten"

# --- trial: nothing until the stick's next boot judges serial 5.
stick trial 0 --esp "$S" -- "serial 5 is on trial" 'json:"outcome":"current"'

# --- failed: serial 6 failed its trial here before.
F="$T/failed"
mk_tree "$F" "$VERSION"
printf 'serial = 5\nmin = 5\nfailed = 6\n' > "$F/stormboot/state"
release 6 "$VERSION-test" "$T/key.pem"
before=$(sums "$F")
stick failed 0 --esp "$F" -- "serial 6 failed its trial on this stick; staying on serial 5" 'json:"outcome":"declined"'
[[ "$(sums "$F")" == "$before" ]] || die "[failed] the stick changed"

# --- off: a pinned stick.
O="$T/off"
mk_tree "$O" 0.20.0
sed -i 's|^update = .*|update = off|' "$O/stormboot/stormboot.conf"
before=$(sums "$O")
stick off 0 --esp "$O" -- "update = off: this stick is pinned; left alone" 'json:"outcome":"off"' "not:ask    :"
[[ "$(sums "$O")" == "$before" ]] || die "[off] the stick changed"

# --- nourl: no update =, no version =, no media = (server1's, #161).
B="$T/bare"
mkdir -p "$B/EFI/BOOT" "$B/stormboot/drivers"
printf 'MZ stormbootx 0.27.0 swapped in\n' > "$B/EFI/BOOT/BOOTX64.EFI"
printf 'MZ driver\n' > "$B/stormboot/drivers/stormnic-ixgbe.efi"
printf 'portal = 192.168.31.202\n' > "$B/stormboot/stormboot.conf"
HELPERS="http://127.0.0.1:$PORT/api/v1/boothelpers"
AT=stormbootx-rustnic release 2 "$VERSION-test" "$T/key.pem"
stick nourl 0 --boothelpers "$HELPERS" --esp "$B" -- \
    "read   : stormbootx 0.0.0 (commit ?), media ?, serial 0; no version =, so older than any release" \
    "read   : the stick names no update =; using $HELPERS/stormbootx-rustnic (no media =; 1 NIC driver(s) on the stick)" \
    "decide : update: v0.0.0 -> v$VERSION-test (serial 2)" \
    "the stick's next boot runs it on trial" 'json:"outcome":"updated"' 'json:"from":"0.0.0"'
cmp -s "$B/EFI/BOOT/BOOTX64.EFI" "$T/rel2/EFI/BOOT/BOOTX64.EFI" || die "[nourl] BOOTX64.EFI is not serial 2's"
grep -qx "update = $URL" "$B/stormboot/stormboot.conf" || die "[nourl] the release's stormboot.conf was not written"
grep -qx "trial = 2 0" "$B/stormboot/state" || die "[nourl] state: $(cat "$B/stormboot/state")"
rm -rf "$SERVE/api/v1/boothelpers/stormbootx-rustnic"
rm -f "$B"/stormboot/drivers/* "$B"/stormboot/state
printf 'portal = 192.168.31.202\n' > "$B/stormboot/stormboot.conf"
stick nourl-fw 1 --boothelpers "$HELPERS" --esp "$B" -- \
    "read   : the stick names no update =; using $HELPERS/stormbootx (no media = and no NIC drivers on the stick)" \
    "no current release at $HELPERS/stormbootx"
printf 'media = fw\n' > "$B/stormboot/stormboot.conf"
printf 'MZ driver\n' > "$B/stormboot/drivers/stormnic-ixgbe.efi"
stick nourl-media 1 --boothelpers "$HELPERS" --esp "$B" -- \
    "using $HELPERS/stormbootx (media = fw)"
stick nourl-given 0 --dry-run --boothelpers "$HELPERS" --update "$URL" --esp "$B" -- \
    "using $URL (--update)" "not:(media = fw)"

# --- older: the stick runs a newer release than the promotion.
N="$T/newer"
mk_tree "$N" 99.0.0
stick older 0 --esp "$N" -- "the stick runs v99.0.0; serial 6 offers v$VERSION-test, which is older; not taken"
grep -qx "min = 6" "$N/stormboot/state" || die "[older] the floor was not recorded"
[[ ! -e "$N/EFI/BOOT/BOOTX64.EFI.new" ]] || die "[older] a file was written"

# --- tampered: changed after signing, and signed by another key.
X="$T/tampered"
mk_tree "$X" 0.20.0
before=$(sums "$X")
: > "$T/http.log"
release 7 "$VERSION-test" "$T/key.pem" tamper
stick tampered 1 --esp "$X" -- "does not verify against the" "nothing taken" 'json:"outcome":"refused"' "not:apply  :"
release 7 "$VERSION-test" "$T/other.pem"
stick otherkey 1 --esp "$X" -- "does not verify against the" "not:apply  :"
[[ "$(sums "$X")" == "$before" ]] || die "[tampered] the stick changed"
grep -q "/files/" "$T/http.log" && die "[tampered] a file was fetched: $(grep /files/ "$T/http.log" | head -1)"

# --- canary: serial 8 for another machine only.
release 8 "$VERSION-test" "$T/key.pem" canary=52:54:00:00:00:01
stick canary 0 --esp "$X" -- "serial 8 is for its 1 canaries only; not this machine (52:54:00:12:34:56)"
[[ "$(sums "$X")" == "$before" ]] || die "[canary] the stick changed"

# --- dryrun: what it would do, nothing written.
release 9 "$VERSION-test" "$T/key.pem"
stick dryrun 0 --dry-run --esp "$X" -- "decide : update: v0.20.0 -> v$VERSION-test (serial 9)" "dry run: nothing written" \
    'json:"outcome":"would-update"' 'json:"dry_run":true'
[[ "$(sums "$X")" == "$before" ]] || die "[dryrun] the stick changed"

# --- find: a machine of image files. sda fixed; sdb removable with a slab
# at its partition; sdc on USB and mounted; sdd removable and held by dm-0;
# sde removable and clean, the one candidate; sdf an empty virtual drive
# (size 0, #178).
M="$T/machine"
mkdir -p "$M/sys/block" "$M/sys/devices/pci0000:00/0000:00:14.0/usb1/1-1/block" "$M/dev" "$M/proc/self"
disk() {  # NAME MAJ:MIN REMOVABLE [usb]
    local n=$1 num=$2 rem=$3 usb=${4:-}
    local d="$M/sys/devices/pci0000:00/0000:00:1f.2/ata1/block/$n"
    [[ -n $usb ]] && d="$M/sys/devices/pci0000:00/0000:00:14.0/usb1/1-1/block/$n"
    mkdir -p "$d/holders" "$d/${n}1/holders"
    echo "$rem" > "$d/removable"; echo "$num" > "$d/dev"
    : > "$d/${n}1/partition"; echo 2048 > "$d/${n}1/start"; echo "${num%:*}:$(( ${num#*:} + 1 ))" > "$d/${n}1/dev"
    ln -s "../${d#"$M/sys/"}" "$M/sys/block/$n"
    truncate -s 4M "$M/dev/$n"
}
disk sda 8:0 0
disk sdb 8:16 1
printf 'STRMSLAB' | dd of="$M/dev/sdb" bs=512 seek=2048 conv=notrunc status=none
disk sdc 8:32 0 usb
disk sdd 8:48 1
mkdir -p "$M/sys/block/sdd/holders/dm-0"
disk sde 8:64 1
disk sdf 8:80 1 usb
echo 0 > "$M/sys/block/sdf/size"
printf '22 1 8:33 / /stuck rw - vfat /dev/sdc1 rw\n29 1 253:0 / / rw - xfs /dev/ublkb0 rw\n' > "$M/proc/self/mountinfo"
stick find 0 --sys "$M/sys" --proc "$M/proc" --dev "$M/dev" --mnt "$T/mnt" -- \
    "find   : sda: not removable or USB; not a stick" \
    "find   : sdb: refused: it holds a stormblock slab (STRMSLAB at byte 1048576)" \
    "find   : sdc: refused: sdc1 (8:33) is mounted" \
    "find   : sdd: refused: something holds it" \
    "find   : sde1: not read: mount" \
    "find   : sdf: no medium; not a stick" "not:sdf: refused" \
    "no stormbootx stick on this node; nothing to do" 'json:"outcome":"no-stick"'

# --- gpt (#179): the 66 MiB disk image dd'd onto a bigger stick, its backup
# GPT header at the image's end. A dry run says so and writes nothing; the
# run moves it to the stick's end (sfdisk then finds no error, the partition
# the same); a second run has nothing to do. --disk names the stick's disk
# beside --esp, as find does for a mounted stick.
G="$T/gptmachine"
mkdir -p "$G/sys/block/sdz/queue" "$G/dev"
truncate -s $((135168 * 512)) "$G/dev/sdz"
echo "start=2048, size=131072, type=C12A7328-F81F-11D2-BA4B-00A0C93EC93B" | sfdisk --quiet --label gpt "$G/dev/sdz"
truncate -s $((409600 * 512)) "$G/dev/sdz"
echo 409600 > "$G/sys/block/sdz/size"; echo 512 > "$G/sys/block/sdz/queue/logical_block_size"
# Captured first: under pipefail, grep -q's early exit would SIGPIPE sfdisk.
v=$(sfdisk --verify "$G/dev/sdz" 2>&1 || true); printf '%s\n' "$v" | sed 's/^/  | /'
grep -q "135167" <<<"$v" || die "[gpt] the test stick's GPT is not misplaced to begin with"
parts=$(sfdisk --dump "$G/dev/sdz" | grep 'start=')
gbefore=$(sha256sum < "$G/dev/sdz")
stick gptdry 0 --dry-run --esp "$O" --disk sdz --sys "$G/sys" --dev "$G/dev" -- \
    "gpt    : sdz: would move the backup GPT header from LBA 135167 to 409599, the stick's end"
[[ "$(sha256sum < "$G/dev/sdz")" == "$gbefore" ]] || die "[gptdry] the stick changed"
stick gpt 0 --esp "$O" --disk sdz --sys "$G/sys" --dev "$G/dev" -- \
    "gpt    : sdz: moved the backup GPT header from LBA 135167 to 409599, the stick's end"
v=$(sfdisk --verify "$G/dev/sdz" 2>&1 || true); printf '%s\n' "$v" | sed 's/^/  | /'
grep -q "No errors detected" <<<"$v" && ! grep -q "135167" <<<"$v" || die "[gpt] sfdisk still finds the GPT wrong"
[[ "$(sfdisk --dump "$G/dev/sdz" | grep 'start=')" == "$parts" ]] || die "[gpt] the partition changed"
stick gptagain 0 --esp "$O" --disk sdz --sys "$G/sys" --dev "$G/dev" -- \
    "gpt    : sdz: the backup GPT header is at the stick's end"

say "PASS: stormbootx-stick ($(stat -c %s "$BIN") bytes, $TARGET)"
