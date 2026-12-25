#!/bin/sh
#
# wm_view_test.sh — wm/view's menu (button 3) on images it lost:
# one of a bit a pixel zoomed, still black and white squares (it went
# black), one of colour map indices, no colours but its own (its edges
# had others), and a photograph zoomed, turned and put back with too
# little image memory for it, each refused, the image and its window
# staying (view ended at the first, its window dead on the screen).
#
set -e
. "$(dirname "$0")/common.sh"
set -u

[ -x "$EMU" ] || { echo "SKIP: emulator not found at $EMU"; exit 77; }
for f in dis/wm/wm.dis dis/wm/view.dis dis/scap.dis; do
	[ -f "$ROOT/$f" ] || { echo "SKIP: $f not built"; exit 77; }
done
command -v python3 >/dev/null 2>&1 || { echo "SKIP: no python3"; exit 77; }
if "$EMU" -c1 -r"$ROOT" /dis/sh.dis -c 'if {! ftest -e /dev/pointer} {echo headless}; echo halt > /dev/sysctl' </dev/null 2>/dev/null | grep -q headless; then
	echo "SKIP: a headless emulator"; exit 77
fi

T=tmp/wm_view_test.$$
trap 'rm -rf "$ROOT/$T"' EXIT
mkdir -p "$ROOT/$T"
cd "$ROOT"

python3 - "$T" <<'PY'
import sys
T = sys.argv[1]
def img(name, chan, w, h, row):
    with open('%s/%s' % (T, name), 'wb') as f:
        f.write(b''.join(b'%11s ' % x for x in (chan, b'0', b'0', b'%d' % w, b'%d' % h)))
        f.write(b''.join(row(y) for y in range(h)))
img('bits', b'k1', 320, 240, lambda y: bytes(0xff if (x // 4 + y // 32) % 2 else 0 for x in range(40)))
img('map', b'm8', 320, 240, lambda y: bytes([0x0c] * 160 + [0xc0] * 160))
img('large', b'r8g8b8', 2000, 1500, lambda y: b'\x20\x40\x80' * 2000)
PY

# run IMAGE POOL ITEM...: view shown the image, each item of its menu
# chosen (the first, "orig size", at 18 in the window, then every 20)
run() {
	name=$1 pool=$2; shift 2
	cat >"$T/s" <<X
load std
fn ptr { echo m \$1 \$2 \$3 > /dev/pointer }
wm/view /$T/$name &
sleep 3
for i in $* {
	(nil x0 y0 nil nil) = \`{sed 1q /chan/wmwindows}
	x = \`{echo \$x0 + 30 | calc}
	y = \`{echo \$y0 + 18 | calc}
	z = \`{echo \$y0 + 18 + 20 '*' \$i | calc}
	ptr \$x \$y 4; ptr \$x \$z 4; ptr \$x \$z 0
	sleep 3
}
echo WINDOWS \`{cat /chan/wmwindows}
ps | sed -n '/View/s/^/PS /p'
scap /$T/$name.img >[2] /dev/null
echo halt > '#c/sysctl'
X
	SDL_VIDEODRIVER=dummy with_timeout 60 "$EMU" -c1 -pimage=$pool -g800x600 -r"$ROOT" \
		/dis/sh.dis -c "wm/wm sh /$T/s" </dev/null >"$T/$name.log" 2>&1 || true
}
run bits 64m 1
run map 64m 1
run large 24m 1 3 0

failed=0
ok() { if [ "$1" = 0 ]; then echo "PASS: $2"; else echo "FAIL: $2"; failed=1; fi; }
set +e
# the colours in the window (308 by 228 inside its border), those that are
# more than a few pixels
colours() {
	python3 - "$ROOT" "$T/$1.img" <<'PY'
import collections, sys
sys.path.insert(0, sys.argv[1] + '/tools')
sys.dont_write_bytecode = True
from p9img2png import load
im = load(sys.argv[2])
n = collections.Counter()
for y in range(10, 230):
    for x in range(10, 310):
        i = (y * im.w + x) * 3
        n[bytes(im.rgb[i:i+3]).hex()] += 1
print(' '.join(sorted(c for c, k in n.items() if k > 40)))
PY
}
c=$(colours bits)
case " $c " in *" 000000 "*) case " $c " in *" ffffff "*) true ;; *) false ;; esac ;; *) false ;; esac
ok $? "one bit a pixel, zoomed: black and white ($c)"
c=$(colours map)
python3 -c "
import sys
# green, magenta, and what lies between them at their edge
for c in sys.argv[1:]:
    r, g, b = bytes.fromhex(c)
    assert abs(r - b) < 4 and abs(r + g - 0xcc) < 8, c
assert len(sys.argv) > 2" $c 2>/dev/null; ok $? "colour map indices, zoomed: no colour but its two and between ($c)"
grep -q '^WINDOWS 0' "$T/large.log" && grep '^PS' "$T/large.log" | grep -qv broken && ! grep -q Broken "$T/large.log"
ok $? "too large to zoom or turn: view goes on"
grep -q "view: can't create an image of 2400 by 1800" "$T/large.log"; ok $? "saying so"
[ $failed = 0 ] || { grep -hv '^fs:\|sdl3' "$T"/*.log | tail -30; exit 1; }
echo "wm_view_test: PASS"
