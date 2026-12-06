#!/bin/bash
#
# CNSA mode is one policy for TLS as for the native authentication
# (tls(2), docs/compliance/CNSA-2.0.md), InferNode to InferNode, with no
# OpenSSL: an httpd(8) in one emulator and tests/tlsclient.b in another.
#
#   1. the machine's switch (CNSAMODE) holds in a program that made an
#      environment of its own: tls_hrr_test's PolicyMachine, -c0 and -c1
#   2. two CNSA machines: SecP384r1MLKEM1024, TLS 1.3, AES-256-GCM
#   3. a default client to the CNSA server: the CNSA hybrid too, with no
#      setting (the default offers it first)
#   4. a CNSA httpd with a P-256 key does not start, saying why
#   5. a CNSA client to a default server with a P-256 key: refused
#   6. the same, the user asked (factotum's needkey, tests/needkeyanswer.b):
#      allowed, the first connection refused to be made again and the next
#      taken, the user asked once; denied, refused; a *.localhost key
#      does not name localhost; nobody to ask, refused
#   7. two default machines: the CNSA hybrid, with no setting
#
set -u
ROOT="${ROOT:-$(cd "$(dirname "$0")/../.." && pwd)}"
cd "$ROOT"
EMU="${EMU:-$ROOT/emu/MacOSX/o.emu}"
[ -x "$EMU" ] || EMU="$ROOT/emu/Linux/o.emu"
[ -x "$EMU" ] || { echo "SKIP: no emu built"; exit 0; }
command -v openssl >/dev/null || { echo "SKIP: no openssl to make certificates"; exit 0; }
for f in dis/svc/httpd/httpd.dis dis/tests/tlsclient.dis dis/tests/tls_hrr_test.dis dis/lib/crypt/tls.dis; do
	[ -f "$f" ] || { echo "FAIL: $f not built"; exit 1; }
done

NAME=tlscnsa.$$
W="$ROOT/tmp/$NAME"
T=/tmp/$NAME
mkdir -p "$W/site"
echo "hello from the CNSA server" > "$W/site/index.html"
pids=
cleanup(){ for p in $pids; do kill -9 "$p" 2>/dev/null; done; rm -rf "$W"; }
trap cleanup EXIT INT TERM
fails=0
pass(){ echo "PASS: $1"; }
fail(){ echo "FAIL: $1"; fails=$((fails+1)); }

# P-384 over SHA-384, and P-256, each self-signed for localhost
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-384 -sha384 -nodes \
	-keyout "$W/k384.pem" -out "$W/c384.pem" -days 2 -subj /CN=localhost \
	-addext subjectAltName=DNS:localhost 2>/dev/null &&
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -sha256 -nodes \
	-keyout "$W/k256.pem" -out "$W/c256.pem" -days 2 -subj /CN=localhost \
	-addext subjectAltName=DNS:localhost 2>/dev/null ||
	{ echo "FAIL: could not make certificates"; exit 1; }

# 1. the machine's switch
for m in -c1 -c0; do
	out=$(env -u CNSATLS CNSAMODE=1 timeout 300 "$EMU" $m -r"$ROOT" /dis/tests/tls_hrr_test.dis -machine -v </dev/null 2>&1)
	if echo "$out" | grep -q -- "--- PASS: PolicyMachine"; then
		pass "machine switch held after NEWENV ($m)"
	else
		fail "machine switch after NEWENV ($m)"; echo "$out" | tail -8 | sed 's/^/    /'
	fi
done

BASE=$((20000 + $$ % 20000))
# serve <port> <env...>: an httpd on 127.0.0.1!port, with these host variables
serve(){
	local port=$1 cert=$2 key=$3; shift 3
	cat > "$W/run$port.sh" <<INFERNO
svc/httpd/httpd -c $T/$cert -k $T/$key -a tcp!127.0.0.1!$port $T/site
INFERNO
	env -u CNSAMODE -u CNSATLS "$@" "$EMU" -c1 -r"$ROOT" sh "$T/run$port.sh" </dev/null >"$W/srv$port.log" 2>&1 &
	pids="$pids $!"
	for _ in $(seq 1 100); do
		python3 -c "import socket; socket.create_connection(('127.0.0.1', $port), timeout=1)" 2>/dev/null && return 0
		kill -0 $! 2>/dev/null || return 1
		sleep 0.1
	done
	return 1
}
# dial <port> <env...>: tlsclient's verdict line
dial(){
	local port=$1; shift
	env -u CNSAMODE -u CNSATLS "$@" timeout 60 "$EMU" -c1 -r"$ROOT" /dis/tests/tlsclient.dis "tcp!127.0.0.1!$port" </dev/null 2>&1 |
		grep -E 'HANDSHAKE|DATA|FAIL' | head -2
}

P1=$BASE; P2=$((BASE+1)); P3=$((BASE+2))
if serve $P1 c384.pem k384.pem CNSAMODE=1; then
	r=$(dial $P1 CNSAMODE=1)
	if echo "$r" | grep -q "HANDSHAKE-OK version=0304 suite=1302 group=11ed" && echo "$r" | grep -q "DATA-OK"; then
		pass "two CNSA machines: SecP384r1MLKEM1024, TLS 1.3, AES-256-GCM"
	else
		fail "two CNSA machines"; echo "    $r"
	fi
	r=$(dial $P1)
	if echo "$r" | grep -q "HANDSHAKE-OK .*suite=1302 group=11ed"; then
		pass "a default client to the CNSA server: the CNSA hybrid with no setting"
	else
		fail "a default client to the CNSA server"; echo "    $r"
	fi
