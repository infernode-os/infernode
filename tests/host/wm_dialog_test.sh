#!/bin/sh
#
# wm_dialog_test.sh — what a program tells its user and needs no answer
# to (dialog(2)'s notice), under wm/wm: a strip along the bottom of the
# program's own window, which moves the rest up, covers nothing and
# stops nothing until Dismiss (it was a window of its own over the
# program, which did nothing else until it was answered).
#
# tests/dialog_strip.b asks for notices in a window of its own and
# prints what the window is like; then wm/edit, given a directory, is
# typed into with its notice shown, Dismiss clicked and typed into
# again, wm/rt with no module is asked for three things, and wm/deb to
# search its source.
#
set -e
. "$(dirname "$0")/common.sh"
set -u

[ -x "$EMU" ] || { echo "SKIP: emulator not found at $EMU"; exit 77; }
for f in dis/wm/edit.dis dis/wm/rt.dis dis/wm/deb.dis dis/wm/wm.dis dis/lib/dialog.dis dis/tests/dialog_strip.dis; do
	[ -f "$ROOT/$f" ] || { echo "SKIP: $f not built"; exit 77; }
done
syms=$(nm "$EMU" 2>/dev/null || true)
if [ -n "$syms" ] && ! printf '%s\n' "$syms" | grep -q sdl3_mainloop; then
	echo "SKIP: $EMU is a headless build and has no display"
	exit 77
fi

T=tmp/wm_dialog_test.$$
D="$ROOT/$T"
mkdir -p "$D"
trap 'rm -rf "$D"' EXIT
cat > "$D/fns" <<'EOT'
load std
fn ptr { echo m $1 $2 $3 > /dev/pointer }
fn click { ptr $1 $2 0; ptr $1 $2 1; ptr $1 $2 0; sleep 1 }
EOT
cat > "$D/strip" <<'EOT'
/dis/tests/dialog_strip
EOT
# Dismiss is at the right of the window's last line; the File menu's
# Save As... at 25 102, as in tests/edit/drive.sh
cat > "$D/edit" <<'EOT'
run /tmp/fns
wm/edit /dev &
sleep 4
echo WINDOWS `{cat /chan/wmwindows}
scap /tmp/edit0.img
echo -n 'with it shown,' > /dev/keyboard
sleep 1
click 600 465
scap /tmp/edit1.img
echo -n ' and after' > /dev/keyboard
sleep 1
click 20 12
click 25 102
sleep 1
echo /tmp/saved > /dev/keyboard
sleep 2
echo SAVED `{cat /tmp/saved}
echo halt > '#c/sysctl'
EOT
cat > "$D/rt" <<'EOT'
run /tmp/fns
wm/rt &
sleep 4
click 20 12
click 25 62
click 55 12
click 60 36
click 55 12
click 60 56
echo WINDOWS `{cat /chan/wmwindows}
scap /tmp/rt.img
echo halt > '#c/sysctl'
EOT
# Search, Search For; the window is put to the right of its Stack window
cat > "$D/deb" <<'EOT'
run /tmp/fns
wm/deb -f /tests/debug_target.b &
sleep 5
scap /tmp/deb0.img
click 470 20
click 475 64
echo count > /dev/keyboard
sleep 1
echo WINDOWS `{cat /chan/wmwindows}
scap /tmp/deb1.img
echo halt > '#c/sysctl'
EOT
cd "$ROOT"
for c in strip edit rt deb; do
	SDL_VIDEODRIVER=dummy with_timeout 90 "$EMU" -c1 -pheap=256m -pimage=256m -g1000x800 -r"$ROOT" \
		/dis/sh.dis -c "bind -c /$T /tmp; wm/wm sh /tmp/$c" </dev/null >"$D/$c.log" 2>&1 &
done
wait

failed=0
ok() { echo "PASS: $*"; }
bad() { echo "FAIL: $*"; failed=1; }
if ! grep -q '^N done' "$D/strip.log"; then
	bad "dialog_strip did not finish"; cat "$D/strip.log"; exit 1
