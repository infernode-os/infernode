implement CharonBatch;

#
# charonbatch - render many pages in one emu, for conformance runs.
#
#	charonbatch width height list
#
# list has a line "url outimg" per page, or "url outimg -d" to print
# the page's box tree on stderr too (to compare a page laid out after
# others with the same page alone), or "url outimg -s" to load it in a
# browser session with its scripts run: painted once it has loaded and
# its root has no class reftest-wait (WPT's signal), or after 9 s;
# what it asks of the user's hand meanwhile (WPT's test_driver, by
# tools/ref/testdriver-vendor.js) is done to it; "-p" and "-sp" are the
# same for print, the image its pages one under another (WPT's paper, 5
# inches by 3 with margins of half an inch) and outimg.pages a line
# "width height" for each.  Each page is laid out for a
# width x height viewport and that viewport is written to outimg as an
# image(6).  One line goes to stdout per page, "ok outimg <ms>" or
# "fail outimg <reason>", so a driver can resume after a crash or a
# hang (tools/wpt-reftest.py does).  Halts emu when done.
#

include "sys.m";
	sys: Sys;
include "draw.m";
	draw: Draw;
	Display, Image, Rect, Point: import draw;
include "bufio.m";
	bufio: Bufio;
	Iobuf: import bufio;
include "web/dom.m";
	dom: Dom;
	Doc: import dom;
include "web/css.m";
include "web/style.m";
include "outlinefont.m";
include "web/fonts.m";
include "web/layout.m";
	layout: Layout;
include "animimage.m";
include "web/page.m";
	page: Page;
	Pg: import page;
include "web/print.m";
include "web/browser.m";
	browser: Browser;
	Session: import browser;

CharonBatch: module
{
	init:	fn(nil: ref Draw->Context, args: list of string);
};

Command: module
{
	init:	fn(nil: ref Draw->Context, args: list of string);
};

framescripts := "same";

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	draw = load Draw Draw->PATH;
	bufio = load Bufio Bufio->PATH;
	stdout := sys->fildes(1);
	harness := 0;	# -j: testharness.js tests (tools/ref/wptjs.py): each line "url number -seconds"
	if(len args == 6 && len hd tl args > 2 && (hd tl args)[0:2] == "-f") {	# (-fsame: frames' scripts: wptjs.py)
		framescripts = (hd tl args)[2:];
		args = tl args;
	}
	if(len args == 5 && hd tl args == "-j") {
		harness = 1;
		args = tl args;
	}
	if(len args != 4) {
		sys->fprint(sys->fildes(2), "usage: charonbatch [-j] width height list\n");
		halt();
		return;
	}
	w := int hd tl args;
	h := int hd tl tl args;
	lfile := hd tl tl tl args;
	# animations as a reftest's screenshot has them: a few frames
	# after the page loads (style(2)'s /env/animtime)
	# (a testharness.js test watches them run)
	if(!harness && (af := sys->create("/env/animtime", Sys->OWRITE, 8r666)) != nil)
		sys->fprint(af, "0.1");
	af = nil;
	disp := Display.allocate(nil);
	page = load Page Page->PATH;
	err := "no display or page module";
	if(disp != nil && page != nil)
		err = page->init(disp);
	if(err != nil) {
		sys->fprint(sys->fildes(2), "charonbatch: cannot start: %s\n", err);
		halt();
		return;
	}
	startwebfs();
	f := bufio->open(lfile, Bufio->OREAD);
	if(f == nil) {
		sys->fprint(sys->fildes(2), "charonbatch: %s: %r\n", lfile);
		halt();
		return;
	}
	img := disp.newimage(Rect((0, 0), (w, h)), Draw->XRGB32, 0, Draw->White);
	while((l := f.gets('\n')) != nil) {
		(n, fl) := sys->tokenize(l, " \t\n");
		if(n != 2 && !(n == 3 && (hd tl tl fl)[0] == '-'))
			continue;
		url := hd fl;
		out := hd tl fl;
		t0 := sys->millisec();
		e: string;
		opt := "";
		if(n == 3)
			opt = hd tl tl fl;
		if(harness)
			e = harnessed(disp, url, w, h, int opt[1:] * 1000);
		else if(opt == "-s" || opt == "-sp")
			e = scripted(disp, img, url, out, w, h, opt == "-sp");
		else
			e = render(disp, img, url, out, w, h, opt);
		if(e != nil)
			sys->fprint(stdout, "fail %s %s\n", out, e);
		else
			sys->fprint(stdout, "ok %s %d\n", out, sys->millisec() - t0);
	}
	halt();
}

