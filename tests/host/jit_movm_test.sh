#!/bin/sh
#
# tests/host/jit_movm_test.sh
#
# Small copies and time slices under the amd64 JIT: runs
# tests/jit_movm_test.b under -c0 and -c1, each of which must print the
# framework's PASS line and no crash signature. A copy of 8 to 64 bytes with
# no pointers (movm: an adt, a tuple) is compiled as loads and stores of
# words (it was REP MOVSB: 17 ns for 24 bytes, and a load of what it had
# just stored waited for it); each size, between locals, elements and
# fields, an element onto itself, the bytes either side unchanged. And a
# Prog that calls through a function reference and then slices a string
# keeps its time slice: the call, left to the VM's C, set R.t, and the
# slice, also left to C and checking R.t after, took it for its own and
# returned to the scheduler every time round (3.5 million rounds of the
# scheduler a second under a JavaScript workload).
#
# Skips (exit 77) when there is no emulator or the tests are not built.
#
. "$(dirname "$0")/common.sh"

[ -x "$EMU" ] || { echo "SKIP: no emulator at $EMU"; exit 77; }
[ -f "$ROOT/dis/tests/jit_movm_test.dis" ] || { echo "SKIP: dis/tests/jit_movm_test.dis not built"; exit 77; }

TIMEOUT=${TIMEOUT:-120}
rc=0
for c in 0 1; do
	out=$(with_timeout "$TIMEOUT" "$EMU" -c$c -r"$ROOT" /dis/sh.dis -c "/dis/tests/jit_movm_test.dis; echo halt > /dev/sysctl" 2>&1 < /dev/null)
	if echo "$out" | grep -q "^PASS$" && ! echo "$out" | grep -q -- '--- FAIL\|SEGV: addr=\|BUS: addr=\|panic:'; then
		echo "PASS: small copies right and the time slice kept under -c$c"
	else
		echo "FAIL: jit_movm_test failed under -c$c:"
		echo "$out" | grep -v sdl3 | head -20
		rc=1
	fi
done

exit $rc
