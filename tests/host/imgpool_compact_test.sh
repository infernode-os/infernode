#!/bin/sh
#
# imgpool_compact_test.sh — the image pool compacted under windows,
# save images and draws leaves the pool whole and the pixels where they
# were.  poolcompact (emu/port/alloc.c, os/port/alloc.c) moved a block
# without its tail, which names the block's header: freeing the block
# after it joined whatever was at the old place, and a free block lay
# over live ones.  From there an image freed inside another block
# ("alloc:D2B ... in image"), the allocator faulted, a bus error on ARM;
# only once the pool was full enough to compact, so on heavy pages and
# not on others (tools/charon-fuzz found it on a page of large images).
#
# Runs tests/imgpool_compact.dis over eight seeds, each in an emulator
# with a 48M image pool of its own.  Before the fix five of the eight
# failed: seeds 1, 3, 6 and 8 ended the emulator (6 with "alloc:D2B ...
# in image", as charon-fuzz saw it) and seed 2 read back another
# colour.  IMGPOOL_EMU runs another emulator.
#
. "$(dirname "$0")/common.sh"
EMU="${IMGPOOL_EMU:-$EMU}"

[ -x "$EMU" ] || { echo "SKIP: emulator not found at $EMU"; exit 77; }
[ -f "$ROOT/dis/tests/imgpool_compact.dis" ] || { echo "SKIP: dis/tests/imgpool_compact.dis not built"; exit 77; }

T="$ROOT/tmp/imgpool_compact_test.$$"
mkdir -p "$T"
trap '[ -n "${KEEP:-}" ] || rm -rf "$T"' EXIT

fail=0
for seed in 1 2 3 4 5 6 7 8; do
	log="$T/log.$seed"
	with_timeout 300 "$EMU" -c1 -pimage=48m -r"$ROOT" \
		/dis/tests/imgpool_compact.dis $seed > "$log" 2>&1 < /dev/null
	done=$(grep '^done ' "$log")
	if [ -z "$done" ]; then
		echo "FAIL: seed $seed: the emulator did not finish"
		grep -E 'panic|alloc:|SEGV|fault' "$log" | head -3
		fail=1
	elif ! echo "$done" | grep -q ' bad 0$'; then
		echo "FAIL: seed $seed: pixels moved: $done"
		grep '^bad:' "$log" | head -3
		fail=1
	elif ! echo "$done" | grep -qv ' refused 0 '; then
		echo "FAIL: seed $seed: the pool never filled, so it never compacted: $done"
		fail=1
	else
		echo "PASS: seed $seed: $done"
	fi
done
[ $fail = 0 ] && echo "ALL PASS"
exit $fail
