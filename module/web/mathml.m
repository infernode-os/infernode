#
# mathml.m - the arithmetic of MathML Core's layout: a font's MATH
# table, the operator dictionary, and where the parts of a formula go.
# It knows nothing of boxes or documents: layout(2) gives it the parts'
# sizes and does what it says.  All lengths are px, y down but for
# ascents and depths, which are distances from the baseline.
#
Mathml: module
{
	PATH:	con "/dis/lib/web/mathml.dis";

	init:	fn(o: OutlineFont);	# the module the faces it is given are of

	# MATH's constants (OpenType, MathConstants), in the table's order
	CScriptPercent, CScriptScriptPercent, CDelimitedMinHeight, CDisplayOperatorMinHeight,
	CMathLeading, CAxisHeight, CAccentBaseHeight, CFlattenedAccentBaseHeight,
	CSubShiftDown, CSubTopMax, CSubBaselineDropMin, CSupShiftUp, CSupShiftUpCramped,
	CSupBottomMin, CSupBaselineDropMax, CSubSupGapMin, CSupBottomMaxWithSub, CSpaceAfterScript,
	CUpperLimitGapMin, CUpperLimitBaselineRiseMin, CLowerLimitGapMin, CLowerLimitBaselineDropMin,
	CStackTopShiftUp, CStackTopDisplayShiftUp, CStackBottomShiftDown, CStackBottomDisplayShiftDown,
	CStackGapMin, CStackDisplayGapMin, CStretchTopShiftUp, CStretchBottomShiftDown,
	CStretchGapAboveMin, CStretchGapBelowMin, CNumShiftUp, CNumDisplayShiftUp,
	CDenShiftDown, CDenDisplayShiftDown, CNumGapMin, CNumDisplayGapMin, CRule,
	CDenGapMin, CDenDisplayGapMin, CSkewedHorizontalGap, CSkewedVerticalGap,
	COverbarGap, COverbarRule, COverbarAscender, CUnderbarGap, CUnderbarRule, CUnderbarDescender,
	CRadicalGap, CRadicalDisplayGap, CRadicalRule, CRadicalAscender,
	CRadicalKernBefore, CRadicalKernAfter, CRadicalRaise, Nconst: con iota;

	# a face at a size, with its MATH table if it has one
	Font: adt {
		face:	ref OutlineFont->Face;
		size:	real;
		xheight:	real;
		data:	array of byte;	# MATH, or nil
		tall:	ref Font;	# for want of a table, the font whose larger glyphs are used; or nil
		k:	array of real;	# the constants, in px (the percentages as fractions), a font's without a MATH table the specification's fallbacks

		ital:	fn(f: self ref Font, gid: int): real;	# a glyph's italic correction
		topaccent:	fn(f: self ref Font, gid: int): (int, real);	# where an accent over it attaches, if it says
		# the glyph c made at least target long, up or across: one of the
		# font's larger glyphs, or one put together from its parts
		stretch:	fn(f: self ref Font, c, up: int, target: real): ref Glyphs;
	};
	font:	fn(face: ref OutlineFont->Face, size, xheight: real): ref Font;

	Glyphs: adt {
		g:	list of (int, real, real);	# each glyph, and its origin, from the left end of the baseline of the whole
		face:	ref OutlineFont->Face;	# whose they are
		w, asc, desc:	real;	# all of them
		ital:	real;
	};

	# operators
	Infix, Prefix, Postfix: con iota;
	Stretchy, Symmetric, Largeop, Movable: con 1<<iota;
	Op: adt {
		form:	int;
		lspace, rspace:	real;	# em
		props:	int;
		up:	int;	# it stretches up and down, not across
	};
	operator:	fn(text: string, form, said: int): ref Op;	# said: the form is what the document said it is, not where it is

	# a part of a formula: its margin box
	Part: adt {
		w, asc, desc:	real;
		ital:	real;	# its italic correction, a large operator's
		inka, inkd:	real;	# how far what is seen of it goes up and down, what gaps are kept from
		x, y:	real;	# out: its left edge, from the container's start, and its baseline below the container's
	};
	# what a container comes to: its size, and a rule in it (a fraction's
	# bar, a radical's), from the left end of its baseline
	Whole: adt {
		w, asc, desc:	real;
		rx, ry, rw, rh:	real;	# the rule's left, top, width and height; rh 0 for none
		gx, gy:	real;	# a radical sign's left end and baseline
		g:	ref Glyphs;
	};

	# T, S and what stretches to them (MathML Core 3.3.1.1), about the axis if symmetric
	target:	fn(f: ref Font, asc, desc, minsize, maxsize: real, symmetric: int): (real, real);
	fraction:	fn(f: ref Font, num, den: ref Part, rule: real, display, numalign, denalign: int): ref Whole;
	Left, Right, Centre: con iota;
	radical:	fn(f: ref Font, base, index: ref Part, display: int): ref Whole;
	# scripts in columns (sub, sup), nil for none: post after the base, pre before it
	scripts:	fn(f: ref Font, base: ref Part, post, pre: array of (ref Part, ref Part), cramped, largeop: int): ref Whole;
	Plain, Limits, Stretched: con iota;	# the base: any, a large operator, one stretched across
	underover:	fn(f: ref Font, base, under, over: ref Part, kind, accentunder, accent: int): ref Whole;
};
