implement Animimage;

#
# animimage - see module/animimage.m
#

include "sys.m";
	sys: Sys;
include "draw.m";
	draw: Draw;
	Display, Image, Point, Rect: import draw;
include "math.m";
	math: Math;
include "animimage.m";

MAXFRAMES: con 10000;
MAXPIXELS: con 16*1024*1024;	# the canvas, as imgload's limit
MAXKEPT: con 4*1024*1024;	# pixels all the frames may have, to be kept

display: ref Display;

init(d: ref Display)
{
	sys = load Sys Sys->PATH;
	draw = load Draw Draw->PATH;
	math = load Math Math->PATH;
	display = d;
	if(d != nil)
		clear = d.newimage(Rect((0, 0), (1, 1)), Draw->RGBA32, 1, Draw->Transparent);
}

clear: ref Image;	# nothing, however large
SHORT: con "cut short";

# whether d has n bytes at i, asked before they are read
need(d: array of byte, i, n: int)
{
	if(i < 0 || n > len d - i)
		raise SHORT;
}

open(d: array of byte, decode: ref fn(file: array of byte): ref Image): ref Anim
{
	a: ref Anim;
	{
		if(len d > 45 && d[0] == byte 16r89 && text(d, 1, 3) == "PNG")
			a = png(d);
		else if(len d > 13 && text(d, 0, 4) == "GIF8")
			a = gif(d);
		else if(len d > 30 && text(d, 0, 4) == "RIFF" && text(d, 8, 4) == "WEBP")
			a = webp(d);
		else if(len d > 32 && be32(d, 0) == 16r1A45DFA3)
			a = webm(d);
	} exception {
	SHORT or "array bounds*" =>
		return nil;	# cut short, or not what it says: a still picture, if it is one
	}
	if(a == nil || len a.frames < 2 && !a.apart || a.w <= 0 || a.h <= 0 || big a.w * big a.h > big MAXPIXELS)
		return nil;
	a.decode = decode;
	return a;
}

Anim.at(a: self ref Anim, ms: int): (int, int)
{
	n := len a.frames;
	if(n == 1)
		return (0, -1);
	total := 0;
	for(i := 0; i < n; i++)
		total += a.frames[i].ms;
	if(ms < 0)
		ms = 0;
	if(a.plays > 0 && ms / total >= a.plays)
		return (n - 1, -1);
	last := a.plays > 0 && ms / total == a.plays - 1;
	ms %= total;
	for(i = 0; i < n - 1; i++) {
		if(ms < a.frames[i].ms)
			break;
		ms -= a.frames[i].ms;
	}
	if(last && i == n - 1)
		return (i, -1);
	return (i, a.frames[i].ms - ms);
}

Anim.image(a: self ref Anim, i: int): ref Image
{
	if(i < 0 || i >= len a.frames)
		return nil;
	if(a.kept == nil && big a.w * big a.h * big len a.frames <= big MAXKEPT)
		a.kept = array[len a.frames] of ref Image;
	if(a.kept != nil && a.kept[i] != nil)
		return a.kept[i];
	if(a.canvas == nil || i < a.done) {
		a.canvas = display.newimage(Rect((0, 0), (a.w, a.h)), Draw->RGBA32, 0, Draw->Transparent);
		if(a.canvas == nil)
			return nil;
		a.done = 0;
		a.prev = nil;
	}
	c := a.canvas;
	for(; a.done <= i; a.done++) {
		if(a.done > 0) {
			p := a.frames[a.done - 1];
			case p.dispose {
			Clear =>
				c.drawop(p.r, clear, nil, (0, 0), Draw->S);
			Restore =>
				if(a.prev != nil)
					c.drawop(p.r, a.prev, nil, p.r.min, Draw->S);
			}
		}
		f := a.frames[a.done];
		a.prev = nil;
		if(f.dispose == Restore) {
			a.prev = display.newimage(f.r, Draw->RGBA32, 0, Draw->Transparent);
			if(a.prev != nil)
				a.prev.drawop(f.r, c, nil, f.r.min, Draw->S);
		}
		m := a.decode(f.file);
		if(m == nil)
			continue;	# (what there was stays)
		op := Draw->S;
		if(f.over)
			op = Draw->SoverD;
		c.drawop(f.r, m, nil, m.r.min, op);
	}
	m := display.newimage(c.r, c.chans, 0, Draw->Nofill);
	if(m == nil)
		return nil;
	m.drawop(m.r, c, nil, c.r.min, Draw->S);
	if(a.kept != nil)
		a.kept[i] = m;
	return m;
}

