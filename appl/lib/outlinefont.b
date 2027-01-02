implement OutlineFont;

#
# Outline font renderer — CFF (Compact Font Format) backend.
#
# Parses CFF font programs, interprets Type 2 charstrings to extract
# glyph outlines, and rasterizes them via Draw->fillpoly.
#
# References:
#   Adobe Technical Note #5176 — CFF specification
#   Adobe Technical Note #5177 — Type 2 Charstring Format
#

include "sys.m";
	sys: Sys;

include "draw.m";
	drawm: Draw;
	Display, Image, Path, Rect, Point: import drawm;

include "math.m";
	math: Math;

include "outlinefont.m";

# ---- Internal types ----

# Path segment for glyph outlines (font units)
PathSeg: adt {
	pick {
	Move =>
		x, y: real;
	Line =>
		x, y: real;
	Curve =>
		x1, y1, x2, y2, x3, y3: real;	# cubic Bezier
	Close =>
	}
};

# CFF INDEX data: the items are slices of the font's data, made when
# asked for (a CID font has tens of thousands, and a copy of each
# doubled what the font took)
CffIndex: adt {
	count:	int;
	buf:	array of byte;
	offs:	array of int;	# item i is buf[offs[i]:offs[i+1]]

	item:	fn(x: self ref CffIndex, i: int): array of byte;
};

CffIndex.item(x: self ref CffIndex, i: int): array of byte
{
	if(i < 0 || i >= x.count)
		return nil;
	s := x.offs[i];
	e := x.offs[i+1];
	if(s < 0 || e > len x.buf || s > e)
		return nil;
	return x.buf[s:e];
}

# CFF top-level DICT values
CffTopDict: adt {
	charstrings_off:	int;
	charset_off:		int;
	encoding_off:		int;
	private_size:		int;
	private_off:		int;
	fdarray_off:		int;
	fdselect_off:		int;
	ros:			int;	# 1 if CIDFont
	fontname:		string;
	# Font metrics (font units; defaults per spec)
	ascent:			int;
	descent:		int;
};

# CFF private DICT values
CffPrivateDict: adt {
	subrs_off:		int;	# relative to private dict start
	defaultw:		int;
	nominalw:		int;
};

# Per-glyph outline data
GlyphOutline: adt {
	path:	list of ref PathSeg;
	width:	int;	# advance width in font units
};

# Glyph cache entry: a glyph rasterised through a matrix (the matrix
# to 1/64 px per em, matkey()) at an origin's fraction of a pixel
CacheEntry: adt {
	faceidx:	int;	# face index (different fonts have different GID assignments)
	gid:	int;
	k:	array of int;	# the matrix
	phase:	int;	# x and y quarter pixels, x*4+y
	img:	ref Image;
	width:	int;	# advance width in pixels
	ox, oy:	int;	# offset from draw point to image origin
};

# Internal face data (opaque to consumers)
FaceData: adt {
	cffdata:	array of byte;
	nglyphs:	int;
	upem:		int;
	ascent:		int;
	descent:	int;
	fontname:	string;
	charstrings:	ref CffIndex;
	gsubrs:		ref CffIndex;
	# For non-CID fonts: single private dict + local subrs
	privdict:	ref CffPrivateDict;
	lsubrs:		ref CffIndex;
	# For CID fonts: per-FD private dicts + local subrs
	iscid:		int;
	fdcount:	int;
	fdprivate:	array of ref CffPrivateDict;
	fdlsubrs:	array of ref CffIndex;
	fdselect:	array of byte;	# gid -> fd index
	# CID -> GID mapping (for CID-keyed fonts)
	cidmap:		array of int;	# indexed by CID, value is GID; -1 = unmapped
	# TrueType fields (when isttf != 0)
	isttf:		int;
	ttfdata:	array of byte;
	glyfoff:	int;
	glyflen:	int;
	locaoffs:	array of int;	# per-glyph byte offset into glyf table
	ttfcmap:	array of int;	# charcode → GID
	ttfwidths:	array of int;	# per-glyph advance width (font units)
	kernpairs:	int;		# 'kern' format 0: offset of the sorted pairs in ttfdata
	nkern:	int;		# and how many
	gsub:	ref Gsub;	# glyph substitution, or nil
	gpos:	ref Gsub;	# glyph positioning, or nil (the same shape of table)
	# variations (OpenType 1.9 fvar, avar, gvar): the axes, and for an
	# instance (vary) the normalised coordinates, one per axis
	axes:	array of ref Axis;
	avaroff:	int;
	gvaroff:	int;
	coords:	array of real;	# nil: the default instance
	varwidths:	array of int;	# advances at coords, -1 not yet worked out
	# glyph names: a CFF's charset (SIDs) and String INDEX, or a Type 1's
	# names; and the names hashed, made when first looked up
	sids:	array of int;
	strings:	ref CffIndex;
	names:	array of string;
	namehash:	array of list of (string, int);
	# Type 1: the charstrings, decrypted, by GID, and the subroutines
	t1cs:	array of array of byte;
	t1subrs:	array of array of byte;
	# a format 12 cmap's groups past U+FFFF, sorted: (first, last, its GID)
	cmap32:	array of (int, int, int);
	colr, cpal:	int;	# the COLR and CPAL tables' offsets in ttfdata; 0 for none, -1 not looked for yet
};

Axis: adt {
	tag:	string;
	min, def, max:	real;
};

# What a font may ask for.  Its parts may name one another or overlap, so
# that a few thousand bytes say more than there is memory or time for: a
# glyph of glyphs of glyphs, a subroutine that calls the next a hundred
# times, a thousand lookups that are all one.  Each limit is many times
# what a real font needs.
MAXWORK: con 200000;	# steps and segments in drawing one glyph
MAXOPS: con 100000;	# rules tried in shaping a run of glyphs, and
GLYPHOPS: con 2000;	# this many more for each of them
MAXDELTAS: con 4*1024*1024;	# points moved by a glyph's variations
MAXCODES: con 4*65536;	# characters a cmap's segments give, one over another

# Module state
display: ref Display;
facetab: array of ref FaceData;
nfaces: int;
cachetab: array of list of ref CacheEntry;	# hashed on (face, gid, matrix, phase)
NCACHEHASH: con 1024;
MAXCACHE: con 8192;
MAXCACHEPIX: con 3*1024*1024;	# the glyphs' pixels, together
BIGGLYPH: con 1024*1024;	# pixels: a glyph of more is made only where it shows
ncached: int;
cachepix: int;

init(d: ref Display)
{
	sys = load Sys Sys->PATH;
	drawm = load Draw Draw->PATH;
	math = load Math Math->PATH;
	display = d;
	facetab = array[8] of ref FaceData;
	nfaces = 0;
	cachetab = array[NCACHEHASH] of list of ref CacheEntry;
	ncached = 0;
	cachepix = 0;
}

open(data: array of byte, format: string): (ref Face, string)
{
	if(len data < 4)
		return (nil, "data too small");

	fd: ref FaceData;
	err: string;

	case format {
	"cff" =>
		(fd, err) = parsecff(data);
	"ttf" =>
		(fd, err) = parsettf(data);
	"t1" =>
		(fd, err) = parset1(data);
	* =>
		return (nil, "unsupported format: " + format);
	}
	if(fd == nil)
		return (nil, err);

	# Store face data
	idx := addface(fd);

	face := ref Face(
		fd.nglyphs,
		fd.upem,
		fd.ascent,
		fd.descent,
		fd.fontname,
		fd.iscid
	);
	face.name = fd.fontname + "\t" + string idx;

	return (face, nil);
}

addface(fd: ref FaceData): int
{
	if(nfaces >= len facetab){
		newtab := array[len facetab * 2] of ref FaceData;
		newtab[0:] = facetab;
		facetab = newtab;
	}
	idx := nfaces;
	facetab[idx] = fd;
	nfaces++;
	return idx;
}

getfaceidx(f: ref Face): int
{
	nm := f.name;
	for(i := len nm - 1; i >= 0; i--){
		if(nm[i] == '\t')
			return int nm[i+1:];
	}
	return -1;
}

getfacedata(f: ref Face): ref FaceData
{
	idx := getfaceidx(f);
	if(idx >= 0 && idx < nfaces)
		return facetab[idx];
	return nil;
}

# ---- colour (COLR version 0, CPAL) ----

# the tables found, once, each only if its header is there; the glyphs
# of a font with no COLR are drawn as they are
findcolour(fd: ref FaceData)
{
	if(fd.colr != -1)
		return;
	fd.colr = fd.cpal = 0;
	d := fd.ttfdata;
	if(len d < 12)
		return;
	(co, cp) := (0, 0);
	n := getu16be(d, 4);
	for(i := 0; i < n && 12 + i*16 + 16 <= len d; i++) {
		e := 12 + i*16;
		off := getu32be(d, e + 8);
		if(off <= 0 || off > len d - 14)
			continue;
		case string d[e:e+4] {
		"COLR" =>	co = off;
		"CPAL" =>	cp = off;
		}
	}
	if(co != 0 && cp != 0)
		(fd.colr, fd.cpal) = (co, cp);
}

# whether n bytes at off, from a table at base, are in the file (each
# number the font's own, any of 32 bits)
infile(d: array of byte, base, off, n: int): int
{
	return base >= 0 && off >= 0 && n >= 0 && base <= len d && off <= len d - base && n <= len d - base - off;
}

Face.layers(f: self ref Face, gid: int): array of (int, int)
{
	fd := getfacedata(f);
	if(fd == nil)
		return nil;
	findcolour(fd);
	if(fd.colr <= 0)
		return nil;
	d := fd.ttfdata;
	c := fd.colr;
	nb := getu16be(d, c + 2);
	boff := getu32be(d, c + 4);
	loff := getu32be(d, c + 8);
	nl := getu16be(d, c + 12);
	if(!infile(d, c, boff, nb*6) || !infile(d, c, loff, nl*4))
		return nil;
	# base glyphs, sorted by glyph
	(lo, hi) := (0, nb);
	while(lo < hi) {
		m := (lo + hi) / 2;
		r := c + boff + m*6;
		g := getu16be(d, r);
		if(g < gid)
			lo = m + 1;
		else if(g > gid)
			hi = m;
		else {
			first := getu16be(d, r + 2);
			cnt := getu16be(d, r + 4);
			if(cnt == 0 || first + cnt > nl)
				return nil;
			a := array[cnt] of (int, int);
			for(i := 0; i < cnt; i++) {
				p := c + loff + (first + i)*4;
				a[i] = (getu16be(d, p), getu16be(d, p + 2));
			}
			return a;
		}
	}
	return nil;
}

Face.palettes(f: self ref Face): (array of array of int, array of int)
{
	fd := getfacedata(f);
	if(fd == nil)
		return (nil, nil);
	findcolour(fd);
	if(fd.cpal <= 0)
		return (nil, nil);
	d := fd.ttfdata;
	c := fd.cpal;
	ne := getu16be(d, c + 2);
	np := getu16be(d, c + 4);
	nr := getu16be(d, c + 6);
	roff := getu32be(d, c + 8);
	if(!infile(d, c, 12, np*2) || !infile(d, c, roff, nr*4))
		return (nil, nil);
	pals := array[np] of array of int;
	for(i := 0; i < np; i++) {
		first := getu16be(d, c + 12 + i*2);
		if(first + ne > nr)
			return (nil, nil);
		p := array[ne] of int;
		for(j := 0; j < ne; j++) {
			r := c + roff + (first + j)*4;	# blue, green, red, alpha
			p[j] = int d[r+2] << 24 | int d[r+1] << 16 | int d[r] << 8 | int d[r+3];
		}
		pals[i] = p;
	}
	types: array of int;
	if(getu16be(d, c) >= 1 && infile(d, c, 12 + np*2, 4)) {
		toff := getu32be(d, c + 12 + np*2);
		if(toff != 0 && infile(d, c, toff, np*4)) {
			types = array[np] of int;
			for(i = 0; i < np; i++)
				types[i] = getu32be(d, c + toff + i*4);
		}
	}
	return (pals, types);
}

# ---- variations ----

parsefvar(data: array of byte, off: int): array of ref Axis
{
	if(off == 0 || off + 16 > len data)
		return nil;
	ao := off + getu16be(data, off + 4);
	n := getu16be(data, off + 8);
	sz := getu16be(data, off + 10);
	if(n == 0 || sz < 20 || ao + n*sz > len data)
		return nil;
	a := array[n] of ref Axis;
	for(i := 0; i < n; i++) {
		r := ao + i*sz;
		a[i] = ref Axis(string data[r:r+4], fix1616(data, r+4), fix1616(data, r+8), fix1616(data, r+12));
	}
	return a;
}

fix1616(data: array of byte, off: int): real
{
	v := getu32be(data, off);	# an int is 32 bits: negative values come out negative
	return real v / 65536.0;
}

axes(f: ref Face): list of (string, real, real, real)
{
	fd := getfacedata(f);
	if(fd == nil || fd.axes == nil)
		return nil;
	r: list of (string, real, real, real);
	for(i := len fd.axes - 1; i >= 0; i--)
		r = (fd.axes[i].tag, fd.axes[i].min, fd.axes[i].def, fd.axes[i].max) :: r;
	return r;
}

vary(f: ref Face, values: list of (string, real)): ref Face
{
	fd := getfacedata(f);
	if(fd == nil || fd.axes == nil || fd.gvaroff == 0)
		return f;
	coords := array[len fd.axes] of { * => 0.0 };
	any := 0;
	for(i := 0; i < len fd.axes; i++) {
		ax := fd.axes[i];
		v := ax.def;
		for(l := values; l != nil; l = tl l)
			if((hd l).t0 == ax.tag)
				v = (hd l).t1;
		if(v < ax.min) v = ax.min;
		if(v > ax.max) v = ax.max;
		# normalised (OpenType §avar): -1 at min, 0 at default, 1 at max
		n := 0.0;
		if(v < ax.def && ax.def > ax.min)
			n = (v - ax.def) / (ax.def - ax.min);
		else if(v > ax.def && ax.max > ax.def)
			n = (v - ax.def) / (ax.max - ax.def);
		coords[i] = avarmap(fd, i, n);
		if(coords[i] != 0.0)
			any = 1;
	}
	if(!any)
		return f;
	nf := ref *fd;
	nf.coords = coords;
	nf.varwidths = array[fd.nglyphs] of { * => -1 };
	idx := addface(nf);
	face := ref Face(nf.nglyphs, nf.upem, nf.ascent, nf.descent, nf.fontname, nf.iscid);
	face.name = nf.fontname + "\t" + string idx;
	return face;
}

# avar's piecewise linear map of axis i's normalised value
avarmap(fd: ref FaceData, axis: int, v: real): real
{
	data := fd.ttfdata;
	o := fd.avaroff;
	if(o == 0 || o + 8 > len data)
		return v;
	n := getu16be(data, o + 6);
	if(axis >= n)
		return v;
	p := o + 8;
	for(i := 0; i < axis; i++) {
		if(p + 2 > len data)
			return v;
		p += 2 + 4*getu16be(data, p);
	}
	cnt := getu16be(data, p);
	p += 2;
	if(cnt < 2 || p + 4*cnt > len data)
		return v;
	pf := getf2dot14(data, p);
	pt := getf2dot14(data, p + 2);
	if(v <= pf)
		return pt;
	for(i = 1; i < cnt; i++) {
		f := getf2dot14(data, p + 4*i);
		t := getf2dot14(data, p + 4*i + 2);
		if(v <= f) {
			if(f == pf)
				return t;
			return pt + (t - pt) * (v - pf) / (f - pf);
		}
		pf = f;
		pt = t;
	}
	return pt;
}

# The deltas gvar gives glyph gid's n points and its four phantom
# points (n, n+1: the origin and the advance) at fd.coords, summed over
# the tuples that apply, each scaled; points a tuple leaves out are
# interpolated from those it moves (IUP) along each contour, endpts
# and the outline's (x, y) given; nil, nil when there are none.
glyphdeltas(fd: ref FaceData, gid, n: int, endpts, xs, ys: array of int): (array of real, array of real)
{
	data := fd.ttfdata;
	g := fd.gvaroff;
	if(g == 0 || g + 20 > len data)
		return (nil, nil);
	axiscount := getu16be(data, g + 4);
	nshared := getu16be(data, g + 6);
	sharedoff := g + getu32be(data, g + 8);
	glyphcount := getu16be(data, g + 12);
	flags := getu16be(data, g + 14);
	arrayoff := g + getu32be(data, g + 16);
	if(gid >= glyphcount || axiscount != len fd.coords)
		return (nil, nil);
	o0, o1: int;
	if(flags & 1) {
		o0 = getu32be(data, g + 20 + gid*4);
		o1 = getu32be(data, g + 20 + (gid+1)*4);
	} else {
		o0 = getu16be(data, g + 20 + gid*2) * 2;
		o1 = getu16be(data, g + 20 + (gid+1)*2) * 2;
	}
	if(o1 <= o0)
		return (nil, nil);
	gv := arrayoff + o0;
	if(gv + 4 > len data)
		return (nil, nil);
	tcount := getu16be(data, gv);
	sp := gv + getu16be(data, gv + 2);	# the serialized data
	np := n + 4;
	dx := array[np] of { * => 0.0 };
	dy := array[np] of { * => 0.0 };
	shared: array of int;
	if(tcount & 16r8000)
		(shared, sp) = packedpoints(data, sp);
	h := gv + 4;
	moved := 0;
	room := MAXDELTAS;
	for(t := 0; t < (tcount & 16rFFF); t++) {
		if(h + 4 > len data)
			break;
		size := getu16be(data, h);
		tidx := getu16be(data, h + 2);
		h += 4;
		peak := array[axiscount] of real;
		if(tidx & 16r8000) {
			for(a := 0; a < axiscount; a++)
				peak[a] = getf2dot14(data, h + 2*a);
			h += 2*axiscount;
		} else {
			si := tidx & 16rFFF;
			if(si >= nshared)
				break;
			for(a := 0; a < axiscount; a++)
				peak[a] = getf2dot14(data, sharedoff + (si*axiscount + a)*2);
		}
		istart, iend: array of real;
		if(tidx & 16r4000) {
			istart = array[axiscount] of real;
			iend = array[axiscount] of real;
			for(a := 0; a < axiscount; a++) {
				istart[a] = getf2dot14(data, h + 2*a);
				iend[a] = getf2dot14(data, h + 2*(axiscount + a));
			}
			h += 4*axiscount;
		}
		tdata := sp;
		sp += size;
		sc := tuplescalar(fd.coords, peak, istart, iend);
		if(sc == 0.0)
			continue;
		if((room -= np) < 0)
			break;
		pts := shared;
		p := tdata;
		if(tidx & 16r2000)
			(pts, p) = packedpoints(data, p);
		cnt := np;
		if(pts != nil)
			cnt = len pts;
		ddx, ddy: array of int;
		(ddx, p) = packeddeltas(data, p, cnt);
		(ddy, p) = packeddeltas(data, p, cnt);
		if(pts == nil) {
			for(i := 0; i < np; i++) {
				dx[i] += sc * real ddx[i];
				dy[i] += sc * real ddy[i];
			}
		} else {
			# the points it names; the rest of each contour inferred
			tx := array[np] of { * => 0.0 };
			ty := array[np] of { * => 0.0 };
			touched := array[np] of { * => 0 };
			for(i := 0; i < len pts; i++)
				if(pts[i] < np) {
					tx[pts[i]] = real ddx[i];
					ty[pts[i]] = real ddy[i];
					touched[pts[i]] = 1;
				}
			if(endpts != nil && xs != nil) {
				iup(tx, touched, xs, endpts);
				iup(ty, touched, ys, endpts);
			}
			for(i = 0; i < np; i++) {
				dx[i] += sc * tx[i];
				dy[i] += sc * ty[i];
			}
		}
		moved = 1;
	}
	if(!moved)
		return (nil, nil);
	return (dx, dy);
}

# a tuple's weight at coords (OpenType gvar, "Algorithm for
# calculating scalars")
tuplescalar(coords, peak, istart, iend: array of real): real
{
	s := 1.0;
	for(a := 0; a < len coords; a++) {
		p := peak[a];
		if(p == 0.0)
			continue;
		v := coords[a];
		if(v == 0.0)
			return 0.0;
		if(istart != nil) {
			st := istart[a];
			en := iend[a];
			if(v < st || v > en)
				return 0.0;
			if(v < p) {
				if(p != st)
					s *= (v - st) / (p - st);
			} else if(v > p) {
				if(en != p)
					s *= (en - v) / (en - p);
			}
		} else {
			if(v < 0.0 && p > 0.0 || v > 0.0 && p < 0.0)
				return 0.0;
			if(v < 0.0 && v < p || v > 0.0 && v > p)
				continue;	# beyond the peak: its full weight
			s *= v / p;
		}
	}
	return s;
}

# packed point numbers: nil means every point
packedpoints(data: array of byte, p: int): (array of int, int)
{
	if(p < 0 || p >= len data)
		return (nil, p);
	n := int data[p++];
	if(n == 0)
		return (nil, p);
	if(n & 16r80) {
		if(p >= len data)
			return (nil, p);
		n = (n & 16r7F) << 8 | int data[p++];
	}
	r := array[n] of int;
	last := 0;
	i := 0;
	while(i < n && p < len data) {
		c := int data[p++];
		run := (c & 16r7F) + 1;
		for(k := 0; k < run && i < n; k++) {
			d: int;
			if(c & 16r80) {
				if(p + 2 > len data)
					return (r[0:i], p);
				d = getu16be(data, p);
				p += 2;
			} else {
				if(p >= len data)
					return (r[0:i], p);
				d = int data[p++];
			}
			last += d;
			r[i++] = last;
		}
	}
	return (r[0:i], p);
}

packeddeltas(data: array of byte, p, n: int): (array of int, int)
{
	r := array[n] of { * => 0 };
	if(p < 0)
		return (r, p);
	i := 0;
	while(i < n && p < len data) {
		c := int data[p++];
		run := (c & 16r3F) + 1;
		for(k := 0; k < run && i < n; k++) {
			if(c & 16r80)
				r[i] = 0;
			else if(c & 16r40) {
				if(p + 2 > len data)
					return (r, p);
				r[i] = geti16be(data, p);
				p += 2;
			} else {
				if(p >= len data)
					return (r, p);
				r[i] = geti8(data, p);
				p++;
			}
			i++;
		}
	}
	return (r, p);
}

# Interpolate the deltas of the points a tuple did not name, contour by
# contour, from the named ones either side (gvar, "Inferred deltas for
# un-referenced point numbers")
iup(d: array of real, touched: array of int, c: array of int, endpts: array of int)
{
	start := 0;
	for(ci := 0; ci < len endpts; ci++) {
		end := endpts[ci];
		if(end >= len c)
			break;
		first := -1;
		nt := 0;
		for(i := start; i <= end; i++)
			if(touched[i]) {
				if(first < 0)
					first = i;
				nt++;
			}
		if(nt > 0 && nt < end - start + 1) {
			if(nt == 1) {
				for(i = start; i <= end; i++)
					d[i] = d[first];
			} else {
				# walk from each touched point to the next, round the contour
				p := first;
				for(;;) {
					q := p + 1;
					if(q > end)
						q = start;
					while(!touched[q]) {
						q++;
						if(q > end)
							q = start;
					}
					# the untouched between p and q
					k := p + 1;
					if(k > end)
						k = start;
					while(k != q) {
						d[k] = between(real c[k], real c[p], real c[q], d[p], d[q]);
						k++;
						if(k > end)
							k = start;
					}
					p = q;
					if(p == first)
						break;
				}
			}
		}
		start = end + 1;
	}
}

between(x, x1, x2, d1, d2: real): real
{
	if(x1 == x2) {
		if(d1 == d2)
			return d1;
		return 0.0;
	}
	if(x1 > x2) {
		(x1, x2) = (x2, x1);
		(d1, d2) = (d2, d1);
	}
	if(x <= x1)
		return d1;
	if(x >= x2)
		return d2;
	return d1 + (x - x1) * (d2 - d1) / (x2 - x1);
}

