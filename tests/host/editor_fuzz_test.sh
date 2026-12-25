#!/bin/sh
#
# editor_fuzz_test.sh — wm/editor (appl/wm/editor.b) under wm/wm with
# the SDL dummy driver: each fault its fuzzer found (tests/editor/cases.sh),
# then the fuzzer (tests/editor_fuzz.b), random keys, clicks and commands
# held to a model of the document, all undone and all redone.
#
# EDITOR_FUZZ="-s seed -n rounds -k ops" runs others.
#
set -e
. "$(dirname "$0")/common.sh"
set -u

[ -x "$EMU" ] || { echo "SKIP: emulator not found at $EMU"; exit 77; }
for f in dis/wm/wm.dis dis/wm/editor.dis dis/tests/editor_fuzz.dis; do
	[ -f "$ROOT/$f" ] || { echo "SKIP: $f not built"; exit 77; }
done
syms=$(nm "$EMU" 2>/dev/null || true)
if [ -n "$syms" ] && ! printf '%s\n' "$syms" | grep -q sdl3_mainloop; then
	echo "SKIP: $EMU is a headless build and has no display"
	exit 77
fi

T=tmp/editor_fuzz_test.$$
mkdir -p "$ROOT/$T"
LOG="$ROOT/$T/log"
trap 'rm -rf "$ROOT/$T"' EXIT
cd "$ROOT"
echo "${EDITOR_FUZZ:--s 1 -n 8}" > "$T/args"
SDL_VIDEODRIVER=dummy with_timeout 240 "$EMU" -c1 -pheap=512m -pimage=512m -g1000x800 -r"$ROOT" \
	/dis/sh.dis -c "bind -c /$T /tmp; wm/wm sh /tests/editor/cases.sh" \
	</dev/null >"$LOG" 2>&1 || true

failed=0
want() {
	g=$(sed -n "s/^C $1 //p" "$LOG")
	if [ "$g" = "$2" ]; then
		echo "PASS: $1"
	else
		echo "FAIL: $1: \"$g\", not \"$2\""
		failed=1
	fi
}
want paste 'P|Qhello|'
want paste.undo 'hello|'
want paste.redo 'P|Qhello|'
want insert.undo 'hello|'
want replace.undo 'hello|'
want undo.selected 'a|'
want delete.past 'he|'
want insert.blanks '__foohello|'
want replace.blanks 'a__b|'
want replace.lines 'a|bZ|'
want shorter '|'
want echoed hello
want open.undo 'other||'
want open.none '1 /tmp/other 0'
want prompt 'one_|'
want absent 'write error'
want directory 'write error'
set -- $(sed -n 's/^R start //p' "$LOG") 0 0 0 0 0
n=$(python3 -I - "$ROOT/$T/save0.img" "$ROOT/$T/save1.img" $(($2 + 200)) $(($5 - 26)) $(($4 - 4)) $(($5 - 4)) <<'PY' || echo 0
import sys
sys.path.insert(0, 'tools')
import p9img2png
a = p9img2png.load(sys.argv[1]); b = p9img2png.load(sys.argv[2])
x0, y0, x1, y1 = map(int, sys.argv[3:7])
print(sum(1 for y in range(y0, y1) for x in range(x0, x1) if a.px(x, y) != b.px(x, y)))
PY
)
if [ "$n" -ge 100 ]; then
	echo "PASS: a save that fails says so in the status line ($n pixels)"
else
	echo "FAIL: a save that fails says nothing ($n pixels)"
	failed=1
fi
if grep -q '^fuzz: ok' "$LOG" && ! grep -q 'Broken' "$LOG"; then
	echo "PASS: random use agrees with the model"
else
	echo "FAIL: random use:"
	sed -n '/^fuzz:/,$p;/Broken/p' "$LOG" | head -60
	failed=1
fi
[ $failed = 0 ] || exit 1
echo "editor_fuzz_test: PASS"