# how long a frame that says ms is shown: browsers give one that asks
# for no time to speak of a tenth of a second
shown(ms: int): int
{
	if(ms <= 10)
		return 100;
	return ms;
}

rev(l: list of ref Frame): array of ref Frame
{
	a := array[len l] of ref Frame;
	for(i := len a - 1; i >= 0; i--) {
		a[i] = hd l;
		l = tl l;
	}
	return a;
}

cat(l: list of array of byte): array of byte	# the last first
{
	n := 0;
	for(m := l; m != nil; m = tl m)
		n += len hd m;
	a := array[n] of byte;
	for(; l != nil; l = tl l) {
		n -= len hd l;
		a[n:] = hd l;
	}
	return a;
}

# ---- PNG ----

png(d: array of byte): ref Anim
{
	a := ref Anim;
	a.w = be32(d, 16);
	a.h = be32(d, 20);
	common: list of array of byte;	# the chunks every frame has, before its data
	data: list of array of byte;	# a frame's data
	frames: list of ref Frame;
	f: ref Frame;
	first := 0;	# IDAT seen
	n := 0;
	for(i := 8; i + 12 <= len d; ) {
		l := be32(d, i);
		if(l < 0 || l > len d - i - 12)
			break;
		b := d[i+8:i+8+l];
		ty := text(d, i+4, 4);
		case ty {
		"acTL" =>
			if(l != 8 || first || n > 0)
				return nil;
			n = be32(b, 0);
			a.plays = be32(b, 4);
			if(n <= 0 || n > MAXFRAMES || a.plays < 0)
				return nil;
		"fcTL" =>
			if(l != 26)
				return nil;
			if(f != nil && data != nil) {
				f.file = pngfile(d, f, common, data);
				frames = f :: frames;
			}
			data = nil;
			(w, h, x, y) := (be32(b, 4), be32(b, 8), be32(b, 12), be32(b, 16));
			if(w <= 0 || h <= 0 || x < 0 || y < 0 || w > a.w - x || h > a.h - y)
				return nil;
			(num, den) := (be16(b, 20), be16(b, 22));
			if(den == 0)
				den = 100;
			f = ref Frame(nil, Rect((x, y), (x+w, y+h)), shown(num * 1000 / den), Keep, int b[25]);
			case int b[24] {
			0 =>	;
			1 =>	f.dispose = Clear;
			2 =>
				f.dispose = Restore;
				if(frames == nil)
					f.dispose = Clear;	# the first has nothing before it
			* =>	return nil;
			}
		"IDAT" =>
			first = 1;
			if(f != nil)
				data = b :: data;
		"fdAT" =>
			if(l < 4 || f == nil)
				return nil;
			if(data == nil && frames == nil)
				a.apart = 1;	# (IDAT is a picture for those who know no animations)
			data = b[4:] :: data;
		"IEND" =>
			i = len d;
		"IHDR" =>
			;
		* =>
			if(!first)
				common = d[i:i+12+l] :: common;
		}
		if(i < len d)
			i += 12 + l;
	}
	if(n == 0)
		return nil;
	if(f != nil && data != nil) {
		f.file = pngfile(d, f, common, data);
		frames = f :: frames;
	}
	a.frames = rev(frames);
	if(len a.frames > n)
		a.frames = a.frames[0:n];
	return a;
}

pngfile(d: array of byte, f: ref Frame, common, data: list of array of byte): array of byte
{
	h := array[33] of byte;
	h[0:] = d[0:33];
	put32(h, 16, f.r.dx());
	put32(h, 20, f.r.dy());
	crc(h, 12, 29);
	body := cat(data);
	c := array[12 + len body] of byte;
	put32(c, 0, len body);
	c[4:] = array of byte "IDAT";
	c[8:] = body;
	crc(c, 4, 8 + len body);
	e := array[12] of {* => byte 0};
	e[4:] = array of byte "IEND";
	crc(e, 4, 8);
	return cat(e :: c :: cat(common) :: h :: nil);
}

