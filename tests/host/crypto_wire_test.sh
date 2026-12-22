#!/bin/bash
#
# Two nodes, each an emulator in the core (/lib/sh/core), and what
# crosses the wire between them, through a relay on the loopback that
# records it and can change it (tests/host/crypto_wire/relay.py, read by
# wire.py):
#
#   1. an authenticated mount (listen -k, mount -k: Keyring's
#      authentication, then devssl): it works, the messages each way are
#      as version 3 has them (ML-KEM-1024's key and ciphertext among
#      them), and neither the file read nor the file written crosses in
#      clear
#   2. a client asking for a channel with no confidentiality (-C
#      hmac_sha384, clear, none) refused by a listener that names none
#   3. the client's version rewritten to 2 on the way: refused, and the
#      server says the peer must be updated
#   4. a byte of each of the client's first eight messages changed on
#      the way: every one refused, no mount made
#   5. TLS between them (httpd in the core with a P-384 key): the
#      ClientHello of a client in the core offers TLS 1.3,
#      TLS_AES_256_GCM_SHA384, SecP384r1MLKEM1024 and the core's schemes
#      alone, its one share that group's; the ServerHello chooses them;
#      a client with every piece offers more and is answered the same
#
set -u
ROOT="${ROOT:-$(cd "$(dirname "$0")/../.." && pwd)}"
cd "$ROOT"
. tests/host/common.sh
[ -x "$EMU" ] || { echo "SKIP: no emu"; exit 77; }
command -v python3 >/dev/null || { echo "SKIP: no python3"; exit 77; }
command -v openssl >/dev/null || { echo "SKIP: no openssl"; exit 77; }
for f in dis/listen.dis dis/mount.dis dis/auth/createsignerkey.dis dis/auth/mkauthinfo.dis dis/svc/httpd/httpd.dis dis/tests/tlsclient.dis; do
	[ -f "$f" ] || { echo "FAIL: $f not built"; exit 1; }
done
. tests/host/freeport.sh
H="$ROOT/tests/host/crypto_wire"
NAME=cryptowire.$$
W="$ROOT/tmp/$NAME"
T=/tmp/$NAME
mkdir -p "$W/share" "$W/site" "$W/keys"
pids=
exec 2>/dev/null	# the shell's notes of the servers it kills at the end
cleanup(){ for p in $pids; do kill -9 "$p" 2>/dev/null; done; [ -n "${KEEP:-}" ] || rm -rf "$W"; }
trap cleanup EXIT INT TERM
fails=0
pass(){ echo "PASS: $1"; }
fail(){ echo "FAIL: $1"; fails=$((fails+1)); }
# the emulator's own start-up lines (no display here) left out
quiet(){ grep -v -e XDG_RUNTIME_DIR -e sdl3_preinit -e 'fsqid: top-bit'; }
inferno(){ timeout "$1" "$EMU" -c1 -r"$ROOT" /dis/sh.dis -c "load std; $2; echo halt > /dev/sysctl" </dev/null 2>&1 | quiet; }

MARK1="read-across-the-wire-7f3a9c"
MARK2="written-across-the-wire-51d0e4"
echo "$MARK1" > "$W/share/secret"

