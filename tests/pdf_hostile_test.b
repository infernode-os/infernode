implement PdfHostileTest;

#
# pdf(2) on small documents that ask for more than they are, or say what
# no document does.  Found by tools/cmdfuzz and by reading what it led
# to: a form that draws itself, a soft mask made by itself, forms each
# drawing the next ten times, page and name trees that hold themselves
# (each doubled its work at every level, and the mask's had no end);
# a CID font's widths by a negative or huge CID or none; a stream's
# length that wrapped; a colour table whose last index is negative.
# And images of less than 8 bits a sample, whose rows were not begun on
# a byte, and stencils, which were drawn as black boxes.
#

include "sys.m";
	sys: Sys;
include "draw.m";
	draw: Draw;
	Display, Image, Rect, Point: import draw;
include "testing.m";
	testing: Testing;
	T: import testing;
include "pdf.m";
	pdf: PDF;
	Doc: import pdf;

PdfHostileTest: module
{
	init:	fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/pdf_hostile_test.b";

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

# a document of these objects, from 1; the first its catalog
document(o: array of string): array of byte
{
	s := "%PDF-1.7\n";
	x := sys->sprint("xref\n0 %d\n0000000000 65535 f \n", len o + 1);
	for(i := 0; i < len o; i++){
		x += sys->sprint("%.10d 00000 n \n", len s);
		s += sys->sprint("%d 0 obj\n", i+1) + o[i] + "\nendobj\n";
	}
	n := len s;
	s += x + sys->sprint("trailer\n<</Size %d/Root 1 0 R>>\nstartxref\n%d\n%%%%EOF\n", len o + 1, n);
	b := array[len s] of byte;	# a byte a character
	for(i = 0; i < len s; i++)
		b[i] = byte s[i];
	return b;
}

CATALOG: con "<</Type/Catalog/Pages 2 0 R>>";
PAGES: con "<</Type/Pages/Count 1/Kids[3 0 R]>>";

stream(dict, data: string): string
{
	return sys->sprint("<<%s/Length %d>>stream\n", dict, len data) + data + "\nendstream";
}

page(resources: string): string
{
	return "<</Type/Page/Parent 2 0 R/MediaBox[0 0 100 100]/Contents 4 0 R/Resources<<" + resources + ">>>>";
}

Got: adt
{
	n:	int;	# pages
	img:	ref Image;	# the first, a pixel a point
	err:	string;
	links:	int;
};

# opened, the first page drawn and its links read, within some seconds
draws(t: ref T, what: string, o: array of string): ref Got
{
	c := chan[1] of ref Got;
	pid := chan of int;
	spawn drawer(document(o), c, pid);
	p := <-pid;
	tick := chan[1] of int;
	spawn timer(tick, 20000);
	alt{
	g := <-c =>
		if(g.err != nil)
			t.error(what + ": " + g.err);
		return g;
	<-tick =>
		fd := sys->open("/prog/" + string p + "/ctl", Sys->OWRITE);
		if(fd != nil)
			sys->fprint(fd, "kill");
		t.error(what + ": not done in 20 s");
	}
	return ref Got(0, nil, "late", 0);
}

drawer(b: array of byte, c: chan of ref Got, pid: chan of int)
{
	pid <-= sys->pctl(0, nil);
	g := ref Got(0, nil, nil, 0);
	{
		(d, err) := pdf->open(b, "");
		if(d == nil)
			g.err = "open: " + err;
		else{
			g.n = d.pagecount();
			(g.img, g.err) = d.renderpage(1, 72);
			for(l := d.links(1); l != nil; l = tl l)
				g.links++;
			d.extractall();
			d.close();
		}
	} exception e {
	"*" =>
		g.err = "exception: " + e;
	}
	c <-= g;
}

timer(c: chan of int, ms: int)
{
	sys->sleep(ms);
	c <-= 1;
}

# the pixel at x, y from the page's top left: 16rRRGGBB
at(im: ref Image, x, y: int): int
{
	b := array[4] of byte;
	x1 := display.newimage(Rect((0,0),(1,1)), Draw->XRGB32, 0, Draw->White);
	x1.draw(x1.r, im, nil, im.r.min.add((x, y)));
	x1.readpixels(x1.r, b);
	return int b[2]<<16 | int b[1]<<8 | int b[0];
}

pixel(t: ref T, g: ref Got, x, y, want: int, what: string)
{
	if(g.img == nil)
		return;
	v := at(g.img, x, y);
	t.assertseq(sys->sprint("%.6ux", v), sys->sprint("%.6ux", want), what);
}

testForms(t: ref T)
{
	box := "1 0 0 rg 20 20 60 60 re f ";
	g := draws(t, "a form that draws itself", array[] of {
		CATALOG, PAGES, page("/XObject<</X 5 0 R>>"), stream("", "/X Do"),
		stream("/Type/XObject/Subtype/Form/BBox[0 0 100 100]/Resources<</XObject<</X 5 0 R>>>>",
			box + "/X Do /X Do /X Do /X Do /X Do /X Do"),
	});
	pixel(t, g, 50, 50, 16rFF0000, "it is drawn, once");
	g = draws(t, "two that draw each other", array[] of {
		CATALOG, PAGES, page("/XObject<</X 5 0 R>>"), stream("", "/X Do"),
		stream("/Type/XObject/Subtype/Form/BBox[0 0 100 100]/Group<</S/Transparency>>/Resources<</XObject<</Y 6 0 R>>>>",
			"/Y Do /Y Do /Y Do /Y Do /Y Do"),
		stream("/Type/XObject/Subtype/Form/BBox[0 0 100 100]/Group<</S/Transparency>>/Resources<</XObject<</X 5 0 R>>>>",
			box + "/X Do /X Do /X Do /X Do /X Do"),
	});
	pixel(t, g, 50, 50, 16rFF0000, "the second is drawn");
	# a form used twice, one inside another, is no cycle
	g = draws(t, "a form drawn by two others", array[] of {
		CATALOG, PAGES, page("/XObject<</X 5 0 R/Y 6 0 R>>"), stream("", "/X Do /Y Do"),
		stream("/Type/XObject/Subtype/Form/BBox[0 0 100 100]/Resources<</XObject<</Z 7 0 R>>>>", "/Z Do q 1 0 0 1 0 50 cm /Z Do Q"),
		stream("/Type/XObject/Subtype/Form/BBox[0 0 100 100]/Resources<</XObject<</Z 7 0 R>>>>", "q 1 0 0 1 50 0 cm /Z Do Q"),
		stream("/Type/XObject/Subtype/Form/BBox[0 0 100 100]", "0 0 1 rg 10 10 20 20 re f"),
	});
	pixel(t, g, 20, 80, 16r0000FF, "drawn by the first");
	pixel(t, g, 20, 30, 16r0000FF, "twice");
	pixel(t, g, 70, 80, 16r0000FF, "and by the second");
}

testChain(t: ref T)
{
	o := array[15] of string;
	o[0] = CATALOG;
	o[1] = PAGES;
	o[2] = page("/XObject<</X 5 0 R>>");
	o[3] = stream("", "/X Do 0 1 0 rg 0 0 30 30 re f");
	twenty := "";
	for(i := 0; i < 20; i++)
		twenty += "/X Do ";
	for(i = 4; i < 14; i++)
		o[i] = stream(sys->sprint("/Type/XObject/Subtype/Form/BBox[0 0 100 100]/Resources<</XObject<</X %d 0 R>>>>", i+2), twenty);
	o[14] = stream("/Type/XObject/Subtype/Form/BBox[0 0 100 100]", "0 0 1 1 re f");
	g := draws(t, "ten forms, each drawing the next twenty times", o);
	pixel(t, g, 10, 90, 16r00FF00, "what the page draws after them is there");
}

testMask(t: ref T)
{
	g := draws(t, "a soft mask made by itself", array[] of {
		CATALOG, PAGES, page("/ExtGState<</G 5 0 R>>"), stream("", "/G gs 1 0 0 rg 0 0 100 100 re f"),
		"<</SMask<</S/Luminosity/G 6 0 R>>>>",
		stream("/Type/XObject/Subtype/Form/BBox[0 0 100 100]/Group<</S/Transparency/CS/DeviceGray>>/Resources<</ExtGState<</G 5 0 R>>>>",
			"/G gs 1 g 0 0 100 100 re f"),
	});
	t.assert(g.img != nil, "the page is drawn");
}

testTrees(t: ref T)
{
	g := draws(t, "a page tree that holds itself", array[] of {
		CATALOG, "<</Type/Pages/Count 1/Kids[2 0 R 2 0 R 3 0 R 2 0 R]>>",
		page(""), stream("", "1 0 0 rg 0 0 100 100 re f"),
	});
	t.asserteq(g.n, 1, "its one page counted once");
	pixel(t, g, 50, 50, 16rFF0000, "and drawn");
	draws(t, "a name tree that holds itself", array[] of {
		"<</Type/Catalog/Pages 2 0 R/Names<</Dests 5 0 R>>>>", PAGES,
		"<</Type/Page/Parent 2 0 R/MediaBox[0 0 100 100]/Contents 4 0 R/Annots[<</Subtype/Link/Rect[0 0 9 9]/Dest(nowhere)>>]>>",
		stream("", "0 0 1 1 re f"),
		"<</Kids[5 0 R 5 0 R 5 0 R 5 0 R]>>",
	});
}

testWidths(t: ref T)
{
	w := array[] of {
		"[1 0 R]",
		"[null 5 6]",
		"[1 null 6]",
		"[99 0 R 99 0 R 99 0 R]",
		"[-5 [1 2 3]]",
		"[-9 -3 500]",
		"[2147483647 [1 2 3]]",
		"[0 2147483647 500]",
		"[2147483646 2147483647 500]",
		"[1 [99 0 R null (x)]]",
		"[1 2 99 0 R]",
		"[1 2",
	};
	for(i := 0; i < len w; i++){
		g := draws(t, "W " + w[i], array[] of {
			CATALOG, PAGES, page("/Font<</F 5 0 R>>"),
			stream("", "BT /F 12 Tf 10 10 Td <00010002> Tj ET 1 0 0 rg 50 50 50 50 re f"),
			"<</Type/Font/Subtype/Type0/BaseFont/X/Encoding/Identity-H/DescendantFonts[<</Type/Font/Subtype/CIDFontType2/BaseFont/X/W" + w[i] + ">>]>>",
		});
		pixel(t, g, 75, 25, 16rFF0000, "what follows the text is drawn, W " + w[i]);
	}
}

testLength(t: ref T)
{
	draws(t, "a stream longer than an int less its place", array[] of {
		CATALOG, PAGES, page(""),
		"<</Length 2147483647>>stream\n1 0 0 rg 0 0 100 100 re f\nendstream",
	});
}

# drawn over the whole page, its data in hex
image(dict, data: string): array of string
{
	return array[] of {
		CATALOG, PAGES, page("/XObject<</I 5 0 R>>"),
		stream("", "0 0 1 rg 100 0 0 100 0 0 cm /I Do"),
		stream("/Type/XObject/Subtype/Image/Filter/ASCIIHexDecode" + dict, data + ">"),
	};
}

testImages(t: ref T)
{
	# two rows of two pixels, of 1 bit: each row a byte
	g := draws(t, "grey of 1 bit", image("/Width 2/Height 2/BitsPerComponent 1/ColorSpace/DeviceGray", "4080"));
	pixel(t, g, 25, 25, 16r000000, "1 bit: the first row's first");
	pixel(t, g, 75, 25, 16rFFFFFF, "its second");
	pixel(t, g, 25, 75, 16rFFFFFF, "the second row's first");
	pixel(t, g, 75, 75, 16r000000, "its second");
	g = draws(t, "RGB of 4 bits", image("/Width 1/Height 2/BitsPerComponent 4/ColorSpace/DeviceRGB", "F0000F00"));
	pixel(t, g, 50, 25, 16rFF0000, "4 bits: red");
	pixel(t, g, 50, 75, 16r00FF00, "4 bits: green");
	# colours by index: 0 red, 1 green
	table := "<FF000000FF00>";
	g = draws(t, "an index of 2 bits", image("/Width 2/Height 2/BitsPerComponent 2/ColorSpace[/Indexed/DeviceRGB 1 " + table + "]", "1040"));
	pixel(t, g, 25, 25, 16rFF0000, "2 bits: red");
	pixel(t, g, 75, 25, 16r00FF00, "green");
	pixel(t, g, 25, 75, 16r00FF00, "the second row from its own byte: green");
	pixel(t, g, 75, 75, 16rFF0000, "red");
	draws(t, "a colour table whose last index is -1", image("/Width 2/Height 2/BitsPerComponent 8/ColorSpace[/Indexed/DeviceRGB -1 " + table + "]", "00010100"));
	# a stencil: the fill colour, blue, where a bit is 0
	g = draws(t, "a stencil", image("/Width 2/Height 2/ImageMask true", "4080"));
	pixel(t, g, 25, 25, 16r0000FF, "a stencil: painted where 0");
	pixel(t, g, 75, 25, 16rFFFFFF, "not where 1");
	g = draws(t, "a stencil the other way", image("/Width 2/Height 2/ImageMask true/BitsPerComponent 1/Decode[1 0]", "4080"));
	pixel(t, g, 25, 25, 16rFFFFFF, "Decode [1 0]: not where 0");
	pixel(t, g, 75, 25, 16r0000FF, "painted where 1");
	# sizes that are no image's, and no exception
	draws(t, "parts without number", image("/Width 3/Height 3/BitsPerComponent 2147483647/ColorSpace/DeviceGray", "616263"));
	draws(t, "a mask whose size wraps to nothing", array[] of {
		CATALOG, PAGES, page("/XObject<</I 5 0 R>>"), stream("", "100 0 0 100 0 0 cm /I Do"),
		stream("/Type/XObject/Subtype/Image/Width 1/Height 1/BitsPerComponent 8/ColorSpace/DeviceGray/SMask 6 0 R", "a"),
		stream("/Type/XObject/Subtype/Image/Width 65536/Height 65536/BitsPerComponent 8/ColorSpace/DeviceGray", "a"),
	});
}

testDeep(t: ref T)
{
	open := "[";
	shut := "]";
	for(i := 0; i < 16; i++){
		open += open;
		shut += shut;
	}
	draws(t, "arrays 65536 deep", array[] of {
		CATALOG, PAGES, "<</Type/Page/Parent 2 0 R/MediaBox[0 0 100 100]/Contents 4 0 R/X " + open + shut + ">>",
		stream("", "0 0 1 1 re f"),
	});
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
	if(display == nil){
		sys->print("SKIP: no display: %r\n");
		return;
	}
	pdf = load PDF PDF->PATH;
	if(pdf == nil || (err := pdf->init(display)) != nil){
		sys->fprint(sys->fildes(2), "cannot load %s: %r %s\n", PDF->PATH, err);
		raise "fail:load";
	}
	run("Forms", testForms);
	run("Chain", testChain);
	run("Mask", testMask);
	run("Trees", testTrees);
	run("Widths", testWidths);
	run("Length", testLength);
	run("Images", testImages);
	run("Deep", testDeep);
	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
