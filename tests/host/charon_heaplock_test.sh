#!/bin/sh
#
# charon_heaplock_test.sh — Charon's layout lock is let go by a process
# refused memory while it holds it.  Layout, painting and fonts are one
# page's at a time, in every window: Pg.close and loadfonts took the lock
# with no handler, and one refused a list's cell went on holding it, so
# that no page was laid out or painted again until Charon was started
# again (page-fuzz 4310046: a 128 MB heap, every session waiting for the
# lock, nobody at work).  tests/charon_heaplock.b fills the heap to its
# last cell, closes a page, lets go of the heap and paints another,
# under -c1 and -c0.
#
. "$(dirname "$0")/common.sh"

[ -x "$EMU" ] || { echo "SKIP: emulator not found at $EMU"; exit 77; }
for f in dis/tests/charon_heaplock.dis dis/lib/web/page.dis; do
	[ -f "$ROOT/$f" ] || { echo "SKIP: $f not built"; exit 77; }
done

T=tmp/charon_heaplock_test.$$
W="$ROOT/$T"
mkdir -p "$W"
trap 'rm -rf "$W"' EXIT
echo '<p>A page</p><p style="color: red">of text</p>' > "$W/index.html"

for mode in c1 c0; do
	with_timeout 90 "$EMU" -$mode -pheap=64m -r"$ROOT" /dis/tests/charon_heaplock.dis \
		"file:///$T/index.html" > "$W/log.$mode" 2>&1 < /dev/null &
	eval "pid$mode=$!"
done
# emu goes on after its command: stopped once it has said "end"
for mode in c1 c0; do
	eval "pid=\$pid$mode"
	while kill -0 "$pid" 2>/dev/null && ! grep -a -q '^end' "$W/log.$mode"; do
		sleep 0.2
	done
	kill "$pid" 2>/dev/null
done
wait 2>/dev/null

fail=0
for mode in c1 c0; do
	if grep -a -q '^ok ' "$W/log.$mode"; then
		echo "PASS: -$mode: another page painted after a close refused memory"
	else
		echo "FAIL: -$mode: $(grep -a -E '^fail|panic' "$W/log.$mode" | head -1)"; fail=1
	fi
done
[ $fail = 0 ] && echo "ALL PASS"
exit $fail
