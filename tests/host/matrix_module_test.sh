#!/bin/sh
#
# matrix_module_test.sh — a display module of wm/matrix that raises an
# exception (tests/matrix_bad.b, in each of the calls Matrix makes; a Tk
# one, tests/matrix_badtk.b, in its update; a service as it starts,
# tests/matrix_badsvc.b) is let go with the reason said, and Matrix and
# its other modules go on: a module beside them still updated, the
# composition unloaded by ctl.  The first ended Matrix and its window.
#
# Skips (exit 77) with no SDL emulator, or the programs not built.
#
set -e
. "$(dirname "$0")/common.sh"
set -u

[ -x "$EMU" ] || { echo "SKIP: emulator not found at $EMU"; exit 77; }
for f in wm/matrix tests/matrix_bad tests/matrix_badtk tests/matrix_badsvc; do
	[ -f "$ROOT/dis/$f.dis" ] || { echo "SKIP: dis/$f.dis not built"; exit 77; }
done
syms=$(nm "$EMU" 2>/dev/null || true)
if [ -n "$syms" ] && ! printf '%s\n' "$syms" | grep -q sdl3_mainloop; then
	echo "SKIP: $EMU is a headless build and has no display"
	exit 77
fi

T=tmp/matrix_module_test.$$
D="$ROOT/$T"
mkdir -p "$D/mod" "$D/theme"
trap 'rm -rf "$D"' EXIT
cd "$ROOT"
for m in bad badtk badsvc; do cp dis/tests/matrix_$m.dis "$D/mod/$m.dis"; done
cp lib/lucifer/theme/* "$D/theme/"

# the module that works is the left half; the others are a column of
# their own, the ones to be clicked at the bottom of the right half
cat > "$D/comp" <<C
layout hsplit 50 50
right vsplit 50 50
right/top hsplit 50 50
right/bottom hsplit 50 50
right/top/left vsplit 50 50
right/top/right vsplit 50 50
right/bottom/left vsplit 50 50
right/bottom/right vsplit 50 50
left bad /$T/none
right/top/left/top bad /$T/init
right/top/left/bottom bad /$T/resize
right/top/right/top bad /$T/update
right/top/right/bottom bad /$T/draw
right/bottom/left/top badtk /$T/tk
right/bottom/left/bottom bad /$T/pointer
right/bottom/right/top bad /$T/key
right/bottom/right/bottom bad /$T/retheme
service badsvc /
C
cat > "$D/run.sh" <<X
load std
bind -a /$T/mod /dis/matrix
fn click { echo m \$1 \$2 1 > /dev/pointer; echo m \$1 \$2 0 > /dev/pointer; sleep 1 }
wm/matrix -g 800x600 /$T/comp &
sleep 4
click 500 540
click 700 390
echo -n x > /dev/keyboard
sleep 1
echo -n halo > /lib/lucifer/theme/current
sleep 3
scap /$T/end.img
n = \`{cat /$T/none}
sleep 6
echo R none \$n \`{cat /$T/none}
echo 'layout vsplit 50 50
top bad /$T/shutdown
bottom bad /$T/none' > /mnt/matrix/composition
sleep 3
echo unload > /mnt/matrix/ctl
sleep 2
echo R windows \`{cat /chan/wmwindows}
echo halt > '#c/sysctl'
X
SDL_VIDEODRIVER=dummy with_timeout 60 "$EMU" -c1 -g1000x700 -r"$ROOT" \
	/dis/sh.dis -c "bind -bc /$T/theme /lib/lucifer/theme; wm/wm sh /$T/run.sh" </dev/null >"$D/log" 2>&1 || true

failed=0
ok() { if [ "$1" = 0 ]; then echo "PASS: $2"; else echo "FAIL: $2"; failed=1; fi; }
set +e
grep -q 'matrix: init bad: .*array bounds' "$D/log"; ok $? "one that fails in init said so"
for o in resize update draw pointer key retheme shutdown; do
	grep -q "matrix: bad: $o: .*array bounds" "$D/log"; ok $? "one that fails in $o said so"
done
grep -q 'matrix: badtk: update: .*dereference of nil' "$D/log"; ok $? "a Tk one that fails in update said so"
grep -q 'matrix: init badsvc: .*bad service' "$D/log"; ok $? "a service that fails in init said so"
set -- $(sed -n 's/^R none//p' "$D/log")
[ $# = 2 ] && [ "$2" -gt "$1" ]; ok $? "after all of them the module beside them goes on (${*:-nothing})"
grep -q '^R windows [0-9]' "$D/log"; ok $? "and Matrix's window is there"
[ $failed = 0 ] || { grep -v '^fs:\|sdl3' "$D/log" | tail -30; exit 1; }
echo "matrix_module_test: PASS"
