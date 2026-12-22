implement CharonFuzz;

#
# charon_fuzz - load pages in Charon's engine, one after another, and
# say which of them broke it.  tools/page-fuzz makes the pages and
# reads what this prints.
#
#	charon_fuzz [-n] [-t ms] [-w ms] list
#
# list has a line per page: "id url width height seed".  Each page is
# loaded in a browsing session of its own (Browser->Session, as Charon's
# window loads one), its scripts on unless -n, in a process group of its
# own, and used as a person would: shown, painted, scrolled, resized,
# zoomed, its links, fields and text read, nodes clicked, text found and
# selected, a fragment followed, gone back from, closed.  What it does
# is chosen by the page's seed, so a run is repeated by its list.
#
# A process of the group that raises and is not caught stays Broken
# (emu keeps broken Progs): its stack is read from /prog/n/stack and
# printed, a line each, as "stack fp pc mp prog type path", which the
# driver maps to source lines.  So what is printed, on standard error
# (where emu's own "Broken" lines go, so they keep their order), is:
#
#	begin id
#	broken id pid module "exception"
#	stack ...
#	hung id ms		(no end after -t ms: its procs' stacks follow)
#	ok id ms
#
# and "end" when the list is done.  Emu is halted then.  A fault that
# stops emu itself (a bus error, a segmentation violation in C) leaves
# "begin id" as the last line: the driver knows the page.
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
include "web/css.m";
include "web/style.m";
include "outlinefont.m";
include "web/fonts.m";
include "web/layout.m";
include "web/page.m";
	page: Page;
	Pg: import page;
include "web/browser.m";
	browser: Browser;
	Session: import browser;

CharonFuzz: module
{
	init:	fn(nil: ref Draw->Context, args: list of string);
};

Command: module
{
	init:	fn(nil: ref Draw->Context, args: list of string);
};

stderr: ref Sys->FD;
disp: ref Display;
mygrp := 0;
scripts := 1;
limit := 20000;		# ms a page may take, all of it
settle := 300;		# ms its scripts run before it is used

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	draw = load Draw Draw->PATH;
	bufio = load Bufio Bufio->PATH;
	stderr = sys->fildes(2);
	for(args = tl args; args != nil && len hd args > 1 && (hd args)[0] == '-'; args = tl args)
		case hd args {
		"-n" =>
			scripts = 0;
		"-t" =>
			args = tl args;
			limit = int hd args;
		"-w" =>
			args = tl args;
			settle = int hd args;
		* =>
			usage();
		}
	if(len args != 1)
		usage();
	disp = Display.allocate(nil);
	browser = load Browser Browser->PATH;
	if(disp == nil || browser == nil) {
		sys->fprint(stderr, "charon_fuzz: no display or browser: %r\n");
		halt();
	}
	if((err := browser->init(disp)) != nil) {
		sys->fprint(stderr, "charon_fuzz: %s\n", err);
		halt();
	}
	page = load Page Page->PATH;
	perr := "cannot load";
	if(page == nil || (perr = page->init(disp)) != nil) {
		sys->fprint(stderr, "charon_fuzz: page: %s %r\n", perr);
		halt();
	}
	startwebfs();
	# a page's script engine without its handler: what raises in it
	# breaks there, its stack whole (browser.b's realmrun)
	if((efd := sys->create("/env/charonbreak", Sys->OWRITE, 8r666)) != nil)
		sys->fprint(efd, "1");
	mygrp = sys->pctl(Sys->NEWPGRP, nil);
	f := bufio->open(hd args, Bufio->OREAD);
	if(f == nil) {
		sys->fprint(stderr, "charon_fuzz: %s: %r\n", hd args);
		halt();
	}
	while((l := f.gets('\n')) != nil) {
		(n, fl) := sys->tokenize(l, " \t\n");
		if(n != 5)
			continue;
		id := hd fl; fl = tl fl;
		url := hd fl; fl = tl fl;
		w := int hd fl; fl = tl fl;
		h := int hd fl; fl = tl fl;
		seed := int hd fl;
		one(id, url, w, h, seed);
	}
	sys->fprint(stderr, "end\n");
	halt();
}