# a page printed, on WPT's paper
printed(disp: ref Display, pg: Page, p: ref Pg, out: string): string
{
	# (a session's page is of the browser's own modules, whose class
	# names are numbered apart)
	print := load Print Print->PATH;
	if(print == nil)
		return sys->sprint("load print: %r");
	if((err := print->init(pg)) != nil)
		return err;
	l := print->pages(p, 480.0, 288.0, 48.0, 100);
	(w, h) := (1, 0);
	s := "";
	for(k := l; k != nil; k = tl k) {
		r := (hd k).r;
		if(r.dx() > w)
			w = r.dx();
		h += r.dy();
		s += sys->sprint("%d %d\n", r.dx(), r.dy());
	}
	if(h == 0)
		return "no pages";
	img := disp.newimage(Rect((0, 0), (w, h)), Draw->XRGB32, 0, Draw->White);
	if(img == nil)
		return sys->sprint("pages: %r");
	y := 0;
	for(k = l; k != nil; k = tl k) {
		r := (hd k).r;
		img.draw(Rect((0, y), (r.dx(), y + r.dy())), hd k, nil, r.min);
		y += r.dy();
	}
	fd := sys->create(out + ".pages", Sys->OWRITE, 8r644);
	if(fd != nil)
		sys->fprint(fd, "%s", s);
	return writeimg(img, out);
}

render(disp: ref Display, img: ref Draw->Image, url, out: string, w, h: int, opt: string): string
{
	{
		(p, err) := page->open(url, w, h);
		if(p == nil)
			return err;
		if(opt == "-p")
			return printed(disp, page, p, out);
		img.draw(img.r, disp.white, nil, (0, 0));
		p.paint(img, Point(0, fragscroll(p, url)));
		if(opt == "-d") {
			if(layout == nil) {
				layout = load Layout Layout->PATH;
				layout->init(disp);
			}
			sys->fprint(sys->fildes(2), "%s", layout->dump(p.root));
		}
		return writeimg(img, out);
	} exception e {
	"*" =>
		return "exception: " + e + where();
	}
}

