#!/bin/bash
#
# tests/host/llmsrv_cnsa_exempt_test.sh
#
# On a machine in CNSA mode (CNSAMODE=1, as the phone apps run), llmsrv
# started by lib/lucifer/llmsrv.sh reaches its backend over public TLS,
# which offers no SecP384r1MLKEM1024, and nothing else does: the script
# gives llmsrv an environment of its own (sh's `pctl forkenv`) naming only
# its backend's host in /env/cnsatlsexempt (tls(2)).
#
# The backend is the fake LLM API (tests/host/llmclient/fake_llm.py) with
# a P-256 certificate from the test's own CA, bound over /lib/certs:
#   1. llmsrv from llmsrv.sh answers a question through /mnt/llm
#   2. the boot's environment has no exception afterwards
#   3. llmsrv started from the boot's environment, the same backend, is
#      refused: the exception is llmsrv.sh's, not the machine's
#
# Run from project root: ./tests/host/llmsrv_cnsa_exempt_test.sh [-v]
#

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
. "$(dirname "$0")/common.sh"
VERBOSE=
[[ "${1:-}" == -v ]] && VERBOSE=1

[[ -x "$EMU" ]] || { echo "SKIP: emu not found at $EMU"; exit 77; }
for f in dis/llmsrv.dis dis/sh.dis dis/lib/llmclient.dis; do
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

ask() { echo "lid=\`{cat $1/new}; echo -n 'Say hello.' > $1/\$lid/ask; cat $1/\$lid/ask >[2=1]"; }
T=$D/transcript
CNSAMODE=1 with_timeout 120 "$EMU" -c1 -r"$ROOT" /dis/sh.dis -c "
load std
bind '#U*'$D/certs /lib/certs
bind -b '#U*'$D/ndb /lib/ndb
run /lib/lucifer/llmsrv.sh
echo '<<< script'
$(ask /mnt/llm)
echo
echo '>>> script'
echo '<<< env' \`{cat /env/cnsatlsexempt >[2] /dev/null} '>>> env'
llmsrv -m /mnt/llm2 -b openai -u https://127.0.0.1:$PORT/v1 -M mock >[2] /dev/null
echo '<<< boot'
$(ask /mnt/llm2)
echo
echo '>>> boot'
echo halt > /dev/sysctl
" </dev/null >"$T" 2>&1
st=$?
[[ -n "$VERBOSE" ]] && cat "$T"

fails=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; fails=$((fails+1)); }
section() { sed -n "/^<<< $1/,/^>>> $1/p" "$T"; }

script=$(section script)
if grep -q 'conn [0-9]' <<<"$script" && ! grep -qiE 'error|refus' <<<"$script"; then
    pass "llmsrv from llmsrv.sh reaches its backend in CNSA mode"
else
    fail "llmsrv from llmsrv.sh did not reach its backend: $script"
fi
if grep -qE '^<<< env  *>>> env$' "$T"; then
    pass "the boot's environment has no exception"
else
    fail "the boot's environment has an exception: $(grep '^<<< env' "$T")"
fi
boot=$(section boot)
if ! grep -q 'conn [0-9]' <<<"$boot" && grep -qiE 'error|refus|cnsa' <<<"$boot"; then
    pass "llmsrv from the boot's environment is refused"
else
    fail "llmsrv from the boot's environment was not refused: $boot"
fi

if [[ $fails -ne 0 ]]; then
    emu_timeout_ok "$st" || echo "emu exited $st"
    [[ -n "$VERBOSE" ]] || cat "$T"
    cat "$D/server.err"
    exit 1
fi
echo "llmsrv_cnsa_exempt_test: PASS"
