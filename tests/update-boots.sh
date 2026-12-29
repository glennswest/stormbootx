# The self-update's boots (#83, #89). Sourced by tests/net-ovmf.sh when
# UPDATE_KEY is set, after its stubs are up: $EFI is a stormbootx built with
# that key's public half compiled in (beside stormcentral's release key), and
# the stub engine serves whatever is published in $W/serve as the boothelper
# `stormbootx-test`.
#
# The medium is a GPT disk (scripts/build-boot-agent.sh without --iso),
# first in the layout before #229 (stormbootx itself as BOOTX64.EFI,
# --no-launcher), so the first update is the migration to the launcher;
# the releases are the launcher layout. Writable, on a USB stick (qemu-xhci + usb-storage, removable; MEDIUM=virtio
# puts it on virtio-blk instead), booted from its removable-media path. One
# OVMF variable store serves every boot, so StormBootMinSerial persists, and
# QEMU restarts on a reset (no -no-reboot), so a boot that updates restarts
# into the new set in the same run. Each boot is checked on the console and
# then on the disk itself (mtools):
#
#   named     `update =` names a host (local.conf): the check waits for DHCP
#             and asks the lease's DNS server (#148); .invalid never resolves
#   real      stormcentral's own promotion (tests/fixtures, serial 1, hex
#             signature): verifies against the release key; it is v0.14.0,
#             older than this binary, so it is declined and only `min = 1`
#             is written (#96). Its claim names the agent with no update
#             serial (#90)
#   realagain the same: "declined here before", nothing new written
#   badsig    serial 5 signed with another key: refused, nothing written
#   idfail    serial 5, but the medium's `name =` cannot be kept in
#             local.conf (local.conf.new a directory): nothing changed (#237)
#   update    serial 5 signed: six files differ (three new, one a "driver"
#             that is not a PE image), written, restart; the migration
#             (#229): BOOTX64.EFI becomes the launcher by the old swap, and
#             it starts \stormboot\stormbootx.efi, whose first start is a
#             trial, and the attach passes it
#   current   serial 5 again: nothing to do; StormBootUpdate = serial:5, and
#             the claim's agent says update_serial 5 (#90; trial:5:1 in the
#             update boot, failed:8 under serial 6 after the revert)
#   notcanary serial 6 names another machine as its only canary: refused
#   canary    serial 6 names this machine (52:54:00:12:34:56): taken through
#             the launcher (#229): \stormboot\payload\6.efi written, the
#             boot record names it, the launcher untouched; the driver it no
#             longer carries is retired to .prev
#   short     serial 7 carries a file larger than the ESP: refused for room,
#             nothing written
#   bad1      serial 8, whose stormboot.conf names a dead NVMe port: written
#             as payload\8.efi (stormbootx.efi pruned: payload\6.efi is the
#             last known good), restart, trial start 1 falls through
#   bad2      trial start 2 falls through
#   held      the third start puts serial 6 back, but README.txt.prev is
#             read-only (mattrib +r): the rest comes back, the journal stays
#             (trial = 8 3), and nothing is chain-loaded (#229)
#   revert    the fourth start finishes the rollback and chain-loads serial
#             6; serial 6 refuses 8 (failed here), attaches, and hands down
#             failed:8; payload\8.efi is gone, the record names payload\6.efi
#   cut       #229's power loss between the trial's state and its record:
#             payload\9.efi on the disk and in the state, no record for it.
#             The launcher starts payload\6.efi, which puts serial 6 back
#   launch    a fresh launcher medium with records made here: the newest
#             record's payload starts; a torn newest record, a payload that
#             does not match its record's sha256, and no record at all each
#             fall back to the next (#229)
#   fat32     a fresh FAT32 medium, the golden's -usb.img (#185), takes serial 5
#             and passes its trial
#   restick   booted from an ISO, the sticks beside it take serial 5 (#289);
#             see the end of this file

command -v openssl >/dev/null || die "openssl is not installed"
command -v mtype >/dev/null || die "mtools is not installed"

host_cpu=max
[[ $accel == kvm ]] && host_cpu=host
URL="http://10.0.2.2:$PORT/api/v1/boothelpers/stormbootx-test"
IMG="$W/media.img"
OFF=1048576   # build-boot-agent.sh puts the ESP at 1 MiB
MAC=52:54:00:12:34:56
case ${MEDIUM:-usb} in
    usb) medium=(-device qemu-xhci,id=xhci -device usb-storage,bus=xhci.0,drive=m0,removable=on,bootindex=1) ;;
    virtio) medium=(-device virtio-blk-pci,drive=m0,bootindex=1) ;;
    *) die "MEDIUM=$MEDIUM is not usb or virtio" ;;
esac

# The medium before #229 (stormbootx as BOOTX64.EFI), and the releases'
# tree in the launcher layout (BOOTX64.EFI the launcher, stormbootx in
# \stormboot\stormbootx.efi), from the same settings.
agent=(--binary "$EFI" --engine 10.0.2.2 --api-port "$PORT"
       --port "$NVME_PORT" --nsid 1 --ntp "10.0.2.2:$NTP_PORT" --update "$URL")
"$ROOT/scripts/build-boot-agent.sh" "${agent[@]}" --no-launcher --output "$IMG" >/dev/null
"$ROOT/scripts/build-boot-agent.sh" "${agent[@]}" --tree "$W/tree0" --output "$W/tree0.img" >/dev/null
[[ -f "$W/tree0/stormboot/stormbootx.efi" ]] || die "the release tree has no stormboot/stormbootx.efi"
cmp -s "$W/tree0/EFI/BOOT/BOOTX64.EFI" "$EFI" && die "the release tree's BOOTX64.EFI is stormbootx, not the launcher"
cp "$OVMF_VARS" "$W/update.vars"
openssl genpkey -algorithm ed25519 -out "$W/other.pem" 2>/dev/null

