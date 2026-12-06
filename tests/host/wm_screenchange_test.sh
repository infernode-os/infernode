#!/bin/sh
#
# wm_screenchange_test.sh - wm/wm's screen changing shape (a phone or
# tablet turned) with wm/osk docked along its bottom: after each turn
# the keyboard is still on the screen, along its bottom and as wide as
# it, and still answers; and hidden at the end, where it was is the
# window manager's again.
#
# A phone's Desktop turned to landscape and back left the keyboard
# dead, by four faults in wm/wm:
#   - a client was told to reshape before it was told the screen's new
#     size, so wm/osk placed itself by the old screen: a strip as wide
#     as the landscape screen on the portrait one
#   - on the next turn wm/wm scaled that window to the new screen and
#     clamped only its far corner: inside out (top below bottom), and
#     the window it made of that was refused, unchecked
#   - wm/osk (a Plain window, which may be moved, not remade) asked for
#     that rectangle; with no image to move wm/wm's setorigin refused,
#     and reshape said yes regardless: wm/osk waited for an image for
#     ever, and took no touch again
#   - fitrect put a window past the screen's far edge at its near one
#
# And wmclient let go of a window it had deleted only in the window
# manager: still held, it stayed on the display under everything drawn
# after it (the phone showed keys, half the screen wide, from a
# keyboard hidden long before).
#
# One emu under SDL's dummy driver: a wm/wm whose screen is a window
# of another (a nested wm/wm), resized by the outer one's menu from
# landscape to portrait and back, three times.  The inner one records
# its windows after each turn and whether wm/osk's ctl (read by its
# main loop) still answers.
#
set -e
. "$(dirname "$0")/common.sh"
set -u

[ -x "$EMU" ] || { echo "SKIP: no emulator at $EMU"; exit 77; }
for f in wm/wm.dis wm/osk.dis scap.dis; do
	[ -f "$ROOT/dis/$f" ] || { echo "SKIP: dis/$f not built"; exit 77; }
done

W="$ROOT/tmp/wm_screenchange_test.$$"
rm -rf "$W"
mkdir -p "$W"
trap '[ -n "${KEEP:-}" ] || rm -rf "$W"' EXIT
E=/tmp/wm_screenchange_test.$$

