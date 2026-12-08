implement CharonIsolated;

#
# charonisolated [-c 'setting value']... url image [secs]: Charon's engine, as wm/charon runs it,
# on one page, from inside whatever name space it is started in, and
# what came of it on standard output:
#
#	STATUS status
#	TITLE title
#	BEGIN text ... END text		the page's text
#	BEGIN errors ... END errors	what could not be fetched
#	BEGIN console ... END console	what its scripts wrote
#
# Each -c is a line of Charon's settings (its settings file), applied
# before the page is opened: -c 'scripts on' runs its scripts.
#
# and the page painted at 1024x768 in image(6) to the file image.
# It starts webfs as wm/charon does (only if /mnt/web is not one), so
# the page reaches what Charon would reach and nothing else.  It waits
# for the page to be done (30 s at most) and then secs more (default
# 5) for what the page does after (a refresh, its scripts).
#
# Not a test itself: tests/host/charon_isolated_test.sh runs it inside
# a name space with no network and no devices (pctl nodevs), where
# wm/charon -h cannot post its files (#scharon is refused there, as
# #scs would be) and so cannot be driven from outside.
#

include "sys.m";
	sys: Sys;
include "draw.m";
	draw: Draw;
	Display, Image, Rect, Point: import draw;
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

CharonIsolated: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

Command: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

W: con 1024;
H: con 768;

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	draw = load Draw Draw->PATH;
	stderr := sys->fildes(2);
	sys->pctl(Sys->NEWPGRP, nil);
	args = tl args;
	confs: list of string;
	while(args != nil && hd args == "-c" && tl args != nil) {
		confs = hd tl args :: confs;
		args = tl tl args;
	}
	args = "charonisolated" :: args;
	if(len args < 3) {
		sys->fprint(stderr, "usage: charonisolated [-c 'setting value']... url image [secs]\n");
		raise "fail:usage";
	}
	url := hd tl args;
	out := hd tl tl args;
	secs := 5;
	if(tl tl tl args != nil)
		secs = int hd tl tl tl args;

	(ok, d) := sys->stat("/mnt/web/clone");
	if(ok < 0 || d.dtype != 'M') {
		webfs := load Command "/dis/webfs.dis";
		if(webfs == nil)
			sys->fprint(stderr, "charonisolated: cannot load webfs: %r\n");
		else {
			done := chan of string;
			spawn runwebfs(webfs, done);
			if((e := <-done) != nil)
				sys->fprint(stderr, "charonisolated: webfs: %s\n", e);
		}
	}

	display := Display.allocate(nil);
	if(display == nil) {
		sys->fprint(stderr, "charonisolated: no display: %r\n");
		raise "fail:display";
	}
	browser = load Browser Browser->PATH;
	if(browser == nil) {
		sys->fprint(stderr, "charonisolated: cannot load the engine: %r\n");
		raise "fail:load";
	}
	if((err := browser->init(display)) != nil) {
		sys->fprint(stderr, "charonisolated: %s\n", err);
		raise "fail:init";
	}
	sess := Session.new(W, H);
	for(; confs != nil; confs = tl confs)
		if((cerr := sess.configure(hd confs)) != nil)
			sys->fprint(stderr, "charonisolated: %s: %s\n", hd confs, cerr);
	sess.open(url);
	for(i := 0; i < 300 && !finished(sess.status); i++)
		sys->sleep(100);
	sys->sleep(secs * 1000);
	for(i = 0; i < 100 && !finished(sess.status); i++)
		sys->sleep(100);

	sys->print("STATUS %s\n", sess.status);
	sys->print("URL %s\n", sess.url);
	sys->print("TITLE %s\n", sess.title);
	sys->print("BEGIN text\n%sEND text\n", nl(sess.text()));
	errs, cons: list of string;
	if(sess.pg != nil) {
		errs = sess.pg.errors;
		cons = sess.pg.console;
	}
	sys->print("BEGIN errors\n%sEND errors\n", lines(errs));
	sys->print("BEGIN console\n%sEND console\n", lines(cons));

	img := display.newimage(Rect((0, 0), (W, H)), Draw->RGB24, 0, Draw->White);
	if(img != nil) {
		for(i = 0; !sess.paint(img, Point(0, 0)) && i < 20; i++)
			;
		fd := sys->create(out, Sys->OWRITE, 8r644);
		if(fd == nil || display.writeimage(fd, img) < 0)
			sys->fprint(stderr, "charonisolated: %s: %r\n", out);
	}
	sess.close();
	sys->print("END\n");
	# what it spawned; webfs and the page's realm have groups of their own
	fd := sys->open("#p/" + string sys->pctl(0, nil) + "/ctl", Sys->OWRITE);
	if(fd == nil)
		fd = sys->open("/prog/" + string sys->pctl(0, nil) + "/ctl", Sys->OWRITE);
	if(fd != nil)
		sys->fprint(fd, "killgrp");
}

finished(s: string): int
{
	return s == "done" || len s >= 5 && s[0:5] == "error";
}

nl(s: string): string
{
	if(s != nil && s[len s - 1] != '\n')
		s += "\n";
	return s;
}

# most recent first, printed oldest first
lines(l: list of string): string
{
	r: list of string;
	for(; l != nil; l = tl l)
		r = hd l :: r;
	s := "";
	for(; r != nil; r = tl r)
		s += hd r + "\n";
	return s;
}

runwebfs(webfs: Command, done: chan of string)
{
	{
		webfs->init(nil, "webfs" :: nil);
	} exception e {
	"*" =>
		done <-= e;
		return;
	}
	done <-= nil;
}
