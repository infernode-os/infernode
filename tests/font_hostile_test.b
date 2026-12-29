implement FontHostileTest;

#
# outlinefont(2) given fonts that are not what a font is: tables that lead
# outside the file, and parts that name one another so that a few thousand
# bytes ask for more than there is.  A page's fonts are the page's to choose:
# each must be refused, or drawn as far as it goes, in time and with no
# exception.
#

include "sys.m";
	sys: Sys;

include "draw.m";
	draw: Draw;
	Display, Image: import draw;

include "testing.m";
	testing: Testing;
	T: import testing;

include "outlinefont.m";
	outline: OutlineFont;
	Face: import outline;

FontHostileTest: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/font_hostile_test.b";
FONTS: con "/tests/web/fonts/";
LIMIT: con 20000;	# ms; each takes well under one second

passed := 0;
failed := 0;
skipped := 0;

display: ref Display;

run(name: string, testfn: ref fn(t: ref T))
{
	t := testing->newTsrc(name, SRCFILE);
	{
		testfn(t);
	} exception {
	"fail:fatal" =>
		;
	"fail:skip" =>
		;
	* =>
		t.failed = 1;
	}
	if(testing->done(t))
		passed++;
	else if(t.skipped)
		skipped++;
	else
		failed++;
}

# --- bytes

u8(v: int): array of byte
{
	return array[] of {byte v};
}

u16(v: int): array of byte
{
	return array[] of {byte (v >> 8), byte v};
}

u32(v: int): array of byte
{
	return array[] of {byte (v >> 24), byte (v >> 16), byte (v >> 8), byte v};
}

words(l: list of int): array of byte
{
	a := array[2 * len l] of byte;
	for(i := 0; l != nil; l = tl l){
		a[i:] = u16(hd l);
		i += 2;
	}
	return a;
}

cat(l: list of array of byte): array of byte
{
	n := 0;
	for(m := l; m != nil; m = tl m)
		n += len hd m;
	a := array[n] of byte;
	n = 0;
	for(; l != nil; l = tl l){
		a[n:] = hd l;
		n += len hd l;
	}
	return a;
}

times(a: array of byte, n: int): array of byte
{
	r := array[n * len a] of byte;
	for(i := 0; i < n; i++)
		r[i * len a:] = a;
	return r;
}

g16(a: array of byte, o: int): int
{
	return int a[o] << 8 | int a[o+1];
}

g32(a: array of byte, o: int): int
{
	return g16(a, o) << 16 | g16(a, o+2);
}

# --- fonts

Table: adt {
	tag:	string;
	data:	array of byte;
};

font(name: string): array of byte
{
	fd := sys->open(FONTS + name, Sys->OREAD);
	if(fd == nil)
		return nil;
	(nil, d) := sys->fstat(fd);
	a := array[int d.length] of byte;
	if(sys->readn(fd, a, len a) != len a)
		return nil;
	return a;
}

tables(f: array of byte): list of ref Table
{
	l: list of ref Table;
	for(i := g16(f, 4) - 1; i >= 0; i--){
		e := 12 + 16*i;
		o := g32(f, e+8);
		l = ref Table(string f[e:e+4], f[o:o + g32(f, e+12)]) :: l;
	}
	return l;
}

# the font with table tag's data changed for data, or added
with(l: list of ref Table, tag: string, data: array of byte): list of ref Table
{
	r := ref Table(tag, data) :: nil;
	for(; l != nil; l = tl l)
		if((hd l).tag != tag)
			r = hd l :: r;
	return r;
}

sfnt(l: list of ref Table): array of byte
{
	head := words(len l :: 16 :: 0 :: 0 :: nil) :: u32(16r10000) :: nil;	# last first
	body: list of array of byte;
	o := 12 + 16 * len l;
	for(; l != nil; l = tl l){
		d := (hd l).data;
		head = u32(len d) :: u32(o) :: u32(0) :: array of byte (hd l).tag :: head;
		pad := array[(4 - len d % 4) % 4] of {* => byte 0};
		body = pad :: d :: body;
		o += len d + len pad;
	}
	r: list of array of byte;
	for(; body != nil; body = tl body)
		r = hd body :: r;
	for(; head != nil; head = tl head)
		r = hd head :: r;
	return cat(r);
}

