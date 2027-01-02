implement Mathml;

#
# MathML Core's layout, its arithmetic alone: see mathml.m.
#

include "sys.m";
include "draw.m";
include "math.m";
	math: Math;
include "outlinefont.m";
	outlinefont: OutlineFont;
	Face: import outlinefont;
include "web/mathml.m";

init(o: OutlineFont)
{
	outlinefont = o;
	if(math != nil)
		return;
	math = load Math Math->PATH;
	mkdict();
}

# ---- the MATH table ----

u16(d: array of byte, o: int): int
{
	if(o < 0 || o + 2 > len d)
		return 0;
	return int d[o] << 8 | int d[o+1];
}

s16(d: array of byte, o: int): int
{
	v := u16(d, o);
	if(v & 16r8000)
		v -= 16r10000;
	return v;
}

# the subtable at the offset kept at o in the one at base, or 0
sub(d: array of byte, base, o: int): int
{
	v := u16(d, base + o);
	if(base <= 0 && o < 4 || v == 0 || base + v >= len d)
		return 0;
	return base + v;
}

maxr(a, b: real): real
{
	if(a > b)
		return a;
	return b;
}

minr(a, b: real): real
{
	if(a < b)
		return a;
	return b;
}

font(face: ref Face, size, xheight: real): ref Font
{
	f := ref Font(face, size, xheight, nil, nil, array[Nconst] of {* => 0.0});
	upem := 1000.0;
	if(face != nil) {
		if(face.upem > 0)
			upem = real face.upem;
		f.data = face.table("MATH");
	}
	s := size / upem;
	d := f.data;
	c := 0;
	if(len d >= 10 && u16(d, 0) == 1)
		c = sub(d, 0, 4);
	else
		f.data = nil;
	if(c > 0 && c + 214 <= len d) {
		f.k[CScriptPercent] = real s16(d, c) / 100.0;
		f.k[CScriptScriptPercent] = real s16(d, c + 2) / 100.0;
		f.k[CDelimitedMinHeight] = real u16(d, c + 4) * s;
		f.k[CDisplayOperatorMinHeight] = real u16(d, c + 6) * s;
		for(i := CMathLeading; i < CRadicalRaise; i++)
			f.k[i] = real s16(d, c + 8 + 4*(i - CMathLeading)) * s;
		f.k[CRadicalRaise] = real s16(d, c + 212) / 100.0;
		return f;
	}
	# none: what the specification puts in their places
	rule := size / 18.0;
	subdown := supup := 0.0;
	if(face != nil) {
		(nil, th) := face.underline();
		if(th > 0)
			rule = real th * s;
		os2 := face.table("OS/2");
		subdown = real s16(os2, 16) * s;
		supup = real s16(os2, 24) * s;
	}
	f.k[CAxisHeight] = xheight / 2.0;
	f.k[CAccentBaseHeight] = xheight;
	f.k[CSubShiftDown] = subdown;
	f.k[CSubTopMax] = 0.8 * xheight;
	f.k[CSupShiftUp] = f.k[CSupShiftUpCramped] = supup;
	f.k[CSupBottomMin] = 0.25 * xheight;
	f.k[CSubSupGapMin] = 4.0 * rule;
	f.k[CSupBottomMaxWithSub] = 0.8 * xheight;
	f.k[CSpaceAfterScript] = size / 24.0;
	f.k[CStackGapMin] = 3.0 * rule;
	f.k[CStackDisplayGapMin] = 7.0 * rule;
	f.k[CNumGapMin] = f.k[CDenGapMin] = rule;
	f.k[CNumDisplayGapMin] = f.k[CDenDisplayGapMin] = 3.0 * rule;
	f.k[CRule] = rule;
	f.k[COverbarGap] = f.k[CUnderbarGap] = 3.0 * rule;
	f.k[COverbarRule] = f.k[CUnderbarRule] = rule;
	f.k[COverbarAscender] = f.k[CUnderbarDescender] = rule;
	f.k[CRadicalGap] = 1.25 * rule;
	f.k[CRadicalDisplayGap] = rule + 0.25 * xheight;
	f.k[CRadicalRule] = f.k[CRadicalAscender] = rule;
	f.k[CRadicalKernBefore] = 5.0 * size / 18.0;
	f.k[CRadicalKernAfter] = -10.0 * size / 18.0;
	f.k[CRadicalRaise] = 0.6;
	return f;
}

