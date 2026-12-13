#!/bin/sh
#
# wm/sam end to end through the GUI: boot a headless wm/wm, start sam
# on a file, and drive it with synthetic input through /dev/pointer and
# /dev/keyboard — open a window on the file from menu 3, type a command
# in the command window, double-click words in the file window, change
# them, write; then menu 3's resize, the window picked and a new
# rectangle swept.  Checks the file sam wrote, and by pixel that the
# sweep draws its rubber band over the window (it drew nothing: the
# band's canvas item was never made).
#
# Covers what the protocol-level tests/sam_test.b cannot: that samterm
# pumps keyboard and mouse into Tk, that command output leaves the
# command window's typing point at its end, that a double click reaches
# the engine, and that host changes redraw the window.
#
# Needs a built emu and dis/ (mk install in appl); skips without them.
#
. "$(dirname "$0")/common.sh"

[ -x "$EMU" ] || { echo "SKIP: no emulator at $EMU"; exit 77; }
[ -f "$ROOT/dis/wm/sam.dis" ] && [ -f "$ROOT/dis/wm/wm.dis" ] || {
    echo "SKIP: dis/wm not built"; exit 77; }

T=tmp/samgui_test.$$
DIR="$ROOT/$T"
mkdir -p "$DIR"
trap 'rm -rf "$DIR"' EXIT

printf 'The quick brown fox\njumps over\nthe lazy dog.\n' > "$DIR/fox.txt"

# As in Plan 9, sam starts with the command window alone, across the
# top fifth of its 640x480 window (y 5 to 100); the file is listed in
# menu 3, the newest entry, which the menu posts under the pointer.
# Releasing button 3 there picks it, and a click of button 3, not a
# sweep, gives the new window the space below the command window: its
# first line is at y=111, "quick" at x=70, its third at y=143, "lazy"
# at x=60.  Button 1 in a window that is not current only makes it
# current.  "lazy" is double-clicked as SDL reports one, two plain
# clicks, which samterm times as Plan 9's does; "quick" with the
# second press marked by button bit 8 (257), as X11 reports one.
cat > "$DIR/drive.sh" <<EOF
load std
wm/wm wm/sam /$T/fox.txt &
sleep 5
fn click { echo m \$1 \$2 1 > /dev/pointer; echo m \$1 \$2 0 > /dev/pointer }
echo m 300 300 4 > /dev/pointer
sleep 1
echo m 300 300 0 > /dev/pointer
sleep 1
echo m 300 300 4 > /dev/pointer; echo m 300 300 0 > /dev/pointer
sleep 1
click 300 50
sleep 1
echo ',s/o/0/g' > /dev/keyboard
sleep 1
click 60 143
sleep 1
click 60 143; click 60 143
sleep 1
click 300 50
sleep 1
echo 'c/sleepy/' > /dev/keyboard
sleep 1
click 70 111
sleep 1
click 70 111; echo m 70 111 257 > /dev/pointer; echo m 70 111 0 > /dev/pointer
sleep 1
click 300 50
sleep 1
echo 'c/slow/' > /dev/keyboard
sleep 1
echo w > /dev/keyboard
sleep 2
# menu 3 again, posted with the file under the pointer: resize is
# three items above it (18 pixels each); the file window picked with
# button 3, then a rectangle swept from 100 150 to 400 350
scap /$T/before.img
echo m 300 300 4 > /dev/pointer
sleep 1
echo m 300 228 4 > /dev/pointer
sleep 1
echo m 300 228 0 > /dev/pointer
sleep 1
echo m 300 400 4 > /dev/pointer; echo m 300 400 0 > /dev/pointer
sleep 1
echo m 100 150 4 > /dev/pointer
echo m 200 250 4 > /dev/pointer
echo m 400 350 4 > /dev/pointer
sleep 1
scap /$T/sweep.img
echo m 400 350 0 > /dev/pointer
sleep 1
echo R_DONE
echo halt > '#c/sysctl'
EOF

# The driver halts the emu when it is done; with_timeout bounds one that
# hangs.  (It was started in the background and killed after R_DONE,
# and the kill reached the subshell, not the emu: one was left running
# after every run.)
LOG="$DIR/log"
(cd "$DIR" && export SDL_VIDEODRIVER=dummy && with_timeout 90 "$EMU" -c1 -pheap=512m -pmain=512m -pimage=512m \
    -g1024x768 -r"$ROOT" /dis/sh.dis "/$T/drive.sh" </dev/null >"$LOG" 2>&1)

if ! grep -q R_DONE "$LOG"; then
    echo "FAIL: driver did not finish"
    cat "$LOG"
    exit 1
fi

want='The slow br0wn f0x
jumps 0ver
the sleepy d0g.'
got=$(cat "$DIR/fox.txt")
if [ "$got" != "$want" ]; then
    echo "FAIL: file after editing through the GUI"
    echo "--- want"; echo "$want"
    echo "--- got"; echo "$got"
    echo "--- emu log"; cat "$LOG"
    exit 1
fi
echo "PASS: sam edits through the GUI"

# The rubber band, mid-sweep: each side's middle, in the band (4 pixels
# wide, inside the swept rectangle, 100 150 to 400 350 on the screen),
# changed from before the sweep; its inside unchanged.
if ! python3 - "$ROOT/tools" "$DIR/before.img" "$DIR/sweep.img" <<'PYEOF'
import sys
sys.path.insert(0, sys.argv[1])
import importlib
p9 = importlib.import_module("p9img2png")
a, b = p9.load(sys.argv[2]), p9.load(sys.argv[3])
sides = [(250, 152), (250, 348), (102, 250), (398, 250)]
inside = [(254, 254), (150, 200)]
bad = [("side", x, y, a.px(x, y)) for x, y in sides if a.px(x, y) == b.px(x, y)]
bad += [("inside", x, y, a.px(x, y), b.px(x, y)) for x, y in inside if a.px(x, y) != b.px(x, y)]
for t in bad:
    print("   ", *t)
sys.exit(1 if bad else 0)
PYEOF
then
    echo "FAIL: sweeping a rectangle for resize draws no rubber band over the window"
    exit 1
fi
echo "PASS: sam's sweep draws its rubber band over the window"
exit 0
