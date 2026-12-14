#!/bin/bash
#
# #Λ, video(3): a phone's camera as a live YUV4MPEG2 stream, through the
# desktop's stub (emu/port/videobridge-stub.c) and tests/video/drive.sh:
#   with none, the stream's open refused with the reason, ctl's
#   settings and "offers none";
#   with $INFERNODE_VIDEO_FAKE (colour bars moving a pixel a frame), ctl
#   keeping a size and a rate and refusing an odd size and an unknown
#   camera; the stream a C420jpeg header at the size and rate, then
#   whole frames of I420, the bars where they should be and moving; the
#   front camera's bars the other way; the stream stopped and started
#   at once at a larger size, four times, its maker of frames still in
#   one, then a stream whole at a size of its own; vid9p -f serving
#   it as a feed.  VIDEO_EMU for another emulator (tools/sanemu's).
#
. "$(dirname "$0")/common.sh"
set -u
EMU=${VIDEO_EMU:-$EMU}
[ -x "$EMU" ] || { echo "SKIP: no emulator at $EMU"; exit 77; }
[ -f "$ROOT/dis/vid9p.dis" ] || { echo "SKIP: dis/vid9p.dis not built"; exit 77; }
T=tmp/video_test.$$
D="$ROOT/$T"
mkdir -p "$D/none" "$D/fake"
trap 'rm -rf "$D"' EXIT
cd "$ROOT"
(unset INFERNODE_VIDEO_FAKE
with_timeout 30 "$EMU" -r"$ROOT" /dis/sh.dis /tests/video/drive.sh "/$T/none" none \
	</dev/null >"$D/none/log" 2>&1) || true
(export INFERNODE_VIDEO_FAKE=1
with_timeout 60 "$EMU" -r"$ROOT" /dis/sh.dis /tests/video/drive.sh "/$T/fake" fake \
	</dev/null >"$D/fake/log" 2>&1) || true

failed=0
fail() { echo "FAIL: $*"; failed=1; }
pass() { echo "PASS: $*"; }
f() { cat "$D/$1" 2>/dev/null || true; }
for r in none fake; do
	grep -q '^R done' "$D/$r/log" || { fail "the $r driver did not finish"; tail -20 "$D/$r/log"; exit 1; }
done

[ "$(f none/ls | tr '\n' ' ')" = "#Λ/ctl #Λ/y4m " ] && pass "its files" || fail "ls: $(f none/ls | tr '\n' ' ')"
f none/err.open | grep -q 'no camera on this host' && pass "none: the stream refused, saying why" ||
	fail "open: '$(f none/err.open)'"
[ "$(f none/ctl.before | tr '\n' ' ')" = "camera back size 640 480 fps 30 offers none " ] &&
	pass "none: ctl's settings, nothing offered" || fail "ctl: $(f none/ctl.before | tr '\n' ' ')"

[ "$(f fake/ctl.set | head -3 | tr '\n' ' ')" = "camera back size 64 48 fps 10 " ] && pass "ctl keeps a size and a rate" ||
	fail "ctl: $(f fake/ctl.set | tr '\n' ' ')"
f fake/err.size | grep -q 'size:' && f fake/err.camera | grep -q 'camera back or front' &&
	pass "an odd size and an unknown camera refused" || fail "refusals: '$(f fake/err.size)' '$(f fake/err.camera)'"
grep -qx 'streaming 64 48' "$D/fake/ctl.streaming" && pass "ctl says what is streaming" ||
	fail "streaming: $(f fake/ctl.streaming | tr '\n' ' ')"
if python3 -I - "$D/fake" <<'PY'
import sys, os
d = sys.argv[1]
def frames(n):
    b = open(os.path.join(d, n), "rb").read()
    hdr, _, rest = b.partition(b"\n")
    assert hdr == b"YUV4MPEG2 W64 H48 F10:1 Ip A1:1 C420jpeg", hdr
    size = 64*48 + 2*32*24
    out = []
    while rest.startswith(b"FRAME\n") and len(rest) >= 6 + size:
        out.append(rest[6:6+size])
        rest = rest[6+size:]
    assert not rest or rest.startswith(b"FRAME\n"), "a frame cut short"
    return out
back = frames("back.y4m")
assert len(back) >= 5, len(back)              # ten a second, for a second
ys = [180, 162, 131, 112, 84, 65, 35, 16]
f0 = back[0]
assert [f0[k*8 + 2] for k in range(8)] == ys, [f0[k*8+2] for k in range(8)]
moved = [i for i in range(1, len(back)) if back[i][:64] != back[i-1][:64]]
assert moved, "the bars move"
front = frames("front.y4m")
assert front and [front[0][k*8 + 2] for k in range(8)] == ys[::-1], "the front camera's bars the other way"
PY
then pass "the stream: the header, whole I420 frames, the bars moving; the front camera's the other way"
else fail "stream"
fi
if python3 -I - "$D/fake/after.y4m" <<'PY'
import sys
b = open(sys.argv[1], "rb").read()
hdr, _, rest = b.partition(b"\n")
assert hdr == b"YUV4MPEG2 W32 H16 F10:1 Ip A1:1 C420jpeg", hdr
size = 32*16 + 2*16*8
n = 0
while rest.startswith(b"FRAME\n") and len(rest) >= 6 + size:
    fr = rest[6:6+size]
    assert set(fr[:32*16]) <= {180, 162, 131, 112, 84, 65, 35, 16}, "a frame of something other than the bars"
    rest = rest[6+size:]
    n += 1
assert n >= 3, n
assert not rest or rest.startswith(b"FRAME\n"), "a frame cut short"
PY
then pass "stopped and started larger at once, four times: the emulator goes on, the next stream whole at its own size"
else fail "after restarts: $(head -c 60 "$D/fake/after.y4m" 2>/dev/null | head -1)"
fi
[ "$(f fake/fmt)" = "64 48 i420 10" ] && f fake/status | grep -q streaming &&
	pass "vid9p -f serves it as a feed" || fail "vid9p: fmt '$(f fake/fmt)' status '$(f fake/status)'"
[ $failed = 0 ] && echo "video_test: PASS"
exit $failed