# a glyph's place in the Coverage table at o, or -1
covered(d: array of byte, o, gid: int): int
{
	if(o <= 0)
		return -1;
	n := u16(d, o + 2);
	case u16(d, o) {
	1 =>
		for(i := 0; i < n; i++)
			if(u16(d, o + 4 + 2*i) == gid)
				return i;
	2 =>
		for(i := 0; i < n; i++) {
			r := o + 4 + 6*i;
			if(gid >= u16(d, r) && gid <= u16(d, r + 2))
				return u16(d, r + 4) + gid - u16(d, r);
		}
	}
	return -1;
}

# a glyph's value in MathGlyphInfo's table which (0 italics corrections, 2 top accents)
glyphinfo(f: ref Font, which, gid: int): (int, real)
{
	d := f.data;
	if(d == nil || f.face == nil || f.face.upem <= 0)
		return (0, 0.0);
	gi := sub(d, 0, 6);
	if(gi == 0 || (t := sub(d, gi, which)) == 0)
		return (0, 0.0);
	i := covered(d, sub(d, t, 0), gid);
	if(i < 0 || i >= u16(d, t + 2))
		return (0, 0.0);
	return (1, real s16(d, t + 4 + 4*i) * f.size / real f.face.upem);
}

Font.ital(f: self ref Font, gid: int): real
{
	(nil, v) := glyphinfo(f, 0, gid);
	return v;
}

Font.topaccent(f: self ref Font, gid: int): (int, real)
{
	return glyphinfo(f, 2, gid);
}

# how far a glyph's ink reaches above and below its baseline, px
inkof(f: ref Font, gid: int): (real, real)
{
	(ok, top, bot) := f.face.yink(gid);
	if(!ok)
		return (0.0, 0.0);
	s := f.size / real f.face.upem;
	return (real top * s, -real bot * s);
}

oneglyph(f: ref Font, gid: int): ref Glyphs
{
	(a, d) := inkof(f, gid);
	return ref Glyphs((gid, 0.0, 0.0) :: nil, f.face, f.face.advance(gid, f.size), a, d, f.ital(gid));
}

Maxparts: con 4096;	# glyphs in one operator, at most

Font.stretch(f: self ref Font, c, up: int, target: real): ref Glyphs
{
	if(f.face == nil || f.face.upem <= 0)
		return nil;
	gid := f.face.lookup(c);
	if(gid <= 0)
		return nil;
	g := oneglyph(f, gid);
	n := g.asc + g.desc;
	if(!up)
		n = g.w;
	if(n >= target)
		return g;
	d := f.data;
	if(d == nil && f.tall != nil && f.tall.face.lookup(c) > 0)
		return f.tall.stretch(c, up, target);
	if(d == nil || (mv := sub(d, 0, 8)) == 0)
		return g;
	s := f.size / real f.face.upem;
	cov := 4;
	nvert := u16(d, mv + 6);
	first := 0;
	count := nvert;
	if(up)
		cov = 2;
	else {
		first = nvert;
		count = u16(d, mv + 8);
	}
	i := covered(d, sub(d, mv, cov), gid);
	if(i < 0 || i >= count)
		return g;
	con0 := sub(d, mv, 10 + 2*(first + i));
	if(con0 == 0)
		return g;
	# its larger glyphs, smallest first
	last := gid;
	nv := u16(d, con0 + 2);
	for(j := 0; j < nv; j++) {
		v := u16(d, con0 + 4 + 4*j);
		last = v;
		if(real u16(d, con0 + 6 + 4*j) * s >= target)
			return oneglyph(f, v);
	}
	as := sub(d, con0, 0);
	if(as == 0 || (np := u16(d, as + 4)) == 0)
		return oneglyph(f, last);
	a := assembly(f, as, np, up, target, real u16(d, mv) * s);
	if(a == nil)
		return oneglyph(f, last);
	return a;
}

