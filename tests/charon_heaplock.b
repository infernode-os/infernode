implement CharonHeaplock;

#
# A page laid out and another closed with not a cell of the heap left, then, the heap let go,
# another laid out and painted (tests/host/charon_heaplock_test.sh, in
# an emulator with a small heap).  "ok", or "fail: why", then "end".
#
# Layout's state is the module's, one page's at a time, under a lock.
# Pg.close took it and was refused a list's cell: the lock stayed held
# by a process that went on, and nothing was laid out or painted again
# until the program was started again.
#

include "sys.m";
	sys: Sys;
include "draw.m";
	draw: Draw;
	Display, Rect, Point, Image: import draw;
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

CharonHeaplock: module
{
	init:	fn(nil: ref Draw->Context, args: list of string);
};

Held: adt {
	next:	cyclic ref Held;
	a:	array of byte;
};

# the heap taken to its last cell
fill(): ref Held
{
	h: ref Held;
	for(size := 1<<20; size > 0; size /= 2) {
		{
			for(;;)
				h = ref Held(h, array[size] of byte);
		} exception {
		"*" =>
			;
		}
	}
	{
		for(;;)
			h = ref Held(h, nil);
	} exception {
	"*" =>
		;
	}
	return h;
}

painter(p: ref Pg, img: ref Image, done: chan of string)
{
	{
		p.update();
		p.paint(img, Point(0, 0));
		done <-= nil;
	} exception e {
	"*" =>
		done <-= e;
	}
}

timer(ms: int, c: chan of int)
{
	sys->sleep(ms);
	c <-= 1;
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	draw = load Draw Draw->PATH;
	page = load Page Page->PATH;
	display := Display.allocate(nil);
	if(display == nil || page == nil || page->init(display) != nil) {
		sys->print("fail: no display or no page(2): %r\nend\n");
		return;
	}
	p := array[60] of ref Pg;	# close makes the list of the others' fonts again
	for(i := 0; i < len p; i++) {
		err: string;
		(p[i], err) = page->open(hd tl args, 400, 300);
		if(p[i] == nil) {
			sys->print("fail: open: %s\nend\n", err);
			return;
		}
	}
	img := display.newimage(Rect((0, 0), (400, 300)), Draw->XRGB32, 0, Draw->White);
	done := chan[1] of string;
	tick := chan[1] of int;
	refused := "";
	h := fill();
	{
		p[2].update();
	} exception e {
	"*" =>
		refused = e;
	}
	{
		p[1].close();
	} exception {
	"*" =>
		;
	}
	h = nil;
	spawn painter(p[0], img, done);
	spawn timer(8000, tick);
	alt {
	e := <-done =>
		if(e != nil)
			sys->print("fail: painted once there is memory: %s\n", e);
		else if(refused == nil)
			sys->print("fail: nothing was refused: nothing was tested\n");
		else
			sys->print("ok (%s)\n", refused);
	<-tick =>
		sys->print("fail: not painted in 8 s once there is memory (%s)\n", refused);
	}
	sys->print("end\n");
}
