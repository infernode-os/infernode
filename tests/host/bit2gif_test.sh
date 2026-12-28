#!/bin/sh
#
# bit2gif_test.sh — gif2bit(1), bit2gif(1) and bdf2subfont(1).
#
# Random pictures of each kind bit2gif takes, at any origin, must come
# back as their pixels from a GIF decoder written here; GIFs written
# here, their palettes small beside the code size (as Pillow writes
# them all), must come out of gif2bit as their colours: it made no file
# for one the reader gave with a complaint.  A picture bit2gif cannot
# write leaves the GIF of its name alone (it emptied it, and said
# nothing); a file in a directory named x.gifs is written beside itself
# (it was x.bit, for each file there).  bdf2subfont refuses what the
# subfont format cannot hold: glyphs more than 65535 wide together, or
# more than 255 high (it wrote a font with their places wrapped), and a
# box of a negative size.  A failure is the command's status.
#
# Runs on any emulator build, headless included.  Needs python3.
#
set -e
. "$(dirname "$0")/common.sh"
set -u
cd "$ROOT"

[ -x "$EMU" ] || { echo "SKIP: emulator not found at $EMU"; exit 77; }
command -v python3 >/dev/null || { echo "SKIP: no python3"; exit 77; }
for f in bit2gif gif2bit bdf2subfont; do
	[ -f "dis/$f.dis" ] || { echo "SKIP: dis/$f.dis not built"; exit 77; }
done

D=$(mktemp -d "$ROOT/.bit2gif.XXXXXX")
trap 'rm -rf "$D"' EXIT

cat > "$D/t.py" <<'PY'
import random, struct, sys
D = sys.argv[2] + '/'
N = 40
DEPTH = {'k1': 1, 'k2': 2, 'k4': 4, 'k8': 8, 'm8': 8}

