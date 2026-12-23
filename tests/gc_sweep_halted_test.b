implement GcSweepHaltedTest;

#
# The collector's sweep does not go on through what another Prog is part
# way through destroying.  Freeing an image waits for its display's lock
# and may write what is buffered, letting the VM go; the collector is held
# off while a program frees one, but the sweep looked only as it began.
# So: the sweep, freeing an image left in a cycle, let the VM go; a
# program dropped an object, destroyed its first members, and let the
# VM go in the freeing of an image in it; the sweep went on, and marked
# or freed that object, by pointers to what was gone.  The emulator
# ended in the collector (a jump to an address in the heap, or
# "alloc:D2B"), or in rootset, on a stack part freed.
#
# Here some Progs keep the display's lock busy, one leaves images in
# cycles, and others drop objects old enough for the collector to have
# coloured, each with strings after its image.  What is left must hold
# what was put in it, and the emulator must be here at the end.
#

include "sys.m";
	sys: Sys;
include "draw.m";
	draw: Draw;
	Display, Image, Rect, Point: import draw;
include "testing.m";
	testing: Testing;
	T: import testing;

GcSweepHaltedTest: module
{
	init:	fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/gc_sweep_halted_test.b";

passed := 0;
failed := 0;
skipped := 0;

Nheld: con 3000;	# many more than the collector looks at in a pass

display: ref Display;
stop := 0;

Loop: adt
{
	next:	cyclic ref Loop;
	img:	ref Image;
};

# destroyed from the last member back: the strings are gone while the
# image waits
Held: adt
{
	img:	ref Image;
	a:	string;
	l:	list of string;
	b:	string;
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

dot(): ref Image
{
	return display.newimage(Rect((0,0),(1,1)), Draw->GREY8, 0, Draw->White);
}

# the display's lock held, with the VM let go, most of the time
drawer(done: chan of int)
{
	r := Rect((0,0),(600,400));
	a := display.newimage(r, Draw->XRGB32, 0, Draw->White);
	b := display.newimage(r, Draw->XRGB32, 0, Draw->Red);
	while(!stop){
		a.draw(r, b, nil, (0,0));
		a.flush(Draw->Flushnow);
	}
	done <-= 0;
}

# images only the collector can free
leaver(done: chan of int)
{
	while(!stop){
		for(i := 0; i < 20; i++){
			l := ref Loop(nil, dot());
			l.next = ref Loop(l, nil);
		}
		sys->sleep(1);
	}
	done <-= 0;
}

held(i: int): ref Held
{
	s := string i;
	return ref Held(dot(), "a" + s, ("x" + s) :: ("y" + s) :: nil, "b" + s);
}

whole(h: ref Held, i: int): int
{
	s := string i;
	return h.a == "a" + s && h.b == "b" + s && len h.l == 2 &&
		hd h.l == "x" + s && hd tl h.l == "y" + s;
}

# objects kept a while, then dropped one at a time
dropper(done: chan of int)
{
	bad := 0;
	k := array[Nheld] of ref Held;
	for(i := 0; i < len k; i++)
		k[i] = held(i);
	for(n := 0; !stop; n = (n+1009) % len k){
		if(!whole(k[n], n))
			bad++;
		k[n] = nil;
		k[n] = held(n);
	}
	done <-= bad;
}

testSweep(t: ref T)
{
	done := chan of int;
	nd := 2;
	np := 4;
	for(i := 0; i < nd; i++)
		spawn drawer(done);
	spawn leaver(done);
	for(i = 0; i < np; i++)
		spawn dropper(done);
	sys->sleep(secs*1000);
	stop = 1;
	bad := 0;
	for(i = 0; i < nd+1+np; i++)
		bad += <-done;
	t.asserteq(bad, 0, "objects kept hold what was put in them");
}

secs := 8;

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
	for(a := args; a != nil; a = tl a){
		if(hd a == "-v")
			testing->verbose(1);
		if(hd a == "-n" && tl a != nil)
			secs = int hd tl a;
	}
	display = Display.allocate(nil);
	if(display == nil){
		sys->print("SKIP: no display: %r\n");
		return;
	}
	run("Sweep", testSweep);
	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
