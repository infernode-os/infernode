implement Fonts;

#
# Faces for the web engine.  See module/web/fonts.m.
#

include "sys.m";
	sys: Sys;
include "draw.m";
	draw: Draw;
	Display, Image, Point, Rect, Font: import draw;
include "outlinefont.m";
	ofont: OutlineFont;
	Face: import ofont;
include "filter.m";
	inflate: Filter;
include "woff2.m";
	woff2: Woff2;
include "bidi.m";
	bidi: Bidi;
include "web/dom.m";
include "web/css.m";
	css: Css;	# (with style, for a palette-mix(): loaded at the first)
include "web/style.m";
	style: Style;
include "web/fonts.m";

# bitmap fallbacks for what the outlines lack (CJK, symbols), by size
fallbacksizes := array[] of {12, 14, 18, 24, 32, 48};
FALLBACK: con "/fonts/combined/unicode.sans.%d.font";

display: ref Display;

# the shipped faces: family * 4 + (bold?1:0) + (italic?2:0)
#
# Arial and Helvetica, and Times, are what pages are written for: the
# browsers' defaults for sans-serif and serif, and what most pages name.
# TeX Gyre Heros and Termes have their advances exactly (Liberation
# Sans's and Serif's, which are Arial's and Times New Roman's); DejaVu
# Sans is 14% wider and DejaVu Serif 25%, so lines broke where no
# browser breaks them and navigation bars wrapped.  Their vertical
# metrics are their own, taller (line-height: normal 1.43 em), so the
# originals' are used (vmetrics).  What they lack (they have Latin and
# Greek) is DejaVu's, of the same kind.  Wide families (Verdana's,
# DejaVu's own) keep DejaVu Sans.
Sans, Serif, Mono, Helv, Times: con iota;
GYRE: con "/fonts/texgyre/";
files := array[] of {
	"DejaVuSans.ttf", "DejaVuSans-Bold.ttf", "DejaVuSans-Oblique.ttf", "DejaVuSans-BoldOblique.ttf",
	"DejaVuSerif.ttf", "DejaVuSerif-Bold.ttf", "DejaVuSerif-Italic.ttf", "DejaVuSerif-BoldItalic.ttf",
	"DejaVuSansMono.ttf", "DejaVuSansMono-Bold.ttf", "DejaVuSansMono-Oblique.ttf", "DejaVuSansMono-BoldOblique.ttf",
	GYRE+"texgyreheros-regular.otf", GYRE+"texgyreheros-bold.otf", GYRE+"texgyreheros-italic.otf", GYRE+"texgyreheros-bolditalic.otf",
	GYRE+"texgyretermes-regular.otf", GYRE+"texgyretermes-bold.otf", GYRE+"texgyretermes-italic.otf", GYRE+"texgyretermes-bolditalic.otf",
};

# the ascent, descent and line gap, in em, of the faces a stand-in has
# the advances of: Arial's (Liberation Sans's) and Times New Roman's
# (Liberation Serif's), from their hhea; 0.0 for a face's own.
# line-height: normal is the three, each rounded (Chromium's: Arial
# at 16px is 14 + 3 + 1, at 13px 12 + 3 + 0)
vmetrics(fam: int): (real, real, real)
{
	case fam {
	Helv =>
		return (1854.0/2048.0, 434.0/2048.0, 67.0/2048.0);
	Times =>
		return (1825.0/2048.0, 443.0/2048.0, 87.0/2048.0);
	}
	return (0.0, 0.0, 0.0);
}

# the family that stands in for what fam lacks
behind(fam: int): int
{
	case fam {
	Helv =>
		return Sans;
	Times =>
		return Serif;
	Mono or Serif =>
		return Sans;	# what DejaVu Sans Mono and Serif lack (Hebrew), DejaVu Sans's, as fontconfig has it, before the bitmap font (tab-bidi-001: a dagesh on its letter)
	}
	return -1;
}
loaded: array of ref OutlineFont->Face;
fallbacks: array of ref Font;

# faces made, by (file, size)
Nfaces: con 64;
cache: array of list of ref Typeface;

init(d: ref Display): string
{
	sys = load Sys Sys->PATH;
	draw = load Draw Draw->PATH;
	ofont = load OutlineFont OutlineFont->PATH;
	if(ofont == nil)
		return sys->sprint("cannot load %s: %r", OutlineFont->PATH);
	display = d;
	ofont->init(d);
	bidi = load Bidi Bidi->PATH;
	if(bidi != nil && bidi->init() != nil)
		bidi = nil;
	loaded = array[len files] of ref OutlineFont->Face;
	cache = array[Nfaces] of list of ref Typeface;
	fallbacks = array[len fallbacksizes] of ref Font;
	return nil;
}

# the bitmap font nearest in size, opened on first use
fallback(size: real): ref Font
{
	if(display == nil)
		return nil;
	k := 0;
	for(i := 1; i < len fallbacksizes; i++)
		if(real fallbacksizes[i] <= size + 1.0)
			k = i;
	if(fallbacks[k] == nil)
		fallbacks[k] = Font.open(display, sys->sprint(FALLBACK, fallbacksizes[k]));
	return fallbacks[k];
}

loadface(i: int): ref OutlineFont->Face
{
	if(loaded[i] != nil)
		return loaded[i];
	path := DIR + "/" + files[i];
	if(files[i][0] == '/')
		path = files[i];
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return nil;
	(ok, dir) := sys->fstat(fd);
	if(ok < 0)
		return nil;
	data := array[int dir.length] of byte;
	n := 0;
	while(n < len data) {
		k := sys->read(fd, data[n:], len data - n);
		if(k <= 0)
			break;
		n += k;
	}
	(f, nil) := ofont->open(data[0:n], "ttf");
	loaded[i] = f;
	return f;
}

# which shipped family stands in for a CSS family name, or -1
family(nm: string): int
{
	case nm {
	"serif" or "ui-serif" or "times" or "times new roman" or "liberation serif" or "tinos" or
	"nimbus roman" or "nimbus roman no9 l" or "tex gyre termes" or "math" =>
		return Times;
	"georgia" or "garamond" or
	"cambria" or "palatino" or "palatino linotype" or "book antiqua" or "baskerville" or
	"linux libertine" or "libertinus serif" or "noto serif" or "dejavu serif" or
	"source serif pro" or "merriweather" or "charter" or "iowan old style" =>
		return Serif;
	"monospace" or "ui-monospace" or "courier" or "courier new" or "consolas" or "menlo" or
	"monaco" or "sf mono" or "sfmono-regular" or "dejavu sans mono" or "liberation mono" or
	"source code pro" or "fira code" or "fira mono" or "jetbrains mono" or "roboto mono" or
	"ubuntu mono" or "lucida console" or "andale mono" or "cascadia code" or "ibm plex mono" =>
		return Mono;
	"sans-serif" or "system-ui" or "ui-sans-serif" or "-apple-system" or "blinkmacsystemfont" or
	"segoe ui" or "roboto" or "helvetica" or "helvetica neue" or "arial" or
	"trebuchet ms" or "open sans" or "inter" or "noto sans" or "ubuntu" or
	"cantarell" or "fira sans" or "liberation sans" or "arimo" or "nimbus sans" or "nimbus sans l" or
	"tex gyre heros" or "lato" or "source sans pro" or "pt sans" or "ibm plex sans" =>
		return Helv;	# (the system faces are within a few per cent of Arial)
	"verdana" or "tahoma" or "dejavu sans" or "bitstream vera sans" or "montserrat" or
	"cursive" or "fantasy" or "emoji" =>
		return Sans;
	# Lucida Grande and Geneva are the Mac's alone: elsewhere a browser
	# takes the next family (arXiv's "Lucida Grande", helvetica, arial),
	# and so does this, as it does for a name it does not know
	}
	return -1;
}


face(families: list of string, weight, italic: int, size: real): ref Typeface
{
	return facevar(families, weight, italic, 14.0, 100.0, size, nil, 3);
}

generic(f: string): int
{
	case f {
	"serif" or "sans-serif" or "monospace" or "cursive" or "fantasy" or "system-ui" or "math" or
	"ui-serif" or "ui-sans-serif" or "ui-monospace" or "ui-rounded" =>
		return 1;
	}
	return 0;
}

facevar(families: list of string, weight, style: int, slant, stretch, size: real, vars: list of (string, real), synth: int): ref Typeface
{
	italic := style != 0;
	if(size < 1.0)
		size = 1.0;
	# the first family this document has downloaded, then what stands
	# in for the rest
	for(l := families; l != nil; l = tl l) {
		(parts, fw) := webparts(hd l, weight, style, slant, stretch, size, vars);
		if(parts == nil) {
			# a generic family is always there: none after it is the
			# first ("system-ui, Ahem" is system-ui; system-ui.html)
			if(generic(hd l))
				break;
			continue;
		}
		# no face heavy enough: a bold made up, as browsers make it (a
		# pixel's smear per 24 of size, as Skia's fake bold thickens)
		emb := 0;
		if(synth & 1 && weight >= 600 && fw <= 500)
			emb = int (size / 24.0);	# (int rounds)
		if(synth & 1 && weight >= 600 && fw <= 500 && emb < 1)
			emb = 1;
		# what stands in for the characters this family lacks is part
		# of the face: "Ahem", serif and "Ahem", sans-serif differ
		# (a downloaded family next is taken as this one is: it is the
		# first available font when this one's unicode-range lacks the
		# space; first-available-font-001.  A shipped one next stands
		# in as before: system-ui-ar)
		next: ref Typeface;
		if(tl l != nil && isweb(hd tl l))
			next = facevar(tl l, weight, style, slant, stretch, size, vars, synth);
		else
			next = shipped(tl l, weight, italic, size);
		h := ((hashstr(hd l) + weight + italic*7 + int (size*4.0)) & 16r7FFFFFFF) % Nfaces;
		for(cl := cache[h]; cl != nil; cl = tl cl) {
			c := hd cl;
			if(c.size == size && c.parts == parts && c.next == next && c.embolden == emb)
				return c;
		}
		o := parts[0].outline;
		ov := parts[0].ov;
		sp := 0;	# a face of it has the space: it is the first available font
		for(i := 0; i < len parts; i++)
			if(inranges(parts[i].ranges, ' ')) {
				o = parts[i].outline;
				ov = parts[i].ov;
				sp = 1;
				break;
			}
		# whole pixels, as Blink rounds a web font's ascent and descent
		# when it loads it: a line of two fonts (code in a paragraph of
		# Open Sans, Rust's book) takes each one's, and was a pixel
		# taller.  (The faces shipped keep Arial's and Times's metrics as
		# they are, which their normal line height already rounds as
		# Chromium does; rounded again, Python's text moved off its.)
		asc := real int (real o.ascent * size / real o.upem);	# (int rounds)
		desc := real int (real -o.descent * size / real o.upem);
		gap := real o.linegap() / real o.upem;
		nrm := normal(asc, desc) + real int (gap * size);	# (int rounds)
		if(ov != nil) {
			# @font-face's metric overrides, of the size (Fonts 5
			# §11.1); a line gap is part of a normal line's height,
			# which is their sum rounded once (25% + 12.5% + 12.5% of
			# 100px: 50, metrics-override-small-lineheight)
			# size-adjust scales its outlines and every metric,
			# overridden or not (§11.2; size-adjust-01)
			sz := size;
			if(ov[3] >= 0.0)
				sz = size * ov[3];
			(a, d, g) := (real o.ascent * sz / real o.upem, real -o.descent * sz / real o.upem, gap * sz);
			if(ov[0] >= 0.0)
				a = ov[0] * sz;
			if(ov[1] >= 0.0)
				d = ov[1] * sz;
			if(ov[2] >= 0.0)
				g = ov[2] * sz;
			asc = real int a;	# (int rounds)
			desc = real int d;
			nrm = real int (a + d + g);
		}
		own: array of real;
		if(!sp && next != nil) {	# the strut's metrics are the first available font's (first-available-font-003)
			own = array[] of {asc, desc, nrm};
			asc = next.ascent;
			desc = next.descent;
			nrm = next.normal;
		}
		f := ref Typeface(parts[0].outline, size, asc, desc, nrm, 0.0, fallback(size), parts, nil, 0, emb, nil, nil, nil, nil, nil, nil, 0, 0, nil);
		f.next = next;
		f.own = own;
		for(i = 0; i < len parts; i++)
			if(parts[i].ov != nil && parts[i].ov[3] >= 0.0)
				f.osize = (parts[i].outline, size * parts[i].ov[3]) :: f.osize;
		f.space = advance(f, ' ');
		cache[h] = f :: cache[h];
		return f;
	}
	return shipped(families, weight, italic, size);
}

sizeadjust(f: ref Typeface, kind: int, aspect: real): ref Typeface
{
	if(f == nil)
		return nil;
	if(aspect < 0.0)
		aspect = fontaspect(f, kind);	# from-font: the first available font's
	if(aspect <= 0.0)
		return f;
	n := adjust1(f, kind, aspect, f.size);
	n.osize = osizes(n);
	n.space = advance(n, ' ');
	return n;
}