crctab: array of int;

# the CRC of d[s:e], put after it
crc(d: array of byte, s, e: int)
{
	if(crctab == nil) {
		t := array[256] of int;
		for(i := 0; i < 256; i++) {
			c := i;
			for(k := 0; k < 8; k++)
				if(c & 1)
					c = int 16rEDB88320 ^ ((c >> 1) & 16r7FFFFFFF);
				else
					c = (c >> 1) & 16r7FFFFFFF;
			t[i] = c;
		}
		crctab = t;
	}
	c := ~0;
	for(i := s; i < e; i++)
		c = crctab[(c ^ int d[i]) & 16rFF] ^ ((c >> 8) & 16rFFFFFF);
	put32(d, e, ~c);
}

# ---- GIF ----

gif(d: array of byte): ref Anim
{
	a := ref Anim;
	a.plays = 1;
	(a.w, a.h) = (le16(d, 6), le16(d, 8));
	i := 13;
	if(int d[10] & 16r80)
		i += 3 << ((int d[10] & 7) + 1);
	need(d, 0, i);
	head := d[0:i];
	gce: array of byte;
	frames: list of ref Frame;
	n := 0;
	while(i < len d && n < MAXFRAMES)
		case int d[i] {
		16r21 =>
			need(d, i, 3);
			e := blocks(d, i + 2);
			case int d[i+1] {
			16rF9 =>
				gce = d[i:e];
			16rFF =>
				# how many times more to run it
				if(e - i >= 19 && (text(d, i+3, 11) == "NETSCAPE2.0" || text(d, i+3, 11) == "ANIMEXTS1.0") && d[i+15] == byte 1) {
					a.plays = le16(d, i + 16);
					if(a.plays > 0)
						a.plays++;
				}
			}
			i = e;
		16r2C =>
			s := i;
			(x, y, w, h) := (le16(d, i+1), le16(d, i+3), le16(d, i+5), le16(d, i+7));
			need(d, i, 11);
			i += 10;
			if(int d[s+9] & 16r80)
				i += 3 << ((int d[s+9] & 7) + 1);
			i = blocks(d, i + 1);
			f := ref Frame(nil, Rect((x, y), (x+w, y+h)), 100, Keep, 1);
			if(len gce >= 8) {
				f.ms = shown(10 * le16(gce, 4));
				case (int gce[3] >> 2) & 7 {
				2 =>	f.dispose = Clear;
				3 =>	f.dispose = Restore;
				}
			}
			hd1 := array[len head] of byte;
			hd1[0:] = head;
			hd1[6:] = d[s+5:s+9];
			im := array[i - s] of byte;
			im[0:] = d[s:i];
			im[1:] = array[4] of {* => byte 0};
			f.file = cat(array[] of {byte 16r3B} :: im :: gce :: hd1 :: nil);
			gce = nil;
			if(w > 0 && h > 0) {
				frames = f :: frames;
				n++;
			}
		* =>
			i = len d;	# the trailer, or nothing a GIF has
		}
	a.frames = rev(frames);
	# a canvas said to be smaller than its first picture: the picture's
	if(len a.frames > 0) {
		r := a.frames[0].r;
		if(r.max.x > a.w)
			a.w = r.max.x;
		if(r.max.y > a.h)
			a.h = r.max.y;
	}
	return a;
}

# past the sub-blocks that begin at i
blocks(d: array of byte, i: int): int
{
	need(d, i, 1);
	while(d[i] != byte 0) {
		i += 1 + int d[i];
		if(i >= len d)
			return len d;
	}
	return i + 1;
}

# ---- WebP ----