usage()
{
	sys->fprint(sys->fildes(2), "usage: charon_fuzz [-n] [-t ms] [-w ms] list\n");
	halt();
}

cursession: ref Session;	# the page's, for what a hang is waiting on

# one page, in a group of its own; its broken processes reported, the
# group killed after
one(id, url: string, w, h, seed: int)
{
	sys->fprint(stderr, "begin %s\n", id);
	cursession = nil;
	t0 := sys->millisec();
	done := chan of int;
	pidc := chan of int;
	spawn worker(url, w, h, seed, pidc, done);
	pid := <-pidc;
	reported: list of int;
	hung := 0;
	for(;;) {
		finished := 0;
		alt {
		<-done =>
			finished = 1;
		* =>
			;
		}
		reported = broken(id, reported);
		if(finished || member(pid, reported))
			break;	# done, or the worker itself broke
		if(sys->millisec() - t0 > limit) {
			sys->fprint(stderr, "hung %s %d\n", id, sys->millisec() - t0);
			if(cursession != nil)
				sys->fprint(stderr, "lock held by %d\n", cursession.lkpid);
			stacks(pid);
			hung = 1;
			break;
		}
		sys->sleep(25);
	}
	# what is still running of it (its realm, fetches, timers)
	killgrp(pid);
	sys->sleep(10);
	nr := len reported;
	reported = broken(id, reported);
	killgrp(pid);
	killbroken(reported);
	if(!hung && nr == 0 && len reported == 0)
		sys->fprint(stderr, "ok %s %d\n", id, sys->millisec() - t0);
	sys->fprint(stderr, "mem %s%s\n", id, pools());
}

# each pool's bytes in use, from /dev/memory: what a page left behind
pools(): string
{
	fd := sys->open("/dev/memory", Sys->OREAD);
	if(fd == nil)
		return "";
	buf := array[1024] of byte;
	n := sys->read(fd, buf, len buf);
	if(n <= 0)
		return "";
	s := "";
	(nil, lines) := sys->tokenize(string buf[0:n], "\n");
	for(; lines != nil; lines = tl lines) {
		(nf, f) := sys->tokenize(hd lines, " ");
		if(nf < 8)
			continue;
		cur := big hd f;
		for(i := 1; i < 7; i++)
			f = tl f;
		s += sys->sprint(" %s=%bd", hd f, cur);
	}
	return s;
}

# the Progs that are Broken and not yet said
broken(id: string, reported: list of int): list of int
{
	fd := sys->open("/prog", Sys->OREAD);
	if(fd == nil)
		return reported;
	for(;;) {
		(n, d) := sys->dirread(fd);
		if(n <= 0)
			break;
		for(i := 0; i < n; i++) {
			pid := int d[i].name;
			if(member(pid, reported))
				continue;
			# any Prog: a page's realm and fetches may be groups of their own
			(nil, state, mod) := status(pid);
			if(state != "broken")
				continue;
			reported = pid :: reported;
			sys->fprint(stderr, "broken %s %d %s \"%s\"\n", id, pid, mod, excof(pid));
			stack(pid);
		}
	}
	return reported;
}

# every Prog's stack but ours, for a hang
stacks(nil: int)
{
	fd := sys->open("/prog", Sys->OREAD);
	if(fd == nil)
		return;
	for(;;) {
		(n, d) := sys->dirread(fd);
		if(n <= 0)
			break;
		for(i := 0; i < n; i++) {
			pid := int d[i].name;
			(g, state, mod) := status(pid);
			if(pid == sys->pctl(0, nil))
				continue;
			sys->fprint(stderr, "proc %d grp %d %s %s\n", pid, g, state, mod);
			stack(pid);
		}
	}
}

member(x: int, l: list of int): int
{
	for(; l != nil; l = tl l)
		if(hd l == x)
			return 1;
	return 0;
}