# a font of the chain and those after it, each by its own metric
# (font-size-adjust-014: a family whose range is the space alone sets
# the aspect, and the serif after it is scaled to it)
adjust1(f: ref Typeface, kind: int, aspect, size: real): ref Typeface
{
	one := ref *f;
	one.next = nil;
	one.osize = nil;	# font-size-adjust takes the place of @font-face's size-adjust (size-adjust-03)
	a := fontaspect(one, kind);
	ns := size;
	if(a > 0.0)
		ns = size * aspect / a;
	if(ns < 1.0)
		ns = 1.0;
	n := ref *f;
	r := ns / f.size;
	if(f.osize != nil && f.parts != nil) {	# its metrics without @font-face's size-adjust, which this replaces
		o := f.parts[0].outline;
		for(i := 0; i < len f.parts; i++)
			if(inranges(f.parts[i].ranges, ' ')) {
				o = f.parts[i].outline;
				break;
			}
		r = ns / gsize(f, o);
	}
	n.size = ns;
	n.ascent = f.ascent * r;
	n.descent = f.descent * r;
	n.normal = f.normal * r;
	if(f.own != nil)
		n.own = array[] of {f.own[0] * r, f.own[1] * r, f.own[2] * r};
	if(f.parts != nil) {	# (whole pixels, as facevar has a web font's)
		n.ascent = real int n.ascent;	# (int rounds)
		n.descent = real int n.descent;
		n.normal = normal(n.ascent, n.descent) + real int ((f.normal - normal(f.ascent, f.descent)) * r);
	}
	n.fallback = fallback(ns);
	if(f.next != nil)
		n.next = adjust1(f.next, kind, aspect, size);
	n.space = advance(n, ' ');
	return n;
}

# the size an outline of f's chain is drawn at
gsize(f: ref Typeface, o: ref OutlineFont->Face): real
{
	for(l := f.osize; l != nil; l = tl l)
		if((hd l).t0 == o)
			return (hd l).t1;
	return f.size;
}

# outlines' sizes, the first link's of each winning as glyph() finds it
osizes(f: ref Typeface): list of (ref OutlineFont->Face, real)
{
	r: list of (ref OutlineFont->Face, real);
	for(; f != nil; f = f.next) {
		if(f.parts != nil) {
			for(i := 0; i < len f.parts; i++)
				r = (f.parts[i].outline, f.size) :: r;
		} else if(f.outline != nil)
			r = (f.outline, f.size) :: r;
	}
	l: list of (ref OutlineFont->Face, real);
	for(; r != nil; r = tl r)
		l = hd r :: l;
	return l;
}

# a font's metric over its size, the aspect font-size-adjust names
fontaspect(f: ref Typeface, kind: int): real
{
	if(f.size <= 0.0)
		return 0.0;
	m := 0.0;
	case kind {
	Aex =>
		m = f.xheight();
	Acap =>
		m = f.capheight();
	Ach =>
		m = f.width("0");
	Aicw =>
		m = f.width("\u6c34");
	Aich =>
		m = f.size;	# (its vertical advance: an em, as fonts without vertical metrics have it)
	}
	return m / f.size;
}

# line-height: normal, as browsers have it: the ascent and descent
# each rounded to whole pixels (DejaVu Sans at 13.333px: 12 + 3, not
# 15.52 rounded to 16)
normal(asc, desc: real): real
{
	return real (int asc + int desc);	# (int rounds)
}

xmetrics(f: ref Typeface): (real, real)
{
	if(f == nil || f.outline == nil || f.outline.upem <= 0)
		return (0.0, 0.0);
	(avg, bbox) := f.outline.xmetrics();
	scale := f.size / real f.outline.upem;
	return (real avg * scale, real bbox * scale);
}

vadvance(f: ref Typeface, c: int): real
{
	if(f == nil)
		return -1.0;
	(o, g) := glyph(f, c);
	if(o == nil || g < 0)
		return -1.0;
	return upadvance(f, o, g, c);
}

shipped(families: list of string, weight, italic: int, size: real): ref Typeface
{
	fam := Times;	# the browsers' default, Times New Roman
	for(l := families; l != nil; l = tl l)
		if((fi := family(hd l)) >= 0) {
			fam = fi;
			break;
		}
	return shipped1(fam, weight, italic, size);
}

shipped1(fam, weight, italic: int, size: real): ref Typeface
{
	i := fam*4;
	if(weight >= 600)
		i += 1;
	if(italic)
		i += 2;
	# masked, as face's is: a size past 2^29 px (font-size: 1e9px) is
	# no int, and the conversion gave a negative one on amd64, which
	# indexed the cache before its start (array bounds error)
	h := ((i*131 + int (size*4.0)) & 16r7FFFFFFF) % Nfaces;
	for(cl := cache[h]; cl != nil; cl = tl cl) {
		c := hd cl;
		if(c.size == size && c.parts == nil && c.outline == loaded[i])
			return c;
	}
	o := loadface(i);
	if(o == nil)
		o = loadface(fam*4);
	if(o == nil && (bf := behind(fam)) >= 0)
		return shipped1(bf, weight, italic, size);	# a stand-in not there: what is behind it
	f: ref Typeface;
	if(o != nil) {
		asc := real o.ascent * size / real o.upem;
		desc := real -o.descent * size / real o.upem;
		(va, vd, vg) := vmetrics(fam);
		gap := 0.0;
		if(va > 0.0) {
			asc = va * size;
			desc = vd * size;
			gap = real int (vg * size);	# (int rounds)
		}
		f = ref Typeface(o, size, asc, desc, normal(asc, desc) + gap, 0.0, fallback(size), nil, nil, 0, 0, nil, nil, nil, nil, nil, nil, 0, 0, nil);
		if((bf := behind(fam)) >= 0)
			f.next = shipped1(bf, weight, italic, size);
	} else {
		# no outline file: the bitmap fallback is the face
		fb := fallback(size);
		asc := size * 0.8;
		desc := size * 0.2;
		if(fb != nil) {
			asc = real fb.ascent;
			desc = real (fb.height - fb.ascent);
		}
		f = ref Typeface(nil, size, asc, desc, asc + desc, 0.0, fb, nil, nil, 0, 0, nil, nil, nil, nil, nil, nil, 0, 0, nil);
	}
	f.space = advance(f, ' ');
	cache[h] = f :: cache[h];
	return f;
}

# c's glyph in o; a non-breaking hyphen a face lacks is its hyphen,
# as HarfBuzz draws it (line-break-anywhere-overrides-uax-behavior-013)
lookup(o: ref OutlineFont->Face, c: int): int
{
	g := o.lookup(c);
	if(g < 0 && c == 16r2011 && (g = o.lookup(16r2010)) < 0)
		g = o.lookup('-');
	return g;
}

# The face and glyph that draw c: this family's faces whose range
# covers it, the next family's, else (nil, -1) for the bitmap fallback.
outlines(): OutlineFont
{
	return ofont;
}

glyph(f: ref Typeface, c: int): (ref OutlineFont->Face, int)
{
	rc := c;	# what a face's unicode-range is asked about: a no-break space as itself (font-face-unicode-range-nbsp)
	if(c == 16r2028 || c == 16r2029)
		rc = ' ';
	if(c == 16rA0 || c == 16r2028 || c == 16r2029)
		c = ' ';	# a no-break space is as wide as a space (float-nowrap-5); the line and paragraph separators are drawn as one, whatever glyph a font has for them (separators)
	for(; f != nil; f = f.next) {
		if(f.parts != nil) {
			for(i := 0; i < len f.parts; i++) {
				p := f.parts[i];
				if(!inranges(p.ranges, rc))
					continue;
				if((g := lookup(p.outline, c)) >= 0)
					return (p.outline, g);
			}
		} else if(f.outline != nil && (g := lookup(f.outline, c)) >= 0)
			return (f.outline, g);
		if(f.next == nil)
			return scriptglyph(f, c);
	}
	return (nil, -1);
}

# Scripts DejaVu lacks, in outline faces shipped for them, before the
# bitmap fallback: Thai (Noto Sans Thai, whose marks GPOS places on
# their bases), which the bitmap font drew with its marks as letters
# beside them (google.com in Thai)
SCRIPTDIR: con "/fonts/ttf/noto";
thaifaces := array[2] of ref OutlineFont->Face;
thaitried := array[2] of { * => 0 };

# what draws emoji, and what else past U+FFFF it has: Noto Emoji's
# outlines, read when the first is wanted (the bitmap fallback stops at
# U+FFFD, so NPR's "🎧 Listen" was a speck)
EMOJIFONT: con "/fonts/ttf/notoemoji/NotoEmoji-Regular.ttf";
emojiface: ref OutlineFont->Face;
emojitried := 0;

scriptglyph(f: ref Typeface, c: int): (ref OutlineFont->Face, int)
{
	if(c > 16rFFFF) {
		if(!emojitried) {
			emojitried = 1;
			if((d := readall(EMOJIFONT)) != nil)
				(emojiface, nil) = ofont->open(d, "ttf");
		}
		if(emojiface != nil && (g := emojiface.lookup(c)) >= 0)
			return (emojiface, g);
		return (nil, -1);
	}
	if(c < 16r0E00 || c > 16r0E7F)
		return (nil, -1);
	b := 0;
	if(f.outline != nil && contains(tolower(f.outline.name), "bold"))
		b = 1;
	if(!thaitried[b]) {
		thaitried[b] = 1;
		file := "NotoSansThai-Regular.ttf";
		if(b)
			file = "NotoSansThai-Bold.ttf";
		if((d := readall(SCRIPTDIR + "/" + file)) != nil)
			(thaifaces[b], nil) = ofont->open(d, "ttf");
	}
	if((o := thaifaces[b]) != nil && (g := o.lookup(c)) >= 0)
		return (o, g);
	return (nil, -1);
}

contains(s, t: string): int
{
	for(i := 0; i + len t <= len s; i++)
		if(s[i:i+len t] == t)
			return 1;
	return 0;
}

tolower(s: string): string
{
	r := s;
	for(i := 0; i < len r; i++)
		if(r[i] >= 'A' && r[i] <= 'Z')
			r[i] += 'a' - 'A';
	return r;
}

inranges(r: array of int, c: int): int
{
	if(r == nil)
		return 1;
	for(i := 0; i + 1 < len r; i += 2)
		if(c >= r[i] && c <= r[i+1])
			return 1;
	return 0;
}

advance(f: ref Typeface, c: int): real
{
	if(zerowidth(c))
		return 0.0;
	(o, g) := glyph(f, c);
	return advanceg(f, o, g, c);
}

# East Asian Wide and Fullwidth characters (UAX #11), as far as the
# bitmap fallback draws them: Hangul jamo, the CJK blocks, Hangul
# syllables, compatibility ideographs and forms, fullwidth forms
widechar(c: int): int
{
	return c >= 16r1100 && c <= 16r115F || c >= 16r2E80 && c <= 16rA4CF && c != 16r303F ||
		c >= 16rAC00 && c <= 16rD7A3 || c >= 16rF900 && c <= 16rFAFF || c >= 16rFE30 && c <= 16rFE4F ||
		c >= 16rFF00 && c <= 16rFF60 || c >= 16rFFE0 && c <= 16rFFE6;
}

# format characters (bidi controls, joiners, the byte-order mark, the
# soft hyphen): no glyph, no advance
zerowidth(c: int): int
{
	return c >= 16r200B && c <= 16r200F || c >= 16r202A && c <= 16r202E ||
		c >= 16r2060 && c <= 16r2064 || c >= 16r2066 && c <= 16r2069 || c == 16rFEFF || c == 16rAD;
}

# the advance of c, its glyph (o, g) already looked up
# Unicode's default ignorable code points: drawn as nothing, with no
# advance, whether or not a face has a glyph for one (Text 3; UAX #44's
# Default_Ignorable_Code_Point; line-break-anywhere-overrides-uax-behavior-009)
defignorable(c: int): int
{
	return c == 16rAD || c == 16r34F || c == 16r61C || c >= 16r115F && c <= 16r1160 ||
		c >= 16r17B4 && c <= 16r17B5 || c >= 16r180B && c <= 16r180F ||
		c >= 16r200B && c <= 16r200F || c >= 16r202A && c <= 16r202E ||
		c >= 16r2060 && c <= 16r206F || c == 16r3164 || c >= 16rFE00 && c <= 16rFE0F ||
		c == 16rFEFF || c == 16rFFA0 || c >= 16rFFF0 && c <= 16rFFF8 ||
		c >= 16r1BCA0 && c <= 16r1BCA3 || c >= 16r1D173 && c <= 16r1D17A ||
		c >= 16rE0000 && c <= 16rE0FFF;
}

advanceg(f: ref Typeface, o: ref OutlineFont->Face, g, c: int): real
{
	if(defignorable(c))
		return 0.0;	# (even where the face has a glyph, as HarfBuzz hides them: Noto Naskh's ZWJ is a mark; overflow-wrap-shaping-001)
	if(o == nil) {
		if(f.fallback != nil) {
			s := "";
			s[0] = c;
			w := real f.fallback.width(s);
			if(w > 0.0 && widechar(c))
				return f.size;	# a wide character is an em, as CJK fonts have it, whatever size the bitmap was drawn at
			return w;
		}
		if(f.outline == nil)
			return f.size / 2.0;
		return f.outline.advance(0, f.size);
	}
	return o.advance(g, gsize(f, o));
}

# kerning between the characters a and b: not where either is a
# space, as browsers shape a word at a time
kernc(a, b: int): int
{
	return a != ' ' && a != 16rA0 && b != ' ' && b != 16rA0;
}

Typeface.kernpair(f: self ref Typeface, a, b: int): real
{
	(oa, ga) := glyph(f, a);
	(ob, gb) := glyph(f, b);
	if(oa == nil || oa != ob)
		return 0.0;
	return real oa.kern(ga, gb) * gsize(f, oa) / real oa.upem;
}

Typeface.xheight(f: self ref Typeface): real
{
	# the first available font's (Values 4 §6.1.1): the first whose
	# unicode-range has the space (Fonts 4 §5.2), x or no x
	o := firstface(f);
	if(o != nil && (sx := o.sxheight()) > 0)	# the font's own, as browsers take it (ex-unit-002)
		return real sx * gsize(f, o) / real o.upem;
	if(o != nil && (g := o.lookup('x')) >= 0 && (y := o.ymax(g)) > 0)
		return real y * gsize(f, o) / real o.upem;
	if(o == nil) {
		(xo, xg) := glyph(f, 'x');
		if(xo != nil && (y := xo.ymax(xg)) > 0)
			return real y * gsize(f, xo) / real xo.upem;
	}
	return f.size / 2.0;	# CSS's fallback: 0.5em
}