# components in a composite glyph
ncomponents(data: array of byte, off: int): int
{
	pos := off + 10;
	n := 0;
	for(;;) {
		if(pos + 4 > len data)
			break;
		cf := getu16be(data, pos);
		pos += 4;
		if(cf & 16r01)
			pos += 4;
		else
			pos += 2;
		if(cf & 16r08)
			pos += 2;
		else if(cf & 16r40)
			pos += 4;
		else if(cf & 16r80)
			pos += 8;
		n++;
		if(!(cf & 16r20))
			break;
	}
	return n;
}

Face.cidtogid(f: self ref Face, cid: int): int
{
	fd := getfacedata(f);
	if(fd == nil || fd.cidmap == nil)
		return -1;
	if(cid < 0 || cid >= len fd.cidmap)
		return -1;
	return fd.cidmap[cid];
}

# The glyph for a character, or -1 if the font has none (no fallbacks).
Face.lookup(f: self ref Face, charcode: int): int
{
	fd := getfacedata(f);
	if(fd != nil && charcode > 16rFFFF && fd.cmap32 != nil) {
		g := cmap32gid(fd.cmap32, charcode);
		if(g <= 0 || g >= fd.nglyphs)
			return -1;
		return g;
	}
	if(fd == nil || fd.ttfcmap == nil || charcode < 0 || charcode >= len fd.ttfcmap)
		return -1;
	gid := fd.ttfcmap[charcode];
	if(gid <= 0)
		return -1;
	return gid;
}

Face.chartogid(f: self ref Face, charcode: int): int
{
	fd := getfacedata(f);
	if(fd != nil && charcode > 16rFFFF && fd.cmap32 != nil && (g := cmap32gid(fd.cmap32, charcode)) > 0 && g < fd.nglyphs)
		return g;
	if(fd == nil || fd.ttfcmap == nil)
		return charcode;	# CFF: identity mapping
	if(charcode >= 0 && charcode < len fd.ttfcmap){
		gid := fd.ttfcmap[charcode];
		if(gid >= 0)
			return gid;
	}
	# Try symbolic encoding: PDF TrueType subsets often use
	# cmap platform 3, encoding 0 with codes at 0xF000+charcode
	symcode := charcode + 16rF000;
	if(symcode >= 0 && symcode < len fd.ttfcmap){
		gid := fd.ttfcmap[symcode];
		if(gid >= 0)
			return gid;
	}
	return charcode;	# unmapped: identity fallback
}

Face.drawglyph(f: self ref Face, gid: int, size: real,
	dst: ref Image, p: Point, src: ref Image): int
{
	if(display == nil || dst == nil || src == nil)
		return 0;
	fd := getfacedata(f);
	if(fd == nil || gid < 0 || gid >= fd.nglyphs)
		return 0;
	sc := size / real fd.upem;
	ce := glyph(getfaceidx(f), fd, gid, array[] of {sc, 0.0, 0.0, -sc}, 0, 0, visible(dst).subpt(p));
	if(ce == nil)
		return 0;
	if(ce.img != nil)
		paint(dst, ce, p, src);
	return ce.width;
}

Face.drawglyphm(f: self ref Face, gid: int, m: array of real,
	dst: ref Image, x, y: real, src: ref Image)
{
	if(display == nil || dst == nil || src == nil || len m < 4)
		return;
	fd := getfacedata(f);
	if(fd == nil || gid < 0 || gid >= fd.nglyphs)
		return;
	# the origin to a quarter pixel; upright text on a whole row
	ix := int math->floor(x);
	px := int ((x - real ix) * 4.0);	# int of a real rounds: the nearest quarter
	if(px == 4){
		ix++;
		px = 0;
	}
	iy, py: int;
	if(upright(m)){
		iy = int math->floor(y + 0.5);
		py = 0;
	} else {
		iy = int math->floor(y);
		py = int ((y - real iy) * 4.0);
		if(py == 4){
			iy++;
			py = 0;
		}
	}
	ce := glyph(getfaceidx(f), fd, gid, m, px, py, visible(dst).subpt((ix, iy)));
	if(ce != nil && ce.img != nil)
		paint(dst, ce, (ix, iy), src);
}

# where drawing on an image shows
visible(i: ref Image): Rect
{
	(r, ok) := i.r.clip(i.clipr);
	if(!ok)
		return Rect(i.r.min, i.r.min);
	return r;
}

paint(dst: ref Image, ce: ref CacheEntry, p: Point, src: ref Image)
{
	r := ce.img.r;
	dst.gendraw(r.addpt((p.x + ce.ox, p.y + ce.oy)), src, r.min, ce.img, r.min);
}

Face.pathdata(f: self ref Face, gid: int, m: array of real, x, y: real): string
{
	fd := getfacedata(f);
	if(fd == nil || gid < 0 || gid >= fd.nglyphs || (g := getoutline(fd, gid)) == nil)
		return nil;
	r := "";
	for(l := revsegs(g.path); l != nil; l = tl l)
		pick s := hd l {
		Move =>
			r += sys->sprint("M%.6g %.6g", x + m[0]*s.x + m[2]*s.y, y + m[1]*s.x + m[3]*s.y);
		Line =>
			r += sys->sprint("L%.6g %.6g", x + m[0]*s.x + m[2]*s.y, y + m[1]*s.x + m[3]*s.y);
		Curve =>
			r += sys->sprint("C%.6g %.6g %.6g %.6g %.6g %.6g", x + m[0]*s.x1 + m[2]*s.y1, y + m[1]*s.x1 + m[3]*s.y1,
				x + m[0]*s.x2 + m[2]*s.y2, y + m[1]*s.x2 + m[3]*s.y2, x + m[0]*s.x3 + m[2]*s.y3, y + m[1]*s.x3 + m[3]*s.y3);
		Close =>
			r += "Z";
		}
	return r;
}

# not slanted, rotated or mirrored: its tops and bottoms are hinted
upright(m: array of real): int
{
	return m[1] == 0.0 && m[2] == 0.0 && m[0] > 0.0 && m[3] < 0.0;
}

# A glyph through matrix m at an origin px/4, py/4 of a pixel in, from
# the cache or rasterised into it.  One larger than BIGGLYPH is only its
# part in vis, about the origin, and is not kept.
glyph(fidx: int, fd: ref FaceData, gid: int, m: array of real, px, py: int, vis: Rect): ref CacheEntry
{
	k := matkey(m, fd.upem);
	phase := px*4 + py;
	ce := cachelookup(fidx, gid, k, phase);
	if(ce != nil)
		return ce;
	outline := getoutline(fd, gid);
	if(outline == nil)
		return nil;
	# rasterised through the key's matrix, not m: a glyph found in the
	# cache is then the one a miss would make, whatever drew it first
	m = keymat(k, fd.upem);
	advpx := int (real outline.width * m[0] + 0.5);
	gimg: ref Image;
	ox, oy: int;
	whole := 1;
	if(outline.path != nil)
		(gimg, ox, oy, whole) = rasterize(outline.path, m, real px / 4.0, real py / 4.0, upright(m), vis);
	if(!whole)
		return ref CacheEntry(fidx, gid, k, phase, gimg, advpx, ox, oy);
	return cachestore(fidx, gid, k, phase, gimg, advpx, ox, oy);
}

Face.glyphname(f: self ref Face, gid: int): string
{
	fd := getfacedata(f);
	if(fd == nil)
		return nil;
	return fdglyphname(fd, gid);
}

fdglyphname(fd: ref FaceData, gid: int): string
{
	if(gid < 0 || gid >= fd.nglyphs)
		return nil;
	if(fd.names != nil)
		return fd.names[gid];
	if(fd.sids == nil || gid >= len fd.sids)
		return nil;
	return sidname(fd, fd.sids[gid]);
}

sidname(fd: ref FaceData, sid: int): string
{
	if(sid < NCFFSTD)
		return cffstd(sid);
	sid -= NCFFSTD;
	if(fd.strings == nil || sid >= fd.strings.count)
		return nil;
	return string fd.strings.item(sid);
}

Face.namedgid(f: self ref Face, name: string): int
{
	fd := getfacedata(f);
	if(fd == nil)
		return -1;
	return fdnamedgid(fd, name);
}

fdnamedgid(fd: ref FaceData, name: string): int
{
	if(name == nil || (fd.names == nil && fd.sids == nil))
		return -1;
	if(fd.namehash == nil){
		fd.namehash = array[NNAMEHASH] of list of (string, int);
		for(g := fd.nglyphs - 1; g >= 0; g--){
			n := fdglyphname(fd, g);
			if(n != nil){
				h := namehash(n);
				fd.namehash[h] = (n, g) :: fd.namehash[h];
			}
		}
	}
	for(l := fd.namehash[namehash(name)]; l != nil; l = tl l)
		if((hd l).t0 == name)
			return (hd l).t1;
	return -1;
}

NNAMEHASH: con 256;

namehash(s: string): int
{
	h := 0;
	for(i := 0; i < len s; i++)
		h = h*31 + s[i];
	return (h & 16r7FFFFFFF) % NNAMEHASH;
}

# The standard strings, split when first wanted.
stdstrings: array of string;
NCFFSTD: con 391;

cffstd(sid: int): string
{
	if(stdstrings == nil){
		std := array[NCFFSTD] of string;
		s := Cffstrings;
		n := 0;
		for(i := 0; i < len s && n < NCFFSTD; ){
			for(j := i; j < len s && s[j] != ' '; j++)
				;
			std[n++] = s[i:j];
			i = j + 1;
		}
		stdstrings = std;
	}
	if(sid < 0 || sid >= NCFFSTD)
		return nil;
	return stdstrings[sid];
}

Face.close(f: self ref Face)
{
	idx := getfaceidx(f);
	if(idx < 0 || idx >= nfaces)
		return;
	facetab[idx] = nil;
	# its glyphs out of the cache: nothing will draw them again
	if(cachetab == nil)
		return;
	for(h := 0; h < len cachetab; h++){
		keep: list of ref CacheEntry;
		for(l := cachetab[h]; l != nil; l = tl l){
			ce := hd l;
			if(ce.faceidx != idx)
				keep = ce :: keep;
			else {
				ncached--;
				if(ce.img != nil)
					cachepix -= ce.img.r.dx() * ce.img.r.dy();
			}
		}
		cachetab[h] = keep;
	}
}

Face.glyphwidth(f: self ref Face, gid: int, size: real): int
{
	fidx := getfaceidx(f);
	fd := getfacedata(f);
	if(fd == nil)
		return 0;

	if(gid < 0 || gid >= fd.nglyphs)
		return 0;

	if(fidx < 0)
		return 0;

	(ok, w) := unitswidth(fd, gid);
	if(!ok)
		return 0;
	scale := size / real fd.upem;
	return int (real w * scale + 0.5);
}

# A glyph's advance in font units, (0, 0) for one with no outline.
# TrueType's come from hmtx; the rest from the glyph's outline, worked
# out once a glyph and kept (fd.varwidths, made at the first): a CFF
# face's was its charstring run again each time it was asked, a million
# times for a line of a million letters painted, which held a page for
# good (page-fuzz 802932).
unitswidth(fd: ref FaceData, gid: int): (int, int)
{
	if(fd.isttf && fd.ttfwidths != nil && fd.coords == nil)
		return (1, fd.ttfwidths[gid]);
	if(fd.varwidths == nil)
		fd.varwidths = array[fd.nglyphs] of { * => -1 };
	if((w := fd.varwidths[gid]) >= 0)
		return (1, w);
	outline := getoutline(fd, gid);
	if(outline == nil)
		return (0, 0);
	fd.varwidths[gid] = outline.width;
	return (1, outline.width);
}

# Advance width in pixels, unrounded, for laying out text.  TrueType
# widths come straight from hmtx; CFF ones from the glyph's charstring.
Face.advance(f: self ref Face, gid: int, size: real): real
{
	fd := getfacedata(f);
	if(fd == nil || gid < 0 || gid >= fd.nglyphs)
		return 0.0;
	(ok, w) := unitswidth(fd, gid);
	if(!ok)
		return 0.0;
	return real w * size / real fd.upem;
}

Face.vadvance(f: self ref Face, gid: int, size: real): real
{
	fd := getfacedata(f);
	if(fd == nil || fd.ttfdata == nil || gid < 0 || gid >= fd.nglyphs || fd.upem <= 0)
		return -1.0;
	d := fd.ttfdata;
	vh := sfnttable(d, "vhea");
	vm := sfnttable(d, "vmtx");
	if(vh <= 0 || vm <= 0 || vh + 36 > len d)
		return -1.0;
	n := getu16be(d, vh + 34);	# numOfLongVerMetrics: the last advance goes on for the rest
	if(n <= 0)
		return -1.0;
	i := gid;
	if(i >= n)
		i = n - 1;
	if(vm + i*4 + 2 > len d)
		return -1.0;
	return real getu16be(d, vm + i*4) * size / real fd.upem;
}

Face.vorigin(f: self ref Face, gid: int, size: real): real
{
	fd := getfacedata(f);
	if(fd == nil || fd.ttfdata == nil || gid < 0 || gid >= fd.nglyphs || fd.upem <= 0)
		return -1.0;
	d := fd.ttfdata;
	k := size / real fd.upem;
	if((vo := sfnttable(d, "VORG")) > 0 && vo + 8 <= len d) {
		(lo, hi) := (0, getu16be(d, vo + 6));
		while(lo < hi) {
			m := (lo + hi) / 2;
			r := vo + 8 + 4*m;
			if(r + 4 > len d)
				break;
			x := getu16be(d, r);
			if(x == gid)
				return real geti16be(d, r + 2) * k;
			if(x < gid)
				lo = m + 1;
			else
				hi = m;
		}
		return real geti16be(d, vo + 4) * k;
	}
	vh := sfnttable(d, "vhea");
	vm := sfnttable(d, "vmtx");
	if(!fd.isttf || vh <= 0 || vm <= 0 || vh + 36 > len d)
		return -1.0;
	n := getu16be(d, vh + 34);
	if(n <= 0)
		return -1.0;
	o := vm + gid*4 + 2;
	if(gid >= n)
		o = vm + n*4 + (gid - n)*2;
	if(o + 2 > len d)
		return -1.0;
	return real (geti16be(d, o) + f.ymax(gid)) * k;
}

Face.ymax(f: self ref Face, gid: int): int
{
	fd := getfacedata(f);
	if(fd == nil || !fd.isttf || gid < 0 || gid >= fd.nglyphs ||
	   fd.locaoffs == nil || gid + 1 >= len fd.locaoffs)
		return 0;
	off := fd.glyfoff + fd.locaoffs[gid];
	if(off < 0 || off >= fd.glyfoff + fd.locaoffs[gid+1] || off + 10 > len fd.ttfdata)
		return 0;
	return geti16be(fd.ttfdata, off + 8);
}

Face.xmetrics(f: self ref Face): (int, int)
{
	fd := getfacedata(f);
	if(fd == nil || !fd.isttf)
		return (0, 0);
	d := fd.ttfdata;
	avg := 0;
	bbox := 0;
	if((o := sfnttable(d, "OS/2")) > 0 && o + 4 <= len d)
		avg = geti16be(d, o + 2);
	if((h := sfnttable(d, "head")) > 0 && h + 44 <= len d)
		bbox = geti16be(d, h + 40) - geti16be(d, h + 36);
	return (avg, bbox);
}

Face.underline(f: self ref Face): (int, int)
{
	fd := getfacedata(f);
	if(fd == nil || fd.ttfdata == nil)
		return (0, 0);
	d := fd.ttfdata;
	p := sfnttable(d, "post");
	if(p <= 0 || p + 12 > len d)
		return (0, 0);
	return (int (real -geti16be(d, p + 8) - mvar(fd, "undo")), int (real geti16be(d, p + 10) + mvar(fd, "unds")));
}

Face.emascent(f: self ref Face): real
{
	fd := getfacedata(f);
	if(fd == nil || fd.ttfdata == nil)
		return 0.0;
	d := fd.ttfdata;
	(a, b) := (0, 0);
	o := sfnttable(d, "OS/2");
	if(o > 0 && o + 72 <= len d)
		(a, b) = (geti16be(d, o + 68), below(geti16be(d, o + 70)));
	if(a <= 0 || a - b <= 0) {
		o = sfnttable(d, "hhea");
		if(o <= 0 || o + 8 > len d)
			return 0.0;
		(a, b) = (geti16be(d, o + 4), below(geti16be(d, o + 6)));
		if(a <= 0 || a - b <= 0)
			return 0.0;
	}
	return real a / real (a - b);
}

# how much a font-wide number differs at fd.coords from the default
# instance's (MVAR), by its tag
mvar(fd: ref FaceData, tag: string): real
{
	d := fd.ttfdata;
	p := 0;
	if(fd.coords == nil || (p = sfnttable(d, "MVAR")) <= 0 || p + 12 > len d)
		return 0.0;
	(size, n, st) := (getu16be(d, p + 6), getu16be(d, p + 8), getu16be(d, p + 10));
	if(st == 0)
		return 0.0;
	for(i := 0; i < n; i++) {
		q := p + 12 + i*size;
		if(q + 8 > len d)
			return 0.0;
		if(string d[q:q+4] == tag)
			return itemdelta(d, p + st, getu16be(d, q + 4), getu16be(d, q + 6), fd.coords);
	}
	return 0.0;
}

# one delta of an item variation store
itemdelta(d: array of byte, p, outer, inner: int, coords: array of real): real
{
	if(p + 8 > len d || outer >= getu16be(d, p + 6) || p + 8 + 4*outer + 4 > len d)
		return 0.0;
	rl := p + getu32be(d, p + 2);
	v := p + getu32be(d, p + 8 + 4*outer);
	if(rl < 0 || v < 0 || rl + 4 > len d || v + 6 > len d)
		return 0.0;
	(items, words, nr) := (getu16be(d, v), getu16be(d, v + 2), getu16be(d, v + 4));
	long := words & 16r8000;
	words &= 16r7fff;
	na := getu16be(d, rl);
	(w, b) := (2, 1);
	if(long)
		(w, b) = (4, 2);
	if(inner >= items || words > nr || na != len coords)
		return 0.0;
	q := v + 6 + 2*nr + inner * (words*w + (nr - words)*b);
	if(q < 0 || q + words*w + (nr - words)*b > len d)
		return 0.0;
	r := 0.0;
	for(i := 0; i < nr; i++) {
		x := 0;
		z := b;
		if(i < words)
			z = w;
		case z {
		1 =>	x = (int d[q] << 24) >> 24;
		2 =>	x = geti16be(d, q);
		4 =>	x = getu32be(d, q);
		}
		q += z;
		rg := rl + 4 + 6*na*getu16be(d, v + 6 + 2*i);
		if(rg + 6*na > len d)
			return 0.0;
		(pk, is, ie) := (array[na] of real, array[na] of real, array[na] of real);
		for(a := 0; a < na; a++) {
			is[a] = real geti16be(d, rg + 6*a) / 16384.0;
			pk[a] = real geti16be(d, rg + 6*a + 2) / 16384.0;
			ie[a] = real geti16be(d, rg + 6*a + 4) / 16384.0;
		}
		r += real x * tuplescalar(coords, pk, is, ie);
	}
	return r;
}

# how far a glyph's outline goes up and down, in font units: (found, top, bottom)
Face.yink(f: self ref Face, gid: int): (int, int, int)
{
	fd := getfacedata(f);
	if(fd == nil || (g := getoutline(fd, gid)) == nil || g.path == nil)
		return (0, 0, 0);
	lo := 1e30;
	hi := -1e30;
	(y, sy) := (0.0, 0.0);
	for(l := revsegs(g.path); l != nil; l = tl l) {
		pick s := hd l {
		Move =>
			y = sy = s.y;
			continue;
		Curve =>
			for(i := 1; i < 16; i++) {
				t := real i / 16.0;
				u := 1.0 - t;
				v := u*u*u*y + 3.0*u*u*t*s.y1 + 3.0*u*t*t*s.y2 + t*t*t*s.y3;
				if(v < lo)
					lo = v;
				if(v > hi)
					hi = v;
			}
		}
		if(y < lo)
			lo = y;
		if(y > hi)
			hi = y;
		pick s := hd l {
		Line =>	y = s.y;
		Curve =>	y = s.y3;
		Close =>	y = sy;
		}
		if(y < lo)
			lo = y;
		if(y > hi)
			hi = y;
	}
	if(hi < lo)
		return (0, 0, 0);
	return (1, int hi, int lo);
}

# a table of the font's file, by its tag
Face.table(f: self ref Face, tag: string): array of byte
{
	fd := getfacedata(f);
	if(fd == nil)
		return nil;
	d := fd.ttfdata;
	if(d != nil)
		;
	else if(fd.gsub != nil)
		d = fd.gsub.data;
	else if(fd.gpos != nil)
		d = fd.gpos.data;
	if(len d < 12)
		return nil;
	n := getu16be(d, 4);
	for(i := 0; i < n && 12 + i*16 + 16 <= len d; i++) {
		e := 12 + i*16;
		if(string d[e:e+4] == tag) {
			o := getu32be(d, e + 8);
			sz := getu32be(d, e + 12);
			if(o < 0 || sz < 0 || o > len d || sz > len d - o)
				return nil;
			return d[o:o+sz];
		}
	}
	return nil;
}

# what a glyph has in a band, for an underline to skip (Text Decoration
# 4 §5.1): the outline's edges, curves as a few lines each, cut to it
Face.ink(f: self ref Face, gid: int, y0, y1: real): (int, real, real)
{
	fd := getfacedata(f);
	if(fd == nil || (g := getoutline(fd, gid)) == nil)
		return (0, 0.0, 0.0);
	any := 0;
	lo := 1e30;
	hi := -1e30;
	(x, y, sx, sy) := (0.0, 0.0, 0.0, 0.0);
	for(l := revsegs(g.path); l != nil; l = tl l) {
		n := 1;
		pick s := hd l {
		Move =>
			(x, y, sx, sy) = (s.x, s.y, s.x, s.y);
			continue;
		Curve =>
			n = 8;
		}
		(px, py) := (x, y);
		for(i := 1; i <= n; i++) {
			(ax, ay) := (px, py);
			pick s := hd l {
			Line =>
				(px, py) = (s.x, s.y);
			Curve =>
				t := real i / real n;
				u := 1.0 - t;
				(a, b, c, d) := (u*u*u, 3.0*u*u*t, 3.0*u*t*t, t*t*t);
				px = a*x + b*s.x1 + c*s.x2 + d*s.x3;
				py = a*y + b*s.y1 + c*s.y2 + d*s.y3;
			Close =>
				(px, py) = (sx, sy);
			}
			(bx, by) := (px, py);
			if(ay > by)
				(ax, ay, bx, by) = (bx, by, ax, ay);
			if(by <= y0 || ay >= y1)
				continue;
			if(ay < y0)
				(ax, ay) = (ax + (bx - ax)*(y0 - ay)/(by - ay), y0);
			if(by > y1)
				(bx, by) = (ax + (bx - ax)*(y1 - ay)/(by - ay), y1);
			any = 1;
			if(ax > bx)
				(ax, bx) = (bx, ax);
			if(ax < lo)
				lo = ax;
			if(bx > hi)
				hi = bx;
		}
		(x, y) = (px, py);
	}
	return (any, lo, hi);
}

Face.linegap(f: self ref Face): int
{
	fd := getfacedata(f);
	if(fd == nil || fd.ttfdata == nil)
		return 0;
	h := sfnttable(fd.ttfdata, "hhea");
	if(h <= 0 || h + 10 > len fd.ttfdata)
		return 0;
	(nil, nil, g) := linemetrics(fd.ttfdata, h);
	return g;
}

