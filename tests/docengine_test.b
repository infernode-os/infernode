implement DocengineTest;

#
# The document registry (docreg(2)) and engines (docengine(2)) on
# their own, as Xenith's document view uses them:
#
#	the kinds, by name and by the bytes a file begins with;
#	no engine loaded until a document of its kind is opened, and
#	then only that one;
#	each engine: sheets, their sizes, painting, text; a PDF painted
#	at twice the scale is twice the size; Markdown set again to a
#	new width, and its lines mapped to the document and back;
#	a PDF's ToUnicode mapping a code to several characters;
#	PDF documents each keep their own pages.
#
# Painting needs a draw device (the GUI emulator; SDL_VIDEODRIVER=dummy
# will do): without one the engine tests skip.
#

include "sys.m";
	sys: Sys;

include "draw.m";
	draw: Draw;
	Display, Font, Image, Point, Rect: import draw;

include "docengine.m";
include "docreg.m";
	docreg: Docreg;
	Kind: import docreg;

include "rand.m";

include "testing.m";
	testing: Testing;
	T: import testing;

DocengineTest: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/docengine_test.b";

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

needdisplay(t: ref T)
{
	if(display == nil)
		t.skip("no /dev/draw");
}

readfile(path: string): array of byte
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return nil;
	b := array[0] of byte;
	buf := array[8192] of byte;
	while((n := sys->read(fd, buf, len buf)) > 0){
		c := array[len b + n] of byte;
		c[0:] = b;
		c[len b:] = buf[0:n];
		b = c;
	}
	return b;
}

contains(l: list of string, s: string): int
{
	for(; l != nil; l = tl l)
		if(hd l == s)
			return 1;
	return 0;
}

testKinds(t: ref T)
{
	k := docreg->kind("/a/b/Report.PDF", nil);
	t.assert(k != nil && k.name == "pdf", "a .PDF is a pdf, whatever its case");
	t.asserteq(k.class, Docreg->Binary, "a PDF is a binary document");
	k = docreg->kind("/a/notes.md", nil);
	t.assert(k != nil && k.name == "markdown" && k.class == Docreg->Source, "a .md is Markdown, a source document");
	k = docreg->kind("/a/flow.mmd", nil);
	t.assert(k != nil && k.name == "mermaid", "a .mmd is Mermaid");
	k = docreg->kind("/a/page.html", nil);
	t.assert(k != nil && k.name == "html", "a .html is HTML");
	k = docreg->kind("/a/data.TSV", nil);
	t.assert(k != nil && k.name == "table" && k.class == Docreg->Source, "a .tsv is a table, a source document");
	k = docreg->kind("/a/pic.webp", nil);
	t.assert(k != nil && k.name == "image", "a .webp is an image");
	k = docreg->kind("/a/report", array of byte "%PDF-1.4\n");
	t.assert(k != nil && k.name == "pdf", "a file beginning %PDF- is a PDF, whatever its name");
	png := array[] of {byte 16r89, byte 'P', byte 'N', byte 'G', byte 13, byte 10};
	k = docreg->kind("/a/noext", png);
	t.assert(k != nil && k.name == "image", "a file beginning \\x89PNG is an image");
	t.assert(docreg->kind("/a/prog.b", array of byte "implement X;") == nil, "a .b is not a document");
	t.assert(docreg->kind("/a/dir.d/plain", nil) == nil, "a dot in a directory is not an extension");
}

testLazy(t: ref T)
{
	t.assert(docreg->loaded() == nil, "no engine is loaded before a document is opened");
	needdisplay(t);
	(e, err) := docreg->engine(docreg->kindof("pdf"));
	if(e == nil)
		t.fatal(err);
	l := docreg->loaded();
	t.assert(contains(l, "/dis/xenith/doc/pdfdoc.dis"), "the PDF engine is loaded for a PDF");
	t.asserteq(len l, 1, "and no other");
	(e2, nil) := docreg->engine(docreg->kindof("pdf"));
	t.assert(e2 == e, "the same engine serves the next PDF");
}

openfile(t: ref T, kind, path: string, data: array of byte, st: ref Docengine->Style): (Docengine, int)
{
	(e, err) := docreg->engine(docreg->kindof(kind));
	if(e == nil)
		t.fatal(kind + ": " + err);
	h: int;
	(h, err) = e->open(data, path, st);
	if(h < 0)
		t.fatal(path + ": " + err);
	return (e, h);
}

painted(t: ref T, e: Docengine, h, n, scale: int, what: string): ref Image
{
	sz := e->sheetsize(h, n);
	if(e->scalable(h))
		sz = Point(sz.x * scale / 100, sz.y * scale / 100);
	im := display.newimage(Rect((0, 0), sz), Draw->RGB24, 0, Draw->Blue);
	if(im == nil)
		t.fatal("no image");
	if((err := e->paint(h, n, scale, im, im.r, Point(0, 0))) != nil)
		t.fatal(what + ": paint: " + err);
	return im;
}

# Some pixel of im is not blue (the image's fill): something was painted
someink(im: ref Image): int
{
	w := im.r.dx();
	buf := array[w * 3] of byte;
	for(y := 0; y < im.r.dy(); y += 7){
		im.readpixels(Rect((0, y), (w, y + 1)), buf);
		for(i := 0; i < len buf; i += 3)
			if(!(buf[i] == byte 255 && buf[i+1] == byte 0 && buf[i+2] == byte 0))
				return 1;
	}
	return 0;
}