Typeface.baselines(f: self ref Typeface): (int, real, real)
{
	o := firstface(f);
	if(o == nil || o.upem <= 0 || (d := o.table("BASE")) == nil)
		return (0, 0.0, 0.0);
	k := gsize(f, o) / real o.upem;
	ok := 0;
	v := array[2] of {* => 0.0};
	# its horizontal axis's tags, and the first script's coordinate for each
	h := word16(d, 4);
	tl0 := h + word16(d, h);
	sl := h + word16(d, h + 2);
	if(h <= 0 || word16(d, sl) <= 0)
		return (0, 0.0, 0.0);
	s := sl + word16(d, sl + 6);
	bv := s + word16(d, s);
	if(bv <= s)
		return (0, 0.0, 0.0);
	n := word16(d, tl0);
	if(word16(d, bv + 2) < n)
		n = word16(d, bv + 2);
	for(i := 0; i < n; i++) {
		t := tl0 + 2 + 4*i;
		if(t + 4 > len d)
			break;
		w := string d[t:t+4];
		j := 0;
		if(w == "ideo")
			j = 1;
		else if(w != "hang")
			continue;
		c := bv + word16(d, bv + 4 + 2*i);
		if(c <= bv || c + 4 > len d)
			continue;
		x := word16(d, c + 2);
		if(x >= 1<<15)
			x -= 1<<16;
		v[j] = real x * k;
		ok |= 1 << j;
	}
	return (ok, v[0], v[1]);
}

# two bytes of d at o, 0 past its end
word16(d: array of byte, o: int): int
{
	if(o < 0 || o + 2 > len d)
		return 0;
	return be16(d, o);
}

Typeface.capheight(f: self ref Typeface): real
{
	o := firstface(f);
	if(o == nil)
		(o, nil) = glyph(f, 'H');
	if(o != nil && (sc := o.scapheight()) > 0)	# the font's own (text-box-trim-inline-box-003)
		return real sc * gsize(f, o) / real o.upem;
	if(o != nil && (g := o.lookup('H')) >= 0 && (y := o.ymax(g)) > 0)
		return real y * gsize(f, o) / real o.upem;
	return f.size * 0.7;
}

firstface(f: ref Typeface): ref OutlineFont->Face
{
	for(; f != nil; f = f.next) {
		if(f.parts != nil) {
			for(i := 0; i < len f.parts; i++)
				if(inranges(f.parts[i].ranges, ' '))
					return f.parts[i].outline;
		} else if(f.outline != nil)
			return f.outline;
	}
	return nil;
}

# A string shaped: one slot per glyph drawn.  Each character's face
# and glyph, then the ligatures of the font's liga, clig and rlig
# features over each run of one face (an icon font's ligature names,
# fi and fl).  A slot from the bitmap fallback keeps its character.
Slot: adt {
	o:	ref OutlineFont->Face;	# nil: the bitmap fallback draws c
	g:	int;
	c:	int;		# the character, 0 for a ligature of several
	n:	int;		# how many characters it stands for
	at:	int;		# the index of its first character in the string shaped
	up:	int;		# upright in a vertical line
	mx, my:	real;		# and a mark there: how far its origin is right of and above its base's
};

# The features every run takes (Fonts 4 §7.1, as HarfBuzz enables
# them for horizontal text), before a Typeface's own
deffeats: list of (string, int);

defaults(): list of (string, int)
{
	if(deffeats == nil)
		deffeats = ("rvrn", 1) :: ("ccmp", 1) :: ("locl", 1) :: ("rlig", 1) :: ("rclt", 1) ::
			("calt", 1) :: ("clig", 1) :: ("liga", 1) :: ("kern", 1) :: ("mark", 1) :: ("mkmk", 1) :: nil;
	return deffeats;
}

# The features of a run of f in o, and their plan's key: the defaults,
# o's @font-face settings, then f's own
partfeats := 0;	# a face has @font-face settings

featset(f: ref Typeface, o: ref OutlineFont->Face, script: string): (list of (string, int), string)
{
	p: ref Part;
	if(partfeats)
		for(t := f; t != nil && p == nil; t = t.next)
			for(i := 0; i < len t.parts; i++)
				if(t.parts[i].outline == o && t.parts[i].feats != nil) {
					p = t.parts[i];
					break;
				}
	if(f.feats == nil && p == nil)
		return (defaults(), f.fkey);	# (nil, or names a language)
	l := rev(defaults());
	if(p != nil)
		for(pr := p.feats; pr != nil; pr = tl pr)
			l = hd pr :: l;
	key := f.fkey;
	ff := f.feats;
	if(script == "arab")
		# a cursive script is not spaced, so its ligatures stay
		# (Text 3 §8.2.1; letter-spacing-cursive-002)
		for(fl := ff; fl != nil; fl = tl fl)
			if((hd fl).t0 == "spcd") {
				ff = tl fl;
				key += "|joined";
				break;
			}
	for(fr := ff; fr != nil; fr = tl fr)
		l = hd fr :: l;
	if(p != nil)
		key = p.fkey + "|" + key;
	return (rev(l), key);
}

# The OpenType script of a character, for choosing a font's features;
# nil for those of every script (digits, punctuation, marks) and the
# scripts not listed
scripttag(c: int): string
{
	if(c < 16r41)
		return nil;
	if(c < 16r250) {
		if(c >= 16rC0 && c != 16rD7 && c != 16rF7 || c >= 16r41 && c <= 16r5A || c >= 16r61 && c <= 16r7A)
			return "latn";
		return nil;
	}
	if(c >= 16r1E00 && c <= 16r1EFF || c >= 16r2C60 && c <= 16r2C7F || c >= 16rA720 && c <= 16rA7FF ||
	   c >= 16rFB00 && c <= 16rFB06 || c >= 16rFF21 && c <= 16rFF3A || c >= 16rFF41 && c <= 16rFF5A)
		return "latn";
	if(c >= 16r370 && c <= 16r3FF || c >= 16r1F00 && c <= 16r1FFF)
		return "grek";
	if(c >= 16r400 && c <= 16r52F || c >= 16r2DE0 && c <= 16r2DFF || c >= 16rA640 && c <= 16rA69F)
		return "cyrl";
	if(c >= 16r531 && c <= 16r58F)
		return "armn";
	if(c >= 16r5D0 && c <= 16r5FF || c >= 16rFB1D && c <= 16rFB4F)
		return "hebr";
	if(c >= 16r620 && c <= 16r6FF || c >= 16r750 && c <= 16r77F || c >= 16r8A0 && c <= 16r8FF ||
	   c >= 16rFB50 && c <= 16rFDFF || c >= 16rFE70 && c <= 16rFEFF)
		return "arab";
	if(c >= 16rE00 && c <= 16rE7F)
		return "thai";
	if(c >= 16r10A0 && c <= 16r10FF)
		return "geor";
	if(c >= 16r1100 && c <= 16r11FF || c >= 16r3130 && c <= 16r318F || c >= 16rAC00 && c <= 16rD7AF)
		return "hang";
	if(c >= 16r3040 && c <= 16r30FF)
		return "kana";
	if(c >= 16r3400 && c <= 16r4DBF || c >= 16r4E00 && c <= 16r9FFF)
		return "hani";
	return nil;
}

rev(l: list of (string, int)): list of (string, int)
{
	r: list of (string, int);
	for(; l != nil; l = tl l)
		r = hd l :: r;
	return r;
}

Fcache: adt {
	base:	ref Typeface;
	key:	string;
	nokern:	int;
	f:	ref Typeface;
};
fcache: array of list of ref Fcache;
Nfcache: con 512;

features(f: ref Typeface, feats: list of (string, int), nokern: int, lang: string): ref Typeface
{
	if(f == nil || feats == nil && !nokern && lang == nil)
		return f;
	key := "";
	if(lang != nil)
		key = "lang=" + lang + ";";
	for(l := feats; l != nil; l = tl l) {
		(t, v) := hd l;
		key += sys->sprint("%s=%d;", t, v);
		if(t == "kern")
			nokern = v == 0;
	}
	if(nokern)
		feats = rev(("kern", 0) :: rev(feats));
	h := (hashstr(key) + nokern) & 16r7FFFFFFF;
	h %= Nfcache;
	if(fcache == nil)
		fcache = array[Nfcache] of list of ref Fcache;
	for(cl := fcache[h]; cl != nil; cl = tl cl) {
		c := hd cl;
		if(c.base == f && c.key == key && c.nokern == nokern)
			return c.f;
	}
	n := ref *f;
	n.nokern = nokern;
	n.feats = feats;
	n.lang = lang;
	n.fkey = key + sys->sprint("k%d", nokern);
	fcache[h] = ref Fcache(f, key, nokern, n) :: fcache[h];
	return n;
}

palette(f: ref Typeface, name: string): ref Typeface
{
	if(f == nil || name == nil)
		return f;
	key := "pal=" + name;
	h := (hashstr(key) & 16r7FFFFFFF) % Nfcache;
	if(fcache == nil)
		fcache = array[Nfcache] of list of ref Fcache;
	for(cl := fcache[h]; cl != nil; cl = tl cl) {
		c := hd cl;
		if(c.base == f && c.key == key)
			return c.f;
	}
	n := ref *f;
	n.pal = name;
	fcache[h] = ref Fcache(f, key, n.nokern, n) :: fcache[h];
	return n;
}

vertical(f: ref Typeface, upright: int): ref Typeface
{
	if(f == nil)
		return f;
	key := sys->sprint("vert=%d", upright);
	h := (hashstr(key) & 16r7FFFFFFF) % Nfcache;
	if(fcache == nil)
		fcache = array[Nfcache] of list of ref Fcache;
	for(cl := fcache[h]; cl != nil; cl = tl cl) {
		c := hd cl;
		if(c.base == f && c.key == key)
			return c.f;
	}
	n := ref *f;
	n.vert = 1 + (upright != 0);
	n.space = advance(n, ' ');
	(o, g) := glyph(n, ' ');
	if(upright && o != nil && g >= 0)
		n.space = n.width(" ");	# (as shaped: its "vert" may be another glyph's)
	fcache[h] = ref Fcache(f, key, n.nokern, n) :: fcache[h];
	return n;
}

# @font-palette-values: name, family, base-palette, override-colors
pvalues: list of (string, string, int, list of (int, int));
# palettes made from them: face, name, colours
pmade: list of (ref OutlineFont->Face, string, array of int);
# an image of each colour a glyph's layers were drawn in
Pimgs: con 64;
pimgs: list of (int, ref Image);
npimgs := 0;

addpalette(name, family: string, base: int, over: list of (int, int))
{
	pvalues = (name, lowerstr(family), base, over) :: pvalues;
	pmade = nil;
}

nopalettes()
{
	pvalues = nil;
	pmade = nil;
}

# the colours face o is drawn in under font-palette name (nil normal):
# its palette the name chooses, the rule's own colours over it
colours(o: ref OutlineFont->Face, name: string): array of int
{
	for(l := pmade; l != nil; l = tl l) {
		(mo, mn, mp) := hd l;
		if(mo == o && mn == name)
			return mp;
	}
	r: array of int;
	(pals, types) := o.palettes();
	if(len name > 12 && lowerstr(name[0:12]) == "palette-mix(")
		r = mixed(o, name);
	else if(len pals > 0) {
		base := 0;
		over: list of (int, int);
		case name {
		"light" =>	base = Plight;
		"dark" =>	base = Pdark;
		"" =>	;
		* =>
			fam := "";
			for(w := webfaces; w != nil; w = tl w)
				if((hd w).part.outline == o)
					fam = lowerstr((hd w).family);
			for(pl := pvalues; pl != nil; pl = tl pl) {
				(pn, pf, pb, po) := hd pl;
				if(pn == name && pf == fam) {
					(base, over) = (pb, po);
					break;
				}
			}
		}
		if(base < 0) {
			bit := 1;
			if(base == Pdark)
				bit = 2;
			base = 0;
			for(i := 0; i < len types; i++)
				if(types[i] & bit) {
					base = i;
					break;
				}
		}
		if(base >= len pals)
			base = 0;
		r = array[len pals[base]] of int;
		r[0:] = pals[base];
		for(; over != nil; over = tl over) {
			(e, c) := hd over;
			if(e >= 0 && e < len r)
				r[e] = c;
		}
	}
	pmade = (o, name, r) :: pmade;
	return r;
}

# the colours of a palette-mix(): each entry the color-mix() of its
# palettes' (Fonts 4 §9.1)
mixed(o: ref OutlineFont->Face, name: string): array of int
{
	if(style == nil) {
		css = load Css Css->PATH;
		style = load Style Style->PATH;
		if(css == nil || style == nil) {
			style = nil;
			return colours(o, nil);
		}
		css->init();
	}
	v := css->tokenize(name);
	if(len v == 0 || v[0].kind != Css->Kfunction)
		return colours(o, nil);
	k := v[0].kids;
	pal := array[len k] of array of int;
	n := -1;
	for(i := 0; i < len k; i++) {
		if(k[i].kind == Css->Kfunction && lowerstr(k[i].s) == "palette-mix")
			pal[i] = colours(o, css->tostring(k[i:i+1]));
		else if(k[i].kind == Css->Kident)
			case lowerstr(k[i].s) {
			"normal" =>	pal[i] = colours(o, nil);
			"light" or "dark" =>	pal[i] = colours(o, lowerstr(k[i].s));
			* =>
				if(len k[i].s > 2 && k[i].s[0:2] == "--")
					pal[i] = colours(o, k[i].s);
			}
		if(pal[i] != nil && (n < 0 || len pal[i] < n))
			n = len pal[i];
	}
	if(n < 0)
		return nil;
	r := array[n] of int;
	for(e := 0; e < n; e++) {
		s := "color-mix(";
		first := 0;
		for(i = 0; i < len k; i++)
			if(pal[i] != nil) {
				if(first == 0)
					first = pal[i][e];
				s += sys->sprint(" #%.8ux ", pal[i][e]);
			} else
				s += css->tostring(k[i:i+1]);
		(ok, c) := style->color(css->tokenize(s + ")"));
		if(!ok)
			c = first;
		r[e] = c;
	}
	return r;
}

