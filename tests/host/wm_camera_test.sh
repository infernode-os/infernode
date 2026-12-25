#!/bin/sh
#
# wm_camera_test.sh -- wm/camera lets go of the camera while hidden: wm/wm's
# Hide sends the window "visible 0", wm/camera closes the feed, and with no
# other reader camsrv(4) stops streaming; unhidden, it takes the feed back.
# A feed turned (camsrv's rotate) while the window was hidden is shown at
# its new size, and one turned while it is shown follows at once. Its
# menu (button 3): snapshot saves a PNG, mirror, upside down and rotate 90
# write the feed's ctl (the window following), exit closes it. Over camsrv -t, so no camera is needed; driven by
# tests/wm/camera.sh.
#
set -e
. "$(dirname "$0")/common.sh"
set -u

[ -x "$EMU" ] || { echo "SKIP: emulator not found at $EMU"; exit 77; }
for f in dis/wm/wm.dis dis/wm/camera.dis dis/camsrv.dis dis/mntgen.dis; do
	[ -f "$ROOT/$f" ] || { echo "SKIP: $f not built"; exit 77; }
done

LOG=$(mktemp)
T=tmp/wm_camera_test.$$
mkdir -p "$ROOT/$T"
trap 'rm -f "$LOG"; rm -rf "$ROOT/$T"' EXIT
cd "$ROOT"
SDL_VIDEODRIVER=dummy with_timeout 120 "$EMU" -c1 -pheap=512m -pimage=512m -g1000x800 -r"$ROOT" \
	/dis/sh.dis -c "bind -c /$T /tmp; wm/wm sh /tests/wm/camera.sh" \
	</dev/null >"$LOG" 2>&1 || true

failed=0
check() {
	if grep -q "^R $1 .*stream=$2" "$LOG"; then
		echo "PASS: $3"
	else
		echo "FAIL: $3 -- $(grep "^R $1 " "$LOG" | head -1)"; failed=1
	fi
}
check shown on "shown, the window streams"
check hidden off "hidden, it lets go and the camera stops"
check unhidden on "shown again, it takes the feed back"
# turned (rotate 90) while hidden: shown again, the window is the turned size
if grep -q "^R turned 0 0 0 170 296" "$LOG"; then
	echo "PASS: turned while hidden, the window takes the turned size"
else
	echo "FAIL: turned while hidden -- $(grep '^R turned' "$LOG" | head -1)"; failed=1
fi
# turned back (rotate 0) while shown: still streaming, the window the
# unturned size (296 by 170 with its border) wherever it is
check live on "turned while shown, it goes on streaming"
if grep "^R live " "$LOG" | awk '{ if ($6-$4 == 296 && $7-$5 == 170) ok = 1 } END { exit !ok }'; then
	echo "PASS: turned while shown, the window follows"
else
	echo "FAIL: turned while shown -- $(grep '^R live' "$LOG" | head -1)"; failed=1
fi
# the window's menu (button 3)
snap=$(ls "$ROOT/$T/home/camera/"*.png 2>/dev/null | head -1)
if [ -n "$snap" ] && head -c 8 "$snap" | od -An -c | grep -q "P   N   G"; then
	echo "PASS: snapshot saves the frame shown as a PNG in \$home/camera"
else
	echo "FAIL: snapshot -- $(grep '^R snap' "$LOG" | head -1)"; failed=1
fi
menucheck() {
	if grep "^R $1 " "$LOG" | grep -q "$2"; then
		echo "PASS: $3"
	else
		echo "FAIL: $3 -- $(grep "^R $1 " "$LOG" | head -1)"; failed=1
	fi
}
menucheck mirrored "flip 2" "mirror flips the sensor's mirror bit (3, the default, to 2)"
menucheck upside "rotate 180" "upside down turns the feed half way"
menucheck rotated "rotate 270" "rotate 90 turns it a quarter more"
if grep "^R rotwin " "$LOG" | awk '{ if ($6-$4 == 170 && $7-$5 == 296) ok = 1 } END { exit !ok }'; then
	echo "PASS: turned from the menu, the window follows"
else
	echo "FAIL: turned from the menu -- $(grep '^R rotwin' "$LOG" | head -1)"; failed=1
fi
if grep -q "^R exited *$" "$LOG"; then
	echo "PASS: exit closes the window"
else
	echo "FAIL: exit -- $(grep '^R exited' "$LOG" | head -1)"; failed=1
fi
# a feed of an odd size (another machine's; camsrv makes none): said in the
# window, which stays (it ended with an array bounds error)
mkdir -p "$ROOT/$T/odd/0/layer"
echo "53 35 i420 10" >"$ROOT/$T/odd/0/fmt"
echo "frames=1 first=0" >"$ROOT/$T/odd/0/status"
: >"$ROOT/$T/odd/0/ctl"
head -c 6000 /dev/zero >"$ROOT/$T/odd/0/frame"
cat >"$ROOT/$T/odd.sh" <<EOF
load std
mkdir -p /mnt/video
bind /$T/odd /mnt/video
wm/camera &
sleep 4
echo R odd \`{cat /chan/wmwindows}
echo halt > '#c/sysctl'
EOF
SDL_VIDEODRIVER=dummy with_timeout 30 "$EMU" -c1 -g600x400 -r"$ROOT" \
	/dis/sh.dis -c "wm/wm sh /$T/odd.sh" </dev/null >"$LOG" 2>&1 || true
if grep -q "a feed of 53 by 35" "$LOG" && grep -q "^R odd 0" "$LOG" && ! grep -q Broken "$LOG"; then
	echo "PASS: a feed of an odd size is refused, saying so"
else
	echo "FAIL: a feed of an odd size -- $(grep 'Broken\|^R odd' "$LOG" | head -1)"; failed=1
fi
exit $failed