# a glyph put together of the np parts of the GlyphAssembly at as, so
# that it is at least target long (MathML Core 5.3)
assembly(f: ref Font, as, np, up: int, target, omin: real): ref Glyphs
{
	d := f.data;
	s := f.size / real f.face.upem;
	if(np > 64)
		return nil;
	next := nnon := 0;
	sext := snon := 0.0;
	for(i := 0; i < np; i++) {
		p := as + 6 + 10*i;
		full := real u16(d, p + 6) * s;
		if(u16(d, p + 8) & 1) {
			next++;
			sext += full;
		} else {
			nnon++;
			snon += full;
		}
	}
	step := sext - omin * real next;
	r := 0;
	if(next > 0) {
		if(step <= 0.0)
			return nil;
		short := target - (snon - omin * real (nnon - 1));
		if(short > 0.0)
			r = int math->ceil(short / step - 0.000001);
		if(nnon == 0 && r == 0)
			r = 1;
		if(r > Maxparts || r * next + nnon > Maxparts)
			r = (Maxparts - nnon) / next;
	}
	n := nnon + r * next;
	if(n < 1)
		return nil;
	size := snon + real r * sext - omin * real (n - 1);
	# as much more overlap as brings it down to the target, within the
	# connectors there are
	o := omin;
	if(n > 1 && size > target)
		o += (size - target) / real (n - 1);
	prev := -1.0;
	for(i = 0; i < np; i++) {
		p := as + 6 + 10*i;
		sc := real u16(d, p + 2) * s;
		ec := real u16(d, p + 4) * s;
		times := 1;
		if(u16(d, p + 8) & 1)
			times = r;
		if(times == 0)
			continue;
		if(prev >= 0.0)
			o = minr(o, minr(prev, sc));
		if(times > 1)
			o = minr(o, minr(ec, sc));
		prev = ec;
	}
	o = maxr(o, omin);
	g := ref Glyphs(nil, f.face, 0.0, 0.0, 0.0, real s16(d, as) * s);
	at := 0.0;
	for(i = 0; i < np; i++) {
		p := as + 6 + 10*i;
		gid := u16(d, p);
		times := 1;
		if(u16(d, p + 8) & 1)
			times = r;
		for(; times > 0; times--) {
			(a, de) := inkof(f, gid);
			if(up) {
				# the first part is at the bottom
				g.g = (gid, 0.0, -(at + de)) :: g.g;
				g.w = maxr(g.w, f.face.advance(gid, f.size));
			} else {
				g.g = (gid, at, 0.0) :: g.g;
				g.asc = maxr(g.asc, a);
				g.desc = maxr(g.desc, de);
			}
			at += real u16(d, p + 6) * s - o;
		}
	}
	if(up)
		g.asc = at + o;
	else
		g.w = at + o;
	return g;
}

# ---- operators ----

# the operator dictionary (MathML Core, appendix B), by what its
# entries say: the form, the spaces before and after in eighteenths of
# an em, the properties, the characters (first to last, first to last)
# and the operators of several.  One that is in none is infix, with
# five eighteenths either side.
Dent: adt {
	form, lspace, rspace, props:	int;
	chars:	array of int;
	words:	list of string;
};

dict: array of ref Dent;
horiz: array of int;	# the characters that stretch across, not up

