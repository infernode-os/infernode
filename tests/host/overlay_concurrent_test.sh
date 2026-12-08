#!/bin/sh
#
# overlay_concurrent_test.sh — tool calls made at once share an
# activity's overlay and leave its record whole, through
# tests/tools9p/overlay.sh.
#
# Every tool call builds its name space, and building it rewrote the
# overlay's record (.cowmeta: cowfs its basepath= line, nsconstruct its
# boot= line), each by truncating the file and writing it again.  A call
# made at the same time read it between the two, found no boot=, took
# the overlay for one an earlier session had left, and set it aside
# (kept-0-...): the files the agent had staged were gone from its view
# in the middle of its task, and once a kept-0 directory was there every
# later such call failed, "namespace restriction failed".  The record is
# now written only when it changes.
#
#  - after twenty rounds of four calls at once, no call was refused;
#  - no overlay was set aside;
#  - the first file staged is still read at the end;
#  - the record is its two lines and nothing else.
#
set -e
. "$(dirname "$0")/common.sh"
set -u

[ -x "$EMU" ] || { echo "SKIP: emulator not found at $EMU"; exit 77; }
for f in dis/veltro/tools9p.dis dis/veltro/tools/write.dis dis/veltro/tools/grep.dis; do
	[ -f "$ROOT/$f" ] || { echo "SKIP: $f not built"; exit 77; }
done

T=tmp/overlay_concurrent_test.$$
# the folder granted: not under /tmp, which is not granted
W=usr/inferno/overlay_concurrent_test.$$
mkdir -p "$ROOT/$T" "$ROOT/$W"
echo hello > "$ROOT/$W/a"
LOG="$ROOT/$T/log"
trap 'rm -rf "$ROOT/$T" "$ROOT/$W"' EXIT
cd "$ROOT"
with_timeout 120 "$EMU" -r"$ROOT" /dis/sh.dis -c "bind -c /$T /tmp; /tests/tools9p/overlay.sh /$W" \
	</dev/null >"$LOG" 2>&1 || true

failed=0
fail() { echo "FAIL: $*"; failed=1; }
pass() { echo "PASS: $*"; }
f() { cat "$ROOT/$T/$1" 2>/dev/null || true; }

grep -q '^R done' "$LOG" || { fail "the driver did not finish"; tail -20 "$LOG"; exit 1; }

refused=$(cat "$ROOT/$T"/err.write.* 2>/dev/null | grep -c . || true)
wrote=$(grep -l '^wrote' "$ROOT/$T"/r.write.* 2>/dev/null | grep -c . || true)
if [ "$refused" = 0 ] && [ "$wrote" = 20 ] && ! grep -q 'restrictns failed' "$LOG"; then
	pass "twenty rounds of four calls at once: none refused"
else
	fail "$refused calls refused, $wrote of 20 wrote: $(grep 'restrictns failed' "$LOG" | head -1)"
fi

if [ "$(f r.cow | grep -c .)" = 1 ] && ! f r.cow | grep -q kept; then
	pass "no overlay set aside"
else
	fail "overlays: $(f r.cow | tr '\n' ' ')"
fi

if f r.first | grep -q '^wrote' && f r.last | grep -q 'kept'; then
	pass "the first file staged is still read at the end"
else
	fail "first: $(f r.first | head -1); read at the end: $(f r.last | head -1)"
fi

if [ "$(f r.meta | grep -c .)" = 2 ] && f r.meta | grep -q -x "basepath=/$W" &&
   f r.meta | grep -q -x -E 'boot=[0-9]+'; then
	pass "the overlay's record is its two lines"
else
	fail "record: $(f r.meta | tr '\n' '|')"
fi

if [ $failed != 0 ]; then
	echo "--- emulator output:"
	tail -30 "$LOG"
	exit 1
fi
echo "overlay_concurrent_test: PASS"