# release SERIAL KEY [OPTION...]: a release from tree0 in which four files
# differ from the medium's (README.txt is new to it, and differs per serial).
# Published to serve/. Options:
#   bad          its stormboot.conf names a port nothing listens on
#   canary=MAC   a canary line (repeatable)
#   driver       it carries stormboot/drivers/retire.efi (not a PE image:
#                its load fails, and the boot goes on)
#   big=BYTES    it carries stormboot/big.bin of that size
release() {
    local serial=$1 key=$2 r="$W/rel$1" opt; shift 2
    local bad= driver= big= canaries=()
    for opt in "$@"; do
        case $opt in
            bad) bad=1 ;;
            driver) driver=1 ;;
            canary=*) canaries+=("${opt#canary=}") ;;
            big=*) big=${opt#big=} ;;
            *) die "release: unknown option $opt" ;;
        esac
    done
    rm -rf "$r" "$W/serve"
    cp -r "$W/tree0" "$r"
    # stormbootx differs per serial; the launcher never does (#229).
    printf 'stormbootx-update-test serial %s\n' "$serial" >> "$r/stormboot/stormbootx.efi"
    printf 'rem serial %s\r\n' "$serial" >> "$r/startup.nsh"
    printf '\n# release serial %s\n' "$serial" >> "$r/stormboot/stormboot.conf"
    [[ -n $bad ]] && sed -i 's/^port .*/port     = 9/' "$r/stormboot/stormboot.conf"
    mkdir -p "$r/stormboot/drivers"
    printf 'not a driver; a file the first medium did not have (serial %s)\n' "$serial" \
        > "$r/stormboot/drivers/README.txt"
    [[ -n $driver ]] && printf 'not a PE image; a driver a later release drops\n' \
        > "$r/stormboot/drivers/retire.efi"
    [[ -n $big ]] && head -c "$big" /dev/zero > "$r/stormboot/big.bin"
    {
        echo "stormbootx-manifest 1"
        echo "version $TV"
        echo "commit test$serial"
        echo "golden golden-stormbootx-test-$serial"
        echo "serial $serial"
        for opt in "${canaries[@]}"; do echo "canary $opt"; done
        ( cd "$r" && find . -type f | sed 's|^\./||' | LC_ALL=C sort | while read -r f; do
            echo "file $(sha256sum < "$f" | cut -d' ' -f1) $(stat -c %s "$f") $f"
        done )
    } > "$W/rel$serial.manifest"
    mkdir -p "$W/serve"
    cp -r "$r" "$W/serve/files"
    cp "$W/rel$serial.manifest" "$W/serve/current"
    openssl pkeyutl -sign -inkey "$key" -rawin -in "$W/serve/current" -out "$W/serve/current.sig"
}

# on_disk PATH: a file from the medium, as the boot left it.
on_disk() { mtype -i "$IMG@@$OFF" "::$1" 2>/dev/null; }
same() {
    local path=$1 want=$2
    if cmp -s <(on_disk "$path") "$want"; then say "[disk] $path is $(basename "$(dirname "$want")")/$(basename "$want")"
    else die "[disk] $path is not $want"; fi
}
state_has() {
    on_disk /stormboot/state | grep -qxF -- "$1" && say "[disk] state: $1" || {
        on_disk /stormboot/state | sed 's/^/  state | /'
        die "[disk] state lacks: $1"
    }
}

# log_has PATH LINE: the medium's console log (#213) carries LINE.
log_has() {
    on_disk "$1" | tr -d '\r' | grep -qF -- "$2" && say "[disk] $1 has: $2" || {
        on_disk "$1" | tail -40 | sed "s|^|  $1 : |"
        die "[disk] $1 lacks: $2"
    }
}

# gone PATH: the boot left no such file.
gone() {
    on_disk "$1" >/dev/null && die "[disk] $1 is still there"
    say "[disk] $1 is gone"
}

# newest NAME: the newest valid-looking boot record (#229) names NAME.
newest() {
    local f best=-1 name="" seq p
    for f in /stormboot/boot.a /stormboot/boot.b; do
        # A slot not yet written reads as empty (set -e, pipefail).
        seq=$({ on_disk "$f" || true; } | sed -n 's/^seq //p')
        p=$({ on_disk "$f" || true; } | sed -n 's/^payload //p')
        [[ -n $seq ]] && (( seq > best )) && { best=$seq; name=$p; }
    done
    [[ $name == "$1" ]] && say "[disk] the newest record ($best) names $1" || {
        for f in /stormboot/boot.a /stormboot/boot.b; do { on_disk "$f" || echo "(absent)"; } | sed "s|^|  $f : |"; done
        die "[disk] the newest record names ${name:-nothing}, not $1"
    }
}

# record FILE SEQ PATH PAYLOAD: a boot record (src/bootrec.rs) naming PATH,
# with PAYLOAD's sha256, written here as stormbootx writes one.
record() {
    local body
    body=$(printf 'stormbootx-boot 1\nseq %s\npayload %s\nsha256 %s' "$2" "$3" "$(sha256sum < "$4" | cut -d' ' -f1)")
    { printf '%s\n' "$body"; printf 'check %s\n' "$(printf '%s\n' "$body" | sha256sum | cut -d' ' -f1)"; } > "$1"
}

