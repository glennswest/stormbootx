#!/usr/bin/env bash
# The self-update under OVMF (#83).
#
#   tests/update-ovmf.sh PAYLOAD.EFI
#
# Makes an Ed25519 test key, builds stormbootx with its public half compiled
# in (STORMBOOTX_UPDATE_TEST_KEY; no golden build sets it), and runs
# tests/net-ovmf.sh's stubs with UPDATE_KEY set, which boots the medium (a
# USB stick) ten times through tests/update-boots.sh: stormcentral's own
# signed manifest, a bad signature, an update and its trial, a current boot,
# canaries, a retired driver, a medium short of room, and a release that
# cannot attach failing its trial twice and being put back.
#
# Run it last in a build: the test-key build replaces stormbootx.efi in the
# target dir. Needs what tests/net-ovmf.sh needs, plus openssl (Ed25519) and
# sfdisk. Unprivileged; everything is under $TMPDIR and deleted on exit.
set -euo pipefail

PAYLOAD=${1:?usage: $0 PAYLOAD.EFI}
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
say() { printf 'update-ovmf: %s\n' "$*"; }
command -v openssl >/dev/null || { say "FAIL: openssl is not installed"; exit 1; }

T=$(mktemp -d "${TMPDIR:-/tmp}/update-ovmf.XXXXXX")
trap 'rm -rf "$T"' EXIT
openssl genpkey -algorithm ed25519 -out "$T/key.pem"
PUB=$(openssl pkey -in "$T/key.pem" -pubout -outform DER | tail -c 32 | od -An -tx1 | tr -d ' \n')
[[ ${#PUB} -eq 64 ]] || { say "FAIL: no Ed25519 public key ($PUB)"; exit 1; }
say "test key $PUB"

say "building stormbootx with the test key compiled in"
( cd "$ROOT" && STORMBOOTX_UPDATE_TEST_KEY=$PUB STORMBOOTX_BUILD=update-test \
    cargo build --locked --release --target x86_64-unknown-uefi --bin stormbootx --bin stormbootx-launch )
cp "${CARGO_TARGET_DIR:-$ROOT/target}/x86_64-unknown-uefi/release/stormbootx.efi" "$T/stormbootx-testkey.efi"
# The launcher (#229) beside it, where build-boot-agent.sh looks for it.
cp "${CARGO_TARGET_DIR:-$ROOT/target}/x86_64-unknown-uefi/release/stormbootx-launch.efi" "$T/"

# #263: exercise the oldest stick we promise to update, v0.35.0, with its
# actual binary and startup.nsh. Both releases carry the same freshly made
# test public key; no test key enters a golden.
mkdir "$T/legacy"
LEGACY_REF=ee2943e9b087cf635d08216a7861f0920f0155ed
if ! git -C "$ROOT" rev-parse -q --verify refs/tags/v0.35.0 >/dev/null ||
   ! git -C "$ROOT" cat-file -e "${LEGACY_REF}^{commit}" 2>/dev/null; then
    # sc-build's checkout has no `origin` remote and no tags: fetch the
    # tag from the repository by URL, as build-stormdist.sh does.
    git -C "$ROOT" fetch --no-tags "${STORMBOOTX_REPO:-https://github.com/glennswest/stormbootx}" \
        "refs/tags/v0.35.0:refs/tags/v0.35.0"
fi
[[ $(git -C "$ROOT" rev-parse 'v0.35.0^{}') == "$LEGACY_REF" ]] \
    || { say "FAIL: v0.35.0 is not $LEGACY_REF"; exit 1; }
git -C "$ROOT" archive "$LEGACY_REF" | tar -x -C "$T/legacy"
say "building v0.35.0 with the test key compiled in"
( cd "$T/legacy" && STORMBOOTX_UPDATE_TEST_KEY=$PUB STORMBOOTX_BUILD=legacy-update-test \
    cargo build --locked --release --target x86_64-unknown-uefi --bin stormbootx )
cp "${CARGO_TARGET_DIR:-$ROOT/target}/x86_64-unknown-uefi/release/stormbootx.efi" "$T/stormbootx-0350.efi"
sed 's/$/\r/' "$T/legacy/media/startup.nsh" > "$T/legacy/media/startup.nsh.crlf"

# #289: the releases the blades' sticks carry, as each laid itself down. The
# ISO's boot writes those sticks; their own binaries are never started.
mkdir "$T/old"
for v in 0.12.0 0.24.0 0.43.0; do
    git -C "$ROOT" rev-parse -q --verify "refs/tags/v$v" >/dev/null ||
        git -C "$ROOT" fetch --no-tags "${STORMBOOTX_REPO:-https://github.com/glennswest/stormbootx}" \
            "refs/tags/v$v:refs/tags/v$v"
    mkdir -p "$T/old/$v/src"
    git -C "$ROOT" archive "v$v" | tar -x -C "$T/old/$v/src"
    say "building v$v"
    ( cd "$T/old/$v/src" && STORMBOOTX_BUILD="old-$v" \
        cargo build --locked --release --target x86_64-unknown-uefi --bin stormbootx )
    cp "${CARGO_TARGET_DIR:-$T/old/$v/src/target}/x86_64-unknown-uefi/release/stormbootx.efi" "$T/old/$v/"
done

OLD_RELEASES="$T/old" UPDATE_KEY="$T/key.pem" LEGACY_EFI="$T/stormbootx-0350.efi" \
    LEGACY_ROOT="$T/legacy" \
    "$ROOT/tests/net-ovmf.sh" "$T/stormbootx-testkey.efi" "$PAYLOAD"
