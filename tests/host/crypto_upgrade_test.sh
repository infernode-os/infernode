#!/bin/bash
#
# A machine of this tree beside one of an older tree, as during an
# upgrade: OLD=<the older tree's root, built> (its emu and dis/).  Each
# check says what happens and what each side is told; a refusal must
# say which end is to be updated or what is to be made again.
#
#   a. an old node in its default mode mounts a new one's export
#   b. a new node mounts an old one's (default)
#   c. an old node in its CNSA mode (CNSAMODE=1), with keys from the new
#      signer, mounts a new one's: refused, told to update.  The old
#      tree's CNSA mode is this tree's one form in all but the version
#      it sends ("2" with ML-KEM-1024's lengths; this tree sends "3"),
#      so every link is upgraded at both ends at once
#   d. a new node mounts an old one's in its CNSA mode: the same
#   e. a key file the old tree made by default, used by a new node
#   f. TLS: an old client (every piece it has) to a new httpd in the core
#   g. TLS: a new client in the core to an old httpd with a P-384 key
#
# Skipped with no OLD.  Not in CI: it needs a second build.
set -u
ROOT="${ROOT:-$(cd "$(dirname "$0")/../.." && pwd)}"
cd "$ROOT"
. tests/host/common.sh
[ -n "${OLD:-}" ] || { echo "SKIP: OLD= names no older tree"; exit 77; }
OEMU="$OLD/emu/$EMUHOST/o.emu"
[ -x "$EMU" ] && [ -x "$OEMU" ] || { echo "SKIP: an emu is not built"; exit 77; }
command -v openssl >/dev/null || { echo "SKIP: no openssl"; exit 77; }
. tests/host/freeport.sh
W="$ROOT/tmp/cryptoupgrade.$$"
mkdir -p "$W/share" "$W/site" "$W/keys"
U=/tmp/cuw	# the shared directory, bound there in each node
B="mkdir -p /tmp/cuw; bind '#U*$W' /tmp/cuw"
pids=
exec 2>/dev/null
cleanup(){ for p in $pids; do kill -9 "$p" 2>/dev/null; done; [ -n "${KEEP:-}" ] || rm -rf "$W"; }
trap cleanup EXIT INT TERM
fails=0
pass(){ echo "PASS: $1"; }
fail(){ echo "FAIL: $1"; fails=$((fails+1)); }
note(){ echo "    $1"; }
quiet(){ grep -v -e XDG_RUNTIME_DIR -e sdl3_preinit -e 'fsqid: top-bit'; }
# new / old: a command in a node of that tree (new: in the core)
new(){ timeout "$1" "$EMU" -c1 -r"$ROOT" /dis/sh.dis -c "load std; run /lib/sh/core; $B; $2; echo halt > /dev/sysctl" </dev/null 2>&1 | quiet; }
old(){ timeout "$1" env ${CNSA:+CNSAMODE=1} "$OEMU" -c1 -r"$OLD" /dis/sh.dis -c "load std; $B; $2; echo halt > /dev/sysctl" </dev/null 2>&1 | quiet; }
up(){ for _ in $(seq 1 100); do python3 -c "import socket; socket.create_connection(('127.0.0.1', $1), 1)" 2>/dev/null && return 0; sleep 0.2; done; return 1; }

