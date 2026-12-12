#!/bin/sh
#
# tests/host/debug_remote_test.sh -- svc/debug: a board's debugger,
# debugfs(4), used from another machine through its export
#
# Two emus on the loopback: the board, started -D -c0 with a Prog of its
# own running (sleep) and svc/debug -A serving its debugger; and the
# editor's side, which mounts the export and (tests/debugfs/remote.sh):
#
#   - finds debug, up and prog in it;
#   - puts a module (tests/debug_target.dis and its .sbl) in up/, starts
#     it on the board, and stops at a breakpoint set by source line, the
#     stack naming the function there;
#   - attaches to a Prog of the board's blocked in a system call (sleep
#     600): the attach returns at once and the Prog is "running" (the
#     grab waits for its next instruction: attach waited for the sleep,
#     and for ever on a server waiting for a request); then to one that
#     wakes each second (a sh loop), which is "stopped ... pause" within
#     seconds, its stack read; each let go by kill, still running.
#
# The export is unauthenticated (-A) here; svc/debug without -A uses
# listen(1)'s keys, which twonode_auth_test.sh exercises.
#
# Skips (exit 77) with no emulator, or debugfs or the target not built.
#
. "$(dirname "$0")/common.sh"

[ -x "$EMU" ] || { echo "SKIP: no emulator at $EMU"; exit 77; }
for f in debugfs.dis svc/debug tests/debug_target.dis; do
	[ -f "$ROOT/dis/$f" ] || { echo "SKIP: dis/$f not built"; exit 77; }
done
[ -f "$ROOT/tests/debug_target.sbl" ] || { echo "SKIP: tests/debug_target.sbl not built"; exit 77; }
TIMEOUT=${TIMEOUT:-90}
port=$(freeport)
addr="tcp!127.0.0.1!$port"

looppid="$ROOT/tmp/debug_remote.$port"
mkdir -p "$ROOT/tmp"
"$EMU" -D -c0 -r"$ROOT" /dis/sh.dis -c "load std expr; sleep 600 & echo \$apid > /tmp/debug_remote.$port.sleep; {while {} {sleep 1}} & echo \$apid > /tmp/debug_remote.$port; run /tests/inferno/serveon.rc; fn dbg { svc/debug -A \$1 }; announce $port dbg; echo \$port > /tmp/debug_remote.$port.port; sleep 600" </dev/null >/dev/null 2>&1 &
board=$!
trap 'kill $board 2>/dev/null; rm -f "$looppid" "$looppid.sleep" "$looppid.port"' EXIT
# where the board announced: the port chosen or one after it
# (tests/inferno/serveon.rc), written once it has
i=0
while [ ! -s "$ROOT/tmp/debug_remote.$port.port" ]; do
	i=$((i+1)); [ $i -gt 600 ] && { echo "FAIL: the board never listened"; exit 1; }
	kill -0 $board 2>/dev/null || { echo "FAIL: the board never listened"; exit 1; }
	sleep 0.1
done
addr="tcp!127.0.0.1!$(cat "$ROOT/tmp/debug_remote.$port.port")"

out=$(with_timeout "$TIMEOUT" "$EMU" -c1 -r"$ROOT" /dis/sh.dis -c "addr='$addr'; looppid=/tmp/debug_remote.$port; run /tests/debugfs/remote.sh; echo halt > /dev/sysctl" 2>&1 < /dev/null)
rc=0
SUM=$(grep -n 'MARK:sum\b' "$ROOT/tests/debug_target.b" | cut -d: -f1)

check() {	# what, pattern
	if echo "$out" | grep -qE -- "$2"; then
		echo "PASS: $1"
	else
		echo "FAIL: $1 (no line matching: $2)"; rc=1
	fi
}

check "the export holds debug, up and prog" "^root: /n/client/debug /n/client/prog /n/client/up$"
check "a module put in up/ starts on the board, stopped at entry" "^event: stopped [0-9]+ entry$"
check "and stops at its breakpoint" "^event: stopped [0-9]+ breakpoint$"
check "the breakpoint set at its line, from the .sbl beside the .dis" "^ctl: bpt /tests/debug_target.b $SUM $SUM$"
check "the stack: sum, in the uploaded module" "^stack: 0 sum /tests/debug_target.b $SUM [0-9]+ /mnt/debug/up/t.dis$"
check "the board's own Prog found in prog/" "^sleeper: [0-9]+$"
check "an attach to a Prog in a system call returns at once, running" "^blocked: [0-9]+ running "
check "let go by kill, still there" "^letgo: [0-9]+ .*Sleep"
check "an attach to one that runs: stopped, pause" "^attached: stopped [0-9]+ pause$"
check "procs: it, stopped" "^procs: [0-9]+ stopped "
check "its stack read" "^loopstack: 0 "
check "let go, still running its loop" "^looplet: [0-9]+ "
check "the script ran to its end" "^DONE$"
crash=$(echo "$out" | grep -E 'SEGV: addr=|BUS: addr=|panic:|Broken:')
[ -n "$crash" ] && { echo "FAIL: a crash:"; echo "$crash" | head; rc=1; }
[ $rc -eq 0 ] || { echo "--- output:"; echo "$out" | head -60; }
exit $rc