# a font's ascent, descent (below the baseline, negative) and line gap:
# hhea's, or OS/2's typographic ones where its USE_TYPO_METRICS bit asks
# for them or hhea has none, then the Windows ones (as FreeType and Skia
# have them)
linemetrics(d: array of byte, hhea: int): (int, int, int)
{
	a := geti16be(d, hhea + 4);
	b := below(geti16be(d, hhea + 6));	# (given above the baseline in some fonts, by a wrong sign: Revalia's, line-height-204)
	g := 0;
	if(hhea + 10 <= len d)
		g = geti16be(d, hhea + 8);
	o := sfnttable(d, "OS/2");
	if(o > 0 && o + 78 <= len d && getu16be(d, o) != 16rFFFF) {
		typo := getu16be(d, o + 62) & (1<<7);
		if(typo || a == 0 && b == 0) {
			(ta, tb, tg) := (geti16be(d, o + 68), below(geti16be(d, o + 70)), geti16be(d, o + 72));
			if(typo || ta != 0 || tb != 0)
				(a, b, g) = (ta, tb, tg);
			else
				(a, b, g) = (getu16be(d, o + 74), -getu16be(d, o + 76), 0);
		}
	}
	if(g < 0)
		g = 0;
	return (a, b, g);
}

Face.sxheight(f: self ref Face): int
{
	fd := getfacedata(f);
	if(fd == nil || fd.ttfdata == nil)
		return 0;
	d := fd.ttfdata;
	if((o := sfnttable(d, "OS/2")) > 0 && o + 88 <= len d && getu16be(d, o) >= 2)
		return geti16be(d, o + 86);
	return 0;
}

Face.scapheight(f: self ref Face): int
{
	fd := getfacedata(f);
	if(fd == nil || fd.ttfdata == nil)
		return 0;
	d := fd.ttfdata;
	if((o := sfnttable(d, "OS/2")) > 0 && o + 90 <= len d && getu16be(d, o) >= 2)
		return geti16be(d, o + 88);
	return 0;
}

# the offset of an sfnt table, 0 if the font has none
sfnttable(d: array of byte, tag: string): int
{
	if(len d < 12)
		return 0;
	n := getu16be(d, 4);
	for(i := 0; i < n && 12 + i*16 + 16 <= len d; i++) {
		e := 12 + i*16;
		if(string d[e:e+4] == tag)
			return getu32be(d, e + 8);
	}
	return 0;
}

Face.kern(f: self ref Face, left, right: int): int
{
	fd := getfacedata(f);
	if(fd == nil || left < 0 || right < 0)
		return 0;
	if(fd.nkern == 0) {
		if(fd.gpos != nil)
			return gposkern(fd, left, right);
		return 0;
	}
	key := (left << 16) | right;
	d := fd.ttfdata;
	lo := 0;
	hi := fd.nkern - 1;
	while(lo <= hi) {
		m := (lo + hi) / 2;
		o := fd.kernpairs + m*6;
		k := (getu16be(d, o) << 16) | getu16be(d, o + 2);
		if(k == key)
			return geti16be(d, o + 4);
		if(k < key)
			lo = m + 1;
		else
			hi = m - 1;
	}
	return 0;
}

# GPOS pair adjustment (lookup type 2): the advance change of left
# before right, from the kern feature's lookups
gposkern(fd: ref FaceData, left, right: int): int
{
	g := fd.gpos;
	data := g.data;
	g.start(1);
	for(ll := featurelookups(g, "kern"); ll != nil; ll = tl ll) {
		lk := g.lookups[hd ll];
		if(lk.kind != 2)
			continue;
		for(j := 0; j < len lk.subs && g.more(); j++) {
			so := lk.subs[j];
			if(so + 10 > len data)
				continue;
			fmt := getu16be(data, so);
			ci := coverage(data, so + getu16be(data, so + 2), left);
			if(ci < 0)
				continue;
			vf1 := getu16be(data, so + 4);
			vf2 := getu16be(data, so + 6);
			n1 := bits(vf1);
			n2 := bits(vf2);
			if(!(vf1 & 4))	# no horizontal advance in this subtable
				continue;
			adv := 2 * bits(vf1 & 3);	# XPlacement, YPlacement come before XAdvance
			if(fmt == 1) {
				nsets := getu16be(data, so + 8);
				if(ci >= nsets || so + 10 + ci*2 + 2 > len data)
					continue;
				ps := so + getu16be(data, so + 10 + ci*2);
				if(ps + 2 > len data)
					continue;
				npairs := getu16be(data, ps);
				rec := 2 + 2*(n1 + n2);
				lo := 0;
				hi := npairs - 1;
				while(lo <= hi) {	# sorted by second glyph
					m := (lo + hi) / 2;
					r := ps + 2 + m*rec;
					if(r + rec > len data)
						break;
					gid := getu16be(data, r);
					if(gid == right)
						return geti16be(data, r + 2 + adv);
					if(gid < right)
						lo = m + 1;
					else
						hi = m - 1;
				}
			} else if(fmt == 2 && so + 16 <= len data) {
				c1 := classof(data, so + getu16be(data, so + 8), left);
				c2 := classof(data, so + getu16be(data, so + 10), right);
				n1c := getu16be(data, so + 12);
				n2c := getu16be(data, so + 14);
				if(c1 < 0 || c2 < 0 || c1 >= n1c || c2 >= n2c)
					continue;
				rec := 2*(n1 + n2);
				r := so + 16 + (c1*n2c + c2)*rec;
				if(r + rec <= len data)
					return geti16be(data, r + adv);
			}
		}
	}
	return 0;
}

Face.adjust(f: self ref Face, feat: string, gid: int): (int, int, int, int, int)
{
	none := (0, 0, 0, 0, 0);
	fd := getfacedata(f);
	if(fd == nil || fd.gpos == nil || gid < 0)
		return none;
	g := fd.gpos;
	data := g.data;
	g.start(1);
	for(ll := featurelookups(g, feat); ll != nil; ll = tl ll) {
		lk := g.lookups[hd ll];
		if(lk.kind != 1)
			continue;
		for(j := 0; j < len lk.subs && g.more(); j++) {
			so := lk.subs[j];
			if(so + 6 > len data)
				continue;
			fmt := getu16be(data, so);
			ci := coverage(data, so + getu16be(data, so + 2), gid);
			if(ci < 0 || fmt != 1 && fmt != 2)
				continue;
			vf := getu16be(data, so + 4);
			o := so + 6;
			if(fmt == 2) {
				if(o + 2 > len data || ci >= getu16be(data, o))
					continue;
				o += 2 + ci * 2 * bits(vf);
			}
			v := array[4] of {* => 0};
			for(k := 0; k < 4; k++)
				if(vf & (1 << k)) {
					if(o + 2 > len data)
						return none;
					v[k] = geti16be(data, o);
					o += 2;
				}
			return (1, v[0], v[1], v[2], v[3]);
		}
	}
	return none;
}

bits(v: int): int
{
	n := 0;
	for(; v != 0; v >>= 1)
		n += v & 1;
	return n;
}

# the class of gid in a class definition table, 0 if not listed, -1 if the table is bad
classof(data: array of byte, off, gid: int): int
{
	if(off + 4 > len data)
		return -1;
	fmt := getu16be(data, off);
	if(fmt == 1) {
		start := getu16be(data, off + 2);
		n := getu16be(data, off + 4);
		if(gid < start || gid >= start + n || off + 6 + n*2 > len data)
			return 0;
		return getu16be(data, off + 6 + (gid - start)*2);
	}
	if(fmt == 2) {
		n := getu16be(data, off + 2);
		if(off + 4 + n*6 > len data)
			return -1;
		if((r := range(data, off + 4, n, gid)) >= 0)
			return getu16be(data, r + 4);
		return 0;
	}
	return -1;
}

# an anchor table's point
anchor(data: array of byte, off: int): (int, int)
{
	if(off + 6 > len data)
		return (0, 0);
	return (geti16be(data, off + 2), geti16be(data, off + 4));
}

Face.markanchor(f: self ref Face, base, mark: int): (int, int, int)
{
	fd := getfacedata(f);
	if(fd == nil || fd.gpos == nil)
		return (0, 0, 0);
	g := fd.gpos;
	data := g.data;
	g.start(1);
	for(ll := featurelookups(g, "mark"); ll != nil; ll = tl ll) {
		lk := g.lookups[hd ll];
		if(lk.kind != 4)
			continue;
		for(j := 0; j < len lk.subs && g.more(); j++) {
			so := lk.subs[j];
			if(so + 12 > len data || getu16be(data, so) != 1)
				continue;
			mi := coverage(data, so + getu16be(data, so + 2), mark);
			bi := coverage(data, so + getu16be(data, so + 4), base);
			if(mi < 0 || bi < 0)
				continue;
			nclass := getu16be(data, so + 6);
			ma := so + getu16be(data, so + 8);
			ba := so + getu16be(data, so + 10);
			if(ma + 2 + mi*4 + 4 > len data || ba + 2 > len data)
				continue;
			if(mi >= getu16be(data, ma))
				continue;
			cls := getu16be(data, ma + 2 + mi*4);
			mao := getu16be(data, ma + 4 + mi*4);
			if(cls >= nclass || bi >= getu16be(data, ba))
				continue;
			r := ba + 2 + (bi*nclass + cls)*2;
			if(r + 2 > len data)
				continue;
			bao := getu16be(data, r);
			if(bao == 0)
				continue;
			(bx, by) := anchor(data, ba + bao);
			(mx, my) := anchor(data, ma + mao);
			return (1, bx - mx, by - my);
		}
	}
	return (0, 0, 0);
}

# ---- GSUB: glyph substitution (OpenType Layout) ----

Gsub: adt {
	data:	array of byte;
	lookups:	array of ref Lookup;
	features:	list of (string, ref Names);	# tag, lookup indices
	ftags:	array of string;	# the feature list, by index
	flk:	array of ref Names;	# each feature's lookups
	lists:	ref Lists;
	fdef:	array of int;	# 1: in a script's default language system (all, if the font has no scripts)
	plans:	list of ref Plan;	# substitute()'s, by its key
	off:	int;		# the table
	langs:	list of (string, array of int);	# fdef for a script and language system named, by the two tags
	gclass:	int;		# GDEF's glyph classes (1 base, 2 ligature, 3 mark, 4 component), or 0
	mattach:	int;		# its mark attachment classes, or 0
	msets:	int;		# its mark glyph sets, or 0
	fvar:	int;		# its FeatureVariations (GSUB 1.1), or 0
	named:	list of (string, list of int);	# featurelookups()'s, by feature
	ops:	int;		# what is left of MAXOPS

	start:	fn(g: self ref Gsub, n: int);	# n glyphs to be looked at
	more:	fn(g: self ref Gsub): int;	# one more rule: 0, that is enough
};

Gsub.start(g: self ref Gsub, n: int)
{
	g.ops = MAXOPS + n*GLYPHOPS;
}

Gsub.more(g: self ref Gsub): int
{
	return g.ops-- > 0;
}

# The lookups a set of features applies, in lookup order, with each
# one's value (an alternate's number)
Plan: adt {
	key:	string;
	script, lang:	string;
	vkey:	string;	# the FeatureVariations record taken, or ""
	lk:	array of int;
	val:	array of int;
};

Lookup: adt {
	kind:	int;		# 1 single, 4 ligature, 0 other (not applied)
	subs:	array of int;	# subtable offsets, extension lookups resolved
	flag:	int;		# the lookup flag: which glyphs a context looks past
	mset:	int;		# its mark filtering set, with flag 16r10
};

# GSUB and GPOS share a layout: a feature list naming lookups, each
# of subtables; ext is the lookup type that wraps another (7, 9)
#
# What the table says is read once: up to 65535 features or lookups,
# each naming a list of up to 65535 entries, may all name the same
# list, and each was a copy of its own (a 139K font named one list of
# 1550 lookups 35000 times: 440MB, and the heap was full, page-fuzz
# 977997).  A list at an offset already read is that list (fonts do
# share feature tables between scripts), and the lists at other offsets
# hold no more entries together than the table has room for, one in
# two bytes; past that a list is read as none.
# A list many features name is also walked once for them all, by its id.
Lists: adt {
	at:	array of list of (int, ref Lookup, ref Names);
	left:	int;	# entries the lists may still hold
	n:	int;	# ids given
};

Names: adt {
	id:	int;
	a:	array of int;
};

newlists(data: array of byte): ref Lists
{
	return ref Lists(array[256] of list of (int, ref Lookup, ref Names), len data / 2 + 1024, 0);
}

# the list of n 16-bit numbers at o, read once
u16list(c: ref Lists, data: array of byte, o, n: int): ref Names
{
	for(l := c.at[o & 255]; l != nil; l = tl l) {
		(lo, nil, nm) := hd l;
		if(lo == o && nm != nil)
			return nm;
	}
	if(n > c.left)
		n = 0;
	c.left -= n;
	a := array[n] of int;
	for(j := 0; j < n; j++)
		a[j] = getu16be(data, o + j*2);
	nm := ref Names(c.n++, a);
	c.at[o & 255] = (o, nil, nm) :: c.at[o & 255];
	return nm;
}

# the lookup at lo, read once
lookupat(c: ref Lists, data: array of byte, lo, ext: int): ref Lookup
{
	for(l := c.at[lo & 255]; l != nil; l = tl l) {
		(o, lk, nil) := hd l;
		if(o == lo && lk != nil)
			return lk;
	}
	kind := getu16be(data, lo);
	flag := getu16be(data, lo + 2);
	ns := getu16be(data, lo + 4);
	if(lo + 6 + ns*2 > len data || ns > c.left)
		ns = 0;
	c.left -= ns;
	mset := 0;
	if(flag & 16r10 && lo + 6 + ns*2 + 2 <= len data)
		mset = getu16be(data, lo + 6 + ns*2);
	subs := array[ns] of int;
	for(j := 0; j < ns; j++) {
		so := lo + getu16be(data, lo + 6 + j*2);
		if(kind == ext && so + 8 <= len data)
			subs[j] = so + getu32be(data, so + 4);	# an extension: the subtable is elsewhere
		else
			subs[j] = so;
	}
	if(kind == ext && ns > 0) {
		so := lo + getu16be(data, lo + 6);
		if(so + 4 <= len data)
			kind = getu16be(data, so + 2);
	}
	lk := ref Lookup(kind, subs, flag, mset);
	c.at[lo & 255] = (lo, lk, nil) :: c.at[lo & 255];
	return lk;
}

parsegsub(data: array of byte, off, ext: int): ref Gsub
{
	if(off <= 0 || off + 10 > len data)
		return nil;
	flist := off + getu16be(data, off + 6);
	llist := off + getu16be(data, off + 8);
	if(flist + 2 > len data || llist + 2 > len data)
		return nil;
	nl := getu16be(data, llist);
	if(llist + 2 + nl*2 > len data)
		return nil;
	c := newlists(data);
	none := ref Lookup(0, nil, 0, 0);
	lookups := array[nl] of ref Lookup;
	for(i := 0; i < nl; i++) {
		lo := llist + getu16be(data, llist + 2 + i*2);
		if(lo + 6 > len data)
			lookups[i] = none;
		else
			lookups[i] = lookupat(c, data, lo, ext);
	}
	nf := getu16be(data, flist);
	ftags := array[nf] of string;
	flk := array[nf] of ref Names;
	feats: list of (string, ref Names);
	for(i = 0; i < nf && flist + 2 + i*6 + 6 <= len data; i++) {
		e := flist + 2 + i*6;
		ftags[i] = string data[e:e+4];
		fo := flist + getu16be(data, e + 4);
		if(fo + 4 > len data)
			continue;
		cnt := getu16be(data, fo + 2);
		if(fo + 4 + cnt*2 > len data)
			continue;
		li := u16list(c, data, fo + 4, cnt);
		flk[i] = li;
		feats = (ftags[i], li) :: feats;
	}
	(gc, ma, ms) := (0, 0, 0);
	if((gd := sfnttable(data, "GDEF")) > 0 && gd + 12 <= len data) {
		if((o := getu16be(data, gd + 4)) != 0)
			gc = gd + o;
		if((o = getu16be(data, gd + 10)) != 0)
			ma = gd + o;
		if(getu16be(data, gd + 2) >= 2 && gd + 14 <= len data && (o = getu16be(data, gd + 12)) != 0)
			ms = gd + o;
	}
	fv := 0;
	if(getu16be(data, off + 2) >= 1 && off + 14 <= len data && (o := getu32be(data, off + 10)) > 0 && off + o + 8 <= len data)
		fv = off + o;
	return ref Gsub(data, lookups, feats, ftags, flk, c, langfeats(data, off, nf, nil, nil), nil, off, nil, gc, ma, ms, fv, nil, 0);
}


# Which features a script's default language system names (or
# requires): those a run of text takes when its language is not known.
# A feature only a language names (locl for Serbian, Romanian) is not
# one.  The script is the run's (an OpenType tag, "latn ", nil for
# none known), else DFLT, else latn (as HarfBuzz falls back), else
# every script; lang (a language system tag, "TRK ") chooses that
# language's system where the script has one.  With no scripts at all,
# every feature.
langfeats(data: array of byte, off, nf: int, script, lang: string): array of int
{
	d := array[nf] of {* => 0};
	sl := off + getu16be(data, off + 4);
	any := 0;
	if(getu16be(data, off + 4) != 0 && sl + 2 <= len data) {
		ns := getu16be(data, sl);
		# the script to take, by its record
		sel := -1;
		for(w := 0; w < 3 && sel < 0; w++) {
			want := script;
			case w {
			1 =>	want = "DFLT";
			2 =>	want = "latn";
			}
			if(want == nil)
				continue;
			for(i := 0; i < ns && sl + 2 + i*6 + 6 <= len data; i++)
				if(string data[sl+2+i*6:sl+2+i*6+4] == want) {
					sel = i;
					break;
				}
		}
		for(i := 0; i < ns && sl + 2 + i*6 + 6 <= len data; i++) {
			if(sel >= 0 && i != sel)
				continue;
			so := sl + getu16be(data, sl + 2 + i*6 + 4);
			if(so + 4 > len data)
				continue;
			lso := getu16be(data, so);
			if(lang != nil) {
				nls := getu16be(data, so + 2);
				for(k := 0; k < nls && so + 4 + k*6 + 6 <= len data; k++)
					if(string data[so+4+k*6:so+4+k*6+4] == lang) {
						lso = getu16be(data, so + 4 + k*6 + 4);
						break;
					}
			}
			if(lso == 0)
				continue;
			ls := so + lso;
			if(ls + 6 > len data)
				continue;
			any = 1;
			req := getu16be(data, ls + 2);
			if(req < nf)
				d[req] = 1;
			n := getu16be(data, ls + 4);
			for(j := 0; j < n && ls + 6 + j*2 + 2 <= len data; j++)
				if((fi := getu16be(data, ls + 6 + j*2)) < nf)
					d[fi] = 1;
		}
	}
	if(!any)
		for(i := 0; i < nf; i++)
			d[i] = 1;
	return d;
}

# the record of the n at off, each (first glyph, last glyph, value) and
# in order of glyph, that has gid, or -1
range(data: array of byte, off, n, gid: int): int
{
	lo := 0;
	hi := n - 1;
	while(lo <= hi) {
		m := (lo + hi) / 2;
		r := off + m*6;
		if(gid < getu16be(data, r))
			hi = m - 1;
		else if(gid > getu16be(data, r + 2))
			lo = m + 1;
		else
			return r;
	}
	return -1;
}

# the coverage index of gid in the coverage table at off, or -1
coverage(data: array of byte, off, gid: int): int
{
	if(off + 4 > len data)
		return -1;
	fmt := getu16be(data, off);
	n := getu16be(data, off + 2);
	if(fmt == 1) {
		if(off + 4 + n*2 > len data)
			return -1;
		lo := 0;
		hi := n - 1;
		while(lo <= hi) {
			m := (lo + hi) / 2;
			g := getu16be(data, off + 4 + m*2);
			if(g == gid)
				return m;
			if(g < gid)
				lo = m + 1;
			else
				hi = m - 1;
		}
		return -1;
	}
	if(fmt == 2) {
		if(off + 4 + n*6 > len data)
			return -1;
		if((r := range(data, off + 4, n, gid)) >= 0)
			return getu16be(data, r + 4) + gid - getu16be(data, r);
	}
	return -1;
}

# the lookups a feature names, in index order, without repeats; an
# index the font gives past its lookup list names none
featurelookups(g: ref Gsub, feat: string): list of int
{
	for(nl := g.named; nl != nil; nl = tl nl)
		if((hd nl).t0 == feat)
			return (hd nl).t1;
	on := array[len g.lookups] of {* => 0};
	done := array[g.lists.n] of {* => byte 0};
	for(l := g.features; l != nil; l = tl l) {
		(tag, nm) := hd l;
		if(tag != feat || done[nm.id] != byte 0)
			continue;
		done[nm.id] = byte 1;
		li := nm.a;
		for(i := 0; i < len li; i++)
			if(li[i] >= 0 && li[i] < len on)
				on[li[i]] = 1;
	}
	r: list of int;
	for(i := len on - 1; i >= 0; i--)
		if(on[i])
			r = i :: r;
	g.named = (feat, r) :: g.named;
	return r;
}

Face.hasfeature(f: self ref Face, feat: string): int
{
	fd := getfacedata(f);
	if(fd == nil || fd.gsub == nil)
		return 0;
	for(l := fd.gsub.features; l != nil; l = tl l)
		if((hd l).t0 == feat)
			return 1;
	return 0;
}

Face.ligatures(f: self ref Face, gids: array of int, feats: list of string): (array of int, array of int)
{
	cnt := array[len gids] of {* => 1};
	fd := getfacedata(f);
	if(fd == nil || fd.gsub == nil || len gids < 2)
		return (gids, cnt);
	g := fd.gsub;
	g.start(len gids);
	for(; feats != nil; feats = tl feats)
		for(ll := featurelookups(g, hd feats); ll != nil; ll = tl ll) {
			lk := g.lookups[hd ll];
			if(lk.kind != 4)
				continue;
			for(j := 0; j < len lk.subs && g.more(); j++)
				(gids, cnt) = applylig(g, lk.subs[j], gids, cnt);
		}
	return (gids, cnt);
}

# The plan for a list of feature settings, in order, a later setting
# of a tag replacing an earlier one: the lookups of the features turned
# on, each once (with the first value that names it), by index, as
# OpenType applies them.
# The FeatureVariations record (OpenType 1.8) whose conditions the
# normalised coordinates meet, the first: its offset to its feature
# table substitution, or -1
fvrecord(g: ref Gsub, coords: array of real): int
{
	data := g.data;
	fv := g.fvar;
	if(fv <= 0 || fv + 8 > len data)
		return -1;
	n := getu32be(data, fv + 4);
	if(n > 4096)
		n = 4096;
	for(r := 0; r < n && fv + 8 + r*8 + 8 <= len data; r++) {
		cs := fv + getu32be(data, fv + 8 + r*8);
		ok := 1;
		if(cs + 2 > len data)
			continue;
		nc := getu16be(data, cs);
		if(nc > 256)	# conditions, one for an axis
			continue;
		for(c := 0; c < nc && ok; c++) {
			if(cs + 2 + c*4 + 4 > len data) {
				ok = 0;
				break;
			}
			co := cs + getu32be(data, cs + 2 + c*4);
			if(co + 8 > len data || getu16be(data, co) != 1) {
				ok = 0;
				break;
			}
			ax := getu16be(data, co + 2);
			lo := real s16(getu16be(data, co + 4)) / 16384.0;
			hi := real s16(getu16be(data, co + 6)) / 16384.0;
			v := 0.0;
			if(coords != nil && ax < len coords)
				v = coords[ax];
			if(v < lo || v > hi)
				ok = 0;
		}
		if(ok)
			return fv + getu32be(data, fv + 8 + r*8 + 4);
	}
	return -1;
}

s16(v: int): int
{
	if(v >= 16r8000)
		v -= 16r10000;
	return v;
}