testPdf(t: ref T)
{
	needdisplay(t);
	(e, h) := openfile(t, "pdf", "/tests/render/square.pdf", nil, nil);
	t.assert(e->nsheets(h) >= 1, "a PDF has its pages as sheets");
	sz := e->sheetsize(h, 0);
	t.assert(sz.x == 100 && sz.y == 100, sys->sprint("a page's size at scale 100 is its size in points, 100 (got %d %d)", sz.x, sz.y));
	t.asserteq(e->scalable(h), 1, "a PDF paints sharp at any scale");
	im := painted(t, e, h, 0, 100, "PDF at 100");
	t.assert(someink(im), "a page is painted");
	im2 := painted(t, e, h, 0, 200, "PDF at 200");
	t.asserteq(im2.r.dx(), 2 * im.r.dx(), "at scale 200 a page is twice as wide");
	# part of a page, from a point in it
	part := display.newimage(Rect((0, 0), (40, 40)), Draw->RGB24, 0, Draw->Blue);
	t.assertnil(e->paint(h, 0, 200, part, part.r, Point(sz.x/2, sz.y/2)), "part of a page is painted from a point in it");
	e->close(h);
	t.asserteq(e->nsheets(h), 0, "a closed document has no sheets");
}

testPdfWords(t: ref T)
{
	needdisplay(t);
	(e, h) := openfile(t, "pdf", "/lib/legal/calderalic.pdf", nil, nil);
	sz := e->sheetsize(h, 0);
	runs := e->runs(h, 0);
	t.assert(len runs > 50, sys->sprint("a page's words, where they are drawn (got %d)", len runs));
	found := 0;
	for(i := 0; i < len runs; i++){
		r := runs[i].r;
		if(r.min.x < 0 || r.min.y < 0 || r.max.x > sz.x + 2 || r.max.y > sz.y + 2 || r.dx() <= 0 || r.dy() <= 0){
			t.error(sys->sprint("word %q at %d %d %d %d: not on the page", runs[i].text, r.min.x, r.min.y, r.max.x, r.max.y));
			break;
		}
		if(runs[i].text == "West")
			found = i;
	}
	t.assert(found > 0, "the word West is one of them");
	if(found > 0){
		# the address line, 240 West Center Street, near the top left
		r := runs[found].r;
		t.assert(r.min.y < sz.y / 4 && r.min.x < sz.x / 2, sys->sprint("West is near the top left (at %d %d)", r.min.x, r.min.y));
		t.assert(runs[found-1].text == "240" && runs[found-1].r.max.x <= r.min.x + 2, "after 240, to its left");
	}
	e->close(h);
}

# A one-page PDF whose font's ToUnicode CMap maps codes to several
# characters (9.10.3), as LaTeX's and troff's ligatures are: one to
# <00660066> and one to <0066>; bfrange to several, by its last
# character; a surrogate pair; a bfrange of destinations
tounicodepdf(): array of byte
{
	cmap := "/CIDInit /ProcSet findresource begin 12 dict begin begincmap\n" +
		"1 begincodespacerange <00> <FF> endcodespacerange\n" +
		"4 beginbfchar\n<01> <00660066>\n<02> <0066>\n<03> <00660069>\n<06> <D835DC00>\nendbfchar\n" +
		"2 beginbfrange\n<04> <05> <00660069>\n<07> <08> [<0041> <00660066006C>]\nendbfrange\n" +
		"endcmap CMapName currentdict /CMap defineresource pop end end\n";
	content := "BT /F1 24 Tf 40 300 Td <01200220032004052006204E01200708> Tj ET\n";
	objs := array[] of {
		"<< /Type /Catalog /Pages 2 0 R >>",
		"<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
		"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 400 400] /Contents 4 0 R /Resources << /Font << /F1 5 0 R >> >> >>",
		sys->sprint("<< /Length %d >>\nstream\n%sendstream", len content, content),
		"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /ToUnicode 6 0 R >>",
		sys->sprint("<< /Length %d >>\nstream\n%sendstream", len cmap, cmap),
	};
	out := "%PDF-1.4\n";
	offs := array[len objs] of int;
	for(i := 0; i < len objs; i++){
		offs[i] = len out;
		out += sys->sprint("%d 0 obj\n%s\nendobj\n", i+1, objs[i]);
	}
	xref := len out;
	out += sys->sprint("xref\n0 %d\n0000000000 65535 f \n", len objs + 1);
	for(i = 0; i < len objs; i++)
		out += sys->sprint("%.10d 00000 n \n", offs[i]);
	out += sys->sprint("trailer\n<< /Size %d /Root 1 0 R >>\nstartxref\n%d\n%%%%EOF\n", len objs + 1, xref);
	return array of byte out;
}