fi
# step and what: a shell test on its strips, lines, window height (of) and body height
val() { sed -n "s/^N $1 .*$2=\([^ ]*\).*/\1/p" "$D/strip.log"; }
text() { sed -n "s/^N $1 .*text=//p" "$D/strip.log"; }
is() {
	strips=$(val "$1" strips) lines=$(val "$1" lines) of=$(val "$1" of) body=$(val "$1" body)
	if [ -n "$strips" ] && eval "[ $2 ]"; then ok "$3"; else bad "$3: $(grep "^N $1 " "$D/strip.log")"; fi
}
none=$(val none body)
is one '$strips -eq 1 -a $body -lt $((none - 15)) -a $body -gt $((none - 60))' "a notice is a strip that moves the rest up"
[ "$(text typed)" = typed ] && ok "the window is typed into with it shown" || bad "typed with it shown, the window has '$(text typed)'"
is same '$strips -eq 1' "the same said again is not shown twice"
is long '$strips -eq 2 -a $lines -ge 3 -a $((2 * body)) -ge $((of - 10))' "a long one is wrapped to the window"
is dismissed '$strips -eq 0 -a $body -eq $none' "dismissed, the window is as it was"
is five '$strips -ge 2 -a $strips -lt 5 -a $((2 * body)) -ge $((of - 10))' "many take half the window at most"
grep -q '^N latest Number: 4$' "$D/strip.log" && ok "and the latest is there" || bad "the latest of many is not there"
is resized '$strips -eq 1 -a $body -gt 400' "a window made larger keeps it at the bottom"
grep -q 'past the window' "$D/strip.log" && bad "$(grep 'past the window' "$D/strip.log")" || ok "Dismiss is inside the window each time"
is small '$strips -eq 0' "a window with no room is left alone"
grep -q '^N windows 2$' "$D/strip.log" && ok "and is told in a box of its own" \
	|| bad "a window with no room: $(grep '^N windows' "$D/strip.log"), not 2"
is asked '$strips -eq 1 -a $body -lt $((none - 15))' "a question is a strip too"
case $(text asked) in *'?'*) ok "and the window is typed into with it there";; *) bad "typed with a question there: '$(text asked)'";; esac
is entry '$strips -eq 1' "another question takes its place"
reply() {
	if grep -qF "N reply-$1 $2" "$D/strip.log"; then ok "$3"; else bad "$3: $(grep "^N reply-$1" "$D/strip.log")"; fi
}
reply typed '0 [a b; destroy .body [x} \n]' "what is typed comes back as it was typed"
reply escape '1 [' "Escape is the last button"
is answered '$strips -eq 0' "an answered question goes"
reply box '0 [in a box]' "a window with no room is asked in a box of its own"
errs=$(sed -n 's/^N errors //p' "$D/strip.log" | tr -d '\n ')
[ -z "$errs" ] && ok "no Tk error is left for the program to find" || bad "Tk errors left: $errs"

for c in edit rt; do
	set -- $(sed -n 's/^WINDOWS //p' "$D/$c.log")
	[ $# -eq 5 ] && ok "wm/$c tells its user in its own window" || bad "wm/$c: the windows are '$*', not its own alone"
done
saved=$(sed -n 's/^SAVED //p' "$D/edit.log")
[ "$saved" = "with it shown, and after" ] && ok "wm/edit is typed into before and after Dismiss" \
	|| bad "wm/edit saved '$saved'"
# the glyph's red (a third as much green), in the strip at the window's
# bottom left
red() {
	python3 -I - "$D/$1.img" $2 $3 ${4:-8} ${5:-32} <<'PY'
import sys
sys.path.insert(0, 'tools')
import p9img2png
im = p9img2png.load(sys.argv[1])
n = 0
for y in range(int(sys.argv[2]), int(sys.argv[3])):
    for x in range(int(sys.argv[4]), int(sys.argv[5])):
        p = im.px(x, y)
        r, g = int(p[0:2], 16), int(p[2:4], 16)
        n += r > 120 and r > 2*g
print(n)
PY
}
[ "$(red edit0 448 484)" -gt 10 ] && ok "its sign is drawn" || bad "no sign drawn in wm/edit's strip"
[ "$(red edit1 448 484)" -eq 0 ] && ok "and gone at a click on Dismiss" || bad "wm/edit's strip is there after a click on Dismiss"
n=0
for y in 185 223 261; do [ "$(red rt $y $((y + 38)))" -gt 10 ] && n=$((n + 1)); done
[ $n -eq 3 ] && ok "three from wm/rt are shown together" || bad "wm/rt shows $n of its three"
set -- $(sed -n 's/^WINDOWS //p' "$D/deb.log")
[ $# -eq 10 ] && [ "$(red deb0 70 440 480 960)" -eq 0 ] && [ "$(red deb1 70 440 480 960)" -gt 200 ] \
	&& ok "wm/deb asks what to search for in its window, and finds it" \
	|| bad "wm/deb's search: the windows are '$*', $(red deb1 70 440 480 960) pixels of the text picked out"
exit $failed