plan(g: ref Gsub, feats: list of (string, int), script, lang, key: string, coords: array of real): ref Plan
{
	vkey := "";
	flk := g.flk;
	fts := -1;
	if(g.fvar > 0 && (fts = fvrecord(g, coords)) >= 0)
		vkey = string fts;
	for(pl := g.plans; pl != nil; pl = tl pl)
		if((hd pl).key == key && (hd pl).script == script && (hd pl).lang == lang && (hd pl).vkey == vkey)
			return hd pl;
	if(fts >= 0) {
		# the alternate feature tables of the record
		data := g.data;
		if(fts + 6 <= len data) {
			flk = array[len g.flk] of ref Names;
			flk[0:] = g.flk;
			ns := getu16be(data, fts + 4);
			for(k := 0; k < ns && fts + 6 + k*6 + 6 <= len data; k++) {
				fi := getu16be(data, fts + 6 + k*6);
				fo := fts + getu32be(data, fts + 6 + k*6 + 2);
				if(fi >= len flk || fo + 4 > len data)
					continue;
				cnt := getu16be(data, fo + 2);
				if(fo + 4 + cnt*2 > len data)
					continue;
				flk[fi] = u16list(g.lists, data, fo + 4, cnt);
			}
		}
	}
	fdef := g.fdef;
	if(script != nil || lang != nil) {
		sk := script + "/" + lang;
		ll: list of (string, array of int);
		for(ll = g.langs; ll != nil; ll = tl ll)
			if((hd ll).t0 == sk)
				break;
		if(ll == nil) {
			g.langs = (sk, langfeats(g.data, g.off, len g.ftags, script, lang)) :: g.langs;
			ll = g.langs;
		}
		fdef = (hd ll).t1;
	}
	nl := len g.lookups;
	val := array[nl] of {* => 0};
	done := array[g.lists.n] of {* => byte 0};
	for(i := 0; i < len g.ftags; i++) {
		if(!fdef[i] || flk[i] == nil || done[flk[i].id] != byte 0)
			continue;
		v := 0;
		if(g.ftags[i] == "rvrn")
			v = 1;	# required, with variations
		for(l := feats; l != nil; l = tl l)
			if((hd l).t0 == g.ftags[i])
				v = (hd l).t1;
		if(v <= 0)
			continue;
		done[flk[i].id] = byte 1;
		li := flk[i].a;
		for(j := 0; j < len li; j++)
			if(li[j] < nl && val[li[j]] == 0)
				val[li[j]] = v;
	}
	n := 0;
	for(i = 0; i < nl; i++)
		if(val[i] > 0 && applied(g.lookups[i].kind))
			n++;
	p := ref Plan(key, script, lang, vkey, array[n] of int, array[n] of int);
	n = 0;
	for(i = 0; i < nl; i++)
		if(val[i] > 0 && applied(g.lookups[i].kind)) {
			p.lk[n] = i;
			p.val[n++] = val[i];
		}
	g.plans = p :: g.plans;
	return p;
}

# the lookup types substitute() applies: single, alternate, ligature
applied(kind: int): int
{
	return kind == 1 || kind == 3 || kind == 4 || kind == 5 || kind == 6;
}

Face.substitute(f: self ref Face, gids: array of int, feats: list of (string, int), script, lang, key: string): (array of int, array of int)
{
	fd := getfacedata(f);
	if(fd == nil || fd.gsub == nil || len gids == 0)
		return (gids, nil);
	g := fd.gsub;
	p := plan(g, feats, script, lang, key, fd.coords);
	if(len p.lk == 0)
		return (gids, nil);
	out := gids;
	cnt: array of int;
	data := g.data;
	g.start(len gids);
	for(i := 0; i < len p.lk; i++) {
		lk := g.lookups[p.lk[i]];
		case lk.kind {
		1 or 3 =>
			# at each glyph, the first subtable that covers it
			for(k := 0; k < len out; k++)
				for(j := 0; j < len lk.subs && g.more(); j++) {
					ng := single(data, lk.kind, lk.subs[j], out[k], p.val[i]);
					if(ng < 0)
						continue;
					if(ng != out[k]) {
						if(out == gids) {
							out = array[len gids] of int;
							out[0:] = gids;
						}
						out[k] = ng;
					}
					break;
				}
		4 =>
			for(j := 0; j < len lk.subs && len out > 1 && g.more(); j++) {
				if(cnt == nil)
					cnt = array[len out] of {* => 1};
				(out, cnt) = applylig(g, lk.subs[j], out, cnt);
			}
		5 or 6 =>
			if(out == gids) {
				out = array[len gids] of int;
				out[0:] = gids;
			}
			if(cnt == nil)
				cnt = array[len out] of {* => 1};
			for(k := 0; k < len out; ) {
				n := 0;
				if(!skipg(g, lk, out[k]))
					(out, cnt, n) = context(g, lk, out, cnt, k, p.val[i], 0);
				if(n > 0)
					k += n;
				else
					k++;
			}
		}
	}
	if(cnt != nil && len cnt == len gids)
		cnt = nil;
	return (out, cnt);
}

# whether a lookup's flag has a context look past gid
skipg(g: ref Gsub, lk: ref Lookup, gid: int): int
{
	f := lk.flag;
	if((f & 16rFF1E) == 0 || g.gclass == 0)
		return 0;
	c := classof(g.data, g.gclass, gid);
	if(f & 2 && c == 1 || f & 4 && c == 2 || f & 8 && c == 3)
		return 1;
	if(c == 3) {
		if(f & 16r10) {
			if(g.msets != 0 && g.msets + 4 + lk.mset*4 + 4 <= len g.data && lk.mset < getu16be(g.data, g.msets + 2))
				return coverage(g.data, g.msets + getu32be(g.data, g.msets + 4 + lk.mset*4), gid) < 0;
		} else if(f & 16rFF00 && g.mattach != 0)
			return classof(g.data, g.mattach, gid) != (f >> 8);
	}
	return 0;
}


# The positions of n glyphs from p (not counting p) going dir (1, -1),
# looking past those the lookup skips, each matched by the u16 at
# a + 2*j: a glyph (how 0), a class of the class table cd (1), a
# coverage table at base cd plus the value (2); nil if they are not
# there or do not match.  With n 0, an empty array.
seqmatch(g: ref Gsub, lk: ref Lookup, out: array of int, p, dir, n, how, a, cd: int): array of int
{
	data := g.data;
	if(a + n*2 > len data)
		return nil;
	r := array[n] of int;
	for(j := 0; j < n; j++) {
		p += dir;
		g.more();
		while(p >= 0 && p < len out && skipg(g, lk, out[p]))
			p += dir;
		if(p < 0 || p >= len out)
			return nil;
		v := getu16be(data, a + 2*j);
		case how {
		0 =>	if(out[p] != v) return nil;
		1 =>	if(classof(data, cd, out[p]) != v) return nil;
		* =>	if(coverage(data, cd + v, out[p]) < 0) return nil;
		}
		r[j] = p;
	}
	return r;
}

# A contextual (5) or chained contextual (6) lookup at glyph k: its
# first rule that matches there, its lookups applied to the input's
# glyphs; the arrays after, and how many glyphs the input took (0: no
# rule matched).
context(g: ref Gsub, lk: ref Lookup, out, cnt: array of int, k, val, depth: int): (array of int, array of int, int)
{
	data := g.data;
	for(j := 0; j < len lk.subs && g.more(); j++) {
		so := lk.subs[j];
		if(so + 6 > len data)
			continue;
		fmt := getu16be(data, so);
		pos: array of int;
		rec := -1;
		nrec := 0;
		if(fmt == 3) {
			if(lk.kind == 5) {
				ni := getu16be(data, so + 2);
				nrec = getu16be(data, so + 4);
				if(ni < 1 || coverage(data, so + getu16be(data, so + 6), out[k]) < 0)
					continue;
				pos = seqmatch(g, lk, out, k, 1, ni-1, 2, so + 8, so);
				rec = so + 6 + ni*2;
			} else {
				nb := getu16be(data, so + 2);
				ia := so + 4 + nb*2;
				if(ia + 2 > len data)
					continue;
				ni := getu16be(data, ia);
				la := ia + 2 + ni*2;
				if(ni < 1 || la + 2 > len data || coverage(data, so + getu16be(data, ia + 2), out[k]) < 0)
					continue;
				nl := getu16be(data, la);
				ra := la + 2 + nl*2;
				if(ra + 2 > len data)
					continue;
				if(seqmatch(g, lk, out, k, -1, nb, 2, so + 4, so) == nil)
					continue;
				pos = seqmatch(g, lk, out, k, 1, ni-1, 2, ia + 4, so);
				if(pos == nil)
					continue;
				last := k;
				if(len pos > 0)
					last = pos[len pos - 1];
				if(seqmatch(g, lk, out, last, 1, nl, 2, la + 2, so) == nil)
					continue;
				nrec = getu16be(data, ra);
				rec = ra + 2;
			}
			if(pos == nil)
				continue;
		} else if(fmt == 1 || fmt == 2) {
			ci := coverage(data, so + getu16be(data, so + 2), out[k]);
			if(ci < 0)
				continue;
			(how, nsets, sets) := (0, 0, 0);
			(bcd, icd, lcd) := (0, 0, 0);
			idx := ci;
			if(lk.kind == 5) {
				if(fmt == 1)
					(nsets, sets) = (getu16be(data, so + 4), so + 6);
				else {
					icd = so + getu16be(data, so + 4);
					(nsets, sets, how) = (getu16be(data, so + 6), so + 8, 1);
				}
			} else {
				if(fmt == 1)
					(nsets, sets) = (getu16be(data, so + 4), so + 6);
				else {
					if(so + 12 > len data)
						continue;
					bcd = so + getu16be(data, so + 4);
					icd = so + getu16be(data, so + 6);
					lcd = so + getu16be(data, so + 8);
					(nsets, sets, how) = (getu16be(data, so + 10), so + 12, 1);
				}
			}
			if(how == 1)
				idx = classof(data, icd, out[k]);
			if(idx < 0 || idx >= nsets || sets + idx*2 + 2 > len data || getu16be(data, sets + idx*2) == 0)
				continue;
			rs := so + getu16be(data, sets + idx*2);
			if(rs + 2 > len data)
				continue;
			nr := getu16be(data, rs);
			for(m := 0; m < nr && rs + 2 + m*2 + 2 <= len data && rec < 0 && g.more(); m++) {
				ro := rs + getu16be(data, rs + 2 + m*2);
				if(ro + 4 > len data)
					continue;
				if(lk.kind == 5) {
					ni := getu16be(data, ro);
					if(ni < 1)
						continue;
					pos = seqmatch(g, lk, out, k, 1, ni-1, how, ro + 4, icd);
					if(pos != nil) {
						nrec = getu16be(data, ro + 2);
						rec = ro + 4 + (ni-1)*2;
					}
				} else {
					nb := getu16be(data, ro);
					ia := ro + 2 + nb*2;
					if(ia + 2 > len data)
						continue;
					ni := getu16be(data, ia);
					la := ia + 2 + (ni-1)*2;
					if(ni < 1 || la + 2 > len data)
						continue;
					nl := getu16be(data, la);
					ra := la + 2 + nl*2;
					if(ra + 2 > len data)
						continue;
					if(seqmatch(g, lk, out, k, -1, nb, how, ro + 2, bcd) == nil)
						continue;
					pos = seqmatch(g, lk, out, k, 1, ni-1, how, ia + 2, icd);
					if(pos == nil)
						continue;
					last := k;
					if(len pos > 0)
						last = pos[len pos - 1];
					if(seqmatch(g, lk, out, last, 1, nl, how, la + 2, lcd) == nil) {
						pos = nil;
						continue;
					}
					nrec = getu16be(data, ra);
					rec = ra + 2;
				}
			}
			if(rec < 0)
				continue;
		} else
			continue;
		# the input's positions, k first
		ip := array[len pos + 1] of int;
		ip[0] = k;
		ip[1:] = pos;
		took := ip[len ip - 1] - k + 1;
		for(m := 0; m < nrec && rec + m*4 + 4 <= len data && g.more(); m++) {
			si := getu16be(data, rec + m*4);
			li := getu16be(data, rec + m*4 + 2);
			if(si >= len ip || li >= len g.lookups)
				continue;
			at := ip[si];
			if(at >= len out)
				continue;
			sub := g.lookups[li];
			case sub.kind {
			1 or 3 =>
				for(q := 0; q < len sub.subs && g.more(); q++) {
					ng := single(data, sub.kind, sub.subs[q], out[at], val);
					if(ng >= 0) {
						out[at] = ng;
						break;
					}
				}
			4 =>
				for(q := 0; q < len sub.subs && g.more(); q++) {
					(no, nc, nn) := lig1(g, sub, sub.subs[q], out, cnt, at);
					if(nn > 1) {
						(out, cnt) = (no, nc);
						for(t := si+1; t < len ip; t++)
							ip[t] -= nn - 1;
						took -= nn - 1;
						break;
					}
				}
			5 or 6 =>
				if(depth < 4) {
					n0 := len out;
					(out, cnt, nil) = context(g, sub, out, cnt, at, val, depth+1);
					took -= n0 - len out;
				}
			}
		}
		if(took < 1)
			took = 1;
		return (out, cnt, took);
	}
	return (out, cnt, 0);
}

ligwith(f: ref Face, gid: int): int
{
	fd := getfacedata(f);
	if(fd == nil || fd.gsub == nil || gid < 0)
		return 0;
	g := fd.gsub;
	data := g.data;
	g.start(100);	# every ligature of the font
	# the lookups of the ligature features on by default
	on := array[len g.lookups] of {* => 0};
	done := array[g.lists.n] of {* => byte 0};
	for(t := 0; t < len g.ftags; t++)
		if(g.flk[t] != nil && (g.ftags[t] == "liga" || g.ftags[t] == "clig" || g.ftags[t] == "rlig") && done[g.flk[t].id] == byte 0) {
			done[g.flk[t].id] = byte 1;
			li := g.flk[t].a;
			for(j := 0; j < len li; j++)
				if(li[j] < len on)
					on[li[j]] = 1;
		}
	for(i := 0; i < len g.lookups; i++) {
		lk := g.lookups[i];
		if(lk == nil || lk.kind != 4 || !on[i])
			continue;
		for(j := 0; j < len lk.subs && g.more(); j++) {
			so := lk.subs[j];
			if(so + 6 > len data || getu16be(data, so) != 1)
				continue;
			nsets := getu16be(data, so + 4);
			for(c := 0; c < nsets && so + 6 + c*2 + 2 <= len data && g.more(); c++) {
				seto := so + getu16be(data, so + 6 + c*2);
				if(seto + 2 > len data)
					continue;
				nlig := getu16be(data, seto);
				first := 0;	# the set is the space's: its ligatures begin with it
				if(coverage(data, so + getu16be(data, so + 2), gid) == c)
					first = 1;
				for(k := 0; k < nlig && seto + 4 + k*2 <= len data && g.more(); k++) {
					lo := seto + getu16be(data, seto + 2 + k*2);
					if(lo + 4 > len data)
						continue;
					nc := getu16be(data, lo + 2);
					# (a space and a mark is no ligature of words:
					# DejaVu's)
					if(first && nc >= 2 && lo + 6 <= len data && (g.gclass == 0 || classof(data, g.gclass, getu16be(data, lo + 4)) != 3))
						return 1;
					for(m := 1; m < nc && lo + 4 + m*2 <= len data && g.more(); m++)
						if(getu16be(data, lo + 4 + (m-1)*2) == gid)
							return 1;
				}
			}
		}
	}
	return 0;
}

# a ligature subtable at glyph at alone, looking past what the lookup
# skips (those glyphs stay, after the ligature): the arrays after and
# how many glyphs it took (1: none)
lig1(g: ref Gsub, lk: ref Lookup, so: int, gids, cnt: array of int, at: int): (array of int, array of int, int)
{
	data := g.data;
	if(so + 6 > len data || getu16be(data, so) != 1)
		return (gids, cnt, 1);
	ci := coverage(data, so + getu16be(data, so + 2), gids[at]);
	if(ci < 0 || ci >= getu16be(data, so + 4) || so + 6 + ci*2 + 2 > len data)
		return (gids, cnt, 1);
	seto := so + getu16be(data, so + 6 + ci*2);
	if(seto + 2 > len data)
		return (gids, cnt, 1);
	nlig := getu16be(data, seto);
	for(k := 0; k < nlig && seto + 4 + k*2 <= len data && g.more(); k++) {
		lo := seto + getu16be(data, seto + 2 + k*2);
		if(lo + 4 > len data)
			continue;
		nc := getu16be(data, lo + 2);
		if(nc < 2)
			continue;
		pos := seqmatch(g, lk, gids, at, 1, nc-1, 0, lo + 4, 0);
		if(pos == nil)
			continue;
		# the ligature at at; the components gone; skipped glyphs kept
		out := array[len gids - (nc-1)] of int;
		oc := array[len out] of int;
		n := 0;
		q := 0;
		for(i := 0; i < len gids; i++) {
			if(q < len pos && i == pos[q]) {
				oc[at] += cnt[i];
				q++;
				continue;
			}
			if(i == at) {
				out[n] = getu16be(data, lo);
				oc[n] = cnt[i];
				at = n;
			} else {
				out[n] = gids[i];
				oc[n] = cnt[i];
			}
			n++;
		}
		return (out, oc, nc);
	}
	return (gids, cnt, 1);
}

# a single (1) or alternate (3) substitution subtable's glyph for gid,
# or -1 when it does not cover gid: an alternate's value is its
# number, from 1 (one past its count leaves the glyph)
single(data: array of byte, kind, so, gid, val: int): int
{
	if(so + 6 > len data)
		return -1;
	fmt := getu16be(data, so);
	ci := coverage(data, so + getu16be(data, so + 2), gid);
	if(ci < 0)
		return -1;
	if(kind == 1) {
		if(fmt == 1)
			return (gid + getu16be(data, so + 4)) & 16rFFFF;
		if(fmt == 2 && ci < getu16be(data, so + 4) && so + 6 + ci*2 + 2 <= len data)
			return getu16be(data, so + 6 + ci*2);
		return -1;
	}
	if(fmt != 1 || ci >= getu16be(data, so + 4) || so + 6 + ci*2 + 2 > len data)
		return -1;
	aset := so + getu16be(data, so + 6 + ci*2);
	if(aset + 2 > len data || val > getu16be(data, aset) || aset + 2 + val*2 > len data)
		return gid;
	return getu16be(data, aset + 2 + (val-1)*2);
}

# a ligature subtable (format 1) over a run of glyphs: at each glyph
# the first ligature of its set whose components follow is taken
applylig(g: ref Gsub, so: int, gids, cnt: array of int): (array of int, array of int)
{
	data := g.data;
	if(so + 6 > len data || getu16be(data, so) != 1)
		return (gids, cnt);
	cov := so + getu16be(data, so + 2);
	nsets := getu16be(data, so + 4);
	if(so + 6 + nsets*2 > len data)
		return (gids, cnt);
	out := array[len gids] of int;
	ocnt := array[len gids] of int;
	n := 0;
	i := 0;
	while(i < len gids) {
		g.more();
		ci := coverage(data, cov, gids[i]);
		if(ci >= 0 && ci < nsets) {
			seto := so + getu16be(data, so + 6 + ci*2);
			took := 0;
			if(seto + 2 <= len data) {
				nlig := getu16be(data, seto);
				for(k := 0; k < nlig && seto + 4 + k*2 <= len data && g.more(); k++) {
					lo := seto + getu16be(data, seto + 2 + k*2);
					if(lo + 4 > len data)
						continue;
					lig := getu16be(data, lo);
					nc := getu16be(data, lo + 2);
					if(nc < 1 || i + nc > len gids || lo + 4 + (nc-1)*2 > len data)
						continue;
					ok := 1;
					for(m := 1; m < nc; m++)
						if(gids[i+m] != getu16be(data, lo + 4 + (m-1)*2)) {
							ok = 0;
							break;
						}
					if(ok) {
						out[n] = lig;
						ocnt[n] = 0;
						for(m = 0; m < nc; m++)
							ocnt[n] += cnt[i + m];
						n++;
						i += nc;
						took = 1;
						break;
					}
				}
			}
			if(took)
				continue;
		}
		ocnt[n] = cnt[i];
		out[n++] = gids[i++];
	}
	return (out[0:n], ocnt[0:n]);
}

Face.subst(f: self ref Face, feat: string, gid: int): int
{
	fd := getfacedata(f);
	if(fd == nil || fd.gsub == nil)
		return gid;
	g := fd.gsub;
	data := g.data;
	g.start(1);
	for(ll := featurelookups(g, feat); ll != nil; ll = tl ll) {
		lk := g.lookups[hd ll];
		if(lk.kind != 1)
			continue;
		for(j := 0; j < len lk.subs && g.more(); j++) {
			so := lk.subs[j];
			if(so + 6 > len data)
				continue;
			fmt := getu16be(data, so);
			ci := coverage(data, so + getu16be(data, so + 2), gid);
			if(ci < 0)
				continue;
			if(fmt == 1)
				return (gid + getu16be(data, so + 4)) & 16rFFFF;
			if(fmt == 2) {
				n := getu16be(data, so + 4);
				if(ci < n && so + 6 + ci*2 + 2 <= len data)
					return getu16be(data, so + 6 + ci*2);
			}
		}
	}
	return gid;
}

Face.metrics(f: self ref Face, size: real): (int, int, int)
{
	fd := getfacedata(f);
	if(fd == nil)
		return (0, 0, 0);

	scale := size / real fd.upem;
	asc := int (real fd.ascent * scale + 0.5);
	desc := int (real fd.descent * scale - 0.5);	# descent is negative
	if(desc > 0) desc = -desc;
	height := asc - desc;
	return (height, asc, desc);
}

# ---- Glyph cache ----

# A matrix's cache key: its terms in 1/64 px per em.  Sizes as close
# as 16px and 16.08px (0.67em of 24px) are two keys, so a page draws
# its 16px text with the 16px raster, whatever an earlier page made.
matkey(m: array of real, upem: int): array of int
{
	k := array[4] of int;
	for(i := 0; i < 4; i++)
		k[i] = int (m[i] * real upem * 64.0);	# int of a real rounds
	return k;
}

# The matrix a key stands for
keymat(k: array of int, upem: int): array of real
{
	m := array[4] of real;
	for(i := 0; i < 4; i++)
		m[i] = real k[i] / (real upem * 64.0);
	return m;
}

cachehash(faceidx, gid: int, k: array of int, phase: int): int
{
	return ((((faceidx * 7919 + gid) * 31 + k[0]) * 31 + k[1] + k[2]) * 31 + k[3] + phase) & (NCACHEHASH - 1);
}

cachelookup(faceidx, gid: int, k: array of int, phase: int): ref CacheEntry
{
	if(cachetab == nil)
		return nil;
	for(cl := cachetab[cachehash(faceidx, gid, k, phase)]; cl != nil; cl = tl cl){
		ce := hd cl;
		if(ce.faceidx == faceidx && ce.gid == gid && ce.phase == phase &&
		   ce.k[0] == k[0] && ce.k[1] == k[1] && ce.k[2] == k[2] && ce.k[3] == k[3])
			return ce;
	}
	return nil;
}

cachestore(faceidx, gid: int, k: array of int, phase: int, img: ref Image, width, ox, oy: int): ref CacheEntry
{
	if(cachetab == nil)
		cachetab = array[NCACHEHASH] of list of ref CacheEntry;
	# When full, start again: rendering a page touches a working set
	# far smaller than the cache, so this is rare.
	npix := 0;
	if(img != nil)
		npix = img.r.dx() * img.r.dy();
	if(ncached >= MAXCACHE || cachepix + npix > MAXCACHEPIX){
		cachetab = array[NCACHEHASH] of list of ref CacheEntry;
		ncached = 0;
		cachepix = 0;
	}
	h := cachehash(faceidx, gid, k, phase);
	ce := ref CacheEntry(faceidx, gid, k, phase, img, width, ox, oy);
	cachetab[h] = ce :: cachetab[h];
	ncached++;
	cachepix += npix;
	return ce;
}

# ---- Outline extraction ----

getoutline(fd: ref FaceData, gid: int): ref GlyphOutline
{
	if(fd.isttf)
		return getttfoutline(fd, gid);
	if(fd.t1cs != nil)
		return t1outline(fd, gid);

	if(fd.charstrings == nil || gid < 0 || gid >= fd.charstrings.count)
		return nil;

	csdata := fd.charstrings.item(gid);
	if(csdata == nil || len csdata == 0)
		return ref GlyphOutline(nil, 0);

	# Select private dict and local subrs based on FD
	privd := fd.privdict;
	lsubrs := fd.lsubrs;
	if(fd.iscid && fd.fdselect != nil && gid < len fd.fdselect){
		fdi := int fd.fdselect[gid];
		if(fdi >= 0 && fdi < fd.fdcount){
			if(fd.fdprivate != nil && fdi < len fd.fdprivate)
				privd = fd.fdprivate[fdi];
			if(fd.fdlsubrs != nil && fdi < len fd.fdlsubrs)
				lsubrs = fd.fdlsubrs[fdi];
		}
	}

	nomw := 0;
	defw := 0;
	if(privd != nil){
		nomw = privd.nominalw;
		defw = privd.defaultw;
	}

	return interpcharstring(csdata, fd.gsubrs, lsubrs, nomw, defw);
}