# a page with its scripts, in a session of its own
scripted(disp: ref Display, img: ref Draw->Image, url, out: string, w, h, paged: int): string
{
	if(browser == nil) {
		browser = load Browser Browser->PATH;
		dom = load Dom Dom->PATH;
		if(browser == nil || dom == nil)
			return sys->sprint("load browser: %r");
		if((err := browser->init(disp)) != nil)
			return err;
	}
	s := Session.new(w, h);
	{
		s.configure("scripts on");
		s.configure("framescripts " + framescripts);
		ev := s.listen();
		donec := chan[1] of string;
		quit := chan of int;
		last := array[2] of {sys->millisec(), 0};	# the last event's time; loaded
		spawn waitdone(ev, donec, quit, last);
		s.open(url);
		e: string;
		tc := chan of int;
		spawn timer(tc, 10000);
		alt {
		e = <-donec =>
			;
		<-tc =>
			e = "error: not loaded in 10 s";
		}
		if(e[0] == 'e') {
			finish(s, ev, quit);
			return e;
		}
		# its scripts run after "done": "loaded" once they have and the
		# window's load event has been dispatched (WPT's own wait)
		# (15 s: a whole run's eight batches at once can hold a page's
		# scripts for seconds; given 5 s, a page now and then was painted
		# before its scripts had changed it)
		for(t := 0; last[1] == 0 && t < 15000; t += 10)
			sys->sleep(10);
		if(last[1] == 0)
			sys->fprint(sys->fildes(2), "charonbatch: %s: no load event in 15 s\n", url);
		# WPT's reftest-wait: the test says when it is ready (and is
		# given ten seconds in all by WPT too: one of 26 workers takes
		# eight)
		handled := 0;
		for(t = 0; t < 9000; t += 20) {
			p := s.pg;
			if(p == nil || p.doc == nil)
				break;
			r := p.doc.root();
			if(r == 0 || !hasword(p.doc.attr(r, "class"), "reftest-wait") &&
			   !hasword(p.doc.attr(r, "class"), "test-wait"))
				break;
			handled = hand(s, url, handled);
			sys->sleep(20);
		}
		# images its scripts asked for, come (a browser's load event
		# waits for them)
		for(t = 0; s.fetching > 0 && t < 5000; t += 20)
			sys->sleep(20);
		# what its load event's handlers changed, laid out: painted when
		# nothing has changed for a frame or two
		t0 := sys->millisec();
		while(sys->millisec() - t0 < 1000 && sys->millisec() - last[0] < 50 ||
		      s.fetching > 0 && sys->millisec() - t0 < 5000)	# (and the images of that)
			sys->sleep(10);
		if(paged) {
			# (a painting makes the frames' pictures, which printing takes)
			for(t = 0; !s.paint(img, Point(0, 0)) && t < 5000; t += 20)
				sys->sleep(20);
			e = printed(disp, browser->pagemod(), s.pg, out);
			finish(s, ev, quit);
			return e;
		}
		# paint gives up while a script holds the page: again, as the
		# window would at its next update
		painted := 0;
		for(t = 0; !painted && t < 5000; t += 20) {
			img.draw(img.r, disp.white, nil, (0, 0));
			at := Point(s.scrollx, viewy(s, img.r.dy()));
			s.advance(img.r.addpt(at));	# (pictures that move)
			painted = s.paint(img, at);
			late := s.fetching > 0;	# (asked before the sleep: one that comes in it was not painted)
			sys->sleep(20);
			if(painted && (late || s.fetching > 0)) {
				# painting laid out what the scripts had changed, and
				# that shows images not yet sent for (a canvas's drawing)
				for(t1 := 0; s.fetching > 0 && t1 < 5000; t1 += 20)
					sys->sleep(20);
				painted = 0;
			}
		}
		finish(s, ev, quit);
		if(!painted)
			return "not painted: its scripts held the page";
		return writeimg(img, out);
	} exception x {
	"*" =>
		s.close();
		page->set("scripts off");
		return "exception: " + x + where();
	}
}

# a testharness.js test, in a session of its own, until its results have
# been posted (testharnessreport.js says so on the console) or ms are up
harnessed(disp: ref Display, url: string, w, h, ms: int): string
{
	if(browser == nil) {
		browser = load Browser Browser->PATH;
		dom = load Dom Dom->PATH;
		if(browser == nil || dom == nil)
			return sys->sprint("load browser: %r");
		if((err := browser->init(disp)) != nil)
			return err;
	}
	browser->maxtask = 85000;	# (some pages are thousands of tests in one task)
	s := Session.new(w, h);
	e := "no result";
	{
		s.configure("scripts on");
		s.configure("framescripts " + framescripts);
		s.open(url);
		t0 := sys->millisec();
		handled := 0;
		pg: ref Pg;
	Wait:	while(sys->millisec() - t0 < ms) {
			sys->sleep(10);
			if((p := s.pg) == nil)
				continue;
			if(p != pg) {	# (a page the test went to)
				pg = p;
				handled = 0;
			}
			for(l := p.console; l != nil; l = tl l)
				if(hd l == "WPTDONE") {
					e = nil;
					said(tl l);
					break Wait;
				}
			handled = hand(s, url, handled);
		}
	} exception x {
	"*" =>
		e = "exception: " + x + where();
	}
	s.close();
	page->set("scripts off");
	return e;
}

