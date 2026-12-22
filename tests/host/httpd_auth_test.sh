#!/bin/bash
#
# tests/host/httpd_auth_test.sh
#
# httpd(8)'s authentication from outside: tests/host/httpd/auth.py
# against four servers in one emu, with a CA, an intermediate, another
# CA, client certificates and a CRL made here by OpenSSL, and a
# password file made by svc/httpd/passwd:
#
#   rules     TLS, -A (CA and its CRL), -P, -x (below), -p /led/ctl
#   defaults  TLS, -A, -P, -p /led/ctl, no -x
#   plain     no TLS, -x naming only /open (none)
#   lockout   TLS, -P, -x "/ password", for the lockout
#
# Client certificates: from the CA (alice), from the intermediate sent
# with it (bob) and without it, for server authentication only, from
# another CA, revoked, self-signed; by CN and by fingerprint.
# Passwords: right, wrong, unknown users, malformed Authorization, two
# of them, a 401 then the password on one connection, the hash cached,
# an unknown user's time and a user's with fewer rounds, the file
# changed while serving, a second line for a user (the last is the
# user's), the file emptied and removed (every password refused);
# names and passwords svc/httpd/passwd makes no line of.  Rules: 14
# ways at /admin (case, dots, blanks, backslashes, an 8.3 name,
# absolute-form, encoded slashes), prefix boundaries, HEAD, methods,
# the defaults, a path no rule names, the log's user field; the
# CertificateRequest naming the CA; ten wrong passwords locking an
# address out.  Then: configurations that must not start (-P without
# TLS, a rule taking what is not configured, a CRL in a CA's name that
# the CA did not sign, a bad term, -r with -P), the servers still
# answering, no fault.  The fifth server's -A file has the root, its
# CRL, the intermediate's CRL and another CA's, and neither of those
# CAs: it starts (it was refused: an intermediate's CRL needed the
# intermediate made a CA of the file), and the intermediate's CRL
# revokes what the intermediate issued.
#
# Run from project root: ./tests/host/httpd_auth_test.sh
#

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
. "$(dirname "$0")/common.sh"
EMU="${HTTPD_EMU:-$EMU}"
EMUFLAGS="${HTTPD_EMUFLAGS:--c1}"
[ -x "$EMU" ] || { echo "SKIP: emu not found at $EMU"; exit 77; }
for f in dis/svc/httpd/httpd.dis dis/svc/httpd/passwd.dis dis/lib/crypt/tls.dis; do
	[ -f "$ROOT/$f" ] || { echo "SKIP: $f not built"; exit 77; }
done
command -v openssl >/dev/null 2>&1 || { echo "SKIP: no openssl"; exit 77; }
command -v python3 >/dev/null 2>&1 || { echo "SKIP: no python3"; exit 77; }

NAME="httpd_auth_test.$$"
W="$ROOT/tmp/$NAME"
T=/tmp/$NAME
mkdir -p "$W" || exit 1
pids=
cleanup() {
	for p in $pids; do kill -9 "$p" 2>/dev/null; wait "$p" 2>/dev/null; done
	rm -rf "$W"
}
trap cleanup EXIT INT TERM
cd "$W" || exit 1

