#!/bin/sh
#
# tests/host/slice_time_test.sh
#
# A Prog's time slice is bounded in time, not only in instructions.
#
# A slice was 2048 instructions whatever they cost, and one that clears
# megabytes is one instruction: beside two Progs allocating 4MB arrays
# and nothing else, every system call of any other Prog (which waits for
# the VM for three slices on its way back) took 240 ms and more.  A
# large block is charged to its slice (libinterp/heap.c:/^nheapok) and
# the scheduler times the slices of a Prog that runs them out and cuts
# its count (emu/port/dis.c:/^vmachine).  Runs tests/slice_time_test.b
# under -c0 and -c1; each must print the framework's PASS line and no
# crash signature.
#
# Skips (exit 77) when there is no emulator or the test is not built.
#
. "$(dirname "$0")/common.sh"

[ -x "$EMU" ] || { echo "SKIP: no emulator at $EMU"; exit 77; }
[ -f "$ROOT/dis/tests/slice_time_test.dis" ] || { echo "SKIP: dis/tests/slice_time_test.dis not built"; exit 77; }
mkdir -p "$ROOT/tmp"

TIMEOUT=${TIMEOUT:-120}
rc=0
for c in 0 1; do
	out=$(with_timeout "$TIMEOUT" "$EMU" -c$c -r"$ROOT" /dis/sh.dis -c "/dis/tests/slice_time_test.dis -v; echo halt > /dev/sysctl" 2>&1 < /dev/null)
	if echo "$out" | grep -q "^PASS$" && ! echo "$out" | grep -q -- '--- FAIL\|--- SKIP\|SEGV: addr=\|BUS: addr=\|panic:'; then
		echo "PASS: system calls are not held by long slices under -c$c"
		echo "$out" | grep 'us each' | sed 's/^/    /'
	else
		echo "FAIL: system calls were held by long slices under -c$c:"
		echo "$out" | grep -v sdl3 | head -20
		rc=1
	fi
done
exit $rc
