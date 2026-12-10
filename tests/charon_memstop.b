implement CharonMemstop;

#
# charon_memstop - a page whose script built its document until its
# realm was refused memory, then zoomed, resized and painted.  Run by
# tests/host/charon_heap_test.sh in an emulator with a small heap (the
# realm takes seven eighths of it, so it is not a runner test), which
# fails on a refusal to any Prog that is not restricted.
#
# The realm runs restricted, but what it makes was laid out by whoever
# asked next: a zoom, a resize, a paint, in the browser's processes and
# a window's, in the eighth of the heap left to everything.  A table
# cloned into itself, zoomed: Style was refused 18MB and the session
# broke (charon-fuzz 355145).  Such a page is styled and laid out by its
# realm's layouter, restricted as the realm is: a refusal there is the
# layouter's, and the session goes on.
#
# prints "ok", or "fail: why", then "end", and halts emu
#

include "sys.m";
	sys: Sys;
include "draw.m";
	draw: Draw;
	Display, Rect, Point: import draw;
include "web/dom.m";
include "web/css.m";
include "web/style.m";
include "outlinefont.m";
include "web/fonts.m";
include "web/layout.m";
include "web/page.m";
include "web/browser.m";
	browser: Browser;
	Session: import browser;

CharonMemstop: module
{
	init:	fn(nil: ref Draw->Context, args: list of string);
};

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	draw = load Draw Draw->PATH;
	stderr := sys->fildes(2);
	if(len args != 2 && len args != 3) {
		sys->fprint(stderr, "usage: charon_memstop url\n");
		raise "fail:usage";
	}
	if(len args == 3 && hd tl args == "-v") {
		verbose = 1;
		args = tl args;
	}
	url := hd tl args;
	disp := Display.allocate(nil);
	browser = load Browser Browser->PATH;
	if(browser == nil) {
		sys->print("fail: load browser: %r\n");
		halt();
		raise "fail:load";
	}
	if((err := browser->init(disp)) != nil) {
		sys->print("fail: init: %s\n", err);
		halt();
		raise "fail:init";
	}
	s := Session.new(800, 600);
	s.configure("scripts on");
	s.open(url);
	# until the realm has taken its share, or a minute
	t0 := sys->millisec();
	(cur, max) := heap();
	while(cur < max - max/big 6 && sys->millisec() - t0 < 60000) {
		sys->sleep(200);
		(cur, max) = heap();
	}
	sys->sleep(1000);
	if(verbose)
		sys->print("%s", heapline());
	img := disp.newimage(Rect((0, 0), (800, 600)), Draw->XRGB32, 0, Draw->White);
	{
		s.zoom(2.0);
		s.paint(img, Point(0, 0));
		s.resize(400, 300);
		s.paint(img, Point(0, 0));
		s.zoom(0.5);
		s.resize(1200, 900);
		s.paint(img, Point(0, 0));
		sys->print("ok %d ms, the heap at %bd of %bd\n", sys->millisec() - t0, cur, max);
	} exception e {
	"*" =>
		sys->print("fail: %s\n", e);
	}
	s.stop();
	s.close();
	sys->print("end\n");
	halt();
}

# emu goes when its program is done
halt()
{
	fd := sys->open("#c/sysctl", Sys->OWRITE);
	if(fd != nil)
		sys->fprint(fd, "halt");
}

verbose := 0;

# the heap pool's line of /dev/memory
heapline(): string
{
	fd := sys->open("/dev/memory", Sys->OREAD);
	if(fd == nil)
		return "no /dev/memory\n";
	buf := array[1024] of byte;
	n := sys->read(fd, buf, len buf);
	if(n <= 0)
		return "";
	(nil, l) := sys->tokenize(string buf[0:n], "\n");
	for(; l != nil; l = tl l)
		if(contains(hd l, "heap"))
			return hd l + "\n";
	return "";
}

# the heap pool's bytes in use and its limit
heap(): (big, big)
{
	(nil, l) := sys->tokenize(heapline(), " \t\n");
	if(len l < 2)
		return (big 0, big 1);
	return (big hd l, big hd tl l);
}

contains(s, t: string): int
{
	for(i := 0; i + len t <= len s; i++)
		if(s[i:i+len t] == t)
			return 1;
	return 0;
}