# uboot NAME EXPECTED...: boot the medium; stop at the payload or a fall-through.
uboot() {
    local name=$1; shift
    local log="$W/u-$name.serial" txt="$W/u-$name.txt"
    : > "$W/stub.log"
    say "[$name] booting the disk (${MEDIUM:-usb}) under OVMF ($accel, up to ${LIMIT}s)"
    qemu-system-x86_64 -machine q35,accel="$accel" -cpu "$host_cpu" -m 1024 \
        -drive if=pflash,format=raw,readonly=on,file="$OVMF_CODE" \
        -drive if=pflash,format=raw,file="$W/update.vars" \
        -fw_cfg name=opt/org.tianocore/IPv4Support,string=no \
        -fw_cfg name=opt/org.tianocore/IPv6Support,string=no \
        -netdev user,id=n0 -device virtio-net-pci,netdev=n0,romfile=,mac=$MAC \
        -drive if=none,id=m0,format=raw,file="$IMG" "${medium[@]}" \
        -display none -serial file:"$log" &
    local qemu=$! t=0
    while kill -0 "$qemu" 2>/dev/null && (( t < LIMIT )); do
        grep -qE "is there a TCP/IP stack in this firmware|no network boot: " "$log" 2>/dev/null \
            && { sleep 2; break; }
        sleep 1; t=$((t + 1))
    done
    kill "$qemu" 2>/dev/null; wait "$qemu" 2>/dev/null || true
    tr -d '\r' < "$log" | sed 's/\x1b\[[0-9;]*[A-Za-z]//g' > "$txt"
    say "[$name] console:"
    { grep -E "^(stormbootx |update|launch|payload|drivers|    \[ *[0-9]+ s\] .*retire|attaching|blockio     : published|RESULT|no network boot|handed down : StormBootUpdate|media|  portal)" "$txt" || true; } \
        | sed 's/^/  | /'
    say "[$name] stub log:"
    { grep boothelpers "$W/stub.log" || echo "(no boothelper requests)"; } | sed 's/^/  > /'
    local fail=0 want
    for want in "$@"; do
        if [[ "$want" == stub:* ]]; then
            grep -qF -- "${want#stub:}" "$W/stub.log" && say "[$name] stub saw: ${want#stub:}" \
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
        sed -n '1,200s/^/  : /p' "$txt"
        die "[$name] expected lines missing"
    fi
}

# Test releases are the running version with a build suffix: a new serial of
# the same release, which the version check (#96) takes.
TV="$VERSION-test"
cp "$EFI" "$W/A.efi"
attached=("blockio     : published on handle" "is there a TCP/IP stack in this firmware")
FIX="$ROOT/tests/fixtures"

# #263: an actual v0.35.0 agent on its original launcher-free layout must
# take a newer signed promotion. Its old startup.nsh is replaced before the
# updater restarts; then both Shell 2.31 and Shell 2.x must launch the new
# medium even with stormbootx_started=yes left in the variable store.
if [[ -n "${LEGACY_EFI:-}" ]]; then
    [[ -s "$LEGACY_EFI" && -x "${LEGACY_ROOT:-}/scripts/build-boot-agent.sh" ]] \
        || die "v0.35.0 update inputs are missing"
    current_img=$IMG
    IMG="$W/legacy.img"
    # v0.35.0's own packaging lays the stick down as v0.35.0 wrote it: no
    # launcher, its stormboot.conf (version = 0.35.0) and its startup.nsh.
    # This checkout's script would refuse the binary for not carrying
    # Cargo.toml's version.
    "$LEGACY_ROOT/scripts/build-boot-agent.sh" --binary "$LEGACY_EFI" \
        --engine 10.0.2.2 --api-port "$PORT" --port "$NVME_PORT" --nsid 1 \
        --ntp "10.0.2.2:$NTP_PORT" --update "$URL" --output "$IMG" >/dev/null
    same /startup.nsh "$LEGACY_ROOT/media/startup.nsh.crlf"
    release 4 "$UPDATE_KEY"
    uboot legacy-0350 \
        "stormbootx 0.35.0" \
        "update      : v0.35.0 -> v$TV" \
        "restarting into it" \
        "stormbootx $VERSION" \
        "not:does not verify"
    same /startup.nsh "$W/rel4/startup.nsh"
    same /EFI/BOOT/BOOTX64.EFI "$W/rel4/EFI/BOOT/BOOTX64.EFI"
    state_has "serial = 4"
    for shell in old ovmf; do
        MEDIA_DISK=1 STALE_GUARD=1 LAYOUT=cd-last \
            START_ONLY_BANNER="stormbootx $VERSION" \
            "$ROOT/tests/shell-ovmf.sh" "$IMG" "$shell" "stormbootx $VERSION"
    done
    IMG=$current_img
    cp "$OVMF_VARS" "$W/update.vars"
fi

# #148: `update =` names a host. It is looked up at the lease's DNS server
# (slirp's 10.0.2.3), which needs the check to wait for DHCP: it ran before
# any lease and printed `none in the lease` on every metal boot. A .invalid
# name never resolves, so nothing is fetched or written. In local.conf,
# which wins over stormboot.conf and is deleted after.
printf 'update = http://update.stormbootx.invalid:%s/api/v1/boothelpers/stormbootx-test\r\n' "$PORT" > "$W/local.conf"
mcopy -o -i "$IMG@@$OFF" "$W/local.conf" ::/stormboot/local.conf
uboot named "${attached[@]}" \
    "update      : update.stormbootx.invalid has no address at DNS server 10.0.2.3" \
    "not:none in the lease" \
    "not-stub:GET /api/v1/boothelpers/"