mkdict()
{
	dict = array[] of {
	ref Dent(Infix, 0, 0, 0, array[] of {
	16r5C, 16r5C, 16r5F, 16r5F, 16r2061, 16r2064, 16r2206, 16r2206
	}, nil),
	ref Dent(Infix, 0, 3, 0, array[] of {
	16r2C, 16r2C, 16r3A, 16r3B
	}, nil),
	ref Dent(Infix, 3, 3, 0, array[] of {
	16r25, 16r25, 16r2A, 16r2A, 16r2E, 16r2E, 16r3F, 16r40, 16r5E, 16r5E,
	16rB7, 16rB7, 16rD7, 16rD7, 16r2022, 16r2022, 16r2043, 16r2043,
	16r2217, 16r2219, 16r2240, 16r2240, 16r2297, 16r2297, 16r2299, 16r229B,
	16r22A0, 16r22A1, 16r22BA, 16r22BA, 16r22C4, 16r22C7, 16r22C9, 16r22CC,
	16r2305, 16r2306, 16r27CB, 16r27CB, 16r27CD, 16r27CD, 16r29C6, 16r29C8,
	16r29D4, 16r29D7, 16r29E2, 16r29E2, 16r2A1D, 16r2A1E, 16r2A2F, 16r2A37,
	16r2A3B, 16r2A3D, 16r2A3F, 16r2A3F, 16r2A50, 16r2A50, 16r2A64, 16r2A65,
	16r2ADC, 16r2ADD, 16r2AFE, 16r2AFE
	}, "**" :: "<>" :: nil),
	ref Dent(Infix, 4, 4, 0, array[] of {
	16r2B, 16r2B, 16r2D, 16r2D, 16r2F, 16r2F, 16rB1, 16rB1, 16rF7, 16rF7,
	16r2044, 16r2044, 16r2212, 16r2216, 16r2227, 16r222A, 16r2236, 16r2236,
	16r2238, 16r2238, 16r228C, 16r228E, 16r2293, 16r2296, 16r2298, 16r2298,
	16r229D, 16r229F, 16r22BB, 16r22BD, 16r22CE, 16r22CF, 16r22D2, 16r22D3,
	16r2795, 16r2797, 16r29B8, 16r29B8, 16r29BC, 16r29BC, 16r29C4, 16r29C5,
	16r29F5, 16r29FB, 16r2A1F, 16r2A2E, 16r2A38, 16r2A3A, 16r2A3E, 16r2A3E,
	16r2A40, 16r2A4F, 16r2A51, 16r2A63, 16r2ADB, 16r2ADB, 16r2AF6, 16r2AF6,
	16r2AFB, 16r2AFB, 16r2AFD, 16r2AFD
	}, "&&" :: nil),
	ref Dent(Infix, 5, 5, Stretchy, array[] of {
	16r2190, 16r2195, 16r219A, 16r21AE, 16r21B0, 16r21B5, 16r21B9, 16r21B9,
	16r21BC, 16r21D5, 16r21DA, 16r21F0, 16r21F3, 16r21FF, 16r2794, 16r2794,
	16r2799, 16r2799, 16r279B, 16r27A1, 16r27A5, 16r27A6, 16r27A8, 16r27AF,
	16r27B1, 16r27B1, 16r27B3, 16r27B3, 16r27B5, 16r27B5, 16r27B8, 16r27B8,
	16r27BA, 16r27BE, 16r27F0, 16r27F1, 16r27F4, 16r27FF, 16r2900, 16r2920,
	16r2934, 16r2937, 16r2942, 16r2975, 16r297C, 16r297F, 16r2B04, 16r2B07,
	16r2B0C, 16r2B11, 16r2B30, 16r2B3E, 16r2B40, 16r2B4C, 16r2B60, 16r2B65,
	16r2B6A, 16r2B6D, 16r2B70, 16r2B73, 16r2B7A, 16r2B7D, 16r2B80, 16r2B87,
	16r2B95, 16r2B95, 16r2BA0, 16r2BAF, 16r2BB8, 16r2BB8
	}, nil),
	ref Dent(Prefix, 0, 0, 0, array[] of {
	16r21, 16r21, 16r2B, 16r2B, 16r2D, 16r2D, 16rAC, 16rAC, 16rB1, 16rB1,
	16r2018, 16r2018, 16r201C, 16r201C, 16r2200, 16r2201, 16r2203, 16r2204,
	16r2207, 16r2207, 16r2212, 16r2213, 16r221F, 16r2222, 16r2234, 16r2235,
	16r223C, 16r223C, 16r22BE, 16r22BF, 16r2310, 16r2310, 16r2319, 16r2319,
	16r2795, 16r2796, 16r27C0, 16r27C0, 16r299B, 16r29AF, 16r2AEC, 16r2AED
	}, "||" :: nil),
	ref Dent(Prefix, 0, 0, Stretchy|Symmetric, array[] of {
	16r28, 16r28, 16r5B, 16r5B, 16r7B, 16r7C, 16r2016, 16r2016,
	16r2308, 16r2308, 16r230A, 16r230A, 16r2329, 16r2329, 16r2772, 16r2772,
	16r27E6, 16r27E6, 16r27E8, 16r27E8, 16r27EA, 16r27EA, 16r27EC, 16r27EC,
	16r27EE, 16r27EE, 16r2980, 16r2980, 16r2983, 16r2983, 16r2985, 16r2985,
	16r2987, 16r2987, 16r2989, 16r2989, 16r298B, 16r298B, 16r298D, 16r298D,
	16r298F, 16r298F, 16r2991, 16r2991, 16r2993, 16r2993, 16r2995, 16r2995,
	16r2997, 16r2997, 16r2999, 16r2999, 16r29D8, 16r29D8, 16r29DA, 16r29DA,
	16r29FC, 16r29FC
	}, nil),
	ref Dent(Prefix, 3, 0, 0, array[] of {
	16r2145, 16r2146, 16r2202, 16r2202, 16r221A, 16r221C
	}, nil),
	ref Dent(Prefix, 3, 3, Symmetric|Largeop, array[] of {
	16r222B, 16r2233, 16r2A0B, 16r2A1C
	}, nil),
	ref Dent(Prefix, 3, 3, Symmetric|Largeop|Movable, array[] of {
	16r220F, 16r2211, 16r22C0, 16r22C3, 16r2A00, 16r2A0A, 16r2A1D, 16r2A1E,
	16r2AFC, 16r2AFC, 16r2AFF, 16r2AFF
	}, nil),
	ref Dent(Postfix, 0, 0, 0, array[] of {
	16r21, 16r22, 16r25, 16r27, 16r60, 16r60, 16rA8, 16rA8, 16rB0, 16rB0,
	16rB2, 16rB4, 16rB8, 16rB9, 16r2CA, 16r2CB, 16r2D8, 16r2DA,
	16r2DD, 16r2DD, 16r311, 16r311, 16r2019, 16r201B, 16r201D, 16r201F,
	16r2032, 16r2037, 16r2057, 16r2057, 16r20DB, 16r20DC, 16r23CD, 16r23CD
	}, "!!" :: "++" :: "--" :: "||" :: nil),
	ref Dent(Postfix, 0, 0, Stretchy, array[] of {
	16r5E, 16r5F, 16r7E, 16r7E, 16rAF, 16rAF, 16r2C6, 16r2C7, 16r2C9, 16r2C9,
	16r2CD, 16r2CD, 16r2DC, 16r2DC, 16r2F7, 16r2F7, 16r302, 16r302,
	16r203E, 16r203E, 16r2322, 16r2323, 16r23B4, 16r23B5, 16r23DC, 16r23E1,
	16r1EEF0, 16r1EEF1
	}, nil),
	ref Dent(Postfix, 0, 0, Stretchy|Symmetric, array[] of {
	16r29, 16r29, 16r5D, 16r5D, 16r7C, 16r7D, 16r2016, 16r2016,
	16r2309, 16r2309, 16r230B, 16r230B, 16r232A, 16r232A, 16r2773, 16r2773,
	16r27E7, 16r27E7, 16r27E9, 16r27E9, 16r27EB, 16r27EB, 16r27ED, 16r27ED,
	16r27EF, 16r27EF, 16r2980, 16r2980, 16r2984, 16r2984, 16r2986, 16r2986,
	16r2988, 16r2988, 16r298A, 16r298A, 16r298C, 16r298C, 16r298E, 16r298E,
	16r2990, 16r2990, 16r2992, 16r2992, 16r2994, 16r2994, 16r2996, 16r2996,
	16r2998, 16r2999, 16r29D9, 16r29D9, 16r29DB, 16r29DB, 16r29FD, 16r29FD
	}, nil),
	};
	horiz = array[] of {
	16r3D, 16r3D, 16r5E, 16r5F, 16r7E, 16r7E, 16rAF, 16rAF, 16r2C6, 16r2C7,
	16r2C9, 16r2C9, 16r2CD, 16r2CD, 16r2DC, 16r2DC, 16r2F7, 16r2F7,
	16r302, 16r302, 16r203E, 16r203E, 16r2190, 16r2190, 16r2192, 16r2192,
	16r2194, 16r2194, 16r2198, 16r219E, 16r21A0, 16r21A0, 16r21A2, 16r21A4,
	16r21A6, 16r21A6, 16r21A9, 16r21AE, 16r21B4, 16r21B4, 16r21B9, 16r21B9,
	16r21BC, 16r21BD, 16r21C0, 16r21C1, 16r21C4, 16r21C4, 16r21C6, 16r21C7,
	16r21C9, 16r21C9, 16r21CB, 16r21D0, 16r21D2, 16r21D2, 16r21D4, 16r21D4,
	16r21DA, 16r21DD, 16r21E0, 16r21E0, 16r21E2, 16r21E2, 16r21E4, 16r21E6,
	16r21E8, 16r21E8, 16r21F0, 16r21F0, 16r21F4, 16r21F4, 16r21F6, 16r21FF,
	16r2322, 16r2323, 16r23B4, 16r23B5, 16r23DC, 16r23E1, 16r2794, 16r2794,
	16r2799, 16r2799, 16r279B, 16r27A1, 16r27A5, 16r27A6, 16r27A8, 16r27AF,
	16r27B1, 16r27B1, 16r27B3, 16r27B3, 16r27B5, 16r27B5, 16r27B8, 16r27B8,
	16r27BA, 16r27BE, 16r27F4, 16r27FF, 16r2900, 16r2907, 16r290C, 16r2911,
	16r2914, 16r2920, 16r2942, 16r2948, 16r294A, 16r294B, 16r294E, 16r294E,
	16r2950, 16r2950, 16r2952, 16r2953, 16r2956, 16r2957, 16r295A, 16r295B,
	16r295E, 16r295F, 16r2962, 16r2962, 16r2964, 16r2964, 16r2966, 16r296D,
	16r2970, 16r2975, 16r297C, 16r297D, 16r2B04, 16r2B05, 16r2B0C, 16r2B0C,
	16r2B30, 16r2B3E, 16r2B40, 16r2B4C, 16r2B60, 16r2B60, 16r2B62, 16r2B62,
	16r2B64, 16r2B64, 16r2B6A, 16r2B6A, 16r2B6C, 16r2B6C, 16r2B70, 16r2B70,
	16r2B72, 16r2B72, 16r2B7A, 16r2B7A, 16r2B7C, 16r2B7C, 16r2B80, 16r2B80,
	16r2B82, 16r2B82, 16r2B84, 16r2B84, 16r2B86, 16r2B86, 16r2B95, 16r2B95,
	16r1EEF0, 16r1EEF1
	};
}