# --- used as a page uses it

use(data: array of byte, fmt: string, whole: int)
{
	(f, err) := outline->open(data, fmt);
	if(f == nil){
		if(whole)
			raise "refused: " + err;
		return;
	}
	im: ref Image;
	if(display != nil)
		im = display.newimage(((0, 0), (64, 64)), draw->GREY8, 0, draw->White);
	gids := array[] of {f.lookup('f'), f.lookup('i'), 1, 2, 3};
	for(g := 0; g < f.nglyphs && g < 12; g++){
		f.advance(g, 12.0);
		f.vadvance(g, 12.0);
		f.ymax(g);
		f.kern(g, g+1);
		f.markanchor(g, g+1);
		outline->ligwith(f, g);
		if(im != nil)
			f.drawglyph(g, 20.0, im, (10, 40), display.black);
	}
	f.subst("liga", 1);
	f.ligatures(gids, "liga" :: "kern" :: nil);
	f.substitute(gids, ("liga", 1) :: nil, "latn", nil, "k");
	f.close();
}

user(data: array of byte, fmt: string, pidc: chan of int, c: chan of string)
{
	pidc <-= sys->pctl(0, nil);
	r := "";
	{
		use(data, fmt, 1);
	} exception e {
	"*" =>
		r = "raised " + e;
	}
	c <-= r;
}

timer(pidc, c: chan of int)
{
	pidc <-= sys->pctl(0, nil);
	sys->sleep(LIMIT);
	c <-= 1;
}

kill(pid: int)
{
	fd := sys->open("/prog/" + string pid + "/ctl", Sys->OWRITE);
	if(fd != nil)
		sys->fprint(fd, "kill");
}

intime(t: ref T, what: string, data: array of byte, fmt: string)
{
	pidc := chan of int;
	c := chan[1] of string;
	tc := chan[1] of int;
	spawn user(data, fmt, pidc, c);
	pid := <-pidc;
	spawn timer(pidc, tc);
	tpid := <-pidc;
	t0 := sys->millisec();
	alt {
	r := <-c =>
		kill(tpid);
		if(r != nil)
			t.error(sys->sprint("%s (%d bytes): %s", what, len data, r));
		t.log(sys->sprint("%s: %d bytes, %d ms", what, len data, sys->millisec() - t0));
	<-tc =>
		kill(pid);
		t.error(sys->sprint("%s (%d bytes): no end in %d s", what, len data, LIMIT/1000));
	}
}

base(t: ref T): list of ref Table
{
	f := font("liga.ttf");
	if(f == nil)
		t.skip("no " + FONTS + "liga.ttf");
	return tables(f);
}

# glyph 0 is sixty of glyph 1, each sixty of glyph 2, and so on
testGlyphsOfGlyphs(t: ref T)
{
	if(display == nil)
		t.skip("no display");
	l := base(t);
	glyf, loca: list of array of byte;
	o := 0;
	loca = u32(0) :: nil;
	for(i := 0; i < 7; i++){
		g: array of byte;
		if(i < 6)
			g = cat(words(-1 :: 0 :: 0 :: 500 :: 500 :: nil) ::
				times(words(16r23 :: i+1 :: 0 :: 0 :: nil), 59) ::
				words(16r03 :: i+1 :: 0 :: 0 :: nil) :: nil);
		else
			g = cat(words(1 :: 0 :: 0 :: 500 :: 500 :: 2 :: 0 :: nil) :: times(u8(1), 3) ::
				words(0 :: 500 :: 0 :: 0 :: 0 :: 500 :: nil) :: u8(0) :: nil);
		glyf = g :: glyf;
		o += len g;
		loca = u32(o) :: loca;
	}
	rg, rl: list of array of byte;
	for(; glyf != nil; glyf = tl glyf)
		rg = hd glyf :: rg;
	for(; loca != nil; loca = tl loca)
		rl = hd loca :: rl;
	head: array of byte;
	for(m := l; m != nil; m = tl m)
		if((hd m).tag == "head"){
			head = array[len (hd m).data] of byte;
			head[0:] = (hd m).data;
			head[50:] = u16(1);	# loca of four bytes each
		}
	intime(t, "glyphs of glyphs", sfnt(with(with(with(l, "head", head), "glyf", cat(rg)), "loca", cat(rl))), "ttf");
}