mdel -i "$IMG@@$OFF" ::/stormboot/local.conf
same /EFI/BOOT/BOOTX64.EFI "$W/A.efi"
log_has /stormboot/last.log "update      : update.stormbootx.invalid has no address at DNS server 10.0.2.3"
log_has /stormboot/last.log "claim       : "

# stormcentral's own promotion, its signature as stormcentral serves it (hex).
# The binary must believe it (release key, not the test key). It is serial 1
# = v0.14.0, older than this binary, so it is declined (#96): nothing is
# fetched or written but the floor, `min = 1`, in the state file.
rm -rf "$W/serve"; mkdir -p "$W/serve"
cp "$FIX/stormcentral-rustnic-serial1.manifest" "$W/serve/current"
cp "$FIX/stormcentral-rustnic-serial1.sig" "$W/serve/current.sig"
uboot real "${attached[@]}" \
    "last log    : this start's console is kept in \\stormboot\\last.log (the previous start's is " \
    "stub:\"last_log\":\"stormbootx " \
    "stub:,\"log\":\"stormbootx " \
    "stub:agent kept: " \
    "not-stub:\"trial_log\":" \
    "update      : current (running v$VERSION; serial 1 offers v0.14.0, which is older); not taken" \
    "stub:GET /api/v1/boothelpers/stormbootx-test/current.sig" \
    "stub:\"commit\":\"update-test\",\"api_port\":9180,\"" \
    "not:does not verify" \
    "not:signed manifest refused" \
    "not-stub:GET /api/v1/boothelpers/stormbootx-test/files/"
same /EFI/BOOT/BOOTX64.EFI "$W/A.efi"
state_has "serial = 0"
state_has "min = 1"
# Again: declined before, without a second write.
uboot realagain "${attached[@]}" \
    "update      : current (running v$VERSION; serial 1 offers v0.14.0, declined here before)"
same /EFI/BOOT/BOOTX64.EFI "$W/A.efi"
state_has "min = 1"

release 5 "$W/other.pem" driver
# Two keys: stormcentral's release key (#86) and the test key.
uboot badsig "${attached[@]}" \
    "update      : a TEST key is compiled in" \
    "update      : the manifest at $URL does not verify against the 2 compiled-in key(s); nothing taken" \
    "stub:GET /api/v1/boothelpers/stormbootx-test/current.sig" \
    "not:-> v$TV"
same /EFI/BOOT/BOOTX64.EFI "$W/A.efi"
state_has "serial = 0"
state_has "min = 1"

release 5 "$UPDATE_KEY" driver
# #237 (9ddc02f6bbad): the medium names the machine (`name =`), the release's
# stormboot.conf does not, so the name moves to local.conf; here
# local.conf.new is a directory and cannot be written. The update must stop
# with nothing changed: no trial, the old set and its stormboot.conf (and
# the name) as they were, no .new left.
mcopy -o -i "$IMG@@$OFF" ::/stormboot/stormboot.conf "$W/conf0"
{ cat "$W/conf0"; printf 'name = idtest\r\n'; } > "$W/conf-named"
mcopy -o -i "$IMG@@$OFF" "$W/conf-named" ::/stormboot/stormboot.conf
mmd -i "$IMG@@$OFF" ::/stormboot/local.conf.new
uboot idfail \
    "update      : could not keep name = idtest in \\stormboot\\local.conf (" \
    "; nothing changed" \
    "not:; restarting into it" \
    "not:on trial"
same /EFI/BOOT/BOOTX64.EFI "$W/A.efi"
same /stormboot/stormboot.conf "$W/conf-named"
gone /stormboot/stormboot.conf.new
gone /EFI/BOOT/BOOTX64.EFI.new
state_has "serial = 0"
mrd -i "$IMG@@$OFF" ::/stormboot/local.conf.new
mcopy -o -i "$IMG@@$OFF" "$W/conf0" ::/stormboot/stormboot.conf

uboot update "${attached[@]}" \
    "-> v$TV (golden-stormbootx-test-5, serial 5), 6 file(s)" \
    "payload     : \\stormboot\\stormbootx.efi, started by the launcher" \
    "; restarting into it" \
    "update      : serial 5 on trial, start 1 of 2; it must reach an attach" \
    "retire.efi not started: LoadImage" \
    "update      : serial 5 passed its trial (attached); it stays" \
    "handed down : StormBootUpdate = good:5  (attributes 0x6)" \
    "stub:GET /api/v1/boothelpers/stormbootx-test/files/EFI/BOOT/BOOTX64.EFI" \
    "stub:\"commit\":\"update-test\"" \
    "stub:\"update_serial\":5,\"update\":\"trial:5:1\",\"api_port\":9180,\""
# The migration (#229): the launcher in BOOTX64.EFI, the old stormbootx its
# .prev, the release's stormbootx beside it; no record yet.
same /EFI/BOOT/BOOTX64.EFI "$W/rel5/EFI/BOOT/BOOTX64.EFI"
same /EFI/BOOT/BOOTX64.EFI.prev "$W/A.efi"
same /stormboot/stormbootx.efi "$W/rel5/stormboot/stormbootx.efi"
gone /stormboot/boot.a
same /stormboot/stormboot.conf "$W/rel5/stormboot/stormboot.conf"
same /stormboot/drivers/README.txt "$W/rel5/stormboot/drivers/README.txt"
same /stormboot/drivers/retire.efi "$W/rel5/stormboot/drivers/retire.efi"
same /startup.nsh "$W/rel5/startup.nsh"
state_has "serial = 5"
state_has "min = 5"

