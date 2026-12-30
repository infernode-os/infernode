implement CharonFrames;

#
# charon_frames base other - a page's frames as pages of their own
# (docs/CHARON-FRAMES.md, stage 1), driven through a browser session as
# Charon's window drives one.  base is a site's address and other
# another's; tests/host/charon_frames_test.sh serves both and reads the
# PASS and FAIL lines.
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
include "web/browser.m";
	browser: Browser;
	Session: import browser;

CharonFrames: module
{
	init:	fn(ctxt: ref Draw->Context, args: list of string);
};

display: ref Display;
W: con 400;
H: con 300;

ok(is: int, what: string)
{
	if(is)
		sys->print("PASS: %s\n", what);
	else
		sys->print("FAIL: %s\n", what);
}

eq(got, want, what: string)
{
	if(got == want)
		sys->print("PASS: %s\n", what);
	else
		sys->print("FAIL: %s: got '%s', want '%s'\n", what, got, want);
}

# until nothing of s is loading
settled(s: ref Session)
{
	quiet := 0;
	for(i := 0; i < 300 && quiet < 5; i++) {
		if(loading(s))
			quiet = 0;
		else
			quiet++;
		sys->sleep(30);
	}
}

loading(s: ref Session): int
{
	if(len s.status >= 7 && s.status[0:7] == "loading")
		return 1;
	for(l := s.frames; l != nil; l = tl l)
		if(loading((hd l).s))
			return 1;
	return 0;
}

visit(url: string): ref Session
{
	s := Session.new(W, H);
	s.open(url);
	settled(s);
	return s;
}

# the frames of s, in the order of their elements
frames(s: ref Session): array of ref Browser->Frame
{
	a := array[len s.frames] of ref Browser->Frame;
	n := 0;
	for(l := s.frames; l != nil; l = tl l)
		a[n++] = hd l;
	for(i := 1; i < n; i++)
		for(j := i; j > 0 && a[j].node < a[j-1].node; j--)
			(a[j], a[j-1]) = (a[j-1], a[j]);
	return a;
}

text(s: ref Session): string
{
	t := s.text();
	while(len t > 0 && t[len t - 1] == '\n')
		t = t[0:len t - 1];
	return t;
}

# the colour at a point of the view, as 0xRRGGBB
pixel(s: ref Session, x, y: int): int
{
	im := display.newimage(((0, 0), (W, H)), Draw->RGB24, 0, Draw->White);
	for(i := 0; i < 20 && !s.paint(im, (s.scrollx, s.scroll)); i++)
		sys->sleep(100);
	b := array[3] of byte;
	im.readpixels(((x, y), (x + 1, y + 1)), b);
	return int b[2] << 16 | int b[1] << 8 | int b[0];
}

# the middle of a frame, or of what the page of s has at node n
mid(s: ref Session, n: int): (int, int)
{
	(nil, r) := s.boxof(n);
	return ((r.min.x + r.max.x) / 2, (r.min.y + r.max.y) / 2);
}

byid(s: ref Session, id: string): int
{
	d := s.pg.doc;
	for(i := 1; i < d.n; i++)
		if(d.nodes[i].kind == Dom->Element)
			for(l := d.nodes[i].attrs; l != nil; l = tl l)
				if((hd l).t0 == "id" && (hd l).t1 == id)
					return i;
	return 0;
}

# a click on what has this id in frame f, through the window's page
clickin(s: ref Session, f: ref Browser->Frame, id: string): string
{
	(nil, r) := s.boxof(f.node);
	(x, y) := mid(f.s, byid(f.s, id));
	return s.clickat(r.min.x + x - f.s.scrollx, r.min.y + y - f.s.scroll);
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	draw = load Draw Draw->PATH;
	browser = load Browser Browser->PATH;
	if(browser == nil) {
		sys->print("FAIL: load browser: %r\n");
		raise "fail:load";
	}
	display = Display.allocate(nil);
	if(display == nil) {
		sys->print("FAIL: no display: %r\n");
		raise "fail:display";
	}
	if((err := browser->init(display)) != nil) {
		sys->print("FAIL: %s\n", err);
		raise "fail:init";
	}
	base := hd tl args;
	other := hd tl tl args;

	navigation(base);
	scrolling(base);
	targets(base);
	refused(base, other);
	forms(base);
	cookies(base, other);
	many(base);
	scripts(base);
	reach(base, other);
	run(base, other);
	sys->print("DONE\n");
}