# A page whose box is not at 0 0 (as Ghostscript and pdfTeX crop
# figures): [100 200 200 300], red, a black square in its top left
# corner, a word, a link; each where it is in the box, not 100 200 off
boxpdf(): array of byte
{
	content := "1 0 0 rg 100 200 100 100 re f 0 0 0 rg 100 280 20 20 re f BT /F1 12 Tf 130 250 Td (Hi) Tj ET\n";
	objs := array[] of {
		"<< /Type /Catalog /Pages 2 0 R >>",
		"<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
		"<< /Type /Page /Parent 2 0 R /MediaBox [100 200 200 300] /Contents 4 0 R /Resources << /Font << /F1 5 0 R >> >> /Annots [6 0 R] >>",
		sys->sprint("<< /Length %d >>\nstream\n%sendstream", len content, content),
		"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
		"<< /Type /Annot /Subtype /Link /Rect [150 220 190 240] /A << /S /URI /URI (http://example.com/) >> >>",
	};
	out := "%PDF-1.4\n";
	offs := array[len objs] of int;
	for(i := 0; i < len objs; i++){
		offs[i] = len out;
		out += sys->sprint("%d 0 obj\n%s\nendobj\n", i+1, objs[i]);
	}
	xref := len out;
	out += sys->sprint("xref\n0 %d\n0000000000 65535 f \n", len objs + 1);
	for(i = 0; i < len objs; i++)
		out += sys->sprint("%.10d 00000 n \n", offs[i]);
	out += sys->sprint("trailer\n<< /Size %d /Root 1 0 R >>\nstartxref\n%d\n%%%%EOF\n", len objs + 1, xref);
	return array of byte out;
}

testPdfBox(t: ref T)
{
	needdisplay(t);
	(e, h) := openfile(t, "pdf", "box.pdf", boxpdf(), nil);
	sz := e->sheetsize(h, 0);
	t.assert(sz.x == 100 && sz.y == 100, sys->sprint("the page its box's size (got %d %d)", sz.x, sz.y));
	im := painted(t, e, h, 0, 100, "a box at 100 200");
	px := array[3] of byte;
	at := array[] of {(5, 5, 0), (50, 50, 255), (95, 95, 255), (95, 5, 255)};
	for(i := 0; i < len at; i++){
		(x, y, red) := at[i];
		im.readpixels(Rect((x, y), (x + 1, y + 1)), px);
		t.assert(int px[0] == 0 && int px[1] == 0 && int px[2] == red,
			sys->sprint("at %d %d: %s (got %d %d %d)", x, y, (array[] of {"black", "red"})[red / 255], int px[2], int px[1], int px[0]));
	}
	l := e->links(h);
	t.asserteq(len l, 1, "its link");
	if(len l == 1){
		r := l[0].r;
		t.assert(r.min.x == 50 && r.min.y == 60 && r.max.x == 90 && r.max.y == 80,
			sys->sprint("the link where it is in the box (got %d %d %d %d)", r.min.x, r.min.y, r.max.x, r.max.y));
	}
	runs := e->runs(h, 0);
	t.asserteq(len runs, 1, "its word");
	if(len runs == 1){
		r := runs[0].r;
		t.assert(r.min.x >= 28 && r.min.x <= 32 && r.max.y >= 50 && r.max.y <= 56,
			sys->sprint("the word where it is in the box (got %d %d %d %d)", r.min.x, r.min.y, r.max.x, r.max.y));
	}
	e->close(h);
}

testPdfToUnicode(t: ref T)
{
	needdisplay(t);
	(e, h) := openfile(t, "pdf", "tounicode.pdf", tounicodepdf(), nil);
	runs := e->runs(h, 0);
	# MATHEMATICAL BOLD CAPITAL A, or U+FFFD where strings hold the BMP only
	bold := "";
	bold[0] = 16r1D400;
	if(bold[0] != 16r1D400)
		bold[0] = 16rFFFD;
	want := array[] of {"ff", "f", "fi", "fifj", bold, "Nff", "Affl"};
	t.asserteq(len runs, len want, "the page's words");
	for(i := 0; i < len runs && i < len want; i++)
		t.assertseq(runs[i].text, want[i], sys->sprint("word %d", i));
	e->close(h);
}

# tests/page/links.pdf: on page 1 (400x500), a link to a URI, one to
# page 2 by its destination, one by a named destination
testPdfLinks(t: ref T)
{
	needdisplay(t);
	(e, h) := openfile(t, "pdf", "/tests/page/links.pdf", nil, nil);
	l := e->links(h);
	t.asserteq(len l, 3, "the page's three links");
	if(len l == 3){
		t.assertseq(l[0].url, "http://example.com/", "a URI link goes to its URI");
		t.assertseq(l[1].url, "#page=2", "a destination goes to its page");
		t.assertseq(l[2].url, "#page=2", "a named destination, through the name tree, to its page");
		r := l[0].r;
		t.assert(r.min.x == 50 && r.min.y == 160 && r.max.x == 250 && r.max.y == 200,
			sys->sprint("a link's box from the page's top left, as drawn (got %d %d %d %d)", r.min.x, r.min.y, r.max.x, r.max.y));
		t.asserteq(l[1].sheet, 0, "on page 1");
	}
	t.assertseq(e->linkat(h, 0, Point(100, 180)), "http://example.com/", "the link at a point in it");
	t.assertseq(e->linkat(h, 0, Point(100, 280)), "#page=2", "the link to page 2 at a point in it");
	t.assertnil(e->linkat(h, 0, Point(300, 180)), "no link beside it");
	t.assertnil(e->linkat(h, 1, Point(100, 180)), "none on page 2");
	e->close(h);
	# a PDF with no links has none
	(e, h) = openfile(t, "pdf", "/tests/page/three.pdf", nil, nil);
	t.asserteq(len e->links(h), 0, "a PDF without links has none");
	e->close(h);
}

