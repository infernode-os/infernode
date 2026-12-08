#!/bin/sh
#
# eval_test.sh — eval(1)'s scripts and the tasks of tests/eval, with no
# model: each task passes with its own solution as the agent and fails
# with an agent that does nothing (a check that passes wrong work, or
# refuses right work, is found here); eval/score, eval/gate and
# eval/veltrostat on the records.  tests/evaldrive/drive.sh is its driver.
#
set -e
. "$(dirname "$0")/common.sh"
set -u

[ -x "$EMU" ] || { echo "SKIP: emulator not found at $EMU"; exit 77; }
[ -f "$ROOT/dis/sh.dis" ] || { echo "SKIP: dis not built"; exit 77; }

LOG="$(mktemp)"
EMU_PID=
cleanup() {
	[ -z "$EMU_PID" ] || kill -9 "$EMU_PID" 2>/dev/null || true
	rm -f "$LOG"
}
trap cleanup EXIT HUP INT TERM

"$EMU" -c1 -r"$ROOT" /dis/sh.dis /tests/evaldrive/drive.sh > "$LOG" 2>&1 &
EMU_PID=$!
i=0
while kill -0 "$EMU_PID" 2>/dev/null && [ "$i" -lt 300 ]; do
	grep -q '^DRIVER_DONE$' "$LOG" 2>/dev/null && break
	sleep 1
	i=$((i + 1))
done
kill -9 "$EMU_PID" 2>/dev/null || true
wait "$EMU_PID" 2>/dev/null || true
EMU_PID=

if grep -q '^EVAL_PASS$' "$LOG" && ! grep -q '^FAIL' "$LOG"; then
	echo "PASS: eval_test"
	exit 0
fi
echo "FAIL: eval_test"
cat "$LOG"
exit 1