palimg(c: int): ref Image
{
	for(l := pimgs; l != nil; l = tl l)
		if((hd l).t0 == c)
			return (hd l).t1;
	if(npimgs >= Pimgs) {
		pimgs = nil;
		npimgs = 0;
	}
	# (images are premultiplied, as newimage's colour is not)
	a := c & 16rFF;
	pc := ((c >> 24 & 16rFF) * a / 255) << 24 | ((c >> 16 & 16rFF) * a / 255) << 16 | ((c >> 8 & 16rFF) * a / 255) << 8 | a;
	i := display.newimage(((0, 0), (1, 1)), Draw->RGBA32, 1, pc);
	if(i != nil) {
		pimgs = (c, i) :: pimgs;
		npimgs++;
	}
	return i;
}

# glyph g of o drawn: a colour font's as its layers, each in its colour
drawone(f: ref Typeface, o: ref OutlineFont->Face, g: int, gs: real, dst: ref Image, p: Point, src: ref Image)
{
	a := o.layers(g);
	if(a == nil) {
		o.drawglyph(g, gs, dst, p, src);
		return;
	}
	cs := colours(o, f.pal);
	for(i := 0; i < len a; i++) {
		(lg, e) := a[i];
		img := src;
		if(e < len cs)
			img = palimg(cs[e]);
		if(img != nil)
			o.drawglyph(lg, gs, dst, p, img);
	}
}

fvalues: list of (string, string, string, array of int);

addfeaturevalues(family, kind, name: string, vals: array of int)
{
	family = lowerstr(family);
	r: list of (string, string, string, array of int);
	for(l := fvalues; l != nil; l = tl l) {
		(f, k, n, nil) := hd l;
		if(f != family || k != kind || n != name)
			r = hd l :: r;
	}
	fvalues = (family, kind, name, vals) :: r;
}

featurevalues(family, kind, name: string): array of int
{
	family = lowerstr(family);
	for(l := fvalues; l != nil; l = tl l) {
		(f, k, n, v) := hd l;
		if(f == family && k == kind && n == name)
			return v;
	}
	return nil;
}

lowerstr(s: string): string
{
	for(i := 0; i < len s; i++)
		if(s[i] >= 'A' && s[i] <= 'Z')
			s[i] += 'a' - 'A';
	return s;
}

shape(f: ref Typeface, s: string): array of ref Slot
{
	a := array[len s] of ref Slot;
	slot := array[len s] of int;	# each character's slot, or -1
	n := 0;
	for(i := 0; i < len s; i++) {
		slot[i] = -1;
		if(zerowidth(s[i]))
			continue;
		(o, g) := glyph(f, s[i]);
		slot[i] = n;
		# a letter and the marks after it that its face has as one
		# character are drawn as that (canonical composition, as
		# HarfBuzz composes: Ι with a dialytika is Ϊ, its own glyph)
		(c, at, nc) := (s[i], i, 1);
		while(o != nil && bidi != nil && i+1 < len s && (k := bidi->compose(c, s[i+1])) != 0) {
			(ko, kg) := glyph(f, k);
			if(ko != o || kg == 0)
				break;
			(c, g) = (k, kg);
			i++;
			slot[i] = -1;
			nc++;
		}
		a[n++] = ref Slot(o, g, c, nc, at, 0, 0.0, 0.0);
	}
	a = a[0:n];
	if(f.vert)
		for(i = 0; i < n; i++)
			if(i > 0 && bidi != nil && bidi->joining(a[i].c) == Bidi->JT)
				a[i].up = a[i-1].up;
			else
				a[i].up = f.vert == 2 && !(a[i].c >= 16r1800 && a[i].c <= 16r18AF) || isupright(a[i].c);	# (Mongolian lies along the line whatever is asked, as Blink has it: mongolian-orientation-001)
	joinforms(s, slot, a);
	# the font's substitutions (single, alternate, ligature), over
	# runs of one outline face
	for(i = 0; i < n; ) {
		o := a[i].o;
		j := i + 1;
		while(j < n && a[j].o == o && a[j].up == a[i].up)
			j++;
		if(o != nil) {
			gids := array[j - i] of int;
			for(k := i; k < j; k++)
				gids[k - i] = a[k].g;
			sc: string;
			for(k = i; k < j && sc == nil; k++)
				sc = scripttag(a[k].c);
			if(sc == nil) {	# punctuation alone, which is of the script of the text round it
				case f.lang {
				"ZHS " or "ZHT " or "ZHH " or "JAN " or "KOR " =>
					sc = "hani";
				* =>
					if(a[i].c >= 16r3000 && a[i].c < 16r3100 || a[i].c >= 16rFF00 && a[i].c < 16rFFF0)
						sc = "hani";
				}
			}
			(feats, key) := featset(f, o, sc);
			if(a[i].up)
				(feats, key) = (vertfeats(feats), key + "|up");
			(r, cnt) := o.substitute(gids, feats, sc, f.lang, key);
			if(cnt == nil) {
				if(r != gids)
					for(k = i; k < j; k++)
						a[k].g = r[k - i];
			} else {
				b := array[n - (j - i) + len r] of ref Slot;
				b[0:] = a[0:i];
				# each result begins where its first component did,
				# and keeps its character when it stands for one
				at := i;
				for(k = 0; k < len r; k++) {
					c := 0;
					if(cnt[k] == 1)
						c = a[at].c;
					b[i + k] = ref Slot(o, r[k], c, cnt[k], a[at].at, a[at].up, 0.0, 0.0);
					at += cnt[k];
				}
				b[i + len r:] = a[j:];
				a = b;
				n = len a;
				j = i + len r;
			}
		}
		i = j;
	}
	return a;
}

# the features of upright text: those for horizontal text alone, which
# are the first of their names in the list (defaults), are not on, and
# the vertical forms are
vertfeats(l: list of (string, int)): list of (string, int)
{
	r: list of (string, int);
	seen := 0;
	for(; l != nil; l = tl l) {
		b := 0;
		case (hd l).t0 {
		"calt" =>	b = 1;
		"clig" =>	b = 2;
		"liga" =>	b = 4;
		"kern" =>	b = 8;
		}
		if(b != 0 && !(seen & b)) {
			seen |= b;
			continue;
		}
		r = hd l :: r;
	}
	return ("vert", 1) :: rev(r);	# (before the page's own: font-default-04)
}

# what stands upright in a vertical line of mixed orientation: those
# of Vertical_Orientation U, Tu and Tr (UAX #50, Unicode 15), as Blink
# has it; the font's vertical forms turn the last (brackets, the
# prolonged sound mark)
uprights := array[] of {
	16rA7, 16rA7, 16rA9, 16rA9, 16rAE, 16rAE, 16rB1, 16rB1, 16rBC, 16rBE,
	16rD7, 16rD7, 16rF7, 16rF7, 16r2EA, 16r2EB, 16r1100, 16r11FF, 16r1401, 16r167F,
	16r18B0, 16r18FF, 16r2016, 16r2016, 16r2020, 16r2021, 16r2030, 16r2031, 16r203B, 16r203C,
	16r2042, 16r2042, 16r2047, 16r2049, 16r2051, 16r2051, 16r2065, 16r2065, 16r20DD, 16r20E0,
	16r20E2, 16r20E4, 16r2100, 16r2101, 16r2103, 16r2109, 16r210F, 16r210F, 16r2113, 16r2114,
	16r2116, 16r2117, 16r211E, 16r2123, 16r2125, 16r2125, 16r2127, 16r2127, 16r2129, 16r2129,
	16r212E, 16r212E, 16r2135, 16r213F, 16r2145, 16r214A, 16r214C, 16r214D, 16r214F, 16r2189,
	16r218C, 16r218F, 16r221E, 16r221E, 16r2234, 16r2235, 16r2300, 16r2307, 16r230C, 16r231F,
	16r2324, 16r232B, 16r237D, 16r239A, 16r23BE, 16r23CD, 16r23CF, 16r23CF, 16r23D1, 16r23DB,
	16r23E2, 16r2422, 16r2424, 16r24FF, 16r25A0, 16r2619, 16r2620, 16r2767, 16r2776, 16r2793,
	16r2B12, 16r2B2F, 16r2B50, 16r2B59, 16r2B97, 16r2B97, 16r2BB8, 16r2BD1, 16r2BD3, 16r2BEB,
	16r2BF0, 16r2BFF, 16r2E50, 16r2E51, 16r2E80, 16rA4CF, 16rA960, 16rA97F, 16rAC00, 16rD7FF,
	16rE000, 16rFAFF, 16rFE10, 16rFE1F, 16rFE30, 16rFE48, 16rFE50, 16rFE57, 16rFE59, 16rFE62,
	16rFE67, 16rFE6F, 16rFF01, 16rFF0C, 16rFF0E, 16rFF1B, 16rFF1F, 16rFF60, 16rFFE0, 16rFFE7,
	16rFFF0, 16rFFF8, 16rFFFC, 16rFFFD, 16r10980, 16r1099F, 16r11580, 16r115FF, 16r11A00, 16r11ABF,
	16r13000, 16r1345F, 16r14400, 16r1467F, 16r16FE0, 16r18D7F, 16r1AFF0, 16r1B2FF, 16r1CF00, 16r1CFCF,
	16r1D000, 16r1D1FF, 16r1D2E0, 16r1D37F, 16r1D800, 16r1DAAF, 16r1F000, 16r1F7FF, 16r1F900, 16r1FAFF,
	16r20000, 16r2FFFD, 16r30000, 16r3FFFD, 16rF0000, 16rFFFFD, 16r100000, 16r10FFFD
};

isupright(c: int): int
{
	(lo, hi) := (0, len uprights / 2);
	while(lo < hi) {
		m := (lo + hi) / 2;
		if(c < uprights[2*m])
			hi = m;
		else if(c > uprights[2*m+1])
			lo = m + 1;
		else
			return 1;
	}
	return 0;
}

# how far on an upright glyph takes the line: its vertical advance, or
# where its font has none, its font's height
upadvance(f: ref Typeface, o: ref OutlineFont->Face, g, c: int): real
{
	if(defignorable(c))
		return 0.0;
	if(o == nil) {
		if(widechar(c))
			return f.size;
		return f.ascent + f.descent;
	}
	gs := gsize(f, o);
	if((a := o.vadvance(g, gs)) >= 0.0)
		return a;
	if(o == f.outline)
		return real (ir(f.ascent) + ir(f.descent));
	k := gs / real o.upem;
	return real (ir(real o.ascent * k) + ir(real -o.descent * k));
}

# An upright glyph's mask, as it is in the line's frame: turned a
# quarter back, for the line's turning to stand it up
Umask: adt {
	o:	ref OutlineFont->Face;
	ft:	ref Font;	# the bitmap font's, where o is nil
	g:	int;		# or its character
	gs:	real;
	m:	ref Image;	# nil: no ink
	x, y:	int;		# where its corner is from the glyph's origin
};
Nuhash: con 512;
Umax: con 4096;
umasks: array of list of ref Umask;
numasks := 0;

# the bitmap glyph of c scaled by k (less than 1): each pixel the mean
# of what it covers; y how far its top is above the baseline
smallmask(ft: ref Font, c: int, k: real): ref Umask
{
	h := (c * 17 + int (k * 64.0)) & 16r7FFFFFFF;
	h %= Nuhash;
	if(umasks == nil || numasks >= Umax) {
		umasks = array[Nuhash] of list of ref Umask;
		numasks = 0;
	}
	for(l := umasks[h]; l != nil; l = tl l) {
		u := hd l;
		if(u.o == nil && u.ft == ft && u.g == -c && u.gs == k)
			return u;
	}
	u := ref Umask(nil, ft, -c, k, nil, 0, 0);
	umasks[h] = u :: umasks[h];
	numasks++;
	t := "";
	t[0] = c;
	(w, ht) := (ft.width(t), ft.height);
	if(display == nil || w <= 0 || ht <= 0 || w > 256 || ht > 256)
		return u;
	im := display.newimage(((0, 0), (w, ht)), Draw->GREY8, 0, Draw->Black);
	if(im == nil)
		return u;
	im.text(Point(0, 0), display.white, (0, 0), ft, t);
	buf := array[w * ht] of byte;
	if(im.readpixels(im.r, buf) != len buf)
		return u;
	# (its baseline on a whole row)
	asc := int (real ft.ascent * k);
	nw := ceiling(real w * k);
	nh := asc + ceiling(real (ht - ft.ascent) * k) + 1;
	out := array[nw * nh] of byte;
	for(y := 0; y < nh; y++) {
		y0 := real ft.ascent + real (y - asc) / k;
		y1 := y0 + 1.0/k;
		for(x := 0; x < nw; x++) {
			(x0, x1) := (real x / k, real (x+1) / k);
			sum := 0.0;
			for(j := down(y0); j < ht && real j < y1; j++) {
				if(j < 0)
					continue;
				wy := least(y1, real (j+1)) - most(y0, real j);
				for(i := down(x0); i < w && real i < x1; i++)
					sum += real buf[j*w + i] * wy * (least(x1, real (i+1)) - most(x0, real i));
			}
			v := int (sum * k * k);
			if(v > 255)
				v = 255;
			out[y*nw + x] = byte v;
		}
	}
	m := display.newimage(((0, 0), (nw, nh)), Draw->GREY8, 0, Draw->Black);
	if(m == nil || m.writepixels(m.r, out) != len out)
		return u;
	u.m = m;
	u.y = asc;
	return u;
}