testPdfApart(t: ref T)
{
	needdisplay(t);
	(e, h1) := openfile(t, "pdf", "/tests/render/square.pdf", nil, nil);
	(nil, h2) := openfile(t, "pdf", "/tests/render/square.pdf", nil, nil);
	t.assert(h1 != h2, "two PDFs have two handles");
	e->close(h1);
	t.assert(e->nsheets(h2) >= 1, "closing one leaves the other");
	e->close(h2);
}

# Documents opened and closed on procs of their own at once, as each
# window's are: the engines' tables (pdf.b's, htmldoc's) were changed
# unlocked, and two opened at once took one slot (two windows sharing
# a document, the other lost) or one opened as another closed was lost
ATONCE: con 8;
testAtOnce(t: ref T)
{
	needdisplay(t);
	three := readfile("/tests/page/three.pdf");
	square := readfile("/tests/render/square.pdf");
	if(three == nil || square == nil)
		t.fatal(sys->sprint("fixtures: %r"));
	(pe, nil) := docreg->engine(docreg->kindof("pdf"));
	(he, nil) := docreg->engine(docreg->kindof("html"));
	if(pe == nil || he == nil)
		t.fatal("no engine");
	c := chan of string;
	for(i := 0; i < ATONCE; i++)
		spawn atonce(i, pe, he, three, square, c);
	for(i = 0; i < ATONCE; i++)
		if((err := <-c) != nil)
			t.error(err);
}

atonce(i: int, pe, he: Docengine, three, square: array of byte, c: chan of string)
{
	err: string;
	{
		err = atonce0(i, pe, he, three, square);
	} exception e {
	"*" =>
		err = "exception: " + e;
	}
	c <-= err;
}

atonce0(i: int, pe, he: Docengine, three, square: array of byte): string
{
	for(r := 0; r < 20; r++){
		# a PDF: its own pages, not another's
		(data, n) := (three, 3);
		if((i+r)&1)
			(data, n) = (square, 1);
		(h, err) := pe->open(data, "/x/doc.pdf", nil);
		if(h < 0)
			return "pdf: " + err;
		# HTML: its own text, kept while others are dropped
		word := sys->sprint("word%dx%d", i, r);
		hh: int;
		(hh, err) = he->open(array of byte ("<html><body><p>"+word+"</p></body></html>"), "/x/p.html", style(300));
		if(hh < 0)
			return "html: " + err;
		sys->sleep(0);
		if((m := pe->nsheets(h)) != n)
			return sys->sprint("proc %d: a PDF of %d pages has %d (another's)", i, n, m);
		if((txt := he->text(hh)) == nil || index(txt, word) < 0)
			return sys->sprint("proc %d: an HTML page lost its text (%q)", i, txt);
		pe->close(h);
		he->close(hh);
	}
	return nil;
}

index(s, t: string): int
{
	for(i := 0; i+len t <= len s; i++)
		if(s[i:i+len t] == t)
			return i;
	return -1;
}

testImage(t: ref T)
{
	needdisplay(t);
	(e, h) := openfile(t, "image", "/tests/imgload/rb.png", readfile("/tests/imgload/rb.png"), nil);
	t.asserteq(e->nsheets(h), 1, "an image is one sheet");
	sz := e->sheetsize(h, 0);
	t.assert(sz.x == 8 && sz.y == 8, sys->sprint("its size is the image's (got %d %d)", sz.x, sz.y));
	t.asserteq(e->scalable(h), 0, "an image is painted at scale 100, the view scales it");
	t.assert(someink(painted(t, e, h, 0, 100, "image")), "an image is painted");
	(nil, err) := e->open(array of byte "not an image at all", "/x/bad.png", nil);
	t.assert(err != nil, "what does not decode is refused");
	e->close(h);
}

style(width: int): ref Docengine->Style
{
	return ref Docengine->Style(width, nil, nil, nil, nil, nil, nil, 0);
}

testMarkdown(t: ref T)
{
	needdisplay(t);
	src := "# Title\n\nOne paragraph\nof two lines.\n\n## Second\n\nMore text.\n";
	(e, h) := openfile(t, "markdown", "/x/doc.md", array of byte src, style(500));
	t.asserteq(e->nsheets(h), 1, "Markdown is one flowing sheet");
	sz := e->sheetsize(h, 0);
	t.asserteq(sz.x, 500, "set to the style's width");
	t.assert(sz.y > 50, "as tall as it needs");
	t.assert(someink(painted(t, e, h, 0, 100, "markdown")), "Markdown is painted");
	txt := e->text(h);
	t.assert(txt != nil && len txt > 0, "its text as set");
	(nil, y0) := e->lineto(h, 0);
	(nil, y5) := e->lineto(h, 5);
	t.assert(y5 > y0, "a later line of the text is set further down");
	t.asserteq(e->lineat(h, 0, y5), 5, "and the line set there is that line");
	runs := e->runs(h, 0);
	t.assert(len runs >= 7, sys->sprint("its words, where they are drawn (got %d)", len runs));
	t.assertseq(runs[0].text, "Title", "the first word is the heading's");
	t.assertnil(e->restyle(h, style(300)), "set again to a new width");
	t.asserteq(e->sheetsize(h, 0).x, 300, "to that width");
	t.assert(docreg->loaded() != nil && !contains(docreg->loaded(), "/dis/xenith/doc/webdoc.dis"),
		"Markdown does not load the HTML engine (nor Charon's)");
	e->close(h);
}