lookup(text: string, form: int): ref Op
{
	c := -1;
	if(len text == 1)
		c = text[0];
	else if(len text == 2 && (text[1] >= 16r300 && text[1] <= 16r338 || text[1] == 16r20D2))
		c = text[0];	# (a character with a stroke or the like over it)
	for(i := 0; i < len dict; i++) {
		e := dict[i];
		if(e.form != form)
			continue;
		found := c >= 0 && inranges(e.chars, c);
		for(l := e.words; !found && l != nil; l = tl l)
			found = hd l == text;
		if(found)
			return ref Op(form, real e.lspace / 18.0, real e.rspace / 18.0, e.props, !inranges(horiz, c));
	}
	return nil;
}

inranges(a: array of int, c: int): int
{
	for(i := 0; i + 1 < len a; i += 2)
		if(c >= a[i] && c <= a[i+1])
			return 1;
	return 0;
}

operator(text: string, form, said: int): ref Op
{
	o := lookup(text, form);
	if(o == nil && !said)
		# (another form it has: infix, postfix, then prefix)
		if((o = lookup(text, Infix)) == nil)
			if((o = lookup(text, Postfix)) == nil)
				o = lookup(text, Prefix);
	if(o == nil) {
		c := -1;
		if(len text > 0)
			c = text[0];
		o = ref Op(form, 5.0/18.0, 5.0/18.0, 0, !inranges(horiz, c));
	}
	return o;
}