down(r: real): int
{
	i := int r;
	if(real i > r)
		i--;
	return i;
}

ceiling(r: real): int
{
	return -down(-r);
}

least(a, b: real): real
{
	if(a < b)
		return a;
	return b;
}

most(a, b: real): real
{
	if(a > b)
		return a;
	return b;
}

umask(o: ref OutlineFont->Face, ft: ref Font, g: int, gs: real): ref Umask
{
	h := (g * 31 + int (gs * 8.0)) & 16r7FFFFFFF;
	h %= Nuhash;
	if(umasks == nil || numasks >= Umax) {
		umasks = array[Nuhash] of list of ref Umask;
		numasks = 0;
	}
	for(l := umasks[h]; l != nil; l = tl l) {
		u := hd l;
		if(u.o == o && u.ft == ft && u.g == g && u.gs == gs)
			return u;
	}
	u := ref Umask(o, ft, g, gs, nil, 0, 0);
	umasks[h] = u :: umasks[h];
	numasks++;
	if(gs > 2000.0 || display == nil)
		return u;
	e := int gs + 4;
	(w, ht) := (4*e, 4*e);
	org := Point(3*e/2, 5*e/2);
	im := display.newimage(((0, 0), (w, ht)), Draw->GREY8, 0, Draw->Black);
	if(im == nil)
		return u;
	if(o != nil)
		o.drawglyph(g, gs, im, org, display.white);
	else {
		t := "";
		t[0] = g;
		im.text(Point(org.x, org.y - ft.ascent), display.white, (0, 0), ft, t);
	}
	buf := array[w * ht] of byte;
	if(im.readpixels(im.r, buf) != len buf)
		return u;
	r := Rect((w, ht), (-1, -1));
	for(y := 0; y < ht; y++)
		for(x := 0; x < w; x++)
			if(buf[y*w + x] != byte 0) {
				if(x < r.min.x)
					r.min.x = x;
				if(x > r.max.x)
					r.max.x = x;
				if(y < r.min.y)
					r.min.y = y;
				r.max.y = y;
			}
	if(r.max.x < 0)
		return u;
	r.max = r.max.add((1, 1));
	(rw, rh) := (r.dy(), r.dx());
	m := display.newimage(((0, 0), (rw, rh)), Draw->GREY8, 0, Draw->Black);
	if(m == nil)
		return u;
	b := array[rw * rh] of byte;
	for(y = 0; y < rh; y++)
		for(x = 0; x < rw; x++)
			b[y*rw + x] = buf[(r.min.y + x)*w + r.max.x - 1 - y];
	m.writepixels(m.r, b);
	u.m = m;
	u.x = r.min.y - org.y;
	u.y = org.x - r.max.x;
	return u;
}

# upright: slot s at x along the line, whose middle is at yc
drawup(f: ref Typeface, dst: ref Image, s: ref Slot, x, yc: real, src: ref Image)
{
	(o, g, c) := (s.o, s.g, s.c);
	if((c == ' ' || c == 16rA0) && (f.parts == nil || o == nil))
		return;
	vo, w: real;
	gs := f.size;
	ft: ref Font;
	if(o == nil && f.fallback != nil) {
		ft = f.fallback;
		g = c;
		t := "";
		t[0] = c;
		w = real ft.width(t);
		# (in the middle of its em)
		vo = (upadvance(f, o, g, c) - real ft.height)/2.0 + real ft.ascent;
	} else {
		if(o == nil)
			(o, g) = (f.outline, 0);
		if(o == nil)
			return;
		gs = gsize(f, o);
		w = o.advance(g, gs);
		vo = o.vorigin(g, gs);
		if(vo < 0.0 && o == f.outline)
			vo = f.ascent;
		else if(vo < 0.0)
			vo = real o.ascent * gs / real o.upem;
	}
	if(ft != nil)
		x += 0.02;	# (a bitmap's: not half a pixel down for a rounding of its place)
	p := Point(ir(x + vo - s.my), ir(yc + w/2.0 - s.mx));
	layers: array of (int, int);
	if(o != nil)
		layers = o.layers(g);
	if(layers == nil)
		layers = array[] of {(g, 16rFFFF)};
	cs: array of int;
	if(len layers > 1 || layers[0].t1 != 16rFFFF)
		cs = colours(o, f.pal);
	for(i := 0; i < len layers; i++) {
		(lg, e) := layers[i];
		img := src;
		if(e < len cs)
			img = palimg(cs[e]);
		u := umask(o, ft, lg, gs);
		if(img == nil || u.m == nil)
			continue;
		for(k := 0; k <= f.embolden; k++) {
			q := Point(p.x + u.x, p.y + u.y - k);
			dst.gendraw((q, q.add(u.m.r.max)), img, (0, 0), u.m, (0, 0));
		}
	}
}

ir(v: real): int
{
	return int v;	# (to the nearest)
}

# Cursive joining (Unicode chapter 9): each letter takes its initial,
# medial, final or isolated form by whether its neighbours join to it,
# through the font's init, medi, fina and isol features.  Transparent
# characters (marks) are looked past; a zero width joiner at either
# end stands for a joining neighbour beyond this run (layout puts one
# there where a run continues across an inline box's edge).
joinforms(s: string, slot: array of int, a: array of ref Slot)
{
	if(bidi == nil)
		return;
	jt := array[len s] of int;
	any := 0;
	for(i := 0; i < len s; i++) {
		jt[i] = bidi->joining(s[i]);
		if(jt[i] != Bidi->JU && jt[i] != Bidi->JT)
			any = 1;
	}
	if(!any)
		return;
	for(i = 0; i < len s; i++) {
		t := jt[i];
		if(t != Bidi->JD && t != Bidi->JR && t != Bidi->JL || slot[i] < 0 || a[slot[i]].o == nil)
			continue;
		prev := Bidi->JU;
		for(j := i - 1; j >= 0; j--)
			if(jt[j] != Bidi->JT) {
				prev = jt[j];
				break;
			}
		next := Bidi->JU;
		for(j = i + 1; j < len s; j++)
			if(jt[j] != Bidi->JT) {
				next = jt[j];
				break;
			}
		before := (t == Bidi->JD || t == Bidi->JR) && (prev == Bidi->JD || prev == Bidi->JL || prev == Bidi->JC);
		after := (t == Bidi->JD || t == Bidi->JL) && (next == Bidi->JD || next == Bidi->JR || next == Bidi->JC);
		feat := "isol";
		if(before && after)
			feat = "medi";
		else if(before)
			feat = "fina";
		else if(after)
			feat = "init";
		k := slot[i];
		a[k].g = a[k].o.subst(feat, a[k].g);
	}
}

# Where each shaped glyph goes: its x, its advance, and its y offset
# (up), in logical order; the total width.  Pair kerning between
# glyphs of one face; a combining mark the font attaches to its base
# sits on the base's anchor and advances nothing.
positions(f: ref Typeface, a: array of ref Slot): (array of real, array of real, array of real, array of int, real)
{
	(xs, adv, ys, on, x) := positions0(f, a);
	han := 0;
	for(i := 0; i < len a; i++)
		if(a[i].c >= 16r2018 && a[i].o != nil) {
			han = 1;
			break;
		}
	(hf, vf) := adjusting(f);
	if(!han || hf == nil && vf == nil && f.trim == 1)
		return (xs, adv, ys, on, x);
	# fullwidth punctuation beside other punctuation loses its blank
	# half (Text 4 8.4), by the font's own halt or vhal; or all of
	# them, where that or palt is asked for by name
	d := 0.0;	# how far those before have moved the rest
	(kp, wp, ip) := (0, 0.0, -1);
	for(i = 0; i < len a; i++) {
		if(on[i] >= 0) {
			xs[i] += d;
			continue;
		}
		if(hf != nil || vf != nil) {
			ft := hf;
			if(a[i].up)
				ft = vf;
			(ok, pl, da) := adjusted(f, a[i], ft);
			xs[i] += d;
			if(ok) {
				xs[i] += pl;
				adv[i] += da;
				d += da;
			}
			continue;
		}
		(k, w, pl) := blankhalf(f, a[i]);
		if(f.trim == 3 && k && w > 0.0) {
			xs[i] += d + pl;
			adv[i] -= w;
			d -= w;
			continue;
		}
		if(ip >= 0 && kp == Hclose && (k == Hclose || k == Hmid || k == Nclose)) {
			adv[ip] -= wp;
			d -= wp;
		} else if(k == Hopen && (kp && kp != Nclose || i == 0 && f.trim == 2))
			(xs[i], adv[i], d) = (xs[i] + pl + w, adv[i] - pl - w, d - w);
		xs[i] += d;
		(kp, wp, ip) = (k, w, i);
	}
	return (xs, adv, ys, on, x + d);
}

Hopen, Hclose, Hmid, Nopen, Nclose: con 1 + iota;	# (N: narrow, with no blank half)

# the features by which a face's fullwidth glyphs are set narrower,
# asked for by name: of those that lie along the line, and of those that stand upright in a vertical one
adjusting(f: ref Typeface): (string, string)
{
	h, v: string;
	for(l := f.feats; l != nil; l = tl l) {
		(t, on) := hd l;
		case t {
		"halt" or "palt" =>
			if(on)
				h = t;
			else if(h == t)
				h = nil;
		"vhal" or "vpal" =>
			if(on)
				v = t;
			else if(v == t)
				v = nil;
		}
	}
	if(!f.vert)
		v = nil;
	return (h, v);
}

adjusts(f: ref Typeface): int
{
	(h, v) := adjusting(f);
	return h != nil || v != nil;
}

# what feat does to a glyph along the line: how far on it is drawn, and how much longer its advance
adjusted(f: ref Typeface, s: ref Slot, feat: string): (int, real, real)
{
	if(s.o == nil || s.o.upem <= 0 || feat == nil)
		return (0, 0.0, 0.0);
	(ok, x, y, w, h) := s.o.adjust(feat, s.g);
	k := gsize(f, s.o) / real s.o.upem;
	if(s.up)
		return (ok, real -y * k, real h * k);
	return (ok, real x * k, real w * k);
}

# the blank half of a fullwidth punctuation mark: which side it is
# on, by the class of its character (Text 4 8.4.2) and, for the stops,
# commas and colons, whose place is the language's, by what the font
# trims of it; 0 where it has none, or the font none to trim.  And
# how wide it is, and how far on the font has the glyph without it
blankhalf(f: ref Typeface, s: ref Slot): (int, real, real)
{
	k := 0;
	case s.c {
	'(' or '[' or '{' =>
		return (Nopen, 0.0, 0.0);
	')' or ']' or '}' =>
		return (Nclose, 0.0, 0.0);
	16r3000 =>
		return (Hmid, 0.0, 0.0);
	16r2018 or 16r201C or 16r3008 or 16r300A or 16r300C or 16r300E or 16r3010 or 16r3014 or 16r3016 or 16r3018 or 16r301A or 16r301D or
	16rFF08 or 16rFF3B or 16rFF5B or 16rFF5F =>
		k = Hopen;
	16r2019 or 16r201D or 16r3009 or 16r300B or 16r300D or 16r300F or 16r3011 or 16r3015 or 16r3017 or 16r3019 or 16r301B or 16r301E or 16r301F or
	16rFF09 or 16rFF3D or 16rFF5D or 16rFF60 =>
		k = Hclose;
	16r30FB =>
		k = Hmid;
	16r3001 or 16r3002 or 16rFF0C or 16rFF0E or 16rFF1A or 16rFF1B =>
		k = -1;
	* =>
		return (0, 0.0, 0.0);
	}
	feat := "halt";
	if(s.up)
		feat = "vhal";
	(ok, pl, da) := adjusted(f, s, feat);
	if(!ok || da > -0.4 * f.size) {
		case s.c {
		16r2018 or 16r201C =>
			return (Nopen, 0.0, 0.0);
		16r2019 or 16r201D =>
			return (Nclose, 0.0, 0.0);
		}
		return (0, 0.0, 0.0);
	}
	if(k == Hmid)
		return (Hmid, -da, pl);
	if(k == -1) {
		k = Hclose;
		if(pl < 0.1 * da)
			k = Hmid;
	}
	return (k, -da, pl);
}

slotof(f: ref Typeface, c: int): ref Slot
{
	s := "";
	s[0] = c;
	a := shape(f, s);
	if(len a != 1)
		return nil;
	return a[0];
}

trimpair(fa: ref Typeface, a: int, fb: ref Typeface, b: int): (int, real)
{
	if(a < 16r2018 && b < 16r2018 || fa == nil || fb == nil || fa.trim & 1 || fb.trim & 1 || adjusts(fa) || adjusts(fb))
		return (0, 0.0);
	(sa, sb) := (slotof(fa, a), slotof(fb, b));
	if(sa == nil || sb == nil)
		return (0, 0.0);
	(ka, wa, nil) := blankhalf(fa, sa);
	if(ka == 0)
		return (0, 0.0);
	(kb, wb, nil) := blankhalf(fb, sb);
	if(ka == Hclose && (kb == Hclose || kb == Hmid || kb == Nclose))
		return (1, wa);
	if(kb == Hopen && ka != Nclose)
		return (2, wb);
	return (0, 0.0);
}

opener(f: ref Typeface, c: int): int
{
	if(f == nil || c < 16r2018 || f.trim & 1 || adjusts(f) || (s := slotof(f, c)) == nil)
		return 0;
	(k, nil, nil) := blankhalf(f, s);
	return k == Hopen;
}

