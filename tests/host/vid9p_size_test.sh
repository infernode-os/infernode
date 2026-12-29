#!/bin/sh
#
# vid9p_size_test.sh — vid9p on y4m clips of odd sizes and of other
# kinds than 4:2:0, whole and replayed (-r): one of 53 by 35 is served as
# 52 by 34, every frame and colour plane in its place (853 by 480 is a
# common size; its frames were reckoned short, so its colours sheared,
# each frame began a little further into the last, and wm/camera died on
# the size); one of 4:4:4 or of ten bits is refused, saying so (it was
# served as frames of 4:2:0).
#
set -e
. "$(dirname "$0")/common.sh"
set -u

[ -x "$EMU" ] || { echo "SKIP: emulator not found at $EMU"; exit 77; }
[ -f "$ROOT/dis/vid9p.dis" ] || { echo "SKIP: dis/vid9p.dis not built"; exit 77; }
command -v python3 >/dev/null 2>&1 || { echo "SKIP: no python3"; exit 77; }

T=tmp/vid9p_size_test.$$
trap 'rm -rf "$ROOT/$T"' EXIT
mkdir -p "$ROOT/$T/m"
cd "$ROOT"

python3 - "$T" <<'PY'
import random, sys
T = sys.argv[1]
r = random.Random(1)
def clip(name, w, h, cw, ch, tag, n=5):
    fs = [[bytes(r.randrange(256) for _ in range(a * b)) for a, b in ((w, h), (cw, ch), (cw, ch))] for _ in range(n)]
    with open('%s/%s.y4m' % (T, name), 'wb') as f:
        f.write(b'YUV4MPEG2 W%d H%d F10:1 Ip A1:1%s\n' % (w, h, tag))
        for p in fs:
            f.write(b'FRAME\n' + b''.join(p))
    return fs
def crop(p, w, a, b):
    return b''.join(p[i * w:i * w + a] for i in range(b))
fs = clip('odd', 53, 35, 27, 18, b' C420jpeg')
open(T + '/odd.want', 'wb').write(b''.join(crop(y, 53, 52, 34) + crop(u, 27, 26, 17) + crop(v, 27, 26, 17) for y, u, v in fs))
fs = clip('even', 52, 34, 26, 17, b'')
open(T + '/even.want', 'wb').write(b''.join(b''.join(p) for p in fs))
clip('c444', 52, 34, 52, 34, b' C444')
clip('ten', 52, 34, 52, 34, b' C420p10')
PY
F=$((52*34*3/2))
cat > "$T/run" <<EOF2
load std
for c in odd even c444 ten {
	mount {vid9p /$T/\$c.y4m >[2] /$T/\$c.err} /$T/m
	cat /$T/m/0/fmt > /$T/\$c.fmt
	read $((5*F)) < /$T/m/0/frame > /$T/\$c.got
	unmount /$T/m
	mount {vid9p -w 0 -r /$T/\$c.y4m >[2] /$T/\$c.rerr} /$T/m
	sleep 1
	cat /$T/m/0/fmt > /$T/\$c.rfmt
	if {! ~ \$c c444 ten} {read -o $((3*F)) $F < /$T/m/0/frame > /$T/\$c.r3}
	unmount /$T/m
}
echo halt > '#c/sysctl'
EOF2
with_timeout 60 "$EMU" -c1 -r"$ROOT" /dis/sh.dis "/$T/run" </dev/null >"$T/log" 2>&1 || true

failed=0
ok() { if [ "$1" = 0 ]; then echo "PASS: $2"; else echo "FAIL: $2"; failed=1; fi; }
set +e
for c in odd even; do
	[ "$(cat "$T/$c.fmt" "$T/$c.rfmt" 2>/dev/null)" = "52 34 i420 10
52 34 i420 10" ]; ok $? "$c: served as 52 by 34"
	cmp -s "$T/$c.got" "$T/$c.want"; ok $? "$c: every frame as the clip has it"
	dd if="$T/$c.want" bs=$F skip=3 count=1 2>/dev/null | cmp -s - "$T/$c.r3"; ok $? "$c: replayed, frame 3 too"
done
for c in c444 ten; do
	grep -q 'not frames this serves' "$T/$c.err" "$T/$c.rerr" && grep -q 'not frames this serves' "$T/$c.rerr" && [ ! -s "$T/$c.got" ]
	ok $? "$c: refused, saying so"
done
[ $failed = 0 ] || { grep -v '^fs:\|sdl3' "$T/log" | tail -20; exit 1; }
echo "vid9p_size_test: PASS"