else
	fail "a CNSA httpd with a P-384 key did not start"; sed 's/^/    /' "$W/srv$P1.log"
fi

# 4. a P-256 key in CNSA mode: httpd does not start
cat > "$W/bad.sh" <<INFERNO
svc/httpd/httpd -c $T/c256.pem -k $T/k256.pem -a tcp!127.0.0.1!$((BASE+9)) $T/site
INFERNO
out=$(env -u CNSATLS CNSAMODE=1 timeout 30 "$EMU" -c1 -r"$ROOT" sh "$T/bad.sh" </dev/null 2>&1)
if echo "$out" | grep -q "CNSA mode: the key is not a P-384"; then
	pass "a CNSA httpd with a P-256 key refuses to start"
else
	fail "a CNSA httpd with a P-256 key"; echo "$out" | tail -3 | sed 's/^/    /'
fi

# 5, 6. a default server with a P-256 key
if serve $P2 c256.pem k256.pem; then
	r=$(dial $P2 CNSAMODE=1)
	# (the server is refused before it signs: the client takes no
	# P-256 signature, so the server has no scheme to sign with)
	if echo "$r" | grep -q "HANDSHAKE-FAIL"; then
		pass "a CNSA client refuses a P-256 server: $(echo "$r" | sed 's/.*HANDSHAKE-FAIL: //' | cut -c1-90)"
	else
		fail "a CNSA client to a P-256 server"; echo "    $r"
	fi
	# consent <answer> <keys>: two dials in one machine in CNSA mode with
	# factotum, and the user answering needkey as told (none: nobody)
	consent(){
		local who=
		[ "$1" != none ] && who="/dis/tests/needkeyanswer.dis $1 /tmp/cnsaprompts.$$ &"
		rm -f "$ROOT/tmp/cnsaprompts.$$"
		cat > "$W/consent.sh" <<INFERNO
auth/factotum
$2
$who
sleep 1
/dis/tests/tlsclient.dis tcp!127.0.0.1!$P2
/dis/tests/tlsclient.dis tcp!127.0.0.1!$P2
sed 's/^/PROMPT /' /tmp/cnsaprompts.$$ >[2] /dev/null
echo halt > /dev/sysctl
INFERNO
		env -u CNSATLS CNSAMODE=1 timeout 60 "$EMU" -c1 -r"$ROOT" sh "$T/consent.sh" </dev/null 2>&1 |
			grep -E 'HANDSHAKE|DATA|FAIL|PROMPT'
		rm -f "$ROOT/tmp/cnsaprompts.$$"
	}
	r=$(consent allow "")
	if echo "$r" | sed -n 1p | grep -q "allowed now: connect again" &&
	   echo "$r" | grep -q "HANDSHAKE-OK" && echo "$r" | grep -q "DATA-OK" && [ "$(echo "$r" | grep -c '^PROMPT .*cnsaexempt')" -eq 1 ]; then
		pass "allowed by the user: refused once to be made again, then taken, the user asked once"
	else
		fail "allowed by the user"; echo "$r" | sed 's/^/    /'
	fi
	r=$(consent deny "")
	if ! echo "$r" | grep -q "HANDSHAKE-OK" && echo "$r" | grep -q "is not allowed"; then
		pass "denied by the user: refused"
	else
		fail "denied by the user"; echo "$r" | sed 's/^/    /'
	fi
	r=$(consent none "echo 'key proto=cnsaexempt server=*.localhost' > /mnt/factotum/ctl")
	if ! echo "$r" | grep -q "HANDSHAKE-OK"; then
		pass "a *.localhost key does not name localhost, and nobody to ask: refused"
	else
		fail "*.localhost named localhost"; echo "$r" | sed 's/^/    /'
	fi
	r=$(consent none "echo 'key proto=cnsaexempt server=localhost' > /mnt/factotum/ctl")
	if echo "$r" | sed -n 1p | grep -q "HANDSHAKE-OK" && ! echo "$r" | grep -q '^PROMPT'; then
		pass "a server allowed already: taken at once, nobody asked"
	else
		fail "a server allowed already"; echo "$r" | sed 's/^/    /'
	fi
else
	fail "a default httpd with a P-256 key did not start"; sed 's/^/    /' "$W/srv$P2.log"
fi

# 7. two default machines
if serve $P3 c256.pem k256.pem; then
	r=$(dial $P3)
	if echo "$r" | grep -q "HANDSHAKE-OK version=0304 .*group=11ed"; then
		pass "two default machines: the CNSA hybrid with no setting"
	else
		fail "two default machines"; echo "    $r"
	fi
else
	fail "a default httpd did not start"
fi

echo "----"
if [ "$fails" -eq 0 ]; then echo "TLS CNSA policy: ALL PASS"; exit 0; fi
echo "TLS CNSA policy: $fails FAILED"; exit 1
