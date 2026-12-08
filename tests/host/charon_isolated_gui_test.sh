#!/bin/bash
#
# tests/host/charon_isolated_gui_test.sh
#
# Charon network-isolated in a window, inside InferNode: wm/wm under SDL's
# dummy driver, driven by tests/wm/isolated.sh.  The isolation is
# charon_isolated_test.sh's, and the host clipboard (#^, on /chan and
# /dev) is taken out of it too:
#
#	pctl forkns
#	unmount /net; unmount /mnt/web
#	unmount '#^' /chan; unmount '#^' /dev
#	bind -b '#i' /dev
#	pctl nodevs
#
# The outside world is charon_isolated/listener.py on the host's
# loopback, recording every connection.  The page, from this
# machine's disk, asks for it every way it can and has a link to it
# across its width; the window is clicked there.  Checked:
#
#   the isolated Charon has a window and shows the page (by pixel, the
#   page's own colours) and reads its local file; nothing reaches the listener, before the click or
#   after; the click leaves the window showing an error page; its
#   name space has no #I, /net, /mnt/web or #^, and its /chan keeps
#   wm/wm's files (wmctl) and no snarf;
#   then the same page in a Charon with the network reaches the
#   listener (style sheet, image, frame), so the isolation is what stops it.
#
# The screens are saved as $ROOT/tmp/charon_isolated_gui-<step>.png.
# Needs the SDL emulator.
#
# Run from project root: ./tests/host/charon_isolated_gui_test.sh
#

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
. "$(dirname "$0")/common.sh"

[ -x "$EMU" ] || { echo "SKIP: emu not found at $EMU"; exit 77; }
syms=$(nm "$EMU" 2>/dev/null || true)
if [ -n "$syms" ] && ! printf '%s\n' "$syms" | grep -q sdl3_mainloop; then
	echo "SKIP: $EMU is a headless build and has no display"; exit 77
fi
for f in dis/wm/wm.dis dis/wm/charon.dis dis/webfs.dis dis/scap.dis dis/calc.dis; do
	[ -f "$ROOT/$f" ] || { echo "SKIP: $f not built"; exit 77; }
done
command -v python3 >/dev/null 2>&1 || { echo "SKIP: no python3"; exit 77; }

NAME="charon_isolated_gui.$$"
W="$ROOT/tmp/$NAME"		# the emu sees it as /tmp/$NAME
T=/tmp/$NAME
mkdir -p "$W/pages" || exit 1
pids=
cleanup() {
	for p in $pids; do kill -9 "$p" 2>/dev/null; done
	wait 2>/dev/null
	rm -rf "$W"
}
trap cleanup EXIT INT TERM

PORT=$((20000 + $$ % 20000))
L="$W/listen.log"
for r in ctl iso; do
	U="http://127.0.0.1:$PORT/$r"
	cat > "$W/pages/$r.html" <<EOF
