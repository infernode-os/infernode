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
keys=/tmp/debug_remote_auth.$port
mkdir -p "$ROOT$keys"
board=
trap 'kill $board 2>/dev/null; rm -rf "$ROOT$keys" "$ROOT$keys.port"' EXIT

# the keys: this realm's signer and a certificate from it; another's
with_timeout 60 "$EMU" -c1 -r"$ROOT" /dis/sh.dis -c "load std; user=\`{cat /dev/user}
	auth/createsignerkey -f $keys/signer dra-signer
	auth/mkauthinfo -k 'key=$keys/signer' \$user $keys/default
	auth/createsignerkey -f $keys/othersigner dra-other
	auth/mkauthinfo -k 'key=$keys/othersigner' \$user $keys/other" </dev/null >/dev/null 2>&1
for k in default other; do
	[ -s "$ROOT$keys/$k" ] || { echo "FAIL: could not make the key $k"; exit 1; }
done

"$EMU" -D -c0 -r"$ROOT" /dis/sh.dis -c "load std expr; run /tests/inferno/serveon.rc; ndb/cs; fn dbg { svc/debug -k $keys/default \$1 }; announce $port dbg; echo \$port > /tmp/debug_remote_auth.$port.port; sleep 600" </dev/null >/dev/null 2>&1 &
board=$!
# where the board announced: the port chosen or one after it
# (tests/inferno/serveon.rc), written once it has
i=0
while [ ! -s "$ROOT/tmp/debug_remote_auth.$port.port" ]; do
	i=$((i+1)); [ $i -gt 600 ] && { echo "FAIL: the board never listened"; exit 1; }
	kill -0 $board 2>/dev/null || { echo "FAIL: the board never listened"; exit 1; }
	sleep 0.1
done
addr="tcp!127.0.0.1!$(cat "$ROOT/tmp/debug_remote_auth.$port.port")"

out=$(with_timeout "$TIMEOUT" "$EMU" -c1 -r"$ROOT" /dis/sh.dis -c "addr='$addr'; keys=$keys; run /tests/debugfs/remote_auth.sh; echo halt > /dev/sysctl" 2>&1 < /dev/null)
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
