#!/bin/sh
#
# stopwrite_test.sh — the emulator stopped and continued (kill -STOP, a
# container paused, the host asleep) while it writes to something slow:
# the host ends such a write part way, and the emulator returned what had
# gone as a short write, which few programs look for: the rest was lost.
# To a TCP connection (emu/port/ipif6-posix.c), a host command
# (devcmd.c) and a host FIFO (devfs-posix.c), all of it arrives; and a
# Prog blocked in a write is still killed (tests/stopwrite.b).
#
# Skips (exit 77) with no emulator or no python3.
#
. "$(dirname "$0")/common.sh"

[ -x "$EMU" ] || { echo "SKIP: no emulator at $EMU"; exit 77; }
[ -f "$ROOT/dis/tests/stopwrite.dis" ] || { echo "SKIP: dis/tests/stopwrite.dis not built"; exit 77; }
command -v python3 >/dev/null 2>&1 || { echo "SKIP: no python3"; exit 77; }

T=tmp/stopwrite_test.$$
D="$ROOT/$T"
mkdir -p "$D"
trap 'rm -rf "$D"' EXIT
mkfifo "$D/fifo" || { echo "SKIP: no FIFOs here"; exit 77; }

python3 - "$D" "$EMU" -c1 -r"$ROOT" /dis/tests/stopwrite.dis "/$T/fifo" <<'PY'
import os, signal, subprocess, sys, threading, time
d, cmd = sys.argv[1], sys.argv[2:]
def slow():
    f = open(d + '/fifo', 'rb', 0)
    while f.read(30000):
        time.sleep(.002)
threading.Thread(target=slow, daemon=True).start()
with open(d + '/log', 'w') as log:
    p = subprocess.Popen(cmd, stdin=subprocess.DEVNULL, stdout=log, stderr=log)
    t = time.time()
    while p.poll() is None and time.time() - t < 90:
        time.sleep(.01)
        p.send_signal(signal.SIGSTOP)
        time.sleep(.01)
        p.send_signal(signal.SIGCONT)
    if p.poll() is None:
        p.kill()
PY

rc=0
for l in "WROTE tcp 20000000 short 0" "ARRIVED 20000000" "WROTE cmd 20000000 short 0" "WROTE fifo 20000000 short 0" "KILLED"; do
	if grep -q "^$l\$" "$D/log"; then echo "PASS: $l"
	else echo "FAIL: not '$l' but '$(grep "^${l%% [0-9]*}" "$D/log")'"; rc=1; fi
done
[ $rc = 0 ] || grep -v '^fs:\|sdl3' "$D/log" | tail -10
exit $rc
