#
# fonts.py -- what a page's fonts go through: brotli(2), woff2(2) and
# outlinefont(2), by tests/fontprobe.b.
#
# Brotli data is made by Python's brotli, where there is one, damaged half
# of the time, and must decode to what it decodes to or be refused with it.
# Fonts are the tree's.  A sound one's glyphs and widths must be those its
# own tables give here; a damaged one, its tables changed inside while the
# file about them stays whole, or a glyph's program made at random, must not
# end the reader or hold it.
#

import os
import struct

from common import Case, Skip, kind, mutate, text, data

try:
	import brotli as pybrotli
except ImportError:
	pybrotli = None

PROBE = "/dis/tests/fontprobe.dis "
ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..")
WEB = "tests/web/fonts/"
SMALL = [WEB + f for f in ("DejaVuSubset.ttf", "liga.ttf", "marks.ttf", "Ahem.ttf", "FASubset.otf")]
LARGE = ["fonts/go/Go-Regular.ttf", "fonts/go/Go-Italic.ttf", "fonts/texgyre/texgyretermes-regular.otf",
	"fonts/texgyre/texgyrecursor-bold.otf"]
WOFF2S = [WEB + f for f in ("DejaVuSubset.woff2", "DejaVuSubset-hmtx.woff2", "FASubset.woff2")]

files = {}


def tree(name):
	if name not in files:
		with open(os.path.join(ROOT, name), "rb") as f:
			files[name] = f.read()
	return files[name]


def answers(x):
	"""it said what it made of the file, one way or the other"""
	o = x.out.decode("utf-8", "replace")
	if not (o.startswith("refused: ") or o.endswith("done\n")):
		return "no answer: " + o[-300:]
	return None


#
# Brotli
#
@kind
def brotli(r):
	if pybrotli is None:
		raise Skip("no brotli in this Python")
	k = r.random()
	if k < .5:
		d = text(r, 40)
	elif k < .8:
		d = data(r, 70000)
	else:
		# long and repetitive, with words of the dictionary
		w = [b" the ", b"time", b"<div class=\"", b"</div>\n", b"information", r.randbytes(5)]
		d = b"".join(r.choice(w) for _ in range(r.randint(1, 9000)))
	b = pybrotli.compress(d, mode=r.choice([pybrotli.MODE_GENERIC, pybrotli.MODE_TEXT, pybrotli.MODE_FONT]),
		quality=r.randint(0, 11), lgwin=r.randint(10, 24))
	if r.random() < .5:
		b = mutate(r, b)
	z = pybrotli.Decompressor()
	try:
		want = z.process(b)
		if not z.is_finished():
			want = None
	except pybrotli.error:
		want = None
	if want is not None and len(want) > 4 << 20:
		raise Skip("over the probe's limit")
	# data that is whole but for what follows its end, or for the bits left
	# in a byte, is taken by one reader and not another
	if want is None and ends(b):
		raise Skip("whole but for what is over")

	def check(x):
		o = x.out.decode("utf-8", "replace")
		got = x.files.get("f.br.out")
		if want is None:
			return None if o.startswith("refused") else "took what brotli refuses"
		if got is None:
			return "refused what brotli takes: " + o
		if got != want:
			return "%d bytes, wants %d, or others" % (len(got), len(want))
		return None
	return Case(PROBE + "brotli f.br", {"f.br": b}, check=check)


def ends(b):
	"""whether brotli finishes on some beginning of b, the bits over made 0"""
	for n in range(1, len(b) + 1):
		for k in range(8):
			try:
				pybrotli.decompress(b[:n - 1] + bytes([b[n - 1] & 255 >> k]))
				return True
			except pybrotli.error:
				pass
	return False


#
# fonts in the sfnt wrapper
#
def tables(f):
	n = struct.unpack(">H", f[4:6])[0]
	t = []
	for i in range(n):
		tag, _, off, ln = struct.unpack(">4sIII", f[12 + 16 * i:28 + 16 * i])
		t.append([tag, f[off:off + ln]])
	return f[:4], t


def sfnt(ver, t):
	h = ver + struct.pack(">HHHH", len(t), 16, 0, 0)
	off = 12 + 16 * len(t)
	body = b""
	for tag, d in t:
		h += struct.pack(">4sIII", tag, 0, off + len(body), len(d))
		body += d + b"\0" * (-len(d) % 4)
	return h + body