# ---------------------------------------------------------------- certificates
q() { openssl "$@" 2>/dev/null; }
ec() { q ecparam -name prime256v1 -genkey -noout -out "$1.key"; }
printf 'basicConstraints=critical,CA:true\nkeyUsage=critical,keyCertSign,cRLSign\n' > ca.ext
printf 'basicConstraints=CA:false\nkeyUsage=critical,digitalSignature\nextendedKeyUsage=clientAuth\n' > cli.ext
printf 'basicConstraints=CA:false\nkeyUsage=critical,digitalSignature\nextendedKeyUsage=serverAuth\n' > srv.ext
for k in ca int other alice bob srvonly revoked selfsigned server carl fakeint; do ec $k; done
q req -x509 -new -key ca.key -subj "/CN=Test Client CA" -days 2 -addext "basicConstraints=critical,CA:true" -addext "keyUsage=critical,keyCertSign,cRLSign" -out ca.pem
q req -x509 -new -key other.key -subj "/CN=Other CA" -days 2 -addext "basicConstraints=critical,CA:true" -addext "keyUsage=critical,keyCertSign,cRLSign" -out other.pem
sign() { q req -new -key "$1.key" -subj "/CN=$2" -out "$1.csr"; q x509 -req -in "$1.csr" -CA "$3.pem" -CAkey "$3.key" -CAcreateserial -days 2 -extfile "$4" -out "$1.pem"; }
sign int "Test Intermediate" ca ca.ext
sign alice alice-laptop ca cli.ext
sign bob bob-phone int cli.ext
sign carl carl-tablet int cli.ext
sign srvonly a-server ca srv.ext
sign revoked mallory ca cli.ext
# an RSA key whose exponent is past 32 bits: costly to check, refused
q genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 -pkeyopt rsa_keygen_pubexp:0x100000001 -out bigexp.key
sign bigexp big-exponent ca cli.ext
q req -new -key alice.key -subj "/CN=alice-laptop" -out o.csr; q x509 -req -in o.csr -CA other.pem -CAkey other.key -CAcreateserial -days 2 -extfile cli.ext -out other.chain
cp alice.key other.key2; mv other.key2 other.key.client
q req -x509 -new -key selfsigned.key -subj "/CN=alice-laptop" -days 2 -addext "extendedKeyUsage=clientAuth" -out selfsigned.pem
q req -x509 -new -key server.key -subj "/CN=localhost" -days 2 -addext "subjectAltName=DNS:localhost" -out server.pem
mkdir db; : > db/index.txt; echo 1000 > db/crlnumber
printf '[ca]\ndefault_ca=c\n[c]\ndatabase=db/index.txt\ncrlnumber=db/crlnumber\ndefault_md=sha256\ndefault_crl_days=2\n' > ca.cnf
q ca -config ca.cnf -keyfile ca.key -cert ca.pem -revoke revoked.pem
q ca -config ca.cnf -keyfile ca.key -cert ca.pem -gencrl -out ca.crl
q ca -config ca.cnf -keyfile other.key -cert other.pem -gencrl -out other.crl
# The intermediate's own CRL, which revokes carl; one of that name
# signed by another key; and a CRL of the root's that revokes the
# intermediate.
crlof() {	# name CA key [revoked]
	mkdir db.$1; : > db.$1/index.txt; echo 1000 > db.$1/crlnumber
	printf '[ca]\ndefault_ca=c\n[c]\ndatabase=db.%s/index.txt\ncrlnumber=db.%s/crlnumber\ndefault_md=sha256\ndefault_crl_days=2\n' $1 $1 > $1.cnf
	[ -n "$4" ] && q ca -config $1.cnf -keyfile $3 -cert $2 -revoke $4
	q ca -config $1.cnf -keyfile $3 -cert $2 -gencrl -out $1.crl
}
crlof int int.pem int.key carl.pem
q req -x509 -new -key fakeint.key -subj "/CN=Test Intermediate" -days 2 -addext "basicConstraints=critical,CA:true" -addext "keyUsage=critical,keyCertSign,cRLSign" -out fakeint.pem
crlof fakeint fakeint.pem fakeint.key
crlof carev ca.pem ca.key int.pem
for f in ca.pem ca.crl int.pem alice.pem bob.pem srvonly.pem revoked.pem selfsigned.pem server.pem other.chain other.crl bigexp.pem carl.pem int.crl fakeint.crl carev.crl; do
	[ -s "$f" ] || { echo "FAIL: could not make $f"; exit 1; }