uboot current "${attached[@]}" \
    "update      : current (serial 5, v$TV)" \
    "not:differs from this medium's launcher" \
    "handed down : StormBootUpdate = serial:5  (attributes 0x6)" \
    "stub:\"update_serial\":5,\"update\":\"serial:5\",\"api_port\":9180,\"" \
    "not:restarting into it" \
    "not:on trial"

# Canaries: serial 6 is for one other machine only, then for this one. It no
# longer carries retire.efi, so taking it retires that driver.
release 6 "$UPDATE_KEY" canary=52:54:00:00:00:01
uboot notcanary "${attached[@]}" \
    "update      : serial 6 is for its 1 canaries only; not this machine" \
    "handed down : StormBootUpdate = serial:5  (attributes 0x6)" \
    "not:restarting into it"
same /EFI/BOOT/BOOTX64.EFI "$W/rel5/EFI/BOOT/BOOTX64.EFI"
state_has "serial = 5"

release 6 "$UPDATE_KEY" canary=52:54:00:00:00:01 canary=$MAC
uboot canary "${attached[@]}" \
    "-> v$TV (golden-stormbootx-test-6, serial 6), 4 file(s)" \
    "payload     : \\stormboot\\payload\\6.efi, started by the launcher" \
    ", 1 driver(s) retired; restarting into it" \
    "update      : serial 6 on trial, start 1 of 2; it must reach an attach" \
    "update      : serial 6 passed its trial (attached); it stays" \
    "handed down : StormBootUpdate = good:6  (attributes 0x6)"
# Through the launcher (#229): the new stormbootx under its own name, the
# record naming it, the last known good kept, the launcher as it was.
same /EFI/BOOT/BOOTX64.EFI "$W/rel5/EFI/BOOT/BOOTX64.EFI"
same /stormboot/payload/6.efi "$W/rel6/stormboot/stormbootx.efi"
same /stormboot/stormbootx.efi "$W/rel5/stormboot/stormbootx.efi"
newest stormboot/payload/6.efi
same /stormboot/drivers/retire.efi.prev "$W/rel5/stormboot/drivers/retire.efi"
on_disk /stormboot/drivers/retire.efi >/dev/null && die "[disk] retire.efi is still loadable"
say "[disk] /stormboot/drivers/retire.efi is gone (retired to .prev)"
state_has "serial = 6"
state_has "min = 6"

# A release larger than the medium: refused for room before anything is
# written. Its big.bin is the whole ESP, so no free space can hold it.
release 7 "$UPDATE_KEY" big=$((4 << 20))
uboot short "${attached[@]}" \
    "update      : serial 7 needs " \
    "KB free; nothing written" \
    "not:restarting into it"
newest stormboot/payload/6.efi
gone /stormboot/payload/7.efi
on_disk /stormboot/big.bin >/dev/null && die "[disk] big.bin was written"
on_disk /stormboot/big.bin.new >/dev/null && die "[disk] big.bin.new was left behind"
state_has "serial = 6"

release 8 "$UPDATE_KEY" bad
uboot bad1 \
    "-> v$TV (golden-stormbootx-test-8, serial 8), 4 file(s)" \
    "payload     : \\stormboot\\payload\\8.efi, started by the launcher" \
    "update      : serial 8 on trial, start 1 of 2; it must reach an attach" \
    "no network boot: " \
    "not:passed its trial"
# Two payloads, never more: the running one (6) and the new one (8); the
# one before (stormbootx.efi, serial 5's) pruned.
same /stormboot/payload/8.efi "$W/rel8/stormboot/stormbootx.efi"
same /stormboot/payload/6.efi "$W/rel6/stormboot/stormbootx.efi"
gone /stormboot/stormbootx.efi
newest stormboot/payload/8.efi
state_has "trial = 8 1"
state_has "prev = 6"
state_has "payload = stormboot/payload/8.efi"
state_has "good = stormboot/payload/6.efi"

uboot bad2 \
    "update      : serial 8 on trial, start 2 of 2; it must reach an attach" \
    "update      : serial 8 is on trial; nothing new until it ends" \
    "no network boot: " \
    "not:passed its trial"
state_has "trial = 8 2"
log_has /stormboot/last.log "update      : serial 8 on trial, start 2 of 2; it must reach an attach"
log_has /stormboot/last.log "no network boot: "

# #229: a rollback that cannot finish keeps its journal. README.txt.prev is
# read-only, so the firmware's FAT will not open it to rename it back: the
# other files come back, the state keeps the trial (start 3: unfinished) and
# every changed path, and nothing half restored is chain-loaded.
mattrib -i "$IMG@@$OFF" +r ::/stormboot/drivers/README.txt.prev
uboot held \
    "update      : serial 8 started 2 times and never attached; putting serial 6 back" \
    "stormboot/drivers/README.txt: " \
    "update      : 3 file(s) put back, 1 not; the next start finishes it. Nothing is started from a set half put back: this start goes on" \
    "last log    : serial 8's last start (" \
    "not:starting the restored"
state_has "trial = 8 3"
state_has "prev = 6"
state_has "failed = 8"
on_disk /stormboot/state | grep -q '^files = .*stormboot/drivers/README.txt' \
    && say "[disk] state: README.txt still in the journal" || die "[disk] the journal lost README.txt"
newest stormboot/payload/6.efi
gone /stormboot/payload/8.efi
state_has "payload = stormboot/payload/8.efi"
same /stormboot/drivers/README.txt.prev "$W/rel6/stormboot/drivers/README.txt"
log_has /stormboot/trial.log "update      : serial 8 on trial, start 2 of 2; it must reach an attach"
mattrib -i "$IMG@@$OFF" -r ::/stormboot/drivers/README.txt.prev

