#!/bin/sh
#
# charon_restrict_test.sh — what Charon makes at a page's size is made
# restricted (prog(3)), and its small helpers are not.
#
# A page's paint and Charon's picture of it (its `image' file) were made by
# whoever asked, not restricted: text turned on its side, megabytes of
# arrays at each paint, came from the last eighth of the heap, kept for
# the rest.  Restricting all of Charon from outside was tried and is worse:
# its 9P servers and the process that watches the heap for a runaway script
# are then refused 48 bytes, and die, as soon as any program passes the
# mark.  tests/charon_restrict.b holds the heap past it: the paint and the
# picture are refused, the other files answer, and both are made again
# once there is room.

. "$(dirname "$0")/common.sh"
cd "$ROOT"

[ -x "$EMU" ] || { echo "SKIP: emulator not found at $EMU"; exit 77; }
for f in dis/tests/charon_restrict.dis dis/wm/charon.dis; do
	[ -f "$f" ] || { echo "SKIP: $f not built"; exit 77; }
done

rc=0
for mode in -c1 -c0; do
	out=$(SDL_VIDEODRIVER=dummy with_timeout 120 "$EMU" $mode -pheap=256m -r"$ROOT" /dis/tests/charon_restrict.dis 2>&1 < /dev/null)
	if echo "$out" | grep -q '^FAIL no display'; then
		echo "SKIP: no display"
		exit 77
	fi
	val() { echo "$out" | sed -n "s/^RESULT $1=//p"; }
	bad=
	echo "$out" | grep -q '^DONE$' || bad="it did not finish"
	[ "$(val paint)" = text ] || bad="${bad:-the page was not painted to begin with}"
	[ "$(val before)" -gt 100000 ] 2>/dev/null || bad="${bad:-no picture of the page to begin with}"
	[ "$(val held)" = -1 ] || bad="${bad:-the browser took memory past its mark}"
	[ "$(val paintheld)" = none ] || bad="${bad:-a paint took memory past the mark}"
	[ "$(val title)" -gt 0 ] 2>/dev/null || bad="${bad:-the title was not given while memory was short}"
	echo "$out" | grep -q 'Broken' && bad="${bad:-a process broke}"
	echo "$out" | sed -n '/^HELD/,/^LETGO/p' | grep 'cannot allocate' | grep -qv 'restricted Prog' && bad="${bad:-a process not restricted was refused}"
	echo "$out" | grep 'cannot allocate' | grep -q 'restricted Prog' || bad="${bad:-nothing was refused for being restricted}"
	[ "$(val after)" = "$(val before)" ] || bad="${bad:-the picture did not come back: $(val after)}"
	[ "$(val paintafter)" = text ] || bad="${bad:-the page was not painted after}"
	if [ -n "$bad" ]; then
		echo "FAIL ($mode): $bad"
		echo "$out" | head -20
		rc=1
	else
		echo "PASS ($mode): paint and picture refused past the mark, the title still given; both made again after"
	fi
done
exit $rc
