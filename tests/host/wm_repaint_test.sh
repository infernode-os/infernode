#!/bin/sh
#
# wm_repaint_test.sh — what a key or a menu item changes in a window is
# drawn at once, with no pointer event to bring a repaint, in wm/keyring
# and wm/wallet under wm/wm (tests/repaint/drive.sh).  Tk repaints after
# the events it delivers; a program that changes its window from its
# own loop (a key it handles itself, a menu item's action) must say
# update.  Neither did: Escape and Delete in wm/keyring's list, its
# menu's Refresh, and Tab and Enter in wm/wallet's form changed the
# window and showed nothing until the pointer moved.
#
set -e
. "$(dirname "$0")/common.sh"
set -u

[ -x "$EMU" ] || { echo "SKIP: emulator not found at $EMU"; exit 77; }
for f in dis/wm/keyring.dis dis/wm/wallet.dis dis/wm/wm.dis dis/auth/factotum.dis; do
	[ -f "$ROOT/$f" ] || { echo "SKIP: $f not built"; exit 77; }
done
syms=$(nm "$EMU" 2>/dev/null || true)
if [ -n "$syms" ] && ! printf '%s\n' "$syms" | grep -q sdl3_mainloop; then
	echo "SKIP: $EMU is a headless build and has no display"
	exit 77
fi

T=tmp/wm_repaint_test.$$
D="$ROOT/$T"
mkdir -p "$D"
LOG=$(mktemp)
trap 'rm -f "$LOG"; rm -rf "$D"' EXIT
cd "$ROOT"
SDL_VIDEODRIVER=dummy with_timeout 120 "$EMU" -c1 -pheap=512m -pimage=512m -g1000x800 -r"$ROOT" \
	/dis/sh.dis -c "wm/wm sh /tests/repaint/drive.sh /$T" </dev/null >"$LOG" 2>&1 || true

failed=0
ok() { echo "PASS: $*"; }
bad() { echo "FAIL: $*"; failed=1; }

if grep -q '^R nofactotum' "$LOG"; then
	bad "no factotum at /mnt/factotum for wm/keyring"
	exit 1
fi
if ! grep -q '^R done' "$LOG"; then
	bad "the drive did not finish"
	cat "$LOG"
	exit 1
fi

# pixels that differ between two screens inside a rectangle
differ() {
	python3 -I - "$D/$1.img" "$D/$2.img" "$3" "$4" "$5" "$6" <<'PY'
import sys
sys.path.insert(0, 'tools')
import p9img2png
a = p9img2png.load(sys.argv[1]); b = p9img2png.load(sys.argv[2])
x0, y0, x1, y1 = map(int, sys.argv[3:7])
print(sum(1 for y in range(y0, y1) for x in range(x0, x1) if a.px(x, y) != b.px(x, y)))
PY
}
check() {	# what before after x0 y0 x1 y1
	n=$(differ "$2" "$3" "$4" "$5" "$6" "$7")
	if [ "$n" -ge 20 ]; then
		ok "$1 ($n pixels)"
	else
		bad "$1: $n pixels changed, not drawn until the pointer moves"
	fi
}

# wm/keyring: its list is y 4 to 440, its status line 480 to 505
check "keyring: Escape clears the selection" kselected kescape 20 5 420 24
check "keyring: Delete removes the key" kselected2 kdelete 20 5 420 24
check "keyring: Delete says so in the status line" kselected2 kdelete 4 480 420 505
check "keyring: the menu's Refresh says so in the status line" kdelete krefresh 4 480 420 505
# wm/wallet: its form right of the list, its status line 386 to 404
check "wallet: the menu's New Ethereum Account shows the form" wstart wform 200 20 520 380
check "wallet: Tab moves to the next field" wform wtab 200 20 520 380
check "wallet: Enter with no name says one is needed" wtab wenter 4 386 520 404

[ $failed = 0 ] || { cat "$LOG"; exit 1; }
echo "PASS"