# ---- Type 2 charstring interpreter ----

# Operand stack
T2MAXSTACK: con 48;

interpcharstring(csdata: array of byte, gsubrs, lsubrs: ref CffIndex,
	nominalw, defaultw: int): ref GlyphOutline
{
	stack := array[T2MAXSTACK] of { * => 0.0 };
	sp := 0;
	path: list of ref PathSeg;
	cx := 0.0;
	cy := 0.0;
	width := defaultw;
	widthset := 0;
	nhints := 0;
	firstmove := 1;

	# Call stack for subrs
	MAXCALLSTACK: con 10;
	callstack := array[MAXCALLSTACK] of {* => (array[0] of byte, 0)};
	calldepth := 0;

	data := csdata;
	pos := 0;

	for(left := MAXWORK; left > 0; left--){
		if(pos >= len data){
			# Return from subr?
			if(calldepth > 0){
				calldepth--;
				(data, pos) = callstack[calldepth];
				continue;
			}
			break;
		}

		b0 := int data[pos];
		pos++;

		# ---- Number encoding ----
		if(b0 >= 32 && b0 <= 246){
			if(sp < T2MAXSTACK)
				stack[sp++] = real (b0 - 139);
			continue;
		}
		if(b0 >= 247 && b0 <= 250){
			if(pos >= len data) break;
			b1 := int data[pos]; pos++;
			if(sp < T2MAXSTACK)
				stack[sp++] = real ((b0 - 247) * 256 + b1 + 108);
			continue;
		}
		if(b0 >= 251 && b0 <= 254){
			if(pos >= len data) break;
			b1 := int data[pos]; pos++;
			if(sp < T2MAXSTACK)
				stack[sp++] = real (-(b0 - 251) * 256 - b1 - 108);
			continue;
		}
		if(b0 == 28){
			# a 16-bit integer: any past 1131 either way
			if(pos + 2 > len data) break;
			v := (int data[pos] << 8) | int data[pos+1];
			pos += 2;
			if(v >= 16r8000)
				v -= 16r10000;
			if(sp < T2MAXSTACK)
				stack[sp++] = real v;
			continue;
		}
		if(b0 == 255){
			# 5-byte fixed point: 16.16
			if(pos + 4 > len data) break;
			v := (int data[pos] << 24) | (int data[pos+1] << 16) |
			     (int data[pos+2] << 8) | int data[pos+3];
			pos += 4;
			# int is 32-bit signed — sign extension is automatic
			if(sp < T2MAXSTACK)
				stack[sp++] = real v / 65536.0;
			continue;
		}

		# ---- Two-byte operators (escape) ----
		if(b0 == 12){
			if(pos >= len data) break;
			b1 := int data[pos]; pos++;
			case b1 {
			34 =>	# hflex
				if(sp >= 7){
					dx1 := stack[0]; dy1 := 0.0;
					dx2 := stack[1]; dy2 := stack[2];
					dx3 := stack[3]; dy3 := 0.0;
					dx4 := stack[4]; dy4 := 0.0;
					dx5 := stack[5]; dy5 := -dy2;
					dx6 := stack[6]; dy6 := 0.0;
					x1 := cx + dx1; y1 := cy + dy1;
					x2 := x1 + dx2; y2 := y1 + dy2;
					x3 := x2 + dx3; y3 := y2 + dy3;
					path = ref PathSeg.Curve(x1, y1, x2, y2, x3, y3) :: path;
					cx = x3; cy = y3;
					x4 := cx + dx4; y4 := cy + dy4;
					x5 := x4 + dx5; y5 := y4 + dy5;
					x6 := x5 + dx6; y6 := y5 + dy6;
					path = ref PathSeg.Curve(x4, y4, x5, y5, x6, y6) :: path;
					cx = x6; cy = y6;
				}
				sp = 0;
			35 =>	# flex
				if(sp >= 13){
					dx1 := stack[0]; dy1 := stack[1];
					dx2 := stack[2]; dy2 := stack[3];
					dx3 := stack[4]; dy3 := stack[5];
					dx4 := stack[6]; dy4 := stack[7];
					dx5 := stack[8]; dy5 := stack[9];
					dx6 := stack[10]; dy6 := stack[11];
					# stack[12] is fd (flex depth), ignored
					x1 := cx + dx1; y1 := cy + dy1;
					x2 := x1 + dx2; y2 := y1 + dy2;
					x3 := x2 + dx3; y3 := y2 + dy3;
					path = ref PathSeg.Curve(x1, y1, x2, y2, x3, y3) :: path;
					cx = x3; cy = y3;
					x4 := cx + dx4; y4 := cy + dy4;
					x5 := x4 + dx5; y5 := y4 + dy5;
					x6 := x5 + dx6; y6 := y5 + dy6;
					path = ref PathSeg.Curve(x4, y4, x5, y5, x6, y6) :: path;
					cx = x6; cy = y6;
				}
				sp = 0;
			36 =>	# hflex1
				if(sp >= 9){
					dx1 := stack[0]; dy1 := stack[1];
					dx2 := stack[2]; dy2 := stack[3];
					dx3 := stack[4]; dy3 := 0.0;
					dx4 := stack[5]; dy4 := 0.0;
					dx5 := stack[6]; dy5 := stack[7];
					dx6 := stack[8];
					dy6 := -(dy1 + dy2 + dy3 + dy4 + dy5);
					x1 := cx + dx1; y1 := cy + dy1;
					x2 := x1 + dx2; y2 := y1 + dy2;
					x3 := x2 + dx3; y3 := y2 + dy3;
					path = ref PathSeg.Curve(x1, y1, x2, y2, x3, y3) :: path;
					cx = x3; cy = y3;
					x4 := cx + dx4; y4 := cy + dy4;
					x5 := x4 + dx5; y5 := y4 + dy5;
					x6 := x5 + dx6; y6 := y5 + dy6;
					path = ref PathSeg.Curve(x4, y4, x5, y5, x6, y6) :: path;
					cx = x6; cy = y6;
				}
				sp = 0;
			37 =>	# flex1
				if(sp >= 11){
					dx1 := stack[0]; dy1 := stack[1];
					dx2 := stack[2]; dy2 := stack[3];
					dx3 := stack[4]; dy3 := stack[5];
					dx4 := stack[6]; dy4 := stack[7];
					dx5 := stack[8]; dy5 := stack[9];
					# last arg is either dx6 or dy6
					sdx := dx1+dx2+dx3+dx4+dx5;
					sdy := dy1+dy2+dy3+dy4+dy5;
					dx6 := 0.0;
					dy6 := 0.0;
					if(fabs(sdx) > fabs(sdy)){
						dx6 = stack[10];
						dy6 = -sdy;
					} else {
						dx6 = -sdx;
						dy6 = stack[10];
					}
					x1 := cx + dx1; y1 := cy + dy1;
					x2 := x1 + dx2; y2 := y1 + dy2;
					x3 := x2 + dx3; y3 := y2 + dy3;
					path = ref PathSeg.Curve(x1, y1, x2, y2, x3, y3) :: path;
					cx = x3; cy = y3;
					x4 := cx + dx4; y4 := cy + dy4;
					x5 := x4 + dx5; y5 := y4 + dy5;
					x6 := x5 + dx6; y6 := y5 + dy6;
					path = ref PathSeg.Curve(x4, y4, x5, y5, x6, y6) :: path;
					cx = x6; cy = y6;
				}
				sp = 0;
			* =>
				# Other 2-byte ops: arithmetic, etc. — ignore
				sp = 0;
			}
			continue;
		}

		# ---- Single-byte operators ----
		case b0 {
		1 or 3 or 18 or 23 =>
			# hstem, vstem, hstemhm, vstemhm
			# Consume hint pairs; check for width
			if(!widthset && (sp & 1) != 0){
				width = int stack[0] + nominalw;
				widthset = 1;
				# Shift stack down by 1
				for(si := 0; si < sp - 1; si++)
					stack[si] = stack[si+1];
				sp--;
			}
			nhints += sp / 2;
			sp = 0;
		19 or 20 =>
			# hintmask, cntrmask
			if(!widthset && (sp & 1) != 0){
				width = int stack[0] + nominalw;
				widthset = 1;
				for(si := 0; si < sp - 1; si++)
					stack[si] = stack[si+1];
				sp--;
			}
			nhints += sp / 2;
			sp = 0;
			# Skip mask bytes
			nbytes := (nhints + 7) / 8;
			pos += nbytes;
			if(pos > len data) pos = len data;
		21 =>
			# rmoveto
			if(!widthset && sp > 2){
				width = int stack[0] + nominalw;
				widthset = 1;
				stack[0] = stack[sp-2];
				stack[1] = stack[sp-1];
				sp = 2;
			}
			widthset = 1;
			if(sp >= 2){
				if(!firstmove)
					path = ref PathSeg.Close :: path;
				firstmove = 0;
				cx += stack[0]; cy += stack[1];
				path = ref PathSeg.Move(cx, cy) :: path;
			}
			sp = 0;
		22 =>
			# hmoveto
			if(!widthset && sp > 1){
				width = int stack[0] + nominalw;
				widthset = 1;
				stack[0] = stack[sp-1];
				sp = 1;
			}
			widthset = 1;
			if(sp >= 1){
				if(!firstmove)
					path = ref PathSeg.Close :: path;
				firstmove = 0;
				cx += stack[0];
				path = ref PathSeg.Move(cx, cy) :: path;
			}
			sp = 0;
		4 =>
			# vmoveto
			if(!widthset && sp > 1){
				width = int stack[0] + nominalw;
				widthset = 1;
				stack[0] = stack[sp-1];
				sp = 1;
			}
			widthset = 1;
			if(sp >= 1){
				if(!firstmove)
					path = ref PathSeg.Close :: path;
				firstmove = 0;
				cy += stack[0];
				path = ref PathSeg.Move(cx, cy) :: path;
			}
			sp = 0;
		5 =>
			# rlineto
			i := 0;
			while(i + 1 < sp){
				cx += stack[i]; cy += stack[i+1];
				path = ref PathSeg.Line(cx, cy) :: path;
				i += 2;
			}
			sp = 0;
		6 =>
			# hlineto — alternating horizontal/vertical lines
			i := 0;
			while(i < sp){
				cx += stack[i];
				path = ref PathSeg.Line(cx, cy) :: path;
				i++;
				if(i >= sp) break;
				cy += stack[i];
				path = ref PathSeg.Line(cx, cy) :: path;
				i++;
			}
			sp = 0;
		7 =>
			# vlineto — alternating vertical/horizontal lines
			i := 0;
			while(i < sp){
				cy += stack[i];
				path = ref PathSeg.Line(cx, cy) :: path;
				i++;
				if(i >= sp) break;
				cx += stack[i];
				path = ref PathSeg.Line(cx, cy) :: path;
				i++;
			}
			sp = 0;
		8 =>
			# rrcurveto
			i := 0;
			while(i + 5 < sp){
				x1 := cx + stack[i];   y1 := cy + stack[i+1];
				x2 := x1 + stack[i+2]; y2 := y1 + stack[i+3];
				x3 := x2 + stack[i+4]; y3 := y2 + stack[i+5];
				path = ref PathSeg.Curve(x1, y1, x2, y2, x3, y3) :: path;
				cx = x3; cy = y3;
				i += 6;
			}
			sp = 0;
		27 =>
			# hhcurveto
			i := 0;
			dy1 := 0.0;
			if((sp & 1) != 0){
				dy1 = stack[0];
				i = 1;
			}
			while(i + 3 < sp){
				x1 := cx + stack[i];
				y1 := cy + dy1;
				x2 := x1 + stack[i+1]; y2 := y1 + stack[i+2];
				x3 := x2 + stack[i+3]; y3 := y2;
				path = ref PathSeg.Curve(x1, y1, x2, y2, x3, y3) :: path;
				cx = x3; cy = y3;
				dy1 = 0.0;
				i += 4;
			}
			sp = 0;
		26 =>
			# vvcurveto
			i := 0;
			dx1 := 0.0;
			if((sp & 1) != 0){
				dx1 = stack[0];
				i = 1;
			}
			while(i + 3 < sp){
				x1 := cx + dx1;
				y1 := cy + stack[i];
				x2 := x1 + stack[i+1]; y2 := y1 + stack[i+2];
				x3 := x2;              y3 := y2 + stack[i+3];
				path = ref PathSeg.Curve(x1, y1, x2, y2, x3, y3) :: path;
				cx = x3; cy = y3;
				dx1 = 0.0;
				i += 4;
			}
			sp = 0;
		31 =>
			# hvcurveto — alternating h-start/v-start curves
			i := 0;
			phase := 0;
			while(i + 3 < sp){
				if(phase == 0){
					# h-start
					x1 := cx + stack[i]; y1 := cy;
					x2 := x1 + stack[i+1]; y2 := y1 + stack[i+2];
					x3 := x2; y3 := y2 + stack[i+3];
					# last curve may have extra dx
					if(i + 4 == sp - 1){
						x3 += stack[i+4];
						i++;
					}
					path = ref PathSeg.Curve(x1, y1, x2, y2, x3, y3) :: path;
					cx = x3; cy = y3;
				} else {
					# v-start
					x1 := cx; y1 := cy + stack[i];
					x2 := x1 + stack[i+1]; y2 := y1 + stack[i+2];
					x3 := x2 + stack[i+3]; y3 := y2;
					# last curve may have extra dy
					if(i + 4 == sp - 1){
						y3 += stack[i+4];
						i++;
					}
					path = ref PathSeg.Curve(x1, y1, x2, y2, x3, y3) :: path;
					cx = x3; cy = y3;
				}
				i += 4;
				phase = 1 - phase;
			}
			sp = 0;
		30 =>
			# vhcurveto — alternating v-start/h-start curves
			i := 0;
			phase := 0;
			while(i + 3 < sp){
				if(phase == 0){
					# v-start
					x1 := cx; y1 := cy + stack[i];
					x2 := x1 + stack[i+1]; y2 := y1 + stack[i+2];
					x3 := x2 + stack[i+3]; y3 := y2;
					if(i + 4 == sp - 1){
						y3 += stack[i+4];
						i++;
					}
					path = ref PathSeg.Curve(x1, y1, x2, y2, x3, y3) :: path;
					cx = x3; cy = y3;
				} else {
					# h-start
					x1 := cx + stack[i]; y1 := cy;
					x2 := x1 + stack[i+1]; y2 := y1 + stack[i+2];
					x3 := x2; y3 := y2 + stack[i+3];
					if(i + 4 == sp - 1){
						x3 += stack[i+4];
						i++;
					}
					path = ref PathSeg.Curve(x1, y1, x2, y2, x3, y3) :: path;
					cx = x3; cy = y3;
				}
				i += 4;
				phase = 1 - phase;
			}
			sp = 0;
		24 =>
			# rcurveline — curves then a line
			i := 0;
			while(i + 7 < sp){
				x1 := cx + stack[i];   y1 := cy + stack[i+1];
				x2 := x1 + stack[i+2]; y2 := y1 + stack[i+3];
				x3 := x2 + stack[i+4]; y3 := y2 + stack[i+5];
				path = ref PathSeg.Curve(x1, y1, x2, y2, x3, y3) :: path;
				cx = x3; cy = y3;
				i += 6;
			}
			if(i + 1 < sp){
				cx += stack[i]; cy += stack[i+1];
				path = ref PathSeg.Line(cx, cy) :: path;
			}
			sp = 0;
		25 =>
			# rlinecurve — lines then a curve
			i := 0;
			nlines := (sp - 6) / 2;
			nl := 0;
			while(nl < nlines && i + 1 < sp){
				cx += stack[i]; cy += stack[i+1];
				path = ref PathSeg.Line(cx, cy) :: path;
				i += 2;
				nl++;
			}
			if(i + 5 < sp){
				x1 := cx + stack[i];   y1 := cy + stack[i+1];
				x2 := x1 + stack[i+2]; y2 := y1 + stack[i+3];
				x3 := x2 + stack[i+4]; y3 := y2 + stack[i+5];
				path = ref PathSeg.Curve(x1, y1, x2, y2, x3, y3) :: path;
				cx = x3; cy = y3;
			}
			sp = 0;
		14 =>
			# endchar
			if(!widthset && sp > 0){
				width = int stack[0] + nominalw;
				widthset = 1;
			}
			if(!firstmove)
				path = ref PathSeg.Close :: path;
			sp = 0;
			# End of glyph
			if(calldepth > 0){
				calldepth = 0;
			}
			break;
		10 =>
			# callsubr (local)
			if(sp > 0 && lsubrs != nil){
				sp--;
				subridx := int stack[sp];
				subridx += subrbiasn(lsubrs.count);
				if(subridx >= 0 && subridx < lsubrs.count){
					if(calldepth < MAXCALLSTACK){
						callstack[calldepth] = (data, pos);
						calldepth++;
						data = lsubrs.item(subridx);
						pos = 0;
					}
				}
			} else
				sp = 0;
		29 =>
			# callgsubr (global)
			if(sp > 0 && gsubrs != nil){
				sp--;
				subridx := int stack[sp];
				subridx += subrbiasn(gsubrs.count);
				if(subridx >= 0 && subridx < gsubrs.count){
					if(calldepth < MAXCALLSTACK){
						callstack[calldepth] = (data, pos);
						calldepth++;
						data = gsubrs.item(subridx);
						pos = 0;
					}
				}
			} else
				sp = 0;
		11 =>
			# return
			if(calldepth > 0){
				calldepth--;
				(data, pos) = callstack[calldepth];
			}
		* =>
			# Unknown operator — clear stack
			sp = 0;
		}
	}

	return ref GlyphOutline(path, width);
}

subrbiasn(n: int): int
{
	if(n < 1240) return 107;
	if(n < 33900) return 1131;
	return 32768;
}

fabs(x: real): real
{
	if(x < 0.0) return -x;
	return x;
}

# ---- Rasterizer ----

# A glyph's outline as a GREY8 coverage mask, filled non-zero (the
# convention both CFF and TrueType outlines follow) by the draw device
# (Image.fillpath), and where the mask sits relative to the glyph's
# origin, in pixels.  The outline goes through m (see drawglyphm),
# offset by fx, fy (the origin's fraction of a pixel).  A large one is
# made only where it shows (vis, about the origin), and the last result is
# then 0: a page can ask for a glyph far larger than itself.
rasterize(path: list of ref PathSeg, m: array of real, fx, fy: real, hint: int, vis: Rect): (ref Image, int, int, int)
{
	rpath := revsegs(path);	# built in reverse by the charstring interpreter
	(a, b, c, d) := (m[0], m[1], m[2], m[3]);

	# the bounds of every point, control points included: the curves
	# lie inside them
	minx := miny := 1.0e30;
	maxx := maxy := -1.0e30;
	n := 0;
	for(p := rpath; p != nil; p = tl p){
		pts: array of real;
		pick s := hd p {
		Move or Line =>
			pts = array[] of {s.x, s.y};
		Curve =>
			pts = array[] of {s.x1, s.y1, s.x2, s.y2, s.x3, s.y3};
		}
		for(i := 0; i < len pts; i += 2){
			x := a*pts[i] + c*pts[i+1] + fx;
			y := b*pts[i] + d*pts[i+1] + fy;
			# far off, as a font's program may take it: no picture
			if(!(x > -1.0e6 && x < 1.0e6 && y > -1.0e6 && y < 1.0e6))
				return (nil, 0, 0, 1);
			if(x < minx) minx = x;
			if(x > maxx) maxx = x;
			if(y < miny) miny = y;
			if(y > maxy) maxy = y;
			n++;
		}
	}
	if(n == 0)
		return (nil, 0, 0, 1);
	# Light hinting, for upright text: the glyph's top and bottom edges
	# land on pixel rows (the baseline, at 0, already does), the outline
	# stretched linearly between them.  A flat edge is then crisp, as in
	# a hinted rasteriser, rather than smeared over two rows.
	sy := 1.0;
	ty := 0.0;
	if(hint && maxy - miny > 0.0) {
		bot := math->floor(miny + 0.5);
		top := math->floor(maxy + 0.5);
		if(top <= bot)
			top = bot + 1.0;
		sy = (top - bot) / (maxy - miny);
		ty = bot - miny*sy;
		miny = bot;
		maxy = top;
	}
	ox := int math->floor(minx) - 1;
	oy := int math->floor(miny) - 1;
	w := int math->ceil(maxx) + 1 - ox;
	h := int math->ceil(maxy) + 1 - oy;
	if(w <= 0 || h <= 0)
		return (nil, 0, 0, 1);
	mr := Rect((0, 0), (w, h));
	whole := 1;
	if(big w * big h > big BIGGLYPH){
		whole = 0;
		ok: int;
		(mr, ok) = mr.clip(vis.subpt((ox, oy)));
		if(!ok)
			return (nil, 0, 0, 0);
	}

	# device point: x = a*u + c*v + fx - ox, y = (b*u + d*v + fy)*sy + ty - oy
	tx := fx - real ox;
	ty += fy*sy - real oy;
	(b, d) = (b*sy, d*sy);
	outline := Path.new();
	for(p = rpath; p != nil; p = tl p){
		pick s := hd p {
		Move =>
			outline.moveto(a*s.x + c*s.y + tx, b*s.x + d*s.y + ty);
		Line =>
			outline.lineto(a*s.x + c*s.y + tx, b*s.x + d*s.y + ty);
		Curve =>
			outline.curveto(a*s.x1 + c*s.y1 + tx, b*s.x1 + d*s.y1 + ty,
				a*s.x2 + c*s.y2 + tx, b*s.x2 + d*s.y2 + ty,
				a*s.x3 + c*s.y3 + tx, b*s.x3 + d*s.y3 + ty);
		Close =>
			outline.close();
		}
	}
	mask := display.newimage(mr, Draw->GREY8, 0, Draw->Transparent);
	if(mask == nil)
		return (nil, 0, 0, 1);
	mask.fillpath(outline, ~0, display.opaque, (0, 0));
	return (mask, ox, oy, whole);
}

revsegs(path: list of ref PathSeg): list of ref PathSeg
{
	rev: list of ref PathSeg;
	for(; path != nil; path = tl path)
		rev = hd path :: rev;
	return rev;
}

# ---- Type 1 ----
#
# Adobe Type 1 Font Format (1990): the clear text names the font, its
# matrix and encoding; the rest is eexec-encrypted, and in it the
# Private dictionary's Subrs and CharStrings, each encrypted again.
# A PDF's FontFile is the clear text then the encrypted part, binary
# or hex; a PFB has segment headers.