# a layout table of nl lookups, all one, of ns subtables, all one, and nf
# features, all one, naming a lookup names times
layout(kind, nl, ns, nf, names: int): array of byte
{
	sub := cat(words(1 :: 6 :: 0 :: nil) :: words(2 :: 1 :: 9 :: 9 :: 0 :: nil) :: nil);
	fl := cat(u16(nf) :: times(cat(array of byte "liga" :: u16(2 + 6*nf) :: nil), nf) ::
		u16(0) :: u16(names) :: times(u16(0), names) :: nil);
	ll := cat(u16(nl) :: times(u16(2 + 2*nl), nl) ::
		words(kind :: 0 :: ns :: nil) :: times(u16(6 + 2*ns), ns) :: sub :: nil);
	return cat(u32(16r10000) :: words(0 :: 10 :: 10 + len fl :: nil) :: fl :: ll :: nil);
}

testLookupsAllOne(t: ref T)
{
	l := base(t);
	intime(t, "lookups", sfnt(with(l, "GSUB", layout(4, 9000, 9000, 1, 1))), "ttf");
	intime(t, "names of lookups", sfnt(with(l, "GSUB", layout(1, 1, 1, 5000, 9000))), "ttf");
	intime(t, "subtables", sfnt(with(l, "GPOS", layout(2, 20, 9000, 1, 1))), "ttf");
	intime(t, "alternates", sfnt(with(l, "GSUB", alternates(9000, 9000))), "ttf");
	intime(t, "components", sfnt(with(l, "GSUB", components(300, 300, 9000))), "ttf");
}

# one lookup of ns ligature sets, all one, of nl ligatures, all one, of
# nc components
components(ns, nl, nc: int): array of byte
{
	set := 6 + 2*ns;
	sub := cat(words(1 :: 0 :: ns :: nil) :: times(u16(set), ns) ::
		u16(nl) :: times(u16(2 + 2*nl), nl) ::
		words(1 :: nc :: nil) :: times(u16(16rfff0), nc) :: nil);
	fl := cat(u16(1) :: array of byte "liga" :: words(8 :: 0 :: 1 :: 0 :: nil) :: nil);
	return cat(u32(16r10000) :: words(0 :: 10 :: 10 + len fl :: nil) :: fl ::
		words(1 :: 4 :: 4 :: 0 :: 1 :: 8 :: nil) :: sub :: nil);
}

# a layout whose variations give each of n features another list, all
# the one list of so many names
alternates(n, names: int): array of byte
{
	o := layout(1, 1, 1, n, 1);
	recs: list of array of byte;
	for(i := n - 1; i >= 0; i--)
		recs = u16(i) :: u32(6 + 6*n) :: recs;
	fts := cat(words(1 :: 0 :: n :: nil) ::
		cat(recs) ::
		u16(0) :: u16(names) :: times(u16(0), names) :: nil);
	# version 1.1, the table's offsets four further on, and that of the variations
	return cat(words(1 :: 1 :: 0 :: 14 :: 14 + (int o[8]<<8 | int o[9]) - 10 :: nil) :: u32(14 + len o - 10) :: o[10:] ::
		words(1 :: 0 :: nil) :: u32(1) :: u32(16) :: u32(18) :: u16(0) :: fts :: nil);
}

# segments that are each the whole of the map
testSegments(t: ref T)
{
	n := 8000;
	c := cat(words(0 :: 1 :: 3 :: 1 :: 0 :: 12 :: nil) ::
		words(4 :: 0 :: 0 :: 2*n :: 0 :: 0 :: 0 :: nil) :: times(u16(16rfffe), n) :: u16(0) ::
		times(u16(0), n) :: times(u16(1), n) :: times(u16(0), n) :: nil);
	intime(t, "segments", sfnt(with(base(t), "cmap", c)), "ttf");
}

crypt(a: array of byte, k: int): array of byte
{
	r := array[len a] of byte;
	for(i := 0; i < len a; i++){
		r[i] = a[i] ^ byte (k >> 8);
		k = ((int r[i] + k) * 52845 + 22719) & 16rffff;
	}
	return r;
}