target(f: ref Font, asc, desc, minsize, maxsize: real, symmetric: int): (real, real)
{
	axis := 0.0;
	if(symmetric) {
		axis = f.k[CAxisHeight];
		h := maxr(asc - axis, desc + axis);
		asc = h + axis;
		desc = h - axis;
	}
	if(maxsize < minsize)
		maxsize = minsize;
	t := asc + desc;
	if(t <= 0.0)
		return (minsize / 2.0 + axis, minsize / 2.0 - axis);
	want := t;
	if(want < minsize)
		want = minsize;
	else if(want > maxsize)
		want = maxsize;
	if(want != t) {
		asc = (asc - axis) * want / t + axis;
		desc = want - asc;
	}
	return (asc, desc);
}

# ---- fractions and radicals ----

whole(): ref Whole
{
	return ref Whole(0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, nil);
}

aligned(how: int, room: real): real
{
	case how {
	Left => return 0.0;
	Right => return room;
	}
	return room / 2.0;
}

fraction(f: ref Font, num, den: ref Part, rule: real, display, numalign, denalign: int): ref Whole
{
	r := whole();
	r.w = maxr(num.w, den.w);
	up, down: real;
	axis := f.k[CAxisHeight];
	if(rule > 0.0) {
		(u, d, gu, gd) := (f.k[CNumShiftUp], f.k[CDenShiftDown], f.k[CNumGapMin], f.k[CDenGapMin]);
		if(display)
			(u, d, gu, gd) = (f.k[CNumDisplayShiftUp], f.k[CDenDisplayShiftDown], f.k[CNumDisplayGapMin], f.k[CDenDisplayGapMin]);
		up = maxr(u, num.inkd + gu + axis + rule/2.0);
		down = maxr(d, den.inka + gd + rule/2.0 - axis);
		r.ry = -axis - rule/2.0;
		r.rw = r.w;
		r.rh = rule;
		r.asc = axis + rule/2.0;
		r.desc = rule/2.0 - axis;
	} else {
		(u, d, g) := (f.k[CStackTopShiftUp], f.k[CStackBottomShiftDown], f.k[CStackGapMin]);
		if(display)
			(u, d, g) = (f.k[CStackTopDisplayShiftUp], f.k[CStackBottomDisplayShiftDown], f.k[CStackDisplayGapMin]);
		short := g - (u + d - num.inkd - den.inka);
		if(short > 0.0) {
			u += short / 2.0;
			d += short / 2.0;
		}
		(up, down) = (u, d);
	}
	num.x = aligned(numalign, r.w - num.w);
	den.x = aligned(denalign, r.w - den.w);
	num.y = -up;
	den.y = down;
	r.asc = maxr(r.asc, maxr(num.asc + up, den.asc - down));
	r.desc = maxr(r.desc, maxr(num.desc - up, den.desc + down));
	return r;
}