# a signer, and a certificate from it for each node
inferno 120 "auth/createsignerkey -f $T/keys/signer wire-signer
	auth/mkauthinfo -k 'key=$T/keys/signer' \`{cat /dev/user} $T/keys/A
	auth/mkauthinfo -k 'key=$T/keys/signer' \`{cat /dev/user} $T/keys/B" >/dev/null
for k in signer A B; do [ -s "$W/keys/$k" ] || { echo "FAIL: no key $k"; exit 1; }; done

# node A: an export of the share, listen's algorithms its default.  Every
# connection comes from the relay's 127.0.0.1, several a second, and the
# cases are about what crosses the wire, not listen's limits on a source:
# at its defaults (4 exchanges at once, 4 a second) a case was sometimes
# hung up before a byte was answered, and failed
PA=$(freeport)
"$EMU" -c1 -r"$ROOT" /dis/sh.dis -c "load std; ndb/cs; listen -P 16 -R 64 -k $T/keys/A tcp!127.0.0.1!$PA {export $T/share}; sleep 100000" </dev/null >"$W/A.log" 2>&1 &
pids="$pids $!"
for _ in $(seq 1 100); do python3 -c "import socket; socket.create_connection(('127.0.0.1', $PA), 1)" 2>/dev/null && break; sleep 0.2; done

# relay MODE: a relay to A in that mode; RP its port, RD its records
relay(){
	RD="$W/relay.$1.$2"; rm -rf "$RD"
	python3 -I "$H/relay.py" 0 "$3" "$RD" "$2" > "$W/rport" 2>/dev/null &
	pids="$pids $!"
	for _ in $(seq 1 50); do [ -s "$W/rport" ] && break; sleep 0.1; done
	RP=$(cat "$W/rport"); rm -f "$W/rport"
}
# mount through the relay: its output
mnt(){
	inferno 60 "ndb/cs; mkdir -p /n/a
		if {mount -c $2 -k $T/keys/B tcp!127.0.0.1!$1 /n/a} {
			echo MOUNTED; cat /n/a/secret; echo $MARK2 > /n/a/fromB; unmount /n/a
		} {echo NOT-MOUNTED}"
}

# 1. the mount
relay a pass $PA
out=$(mnt $RP "")
if echo "$out" | grep -q MOUNTED && echo "$out" | grep -q "$MARK1" && grep -q "$MARK2" "$W/share/fromB" 2>/dev/null; then
	pass "B mounts A's export through the relay, reads and writes"
else
	fail "the mount: $(echo $out | cut -c1-300)"
fi
kr=$(python3 -I "$H/wire.py" keyring "$RD/1.c2s" "$RD/1.s2c")
echo "    $(echo "$kr" | tr '\n' ';')"
if echo "$kr" | grep -q '^c2s 1 ' && echo "$kr" | grep -q '^s2c 1 '; then
	pass "each side's first message is the version, one byte"
else
	fail "the version messages: $kr"
fi
# ML-KEM-1024: an encapsulation key and a ciphertext of 1568 bytes
if echo "$kr" | grep -Eq ' 1568( |$)'; then
	pass "a message of 1568 bytes crosses (ML-KEM-1024's key and ciphertext)"
else
	fail "no message of ML-KEM-1024's size: $kr"
fi
leak=
for f in "$RD"/*.c2s "$RD"/*.s2c; do
	python3 -I "$H/wire.py" has "$f" "$MARK1" && leak="$leak $f:read"
	python3 -I "$H/wire.py" has "$f" "$MARK2" && leak="$leak $f:written"
done
[ -z "$leak" ] && pass "neither the file read nor the file written crosses in clear" || fail "in clear on the wire:$leak"

# 2. a channel with no confidentiality asked for
for alg in hmac_sha384 clear none; do
	relay c$alg pass $PA
	out=$(mnt $RP "-C $alg")
	if echo "$out" | grep -q NOT-MOUNTED; then
		pass "-C $alg refused by a listener with its default algorithms: $(echo "$out" | grep -v NOT-MOUNTED | head -1 | cut -c1-160)"
	else
		fail "-C $alg was taken: $(echo $out | cut -c1-200)"
		for f in "$RD"/*.s2c; do python3 -I "$H/wire.py" has "$f" "$MARK1" && fail "and the file crossed in clear"; done
	fi
done

# 3. the version rewritten to 2
relay v ver2 $PA
out=$(mnt $RP "")
sresp=$(python3 -I "$H/wire.py" keyring "$RD/1.c2s" "$RD/1.s2c" | grep '^s2c')
if echo "$out" | grep -q NOT-MOUNTED && echo "$sresp" | grep -q 'version 2'; then
	pass "the version rewritten to 2 is refused: $(echo "$sresp" | grep -o 'ERR\[[^]]*\]' | head -1)"
else
	fail "the version rewritten: $(echo $out | cut -c1-200) / $sresp"
fi

# 4. a byte changed in each of the client's first eight messages
for k in 1 2 3 4 5 6 7 8; do
	relay f$k flip=$k $PA
	out=$(mnt $RP "")
	# message 6, the ML-KEM ciphertext, fails only at the key
	# confirmation: the client is told the server's reason (it read the
	# hang-up as a version or algorithm the server did not take)
	if [ $k = 6 ] && ! echo "$out" | grep -q 'the server refused: .*changed on the way'; then
		fail "the client's ML-KEM ciphertext changed: the client was not told why: $(echo "$out" | grep -v NOT-MOUNTED | head -1)"
	elif echo "$out" | grep -q NOT-MOUNTED; then
		pass "a byte of the client's message $k changed: refused ($(echo "$out" | grep -v NOT-MOUNTED | head -1 | cut -c1-120))"
	else
		fail "a byte of the client's message $k changed: mounted"
	fi
done

# 5. TLS between the two nodes
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-384 -sha384 -nodes \
	-keyout "$W/k384.pem" -out "$W/c384.pem" -days 2 -subj /CN=localhost \
	-addext subjectAltName=DNS:localhost 2>/dev/null || { echo "FAIL: no certificate"; exit 1; }
echo hello > "$W/site/index.html"
PH=$(freeport)
"$EMU" -c1 -r"$ROOT" /dis/sh.dis -c "load std; ndb/cs; svc/httpd/httpd -c $T/c384.pem -k $T/k384.pem -a tcp!127.0.0.1!$PH $T/site; sleep 100000" </dev/null >"$W/H.log" 2>&1 &
pids="$pids $!"
for _ in $(seq 1 100); do python3 -c "import socket; socket.create_connection(('127.0.0.1', $PH), 1)" 2>/dev/null && break; sleep 0.2; done
relay t pass $PH
r=$(inferno 60 "ndb/cs; /dis/tests/tlsclient.dis tcp!127.0.0.1!$RP" | grep -E 'HANDSHAKE')
w=$(python3 -I "$H/wire.py" tls "$RD/1.c2s" "$RD/1.s2c")
echo "$w" | sed 's/^/    /'
ok=1
echo "$r" | grep -q HANDSHAKE-OK || ok=0
for l in "client versions 0304" "client suites 1302" "client groups 11ed" "server version 0304 suite 1302 group 11ed"; do
	echo "$w" | grep -qx "$l" || ok=0
done
echo "$w" | grep -Eq '^client shares 11ed:[0-9]+$' || ok=0
[ $ok = 1 ] && pass "core to core: the ClientHello offers the core alone, one share; the ServerHello chooses SecP384r1MLKEM1024, TLS_AES_256_GCM_SHA384, TLS 1.3" || fail "core to core TLS on the wire: $r"
sigs=$(echo "$w" | sed -n 's/^client sigs //p')
# the core's schemes as TLS numbers them: ECDSA P-384 with SHA-384
# (0503), RSA-PSS with SHA-384 (0805), PKCS #1 with SHA-384 and SHA-512
# (0501, 0601: the 3072-bit minimum is the key's, which TLS does not
# number); ecdsa-p384-sha512 has no TLS 1.3 number and is X.509's alone
[ "$(echo $sigs | tr ' ' '\n' | sort | tr '\n' ' ')" = "0501 0503 0601 0805 " ] && pass "its signature schemes are the core's: $sigs" || fail "the core's signature schemes on the wire: $sigs"
relay te pass $PH
r=$(timeout 60 "$EMU" -c1 -r"$ROOT" /dis/sh.dis -c "load std; ndb/cs; /dis/tests/tlsclient.dis tcp!127.0.0.1!$RP; echo halt > /dev/sysctl" </dev/null 2>&1 | grep HANDSHAKE)
w=$(python3 -I "$H/wire.py" tls "$RD/1.c2s" "$RD/1.s2c")
groups=$(echo "$w" | sed -n 's/^client groups //p')
if echo "$r" | grep -q HANDSHAKE-OK && [ "$(echo "$groups" | cut -d' ' -f1)" = 11ed ] && echo "$w" | grep -qx "server version 0304 suite 1302 group 11ed"; then
	pass "a client with every piece offers $groups, the hybrid first, and the core's server chooses it"
else
	fail "a client with every piece to the core: $r / $w"
fi

echo "----"
[ $fails = 0 ] && { echo "crypto wire: ALL PASS"; exit 0; }
echo "crypto wire: $fails FAILED (KEEP=1 keeps $W)"; exit 1
