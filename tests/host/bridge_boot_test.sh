#!/bin/sh
#
# bridge_boot_test.sh — a root's bridges are unioned over /dis at boot
# (bridge(6), emuinit), and a root that carries none has the core alone.
#
#	booted from this tree: ns shows each bridge's dis bound after /dis,
#	level by level, and /dis/lib/crypt/group lists five groups;
#	booted with -r on a root that has the tree's dis and lib and no
#	bridge: nothing is said of bridges, /bridge is not there, ns has
#	no bind of one, the three directories of TLS's pieces list the
#	core alone (one group, five signature schemes, one suite);
#	from that root a TLS client reaches an httpd(8) started from it
#	(SecP384r1MLKEM1024, TLS 1.3, AES-256-GCM), and does not reach a
#	public server that the tree's own client does reach: it has no
#	group in common with it.  (Skipped with no network.)

. "$(dirname "$0")/common.sh"
cd "$ROOT"

[ -x "$EMU" ] || { echo "bridge_boot_test: SKIP (no emu)"; exit 77; }
for f in dis/emuinit.dis dis/lib/rootunion.dis dis/tests/tlsclient.dis dis/svc/httpd/httpd.dis \
	bridge/web/dis/lib/crypt/group/x25519.dis bridge/cnsa1/dis/lib/crypt/group/secp384r1.dis; do
	[ -f "$ROOT/$f" ] || { echo "bridge_boot_test: FAIL ($f not built)"; exit 1; }
done

fail=0
pass(){ echo "PASS: $1"; }
bad(){ echo "FAIL: $1"; fail=1; }
tmp=$(mktemp -d "${TMPDIR:-/tmp}/bridge_boot.XXXXXX")
pids=
trap 'for p in $pids; do kill -9 "$p" 2>/dev/null; done; rm -rf "$tmp"' EXIT

run(){	# run <root> <command>: an emulator on root, to completion
	root=$1; shift
	with_timeout 60 env -u CNSAMODE "$EMU" -c1 -r"$root" sh -c "$*; echo halt > /dev/sysctl" </dev/null 2>&1
}
LS='ls /dis/lib/crypt/group; echo SEP; ls /dis/lib/crypt/sig; echo SEP; ls /dis/lib/crypt/suite'

# 1. this tree, with its bridges
out=$(run "$ROOT" 'ns | grep bridge; echo SEP; ls /dis/lib/crypt/group')
binds=$(printf '%s\n' "$out" | sed '/^SEP$/,$d')
groups=$(printf '%s\n' "$out" | sed '1,/^SEP$/d')
ok=1
for b in "bind -a /bridge/cnsa1/dis /dis" "bind -a /bridge/web/dis /dis" \
	"bind -a /bridge/web/dis/lib /dis/lib" "bind -a /bridge/web/dis/lib/crypt /dis/lib/crypt" \
	"bind -a /bridge/cnsa1/dis/lib/crypt/group /dis/lib/crypt/group" \
	"bind -a /bridge/web/dis/lib/crypt/group /dis/lib/crypt/group" \
	"bind -a /bridge/web/dis/lib/crypt/sig /dis/lib/crypt/sig" \
	"bind -a /bridge/cnsa1/dis/lib/crypt/suite /dis/lib/crypt/suite" \
	"bind -a /bridge/web/dis/lib/crypt/suite /dis/lib/crypt/suite"; do
	printf '%s\n' "$binds" | grep -q "^$b *\$" || { ok=0; echo "    ns lacks: $b"; }
done
if [ $ok = 1 ]; then
	pass "booted from the tree, ns shows each bridge's dis after /dis, level by level ($(printf '%s\n' "$binds" | grep -c .) binds)"
else
	bad "the tree's bridges in ns:"; printf '%s\n' "$binds" | sed 's/^/    /'
fi
want="/dis/lib/crypt/group/secp256r1.dis
/dis/lib/crypt/group/secp384r1.dis
/dis/lib/crypt/group/secp384r1mlkem1024.dis
/dis/lib/crypt/group/x25519.dis
/dis/lib/crypt/group/x25519mlkem768.dis"
if [ "$groups" = "$want" ]; then
	pass "and /dis/lib/crypt/group lists five groups"
else
	bad "/dis/lib/crypt/group with the tree's bridges:"; printf '%s\n' "$groups" | sed 's/^/    /'
fi