parset1(data: array of byte): (ref FaceData, string)
{
	clear, enc: array of byte;
	if(len data > 6 && int data[0] == 16r80){
		# PFB: segments of 0x80, type, length (little-endian)
		for(p := 0; p + 6 <= len data && int data[p] == 16r80; ){
			t := int data[p+1];
			if(t == 3)
				break;
			n := int data[p+2] | (int data[p+3]<<8) | (int data[p+4]<<16) | (int data[p+5]<<24);
			p += 6;
			if(n < 0 || p + n > len data)
				n = len data - p;
			if(t == 1 && clear == nil)
				clear = data[p:p+n];
			else if(t == 2)
				enc = catbytes(enc, data[p:p+n]);
			p += n;
		}
	} else {
		e := findbytes(data, 0, "eexec");
		if(e < 0)
			return (nil, "Type 1: no eexec");
		clear = data[0:e];
		p := e + 5;
		while(p < len data && (int data[p] == ' ' || int data[p] == '\t' || int data[p] == '\r' || int data[p] == '\n'))
			p++;
		enc = data[p:];
	}
	if(clear == nil || len enc < 4)
		return (nil, "Type 1: no font program");
	if(ishex(enc))
		enc = unhex(enc);
	priv := t1decrypt(enc, 55665, 4);

	fd := ref FaceData;
	fd.upem = 1000;
	fd.ascent = 800;
	fd.descent = -200;
	fd.fontname = t1name(clear);
	(fm, nfm) := t1nums(clear, "/FontMatrix", 6);
	if(nfm == 6 && fm[0] > 0.0)
		fd.upem = int (1.0/fm[0]);	# rounds
	(bb, nbb) := t1nums(clear, "/FontBBox", 4);
	if(nbb == 4 && bb[3] > bb[1]){
		fd.ascent = int bb[3];
		fd.descent = int bb[1];
	}

	leniv := 4;
	if((li := findbytes(priv, 0, "/lenIV")) >= 0)
		(leniv, nil) = t1int(priv, li + 6);

	# Subrs: dup i n RD <n bytes> NP
	subrs: array of array of byte;
	if((si := findbytes(priv, 0, "/Subrs")) >= 0){
		(n, p) := t1int(priv, si + 6);
		if(n > 0 && n < 65536)
			subrs = array[n] of array of byte;
		(nil, p) = t1tok(priv, p);	# array
		for(;;){
			tok: string;
			(tok, p) = t1tok(priv, p);
			if(tok == "dup"){
				i, ln: int;
				(i, p) = t1int(priv, p);
				(ln, p) = t1int(priv, p);
				(nil, p) = t1tok(priv, p);	# RD or -|
				p++;
				if(ln < 0 || p + ln > len priv)
					break;
				if(subrs != nil && i >= 0 && i < len subrs)
					subrs[i] = t1decrypt(priv[p:p+ln], 4330, leniv);
				p += ln;
			} else if(tok != "NP" && tok != "|" && tok != "noaccess" && tok != "put" && tok != "readonly")
				break;
		}
	}

	# CharStrings: /name n RD <n bytes> ND
	names: list of string;
	css: list of array of byte;
	ng := 0;
	if((ci := findbytes(priv, 0, "/CharStrings")) >= 0){
		p := findbytes(priv, ci, "begin");
		if(p >= 0)
			p += 5;
		while(p >= 0 && p < len priv){
			tok: string;
			(tok, p) = t1tok(priv, p);
			if(tok == nil || tok == "end")
				break;
			if(tok[0] != '/')
				continue;
			ln: int;
			(ln, p) = t1int(priv, p);
			(nil, p) = t1tok(priv, p);
			p++;
			if(ln < 0 || p + ln > len priv)
				break;
			names = tok[1:] :: names;
			css = t1decrypt(priv[p:p+ln], 4330, leniv) :: css;
			ng++;
			p += ln;
		}
	}
	if(ng == 0)
		return (nil, "Type 1: no CharStrings");
	# .notdef is glyph 0
	fd.names = array[ng] of string;
	fd.t1cs = array[ng] of array of byte;
	for(g := ng - 1; g >= 0; g--){
		fd.names[g] = hd names;
		fd.t1cs[g] = hd css;
		names = tl names;
		css = tl css;
	}
	for(g = 1; g < ng; g++)
		if(fd.names[g] == ".notdef"){
			(fd.names[0], fd.names[g]) = (fd.names[g], fd.names[0]);
			(fd.t1cs[0], fd.t1cs[g]) = (fd.t1cs[g], fd.t1cs[0]);
			break;
		}
	fd.t1subrs = subrs;
	fd.nglyphs = ng;

	# the built-in encoding, as codes to GIDs
	cmap := array[256] of { * => -1 };
	ei := findbytes(clear, 0, "/Encoding");
	if(ei >= 0 && (se := findbytes(clear[ei:], 0, "StandardEncoding")) >= 0 && se < 40){
		for(c := 0; c < 256; c++)
			if(stdsids[c] != 0)
				cmap[c] = fdnamedgid(fd, cffstd(stdsids[c]));
	} else if(ei >= 0){
		# dup code /name put, to the def that ends it
		p := ei + 9;
		for(;;){
			tok: string;
			(tok, p) = t1tok(clear, p);
			if(tok == nil || tok == "def" || tok == "readonly")
				break;
			if(tok != "dup")
				continue;
			c: int;
			(c, p) = t1int(clear, p);
			(tok, p) = t1tok(clear, p);
			if(c >= 0 && c < 256 && tok != nil && tok[0] == '/')
				cmap[c] = fdnamedgid(fd, tok[1:]);
		}
	}
	fd.ttfcmap = cmap;
	return (fd, nil);
}

catbytes(a, b: array of byte): array of byte
{
	if(a == nil)
		return b;
	c := array[len a + len b] of byte;
	c[0:] = a;
	c[len a:] = b;
	return c;
}

findbytes(d: array of byte, from: int, s: string): int
{
	n := len s;
	for(i := from; i + n <= len d; i++){
		j := 0;
		while(j < n && int d[i+j] == s[j])
			j++;
		if(j == n)
			return i;
	}
	return -1;
}

ishex(d: array of byte): int
{
	for(i := 0; i < 4; i++)
		if(hexval(int d[i]) < 0)
			return 0;
	return 1;
}

hexval(c: int): int
{
	if(c >= '0' && c <= '9')
		return c - '0';
	if(c >= 'a' && c <= 'f')
		return c - 'a' + 10;
	if(c >= 'A' && c <= 'F')
		return c - 'A' + 10;
	return -1;
}

unhex(d: array of byte): array of byte
{
	o := array[len d / 2] of byte;
	n := 0;
	hi := -1;
	for(i := 0; i < len d; i++){
		c := int d[i];
		if(c == ' ' || c == '\t' || c == '\r' || c == '\n')
			continue;
		v := hexval(c);
		if(v < 0)
			break;
		if(hi < 0)
			hi = v;
		else {
			o[n++] = byte (hi<<4 | v);
			hi = -1;
		}
	}
	return o[0:n];
}

# eexec (r 55665) and charstring (r 4330) decryption, the first skip
# bytes dropped (lenIV -1: a charstring not encrypted)
t1decrypt(d: array of byte, r, skip: int): array of byte
{
	if(skip < 0)
		return d;
	o := array[len d] of byte;
	for(i := 0; i < len d; i++){
		c := int d[i];
		o[i] = byte (c ^ (r >> 8));
		r = ((c + r) * 52845 + 22719) & 16rFFFF;
	}
	if(skip > len o)
		skip = len o;
	return o[skip:];
}

t1tok(d: array of byte, p: int): (string, int)
{
	while(p < len d && (int d[p] == ' ' || int d[p] == '\t' || int d[p] == '\r' || int d[p] == '\n'))
		p++;
	if(p >= len d)
		return (nil, p);
	s := p;
	p++;
	while(p < len d){
		c := int d[p];
		if(c == ' ' || c == '\t' || c == '\r' || c == '\n' || c == '/' || c == '[' || c == ']' || c == '{' || c == '}')
			break;
		p++;
	}
	return (string d[s:p], p);
}

t1int(d: array of byte, p: int): (int, int)
{
	(t, np) := t1tok(d, p);
	if(t == nil)
		return (-1, np);
	return (int t, np);
}

t1name(d: array of byte): string
{
	i := findbytes(d, 0, "/FontName");
	if(i < 0)
		return "Type1";
	(t, nil) := t1tok(d, i + 9);
	if(t != nil && t[0] == '/')
		return t[1:];
	return "Type1";
}

# up to n numbers in the [ ] after key
t1nums(d: array of byte, key: string, n: int): (array of real, int)
{
	v := array[n] of real;
	i := findbytes(d, 0, key);
	if(i < 0)
		return (v, 0);
	p := i + len key;
	while(p < len d && int d[p] != '[' && int d[p] != '{')
		p++;
	p++;
	k := 0;
	while(k < n){
		t: string;
		(t, p) = t1tok(d, p);
		if(t == nil || t == "]" || t == "}")
			break;
		v[k++] = real t;
	}
	return (v, k);
}

# A Type 1 charstring's outline, in font units.
T1state: adt {
	fd:	ref FaceData;
	st:	array of real;
	sp:	int;
	ps:	list of real;	# the PostScript stack callothersubr leaves
	x, y:	real;
	ox, oy:	real;	# where the outline is drawn from (an accent's place)
	width:	real;
	path:	list of ref PathSeg;
	open:	int;
	flex:	int;
	fx, fy:	real;	# where a flex begins
	flexpts:	list of (real, real);
	depth:	int;
	done:	int;
	left:	array of int;	# of MAXWORK, one for a glyph and its parts
};

t1outline(fd: ref FaceData, gid: int): ref GlyphOutline
{
	if(gid < 0 || gid >= len fd.t1cs)
		return nil;
	s := t1state(fd, 0.0, 0.0, array[] of {MAXWORK});
	t1run(s, fd.t1cs[gid]);
	if(s.open)
		s.path = ref PathSeg.Close :: s.path;
	return ref GlyphOutline(s.path, int s.width);
}

t1state(fd: ref FaceData, ox, oy: real, left: array of int): ref T1state
{
	return ref T1state(fd, array[64] of real, 0, nil, 0.0, 0.0, ox, oy, 0.0,
		nil, 0, 0, 0.0, 0.0, nil, 0, 0, left);
}

# seac: an accented character, the base and the accent from
# StandardEncoding, the accent's side bearing (asb) put at adx, ady
t1seac(s: ref T1state, asb, adx, ady: real, bchar, achar: int)
{
	if(bchar < 0 || bchar > 255 || achar < 0 || achar > 255)
		return;
	if(s.open){
		s.path = ref PathSeg.Close :: s.path;
		s.open = 0;
	}
	fd := s.fd;
	bg := fdnamedgid(fd, cffstd(stdsids[bchar]));
	ag := fdnamedgid(fd, cffstd(stdsids[achar]));
	if(bg >= 0)
		s.path = t1sub(s, fd.t1cs[bg], s.ox, s.oy);
	if(ag >= 0)
		s.path = t1sub(s, fd.t1cs[ag], s.ox + adx - asb, s.oy + ady);
}

# a part of a glyph drawn from another's charstring, put before the path
t1sub(s: ref T1state, cs: array of byte, ox, oy: real): list of ref PathSeg
{
	sub := t1state(s.fd, ox, oy, s.left);
	sub.depth = s.depth;
	t1run(sub, cs);
	if(sub.open)
		sub.path = ref PathSeg.Close :: sub.path;
	p := s.path;
	r: list of ref PathSeg;
	for(l := sub.path; l != nil; l = tl l)
		r = hd l :: r;
	for(; r != nil; r = tl r)
		p = hd r :: p;
	return p;
}

t1abscurve(s: ref T1state, p1, p2, p3: (real, real))
{
	(x1, y1) := p1;
	(x2, y2) := p2;
	(x3, y3) := p3;
	s.path = ref PathSeg.Curve(s.ox + x1, s.oy + y1, s.ox + x2, s.oy + y2, s.ox + x3, s.oy + y3) :: s.path;
	(s.x, s.y) = (x3, y3);
}

t1move(s: ref T1state)
{
	if(s.open)
		s.path = ref PathSeg.Close :: s.path;
	s.path = ref PathSeg.Move(s.ox + s.x, s.oy + s.y) :: s.path;
	s.open = 1;
}

t1line(s: ref T1state)
{
	if(!s.open)
		t1move(s);
	s.path = ref PathSeg.Line(s.ox + s.x, s.oy + s.y) :: s.path;
}

t1curve(s: ref T1state, dx1, dy1, dx2, dy2, dx3, dy3: real)
{
	if(!s.open)
		t1move(s);
	x1 := s.x + dx1;
	y1 := s.y + dy1;
	x2 := x1 + dx2;
	y2 := y1 + dy2;
	s.x = x2 + dx3;
	s.y = y2 + dy3;
	s.path = ref PathSeg.Curve(s.ox + x1, s.oy + y1, s.ox + x2, s.oy + y2, s.ox + s.x, s.oy + s.y) :: s.path;
}

t1run(s: ref T1state, cs: array of byte)
{
	if(cs == nil || s.depth > 10)
		return;
	s.depth++;
	st := s.st;
	for(i := 0; i < len cs && !s.done && s.left[0]-- > 0; ){
		v := int cs[i++];
		if(v >= 32){
			n: int;
			if(v <= 246)
				n = v - 139;
			else if(v <= 250){
				if(i >= len cs) break;
				n = (v - 247)*256 + int cs[i++] + 108;
			} else if(v <= 254){
				if(i >= len cs) break;
				n = -(v - 251)*256 - int cs[i++] - 108;
			} else {
				if(i + 4 > len cs) break;
				n = (int cs[i]<<24) | (int cs[i+1]<<16) | (int cs[i+2]<<8) | int cs[i+3];
				i += 4;
			}
			if(s.sp < len st)
				st[s.sp++] = real n;
			continue;
		}
		sp := s.sp;
		case v {
		1 or 3 =>	# hstem vstem
			;
		4 =>	# vmoveto
			if(sp >= 1){
				s.y += st[sp-1];
				t1moved(s);
			}
		5 =>	# rlineto
			if(sp >= 2){
				s.x += st[0];
				s.y += st[1];
				t1line(s);
			}
		6 =>	# hlineto
			if(sp >= 1){
				s.x += st[0];
				t1line(s);
			}
		7 =>	# vlineto
			if(sp >= 1){
				s.y += st[0];
				t1line(s);
			}
		8 =>	# rrcurveto
			if(sp >= 6)
				t1curve(s, st[0], st[1], st[2], st[3], st[4], st[5]);
		9 =>	# closepath
			if(s.open){
				s.path = ref PathSeg.Close :: s.path;
				s.open = 0;
			}
		10 =>	# callsubr
			if(sp >= 1){
				n := int st[sp-1];
				s.sp = sp - 1;
				if(s.fd.t1subrs != nil && n >= 0 && n < len s.fd.t1subrs)
					t1run(s, s.fd.t1subrs[n]);
				continue;
			}
		11 =>	# return
			s.depth--;
			return;
		12 =>
			if(i >= len cs) break;
			e := int cs[i++];
			case e {
			6 =>	# seac asb adx ady bchar achar
				if(sp >= 5){
					t1seac(s, st[0], st[1], st[2], int st[3], int st[4]);
					s.done = 1;
				}
			7 =>	# sbw sbx sby wx wy
				if(sp >= 4){
					s.x = st[0];
					s.y = st[1];
					s.width = st[2];
				}
			12 =>	# div
				if(sp >= 2){
					if(st[sp-1] != 0.0)
						st[sp-2] = st[sp-2] / st[sp-1];
					s.sp = sp - 1;
					continue;
				}
			16 =>	# callothersubr: args... n othersubr#
				if(sp >= 2){
					oth := int st[sp-1];
					n := int st[sp-2];
					sp -= 2;
					if(n < 0 || n > sp)
						n = sp;
					args := st[sp-n:sp];
					s.sp = sp - n;
					t1othersubr(s, oth, args);
					continue;
				}
			17 =>	# pop
				if(s.ps != nil){
					if(s.sp < len st)
						st[s.sp++] = hd s.ps;
					s.ps = tl s.ps;
				}
				continue;
			33 =>	# setcurrentpoint
				if(sp >= 2){
					s.x = st[0];
					s.y = st[1];
				}
			}
		13 =>	# hsbw sbx wx
			if(sp >= 2){
				s.x = st[0];
				s.y = 0.0;
				s.width = st[1];
			}
		14 =>	# endchar
			s.done = 1;
		21 =>	# rmoveto
			if(sp >= 2){
				s.x += st[sp-2];
				s.y += st[sp-1];
				t1moved(s);
			}
		22 =>	# hmoveto
			if(sp >= 1){
				s.x += st[sp-1];
				t1moved(s);
			}
		30 =>	# vhcurveto dy1 dx2 dy2 dx3
			if(sp >= 4)
				t1curve(s, 0.0, st[0], st[1], st[2], st[3], 0.0);
		31 =>	# hvcurveto dx1 dx2 dy2 dy3
			if(sp >= 4)
				t1curve(s, st[0], 0.0, st[1], st[2], 0.0, st[3]);
		}
		s.sp = 0;
	}
	s.depth--;
}

# a moveto: during a flex only the point is noted
t1moved(s: ref T1state)
{
	if(s.flex)
		return;
	t1move(s);
}

t1othersubr(s: ref T1state, oth: int, args: array of real)
{
	case oth {
	0 =>	# end of flex: from where it began, the two curves through
		# the six points after the reference point
		pts := array[7] of (real, real);
		n := 0;
		for(l := s.flexpts; l != nil; l = tl l)
			n++;
		s.flex = 0;
		if(n == 7){
			l = s.flexpts;
			for(k := 6; k >= 0; k--){
				pts[k] = hd l;
				l = tl l;
			}
			(s.x, s.y) = (s.fx, s.fy);
			if(!s.open)
				t1move(s);
			t1abscurve(s, pts[1], pts[2], pts[3]);
			t1abscurve(s, pts[4], pts[5], pts[6]);
		}
		s.flexpts = nil;
		# for the pop pop setcurrentpoint that follows
		s.ps = s.x :: s.y :: nil;
	1 =>	# start of flex
		s.flex = 1;
		s.flexpts = nil;
		s.fx = s.x;
		s.fy = s.y;
	2 =>	# a flex point
		s.flexpts = (s.x, s.y) :: s.flexpts;
	3 =>	# hint replacement: the subroutine number back, to be called
		s.ps = nil;
		if(len args >= 1)
			s.ps = args[0] :: nil;
	* =>
		s.ps = nil;
		for(k := 0; k < len args; k++)
			s.ps = args[k] :: s.ps;
	}
}

# ---- CFF parser ----

parsecff(data: array of byte): (ref FaceData, string)
{
	if(len data < 4)
		return (nil, "too short for CFF");

	# CFF header
	major := int data[0];
	# minor := int data[1];
	hdrsize := int data[2];
	if(major != 1)
		return (nil, sys->sprint("unsupported CFF version %d", major));

	pos := hdrsize;

	# Name INDEX
	(nameidx, np1, nerr) := parseindex(data, pos);
	if(nerr != nil)
		return (nil, "Name INDEX: " + nerr);
	pos = np1;

	fontname := "";
	if(nameidx.count > 0 && nameidx.item(0) != nil)
		fontname = string nameidx.item(0);

	# Top DICT INDEX
	(tdidx, np2, terr) := parseindex(data, pos);
	if(terr != nil)
		return (nil, "Top DICT INDEX: " + terr);
	pos = np2;

	if(tdidx.count < 1)
		return (nil, "no Top DICT");

	# Parse Top DICT
	td := parsetopdict(tdidx.item(0));
	td.fontname = fontname;

	# String INDEX: the glyph names beyond the standard strings
	(strings, np3, serr) := parseindex(data, pos);
	if(serr != nil)
		return (nil, "String INDEX: " + serr);
	pos = np3;

	# Global Subr INDEX
	(gsubrs, np4, gerr) := parseindex(data, pos);
	if(gerr != nil)
		return (nil, "Global Subr INDEX: " + gerr);

	# suppress unused warning
	if(np4 < 0) np4 = np4;

	# Parse CharStrings INDEX
	if(td.charstrings_off <= 0 || td.charstrings_off >= len data)
		return (nil, "bad CharStrings offset");
	(csidx, nil, cerr) := parseindex(data, td.charstrings_off);
	if(cerr != nil)
		return (nil, "CharStrings INDEX: " + cerr);

	nglyphs := csidx.count;

	# Parse charset (GID -> SID/CID mapping)
	cidmap: array of int;
	if(td.ros && td.charset_off > 0 && td.charset_off < len data)
		cidmap = parsecharset(data, td.charset_off, nglyphs);

	# Parse Private DICT
	privd: ref CffPrivateDict;
	lsubrs: ref CffIndex;
	if(td.private_size > 0 && td.private_off > 0 && td.private_off + td.private_size <= len data){
		pdata := data[td.private_off:td.private_off + td.private_size];
		privd = parseprivatedict(pdata);
		# Local subrs
		if(privd.subrs_off > 0){
			lsoff := td.private_off + privd.subrs_off;
			if(lsoff < len data){
				(ls, nil, lerr) := parseindex(data, lsoff);
				if(lerr == nil)
					lsubrs = ls;
			}
		}
	}

	# CID font handling
	iscid := td.ros;
	fdcount := 0;
	fdprivate: array of ref CffPrivateDict;
	fdlsubrs: array of ref CffIndex;
	fdsel: array of byte;

	if(iscid){
		# FDArray
		if(td.fdarray_off > 0 && td.fdarray_off < len data){
			(fdaidx, nil, faerr) := parseindex(data, td.fdarray_off);
			if(faerr == nil && fdaidx.count > 0){
				fdcount = fdaidx.count;
				fdprivate = array[fdcount] of ref CffPrivateDict;
				fdlsubrs = array[fdcount] of ref CffIndex;
				for(i := 0; i < fdcount; i++){
					fdict := parsetopdict(fdaidx.item(i));
					if(fdict.private_size > 0 && fdict.private_off > 0 &&
					   fdict.private_off + fdict.private_size <= len data){
						fpdata := data[fdict.private_off:fdict.private_off + fdict.private_size];
						fdprivate[i] = parseprivatedict(fpdata);
						if(fdprivate[i].subrs_off > 0){
							flsoff := fdict.private_off + fdprivate[i].subrs_off;
							if(flsoff < len data){
								(fls, nil, flerr) := parseindex(data, flsoff);
								if(flerr == nil)
									fdlsubrs[i] = fls;
							}
						}
					}
				}
			}
		}

		# FDSelect
		if(td.fdselect_off > 0 && td.fdselect_off < len data){
			fdsel = parsefdselect(data, td.fdselect_off, nglyphs);
		}
	}

	# For non-CID CFF fonts, build charcode→GID mapping from CFF encoding
	cffcmap: array of int;
	sids: array of int;
	if(!iscid){
		# Parse charset SIDs for use with encoding builder
		if(td.charset_off > 2 && td.charset_off < len data)
			sids = parsecharset_sids(data, td.charset_off, nglyphs);
		else if(td.charset_off == 0){
			# ISOAdobe: GID n is SID n
			sids = array[nglyphs] of int;
			for(i := 0; i < nglyphs; i++)
				sids[i] = i;
		}

		cffcmap = parsecffencoding(data, td.encoding_off, nglyphs, sids);
	}

	# Default metrics
	upem := 1000;
	ascent := td.ascent;
	descent := td.descent;
	if(ascent == 0) ascent = 800;
	if(descent == 0) descent = -200;

	fd := ref FaceData(
		data,
		nglyphs,
		upem,
		ascent,
		descent,
		fontname,
		csidx,
		gsubrs,
		privd,
		lsubrs,
		iscid,
		fdcount,
		fdprivate,
		fdlsubrs,
		fdsel,
		cidmap,
		0, nil, 0, 0, nil, cffcmap, nil,	# ttfcmap = cffcmap for charcode→GID
		0, 0,
		nil, nil,		# gsub, gpos
		nil, 0, 0, nil, nil,	# no variations
		sids, strings, nil, nil,
		nil, nil,
		nil,			# cmap32
		-1, 0
	);

	return (fd, nil);
}

# Parse a CFF INDEX structure
parseindex(data: array of byte, offset: int): (ref CffIndex, int, string)
{
	pos := offset;
	if(pos < 0 || pos > len data - 2)	# it may come from the font
		return (nil, 0, "truncated INDEX count");

	count := (int data[pos] << 8) | int data[pos+1];
	pos += 2;

	if(count == 0)
		return (ref CffIndex(0, nil, nil), pos, nil);

	if(pos >= len data)
		return (nil, 0, "truncated INDEX offSize");
	offsize := int data[pos];
	pos++;

	if(offsize < 1 || offsize > 4)
		return (nil, 0, sys->sprint("bad INDEX offSize %d", offsize));

	# Read offset array (count+1 entries)
	offsets := array[count + 1] of int;
	for(i := 0; i <= count; i++){
		if(pos + offsize > len data)
			return (nil, 0, "truncated INDEX offsets");
		v := 0;
		for(j := 0; j < offsize; j++)
			v = (v << 8) | int data[pos + j];
		offsets[i] = v;
		pos += offsize;
	}

	# Data starts at current pos, offsets are 1-based
	datastart := pos - 1;	# offsets are 1-based in CFF
	endpos := datastart + offsets[count];

	for(i = 0; i <= count; i++)
		offsets[i] += datastart;

	return (ref CffIndex(count, data, offsets), endpos, nil);
}