# the inner wm/wm: the keyboard shown, then at each turn the outer one
# names (a file t.N), its windows and whether the keyboard answers
cat > "$W/inner.sh" <<INNER
load std
wm/osk -s &
sleep 3
echo show > /mnt/osk/ctl
sleep 1
echo up > $E/up
for n in 1 2 3 4 5 6 {
	while {! ftest -f $E/t.\$n} {sleep 1}
	echo got \$n >> $E/prog
	sleep 2
	echo -n > $E/ok.\$n.pending
	{echo show > /mnt/osk/ctl; mv $E/ok.\$n.pending $E/ok.\$n} &
	sleep 3
	echo W \$n : \`{cat /chan/wmwindows} > $E/w.\$n
	echo -n > $E/done.\$n
}
while {! ftest -f $E/t.hide} {sleep 1}
echo hide > /mnt/osk/ctl
sleep 2
echo W hide : \`{cat /chan/wmwindows} > $E/w.hide
echo -n > $E/done.hide
sleep 1000
INNER

cat > "$W/run.sh" <<RUN
load std
fn ptr { echo m \$1 \$2 \$3 > /dev/pointer }
fn menu { ptr \$1 \$2 4; ptr \$1 \$3 4; ptr \$1 \$3 0 }
fn click { ptr \$1 \$2 \$3; ptr \$1 \$2 0 }
fn drag { ptr \$2 \$3 \$1; ptr \$4 \$5 \$1; ptr \$4 \$5 0 }
# Resize from the menu (on the background, at the right): the
# window at x y, then its new rectangle swept
fn resize { menu 980 100 118; click \$1 \$2 4; drag 4 \$3 \$4 \$5 \$6 }
@{pctl forkns; wm/wm sh $E/inner.sh} &
while {! ftest -f $E/up} {sleep 1}
for n in 1 2 3 4 5 6 {
	if {~ \$n 1 3 5} {resize 100 100 10 10 330 650} {resize 100 100 10 10 910 370}
	sleep 2
	echo OUTER \$n \`{cat /chan/wmwindows}
	echo -n > $E/t.\$n
	while {! ftest -f $E/done.\$n} {sleep 1}
}
scap $E/shown.img
echo -n > $E/t.hide
while {! ftest -f $E/done.hide} {sleep 1}
scap $E/hidden.img
echo TURNS-DONE
echo halt > '#c/sysctl'
RUN
SDL_VIDEODRIVER=dummy with_timeout 150 "$EMU" -c1 -pheap=512m -pmain=512m -pimage=512m \
	-g1000x700 -r"$ROOT" wm/wm sh "$E/run.sh" > "$W/log" 2>&1 < /dev/null || true
if ! [ -f "$W/up" ]; then
	if grep -q -i 'no display\|headless\|cannot.*draw\|winctl' "$W/log"; then
		echo "SKIP: no display in this emulator (a headless build)"
		exit 77
	fi
	echo "FAIL: the inner wm/wm and its keyboard did not start"; grep -v fsqid "$W/log" | tail -10; exit 1
fi

fail=0
for n in 1 2 3 4 5 6; do
	if [ ! -f "$W/w.$n" ]; then
		echo "FAIL: turn $n: nothing recorded"; fail=1; continue
	fi
	# the inner screen: the outer window (OUTER n id x0 y0 x1 y1) less
	# its frame, wmlib's Border; the keyboard (the only window: the
	# script has none) along its bottom, its whole width
	set -- $(sed -n "s/^OUTER $n //p" "$W/log")
	if [ $# -lt 5 ]; then
		echo "FAIL: turn $n: the outer window not recorded"; fail=1; continue
	fi
	sx0=$(($2 + 4)) sy0=$(($3 + 4)) sx1=$(($4 - 4)) sy1=$(($5 - 4))
	line=$(cat "$W/w.$n")
	set -- $(echo "$line" | sed 's/.*: *//')
	if [ $# -lt 5 ]; then
		echo "FAIL: turn $n: no keyboard window ($line)"; fail=1; continue
	fi
	kx0=$2 ky0=$3 kx1=$4 ky1=$5
	scr="$sx0 $sy0 $sx1 $sy1"
	if [ $kx0 = $sx0 ] && [ $kx1 = $sx1 ] && [ $ky1 = $sy1 ] && [ $ky0 -gt $sy0 ] && [ $ky0 -lt $ky1 ]; then
		echo "PASS: turn $n: the keyboard along the bottom of the screen $scr ($kx0 $ky0 $kx1 $ky1)"
	else
		echo "FAIL: turn $n: the keyboard is not along the bottom of the screen $scr ($kx0 $ky0 $kx1 $ky1)"; fail=1
	fi
	if [ -f "$W/ok.$n" ]; then
		echo "PASS: turn $n: the keyboard answers"
	else
		echo "FAIL: turn $n: the keyboard does not answer (its main loop is stuck)"; fail=1
	fi
done

# hidden: no window of the inner wm/wm's, and where the keyboard was
# (turn 6's place) is not what it was
if grep -q ': *[0-9]' "$W/w.hide" 2>/dev/null; then
	echo "FAIL: hidden, the keyboard's window is still listed ($(cat "$W/w.hide"))"; fail=1
fi
set -- $(sed 's/.*: *//' "$W/w.6" 2>/dev/null)
if [ $# -ge 5 ] && command -v python3 >/dev/null; then
	same=$(python3 - "$ROOT/tools" "$W" $2 $3 $4 $5 <<'PY'
import sys, os
sys.path.insert(0, sys.argv[1])
import p9img2png as P
d = sys.argv[2]
x0, y0, x1, y1 = (int(v) for v in sys.argv[3:7])
try:
    a = P.load(os.path.join(d, 'shown.img'))
    b = P.load(os.path.join(d, 'hidden.img'))
except Exception as e:
    print('none'); sys.exit(0)
n = same = 0
for y in range(y0 + 6, y1 - 6, 3):
    for x in range(x0 + 6, x1 - 6, 3):
        n += 1
        same += a.px(x, y) == b.px(x, y)
print(same, n)
PY
)
	set -- $same
	if [ "${1:-none}" = none ]; then
		echo "FAIL: the screen shown and hidden not captured"; fail=1
	elif [ $(($1 * 10)) -lt "$2" ]; then
		echo "PASS: hidden, its keys are gone from the screen"
	else
		echo "FAIL: hidden, its keys are still on the screen: $1 of $2 points unchanged"; fail=1
	fi
fi
exit $fail
