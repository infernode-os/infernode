implement WebHostileTest;

#
# Pages Charon's engine fell over on, each found by tools/page-fuzz:
# opened, laid out and painted (page(2)) within a deadline, raising
# nothing.  Each says what it did before.  And the multi-byte decoders
# a page's charset chooses (convcs(2)), given bytes no text has.
#

include "sys.m";
	sys: Sys;
include "draw.m";
	draw: Draw;
	Display, Rect, Point, Image: import draw;
include "testing.m";
	testing: Testing;
	T: import testing;
include "convcs.m";
	convcs: Convcs;
include "web/dom.m";
include "web/css.m";
include "web/style.m";
include "outlinefont.m";
include "web/fonts.m";
include "web/layout.m";
include "animimage.m";
include "web/page.m";
	page: Page;
	Pg: import page;

WebHostileTest: module
{
	init:	fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/web_hostile_test.b";
DIR: con "/tmp/web_hostile_test";
Deadline: con 20000;	# ms a page has (each took none before: it hung or raised at once)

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

writefile(t: ref T, name, s: string)
{
	f := DIR + "/" + name;
	fd := sys->create(f, Sys->OWRITE, 8r644);
	if(fd == nil)
		t.fatal(sys->sprint("create %s: %r", f));
	b := array of byte s;
	if(sys->write(fd, b, len b) != len b)
		t.fatal(sys->sprint("write %s: %r", f));
}

writebytes(t: ref T, name: string, b: array of byte)
{
	f := DIR + "/" + name;
	fd := sys->create(f, Sys->OWRITE, 8r644);
	if(fd == nil || sys->write(fd, b, len b) != len b)
		t.fatal(sys->sprint("write %s: %r", f));
}

# the page opened, painted, laid out at another width and painted again,
# in a process of its own, within the deadline and raising nothing
render(t: ref T, name: string, w, h: int)
{
	r := chan of string;
	pidc := chan of int;
	spawn renderer("file://" + DIR + "/" + name, w, h, pidc, r);
	pid := <-pidc;
	tc := chan of int;
	spawn timer(tc, Deadline);
	alt {
	e := <-r =>
		if(e != nil)
			t.error(sys->sprint("%s: %s", name, e));
	<-tc =>
		kill(pid);
		t.error(sys->sprint("%s: not done in %d ms", name, Deadline));
	}
}

# render, and fail if the paint left a box out for a fault of its own
# (each box's paint has a handler, which says so on stderr)
renderclean(t: ref T, name: string, w, h: int)
{
	errf := DIR + "/" + name + ".err";
	fd := sys->create(errf, Sys->ORDWR, 8r600);
	if(fd == nil)
		t.fatal(sys->sprint("create %s: %r", errf));
	old := sys->dup(2, -1);
	sys->dup(fd.fd, 2);
	{
		render(t, name, w, h);
	} exception e {
	"*" =>
		sys->dup(old, 2);
		sys->fildes(old);
		raise e;
	}
	sys->dup(old, 2);
	sys->fildes(old);
	sys->seek(fd, big 0, Sys->SEEKSTART);
	buf := array[8192] of byte;
	n := sys->read(fd, buf, len buf);
	if(n > 0) {
		s := string buf[0:n];
		for(i := 0; i + 15 <= len s; i++)
			if(s[i:i+15] == "charon: paintin") {
				t.error(name + ": " + s);
				break;
			}
	}
}

renderer(url: string, w, h: int, pidc: chan of int, r: chan of string)
{
	pidc <-= sys->pctl(Sys->NEWPGRP, nil);
	e: string;
	{
		page->set("scripts off");
		(p, err) := page->open(url, w, h);
		if(p == nil) {
			r <-= "open: " + err;
			return;
		}
		img := display.newimage(Rect((0, 0), (w, h)), Draw->XRGB32, 0, Draw->White);
		p.paint(img, Point(0, 0));
		p.relayout(w/2 + 1, h);
		p.paint(img, Point(0, 0));
		p.wantall();
		p.close();
	} exception x {
	"*" =>
		e = "raised " + x;
	}
	r <-= e;
}

timer(c: chan of int, ms: int)
{
	sys->sleep(ms);
	alt {
	c <-= 1 =>
		;
	* =>
		;
	}
}

kill(pid: int)
{
	fd := sys->open("/prog/" + string pid + "/ctl", Sys->OWRITE);
	if(fd != nil)
		sys->fprint(fd, "killgrp");
}

# An SVG path whose coordinate is a percentage: neither a command nor a
# number, taken as an implicit lineto that consumed nothing, and the
# parser came back to it for ever (readsvg's parse_path_data)
testSvgPathPercent(t: ref T)
{
	writefile(t, "path.html", "<svg height=\"50%\"><path d=\"c,1e-9 m50%,50% 0\"/></svg>");
	render(t, "path.html", 360, 300);
}

# rotate(1e308): the angle in radians is infinite, and readsvg's sin
# took 2pi off it a turn at a time, for ever (inline and as an image)
testSvgRotateHuge(t: ref T)
{
	svg := "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"20\" height=\"20\">" +
		"<rect transform=\"rotate(1e308)\" width=\"5\" height=\"5\"/>" +
		"<rect transform=\"rotate(1e17)\" width=\"5\" height=\"5\"/>" +
		"<rect transform=\"skewX(1e308)\" width=\"5\" height=\"5\"/></svg>";
	writefile(t, "rot.svg", svg);
	writefile(t, "rot.html", svg + "<img src=rot.svg>");
	render(t, "rot.html", 360, 300);
}

# the image pool's bytes in use, from /dev/memory
imagemem(): big
{
	fd := sys->open("/dev/memory", Sys->OREAD);
	buf := array[1024] of byte;
	if(fd == nil || (n := sys->read(fd, buf, len buf)) <= 0)
		return big -1;
	(nil, lines) := sys->tokenize(string buf[0:n], "\n");
	for(; lines != nil; lines = tl lines) {
		(nf, f) := sys->tokenize(hd lines, " ");
		if(nf < 8)
			continue;
		cur := big hd f;
		for(i := 1; i < 8; i++)
			f = tl f;
		if(hd f == "image")
			return cur;
	}
	return big -1;
}

# What a page's pictures took is given back when it is closed.  Layout
# kept 24 pictures scaled, with what they were scaled from, whatever
# their size and whether or not their page was there: three visits to
# one page took 350 MB, more than all of a Pi's image memory, and every
# picture after was refused (page-fuzz 4310034).  A closed page painted
# or laid out again, as one waiting its turn is, put them back.
testPicturesGivenBack(t: ref T)
{
	if((was := imagemem()) < big 0)
		t.skip("no /dev/memory");
	for(i := 0; i < 6; i++) {
		s := "";
		for(j := 0; j < 4; j++)
			s += sys->sprint("<img src=\"file:///tests/imgload/rb.png\" style=\"display:block;width:%dpx;height:900px\">", 1500 + 10*i + j);
		writefile(t, "pics.html", "<body style=margin:0>" + s);
		(p, err) := page->open("file://" + DIR + "/pics.html", 1600, 3600);
		if(p == nil)
			t.fatal("open: " + err);
		dst := display.newimage(Rect((0, 0), (1600, 3600)), Draw->XRGB32, 0, Draw->White);
		if(dst == nil)
			t.fatal(sys->sprint("no image: %r"));
		p.paint(dst, Point(0, 0));
		if(i == 0)
			t.assert(imagemem() - was > big (1600*3600*4 + 1500*900), "its pictures were made");
		p.close();
		p.relayout(1500, 3600);
		p.update();
		p.paint(dst, Point(0, 0));
	}
	kept := imagemem() - was;
	t.log(sys->sprint("%bd bytes of images kept", kept));
	t.assert(kept < big (8*1024*1024), sys->sprint("%bd bytes of images kept after six pages closed", kept));
}

# A style sheet that imports itself, and two that import each other:
# style's layer pass followed the imports with no limit, and its rule
# index to a depth of 16, each level twice (2^16 sheets)
testImportCycle(t: ref T)
{
	writefile(t, "self.css", "@import url(self.css); p { color: red }");
	writefile(t, "a.css", "@import url(b.css); @import url(b.css); p { color: blue }");
	writefile(t, "b.css", "@import url(a.css); @import url(a.css); @layer x { p { margin: 1px } }");
	writefile(t, "imp.html", "<link rel=stylesheet href=self.css><link rel=stylesheet href=a.css><p>x");
	render(t, "imp.html", 400, 300);
}

# Font sizes past 2^29 px: the shipped-face hash was a negative int
# (fonts.b's shipped1: "array bounds error"), and a glyph's outline at
# 3.4e38em raised "path coordinate out of range" from the painting
testFontSizeHuge(t: ref T)
{
	writefile(t, "font.html", "<p style=\"font-size:1e9px\">x</p><p style=\"font-size:3.4e38em\">y</p>" +
		"<p style=\"font-size:1e300px;font-family:serif\">z</p>");
	render(t, "font.html", 400, 300);
}

# A table cell 2124 rows of an infinite min-height tall, with rounded
# corners: its path was past the draw device's range ("path coordinate
# out of range"), drawn outside the box's own handler, and the whole
# page's paint raised; and a clip-path polygon as far off
testHugeRoundedBox(t: ref T)
{
	writefile(t, "huge.html", "<style>@supports (font-family: serif) {\n:nth-child(2n+1) { background-color: lab(50% 40 59); border-radius: min-content var(--b, 517px) 59vh -21ex;</style><table nowrap=                                        ><th rowspan=\"2124\" style=\"min-height: calc(1px/0)\">\u2066 \u0000aİ1\u2069a&notit;b c\u200e&#<col width=\"-1\">");
	writefile(t, "clip.html", "<div style=\"height:1e9px;clip-path:polygon(0 0, 100% 0, 50% calc(0px/0));background:blue\">d</div>");
	render(t, "clip.html", 1024, 300);
	render(t, "huge.html", 1024, 100);
}

# Pages in GB 2312 and EUC-JP with byte pairs no text in them has: the
# decoders indexed past their tables and the parse raised
# a subgrid holding more items than it has tracks, the last a subgrid
# too: the items past its tracks were placed with their ends held to
# its last line and their starts not (rows 2 to 1), and the inner
# subgrid's track count was negative ("negative array size")
testSubgridOverflow(t: ref T)
{
	writefile(t, "subgrid.html", "<div style='display:grid;grid-template-rows:50px'>" +
		"<div style='display:grid;grid-template-rows:subgrid;grid-row:1'><p>a</p><p>b</p>" +
		"<div style='display:grid;grid-template-rows:subgrid'><p>c</p></div></div></div>" +
		"<div style='display:grid;grid-template-columns:50px'>" +
		"<div style='display:grid;grid-template-columns:subgrid;grid-column:1;grid-auto-flow:column'><p>a</p><p>b</p>" +
		"<div style='display:grid;grid-template-columns:subgrid'><p>c</p></div></div></div>");
	render(t, "subgrid.html", 400, 300);
}

# A repeating gradient whose stops are a million times its length
# apart: its colour table's size was converted from a real past an
# int's range, wrapped negative under the bound, and asked for 1.5GB
# (or a negative size), and the box was painted with no background
# ("charon: painting <div>: negative array size"; in the fuzzer, whose
# paint has no handler, the paint's Prog broke with the layout lock held
# and the page never finished)
testGradientSpan(t: ref T)
{
	writefile(t, "gradient.html",
		"<div style='height:100px;background:repeating-linear-gradient(-1turn, red 50%, blue 10px 20px, green 1e9px, #abc -10%)'></div>" +
		"<div style='height:100px;background:repeating-radial-gradient(red 0, blue 3e9px)'></div>" +
		"<div style='height:100px;background:repeating-conic-gradient(red 0, blue 1e12deg)'></div>" +
		"<div style='height:100px;background:repeating-linear-gradient(red 1e30px, blue -1e30px)'></div>");
	renderclean(t, "gradient.html", 400, 300);
}

# A repeated background on boxes a billion pixels across (margin:
# -1e9px), its gradient's tile one pixel: every tile's place along the
# box was listed, from the first, not only those where it is drawn, and
# the list filled the heap ("out of memory: heap")
testTileFarOff(t: ref T)
{
	writefile(t, "tiles.html", "<style>:nth-child(2n+1) { margin: -1e9px; background: linear-gradient(ellipse 0 0, transparent 50%) }</style>");
	renderclean(t, "tiles.html", 1280, 768);
	writefile(t, "space.html", "<div style='margin-left:-2000000000px;width:4000000000px;height:50px;background:repeating-linear-gradient(red 0 1px, blue 1px 2px) 0 0/1px 1px space'>d</div>");
	renderclean(t, "space.html", 800, 100);
}

# boxes transformed inside transformed boxes, scaled up: each level
# was painted whole into an image of its own and mapped into the one
# around it a pixel at a time, nine million pixels a level here (a
# page that took 15 million and timed out under page-fuzz)
testWarpNested(t: ref T)
{
	d := "<div style='transform: scale(1e9); width: 3000px; height: 3000px; background: radial-gradient(circle at 0 0, rgb(0 0 0 / 50%))'>";
	writefile(t, "warp.html", d + d + d + d + "x</div></div></div></div>");
	t0 := sys->millisec();
	renderclean(t, "warp.html", 1024, 768);
	t.log(sys->sprint("warp.html %d ms", sys->millisec() - t0));
	d = "<div style='transform: scale(1e9) rotate(1deg); width: 200px; height: 100px; background: red'>";
	writefile(t, "warp2.html", "<div style='transform: rotate(10deg) scale(1e-9); width: 300px; height: 300px; background: linear-gradient(red, blue)'>" + d + d + d + "y</div></div></div></div>");
	renderclean(t, "warp2.html", 800, 600);
}

# A small box made large: each of the destination's pixels was mapped
# back to the picture in Limbo, and its bytes held in one array, so a
# box of 2 pixels at scale(5000) was the whole window's pixels a box,
# and a strip 65536 high 144 million of them and 578 MB (page-fuzz
# 941179; 200 such boxes took 35 s).  Its pixels are now polygons the
# draw device fills: the 200 painted within the deadline, and a box of
# two colours at scale(25) drawn where each half of it lands, turned a
# quarter too.
testWarpUpscale(t: ref T)
{
	d := "";
	for(i := 0; i < 200; i++)
		d += sys->sprint("<div style='width: 2px; height: 2px; background: rgb(%d 0 0 / 50%%); transform: scale(5000)'></div>", i);
	writefile(t, "upscale.html", "<body style='margin: 0'>" + d);
	t0 := sys->millisec();
	renderclean(t, "upscale.html", 1024, 768);
	t.log(sys->sprint("upscale.html %d ms", sys->millisec() - t0));
	writefile(t, "halves.html", halves("scale(25)"));
	writefile(t, "halves2.html", halves("translate(100px, 0) rotate(90deg) scale(25)"));
	page->set("scripts off");
	for(k := 0; k < 2; k++) {
		name := "halves.html";
		# (x, y) red, (x, y) blue
		cases := array[] of {(30, 60), (90, 60), (10, 10), (110, 110)};
		if(k == 1) {
			# turned a quarter about (10, 10), then 100 right: the
			# left half along the top, x 10..110, y 10..60
			name = "halves2.html";
			cases = array[] of {(60, 30), (60, 90), (10, 10), (110, 110)};
		}
		(p, err) := page->open("file://" + DIR + "/" + name, 200, 200);
		if(p == nil)
			t.fatal(name + ": " + err);
		img := display.newimage(Rect((0, 0), (200, 200)), Draw->XRGB32, 0, Draw->White);
		p.paint(img, Point(0, 0));
		p.close();
		t.assertseq(pixel(img, cases[0]), "ff0000", name + ": the left half red where it lands");
		t.assertseq(pixel(img, cases[1]), "0000ff", name + ": the right half blue where it lands");
		(x, y) := cases[0];
		(x2, y2) := cases[1];
		t.assertseq(pixel(img, (x + 15, y + 15)), "ff0000", name + ": inside the red half");
		t.assertseq(pixel(img, (x2 - 15, y2 - 15)), "0000ff", name + ": inside the blue half");
		t.assertseq(pixel(img, (150, 150)), "ffffff", name + ": nothing past it");
	}
}

halves(tf: string): string
{
	return "<body style='margin: 0'><div style='position: absolute; left: 10px; top: 10px; width: 4px; height: 4px; transform-origin: 0 0; transform: " + tf + "'><div style='float: left; width: 2px; height: 4px; background: rgb(255 0 0)'></div><div style='float: left; width: 2px; height: 4px; background: rgb(0 0 255)'></div></div>";
}

pixel(img: ref Image, p: (int, int)): string
{
	(x, y) := p;
	b := array[4] of byte;
	img.readpixels(Rect((x, y), (x+1, y+1)), b);
	return sys->sprint("%02x%02x%02x", int b[2], int b[1], int b[0]);
}

# an arc whose radii come out NaN: readsvg's atan, its if on a NaN
# taken both ways, recursed until the stack had the main pool (1GB),
# and the arc after it again (page-fuzz 306555, 307116: 16 s a path,
# and the page's script and the decoders refused memory meanwhile)
testSvgArcNaN(t: ref T)
{
	p := "<path d=\"z10,10 h1e-9,-1e9 HNaN,.5 L-10,1e9 S1e-9,1e9 T1e9,1e-9 Q1e9,1e9 q0,0 a-1e9,182 s,1e9 l1e-9,-1e9 A1e308,1e-9 Z1e-9, A1e-9,1e-9 c1e308,-1e9 T10,50% T-10,1e-9 m0,1e308 L-1e9,-1e9 z,50% \" fill=\"red\"/>";
	writefile(t, "arc.html", "<svg xmlns=\"http://www.w3.org/2000/svg\">" + p + p + p + "</svg>");
	t0 := sys->millisec();
	renderclean(t, "arc.html", 320, 600);
	ms := sys->millisec() - t0;
	t.log(sys->sprint("arc.html %d ms", ms));
	t.assert(ms < 2000, sys->sprint("three paths took %d ms", ms));
}

# A large inline SVG (one is drawn at up to 4096 by 4096), its picture
# taken as the image it was drawn in: it went to four arrays of bytes
# and back a pixel at a time (page-fuzz 3000153, of the largest: 6
# minutes under the emulated ARM board)
testSvgHuge(t: ref T)
{
	writefile(t, "big.html", "<body style='margin: 0'><svg xmlns='http://www.w3.org/2000/svg' style='display: block; width: 2400px; height: 2000px' viewBox='0 0 2400 2000'>" +
		"<rect x='10' y='10' width='2300' height='1900' fill='rgb(255,0,0)'/><rect x='50' y='50' width='50' height='50' fill='rgb(0,0,255)' fill-opacity='.5'/></svg>");
	t0 := sys->millisec();
	(p, err) := page->open("file://" + DIR + "/big.html", 200, 200);
	if(p == nil)
		t.fatal("big.html: " + err);
	img := display.newimage(Rect((0, 0), (200, 200)), Draw->XRGB32, 0, Draw->White);
	p.paint(img, Point(0, 0));
	p.close();
	ms := sys->millisec() - t0;
	t.log(sys->sprint("big.html %d ms", ms));
	t.assert(ms < 1500, sys->sprint("an SVG of 2400 by 2000 took %d ms", ms));
	t.assertseq(pixel(img, (5, 5)), "ffffff", "where nothing is drawn, the page");
	t.assertseq(pixel(img, (150, 150)), "ff0000", "the red square");
	mix := pixel(img, (75, 75));
	t.assert(mix == "80007f" || mix == "7f0080" || mix == "7f007f" || mix == "800080", "half blue over red is " + mix);
}

# A word of 20000 letters under word-break: break-word, cut into lines:
# each cut measured the whole rest of the word again, so the time went
# as the square of its length (6000 letters held a fuzzed page past its
# deadline)
testLongWordBreak(t: ref T)
{
	w := "";
	for(i := 0; i < 20000; i++)
		w[len w] = 'x';
	writefile(t, "word.html", "<div style='word-break: break-word'>" + w + "</div>");
	t0 := sys->millisec();
	renderclean(t, "word.html", 320, 600);
	ms := sys->millisec() - t0;
	t.log(sys->sprint("word.html %d ms", ms));
	t.assert(ms < 3000, sys->sprint("a long word took %d ms", ms));
}

# Words whose letters join, cut in boxes narrower than a letter: what
# was left of an Arabic word began with a joiner, taken for a letter that
# fitted, so it was cut again no shorter, and the layout made lines until
# the heap was full (Wikivoyage's list of languages, page-fuzz 2601072).
testNarrowJoined(t: ref T)
{
	words := "\u067e\u069a\u062a\u0648" :: "\u0628\u0628\u0628\u0628" :: "\u200d\u200d\u200d" ::
		"\u200d\u0628\u200d\u200d\u0628" :: "\u0723\u0718\u072a\u071d" :: "\u0915\u094d\u200d\u0937" :: nil;
	how := "overflow-wrap: break-word" :: "overflow-wrap: anywhere" :: "word-break: break-all" :: "line-break: anywhere" :: nil;
	s := "<!DOCTYPE html><meta charset=utf-8>";
	for(w := 0; w < 24; w += 3)
		for(h := how; h != nil; h = tl h)
			for(l := words; l != nil; l = tl l)
				s += sys->sprint("<div style='width: %dpx; %s'>%s a<b>%s</b></div>", w, hd h, hd l, hd l);
	writefile(t, "joined.html", s);
	t0 := sys->millisec();
	renderclean(t, "joined.html", 300, 600);
	ms := sys->millisec() - t0;
	t.assert(ms < 8000, sys->sprint("joined words in narrow boxes took %d ms", ms));
}

# One line of 4000 inline boxes, right to left: bidi's
# reordering asked, for each pair of runs, which box edges lie between
# them by walking every fragment of the line, the square of them (a
# fuzzed page's whole text on one line in an iframe 2^31 px wide never
# finished)
testBidiLongLine(t: ref T)
{
	few := bidiline(t, "bidi1000.html", "<span>a</span>", 1000);
	many := bidiline(t, "bidi4000.html", "<span>a</span>", 4000);
	t.assert(many < 8*few + 500, sys->sprint("a line of 4000 boxes took %d ms, of 1000 %d", many, few));
	# boxes with padding: each one's edges put in moved everything after
	# them (the square of the line's boxes again)
	pad := "<span style='padding: 0 1px'>a</span>";
	few = bidiline(t, "bidipad2500.html", pad, 2500);
	many = bidiline(t, "bidipad10000.html", pad, 10000);
	t.assert(many < 8*few + 500, sys->sprint("a line of 10000 padded boxes took %d ms, of 2500 %d", many, few));
	# in quirks mode (no doctype) each box asked whether the line held
	# text of its own, reading all of it: the time of the square, where
	# with a doctype it was not; the second page is the measure of the
	# first
	strict := bidiline(t, "bidistrict.html", pad, 10000);
	t.assert(many < 3*strict + 1000, sys->sprint("a quirky line of 10000 boxes took %d ms, a strict one %d", many, strict));
}

# the time to show one line of n boxes, right to left
bidiline(t: ref T, name, box: string, n: int): int
{
	s := "<div dir=rtl style='white-space: nowrap'>";
	if(name == "bidistrict.html")
		s = "<!DOCTYPE html>" + s;
	for(i := 0; i < n; i++)
		s += box;
	writefile(t, name, s + "</div>");
	t0 := sys->millisec();
	renderclean(t, name, 800, 600);
	ms := sys->millisec() - t0;
	t.log(sys->sprint("%s %d ms", name, ms));
	return ms;
}

# A table of 3000 rows whose first cell is rowspan=0 colspan=1000,
# and a colspan of twenty digits: the cells were placed by a list of
# taken columns for every row a cell covered, each searched a column at
# a time (three million list cells, and the square of 1000 steps for
# each row; a fuzzed page's cloned rows filled the heap), and a long
# number wrapped an int.  The time is compared with that of a colspan of
# ten on the same machine, whatever its speed
testTableSpans(t: ref T)
{
	narrow := spans(t, 10);
	wide := spans(t, 1000);
	t.assert(wide < 3*narrow + 1000, sys->sprint("a table with a colspan of 1000 took %d ms, with one of 10 %d", wide, narrow));
}

# the time to show the table with a first cell n columns wide
spans(t: ref T, n: int): int
{
	s := sys->sprint("<table><tr><td rowspan=0 colspan=%d>a<td colspan=99999999999999999999>b", n);
	for(i := 1; i < 3000; i++)
		s += "<tr><td>c";
	name := sys->sprint("spans%d.html", n);
	writefile(t, name, s + "</table>");
	t0 := sys->millisec();
	renderclean(t, name, 800, 600);
	ms := sys->millisec() - t0;
	t.log(sys->sprint("%s %d ms", name, ms));
	return ms;
}

testBorderGradient(t: ref T)
{
	s := "<style>li { padding: 1000px; border: 10px solid; border-image: linear-gradient(red, blue) 100 stretch }</style><ol>";
	for(i := 0; i < 12; i++)
		s += "<li>x";
	writefile(t, "bordergrad.html", s + "</ol>");
	# painted as a session does, again and again (each paint made the
	# whole of each box's gradient, 6 million pixels a box)
	t0 := sys->millisec();
	for(i = 0; i < 10; i++)
		renderclean(t, "bordergrad.html", 800, 8000);
	ms := sys->millisec() - t0;
	t.log(sys->sprint("bordergrad.html %d ms", ms));
	t.assert(ms < 8000, sys->sprint("ten paints of large boxes with a gradient border image took %d ms", ms));
}

# Border images on edges millions of pixels long, stretched, repeated,
# rounded and spaced, the middle filled: each part's tiles were listed
# from the first and each scaled whole, column by column, so one paint
# of the stretched edge drew millions of columns and a repeated one
# listed a tile for every 80 pixels of it (page-fuzz 808833); only
# what meets the window is made now; and a gradient's image for a box
# 30 million pixels wide was a million pixels made in Limbo, for each
# box at each paint (now no more than 8192 along a side, kept)
testBorderImageHuge(t: ref T)
{
	fd := sys->open("/tests/imgload/rb.png", Sys->OREAD);
	if(fd == nil)
		t.skip(sys->sprint("no picture: %r"));
	b := array[65536] of byte;
	n := sys->read(fd, b, len b);
	if(n <= 0)
		t.skip(sys->sprint("no picture: %r"));
	writebytes(t, "bi.png", b[0:n]);
	s := "<style>div { width: 150000px; height: 150000px; border: 40px solid; margin: 4px }</style>";
	for(i := 0; i < 8; i++)
		s += "<p style='width: 30000000px; height: 0; border: 10px solid; border-image: repeating-radial-gradient(red 10px, blue 20px) 95 stretch'></p>";
	for(l := "stretch" :: "repeat" :: "round" :: "space" :: "repeat stretch" :: nil; l != nil; l = tl l)
		s += "<div style='border-image: url(bi.png) 30% fill " + hd l + "'></div>";
	s += "<div style='width: 10px; height: 10px; border: 10px solid; border-left-width: 99999999999999px; border-image: linear-gradient(red, blue) 30% stretch'></div>";
	s += "<div style='width: 10px; height: 10px; border: 10px solid; border-top-width: 20000000px; border-image: url(bi.png) 1 fill round'></div>";
	writefile(t, "borderimg.html", s);
	t0 := sys->millisec();
	for(i = 0; i < 3; i++)
		renderclean(t, "borderimg.html", 800, 600);
	ms := sys->millisec() - t0;
	t.log(sys->sprint("borderimg.html %d ms", ms));
	t.assert(ms < 6000, sys->sprint("three paints of huge boxes with a border image took %d ms", ms));
}

# lengths in an image's EXIF that are not lengths: a PNG eXIf chunk of
# nearly 2^31 bytes (i+8+l wrapped and passed the bound), a JPEG APP1
# Exif segment shorter than its own header, an IFD at nearly 2^31; each
# picture made, with no exception (the image Prog died of "array bounds
# error", page-fuzz 353338)
testExifLengths(t: ref T)
{
	png := array[] of {
		byte 16r89, byte 'P', byte 'N', byte 'G', byte 16r0D, byte 16r0A, byte 16r1A, byte 16r0A,
		byte 16r7F, byte 16rFF, byte 16rFF, byte 16rF8, byte 'e', byte 'X', byte 'I', byte 'f',
		byte 0, byte 0, byte 0, byte 0, byte 0, byte 0, byte 0, byte 0,
	};
	jpg := array[] of {
		byte 16rFF, byte 16rD8, byte 16rFF, byte 16rE1, byte 0, byte 2, byte 'E', byte 'x',
		byte 'i', byte 'f', byte 0, byte 0, byte 'M', byte 'M', byte 0, byte 42,
		byte 0, byte 0, byte 0, byte 8, byte 16rFF, byte 16rD9,
	};
	ifd := array[] of {
		byte 16rFF, byte 16rD8, byte 16rFF, byte 16rE1, byte 0, byte 16, byte 'E', byte 'x',
		byte 'i', byte 'f', byte 0, byte 0, byte 'I', byte 'I', byte 42, byte 0,
		byte 16rFF, byte 16rFF, byte 16rFF, byte 16r7F, byte 0, byte 0, byte 16rFF, byte 16rD9,
	};
	for(l := ("png", png, "image/png") :: ("jpg", jpg, "image/jpeg") :: ("ifd", ifd, "image/jpeg") :: nil; l != nil; l = tl l) {
		(name, b, ct) := hd l;
		{
			page->picture("file:///" + name, b, ct, nil);
		} exception e {
		"*" =>
			t.error(name + ": raised " + e);
		}
	}
}

# Frames 4000 by 3000 whose roots have radial gradients: each of their
# 12 million pixels was worked out in Limbo at every paint of the frame
# (an 8106 by 5961 one took 25 s a paint, page-fuzz 824384); made now
# at no more than a million pixels and stretched, and kept by what they
# are made of
testBigGradient(t: ref T)
{
	large := gradframes(t, "biggrad", 4000, 3000);
	small := gradframes(t, "smallgrad", 1000, 1000);
	t.assert(large < 5*small + 1000, sys->sprint("frames with large gradients took %d ms, with small ones %d", large, small));
}

# the time to show four frames of w by h, each with a gradient of its own
gradframes(t: ref T, name: string, w, h: int): int
{
	s := "";
	cols := array[] of {"orange", "red", "blue", "green"};
	for(i := 0; i < len cols; i++) {
		f := sys->sprint("%sframe%d.html", name, i);
		writefile(t, f, "<style>html { height: 100%; background: radial-gradient(circle at 0 0, black 0, " + cols[i] + " 200%) }</style>x");
		s += sys->sprint("<iframe style='width: %dpx; height: %dpx; border: 0' src='%s'></iframe>", w, h, f);
	}
	writefile(t, name + ".html", s);
	t0 := sys->millisec();
	renderclean(t, name + ".html", 800, 600);
	ms := sys->millisec() - t0;
	t.log(sys->sprint("%s.html %d ms", name, ms));
	return ms;
}

# Positioned boxes nested 40 deep, each with a sibling, and inline-blocks
# in spans 40 deep: an absolutely positioned box is in its parent's kids
# and its containing block's pos list, and page(2)'s walks of the boxes
# (inline SVG, frames, container sizes) took both, twice the boxes at
# each level, 2^40 visits (page-fuzz 822900); opened, painted, its
# text and links read, in time
testNestedPositioned(t: ref T)
{
	s := "";
	for(i := 0; i < 40; i++)
		s += "<div style='position: absolute; left: 1px'><b>x</b>";
	for(i = 0; i < 40; i++)
		s += "</div>";
	writefile(t, "nestabs.html", s);
	s = "";
	for(i = 0; i < 40; i++)
		s += "<span>a <span style='display: inline-block'>b ";
	for(i = 0; i < 40; i++)
		s += "</span></span>";
	writefile(t, "nestinl.html", s);
	for(l := "nestabs.html" :: "nestinl.html" :: nil; l != nil; l = tl l) {
		t0 := sys->millisec();
		renderclean(t, hd l, 800, 600);
		ms := sys->millisec() - t0;
		t.log(sys->sprint("%s %d ms", hd l, ms));
		t.assert(ms < 3000, sys->sprint("%s took %d ms", hd l, ms));
	}
}

# :has() whose argument is a sibling or a child: a later sibling's whole
# subtree was searched for each, and the relation walked back from each
# candidate, for every element the cascade asked about, the square of
# the siblings at least: a fuzzed page of a few thousand never finished
# styling (page-fuzz 825012).  The subject of `+ p`, `~ p` and `> img`
# is now looked for among the siblings or children alone.
testHasSiblings(t: ref T)
{
	few := siblings(t, 1000);
	many := siblings(t, 3000);
	t.assert(many < 5*few + 500, sys->sprint("3000 pairs of siblings took %d ms, 1000 took %d", many, few));
}

# the time to show n pairs of siblings that :has() is asked about
siblings(t: ref T, n: int): int
{
	s := "<style>p:has(+ p) { color: red } p:has(~ i) { color: blue } div:has(> img) { color: green } div:has(+ div p) { color: gray }</style>";
	for(i := 0; i < n; i++)
		s += "<p>x</p><div><b>y</b></div>";
	s += "<i>z</i>";
	name := sys->sprint("hassib%d.html", n);
	writefile(t, name, s);
	t0 := sys->millisec();
	renderclean(t, name, 800, 600);
	ms := sys->millisec() - t0;
	t.log(sys->sprint("%s %d ms", name, ms));
	return ms;
}

# CSS functions with nothing in them, a blank, or commas alone: "rgb( )"
# had its first word asked for and has none ("array bounds error" in the
# style pass, page-fuzz)
testEmptyFunctions(t: ref T)
{
	fns := array[] of {"rgb", "rgba", "hsl", "hsla", "hwb", "lab", "lch", "oklab", "oklch", "color", "color-mix", "light-dark", "contrast-color",
		"var", "calc", "min", "max", "clamp", "round", "mod", "rem", "sin", "atan2", "pow", "hypot", "abs", "sign", "env", "attr", "if",
		"url", "image-set", "image", "cross-fade", "element", "linear-gradient", "radial-gradient", "conic-gradient", "repeating-linear-gradient",
		"counter", "counters", "string", "leader", "symbols", "repeat", "minmax", "fit-content", "anchor", "anchor-size", "calc-size",
		"circle", "ellipse", "polygon", "inset", "rect", "xywh", "path", "shape", "ray", "blur", "drop-shadow", "opacity",
		"matrix", "matrix3d", "translate", "rotate", "rotate3d", "scale", "skew", "perspective", "cubic-bezier", "steps", "linear", "format", "local"};
	props := array[] of {"color", "background", "background-image", "border", "border-image", "width", "margin", "content", "grid-template-columns", "grid",
		"clip-path", "shape-outside", "filter", "transform", "box-shadow", "font", "flex", "list-style", "quotes", "counter-reset", "mask", "offset-path",
		"transition", "animation", "top", "text-shadow", "outline", "columns", "aspect-ratio", "font-feature-settings", "--x"};
	inside := array[] of {"", " ", ",", " , ", "from", "/", "()"};
	s := "<style>";
	for(i := 0; i < len fns; i++)
		for(j := 0; j < len props; j++)
			for(k := 0; k < len inside; k++)
				s += ".e { " + props[j] + ": " + fns[i] + "(" + inside[k] + ") }\n";
	s += "</style><div class=e style='position: absolute; float: left'>x<p class=e>y</p></div>";
	writefile(t, "emptyfn.html", s);
	renderclean(t, "emptyfn.html", 400, 300);
	# and each the one that wins
	for(j = 0; j < len props; j++) {
		s = "";
		for(i = 0; i < len fns; i++)
			for(k = 0; k < 3; k++)
				s += "<i style='" + props[j] + ": " + fns[i] + "(" + inside[k] + ")'>x</i>";
		writefile(t, "emptyfn.html", s);
		renderclean(t, "emptyfn.html", 400, 300);
	}
}

# A vertical box far larger than the window, with a gradient of its own:
# all of it was painted and turned a pixel at a time in Limbo at each
# paint (page-fuzz 2200177, never done), and one past 2^29 pixels had an
# array of a negative size.  What shows of it is as it was
testTurnedHuge(t: ref T)
{
	writefile(t, "turned.html", "<body style='margin: 0'><div style='writing-mode: vertical-rl; width: 100px; height: 60px; background: linear-gradient(to right, rgb(255 0 0) 50%, rgb(0 0 255) 50%)'>a</div>"+
		"<div style='writing-mode: vertical-rl; width: 40000px; height: 30000px; background: linear-gradient(to right, rgb(0 128 0) 50px, rgb(255 0 0) 50px)'>"+
		"<p style='background: linear-gradient(red, blue)'>text <b>bold</b></p></div>");
	t0 := sys->millisec();
	(p, err) := page->open("file://" + DIR + "/turned.html", 200, 200);
	if(p == nil)
		t.fatal("turned.html: " + err);
	img := display.newimage(Rect((0, 0), (200, 200)), Draw->XRGB32, 0, Draw->White);
	for(i := 0; i < 5; i++)
		p.paint(img, Point(0, i * 4000));
	p.paint(img, Point(0, 0));
	p.close();
	ms := sys->millisec() - t0;
	t.log(sys->sprint("turned.html %d ms", ms));
	t.assert(ms < 5000, sys->sprint("six paints took %d ms", ms));
	t.assertseq(pixel(img, (20, 30)), "ff0000", "a vertical box's gradient: its left red");
	t.assertseq(pixel(img, (80, 50)), "0000ff", "a vertical box's gradient: its right blue");
	t.assertseq(pixel(img, (25, 150)), "008000", "the large box's left");
	t.assertseq(pixel(img, (75, 150)), "ff0000", "the large box's right");
}

# An image in a turned box: upright, clipped or not, and one 2400 pixels
# across painted in time (the whole of it was turned at every paint,
# whatever showed: page-fuzz 2500184)
testTurnedImage(t: ref T)
{
	q := "P3\n4 4\n255\n";
	for(y := 0; y < 4; y++)
		for(x := 0; x < 4; x++)
			case (y/2)*2 + x/2 {
			0 =>	q += "255 0 0\n";
			1 =>	q += "0 255 0\n";
			2 =>	q += "0 0 255\n";
			* =>	q += "0 0 0\n";
			}
	writefile(t, "q.ppm", q);
	for(wm := 0; wm < 2; wm++) {
		mode := "vertical-rl";
		if(wm)
			mode = "sideways-lr";
		writefile(t, "turnedimg.html", "<!DOCTYPE html><body style='margin: 0'><div style='writing-mode: " + mode + "; width: 100px; height: 60px'>"+
			"<img src=q.ppm style='width: 100px; height: 60px; display: block'></div>"+
			"<div style='writing-mode: " + mode + "; width: 2400px; height: 2400px'><img src=q.ppm style='width: 2400px; height: 2400px; display: block; image-rendering: pixelated'></div>");
		t0 := sys->millisec();
		(p, err) := page->open("file://" + DIR + "/turnedimg.html", 200, 200);
		if(p == nil)
			t.fatal("turnedimg.html: " + err);
		img := display.newimage(Rect((0, 0), (200, 200)), Draw->XRGB32, 0, Draw->White);
		for(i := 0; i < 5; i++)
			p.paint(img, Point(0, 1160 + i));
		if(wm == 0) {
			# across the large one's middle, at the view's 100th row
			t.assertseq(pixel(img, (50, 20)), "ff0000", mode + ": the large image above its middle");
			t.assertseq(pixel(img, (50, 180)), "0000ff", mode + ": the large image below its middle");
		}
		p.paint(img, Point(0, 0));
		p.close();
		ms := sys->millisec() - t0;
		t.log(sys->sprint("turnedimg.html, %s: %d ms", mode, ms));
		t.assert(ms < 8000, sys->sprint("%s: six paints took %d ms", mode, ms));
		got := pixel(img, (20, 12)) + " " + pixel(img, (80, 12)) + " " + pixel(img, (20, 48)) + " " + pixel(img, (80, 48));
		want := "ff0000 00ff00 0000ff 000000";
		if(wm)
			want = got;	# (sideways: which way up is the reftests')
		t.assertseq(got, want, mode + ": the image's quarters");
	}
}

# Local files that are not pages: a TrueType font in a frame, and opened
# itself.  A file: URL of a name Charon did not know was typed text/html,
# so the font's 380K were parsed and laid out as text (15 s and 170MB in
# a frame, 29 s and 270MB opened; page-fuzz 800766).  Now the frame
# shows nothing and opening the font is refused as webfs refuses a type
# Charon does not show; a binary file of no known name is refused too,
# and text of no known name is still a page.
testFileNotPage(t: ref T)
{
	fd := sys->open("/fonts/ttf/dejavu/DejaVuSerif.ttf", Sys->OREAD);
	if(fd == nil)
		t.skip(sys->sprint("no font to load: %r"));
	font := array[0] of byte;
	buf := array[65536] of byte;
	while((n := sys->read(fd, buf, len buf)) > 0) {
		nb := array[len font + n] of byte;
		nb[0:] = font;
		nb[len font:] = buf[0:n];
		font = nb;
	}
	writebytes(t, "f0.ttf", font);
	writebytes(t, "blob", font);
	writefile(t, "notes", "<p>text with no known name</p>");
	writefile(t, "ttfframe.html", "<iframe width=600 height=400 src='f0.ttf'></iframe><iframe src='blob'></iframe>");
	t0 := sys->millisec();
	renderclean(t, "ttfframe.html", 800, 600);
	ms := sys->millisec() - t0;
	t.log(sys->sprint("ttfframe.html %d ms", ms));
	t.assert(ms < 3000, sys->sprint("a page framing a font took %d ms", ms));
	for(l := ("f0.ttf", "font/ttf") :: ("blob", "application/octet-stream") :: nil; l != nil; l = tl l) {
		(name, ct) := hd l;
		(p, err) := page->open("file://" + DIR + "/" + name, 800, 600);
		if(p != nil) {
			t.error(name + " opened as a page");
			p.close();
		} else
			t.assert(contains(err, ct + ", which Charon does not show"), name + ": " + err);
	}
	(p, err) := page->open("file://" + DIR + "/notes", 800, 600);
	if(p == nil)
		t.error("text of no known name refused: " + err);
	else
		p.close();
}

contains(s, w: string): int
{
	for(i := 0; i + len w <= len s; i++)
		if(s[i:i+len w] == w)
			return 1;
	return 0;
}

testCharsetPages(t: ref T)
{
	junk := array[] of {
		byte 16rF0, byte 16rFF, byte 16rF2, byte 16r88, byte 16rFD, byte 16rC3, byte 16rFD, byte 16rFB,
		byte 16rD5, byte 16rFD, byte 16r9B, byte 16rF4, byte 16rFE, byte 16rFE, byte 16rA1, byte 16r41,
	};
	for(l := "gb2312" :: "euc-jp" :: nil; l != nil; l = tl l) {
		head := array of byte ("<meta charset=" + hd l + "><p>");
		b := array[len head + len junk] of byte;
		b[0:] = head;
		b[len head:] = junk;
		writebytes(t, hd l + ".html", b);
		render(t, hd l + ".html", 400, 300);
	}
}

decode(t: ref T, cs: string, b: array of byte): string
{
	(btos, err) := convcs->getbtos(cs);
	if(err != nil)
		t.fatal(cs + ": " + err);
	(nil, s, nil) := btos->btos(Convcs->Startstate, b, -1);
	return s;
}

# The decoders themselves: text decodes as before, and every lead byte
# with every trail byte, and three-byte runs, give a string and raise
# nothing (GB 2312 raised for lead or trail bytes past F7 and FE;
# EUC-JP for a trail byte below A1, or a lead byte of F5)
testDecoders(t: ref T)
{
	if(convcs == nil)
		t.skip("no convcs");
	t.assertseq(decode(t, "gb2312", array[] of {byte 16rD6, byte 16rD0, byte 16rCE, byte 16rC4}), "中文", "GB 2312 text");
	t.assertseq(decode(t, "euc-jp", array[] of {byte 16rC6, byte 16rFC, byte 16rCB, byte 16rDC}), "日本", "EUC-JP text");
	t.assertseq(decode(t, "euc-jp", array[] of {byte 16rC6, byte 'a', byte 'b'}), "�ab", "EUC-JP: a trail byte that cannot be one read again");
	for(l := "gb2312" :: "euc-jp" :: "big5" :: "cp932" :: nil; l != nil; l = tl l) {
		(btos, err) := convcs->getbtos(hd l);
		if(err != nil) {
			t.log(hd l + ": " + err);
			continue;
		}
		raised := 0;
		b := array[3] of byte;
		for(i := 16r80; i < 16r100; i++)
			for(j := 0; j < 16r100; j++) {
				b[0] = byte i;
				b[1] = byte j;
				b[2] = byte (i ^ j);
				{
					btos->btos(Convcs->Startstate, b[0:2], -1);
					btos->btos(Convcs->Startstate, b, -1);
				} exception e {
				"*" =>
					if(raised++ == 0)
						t.error(sys->sprint("%s: %.2ux %.2ux: %s", hd l, i, j, e));
				}
			}
		t.asserteq(raised, 0, hd l + ": byte pairs that raised");
	}
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	draw = load Draw Draw->PATH;
	testing = load Testing Testing->PATH;
	testing->init();
	testing->own();	# page's helpers are killed at the end (reap)
	for(a := args; a != nil; a = tl a)
		if(hd a == "-v")
			testing->verbose(1);
	page = load Page Page->PATH;
	if(page == nil) {
		sys->fprint(sys->fildes(2), "cannot load %s: %r\n", Page->PATH);
		raise "fail:load";
	}
	display = Display.allocate(nil);
	if((err := page->init(display)) != nil) {
		sys->fprint(sys->fildes(2), "page: %s\n", err);
		raise "fail:init";
	}
	convcs = load Convcs Convcs->PATH;
	if(convcs != nil && convcs->init(nil) != nil)
		convcs = nil;
	sys->create(DIR, Sys->OREAD, Sys->DMDIR|8r755);
	run("SvgPathPercent", testSvgPathPercent);
	run("SvgRotateHuge", testSvgRotateHuge);
	run("ImportCycle", testImportCycle);
	run("FontSizeHuge", testFontSizeHuge);
	run("HugeRoundedBox", testHugeRoundedBox);
	run("SubgridOverflow", testSubgridOverflow);
	run("GradientSpan", testGradientSpan);
	run("TileFarOff", testTileFarOff);
	run("WarpNested", testWarpNested);
	run("WarpUpscale", testWarpUpscale);
	run("SvgArcNaN", testSvgArcNaN);
	run("LongWordBreak", testLongWordBreak);
	run("NarrowJoined", testNarrowJoined);
	run("BidiLongLine", testBidiLongLine);
	run("TableSpans", testTableSpans);
	run("BorderGradient", testBorderGradient);
	run("BorderImageHuge", testBorderImageHuge);
	run("ExifLengths", testExifLengths);
	run("BigGradient", testBigGradient);
	run("NestedPositioned", testNestedPositioned);
	run("HasSiblings", testHasSiblings);
	run("EmptyFunctions", testEmptyFunctions);
	run("SvgHuge", testSvgHuge);
	run("TurnedHuge", testTurnedHuge);
	run("TurnedImage", testTurnedImage);
	run("PicturesGivenBack", testPicturesGivenBack);
	run("FileNotPage", testFileNotPage);
	run("CharsetPages", testCharsetPages);
	run("Decoders", testDecoders);
	testing->reap();
	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
