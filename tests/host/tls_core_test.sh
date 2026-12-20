#!/bin/bash
#
# What TLS speaks is what its name space holds (tls(2)), InferNode to
# InferNode with no OpenSSL: an httpd(8) in one emulator and
# tests/tlsclient.b in another, each in the core (a name space with
# nothing bound: /dis/lib/crypt as built, /lib/sh/core) or with the
# legacy pieces bound after it, as an exception has them (legacy(2),
# through tests/legacyrun.b): "every piece".
#
#   1. two machines in the core: SecP384r1MLKEM1024, TLS 1.3, AES-256-GCM
#   2. a client with every piece to a server in the core: the hybrid
#      too, with no setting (it is offered first)
#   3. an httpd in the core with a P-256 key does not start: no scheme
#      there signs with it
#   4. a client in the core to a server with a P-256 key: refused
#   5. two machines with every piece: the hybrid, with no setting
#
set -u
ROOT="${ROOT:-$(cd "$(dirname "$0")/../.." && pwd)}"
cd "$ROOT"
EMU="${EMU:-$ROOT/emu/MacOSX/o.emu}"
[ -x "$EMU" ] || EMU="$ROOT/emu/Linux/o.emu"
[ -x "$EMU" ] || { echo "SKIP: no emu built"; exit 0; }
command -v openssl >/dev/null || { echo "SKIP: no openssl to make certificates"; exit 0; }
for f in dis/svc/httpd/httpd.dis dis/tests/tlsclient.dis dis/tests/legacyrun.dis dis/lib/crypt/tls.dis lib/sh/core; do
	[ -f "$f" ] || { echo "FAIL: $f not built"; exit 1; }
done

NAME=tlscore.$$
W="$ROOT/tmp/$NAME"
T=/tmp/$NAME
mkdir -p "$W/site"
echo "hello from the server in the core" > "$W/site/index.html"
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

. "$ROOT/tests/host/freeport.sh"
BASE=$(freeport 10)
# serve <port> <cert> <key> [core]: an httpd announced from
# 127.0.0.1!port (that port, or the next one free:
# tests/inferno/serveon.rc), in the core if asked, else with every
# piece; SPORT is where
serve(){
	local port=$1 cert=$2 key=$3 core=${4:-}
	local every=/dis/tests/legacyrun.dis
	[ "$core" = core ] && every=
	rm -f "$W/port$port"
	cat > "$W/run$port.sh" <<INFERNO
load std expr
run /tests/inferno/serveon.rc
fn web { svc/httpd/httpd -c $T/$cert -k $T/$key -a \$1 $T/site }
serveon $port web
echo \$port > $T/port$port.new
mv $T/port$port.new $T/port$port
sleep 100000
INFERNO
	env -u CNSAMODE "$EMU" -c1 -r"$ROOT" $every sh -n "$T/run$port.sh" </dev/null >"$W/srv$port.log" 2>&1 &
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
# dial <port> [core]: tlsclient's verdict line, in the core if asked,
# else with every piece
dial(){
	local port=$1 core=${2:-}
	local every=/dis/tests/legacyrun.dis
	[ "$core" = core ] && every=
	env -u CNSAMODE timeout 60 "$EMU" -c1 -r"$ROOT" $every sh -n -c "load std; /dis/tests/tlsclient.dis tcp!127.0.0.1!$port" </dev/null 2>&1 |
		grep -E 'HANDSHAKE|DATA|FAIL' | head -2
}

P1=$BASE; P2=$((BASE+1)); P3=$((BASE+2))
if serve $P1 c384.pem k384.pem core; then
	r=$(dial $SPORT core)
	if echo "$r" | grep -q "HANDSHAKE-OK version=0304 suite=1302 group=11ed" && echo "$r" | grep -q "DATA-OK"; then
		pass "two machines in the core: SecP384r1MLKEM1024, TLS 1.3, AES-256-GCM"
	else
		fail "two machines in the core"; echo "    $r"
	fi
	r=$(dial $SPORT)
	if echo "$r" | grep -q "HANDSHAKE-OK .*suite=1302 group=11ed"; then
		pass "a client with every piece to a server in the core: the hybrid with no setting"
	else
		fail "a client with every piece to a server in the core"; echo "    $r"
	fi
else
	fail "an httpd in the core with a P-384 key did not start"; sed 's/^/    /' "$W/srv$P1.log"
fi

# 3. a P-256 key in the core: httpd does not start
cat > "$W/bad.sh" <<INFERNO
load std
svc/httpd/httpd -c $T/c256.pem -k $T/k256.pem -a tcp!127.0.0.1!$((BASE+9)) $T/site
INFERNO
out=$(env -u CNSAMODE timeout 30 "$EMU" -c1 -r"$ROOT" sh -n "$T/bad.sh" </dev/null 2>&1)
if echo "$out" | grep -q "no signature scheme"; then
	pass "an httpd in the core with a P-256 key refuses to start"
else
	fail "an httpd in the core with a P-256 key"; echo "$out" | tail -3 | sed 's/^/    /'
fi

# 4. a server with every piece and a P-256 key
if serve $P2 c256.pem k256.pem; then
	r=$(dial $SPORT core)
	# (the server is refused before it signs: the client takes no
	# P-256 signature, so the server has no scheme to sign with)
	if echo "$r" | grep -q "HANDSHAKE-FAIL"; then
		pass "a client in the core refuses a P-256 server: $(echo "$r" | sed 's/.*HANDSHAKE-FAIL: //' | cut -c1-140)"
	else
		fail "a client in the core to a P-256 server"; echo "    $r"
	fi
else
	fail "an httpd with a P-256 key did not start"; sed 's/^/    /' "$W/srv$P2.log"
fi

# 5. two machines with every piece
if serve $P3 c256.pem k256.pem; then
	r=$(dial $SPORT)
	if echo "$r" | grep -q "HANDSHAKE-OK version=0304 .*group=11ed"; then
		pass "two machines with every piece: the hybrid with no setting"
	else
		fail "two machines with every piece"; echo "    $r"
	fi
else
	fail "an httpd with every piece did not start"
fi

echo "----"
if [ "$fails" -eq 0 ]; then echo "TLS core: ALL PASS"; exit 0; fi
echo "TLS core: $fails FAILED"; exit 1
