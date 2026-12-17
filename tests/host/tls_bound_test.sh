#!/bin/bash
#
# A machine's TLS is what its name space holds (tls(2), bridge(6)),
# InferNode to InferNode with no OpenSSL: an httpd(8) in one emulator
# and tests/tlsclient.b in another, each with every bridge the tree
# builds bound over /dis (the default) or with none (tests/bridgens.b:
# the core alone, as an image that carries no bridge).
#
#   1. what is bound decides the ClientHello: tls_hrr_test's CoreAlone,
#      Cnsa1Bridge and ModeNotTLS, -c0 and -c1
#   2. two machines with the core alone: SecP384r1MLKEM1024, TLS 1.3,
#      AES-256-GCM
#   3. a default client to the core's server: the CNSA hybrid too, with
#      no setting (the default offers it first)
#   4. an httpd with the core alone and a P-256 key does not start,
#      saying why
#   5. a client with the core alone to a default server with a P-256
#      key: refused
#   6. two default machines: the CNSA hybrid, with no setting
#   7. CNSAMODE=1 does not decide TLS: a client under it, with every
#      bridge bound, reaches the P-256 server
#
set -u
ROOT="${ROOT:-$(cd "$(dirname "$0")/../.." && pwd)}"
cd "$ROOT"
EMU="${EMU:-$ROOT/emu/MacOSX/o.emu}"
[ -x "$EMU" ] || EMU="$ROOT/emu/Linux/o.emu"
[ -x "$EMU" ] || { echo "SKIP: no emu built"; exit 0; }
command -v openssl >/dev/null || { echo "SKIP: no openssl to make certificates"; exit 0; }
for f in dis/svc/httpd/httpd.dis dis/tests/tlsclient.dis dis/tests/tls_hrr_test.dis dis/tests/bridgens.dis dis/lib/crypt/tls.dis \
	bridge/web/dis/lib/crypt/group/x25519.dis bridge/cnsa1/dis/lib/crypt/group/secp384r1.dis; do
	[ -f "$f" ] || { echo "FAIL: $f not built"; exit 1; }
done

NAME=tlsbound.$$
W="$ROOT/tmp/$NAME"
T=/tmp/$NAME
mkdir -p "$W/site"
echo "hello from the server" > "$W/site/index.html"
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

# 1. what is bound decides the ClientHello
for m in -c1 -c0; do
	out=$(env -u CNSAMODE timeout 300 "$EMU" $m -r"$ROOT" /dis/tests/tls_hrr_test.dis -bound -v </dev/null 2>&1)
	if echo "$out" | grep -q -- "--- PASS: CoreAlone" && echo "$out" | grep -q -- "--- PASS: Cnsa1Bridge" &&
	   echo "$out" | grep -q -- "--- PASS: ModeNotTLS" && ! echo "$out" | grep -q -- "--- FAIL"; then
		pass "the ClientHello is what is bound: the core alone, with cnsa1, whatever the mode ($m)"
	else
		fail "the ClientHello by what is bound ($m)"; echo "$out" | tail -8 | sed 's/^/    /'
	fi
done

. "$ROOT/tests/host/freeport.sh"
BASE=$(freeport 10)
CORE="/dis/tests/bridgens.dis; "
# serve <port> <cert> <key> <bound: all|core>: an httpd announced from
# 127.0.0.1!port (that port, or the next one free:
# tests/inferno/serveon.rc); SPORT is where
serve(){
	local port=$1 cert=$2 key=$3 pre=
	[ "$4" = core ] && pre=$CORE
	rm -f "$W/port$port"
	cat > "$W/run$port.sh" <<INFERNO
load std expr
run /tests/inferno/serveon.rc
${pre}
fn web { svc/httpd/httpd -c $T/$cert -k $T/$key -a \$1 $T/site }
serveon $port web
echo \$port > $T/port$port.new
mv $T/port$port.new $T/port$port
sleep 100000
INFERNO
	env -u CNSAMODE "$EMU" -c1 -r"$ROOT" sh "$T/run$port.sh" </dev/null >"$W/srv$port.log" 2>&1 &
	local epid=$!
	pids="$pids $epid"
	SPORT=
	for _ in $(seq 1 600); do
		[ -s "$W/port$port" ] && { SPORT=$(cat "$W/port$port"); return 0; }
		kill -0 $epid 2>/dev/null || return 1
		sleep 0.1
	done
	return 1
}
# dial <port> <bound: all|core> <env...>: tlsclient's verdict line
dial(){
	local port=$1 pre=
	[ "$2" = core ] && pre=$CORE
	shift 2
	env -u CNSAMODE "$@" timeout 60 "$EMU" -c1 -r"$ROOT" sh -c "${pre}/dis/tests/tlsclient.dis tcp!127.0.0.1!$port" </dev/null 2>&1 |
		grep -E 'HANDSHAKE|DATA|FAIL' | head -2
}