# The next start (serial 6's binary, back in place) finishes it and starts
# the restored set.
uboot revert "${attached[@]}" \
    "update      : putting serial 6 back in place of serial 8 did not finish on an earlier start; finishing it" \
    "update      : 2 file(s) put back; starting the restored \\EFI\\BOOT\\BOOTX64.EFI" \
    "payload     : \\stormboot\\payload\\6.efi, started by the launcher" \
    "not:started 2 times and never attached" \
    "update      : serial 8 failed its trial on this medium; staying on serial 6 until a newer one" \
    "handed down : StormBootUpdate = failed:8  (attributes 0x6)" \
    "stub:\"update_serial\":6,\"update\":\"failed:8\",\"api_port\":9180,\"trial_log\":\"stormbootx " \
    "not:last log    : serial 8's last start (" \
    "stub:no network boot: " \
    "stub:agent kept: " \
    "not:passed its trial"
log_has /stormboot/trial.log "update      : serial 8 on trial, start 2 of 2; it must reach an attach"
log_has /stormboot/trial.log "no network boot: "
log_has /stormboot/last.log "update      : serial 8 failed its trial on this medium; staying on serial 6 until a newer one"
newest stormboot/payload/6.efi
gone /stormboot/payload/8.efi
same /stormboot/stormboot.conf "$W/rel6/stormboot/stormboot.conf"
same /startup.nsh "$W/rel6/startup.nsh"
same /stormboot/drivers/README.txt "$W/rel6/stormboot/drivers/README.txt"
state_has "serial = 6"
state_has "failed = 8"

# #229, finding 1e8c7deb4259: power lost after the trial was recorded and
# before the record named its payload. The new payload is on the disk and in
# the state, and nothing points at it: the launcher starts the last known
# good (payload\6.efi), which sees the trial's payload did not start and
# puts serial 6 back, deleting payload\9.efi.
cp "$W/rel6/stormboot/stormbootx.efi" "$W/p9.efi"
printf 'stormbootx-update-test serial 9 (cut)\n' >> "$W/p9.efi"
mcopy -o -i "$IMG@@$OFF" "$W/p9.efi" ::/stormboot/payload/9.efi
printf '# a trial cut short (update-boots.sh)\nserial = 9\nmin = 6\nfailed = 8\ntrial = 9 0\nprev = 6\npayload = stormboot/payload/9.efi\ngood = stormboot/payload/6.efi\n' > "$W/state9"
mcopy -o -i "$IMG@@$OFF" "$W/state9" ::/stormboot/state
uboot cut "${attached[@]}" \
    "payload     : \\stormboot\\payload\\6.efi, started by the launcher" \
    "update      : serial 9's payload \\stormboot\\payload\\9.efi did not start (this is \\stormboot\\payload\\6.efi); putting serial 6 back" \
    "update      : 1 file(s) put back; starting the restored \\EFI\\BOOT\\BOOTX64.EFI" \
    "not:on trial, start"
gone /stormboot/payload/9.efi
newest stormboot/payload/6.efi
state_has "serial = 6"
state_has "failed = 9"
on_disk /stormboot/state | grep -q '^payload' && die "[disk] the state still names a trial payload"
say "[disk] state: no trial payload"

# The launcher alone (#229), on a fresh launcher medium with no update =:
# records written here. payload\9.efi is stormbootx with a tail, so which
# file ran is the console's `payload :` line.
IMG="$W/launch.img"
"$ROOT/scripts/build-boot-agent.sh" --binary "$EFI" --engine 10.0.2.2 --api-port "$PORT" \
    --port "$NVME_PORT" --nsid 1 --ntp "10.0.2.2:$NTP_PORT" --output "$IMG" >/dev/null
cp "$OVMF_VARS" "$W/update.vars"
cp "$EFI" "$W/l9.efi"
printf 'stormbootx-launch-test payload 9\n' >> "$W/l9.efi"
mmd -i "$IMG@@$OFF" ::/stormboot/payload
mcopy -i "$IMG@@$OFF" "$W/l9.efi" ::/stormboot/payload/9.efi
record "$W/boot.a" 1 stormboot/stormbootx.efi "$EFI"
record "$W/boot.b" 2 stormboot/payload/9.efi "$W/l9.efi"
mcopy -o -i "$IMG@@$OFF" "$W/boot.a" ::/stormboot/boot.a
mcopy -o -i "$IMG@@$OFF" "$W/boot.b" ::/stormboot/boot.b
uboot launch-newest "${attached[@]}" \
    "payload     : \\stormboot\\payload\\9.efi, started by the launcher" \
    "not:launch      : "
# The newest record torn (a write cut short): the older one is followed.
head -c 70 "$W/boot.b" > "$W/boot.b.torn"
mcopy -o -i "$IMG@@$OFF" "$W/boot.b.torn" ::/stormboot/boot.b
uboot launch-torn "${attached[@]}" \
    "launch      : \\stormboot\\boot.b is not a whole record; ignored" \
    "payload     : \\stormboot\\stormbootx.efi, started by the launcher"
# The newest record whole, its payload not what it names.
mcopy -o -i "$IMG@@$OFF" "$W/boot.b" ::/stormboot/boot.b
printf 'x' >> "$W/l9.efi"
mcopy -o -i "$IMG@@$OFF" "$W/l9.efi" ::/stormboot/payload/9.efi
uboot launch-hash "${attached[@]}" \
    "launch      : \\stormboot\\payload\\9.efi does not match its record's sha256 (" \
    "payload     : \\stormboot\\stormbootx.efi, started by the launcher"
