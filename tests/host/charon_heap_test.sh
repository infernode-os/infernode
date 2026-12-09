#!/bin/sh
#
# charon_heap_test.sh — a page's script that fills the heap is stopped
# with room left.  The heap is the whole emulator's: a node cloned into
# itself forty times (a page tools/charon-fuzz made) took it to its
# limit, and every process's allocation was refused after, the
# browser's, a window manager's and the shell's ("emu stopped
# answering").  The realm's watchdog (browser.b) stops the page's
# scripts at seven eighths, as it stops one past its 30 seconds.
#
# Runs tests/charon_fuzz.dis on the page (the engine directly, then a
# session with scripts) in an emulator with a 256M heap.
#
. "$(dirname "$0")/common.sh"

[ -x "$EMU" ] || { echo "SKIP: emulator not found at $EMU"; exit 77; }
for f in dis/tests/charon_fuzz.dis dis/lib/web/browser.dis; do
	[ -f "$ROOT/$f" ] || { echo "SKIP: $f not built"; exit 77; }
done

T=tmp/charon_heap_test.$$
W="$ROOT/$T"
mkdir -p "$W"
trap '[ -n "${KEEP:-}" ] || rm -rf "$W"' EXIT
cat > "$W/index.html" <<'EOF'
<div id=a>x <b>y</b></div><a href="z">link</a>
<script>
var a = document.getElementById('a');
for (var i = 0; i < 40; i++) { try { a.appendChild(a.cloneNode(true)); } catch (e) {} }
</script>
EOF
echo "heap file:///$T/index.html 800 600 3" > "$W/list"

fail=0
for mode in c1 c0; do
	with_timeout 300 "$EMU" -$mode -pheap=256m -pmain=512m -pimage=512m -r"$ROOT" \
		/dis/tests/charon_fuzz.dis -t 120000 "/$T/list" > "$W/log.$mode" 2>&1 < /dev/null
	if ! grep -q '^end' "$W/log.$mode"; then
		echo "FAIL: -$mode: the page did not finish"; tail -5 "$W/log.$mode"; fail=1
	elif grep -q 'cannot allocate' "$W/log.$mode"; then
		echo "FAIL: -$mode: the heap was filled"; grep 'cannot allocate' "$W/log.$mode" | head -2; fail=1
	elif grep -qE '^(broken|hung|internal) ' "$W/log.$mode"; then
		echo "FAIL: -$mode: $(grep -E '^(broken|hung|internal) ' "$W/log.$mode" | head -1)"; fail=1
	else
		echo "PASS: -$mode: the script was stopped with the heap not full"
	fi
done
[ $fail = 0 ] && echo "ALL PASS"
exit $fail