def widths(f):
	"""char -> (glyph, advance) by a format 4 cmap, and the glyph count and em"""
	t = dict(tables(f)[1])
	nh = struct.unpack(">H", t[b"hhea"][34:36])[0]
	adv = [struct.unpack(">H", t[b"hmtx"][4 * i:4 * i + 2])[0] for i in range(nh)]
	c = t[b"cmap"]
	m = {}
	for i in range(struct.unpack(">H", c[2:4])[0]):
		p, e, o = struct.unpack(">HHI", c[4 + 8 * i:12 + 8 * i])
		if (p, e) not in ((3, 1), (0, 3)) or struct.unpack(">H", c[o:o + 2])[0] != 4:
			continue
		s = c[o:]
		n = struct.unpack(">H", s[6:8])[0] // 2
		col = lambda k: struct.unpack(">%dH" % n, s[14 + 2 * k * n + (2 if k else 0):14 + 2 * (k + 1) * n + (2 if k else 0)])
		end, start, delta, ro = col(0), col(1), col(2), col(3)
		for j in range(n):
			for ch in range(start[j], min(end[j], 0x24f) + 1):
				g = ch
				if ro[j]:
					q = 16 + 6 * n + 2 * j + ro[j] + 2 * (ch - start[j])
					g = struct.unpack(">H", s[q:q + 2])[0]
					if g == 0:
						continue
				g = (g + delta[j]) & 0xffff
				if g and ch >= 0x20:
					m[ch] = (g, adv[min(g, nh - 1)])
	return m, struct.unpack(">H", t[b"maxp"][4:6])[0], struct.unpack(">H", t[b"head"][18:20])[0]


def sound(f):
	m, n, em = widths(f)

	def check(x):
		e = answers(x)
		if e:
			return e
		ls = x.out.decode().split("\n")
		if ls[0].split()[:3] != ["font", str(n), str(em)]:
			return "%s: wants %d glyphs, em %d" % (ls[0], n, em)
		got = {}
		for l in ls[1:-2]:
			c, g, a = map(int, l.split())
			got[c] = (g, a)
		for c in sorted(set(m) | set(got)):
			if got.get(c) != m.get(c):
				return "character %d is %s, wants %s" % (c, got.get(c), m.get(c))
		return None
	return check


def cmaps(r, n):
	"""a cmap of random maps in a random format, the glyphs below n"""
	m = {}
	while not m or r.random() < .7:
		c = r.choice([0x20, 0x41, 0x61, 0xc0, 0x100, r.randrange(0x20, 0x250)])
		g = r.randrange(1, n)
		for i in range(r.randint(1, 30)):
			if c + i < 0x250 and g + i < n:
				m[c + i] = g + i if r.random() < .9 else r.randrange(1, n)
	k = r.choice([4, 4, 4, 6, 12])
	ks = sorted(m)
	if k == 6 or k == 10:
		run = [m.get(c, 0) for c in range(ks[0], ks[-1] + 1)]
		if k == 6:
			s = struct.pack(">HHHHH", 6, 10 + 2 * len(run), 0, ks[0], len(run))
		else:
			s = struct.pack(">HHIIII", 10, 0, 20 + 2 * len(run), 0, ks[0], len(run))
		s += struct.pack(">%dH" % len(run), *run)
	elif k == 12:
		g = []
		for c in ks:
			if g and g[-1][1] == c - 1 and g[-1][2] + c - g[-1][0] == m[c]:
				g[-1][1] = c
			else:
				g.append([c, c, m[c]])
		s = struct.pack(">HHIII", 12, 0, 16 + 12 * len(g), 0, len(g)) + b"".join(struct.pack(">III", *x) for x in g)
	else:
		seg = []
		for c in ks:
			if seg and seg[-1][-1] == c - 1:
				seg[-1].append(c)
			else:
				seg.append([c])
		seg.append([0xffff])
		n4 = len(seg)
		delta, ro, arr = [], [], []
		for j, sg in enumerate(seg):
			ds = {(m.get(c, 0) - c) & 0xffff for c in sg}
			if sg[0] == 0xffff:
				delta.append(1)
				ro.append(0)
			elif len(ds) == 1 and r.random() < .8:
				delta.append(ds.pop())
				ro.append(0)
			else:
				d = r.choice([0, 0, r.randrange(65536)])
				ro.append(2 * (n4 - j + len(arr)))
				if any((m[c] - d) & 0xffff == 0 for c in sg):
					d = 0
				arr += [(m[c] - d) & 0xffff for c in sg]
				delta.append(d)
		col = lambda v: struct.pack(">%dH" % len(v), *v)
		b = col([s[-1] for s in seg]) + b"\0\0" + col([s[0] for s in seg]) + col(delta) + col(ro) + col(arr)
		s = struct.pack(">HHHHHHH", 4, 14 + len(b), 0, 2 * n4, 2, 0, 0) + b
	p = (3, 10) if k in (10, 12) else (3, 1)
	return m, struct.pack(">HHHHI", 0, 1, p[0], p[1], 12) + s