navigation(base: string)
{
	s := visit(base + "/outer");
	fl := frames(s);
	ok(len fl == 2, "a page's two frames are pages of their own");
	if(len fl != 2)
		return;
	eq(text(fl[0].s), "one\nnext", "the first shows its page");
	eq(text(fl[1].s), "words of its own", "a srcdoc frame shows what the element says");
	ok(pixel(s, 60, 60) == 16r00FF00, "a frame's page is drawn in its box");
	eq(s.linkat(30, 30), base + "/two", "a link in a frame is found from the window");
	err := clickin(s, fl[0], "next");
	settled(s);
	eq(err, "", "a link in a frame clicked");
	eq(text(fl[0].s), "two", "... and the frame goes there");
	eq(s.url, base + "/outer", "... and its page stays");
	ok(pixel(s, 60, 60) == 16r0000FF, "... and it is drawn");
	eq(s.goback(), "", "Back");
	settled(s);
	eq(text(fl[0].s), "one\nnext", "... takes the frame back, not the page");
	eq(s.goforward(), "", "Forward");
	settled(s);
	eq(text(fl[0].s), "two", "... and there again");
	(in, o) := s.within(30, 30);
	ok(in == fl[0].s && o.eq((10, 10)), sys->sprint("within gives the frame and where its page begins (%d %d)", o.x, o.y));
	s.open(base + "/two");
	settled(s);
	ok(s.frames == nil && fl[0].s.pg == nil, "a page left, its frames are closed");
	s.close();
}

scrolling(base: string)
{
	s := visit(base + "/tall");
	fl := frames(s);
	if(len fl != 1) {
		ok(0, "the tall frame");
		return;
	}
	ok(pixel(s, 60, 60) == 16rFF0000, "a tall frame shows its top");
	took := s.wheel(60, 60, 0, 150);
	ok(took && fl[0].s.scroll == 150, sys->sprint("the wheel over it scrolls it (%d)", fl[0].s.scroll));
	ok(pixel(s, 60, 60) == 16r0000FF, "... and it is drawn as scrolled");
	s.wheel(60, 60, 0, 10000);
	took = s.wheel(60, 60, 0, 150);
	ok(!took, "at its end the wheel is the page's");
	s.resize(300, 300);
	ok(pixel(s, 60, 60) != 16rFFFFFF && fl[0].s.width == 130, sys->sprint("a window made narrower makes a frame of a share of it narrower (%d)", fl[0].s.width));
	s.close();
}

targets(base: string)
{
	s := visit(base + "/targets");
	fl := frames(s);
	if(len fl != 3) {
		ok(0, sys->sprint("three frames (%d)", len fl));
		return;
	}
	s.click(byid(s, "named"));
	settled(s);
	eq(text(fl[0].s), "two", "a link with a frame's name as target opens there");
	eq(clickin(s, fl[2], "top"), "the frame may not open that (its sandbox)", "a sandboxed frame's link may not have the window");
	eq(s.url, base + "/targets", "... which stays");
	clickin(s, fl[1], "top");
	settled(s);
	eq(s.url, base + "/two", "a frame's link for _top has the window");
	s.close();
}

refused(base, other: string)
{
	paths := array[] of {
		("/xfo?deny", 0, 0), ("/xfo?sameorigin", 1, 0), ("/xfo?SAMEORIGIN,sameorigin", 1, 0),
		("/xfo?sameorigin,deny", 0, 0), ("/xfo?nonsense", 1, 1),
		("/csp?'none'", 0, 0), ("/csp?'self'", 1, 0), ("/csp?*", 1, 1), ("/csp?http:", 1, 1),
		("/csp?https:", 0, 0), ("/csp?" + base, 1, 1), ("/both", 1, 1),
	};
	for(i := 0; i < len paths; i++) {
		(p, own, their) := paths[i];
		for(k := 0; k < 2; k++) {
			(from, want) := (base, own);
			if(k)
				(from, want) = (other, their);
			s := visit(base + "/frame?" + from + p);
			fl := frames(s);
			got := len fl == 1 && text(fl[0].s) == "framed";
			w := "shown";
			if(!want)
				w = "not shown";
			whose := "its own site's";
			if(k)
				whose = "another site's";
			ok(got == want, sys->sprint("%s page with %s is %s", whose, p[1:], w));
			s.close();
		}
	}
}

