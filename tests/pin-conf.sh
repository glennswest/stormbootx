#!/bin/bash
# tests/pin-conf.sh STORMBOOTX.EFI (#275): a pinned medium's stormboot.conf is
# written as the script reads, and writing it runs nothing.
#
# build-boot-agent.sh writes stormboot.conf through unquoted heredocs, which
# expand $VARS, and so also run anything in backquotes or $( ). A backquoted
# `claim = no` in the --pin comment did: bash ran `claim`, printed
# "claim: command not found" and left a hole in the comment on every pinned
# medium. Two checks:
#   1. no stormboot.conf heredoc (<<CONF) in the script holds a backquote or
#      $( in its text (the static rule; the sfdisk heredoc's $(seed_guid …) is
#      meant);
#   2. --pin builds a stick with no bash error (`…: line N: …`) on stderr, and
#      its stormboot.conf
#      carries the comment whole and the pinned values.
set -euo pipefail

say() { printf 'pin-conf: %s\n' "$*"; }
fail() { say "FAIL: $*"; exit 1; }

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BIN=${1:?usage: tests/pin-conf.sh STORMBOOTX.EFI}
[[ -s "$BIN" ]] || fail "no $BIN"
SCRIPT="$ROOT/scripts/build-boot-agent.sh"

# 1. Every stormboot.conf heredoc: no command substitution in its text.
n=$(grep -c '<<CONF$' "$SCRIPT")
(( n > 0 )) || fail "no <<CONF heredoc in $SCRIPT: the check has nothing to read"
bad=$(awk '
    /<<CONF$/ { h = 1; next }
    h && $0 == "CONF" { h = 0; next }
    h && (index($0, "`") || index($0, "$(")) { print FILENAME ":" NR ": " $0 }
' "$SCRIPT")
[[ -z "$bad" ]] || fail "command substitution in a heredoc's text:
$bad"
say "ok: no backquote or \$( in the text of build-boot-agent.sh's $n stormboot.conf heredocs"

# 2. A pinned stick.
W=$(mktemp -d "${TMPDIR:-/tmp}/pin-conf.XXXXXX")
trap 'rm -rf "$W"' EXIT
"$SCRIPT" --pin --portal 10.9.0.20 --port 4420 --nqn nqn.2026-12.lo.test:pin --nsid 3 \
    --binary "$BIN" --tree "$W/tree" --output "$W/pin.img" >"$W/out" 2>"$W/err" \
    || { cat "$W/out" "$W/err"; fail "build-boot-agent.sh --pin failed"; }
if grep -qE 'build-boot-agent\.sh: line [0-9]+:' "$W/err"; then
    sed 's/^/  stderr | /' "$W/err"
    fail "bash reported an error while build-boot-agent.sh --pin ran"
fi
say "ok: --pin ran with no bash error"

CONF="$W/tree/stormboot/stormboot.conf"
[[ -s "$CONF" ]] || fail "no stormboot.conf in the tree"
# The image's copy is the tree's.
mtype -i "$W/pin.img@@1M" ::/stormboot/stormboot.conf | cmp -s - "$CONF" \
    || fail "the image's stormboot.conf is not the tree's"
for line in \
    '# claims its image by service tag instead. "claim = no" says so: without it' \
    '# the claim is on, and an engine'"'"'s answer (or a "local" intent) would replace' \
    'portal = 10.9.0.20' \
    'port   = 4420' \
    'nqn    = nqn.2026-12.lo.test:pin' \
    'nsid   = 3' \
    'claim  = no'; do
    grep -qxF -- "$line" "$CONF" || { sed 's/^/  conf | /' "$CONF"; fail "stormboot.conf lacks: $line"; }
    say "ok: $line"
done
say PASS