# A document longer than any one image can be: at 4000 pixels wide,
# its height in RGB24 is beyond the 1GB a block of memory may be
# (Markdown at twice the scale on a Retina display, tens of thousands
# of pixels tall, failed with allocimage).  It is laid out, not drawn
# whole, and a strip from its end drawn when it is painted.
testMarkdownLong(t: ref T)
{
	needdisplay(t);
	# 4500 paragraphs, by doubling (one at a time is quadratic)
	para := "A paragraph of a long document.\n\n";
	body := "";
	for(n := 4500; n > 0; n >>= 1){
		if(n & 1)
			body += para;
		para += para;
	}
	src := "# Long\n\n" + body + "The last word is Omega.\n";
	(e, h) := openfile(t, "markdown", "/x/long.md", array of byte src, style(4000));
	sz := e->sheetsize(h, 0);
	t.asserteq(sz.x, 4000, "laid out to the style's width");
	t.assert(big sz.x * big sz.y * big 3 > big (1<<30),
		sys->sprint("taller than one image of it could be (%d by %d)", sz.x, sz.y));
	runs := e->runs(h, 0);
	last: ref Docengine->Run;
	for(i := 0; i < len runs; i++)
		if(runs[i].text == "Omega.")
			last = ref runs[i];
	if(last == nil)
		t.fatal("the last word is not among the words laid out");
	t.assert(last.r.max.y <= sz.y && last.r.min.y > sz.y - 200, "the last word is at the end of the document");
	# a strip round the last word, painted where it is
	org := Point(0, last.r.min.y - 20);
	im := display.newimage(Rect((0, 0), (sz.x, 80)), Draw->RGB24, 0, Draw->Blue);
	if(im == nil)
		t.fatal("no image");
	t.assertnil(e->paint(h, 0, 100, im, im.r, org), "a strip from the end is painted");
	t.assert(someink(im), "with the last words on it");
	# the strip is the document's, not its top again
	top := display.newimage(Rect((0, 0), (sz.x, 80)), Draw->RGB24, 0, Draw->Blue);
	e->paint(h, 0, 100, top, top.r, Point(0, 0));
	t.assert(!sameimage(im, top), "the strip at the end differs from the one at the top");
	e->close(h);
}

# A strip painted alone is that part of the document painted whole:
# drawing a strip begins at the block it falls in, where measuring put
# that block, so what comes before (a list's spacing, a table) must
# leave it where it is
testMarkdownStrips(t: ref T)
{
	needdisplay(t);
	src := "# Heading\n\nA paragraph of text that is long enough to wrap onto a second line at this width.\n\n" +
		"- one\n- two\n  - nested\n- three\n\n1. first\n2. second\n\n- [ ] a task\n- [x] done\n\n" +
		"```\ncode block\n  indented\n```\n\n> a quotation\n\n| a | b |\n|---|---|\n| one | two |\n| three | four |\n\n" +
		"---\n\n## Second\n\nText with `code` and **bold** and *italic* and a [link](http://example.com).\n\n" +
		"- after\n\nThe end.\n";
	(e, h) := openfile(t, "markdown", "/x/strips.md", array of byte src, style(400));
	whole := painted(t, e, h, 0, 100, "markdown whole");
	sz := whole.r.size();
	bad := 0;
	for(y := 0; y + 30 <= sz.y; y += 13){
		strip := display.newimage(Rect((0, 0), (sz.x, 30)), Draw->RGB24, 0, Draw->Blue);
		if(e->paint(h, 0, 100, strip, strip.r, Point(0, y)) != nil){
			bad++;
			continue;
		}
		part := display.newimage(Rect((0, 0), (sz.x, 30)), Draw->RGB24, 0, Draw->Blue);
		part.draw(part.r, whole, nil, Point(0, y));
		if(!sameimage(strip, part)){
			if(bad == 0)
				t.log(sys->sprint("first strip that differs: at %d", y));
			bad++;
		}
	}
	t.asserteq(bad, 0, "every strip is the document's, painted whole");
	e->close(h);
}

# What is in the text's cell holding the first occurrence of s
incell(e: Docengine, h: int, src, s: string): string
{
	for(q := 0; q + len s <= len src; q++)
		if(src[q:q+len s] == s){
			(nil, r, nil, nil) := e->placed(h, q);
			if(r == nil)
				return "(none)";
			return r.text;
		}
	return "(not in the text)";
}