echo shared > "$W/share/file"
# keys: the new tree's signer and certificates; the old tree's, made by
# its defaults
new 120 "auth/createsignerkey -f '$U/keys/nsigner' new-signer
	auth/mkauthinfo -k 'key=$U/keys/nsigner' \`{cat /dev/user} '$U/keys/n1'
	auth/mkauthinfo -k 'key=$U/keys/nsigner' \`{cat /dev/user} '$U/keys/n2'" >/dev/null
old 120 "auth/createsignerkey -f '$U/keys/osigner' old-signer
	auth/mkauthinfo -k 'key=$U/keys/osigner' \`{cat /dev/user} '$U/keys/o1'
	auth/mkauthinfo -k 'key=$U/keys/osigner' \`{cat /dev/user} '$U/keys/o2'" >/dev/null
for k in nsigner n1 n2 osigner o1 o2; do [ -s "$W/keys/$k" ] || { echo "FAIL: no key $k"; exit 1; }; done
note "the old tree's signer key: $(head -c 300 "$W/keys/osigner" | tr -c '[:print:]\n' '.' | head -2 | tr '\n' ' ' | cut -c1-120)"

# serve TREE PORT KEY: an export of the share from a node of TREE
serve(){
	local cmd="$B; ndb/cs; listen -k '$U/keys/$3' tcp!127.0.0.1!$2 {export '$U/share'}; sleep 100000"
	if [ $1 = new ]; then
		"$EMU" -c1 -r"$ROOT" /dis/sh.dis -c "load std; run /lib/sh/core; $cmd" </dev/null >"$W/srv.$2" 2>&1 &
	else
		env ${CNSA:+CNSAMODE=1} "$OEMU" -c1 -r"$OLD" /dis/sh.dis -c "load std; $cmd" </dev/null >"$W/srv.$2" 2>&1 &
	fi
	pids="$pids $!"
	up $2
}
mountcmd(){ echo "ndb/cs; mkdir -p /n/a; if {mount -k '$U/keys/$2' tcp!127.0.0.1!$1 /n/a} {echo MOUNTED; cat /n/a/file} {echo NOT-MOUNTED}"; }
srvsaid(){ grep -v -e XDG -e sdl3 -e fsqid "$W/srv.$1" | grep -i 'auth\|fail' | tail -1 | cut -c1-200; }

# a. old (default) -> new
P=$(freeport); serve new $P n1
out=$(CNSA= old 60 "$(mountcmd $P o2)")
note "old client: $(echo "$out" | grep -v NOT-MOUNTED | head -1 | cut -c1-200)"
note "new server: $(srvsaid $P)"
if echo "$out" | grep -q NOT-MOUNTED && echo "$out$(srvsaid $P)" | grep -qi 'update\|version'; then
	pass "a. an old node in its default mode is refused by a new one, told which is to be updated"
else
	fail "a. old (default) to new: $(echo $out | cut -c1-200)"
fi

# b. new -> old (default)
P=$(freeport); CNSA= serve old $P o1
out=$(new 60 "$(mountcmd $P n2)")
note "new client: $(echo "$out" | grep -v NOT-MOUNTED | head -1 | cut -c1-200)"
note "old server: $(srvsaid $P)"
if echo "$out" | grep -q NOT-MOUNTED && echo "$out" | grep -qi 'update\|version\|ML-DSA\|make it again'; then
	pass "b. a new node is refused by an old one in its default mode, and is told why"
else
	fail "b. new to old (default): $(echo $out | cut -c1-200)"
fi

# c. old (CNSA mode) -> new, keys from the new signer
P=$(freeport); serve new $P n1
out=$(CNSA=1 old 60 "$(mountcmd $P n2)")
note "old client (CNSA mode): $(echo "$out" | head -2 | tr '\n' ' ' | cut -c1-200)"
note "new server: $(srvsaid $P)"
if echo "$out" | grep -q NOT-MOUNTED && srvsaid $P | grep -q 'CNSA mode.*must be updated'; then
	pass "c. an old node in its CNSA mode is refused by a new one, which says the peer must be updated"
else
	fail "c. old (CNSA mode) to new: $(echo $out | cut -c1-200) / $(srvsaid $P)"
fi

# d. new -> old (CNSA mode)
P=$(freeport); CNSA=1 serve old $P n1
out=$(new 60 "$(mountcmd $P n2)")
note "new client: $(echo "$out" | head -2 | tr '\n' ' ' | cut -c1-200)"
note "old server (CNSA mode): $(srvsaid $P)"
if echo "$out" | grep -q NOT-MOUNTED && echo "$out" | grep -q 'CNSA mode.*must be updated'; then
	pass "d. a new node is refused by an old one in its CNSA mode, and told the peer must be updated"
else
	fail "d. new to old (CNSA mode): $(echo $out | cut -c1-200)"
fi

# e. a key the old tree made, on a new node
P=$(freeport); serve new $P n1
out=$(new 60 "$(mountcmd $P o2)")
note "new client with the old key: $(echo "$out" | grep -v NOT-MOUNTED | head -1 | cut -c1-200)"
if echo "$out" | grep -q NOT-MOUNTED && echo "$out" | grep -qi 'make it again\|ML-DSA-87'; then
	pass "e. a key file the old tree made is refused on a new node, saying to make it again"
elif echo "$out" | grep -q MOUNTED; then
	note "the old tree's default key is one the new tree takes"
	pass "e. a key file the old tree made works on a new node"
else
	fail "e. an old key on a new node: $(echo $out | cut -c1-200)"
fi

# TLS
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-384 -sha384 -nodes \
	-keyout "$W/k384.pem" -out "$W/c384.pem" -days 2 -subj /CN=localhost \
	-addext subjectAltName=DNS:localhost 2>/dev/null
echo hello > "$W/site/index.html"
# f. old client -> new httpd in the core
P=$(freeport)
"$EMU" -c1 -r"$ROOT" /dis/sh.dis -c "load std; run /lib/sh/core; $B; ndb/cs; svc/httpd/httpd -c '$U/c384.pem' -k '$U/k384.pem' -a tcp!127.0.0.1!$P '$U/site'; sleep 100000" </dev/null >"$W/h.$P" 2>&1 &
pids="$pids $!"; up $P
r=$(CNSA= old 60 "ndb/cs; /dis/tests/tlsclient.dis tcp!127.0.0.1!$P" | grep HANDSHAKE)
note "old client: $r"
echo "$r" | grep -q 'HANDSHAKE-OK.*group=11ed' && pass "f. an old TLS client reaches a new httpd in the core on SecP384r1MLKEM1024" || fail "f. old TLS client to a new httpd in the core: $r"
# g. new client in the core -> old httpd
P=$(freeport)
CNSA= ; "$OEMU" -c1 -r"$OLD" /dis/sh.dis -c "load std; $B; ndb/cs; svc/httpd/httpd -c '$U/c384.pem' -k '$U/k384.pem' -a tcp!127.0.0.1!$P '$U/site'; sleep 100000" </dev/null >"$W/h.$P" 2>&1 &
pids="$pids $!"; up $P
r=$(new 60 "ndb/cs; /dis/tests/tlsclient.dis tcp!127.0.0.1!$P" | grep HANDSHAKE)
note "new client in the core: $r"
echo "$r" | grep -q 'HANDSHAKE-OK.*group=11ed' && pass "g. a new TLS client in the core reaches an old httpd on SecP384r1MLKEM1024" || fail "g. new TLS client in the core to an old httpd: $r"

echo "----"
[ $fails = 0 ] && { echo "crypto upgrade: ALL PASS"; exit 0; }
echo "crypto upgrade: $fails FAILED (KEEP=1 keeps $W)"; exit 1
