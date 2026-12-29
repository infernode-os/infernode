#!/bin/sh
#
# wm_keyring_test.sh — wm/keyring and factotum's keys, driven by the
# pointer and keyboard under wm/wm (tests/keyring/cases.sh): Delete
# takes the key chosen and no other (one whose attributes another key
# has too is refused, as factotum would delete both); a key with a blank
# in an attribute can be deleted; a password with a blank, a quote and an
# equals sign in it is the password factotum gives; a change factotum
# could not save is said not to be saved.  An emulator each, with the SDL
# dummy driver.
#
set -e
. "$(dirname "$0")/common.sh"
set -u

[ -x "$EMU" ] || { echo "SKIP: emulator not found at $EMU"; exit 77; }
for f in wm/wm wm/keyring auth/factotum getkey; do
	[ -f "$ROOT/dis/$f.dis" ] || { echo "SKIP: dis/$f.dis not built"; exit 77; }
done
syms=$(nm "$EMU" 2>/dev/null || true)
if [ -n "$syms" ] && ! printf '%s\n' "$syms" | grep -q sdl3_mainloop; then
	echo "SKIP: $EMU is a headless build and has no display"
	exit 77
fi

T=tmp/wm_keyring_test.$$
trap 'rm -rf "$ROOT/$T"' EXIT
cd "$ROOT"
run() {
	mkdir -p "$T/$1"
	SDL_VIDEODRIVER=dummy with_timeout 60 "$EMU" -c1 -pheap=256m -pimage=256m -g1000x800 -r"$ROOT" \
		/dis/sh.dis -c "bind -c /$T/$1 /tmp; wm/wm sh /tests/keyring/cases.sh $1" \
		</dev/null >"$T/$1/log" 2>&1 || true
}
mkdir -p "$T/accent"
python3 -I - "$T/accent" <<'PY'
import sys
d = sys.argv[1]
open(d+'/note1', 'w').write('n'*8000)
# one byte more before the characters than an even number, or not
lines = "key proto=pass service=web user=u note=%s !password?\n" % ('n'*8000)
at = len(lines) + len("key proto=pass service=mail user=u note=")
open(d+'/note2', 'w').write('x'*((at+1) % 2) + '\u00e9'*100)
PY
run shared & run blank & run typed & run unsaved & run accent &
wait

failed=0
bad() { echo "FAIL: $1"; cat "$T/$2/log"; failed=1; }
keys() { grep -c '^K .' "$T/$1/log" || true; }

if [ "$(keys shared)" = 2 ]; then
	echo "PASS: a key is not deleted when another would go with it"
else
	bad "deleting one key left $(keys shared) of 2" shared
fi
if [ "$(keys blank)" = 1 ] && grep -q '^K .*service=other' "$T/blank/log"; then
	echo "PASS: a key with a blank in its service is deleted, alone"
else
	bad "a key with a blank in its service was not deleted alone" blank
fi
if [ "$(keys accent)" = 1 ] && grep -q '^K .*service=web' "$T/accent/log"; then
	echo "PASS: a key is deleted whose characters lie across two reads of the list"
else
	bad "a key with a character across two reads was not deleted" accent
fi
if grep -qxF "P apikey it's a pass=word {x}" "$T/typed/log"; then
	echo "PASS: a password with blanks and a quote is kept as typed"
else
	bad "the password kept is not the one typed" typed
fi
# the status line: "1 key - button 2: menu" stops short of 250
n=$(python3 -I - "$T/unsaved/s.img" <<'PY' || echo 0
import sys
sys.path.insert(0, 'tools')
import p9img2png
a = p9img2png.load(sys.argv[1])
bg = a.px(420, 495)
print(sum(1 for y in range(488, 501) for x in range(250, 415) if a.px(x, y) != bg))
PY
)
if [ "$n" -ge 50 ]; then
	echo "PASS: a change that could not be saved is said not to be"
else
	bad "nothing said of a change that could not be saved ($n pixels)" unsaved
fi
[ $failed = 0 ] || exit 1
echo "wm_keyring_test: PASS"