# the languages whose letters fonts have forms of their own for, and
# OpenType's names of them
langtags := array[] of {
	("zh-hk", "ZHH "), ("zh-hant-hk", "ZHH "), ("zh-mo", "ZHH "), ("zh-tw", "ZHT "), ("zh-hant", "ZHT "), ("zh", "ZHS "), ("ja", "JAN "), ("ko", "KOR "),
	("tr", "TRK "), ("az", "AZE "), ("crh", "CRT "), ("tt", "TAT "), ("kk", "KAZ "), ("ro", "ROM "), ("mo", "MOL "), ("nl", "NLD "), ("ca", "CAT "), ("pl", "PLK "),
	("mt", "MTS "), ("gn", "GUA "), ("cy", "WEL "), ("sr", "SRB "), ("mk", "MKD "), ("bg", "BGR "), ("ba", "BSH "), ("cv", "CHU "),
	("ur", "URD "), ("sd", "SND "), ("fa", "FAR "), ("ks", "KSH "), ("mr", "MAR "), ("ne", "NEP "),
};

inlang(f: ref Typeface, lang: string): ref Typeface
{
	if(f == nil || lang == nil || f.lang != nil)
		return f;
	tag: string;
	for(i := 0; i < len langtags && tag == nil; i++) {
		(l, t) := langtags[i];
		if(len lang >= len l && lang[0:len l] == l && (len lang == len l || lang[len l] == '-'))
			tag = t;
	}
	if(tag == nil)
		return f;
	key := "in=" + tag;
	h := (hashstr(key) & 16r7FFFFFFF) % Nfcache;
	if(fcache == nil)
		fcache = array[Nfcache] of list of ref Fcache;
	for(cl := fcache[h]; cl != nil; cl = tl cl) {
		c := hd cl;
		if(c.base == f && c.key == key)
			return c.f;
	}
	n := ref *f;
	n.lang = tag;
	n.fkey = key + ";" + f.fkey;
	fcache[h] = ref Fcache(f, key, n.nokern, n) :: fcache[h];
	return n;
}

trimmed(f: ref Typeface, how: int): ref Typeface
{
	if(f == nil || f.trim == how)
		return f;
	key := sys->sprint("trim=%d", how);
	h := (hashstr(key) & 16r7FFFFFFF) % Nfcache;
	if(fcache == nil)
		fcache = array[Nfcache] of list of ref Fcache;
	for(cl := fcache[h]; cl != nil; cl = tl cl) {
		c := hd cl;
		if(c.base == f && c.key == key)
			return c.f;
	}
	n := ref *f;
	n.trim = how;
	if(how == 2)
		n.whole = f;
	fcache[h] = ref Fcache(f, key, n.nokern, n) :: fcache[h];
	return n;
}

positions0(f: ref Typeface, a: array of ref Slot): (array of real, array of real, array of real, array of int, real)
{
	xs := array[len a] of real;
	adv := array[len a] of real;
	ys := array[len a] of real;
	on := array[len a] of int;	# the base a mark sits on, or -1
	x := 0.0;
	po: ref OutlineFont->Face;
	pg := -1;
	pc := ' ';
	base := -1;	# the last glyph that was not a mark
	for(i := 0; i < len a; i++) {
		(o, g, c) := (a[i].o, a[i].g, a[i].c);
		ys[i] = 0.0;
		on[i] = -1;
		if(a[i].up) {
			if(base >= 0 && a[base].up && o != nil && a[base].o == o && bidi != nil && bidi->joining(c) == Bidi->JT) {
				(ok, dx, dy) := o.markanchor(a[base].g, g);
				if(ok) {
					# (its cell is its base's, its glyph centred there by its own width)
					k := gsize(f, o) / real o.upem;
					w := o.advance(a[base].g, gsize(f, o)) - o.advance(g, gsize(f, o));
					(a[i].mx, a[i].my) = (real dx * k - w/2.0, real dy * k);
					(xs[i], adv[i], on[i]) = (xs[base], 0.0, base);
					continue;
				}
			}
			(po, pg, pc) = (nil, -1, ' ');
			xs[i] = x;
			adv[i] = upadvance(f, o, g, c);
			x += adv[i];
			base = i;
			continue;
		}
		if(o != nil && base >= 0 && a[base].o == o && bidi != nil && bidi->joining(c) == Bidi->JT) {
			(ok, dx, dy) := o.markanchor(a[base].g, g);
			if(ok) {
				k := gsize(f, o) / real o.upem;
				xs[i] = xs[base] + real dx * k;
				ys[i] = real dy * k;
				adv[i] = 0.0;
				on[i] = base;
				continue;
			}
		}
		if(base >= 0 && c >= 16r300 && bidi != nil && bidi->joining(c) == Bidi->JT && (w := advanceg(f, o, g, c)) > 0.0) {
			# a mark its font gives a width and no place: over what is
			# before it, and as wide as nothing (operator-dictionary-combining)
			(xs[i], adv[i], on[i]) = (x - w, 0.0, base);
			continue;
		}
		if(o != nil && o == po && !f.nokern && kernc(pc, c))
			x += real o.kern(pg, g) * gsize(f, o) / real o.upem;
		(po, pg, pc) = (o, g, c);
		xs[i] = x;
		adv[i] = advanceg(f, o, g, c);
		x += adv[i];
		base = i;
	}
	return (xs, adv, ys, on, x);
}

underline(f: ref Typeface): (real, real)
{
	o := f.outline;
	if(o == nil || o.upem <= 0)
		return (0.0, 0.0);
	(p, t) := o.underline();
	k := gsize(f, o) / real o.upem;
	return (real p * k, real t * k);
}

emascent(f: ref Typeface): real
{
	r := 0.0;
	if(f.outline != nil)
		r = f.outline.emascent();
	if(r <= 0.0 && f.ascent + f.descent > 0.0)
		r = f.ascent / (f.ascent + f.descent);
	return r * f.size;
}

# glyphs' ink in bands, as they are asked for
Inked: adt {
	o:	ref OutlineFont->Face;
	g:	int;
	y0, y1:	real;	# in the face's units
	r:	(int, real, real);
};
Ninked: con 509;
inked: array of list of ref Inked;
ninked := 0;

inkof(o: ref OutlineFont->Face, g: int, y0, y1: real): (int, real, real)
{
	h := ((g*31 + int y0)*31 + int y1) & 16r7FFFFFFF;
	h %= Ninked;
	if(inked == nil || ninked > 8*Ninked) {
		inked = array[Ninked] of list of ref Inked;
		ninked = 0;
	}
	for(l := inked[h]; l != nil; l = tl l) {
		e := hd l;
		if(e.o == o && e.g == g && e.y0 == y0 && e.y1 == y1)
			return e.r;
	}
	r := o.ink(g, y0, y1);
	inked[h] = ref Inked(o, g, y0, y1, r) :: inked[h];
	ninked++;
	return r;
}

inks(f: ref Typeface, s: string, y0, y1: real, rtl, all: int): list of (real, real)
{
	a := shape(f, s);
	(xs, adv, ys, on, w) := positions(f, a);
	r: list of (real, real);
	for(i := 0; i < len a; i++) {
		(o, g, c) := (a[i].o, a[i].g, a[i].c);
		if(a[i].up || c == ' ' || c == 16rA0 || defignorable(c) || !all && noskip(c))
			continue;
		if(o == nil) {
			if(f.fallback != nil || (o = f.outline) == nil)
				continue;
			g = 0;
		}
		if(o.upem <= 0)
			continue;
		k := gsize(f, o) / real o.upem;
		(any, lo, hi) := inkof(o, g, (y0 - ys[i])/k, (y1 - ys[i])/k);
		if(!any)
			continue;
		gx := xs[i];
		if(rtl) {
			gx = w - xs[i] - adv[i];
			if(on[i] >= 0)
				gx = w - xs[on[i]] - adv[on[i]] + xs[i] - xs[on[i]];
		}
		r = (gx + lo*k, gx + hi*k) :: r;
	}
	return r;
}

# ideographs and symbols of their scripts, which an underline goes
# through where ink is skipped by itself (Blink's IsCJKIdeographOrSymbol)
noskip(c: int): int
{
	return c >= 16r2E80 && c <= 16r9FFF || c >= 16rF900 && c <= 16rFAFF || c >= 16rFE30 && c <= 16rFE4F ||
		c >= 16rFF00 && c <= 16rFFEF || c >= 16r20000 && c <= 16r3FFFF;
}

Typeface.ligspan(f: self ref Typeface, a, b: string): int
{
	if(len a == 0 || len b == 0)
		return 0;
	sl := shape(f, a + b);
	for(i := 0; i < len sl; i++) {
		end := len a + len b;	# a slot's characters run to the next slot's
		if(i + 1 < len sl)
			end = sl[i+1].at;
		if(sl[i].at < len a && end > len a)
			return end - len a;
	}
	return 0;
}

# the faces that have ligatures with a space in them, and those that
# have not, as they are asked about
spaceligs: list of (ref OutlineFont->Face, int);

spacelig(f: ref Typeface): int
{
	(o, g) := glyph(f, ' ');
	if(o == nil)
		return 0;
	for(l := spaceligs; l != nil; l = tl l) {
		(lo, r) := hd l;
		if(lo == o)
			return r;
	}
	r := ofont->ligwith(o, g);
	spaceligs = (o, r) :: spaceligs;
	return r;
}

Typeface.has(f: self ref Typeface, c: int): int
{
	(o, nil) := glyph(f, c);
	return o != nil;
}

# Widths measured, by typeface and string: layout measures the same
# words again and again (each pass of a flex or grid container, each
# intrinsic size), and shaping one is most of a page's layout time.  A
# typeface's faces (parts) and kerning are part of the key, as a web
# font that comes changes them.
Wcache: adt {
	f:	ref Typeface;
	s:	string;
	w:	real;
	parts:	array of ref Part;
	nokern:	int;
};
Wbuckets: con 8192;
Wmax: con 65536;
wcache: array of list of ref Wcache;
nwcache := 0;

Typeface.width(f: self ref Typeface, s: string): real
{
	h := 0;
	for(i := 0; i < len s; i++)
		h = h * 31 + s[i];
	h = (h & 16r7FFFFFFF) % Wbuckets;
	if(wcache == nil)
		wcache = array[Wbuckets] of list of ref Wcache;
	for(l := wcache[h]; l != nil; l = tl l) {
		e := hd l;
		if(e.f == f && e.s == s && e.parts == f.parts && e.nokern == f.nokern)
			return e.w;
	}
	(nil, nil, nil, nil, w) := positions(f, shape(f, s));
	if(nwcache >= Wmax) {
		wcache = array[Wbuckets] of list of ref Wcache;
		nwcache = 0;
	}
	wcache[h] = ref Wcache(f, s, w, f.parts, f.nokern) :: wcache[h];
	nwcache++;
	return w;
}

Typeface.draw(f: self ref Typeface, dst: ref Image, p: Point, s: string, src: ref Image, rtl: int): real
{
	return f.drawat(dst, p, 0.0, s, src, rtl);
}

Typeface.drawat(f: self ref Typeface, dst: ref Image, p: Point, dx: real, s: string, src: ref Image, rtl: int): real
{
	a := shape(f, s);
	(xs, adv, ys, on, w) := positions(f, a);
	x0 := real p.x + dx;
	for(i := 0; i < len a; i++) {
		(o, g, c) := (a[i].o, a[i].g, a[i].c);
		gx := x0 + xs[i];
		if(rtl) {	# the first glyph at the right end
			gx = x0 + w - xs[i] - adv[i];
			if(on[i] >= 0)	# a mark keeps its offset from its base
				gx = x0 + w - xs[on[i]] - adv[on[i]] + xs[i] - xs[on[i]];
		}
		gy := p.y - int ys[i];
		if(defignorable(c))
			continue;
		if(a[i].up) {
			drawup(f, dst, a[i], gx, real (p.y - (ir(f.ascent) - ir(f.descent)) / 2), src);
			continue;
		}
		if(o == nil && c >= 16rFF01 && c <= 16rFF5E) {
			# a fullwidth form the face lacks: its ASCII letter's glyph
			# in an em, placed as a fullwidth font places it (the
			# bitmaps' are not these letters)
			(ao, ag) := glyph(f, c - 16rFEE0);
			if(ao != nil) {
				aw := ao.advance(ag, gsize(f, ao));
				case c {
				16rFF09 or 16rFF0C or 16rFF0E or 16rFF3D or 16rFF5D =>
					;
				16rFF08 or 16rFF3B or 16rFF5B =>
					gx += adv[i] - aw;
				* =>
					gx += (adv[i] - aw) / 2.0;
				}
				ao.drawglyph(ag, gsize(f, ao), dst, Point(int gx, gy), src);
				continue;
			}
		}
		if(o == nil && f.fallback != nil) {
			t := "";
			t[0] = c;
			# bitmap fallback: align its baseline with ours, a wide
			# character centred in its em
			# (a closing bracket, comma or full stop at its start, an
			# opening bracket at its end, as CJK fonts draw them:
			# line-break-anywhere-001)
			bw := real f.fallback.width(t);
			if(widechar(c) && bw > adv[i] + 1.0 && adv[i] >= 3.0) {
				# smaller than the smallest of them (a ruby annotation's): scaled down
				u := smallmask(f.fallback, c, adv[i] / bw);
				if(u.m != nil) {
					q := Point(int (gx + 0.02), gy - u.y);
					dst.gendraw((q, q.add(u.m.r.max)), src, (0, 0), u.m, (0, 0));
					continue;
				}
			}
			if(widechar(c) && bw > 0.0 && adv[i] > bw)
				case c {
				16rFF09 or 16rFF0C or 16rFF0E or 16rFF3D or 16rFF5D or 16rFF60 =>
					;
				16rFF08 or 16rFF3B or 16rFF5B or 16rFF5F =>
					gx += adv[i] - bw;
				* =>
					gx += (adv[i] - bw) / 2.0;
				}
			dst.text(Point(int (gx + 0.02), gy - f.fallback.ascent), src, Point(0, 0), f.fallback, t);
			continue;
		}
		if(o == nil) {
			o = f.outline;
			g = 0;
			if(o == nil)
				continue;
		}
		if((c != ' ' && c != 16rA0 || f.parts != nil) && c != 16rAD) {	# a soft hyphen shows nothing (Text 3 §6.1: not taken as a break)
			gs := gsize(f, o);
			drawone(f, o, g, gs, dst, Point(int gx, gy), src);
			for(k := 1; k <= f.embolden; k++)	# synthetic bold: smeared to the right
				drawone(f, o, g, gs, dst, Point(int gx + k, gy), src);
		}
	}
	return w;
}

