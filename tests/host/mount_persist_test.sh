#!/bin/sh
#
# mount_persist_test.sh - mount -P (styxpersist(2)) keeps its files over a
# connection that is lost.  Two emulators on the loopback, one exporting
# a directory, the other mounting it through a relay that loses a request
# or a reply now and then and the connection with it
# (tests/host/mount_persist/relay.py).
#
# - a file being written when the connection goes holds all that was
#   written: it was opened again with its first mode, and one opened to
#   be truncated lost what it had, with every write a success;
# - so does a file just made: its directory was opened in its place;
# - random work, one process and several, two of them killed as they read
#   (tests/persist_ops.b): what succeeded is so, no read or write fails,
#   and the mount goes on answering.
#
set -e
. "$(dirname "$0")/common.sh"
set -u

[ -x "$EMU" ] || { echo "SKIP: emulator not found at $EMU"; exit 77; }
command -v python3 >/dev/null || { echo "SKIP: no python3"; exit 77; }
for f in styxlisten export mount lib/styxpersist tests/persist_ops; do
	[ -f "$ROOT/dis/$f.dis" ] || { echo "SKIP: dis/$f.dis not built"; exit 77; }
done

T=tmp/mount_persist_test.$$
pids=
trap 'kill $pids 2>/dev/null || true; rm -rf "$ROOT/$T"' EXIT
cd "$ROOT"
failed=0

# session NAME SEED EVERY COMMAND: the command, with /$T/NAME/m the mount
# of /$T/NAME/d
session() {
	d=$T/$1
	mkdir -p "$d/d" "$d/m"
	head -c 100000 /dev/zero >"$d/d/big"
	sport=$(freeport); rport=$(freeport)
	with_timeout 100 "$EMU" -c1 -r"$ROOT" /dis/sh.dis -c \
		"styxlisten -A 'tcp!127.0.0.1!$sport' export /$d/d" </dev/null >"$d/server" 2>&1 &
	pids="$pids $!"
	with_timeout 100 python3 -I tests/host/mount_persist/relay.py "$rport" "$sport" "$2" "$3" "$d/lost" >"$d/relay" 2>&1 &
	pids="$pids $!"
	i=0
	while [ $i -lt 50 ] && ! python3 -I -c "
import socket
for p in ($sport, $rport): socket.create_connection(('127.0.0.1', p)).close()" 2>/dev/null; do
		sleep 0.2
		i=$((i+1))
	done
	with_timeout 60 "$EMU" -c1 -r"$ROOT" /dis/sh.dis -c \
		"mount -P -c -A 'tcp!127.0.0.1!$rport' /$d/m; $4; echo halt > '#c/sysctl'" \
		</dev/null >"$d/out" 2>&1 || true
}

# work NAME SEED EVERY MODE N
work() {
	session "$1" "$2" "$3" "tests/persist_ops $4 /$T/$1/m $2 $5"
	d=$T/$1
	if ! grep -q '^END' "$d/out"; then
		echo "FAIL: $4, seed $2: the mount stopped answering"
	elif grep -q '^BAD' "$d/out"; then
		echo "FAIL: $4, seed $2"
	elif [ "$(wc -l <"$d/lost")" -lt 3 ]; then
		echo "FAIL: $4, seed $2: the connection was hardly lost: nothing was tried"
	else
		echo "PASS: $4, seed $2: the connection lost $(wc -l <"$d/lost") times"
		return
	fi
	grep '^BAD\|^styxpersist\|Broken\|unexpected' "$d/out" | head -20
	failed=1
}

for s in 1 2 5 6; do work "one$s" $s 40 one 300; done
for s in 1 2; do work "many$s" $s 150 many 15; done

[ $failed = 0 ] || exit 1
echo "mount_persist_test: ALL PASS"
