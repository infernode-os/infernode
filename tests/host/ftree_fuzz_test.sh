#!/bin/sh
#
# ftree_fuzz_test.sh — wm/ftree (appl/wm/ftree.b) and its copier
# (appl/lib/ftree/cptree.b) under wm/wm with the SDL dummy driver: each
# fault fuzzing found (tests/ftree/cases.sh), each in an ftree of its
# own, then the fuzzer (tests/ftree_fuzz.b), random keys, clicks,
# commands and changes to the files held to a model of the tree shown.
#
# FTREE_FUZZ="-s seed -n steps" runs others.
#
set -e
. "$(dirname "$0")/common.sh"
set -u

[ -x "$EMU" ] || { echo "SKIP: emulator not found at $EMU"; exit 77; }
for f in dis/wm/wm.dis dis/wm/ftree.dis dis/lib/ftree/cptree.dis dis/tests/ftree_fuzz.dis; do
	[ -f "$ROOT/$f" ] || { echo "SKIP: $f not built"; exit 77; }
done
syms=$(nm "$EMU" 2>/dev/null || true)
if [ -n "$syms" ] && ! printf '%s\n' "$syms" | grep -q sdl3_mainloop; then
	echo "SKIP: $EMU is a headless build and has no display"
	exit 77
fi

T=tmp/ftree_fuzz_test.$$
D="$ROOT/$T"
mkdir -p "$D"
trap 'rm -rf "$D"' EXIT
cd "$ROOT"

# run CASE: an emulator of its own, /tmp the case's directory
run() {
	d="$T/$1"
	mkdir -p "$d/t"
	if [ "$1" = loop ]; then
		mkdir -p "$d/t/x/y"
		echo f > "$d/t/x/y/f"
		ln -s . "$d/t/self" && ln -s .. "$d/t/x/up" && ln -s ../.. "$d/t/x/y/top"
	fi
	echo "${FTREE_FUZZ:--s 1 -n 70}" > "$d/args"
	SDL_VIDEODRIVER=dummy with_timeout 90 "$EMU" -c1 -pheap=256m -pimage=256m -g1000x800 -r"$ROOT" \
		/dis/sh.dis -c "bind -c /$d /tmp; wm/wm sh /tests/ftree/cases.sh $1" \
		</dev/null >"$d/log" 2>&1 || true
}
run names & run row & run self & run fuzz &
wait
run prompt & run click & run loop & run hidden &
wait

failed=0
got() { sed -n "s/^C $1 //p" "$T/$1/log"; }
want() {
	g=$(got "$1")
	if [ "$g" = "$2" ]; then
		echo "PASS: $3"
	else
		echo "FAIL: $3: \"$g\", not \"$2\""
		failed=1
	fi
}
want names 3 "a file's name does nothing but be shown (clicked, no file is gone)"
want self 'one one 6' "a folder pasted into a folder in it is copied once"
want prompt 'theme' "bind here asks for the source and the flags, and binds"
want click 'theme' "a click elsewhere does not take the prompt's keys, or move the bind"
want loop 'answers 7' "expand all ends in a folder that holds links to itself"
want hidden 'one refused refused refused' "ctl binds on the folder named, and says what it could not do"
# ink IMAGE x0 y0 x1 y1: pixels there unlike the one at the bottom right
ink() {
	python3 -I - "$@" <<'PY' || echo none
import sys
sys.path.insert(0, 'tools')
import p9img2png
a = p9img2png.load(sys.argv[1])
x0, y0, x1, y1 = map(int, sys.argv[2:6])
bg = a.px(x1 - 1, y1 - 1)
print(sum(1 for y in range(y0, y1) for x in range(x0, x1) if a.px(x, y) != bg))
PY
}
n=$(ink "$D/row/s.img" 30 95 400 114)
m=$(ink "$D/row/s.img" 30 118 400 136)
if [ "$n" != 0 ] && [ "$n" != none ] && [ "$m" = 0 ]; then
	echo "PASS: a name with a brace in it is one row"
else
	echo "FAIL: a name with a brace in it is not one row (the last row $n pixels, below it $m)"
	failed=1
fi
n=$(ink "$D/self/s.img" 270 548 470 563)
if [ "$n" != none ] && [ "$n" -ge 100 ]; then
	echo "PASS: what a paste left out is said in the status line ($n pixels)"
else
	echo "FAIL: a paste that left something out says nothing ($n pixels)"
	failed=1
fi
if grep -q '^fuzz: ok' "$T/fuzz/log"; then
	echo "PASS: random use agrees with the model"
else
	echo "FAIL: random use:"
	sed -n '/^fuzz:/,$p' "$T/fuzz/log" | head -60
	failed=1
fi
if grep Broken "$T"/*/log; then
	echo "FAIL: a program broke"
	failed=1
fi
[ $failed = 0 ] || exit 1
echo "ftree_fuzz_test: PASS"