testTable(t: ref T)
{
	needdisplay(t);
	src := "name,qty,note\r\n\"Smith, J\",3,\"said \"\"no\"\"\"\r\nJane,1000,\r\n\"two\nlines\",7,5\" pipe\r\n";
	(e, h) := openfile(t, "table", "/x/a.csv", array of byte src, style(600));
	t.asserteq(e->nsheets(h), 1, "a table is one sheet");
	t.asserteq(e->sheetsize(h, 0).x, 600, "as wide as the window, if it fits");
	t.assert(someink(painted(t, e, h, 0, 100, "table")), "it is painted");
	t.assertseq(e->text(h), "name\tqty\tnote\nSmith, J\t3\tsaid \"no\"\nJane\t1000\t\ntwo lines\t7\t5\" pipe\n",
		"its text: a line a row, a tab between cells, no quotes but the cells' own");
	runs := e->runs(h, 0);
	t.asserteq(len runs, 11, "a run for each cell that is not empty");
	for(i := 0; i < len runs; i++){
		p := runs[i].r.min.add(Point(1, 1));
		(r, q0, q1) := e->source(h, 0, p);
		if(r == nil || r.text != runs[i].text || !r.r.eq(runs[i].r)){
			t.error("what is where " + runs[i].text + " is drawn is something else");
			continue;
		}
		(n, r2, a0, a1) := e->placed(h, q0);
		t.assert(n == 0 && r2 != nil && r2.r.eq(r.r) && a0 == q0 && a1 == q1, "found by its place in the text: " + r.text);
	}
	(r, q0, q1) := e->source(h, 0, runs[3].r.min.add(Point(1, 1)));
	t.assertseq(src[q0:q1], "Smith, J", "a quoted cell's characters are those inside the quotes");
	# the empty cell to the right of 1000
	(r, q0, q1) = e->source(h, 0, Point(runs[7].r.max.x + 2, runs[7].r.min.y + 1));
	t.assert(r != nil && r.text == nil && q0 == q1 && src[q0-1] == ',' && src[q0] == '\r', "an empty cell is a place between two characters");
	(nil, y3) := e->lineto(h, 3);
	(nil, y4) := e->lineto(h, 4);
	t.asserteq(y3, y4, "both lines of a cell are in its row");
	e->close(h);

	# what separates the fields is found, whatever the name
	(e, h) = openfile(t, "table", "/x/b.csv", array of byte "a;b\n1,5;2\n2,5;3\n", style(600));
	t.assertseq(e->text(h), "a\tb\n1,5\t2\n2,5\t3\n", "semicolons");
	e->close(h);
	(e, h) = openfile(t, "table", "/x/c.csv", array of byte "a\tb, c\n1\t2\n", style(600));
	t.assertseq(e->text(h), "a\tb, c\n1\t2\n", "tabs in a .csv");
	e->close(h);
	(e, h) = openfile(t, "table", "/x/d.tsv", array of byte "one, two, three\na\tb\n", style(600));
	t.assertseq(e->text(h), "one, two, three\na\tb\n", "a tab in a .tsv, before any comma");
	e->close(h);
}

# Tables that are not quite
testTableOdd(t: ref T)
{
	needdisplay(t);
	# a quote that opens nothing takes no rows with it
	src := "a\tb\n\"12 inch\t1\nmore\t2\nend\"\t3\n5\" x 6\"\t4\n";
	(e, h) := openfile(t, "table", "/x/q.tsv", array of byte src, style(600));
	t.assertseq(e->text(h), src, "a stray quote is itself, and its row's end is a row's end");
	e->close(h);
	src = "k,v\n\"never closed,1\nnext,2\n";
	(e, h) = openfile(t, "table", "/x/q.csv", array of byte src, style(600));
	t.assertseq(incell(e, h, src, "next"), "next", "nor does one never closed");
	e->close(h);
	# a title above, a blank line, a row cut short
	src = "Title of it, all\n\nid,n,s\n1,2,x\n2,3\n3,4,z\n";
	(e, h) = openfile(t, "table", "/x/r.csv", array of byte src, style(600));
	t.assertseq(incell(e, h, src, "3,4"), "3", "a row after a short one is in its place");
	runs := e->runs(h, 0);
	im := painted(t, e, h, 0, 100, "odd rows");
	marked := 0;
	b := array[3] of byte;
	bg := array[3] of byte;
	im.readpixels(Rect((im.r.max.x-2, 1), (im.r.max.x-1, 2)), bg);
	for(y := 1; y < im.r.dy(); y += runs[0].r.dy() + 1){
		im.readpixels(Rect((1, y), (2, y + 1)), b);
		if(b[0] != bg[0] || b[1] != bg[1] || b[2] != bg[2])
			marked++;
	}
	# the title has two fields by its comma, the header its own colour
	t.asserteq(marked, 3, "the header, the title of two fields and the short row stand out");
	e->close(h);
}

testTableEdges(t: ref T)
{
	needdisplay(t);
	srcs := array[] of {"", "\n", "\n\n\n", "x", ",", "\"", "\"\"", "\"\n", "\ta", "\r\r\n\r", ",,,\n,", "\u0001\u007f,\u0000",
		"\ufeffa,b\n1,2\n", "a,b\n1,2", ";;;;\n"};
	for(i := 0; i < len srcs; i++){
		(e, h) := openfile(t, "table", "/x/e.csv", array of byte srcs[i], style(200));
		what := sys->sprint("%q", srcs[i]);
		sz := e->sheetsize(h, 0);
		t.assert(sz.x > 0 && sz.y > 0, "has a size: " + what);
		painted(t, e, h, 0, 100, what);
		for(q := -1; q <= len srcs[i] + 1; q++)
			e->placed(h, q);
		for(y := -2; y < sz.y + 3; y += 5)
			for(x := -2; x < sz.x + 3; x += 7)
				e->source(h, 0, Point(x, y));
		e->text(h);
		e->lineto(h, 99);
		e->lineat(h, 0, 9999);
		t.assertnil(e->restyle(h, style(1)), "one pixel wide: " + what);
		e->close(h);
	}
	(e, h) := openfile(t, "table", "/x/bom.csv", array of byte srcs[12], style(200));
	t.assertseq(e->text(h), "a\tb\n1\t2\n", "a byte order mark is no part of the first cell");
	e->close(h);
	# a cell of one long word, and one of many lines, held to a height
	s := "k,v\nw,";
	for(i = 0; i < 5000; i++)
		s += "wwww";
	(e, h) = openfile(t, "table", "/x/long.csv", array of byte s, style(300));
	t.assert(e->sheetsize(h, 0).y < 1000, "a very long cell is cut, in the table");
	e->close(h);
}