def writegif(name, w, h, pal, px):
	"""no compression: codes of 9 bits, cleared before they grow"""
	bits = max(1, (len(pal) - 1).bit_length())
	b = b'GIF89a' + struct.pack('<HHBBB', w, h, 0x80 | bits - 1, 0, 0)
	b += b''.join(bytes(c) for c in pal) + b'\0' * 3 * ((1 << bits) - len(pal))
	b += b',' + struct.pack('<HHHHB', 0, 0, w, h, 0) + b'\x08'
	acc = n = 0
	out = bytearray()
	for i in range(0, len(px), 200):
		for c in [256] + px[i:i+200]:
			acc |= c << n
			n += 9
	acc |= 257 << n
	n += 9
	out = acc.to_bytes((n + 7) // 8, 'little')
	for i in range(0, len(out), 255):
		b += bytes([len(out[i:i+255])]) + out[i:i+255]
	open(D + name, 'wb').write(b + b'\0;')

def readgif(name):
	b = open(D + name, 'rb').read()
	w, h, f = struct.unpack('<HHB', b[6:11])
	p = 13 + 3 * (2 << (f & 7))
	pal = [tuple(b[13+3*i:16+3*i]) for i in range(2 << (f & 7))]
	assert b[p] == 0x2c
	size = b[p+10]
	p += 11
	d = bytearray()
	while b[p]:
		d += b[p+1:p+1+b[p]]
		p += 1 + b[p]
	acc, n, clear = int.from_bytes(d, 'little'), size + 1, 1 << size
	at, px, tab, prev = 0, bytearray(), [], None
	while True:
		assert at + n <= 8 * len(d), 'no end code'
		c = d[at//8] | (d[at//8+1] if at//8+1 < len(d) else 0) << 8 | (d[at//8+2] if at//8+2 < len(d) else 0) << 16
		c = c >> at % 8 & (1 << n) - 1
		at += n
		if c == clear:
			tab, n, prev = [bytes([i]) for i in range(clear)] + [b'', b''], size + 1, None
			continue
		if c == clear + 1:
			break
		if prev is None:
			e = tab[c]
		else:
			e = tab[c] if c < len(tab) else prev + prev[:1]
			if len(tab) < 4096:
				tab.append(prev + e[:1])
			if len(tab) == 1 << n and n < 12:
				n += 1
		px += e
		prev = e
	return w, h, [pal[c] for c in px]

def readbit(name):
	b = open(D + name, 'rb').read()
	assert b.startswith(b'compressed\n'), b[:11]
	b = b[11:]
	assert b[:11].split() == [b'r8g8b8a8'], b[:11]
	x0, y0, x1, y1 = [int(b[12*k:12*k+11]) for k in range(1, 5)]
	p, y, d = 60, y0, bytearray()
	while y < y1:
		y, n = int(b[p:p+11]), int(b[p+12:p+23])
		p += 24
		e = p + n
		blk = bytearray()
		while p < e:
			c = b[p]
			p += 1
			if c >= 128:
				blk += b[p:p+c-127]
				p += c - 127
			else:
				off = ((c & 3) << 8 | b[p]) + 1
				p += 1
				for _ in range((c >> 2) + 3):
					blk.append(blk[-off])
		d += blk
	return x1 - x0, y1 - y0, [(d[i+3], d[i+2], d[i+1]) for i in range(0, len(d), 4)]

def cases():
	random.seed(1)
	for i in range(N):
		ch = random.choice(list(DEPTH))
		dp = DEPTH[ch]
		x0, w, h = random.choice([0, 0, 1, 3, 7, -5]), random.choice([1, 2, 3, 8, 9, 33, 200]), random.choice([1, 2, 5, 60])
		bpl = -(-(x0 + w) * dp // 8) - x0 * dp // 8
		kind, run = random.randrange(3), random.randrange(1, 9)
		bits = bytes(random.randrange(256) if kind == 0 else 0 if kind == 1 else j // run & 255 for j in range(bpl * h))
		nc = random.choice([2, 3, 16, 200, 256])
		pal = [tuple(random.randrange(256) for _ in range(3)) for _ in range(nc)]
		px = [random.randrange(nc) if kind == 0 else j // run % nc for j in range(w * h)]
		yield i, ch, dp, x0, w, h, bpl, bits, pal, px

def bdf(name, n, box, asc=14):
	with open(D + name, 'w') as f:
		f.write('STARTFONT 2.1\nFONT_ASCENT %d\nFONT_DESCENT 2\n' % asc)
		for i in range(n):
			f.write('STARTCHAR u%d\nENCODING %d\nDWIDTH 16 0\nBBX %s\nBITMAP\n' % (i, i, box) + 'FFFF\n' * 16 + 'ENDCHAR\n')

import os
want = {}
def cmd(name, ok, c):
	want[name] = (ok, c)
cmd('kind', 'failed', 'bit2gif rgb.bit')
cmd('dir', 'ok', 'gif2bit x.gifs/a.gif x.gifs/b.gif')
cmd('nogif', 'failed', 'gif2bit none.gif')
cmd('nobit', 'failed', 'bit2gif none.bit')
cmd('font', 'ok', 'bdf2subfont -start 0 -end 4094 wide.bdf font.sf')
cmd('wide', 'failed', 'bdf2subfont -start 0 -end 4999 wide.bdf wide.sf')
cmd('tall', 'failed', 'bdf2subfont -start 0 -end 0 tall.bdf tall.sf')
cmd('neg', 'failed', 'bdf2subfont -start 0 -end 0 neg.bdf neg.sf')
if sys.argv[1] == 'make':
	for i, ch, dp, x0, w, h, bpl, bits, pal, px in cases():
		open(D + 'b%d.bit' % i, 'wb').write(('%11s %11d %11d %11d %11d ' % (ch, x0, 0, x0 + w, h)).encode() + bits)
		writegif('g%d.gif' % i, w, h, pal, px)
	open(D + 'rgb.bit', 'wb').write(b'%11s %11d %11d %11d %11d ' % (b'r8g8b8', 0, 0, 2, 2) + bytes(12))
	open(D + 'rgb.gif', 'w').write('precious')
	os.mkdir(D + 'x.gifs')
	for f in 'ab':
		writegif('x.gifs/%s.gif' % f, 1, 1, [(1, 2, 3), (4, 5, 6)], [0])
	bdf('wide.bdf', 5000, '16 16 0 -2')
	bdf('tall.bdf', 1, '16 16 0 -2', 400)
	bdf('neg.bdf', 1, '-5 16 0 -2')
	with open(D + 'run.sh', 'w') as f:
		f.write('load std\ncd /%s\n' % D.split('/')[-2])
		f.write('bit2gif %s\n' % ' '.join('b%d.bit' % i for i in range(N)))
		f.write('gif2bit %s\n' % ' '.join('g%d.gif' % i for i in range(N)))
		for n, (ok, c) in want.items():
			f.write('if {%s} {echo R %s ok} {echo R %s failed}\n' % (c, n, n))
		f.write("echo halt > '#c/sysctl'\n")
	sys.exit(0)

bad = 0
def check(what, f):
	global bad
	try:
		f()
	except Exception as e:
		bad += 1
		print('FAIL: %s: %r' % (what, e))
got = dict(l.split()[1:3] for l in open(D + 'log', errors='replace') if l.startswith('R '))
for i, ch, dp, x0, w, h, bpl, bits, pal, px in cases():
	def b():
		gw, gh, g = readgif('b%d.gif' % i)
		assert (gw, gh, len(g)) == (w, h, w * h), (gw, gh, len(g))
		if ch == 'm8':
			assert len(set(zip(g, (bits[y*bpl+x] for y in range(h) for x in range(w))))) == len(set(bits)), 'colours'
			return
		for y in range(h):
			for x in range(w):
				at = x0 * dp % 8 + x * dp
				v = bits[y*bpl + at//8] >> 8 - dp - at % 8 & (1 << dp) - 1
				v = v * 255 // ((1 << dp) - 1)
				assert max(abs(c - v) for c in g[y*w+x]) <= 20, (x, y, v, g[y*w+x])
	def g():
		assert readbit('g%d.bit' % i) == (w, h, [pal[c] for c in px]), 'pixels'
	check('bit2gif of %s %dx%d at %d' % (ch, w, h, x0), b)
	check('gif2bit of %dx%d, %d colours' % (w, h, len(pal)), g)
for n, (ok, c) in want.items():
	if got.get(n) != ok:
		bad += 1
		print('FAIL: %s: %s, not %s' % (c, got.get(n, 'no answer'), ok))
if open(D + 'rgb.gif', 'rb').read() != b'precious':
	bad += 1
	print('FAIL: rgb.gif written over by a bit2gif that failed')
if not all(os.path.exists(D + 'x.gifs/%s.bit' % f) for f in 'ab') or os.path.exists(D + 'x.bit'):
	bad += 1
	print('FAIL: x.gifs/a.gif not written beside itself')
for f in 'wide', 'tall', 'neg':
	if os.path.exists(D + f + '.sf'):
		bad += 1
		print('FAIL: %s.sf written' % f)
if bad:
	print(''.join(open(D + 'log', errors='replace').readlines()[-12:]))
	sys.exit(1)
print('PASS: %d pictures each way, and what cannot be written refused' % N)
PY
python3 -I "$D/t.py" make "$D"
SDL_VIDEODRIVER=dummy with_timeout 60 "$EMU" -c1 -g64x64 -pheap=256m -r"$ROOT" /dis/sh.dis "/${D##*/}/run.sh" </dev/null >"$D/log" 2>&1 || true
python3 -I "$D/t.py" check "$D"
