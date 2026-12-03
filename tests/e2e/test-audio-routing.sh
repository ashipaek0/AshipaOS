#!/usr/bin/env bash
# E2E: ashipaos-audio-routing's real control-lookup logic against a fake
# `amixer` shaped exactly like the real card's output (boot-2026-12-03/,
# where TOHDMITX Switch, TDMOUT_B Gain Enable Switch and all three FRDDR
# SRC 1 EN Switches were off) -- proves the script finds the right numid by
# name and enables it, and that it never touches a control it was not told
# to enable.
set -Eeuo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
SCRIPT="$ROOT/rootfs-overlay/usr/libexec/ashipaos-audio-routing"
fail() { printf 'FAIL: %s\n' "$*" >&2; exit 1; }

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
LOG="$TMP/amixer-calls.log"

# A fake amixer: `controls` lists the real card's shape (unrelated controls
# included, to prove the lookup is exact-name, not first-match); `cset`
# records what it was asked to set, so the test can check exactly that and
# nothing else changed.
mkdir -p "$TMP/bin"
cat >"$TMP/bin/amixer" <<'EOF'
#!/bin/sh
case "$1" in
  -c) shift 2 ;;
esac
case "$1" in
  controls)
    cat <<'LIST'
numid=13,iface=MIXER,name='FRDDR_A SINK 1 SEL'
numid=29,iface=MIXER,name='TOHDMITX Switch'
numid=5,iface=MIXER,name='TDMOUT_B Gain Enable Switch'
numid=31,iface=MIXER,name='TDMOUT_B SRC SEL'
numid=10,iface=MIXER,name='FRDDR_A SRC 1 EN Switch'
numid=16,iface=MIXER,name='FRDDR_B SRC 1 EN Switch'
numid=22,iface=MIXER,name='FRDDR_C SRC 1 EN Switch'
LIST
    ;;
  cset)
    echo "cset $2 $3" >>"$AMIXER_LOG"
    ;;
esac
EOF
chmod +x "$TMP/bin/amixer"

AMIXER_LOG="$LOG" PATH="$TMP/bin:$PATH" bash "$SCRIPT" || fail "the script itself must exit 0"
[[ -f "$LOG" ]] || fail "amixer cset was never called"
grep -qx 'cset numid=29 on' "$LOG" || fail "TOHDMITX Switch (numid=29) was not enabled"
grep -qx 'cset numid=5 on' "$LOG" || fail "TDMOUT_B Gain Enable Switch (numid=5) was not enabled"
grep -qx 'cset numid=10 on' "$LOG" || fail "FRDDR_A SRC 1 EN Switch (numid=10) was not enabled"
grep -qx 'cset numid=16 on' "$LOG" || fail "FRDDR_B SRC 1 EN Switch (numid=16) was not enabled"
grep -qx 'cset numid=22 on' "$LOG" || fail "FRDDR_C SRC 1 EN Switch (numid=22) was not enabled"
[[ "$(wc -l <"$LOG")" -eq 5 ]] || fail "exactly five controls should be touched, got: $(cat "$LOG")"

# A control that does not exist on this card must not crash the script
# (every device-tree variant of this ASoC topology, or a kernel without
# the staging driver quirks, might lack one of these two names).
rm -f "$LOG"
cat >"$TMP/bin/amixer" <<'EOF'
#!/bin/sh
case "$1" in -c) shift 2 ;; esac
case "$1" in
  controls) echo "numid=1,iface=MIXER,name='Something Else'" ;;
  cset) echo "cset $2 $3" >>"$AMIXER_LOG" ;;
esac
EOF
chmod +x "$TMP/bin/amixer"
AMIXER_LOG="$LOG" PATH="$TMP/bin:$PATH" bash "$SCRIPT" || fail "a card missing both controls must not fail the service"
[[ ! -f "$LOG" ]] || fail "nothing should be set when neither control exists"

printf '%s\n' 'PASS: ashipaos-audio-routing E2E'
