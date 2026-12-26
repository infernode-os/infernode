implement CharonRestrict;

#
# Charon's page-sized work is refused memory past seven eighths of a
# pool (prog(3)'s restricted) and its small helpers are not.  Run by
# tests/host/charon_restrict_test.sh in an emulator of its own: a page
# whose text is turned (painted through arrays of its own size) shown by
# wm/charon and by a session of this program's; the heap then held past
# the mark by this program, the paint and Charon's picture of the page
# (its `image' file) are refused, its other files answering; let go of,
# both are made again.
#

include "sys.m";
	sys: Sys;

include "draw.m";
	draw: Draw;
	Display, Image, Rect, Point: import draw;

include "sh.m";

include "web/dom.m";
include "web/css.m";
include "web/style.m";
include "outlinefont.m";
include "web/fonts.m";
include "web/layout.m";
include "animimage.m";
include "web/page.m";
include "web/browser.m";
	browser: Browser;
	Session: import browser;

CharonRestrict: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

MB: con 1024*1024;
M: con "/tmp/charonr";
PAGE: con "file:///tests/charon/browser/turned.html";

init(nil: ref Draw->Context, nil: list of string)
{
	sys = load Sys Sys->PATH;
	sh := load Sh Sh->PATH;
	if(sh == nil) {
		sys->print("FAIL no sh\n");
		halt();
	}
	draw = load Draw Draw->PATH;
	browser = load Browser Browser->PATH;
	d := Display.allocate(nil);
	if(d == nil || browser == nil || (err := browser->init(d)) != nil) {
		sys->print("FAIL no display or browser: %s %r\n", err);
		halt();
	}
	sess := Session.new(800, 600);
	sess.open(PAGE);
	for(i := 0; i < 60 && sess.status != "done"; i++)
		sys->sleep(200);
	img := d.newimage(Rect((0, 0), (800, 600)), Draw->XRGB32, 0, Draw->White);
	sess.paint(img, Point(0, 0));
	sys->print("RESULT paint=%s\n", ink(img));

	spawn run(sh);
	for(i = 0; i < 60 && size("image") <= 0; i++)
		sys->sleep(500);
	sys->print("RESULT before=%d\n", size("image"));

	(nil, max) := heap();
	kept: list of array of byte;
	for(;;) {
		(cur, nil) := heap();
		if(cur > max - max/big 16)
			break;
		kept = array[MB] of byte :: kept;
	}
	sys->print("HELD\n");
	img.draw(img.r, d.white, nil, (0, 0));
	sess.paint(img, Point(0, 0));
	sys->print("RESULT paintheld=%s\n", ink(img));
	sys->print("RESULT held=%d\n", size("image"));
	sys->print("RESULT title=%d\n", size("title"));
	kept = nil;
	sys->print("LETGO\n");
	n := 0;
	for(i = 0; i < 20 && (n = size("image")) <= 0; i++)
		sys->sleep(500);
	sys->print("RESULT after=%d\n", n);
	sess.paint(img, Point(0, 0));
	sys->print("RESULT paintafter=%s\n", ink(img));
	sys->print("DONE\n");
	halt();
}

# whether the turned text is there: pixels as dark as text
ink(img: ref Image): string
{
	b := array[800*4*100] of byte;	# a strip at the right, where it begins
	n := img.readpixels(Rect((700, 0), (760, 560)), b);
	for(i := 0; i+2 < n; i += 4)
		if(int b[i] < 80 && int b[i+1] < 80 && int b[i+2] < 80)
			return "text";
	return "none";
}

run(sh: Sh)
{
	sys->pctl(Sys->NEWPGRP, nil);
	sh->run(nil, "wm/charon" :: "-h" :: PAGE :: nil);
}

# how much a file of Charon's posted session has, or -1 if it is refused
size(f: string): int
{
	(rc, nil) := sys->stat("#scharon/fs");
	if(rc < 0)
		return -1;
	if(sys->stat(M+"/ctl").t0 < 0) {
		sys->create(M, Sys->OREAD, Sys->DMDIR|8r755);
		fd := sys->open("#scharon/fs", Sys->ORDWR);
		if(fd == nil || sys->mount(fd, nil, M, Sys->MREPL, nil) < 0)
			return -1;
	}
	fd := sys->open(M+"/"+f, Sys->OREAD);
	if(fd == nil)
		return -1;
	buf := array[8192] of byte;
	t := 0;
	while((n := sys->read(fd, buf, len buf)) > 0)
		t += n;
	if(n < 0)
		return -1;
	return t;
}

heap(): (big, big)
{
	fd := sys->open("/dev/memory", Sys->OREAD);
	if(fd == nil)
		return (big 0, big 0);
	buf := array[1024] of byte;
	n := sys->read(fd, buf, len buf);
	if(n <= 0)
		return (big 0, big 0);
	(nil, lines) := sys->tokenize(string buf[0:n], "\n");
	for(; lines != nil; lines = tl lines) {
		(nf, f) := sys->tokenize(hd lines, " \t");
		if(nf >= 8 && hd tl tl tl tl tl tl tl f == "heap")
			return (big hd f, big hd tl f);
	}
	return (big 0, big 0);
}

halt()
{
	sys->fprint(sys->open("#c/sysctl", Sys->OWRITE), "halt");
	sys->sleep(5000);
	exit;
}
