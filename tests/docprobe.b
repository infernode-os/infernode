implement Docprobe;

#
# What tools/cmdfuzz's docs.py asks of the document readers.  Not a test.
#
#	docprobe html|safe file	mdhtml(2)'s HTML of it, in file.out
#	docprobe md file	read by rlayout(2) and drawn
#	docprobe mermaid file	drawn by mermaid(2)
#	docprobe man file	set by parseman(2)
#	docprobe pdf file	by pdf(2): its text in file.out, its words and
#		links read and its pages drawn
#
# It ends "done" or "refused: why"; a reader that caught an exception of its
# own and gave it as its answer says "caught: ".
#

include "sys.m";
	sys: Sys;

include "draw.m";
	draw: Draw;
	Display, Font, Image, Point, Rect: import draw;

include "bufio.m";

include "mdhtml.m";

include "rlayout.m";
	rlayout: Rlayout;

include "mermaid.m";

include "pdf.m";
	pdf: PDF;
	Doc: import pdf;

include "man.m";
	parser: Parseman;
	Text: import Parseman;

Docprobe: module
{
	init:	fn(nil: ref Draw->Context, args: list of string);
};

W: adt {
	em:	int;

	textwidth:	fn(w: self ref W, t: Text): int;
};

W.textwidth(w: self ref W, t: Text): int
{
	return w.em * len t.text;
}

display: ref Display;

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	draw = load Draw Draw->PATH;
	args = tl args;
	if(len args != 2){
		sys->fprint(sys->fildes(2), "usage: docprobe html|safe|md|mermaid|man|pdf file\n");
		raise "fail:usage";
	}
	what := hd args;
	name := hd tl args;
	data := readfile(name);
	display = Display.allocate(nil);
	case what {
	"html" or "safe" =>
		m := load Mdhtml Mdhtml->PATH;
		m->init();
		if(what == "safe")
			writefile(name + ".out", array of byte m->htmlsafe(string data));
		else
			writefile(name + ".out", array of byte m->html(string data));
	"md" =>
		rlayout = load Rlayout Rlayout->PATH;
		rlayout->init(display);
		(doc, lines) := rlayout->parsemdlines(string data);
		if(len doc != len lines)
			sys->print("%d blocks, %d lines\n", len doc, len lines);
		writefile(name + ".out", array of byte rlayout->totext(doc));
		f := Font.open(display, "*default*");
		style := ref Rlayout->Style(400, 8, f, f, display.black, display.white, display.black, display.white, 150);
		laid := rlayout->measure(doc, style);
		if(laid == nil)
			sys->print("not measured\n");
		else {
			im := display.newimage(((0, 0), (400, 300)), draw->RGB24, 0, draw->White);
			rlayout->drawband(doc, style, im, laid);
		}
	"mermaid" =>
		m := load Mermaid Mermaid->PATH;
		f := Font.open(display, "*default*");
		m->init(display, f, f);
		(im, err) := m->render(string data, 500);
		if(im == nil){
			answer(err);
			return;
		}
		sys->print("%d %d\n", im.r.dx(), im.r.dy());
	"man" =>
		parser = load Parseman Parseman->PATH;
		err := parser->init();
		if(err != nil){
			answer(err);
			return;
		}
		fd := sys->open(name, Sys->OREAD);
		c := chan of list of (int, Text);
		m := Parseman->Metrics(490, 80, 6, 3, 14, 40, 20);
		spawn parser->parseman(fd, m, 0, ref W(6), c);
		n := 0;
		out := sys->create(name + ".out", Sys->OWRITE, 8r666);
		while((l := <-c) != nil){
			s := "";
			for(; l != nil; l = tl l){
				(nil, t) := hd l;
				s += t.text;
			}
			sys->fprint(out, "%s\n", s);
			n++;
		}
		sys->print("%d lines\n", n);
	"pdf" =>
		pdf = load PDF PDF->PATH;
		err := pdf->init(display);
		if(err != nil){
			answer(err);
			return;
		}
		(d, oerr) := pdf->open(data, "");
		if(d == nil){
			answer(oerr);
			return;
		}
		usepdf(d, name);
		d.close();
	}
	sys->print("done\n");
}

usepdf(d: ref Doc, name: string)
{
	n := d.pagecount();
	sys->print("%d pages\n", n);
	fd := sys->create(name + ".out", Sys->OWRITE, 8r666);
	for(p := 1; p <= n && p <= 4; p++){
		(w, h) := d.pagesize(p);
		sys->print("page %d: %.0f %.0f\n", p, w, h);
		s := d.extracttext(p);
		sys->fprint(fd, "%s\n", s);
		for(l := d.words(p); l != nil; l = tl l)
			;
		for(k := d.links(p); k != nil; k = tl k)
			sys->print("link %s\n", (hd k).t1);
		(im, err) := d.renderpage(p, 36);
		if(im == nil)
			sys->print("not drawn: %s\n", err);
		im = display.newimage(((0, 0), (120, 160)), draw->RGB24, 0, draw->White);
		err = d.paint(p, 0.2, im);
		if(err != nil)
			sys->print("not painted: %s\n", err);
		d.dumppage(p);
	}
	d.extractall();
	# pages there are not
	d.extracttext(0);
	d.extracttext(n + 1);
	d.pagesize(-1);
	d.words(n + 1);
}

answer(err: string)
{
	for(l := "array bounds" :: "dereference" :: "out of memory" :: "zero divide" :: "module not" ::
			"negative array" :: "illegal" :: nil; l != nil; l = tl l)
		if(has(err, hd l)){
			sys->print("caught: %s\n", err);
			return;
		}
	sys->print("refused: %s\n", err);
}

has(s, t: string): int
{
	for(i := 0; i + len t <= len s; i++)
		if(s[i:i+len t] == t)
			return 1;
	return 0;
}

readfile(name: string): array of byte
{
	fd := sys->open(name, Sys->OREAD);
	(nil, d) := sys->fstat(fd);
	b := array[int d.length] of byte;
	n := sys->readn(fd, b, len b);
	if(n < 0)
		n = 0;
	return b[0:n];
}

writefile(name: string, b: array of byte)
{
	fd := sys->create(name, Sys->OWRITE, 8r666);
	if(len b > 0 && sys->write(fd, b, len b) != len b)
		sys->print("write: %r\n");
}