# (pgrp, state, module) from /prog/n/status
status(pid: int): (int, string, string)
{
	s := readfile(sys->sprint("/prog/%d/status", pid));
	(n, fl) := sys->tokenize(s, " \t\n");
	if(n < 7)
		return (-1, nil, nil);
	fl = tl fl;
	g := int hd fl;
	fl = tl tl tl fl;
	state := hd fl;
	fl = tl tl fl;
	return (g, state, hd fl);
}

excof(pid: int): string
{
	s := readfile(sys->sprint("/prog/%d/exception", pid));
	for(i := 0; i < len s; i++)
		if(s[i] == '\n')
			s[i] = ' ';
	return s;
}

stack(pid: int)
{
	s := readfile(sys->sprint("/prog/%d/stack", pid));
	if(s == nil) {
		# a ready Prog's stack is refused (it is computing, not where it
		# stopped): taken under the debugger, one instruction stepped,
		# where it is.  (emu runs with -D for this.)
		dfd := sys->open(sys->sprint("/prog/%d/dbgctl", pid), Sys->ORDWR);
		if(dfd != nil && sys->fprint(dfd, "step1") > 0)
			s = readfile(sys->sprint("/prog/%d/stack", pid));
	}
	(nil, ls) := sys->tokenize(s, "\n");
	for(; ls != nil; ls = tl ls)
		sys->fprint(stderr, "stack %s\n", hd ls);
}

# broken Progs are kept by emu until killed: let them go
killbroken(l: list of int)
{
	for(; l != nil; l = tl l) {
		fd := sys->open(sys->sprint("/prog/%d/ctl", hd l), Sys->OWRITE);
		if(fd != nil)
			sys->fprint(fd, "kill");
	}
}

killgrp(pid: int)
{
	fd := sys->open(sys->sprint("/prog/%d/ctl", pid), Sys->OWRITE);
	if(fd != nil)
		sys->fprint(fd, "killgrp");
}

readfile(f: string): string
{
	fd := sys->open(f, Sys->OREAD);
	if(fd == nil)
		return nil;
	s := "";
	buf := array[8192] of byte;
	while((n := sys->read(fd, buf, len buf)) > 0)
		s += string buf[0:n];
	return s;
}

# a small generator of its own, so a page's actions follow its seed
rnd := 1;
rand(n: int): int
{
	rnd = rnd * 1103515245 + 12345;
	if(n <= 0)
		return 0;
	r := (rnd >> 8) & 16r7fffff;
	return r % n;
}

# No exception handlers here: what raises stays Broken, its stack whole.
worker(url: string, w, h, seed: int, pidc: chan of int, done: chan of int)
{
	pid := sys->pctl(Sys->NEWPGRP, nil);
	pidc <-= pid;
	rnd = seed;
	direct(url, w, h);
	s := Session.new(w, h);
	cursession = s;
	if(scripts)
		s.configure("scripts on");
	else
		s.configure("scripts off");
	if(rand(4) == 0)
		s.configure("images click");
	else
		s.configure("images on");
	if(rand(5) == 0)
		s.configure("effects off");
	else
		s.configure("effects on");
	if(rand(6) == 0)
		s.zoom(real (rand(7) + 1) * 0.5);
	ev := s.listen();
	shown := chan of string;
	spawn events(ev, shown);
	img := disp.newimage(Rect((0, 0), (w, h)), Draw->XRGB32, 0, Draw->White);
	if(img == nil) {
		sys->fprint(sys->fildes(2), "noimage %dx%d: %r\n", w, h);
		s.close();
		done <-= 1;
		return;
	}
	s.open(url);
	<-shown;
	sys->sleep(rand(settle + 1));
	s.paint(img, Point(0, 0));
	nops := 4 + rand(12);
	# others at the same page meanwhile, as an agent reading a window's
	# files is, and the window's own loops: each reads or changes it
	# while its scripts, its pictures and this process lay it out
	crowd := rand(4);
	left := chan[8] of int;
	for(i := 0; i < crowd; i++)
		spawn other(s, seed * 31 + i, w, h, nops * 2, left);
	for(i = 0; i < nops; i++)
		act(s, img, url, w, h);
	for(i = 0; i < crowd; i++)
		<-left;
	s.paint(img, Point(0, 0));
	if(rand(3) == 0) {
		s.open(url + "#" + string rand(5));
		sys->sleep(rand(100));
		s.goback();
		s.goforward();
	}
	s.stop();
	s.close();
	done <-= 1;
}

