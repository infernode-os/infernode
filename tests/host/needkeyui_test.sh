#!/bin/bash
#
# tests/host/needkeyui_test.sh
#
# The user asked whether to allow a TLS server that is not CNSA's, in
# Lucifer (auth/needkeyui, wm/needkey; tls(2), factotum(4)'s
# proto=cnsaexempt).  A headless Lucifer in CNSA mode, its boot's
# needkeyui holding factotum's needkey, and a P-256 server (OpenSSL):
#   1. a CNSA client's connection makes a question: an app of its own in
#      the presentation zone (needkey), shown (presentation/current)
#   2. Allow clicked (/dev/pointer): the client told "allowed now: connect
#      again", the key factotum's, the question gone, the next connection
#      taken
#   3. Deny clicked, in another boot: refused, no key, the question gone
#
# The buttons are where Lucifer puts them at 1024x768 (Allow 646,742,
# Deny 720,742): tests/host/needkeyui_test.sh -v writes a screenshot.
# Needs the SDL emulator.
#
# Run from project root: ./tests/host/needkeyui_test.sh [-v]
#

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
. "$(dirname "$0")/common.sh"
VERBOSE=
[[ "${1:-}" == -v ]] && VERBOSE=1

[[ -x "$EMU" ]] || { echo "SKIP: emu not found at $EMU"; exit 77; }
for f in dis/auth/needkeyui.dis dis/wm/needkey.dis dis/auth/proto/cnsaexempt.dis dis/tests/tlsclient.dis; do
    [[ -f "$ROOT/$f" ]] || { echo "SKIP: $f not built"; exit 77; }
done
if ! strings "$EMU" 2>/dev/null | grep -q SDL_Init; then
    echo "SKIP: $EMU is a headless build and has no display"; exit 77
fi
command -v openssl >/dev/null || { echo "SKIP: openssl not found"; exit 77; }

D=$(mktemp -d)
PIDS=
trap 'for p in $PIDS; do kill $p 2>/dev/null; done; rm -rf "$D"' EXIT
cd "$ROOT"

openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes \
    -keyout "$D/k.pem" -out "$D/c.pem" -days 2 -subj /CN=localhost \
    -addext subjectAltName=DNS:localhost 2>/dev/null ||
    { echo "FAIL: openssl made no certificate"; exit 1; }
PORT=$((24000 + $$ % 2000))
openssl s_server -accept $PORT -cert "$D/c.pem" -key "$D/k.pem" -www -quiet >/dev/null 2>&1 &
PIDS="$PIDS $!"

# run <name> <x>: a headless Lucifer in CNSA mode with a home of its own;
# a CNSA connection made, the button at x,742 clicked
run() {
    mkdir -p "$D/$1"
    HOME="$D/$1" SDL_VIDEODRIVER=dummy CNSAMODE=1 with_timeout 120 "$EMU" -c1 \
        -pheap=1024m -pmain=1024m -pimage=1024m -g1024x768 -r"$ROOT" \
        /dis/sh.dis -l -c "skiplogon=1; run /lib/lucifer/boot.sh & sleep 45
/dis/tests/tlsclient.dis tcp!127.0.0.1!$PORT > /tmp/first &
sleep 8
echo '<<< asked'; ls /mnt/ui/activity/0/presentation; cat /mnt/ui/activity/0/presentation/current; echo; echo '>>> asked'
scap /tmp/asked.img
echo m $2 742 > /dev/pointer; echo m $2 742 1 > /dev/pointer; echo m $2 742 0 > /dev/pointer
sleep 3
echo '<<< first'; cat /tmp/first; echo '>>> first'
echo '<<< keys'; cat /mnt/factotum/ctl; echo '>>> keys'
echo '<<< after'; ls /mnt/ui/activity/0/presentation; echo '>>> after'
echo '<<< second'; /dis/tests/tlsclient.dis tcp!127.0.0.1!$PORT; echo '>>> second'
echo halt > /dev/sysctl" </dev/null >"$D/$1.log" 2>&1
    [[ -n "$VERBOSE" ]] && { echo "== $1"; cat "$D/$1.log"; python3 tools/p9img2png.py "$D/$1/tmp/asked.img" "/tmp/needkeyui_$1.png" 2>/dev/null; }
}

fails=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; fails=$((fails+1)); }
section() { sed -n "/^<<< $2/,/^>>> $2/p" "$D/$1.log" | sed '1d;$d'; }

run allow 646
if section allow asked | grep -q 'presentation/needkey$' && section allow asked | grep -qx needkey; then
    pass "a question made in the presentation zone, and shown"
else
    fail "no question shown: $(section allow asked)"
fi
if section allow first | grep -q 'allowed now: connect again'; then
    pass "Allow: the client told to connect again"
else
    fail "Allow: the client: $(section allow first)"
fi
section allow keys | grep -q 'proto=cnsaexempt' && section allow keys | grep -q 'server=localhost' &&
    pass "Allow: the key is factotum's" || fail "Allow: keys: $(section allow keys)"
section allow after | grep -q needkey && fail "Allow: the question stayed" || pass "Allow: the question gone"
section allow second | grep -q 'HANDSHAKE-OK' && pass "Allow: the next connection taken" ||
    fail "Allow: the next connection: $(section allow second)"

run deny 720
if section deny first | grep -q 'is not allowed' && ! section deny second | grep -q 'HANDSHAKE-OK'; then
    pass "Deny: refused"
else
    fail "Deny: $(section deny first) / $(section deny second)"
fi
section deny keys | grep -q cnsaexempt && fail "Deny: a key was made" || pass "Deny: no key"
section deny after | grep -q needkey && fail "Deny: the question stayed" || pass "Deny: the question gone"

if [[ $fails -ne 0 ]]; then
    [[ -n "$VERBOSE" ]] || for f in allow deny; do echo "== $f"; tail -40 "$D/$f.log"; done
    exit 1
fi
echo "needkeyui_test: PASS"
