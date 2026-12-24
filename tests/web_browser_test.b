implement WebBrowserTest;

#
# The browsing session, driven only through /mnt/charon as an agent or
# a shell script would: navigation and history, text, links, forms,
# find, events, the image, and dom/<n>/{tag,attrs,box,style}.
#

include "sys.m";
	sys: Sys;
include "draw.m";
	draw: Draw;
	Display, Rect, Point, Image: import draw;
include "testing.m";
	testing: Testing;
	T: import testing;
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
include "web/charonfs.m";
	charonfs: Charonfs;

WebBrowserTest: module
{
	init:	fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/web_browser_test.b";
DIR: con "file:///tests/charon/browser/";
MNT: con "/mnt/charon";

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

rd(f: string): string
{
	fd := sys->open(MNT + "/" + f, Sys->OREAD);
	if(fd == nil)
		return sys->sprint("error: %r");
	s := "";
	buf := array[8192] of byte;
	while((n := sys->read(fd, buf, len buf)) > 0)
		s += string buf[0:n];
	return s;
}

wr(f, s: string): string
{
	fd := sys->open(MNT + "/" + f, Sys->OWRITE);
	if(fd == nil)
		return sys->sprint("%r");
	if(sys->fprint(fd, "%s", s) < 0)
		return sys->sprint("%r");
	return nil;
}

# Write a ctl command and wait for the load it starts: the event file
# is opened first, so the answer cannot be missed.
nav(t: ref T, cmd: string): string
{
	ev := sys->open(MNT + "/event", Sys->OREAD);
	if(ev == nil)
		t.fatal(sys->sprint("open event: %r"));
	if((err := wr("ctl", cmd)) != nil)
		return "ctl: " + err;
	buf := array[1024] of byte;
	for(;;) {
		n := sys->read(ev, buf, len buf);
		if(n <= 0)
			return "event: eof";
		e := string buf[0:n];
		if(prefix(e, "done") || prefix(e, "error"))
			return chomp(e);
	}
}

# As nav, but the answer is the one about url: events about any other
# page (a reload superseded by this load, say) are passed over.
navto(t: ref T, cmd, url: string): string
{
	ev := sys->open(MNT + "/event", Sys->OREAD);
	if(ev == nil)
		t.fatal(sys->sprint("open event: %r"));
	if((err := wr("ctl", cmd)) != nil)
		return "ctl: " + err;
	buf := array[1024] of byte;
	for(;;) {
		n := sys->read(ev, buf, len buf);
		if(n <= 0)
			return "event: eof";
		e := chomp(string buf[0:n]);
		if(e == "done " + url || e == "error " + url)
			return e;
	}
}

chomp(s: string): string
{
	if(len s > 0 && s[len s - 1] == '\n')
		return s[0:len s - 1];
	return s;
}

prefix(s, p: string): int
{
	return len s >= len p && s[0:len p] == p;
}

contains(s, t: string): int
{
	for(i := 0; i + len t <= len s; i++)
		if(s[i:i+len t] == t)
			return 1;
	return 0;
}

lines(s: string): list of string
{
	(nil, l) := sys->tokenize(s, "\n");
	return l;
}

# the node whose attrs include "id <id>"
byid(id: string): int
{
	fd := sys->open(MNT + "/dom", Sys->OREAD);
	if(fd == nil)
		return 0;
	for(;;) {
		(n, d) := sys->dirread(fd);
		if(n <= 0)
			return 0;
		for(i := 0; i < n; i++)
			for(l := lines(rd("dom/" + d[i].name + "/attrs")); l != nil; l = tl l)
				if(hd l == "id " + id)
					return int d[i].name;
	}
}

testOpen(t: ref T)
{
	t.assertseq(nav(t, "open " + DIR + "a.html"), "done " + DIR + "a.html", "load event");
	t.assertseq(rd("status"), "done\n", "status");
	t.assertseq(rd("title"), "Page A\n", "title");
	t.assertseq(rd("url"), DIR + "a.html\n", "url");
	text := rd("text");
	t.log(text);
	l := lines(text);
	t.assert(l != nil && hd l == "First heading", "first block is the heading: " + text);
	t.assert(contains(text, "\nA paragraph with a link to B and emphasis.\n"), "inline text joins into one line");
	t.assert(contains(text, "one\n") && contains(text, "two\n"), "list items");
	t.assert(contains(text, "c1\tc2\n"), "table row cells are tab separated");
	t.assert(contains(text, "picture link"), "alt text stands in for an image");
}

testLinks(t: ref T)
{
	links := rd("links");
	t.log(links);
	l := lines(links);
	t.asserteq(len l, 2, "two links");
	if(len l == 2) {
		t.assertseq(hd l, "1 " + DIR + "b.html link to B", "link 1");
		t.assertseq(hd tl l, "2 " + DIR + "a.html#sec picture link", "an image link takes its alt");
	}
}

# A link in a paragraph is an inline box: its box is where its words
# are, not nothing at the paragraph's corner
testInlineBox(t: ref T)
{
	a := byattr("href b.html");
	t.assert(a != 0, "found the link");
	b := chomp(rd(sys->sprint("dom/%d/box", a)));
	t.log("box: " + b);
	(n, f) := sys->tokenize(b, " ");
	t.asserteq(n, 5, "one piece, on one line");
	if(n == 5) {
		t.assertseq(hd f, "inline", "inline box");
		t.assert(int hd tl f > 8 + 40, "x: after the paragraph's first words: " + b);
		t.assert(int hd tl tl tl f > 30, "width of its words: " + b);
		t.assert(int hd tl tl tl tl f > 10, "a line's height: " + b);
	}
}

# Boxes in vertical text are where the page shows them, not where the
# frame they are laid out in has them: an inline box and a block in
# vertical-rl, 100 from the page's left, are taller than wide
# boxes placed by an anchor, scrollers in vertical flows, and a popover
# its button opens: the page asks what it has and writes it down
testAnchors(t: ref T)
{
	if((err := wr("ctl", "scripts on")) != nil)
		t.fatal("scripts on: " + err);
	u := DIR + "anchor.html";
	t.assertseq(navto(t, "open " + u, u), "done " + u, "load");
	for(w := 0; w < 60 && !contains(rd("text"), "fixed "); w++)
		sys->sleep(50);
	want := array[] of {
		"below 50,130",
		"vertical 30,80,200,300",
		"across -30,80,200,300",
		"popover true 50",
		"fixed 200",
	};
	s := rd(sys->sprint("dom/%d/text", byid("out")));
	(nil, f) := sys->tokenize(s, "\n;");
	for(i := 0; i < len want; i++) {
		got := "";
		if(f != nil) {
			got = hd f;
			f = tl f;
		}
		t.assertseq(got, want[i], "line " + string i);
	}
	nav(t, "scripts off");
}

testVerticalBox(t: ref T)
{
	t.assertseq(nav(t, "open " + DIR + "vertical.html"), "done " + DIR + "vertical.html", "open");
	for(l := "word" :: "block" :: nil; l != nil; l = tl l) {
		b := chomp(rd(sys->sprint("dom/%d/box", byid(hd l))));
		t.log(hd l + ": " + b);
		(n, f) := sys->tokenize(b, " ");
		t.asserteq(n, 5, hd l + ": one box");
		if(n != 5)
			continue;
		(x, w, h) := (int hd tl f, int hd tl tl tl f, int hd tl tl tl tl f);
		t.assert(x >= 100 && x + w <= 200, hd l + ": inside its container: " + b);
		t.assert(h > w, hd l + ": taller than wide: " + b);
	}
}

# the node whose attrs include this line
byattr(line: string): int
{
	fd := sys->open(MNT + "/dom", Sys->OREAD);
	if(fd == nil)
		return 0;
	for(;;) {
		(n, d) := sys->dirread(fd);
		if(n <= 0)
			return 0;
		for(i := 0; i < n; i++)
			for(l := lines(rd("dom/" + d[i].name + "/attrs")); l != nil; l = tl l)
				if(hd l == line)
					return int d[i].name;
	}
}

testHistory(t: ref T)
{
	t.assertseq(nav(t, "follow 1"), "done " + DIR + "b.html", "follow");
	t.assertseq(rd("title"), "Page B\n", "followed to B");
	t.assertseq(nav(t, "back"), "done " + DIR + "a.html", "back");
	t.assertseq(nav(t, "forward"), "done " + DIR + "b.html", "forward");
	t.assertseq(nav(t, "back"), "done " + DIR + "a.html", "back again");
	t.assertseq(nav(t, "back"), "ctl: no previous page", "nothing before A");
	t.assertseq(wr("ctl", "bogus"), "unknown command bogus", "unknown ctl");
}

testFragment(t: ref T)
{
	t.assertseq(nav(t, "follow 2"), "done " + DIR + "a.html#sec", "in-page link");
	t.assertseq(rd("title"), "Page A\n", "same page");
	box := byid("box");
	t.assert(box != 0, "found #box");
	b := chomp(rd(sys->sprint("dom/%d/box", box)));
	t.log("box: " + b);
	(n, f) := sys->tokenize(b, " ");
	t.asserteq(n, 5, "one box line");
	if(n == 5) {
		t.assertseq(hd f, "block", "block box");
		t.asserteq(int hd tl f, 8 + 20, "x: body margin + margin-left");
		t.asserteq(int hd tl tl tl f, 100, "width");
		t.asserteq(int hd tl tl tl tl f, 50, "height");
	}
	t.assertseq(rd(sys->sprint("dom/%d/tag", box)), "div\n", "tag");
	st := rd(sys->sprint("dom/%d/style", box));
	t.assert(contains(st, "display block"), "style has display: " + st);
	sec := byid("sec");
	t.assert(sec != 0, "found #sec");
	t.assertseq(rd(sys->sprint("dom/%d/text", sec)), "Second section", "element text");
	# the fragment named it the :target and the view moved to it
	t.assertseq(nav(t, "back"), "done " + DIR + "a.html", "back from the fragment");
}

testFind(t: ref T)
{
	t.assertnil(wr("find", "SECOND"), "write find");
	t.assertseq(rd("find"), "Second section\n", "case-insensitive match");
	t.assertnil(wr("find", "zzz"), "write find");
	t.assertseq(rd("find"), "", "no match");
}

# the draw device's display; nil with none (a headless emu)
disp: ref Display;
sess: ref Session;

# Scrolling through ctl is the window's scrolling too: its view
# follows the event
testScroll(t: ref T)
{
	ev := sys->open(MNT + "/event", Sys->OREAD);
	if(ev == nil)
		t.fatal(sys->sprint("open event: %r"));
	if((err := wr("ctl", "scroll 120")) != nil)
		t.fatal("ctl: " + err);
	buf := array[256] of byte;
	n := sys->read(ev, buf, len buf);
	t.assertseq(chomp(string buf[0:n]), "scroll 120", "the event a window scrolls by");
	wr("ctl", "scroll 0");
}

# Back and Fwd come back to where the view was on the page (as the
# window said, viewing), not to its top
testBackPlace(t: ref T)
{
	t.assertseq(nav(t, "open " + DIR + "a.html"), "done " + DIR + "a.html", "open A");
	sess.viewing(0, 137);
	t.assertseq(nav(t, "follow 1"), "done " + DIR + "b.html", "follow to B");
	t.asserteq(sess.scroll, 0, "a new page from its top");
	sess.viewing(0, 55);
	t.assertseq(nav(t, "back"), "done " + DIR + "a.html", "back to A");
	t.asserteq(sess.scroll, 137, "A where it was left");
	t.assertseq(nav(t, "forward"), "done " + DIR + "b.html", "forward to B");
	t.asserteq(sess.scroll, 55, "B where it was left");
	t.assertseq(nav(t, "back"), "done " + DIR + "a.html", "back to A again");
	t.asserteq(sess.scroll, 137, "A where it was left, again");
	sess.viewing(0, 0);
}

testImage(t: ref T)
{
	if(disp == nil)
		t.skip("no display: nothing is rendered");
	img := rd("image");
	t.assert(len img > 60, sys->sprint("image has data (%d bytes)", len img));
	t.assert(contains(img[0:60], "r8g8b8") || contains(img[0:60], "x8r8g8b8"), "image(6) header: " + img[0:60]);
}

testForms(t: ref T)
{
	t.assertseq(nav(t, "open " + DIR + "form.html"), "done " + DIR + "form.html", "load form");
	f := rd("forms");
	t.log(f);
	t.assert(contains(f, " text q hello\n"), "text field");
	t.assert(contains(f, " checkbox cb yes\n"), "unchecked checkbox");
	t.assert(contains(f, " radio r 1 checked\n"), "checked radio");
	t.assert(contains(f, " select s b\n\toption alpha alpha\n\toption b beta selected\n"), "select and options");
	t.assert(contains(f, " textarea t some text\n"), "textarea");
	t.assert(contains(f, "\n0 "), "a control outside any form is form 0");

	# node numbers, by name
	q := 0; cb := 0; r2 := 0; s := 0; ta := 0; go := 0;
	for(l := lines(f); l != nil; l = tl l) {
		(n, w) := sys->tokenize(hd l, " ");
		if(n < 4 || (hd l)[0] == '\t')
			continue;
		node := int hd tl w;
		name := hd tl tl tl w;
		case name {
		"q" => q = node;
		"cb" => cb = node;
		"r" => if(n >= 5 && hd tl tl tl tl w == "2") r2 = node;
		"s" => s = node;
		"t" => ta = node;
		"go" => go = node;
		}
	}
	t.assert(q != 0 && cb != 0 && r2 != 0 && s != 0 && ta != 0 && go != 0, "found the fields");

	t.assertnil(wr("ctl", sys->sprint("set %d world & more", q)), "set text");
	t.assertnil(wr("ctl", sys->sprint("click %d", cb)), "click checkbox");
	t.assertnil(wr("ctl", sys->sprint("set %d on", r2)), "set radio 2");
	t.assertnil(wr("ctl", sys->sprint("set %d alpha", s)), "choose an option");
	t.assertnil(wr("ctl", sys->sprint("set %d two\nlines", ta)), "set textarea");
	t.assertseq(wr("ctl", sys->sprint("set %d x", go)), "cannot set a submit", "a button has no value to set");
	f = rd("forms");
	t.assert(contains(f, " radio r 1\n"), "radio 1 went off: " + f);
	t.assert(contains(f, " radio r 2 checked\n"), "radio 2 on");
	t.assert(contains(f, " checkbox cb yes checked\n"), "checkbox on");
	t.assert(contains(rd("text"), "world & more"), "the page shows the new value");

	want := DIR + "b.html?q=world+%26+more&cb=yes&r=2&s=alpha&t=two%0Alines&h=x+y&go=Go";
	t.assertseq(nav(t, sys->sprint("click %d", go)), "done " + want, "submit by clicking the button");
	t.assertseq(rd("title"), "Page B\n", "landed on the action");
}

# Disabled controls, and those in a disabled fieldset outside its
# first legend, are not set or submitted; a read-only one is
testDisabled(t: ref T)
{
	t.assertseq(nav(t, "open " + DIR + "disabled.html"), "done " + DIR + "disabled.html", "load");
	f := rd("forms");
	t.log(f);
	t.assert(contains(f, " text a 1\n"), "an ordinary field");
	t.assert(contains(f, " text off 2 disabled\n"), "disabled");
	t.assert(contains(f, " text ro 3 readonly\n"), "read-only");
	t.assert(contains(f, " text inlegend 4\n"), "in the fieldset's legend: not disabled");
	t.assert(contains(f, " text infs 5 disabled\n"), "in a disabled fieldset");
	off := 0; infs := 0; go := 0;
	for(l := lines(f); l != nil; l = tl l) {
		(n, w) := sys->tokenize(hd l, " ");
		if(n < 4)
			continue;
		case hd tl tl tl w {
		"off" => off = int hd tl w;
		"infs" => infs = int hd tl w;
		"go" => go = int hd tl w;
		}
	}
	t.assertseq(wr("ctl", sys->sprint("set %d x", off)), sys->sprint("node %d is disabled", off), "a disabled field is not set");
	t.assertseq(wr("ctl", sys->sprint("set %d x", infs)), sys->sprint("node %d is disabled", infs), "nor one in a disabled fieldset");
	want := DIR + "b.html?a=1&ro=3&inlegend=4&go=Go";
	t.assertseq(nav(t, sys->sprint("click %d", go)), "done " + want, "submitted without the disabled");
}

# A form with no action is submitted to the page it is on (HTML
# §4.10.21.3), not to an empty URL ("?q=", which was opened as a file:
# sanook.com's search)
testNoAction(t: ref T)
{
	t.assertseq(nav(t, "open " + DIR + "noaction.html"), "done " + DIR + "noaction.html", "load");
	f := rd("forms");
	t.log(f);
	go := 0;
	for(l := lines(f); l != nil; l = tl l) {
		(n, w) := sys->tokenize(hd l, " ");
		if(n >= 3 && hd tl tl w == "submit")
			go = int hd tl w;
	}
	t.assert(go != 0, "found the button");
	t.assertseq(nav(t, sys->sprint("click %d", go)), "done " + DIR + "noaction.html?q=x", "submitted to the page itself");
}

Freedms: con 90*1000;	# how long a left page's cycles may wait for the collector

# A page left is let go: a long page, then about:blank, and the heap
# back near where it was.  The layout kept its last documents' boxes
# (for frames) and its words, so a session's last pages stayed whole.
testLeftPageFreed(t: ref T)
{
	f := "/tmp/web_browser_long.html";
	fd := sys->create(f, Sys->OWRITE, 8r644);
	if(fd == nil)
		t.fatal(sys->sprint("create %s: %r", f));
	sys->fprint(fd, "<!doctype html><title>Long</title><body>");
	words := "";
	for(i := 0; i < 25; i++)
		words += sys->sprint(" word%d", i);
	for(i = 0; i < 2000; i++)
		sys->fprint(fd, "<p>%d%s</p>\n", i, words);
	fd = nil;
	t.assert(prefix(nav(t, "open about:blank"), "done"), "start blank");
	sys->sleep(3000);
	h0 := heap();
	t.assertseq(nav(t, "open file://" + f), "done file://" + f, "load the long page");
	h1 := heap();
	t.assert(prefix(nav(t, "open about:blank"), "done"), "leave it");
	# Its boxes are cycles, the collector's when idle: what references
	# free goes at once, the rest when a round of it has gone over the
	# heap.  In the suite the heap holds every test's leavings before
	# this one, and on the slowest runner (macOS AMD64, the page laid
	# out in 10 s, 0.3 s on Linux amd64) a round outlasted a fixed 3 s
	# wait: 38 of 90 MB, the cycles, were still held.  Waited for, up
	# to longer than the collector rests (Idlegcmax, 60 s, emu/port/dis.c),
	# as gc_cycle_test does; a page still referenced is never freed.
	h2 := 0;
	waited := 0;
	for(; waited < Freedms; waited += 500) {
		sys->sleep(500);
		h2 = heap();
		if(h2 - h0 < (h1 - h0)/4)
			break;
	}
	t.log(sys->sprint("heap: blank %d MB, long page %d MB, blank again %d MB after %d ms", h0>>20, h1>>20, h2>>20, waited+500));
	t.assert(h1 - h0 > 20<<20, sys->sprint("the page took memory (%d MB)", (h1 - h0)>>20));
	t.assert(h2 - h0 < (h1 - h0)/4, sys->sprint("and gave it back: %d of %d MB still held after %d s", (h2 - h0)>>20, (h1 - h0)>>20, Freedms/1000));
	sys->remove(f);
}

# the heap pool in use, in bytes
heap(): int
{
	fd := sys->open("/dev/memory", Sys->OREAD);
	if(fd == nil)
		return 0;
	buf := array[1024] of byte;
	n := sys->read(fd, buf, len buf);
	if(n <= 0)
		return 0;
	(nil, ls) := sys->tokenize(string buf[0:n], "\n");
	for(; ls != nil; ls = tl ls) {
		(k, w) := sys->tokenize(hd ls, " ");
		if(k >= 8) {
			l := w;
			for(j := 0; j < 7; j++)
				l = tl l;
			if(hd l == "heap")
				return int hd w;
		}
	}
	return 0;
}

postname: string;

# The posted session, mounted from a separate name space as an agent's
# tool would: the same session, its own connection.
# <meta http-equiv=refresh content="0; url=b.html"> goes to B once A has loaded
testRefresh(t: ref T)
{
	ev := sys->open(MNT + "/event", Sys->OREAD);
	if(ev == nil)
		t.fatal(sys->sprint("open event: %r"));
	if((err := wr("ctl", "open " + DIR + "refresh.html")) != nil)
		t.fatal("ctl: " + err);
	buf := array[1024] of byte;
	got: list of string;
	for(ndone := 0; ndone < 2; ) {
		n := sys->read(ev, buf, len buf);
		if(n <= 0)
			t.fatal("event: eof");
		e := chomp(string buf[0:n]);
		if(prefix(e, "done") || prefix(e, "error")) {
			got = e :: got;
			ndone++;
		}
	}
	t.assertseq(hd tl got, "done " + DIR + "refresh.html", "the refreshing page loads first");
	t.assertseq(hd got, "done " + DIR + "b.html", "then the refresh target");
	t.assertseq(rd("title"), "Page B\n", "B is showing");
}

# A page that cannot be fetched shows a page saying so, not a blank
# one; the session keeps its URL to reload, and back leaves it.
testUnreachable(t: ref T)
{
	before := chomp(rd("url"));
	bad := DIR + "no-such-page.html";
	e := nav(t, "open " + bad);
	t.assert(prefix(e, "error "), "an error event: " + e);
	t.assertseq(rd("url"), bad + "\n", "the URL that failed");
	t.assertseq(rd("title"), "Cannot load page\n", "the error page is showing");
	text := rd("text");
	t.log(text);
	t.assert(contains(text, "Cannot load this page"), "it says so: " + text);
	t.assert(contains(text, "no-such-page.html"), "and names the page");
	t.assertseq(nav(t, "back"), "done " + before, "back to the page before");
}

# What the page's scripts write to the console is the page's console
# file, not the terminal; what it could not fetch, its errors file.
# With scripts on, noscript is not shown.
testConsole(t: ref T)
{
	# Turning scripts on reloads the page showing (Session.configure),
	# whose done can come after the next load's event file is open.
	if((err := wr("ctl", "scripts on")) != nil)
		t.fatal("scripts on: " + err);
	e := navto(t, "open " + DIR + "console.html", DIR + "console.html");
	t.assertseq(e, "done " + DIR + "console.html", "loaded");
	cl := "";
	for(i := 0; i < 50; i++) {
		cl = rd("console");
		if(contains(cl, "hello"))
			break;
		sys->sleep(100);
	}
	t.assertseq(cl, "hello from the page\n", "console");
	errs := rd("errors");
	t.assert(contains(errs, "no-such-sheet.css: "), "errors: " + errs);
	text := rd("text");
	t.assert(!contains(text, "without scripts"), "noscript not shown: " + text);
	t.assert(!contains(rd("links"), "b.html"), "nor its link");
	e = nav(t, "scripts off");	# reloads the page, without its scripts
	t.assertseq(e, "done " + DIR + "console.html", "reloaded");
	t.assert(contains(rd("text"), "without scripts"), "scripts off: noscript shown");
	t.assertseq(rd("console"), "", "and nothing written to the console");
}

# A page left while its script runs: the realm is killed holding the
# session's lock, and the next page loads all the same
testLeaveBusy(t: ref T)
{
	scripts(t, "on");
	navto(t, "open " + DIR + "busy.html", DIR + "busy.html");
	sys->sleep(1500);	# its script is running, the lock held
	c := chan of string;
	spawn navasync(c, "open " + DIR + "b.html", DIR + "b.html");
	tick := chan of int;
	spawn ticker(tick, 20000);
	alt {
	e := <-c =>
		t.assertseq(e, "done " + DIR + "b.html", "the next page loads");
		scripts(t, "off");
	<-tick =>
		t.fatal("the next page did not load in 20 s: the session's lock was never had again");
	}
}

# The image of a page whose script holds the session: the file waits
# for it rather than give the blank image it was painted into (a
# window keeps what it showed; a reader of the file had a white page,
# usa.gov's while its scripts ran on after it loaded)
testImageBusy(t: ref T)
{
	if(disp == nil)
		t.skip("no display: nothing is rendered");
	scripts(t, "on");
	navto(t, "open " + DIR + "busygreen.html", DIR + "busygreen.html");
	sys->sleep(300);	# its script is running, the lock held
	fd := sys->open(MNT + "/image", Sys->OREAD);
	if(fd == nil)
		t.fatal(sys->sprint("open image: %r"));
	img := disp.readimage(fd);
	if(img == nil)
		t.fatal(sys->sprint("read image: %r"));
	px := disp.newimage(Rect((0, 0), (1, 1)), Draw->RGB24, 0, Draw->White);
	px.draw(px.r, img, nil, Point(img.r.dx()/2, img.r.dy()/2));
	a := array[3] of byte;
	px.readpixels(px.r, a);
	t.assert(int a[0] == 0 && int a[1] == 255 && int a[2] == 0,
		sys->sprint("the page's green, not a blank image: %d %d %d (b g r)", int a[0], int a[1], int a[2]));
	scripts(t, "off");
}

# The image of a page whose script runs short tasks one after another:
# a paint has the session between two of them.  It asked every 10 ms
# whether the session was free, which it is for microseconds between
# tasks, and lost each time: the window showed nothing new (and
# nothing of a scroll) for as long as the scripts went on, though no
# task was long
testImageTasks(t: ref T)
{
	if(disp == nil)
		t.skip("no display: nothing is rendered");
	scripts(t, "on");
	navto(t, "open " + DIR + "tasksgreen.html", DIR + "tasksgreen.html");
	sys->sleep(500);	# its tasks are running
	worst := 0;
	for(i := 0; i < 5; i++) {
		t0 := sys->millisec();
		fd := sys->open(MNT + "/image", Sys->OREAD);
		if(fd == nil)
			t.fatal(sys->sprint("open image: %r"));
		img := disp.readimage(fd);
		if(img == nil)
			t.fatal(sys->sprint("read image: %r"));
		ms := sys->millisec() - t0;
		if(ms > worst)
			worst = ms;
		px := disp.newimage(Rect((0, 0), (1, 1)), Draw->RGB24, 0, Draw->White);
		px.draw(px.r, img, nil, Point(img.r.dx()/2, img.r.dy()/2));
		a := array[3] of byte;
		px.readpixels(px.r, a);
		t.assert(int a[0] == 0 && int a[1] == 255 && int a[2] == 0,
			sys->sprint("the page's green: %d %d %d (b g r)", int a[0], int a[1], int a[2]));
	}
	t.log(sys->sprint("the slowest of five images: %d ms", worst));
	t.assert(worst < 1500, sys->sprint("painted between two tasks: the slowest took %d ms", worst));
	scripts(t, "off");
}

# the colour of the page's image at x, y, in CSS pixels
at(t: ref T, img: ref Image, x, y: int): string
{
	z := real img.r.dx() / real sess.width;
	px := disp.newimage(Rect((0, 0), (1, 1)), Draw->RGB24, 0, Draw->White);
	px.draw(px.r, img, nil, img.r.min.add(Point(int (real x * z), int (real y * z))));
	a := array[3] of byte;
	if(px.readpixels(px.r, a) < 0)
		t.fatal(sys->sprint("readpixels: %r"));
	return sys->sprint("%d %d %d", int a[2], int a[1], int a[0]);
}

# A scroller's bars are drawn where its author gives them a colour, over
# the positioned boxes in it, and in the colour a script gives them (a
# change of that alone was none); an element of an <svg> blends with
# what is under it
testBars(t: ref T)
{
	if(disp == nil)
		t.skip("no display: nothing is rendered");
	scripts(t, "on");
	navto(t, "open " + DIR + "bars.html", DIR + "bars.html");
	for(i := 0; i < 60 && !contains(rd("title"), "set"); i++)
		sys->sleep(50);
	sys->sleep(300);
	fd := sys->open(MNT + "/image", Sys->OREAD);
	if(fd == nil)
		t.fatal(sys->sprint("open image: %r"));
	img := disp.readimage(fd);
	if(img == nil)
		t.fatal(sys->sprint("read image: %r"));
	t.assertseq(at(t, img, 96, 10), "255 0 0", "the thumb");
	t.assertseq(at(t, img, 96, 80), "0 0 255", "its track");
	t.assertseq(at(t, img, 50, 50), "255 255 255", "the content");
	t.assertseq(at(t, img, 246, 10), "0 255 0", "coloured by a script");
	t.assertseq(at(t, img, 396, 10), "255 255 255", "scrollbar-width: none");
	t.assertseq(at(t, img, 50, 200), "255 255 0", "lighten in an svg");
	scripts(t, "off");
}

# An <img loading=lazy> far below the view is not sent for until the
# view comes near it: scrolled there through ctl (no window, so nothing
# calls viewing), it is.  Both images are missing, so each sent for is
# an error
testLazy(t: ref T)
{
	t.assertseq(nav(t, "open " + DIR + "lazy.html"), "done " + DIR + "lazy.html", "load");
	errs := "";
	for(i := 0; i < 30 && !contains(errs, "lazynear.png"); i++) {
		sys->sleep(100);
		errs = rd("errors");
	}
	t.assert(contains(errs, "lazynear.png"), "the one in view sent for: " + errs);
	t.assert(!contains(errs, "lazyfar.png"), "the one 4000px down not: " + errs);
	wr("ctl", "scroll 3600");
	for(i = 0; i < 50 && !contains(errs, "lazyfar.png"); i++) {
		sys->sleep(100);
		errs = rd("errors");
	}
	t.assert(contains(errs, "lazyfar.png"), "scrolled near it: sent for: " + errs);
	wr("ctl", "scroll 0");
}

# Selecting text through ctl's select and reading it back: a drag
# across two paragraphs is their text a line each, a word the word
# under the point, a paragraph wrapped in a narrow box its words with a
# blank where it wrapped, everything the whole page
testSelect(t: ref T)
{
	t.assertseq(nav(t, "open " + DIR + "select.html"), "done " + DIR + "select.html", "load");
	t.assertnil(wr("ctl", "select all"), "select all");
	t.assertseq(rd("selection"), "First paragraph here.\nSecond bold words.\nalpha beta gamma delta", "all");
	t.assertnil(wr("ctl", "select 0 10 2000 50"), "select a drag");
	t.assertseq(rd("selection"), "First paragraph here.\nSecond bold words.", "two paragraphs");
	t.assertnil(wr("ctl", "select 2000 50 0 10"), "select a drag backwards");
	t.assertseq(rd("selection"), "First paragraph here.\nSecond bold words.", "the same, dragged up");
	t.assertnil(wr("ctl", "select word 3 50"), "select a word");
	t.assertseq(rd("selection"), "Second", "the word");
	t.assertnil(wr("ctl", "select 0 90 2000 400"), "select past the end");
	t.assertseq(rd("selection"), "alpha beta gamma delta", "wrapped lines joined by blanks");
	t.assertnil(wr("ctl", "select none"), "select none");
	t.assertseq(rd("selection"), "", "none");
	t.assertsne(wr("ctl", "select 1 2"), nil, "a bad select refused");

	# where it is: the last of the wrapped lines, found and selected,
	# drawn inside the page (a fragment's y is its box's, and was taken
	# as its line's: Find's mark fell lines below the match)
	(ok, r) := sess.findat("delta", -1);
	t.assert(ok, "delta found");
	h := sess.pageheight();
	t.assert(r.min.y >= 80 && r.max.y <= h, sys->sprint("delta's mark %d..%d in the paragraph, the page %d high", r.min.y, r.max.y, h));
	(w, rects) := sess.selection(r.min.add((2, 2)), r.min.add((2, 2)), 1, 0);
	t.assertseq(w, "delta", "the word at delta's mark");
	t.asserteq(len rects, 1, "one rect");
	if(rects != nil)
		t.assert((hd rects).eq(r), sys->sprint("its rect %d,%d %d,%d delta's mark %d,%d %d,%d",
			(hd rects).min.x, (hd rects).min.y, (hd rects).max.x, (hd rects).max.y, r.min.x, r.min.y, r.max.x, r.max.y));
}

# ctl's zoom: the page laid out again at twice the pixels to the CSS
# px, its text drawn twice the size and the same text; a bad ratio
# refused; back at 1, as it was
testZoom(t: ref T)
{
	t.assertseq(nav(t, "open " + DIR + "select.html"), "done " + DIR + "select.html", "load");
	(ok, r) := sess.findat("delta", -1);
	t.assert(ok, "delta found");
	h := sess.pageheight();
	t.assertnil(wr("ctl", "zoom 2"), "zoom 2");
	{
		(ok2, r2) := sess.findat("delta", -1);
		t.assert(ok2, "delta found at 2");
		t.assert(r2.dx() >= 2*r.dx() - 2 && r2.dx() <= 2*r.dx() + 2, sys->sprint("delta %d wide at 2, %d at 1", r2.dx(), r.dx()));
		h2 := sess.pageheight();
		t.assert(h2 >= 2*h - 4 && h2 <= 2*h + 4, sys->sprint("the page %d high at 2, %d at 1", h2, h));
		t.assertnil(wr("ctl", "select all"), "select all");
		t.assertseq(rd("selection"), "First paragraph here.\nSecond bold words.\nalpha beta gamma delta", "the same text");
		t.assertsne(wr("ctl", "zoom x"), nil, "a bad ratio refused");
	} exception e {
	"*" =>
		wr("ctl", "zoom 1");
		raise e;
	}
	# below 1 too, as a browser zooms out
	t.assertnil(wr("ctl", "zoom 0.5"), "zoom 0.5");
	(nil, rh) := sess.findat("delta", -1);
	t.assert(rh.dx() >= r.dx()/2 - 2 && rh.dx() <= r.dx()/2 + 2, sys->sprint("delta %d wide at 0.5, %d at 1", rh.dx(), r.dx()));
	t.assertnil(wr("ctl", "zoom 1"), "zoom 1");
	(nil, r3) := sess.findat("delta", -1);
	t.assert(r3.eq(r), "back as it was");
	t.asserteq(sess.pageheight(), h, "the page's height as it was");
}

# Ruby: an annotation over its base, centred, the line moved down only
# by what does not fit; under with ruby-position; the column as wide as
# the wider.  And text-emphasis marks, whose room the line has.
testRuby(t: ref T)
{
	u := DIR + "ruby.html";
	t.assertseq(nav(t, "open " + u), "done " + u, "load");
	(ok, r) := sess.findat("wide", -1);
	(ok1, r1) := sess.findat("an", -1);
	t.assert(ok && ok1, "a base and its annotation found");
	t.assert(r1.max.y <= r.min.y + 8 && r1.min.y < r.min.y, sys->sprint("the annotation over it: %d-%d, %d-%d", r1.min.y, r1.max.y, r.min.y, r.max.y));
	d := (r1.min.x + r1.max.x) - (r.min.x + r.max.x);
	t.assert(d >= -3 && d <= 3, sys->sprint("centred on it: %d", d));
	(ok, r) = sess.findat("below", -1);
	(ok1, r1) = sess.findat("under", -1);
	t.assert(ok && ok1 && r1.min.y > r.min.y && r1.max.y > r.max.y, "ruby-position: under");
	(nil, r) = sess.findat("before", -1);
	(nil, r1) = sess.findat("after", -1);
	t.assert(r1.min.x - r.max.x >= 100, sys->sprint("a base as wide as its annotation: %d", r1.min.x - r.max.x));
	(nil, r) = sess.findat("first", -1);
	(nil, r1) = sess.findat("second", -1);
	t.asserteq(r1.min.y - r.min.y, 60, "a line with room for its annotation is not moved");
}

# a page wider than the window: scrolled across through ctl, held to
# the page's edges, where it was when come back to, and painted from
# there: what is far to the right shows, a fixed box stays put
testSideways(t: ref T)
{
	w := DIR + "wide.html";
	t.assertseq(nav(t, "open " + w), "done " + w, "load");
	t.assert(sess.pagewidth() >= 3000, sys->sprint("the page %d wide", sess.pagewidth()));
	(ok, r) := sess.findat("corner", -1);
	t.assert(ok, "corner found");
	t.asserteq(r.min.x, 2500, "corner where it was put");
	t.assertnil(wr("ctl", "scroll 1400 2300"), "scroll down and across");
	t.asserteq(sess.scrollx, 2300, "across");
	t.asserteq(sess.scroll, 1400, "down");
	t.assertsne(wr("ctl", "scroll"), nil, "no place refused");
	t.assertsne(wr("ctl", "scroll 1 2 3"), nil, "three refused");
	sess.viewing(2300, 1400);	# as the window says
	b := DIR + "b.html";
	t.assertseq(nav(t, "open " + b), "done " + b, "another page");
	t.asserteq(sess.scrollx, 0, "from its left");
	t.assertseq(nav(t, "back"), "done " + w, "back");
	t.asserteq(sess.scrollx, 2300, "where it was left, across");
	t.asserteq(sess.scroll, 1400, "and down");
	t.assertnil(wr("ctl", "scroll 0"), "a scroll with no x");
	t.asserteq(sess.scrollx, 0, "goes to the left");
}

# the pointer over an element: its :hover rules, a sibling's and what is
# in it; off it, as before; over what no rule asks of, nothing laid out
testHover(t: ref T)
{
	u := DIR + "hover.html";
	t.assertseq(nav(t, "open " + u), "done " + u, "load");
	t.assert(!contains(rd("text"), "submenu"), "a submenu not shown");
	t.assertnil(wr("ctl", "hover 20 8"), "over the first item");
	t.assert(contains(rd("text"), "submenu"), "its submenu shown");
	root := sess.pg.root;
	t.assertnil(wr("ctl", "hover 25 10"), "moved within it");
	t.assert(sess.pg.root == root, "not laid out again");
	t.assertnil(wr("ctl", "hover 450 50"), "over a plain box");
	t.assert(!contains(rd("text"), "submenu"), "the submenu gone");
	root = sess.pg.root;
	t.assertnil(wr("ctl", "hover -1 -1"), "off the page");
	t.assert(sess.pg.root == root, "from a box no rule asks of, not laid out again");
	t.assertsne(wr("ctl", "hover 3"), nil, "one number refused");
}

# the wheel over a box that scrolls scrolls it, to its end and then the
# page; over one whose overflow is hidden, the page
# a click on a scroll marker shows what it marks, and the wheel, once it
# has stopped, leaves a snapping scroller at a snap position
testMarkers(t: ref T)
{
	u := DIR + "marker.html";
	t.assertseq(nav(t, "open " + u), "done " + u, "load");
	t.asserteq(across(), 0, "at its start");
	sess.clickat(50, 10);
	t.asserteq(across(), 400, "the third marker shows the third");
	sess.clickat(30, 10);
	t.asserteq(across(), 200, "the second the second");
	t.assertnil(wr("ctl", "wheel 50 50 130 0"), "wheel");
	for(i := 0; i < 40 && across() != 400; i++)
		sys->sleep(50);
	t.asserteq(across(), 400, "snapped to the nearer when the wheel stops");
}

# an element a click makes fullscreen fills the view, and Escape is the
# person's way out, whatever the page would have
testFullscreen(t: ref T)
{
	if((err := wr("ctl", "scripts on")) != nil)
		t.fatal("scripts on: " + err);
	u := DIR + "full.html";
	t.assertseq(navto(t, "open " + u, u), "done " + u, "load");
	sess.clickat(50, 10);
	for(i := 0; i < 60 && !contains(rd("title"), " in "); i++)
		sys->sleep(50);
	t.assert(contains(rd("title"), "none in true"), "fills the view: " + rd("title"));
	t.asserteq(sess.escape(), 1, "Escape is the view's");
	for(i = 0; i < 60 && !contains(rd("title"), " out "); i++)
		sys->sleep(50);
	t.assert(contains(rd("title"), "none in true out 100"), "left by Escape: " + rd("title"));
	t.asserteq(sess.escape(), 0, "and then nobody's");
	nav(t, "scripts off");
}

# what a page's own script says of itself in its title, once it is done
says(t: ref T, name: string): string
{
	if((err := wr("ctl", "scripts on")) != nil)
		t.fatal("scripts on: " + err);
	u := DIR + name;
	t.assertseq(navto(t, "open " + u, u), "done " + u, "load");
	for(i := 0; i < 200 && !contains(rd("title"), " done"); i++)
		sys->sleep(50);
	s := rd("title");
	nav(t, "scripts off");
	return s;
}

testStandards(t: ref T)
{
	s := says(t, "standards.html");
	want := array[] of {
		"blank=3,4,1,3;", "usersel=none,auto;", "closed=translateX(5px);", "supports=10101011011110010011111111111111111111111111111001;",
		"timeline=150px;", "anchored=0,110;", "drawn=matrix(1, 0, 0, 1, 30, 40);",
		"taint=SecurityError;", "outside=InvalidStateError done",
	};
	for(i := 0; i < len want; i++)
		t.assert(contains(s, want[i]), want[i] + " in " + s);
}

# a video's first frame, its clock and its captions (lib/js/media.js):
# where Chromium has the feature, its answers
testCaptions(t: ref T)
{
	s := says(t, "captions.html");
	want := array[] of {
		"video=64,48,true,true,;", "cues=2,one,0,9,2,end,10,line-left,50,start,true;", "second=40,rl,auto,100;",
		"html=a <b class=\"c\">b</b> &amp; <span title=\"Ann\">c</span>;", "active=1,null,1;", "size=320,240;",
		"moves=true,true;", "told=loadedmetadata,play,playing,seeking,seeked,pause;", "tracks=2,hidden,1;",
		"refused=NotSupportedError; done",
	};
	for(i := 0; i < len want; i++)
		t.assert(contains(s, want[i]), want[i] + " in " + s);
}

# a page that runs to the left of its start scrolls that way, and no other
# what is at a point is the shape there: transformed, with holes for
# pointer-events: none, a use's copy the use
testSvgHit(t: ref T)
{
	s := says(t, "svghit.html");
	want := array[] of {
		"rect=r;", "between=s;", "corner=s;", "circle=c;", "none=s;", "use=u;", "below=p; done",
	};
	for(i := 0; i < len want; i++)
		t.assert(contains(s, want[i]), want[i] + " in " + s);
}

testLeftward(t: ref T)
{
	t.assert(contains(says(t, "leftward.html"), "-200,0,true done"), "scrolled left: " + rd("title"));
}

across(): int
{
	if(sess.pg.scrolls == nil)
		return 0;
	return (hd sess.pg.scrolls).t1;
}

testWheel(t: ref T)
{
	u := DIR + "wheel.html";
	t.assertseq(nav(t, "open " + u), "done " + u, "load");
	t.assertnil(wr("ctl", "wheel 50 50 0 250"), "over the box");
	t.asserteq(sess.scroll, 0, "the page stays");
	t.asserteq(len sess.pg.scrolls, 1, "the box scrolled");
	if(sess.pg.scrolls != nil)
		t.asserteq((hd sess.pg.scrolls).t2, 250, "by that much");
	t.assertnil(wr("ctl", "wheel 50 50 0 250"), "on");
	if(sess.pg.scrolls != nil)
		t.asserteq((hd sess.pg.scrolls).t2, 300, "to its end");
	t.assertnil(wr("ctl", "wheel 50 50 0 70"), "past its end");
	t.asserteq(sess.scroll, 70, "the page's turn");
	t.assertnil(wr("ctl", "wheel 50 150 0 -30"), "over hidden overflow");
	t.asserteq(sess.scroll, 40, "the page");
}

# a page's scripts told of the pointer: over, out, enter and leave with
# what it came from, moves, and a box scrolled by the wheel
testPointerEvents(t: ref T)
{
	if((err := wr("ctl", "scripts on")) != nil)
		t.fatal("scripts on: " + err);
	u := DIR + "pointer.html";
	t.assertseq(navto(t, "open " + u, u), "done " + u, "load");
	sys->sleep(300);
	t.assertnil(wr("ctl", "hover 50 10"), "over bold");
	t.assertnil(wr("ctl", "hover 300 10"), "over the div");
	t.assertnil(wr("ctl", "hover 300 50"), "over the second");
	t.assertnil(wr("ctl", "wheel 20 100 0 60"), "a box scrolled");
	want := array[] of {"ab:mouseover", "a:mouseenter", "ab:mouseenter", "ab:mouseout<a", "ab:mouseleave<a",
		"a:mouseover<ab", "a:mouseleave<b", "b:mouseenter<a", "at300,50", "scrolled60"};
	s := "";
	for(i := 0; i < 50 && !contains(s, "scrolled"); i++) {
		sys->sleep(50);
		s = rd("text");
	}
	for(i = 0; i < len want; i++)
		t.assert(contains(s, want[i]), want[i] + " in " + s);
	t.assert(!contains(s, "a:mouseleave<ab"), "not left for what is in it");
	nav(t, "scripts off");
}

# :target follows a #fragment within a page shown already
testTarget(t: ref T)
{
	u := DIR + "target.html";
	t.assertseq(nav(t, "open " + u), "done " + u, "load");
	t.assert(!contains(rd("text"), "one here"), "neither shown");
	t.assertseq(nav(t, "open " + u + "#one"), "done " + u + "#one", "to the first");
	t.assert(contains(rd("text"), "one here"), "the first shown");
	t.assertseq(nav(t, "open " + u + "#two"), "done " + u + "#two", "to the second");
	t.assert(contains(rd("text"), "two here") && !contains(rd("text"), "one here"), "the second alone");
}

# ctl's history n and the history file: three pages opened, two back
# in one step to the first, the two after it forward of it in the
# order they were opened; two forward again; too far refused
testHistoryJump(t: ref T)
{
	a := DIR + "a.html";
	b := DIR + "b.html";
	c := DIR + "select.html";
	for(l := a :: b :: c :: nil; l != nil; l = tl l)
		t.assertseq(nav(t, "open " + hd l), "done " + hd l, "open " + hd l);
	h := rd("history");
	t.assert(contains(h, "-2 " + a + "\n-1 " + b + "\n0 " + c + "\n"), "three opened: " + h);
	t.assertseq(nav(t, "history -2"), "done " + a, "two back");
	t.assertseq(chomp(rd("url")), a, "the first");
	h = rd("history");
	t.assert(contains(h, "0 " + a + "\n1 " + b + "\n2 " + c + "\n"), "two back: " + h);
	t.assertseq(nav(t, "history 2"), "done " + c, "two forward");
	h = rd("history");
	t.assert(contains(h, "-2 " + a + "\n-1 " + b + "\n0 " + c + "\n"), "two forward: " + h);
	t.assert(!contains(h, "\n1 "), "nothing forward: " + h);
	t.assertsne(wr("ctl", "history 1"), nil, "past the end refused");
	t.assertsne(wr("ctl", "history -99"), nil, "before the start refused");
}

# navto, its answer sent on c, so a test can wait for it with a limit
navasync(c: chan of string, cmd, url: string)
{
	ev := sys->open(MNT + "/event", Sys->OREAD);
	if(ev == nil || wr("ctl", cmd) != nil) {
		c <-= "cannot";
		return;
	}
	buf := array[1024] of byte;
	for(;;) {
		n := sys->read(ev, buf, len buf);
		if(n <= 0) {
			c <-= "event: eof";
			return;
		}
		e := chomp(string buf[0:n]);
		if(e == "done " + url || e == "error " + url) {
			c <-= e;
			return;
		}
	}
}

# scripts on or off: the page showing is loaded again with them or
# without, and that is waited for (its done must not answer the next)
scripts(t: ref T, v: string)
{
	# as they are already: nothing is loaded again, and no done comes
	# (a tree whose user had saved "scripts on" waited here for ever)
	if(contains(rd("settings"), "scripts " + v + "\n"))
		return;
	u := chomp(rd("url"));
	e := navto(t, "scripts " + v, u);
	if(e != "done " + u)
		t.fatal("scripts " + v + ": " + e);
}

ticker(c: chan of int, ms: int)
{
	sys->sleep(ms);
	alt {
	c <-= 1 =>
		;
	* =>
		;
	}
}

# A page left as soon as it is shown, while its script engine is still
# loading: the realm is killed, and only the realm (it killed every
# other process of the browser's, these files' server among them)
testLeaveEarly(t: ref T)
{
	scripts(t, "on");
	for(i := 0; i < 3; i++) {
		wr("ctl", "open " + DIR + "busy.html");
		for(j := 0; j < 200; j++) {
			st := rd("status");
			if(!prefix(st, "loading " + DIR) || prefix(st, "loading images"))
				break;
			sys->sleep(5);
		}
		c := chan of string;
		spawn navasync(c, "open " + DIR + "b.html", DIR + "b.html");
		tick := chan of int;
		spawn ticker(tick, 20000);
		alt {
		e := <-c =>
			t.assertseq(e, "done " + DIR + "b.html", sys->sprint("left early, %d: the next page loads", i));
		<-tick =>
			t.fatal(sys->sprint("left early, %d: the next page did not load in 20 s", i));
		}
	}
	t.assertseq(rd("title"), "Page B\n", "the files still answer");
	scripts(t, "off");
}

testPosted(t: ref T)
{
	t.assertseq(postname, "fs", "posted as fs");
	c := chan of string;
	spawn otherns(c);
	t.assertseq(<-c, "Page B\n", "title through the posted file");
}

otherns(c: chan of string)
{
	sys->pctl(Sys->FORKNS, nil);
	sys->unmount(nil, MNT);
	fd := sys->open("#scharontest/" + postname, Sys->ORDWR);
	if(fd == nil) {
		c <-= sys->sprint("open: %r");
		return;
	}
	if(sys->mount(fd, nil, MNT, Sys->MREPL, nil) < 0) {
		c <-= sys->sprint("mount: %r");
		return;
	}
	c <-= rd("title");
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

	sys->pctl(Sys->FORKNS, nil);
	disp = Display.allocate(nil);
	browser = load Browser Browser->PATH;
	charonfs = load Charonfs Charonfs->PATH;
	if(browser == nil || charonfs == nil) {
		sys->fprint(sys->fildes(2), "cannot load: %r\n");
		raise "fail:load";
	}
	if((err := browser->init(disp)) != nil || (err = charonfs->init()) != nil) {
		sys->fprint(sys->fildes(2), "init: %s\n", err);
		raise "fail:init";
	}
	s := sess = Session.new(800, 600);
	if((err = charonfs->serve(browser, s, disp, MNT)) != nil) {
		sys->fprint(sys->fildes(2), "serve: %s\n", err);
		raise "fail:serve";
	}

	(posted, perr) := charonfs->post("charontest");
	if(perr != nil)
		sys->fprint(sys->fildes(2), "post: %s\n", perr);
	postname = posted;

	run("Open", testOpen);
	run("Links", testLinks);
	run("InlineBox", testInlineBox);
	run("History", testHistory);
	run("Fragment", testFragment);
	run("Find", testFind);
	run("Scroll", testScroll);
	run("BackPlace", testBackPlace);
	run("Image", testImage);
	run("Forms", testForms);
	run("Disabled", testDisabled);
	run("NoAction", testNoAction);
	run("Refresh", testRefresh);
	run("Unreachable", testUnreachable);
	run("LeaveBusy", testLeaveBusy);
	run("ImageBusy", testImageBusy);
	run("ImageTasks", testImageTasks);
	run("Bars", testBars);
	run("Lazy", testLazy);
	run("Select", testSelect);
	run("Zoom", testZoom);
	run("HistoryJump", testHistoryJump);
	run("Sideways", testSideways);
	run("Ruby", testRuby);
	run("Hover", testHover);
	run("PointerEvents", testPointerEvents);
	run("Target", testTarget);
	run("Wheel", testWheel);
	run("Markers", testMarkers);
	run("Fullscreen", testFullscreen);
	run("Standards", testStandards);
	run("Captions", testCaptions);
	run("SvgHit", testSvgHit);
	run("Leftward", testLeftward);
	run("LeaveEarly", testLeaveEarly);
	run("Posted", testPosted);
	run("VerticalBox", testVerticalBox);
	run("Anchors", testAnchors);
	run("Console", testConsole);
	run("LeftPageFreed", testLeftPageFreed);

	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