# (its choices from a generator of its own: act's are the page's seed's)
other(s: ref Session, r, w, h, n: int, left: chan of int)
{
	for(i := 0; i < n; i++) {
		r = r * 1103515245 + 12345;
		k := (r >> 8) & 16r7fffff;
		ph := s.pageheight();
		if(ph < 1)
			ph = 1;
		nd := 1 + k / 16 % nodes(s);
		case k % 16 {
		0 =>	s.text();
		1 =>	s.hidden();
		2 =>	browser->linkstext(s.links());
		3 =>	browser->fieldstext(s.fields());
		4 =>	s.request("submit " + string (1 + k % 3));
		5 =>	s.request("click " + string nd);
		6 =>	s.signin(1 + k % 2, "u");
		7 =>	s.boxof(nd);
		8 =>	s.selection(Point(k % w, k % ph), Point(k / 7 % w, k / 3 % ph), k & 1, k >> 4 & 1);
		9 =>	s.findat("a", k % ph);
		10 =>	s.nodeat(k % w, k / 5 % ph);
			s.linkat(k % w, k / 5 % ph);
		11 =>
			for(l := "tag" :: "attrs" :: "text" :: "style" :: "box" :: "children" :: nil; l != nil; l = tl l)
				s.dom(nd, hd l);
		12 =>	s.click(nd);
		13 =>	s.resize(w - k % 50, h);
		14 =>	s.find("e");
			s.pinned();
		15 =>	s.set(nd, "x");
			s.viewing(k % ph);
		}
		sys->sleep(k / 11 % 20);
	}
	left <-= 1;
}

act(s: ref Session, img: ref Image, nil: string, w, h: int)
{
	ph := s.pageheight();
	if(ph < 1)
		ph = 1;
	case rand(16) {
	0 =>
		y := rand(ph);
		s.scrollto(y);
		s.viewing(y);
		s.paint(img, Point(0, y));
	1 =>
		nw := 100 + rand(1800);
		nh := 100 + rand(1200);
		if(rand(3) == 0) {
			nw = w;
			nh = h;
		}
		s.resize(nw, nh);
		s.paint(img, Point(0, 0));
	2 =>
		s.text();
		s.links();
		s.fields();
		browser->linkstext(s.links());
		browser->fieldstext(s.fields());
	3 or 4 =>
		n := 1 + rand(nodes(s));
		s.click(n);
		sys->sleep(rand(60));
	5 =>
		s.zoom(real (rand(15) + 1) * 0.25);
		s.paint(img, Point(0, rand(ph)));
	6 =>
		x := rand(w);
		y := rand(ph);
		n := s.nodeat(x, y);
		s.linkat(x, y);
		if(n > 0) {
			s.boxof(n);
			for(l := "tag" :: "attrs" :: "text" :: "style" :: "box" :: "children" :: nil; l != nil; l = tl l)
				s.dom(n, hd l);
		}
	7 =>
		s.find("a");
		s.findat("e", rand(ph));
		s.find(string rand(10));
	8 =>
		p0 := Point(rand(w), rand(ph));
		p1 := Point(rand(w), rand(ph));
		s.selection(p0, p1, rand(2), rand(2));
	9 =>
		f := s.fields();
		if(len f > 0) {
			fi := f[rand(len f)];
			s.set(fi.node, junk());
			if(rand(2) == 0)
				s.submit(fi.form, 0);
		}
	10 =>
		l := s.links();
		if(len l > 0 && rand(4) == 0) {
			s.follow(1 + rand(len l));
			sys->sleep(rand(100));
			s.goback();
		}
	11 =>
		s.images();
		s.paint(img, Point(0, 0));
	12 =>
		n := 1 + rand(nodes(s));
		s.boxof(n);
		s.dom(n, "style");
	13 =>
		sys->sleep(rand(200));
		s.paint(img, Point(rand(50), rand(ph)));
	14 =>
		s.pinned();
		s.paint(img, Point(0, ph - h));
	15 =>
		if(rand(4) == 0)
			s.reload();
		sys->sleep(rand(100));
	}
}