# results the page could post nowhere, which it said on its console:
# printed, for wptjs.py to read (l: newest first)
said(l: list of string)
{
	if(l == nil || hd l != "WPTEND")
		return;
	r: list of string;
	for(; l != nil; l = tl l) {
		r = hd l :: r;
		if(hd l == "WPTRESULT")
			break;
	}
	for(; r != nil; r = tl r)
		sys->print("%s\n", hd r);
}

# what the page's console has asked for since n were done ("TESTDRIVER
# key op x y ...", viewport coordinates): done, and the page told so by
# its server; how many are done now
hand(s: ref Session, url: string, n: int): int
{
	todo: list of list of string;
	i := 0;
	asked := 0;
	for(l := s.pg.console; l != nil; l = tl l) {
		(nf, f) := sys->tokenize(hd l, " ");
		if(nf >= 5 && hd f == "TESTDRIVER") {
			todo = tl f :: todo;
			asked++;
		}
	}
	for(; todo != nil; todo = tl todo) {
		if(i++ < n)
			continue;
		(key, f) := (hd hd todo, tl hd todo);
		op := hd f;
		x := int hd tl f + s.scrollx;
		y := int hd tl tl f + viewy(s, s.height);
		f = tl tl tl f;
		case op {
		"hover" =>
			s.hover(x, y);
		"press" =>
			s.press(x, y);
		"release" =>
			s.press(-1, -1);
		"click" =>
			s.clickat(x, y);
		"key" =>	# (x: the key, or several, y: how)
			for((nil, kl) := sys->tokenize(hd tl tl hd todo, ","); kl != nil; kl = tl kl)
				s.key(int hd kl, int hd tl tl tl hd todo);
		"button" =>	# (how, and which)
			if(len f == 2)
				s.button(int hd f, int hd tl f, x, y);
		"touch" =>	# (how, and which finger)
			if(len f == 2)
				s.touch(int hd f, int hd tl f, x, y);
		"wheel" =>
			if(len f == 2 && !s.wheel(x, y, int hd f, int hd tl f))
				s.scrollto(s.scrollx + int hd f, viewy(s, s.height) + int hd tl f);
		}
		said := "";
		if(op == "role" || op == "label") {	# (x: the element's mark)
			d := s.pg.doc;
			for(n := 1; n < d.n; n++)
				if(d.nodes[n].kind == Dom->Element && d.attr(n, "data-charon-asked") == hd tl tl hd todo) {
					(r, nil) := s.dom(n, op);
					for(i := 0; i < len r && r[i] != '\n'; i++)
						said += sys->sprint("%x.", r[i]);
				}
		}
		told(url, "/_testdriver/done/" + key + "/" + said);
	}
	return asked;
}

# path fetched from url's server, its answer let go
told(url, path: string)
{
	for(i := 0; i < len url && (i < 8 || url[i] != '/'); i++)
		;
	fd := sys->open("/mnt/web/clone", Sys->OREAD);
	buf := array[128] of byte;
	if(fd == nil || (n := sys->read(fd, buf, len buf)) <= 0)
		return;
	(nil, l) := sys->tokenize(string buf[0:n], " \n");
	dir := "/mnt/web/" + hd l;
	ctl := sys->open(dir + "/ctl", Sys->OWRITE);
	if(ctl == nil || sys->fprint(ctl, "url %s", url[0:i] + path) < 0)
		return;
	b := sys->open(dir + "/body", Sys->OREAD);
	if(b != nil)
		sys->read(b, buf, len buf);
}