done
cat ca.pem ca.crl > trust.pem
# a CRL in the root's own name that the root did not sign
q req -x509 -new -key other.key -subj "/CN=Test Client CA" -days 2 -addext "basicConstraints=critical,CA:true" -addext "keyUsage=critical,keyCertSign,cRLSign" -out fakeca.pem
crlof fakeca fakeca.pem other.key
cat ca.pem fakeca.crl > badtrust.pem
# the intermediate's CRL, the intermediate no CA of the file (its
# clients send its certificate), and a CA's that no client comes to
cat ca.pem ca.crl int.crl other.crl > nointtrust.pem
cat ca.pem int.pem ca.crl fakeint.crl > faketrust.pem	# a CRL in its name, another's key
cat ca.pem int.pem carev.crl int.crl > revtrust.pem	# the root's CRL revokes it
cat carl.pem int.pem > carl.chain; cp carl.pem carlleaf.chain; cp carl.key carlleaf.key
cp bigexp.pem bigexp.chain; cp alice.pem alice.chain; cp srvonly.pem srvonly.chain; cp revoked.pem revoked.chain; cp selfsigned.pem selfsigned.chain
cat bob.pem int.pem > bob.chain; cp bob.pem bobleaf.chain; cp bob.key bobleaf.key
mv other.key otherca.key; cp alice.key other.key
FP=$(q x509 -in alice.pem -outform der | sha256sum | cut -c1-64)

# ---------------------------------------------------------------- the site
mkdir -p site/public site/admin site/led site/bob site/fp site/open site/secret site/alias site/idx site/wiki site/ev
echo home > site/index.html
echo pub > site/public/ok.txt
echo publicx > site/publicx.txt
echo admin > site/admin/x.txt
: > site/led/ctl
echo bob > site/bob/x.txt
echo fp > site/fp/x.txt
echo open > site/open/x.txt
echo secret > site/secret/x.txt
echo report > site/report.txt; gzip -9 -n -c site/report.txt > site/report.txt.gz
echo index > site/idx/index.html
mkdir -p site/mixed/locked; echo o > site/mixed/open.txt; echo l > site/mixed/locked/x.txt
mkdir -p site/pub/dl site/admin/dl; echo dl > site/pub/dl/f.txt
: > site/ev/feed
cat > rules <<RULES
realm Test site
# who may have what
/		password cert
/public		none
/admin		cert
POST /led	cert=alice-laptop
GET /led	password cert
/bob		password=bob cert=bob-phone
/fp		cert=sha256:$FP
/report.txt	cert
/idx/index.html	cert
POST /wiki	cert
/mixed/locked	cert
/pub/dl		none
RULES
printf '/open none\n' > plainrules
printf 'realm Lockout\n/ password\n' > lockrules
printf '/admin cert\n' > certrules
printf '/x pasword\n' > badrules
# a none under a directory that is protected: named at start
printf '/ none\n/admin password\n/admin/dl none\nGET /led cert\nPOST /led/ctl none\n/public none\n' > warnrules

pw() { echo "$2" | "$EMU" $EMUFLAGS -r"$ROOT" /dis/svc/httpd/passwd.dis -i "$3" "$1" </dev/stdin 2>&1 | grep "^$1:"; }
{ pw alice opensesame 20000; pw bob bobpass 20000; pw carol carolpass 100000; } > pw
pw dave davepass 20000 > dave.pw
pw alice newsesame 20000 > alice2.pw
[ "$(wc -l < pw)" -eq 3 ] && [ -s dave.pw ] && [ -s alice2.pw ] || { echo "FAIL: svc/httpd/passwd made no lines"; cat pw; exit 1; }
python3 - "$W/pw" <<'PY' && echo "PASS: svc/httpd/passwd's lines are PBKDF2-HMAC-SHA-384 (checked by hashlib)" || { echo "FAIL: svc/httpd/passwd's hash is not PBKDF2-HMAC-SHA-384"; exit 1; }
import sys, hashlib, base64
want = {"alice": b"opensesame", "bob": b"bobpass", "carol": b"carolpass"}
for l in open(sys.argv[1]):
    u, alg, it, salt, h = l.strip().split(":")
    assert alg == "pbkdf2-sha384" and len(base64.b64decode(salt)) == 16
    assert hashlib.pbkdf2_hmac("sha384", want[u], base64.b64decode(salt), int(it)) == base64.b64decode(h), u
