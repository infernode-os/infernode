#!/bin/sh
#
# lucictx_panel_test.sh -- Lucifer's context zone, worked with the
# pointer, over a real tools9p: a folder's menu gives it live and takes
# it back to read-only by its badge; a change tools9p refuses (a folder
# of the system's made live) says why in the zone until the next press;
# an empty folder opened and closed leaves the zone drawing (it went on
# drawing to its off-screen image, and the zone was frozen); an agent
# made is listed and closed from its row's menu, the rows of its maker's
# name space being the same as before; a gap the agent records is shown.
#
# The driver leaves a screenshot and waits; the host finds the rows in
# it and writes the pointer's next moves.
#
set -e
. "$(dirname "$0")/common.sh"
set -u

[ -x "$EMU" ] || { echo "SKIP: emulator not found at $EMU"; exit 77; }
for f in dis/lucifer.dis dis/lucictx.dis dis/scap.dis; do
	[ -f "$ROOT/$f" ] || { echo "SKIP: $f not built"; exit 77; }
done
syms=$(nm "$EMU" 2>/dev/null || true)
if [ -n "$syms" ] && ! printf '%s\n' "$syms" | grep -q sdl3_mainloop; then
	echo "SKIP: $EMU is a headless build and has no display"
	exit 77
fi

