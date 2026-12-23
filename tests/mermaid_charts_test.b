implement MermaidChartsTest;

#
# mermaid(2)'s charts of numbers given numbers, and lists of them, that
# are not what a chart usually has.  Found by tools/cmdfuzz: an axis's
# title with no closing quote was "array bounds error"; a line with more
# values than the axis has names went on to the picture's corner; a
# gantt chart of some hundred thousand years looked for ever for how far apart to mark its days; a
# pie's angles wrapped an int from a value of 5826.
#

include "sys.m";
	sys: Sys;
include "draw.m";
	draw: Draw;
	Display, Image, Rect, Point: import draw;
include "testing.m";
	testing: Testing;
	T: import testing;
include "mermaid.m";
	mermaid: Mermaid;

MermaidChartsTest: module
{
	init:	fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/mermaid_charts_test.b";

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

# the chart drawn, copied to XRGB32 so its pixels can be read
chart(t: ref T, src: string): ref Image
{
	(img, err) := mermaid->render(src, 200);
	if(img == nil){
		t.fatal("render: " + err);
		return nil;
	}
	x := display.newimage(img.r, Draw->XRGB32, 0, Draw->White);
	x.draw(x.r, img, nil, img.r.min);
	return x;
}

# whether two charts are the same to the pixel
same(a, b: ref Image): int
{
	if(!a.r.eq(b.r))
		return 0;
	w := a.r.dx();
	p := array[4*w] of byte;
	q := array[4*w] of byte;
	for(y := a.r.min.y; y < a.r.max.y; y++){
		r := Rect((a.r.min.x, y), (a.r.max.x, y+1));
		a.readpixels(r, p);
		b.readpixels(r, q);
		for(i := 0; i < len p; i++)
			if(p[i] != q[i])
				return 0;
	}
	return 1;
}

like(t: ref T, a, b, what: string)
{
	x := chart(t, a);
	y := chart(t, b);
	t.assert(same(x, y), what);
}

# drawn, and in good time
drawn(t: ref T, src, what: string)
{
	c := chan[1] of string;
	pid := chan of int;
	spawn drawer(src, c, pid);
	p := <-pid;
	tick := chan[1] of int;
	spawn timer(tick, 20000);
	alt{
	e := <-c =>
		t.assertseq(e, "", what);
	<-tick =>
		fd := sys->open("/prog/" + string p + "/ctl", Sys->OWRITE);
		if(fd != nil)
			sys->fprint(fd, "kill");
		t.error(what + ": not drawn in 20 s");
	}
}

drawer(src: string, c: chan of string, pid: chan of int)
{
	pid <-= sys->pctl(0, nil);
	{
		(img, err) := mermaid->render(src, 200);
		if(img == nil && err == nil)
			err = "no image and no error";
		c <-= err;
	} exception e {
	"*" =>
		c <-= "exception: " + e;
	}
}

timer(c: chan of int, ms: int)
{
	sys->sleep(ms);
	c <-= 1;
}

testOpenQuote(t: ref T)
{
	drawn(t, "xychart-beta\n  y-axis \"never closed 0 --> 5\n  bar [1, 2]\n", "an axis's title with no closing quote");
	drawn(t, "xychart-beta\n  y-axis \"\n  bar [1, 2]\n", "a title that is the quote alone");
	like(t, "xychart-beta\n  y-axis \"closed\" 0 --> 5\n  bar [1, 2]\n",
		"xychart-beta\n  y-axis 0 --> 5\n  bar [1, 2]\n", "a title that is closed: its range read");
}

testMoreValues(t: ref T)
{
	drawn(t, "xychart-beta\n  x-axis [a]\n  line [1, 2, 3]\n", "a line with more values than the axis has names");
	like(t, "xychart-beta\n  x-axis [a, b]\n  y-axis 0 --> 5\n  line [1, 2, 3, 4]\n",
		"xychart-beta\n  x-axis [a, b]\n  y-axis 0 --> 5\n  line [1, 2]\n", "the names' values drawn, the rest left out");
}

testAxisRange(t: ref T)
{
	like(t, "xychart-beta\n  x-axis [a, b]\n  y-axis 0 --> 2000000\n  bar [500000, 2000000]\n",
		"xychart-beta\n  x-axis [a, b]\n  y-axis 0 --> 2000000\n  bar [500000, 99999999999]\n", "a value past what a number can be is at the top");
	drawn(t, "xychart-beta\n  y-axis -2000000 --> 2000000\n  bar [-2000000, 2000000]\n  line [0, 1]\n", "a range wider than an int's");
}

testLongGantt(t: ref T)
{
	drawn(t, "gantt\n  section s\n  a :a1, 2024-01-01, 99999999999y\n  b :after a1, 3d\n", "a task of a hundred thousand million years");
	drawn(t, "gantt\n  a :a1, 2024-01-01, 900000d\n  b :after a1, 3d\n", "a task of 900000 days");
	chain := "gantt\n  t0 :t0, 2024-01-01, 9999999d\n";
	for(i := 1; i < 300; i++)
		chain += sys->sprint("  t%d :t%d, after t%d, 9999999d\n", i, i, i-1);
	drawn(t, chain, "three hundred such, each after the last");
}

testPie(t: ref T)
{
	like(t, "pie showData\n  \"a\" : 10000\n  \"b\" : 30000\n",
		"pie showData\n  \"a\" : 1\n  \"b\" : 3\n", "10000 and 30000 drawn as 1 and 3 are");
	like(t, "pie\n  \"a\" : 2000000\n  \"b\" : 2000000\n  \"c\" : 2000000\n",
		"pie\n  \"a\" : 1\n  \"b\" : 1\n  \"c\" : 1\n", "three values whose sum passes an int as 1, 1 and 1");
	many := "pie\n";
	for(i := 0; i < 500; i++)
		many += sys->sprint("  \"s%d\" : 1\n", i);
	drawn(t, many, "more slices than degrees");
}

testFar(t: ref T)
{
	like(t, "quadrantChart\n  p: [99999999, 0.5]\n", "quadrantChart\n  p: [1, 0.5]\n", "a point off a quadrant chart is at its edge");
	# this many columns do not fit an image: an error or a chart, and no exception
	{
		mermaid->render("block-beta\n  columns 2000000000\n  a b\n", 200);
		mermaid->render("block-beta\n  columns 2097151\n  a b\n", 200);
	} exception e {
	"*" =>
		t.error("a block diagram of two thousand million columns: " + e);
	}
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
	mermaid = load Mermaid Mermaid->PATH;
	if(mermaid == nil){
		sys->fprint(sys->fildes(2), "cannot load %s: %r\n", Mermaid->PATH);
		raise "fail:load";
	}
	display = Display.allocate(nil);
	if(display == nil){
		sys->print("SKIP: no display: %r\n");
		return;
	}
	mermaid->init(display, nil, nil);
	run("OpenQuote", testOpenQuote);
	run("MoreValues", testMoreValues);
	run("AxisRange", testAxisRange);
	run("LongGantt", testLongGantt);
	run("Pie", testPie);
	run("Far", testFar);
	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
