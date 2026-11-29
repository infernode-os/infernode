implement SubfontFreeTest;

#
# A display closed gives back its subfonts whole.
#
# When a display went, freeallsubfonts freed each cached subfont's
# glyphs, image and Subfont, but not the name allocsubfont had copied,
# and left libdraw's one-entry subfont cache (installsubfont) pointing
# at the freed Subfont, whose ref the next allocsubfont of that name
# incremented: memory written after it was freed.  A Pi Zero 2 W lost
# 203 names an hour to drawbench, which opens a display and a font each
# run.
#
# A display is opened, a font with several subfonts loaded, text in
# several of its ranges drawn, and the display dropped, again and again;
# the main pool must not keep growing.  Under tools/sanemu the reuse
# shows as a heap-use-after-free.
#

include "sys.m";
	sys: Sys;

include "draw.m";
	draw: Draw;
	Display, Font, Image, Point: import draw;

include "testing.m";
	testing: Testing;
	T: import testing;

SubfontFreeTest: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/subfont_free_test.b";
FONT: con "/fonts/combined/unicode.sans.14.font";
ROUNDS: con 2000;
PERDISPLAY: con 400;

passed := 0;
failed := 0;
skipped := 0;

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

# the main pool's bytes in use, from /dev/memory
mainused(): int
{
	fd := sys->open("/dev/memory", Sys->OREAD);
	if(fd == nil)
		return -1;
	buf := array[1024] of byte;
	n := sys->read(fd, buf, len buf);
	if(n <= 0)
		return -1;
	(nil, lines) := sys->tokenize(string buf[0:n], "\n");
	for(; lines != nil; lines = tl lines){
		(nf, f) := sys->tokenize(hd lines, " \t");
		if(nf >= 8 && hd tl tl tl tl tl tl tl f == "main")
			return int hd f;
	}
	return -1;
}

# the pool settled: the least of three readings a second apart, so
# that what the collector frees later (it does, under -c1) is gone
settled(): int
{
	least := -1;
	for(i := 0; i < 3; i++){
		sys->sleep(1000);
		m := mainused();
		if(least < 0 || m < least)
			least = m;
	}
	return least;
}

# Latin, Greek, Cyrillic and box drawing: four of the font's subfonts
TEXT: con "Hello αβγ мир ─│┌";

once(): int
{
	d := Display.allocate(nil);
	if(d == nil)
		return 0;
	f := Font.open(d, FONT);
	if(f == nil)
		return -1;
	im := d.newimage(((0, 0), (400, 40)), Draw->XRGB32, 0, Draw->White);
	im.text((2, 2), d.black, (0, 0), f, TEXT);
	im.flush(Draw->Flushnow);
	return 1;
}

testRounds(t: ref T)
{
	r := once();
	if(r == 0){
		t.skip(sys->sprint("no display: %r"));
		return;
	}
	if(r < 0)
		t.fatal(sys->sprint("Font.open %s: %r", FONT));
	# warm up, so that what stays is what each round leaves
	for(i := 0; i < 20; i++)
		once();
	before := settled();
	for(i = 0; i < ROUNDS; i++)
		once();
	after := settled();
	grew := after - before;
	t.log(sys->sprint("main pool %d -> %d over %d displays: %d bytes a display", before, after, ROUNDS, grew/ROUNDS));
	# the leak was 1916 bytes a display; the collector's timing moves the
	# pool by a few hundred thousand bytes either way under -c1
	t.assert(grew < ROUNDS * PERDISPLAY, sys->sprint("main pool grew %d bytes over %d displays (%d a display, want < %d)", grew, ROUNDS, grew/ROUNDS, PERDISPLAY));
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	draw = load Draw Draw->PATH;
	testing = load Testing Testing->PATH;
	if(testing == nil) {
		sys->fprint(sys->fildes(2), "cannot load testing module: %r\n");
		raise "fail:cannot load testing";
	}
	testing->init();
	for(a := args; a != nil; a = tl a)
		if(hd a == "-v")
			testing->verbose(1);

	run("Rounds", testRounds);

	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
