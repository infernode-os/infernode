#!/bin/sh
#
# tests/host/debug_remote_auth_test.sh -- svc/debug with keys, as a board
# serves its debugger by default
#
# A signer and a certificate made for the test (createsignerkey,
# mkauthinfo), and a second signer's the board does not trust. Two emus
# on the loopback: the board, started -D -c0, serving its debugger with
# svc/debug -k; the editor's side (tests/debugfs/remote_auth.sh):
#
#   - a mount with no authentication refused;
#   - a certificate from another signer refused;
#   - a second user certified by the same signer refused, and the board
#     saying so on its standard error (every certified user was served,
#     and whoever is served runs code as the board's owner); served by
#     a board started with -u naming that user;
#   - the right certificate asking for no encryption (-C none) refused:
#     listen requires AES-256-GCM unless told otherwise;
#   - the right certificate: the export's debug, up and prog, through an
#     ssl conversation over the TCP connection; a module put in up/,
#     started on the board and stopped at a breakpoint.
#
# Skips (exit 77) with no emulator, or what it needs not built.
#
. "$(dirname "$0")/common.sh"

[ -x "$EMU" ] || { echo "SKIP: no emulator at $EMU"; exit 77; }
for f in debugfs.dis svc/debug tests/debug_target.dis auth/createsignerkey.dis auth/mkauthinfo.dis listen.dis mount.dis; do
	[ -f "$ROOT/dis/$f" ] || { echo "SKIP: dis/$f not built"; exit 77; }
done
[ -f "$ROOT/tests/debug_target.sbl" ] || { echo "SKIP: tests/debug_target.sbl not built"; exit 77; }
TIMEOUT=${TIMEOUT:-90}
port=$(freeport)
addr="tcp!127.0.0.1!$port"
port2=$(freeport)
addr2="tcp!127.0.0.1!$port2"
keys=/tmp/debug_remote_auth.$port
mkdir -p "$ROOT$keys"
board=
board2=
BLOG=$(mktemp)
trap 'kill $board $board2 2>/dev/null; rm -rf "$ROOT$keys" "$ROOT$keys.port" "$ROOT$keys.port2" "$BLOG"' EXIT

# the keys: this realm's signer and a certificate from it; another's
with_timeout 60 "$EMU" -c1 -r"$ROOT" /dis/sh.dis -c "load std; user=\`{cat /dev/user}
	auth/createsignerkey -f $keys/signer dra-signer
	auth/mkauthinfo -k 'key=$keys/signer' \$user $keys/default
	auth/mkauthinfo -k 'key=$keys/signer' mallory $keys/mallory
	auth/createsignerkey -f $keys/othersigner dra-other
	auth/mkauthinfo -k 'key=$keys/othersigner' \$user $keys/other" </dev/null >/dev/null 2>&1
for k in default other mallory; do
	[ -s "$ROOT$keys/$k" ] || { echo "FAIL: could not make the key $k"; exit 1; }
done

"$EMU" -D -c0 -r"$ROOT" /dis/sh.dis -c "load std expr; run /tests/inferno/serveon.rc; ndb/cs; fn dbg { svc/debug -k $keys/default \$1 >[2] /dev/cons }; announce $port dbg; echo \$port > $keys.port; sleep 600" </dev/null >"$BLOG" 2>&1 &
board=$!
"$EMU" -D -c0 -r"$ROOT" /dis/sh.dis -c "load std expr; run /tests/inferno/serveon.rc; ndb/cs; fn dbg { svc/debug -k $keys/default -u mallory \$1 }; announce $port2 dbg; echo \$port > $keys.port2; sleep 600" </dev/null >/dev/null 2>&1 &
board2=$!
# where each board announced: the port chosen or one after it
# (tests/inferno/serveon.rc), written once it has; announce sends a
# command's standard error to /dev/null, so the first board's goes to
# its console, which is BLOG
i=0
while [ ! -s "$ROOT$keys.port" ] || [ ! -s "$ROOT$keys.port2" ]; do
	i=$((i+1)); [ $i -gt 600 ] && { echo "FAIL: the boards never listened"; exit 1; }
	kill -0 $board 2>/dev/null && kill -0 $board2 2>/dev/null || { echo "FAIL: the boards never listened"; exit 1; }
	sleep 0.1
done
addr="tcp!127.0.0.1!$(cat "$ROOT$keys.port")"
addr2="tcp!127.0.0.1!$(cat "$ROOT$keys.port2")"

out=$(with_timeout "$TIMEOUT" "$EMU" -c1 -r"$ROOT" /dis/sh.dis -c "addr='$addr'; addr2='$addr2'; keys=$keys; run /tests/debugfs/remote_auth.sh; echo halt > /dev/sysctl" 2>&1 < /dev/null)
rc=0
SUM=$(grep -n 'MARK:sum\b' "$ROOT/tests/debug_target.b" | cut -d: -f1)

check() {	# what, pattern
	if echo "$out" | grep -qE -- "$2"; then
		echo "PASS: $1"
	else
		echo "FAIL: $1 (no line matching: $2)"; rc=1
	fi
}

check "no authentication: refused" "^noauth: refused$"
check "another signer's certificate: refused" "^other: refused$"
check "another user the signer certifies: refused" "^mallory: refused$"
if grep -q "svc/debug: refused mallory" "$BLOG"; then
	echo "PASS: and the board says so on its standard error"
else
	echo "FAIL: the board's standard error: $(cat "$BLOG")"; rc=1
fi
check "that user served by a board started with -u mallory" "^named: /n/mal2/debug /n/mal2/prog /n/mal2/up$"
check "the right certificate asking for no encryption: refused" "^plain: refused$"
check "the right certificate: debug, up and prog" "^root: /n/client/debug /n/client/prog /n/client/up$"
check "through an ssl conversation over the TCP connection" "^lower: /net/tcp/[0-9]+"
check "a module started on the board through it, stopped at entry" "^event: stopped [0-9]+ entry$"
check "and at its breakpoint" "^event: stopped [0-9]+ breakpoint$"
check "the script ran to its end" "^DONE$"
crash=$(echo "$out" | grep -E 'SEGV: addr=|BUS: addr=|panic:|Broken:')
[ -n "$crash" ] && { echo "FAIL: a crash:"; echo "$crash" | head; rc=1; }
[ $rc -eq 0 ] || { echo "--- output:"; echo "$out" | head -60; }
exit $rc
