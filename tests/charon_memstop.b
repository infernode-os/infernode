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
# broke (page-fuzz 355145).  Such a page is styled and laid out by its
# realm's layouter, restricted as the realm is: a refusal there is the
# layouter's, and the session goes on.
#
# With -w secs it holds enough of its own (not restricted, as the browser's
# allocations are not) for that long before zooming: the heap is past
# the browser's watchdog's mark, which ends the realm, and the document
# its scripts made stays the page's.  With no realm, the layout ran in
# the asker's process, not restricted, and took the last eighth: the
# browser was refused (page-fuzz 851346).
#
# Then its text, links and forms are read whole, as its window's files
# read them: in the reader's process, not restricted, they took what
# the realm had left, and the reader broke (a page's forms, 16MB of the
# flat tree for its buttons' labels: page-fuzz 880985).
#
# With -s it holds the heap past the realm's share before the page is
# opened, and lets go once it is: spawning the realm, which is
# restricted, was refused, and the browser waited for its pid for ever
# (page-fuzz 902248).
#
# The page itself is loaded restricted (below, -e): the heap held past
# the realm's share as it opens, its load may be refused before a realm
# is started, and that too must end, and leave clicks prompt.
#
# With -c a selection over the whole page and a find are made too, with
# the heap as full: the selection listed the page's fragments in the
# asker's process, which was refused (page-fuzz 924192).
#
# With -p the page has no scripts and fits: nothing is waited for.
#
# With -i (and -p) the page's pictures are shown at a click: with the
# heap held to just under the mark, they are asked for (Session.images),
# and placing a picture whose box has no size lays the page out again.
# That was done in the session's process, not restricted: it took the
# last eighth (page-fuzz 982283).  The heap's high water must stay
# at the mark.  They are then asked for with the heap all but full:
# what the page wants was looked for in the session's process, which was
# refused with the session's lock held.
#
# With -e the page has no scripts and is too large for the heap: its
# load is waited for, and must be refused.  It was parsed in the
# browser's loader, not restricted, and took the whole heap: what was
# refused was whatever asked next.  Pages, their frames and their
# pictures are made restricted, as the realm is.
#
# With -c it then clicks a node and reads a node's text with the heap
# all but full: a click walked up from its node through the flat tree
# made for every node, in the clicker's process (page-fuzz 880985).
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
include "animimage.m";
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
	wait := 0;
	for(args = tl args; args != nil && len hd args > 1 && (hd args)[0] == '-'; args = tl args)
		case hd args {
		"-v" =>
			verbose = 1;
		"-s" =>
			startfull = 1;
		"-c" =>
			clickfull = 1;
		"-e" =>
			loaderr = 1;
		"-p" =>
			plain = 1;
		"-i" =>
			pics = 1;
		"-w" =>
			if(tl args == nil)
				args = nil;
			else {
				args = tl args;
				wait = int hd args;
			}
		* =>
			args = nil;
		}
	if(len args != 1) {
		sys->fprint(stderr, "usage: charon_memstop [-v] [-c] [-e] [-i] [-p] [-s] [-w secs] url\n");
		raise "fail:usage";
	}
	args = "x" :: args;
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
	if(pics)
		s.configure("images click");
	t0 := sys->millisec();
	start: list of array of byte;
	if(startfull) {
		# past the realm's share before it starts: what it is
		# spawned with is refused, and the session must go on
		spawn deadline(60);
		(c, x) := heap();
		for(k := 0; c < x - x/big 8 + big (1<<20) && k < 1<<20; k++) {
			a := grab(32<<10);
			if(a == nil)
				break;
			start = a :: start;
			(c, x) = heap();
		}
		if(verbose)
			sys->print("held %dKB at the start, %s", 32*len start, heapline());
	}
	s.open(url);
	if(startfull) {
		# let go before the watchdog looks (each second): what ends
		# the realm then is the realm's own refusal
		sys->sleep(400);
		start = nil;
		# the load finishes, its scripts started or not
		for(w := 0; s.status != "done" && !refused(s.status) && w < 100; w++)
			sys->sleep(200);
		if(s.status != "done" && !refused(s.status)) {
			sys->print("fail: the load did not finish: %s\n", s.status);
			halt();
			return;
		}
		# a realm that broke is let go: a click does not wait on it
		sys->sleep(3000);
		for(k := 0; k < 3; k++) {
			t1 := sys->millisec();
			s.click(2);
			if((dt := sys->millisec() - t1) > 1000) {
				sys->print("fail: a click took %d ms: it waited on a realm that is not there\n", dt);
				halt();
				return;
			}
		}
	}
	if(loaderr) {
		# a page too large for the heap, with no scripts: its load is
		# refused, and refused to it alone
		for(w := 0; !refused(s.status) && w < 300; w++)
			sys->sleep(200);
		if(!refused(s.status)) {
			sys->print("fail: the load was not refused: %s\n", s.status);
			halt();
			return;
		}
		if(verbose)
			sys->print("%s\n", s.status);
	}
	if(plain) {
		for(w := 0; s.status != "done" && w < 300; w++)
			sys->sleep(200);
		if(s.status != "done") {
			sys->print("fail: the page did not load: %s\n", s.status);
			halt();
			return;
		}
	}
	# until the realm has taken its share, or a minute
	(cur, max) := heap();
	while(!startfull && !loaderr && !plain && cur < max - max/big 6 && sys->millisec() - t0 < 60000) {
		sys->sleep(200);
		(cur, max) = heap();
	}
	if(pics) {
		# the heap held to just under the mark, by this process (not
		# restricted); the page's picture then fetched and placed:
		# what the session makes of the page's size may not take the
		# heap past it.  (A restricted process may fill it to the
		# byte, and a cell of the session's own then be past it.)
		mark := max - max/big 8;
		held: list of array of byte;
		(c, nil) := heap();
		for(k := 0; c < mark - big (512<<10) && k < 1<<20; k++) {
			a := grab(32<<10);
			if(a == nil)
				break;
			held = a :: held;
			(c, nil) = heap();
		}
		hw0 := highwater();
		if(verbose)
			sys->print("images: held %dKB, %s", 32*len held, heapline());
		s.images();
		sys->sleep(8000);
		hw := highwater();
		held = nil;
		if(verbose)
			sys->print("images: high water %bd before, %bd after, the mark %bd; %s\n", hw0, hw, mark, s.status);
		if(hw > mark + big (16<<10)) {
			sys->print("fail: placing the pictures took the heap to %bd, past its mark %bd\n", hw, mark);
			halt();
			return;
		}
		# asked for again with the heap held to its last 64K: what the
		# page wants is looked for in every node, by a process
		# restricted as its readers are (the session's own was refused
		# it), and the session answers a click after
		(c, nil) = heap();
		for(k = 0; c < max - big (64<<10) && k < 1<<20; k++) {
			a := grab(8<<10);
			if(a == nil)
				break;
			held = a :: held;
			(c, nil) = heap();
		}
		if(verbose)
			sys->print("images: held to the last of it, %s", heapline());
		s.images();
		sys->sleep(2000);
		held = nil;
		answered := chan[1] of int;
		spawn clicker(s, answered);
		for(w := 0; w < 100; w++) {
			sys->sleep(100);
			alt {
			<-answered =>
				w = 1000;
			* =>
				;
			}
		}
		if(w < 1000) {
			sys->print("fail: the session was left locked by its pictures' refusal\n");
			halt();
			return;
		}
	}
	if(wait > 0) {
		# past the watchdog's mark, as the browser's own allocations
		# take it (a paint, a click): it ends the realm
		(c, x) := heap();
		# (in pieces: a heap cut up by what the page freed has no
		# one block of that size, and this program broke asking)
		hold: list of array of byte;
		for(k := 0; (c < x - x/big 8 + big (1<<20) || k < 1024) && k < 1<<20; k++) {
			a := grab(1<<10);	# (32K was refused one run in six, 4K with the page's styles larger: no hole that size left)
			if(a == nil)
				break;
			hold = a :: hold;
			(c, x) = heap();
		}
		sys->sleep(1000*wait);
		hold = nil;
	}
	sys->sleep(1000);
	if(verbose) {
		sys->print("%s%d Js processes\n", heapline(), nprogs("Js"));
		brokenstacks();
	}
	img := disp.newimage(Rect((0, 0), (800, 600)), Draw->XRGB32, 0, Draw->White);
	{
		s.zoom(2.0);
		s.paint(img, Point(0, 0));
		s.resize(400, 300);
		s.paint(img, Point(0, 0));
		s.zoom(0.5);
		s.resize(1200, 900);
		s.paint(img, Point(0, 0));
		# and read whole, as its window's files are (page-fuzz 880985)
		s.text();
		s.links();
		s.fields();
		# a click on a node, which walks up from it as shown, and a
		# node's text (the root's: all of it), with the heap all but
		# full if -c, as other processes leave it
		held: list of array of byte;
		if(clickfull) {
			(c, x) := heap();
			for(k := 0; c < x - big (512<<10) && k < 65536; k++) {
				a := grab(256<<10);
				if(a == nil)
					break;
				held = a :: held;
				(c, x) = heap();
			}
		}
		if(verbose)
			sys->print("held %dKB, %s", 256*len held, heapline());
		s.click(2 + (len held % 5));
		s.dom(1, "text");
		# a selection over the whole page and a find in it: the
		# fragments were listed, and the text split, in the asker's
		# process (page-fuzz 924192)
		if(clickfull) {
			# closer still: what the asker has left is a few pieces
			(c, x) := heap();
			for(k := 0; c < x - big (64<<10) && k < 65536; k++) {
				a := grab(8<<10);
				if(a == nil)
					break;
				held = a :: held;
				(c, x) = heap();
			}
			if(verbose)
				sys->print("held more, %s", heapline());
		}
		(st, nil) := s.selection(Point(0, 0), Point(1200, 1<<20), 0, 1);
		fs := s.find("x");
		if(verbose)
			sys->print("selected %d, found %d\n", len st, len fs);
		held = nil;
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

clicker(s: ref Session, answered: chan of int)
{
	s.click(2);
	answered <-= 1;
}

# emu goes when its program is done
halt()
{
	fd := sys->open("#c/sysctl", Sys->OWRITE);
	if(fd != nil)
		sys->fprint(fd, "halt");
}

verbose := 0;
clickfull := 0;
startfull := 0;
loaderr := 0;
plain := 0;
pics := 0;	# -i

# a load refused for want of memory, as the session's status says it
refused(st: string): int
{
	return len st >= 19 && st[0:19] == "error out of memory";
}

# a session that waits for ever fails, and does not hold the test up
deadline(secs: int)
{
	sys->sleep(1000*secs);
	sys->print("fail: not done in %d s\n", secs);
	halt();
}

# n bytes, or nil when the heap refuses them
grab(n: int): array of byte
{
	{
		a := array[n] of byte;
		a[n-1] = byte 1;
		return a;
	} exception {
	"out of memory*" =>
		return nil;
	}
}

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

# the most the heap pool has held
highwater(): big
{
	(nil, l) := sys->tokenize(heapline(), " \t\n");
	if(len l < 3)
		return big 0;
	return big hd tl tl l;
}

# the heap pool's bytes in use and its limit
heap(): (big, big)
{
	(nil, l) := sys->tokenize(heapline(), " \t\n");
	if(len l < 2)
		return (big 0, big 1);
	return (big hd l, big hd tl l);
}

# the processes running module m
nprogs(m: string): int
{
	fd := sys->open("/prog", Sys->OREAD);
	if(fd == nil)
		return -1;
	n := 0;
	for(;;) {
		(k, d) := sys->dirread(fd);
		if(k <= 0)
			break;
		for(i := 0; i < k; i++) {
			sfd := sys->open("/prog/" + d[i].name + "/status", Sys->OREAD);
			if(sfd == nil)
				continue;
			buf := array[256] of byte;
			c := sys->read(sfd, buf, len buf);
			if(c > 0) {
				(nil, f) := sys->tokenize(string buf[0:c], " \t\n");
				for(; f != nil; f = tl f)
					if(hd f == m)
						n++;
			}
		}
	}
	return n;
}

contains(s, t: string): int
{
	for(i := 0; i + len t <= len s; i++)
		if(s[i:i+len t] == t)
			return 1;
	return 0;
}

# the stacks of the Progs that broke (an emu that keeps them)
brokenstacks()
{
	fd := sys->open("/prog", Sys->OREAD);
	if(fd == nil)
		return;
	for(;;) {
		(n, d) := sys->dirread(fd);
		if(n <= 0)
			return;
		for(i := 0; i < n; i++) {
			st := readall("/prog/" + d[i].name + "/status");
			if(!contains(st, "broken"))
				continue;
			sys->print("broken %s: %s%s", d[i].name, st, readall("/prog/" + d[i].name + "/stack"));
		}
	}
}

readall(f: string): string
{
	fd := sys->open(f, Sys->OREAD);
	if(fd == nil)
		return "";
	r := "";
	buf := array[8192] of byte;
	while((n := sys->read(fd, buf, len buf)) > 0)
		r += string buf[0:n];
	return r;
}