# the session let go, its listener stopped, and the pages after
# rendered without scripts again (the setting is the engine's)
finish(s: ref Session, ev: chan of string, quit: chan of int)
{
	s.unlisten(ev);
	s.close();
	quit <-= 1;
	page->set("scripts off");
}

# the first "done" or "error" a session says; the rest are let go
waitdone(ev: chan of string, donec: chan of string, quit: chan of int, last: array of int)
{
	said := 0;
	for(;;) alt {
	e := <-ev =>
		last[0] = sys->millisec();
		if(len e >= 6 && e[0:6] == "loaded")
			last[1] = 1;
		if(!said && (len e >= 4 && e[0:4] == "done" || len e >= 5 && e[0:5] == "error")) {
			said = 1;
			donec <-= e;
		}
	<-quit =>
		return;
	}
}

timer(c: chan of int, ms: int)
{
	sys->sleep(ms);
	alt {
	c <-= 1 =>
		;
	* =>
		;
	}
}

hasword(s, w: string): int
{
	(nil, l) := sys->tokenize(s, " \t\n\r\f");
	for(; l != nil; l = tl l)
		if(hd l == w)
			return 1;
	return 0;
}

writeimg(img: ref Draw->Image, out: string): string
{
	{
		fd := sys->create(out, Sys->OWRITE, 8r644);
		if(fd == nil)
			return sys->sprint("create: %r");
		# uncompressed: the host side reads thousands of these
		hdr := sys->sprint("%11s %11d %11d %11d %11d ", "x8r8g8b8", img.r.min.x, img.r.min.y, img.r.max.x, img.r.max.y);
		buf := array[img.r.dx() * img.r.dy() * 4] of byte;
		if(img.readpixels(img.r, buf) < 0)
			return sys->sprint("readpixels: %r");
		if(sys->write(fd, array of byte hdr, len hdr) != len hdr || sys->write(fd, buf, len buf) != len buf)
			return sys->sprint("write: %r");
		return nil;
	} exception e {
	"*" =>
		return "exception: " + e + where();
	}
}

startwebfs()
{
	if(webfsup())
		return;
	webfs := load Command "/dis/webfs.dis";
	if(webfs == nil)
		return;
	spawn webfs->init(nil, "webfs" :: nil);
	for(i := 0; i < 100; i++) {
		if(webfsup())
			return;
		sys->sleep(20);
	}
}

halt()
{
	fd := sys->open("/dev/sysctl", Sys->OWRITE);
	if(fd != nil)
		sys->fprint(fd, "halt");
}

# a webfs is mounted there, not merely a file by that name
webfsup(): int
{
	(ok, d) := sys->stat("/mnt/web/clone");
	return ok >= 0 && d.dtype == 'M';
}

# where the window shows the page from: where its scripts (or its
# #fragment) scrolled it, as far as the page goes
viewy(s: ref Session, h: int): int
{
	y := s.scroll;
	if(s.pg != nil && y > (m := s.pg.pageheight() - h))
		y = m;
	if(y < 0)
		y = 0;
	return y;
}

# a URL's #fragment scrolls to its target, as in the window
fragscroll(p: ref Pg, url: string): int
{
	for(i := 0; i < len url; i++)
		if(url[i] == '#')
			if((y := p.target(url[i+1:])) > 0)
				return y;
	return 0;
}

# where the exception just caught was raised: prog(3)'s exception file,
# the instruction and the module's file
where(): string
{
	fd := sys->open("/prog/" + string sys->pctl(0, nil) + "/exception", Sys->OREAD);
	if(fd == nil)
		return "";
	b := array[256] of byte;
	n := sys->read(fd, b, len b);
	if(n <= 0)
		return "";
	(k, l) := sys->tokenize(string b[0:n], " \n");
	if(k < 2)
		return "";
	return " [" + hd l + " " + hd tl l + "]";
}