radical(f: ref Font, base, index: ref Part, display: int): ref Whole
{
	r := whole();
	gap := f.k[CRadicalGap];
	if(display)
		gap = f.k[CRadicalDisplayGap];
	rule := f.k[CRadicalRule];
	want := base.asc + base.desc + gap + rule;
	g := f.stretch(16r221A, 1, want);
	h := want;
	sw := 0.0;
	if(g != nil) {
		h = g.asc + g.desc;
		sw = g.w;
	}
	top := base.asc + gap + rule;	# of the rule, above the baseline
	r.asc = top + f.k[CRadicalAscender];
	r.desc = maxr(base.desc, h - top);
	x := 0.0;
	if(index != nil) {
		before := maxr(0.0, f.k[CRadicalKernBefore]);
		after := maxr(-index.w, f.k[CRadicalKernAfter]);
		index.x = before;
		x = before + index.w + after;
		# its bottom that share of the sign's height above the sign's
		index.y = -(f.k[CRadicalRaise] * h - (h - top) + index.desc);
		r.asc = maxr(r.asc, index.asc - index.y);
		r.desc = maxr(r.desc, index.desc + index.y);
	}
	r.g = g;
	r.gx = x;
	if(g != nil)
		r.gy = g.asc - top;
	base.x = x + sw;
	base.y = 0.0;
	r.rx = base.x;
	r.ry = -top;
	r.rw = base.w;
	r.rh = rule;
	r.w = base.x + base.w;
	return r;
}

# ---- scripts and limits ----