# A table larger than the view: its header and first column held
testTableView(t: ref T)
{
	needdisplay(t);
	src := "";
	for(c := 0; c < 12; c++)
		src += sys->sprint("column %d\t", c);
	src += "last\n";
	for(r := 0; r < 60; r++){
		for(c = 0; c < 12; c++)
			src += sys->sprint("r%dc%d\t", r, c);
		src += "z\n";
	}
	(e, h) := openfile(t, "table", "/x/w.tsv", array of byte src, style(400));
	sz := e->sheetsize(h, 0);
	t.assert(sz.x > 600, "a table too wide for the window is wider than it");
	im := display.newimage(Rect((0, 0), (400, 200)), Draw->RGB24, 0, Draw->Blue);
	org := Point(sz.x - 400, 500);
	t.assertnil(e->paint(h, 0, 100, im, im.r, org), "a part of it painted");
	(w, nil, nil) := e->source(h, 0, org.add(Point(395, 5)));
	t.assert(w != nil && w.text == "last", "the header is at the top of the view, over its column");
	(w, nil, nil) = e->source(h, 0, org.add(Point(5, 100)));
	t.assert(w != nil && len w.text > 2 && w.text[len w.text - 2:] == "c0", "the first column at its left");
	(w, nil, nil) = e->source(h, 0, org.add(Point(5, 5)));
	t.assert(w != nil && w.text == "column 0", "and its own header in the corner");
	e->close(h);
}

# Random cells written as CSV and as TSV, and read back cell by cell
testTableRandom(t: ref T)
{
	needdisplay(t);
	rand := load Rand Rand->PATH;
	if(rand == nil)
		t.fatal("no rand");
	seed := sys->millisec();
	rand->init(seed);
	t.log(sys->sprint("seed %d", seed));
	bits := array[] of {"a", "bc", " ", "12", "é", "東", "\"", ",", "\n", ";", "-"};
	for(k := 0; k < 200; k++){
		nc := 2 + rand->rand(5);
		nr := 2 + rand->rand(8);
		src := "";
		at: list of (int, int, string);
		for(r := 0; r < nr; r++)
			for(c := 0; c < nc; c++){
				s := "";
				for(n := rand->rand(5); n > 0; n--)
					s += bits[rand->rand(len bits)];
				quote := r == 0 || rand->rand(4) == 0;
				for(i := 0; i < len s; i++)
					if(s[i] == '"' || s[i] == ',' || s[i] == '\n')
						quote = 1;
				q := len src;
				if(quote){
					src += "\"";
					for(i = 0; i < len s; i++){
						if(s[i] == '"')
							src += "\"";
						src[len src] = s[i];
					}
					at = (q + 1, len src, s) :: at;
					src += "\"";
				}else{
					src += s;
					at = (q, len src, s) :: at;
				}
				if(c < nc - 1)
					src += ",";
				else
					src += "\n";
			}
		# commas the most even: every row has as many
		(e, h) := openfile(t, "table", "/x/r.csv", array of byte src, style(500));
		for(; at != nil; at = tl at){
			(q0, q1, s) := hd at;
			(nil, w, a0, a1) := e->placed(h, q0);
			if(w == nil || a0 != q0 || a1 != q1 || w.text != s){
				t.error(sys->sprint("seed %d table %d: cell %q at %d of %q", seed, k, s, q0, src));
				e->close(h);
				return;
			}
		}
		e->close(h);
	}
}

# A quarter of a million rows, in a wide window: the last of them drawn
# as the same rows are alone in a small table (the draw device takes no
# image that far down a sheet; a table was blank from there on), told by
# a point, by their place in the text and by a search
testTableTall(t: ref T)
{
	needdisplay(t);
	N: con 250000;
	W: con 3000;
	last := array[30] of string;
	b := array[N * 12 + 64] of byte;
	hdr := "number\tword\n";
	b[0:] = array of byte hdr;
	n := len hdr;
	for(i := 0; i < N; i++){
		a := array of byte sys->sprint("%d\trow\n", 100000 + i);
		b[n:] = a;
		n += len a;
		if(i >= N - len last)
			last[i - (N - len last)] = string a;
	}
	(e, h) := openfile(t, "table", "/x/tall.tsv", b[0:n], style(W));
	sz := e->sheetsize(h, 0);
	src := hdr;
	for(i = 0; i < len last; i++)
		src += last[i];
	(nil, s) := openfile(t, "table", "/x/short.tsv", array of byte src, style(W));
	ssz := e->sheetsize(s, 0);
	rowh := ssz.y / (len last + 1);
	t.asserteq(sz.y, rowh * (N + 1), "every row has its place");
	im := array[2] of ref Image;
	for(k := 0; k < 2; k++)
		im[k] = display.newimage(Rect((0, 0), (W, ssz.y - 2*rowh)), Draw->RGB24, 0, Draw->Blue);
	t.assertnil(e->paint(h, 0, 100, im[0], im[0].r, Point(0, sz.y - im[0].r.dy())), "the last rows painted");
	t.assertnil(e->paint(s, 0, 100, im[1], im[1].r, Point(0, ssz.y - im[1].r.dy())), "and in a small table");
	t.assert(sameimage(im[0], im[1]), "the last rows are drawn as they are in a small table");
	want := string (100000 + N - 1);
	(w, q0, q1) := e->source(h, 0, Point(6, sz.y - 5));
	t.assert(w != nil && w.text == want && string b[q0:q1] == want, "the last row is where it is drawn");
	(nil, w, nil, nil) = e->placed(h, q0);
	t.assert(w != nil && w.text == want, "and by its place in the text");
	(nil, rs) := e->find(h, 0, want);
	t.assert(len rs == 1 && w != nil && rs[0].eq(w.r), "and found by a search");
	e->close(h);
	e->close(s);
}

