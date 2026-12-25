implement WebFontsTest;

#
# Fonts for the web engine: downloaded faces (@font-face) in TrueType
# and WOFF, family matching, metrics for ex and ch; the shipped faces
# that stand in for Arial, Helvetica and Times.
#

include "sys.m";
	sys: Sys;
include "draw.m";
	draw: Draw;
	Display, Rect, Point, Image: import draw;
include "testing.m";
	testing: Testing;
	T: import testing;
include "outlinefont.m";
	ofont: OutlineFont;
	Face: import ofont;
include "woff2.m";
	woff2: Woff2;
include "web/fonts.m";
	fonts: Fonts;
	Typeface: import fonts;

WebFontsTest: module
{
	init:	fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/web_fonts_test.b";
display: ref Display;
DIR: con "/tests/web/fonts/";

passed := 0;
failed := 0;
skipped := 0;

run(name: string, testfn: ref fn(t: ref T))
{
	t := testing->newTsrc(name, SRCFILE);
	{
		testfn(t);
	} exception e {
	"fail:fatal" or "fail:skip" =>
		;
	"*" =>
		t.error("exception: " + e);
	}
	if(testing->done(t))
		passed++;
	else if(t.skipped)
		skipped++;
	else
		failed++;
}

readfile(f: string): array of byte
{
	fd := sys->open(f, Sys->OREAD);
	if(fd == nil)
		return nil;
	(ok, d) := sys->fstat(fd);
	if(ok < 0)
		return nil;
	b := array[int d.length] of byte;
	n := sys->read(fd, b, len b);
	return b[0:n];
}

# Ahem: every glyph an em square, ascent 0.8em; x-height 0.8em
testAhem(t: ref T)
{
	fonts->clearfaces();
	t.assertnil(fonts->addface("ahem", 400, 0, nil, readfile(DIR + "Ahem.ttf")), "add Ahem");
	f := fonts->face("ahem" :: "serif" :: nil, 400, 0, 20.0);
	t.assert(f != nil, "face");
	t.asserteq(int f.width("xxxx"), 80, "four em squares");
	t.asserteq(int f.xheight(), 16, "x-height 0.8em");
	t.asserteq(int f.ascent, 16, "ascent");
	b := fonts->face("ahem" :: nil, 700, 1, 20.0);
	t.asserteq(int b.width("x"), 20, "the only face serves bold italic too");
	n := fonts->face("nosuch" :: "serif" :: nil, 400, 0, 20.0);
	t.assert(n.parts == nil, "an unknown family falls back to the shipped faces");
}

testWOFF(t: ref T)
{
	fonts->clearfaces();
	t.assertnil(fonts->addface("ahemw", 400, 0, nil, readfile(DIR + "Ahem.woff")), "add Ahem.woff");
	f := fonts->face("ahemw" :: nil, 400, 0, 20.0);
	t.assert(f != nil && f.parts != nil, "face from the WOFF");
	t.asserteq(int f.width("xxxx"), 80, "same metrics as the TrueType");
	t.asserteq(int f.xheight(), 16, "x-height");
	t.assertnotnil(fonts->addface("bad", 400, 0, nil, array of byte "wOFFgarbage"), "a broken WOFF is an error");
}

# Emoji: a character past U+FFFF that the page's fonts lack is drawn
# from Noto Emoji's outlines (its cmap's format 12; the bitmap fallback
# stops at U+FFFD), behind a web font as behind the shipped faces
testEmoji(t: ref T)
{
	fonts->clearfaces();
	f := fonts->face("sans-serif" :: nil, 400, 0, 20.0);
	for(l := 16r1F3A7 :: 16r1F680 :: 16r1F600 :: nil; l != nil; l = tl l) {
		c := hd l;
		t.assert(f.has(c), sys->sprint("U+%X has a glyph", c));
		w := f.width(sys->sprint("%c", c));
		t.assert(w > 10.0 && w < 40.0, sys->sprint("U+%X about an em wide: %g", c, w));
	}
	t.assert(!f.has(16r1D400), "a character neither has: none (the bitmap fallback's)");
	t.assertnil(fonts->addface("ahem", 400, 0, nil, readfile(DIR + "Ahem.ttf")), "add Ahem");
	a := fonts->face("ahem" :: nil, 400, 0, 20.0);
	t.assert(a.has(16r1F680), "behind a web font too");
}

# a family's faces split by unicode-range: each character from the face
# that has it, the rest from the next family
testRanges(t: ref T)
{
	fonts->clearfaces();
	ahem := readfile(DIR + "Ahem.ttf");
	t.assertnil(fonts->addface("split", 400, 0, array[] of {'a', 'z'}, ahem), "lower case part");
	f := fonts->face("split" :: "sans-serif" :: nil, 400, 0, 20.0);
	t.asserteq(int f.width("ab"), 40, "in range: Ahem");
	t.assert(int f.width("AB") != 40, "out of range: the next family");
}

# CSS font matching: the nearest weight, preferring heavier for bold
testWeights(t: ref T)
{
	fonts->clearfaces();
	ahem := readfile(DIR + "Ahem.ttf");
	dv := readfile(Fonts->DIR + "/DejaVuSans.ttf");
	fonts->addface("w", 300, 0, nil, ahem);
	fonts->addface("w", 800, 0, nil, dv);
	t.asserteq(int fonts->face("w" :: nil, 400, 0, 20.0).width("x"), 20, "400 takes 300 (lighter first)");
	t.assert(int fonts->face("w" :: nil, 600, 0, 20.0).width("x") != 20, "600 takes 800 (heavier first)");
}

# A WOFF2 font says how long its tables are, and the sum was the size
# Brotli was told to decode to, which it allocates before it reads: a
# font of sixty bytes asked for a gigabyte, and two lengths of 2^30
# wrapped to a negative size, which Brotli takes for no limit.  The sum
# is held to 64MB and nothing is made for what is not decoded.
woff2hdr(lens: array of int): array of byte
{
	b := array[48] of {* => byte 0};
	b[0:] = array of byte "wOF2";
	b[4] = byte 0; b[5] = byte 1; b[6] = byte 0; b[7] = byte 0;	# flavor 0x00010000
	b[12] = byte (len lens >> 8);
	b[13] = byte len lens;
	body := array[0] of byte;
	for(i := 0; i < len lens; i++){
		# flags: a known tag (cmap, head, ...) not transformed; then
		# the length, base 128, five bytes
		e := array[6] of byte;
		e[0] = byte i;
		v := lens[i];
		e[1] = byte (16r80 | ((v >> 28) & 16r7F));
		e[2] = byte (16r80 | ((v >> 21) & 16r7F));
		e[3] = byte (16r80 | ((v >> 14) & 16r7F));
		e[4] = byte (16r80 | ((v >> 7) & 16r7F));
		e[5] = byte (v & 16r7F);
		nb := array[len body + 6] of byte;
		nb[0:] = body;
		nb[len body:] = e;
		body = nb;
	}
	# the compressed data: one byte, an empty Brotli stream
	br := array[] of {byte 16r3B};
	b[20] = byte 0; b[21] = byte 0; b[22] = byte 0; b[23] = byte len br;	# totalCompressedSize
	out := array[len b + len body + len br] of byte;
	out[0:] = b;
	out[len b:] = body;
	out[len b + len body:] = br;
	return out;
}

testWoff2Size(t: ref T)
{
	(d, err) := woff2->decode(woff2hdr(array[] of {16r10000000 + 1, 100}));
	t.assert(d == nil, "a font whose tables are said to be 256MB is refused");
	t.assertseq(err, "woff2: font too large", "as too large");
	(d, err) = woff2->decode(woff2hdr(array[] of {16r40000000, 16r40000000, 16r40000000, 16r40000000}));
	t.assert(d == nil, "one whose lengths sum past an int is refused");
	t.assertseq(err, "woff2: font too large", "as too large");
	(d, err) = woff2->decode(woff2hdr(array[] of {1000, 2000}));
	t.assert(d == nil && err == "woff2: corrupt font", sys->sprint("one whose data is shorter than its tables is corrupt (%s)", err));
}

# WOFF2 against the font it was made from: every character's advance,
# and its glyph drawn, the same
woff2vs(t: ref T, file: string)
{
	ttf := readfile(DIR + "DejaVuSubset.ttf");
	(sf, err) := woff2->decode(readfile(DIR + file));
	t.assertnil(err, file + " decodes");
	if(sf == nil)
		return;
	(a, e1) := ofont->open(ttf, "ttf");
	(b, e2) := ofont->open(sf, "ttf");
	t.assertnil(e1, "the TTF opens");
	t.assertnil(e2, file + " opens as TrueType");
	if(a == nil || b == nil)
		return;
	t.asserteq(b.nglyphs, a.nglyphs, "glyphs");
	t.asserteq(b.ascent, a.ascent, "ascent");
	if(display == nil) {
		t.log("no display: the glyphs are not drawn and compared");
		return;
	}
	ia := display.newimage(Rect((0, 0), (80, 80)), Draw->GREY8, 0, Draw->White);
	ib := display.newimage(Rect((0, 0), (80, 80)), Draw->GREY8, 0, Draw->White);
	pa := array[80*80] of byte;
	pb := array[80*80] of byte;
	bad := 0;
	n := 0;
	for(c := 16r21; c < 16r100; c++) {
		if(c >= 16r7F && c < 16rA1)
			continue;
		ga := a.lookup(c);
		gb := b.lookup(c);
		if(ga < 0)
			continue;
		n++;
		if(gb != ga || a.advance(ga, 40.0) != b.advance(gb, 40.0)) {
			t.error(sys->sprint("U+%04X: glyph %d/%d advance %g/%g", c, ga, gb, a.advance(ga, 40.0), b.advance(gb, 40.0)));
			bad++;
			continue;
		}
		ia.draw(ia.r, display.white, nil, (0, 0));
		ib.draw(ib.r, display.white, nil, (0, 0));
		a.drawglyph(ga, 40.0, ia, Point(20, 55), display.black);
		b.drawglyph(gb, 40.0, ib, Point(20, 55), display.black);
		ia.readpixels(ia.r, pa);
		ib.readpixels(ib.r, pb);
		for(k := 0; k < len pa; k++)
			if(pa[k] != pb[k]) {
				t.error(sys->sprint("U+%04X (glyph %d) draws differently", c, ga));
				bad++;
				break;
			}
		if(bad > 5)
			break;
	}
	t.log(sys->sprint("%s: %d characters compared", file, n));
	t.assert(n > 180, "the subset's characters were found");
}

testWOFF2(t: ref T)
{
	woff2vs(t, "DejaVuSubset.woff2");
}

testWOFF2hmtx(t: ref T)
{
	woff2vs(t, "DejaVuSubset-hmtx.woff2");
}

# OpenType with CFF outlines, as Font Awesome is: upem 512, the
# language icon U+F1AB 576 units wide, the magnifier U+F002 512
# GSUB ligatures: liga.ttf (made by fontTools) has f i -> f_i (600
# units) and f f i -> f_f_i (1100); f is 500, i 300
testLigatures(t: ref T)
{
	t.assertnil(fonts->addface("lig", 400, 0, nil, readfile(DIR + "liga.ttf")), "add liga.ttf");
	f := fonts->face("lig" :: nil, 400, 0, 100.0);
	t.assert(f != nil, "face");
	t.assert(f.width("f") == 50.0 && f.width("i") == 30.0, sys->sprint("single glyphs: %g %g", f.width("f"), f.width("i")));
	t.assert(f.width("fi") == 60.0, sys->sprint("fi is one ligature glyph: %g", f.width("fi")));
	t.assert(f.width("ffi") == 110.0, sys->sprint("the longest ligature wins: %g", f.width("ffi")));
	t.assert(f.width("if") == 80.0, sys->sprint("no ligature backwards: %g", f.width("if")));
	t.assert(f.width("fi fi") == 145.0, sys->sprint("ligatures around a space: %g", f.width("fi fi")));
	t.asserteq(f.ligspan("f", "i"), 1, "a ligature across an edge takes the i");
	t.asserteq(f.ligspan("of", "fice"), 2, "ffi takes two");
	t.asserteq(f.ligspan("i", "f"), 0, "none backwards");
	t.asserteq(f.ligspan("fi", "x"), 0, "none when the ligature is complete");
}

testGPOS(t: ref T)
{
	# kerning from GPOS pair adjustment when there is no 'kern' table
	(d, err) := ofont->open(readfile(DIR + "DejaVuSubset.ttf"), "ttf");
	t.assertnil(err, "DejaVu subset opens");
	if(d != nil) {
		av := d.kern(d.lookup('A'), d.lookup('V'));
		t.assert(av < 0, sys->sprint("A V kerns negatively through GPOS (class pairs): %d", av));
		t.asserteq(d.kern(d.lookup('A'), d.lookup('A')), 57, "A A: the font's own class-pair value");
		t.asserteq(d.kern(d.lookup('L'), d.lookup('T')), -282, "L T through classes 10 and 14");
	}
	t.assertnil(fonts->addface("marks", 400, 0, nil, readfile(DIR + "marks.ttf")), "add marks.ttf");
	f := fonts->face("marks" :: nil, 400, 0, 100.0);
	t.assert(f != nil, "face");
	t.assert(f.width("AV") == 110.0, sys->sprint("A V kerned by -100 units through a GPOS pair set: %g", f.width("AV")));
	t.assert(f.width("AA") == 120.0, sys->sprint("A A not kerned: %g", f.width("AA")));
	adot := "A";
	adot[1] = 16r307;
	vdot := "V";
	vdot[1] = 16r307;
	t.assert(f.width(adot) == 60.0, sys->sprint("an attached mark advances nothing: %g", f.width(adot)));
	t.assert(f.width(vdot) == 60.0, sys->sprint("an unattached mark keeps its own zero advance: %g", f.width(vdot)));
	(m, e2) := ofont->open(readfile(DIR + "marks.ttf"), "ttf");
	t.assertnil(e2, "opens directly");
	if(m != nil) {
		(ok, dx, dy) := m.markanchor(m.lookup('A'), m.lookup(16r307));
		t.assert(ok && dx == 300 && dy == 750, sys->sprint("the dot's anchor on A: %d %d %d", ok, dx, dy));
		(ok2, nil, nil) := m.markanchor(m.lookup('V'), m.lookup(16r307));
		t.asserteq(ok2, 0, "no anchor on V");
	}
	# drawn: the dot lands above A's box, not at the origin
	if(display == nil) {
		t.log("no display: the mark is not drawn");
		return;
	}
	ia := display.newimage(Rect((0, 0), (120, 120)), Draw->GREY8, 0, Draw->White);
	f.draw(ia, Point(10, 100), adot, display.black, 0);
	px := array[120*120] of byte;
	ia.readpixels(ia.r, px);
	# A fills x 10..70, y 30..100; the dot (100 units = 10px square) centred at x 40, y 25 (750 units up)
	t.assert(int px[20*120 + 40] < 128, "the dot is drawn above A, over its middle");
	t.assert(int px[20*120 + 10] >= 128, "and not at the origin");
}

# Arial, Helvetica, Times and the browsers' defaults (sans-serif,
# serif, no family) are faces with their advances (TeX Gyre Heros and
# Termes) and their line-height: normal, each of ascent, descent and
# line gap rounded as Chromium does; families named for the Mac alone
# fall through; Verdana keeps DejaVu Sans; what the stand-ins lack is
# DejaVu's
PANGRAM: con "The quick brown fox jumps over the lazy dog. Hello, World 0123456789";

near(t: ref T, got, want: real, what: string)
{
	d := got - want;
	if(d < 0.0)
		d = -d;
	t.assert(d <= want * 0.02, sys->sprint("%s: %.1f px, want %.1f within 2%%", what, got, want));
}

testStandins(t: ref T)
{
	arial := fonts->face("arial" :: nil, 400, 0, 16.0);
	# Liberation Sans's advances: 31.63 em of this line; DejaVu Sans's 35.96
	near(t, arial.width(PANGRAM), 31.63 * 16.0, "Arial 16px");
	near(t, fonts->face("helvetica neue" :: "helvetica" :: nil, 400, 0, 16.0).width(PANGRAM), 31.63 * 16.0, "Helvetica Neue 16px");
	near(t, fonts->face("sans-serif" :: nil, 400, 0, 16.0).width(PANGRAM), 31.63 * 16.0, "sans-serif 16px");
	near(t, fonts->face("lucida grande" :: "helvetica" :: "arial" :: nil, 400, 0, 16.0).width(PANGRAM), 31.63 * 16.0, "Lucida Grande, the Mac's, falls through to Helvetica");
	near(t, fonts->face("times new roman" :: nil, 400, 0, 16.0).width(PANGRAM), 29.30 * 16.0, "Times New Roman 16px");
	near(t, fonts->face("serif" :: nil, 400, 0, 16.0).width(PANGRAM), 29.30 * 16.0, "serif 16px");
	near(t, fonts->face("no such family" :: nil, 400, 0, 16.0).width(PANGRAM), 29.30 * 16.0, "a family not known: the default, Times");
	near(t, fonts->face("verdana" :: nil, 400, 0, 16.0).width(PANGRAM), 35.96 * 16.0, "Verdana: DejaVu Sans, as wide");
	# line-height: normal, as Chromium has it for Arial and Times New Roman
	for(l := ("arial", 16.0, 18.0) :: ("times new roman", 16.0, 18.0) :: ("arial", 13.0, 15.0) ::
	    ("serif", 20.0, 23.0) :: ("sans-serif", 14.0, 16.0) :: nil; l != nil; l = tl l) {
		(fam, sz, want) := hd l;
		f := fonts->face(fam :: nil, 400, 0, sz);
		t.assert(f.normal == want, sys->sprint("%s %.0fpx: line-height normal %.1f, want %.0f", fam, sz, f.normal, want));
	}
	t.assert(arial.has('Ж') && arial.has('ש'), "Cyrillic and Hebrew, which Heros lacks, from DejaVu");
	b := fonts->face("arial" :: nil, 700, 1, 16.0);
	t.assert(b.width(PANGRAM) > arial.width(PANGRAM), "bold italic: its own face, wider");
}

# A face is read when text is set in it, not when it is added: one
# whose header is whole is taken, and if it cannot be read once used,
# what stands in for the family draws (CNN's 17 faces took 2.3 s, read
# as the page named them)
testLazyFace(t: ref T)
{
	fonts->clearfaces();
	# a TrueType header and directory naming one table, and no table
	b := array[28] of {* => byte 0};
	b[1] = byte 1;
	b[5] = byte 1;
	t.assertnil(fonts->addface("lazy", 400, 0, nil, b), "a face with a whole header is taken, not yet read");
	f := fonts->face("lazy" :: "serif" :: nil, 400, 0, 16.0);
	t.assert(f != nil && f.parts == nil, "used, it cannot be read: the shipped face draws");
	t.assertnil(fonts->addface("ahemw", 400, 0, nil, readfile(DIR + "Ahem.woff")), "add Ahem.woff");
	g := fonts->face("ahemw" :: nil, 400, 0, 20.0);
	t.assert(g != nil && g.parts != nil, "a good one is read when used");
	t.asserteq(int g.width("xxxx"), 80, "and measures");
}

testOTF(t: ref T)
{
	(a, err) := ofont->open(readfile(DIR + "FASubset.otf"), "ttf");
	t.assertnil(err, "an OTTO font opens");
	if(a == nil)
		return;
	(sf, e2) := woff2->decode(readfile(DIR + "FASubset.woff2"));
	t.assertnil(e2, "its WOFF2 decodes");
	(b, e3) := ofont->open(sf, "ttf");
	t.assertnil(e3, "and opens");
	if(b == nil)
		return;
	lang := a.lookup(16rF1AB);
	mag := a.lookup(16rF002);
	t.assert(lang > 0 && mag > 0, "both icons mapped");
	t.assert(a.lookup('A') < 0, "nothing else");
	t.asserteq(int a.advance(lang, 64.0), 72, "language icon: 576/512 em");
	t.asserteq(int a.advance(mag, 64.0), 64, "magnifier: 1 em");
	t.asserteq(a.ascent * 512 / a.upem, 448, "ascent from hhea, in the outlines' units");
	if(display == nil) {
		t.log("no display: the icons are not drawn");
		return;
	}
	ia := display.newimage(Rect((0, 0), (100, 100)), Draw->GREY8, 0, Draw->White);
	ib := display.newimage(Rect((0, 0), (100, 100)), Draw->GREY8, 0, Draw->White);
	a.drawglyph(lang, 64.0, ia, Point(10, 70), display.black);
	b.drawglyph(b.lookup(16rF1AB), 64.0, ib, Point(10, 70), display.black);
	pa := array[100*100] of byte;
	pb := array[100*100] of byte;
	ia.readpixels(ia.r, pa);
	ib.readpixels(ib.r, pb);
	ink := 0;
	outside := 0;
	same := 1;
	for(k := 0; k < len pa; k++) {
		if(pa[k] != pb[k])
			same = 0;
		if(int pa[k] < 128) {
			ink++;
			(x, y) := (k % 100, k / 100);
			# the em box: x 10..82, y 70-56..70+8
			if(x < 9 || x > 83 || y < 13 || y > 79)
				outside++;
		}
	}
	t.log(sys->sprint("ink %d, outside the em box %d", ink, outside));
	t.assert(ink > 800, "the icon is drawn");
	t.asserteq(outside, 0, "and within its em box");
	t.assert(same, "the WOFF2 draws the same");
}

testWOFF2face(t: ref T)
{
	fonts->clearfaces();
	t.assertnil(fonts->addface("dv", 400, 0, nil, readfile(DIR + "DejaVuSubset.woff2")), "add a WOFF2 face");
	f := fonts->face("dv" :: nil, 400, 0, 20.0);
	t.assert(f != nil && f.parts != nil, "a face from it");
	(nil, err) := woff2->decode(array of byte "wOF2 not really a font");
	t.assertnotnil(err, "a broken WOFF2 is an error");
}

# A face added with its description while another page's fonts are
# cleared (a frame's, loading beside its parent): addfacedesc took the
# face it had added as the head of the module's list, which the clear
# had emptied ("dereference of nil", page-fuzz).  Two Progs, two
# seconds: the adds raise nothing.
testAddWhileCleared(t: ref T)
{
	data := readfile(DIR + "Ahem.ttf");
	if(data == nil)
		t.skip("no Ahem.ttf");
	stopclear = 0;
	done := chan of string;
	spawn clearer(done);
	err := "";
	n := 0;
	t0 := sys->millisec();
	{
		while(sys->millisec() - t0 < 2000) {
			d := ref Fonts->Desc(400, 400, 100.0, 100.0, 0, 0.0, 0.0, nil, ("liga", 0) :: nil, nil);
			if((e := fonts->addfacedesc("ahem", d, nil, data, nil)) != nil)
				err = e;
			n++;
		}
	} exception e {
	"*" =>
		err = "raised " + e;
	}
	stopclear = 1;
	<-done;
	fonts->clearfaces();
	t.assertnil(err, sys->sprint("adds (%d of them) while another clears", n));
}

stopclear: int;

clearer(done: chan of string)
{
	while(!stopclear) {
		fonts->clearfaces();
		sys->sleep(0);
	}
	done <-= nil;
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	draw = load Draw Draw->PATH;
	testing = load Testing Testing->PATH;
	testing->init();
	for(a := args; a != nil; a = tl a)
		if(hd a == "-v")
			testing->verbose(1);
	fonts = load Fonts Fonts->PATH;
	display = Display.allocate(nil);
	ofont = load OutlineFont OutlineFont->PATH;
	woff2 = load Woff2 Woff2->PATH;
	if(ofont == nil || woff2 == nil) {
		sys->fprint(sys->fildes(2), "cannot load outlinefont or woff2: %r\n");
		raise "fail:load";
	}
	ofont->init(display);
	if(fonts == nil || (err := fonts->init(display)) != nil) {
		sys->fprint(sys->fildes(2), "cannot load fonts: %r\n");
		raise "fail:load";
	}
	run("Ahem", testAhem);
	run("WOFF", testWOFF);
	run("Ranges", testRanges);
	run("Emoji", testEmoji);
	run("Weights", testWeights);
	run("WOFF2", testWOFF2);
	run("WOFF2hmtx", testWOFF2hmtx);
	run("WOFF2face", testWOFF2face);
	run("Ligatures", testLigatures);
	run("GPOS", testGPOS);
	run("OTF", testOTF);
	run("Standins", testStandins);
	run("LazyFace", testLazyFace);
	run("Woff2Size", testWoff2Size);
	run("AddWhileCleared", testAddWhileCleared);
	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
