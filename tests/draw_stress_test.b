implement DrawStressTest;

#
# Several Progs drawing on one display at once, with images the
# collector frees and pixels read back, for as long as asked: the paths
# a local display's flush lets the VM go on (#1301, #1331) collide here.
#
# Four painters draw text and fills into images of their own and drop
# them, half kept in a cycle so the collector, not a reference count,
# frees them (a free routine run by the collector buffers its free
# request and may flush); a reader reads pixels back (unloadimage: a
# write and the read of its answer); a font is opened and dropped
# again and again (subfonts harvested). Passing is ending with the
# right colours and no crash; under tools/sanemu, no report.
#
# A host wrapper is not given: it is meant to be run under sanemu and
# by hand with a longer -t than the runner's default.
#

include "sys.m";
	sys: Sys;

include "draw.m";
	draw: Draw;
	Display, Font, Image, Point, Rect: import draw;

include "testing.m";
	testing: Testing;
	T: import testing;

DrawStressTest: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/draw_stress_test.b";
FONT: con "/fonts/combined/unicode.sans.14.font";

passed := 0;
failed := 0;
skipped := 0;
secs := 10;

display: ref Display;

# a cycle, so only the collector frees what is in it
Cyc: adt {
	im:	ref Image;
	next:	ref Cyc;
};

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

painter(id: int, stop: chan of int, done: chan of int)
{
	font := Font.open(display, FONT);
	n := 0;
	for(;;){
		alt {
		<-stop =>
			done <-= n;
			return;
		* =>
			im := display.newimage(((0, 0), (200 + 10*id, 60)), Draw->XRGB32, 0, Draw->White);
			if(im == nil)
				continue;
			c := display.color(int 16r10203000 + (id << 8) | 16rFF);
			im.draw(im.r, c, nil, (0, 0));
			if(font != nil)
				im.text((2, 2), display.black, (0, 0), font, sys->sprint("π αβγ мир %d", n));
			if(n & 1){
				a := ref Cyc(im, nil);
				b := ref Cyc(nil, a);
				a.next = b;
			}
			if(n % 17 == 0)
				im.flush(Draw->Flushnow);
			n++;
		}
	}
}

reader(stop: chan of int, done: chan of int, bad: chan of int)
{
	im := display.newimage(((0, 0), (16, 16)), Draw->XRGB32, 0, Draw->White);
	buf := array[4] of byte;
	n := 0;
	wrong := 0;
	for(;;){
		alt {
		<-stop =>
			bad <-= wrong;
			done <-= n;
			return;
		* =>
			v := (n * 37) & 16rFF;
			im.draw(im.r, display.color((v << 24) | (v << 16) | (v << 8) | 16rFF), nil, (0, 0));
			if(im.readpixels(((3, 3), (4, 4)), buf) == 4 && int buf[0] != v)
				wrong++;
			n++;
		}
	}
}

fonter(stop: chan of int, done: chan of int)
{
	n := 0;
	for(;;){
		alt {
		<-stop =>
			done <-= n;
			return;
		* =>
			f := Font.open(display, FONT);
			if(f != nil)
				f.width("αβγ мир");
			f = nil;
			n++;
			sys->sleep(5);
		}
	}
}

testStress(t: ref T)
{
	stop := chan of int;
	done := chan of int;
	bad := chan of int;
	np := 4;
	for(i := 0; i < np; i++)
		spawn painter(i, stop, done);
	spawn reader(stop, done, bad);
	spawn fonter(stop, done);
	sys->sleep(secs * 1000);
	total := 0;
	for(i = 0; i < np + 2; i++)
		stop <-= 1;
	wrong := <-bad;
	for(i = 0; i < np + 2; i++)
		total += <-done;
	t.log(sys->sprint("%d operations in %d s; %d pixels read back wrong", total, secs, wrong));
	t.assert(total > 0, "the Progs drew");
	t.asserteq(wrong, 0, "every pixel read back is what was drawn just before it");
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
	for(a := args; a != nil; a = tl a){
		if(hd a == "-v")
			testing->verbose(1);
		else if(hd a == "-t" && tl a != nil){
			a = tl a;
			secs = int hd a;
		}
	}

	display = Display.allocate(nil);
	if(display == nil){
		t := testing->newTsrc("Stress", SRCFILE);
		t.log(sys->sprint("no display: %r"));
		skipped++;
		testing->summary(passed, failed, skipped);
		return;
	}
	run("Stress", testStress);

	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