H=$(mktemp -d)
EMU_PID=
cleanup() {
	[ -z "$EMU_PID" ] || { kill "$EMU_PID" 2>/dev/null; wait "$EMU_PID" 2>/dev/null; } || true
	[ -z "${KEEP:-}" ] || cp "$H"/log "$H"/tmp/*.img "$KEEP"/ 2>/dev/null || true
	rm -rf "$H"
}
trap cleanup EXIT HUP INT TERM
mkdir -p "$H/tmp"
cat > "$H/tmp/drv.sh" <<'DRV'
load std
# a screenshot, and the host's answer to it
fn step {
	sleep 2
	scap /tmp/$1.part
	mv /tmp/$1.part /tmp/$1.img
	while {! ftest -f /tmp/$1.go} {sleep 1}
	run /tmp/$1.go
}
fn at { echo m $1 $2 $3 > /dev/pointer; sleep 1 }
mkdir -p /usr/inferno/board
while {! ftest -f /mnt/toolctl/ctl} {sleep 1}
echo bindpath /usr/inferno/board > /mnt/toolctl/ctl
step start
echo @menu `{grep board /mnt/toolctl/paths}
step live
echo @badge `{grep board /mnt/toolctl/paths}
step refuse
echo @refused `{grep '^/dis/wm' /mnt/toolctl/paths}
step refused
step empty
step closed
echo 'tools=read' > /mnt/toolctl/agents/new
echo @made `{cat /mnt/toolctl/agents/ctl}
step agent
sleep 1
echo @left `{cat /mnt/toolctl/agents/ctl | wc -l}
echo 'gap add desc=The build server cannot be reached relevance=high' > /mnt/ui/activity/0/context/ctl
step gap
echo @done
DRV

LOG=$H/log
cd "$ROOT"
# Not under with_timeout: $! is then the shell round it, and a kill of that
# leaves the emulator, whose secstored has the port the next test wants.
# Each wait below has an end of its own.
SDL_VIDEODRIVER=dummy HOME=$H "$EMU" -c1 -pheap=1024m -pmain=1024m -pimage=1024m -g1280x800 -r"$ROOT" \
	/dis/sh.dis -l -c "skiplogon=1; run /lib/lucifer/boot.sh & sleep 30; run /tmp/drv.sh" \
	</dev/null >"$LOG" 2>&1 &
EMU_PID=$!

rc=0
python3 - "$H/tmp" "$ROOT/tools/p9img2png.py" "$LOG" <<'PY' || rc=$?
import importlib.util, os, sys, time
d, lib, log = sys.argv[1:4]
spec = importlib.util.spec_from_file_location('p9', lib)
P = importlib.util.module_from_spec(spec); spec.loader.exec_module(P)
failed = 0

def check(ok, what, more=''):
    global failed
    print(('PASS: ' if ok else 'FAIL: ') + what + ('' if ok else ' (%s)' % more))
    failed += not ok

def shot(name):
    f = '%s/%s.img' % (d, name)
    end = time.time() + 120
    while not os.path.exists(f):
        if time.time() > end:
            print('FAIL: no screenshot %s' % name); sys.exit(1)
        time.sleep(0.2)
    return P.load(f)

def go(name, lines=()):
    with open('%s/%s.tmp' % (d, name), 'w') as f:
        f.write('\n'.join(lines) + '\n')
    os.rename('%s/%s.tmp' % (d, name), '%s/%s.go' % (d, name))

def said(tag):
    end = time.time() + 30
    while time.time() < end:
        for l in open(log, errors='replace'):
            if l.startswith('@' + tag + ' '):
                return l.split(None, 1)[1].strip() if len(l.split(None, 1)) > 1 else ''
        time.sleep(0.2)
    return None

X0 = 960          # the zone's left edge at 1280 wide
def rgb(im, x, y):
    p = ((y - im.r[1]) * im.w + (x - im.r[0])) * 3
    return im.rgb[p:p+3]
def green(p): return p[1] > 130 and p[0] < 110 and p[2] < 110
def red(p):   return p[0] > 150 and p[1] < 110 and p[2] < 110
def rows(im, is_it):
    """the middles of the runs of lines with such a dot at the zone's left"""
    ys = [y for y in range(44, im.h)
          if sum(is_it(rgb(im, x, y)) for x in range(X0 + 8, X0 + 20)) >= 3]
    out = []
    for y in ys:
        if out and y - out[-1][-1] <= 1: out[-1].append(y)
        else: out.append([y])
    return [(r[0] + r[-1]) // 2 for r in out]
def redtext(im):
    return sum(red(rgb(im, x, y)) for y in range(44, 120) for x in range(X0 + 8, 1270))
def differ(a, b, top=44):
    return sum(a.px(x, y) != b.px(x, y) for y in range(top, a.h, 2) for x in range(X0 + 4, a.w - 4, 2))

# The folders the user granted come last: /dis/wm at start, then the one
# above.
def board(im): return rows(im, green)[-1]
def wm(im):    return rows(im, green)[-2]
def menu(y, item):
    # held, moved to the item, let go; an item is a row and some
    x = 1000
    iy = y + 1 + ITEM * item + ITEM // 2
    return ['at %d %d 4' % (x, y), 'at %d %d 4' % (x + 10, iy), 'at %d %d 0' % (x + 10, iy)]

a = shot('start')
r = rows(a, green)
if len(r) < 6:
    print('FAIL: the name space is not listed (%d rows)' % len(r)); sys.exit(1)
ITEM = int(os.environ.get('ITEM', '26'))
go('start', menu(board(a), 1))
s = said('menu')
check(s == '/usr/inferno/board live', "a folder's menu gives it live", s)

b = shot('live')
go('live', ['at 1255 %d 1' % board(b), 'at 1255 %d 0' % board(b)])
s = said('badge')
check(s == '/usr/inferno/board ro', 'a click on its badge takes it back to read-only', s)

c = shot('refuse')
check(redtext(c) == 0, 'no refusal is shown', redtext(c))
go('refuse', menu(wm(c), 1))
s = said('refused')
check(s == '/dis/wm ro', "the system's folder is not made live", s)
e = shot('refused')
check(redtext(e) > 200, 'and the zone says why', redtext(e))
# the press takes the notice away and is placed on what is there then
y = board(c)
go('refused', ['at 1050 %d 1' % y, 'at 1050 %d 0' % y])
f = shot('empty')
check(len(rows(f, green)) == 0, 'an empty folder opens', len(rows(f, green)))
go('empty', ['at 1266 57 1', 'at 1266 57 0'])
g = shot('closed')
n = differ(c, g)
check(n == 0, 'closed again, the zone is as it was', '%d pixels differ' % n)
go('closed')

s = said('made')
check(s is not None and s.startswith('1 ready '), 'an agent is made', s)
h = shot('agent')
check(len(rows(h, green)) == len(rows(c, green)),
      "its maker's name space is listed as before", '%d rows, %d before' % (len(rows(h, green)), len(rows(c, green))))
shift = rows(h, green)[0] - rows(c, green)[0]
check(shift > 30, 'and it is listed above that', shift)
go('agent', menu(83, 0))
s = said('left')
check(s == '0', "its row's menu closes it", s)

i = shot('gap')
check(len(rows(i, red)) == 1, 'a gap the agent records is shown', rows(i, red))
go('gap')
if not failed:
    print('lucictx_panel_test: PASS')
sys.exit(1 if failed else 0)
PY
[ $rc -eq 0 ] || { grep -a '^@\|lucictx' "$LOG" | tail -20; exit 1; }