# Parse CFF Top DICT
parsetopdict(data: array of byte): ref CffTopDict
{
	td := ref CffTopDict(0, 0, 0, 0, 0, 0, 0, 0, "", 0, 0);
	if(data == nil || len data == 0)
		return td;

	operands: list of int;
	pos := 0;

	while(pos < len data){
		b0 := int data[pos];

		# Number: bytes 28-30 and 32-254 are number encodings in CFF DICT
		if(b0 >= 28 && b0 != 31){
			(val, np) := dictreadnum(data, pos);
			operands = val :: operands;
			pos = np;
			continue;
		}

		# Operator: bytes 0-27 and 31
		pos++;
		if(b0 == 12){
			if(pos >= len data) break;
			b1 := int data[pos]; pos++;
			op := 3000 + b1;
			case op {
			3030 =>	# ROS (12 30) — CIDFont
				td.ros = 1;
			3036 =>	# FDArray (12 36)
				td.fdarray_off = popint(operands);
			3037 =>	# FDSelect (12 37)
				td.fdselect_off = popint(operands);
			}
			operands = nil;
			continue;
		}

		case b0 {
		15 =>	# charset
			td.charset_off = popint(operands);
		16 =>	# Encoding
			td.encoding_off = popint(operands);
		17 =>	# CharStrings
			td.charstrings_off = popint(operands);
		18 =>	# Private (size, offset)
			if(operands != nil){
				td.private_off = hd operands;
				operands = tl operands;
			}
			if(operands != nil){
				td.private_size = hd operands;
				operands = tl operands;
			}
		}
		operands = nil;
	}

	return td;
}

# Parse CFF Private DICT
parseprivatedict(data: array of byte): ref CffPrivateDict
{
	pd := ref CffPrivateDict(0, 0, 0);
	if(data == nil || len data == 0)
		return pd;

	operands: list of int;
	pos := 0;

	while(pos < len data){
		b0 := int data[pos];

		# Number: bytes 28-30 and 32-254 are number encodings in CFF DICT
		if(b0 >= 28 && b0 != 31){
			(val, np) := dictreadnum(data, pos);
			operands = val :: operands;
			pos = np;
			continue;
		}

		pos++;
		if(b0 == 12){
			if(pos >= len data) break;
			pos++;	# skip 2nd byte
			operands = nil;
			continue;
		}

		case b0 {
		19 =>	# Subrs
			pd.subrs_off = popint(operands);
		20 =>	# defaultWidthX
			pd.defaultw = popint(operands);
		21 =>	# nominalWidthX
			pd.nominalw = popint(operands);
		}
		operands = nil;
	}

	return pd;
}

# Read a DICT number (integer or real encoded as integer)
dictreadnum(data: array of byte, pos: int): (int, int)
{
	if(pos >= len data)
		return (0, pos);

	b0 := int data[pos];
	pos++;

	if(b0 == 28){
		if(pos + 1 >= len data)
			return (0, pos);
		v := (int data[pos] << 8) | int data[pos+1];
		if(v & 16r8000) v -= 16r10000;
		return (v, pos + 2);
	}
	if(b0 == 29){
		if(pos + 3 >= len data)
			return (0, pos);
		v := (int data[pos] << 24) | (int data[pos+1] << 16) |
		     (int data[pos+2] << 8) | int data[pos+3];
		return (v, pos + 4);
	}
	if(b0 == 30){
		# Real number — skip nibbles until end sentinel
		while(pos < len data){
			b := int data[pos];
			pos++;
			n1 := (b >> 4) & 16rF;
			n2 := b & 16rF;
			if(n1 == 16rF || n2 == 16rF)
				break;
		}
		return (0, pos);	# return 0 for reals (we only need ints)
	}
	if(b0 >= 32 && b0 <= 246)
		return (b0 - 139, pos);
	if(b0 >= 247 && b0 <= 250){
		if(pos >= len data)
			return (0, pos);
		b1 := int data[pos]; pos++;
		return ((b0 - 247) * 256 + b1 + 108, pos);
	}
	if(b0 >= 251 && b0 <= 254){
		if(pos >= len data)
			return (0, pos);
		b1 := int data[pos]; pos++;
		return (-(b0 - 251) * 256 - b1 - 108, pos);
	}
	return (0, pos);
}

popint(operands: list of int): int
{
	if(operands == nil)
		return 0;
	return hd operands;
}

# Parse FDSelect (format 0 and 3)
parsefdselect(data: array of byte, offset, nglyphs: int): array of byte
{
	fdsel := array[nglyphs] of { * => byte 0 };
	if(offset >= len data)
		return fdsel;

	fmt := int data[offset];
	pos := offset + 1;

	case fmt {
	0 =>
		# Format 0: one byte per glyph
		for(i := 0; i < nglyphs && pos < len data; i++){
			fdsel[i] = data[pos];
			pos++;
		}
	3 =>
		# Format 3: ranges
		if(pos + 1 >= len data)
			return fdsel;
		nranges := (int data[pos] << 8) | int data[pos+1];
		pos += 2;
		for(i := 0; i < nranges; i++){
			if(pos + 2 >= len data) break;
			first := (int data[pos] << 8) | int data[pos+1];
			fd := int data[pos + 2];
			pos += 3;
			# Next range start (or sentinel)
			nextfirst := nglyphs;
			if(i + 1 < nranges && pos + 1 < len data)
				nextfirst = (int data[pos] << 8) | int data[pos+1];
			for(g := first; g < nextfirst && g < nglyphs; g++)
				fdsel[g] = byte fd;
		}
	}

	return fdsel;
}

# Parse CFF Encoding table and build charcode -> GID lookup.
# For non-CID CFF fonts, the encoding maps character codes (0-255) to GIDs.
# encoding_off: 0 = Standard Encoding, 1 = Expert Encoding, >1 = custom offset.
# charset: GID -> SID mapping from parsecharset_sids(), used for Standard Encoding.
parsecffencoding(data: array of byte, encoding_off, nglyphs: int,
	charset: array of int): array of int
{
	if(encoding_off <= 1){
		# Standard or Expert encoding — use charset SIDs to infer charcode mapping
		if(charset == nil)
			return nil;
		# For Standard Encoding, SIDs map to standard glyph names with known charcodes.
		# Build charcode -> GID from SID -> charcode for common glyphs.
		cmap := array[256] of { * => -1 };
		for(gid := 1; gid < nglyphs && gid < len charset; gid++){
			sid := charset[gid];
			cc := sidtocharcode(sid);
			if(cc >= 0 && cc < 256)
				cmap[cc] = gid;
		}
		return cmap;
	}

	# Custom encoding at offset
	if(encoding_off >= len data)
		return nil;

	fmt := int data[encoding_off] & 16r7F;	# high bit = supplement flag
	cmap := array[256] of { * => -1 };

	case fmt {
	0 =>
		# Format 0: nCodes followed by code bytes (code[i] = charcode for GID i+1)
		if(encoding_off + 1 >= len data)
			return nil;
		ncodes := int data[encoding_off + 1];
		for(i := 0; i < ncodes; i++){
			if(encoding_off + 2 + i >= len data)
				break;
			code := int data[encoding_off + 2 + i];
			gid := i + 1;
			if(gid < nglyphs && code < 256)
				cmap[code] = gid;
		}
	1 =>
		# Format 1: nRanges of (first, nLeft) for sequential GIDs
		if(encoding_off + 1 >= len data)
			return nil;
		nranges := int data[encoding_off + 1];
		gid := 1;
		for(i := 0; i < nranges; i++){
			roff := encoding_off + 2 + i * 2;
			if(roff + 1 >= len data)
				break;
			first := int data[roff];
			nleft := int data[roff + 1];
			for(j := 0; j <= nleft; j++){
				code := first + j;
				if(gid < nglyphs && code < 256)
					cmap[code] = gid;
				gid++;
			}
		}
	* =>
		return nil;
	}

	return cmap;
}

# Map CFF Standard SID to ASCII character code for common glyphs.
# SIDs 0-390 are standard strings defined in CFF spec Appendix A.
# SIDs 1-95 map linearly to ASCII 32-126:
#   SID 1=space(32), SID 34=A(65), SID 54=U(85), SID 66=a(97), SID 95=tilde(126)
sidtocharcode(sid: int): int
{
	if(sid >= 1 && sid <= 95)
		return sid + 31;
	return -1;
}

# Build GID->SID array from charset (for use with encoding builder).
# Unlike parsecharset() which builds CID->GID reverse map, this returns
# the forward GID->SID mapping.
parsecharset_sids(data: array of byte, offset, nglyphs: int): array of int
{
	if(offset >= len data)
		return nil;

	sids := array[nglyphs] of { * => 0 };
	fmt := int data[offset];
	pos := offset + 1;

	case fmt {
	0 =>
		for(gid := 1; gid < nglyphs; gid++){
			if(pos + 1 >= len data) break;
			sids[gid] = (int data[pos] << 8) | int data[pos+1];
			pos += 2;
		}
	1 =>
		gid := 1;
		while(gid < nglyphs && pos + 2 < len data){
			first := (int data[pos] << 8) | int data[pos+1];
			nleft := int data[pos+2];
			pos += 3;
			for(j := 0; j <= nleft && gid < nglyphs; j++){
				sids[gid] = first + j;
				gid++;
			}
		}
	2 =>
		gid := 1;
		while(gid < nglyphs && pos + 3 < len data){
			first := (int data[pos] << 8) | int data[pos+1];
			nleft := (int data[pos+2] << 8) | int data[pos+3];
			pos += 4;
			for(j := 0; j <= nleft && gid < nglyphs; j++){
				sids[gid] = first + j;
				gid++;
			}
		}
	* =>
		return nil;
	}

	return sids;
}

# Parse CFF charset table and build a CID->GID reverse map.
# For CID-keyed fonts, the charset maps GID -> CID.
# We invert it to CID -> GID for efficient lookup during rendering.
parsecharset(data: array of byte, offset, nglyphs: int): array of int
{
	if(offset >= len data)
		return nil;

	# Build GID -> CID array first
	gidtocid := array[nglyphs] of { * => 0 };
	# GID 0 is always .notdef (CID 0)
	maxcid := 0;

	fmt := int data[offset];
	pos := offset + 1;

	case fmt {
	0 =>
		# Format 0: one 2-byte SID/CID per glyph (starting at GID 1)
		for(gid := 1; gid < nglyphs; gid++){
			if(pos + 1 >= len data) break;
			cid := (int data[pos] << 8) | int data[pos+1];
			pos += 2;
			gidtocid[gid] = cid;
			if(cid > maxcid) maxcid = cid;
		}
	1 =>
		# Format 1: ranges with 1-byte count
		gid := 1;
		while(gid < nglyphs && pos + 2 < len data){
			first := (int data[pos] << 8) | int data[pos+1];
			nleft := int data[pos+2];
			pos += 3;
			for(j := 0; j <= nleft && gid < nglyphs; j++){
				cid := first + j;
				gidtocid[gid] = cid;
				if(cid > maxcid) maxcid = cid;
				gid++;
			}
		}
	2 =>
		# Format 2: ranges with 2-byte count
		gid := 1;
		while(gid < nglyphs && pos + 3 < len data){
			first := (int data[pos] << 8) | int data[pos+1];
			nleft := (int data[pos+2] << 8) | int data[pos+3];
			pos += 4;
			for(j := 0; j <= nleft && gid < nglyphs; j++){
				cid := first + j;
				gidtocid[gid] = cid;
				if(cid > maxcid) maxcid = cid;
				gid++;
			}
		}
	* =>
		return nil;	# unknown format
	}

	# Build reverse map: CID -> GID
	cidmap := array[maxcid + 1] of { * => -1 };
	cidmap[0] = 0;	# .notdef
	for(gid := 1; gid < nglyphs; gid++){
		cid := gidtocid[gid];
		if(cid >= 0 && cid <= maxcid)
			cidmap[cid] = gid;
	}

	return cidmap;
}

# ---- TrueType / OpenType sfnt parsing ----

# The numbers of a table.  A font's offsets are its own to say, and may
# lead anywhere: past the end of it is 0.
getu16be(data: array of byte, off: int): int
{
	if(off < 0 || off > len data - 2)
		return 0;
	return (int data[off] << 8) | int data[off+1];
}

# a descent, which is below the baseline whatever its sign
below(v: int): int
{
	if(v > 0)
		return -v;
	return v;
}

geti16be(data: array of byte, off: int): int
{
	if(off < 0 || off > len data - 2)
		return 0;
	v := (int data[off] << 8) | int data[off+1];
	if(v >= 16r8000)
		v -= 16r10000;
	return v;
}

geti8(data: array of byte, off: int): int
{
	if(off < 0 || off > len data - 1)
		return 0;
	v := int data[off];
	if(v >= 16r80)
		v -= 16r100;
	return v;
}

getu32be(data: array of byte, off: int): int
{
	if(off < 0 || off > len data - 4)
		return 0;
	return (int data[off] << 24) | (int data[off+1] << 16) |
		(int data[off+2] << 8) | int data[off+3];
}

getf2dot14(data: array of byte, off: int): real
{
	v := geti16be(data, off);
	return real v / 16384.0;
}

# Parse TrueType sfnt font data
parsettf(data: array of byte): (ref FaceData, string)
{
	if(len data >= 12 && string data[0:4] == "OTTO")
		return parseotf(data);
	if(len data < 12)
		return (nil, "data too small for sfnt");

	numtables := getu16be(data, 4);
	if(numtables < 1 || numtables > 256)
		return (nil, "bad sfnt table count");

	# Parse table directory
	glyfoff := 0; glyflen := 0;
	locaoff := 0;
	headoff := 0;
	maxpoff := 0;
	cmapoff := 0; cmaplen := 0;
	hheaoff := 0;
	hmtxoff := 0;
	kernoff := 0;
	gsuboff := 0;
	gposoff := 0;
	nameoff := 0;
	fvaroff := 0;
	avaroff := 0;
	gvaroff := 0;

	for(i := 0; i < numtables; i++){
		toff := 12 + i * 16;
		if(toff + 16 > len data)
			break;
		tag := string data[toff:toff+4];
		tableoff := getu32be(data, toff + 8);
		tablelen := getu32be(data, toff + 12);
		case tag {
		"glyf" =>
			glyfoff = tableoff; glyflen = tablelen;
		"loca" =>
			locaoff = tableoff;
		"head" =>
			headoff = tableoff;
		"maxp" =>
			maxpoff = tableoff;
		"cmap" =>
			cmapoff = tableoff; cmaplen = tablelen;
		"hhea" =>
			hheaoff = tableoff;
		"hmtx" =>
			hmtxoff = tableoff;
		"name" =>
			nameoff = tableoff;
		"kern" =>
			kernoff = tableoff;
		"GSUB" =>
			gsuboff = tableoff;
		"GPOS" =>
			gposoff = tableoff;
		"fvar" =>
			fvaroff = tableoff;
		"avar" =>
			avaroff = tableoff;
		"gvar" =>
			gvaroff = tableoff;
		}
	}

	if(glyfoff == 0 || locaoff == 0 || headoff == 0 || maxpoff == 0)
		return (nil, "missing required TrueType tables");

	# Parse head table
	if(headoff + 54 > len data)
		return (nil, "head table truncated");
	upem := getu16be(data, headoff + 18);
	if(upem == 0) upem = 1000;
	indexToLocFormat := geti16be(data, headoff + 50);
	if(indexToLocFormat != 0 && indexToLocFormat != 1)
		indexToLocFormat = 1;	# default to long format for safety

	# Parse maxp table
	if(maxpoff + 6 > len data)
		return (nil, "maxp table truncated");
	nglyphs := getu16be(data, maxpoff + 4);
	if(nglyphs == 0)
		return (nil, "no glyphs");

	# Parse hhea for metrics
	numhmetrics := 0;
	ascent := 0;
	descent := 0;
	if(hheaoff != 0 && hheaoff + 36 <= len data){
		(ascent, descent, nil) = linemetrics(data, hheaoff);
		numhmetrics = getu16be(data, hheaoff + 34);
	}
	if(descent == 0 && ascent == 0) descent = -int (real upem * 0.2);	# (one may have none)
	if(ascent == 0) ascent = int (real upem * 0.8);

	# Parse loca table
	locaoffs := array[nglyphs + 1] of { * => 0 };
	if(indexToLocFormat == 0){
		# Short format: uint16 offsets * 2
		for(i = 0; i <= nglyphs && locaoff + i*2 + 1 < len data; i++)
			locaoffs[i] = getu16be(data, locaoff + i*2) * 2;
	} else {
		# Long format: uint32 offsets
		for(i = 0; i <= nglyphs && locaoff + i*4 + 3 < len data; i++)
			locaoffs[i] = getu32be(data, locaoff + i*4);
	}
	# an offset past the font's data is its end: a glyph there is
	# empty.  (A long one with its top bit set was negative, and the
	# glyph read before the data: "array bounds error"; added to the
	# table's place a large one wraps an int.)
	for(i = 0; i <= nglyphs; i++)
		if(locaoffs[i] < 0 || locaoffs[i] > len data - glyfoff)
			locaoffs[i] = len data - glyfoff;

	# Parse hmtx table (advance widths)
	ttfwidths := array[nglyphs] of { * => 0 };
	lastwidth := 0;
	if(hmtxoff != 0){
		for(i = 0; i < numhmetrics && i < nglyphs && hmtxoff + i*4 + 1 < len data; i++){
			ttfwidths[i] = getu16be(data, hmtxoff + i*4);
			lastwidth = ttfwidths[i];
		}
		for(i = numhmetrics; i < nglyphs; i++)
			ttfwidths[i] = lastwidth;
	}

	# Parse cmap table
	ttfcmap: array of int;
	cmap32: array of (int, int, int);
	if(cmapoff != 0 && cmaplen > 0)
		(ttfcmap, cmap32) = parsettfcmap(data, cmapoff, cmaplen);

	# 'kern' (version 0): the first horizontal format 0 subtable
	kernpairs := 0;
	nkern := 0;
	if(kernoff != 0 && kernoff + 4 <= len data && getu16be(data, kernoff) == 0) {
		nt := getu16be(data, kernoff + 2);
		st := kernoff + 4;
		for(i = 0; i < nt && st + 14 <= len data; i++) {
			slen := getu16be(data, st + 2);
			cov := getu16be(data, st + 4);
			# format 0, horizontal, not minimum or cross-stream
			if((cov >> 8) == 0 && (cov & 16r7) == 1) {
				n := getu16be(data, st + 6);
				if(st + 14 + n*6 <= len data) {
					kernpairs = st + 14;
					nkern = n;
				}
				break;
			}
			if(slen <= 0)
				break;
			st += slen;
		}
	}

	# Get font name
	fontname := "TrueType";
	if(nameoff != 0)
		fontname = parsettfname(data, nameoff);

	fd := ref FaceData(
		nil,			# cffdata
		nglyphs,
		upem,
		ascent,
		descent,
		fontname,
		nil,			# charstrings
		nil,			# gsubrs
		nil,			# privdict
		nil,			# lsubrs
		0,			# iscid
		0,			# fdcount
		nil,			# fdprivate
		nil,			# fdlsubrs
		nil,			# fdselect
		nil,			# cidmap
		1,			# isttf
		data,			# ttfdata
		glyfoff,
		glyflen,
		locaoffs,
		ttfcmap,
		ttfwidths,
		kernpairs,
		nkern,
		parsegsub(data, gsuboff, 7),
		parsegsub(data, gposoff, 9),
		parsefvar(data, fvaroff),
		avaroff,
		gvaroff,
		nil,
		nil,
		nil, nil, nil, nil,	# no glyph names
		nil, nil,
		cmap32,			# cmap32
		-1, 0
	);

	return (fd, nil);
}

# OpenType with CFF outlines: the glyphs from the 'CFF ' table, the
# character mapping and vertical metrics from the sfnt's own tables
parseotf(data: array of byte): (ref FaceData, string)
{
	ntab := getu16be(data, 4);
	cffoff, cfflen, cmapoff, cmaplen, headoff, hheaoff, gsuboff, gposoff: int;
	cffoff = cfflen = cmapoff = cmaplen = headoff = hheaoff = gsuboff = gposoff = 0;
	for(i := 0; i < ntab; i++) {
		e := 12 + i*16;
		if(e + 16 > len data)
			break;
		off := getu32be(data, e + 8);
		ln := getu32be(data, e + 12);
		if(off < 0 || ln < 0 || off + ln > len data)
			continue;
		case string data[e:e+4] {
		"CFF " =>	(cffoff, cfflen) = (off, ln);
		"cmap" =>	(cmapoff, cmaplen) = (off, ln);
		"head" =>	headoff = off;
		"hhea" =>	hheaoff = off;
		"GSUB" =>	gsuboff = off;
		"GPOS" =>	gposoff = off;
		}
	}
	if(cfflen == 0)
		return (nil, "OpenType font without CFF outlines (CFF2 is not supported)");
	(fd, err) := parsecff(data[cffoff:cffoff + cfflen]);
	if(fd == nil)
		return (nil, err);
	fd.ttfdata = data;	# its tables, for OS/2 (isttf stays 0: the outlines are CFF's)
	fd.gsub = parsegsub(data, gsuboff, 7);
	fd.gpos = parsegsub(data, gposoff, 9);
	if(cmaplen > 0)
		(fd.ttfcmap, fd.cmap32) = parsettfcmap(data, cmapoff, cmaplen);
	if(headoff != 0 && hheaoff != 0 && hheaoff + 8 <= len data) {
		upem := getu16be(data, headoff + 18);
		if(upem > 0) {
			# head's units are the outlines' (an OpenType CFF's FontMatrix
			# is 1/unitsPerEm), not the 1000 a bare CFF program assumes
			fd.upem = upem;
			(fd.ascent, fd.descent, nil) = linemetrics(data, hheaoff);
		}
	}
	return (fd, nil);
}

# Parse cmap table — build charcode → GID lookup: the Basic
# Multilingual Plane as an array, and a format 12 table's groups past it
parsettfcmap(data: array of byte, cmapoff, cmaplen: int): (array of int, array of (int, int, int))
{
	if(cmapoff + 4 > len data)
		return (nil, nil);

	numsubtables := getu16be(data, cmapoff + 2);

	# Find best subtable
	bestoff := 0;
	bestprio := 0;
	for(i := 0; i < numsubtables; i++){
		recoff := cmapoff + 4 + i * 8;
		if(recoff + 8 > len data)
			break;
		platformID := getu16be(data, recoff);
		encodingID := getu16be(data, recoff + 2);
		subtableoff := getu32be(data, recoff + 4);
		# the whole of Unicode first (format 12, as emoji need)
		if(subtableoff < 0 || subtableoff > len data - cmapoff - 2)
			continue;
		sf := getu16be(data, cmapoff + subtableoff);
		prio := 0;
		if(sf == 12 && (platformID == 3 && encodingID == 10 || platformID == 0)) prio = 6;
		else if(platformID == 3 && encodingID == 1) prio = 4;
		else if(platformID == 0) prio = 3;
		else if(platformID == 1 && encodingID == 0) prio = 2;
		else prio = 1;
		if(prio > bestprio){
			bestprio = prio;
			bestoff = cmapoff + subtableoff;
		}
	}

	if(bestoff == 0 || bestoff + 2 > len data)
		return (nil, nil);

	format := getu16be(data, bestoff);
	case format {
	0 =>
		return (parsecmapfmt0(data, bestoff), nil);
	4 =>
		return (parsecmapfmt4(data, bestoff), nil);
	6 =>
		return (parsecmapfmt6(data, bestoff), nil);
	12 =>
		return parsecmapfmt12(data, bestoff);
	* =>
		return (nil, nil);
	}
}