pathdata(f: ref Typeface, s: string, m: array of real, rtl: int): string
{
	r := "";
	a := shape(f, s);
	(xs, adv, ys, on, w) := positions(f, a);
	for(i := 0; i < len a; i++) {
		(o, g, c) := (a[i].o, a[i].g, a[i].c);
		if(defignorable(c) || c == ' ' || c == 16rA0 && f.parts == nil || c == 16rAD)
			continue;
		if(o == nil) {
			if((o = f.outline) == nil || c == 16r3000 || c >= 16r2000 && c <= 16r200A || c == 16r202F || c == 16r205F)
				continue;	# (a space no font has is still one)
			g = 0;
		}
		gx := xs[i];
		if(rtl) {
			gx = w - xs[i] - adv[i];
			if(on[i] >= 0)
				gx = w - xs[on[i]] - adv[on[i]] + xs[i] - xs[on[i]];
		}
		k := gsize(f, o) / real o.upem;
		gm := array[] of {m[0]*k, m[1]*k, -m[2]*k, -m[3]*k};
		for(e := 0; e <= f.embolden; e++) {
			u := gx + real e;
			r += o.pathdata(g, gm, m[0]*u - m[2]*ys[i] + m[4], m[1]*u - m[3]*ys[i] + m[5]);
		}
	}
	return r;
}

# ---- web fonts ----

Web: adt {
	family:	string;
	weight:	int;	# for matching: the weight, or the range's own nearest
	italic:	int;
	part:	ref Part;	# its outline nil until the face is used
	desc:	ref Desc;
	data:	array of byte;	# the file, until it is read (ready)
	bad:	int;	# it could not be read
	key:	string;	# the rule it is of, or nil
};

# A page's web faces are read when text is set in them, not when the
# page names them: CNN's front page has 17 @font-face rules, an Arabic
# face in two formats among them, and reading every WOFF2 (Brotli,
# then the glyphs' transforms) took 2.3 s before a line was laid out.
# Matching a family, its style and a declared weight needs no reading.
ready(w: ref Web): int
{
	if(w.part.outline != nil)
		return 1;
	if(w.bad)
		return 0;
	data := w.data;
	w.data = nil;
	err: string;
	if(len data >= 4 && string data[0:4] == "wOFF")
		(data, err) = woff(data);
	else if(len data >= 4 && string data[0:4] == "wOF2") {
		if(woff2 == nil && (woff2 = load Woff2 Woff2->PATH) == nil)
			err = sys->sprint("cannot load %s: %r", Woff2->PATH);
		else
			(data, err) = woff2->decode(data);
	}
	o: ref OutlineFont->Face;
	if(err == nil)
		(o, err) = ofont->open(data, "ttf");
	if(o == nil) {
		w.bad = 1;
		sys->fprint(sys->fildes(2), "charon: font %s: %s\n", w.family, err);
		return 0;
	}
	w.part.outline = o;
	# font-weight auto: the face's own weight, its OS/2 weight class (a
	# Bold file declared without a weight is bold, not made bolder:
	# font-synthesis-weight-webfont-bold)
	if(w.desc != nil && w.desc.wmax <= 0 && (wc := weightclass(data)) > 0)
		w.weight = wc;
	return 1;
}


webfaces: list of ref Web;

clearfaces()
{
	closefaces(facesof());
}

# the set's faces read, and those made from them for each variation (a
# variable face, one for each size: bbc.com's), to be closed; it has none
facesof(): list of ref OutlineFont->Face
{
	made := gone;
	gone = nil;
	for(wl := webfaces; wl != nil; wl = tl wl)
		if((hd wl).part.outline != nil)
			made = (hd wl).part.outline :: made;
	webfaces = nil;
	made = partsgone(made);
	fvalues = nil;
	nopalettes();
	partfeats = 0;
	fcache = nil;
	spaceligs = nil;
	# the typefaces made from them go too; the shipped ones stay
	for(h := 0; h < len cache; h++) {
		r: list of ref Typeface;
		for(cl := cache[h]; cl != nil; cl = tl cl)
			if((hd cl).parts == nil)
				r = hd cl :: r;
		cache[h] = r;
	}
	return made;
}

partsgone(made: list of ref OutlineFont->Face): list of ref OutlineFont->Face
{
	for(pm := partsmade; pm != nil; pm = tl pm) {
		(nil, nil, pa, nil) := hd pm;
		for(i := 0; i < len pa; i++)
			made = pa[i].outline :: made;
	}
	partsmade = nil;
	return made;
}

closefaces(l: list of ref OutlineFont->Face)
{
	for(; l != nil; l = tl l)
		(hd l).close();
}

# A document's downloaded faces and what is made from them: the set in
# use is the globals', put by here while another is
Set: adt {
	id:	int;
	web:	list of ref Web;
	made:	list of (string, string, array of ref Part, int);
	vals:	list of (string, string, string, array of int);
	pals:	list of (string, string, int, list of (int, int));
	feats:	int;
	gone:	list of ref OutlineFont->Face;
};
sets: list of ref Set;
curset := 0;
lastset := 0;
gone: list of ref OutlineFont->Face;	# no rule's any more, but something laid out may draw with them

newset(): int
{
	return ++lastset;
}

useset(id: int)
{
	if(id == curset)
		return;
	r: list of ref Set;
	n := ref Set(id, nil, nil, nil, nil, 0, nil);
	for(l := sets; l != nil; l = tl l)
		if((hd l).id == id)
			n = hd l;
		else
			r = hd l :: r;
	sets = ref Set(curset, webfaces, partsmade, fvalues, pvalues, partfeats, gone) :: r;
	curset = id;
	(webfaces, partsmade, fvalues) = (n.web, n.made, n.vals);
	(pvalues, pmade) = (n.pals, nil);
	(partfeats, gone) = (n.feats, n.gone);
}

dropset(id: int)
{
	was := curset;
	useset(id);
	closefaces(facesof());
	if(was == id)
		was = 0;
	useset(was);
	r: list of ref Set;
	for(l := sets; l != nil; l = tl l)
		if((hd l).id != id)
			r = hd l :: r;
	sets = r;
}

orderfaces(keys: list of string)
{
	r: list of ref Web;
	for(l := webfaces; l != nil; l = tl l)
		if((hd l).key == nil)	# (no rule's)
			r = hd l :: r;
	for(; keys != nil; keys = tl keys)
		for(l = webfaces; l != nil; l = tl l)
			if((hd l).key == hd keys) {
				r = hd l :: r;
				break;
			}
	for(l = webfaces; l != nil; l = tl l) {
		for(k := r; k != nil; k = tl k)
			if(hd k == hd l)
				break;
		if(k == nil && (hd l).part.outline != nil)
			gone = (hd l).part.outline :: gone;
	}
	webfaces = r;
	gone = partsgone(gone);
}

readall(f: string): array of byte
{
	fd := sys->open(f, Sys->OREAD);
	if(fd == nil)
		return nil;
	(ok, d) := sys->fstat(fd);
	if(ok < 0)
		return nil;
	b := array[int d.length] of byte;
	n := 0;
	while(n < len b && (k := sys->read(fd, b[n:], len b - n)) > 0)
		n += k;
	return b[0:n];
}

# what can be told of a font file without reading it: its kind, and
# that its header and table directory are within it
fontheader(d: array of byte): string
{
	n := len d;
	if(n < 12)
		return "too short";
	u16 := be16(d, 4);
	case string d[0:4] {
	"wOFF" or "wOF2" =>
		hdr := 44;
		ent := 20;
		if(string d[0:4] == "wOF2") {
			hdr = 48;
			ent = 2;	# (entries vary: at least a flag byte and a length)
		}
		if(n < hdr)
			return "a WOFF header cut short";
		if(be32(d, 8) != n)
			return "a WOFF whose length is not its own";
		nt := be16(d, 12);
		if(nt == 0 || hdr + ent*nt > n)
			return "a WOFF table directory not within it";
	"OTTO" or "true" or "ttcf" =>
		if(string d[0:4] != "ttcf" && (u16 == 0 || 12 + 16*u16 > n))
			return "a table directory not within it";
	* =>
		if(!(d[0] == byte 0 && d[1] == byte 1 && d[2] == byte 0 && d[3] == byte 0))
			return "not TrueType, OpenType, WOFF or WOFF2";
		if(u16 == 0 || 12 + 16*u16 > n)
			return "a table directory not within it";
	}
	return nil;
}

addface(family: string, weight, italic: int, ranges: array of int, data: array of byte): string
{
	(nil, err) := addface1(family, weight, italic, ranges, data);
	return err;
}

addface1(family: string, weight, italic: int, ranges: array of int, data: array of byte): (ref Web, string)
{
	# what is no font at all is refused now, as it was read (an EOT, an
	# SVG font); the rest is read when it is used (ready)
	if((err := fontheader(data)) != nil)
		return (nil, "cannot read the font: " + err);
	wf := ref Web(family, weight, italic, ref Part(nil, ranges, nil, nil, nil), nil, data, 0, nil);
	webfaces = wf :: webfaces;
	return (wf, nil);
}

addfacedesc(family: string, d: ref Desc, ranges: array of int, data: array of byte, key: string): string
{
	w := 400;
	if(d.wmin > 0)
		w = d.wmin;
	# the face made, not the head of the list: another page's fonts
	# (a frame's), or a reset, may have changed that since ("dereference
	# of nil" from a fuzzed page)
	(wf, err) := addface1(family, w, d.style > 0, ranges, data);
	if(err != nil)
		return err;
	wf.desc = d;	# (an auto weight is the face's own, which ready reads)
	wf.part.ov = d.ov;
	wf.key = key;
	if(d.feats != nil) {
		wf.part.feats = d.feats;
		wf.part.fkey = "";
		for(l := d.feats; l != nil; l = tl l)
			wf.part.fkey += sys->sprint("%s=%d;", (hd l).t0, (hd l).t1);
		partfeats = 1;
	}
	return nil;
}

# OS/2 usWeightClass, or 0
weightclass(d: array of byte): int
{
	if(d == nil || len d < 12)
		return 0;
	n := int d[4] << 8 | int d[5];
	for(i := 0; i < n && 12 + 16*i + 16 <= len d; i++) {
		t := 12 + 16*i;
		if(string d[t:t+4] != "OS/2")
			continue;
		o := int d[t+8] << 24 | int d[t+9] << 16 | int d[t+10] << 8 | int d[t+11];
		if(o < 0 || o + 6 > len d)
			return 0;
		return int d[o+4] << 8 | int d[o+5];
	}
	return 0;
}

# The faces of a downloaded family for a weight and slant, by the CSS
# font matching rules, simplified: the right slant if there is one,
# then the nearest weight (heavier first for bold, lighter for light).
# Every face of that weight and slant comes, one per unicode-range.
# the faces chosen for a family, weight and style, made once so that
# the Typeface cache can compare them
partsmade: list of (string, string, array of ref Part, int);

# the faces, and the weight they stand at (for synthetic bold)
webparts(family: string, weight, style: int, slant, stretch, size: real, vars: list of (string, real)): (array of ref Part, int)
{
	# the faces that match, chosen before any is read; read, and chosen
	# again without any that could not be
	faces: list of ref Web;
	best := 0;
	if((family = webname(family)) == nil)
		return (nil, 0);
	for(;;) {
		(faces, best) = choose(family, weight, style, slant, stretch);
		if(faces == nil)
			return (nil, 0);
		allread := 1;
		for(l := faces; l != nil; l = tl l)
			if(!ready(hd l))
				allread = 0;
		if(allread)
			break;
	}
	# the optical size follows the font size (font-optical-sizing:
	# auto, Fonts 4 §7.1), for faces with an opsz axis
	opsz := 0.0;
	for(l := faces; l != nil; l = tl l)
		if(hasaxis(ofont->axes((hd l).part.outline), "opsz")) {
			opsz = size;
			if((ov := (hd l).part.ov) != nil && ov[3] >= 0.0)
				opsz = size * ov[3];	# the size its size-adjust draws it at (variable-opsz-size-adjust)
		}
	if(vars != nil && (hd vars).t0 == "opsz" && (hd vars).t1 < 0.0) {	# font-optical-sizing: none (layout's mark)
		opsz = 0.0;
		vars = tl vars;
	}
	vk := sys->sprint("%d %d %g %g %g ", weight, style, slant, stretch, opsz);
	for(vl := vars; vl != nil; vl = tl vl)
		vk += sys->sprint("%s=%g,", (hd vl).t0, (hd vl).t1);
	for(pl := partsmade; pl != nil; pl = tl pl) {
		(pf, pv, pa, pw) := hd pl;
		if(pf == family && pv == vk)
			return (pa, pw);
	}
	(a, w) := webparts1(faces, best, weight, style, slant, stretch, opsz, vars);
	if(a != nil)
		partsmade = (family, vk, a, w) :: partsmade;
	return (a, w);
}