PY

# what httpd would take from no client, passwd makes no line of
fails=0
nopw() {
	local why=$1 user=$2
	out=$("$EMU" $EMUFLAGS -r"$ROOT" /dis/svc/httpd/passwd.dis -i 1000 "$user" 2>&1)
	if echo "$out" | grep -q 'pbkdf2-sha'; then
		echo "FAIL: svc/httpd/passwd made a line: $why"; fails=$((fails+1))
	else
		echo "PASS: svc/httpd/passwd makes no line: $why ($(echo "$out" | grep -a '^passwd:' | head -1 | cut -c1-60))"
	fi
}
echo x | nopw "an empty name" ''
python3 -c 'print("p" * 2000)' | nopw "a password of 2000 bytes (its first 1024 were hashed)" long
python3 -c 'print("p" * 257)' | nopw "a password of 257 bytes" long
printf 'a\tb\n' | nopw "a password with a tab" tab
printf 'caf\351\n' | nopw "a password that is not UTF-8" latin
python3 -c 'print("p" * 256)' | "$EMU" $EMUFLAGS -r"$ROOT" /dis/svc/httpd/passwd.dis -i 1000 ok 2>&1 | grep -q '^ok:pbkdf2-sha384:1000:' &&
	echo "PASS: a password of 256 bytes makes one" || { echo "FAIL: a password of 256 bytes refused"; fails=$((fails+1)); }

# ---------------------------------------------------------------- refused configurations
refuse() {
	local why=$1 want=$2
	shift 2
	with_timeout 30 "$EMU" $EMUFLAGS -r"$ROOT" /dis/tests/legacyrun.dis sh -c "svc/httpd/httpd $* $T/site; echo exited; echo halt > /dev/sysctl" </dev/null >refuse.log 2>&1
	if grep -qE "$want" refuse.log && grep -q exited refuse.log; then
		echo "PASS: will not start: $why"
	else
		echo "FAIL: started, or not saying why: $why (want '$want')"; tail -3 refuse.log; fails=$((fails+1))
	fi
}
P0=$(freeport 6)
refuse "-P without TLS" "need TLS" -P $T/pw -a tcp!127.0.0.1!$P0
refuse "-A without TLS" "need TLS" -A $T/trust.pem -a tcp!127.0.0.1!$P0
refuse "a rule taking a certificate with no -A" "there is no -A" -c $T/server.pem -k $T/server.key -x $T/certrules -a tcp!127.0.0.1!$P0
refuse "a CRL in a CA's name that the CA did not sign" "CRL not signed by its issuer" -c $T/server.pem -k $T/server.key -A $T/badtrust.pem -a tcp!127.0.0.1!$P0
refuse "a CRL in the intermediate's name that it did not sign" "CRL not signed" -c $T/server.pem -k $T/server.key -A $T/faketrust.pem -a tcp!127.0.0.1!$P0
refuse "an intermediate the root's CRL revokes" "revoked" -c $T/server.pem -k $T/server.key -A $T/revtrust.pem -a tcp!127.0.0.1!$P0
refuse "a rule that is not one" "not a term" -c $T/server.pem -k $T/server.key -x $T/badrules -a tcp!127.0.0.1!$P0
refuse "-r with -P" "TLS server's|need TLS" -r 443 -P $T/pw -a tcp!127.0.0.1!$P0
refuse "-P with no users in the file" "no users" -c $T/server.pem -k $T/server.key -P $T/rules -a tcp!127.0.0.1!$P0