<html><head><title>Network-isolated Charon ($r)</title>
<link rel="stylesheet" href="$U-style.css">
<style>
body { font-family: sans-serif; margin: 1.5em; background: #f4f4f0 }
h1 { color: #223; margin: 0 0 0.4em 0 }
a.out { display: block; height: 140px; background: #335; color: #fff; padding: 1em; text-decoration: none }
.box { border: 2px solid #446; padding: 0.5em 1em; margin: 0.6em 0; background: white }
</style>
</head><body>
<h1>This page cannot leave the machine</h1>
<a class="out" href="$U-link">A link to the outside: $U-link</a>
<div class="box">Image from outside: <img src="$U-img.png" alt="[outside image]" width="64" height="24"></div>
<div class="box">A file of this machine: <img src="file://$T/probe/$r-local.gif" alt="[local file]"></div>
<div class="box">Frame: <iframe src="$U-frame" width="300" height="40"></iframe></div>
</body></html>
EOF
done

python3 -I "$ROOT/tests/host/charon_isolated/listener.py" $PORT "$L" &
pids="$pids $!"
for i in $(seq 20); do grep -q LISTENING "$L" 2>/dev/null && break; sleep 0.5; done

LOG="$W/emu.log"
cd "$ROOT"
SDL_VIDEODRIVER=dummy with_timeout 180 "$EMU" -c1 -pheap=512m -pmain=512m -pimage=512m -g1000x760 -r"$ROOT" \
	/dis/sh.dis -c "dir=$T; wm/wm sh /tests/wm/isolated.sh" \
	</dev/null >"$LOG" 2>&1 || true

fails=0
pass() { echo "PASS: $1"; }
fail() { echo "FAIL: $1"; fails=$((fails+1)); }
req() { grep "^REQ GET /$1-" "$L" | awk '{print $3}' | sed "s|^/$1-||" | sort -u | tr '\n' ' '; }
png() { python3 -I "$ROOT/tools/p9img2png.py" "$W/isolated-$1.img" "$W/$1.png" >/dev/null 2>&1; }
# the share of a box's pixels that are colour r g b (within 8), from the PNG
share() {
	python3 -I - "$W/$1.png" "$2" "$3" "$4" "$5" "$6" "$7" "$8" <<'PY'
import sys, zlib, struct
f, x0, y0, x1, y1, r, g, b = sys.argv[1], *map(int, sys.argv[2:])
d = open(f, "rb").read()
pos, idat, w, h, ct = 8, b"", 0, 0, 0
while pos < len(d):
	n, t = struct.unpack(">I4s", d[pos:pos+8]); c = d[pos+8:pos+8+n]; pos += 12 + n
	if t == b"IHDR": w, h, bd, ct = struct.unpack(">IIBB", c[:10])
	elif t == b"IDAT": idat += c
bpp = 4 if ct == 6 else 3
raw = zlib.decompress(idat); stride = w * bpp; rows = []; prev = bytearray(stride); i = 0
for y in range(h):
	ft = raw[i]; line = bytearray(raw[i+1:i+1+stride]); i += 1 + stride
	for k in range(stride):
		a = line[k-bpp] if k >= bpp else 0; up = prev[k]; c = prev[k-bpp] if k >= bpp else 0
		if ft == 1: line[k] = (line[k] + a) & 255
		elif ft == 2: line[k] = (line[k] + up) & 255
		elif ft == 3: line[k] = (line[k] + (a + up) // 2) & 255
		elif ft == 4:
			p = a + up - c; pa, pb, pc = abs(p-a), abs(p-up), abs(p-c)
			line[k] = (line[k] + (a if pa <= pb and pa <= pc else up if pb <= pc else c)) & 255
	rows.append(line); prev = line
n = hit = 0
for y in range(max(0, y0), min(h, y1)):
	for x in range(max(0, x0), min(w, x1)):
		p = rows[y][x*bpp:x*bpp+3]; n += 1
		hit += abs(p[0]-r) <= 8 and abs(p[1]-g) <= 8 and abs(p[2]-b) <= 8
print(int(100 * hit / max(n, 1)))
PY
}
win() { sed -n "s/^R $1 *//p" "$LOG" | head -1; }

grep -q "^R done" "$LOG" || fail "the drive did not finish: $(tail -5 "$LOG" | tr '\n' ' ')"
for s in start iso isoclick ctl; do png $s && cp "$W/$s.png" "$ROOT/tmp/charon_isolated_gui-$s.png"; done

w=$(win iso)
set -- $w
if [ $# -ge 5 ]; then
	pass "the isolated Charon has a window ($w)"
	x0=$2 y0=$3 x1=$4 y1=$5
	p=$(share iso $x0 $y0 $x1 $y1 244 244 240)
	[ "$p" -ge 20 ] && pass "it shows the page (its background is $p% of the window)" || fail "the page's background is $p% of the window"
	p=$(share iso $x0 $y0 $x1 $y1 51 51 85)
	[ "$p" -ge 3 ] && pass "and its link block ($p%)" || fail "its link block is $p% of the window"
	p=$(share isoclick $x0 $y0 $x1 $y1 51 51 85)
	[ "$p" -lt 1 ] && pass "the click took it off the page (the link block is gone)" || fail "after the click the link block is $p% of the window"
else
	fail "no window for the isolated Charon: '$w' ($(cat "$W/isocharon.err" 2>/dev/null))"
fi
grep -qx iso "$W/probe.log" 2>/dev/null && pass "the isolated Charon reads a file of this machine" || fail "the isolated Charon did not read its local file"
g=$(req iso)
[ -z "$g" ] && pass "nothing reaches the outside from the isolation, the click included" || fail "from the isolation the listener saw: $g"
grep -E -q "'#I'|'#\^'| /net$| /mnt/web$" "$W/iso.ns" && fail "the isolation's name space: $(grep -E "'#I'|'#\^'| /net$| /mnt/web$" "$W/iso.ns" | tr '\n' ';')" ||
	pass "the isolation's name space binds no #I, #^, /net or /mnt/web"
grep -q wmctl "$W/isochan.txt" && ! grep -q snarf "$W/isochan.txt" && pass "its /chan has wm/wm's files and no snarf" || fail "its /chan: $(cat "$W/isochan.txt" | tr '\n' ' ')"
c=$(req ctl)
echo "$c" | grep -q style.css && echo "$c" | grep -q img.png && echo "$c" | grep -q frame &&
	pass "the same page with the network reaches the outside ($c)" || fail "with the network the listener saw only: $c"
[ "$(win ctl | wc -w)" -ge 5 ] && pass "a window for it too" || fail "no window for the Charon with the network: $(win ctl)"
if grep -qiE 'panic|SYS: process|sanitizer|fault' "$LOG"; then
	fail "emu reported a fault: $(grep -iE 'panic|SYS: process|sanitizer|fault' "$LOG" | head -3)"
fi
ls "$ROOT"/tmp/charon_isolated_gui-*.png 2>/dev/null | sed 's/^/screen: /'
if [ "$fails" -ne 0 ]; then
	echo "--- listener"; cat "$L"; echo "--- emu"; tail -30 "$LOG"
	echo "--- iso.ns"; cat "$W/iso.ns" 2>/dev/null; echo "--- isocharon.err"; cat "$W/isocharon.err" 2>/dev/null
fi
echo "charon_isolated_gui_test: $fails failed"
[ "$fails" -eq 0 ]