# 2. a root with the tree's dis and lib, and no bridge
bare=$tmp/root
mkdir -p "$bare/tmp/site"
ln -s "$ROOT/dis" "$bare/dis"
ln -s "$ROOT/lib" "$bare/lib"
out=$(run "$bare" "echo booted; ns | grep bridge; echo SEP; ls /bridge; echo SEP; $LS")
first=$(printf '%s\n' "$out" | sed -n 1p)
binds=$(printf '%s\n' "$out" | sed '1d;/^SEP$/,$d')
rest=$(printf '%s\n' "$out" | sed '1,/^SEP$/d')
lsbridge=$(printf '%s\n' "$rest" | sed '/^SEP$/,$d')
lists=$(printf '%s\n' "$rest" | sed '1,/^SEP$/d')
if [ "$first" = booted ] && [ -z "$binds" ]; then
	pass "booted on a root with no bridge: nothing said, and ns has no bind of one"
else
	bad "a root with no bridge:"; printf '%s\n' "$out" | sed 's/^/    /'
fi
if printf '%s\n' "$lsbridge" | grep -q "does not exist"; then
	pass "ls /bridge fails there: $lsbridge"
else
	bad "ls /bridge on a root with no bridge gave: $lsbridge"
fi
want="/dis/lib/crypt/group/secp384r1mlkem1024.dis
SEP
/dis/lib/crypt/sig/ecdsa-p384-sha384.dis
/dis/lib/crypt/sig/ecdsa-p384-sha512.dis
/dis/lib/crypt/sig/rsa-pkcs1-sha384-3072.dis
/dis/lib/crypt/sig/rsa-pkcs1-sha512-3072.dis
/dis/lib/crypt/sig/rsa-pss-sha384-3072.dis
SEP
/dis/lib/crypt/suite/aes-256-gcm-sha384.dis"
if [ "$lists" = "$want" ]; then
	pass "the groups, signature schemes and suites there are the core alone: 1, 5, 1"
else
	bad "TLS's pieces on a root with no bridge:"; printf '%s\n' "$lists" | sed 's/^/    /'
fi

# 3. its TLS: to a server started from the same root
if command -v openssl >/dev/null 2>&1 && command -v python3 >/dev/null 2>&1; then
	echo "hello from a machine with no bridge" > "$bare/tmp/site/index.html"
	openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-384 -sha384 -nodes \
		-keyout "$bare/tmp/k384.pem" -out "$bare/tmp/c384.pem" -days 2 -subj /CN=localhost \
		-addext subjectAltName=DNS:localhost 2>/dev/null
	port=$(freeport)
	env -u CNSAMODE "$EMU" -c1 -r"$bare" sh -c "svc/httpd/httpd -c /tmp/c384.pem -k /tmp/k384.pem -a tcp!127.0.0.1!$port /tmp/site" </dev/null >"$tmp/httpd.log" 2>&1 &
	pids="$pids $!"
	up=0
	for _ in $(seq 1 100); do
		python3 -c "import socket; socket.create_connection(('127.0.0.1', $port), timeout=1)" 2>/dev/null && { up=1; break; }
		sleep 0.1
	done
	if [ $up = 1 ]; then
		r=$(run "$bare" "/dis/tests/tlsclient.dis tcp!127.0.0.1!$port" | grep -E 'HANDSHAKE|DATA|FAIL')
		if printf '%s\n' "$r" | grep -q "HANDSHAKE-OK version=0304 suite=1302 group=11ed" && printf '%s\n' "$r" | grep -q DATA-OK; then
			pass "two machines with no bridge: SecP384r1MLKEM1024, TLS 1.3, AES-256-GCM"
		else
			bad "a client with no bridge to an httpd with none:"; printf '%s\n' "$r" | sed 's/^/    /'
		fi
	else
		bad "an httpd on a root with no bridge did not start:"; sed 's/^/    /' "$tmp/httpd.log"
	fi
else
	echo "SKIP: no openssl or python3 for a server's certificate"
fi

# and to a public server, which the tree's own client reaches
PUBLIC=${BRIDGE_TEST_SERVER:-tcp!www.cloudflare.com!443}
r=$(run "$ROOT" "ndb/cs; /dis/tests/tlsclient.dis $PUBLIC" | grep -E 'HANDSHAKE|FAIL')
if printf '%s\n' "$r" | grep -q "HANDSHAKE-OK"; then
	r2=$(run "$bare" "ndb/cs; /dis/tests/tlsclient.dis $PUBLIC" | grep -E 'HANDSHAKE|FAIL')
	if printf '%s\n' "$r2" | grep -q "HANDSHAKE-FAIL"; then
		pass "$PUBLIC, reached with the tree's bridges ($(printf '%s' "$r" | sed 's/HANDSHAKE-OK //')), is not with none: $(printf '%s' "$r2" | sed 's/HANDSHAKE-FAIL: //' | cut -c1-100)"
	else
		bad "a client with no bridge to $PUBLIC: $r2"
	fi
else
	echo "SKIP: $PUBLIC not reached from the tree (no network?): $(printf '%s' "$r" | cut -c1-120)"
fi

exit $fail