forms(base: string)
{
	s := visit(base + "/formframe");
	s.gateon();
	fl := frames(s);
	if(len fl != 2) {
		ok(0, "two frames with forms");
		return;
	}
	err := clickin(s, fl[0], "go");
	settled(s);
	eq(err, "form not sent: a post needs the user's approval (request)", "a gated window's frame posts nothing unasked");
	s.byperson();
	err = clickin(s, fl[0], "go");
	s.approve(nil);
	settled(s);
	eq(text(fl[0].s), "posted a=1", "a person's click in the window sends it, in the frame");
	s.byperson();
	eq(clickin(s, fl[1], "go"), "form not sent: the frame's sandbox lets it send none", "a sandboxed frame sends no form");
	s.approve(nil);
	s.close();
}

cookies(base, other: string)
{
	s := visit(base + "/setcookie");
	s.close();
	s = visit(other + "/setcookie");
	s.close();
	s = visit(base + "/frame?" + base + "/cookie");
	fl := frames(s);
	if(len fl == 1)
		eq(text(fl[0].s), "c=1", "a frame of the page's own site has its cookies");
	s.close();
	s = visit(base + "/frame?" + other + "/cookie");
	fl = frames(s);
	if(len fl == 1)
		eq(text(fl[0].s), "none", "another site's frame has none");
	s.close();
	s = visit(base + "/frame?" + base + "/hop?" + other + "/cookie");
	fl = frames(s);
	if(len fl == 1)
		eq(text(fl[0].s), "none", "nor one that came there by a redirection of the page's own site");
	s.close();
}

many(base: string)
{
	s := visit(base + "/many");
	ok(len s.frames == 16, sys->sprint("of twenty frames sixteen are pages of their own (%d)", len s.frames));
	green := 0;
	im := display.newimage(((0, 0), (W, H)), Draw->RGB24, 0, Draw->White);
	for(k := 0; k < 20 && !s.paint(im, (0, 0)); k++)
		sys->sleep(100);
	b := array[3] of byte;
	for(i := 0; i < 20; i++) {
		(x, y) := (i % 10 * 40 + 37, i / 10 * 40 + 34);
		im.readpixels(((x, y), (x + 1, y + 1)), b);
		if(int b[1] == 255 && int b[0] == 0)
			green++;
	}
	ok(green == 20, sys->sprint("and all twenty are drawn (%d)", green));
	s.close();
	s = visit(base + "/nest?0");
	n := 0;
	for(c := s; c.frames != nil; c = (hd c.frames).s)
		n++;
	ok(n == 3, sys->sprint("frames in frames go three deep (%d)", n));
	s.close();
}

scripts(base: string)
{
	s := Session.new(W, H);
	s.configure("scripts on");
	s.open(base + "/scripted");
	settled(s);
	sys->sleep(1500);
	settled(s);
	fl := frames(s);
	ok(len fl == 2, sys->sprint("a script took one frame out and put one in (%d)", len fl));
	if(len fl == 2) {
		eq(text(fl[0].s), "two", "a frame whose src a script changed is sent there");
		eq(text(fl[1].s), "script did not run", "a frame's own scripts do not run");
	}
	s.close();
	s.configure("scripts off");
}

# what a page's scripts have of its frames: reach.html says it line by line
reach(base, other: string)
{
	reported(base + "/reach?" + other, 1);
}

# and of the scripts in them, run in the page's engine: run.html
run(base, other: string)
{
	Session.new(W, H).configure("framescripts same");
	reported(base + "/run?" + other, 0);
	Session.new(W, H).configure("framescripts off");
}

# a page that says what it found line by line
reported(url: string, drawn: int)
{
	s := Session.new(W, H);
	s.configure("scripts on");
	s.open(url);
	lines: list of string;
	for(i := 0; i < 600; i++) {
		sys->sleep(200);
		(nil, lines) = sys->tokenize(s.text(), "\n");
		for(l := lines; l != nil; l = tl l)
			if(hd l == "END")
				break;
		if(l != nil)
			break;
	}
	ok(i < 600, "the page's scripts ended");
	for(; lines != nil; lines = tl lines)
		if(len hd lines > 6 && ((hd lines)[0:6] == "PASS: " || (hd lines)[0:6] == "FAIL: "))
			sys->print("%s\n", hd lines);
	if(drawn)
		ok(pixel(s, 340, 240) == 16rFF00FF, "what its scripts put in a frame is drawn");
	s.close();
	s.configure("scripts off");
}