nodes(s: ref Session): int
{
	if(s.pg == nil || s.pg.doc == nil)
		return 1;
	return s.pg.doc.n;
}

junk(): string
{
	case rand(6) {
	0 =>	return "";
	1 =>	return "x";
	2 =>	return "\u0000ÿ￿";
	3 =>
		t := "";
		for(i := rand(3000); i > 0; i--)
			t[len t] = 'a' + rand(26);
		return t;
	4 =>	return "<b>&amp;\"'</b>";
	}
	return "-1e309";
}

# The engine driven as charonbatch drives it, with no handler round it:
# what raises there stays Broken with its whole stack (the session
# catches everything, and makes it an error page).
direct(url: string, w, h: int)
{
	if(scripts)
		page->set("scripts off");	# (a page's realm is the session's to run)
	(p, nil) := page->open(url, w, h);
	if(p == nil)
		return;
	img := disp.newimage(Rect((0, 0), (w, h)), Draw->XRGB32, 0, Draw->White);
	if(img == nil) {
		# the image pool full: what filled it is the finding, not this
		sys->fprint(sys->fildes(2), "noimage %dx%d: %r\n", w, h);
		return;
	}
	p.paint(img, Point(0, 0));
	ph := p.pageheight();
	if(ph > h)
		p.paint(img, Point(0, rand(ph)));
	for(i := rand(3); i > 0; i--) {
		nw := 50 + rand(2000);
		p.relayout(nw, h);
		p.paint(img, Point(rand(20), rand(p.pageheight() + 1)));
	}
	p.target("i" + string rand(10));
	p.restyle();
	p.update();
	p.paint(img, Point(0, 0));
	pg := p;	# its pictures and frames, with lazy images near the view
	pg.wantall();
	pg.frames();
	p.close();
	# and as the session's loader has a page (go: a refresh followed,
	# what is not a page saved), which it runs inside a handler
	(p, nil) = page->go(url, "GET", nil, nil, w, h);
	if(p != nil) {
		p.paint(img, Point(0, 0));
		p.close();
	}
}

contains(s, t: string): int
{
	for(i := 0; i + len t <= len s; i++)
		if(s[i:i+len t] == t)
			return 1;
	return 0;
}

oneline(s: string): string
{
	for(i := 0; i < len s; i++)
		if(s[i] == '\n')
			s[i] = ' ';
	return s;
}

# takes every event, never blocking the session (one not taken is
# lost), and says when the page is shown
events(ev: chan of string, shown: chan of string)
{
	said := 0;
	for(;;) {
		e := <-ev;
		# the engine's exceptions that the session caught: the page is
		# one saying "internal error: ..." (where it was is lost;
		# direct() has them with their stacks)
		if(contains(e, "internal error"))
			sys->fprint(stderr, "internal %s\n", oneline(e));
		if(!said && (len e >= 4 && e[0:4] == "done" || len e >= 5 && e[0:5] == "error")) {
			said = 1;
			shown <-= e;
		}
	}
}

startwebfs()
{
	(ok, nil) := sys->stat(Page->WEBFS + "/clone");
	if(ok >= 0)
		return;
	webfs := load Command "/dis/webfs.dis";
	if(webfs == nil)
		return;
	spawn webfs->init(nil, "webfs" :: nil);
	for(i := 0; i < 100; i++) {
		(ok, nil) = sys->stat(Page->WEBFS + "/clone");
		if(ok >= 0)
			return;
		sys->sleep(20);
	}
}

halt()
{
	fd := sys->open("#c/sysctl", Sys->OWRITE);
	if(fd != nil)
		sys->fprint(fd, "halt");
	exit;
}