# a Type 1 font of the subroutines given and one glyph's program,
# an em being 1/unit
type1(unit: string, subrs: array of array of byte, glyph: array of byte): array of byte
{
	zero := array[4] of {* => byte 0};
	p := array of byte ("dup /Private 8 dict dup begin\n/lenIV 4 def\n/Subrs " + string len subrs + " array\n") :: zero :: nil;
	for(i := 0; i < len subrs; i++)
		p = array of byte " NP\n" :: crypt(cat(zero :: subrs[i] :: nil), 4330) ::
			array of byte sys->sprint("dup %d %d RD ", i, len subrs[i] + 4) :: p;
	p = array of byte "ND\n2 index /CharStrings 2 dict dup begin\n" :: p;
	for(names := ".notdef" :: "A" :: nil; names != nil; names = tl names)
		p = array of byte " ND\n" :: crypt(cat(zero :: glyph :: nil), 4330) ::
			array of byte sys->sprint("/%s %d RD ", hd names, len glyph + 4) :: p;
	p = array of byte "end\nend\nreadonly put\nmark currentfile closefile\n" :: p;
	r: list of array of byte;
	for(; p != nil; p = tl p)
		r = hd p :: r;
	return cat(array of byte ("%!PS-AdobeFont-1.0: Loop\n/FontName /Loop def\n/FontMatrix [" + unit + " 0 0 " + unit + " 0 0] def\n" +
		"/Encoding StandardEncoding def\ncurrentfile eexec\n") :: crypt(cat(r), 55665) :: nil);
}

# a subroutine that calls the next forty times, and that the next
testSubroutines(t: ref T)
{
	if(display == nil)
		t.skip("no display");
	s := array[10] of array of byte;
	for(i := 0; i < 9; i++)
		s[i] = cat(times(cat(u8(139+i+1) :: u8(10) :: nil), 40) :: u8(11) :: nil);
	s[9] = array[] of {byte 139, byte 140, byte 5, byte 11};
	intime(t, "subroutines", type1("0.001", s, array[] of {byte 139, byte 139, byte 13, byte 139, byte 10, byte 14}), "t1");
}

# a glyph further off than an int counts pixels
testFarOff(t: ref T)
{
	if(display == nil)
		t.skip("no display");
	# rmoveto by the largest number in a font of one unit to the em, a line
	far := array[] of {byte 255, byte 16r7f, byte 255, byte 255, byte 255, byte 139, byte 21};
	g := cat(array[] of {byte 139, byte 239, byte 13} :: far ::
		array[] of {byte 239, byte 239, byte 5, byte 9, byte 14} :: nil);
	intime(t, "far off", type1("1", array[1] of {* => u8(11)}, g), "t1");
}

# every number of a small font's tables changed, two bytes at a time
testDamaged(t: ref T)
{
	vals := array[] of {0, 1, 16r7fff, 16r8000, 16rffff};
	for(names := "liga.ttf" :: "marks.ttf" :: nil; names != nil; names = tl names){
		f := font(hd names);
		if(f == nil)
			t.skip("no " + FONTS + hd names);
		for(i := 0; i + 2 <= len f; i++)
			for(v := 0; v < len vals; v++){
				b := array[len f] of byte;
				b[0:] = f;
				b[i:] = u16(vals[v]);
				{
					use(b, "ttf", 0);
				} exception e {
				"*" =>
					t.fatal(sys->sprint("%s, byte %d made %#x: %s", hd names, i, vals[v], e));
				}
			}
	}
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	draw = load Draw Draw->PATH;
	testing = load Testing Testing->PATH;
	if(testing == nil){
		sys->fprint(sys->fildes(2), "cannot load testing module: %r\n");
		raise "fail:cannot load testing";
	}
	testing->init();
	for(a := args; a != nil; a = tl a)
		if(hd a == "-v")
			testing->verbose(1);
	display = Display.allocate(nil);
	outline = load OutlineFont OutlineFont->PATH;
	if(outline == nil){
		sys->fprint(sys->fildes(2), "cannot load outlinefont: %r\n");
		raise "fail:load";
	}
	outline->init(display);

	run("GlyphsOfGlyphs", testGlyphsOfGlyphs);
	run("LookupsAllOne", testLookupsAllOne);
	run("Segments", testSegments);
	run("Subroutines", testSubroutines);
	run("FarOff", testFarOff);
	run("Damaged", testDamaged);

	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