# No record at all: the shipped stormbootx, with nothing to say.
mdel -i "$IMG@@$OFF" ::/stormboot/boot.a ::/stormboot/boot.b
uboot launch-none "${attached[@]}" \
    "payload     : \\stormboot\\stormbootx.efi, started by the launcher" \
    "not:launch      : "

# #185: the same update and trial on the -usb.img's FAT32 ESP (a fresh medium
# and a fresh floor): rename, write and free-space through the firmware's FAT.
IMG="$W/media32.img"
"$ROOT/scripts/build-boot-agent.sh" --binary "$EFI" --engine 10.0.2.2 --api-port "$PORT" \
    --port "$NVME_PORT" --nsid 1 --ntp "10.0.2.2:$NTP_PORT" --update "$URL" \
    --size 64 --fat 32 --output "$IMG" >/dev/null
cp "$OVMF_VARS" "$W/update.vars"
release 5 "$UPDATE_KEY"
uboot fat32 "${attached[@]}" \
    "-> v$TV (golden-stormbootx-test-5, serial 5), " \
    "update      : serial 5 passed its trial (attached); it stays"
same /EFI/BOOT/BOOTX64.EFI "$W/rel5/EFI/BOOT/BOOTX64.EFI"
same /stormboot/payload/5.efi "$W/rel5/stormboot/stormbootx.efi"
same /stormboot/stormbootx.efi "$W/A.efi"
newest stormboot/payload/5.efi
same /stormboot/stormboot.conf "$W/rel5/stormboot/stormboot.conf"
state_has "serial = 5"

# #289: stormbootx started from an ISO updates the sticks beside it. A CD
# (the BMC's virtual one, on metal) and three USB sticks: a real v0.35.0 with
# no launcher and no state, one in the launcher layout, and a pinned one. The
# ISO's boot takes serial 5 to the first two as they would themselves, says
# why it leaves the third, and goes on to its own attach. A second ISO boot
# changes nothing (both on trial). Then each stick, alone, passes its trial.
# Beside them (#289) the real layouts of the releases on the blades' sticks:
# v0.12.0 (no version line, no update =), v0.24.0 and v0.43.0.
ISO="$W/restick.iso"
"$ROOT/scripts/build-boot-agent.sh" --iso "${agent[@]}" --output "$ISO" >/dev/null
OLD_STICK="$W/stick-old.img" NEW_STICK="$W/stick-new.img" PIN_STICK="$W/stick-pin.img"
if [[ -n "${LEGACY_EFI:-}" ]]; then
    old_v=0.35.0
    "$LEGACY_ROOT/scripts/build-boot-agent.sh" --binary "$LEGACY_EFI" \
        --engine 10.0.2.2 --api-port "$PORT" --port "$NVME_PORT" --nsid 1 \
        --ntp "10.0.2.2:$NTP_PORT" --update "$URL" --output "$OLD_STICK" >/dev/null
else
    old_v=$VERSION
    "$ROOT/scripts/build-boot-agent.sh" "${agent[@]}" --no-launcher --output "$OLD_STICK" >/dev/null
fi
"$ROOT/scripts/build-boot-agent.sh" "${agent[@]}" --size 64 --fat 32 --output "$NEW_STICK" >/dev/null
"$ROOT/scripts/build-boot-agent.sh" "${agent[@]}" --output "$PIN_STICK" >/dev/null
printf 'update = off\r\n' > "$W/local.conf"
mcopy -o -i "$PIN_STICK@@$OFF" "$W/local.conf" ::/stormboot/local.conf
# OLD_RELEASES (update-ovmf.sh): a directory with <version>/stormbootx.efi and
# <version>/src, each release's own binary and packaging script.
blade_sticks=() blade_vers=() blade_args=() blade_want=()
for v in ${OLD_RELEASES:+0.12.0 0.24.0 0.43.0}; do
    s="$W/stick-$v.img" o=(--binary "$OLD_RELEASES/$v/stormbootx.efi" --engine 10.0.2.2 --api-port "$PORT"
                           --port "$NVME_PORT" --nsid 1 --ntp "10.0.2.2:$NTP_PORT")
    said=$v
    if [[ $v == 0.12.0 ]]; then said=0.0.0; else o+=(--update "$URL"); fi
    "$OLD_RELEASES/$v/src/scripts/build-boot-agent.sh" "${o[@]}" --output "$s" >/dev/null
    blade_args+=(-drive "if=none,id=b${#blade_sticks[@]},format=raw,file=$s"
                 -device "usb-storage,bus=xhci.0,drive=b${#blade_sticks[@]},removable=on,bootindex=$((5 + ${#blade_sticks[@]}))")
    blade_sticks+=("$s"); blade_vers+=("$v")
    blade_want+=(": v$said -> v$TV (golden-stormbootx-test-5, serial 5), ")
done
sha256sum "$PIN_STICK" "$ISO" > "$W/restick.before"
release 5 "$UPDATE_KEY"
cp "$OVMF_VARS" "$W/update.vars"
stick_alone=("${medium[@]}")
IMG=$OLD_STICK
medium=(-device virtio-scsi-pci,id=rs0
        -drive if=none,id=rcd,media=cdrom,readonly=on,format=raw,file="$ISO"
        -device scsi-cd,bus=rs0.0,drive=rcd,bootindex=1
        -device qemu-xhci,id=xhci,p2=8,p3=8
        -device usb-storage,bus=xhci.0,drive=m0,removable=on,bootindex=2
        -drive if=none,id=m1,format=raw,file="$NEW_STICK"
        -device usb-storage,bus=xhci.0,drive=m1,removable=off,bootindex=3
        -drive if=none,id=m2,format=raw,file="$PIN_STICK"
        -device usb-storage,bus=xhci.0,drive=m2,removable=on,bootindex=4
        "${blade_args[@]}")
