#
# fonts.m - faces for the web engine.
#
# face() maps a computed style's font-family list, weight, style and
# size to a face: one of the shipped TrueType families (DejaVu Sans,
# Serif and Sans Mono, in four styles each, under /fonts/ttf/dejavu),
# drawn from outlines at exactly the size asked for.  Characters a face
# lacks fall back to the bitmap Unicode font, which covers CJK and
# symbols.  Faces are cached; glyphs are cached by outlinefont(2).
#
Fonts: module
{
	PATH:	con "/dis/lib/web/fonts.dis";
	DIR:	con "/fonts/ttf/dejavu";

	init:	fn(d: ref Draw->Display): string;

	Typeface: adt {
		outline:	ref OutlineFont->Face;
		size:	real;		# px
		ascent, descent:	real;	# px, both positive
		normal:	real;		# line-height: normal, px
		space:	real;		# width of U+0020
		fallback:	ref Draw->Font;
		parts:	array of ref Part;	# a web family: its faces, by unicode-range
		next:	cyclic ref Typeface;	# the next family, for what this one lacks
		nokern:	int;		# kerning off
		embolden:	int;	# synthetic bold: each glyph drawn again this many pixels to its right
		feats:	list of (string, int);	# OpenType features set over the defaults (font-variant, font-feature-settings): (tag, value), later replacing earlier
		fkey:	string;		# names feats and lang
		lang:	string;		# font-language-override: the OpenType language system ("TRK "), or nil
		own:	array of real;		# where the metrics above are the next family's (this one's ranges lack the space): its own ascent, descent and normal
		osize:	list of (ref OutlineFont->Face, real);	# font-size-adjust: a fallback's outlines at a size of their own (px)
		pal:	string;		# font-palette, or nil for normal: which of a colour font's palettes it is drawn in
		vert:	int;		# for a vertical line, laid out along x and turned a quarter clockwise when it is shown: 1 characters that stand upright in one (UAX #50) drawn so, on the line's middle, and as far on as they are high; 2 all of them; 0 none
		trim:	int;	# fullwidth punctuation (Text 4 8.4): 1 none set half-width beside other punctuation, 2 its first character too if it opens, 3 all of it
		whole:	cyclic ref Typeface;	# where trim is 2, the face without it

		width:	fn(f: self ref Typeface, s: string): real;
		has:	fn(f: self ref Typeface, c: int): int;	# a glyph for c, in it or its fallbacks (not the bitmap fallback)
		ligspan:	fn(f: self ref Typeface, a, b: string): int;	# how many characters of b a ligature begun in a takes
		xheight:	fn(f: self ref Typeface): real;
		baselines:	fn(f: self ref Typeface): (int, real, real);	# px above the alphabetic one: the hanging (the int's 1) and the ideographic (2), where the font says
		capheight:	fn(f: self ref Typeface): real;	# px: the top of "H" in the first available font
		kernpair:	fn(f: self ref Typeface, a, b: int): real;	# px between the characters a and b	# px: the top of "x" (the ex unit)
		draw:	fn(f: self ref Typeface, dst: ref Draw->Image, p: Draw->Point, s: string, src: ref Draw->Image, rtl: int): real;	# p is on the baseline; s in logical order, drawn from the right if rtl
		drawat:	fn(f: self ref Typeface, dst: ref Draw->Image, p: Draw->Point, dx: real, s: string, src: ref Draw->Image, rtl: int): real;	# as draw, from dx (a fraction) past p: each glyph is placed by its own position from there, rounded once
	};

	outlines:	fn(): OutlineFont;	# the module its faces are of, for their methods
	# the outlines that have a glyph for c, f's or its fallbacks', and it; -1 where none has
	glyph:	fn(f: ref Typeface, c: int): (ref OutlineFont->Face, int);
	# where f's underline goes by its own word: its top below the
	# baseline and its thickness, in px, 0.0 where it does not say
	underline:	fn(f: ref Typeface): (real, real);
	emascent:	fn(f: ref Typeface): real;	# px of f's em box above the baseline
	# what of s's glyphs is between y0 and y1 (px above the baseline),
	# a stretch across for each with any, from where s starts: ideographs
	# aside unless all (text-decoration-skip-ink)
	inks:	fn(f: ref Typeface, s: string, y0, y1: real, rtl, all: int): list of (real, real);

	# s's glyphs as SVG path data, those that have outlines: the point
	# (u, v) of the text as draw would set it from 0 0, in px with y
	# down, at (m[0]*u + m[2]*v + m[4], m[1]*u + m[3]*v + m[5])
	pathdata:	fn(f: ref Typeface, s: string, m: array of real, rtl: int): string;

	# one face of a web font family, for the code points in ranges
	# (pairs, inclusive; nil for all)
	Part: adt {
		outline:	ref OutlineFont->Face;
		ranges:	array of int;
		feats:	list of (string, int);	# its @font-face font-feature-settings, under the Typeface's
		fkey:	string;
		ov:	array of real;	# its ascent-, descent-, line-gap-override and size-adjust (Desc's), or nil
	};

	face:	fn(family: list of string, weight, italic: int, size: real): ref Typeface;
	# f with the OpenType features set (tag, value; value 0 turns one
	# off, n > 1 chooses an alternate) over the defaults (Fonts 4
	# §7.1: ccmp, locl, rlig, calt, clig, liga, kern, mark, mkmk), nokern
	# for font-kerning: none (a setting of "kern" replaces it), lang
	# font-language-override's OpenType language system or nil; the
	# same Typeface for the same arguments
	spacelig:	fn(f: ref Typeface): int;	# whether its face for a space has ligatures through spaces
	features:	fn(f: ref Typeface, feats: list of (string, int), nokern: int, lang: string): ref Typeface;
	# @font-feature-values (Fonts 4 §6.9.1): the values a family gives
	# name for a kind of alternate ("styleset", "swash", ...); add
	# replaces what was there; clearfaces forgets them all
	addfeaturevalues:	fn(family, kind, name: string, vals: array of int);
	featurevalues:	fn(family, kind, name: string): array of int;
	# font-palette (Fonts 4 §9): f drawn in the palette named, "light",
	# "dark" or an @font-palette-values rule's name; the same Typeface
	# for the same arguments
	palette:	fn(f: ref Typeface, name: string): ref Typeface;
	# f for a vertical line, text-orientation upright or mixed
	vertical:	fn(f: ref Typeface, upright: int): ref Typeface;
	inlang:	fn(f: ref Typeface, lang: string): ref Typeface;	# f for text in a language (HTML's name, in lower case), where its glyphs are the language's; f where it has one set
	trimmed:	fn(f: ref Typeface, how: int): ref Typeface;	# f with trim as how
	# fullwidth punctuation a before b: which of them is set half-width, 1 a,
	# 2 b, 0 neither, and by how much; opener: whether c opens, and has a blank half
	trimpair:	fn(fa: ref Typeface, a: int, fb: ref Typeface, b: int): (int, real);
	opener:	fn(f: ref Typeface, c: int): int;
	# such a rule's values for a family: its base-palette (a number, or
	# Plight, Pdark) and the (entry, RGBA) it replaces, the last rule
	# added for a name and family the one used; nopalettes forgets them
	Plight, Pdark: con -1 - iota;
	addpalette:	fn(name, family: string, base: int, over: list of (int, int));
	nopalettes:	fn();
	# the same with what a variable web face's axes take besides the
	# weight (Fonts 4 §7.2): style (0 normal, 1 italic, 2 oblique) and
	# oblique's angle in degrees, font-stretch (a percentage), and
	# font-variation-settings, (axis tag, value), which override them;
	# synth, font-synthesis's bits (1 weight, 2 style): a bold the
	# family has no face heavy enough for is made up
	facevar:	fn(family: list of string, weight, style: int, slant, stretch, size: real, vars: list of (string, real), synth: int): ref Typeface;
	# font-size-adjust (Fonts 5 §3.2): each font of the chain at the size
	# at which its own metric (Aex...) is aspect of f's size; aspect < 0
	# is from-font, the first available font's
	Aex, Acap, Ach, Aicw, Aich: con iota;	# (Style's FAex... in order)
	fontaspect:	fn(f: ref Typeface, kind: int): real;	# what font-size-adjust: from-font is, of the metric kind
	sizeadjust:	fn(f: ref Typeface, kind: int, aspect: real): ref Typeface;

	# what an @font-face rule says of its face (Fonts 4 §4): ranges of
	# weight and stretch (0, 0 for auto: the font's own), its style
	# (-1 auto, 0 normal, 1 italic, 2 oblique amin to amax degrees), and
	# its font-variation-settings
	Desc: adt {
		wmin, wmax:	int;
		smin, smax:	real;
		style:	int;
		amin, amax:	real;
		vars:	list of (string, real);
		feats:	list of (string, int);	# font-feature-settings
		ov:	array of real;	# ascent-, descent-, line-gap-override (Fonts 5 §11.1), fractions of the size, and size-adjust (§11.2), a factor; -1.0 for normal; nil for none
	};

	# the face's average character width (OS/2 xAvgCharWidth) and the
	# width of its bounding box, in pixels; 0 where the font has none
	xmetrics:	fn(f: ref Typeface): (real, real);

	# the vertical advance of c's glyph in the face that has it, in
	# pixels (its font's height where that has no vertical metrics);
	# -1.0 where no face has it
	vadvance:	fn(f: ref Typeface, c: int): real;

	# @font-face: register a downloaded face (TrueType, OpenType or WOFF;
	# family lower case) for this module instance's documents.
	addface:	fn(family: string, weight, italic: int, ranges: array of int, data: array of byte): string;
	addfacedesc:	fn(family: string, d: ref Desc, ranges: array of int, data: array of byte, key: string): string;
	# Forget the downloaded faces of the set in use, and close them.
	clearfaces:	fn();
	# Sets of downloaded faces, one for each document: a new one, the
	# one that faces are found in and added to (0 the first), and a set
	# closed, nothing drawing with its faces any more.
	newset:	fn(): int;
	useset:	fn(id: int);
	dropset:	fn(id: int);
	# the set's faces those of these keys (addfacedesc's), the last taken first
	orderfaces:	fn(keys: list of string);
};