webp(d: array of byte): ref Anim
{
	if(text(d, 12, 4) != "VP8X" || (int d[20] & 2) == 0)
		return nil;
	a := ref Anim;
	(a.w, a.h) = (1 + le24(d, 24), 1 + le24(d, 27));
	frames: list of ref Frame;
	n := 0;
	for(i := 12; i + 8 <= len d && n < MAXFRAMES; ) {
		l := le24(d, i + 4) | int d[i+7] << 24;
		if(l < 0 || l > len d - i - 8)
			break;
		b := d[i+8:i+8+l];
		case text(d, i, 4) {
		"ANIM" =>
			a.plays = le16(b, 4);
		"ANMF" =>
			(x, y, w, h) := (2 * le24(b, 0), 2 * le24(b, 3), 1 + le24(b, 6), 1 + le24(b, 9));
			need(b, 15, 1);
			f := ref Frame(nil, Rect((x, y), (x+w, y+h)), shown(le24(b, 12)), Keep, (int b[15] & 2) == 0);
			if(int b[15] & 1)
				f.dispose = Clear;
			h1 := array[30] of {* => byte 0};
			h1[0:] = array of byte "RIFF";
			sz := 22 + l - 16;
			(h1[4], h1[5], h1[6], h1[7]) = (byte sz, byte (sz >> 8), byte (sz >> 16), byte (sz >> 24));
			h1[8:] = array of byte "WEBPVP8X";
			h1[16] = byte 10;
			h1[20] = byte 16r10;	# (it may have alpha)
			h1[24:] = b[6:12];
			f.file = cat(b[16:] :: h1 :: nil);
			frames = f :: frames;
			n++;
		}
		i += 8 + l + (l & 1);
	}
	a.frames = rev(frames);
	return a;
}

# ---- bytes ----

# A video's first frame: Matroska's boxes (RFC 9559), each an id, a
# length and what it holds, to the first key frame of the first track
# that is VP8.
Mk: adt {
	track:	int;	# the VP8 track, -1 for none yet
	w, h:	int;
	scale:	int;	# nanoseconds to a unit of its times
	length:	real;	# in units
	last:	int;	# the latest time a block has
	frame:	array of byte;
};

webm(d: array of byte): ref Anim
{
	m := ref Mk(-1, 0, 0, 1000000, 0.0, 0, nil);
	mkboxes(m, d, 0, len d, 0, 0);
	if(m.frame == nil || m.w <= 0 || m.h <= 0)
		return nil;
	a := ref Anim;
	(a.w, a.h) = (m.w, m.h);
	a.plays = 1;
	a.apart = 1;
	if(m.length <= 0.0)
		m.length = real m.last;
	ms := m.length * real m.scale / 1000000.0;
	if(!(ms >= 1.0))
		ms = 1.0;
	if(ms > 2.0e9)
		ms = 2.0e9;
	a.ms = int ms;
	n := len m.frame;
	f := array[20 + n + (n & 1)] of {* => byte 0};
	f[0:] = array of byte "RIFF";
	put32le(f, 4, len f - 8);
	f[8:] = array of byte "WEBPVP8 ";
	put32le(f, 16, n);
	f[20:] = m.frame;
	a.frames = array[] of {ref Frame(f, Rect((0, 0), (a.w, a.h)), a.ms, Keep, 0)};
	return a;
}

put32le(d: array of byte, i, v: int)
{
	(d[i], d[i+1], d[i+2], d[i+3]) = (byte v, byte (v >> 8), byte (v >> 16), byte (v >> 24));
}