uboot restick "${attached[@]}" \
    "update      : the boot medium is read-only (an ISO or virtual media); not updated" \
    ": v$old_v -> v$TV (golden-stormbootx-test-5, serial 5), " \
    ": v$VERSION -> v$TV (golden-stormbootx-test-5, serial 5), " \
    "; its trial starts when the machine boots from it" \
    ": pinned (update = off); left as it is" \
    "${blade_want[@]}" \
    "not:restarting into it" \
    "not:on trial, start"
[[ $(grep -c "^update      : stick .* -> v$TV " "$W/u-restick.txt") == $((2 + ${#blade_sticks[@]})) ]] \
    || die "[restick] not every stick but the pinned one updated"
same /EFI/BOOT/BOOTX64.EFI "$W/rel5/EFI/BOOT/BOOTX64.EFI"
same /stormboot/stormbootx.efi "$W/rel5/stormboot/stormbootx.efi"
same /stormboot/drivers/README.txt "$W/rel5/stormboot/drivers/README.txt"
same /startup.nsh "$W/rel5/startup.nsh"
state_has "trial = 5 0"
IMG=$NEW_STICK
same /EFI/BOOT/BOOTX64.EFI "$W/tree0/EFI/BOOT/BOOTX64.EFI"
same /stormboot/payload/5.efi "$W/rel5/stormboot/stormbootx.efi"
newest stormboot/payload/5.efi
state_has "trial = 5 0"
state_has "good = stormboot/stormbootx.efi"
for s in "${blade_sticks[@]}"; do
    IMG=$s
    say "[restick] $(basename "$s")"
    same /EFI/BOOT/BOOTX64.EFI "$W/rel5/EFI/BOOT/BOOTX64.EFI"
    same /stormboot/stormbootx.efi "$W/rel5/stormboot/stormbootx.efi"
    same /stormboot/stormboot.conf "$W/rel5/stormboot/stormboot.conf"
    state_has "trial = 5 0"
done
IMG=$OLD_STICK
sha256sum "$OLD_STICK" "$NEW_STICK" "${blade_sticks[@]}" >> "$W/restick.before"
uboot restickagain "${attached[@]}" \
    ": serial 5 is on trial; nothing new until the machine has booted from it" \
    "not: -> v$TV"
sha256sum -c --quiet "$W/restick.before" || die "[restick] the ISO, the pinned stick or a stick on trial changed"
say "[restick] the ISO and the pinned stick are as they were, and a stick on trial is not written"
medium=("${stick_alone[@]}")
for stick in "$OLD_STICK" "$NEW_STICK" "${blade_sticks[@]}"; do
    IMG=$stick
    cp "$OVMF_VARS" "$W/update.vars"
    uboot "$(basename "$stick" .img)" "${attached[@]}" \
        "stormbootx $VERSION" \
        "update      : serial 5 on trial, start 1 of 2; it must reach an attach" \
        "update      : serial 5 passed its trial (attached); it stays"
    state_has "serial = 5"
done

# #289, forge1's stick: a machine that is its own forge never attaches, so a
# trial that waited for an attach failed every release there (serial 18, on
# 2026-12-25 and 26). `portal =` is the guest's own lease (10.0.2.15) and the
# local disk boots: the release is taken and passes its trial. The same medium
# with no disk that boots must not pass it.
truncate -s 40M "$W/own-disk.img"
printf 'label: gpt\nstart=2048, size=32768, type=C12A7328-F81F-11D2-BA4B-00A0C93EC93B\n' \
    | sfdisk --quiet "$W/own-disk.img"
rm -f "$W/own-esp.img"
mkfs.fat -C -F 16 -n LOCALESP "$W/own-esp.img" 16384 >/dev/null
mmd -i "$W/own-esp.img" ::/EFI ::/EFI/BOOT
mcopy -i "$W/own-esp.img" "$PAYLOAD" ::/EFI/BOOT/BOOTX64.EFI
dd if="$W/own-esp.img" of="$W/own-disk.img" bs=1M seek=1 conv=notrunc status=none
IMG="$W/own.img"
"$ROOT/scripts/build-boot-agent.sh" "${agent[@]}" --output "$IMG" >/dev/null
printf 'portal = 10.0.2.15\r\n' > "$W/local.conf"
mcopy -o -i "$IMG@@$OFF" "$W/local.conf" ::/stormboot/local.conf
cp "$OVMF_VARS" "$W/update.vars"
uboot own-nodisk \
    "update      : serial 5 on trial, start 1 of 2; it must reach an attach" \
    "it is its own forge, nothing claimed, and no local disk boots (" \
    "not:passed its trial" \
    "not-stub:/claim"
state_has "trial = 5 1"
medium=("${stick_alone[@]}" -drive "if=none,id=own,format=raw,file=$W/own-disk.img"
        -device virtio-blk-pci,drive=own,bootindex=5)
uboot own-forge \
    "update      : serial 5 on trial, start 2 of 2; it must reach an attach" \
    "portal      : 10.0.2.15 is this machine's own address; its engine is not up before its OS" \
    "update      : serial 5 passed its trial (this machine is its own forge and its local disk boots); it stays" \
    "no network boot: the portal 10.0.2.15 is this machine's own address: it is its own forge, nothing claimed" \
    "not-stub:/claim"
state_has "serial = 5"
on_disk /stormboot/state | grep -q '^trial' && die "[own-forge] the state still has a trial"
medium=("${stick_alone[@]}")
