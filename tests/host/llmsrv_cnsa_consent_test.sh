#!/bin/bash
#
# tests/host/llmsrv_cnsa_consent_test.sh
#
# On a machine in CNSA mode (CNSAMODE=1, as the phone apps run), llmsrv
# reaches a backend that speaks public TLS only once the user has
# allowed it, as every program does (tls(2), proto=cnsaexempt in
# factotum(4)): llmsrv is started as Lucifer starts it
# (lib/lucifer/llmsrv.sh) and the user is tests/needkeyanswer.b on
# factotum's needkey.
#
# The backend is the fake LLM API (tests/host/llmclient/fake_llm.py) with
# a P-256 certificate from the test's own CA, bound over /lib/certs:
#   1. no factotum: refused, saying so
#   2. the user allows: the first request is answered (tls(2) says
#      "allowed now: connect again" and llmclient makes the request again,
#      as it does any refused before a byte of the reply), and the next
#      ones, with the user asked once; the key is factotum's
#   3. the user denies: refused, and no key
#
# Run from project root: ./tests/host/llmsrv_cnsa_consent_test.sh [-v]
#

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
. "$(dirname "$0")/common.sh"
VERBOSE=
[[ "${1:-}" == -v ]] && VERBOSE=1

[[ -x "$EMU" ]] || { echo "SKIP: emu not found at $EMU"; exit 77; }
for f in dis/llmsrv.dis dis/sh.dis dis/lib/llmclient.dis dis/auth/factotum.dis \
	dis/auth/proto/cnsaexempt.dis dis/tests/needkeyanswer.dis; do
    [[ -f "$ROOT/$f" ]] || { echo "SKIP: $f not built"; exit 77; }
done
command -v python3 >/dev/null || { echo "SKIP: python3 not found"; exit 77; }
command -v openssl >/dev/null || { echo "SKIP: openssl not found"; exit 77; }

D=$(mktemp -d)
PIDS=
trap 'for p in $PIDS; do kill $p 2>/dev/null; done; rm -rf "$D"' EXIT
cd "$ROOT"

openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes \
    -keyout "$D/ca.key" -out "$D/ca.pem" -days 2 -subj "/CN=testca" 2>/dev/null
openssl req -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes \
    -keyout "$D/srv.key" -out "$D/srv.csr" -subj "/CN=127.0.0.1" 2>/dev/null
printf 'subjectAltName=IP:127.0.0.1\nbasicConstraints=CA:FALSE\n' > "$D/srv.ext"
openssl x509 -req -in "$D/srv.csr" -CA "$D/ca.pem" -CAkey "$D/ca.key" \
    -CAcreateserial -days 2 -extfile "$D/srv.ext" -out "$D/srv.pem" 2>/dev/null
mkdir -p "$D/certs"
openssl x509 -in "$D/ca.pem" -outform der -out "$D/certs/testca.der"
[[ -s "$D/certs/testca.der" && -s "$D/srv.pem" ]] ||
    { echo "FAIL: openssl made no certificates"; exit 1; }

python3 -I "$ROOT/tests/host/llmclient/fake_llm.py" --cert "$D/srv.pem" --key "$D/srv.key" \
    > "$D/ports" 2>"$D/server.err" &
PIDS="$PIDS $!"
for i in $(seq 50); do
    [[ -s "$D/ports" ]] && break
    sleep 0.1
done
PORT=$(sed -n 1p "$D/ports")
[[ -n "$PORT" ]] || { echo "FAIL: the fake API did not start"; cat "$D/server.err"; exit 1; }

mkdir -p "$D/ndb"
printf 'mode=local\nbackend=openai\nurl=https://127.0.0.1:%s/v1\nmodel=mock\n' "$PORT" > "$D/ndb/llm"

# ask <label>: a question in a new session, its answer or error between markers
ask() { echo "echo '<<< $1'; lid=\`{cat /mnt/llm/new}; echo -n 'Say hello.' > /mnt/llm/\$lid/ask; cat /mnt/llm/\$lid/ask >[2=1]; echo; echo '>>> $1'"; }

# run <name> <setup>: an emulator in CNSA mode, llmsrv started by its script
run() {
    CNSAMODE=1 with_timeout 120 "$EMU" -c1 -r"$ROOT" /dis/sh.dis -c "
load std
bind '#U*'$D/certs /lib/certs
bind -b '#U*'$D/ndb /lib/ndb
$2
run /lib/lucifer/llmsrv.sh
$(ask first)
$(ask second)
$(ask third)
echo '<<< keys'; cat /mnt/factotum/ctl >[2] /dev/null; echo '>>> keys'
echo '<<< prompts'; cat /tmp/prompts >[2] /dev/null; echo '>>> prompts'
echo halt > /dev/sysctl
" </dev/null >"$D/$1" 2>&1
    [[ -n "$VERBOSE" ]] && { echo "== $1"; cat "$D/$1"; }
}

fails=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; fails=$((fails+1)); }
section() { sed -n "/^<<< $2\$/,/^>>> $2\$/p" "$D/$1" | sed '1d;$d'; }
answered() { section "$1" "$2" | grep -q 'conn [0-9]'; }

rm -f "$ROOT/tmp/prompts"
run none ""
if ! answered none first && section none first | grep -q 'no factotum'; then
    pass "no factotum: refused, saying so"
else
    fail "no factotum: $(section none first)"
fi

rm -f "$ROOT/tmp/prompts"
run allow "auth/factotum; /dis/tests/needkeyanswer.dis allow /tmp/prompts &"
if answered allow first && answered allow second && answered allow third; then
    pass "allowed: every request answered, the first too"
else
    fail "allowed: second $(section allow second) third $(section allow third)"
fi
n=$(section allow prompts | grep -c "^needkey.*proto=cnsaexempt")
[[ $n -eq 1 ]] && pass "allowed: the user asked once" || fail "allowed: the user asked $n times"
if section allow keys | grep -q 'proto=cnsaexempt' && section allow keys | grep -q 'server=127.0.0.1'; then
    pass "allowed: the key is factotum's"
else
    fail "allowed: keys: $(section allow keys)"
fi

rm -f "$ROOT/tmp/prompts"
run deny "auth/factotum; /dis/tests/needkeyanswer.dis deny /tmp/prompts &"
if ! answered deny first && ! answered deny second && section deny first | grep -q 'not allowed'; then
    pass "denied: refused"
else
    fail "denied: $(section deny first) / $(section deny second)"
fi
section deny keys | grep -q cnsaexempt && fail "denied: a key was made" || pass "denied: no key"

if [[ $fails -ne 0 ]]; then
    [[ -n "$VERBOSE" ]] || for f in none allow deny; do echo "== $f"; cat "$D/$f"; done
    cat "$D/server.err"
    exit 1
fi
echo "llmsrv_cnsa_consent_test: PASS"
