#!/bin/sh
#
# wm_dock_test.sh - wm/wm keeps the window typed into clear of a docked
# keyboard (wm/osk), as a phone pans its app above its own keyboard.
#
# On a phone's Desktop a window low on the screen (where the second
# one goes) was left under the keyboard when it was shown: what was
# typed into it could not be seen.
#
# One emu under SDL's dummy driver, a 600x900 wm/wm: a shell swept
# near the bottom and clicked into, then the keyboard shown.  The shell
# is moved up above the keyboard, its size kept (it fits); a second
# shell, taller than the room above the keyboard, clicked into while it
# is shown, is moved up and made that tall.
#
set -e
. "$(dirname "$0")/common.sh"
set -u

[ -x "$EMU" ] || { echo "SKIP: no emulator at $EMU"; exit 77; }
for f in wm/wm.dis wm/osk.dis wm/shell.dis; do
	[ -f "$ROOT/dis/$f" ] || { echo "SKIP: dis/$f not built"; exit 77; }
done

W="$ROOT/tmp/wm_dock_test.$$"
rm -rf "$W"
mkdir -p "$W"
trap '[ -n "${KEEP:-}" ] || rm -rf "$W"' EXIT

cat > "$W/run.sh" <<'RUN'
load std
fn ptr { echo m $1 $2 $3 > /dev/pointer }
fn click { ptr $1 $2 $3; ptr $1 $2 0 }
fn drag { ptr $2 $3 $1; ptr $4 $5 $1; ptr $4 $5 0 }
fn show { sleep 3; echo R $1 `{cat /chan/wmwindows} }
wm/osk -s &
sleep 3
# New (under the pointer at a click of button 3), swept low on the screen
click 300 100 4
drag 4 20 600 580 880
sleep 3
click 300 740 1
show low
echo show > /mnt/osk/ctl
show shown
# a second, taller than the room above the keyboard, clicked into
click 300 100 4
drag 4 40 100 560 860
sleep 3
click 300 200 1
show tall
echo R done
echo halt > '#c/sysctl'
RUN
SDL_VIDEODRIVER=dummy with_timeout 90 "$EMU" -c1 -pheap=512m -pmain=512m -pimage=512m \
	-g600x900 -r"$ROOT" wm/wm sh /tmp/wm_dock_test.$$/run.sh > "$W/log" 2>&1 < /dev/null || true
if ! grep -q '^R done' "$W/log"; then
	if grep -q -i 'no display\|headless\|cannot.*draw\|winctl' "$W/log"; then
		echo "SKIP: no display in this emulator (a headless build)"
		exit 77
	fi
	echo "FAIL: the session did not finish"; grep -v fsqid "$W/log" | tail -10; exit 1
fi

fail=0
# the window whose left edge is x, from a line of windows (id x0 y0 x1 y1 ...)
win() {
	sed -n "s/^R $1 //p" "$W/log" | awk -v x=$2 '{for(i=1;i+4<=NF;i+=5) if($(i+1)==x) print $(i+1), $(i+2), $(i+3), $(i+4)}'
}
kb() { win $1 0; }

set -- $(win low 20)
[ $# -eq 4 ] || { echo "FAIL: no shell swept: $(grep '^R low' "$W/log")"; exit 1; }
h0=$(($4 - $2))
set -- $(kb shown)
[ $# -eq 4 ] || { echo "FAIL: no keyboard shown: $(grep '^R shown' "$W/log")"; exit 1; }
ktop=$2
set -- $(win shown 20)
if [ $# -eq 4 ] && [ $4 -le $ktop ] && [ $(($4 - $2)) -eq $h0 ]; then
	echo "PASS: the shell typed into moved above the keyboard, its size kept ($*; keyboard from $ktop)"
else
	echo "FAIL: the shell typed into is under the keyboard ($*; keyboard from $ktop)"; fail=1
fi
set -- $(kb tall)
ktop=$2
set -- $(win tall 40)
if [ $# -eq 4 ] && [ $4 -le $ktop ] && [ $2 -ge 0 ] && [ $(($4 - $2)) -gt 100 ]; then
	echo "PASS: a taller one clicked into made to fit above it ($*; keyboard from $ktop)"
else
	echo "FAIL: a taller one clicked into is under the keyboard ($*; keyboard from $ktop)"; fail=1
fi
exit $fail
