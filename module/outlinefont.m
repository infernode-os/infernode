#
# OutlineFont - vector outline font rendering
#
# General-purpose module for parsing and rendering outline fonts.
# Consumers provide raw font program bytes; the module returns
# rendered glyphs and metrics.  Decoupled from PDF — usable by
# any application that needs vector text rendering.
#
# Supports CFF (bare, or in OpenType), TrueType (with variations)
# and Type 1.
#

OutlineFont: module {
	PATH: con "/dis/lib/outlinefont.dis";

	init:	fn(d: ref Draw->Display);

	# Parse font from raw data.  format: "cff", "ttf" (TrueType or
	# OpenType) or "t1" (Type 1: PFA, PFB, or a PDF's FontFile, the
	# clear text followed by the eexec part)
	open:	fn(data: array of byte, format: string): (ref Face, string);
	# A TrueType variable font (fvar, gvar) at the axis values given in
	# user units, ("wght", 700.0) and the like; the face itself when it
	# has no axes.  axes() lists them: (tag, min, default, max).
	vary:	fn(f: ref Face, values: list of (string, real)): ref Face;
	axes:	fn(f: ref Face): list of (string, real, real, real);
	# whether a ligature of the font's GSUB has gid among its glyphs
	# (a space in one: a ligature across words)
	ligwith:	fn(f: ref Face, gid: int): int;

	Face: adt {
		nglyphs:	int;	# number of glyphs
		upem:		int;	# units per em
		ascent:		int;	# in font units
		descent:	int;	# in font units (negative)
		name:		string;	# font name from the font program
		iscid:		int;	# 1 if CID-keyed font

		# Map CID to GID (for CID-keyed fonts).  Returns -1 if not found.
		cidtogid:	fn(f: self ref Face, cid: int): int;

		# GID for a character via cmap, or -1 if the font has no glyph for it.
		lookup:	fn(f: self ref Face, charcode: int): int;

		# Map character code to GID via cmap (TrueType).  Identity for CFF.
		chartogid:	fn(f: self ref Face, charcode: int): int;

		# Render glyph at given size.  Returns advance width in pixels.
		drawglyph:	fn(f: self ref Face, gid: int, size: real,
				   dst: ref Draw->Image, p: Draw->Point,
				   src: ref Draw->Image): int;

		# Get glyph advance width in pixels at given size
		glyphwidth:	fn(f: self ref Face, gid: int, size: real): int;

		# Unrounded advance width in pixels (for text layout)
		advance:	fn(f: self ref Face, gid: int, size: real): real;

		# Kerning between two glyphs ('kern' table), in font units
		kern:	fn(f: self ref Face, left, right: int): int;

		# GSUB.  ligatures() applies the ligature lookups of the
		# features named (e.g. "liga", "clig", "rlig") to a run of
		# glyphs, in the order given; subst() is a single substitution
		# under a feature ("init", "medi", "fina", "isol"), or gid;
		# hasfeature() says whether the font has the feature at all.
		# with, for each glyph returned, how many of the given glyphs it stands for
		ligatures:	fn(f: self ref Face, gids: array of int, feats: list of string): (array of int, array of int);
		subst:	fn(f: self ref Face, feat: string, gid: int): int;
		hasfeature:	fn(f: self ref Face, feat: string): int;
		# substitute() shapes a run of glyphs with the features set,
		# (tag, value) in order, a later setting of a tag replacing an
		# earlier, value 0 off, 1 on, n an alternate's number: the
		# single, alternate and ligature lookups of the features the
		# script's default language system names (script an OpenType tag,
		# "latn", or nil: DFLT's, else latn's; lang a language system's
		# tag, "TRK ", or nil for the default), in lookup order.  key names
		# the list (the plan is kept under it, script and lang).  The count is nil
		# when each glyph returned is the one given there, else how
		# many of the given glyphs each stands for.
		substitute:	fn(f: self ref Face, gids: array of int, feats: list of (string, int), script, lang, key: string): (array of int, array of int);

		# GPOS.  markanchor() places a combining mark on its base: the
		# mark's origin relative to the base's, in font units, or ok 0
		# when the font attaches no such pair.  kern() above consults
		# GPOS pair adjustment when there is no 'kern' table.
		markanchor:	fn(f: self ref Face, base, mark: int): (int, int, int);

		# The glyph's top (yMax), in font units; 0 if unknown (CFF)
		ymax:	fn(f: self ref Face, gid: int): int;
		# the glyph's vertical advance (vmtx) in pixels; -1.0 where the font has no vertical metrics
		vadvance:	fn(f: self ref Face, gid: int, size: real): real;
		# how far above its baseline the glyph's vertical origin is (VORG, or vmtx's bearing and its top), in pixels; -1.0 where the font does not say
		vorigin:	fn(f: self ref Face, gid: int, size: real): real;
		# where the font would have an underline: its top's distance below the baseline and its thickness, in its units (post); 0, 0 where it does not say
		underline:	fn(f: self ref Face): (int, int);
		emascent:	fn(f: self ref Face): real;	# how much of its em box is above the baseline: its typographic ascent's part of ascent and descent; 0.0 unknown
		# how far across the glyph's outline reaches between the heights y0 and y1 (above the baseline), all in its units: (there is any, from, to)
		ink:	fn(f: self ref Face, gid: int, y0, y1: real): (int, real, real);
		# the same up and down: the top and bottom of the glyph's outline, y up: (there is any, top, bottom)
		yink:	fn(f: self ref Face, gid: int): (int, int, int);
		# one of the font's tables, as it is in the file, or nil
		table:	fn(f: self ref Face, tag: string): array of byte;
		# the gap between lines the font asks for, in its units (hhea's or OS/2's)
		linegap:	fn(f: self ref Face): int;

		# OS/2 xAvgCharWidth and the width of head's bounding box
		# (xMax - xMin), in font units; 0 where the font has none (CFF)
		xmetrics:	fn(f: self ref Face): (int, int);

		# OS/2 sxHeight, in font units; 0 where the font has none
		# (a table before version 2, CFF)
		sxheight:	fn(f: self ref Face): int;
		scapheight:	fn(f: self ref Face): int;

		# Get scaled metrics: (height, ascent, descent) in pixels
		metrics:	fn(f: self ref Face, size: real): (int, int, int);

		# Draw a glyph through a matrix, for text set at any size,
		# slant, stretch or angle: the point (u, v) of the glyph, in
		# font units with y up, lands at
		#	(x + m[0]*u + m[2]*v, y + m[1]*u + m[3]*v)
		# on dst.  The origin is placed to a quarter of a pixel
		# (upright text sits on a whole pixel row, and its tops and
		# bottoms are fitted to rows).
		drawglyphm:	fn(f: self ref Face, gid: int, m: array of real,
				   dst: ref Draw->Image, x, y: real,
				   src: ref Draw->Image);

		# the glyph's outline as SVG path data, through such a matrix
		pathdata:	fn(f: self ref Face, gid: int, m: array of real, x, y: real): string;

		# Colour (COLR version 0, CPAL).  layers() gives the glyphs gid
		# is drawn as, the first underneath, each with its entry in
		# the palette (16rFFFF: the text's own colour); nil where it
		# is drawn as itself.  palettes() gives the font's palettes,
		# RGBA, and CPAL version 1's type of each (bit 0: for a light
		# background, 1: for a dark one).
		layers:	fn(f: self ref Face, gid: int): array of (int, int);
		palettes:	fn(f: self ref Face): (array of array of int, array of int);

		# A glyph's name (CFF, Type 1), or nil; the glyph with a
		# name, or -1.
		glyphname:	fn(f: self ref Face, gid: int): string;
		namedgid:	fn(f: self ref Face, name: string): int;

		# Release the face: its glyphs are not drawn again.
		# what a feature of single adjustments (GPOS: halt, palt, vhal,
		# vpal) does to a glyph, in the face's units: whether it has it,
		# how far right and up it goes, its advances across and down
		adjust:	fn(f: self ref Face, feat: string, gid: int): (int, int, int, int, int);

		close:	fn(f: self ref Face);
	};
};