scripts(f: ref Font, base: ref Part, post, pre: array of (ref Part, ref Part), cramped, largeop: int): ref Whole
{
	r := whole();
	down := up := 0.0;
	anysub := anysup := 0;
	all := array[] of {post, pre};
	for(j := 0; j < 2; j++)
		for(i := 0; i < len all[j]; i++) {
			(b, p) := all[j][i];
			sd := su := 0.0;
			if(b != nil) {
				anysub = 1;
				sd = maxr(f.k[CSubShiftDown], maxr(base.inkd + f.k[CSubBaselineDropMin], b.inka - f.k[CSubTopMax]));
			}
			if(p != nil) {
				anysup = 1;
				su = f.k[CSupShiftUp];
				if(cramped)
					su = f.k[CSupShiftUpCramped];
				su = maxr(su, maxr(base.inka - f.k[CSupBaselineDropMax], p.inkd + f.k[CSupBottomMin]));
			}
			if(b != nil && p != nil) {
				short := f.k[CSubSupGapMin] - ((su - p.inkd) - (b.inka - sd));
				if(short > 0.0) {
					# up as far as the superscript's bottom may go, then down
					lift := minr(short, f.k[CSupBottomMaxWithSub] - (su - p.inkd));
					if(lift > 0.0) {
						su += lift;
						short -= lift;
					}
					sd += short;
				}
			}
			down = maxr(down, sd);
			up = maxr(up, su);
		}
	r.asc = base.asc;
	r.desc = base.desc;
	space := f.k[CSpaceAfterScript];
	x := 0.0;
	for(i = 0; i < len pre; i++) {
		(b, p) := pre[i];
		w := colwidth(b, p, 0.0);
		x += space;
		if(b != nil)
			b.x = x + w - b.w;
		if(p != nil)
			p.x = x + w - p.w;
		x += w;
		scripty(r, b, p, down, up);
	}
	base.x = x;
	base.y = 0.0;
	x += base.w;
	ital := 0.0;
	if(largeop)
		ital = base.ital;
	for(i = 0; i < len post; i++) {
		(b, p) := post[i];
		if(i > 0)
			ital = 0.0;
		w := colwidth(b, p, ital);
		if(b != nil)
			b.x = x - ital;
		if(p != nil)
			p.x = x;
		x += w + space;
		scripty(r, b, p, down, up);
	}
	r.w = x;
	return r;
}

colwidth(b, p: ref Part, ital: real): real
{
	w := 0.0;
	if(b != nil)
		w = b.w - ital;
	if(p != nil)
		w = maxr(w, p.w);
	return w;
}

scripty(r: ref Whole, b, p: ref Part, down, up: real)
{
	if(b != nil) {
		b.y = down;
		r.asc = maxr(r.asc, b.asc - down);
		r.desc = maxr(r.desc, b.desc + down);
	}
	if(p != nil) {
		p.y = -up;
		r.asc = maxr(r.asc, p.asc + up);
		r.desc = maxr(r.desc, p.desc - up);
	}
}

underover(f: ref Font, base, under, over: ref Part, kind, accentunder, accent: int): ref Whole
{
	r := whole();
	r.asc = base.asc;
	r.desc = base.desc;
	ital := 0.0;
	if(kind == Limits)
		ital = base.ital;
	(gu, su, eu) := (0.0, 0.0, 0.0);
	(go, so, eo) := (0.0, 0.0, 0.0);
	case kind {
	Limits =>
		(gu, su) = (f.k[CLowerLimitGapMin], f.k[CLowerLimitBaselineDropMin]);
		(go, so) = (f.k[CUpperLimitGapMin], f.k[CUpperLimitBaselineRiseMin]);
	Stretched =>
		(gu, su) = (f.k[CStretchGapBelowMin], f.k[CStretchBottomShiftDown]);
		(go, so) = (f.k[CStretchGapAboveMin], f.k[CStretchTopShiftUp]);
	* =>
		(gu, eu) = (f.k[CUnderbarGap], f.k[CUnderbarDescender]);
		(go, eo) = (f.k[COverbarGap], f.k[COverbarAscender]);
		if(accentunder)
			gu = 0.0;
	}
	# left edges about the base's middle, a large operator's limits
	# half its italic correction either way
	lo := -base.w / 2.0;
	hi := base.w / 2.0;
	if(under != nil) {
		under.x = -under.w/2.0 - ital/2.0;
		lo = minr(lo, under.x);
		hi = maxr(hi, under.x + under.w);
		under.y = base.inkd + maxr(gu + under.inka, su);
		r.desc = maxr(r.desc, under.y + under.desc + eu);
		r.asc = maxr(r.asc, under.asc - under.y);
	}
	if(over != nil) {
		over.x = -over.w/2.0 + ital/2.0;
		lo = minr(lo, over.x);
		hi = maxr(hi, over.x + over.w);
		if(kind == Plain && accent)
			over.y = -(maxr(base.inka, f.k[CAccentBaseHeight]) + over.inkd);
		else
			over.y = -(base.inka + maxr(go + over.inkd, so));
		r.asc = maxr(r.asc, over.asc - over.y + eo);
		r.desc = maxr(r.desc, over.desc + over.y);
	}
	base.x = -base.w/2.0 - lo;
	base.y = 0.0;
	if(under != nil)
		under.x -= lo;
	if(over != nil)
		over.x -= lo;
	r.w = hi - lo;
	return r;
}