# Where a face comes in the order Fonts 4 §5.2 step 4b checks styles
# in, for the style and oblique angle wanted: a tier, then a key, each
# lower first.  An oblique face's range is taken at its angle nearest
# the one the order prefers; a normal face is an oblique angle of 0
# where an oblique one is wanted, and italic comes last for it
# (italic-oblique-fallback).
styleorder(w: ref Web, style: int, slant: real): (int, real)
{
	fs := 0;
	(amin, amax) := (14.0, 14.0);
	if(w.desc != nil && w.desc.style >= 0) {
		fs = w.desc.style;
		if(fs == 2)
			(amin, amax) = (w.desc.amin, w.desc.amax);
	} else if(w.italic)
		fs = 1;
	case style {
	1 =>
		# italic, then the obliques as an angle of 14deg orders them
		# (oblique-last-resort-weight-selection), then normal
		case fs {
		1 =>	return (0, 0.0);
		2 =>
			if(amax >= 14.0)
				return (1, rmax(14.0, amin));
			if(amax > 0.0)
				return (2, -amax);
			return (4, -amax);
		}
		return (3, 0.0);
	2 =>
		a := slant;
		if(fs == 1)
			return (4, 0.0);
		if(fs == 0)
			(amin, amax) = (0.0, 0.0);
		if(a >= 0.0) {
			if(amax >= a)
				return (0, rmax(a, amin));
			if(amax > 0.0)
				return (1, -amax);
			return (3, -amax);
		}
		if(amin <= a)
			return (0, -rmin(a, amax));
		if(amin <= 0.0)
			return (1, rmax(a, amin));
		return (3, amin);
	}
	case fs {
	0 =>	return (0, 0.0);
	2 =>
		if(amax >= 0.0)
			return (1, rmax(0.0, amin));
		return (3, -amax);
	}
	return (4, 0.0);	# (italic last: normal is an oblique angle of 0)
}

rmax(a, b: real): real
{
	if(a > b)
		return a;
	return b;
}

rmin(a, b: real): real
{
	if(a < b)
		return a;
	return b;
}

# The family's faces nearest the style and weight wanted (Fonts 4
# §5.2), and the weight they are at; none read but a face whose weight
# is its own (auto), which only reading it gives
choose(family: string, weight, style: int, slant, stretch: real): (list of ref Web, int)
{
	# the width first: the one wanted, else the nearest narrower when
	# it is normal or less, wider when more, then the other way (Fonts 4
	# §5.2 step 4a; font-stretch-01)
	bs := -1.0;
	for(l := webfaces; l != nil; l = tl l) {
		w := hd l;
		if(w.family != family || w.bad)
			continue;
		fs := facestretch(w, stretch);
		if(bs < 0.0 || widthbefore(fs, bs, stretch))
			bs = fs;
	}
	best := -1;
	(bt, bk) := (-1, 0.0);
	for(l = webfaces; l != nil; l = tl l) {
		w := hd l;
		if(w.family != family || w.bad || facestretch(w, stretch) != bs)
			continue;
		(t, k) := styleorder(w, style, slant);
		fw := faceweight(w, weight);
		if(w.bad)
			continue;
		if(bt < 0 || t < bt || t == bt && k < bk || t == bt && k == bk && closer(weight, fw, best)) {
			best = fw;
			(bt, bk) = (t, k);
		}
	}
	if(best < 0)
		return (nil, 0);
	r: list of ref Web;
	for(l = webfaces; l != nil; l = tl l) {
		w := hd l;
		if(w.family == family && !w.bad && facestretch(w, stretch) == bs && faceweight(w, weight) == best && styleorder(w, style, slant).t0 == bt && styleorder(w, style, slant).t1 == bk)
			r = w :: r;
	}
	# in the order of webfaces, as webparts1 has always taken them (a
	# part's unicode-range is tried in that order)
	o: list of ref Web;
	for(; r != nil; r = tl r)
		o = hd r :: o;
	return (o, best);
}

# whether a family is one the document downloaded
# The name @font-face rules are looked for by: none for a generic
# family, which no rule defines; a quoted one is a name like any other
# (Style's families keeps its quote)
webname(f: string): string
{
	if(generic(f))
		return nil;
	if(f != nil && f[0] == '"')
		return f[1:];
	return f;
}

isweb(family: string): int
{
	family = webname(family);
	for(l := webfaces; l != nil; l = tl l)
		if((hd l).family == family && !(hd l).bad)
			return 1;
	return 0;
}

# the width a face is matched by: a range's nearest to the one wanted,
# normal for a face that names none
facestretch(w: ref Web, stretch: real): real
{
	d := w.desc;
	if(d == nil || d.smax <= 0.0)
		return 100.0;
	if(stretch < d.smin)
		return d.smin;
	if(stretch > d.smax)
		return d.smax;
	return stretch;
}

# whether a face of width a is chosen before one of width b, for want
widthbefore(a, b, want: real): int
{
	if(a == b)
		return 0;
	if(a == want)
		return 1;
	if(b == want)
		return 0;
	# the preferred side: narrower at normal or less, wider past it
	na := a < want;
	nb := b < want;
	pref := want <= 100.0;
	if(na != nb)
		return na == pref;
	if(na)
		return a > b;	# both narrower: the nearer
	return a < b;		# both wider: the nearer
}

# the weight a face is matched by: a range's nearest to the one wanted
faceweight(w: ref Web, weight: int): int
{
	d := w.desc;
	if(d != nil && d.wmax <= 0 && ready(w)) {
		# auto: a variable face's own wght range
		for(al := ofont->axes(w.part.outline); al != nil; al = tl al) {
			(tag, mn, nil, mx) := hd al;
			if(tag == "wght") {
				if(real weight < mn)
					return int mn;
				if(real weight > mx)
					return int mx;
				return weight;
			}
		}
	}
	if(d == nil || d.wmax <= 0)
		return w.weight;
	if(weight < d.wmin)
		return d.wmin;
	if(weight > d.wmax)
		return d.wmax;
	return weight;
}


# the chosen faces, read, as parts at the weight, style and axes wanted
webparts1(faces: list of ref Web, best, weight, style: int, slant, stretch, opsz: real, vars: list of (string, real)): (array of ref Part, int)
{
	r: list of ref Part;
	sw := best;	# the weight it stands at, for synthetic bold
	for(l := faces; l != nil; l = tl l) {
		w := hd l;
		r = varied(w, weight, style, slant, stretch, opsz, vars) :: r;
		# a variable face whose weight is its own (auto) is not
		# made bolder past its range (synthetic-bold-out-of-
		# capabilities-range); one its rule holds to a weight is
		# (font-weight-3)
		if((w.desc == nil || w.desc.wmax <= 0) && hasaxis(ofont->axes(w.part.outline), "wght"))
			sw = weight;
	}
	# (the rule that came last first: of two that have a character, it is
	# the last's, Fonts 4 4.5)
	a := array[len r] of ref Part;
	for(i := len r - 1; r != nil; r = tl r)
		a[i--] = hd r;
	return (a, sw);
}

# A variable face (one with a wght axis) at the weight wanted: one
# file serves every weight (github.com's Mona Sans, nasa.gov's Inter);
# without this all of them were drawn at the default instance.
#
# The axes take, in order (Fonts 4 §7.2; vary takes the last value an
# axis is given): the weight, width and slant asked for, each within
# what the @font-face rule says of the face; the rule's
# font-variation-settings; the style's.
varied(w: ref Web, weight, style: int, slant, stretch, opsz: real, vars: list of (string, real)): ref Part
{
	p := w.part;
	axes := ofont->axes(p.outline);
	if(axes == nil)
		return p;
	d := w.desc;
	values: list of (string, real);
	for(al := axes; al != nil; al = tl al) {
		(tag, nil, nil, nil) := hd al;
		case tag {
		"wght" =>
			values = ("wght", real faceweight(w, weight)) :: values;
		"wdth" =>
			x := stretch;
			if(d != nil && d.smax > 0.0) {
				if(x < d.smin) x = d.smin;
				if(x > d.smax) x = d.smax;
			}
			values = ("wdth", x) :: values;
		"slnt" =>
			# oblique's angle, or italic's 14deg where the face has
			# no ital axis: slnt is the negative of the angle
			a := 0.0;
			if(style == 2)
				a = slant;
			else if(style == 1 && !hasaxis(axes, "ital"))
				a = 14.0;
			if(d != nil && d.style == 2) {
				if(a < d.amin) a = d.amin;
				if(a > d.amax) a = d.amax;
			} else if(d != nil && d.style >= 0)
				a = 0.0;	# a normal or italic face does not slant by the axis
			values = ("slnt", -a) :: values;
		"opsz" =>
			if(opsz > 0.0) {
				(nil, mn, nil, mx) := hd al;
				x := opsz;
				if(x < mn) x = mn;
				if(x > mx) x = mx;
				values = ("opsz", x) :: values;
			}
		"ital" =>
			it := 0.0;
			if(style == 1 && (d == nil || d.style != 0))
				it = 1.0;
			values = ("ital", it) :: values;
		}
	}
	if(d != nil)
		for(dl := d.vars; dl != nil; dl = tl dl)
			values = hd dl :: values;
	for(; vars != nil; vars = tl vars)
		values = hd vars :: values;
	r: list of (string, real);
	for(; values != nil; values = tl values)
		r = hd values :: r;
	return ref Part(ofont->vary(p.outline, r), p.ranges, p.feats, p.fkey, p.ov);
}

hasaxis(axes: list of (string, real, real, real), tag: string): int
{
	for(; axes != nil; axes = tl axes)
		if((hd axes).t0 == tag)
			return 1;
	return 0;
}

# is weight w a better match for want than the best so far?
closer(want, w, best: int): int
{
	if(best < 0)
		return 1;
	dw := w - want;
	db := best - want;
	if(dw == db)
		return 0;
	if(dw == 0)
		return 1;
	if(db == 0)
		return 0;
	# CSS: above 500 look heavier first, below 400 lighter first
	if(want > 500) {
		if((dw > 0) != (db > 0))
			return dw > 0;
	} else if(want < 400) {
		if((dw < 0) != (db < 0))
			return dw < 0;
	}
	if(dw < 0)
		dw = -dw;
	if(db < 0)
		db = -db;
	return dw < db;
}

hashstr(s: string): int
{
	h := 0;
	for(i := 0; i < len s; i++)
		h = (h*31 + s[i]) & 16r7FFFFFF;
	return h;
}

# A table's declared uncompressed length is the page's word for how much
# to allocate: bound it, and the font as a whole.
MAXTABLE: con 32*1024*1024;
MAXFONT: con 64*1024*1024;

# WOFF 1.0: the sfnt's tables, each zlib-compressed if that made it
# smaller; put them back into an sfnt.
woff(d: array of byte): (array of byte, string)
{
	if(len d < 44)
		return (nil, "short WOFF");
	flavor := be32(d, 4);
	ntab := be16(d, 12);
	if(44 + ntab*20 > len d)
		return (nil, "bad WOFF directory");
	tabs := array[ntab] of array of byte;
	tags := array[ntab] of int;
	sums := array[ntab] of int;
	size := 12 + 16*ntab;
	for(i := 0; i < ntab; i++) {
		e := 44 + i*20;
		tags[i] = be32(d, e);
		off := be32(d, e+4);
		clen := be32(d, e+8);
		olen := be32(d, e+12);
		sums[i] = be32(d, e+16);
		if(off < 0 || clen < 0 || off + clen > len d || olen < 0 || olen > MAXTABLE)
			return (nil, "bad WOFF table");
		t := d[off:off+clen];
		if(clen < olen) {
			t = unzlib(t, olen);
			if(t == nil)
				return (nil, "bad WOFF compression");
		}
		tabs[i] = t;
		size += (len t + 3) & ~3;
		if(size > MAXFONT)
			return (nil, "WOFF too large");
	}
	o := array[size] of {* => byte 0};
	put32(o, 0, flavor);
	put16(o, 4, ntab);
	es := 1;
	lg := 0;
	while(es*2 <= ntab) {
		es *= 2;
		lg++;
	}
	put16(o, 6, es*16);
	put16(o, 8, lg);
	put16(o, 10, ntab*16 - es*16);
	off := 12 + 16*ntab;
	for(i = 0; i < ntab; i++) {
		e := 12 + i*16;
		put32(o, e, tags[i]);
		put32(o, e+4, sums[i]);
		put32(o, e+8, off);
		put32(o, e+12, len tabs[i]);
		o[off:] = tabs[i];
		off += (len tabs[i] + 3) & ~3;
	}
	return (o, nil);
}

unzlib(data: array of byte, size: int): array of byte
{
	if(inflate == nil) {
		# given to the others only once it is ready: two of a page's
		# fonts opened at once, the second found it loaded and its
		# tables not made ("dereference of nil" in inflate)
		m := load Filter Filter->INFLATEPATH;
		if(m == nil)
			return nil;
		m->init();
		inflate = m;
	}
	out := array[size] of byte;
	n := 0;
	in := 0;
	rq := inflate->start("z");
	for(;;) {
		pick m := <-rq {
		Start =>
			;
		Fill =>
			k := len data - in;
			if(k > len m.buf)
				k = len m.buf;
			m.buf[0:] = data[in:in+k];
			in += k;
			m.reply <-= k;
		Result =>
			if(n + len m.buf > len out) {
				m.reply <-= -1;
				return nil;
			}
			out[n:] = m.buf;
			n += len m.buf;
			m.reply <-= 0;
		Info =>
			;
		Finished =>
			if(n != size)
				return nil;
			return out;
		Error =>
			return nil;
		}
	}
}

be16(d: array of byte, i: int): int
{
	return int d[i]<<8 | int d[i+1];
}

be32(d: array of byte, i: int): int
{
	return int d[i]<<24 | int d[i+1]<<16 | int d[i+2]<<8 | int d[i+3];
}

put16(d: array of byte, i, v: int)
{
	d[i] = byte (v>>8);
	d[i+1] = byte v;
}

put32(d: array of byte, i, v: int)
{
	d[i] = byte (v>>24);
	d[i+1] = byte (v>>16);
	d[i+2] = byte (v>>8);
	d[i+3] = byte v;
}
