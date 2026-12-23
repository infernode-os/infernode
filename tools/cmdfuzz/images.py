#
# images.py -- the image decoders (imagefile.m) and imgload(2), through
# tests/imgprobe.b, which writes a file's pixels as RGBA.
#
# GIF, PNG, PPM, XBM and PIC files are written here from pixels, in every
# form the format has, and must come back as those pixels.  JPEG and WebP are
# made by Pillow, if this Python has it, and held to what Pillow decodes.
# Damaged files must not kill a decoder, hold it for ever or leave its
# processes behind.
#

import io
import os
import re
import struct
import zlib

from common import Case, Skip, kind, mutate

try:
	from PIL import Image, features
except ImportError:
	Image = None

PROBE = "/dis/tests/imgprobe.dis "


def looks(x):
	o = x.out.decode("utf-8", "replace")
	for l in o.split("\n"):
		if l.endswith("processes left") or " has " in l and "channel" in l or l.startswith("no display"):
			return l
	return None


def exact(ext, w, h, px, tol=0, mean=None):
	"""px: the RGBA there must be; a clear pixel's colour is not looked at"""
	def check(x):
		m = looks(x)
		if m:
			return m
		o = x.out.decode("utf-8", "replace")
		if "refused" in o or "no format" in o:
			return "refused: " + o
		got = x.files.get("i.%s.rgba" % ext)
		if got is None:
			return "no pixels: " + o
		if " %d %d\n" % (w, h) not in o:
			return "size: wants %d %d: %s" % (w, h, o)
		if len(got) != len(px):
			return "%d bytes of pixels, wants %d" % (len(got), len(px))
		tot = 0
		for i in range(0, len(px), 4):
			a, b = got[i:i + 4], px[i:i + 4]
			if a == b or a[3] == b[3] == 0:
				continue
			d = max(abs(p - q) for p, q in zip(a, b))
			tot += d
			if d > tol:
				i //= 4
				return "pixel %d,%d is %s, wants %s: %s" % (i % w, i // w, tuple(a), tuple(b), o)
		if mean is not None and tot / (w * h) > mean:
			return "off by %.1f a pixel: %s" % (tot / (w * h), o)
		return None
	return check


def case(ext, b, check=None):
	return Case(PROBE + ("" if check else "-n ") + "i." + ext, {"i." + ext: b}, check=check or looks)


def maybe(r, ext, b, check):
	"""the file as it is, or damaged"""
	if r.random() < .55:
		return case(ext, b, check)
	return case(ext, mutate(r, b))


def size(r):
	return r.choice([1, 2, 3, 5, 7, 8, 9, 16, 17, 31, 40, r.randint(1, 300)]), r.choice([1, 2, 3, 4, 5, 8, 9, 13, 24, r.randint(1, 60)])


def indices(r, w, h, n):
	"""w*h of 0..n-1, in runs, stripes or noise"""
	k = r.randrange(4)
	if k == 0:
		return bytes(r.randrange(n) for _ in range(w * h))
	if k == 1:
		return bytes([r.randrange(n)]) * (w * h)
	if k == 2:
		p = bytes(r.randrange(n) for _ in range(r.randint(1, 9)))
		return (p * (w * h // len(p) + 1))[:w * h]
	b = bytearray()
	while len(b) < w * h:
		b += bytes([r.randrange(n)]) * r.randint(1, 70)
	return bytes(b[:w * h])


#
# GIF
#
def lzw(r, data, bits):
	"""the codes, with clears now and then, and none when the table is full"""
	clear, eod = 1 << bits, (1 << bits) + 1
	acc = nb = 0
	out = bytearray()

	def put(c, n):
		nonlocal acc, nb
		acc |= c << nb
		nb += n
		while nb >= 8:
			out.append(acc & 255)
			acc >>= 8
			nb -= 8
	size = bits + 1
	tab = {bytes([i]): i for i in range(clear)}
	nxt = eod + 1
	deferred = r.random() < .5
	early = r.choice([0, 0, .01])
	if r.random() < .95:
		put(clear, size)
	s = b""
	for c in data:
		t = s + bytes([c])
		if t in tab:
			s = t
			continue
		put(tab[s], size)
		if nxt < 4096:
			tab[t] = nxt
			nxt += 1
			if nxt > 1 << size and size < 12:
				size += 1
		if (nxt == 4096 and not deferred) or r.random() < early:
			put(clear, size)
			size = bits + 1
			tab = {bytes([i]): i for i in range(clear)}
			nxt = eod + 1
		s = bytes([c])
	if s:
		put(tab[s], size)
		# the decoder has one more entry than was made here
		if nxt < 4096:
			nxt += 1
			if nxt > 1 << size and size < 12:
				size += 1
	put(eod, size)
	if nb:
		out.append(acc & 255)
	return bytes(out)


def blocks(r, b):
	o = bytearray()
	n = r.choice([255, 255, 254, 1, 13])
	for i in range(0, len(b), n):
		p = b[i:i + n]
		o += bytes([len(p)]) + p
	return bytes(o) + b"\0"


def rows(h):
	return [y for a, s in ((0, 8), (4, 8), (2, 4), (1, 2)) for y in range(a, h, s)]


@kind
def gif(r):
	w, h = size(r)
	cb = r.randint(1, 8)
	pal = r.randbytes(3 << cb)
	n = 1 << cb
	ix = indices(r, w, h, n)
	left, top = r.choice([(0, 0), (0, 0), (r.randint(0, 20), r.randint(0, 20))])
	loc = r.random() < .3
	f = r.choice([b"GIF89a", b"GIF87a"]) + struct.pack("<HHBBB", w + left, h + top, (0 if loc else 0x80) | 0x70 | (cb - 1), 0, 0)
	if not loc:
		f += pal
	ti = None
	for _ in range(r.randint(0, 3)):
		k = r.randrange(4)
		if k == 0:
			f += b"!\xfe" + blocks(r, r.randbytes(r.randint(0, 400)))
		elif k == 1:
			f += b"!\xff\x0bNETSCAPE2.0\x03\x01\0\0\0"
		elif k == 2:
			f += b"!\x01\x0c" + r.randbytes(12) + blocks(r, b"text")
		elif ti is None:
			ti = r.choice([None, r.randrange(n)])
			f += b"!\xf9\x04" + bytes([0 if ti is None else 1, 0, 0, ti if ti is not None else r.randrange(n)]) + b"\0"
	il = r.random() < .4
	f += b"," + struct.pack("<HHHHB", left, top, w, h, (0x80 | (cb - 1) if loc else 0) | (0x40 if il else 0))
	if loc:
		f += pal
	d = ix if not il else b"".join(ix[y * w:(y + 1) * w] for y in rows(h))
	bits = max(2, cb)
	f += bytes([bits]) + blocks(r, lzw(r, d, bits))
	if r.random() < .9:
		f += b";" + r.choice([b"", b"", b"junk"])
	px = b"".join(b"\0\0\0\0" if i == ti else pal[3 * i:3 * i + 3] + b"\xff" for i in ix)
	return maybe(r, "gif", f, exact("gif", w, h, px))


#
# PNG
#
def chunk(t, d):
	return struct.pack(">I", len(d)) + t + d + struct.pack(">I", zlib.crc32(t + d))


def paeth(a, b, c):
	p = a + b - c
	pa, pb, pc = abs(p - a), abs(p - b), abs(p - c)
	return a if pa <= pb and pa <= pc else b if pb <= pc else c


def filt(r, row, up, bpp):
	t = r.randrange(5)
	o = bytearray([t])
	for i, v in enumerate(row):
		a = row[i - bpp] if i >= bpp else 0
		b = up[i]
		c = up[i - bpp] if i >= bpp else 0
		o.append((v - (0, a, b, (a + b) >> 1, paeth(a, b, c))[t]) & 255)
	return bytes(o)


ADAM = [(0, 8, 0, 8), (0, 8, 4, 8), (4, 8, 0, 4), (0, 4, 2, 4), (2, 4, 0, 2), (0, 2, 1, 2), (1, 2, 0, 1)]


@kind
def png(r):
	w, h = size(r)
	ct = r.choice([0, 2, 3, 4, 6])
	depth = r.choice({0: [1, 2, 4, 8, 16], 3: [1, 2, 4, 8]}.get(ct, [8, 16]))
	nch = {0: 1, 2: 3, 3: 1, 4: 2, 6: 4}[ct]
	top = (1 << depth) - 1
	plte = trns = None
	n = top + 1
	if ct == 3:
		n = r.randint(1, 1 << depth)
		plte = r.randbytes(3 * n)
	# samples in runs, so that a transparent colour is met more than once
	pool = [tuple(r.randrange(n) for _ in range(nch)) for _ in range(r.choice([1, 3, 20, 500]))]
	s = [r.choice(pool) for _ in range(w * h)]
	tr = b""
	if r.random() < .4 and ct in (0, 2, 3):
		if ct == 3:
			trns = bytes(r.choice([0, 255, 255, r.randrange(256)]) for _ in range(r.randint(1, n)))
			tr = chunk(b"tRNS", trns)
		else:
			trns = r.choice(pool)
			tr = chunk(b"tRNS", b"".join(struct.pack(">H", v) for v in trns))

	def to8(v):
		return v >> 8 if depth == 16 else v * 255 // top
	px = bytearray()
	for p in s:
		if ct == 3:
			px += plte[3 * p[0]:3 * p[0] + 3] + bytes([trns[p[0]] if trns and p[0] < len(trns) else 255])
			continue
		v = [to8(c) for c in p]
		if nch < 3:
			v = [v[0]] * 3 + v[1:]
		if len(v) < 4:
			v.append(0 if trns == p else 255)
		px += bytes(v)

	def pack(ps):
		if depth == 16:
			return b"".join(struct.pack(">H", c) for p in ps for c in p)
		if depth == 8:
			return bytes(c for p in ps for c in p)
		o, acc, nb = bytearray(), 0, 0
		for p in ps:
			acc = acc << depth | p[0]
			nb += depth
			if nb == 8:
				o.append(acc)
				acc = nb = 0
		if nb:
			o.append(acc << (8 - nb))
		return bytes(o)
	bpp = max(1, nch * depth // 8)
	il = int(r.random() < .4)
	raw = bytearray()
	for y0, ys, x0, xs in (ADAM if il else [(0, 1, 0, 1)]):
		up = None
		for y in range(y0, h, ys):
			ps = [s[y * w + x] for x in range(x0, w, xs)]
			if not ps:
				break
			row = pack(ps)
			raw += filt(r, row, up or bytes(len(row)), bpp)
			up = row
	z = zlib.compressobj(r.choice([0, 1, 9]), zlib.DEFLATED, r.choice([9, 15]))
	z = z.compress(bytes(raw)) + z.flush()
	f = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, depth, ct, 0, 0, il))
	if r.random() < .3:
		f += chunk(b"gAMA", struct.pack(">I", 45455))
	if ct == 3:
		f += chunk(b"PLTE", plte)
	elif ct in (2, 6) and r.random() < .1:
		f += chunk(b"PLTE", r.randbytes(9))
	f += tr
	if r.random() < .3:
		f += chunk(b"tEXt", b"Comment\0" + r.randbytes(r.randint(0, 3000)))
	k = r.choice([1 << 20, 8192, 100, 7, 1])
	if k < 8 and len(z) > 3000:
		k = 100
	for i in range(0, len(z), k):
		f += chunk(b"IDAT", z[i:i + k])
		if r.random() < .05:
			f += chunk(b"IDAT", b"")
	if r.random() < .2:
		f += chunk(b"tIME", bytes(7))
	f += chunk(b"IEND", b"")
	return maybe(r, "png", f, exact("png", w, h, bytes(px)))


#
# PPM and PGM, which imgload reads itself
#
@kind
def ppm(r):
	w, h = size(r)
	if w * h > 3000:
		h = 3000 // w or 1
	c = r.choice([1, 3])
	binary = r.random() < .5
	mx = r.choice([255, 255, 255, 1, 3, 15, 100, 254])
	d = bytes(r.randint(0, mx) for _ in range(w * h * c))

	def sp():
		return r.choice(["\n", "\n", " ", "\t", "\r\n", "\n# a comment 1 2\n", "  "])
	f = "P%d" % ({1: 2, 3: 3}[c] + (3 if binary else 0)) + sp() + str(w) + sp() + str(h) + sp() + str(mx)
	if binary:
		f = f.encode() + r.choice([b"\n", b"\n", b" "]) + d
	else:
		f = f.encode() + b"\n" + b"".join(str(v).encode() + r.choice([b" ", b"\n", b"  ", b"\t"]) for v in d)
	px = bytearray()
	for i in range(0, len(d), c):
		v = [(x * 255 + mx // 2) // mx for x in d[i:i + c]]
		px += bytes(v * 3 if c == 1 else v) + b"\xff"
	return maybe(r, "ppm", f, exact("ppm", w, h, bytes(px)))


#
# X bitmaps, and Plan 9's picture files
#
@kind
def xbm(r):
	w, h = size(r)
	bits = [[r.randrange(2) for _ in range(w)] for _ in range(h)]
	hx = r.choice(["0x%02x", "0x%02X", "0X%02x"])
	l = []
	for row in bits:
		for x in range(0, w, 8):
			l.append(hx % sum(b << i for i, b in enumerate(row[x:x + 8])))
	f = "#define %s_width %d\n#define %s_height %d\n" % ("im", w, "im", h)
	if r.random() < .3:
		f += "#define im_x_hot 1\n#define im_y_hot 1\n"
	f += r.choice(["static char", "static unsigned char"]) + " im_bits[] = {\n"
	f += (r.choice([", ", ",", ",\n"])).join(l) + r.choice(["};\n", " };", "\n};\n"])
	px = b"".join(b"\0\0\0\xff" if b else b"\xff\xff\xff\xff" for row in bits for b in row)
	return maybe(r, "xbm", f.encode(), exact("xbm", w, h, px))


@kind
def pic(r):
	w, h = size(r)
	x, y = r.choice([(0, 0), (r.randint(0, 50), r.randint(0, 50))])
	d = r.randbytes(w * h * 3)
	f = "TYPE=dump\nWINDOW=%d %d %d %d\nNCHAN=3\nCHAN=rgb\n" % (x, y, x + w, y + h)
	if r.random() < .3:
		f += "COMMAND=x\n"
	px = b"".join(d[i:i + 3] + b"\xff" for i in range(0, len(d), 3))
	return maybe(r, "pic", f.encode() + b"\n" + d, exact("pic", w, h, px))


#
# JPEG and WebP, by Pillow
#
def picture(r, w, h, mode):
	"""something smooth, with an edge or two"""
	n = len(mode)
	g = [(r.uniform(-3, 3), r.uniform(-3, 3), r.randrange(256)) for _ in range(n)]
	ex, ey = r.randint(0, w), r.randint(0, h)
	b = bytearray()
	for y in range(h):
		for x in range(w):
			for c, (dx, dy, o) in enumerate(g):
				v = int(o + dx * x + dy * y) % 510
				v = v if v < 256 else 510 - v
				b.append(v if x < ex or y < ey else v // 2)
	return Image.frombytes(mode if mode != "RGBa" else "RGBA", (w, h), bytes(b))


def rgba(b):
	im = Image.open(io.BytesIO(b))
	im.load()
	return im.convert("RGBA").tobytes()


@kind
def jpeg(r):
	if Image is None:
		raise Skip
	w, h = size(r)
	im = picture(r, w, h, "RGB")
	if r.random() < .25:
		im = im.convert("L")
	o = dict(quality=r.choice([30, 75, 90, 95, 100]), progressive=r.random() < .4, optimize=r.random() < .3)
	if im.mode != "L":
		o["subsampling"] = r.choice([0, 0, 1, 2])
	if r.random() < .3:
		o["restart_marker_blocks"] = r.choice([1, 2, 7])
	if r.random() < .2:
		o["comment"] = r.randbytes(r.randint(1, 300))
	f = io.BytesIO()
	im.save(f, "JPEG", **o)
	f = f.getvalue()
	# decoders differ in how they spread the colour of 4:2:0
	sub = o.get("subsampling", 0)
	return maybe(r, "jpg", f, exact("jpg", w, h, rgba(f), 6 if not sub else 255, 1.5 if not sub else 12))


@kind
def webp(r):
	if Image is None or not features.check("webp"):
		raise Skip
	w, h = size(r)
	mode = r.choice(["RGB", "RGBA"])
	if r.random() < .5:
		im = picture(r, w, h, mode)
		if mode == "RGBA" and r.random() < .5:
			im.putalpha(255)
	else:
		n = len(mode)
		cs = [r.randbytes(n) for _ in range(r.choice([1, 2, 4, 16, 40, 300]))]
		im = Image.frombytes(mode, (w, h), b"".join(cs[i % len(cs)] for i in indices(r, w, h, min(len(cs), 256))))
	lossless = r.random() < .5
	f = io.BytesIO()
	im.save(f, "WEBP", lossless=lossless, quality=r.choice([0, 20, 75, 100]), method=r.randint(0, 6), exact=r.random() < .5,
		alpha_quality=r.choice([100, 100, 50]))
	f = f.getvalue()
	return maybe(r, "webp", f, exact("webp", w, h, rgba(f), 0 if lossless else 255, None if lossless else 12))


#
# AVIF, whose pixels are not decoded yet, and SVG, which has no other
# decoder here to be held to: files of the tree's, damaged
#
def fixture(*p):
	with open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", *p), "rb") as f:
		return f.read()


@kind
def avif(r):
	return case("avif", mutate(r, fixture("tests", "imgload", "rb.avif")))


SVG = ["rb.svg", "refs.svg", "sheet.svg", "fwdgrad.svg"]
SVGBITS = [b"1e9", b"-1e9", b"1e-9", b"0", b"NaN", b"99999999999", b"", b"%", b"url(#a)", b"#", b"M", b"A1 1 0 0 1 9 9", b"inherit",
	b"<g>", b"</g>", b"<use href='#a'/>", b"<g id='a'><use href='#a'/></g>", b"<!--", b"&", b"rotate(1e9)", b"scale(0)", b"matrix(1"]


@kind
def svg(r):
	f = fixture("tests", "imgload", r.choice(SVG))
	if r.random() < .6:
		# a number or a word changed for another
		for _ in range(r.choice([1, 2, 4])):
			m = r.choice(list(re.finditer(rb"[-0-9.]+|[A-Za-z]+|[<>\"'=#]", f)))
			f = f[:m.start()] + r.choice(SVGBITS) + f[m.end():]
	else:
		f = mutate(r, f)
	return case("svg", f)


#
# headers that ask for more than there is, and files nothing but damaged
#
@kind
def bigimage(r):
	n = r.choice([0, 1, 30000, 32768, 46341, 65535])
	m = r.choice([1, 30000, 46341, 65535])
	huge = r.choice([65535, 65536, 1 << 20, 46341, 0x7fffffff, 0x80000000, 0xffffffff])
	tail = r.choice([b"", r.randbytes(40), bytes(2000)])
	k = r.choice("gif png ppm xbm pic jpg webp".split())
	if k == "gif":
		f = b"GIF89a" + struct.pack("<HHBBB", n, m, 0x80, 0, 0) + bytes(6) + b"," + struct.pack("<HHHHB", r.choice([0, 65535]), 0, n, m, r.choice([0, 0x40])) + b"\x02" + b"\x02\x44\x01\0;" + tail
	elif k == "png":
		f = b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", huge, m, r.choice([8, 16]), r.choice([0, 6]), 0, 0, r.randrange(2)))
		f += chunk(b"IDAT", r.choice([b"", b"x", zlib.compress(bytes(100000))])) + r.choice([b"", chunk(b"IEND", b"")])
	elif k == "ppm":
		f = b"P%d\n%d %d\n255\n" % (r.choice([2, 3, 5, 6]), huge, r.choice([1, m, huge])) + tail
	elif k == "xbm":
		f = b"#define a_width %d\n#define a_height %d\nstatic char a[] = {\n0x00, 0x01" % (huge, r.choice([m, huge])) + tail
	elif k == "pic":
		f = b"TYPE=dump\nWINDOW=%d %d %d %d\nNCHAN=3\nCHAN=rgb\n\n" % (r.choice([0, -5, -huge]), 0, huge, r.choice([m, huge])) + tail
	elif k == "jpg":
		f = b"\xff\xd8\xff\xdb\0\x43\0" + b"\1" * 64 + b"\xff" + r.choice([b"\xc0", b"\xc2"]) + struct.pack(">HBHHB", 17, 8, n, m, 3) + bytes([1, r.choice([0x11, 0x22, 0x44, 0, 0xff]), 0, 2, 0x11, 0, 3, 0x11, 0]) + tail
	else:
		b = b"\x2f" + struct.pack("<I", (n & 16383) | (m & 16383) << 14) + tail
		if r.random() < .5:
			b = b"\x9d\x01\x2a".rjust(6, b"\0") + struct.pack("<HH", n & 16383, m & 16383) + tail
			f = b"VP8 "
		else:
			f = b"VP8L"
		f = f + struct.pack("<I", r.choice([len(b), 0xffffffff, 0x7fffffff, 0])) + b
		f = b"RIFF" + struct.pack("<I", len(f) + 4) + b"WEBP" + f
	return case(k, f)