P1=$BASE; P2=$((BASE+1)); P3=$((BASE+2))
if serve $P1 c384.pem k384.pem core; then
	r=$(dial $SPORT core)
	if echo "$r" | grep -q "HANDSHAKE-OK version=0304 suite=1302 group=11ed" && echo "$r" | grep -q "DATA-OK"; then
		pass "two machines with the core alone: SecP384r1MLKEM1024, TLS 1.3, AES-256-GCM"
	else
		fail "two machines with the core alone"; echo "    $r"
	fi
	r=$(dial $SPORT all)
	if echo "$r" | grep -q "HANDSHAKE-OK .*suite=1302 group=11ed"; then
		pass "a default client to the core's server: the CNSA hybrid with no setting"
	else
		fail "a default client to the core's server"; echo "    $r"
	fi
else
	fail "an httpd with the core alone and a P-384 key did not start"; sed 's/^/    /' "$W/srv$P1.log"
fi

# 4. a P-256 key with the core alone: httpd does not start
cat > "$W/bad.sh" <<INFERNO
${CORE}svc/httpd/httpd -c $T/c256.pem -k $T/k256.pem -a tcp!127.0.0.1!$((BASE+9)) $T/site
INFERNO
out=$(env -u CNSAMODE timeout 30 "$EMU" -c1 -r"$ROOT" sh "$T/bad.sh" </dev/null 2>&1)
if echo "$out" | grep -q "no signature scheme signs with the key"; then
	pass "an httpd with the core alone and a P-256 key refuses to start: $(echo "$out" | grep 'no signature scheme' | cut -c1-150)"
else
	fail "an httpd with the core alone and a P-256 key"; echo "$out" | tail -3 | sed 's/^/    /'
fi

# 5. a default server with a P-256 key
if serve $P2 c256.pem k256.pem all; then
	r=$(dial $SPORT core)
	# (the server is refused before it signs: the client takes no
	# P-256 signature, so the server has no scheme to sign with)
	if echo "$r" | grep -q "HANDSHAKE-FAIL"; then
		pass "a client with the core alone refuses a P-256 server: $(echo "$r" | sed 's/.*HANDSHAKE-FAIL: //' | cut -c1-140)"
	else
		fail "a client with the core alone to a P-256 server"; echo "    $r"
	fi
	# 7. the native protocols' mode is not TLS's
	r=$(dial $SPORT all CNSAMODE=1)
	if echo "$r" | grep -q "HANDSHAKE-OK version=0304 .*group=11ed"; then
		pass "CNSAMODE=1 with every bridge bound still reaches the P-256 server: the mode does not decide TLS"
	else
		fail "a CNSAMODE=1 client with every bridge bound to a P-256 server"; echo "    $r"
	fi
else
	fail "a default httpd with a P-256 key did not start"; sed 's/^/    /' "$W/srv$P2.log"
fi

# 6. two default machines
if serve $P3 c256.pem k256.pem all; then
	r=$(dial $SPORT all)
	if echo "$r" | grep -q "HANDSHAKE-OK version=0304 .*group=11ed"; then
		pass "two default machines: the CNSA hybrid with no setting"
	else
		fail "two default machines"; echo "    $r"
	fi
else
	fail "a default httpd did not start"
fi

echo "----"
if [ "$fails" -eq 0 ]; then echo "TLS by what is bound: ALL PASS"; exit 0; fi
echo "TLS by what is bound: $fails FAILED"; exit 1