# ---------------------------------------------------------------- the servers
# each announced from its own port of these, or the next free one
# (tests/inferno/serveon.rc), the five written to ports
TLSARGS="-c $T/server.pem -k $T/server.key"
cat > run.sh <<INFERNO
load std expr
load file2chan
run /tests/inferno/serveon.rc
# /alias is /admin under another name: what a host that folds case or
# keeps 8.3 names makes of /ADMIN or /ADMINI~1
bind $T/site/admin $T/site/alias
# and /pub/dl, open, also inside /admin: one identity under two rules
# (as an inode used again would make), the open one must not open /admin
bind $T/site/pub/dl $T/site/admin/dl
file2chan /chan/authfeed {sleep 1; rread 'café ☕'} {}
bind /chan/authfeed $T/site/ev/feed
fn web1 { svc/httpd/httpd -v -L $TLSARGS -A $T/trust.pem -P $T/pw -x $T/rules -p /led/ctl -w /wiki -l $T/access.log -a \$1 $T/site }
serveon \${expr $P0 1 +} web1
p1=\$port
fn web2 { svc/httpd/httpd -v $TLSARGS -A $T/trust.pem -P $T/pw -p /led/ctl -a \$1 $T/site }
serveon \${expr \$port 1 +} web2
p2=\$port
fn web3 { svc/httpd/httpd -v -x $T/plainrules -a \$1 $T/site }
serveon \${expr \$port 1 +} web3
p3=\$port
fn web4 { svc/httpd/httpd -v $TLSARGS -P $T/pw -x $T/lockrules -a \$1 $T/site }
serveon \${expr \$port 1 +} web4
p4=\$port
fn web5 { svc/httpd/httpd -v $TLSARGS -A $T/nointtrust.pem -P $T/pw -x $T/warnrules -a \$1 $T/site }
serveon \${expr \$port 1 +} web5
echo \$p1 \$p2 \$p3 \$p4 \$port > $T/ports.new
mv $T/ports.new $T/ports
# the clock, stepped when auth.py asks (as timesync does)
while {! ftest -e $T/step} {sleep 1}
cat $T/step > /dev/time
echo stepped > $T/stepped
INFERNO
# (with every piece, tests/legacyrun.b: a bare emulator is in the core,
# and this test's keys and peers are P-256's and OpenSSL's defaults)
"$EMU" $EMUFLAGS -r"$ROOT" /dis/tests/legacyrun.dis sh "$T/run.sh" </dev/null >emu.log 2>&1 &
epid=$!
pids="$pids $epid"
up() { python3 -c "import socket; socket.create_connection(('127.0.0.1', $1), timeout=1)" 2>/dev/null; }
# the ports are written once all five have announced on them; five TLS
# servers compiled on a busy CI runner can take more than 20 s: wait up
# to 90, and say how long it took
t0=$(date +%s)
for _ in $(seq 1 900); do [ -s ports ] && break; kill -0 $epid 2>/dev/null || break; sleep 0.1; done
read P1 P2 P3 P4 P5 < ports 2>/dev/null
if up $P1 && up $P2 && up $P3 && up $P4 && up $P5; then
	echo "the servers listened after $(( $(date +%s) - t0 )) s"
else
	kill -0 $epid 2>/dev/null && alive="still running" || alive="gone"
	echo "FAIL: the servers did not start in $(( $(date +%s) - t0 )) s (the emulator $alive)"; cat emu.log; exit 1
fi

with_timeout 600 python3 -I "$ROOT/tests/host/httpd/auth.py" $P1 $P2 $P3 $P4 "$W" $P5
fails=$((fails + $?))
# the CRLs of CAs that are not in the -A file are taken, and named
if grep -q 'nointtrust.pem: a CRL of .*Test Intermediate.*no CA of the file' emu.log && grep -q 'nointtrust.pem: a CRL of .*Other CA.*no CA of the file' emu.log; then
	echo "PASS: an intermediate's CRL and another CA's, their CAs not in the file: taken at start, each named"
else
	echo "FAIL: the CRLs of CAs not in the -A file were not named at start"; fails=$((fails+1))
fi
if grep -qiE 'panic|SYS: process|broken|sanitizer' emu.log; then
	echo "FAIL: emu reported a fault"; grep -iE 'panic|SYS: process|broken|sanitizer' emu.log | head -5; fails=$((fails+1))
fi
[ "$fails" -eq 0 ] || { echo "--- emu (last 30 lines)"; tail -30 emu.log; }
echo "httpd_auth_test: $fails failed"
[ "$fails" -eq 0 ]
