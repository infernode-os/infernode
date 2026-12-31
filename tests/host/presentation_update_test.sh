#!/bin/bash
#
# presentation_update_test.sh — what is posted to Lucifer's presentation
# zone in a hurry is what the zone shows once it is quiet.
#
#  1. twenty documents posted one after another each have a tab.  lucipres
#     was told of them through a queue of eight, and what did not fit was
#     dropped: a "new" dropped was a tab that never came
#  2. a long document replaced by a short one while it is being drawn
#     shows the short one.  The long one's drawing came last and was kept
#
# One headless boot; by pixel: the tab strip against the same twenty tabs
# made slowly, and the zone below the one line of the short document empty.
#
set -u
. "$(dirname "$0")/common.sh"

[ -x "$EMU" ] || { echo "SKIP: emulator not found at $EMU"; exit 77; }
for f in dis/lucifer.dis dis/lucipres.dis dis/scap.dis; do
	[ -f "$ROOT/$f" ] || { echo "SKIP: $f not built"; exit 77; }
done
command -v python3 >/dev/null 2>&1 || { echo "SKIP: no python3"; exit 77; }

W="$ROOT/tmp/presentation_update.$$"
mkdir -p "$W/home"
trap 'rm -rf "$W"' EXIT
E=/tmp/presentation_update.$$

python3 - "$W/long.md" <<'PY'
import sys
with open(sys.argv[1], "w") as f:
    for i in range(700):
        f.write("## OLD %d\n\n%s\n\n" % (i, " ".join("old%d" % (i * j % 997) for j in range(40))))
PY
cat > "$W/run.sh" <<RUN
load std
P=/mnt/ui/activity/0/presentation
tabs=(a b c d e f g h k m n o p q r s u v x z)
fn post {
	echo create 'id='^\$1 'type=markdown' 'label='^\$1 > \$P/ctl
	echo This is \$1 > \$P/\$1/data
	echo center 'id='^\$1 > \$P/ctl
}
for(i in \$tabs) { post \$i }
sleep 8
scap $E/burst.img
for(i in \$tabs) { echo delete 'id='^\$i > \$P/ctl; sleep 1 }
for(i in \$tabs) { post \$i; sleep 1 }
sleep 3
scap $E/slow.img
post doc
sleep 3
cp $E/long.md \$P/doc/data
echo NEW TEXT > \$P/doc/data
sleep 25
scap $E/doc.img
echo UPDATE-DONE
echo halt > '#c/sysctl'
RUN
HOME="$W/home" SDL_VIDEODRIVER=dummy with_timeout 240 "$EMU" -c1 \
	-pheap=1024m -pmain=1024m -pimage=1024m -g1280x800 -r"$ROOT" \
	/dis/sh.dis -l -c "skiplogon=1; run /lib/lucifer/boot.sh & sleep 45; run $E/run.sh" \
	</dev/null >"$W/log" 2>&1
if ! grep -q '^UPDATE-DONE' "$W/log" || [ ! -s "$W/doc.img" ]; then
	echo "SKIP: Lucifer did not boot in time, or has no display"
	tail -5 "$W/log"
	exit 77
fi

# the zone is x 385 to 960; its tab strip y 44 to 68, the documents below
python3 - "$ROOT/tools" "$W" <<'PY'
import sys
sys.path.insert(0, sys.argv[1])
from p9img2png import load

def part(name, x0, y0, x1, y1):
    im = load("%s/%s.img" % (sys.argv[2], name))
    return [bytes(im.rgb[(y * im.w + x0) * 3:(y * im.w + x1) * 3]) for y in range(y0, y1)]

def bright(rows):
    return sum(1 for r in rows for i in range(0, len(r), 3) if sum(r[i:i+3]) > 350)

fail = 0
def check(ok, what):
    global fail
    print(("PASS: " if ok else "FAIL: ") + what)
    fail |= not ok

burst, slow = part("burst", 385, 44, 958, 68), part("slow", 385, 44, 958, 68)
check(bright(slow) > 200, "tabs made slowly are drawn (%d pixels)" % bright(slow))
check(burst == slow, "tabs made in a burst are the same tabs (%d pixels)" % bright(burst))
line, rest = part("doc", 385, 76, 958, 110), part("doc", 385, 120, 958, 790)
check(bright(line) > 40, "the short document is shown (%d pixels)" % bright(line))
check(bright(rest) == 0, "nothing of the long one it replaced is (%d pixels)" % bright(rest))
sys.exit(fail)
PY