sameimage(a, b: ref Image): int
{
	if(!a.r.size().eq(b.r.size()))
		return 0;
	n := a.r.dx() * 3;
	ba := array[n] of byte;
	bb := array[n] of byte;
	for(y := 0; y < a.r.dy(); y++){
		a.readpixels(Rect((0, y), (a.r.dx(), y + 1)), ba);
		b.readpixels(Rect((0, y), (b.r.dx(), y + 1)), bb);
		for(i := 0; i < n; i++)
			if(ba[i] != bb[i])
				return 0;
	}
	return 1;
}

testMarkdownLinks(t: ref T)
{
	needdisplay(t);
	src := "Some text and [a link](http://example.com/x) here, and <http://example.com/bare> too.\n";
	(e, h) := openfile(t, "markdown", "/x/links.md", array of byte src, style(600));
	runs := e->runs(h, 0);
	link: ref Docengine->Run;
	for(i := 0; i < len runs; i++)
		if(runs[i].text == "link")
			link = ref runs[i];
	if(link == nil)
		t.fatal("the link's words are not among the words drawn");
	c := link.r.min.add(link.r.max).div(2);
	t.assertseq(e->linkat(h, 0, c), "http://example.com/x", "the link's target, from a point on its words");
	t.assertnil(e->linkat(h, 0, Point(1, 1)), "no link where there is none");
	l := e->links(h);
	t.asserteq(len l, 3, "its links: two words of one, one of an autolink");
	txt := e->text(h);
	t.assert(txt != nil && !contains2(txt, "http://example.com/xa link"), "the text as set has the link's words, not its target run into them");
	e->close(h);
}

contains2(s, t: string): int
{
	for(i := 0; i + len t <= len s; i++)
		if(s[i:i+len t] == t)
			return 1;
	return 0;
}

testMermaid(t: ref T)
{
	needdisplay(t);
	(e, h) := openfile(t, "mermaid", "/tests/render/flow.mmd", nil, style(400));
	t.asserteq(e->nsheets(h), 1, "a diagram is one sheet");
	sz := e->sheetsize(h, 0);
	t.assert(sz.x > 0 && sz.y > 0, "of some size");
	t.assert(someink(painted(t, e, h, 0, 100, "mermaid")), "a diagram is painted");
	e->close(h);
}

testHtml(t: ref T)
{
	needdisplay(t);
	page := "<html><body><h1>Heading</h1><p>Some text and <a href=\"http://example.com/x\">a link</a>.</p></body></html>";
	(e, h) := openfile(t, "html", "/x/page.html", array of byte page, style(600));
	t.asserteq(e->nsheets(h), 1, "HTML is one flowing sheet");
	sz := e->sheetsize(h, 0);
	t.asserteq(sz.x, 600, "laid out to the style's width");
	t.assert(sz.y > 0, "and as tall as the page");
	t.assert(someink(painted(t, e, h, 0, 100, "html")), "a page is painted");
	txt := e->text(h);
	t.assert(txt != nil && sys->tokenize(txt, " \n").t0 > 0, "its text");
	e->close(h);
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

	docreg = load Docreg Docreg->PATH;
	if(docreg == nil){
		sys->fprint(sys->fildes(2), "cannot load %s: %r\n", Docreg->PATH);
		raise "fail:cannot load docreg";
	}
	display = Display.allocate(nil);
	docreg->init(display);

	run("Kinds", testKinds);
	run("Lazy", testLazy);
	run("Pdf", testPdf);
	run("PdfWords", testPdfWords);
	run("PdfToUnicode", testPdfToUnicode);
	run("PdfLinks", testPdfLinks);
	run("PdfApart", testPdfApart);
	run("PdfBox", testPdfBox);
	run("Image", testImage);
	run("Markdown", testMarkdown);
	run("MarkdownLong", testMarkdownLong);
	run("MarkdownStrips", testMarkdownStrips);
	run("MarkdownLinks", testMarkdownLinks);
	run("Mermaid", testMermaid);
	run("Table", testTable);
	run("TableOdd", testTableOdd);
	run("TableEdges", testTableEdges);
	run("TableView", testTableView);
	run("TableRandom", testTableRandom);
	run("TableTall", testTableTall);
	run("Html", testHtml);
	run("AtOnce", testAtOnce);	# last: it loads every engine

	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
