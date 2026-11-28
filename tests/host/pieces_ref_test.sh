#!/bin/sh
#
# pieces_ref_test.sh -- the text pieces answer as Plan 9's do
#
# The commands a pipeline is made of (sed, seq, sort, uniq, grep, diff,
# cmp, tail, tee, wc, freq, comm, xargs) run on files of their own in
# the emulator, under -c0 and -c1, against answers kept in
# tests/host/pieces/*.cases. The answers were made by Plan 9's own tools
# (9base's, under rc); where this tree answers otherwise on purpose the
# case says so, and why (!plan9). Where 9base is installed the answers
# are checked against it again: an unmarked case must still be Plan
# 9's, a marked one must not be (it would be marked for nothing).
#
# These found sed's & lost in the 2026 migration (Forsyth's 2014 fix),
# $ taken for the end of the first file, G and H without their newline;
# xargs ending at the first command that exits; seq dying of -f 3;
# grep's $ missing a last line with no newline and a NUL cutting a line;
# diff blind to a last line with no newline and -b skipping every other
# character; freq crashing on a rune past U+FFFF; wc counting four-byte
# UTF-8 as bad; comm losing NULs; sort with no keys.
#
# 77 = skip (no emulator or python3).
#
set -u
ROOT="${ROOT:-$(cd "$(dirname "$0")/../.." && pwd)}"
cd "$ROOT"
EMU="${EMU:-}"
if [ -z "$EMU" ]; then
	for e in emu/Linux/o.emu emu/MacOSX/o.emu; do
		[ -x "$e" ] && { EMU=$e; break; }
	done
fi
[ -n "$EMU" ] && [ -x "$EMU" ] || { echo "pieces_ref_test: SKIP (no emulator)"; exit 77; }
command -v python3 >/dev/null 2>&1 || { echo "pieces_ref_test: SKIP (no python3)"; exit 77; }
[ -f dis/sed.dis ] || { echo "pieces_ref_test: SKIP (no dis tree)"; exit 77; }

fails=0
for mode in -c0 -c1; do
	echo "== $mode"
	EMUFLAGS=$mode python3 -B tests/host/pieces/check.py "$EMU" || fails=$((fails+1))
done
P9=${P9BIN:-/usr/lib/plan9/bin}
if [ -x "$P9/rc" ] && [ -x "$P9/sed" ]; then
	echo "== the answers against Plan 9's tools ($P9)"
	python3 -B tests/host/pieces/check.py --ref "$P9" || fails=$((fails+1))
else
	echo "(no 9base at $P9: the answers are not checked against Plan 9 again)"
fi
[ $fails = 0 ] && echo "pieces_ref_test: PASS" || { echo "pieces_ref_test: FAIL"; exit 1; }