@kind
def ttfcmap(r):
	"""a character map in each form that a font may hold it"""
	f = tree(WEB + "DejaVuSubset.ttf")
	ver, t = tables(f)
	_, n, em = widths(f)
	m, c = cmaps(r, n)
	nh = struct.unpack(">H", dict(t)[b"hhea"][34:36])[0]
	hm = dict(t)[b"hmtx"]
	for e in t:
		if e[0] == b"cmap":
			e[1] = c

	def check(x):
		e = answers(x)
		if e:
			return e
		o = x.out.decode()
		if o.startswith("refused"):
			return o
		got = {}
		for l in o.split("\n")[1:-2]:
			ch, g, a = map(int, l.split())
			got[ch] = (g, a)
		for ch in sorted(set(m) | set(got)):
			g = m.get(ch)
			w = None if not g else (g, struct.unpack(">H", hm[4 * min(g, nh - 1):4 * min(g, nh - 1) + 2])[0])
			if got.get(ch) != w and not (w is None and got.get(ch, (0,))[0] == 0):
				return "character %d is %s, wants %s" % (ch, got.get(ch), w)
		return None
	return Case(PROBE + "ttf f.ttf", {"f.ttf": sfnt(ver, t)}, check=check)


def hurt(r, f):
	"""a font with some of its tables changed inside, or the file itself"""
	if r.random() < .1:
		return mutate(r, f)
	ver, t = tables(f)
	for _ in range(r.choice([1, 1, 2, 4])):
		e = r.choice(t)
		k = r.random()
		if e[0] == b"glyf" and k < .3:
			# a glyph made of glyphs, itself among them
			g = struct.pack(">hhhhh", -1, 0, 0, 500, 500)
			for i in range(r.choice([1, 2, 8])):
				g += struct.pack(">HHhh", 0x23 | r.choice([0, 8, 0x40, 0x80]), r.randrange(8), 0, 0) + r.randbytes(r.choice([0, 0, 2, 4, 8]))
			d = bytearray(e[1])
			for o in range(0, len(d) - len(g), max(len(g), len(d) // 40)):
				d[o:o + len(g)] = g
			e[1] = bytes(d)
		elif k < .05:
			t.remove(e)
			if not t:
				break
		else:
			e[1] = mutate(r, e[1])
	return sfnt(ver, t)


@kind
def ttf(r):
	name = r.choice(SMALL) if r.random() < .85 else r.choice(LARGE)
	f = tree(name)
	if r.random() < .05 and name.endswith("Subset.ttf"):
		return Case(PROBE + "ttf f.ttf", {"f.ttf": f}, check=sound(f))
	return Case(PROBE + "ttf f.ttf", {"f.ttf": hurt(r, f)}, check=answers)


#
# WOFF2, the packed tables changed and packed again
#
def base128(b, i):
	v = 0
	while True:
		v = v << 7 | b[i] & 0x7f
		i += 1
		if not b[i - 1] & 0x80:
			return v, i


@kind
def woff2(r):
	f = tree(r.choice(WOFF2S))
	k = r.random()
	if k < .1:
		def check(x):
			return answers(x) or ("refused a sound font: " + x.out.decode() if x.out.startswith(b"refused") else None)
		return Case(PROBE + "woff2 f.woff2", {"f.woff2": f}, check=check)
	if pybrotli is None or k < .35:
		return Case(PROBE + "woff2 f.woff2", {"f.woff2": mutate(r, f)}, check=answers)
	n = struct.unpack(">H", f[12:14])[0]
	i = 48
	for _ in range(n):
		b = f[i]
		i += 1
		if b & 63 == 63:
			i += 4
		_, i = base128(f, i)
		# glyf and loca are transformed at version 0, the rest at others
		if (b & 63 in (10, 11)) == (b >> 6 == 0):
			_, i = base128(f, i)
	z = struct.unpack(">I", f[20:24])[0]
	body = pybrotli.decompress(f[i:i + z])
	head = f[:i]
	if r.random() < .4:
		head = head[:48] + mutate(r, head[48:], r.choice([1, 2]))
	if r.random() < .8:
		b = bytearray(body)
		for _ in range(r.choice([1, 2, 8, 40])):
			o = r.randrange(len(b))
			if r.random() < .4:
				o = o % 600
			b[o] = r.choice([0, 0xff, 0x7f, 0x80, 253, 254, 255, r.randrange(256)])
		body = bytes(b)
	c = pybrotli.compress(body, quality=3)
	head = head[:20] + struct.pack(">I", len(c)) + head[24:]
	return Case(PROBE + "woff2 f.woff2", {"f.woff2": head + c + b"\0" * (-len(c) % 4)}, check=answers)


#
# CFF and Type 1: glyphs made at random by their programs
#
def index(l):
	if not l:
		return b"\0\0"
	o, off = [1], 1
	for x in l:
		off += len(x)
		o.append(off)
	z = 1 if off < 256 else 2 if off < 65536 else 4
	return struct.pack(">HB", len(l), z) + b"".join(v.to_bytes(z, "big") for v in o) + b"".join(l)


def num(v):
	return b"\x1d" + struct.pack(">i", v)


def cnum(r):
	k = r.random()
	if k < .7:
		return bytes([r.randint(32, 246)])
	if k < .9:
		return bytes([r.randint(247, 254), r.randrange(256)])
	return bytes([r.choice([28, 255])]) + r.randbytes(4)


def charstring(r, t1=False):
	b = b""
	for _ in range(r.randint(0, 25)):
		b += b"".join(cnum(r) for _ in range(r.choice([0, 1, 2, 4, 6, 8, 24, 60])))
		k = r.random()
		if t1:
			b += r.choice([b"\r", b"\x05", b"\x15", b"\x08", b"\x09", b"\n", b"\x0b", b"\x0e", b"\x01", b"\x03",
				b"\x04", b"\x06", b"\x07", b"\x16", b"\x1e", b"\x1f"] + [bytes([12, c]) for c in (0, 1, 2, 6, 7, 12, 16, 17, 33)])
		elif k < .2:
			b += bytes([r.choice([1, 3, 18, 23]), r.choice([19, 20])]) + r.randbytes(r.choice([0, 1, 2]))
		elif k < .4:
			b += bytes([r.choice([10, 29])])
		elif k < .5:
			b += bytes([12, r.randrange(40)])
		else:
			b += bytes([r.choice([4, 5, 6, 7, 8, 11, 14, 21, 22, 24, 25, 26, 27, 30, 31])])
	return b


def cfffont(chars, gsubr, subr, first=b""):
	head = b"\1\0\4\4" + index([b"Fuzz"])
	names = index([]) + index(gsubr)
	private = num(500) + b"\x14" + num(600) + b"\x15"
	private += num(len(private) + 6) + b"\x13"
	size = 0
	for _ in range(2):
		at = len(head) + size + len(names)
		top = first + num(at) + b"\x11" + num(len(private)) + num(at + len(index(chars))) + b"\x12"
		size = len(index([top]))
	return head + index([top]) + names + index(chars) + private + index(subr)


@kind
def cff(r):
	if r.random() < .3:
		f = dict(tables(tree(r.choice(LARGE[2:]) if r.random() < .2 else WEB + "FASubset.otf"))[1])[b"CFF "]
		return Case(PROBE + "cff f.cff", {"f.cff": mutate(r, f)}, check=answers)
	n = r.randint(1, 12)
	chars = [charstring(r) for _ in range(n)]
	# a call's number is of the middle of the list: 107 fewer
	gsubr = [charstring(r) for _ in range(r.choice([0, 1, 5, 300]))]
	subr = [charstring(r) for _ in range(r.choice([0, 1, 5, 300]))]
	f = cfffont(chars, gsubr, subr, num(0) * 3 + b"\x0c\x1e" if r.random() < .1 else b"")
	if r.random() < .3:
		f = mutate(r, f)
	return Case(PROBE + "cff f.cff", {"f.cff": f}, check=answers)


def crypt(b, k):
	o = bytearray()
	for c in b:
		c ^= k >> 8
		o.append(c)
		k = (c + k) * 52845 + 22719 & 0xffff
	return bytes(o)


@kind
def type1(r):
	"""a Type 1 font: clear text, then the encrypted part"""
	cs = lambda: crypt(b"\0\0\0\0" + charstring(r, True), 4330)
	p = b"dup /Private 8 dict dup begin\n/RD {string currentfile exch readstring pop} executeonly def\n/lenIV 4 def\n"
	ns = r.choice([0, 1, 5, 40])
	p += b"/Subrs %d array\n" % (ns if r.random() < .9 else r.choice([-1, 0, 1 << 30, 99999999999]))
	for i in range(ns):
		s = cs()
		p += b"dup %d %d RD " % (i, len(s)) + s + b" NP\n"
	names = [b".notdef", b"A", b"B", b"space", b"Aacute"][:r.randint(1, 5)]
	p += b"ND\n2 index /CharStrings %d dict dup begin\n" % len(names)
	for g in names:
		s = cs()
		ln = len(s) if r.random() < .95 else r.choice([-1, 0, 1 << 30, len(s) + 1])
		p += b"/%s %d RD " % (g, ln) + s + b" ND\n"
	p += b"end\nend\nreadonly put\nmark currentfile closefile\n"
	if r.random() < .3:
		p = mutate(r, p)
	h = b"%!PS-AdobeFont-1.0: Fuzz 001.001\n11 dict begin\n/FontName /Fuzz def\n/FontMatrix [0.001 0 0 0.001 0 0] readonly def\n" \
		b"/Encoding 256 array\n0 1 255 {1 index exch /.notdef put} for\ndup 65 /A put\ndup 66 /B put\nreadonly def\n" \
		b"/FontBBox {0 0 700 700} readonly def\ncurrentdict end\ncurrentfile eexec\n"
	if r.random() < .3:
		h = mutate(r, h)
	e = crypt(b"abcd" + p, 55665)
	k = r.random()
	if k < .3:
		e = e.hex().encode()
	f = h + e + b"\n" + (b"0" * 64 + b"\n") * 8 + b"cleartomark\n"
	if k > .7:
		# PFB: each part with its length
		tail = f[len(h) + len(e):]
		f = b"\x80\1" + struct.pack("<I", len(h)) + h + b"\x80\2" + struct.pack("<I", len(e)) + e + b"\x80\1" + struct.pack("<I", len(tail)) + tail + b"\x80\3"
		if r.random() < .2:
			f = mutate(r, f)
	return Case(PROBE + "t1 f.pfa", {"f.pfa": f}, check=answers)


#
# fonts of a few thousand bytes that ask for more: parts that say they are
# one another, over and over
#
def layout(kind, sub, nl=1, ns=1, nf=1, tag=b"liga", names=1):
	"""a GSUB or GPOS whose nl lookups are all one, of ns subtables all one,
	named by nf features all one, each naming lookup 0 names times"""
	feat = struct.pack(">HH", 0, names) + struct.pack(">H", 0) * names
	fl = struct.pack(">H", nf) + b"".join(tag + struct.pack(">H", 2 + 6 * nf) for _ in range(nf)) + feat
	lk = struct.pack(">HHH", kind, 0, ns) + struct.pack(">H", 6 + 2 * ns) * ns + sub
	ll = struct.pack(">H", nl) + struct.pack(">H", 2 + 2 * nl) * nl + lk
	return struct.pack(">IHHH", 0x10000, 0, 10, 10 + len(fl)) + fl + ll


def cover(n, last=None):
	"""a coverage table of n ranges, of which the last has a glyph of the font's"""
	return struct.pack(">HH", 2, n) + struct.pack(">HHH", 60000, 60000, 0) * (n - 1) + struct.pack(">HHH", 0, last or 9, 0)


@kind
def bigfont(r):
	f = tree(WEB + "liga.ttf")
	ver, t = tables(f)
	d = dict((a, b) for a, b in t)
	k = r.randrange(9)
	if k == 0:
		# glyphs of glyphs of glyphs
		n = r.choice([20, 60, 200])
		g = []
		for i in range(6):
			g.append(struct.pack(">hhhhh", -1, 0, 0, 500, 500) + b"".join(
				struct.pack(">HHhh", 0x23 if j < n - 1 else 3, i + 1, 0, 0) for j in range(n)))
		g.append(struct.pack(">hhhhhHH", 1, 0, 0, 500, 500, 2, 0) + b"\1\1\1" + struct.pack(">hhhhhh", 0, 500, 0, 0, 0, 500) + b"\0")
		off = [0]
		for x in g:
			off.append(off[-1] + len(x))
		d[b"glyf"] = b"".join(g)
		h = bytearray(d[b"head"])
		h[50:52] = b"\0\1"
		d[b"head"] = bytes(h)
		d[b"loca"] = struct.pack(">%dI" % len(off), *off)
	elif k == 1:
		# a map whose segments are each the whole of it
		n = r.choice([500, 8000])
		c = struct.pack(">HHHHHHH", 4, 0, 0, 2 * n, 0, 0, 0) + struct.pack(">H", 0xfffe) * n + b"\0\0" + b"\0" * 2 * n + b"\0\1" * n + b"\0\0" * n
		d[b"cmap"] = struct.pack(">HHHHI", 0, 1, 3, 1, 12) + c
	elif k == 2:
		n = r.choice([5000, 60000])
		o = r.random() < .5
		c = struct.pack(">HHIII", 12, 0, 0, 0, n) + b"".join(
			struct.pack(">III", 0, 0xffff, 1) if o else struct.pack(">III", 0x10000 + n - i, 0x10000 + n - i, 1) for i in range(n))
		d[b"cmap"] = struct.pack(">HHHHI", 0, 1, 3, 10, 12) + c
	elif k == 3:
		d[b"GSUB"] = layout(r.choice([1, 4]), struct.pack(">HHH", 1, 6, 0) + cover(1), nl=r.choice([300, 9000]), ns=9000)
	elif k == 4:
		d[b"GSUB"] = layout(1, struct.pack(">HHH", 1, 6, 0) + cover(1), nf=5000, names=9000)
	elif k == 5:
		d[r.choice([b"GSUB", b"GPOS"])] = layout(r.choice([1, 2, 4]), struct.pack(">HHHHHH", 1, 12, 0, 0, 0, 0) + cover(5000), ns=8000, tag=r.choice([b"liga", b"kern", b"mark"]))
	elif k == 6:
		# a context of rules that all but match, each with the context again
		n = 3000
		rule = struct.pack(">HH", 1, 40) + struct.pack(">HH", 0, 0) * 40
		sub = struct.pack(">HHHH", 1, 8 + 4 + 2 * n + len(rule), 1, 8) + struct.pack(">H", n) + struct.pack(">H", 2 + 2 * n) * n + rule + b"\0\0"
		sub += cover(1)
		d[b"GSUB"] = layout(5, sub, ns=r.choice([1, 50]))
	elif k == 7:
		# a CFF font's subroutines, each calling the next over and over
		call = lambda i: bytes([i - 107 + 139]) + b"\x0a"
		n = r.choice([4, 40, 400])
		subr = [call(i + 1) * n + b"\x0b" for i in range(9)] + [b"\x8b\x8b\x05\x0b"]
		return Case(PROBE + "cff f.cff", {"f.cff": cfffont([call(0) + b"\x0e"] * 3, [], subr)}, check=answers)
	else:
		return Case(PROBE + "t1 f.pfa", {"f.pfa": t1loop(r.choice([4, 40, 400]))}, check=answers)
	return Case(PROBE + "ttf f.ttf", {"f.ttf": sfnt(ver, [[a, b] for a, b in d.items()])}, check=answers)


def t1loop(n):
	num1 = lambda i: bytes([i + 139])
	p = b"dup /Private 8 dict dup begin\n/lenIV 4 def\n/Subrs 10 array\n"
	for i in range(10):
		s = crypt(b"\0\0\0\0" + ((num1(i + 1) + b"\x0a") * n if i < 9 else b"\x8b\x8b\x05") + b"\x0b", 4330)
		p += b"dup %d %d RD " % (i, len(s)) + s + b" NP\n"
	p += b"ND\n2 index /CharStrings 2 dict dup begin\n"
	for g in (b".notdef", b"A"):
		s = crypt(b"\0\0\0\0\x8b\x8b\x0d" + num1(0) + b"\x0a\x0e", 4330)
		p += b"/%s %d RD " % (g, len(s)) + s + b" ND\n"
	p += b"end\nend\nreadonly put\nmark currentfile closefile\n"
	return b"%!PS-AdobeFont-1.0: Loop\n/FontName /Loop def\n/FontMatrix [0.001 0 0 0.001 0 0] def\n/Encoding StandardEncoding def\ncurrentfile eexec\n" + crypt(b"abcd" + p, 55665)