# cmap format 12: segmented coverage, 32-bit codes in groups of
# (first, last, first GID); the BMP's in the array, the rest kept as groups
MAXGROUPS: con 65536;
parsecmapfmt12(data: array of byte, off: int): (array of int, array of (int, int, int))
{
	if(off + 16 > len data)
		return (nil, nil);
	ngroups := getu32be(data, off + 12);
	if(ngroups < 0 || ngroups > MAXGROUPS || off + 16 + ngroups*12 > len data)
		return (nil, nil);
	maxcode := 255;
	nbig := 0;
	for(i := 0; i < ngroups; i++) {
		g := off + 16 + i*12;
		first := getu32be(data, g);
		last := getu32be(data, g + 4);
		if(first < 0 || last < first || last > 16r10FFFF)
			continue;
		if(first <= 16rFFFF) {
			e := last;
			if(e > 16rFFFF)
				e = 16rFFFF;
			if(e > maxcode)
				maxcode = e;
		}
		if(last > 16rFFFF)
			nbig++;
	}
	cmap := array[maxcode + 1] of { * => -1 };
	big32 := array[nbig] of (int, int, int);
	nb := 0;
	left := MAXCODES;
	for(i = 0; i < ngroups; i++) {
		g := off + 16 + i*12;
		first := getu32be(data, g);
		last := getu32be(data, g + 4);
		gid := getu32be(data, g + 8);
		if(first < 0 || last < first || last > 16r10FFFF || gid < 0)
			continue;
		for(c := first; c <= last && c <= maxcode && left-- > 0; c++)
			if(gid + (c - first) > 0)
				cmap[c] = gid + (c - first);
		if(last > 16rFFFF && nb < nbig) {
			f := first;
			if(f <= 16rFFFF) {
				gid += 16r10000 - f;
				f = 16r10000;
			}
			big32[nb++] = (f, last, gid);
		}
	}
	big32 = big32[0:nb];
	# by first code, for the search (a font should have them so already)
	for(gap := nb / 2; gap > 0; gap /= 2)
		for(i = gap; i < nb; i++)
			for(j := i; j >= gap && big32[j-gap].t0 > big32[j].t0; j -= gap)
				(big32[j-gap], big32[j]) = (big32[j], big32[j-gap]);
	return (cmap, big32);
}

# the GID a format 12 table's groups give a code past U+FFFF, else -1
cmap32gid(g: array of (int, int, int), c: int): int
{
	lo := 0;
	hi := len g;
	while(lo < hi) {
		m := (lo + hi) / 2;
		(first, last, gid) := g[m];
		if(c < first)
			hi = m;
		else if(c > last)
			lo = m + 1;
		else
			return gid + (c - first);
	}
	return -1;
}

# cmap format 0: byte encoding table (256 entries)
parsecmapfmt0(data: array of byte, off: int): array of int
{
	if(off + 262 > len data)
		return nil;
	cmap := array[256] of { * => -1 };
	for(i := 0; i < 256; i++)
		cmap[i] = int data[off + 6 + i];
	return cmap;
}

# cmap format 4: segment mapping
parsecmapfmt4(data: array of byte, off: int): array of int
{
	if(off + 14 > len data)
		return nil;
	segCountX2 := getu16be(data, off + 6);
	segCount := segCountX2 / 2;
	if(segCount == 0 || off + 14 + segCount * 8 > len data)
		return nil;

	endCodeOff := off + 14;
	startCodeOff := endCodeOff + segCount*2 + 2;	# +2 for reservedPad
	idDeltaOff := startCodeOff + segCount*2;
	idRangeOff := idDeltaOff + segCount*2;

	# Determine max code for array sizing
	maxcode := 0;
	for(i := 0; i < segCount; i++){
		ec := getu16be(data, endCodeOff + i*2);
		if(ec > maxcode && ec < 16rFFFF)
			maxcode = ec;
	}
	if(maxcode == 0) maxcode = 255;
	cmapsize := maxcode + 1;
	if(cmapsize > 65536) cmapsize = 65536;

	cmap := array[cmapsize] of { * => -1 };
	left := MAXCODES;
	for(i = 0; i < segCount; i++){
		startCode := getu16be(data, startCodeOff + i*2);
		endCode := getu16be(data, endCodeOff + i*2);
		idDelta := geti16be(data, idDeltaOff + i*2);
		idRangeOffset := getu16be(data, idRangeOff + i*2);

		if(startCode == 16rFFFF)
			break;

		for(c := startCode; c <= endCode && c < cmapsize && left-- > 0; c++){
			gid := 0;
			if(idRangeOffset == 0){
				gid = (c + idDelta) & 16rFFFF;
			} else {
				gidoff := idRangeOff + i*2 + idRangeOffset + (c - startCode)*2;
				if(gidoff + 1 < len data){
					gid = getu16be(data, gidoff);
					if(gid != 0)
						gid = (gid + idDelta) & 16rFFFF;
				}
			}
			if(gid > 0)
				cmap[c] = gid;
		}
	}
	return cmap;
}

# cmap format 6: trimmed table mapping
parsecmapfmt6(data: array of byte, off: int): array of int
{
	if(off + 10 > len data)
		return nil;
	firstCode := getu16be(data, off + 6);
	entryCount := getu16be(data, off + 8);
	if(off + 10 + entryCount*2 > len data)
		return nil;

	cmapsize := firstCode + entryCount;
	if(cmapsize > 65536) cmapsize = 65536;
	cmap := array[cmapsize] of { * => -1 };
	for(i := 0; i < entryCount && firstCode + i < cmapsize; i++)
		cmap[firstCode + i] = getu16be(data, off + 10 + i*2);
	return cmap;
}

# Parse TrueType name table for font name
parsettfname(data: array of byte, nameoff: int): string
{
	if(nameoff + 6 > len data)
		return "TrueType";
	count := getu16be(data, nameoff + 2);
	stringoff := nameoff + getu16be(data, nameoff + 4);

	# Look for name ID 4 (Full Name) then 1 (Family Name)
	for(pass := 0; pass < 2; pass++){
		target := 4;
		if(pass == 1) target = 1;
		for(i := 0; i < count; i++){
			recoff := nameoff + 6 + i * 12;
			if(recoff + 12 > len data)
				break;
			platformID := getu16be(data, recoff);
			nameID := getu16be(data, recoff + 6);
			slen := getu16be(data, recoff + 8);
			soff := getu16be(data, recoff + 10);
			if(nameID != target)
				continue;
			noff := stringoff + soff;
			if(noff + slen > len data)
				continue;
			if(platformID == 1){
				# Mac Roman: single-byte
				s := "";
				for(j := 0; j < slen; j++)
					s[len s] = int data[noff + j];
				return s;
			}
			if(platformID == 3 || platformID == 0){
				# Windows/Unicode: big-endian UTF-16
				s := "";
				for(j := 0; j + 1 < slen; j += 2){
					ch := getu16be(data, noff + j);
					if(ch > 0 && ch < 16rFFFF)
						s[len s] = ch;
				}
				if(len s > 0)
					return s;
			}
		}
	}
	return "TrueType";
}

# ---- TrueType glyph outline extraction ----

getttfoutline(fd: ref FaceData, gid: int): ref GlyphOutline
{
	return getttfglyphrecur(fd, gid, 0, array[] of {MAXWORK});
}

# left: what is left of MAXWORK, for the glyph and all it is made of
getttfglyphrecur(fd: ref FaceData, gid: int, depth: int, left: array of int): ref GlyphOutline
{
	if(depth > 10 || left[0] <= 0 || gid < 0 || gid >= fd.nglyphs)
		return nil;
	if(fd.locaoffs == nil || gid + 1 >= len fd.locaoffs)
		return nil;

	off := fd.glyfoff + fd.locaoffs[gid];
	nextoff := fd.glyfoff + fd.locaoffs[gid + 1];

	# Advance width
	w := 0;
	if(fd.ttfwidths != nil && gid < len fd.ttfwidths)
		w = fd.ttfwidths[gid];

	# Empty glyph (space, etc.)
	if(off < 0 || off >= nextoff || off + 10 > len fd.ttfdata)
		return ref GlyphOutline(nil, w);

	data := fd.ttfdata;
	ncontours := geti16be(data, off);

	if(ncontours >= 0)
		return parsesimpleglyph(fd, gid, data, off, ncontours, w);
	return parsecompositeglyph(fd, gid, data, off, w, depth, left);
}

# Parse a simple TrueType glyph
parsesimpleglyph(fd: ref FaceData, gid: int, data: array of byte, off, ncontours, advwidth: int): ref GlyphOutline
{
	if(ncontours == 0)
		return ref GlyphOutline(nil, advwidth);

	pos := off + 10;	# skip header (numberOfContours + bbox)

	# Read endPtsOfContours
	if(pos + ncontours * 2 > len data)
		return ref GlyphOutline(nil, advwidth);
	endpts := array[ncontours] of { * => 0 };
	for(i := 0; i < ncontours; i++){
		endpts[i] = getu16be(data, pos);
		pos += 2;
		# in increasing order (the points are as many as the last
		# says): a contour ending past them was read past its arrays
		# (a web font on www.sanook.com, painted in Xenith)
		if(i > 0 && endpts[i] <= endpts[i-1])
			return ref GlyphOutline(nil, advwidth);
	}

	npoints := endpts[ncontours - 1] + 1;
	if(npoints <= 0 || npoints > 16384)
		return ref GlyphOutline(nil, advwidth);

	# Skip instructions
	if(pos + 2 > len data)
		return ref GlyphOutline(nil, advwidth);
	instlen := getu16be(data, pos);
	pos += 2 + instlen;

	# Read flags (packed with repeat)
	pflags := array[npoints] of { * => 0 };
	fi := 0;
	while(fi < npoints && pos < len data){
		f := int data[pos]; pos++;
		pflags[fi] = f; fi++;
		if(f & 16r08){	# REPEAT
			if(pos >= len data) break;
			rcount := int data[pos]; pos++;
			for(r := 0; r < rcount && fi < npoints; r++){
				pflags[fi] = f;
				fi++;
			}
		}
	}

	# Read X coordinates (deltas → cumulative)
	xcoords := array[npoints] of { * => 0 };
	xval := 0;
	for(i = 0; i < npoints; i++){
		f := pflags[i];
		if(f & 16r02){	# X_SHORT
			if(pos >= len data) break;
			dx := int data[pos]; pos++;
			if(!(f & 16r10))	# negative
				dx = -dx;
			xval += dx;
		} else if(!(f & 16r10)){	# 2-byte signed delta
			if(pos + 1 >= len data) break;
			xval += geti16be(data, pos); pos += 2;
		}
		# else: same as previous (delta = 0)
		xcoords[i] = xval;
	}

	# Read Y coordinates
	ycoords := array[npoints] of { * => 0 };
	yval := 0;
	for(i = 0; i < npoints; i++){
		f := pflags[i];
		if(f & 16r04){	# Y_SHORT
			if(pos >= len data) break;
			dy := int data[pos]; pos++;
			if(!(f & 16r20))	# negative
				dy = -dy;
			yval += dy;
		} else if(!(f & 16r20)){	# 2-byte signed delta
			if(pos + 1 >= len data) break;
			yval += geti16be(data, pos); pos += 2;
		}
		ycoords[i] = yval;
	}

	# an instance of a variable font: the points moved by its deltas
	if(fd.coords != nil) {
		(dx, dy) := glyphdeltas(fd, gid, npoints, endpts, xcoords, ycoords);
		if(dx != nil) {
			# the left phantom point is the origin: the outline moves
			# against it, and the advance is the phantoms' distance
			d0 := dx[npoints];
			for(i = 0; i < npoints; i++) {
				xcoords[i] = int (real xcoords[i] + dx[i] - d0);	# (int rounds)
				ycoords[i] = int (real ycoords[i] + dy[i]);
			}
			advwidth = int (real advwidth + dx[npoints+1] - d0);
		}
	}

	# Build PathSeg list from contours
	path: list of ref PathSeg;
	startpt := 0;
	for(ci := 0; ci < ncontours; ci++){
		endpt := endpts[ci];
		npts := endpt - startpt + 1;
		if(npts >= 2)
			path = ttfcontourpath(xcoords, ycoords, pflags, startpt, endpt, path);
		startpt = endpt + 1;
	}
	return ref GlyphOutline(path, advwidth);
}

# Convert a TrueType contour to PathSeg list segments (quadratic → cubic)
ttfcontourpath(xc, yc, flags: array of int, startpt, endpt: int,
	path: list of ref PathSeg): list of ref PathSeg
{
	npts := endpt - startpt + 1;

	# Find first on-curve point
	firstoncurve := -1;
	for(i := 0; i < npts; i++){
		if(flags[startpt + i] & 1){
			firstoncurve = i;
			break;
		}
	}

	# Starting position
	sx, sy: real;
	startidx: int;
	if(firstoncurve >= 0){
		startidx = firstoncurve;
		sx = real xc[startpt + startidx];
		sy = real yc[startpt + startidx];
	} else {
		# All off-curve: start at midpoint of first and last
		sx = (real xc[startpt] + real xc[endpt]) / 2.0;
		sy = (real yc[startpt] + real yc[endpt]) / 2.0;
		startidx = 0;
	}

	path = ref PathSeg.Move(sx, sy) :: path;
	curx := sx;
	cury := sy;

	i = 1;
	while(i < npts){
		idx := startpt + (startidx + i) % npts;
		oncurve := flags[idx] & 1;
		px := real xc[idx];
		py := real yc[idx];

		if(oncurve){
			path = ref PathSeg.Line(px, py) :: path;
			curx = px;
			cury = py;
			i++;
		} else {
			# Off-curve control point; determine endpoint
			nextidx := startpt + (startidx + i + 1) % npts;
			nextoncurve := flags[nextidx] & 1;
			endx, endy: real;

			if(nextoncurve){
				endx = real xc[nextidx];
				endy = real yc[nextidx];
				i += 2;
			} else {
				# Implied on-curve at midpoint of consecutive off-curves
				endx = (px + real xc[nextidx]) / 2.0;
				endy = (py + real yc[nextidx]) / 2.0;
				i++;
			}

			# Quadratic → Cubic bezier conversion
			c1x := curx + 2.0/3.0 * (px - curx);
			c1y := cury + 2.0/3.0 * (py - cury);
			c2x := endx + 2.0/3.0 * (px - endx);
			c2y := endy + 2.0/3.0 * (py - endy);

			path = ref PathSeg.Curve(c1x, c1y, c2x, c2y, endx, endy) :: path;
			curx = endx;
			cury = endy;
		}
	}

	path = ref PathSeg.Close :: path;
	return path;
}

# Parse a composite TrueType glyph
parsecompositeglyph(fd: ref FaceData, gid: int, data: array of byte,
	off, advwidth, depth: int, left: array of int): ref GlyphOutline
{
	pos := off + 10;	# skip header + bbox
	path: list of ref PathSeg;
	# an instance: each component's offset is a point the deltas move,
	# and the four phantom points follow them
	cdx, cdy: array of real;
	if(fd.coords != nil) {
		nc := ncomponents(data, off);
		(cdx, cdy) = glyphdeltas(fd, gid, nc, nil, nil, nil);
		if(cdx != nil)
			advwidth = int (real advwidth + cdx[nc+1] - cdx[nc]);
	}
	ci := 0;

	for(;;){
		if(pos + 4 > len data || left[0]-- <= 0)
			break;

		cflags := getu16be(data, pos); pos += 2;
		glyphidx := getu16be(data, pos); pos += 2;

		# Read translation arguments
		dx := 0.0;
		dy := 0.0;
		if(cflags & 16r01){	# ARG_1_AND_2_ARE_WORDS
			if(cflags & 16r02){	# ARGS_ARE_XY_VALUES
				dx = real geti16be(data, pos);
				dy = real geti16be(data, pos + 2);
			}
			pos += 4;
		} else {
			if(cflags & 16r02){
				dx = real geti8(data, pos);
				dy = real geti8(data, pos+1);
			}
			pos += 2;
		}

		# Read optional transform: x' = a*x + c*y + dx, y' = b*x + d*y + dy
		a := 1.0;
		b := 0.0;
		c := 0.0;
		d := 1.0;
		if(cflags & 16r08){	# WE_HAVE_A_SCALE
			a = getf2dot14(data, pos);
			d = a;
			pos += 2;
		} else if(cflags & 16r40){	# WE_HAVE_AN_X_AND_Y_SCALE
			a = getf2dot14(data, pos);
			d = getf2dot14(data, pos + 2);
			pos += 4;
		} else if(cflags & 16r80){	# WE_HAVE_A_TWO_BY_TWO
			a = getf2dot14(data, pos);
			b = getf2dot14(data, pos + 2);
			c = getf2dot14(data, pos + 4);
			d = getf2dot14(data, pos + 6);
			pos += 8;
		}

		if(cdx != nil && ci < len cdx - 4 && cflags & 16r02) {
			dx += cdx[ci] - cdx[len cdx - 4];
			dy += cdy[ci];
		}
		ci++;

		# Get component glyph outline recursively
		comp := getttfglyphrecur(fd, glyphidx, depth + 1, left);
		if(comp != nil && comp.path != nil){
			# Paths are kept in reverse order (see rasterize), so the
			# component's segments go on the front in the order they
			# are: transform into a reversed copy, then reverse that on.
			r: list of ref PathSeg;
			for(seg := comp.path; seg != nil && left[0]-- > 0; seg = tl seg){
				pick ps := hd seg {
				Move =>
					r = ref PathSeg.Move(a*ps.x + c*ps.y + dx, b*ps.x + d*ps.y + dy) :: r;
				Line =>
					r = ref PathSeg.Line(a*ps.x + c*ps.y + dx, b*ps.x + d*ps.y + dy) :: r;
				Curve =>
					r = ref PathSeg.Curve(
						a*ps.x1 + c*ps.y1 + dx, b*ps.x1 + d*ps.y1 + dy,
						a*ps.x2 + c*ps.y2 + dx, b*ps.x2 + d*ps.y2 + dy,
						a*ps.x3 + c*ps.y3 + dx, b*ps.x3 + d*ps.y3 + dy) :: r;
				Close =>
					r = ref PathSeg.Close :: r;
				}
			}
			for(; r != nil; r = tl r)
				path = hd r :: path;
		}

		if(!(cflags & 16r20))	# MORE_COMPONENTS
			break;
	}

	return ref GlyphOutline(path, advwidth);
}

# The CFF standard strings (Adobe TN 5176, Appendix A), SID order
Cffstrings: con
	".notdef space exclam quotedbl numbersign dollar percent ampersand " +
	"quoteright parenleft parenright asterisk plus comma hyphen period " +
	"slash zero one two three four five six seven eight nine colon " +
	"semicolon less equal greater question at A B C D E F G H I J K L M N " +
	"O P Q R S T U V W X Y Z bracketleft backslash bracketright " +
	"asciicircum underscore quoteleft a b c d e f g h i j k l m n o p q r " +
	"s t u v w x y z braceleft bar braceright asciitilde exclamdown cent " +
	"sterling fraction yen florin section currency quotesingle " +
	"quotedblleft guillemotleft guilsinglleft guilsinglright fi fl endash " +
	"dagger daggerdbl periodcentered paragraph bullet quotesinglbase " +
	"quotedblbase quotedblright guillemotright ellipsis perthousand " +
	"questiondown grave acute circumflex tilde macron breve dotaccent " +
	"dieresis ring cedilla hungarumlaut ogonek caron emdash AE " +
	"ordfeminine Lslash Oslash OE ordmasculine ae dotlessi lslash oslash " +
	"oe germandbls onesuperior logicalnot mu trademark Eth onehalf " +
	"plusminus Thorn onequarter divide brokenbar degree thorn " +
	"threequarters twosuperior registered minus eth multiply " +
	"threesuperior copyright Aacute Acircumflex Adieresis Agrave Aring " +
	"Atilde Ccedilla Eacute Ecircumflex Edieresis Egrave Iacute " +
	"Icircumflex Idieresis Igrave Ntilde Oacute Ocircumflex Odieresis " +
	"Ograve Otilde Scaron Uacute Ucircumflex Udieresis Ugrave Yacute " +
	"Ydieresis Zcaron aacute acircumflex adieresis agrave aring atilde " +
	"ccedilla eacute ecircumflex edieresis egrave iacute icircumflex " +
	"idieresis igrave ntilde oacute ocircumflex odieresis ograve otilde " +
	"scaron uacute ucircumflex udieresis ugrave yacute ydieresis zcaron " +
	"exclamsmall Hungarumlautsmall dollaroldstyle dollarsuperior " +
	"ampersandsmall Acutesmall parenleftsuperior parenrightsuperior " +
	"twodotenleader onedotenleader zerooldstyle oneoldstyle twooldstyle " +
	"threeoldstyle fouroldstyle fiveoldstyle sixoldstyle sevenoldstyle " +
	"eightoldstyle nineoldstyle commasuperior threequartersemdash " +
	"periodsuperior questionsmall asuperior bsuperior centsuperior " +
	"dsuperior esuperior isuperior lsuperior msuperior nsuperior " +
	"osuperior rsuperior ssuperior tsuperior ff ffi ffl parenleftinferior " +
	"parenrightinferior Circumflexsmall hyphensuperior Gravesmall Asmall " +
	"Bsmall Csmall Dsmall Esmall Fsmall Gsmall Hsmall Ismall Jsmall " +
	"Ksmall Lsmall Msmall Nsmall Osmall Psmall Qsmall Rsmall Ssmall " +
	"Tsmall Usmall Vsmall Wsmall Xsmall Ysmall Zsmall colonmonetary " +
	"onefitted rupiah Tildesmall exclamdownsmall centoldstyle Lslashsmall " +
	"Scaronsmall Zcaronsmall Dieresissmall Brevesmall Caronsmall " +
	"Dotaccentsmall Macronsmall figuredash hypheninferior Ogoneksmall " +
	"Ringsmall Cedillasmall questiondownsmall oneeighth threeeighths " +
	"fiveeighths seveneighths onethird twothirds zerosuperior " +
	"foursuperior fivesuperior sixsuperior sevensuperior eightsuperior " +
	"ninesuperior zeroinferior oneinferior twoinferior threeinferior " +
	"fourinferior fiveinferior sixinferior seveninferior eightinferior " +
	"nineinferior centinferior dollarinferior periodinferior " +
	"commainferior Agravesmall Aacutesmall Acircumflexsmall Atildesmall " +
	"Adieresissmall Aringsmall AEsmall Ccedillasmall Egravesmall " +
	"Eacutesmall Ecircumflexsmall Edieresissmall Igravesmall Iacutesmall " +
	"Icircumflexsmall Idieresissmall Ethsmall Ntildesmall Ogravesmall " +
	"Oacutesmall Ocircumflexsmall Otildesmall Odieresissmall OEsmall " +
	"Oslashsmall Ugravesmall Uacutesmall Ucircumflexsmall Udieresissmall " +
	"Yacutesmall Thornsmall Ydieresissmall 001.000 001.001 001.002 " +
	"001.003 Black Bold Book Light Medium Regular Roman Semibold";

# StandardEncoding, the SID for each code (TN 5176, Appendix B)
stdsids := array[] of {
	0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
	0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
	1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16,
	17, 18, 19, 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 30, 31, 32,
	33, 34, 35, 36, 37, 38, 39, 40, 41, 42, 43, 44, 45, 46, 47, 48,
	49, 50, 51, 52, 53, 54, 55, 56, 57, 58, 59, 60, 61, 62, 63, 64,
	65, 66, 67, 68, 69, 70, 71, 72, 73, 74, 75, 76, 77, 78, 79, 80,
	81, 82, 83, 84, 85, 86, 87, 88, 89, 90, 91, 92, 93, 94, 95, 0,
	0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
	0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
	0, 96, 97, 98, 99, 100, 101, 102, 103, 104, 105, 106, 107, 108, 109, 110,
	0, 111, 112, 113, 114, 0, 115, 116, 117, 118, 119, 120, 121, 122, 0, 123,
	0, 124, 125, 126, 127, 128, 129, 130, 131, 0, 132, 133, 0, 134, 135, 136,
	137, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
	0, 138, 0, 139, 0, 0, 0, 0, 140, 141, 142, 143, 0, 0, 0, 0,
	0, 144, 0, 0, 0, 145, 0, 0, 146, 147, 148, 149, 0, 0, 0, 0
};