# the boxes in d[i:e], at that depth; t the time of the cluster they are in
mkboxes(m: ref Mk, d: array of byte, i, e, depth, t: int)
{
	tn := -1;	# the track entry's: its number, whether it is VP8, its size
	(vp8, w, h) := (0, 0, 0);
	while(i < e) {
		(id, i1) := vint(d, i, e, 0);
		(n, i2) := vint(d, i1, e, 1);
		if(id < 0 || i2 < 0)
			break;
		if(n < 0 || n > e - i2)
			n = e - i2;	# (not known, as a live one's is not, or cut short)
		b := i2;
		i = b + n;
		case id {
		16r18538067 or 16r1549A966 or 16r1654AE6B or 16rAE or 16rA0 =>	# Segment, Info, Tracks, TrackEntry, BlockGroup
			if(depth < 4)
				mkboxes(m, d, b, i, depth + 1, t);
		16r1F43B675 =>	# Cluster
			if(depth < 4)
				mkboxes(m, d, b, i, depth + 1, 0);
		16rE7 =>	t = uint(d, b, n);
		16r2AD7B1 =>	m.scale = uint(d, b, n);
		16r4489 =>
			if(n == 4)
				m.length = real32(be32(d, b));
			else if(n == 8)
				m.length = real64(big be32(d, b) << 32 | big be32(d, b + 4) & 16rFFFFFFFF);
		16rD7 =>	tn = uint(d, b, n);
		16r86 =>	vp8 = n >= 5 && text(d, b, 5) == "V_VP8";
		16rE0 =>	# Video
			for(k := b; k < i; ) {
				(vid, k1) := vint(d, k, i, 0);
				(vn, k2) := vint(d, k1, i, 1);
				if(vid < 0 || k2 < 0 || vn < 0 || vn > i - k2)
					break;
				if(vid == 16rB0)
					w = uint(d, k2, vn);
				else if(vid == 16rBA)
					h = uint(d, k2, vn);
				k = k2 + vn;
			}
		16rA3 or 16rA1 =>	# SimpleBlock, Block
			(bt, b1) := vint(d, b, i, 1);
			if(b1 < 0 || bt != m.track || i - b1 < 13)
				break;
			at := t + ((be16(d, b1) << 16) >> 16);
			if(at > m.last)
				m.last = at;
			# (not laced: a video's are not)
			if(m.frame == nil && (int d[b1+2] & 6) == 0 && (int d[b1+3] & 1) == 0)
				m.frame = d[b1+3:i];
		}
	}
	if(tn >= 0 && vp8 && m.track < 0)
		(m.track, m.w, m.h) = (tn, w, h);
}

# an id, with its length's mark, or a length, without it, -1 where that
# is not known or is past an int; and where it ends, -1 if past e
vint(d: array of byte, i, e, size: int): (int, int)
{
	if(i < 0 || i >= e || d[i] == byte 0)
		return (-1, -1);
	n := 1;
	c := int d[i];
	for(k := 16r80; (c & k) == 0; k >>= 1)
		n++;
	if(i + n > e || !size && n > 4)
		return (-1, -1);
	v := big c;
	if(size)
		v = big (c & (k - 1));
	ones := size && (c & (k - 1)) == k - 1;
	for(j := 1; j < n; j++) {
		v = v << 8 | big d[i+j];
		ones = ones && d[i+j] == byte 16rFF;
	}
	if(ones || v > big 16r7FFFFFFF)
		return (-1, i + n);
	return (int v, i + n);
}

uint(d: array of byte, i, n: int): int
{
	v := big 0;
	for(k := 0; k < n && k < 8; k++)
		v = v << 8 | big d[i+k];
	if(v < big 0 || v > big 16r7FFFFFFF)
		return 16r7FFFFFFF;
	return int v;
}

real32(v: int): real
{
	return math->bits32real(v);
}

real64(v: big): real
{
	return math->bits64real(v);
}

text(d: array of byte, i, n: int): string
{
	need(d, i, n);
	s := "";
	for(k := 0; k < n; k++)
		s[k] = int d[i+k];
	return s;
}

be32(d: array of byte, i: int): int
{
	need(d, i, 4);
	return int d[i] << 24 | int d[i+1] << 16 | int d[i+2] << 8 | int d[i+3];
}

be16(d: array of byte, i: int): int
{
	need(d, i, 2);
	return int d[i] << 8 | int d[i+1];
}

le16(d: array of byte, i: int): int
{
	need(d, i, 2);
	return int d[i] | int d[i+1] << 8;
}

le24(d: array of byte, i: int): int
{
	need(d, i, 3);
	return int d[i] | int d[i+1] << 8 | int d[i+2] << 16;
}

put32(d: array of byte, i, v: int)
{
	d[i] = byte (v >> 24);
	d[i+1] = byte (v >> 16);
	d[i+2] = byte (v >> 8);
	d[i+3] = byte v;
}
