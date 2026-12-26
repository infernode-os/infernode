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
include "animimage.m";
include "web/page.m";
	page: Page;
	Pg: import page;
include "web/browser.m";
	browser: Browser;
	Session: import browser;
include "web/charonfs.m";

CharonFuzz: module
{
	init:	fn(nil: ref Draw->Context, args: list of string);
};

# the Veltro charon tool, as tools9p and veltrosrv's gate load it
Tool: module {
	init: fn(): string;
	exec: fn(args: string): string;
	effect: fn(args: string): (string, string, string);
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
	# a load given up is let end, and close its page, as in a browser:
	# killed in the middle it leaves what it had made to nobody
	for(i := 0; !hung && i < 60 && loading(pid); i++)
		sys->sleep(50);
	# what is still running of it (its realm, fetches, timers)
	killgrp(pid);
	sys->sleep(10);
	nr := len reported;
	if(!hung)	# (one stepped under the debugger for its stack is kept, broken)
		reported = broken(id, reported);
	killgrp(pid);
	killbroken(reported);
	if(!hung && nr == 0 && len reported == 0)
		sys->fprint(stderr, "ok %s %d\n", id, sys->millisec() - t0);
	# what a page dropped in cycles (its boxes, and their pictures) is
	# the collector's, a moment later
	for(i = 0; i < 20 && inuse("image") > held + big (16*1024*1024); i++)
		sys->sleep(100);
	held = inuse("image");
	sys->fprint(stderr, "mem %s%s\n", id, pools());
}

# whether a process of group pg is in the engine (not a client or a
# file server of the page's, which wait for ever)
loading(pg: int): int
{
	fd := sys->open("/prog", Sys->OREAD);
	if(fd == nil)
		return 0;
	for(;;) {
		(n, d) := sys->dirread(fd);
		if(n <= 0)
			return 0;
		for(i := 0; i < n; i++) {
			(nf, f) := sys->tokenize(readfile("/prog/" + d[i].name + "/status"), " \t\n");
			if(nf < 7 || int hd tl f != pg)
				continue;
			m := hd tl tl tl tl tl tl f;
			for(j := 0; j < len m; j++)
				if(m[j] == '[') {
					m = m[0:j];
					break;
				}
			case m {
			"CharonFuzz" or "Charonfs" or "Browser" or "Styx" =>
				;
			* =>
				return 1;
			}
		}
	}
}

held := big 0;	# the image pool's bytes in use after the last page

inuse(pool: string): big
{
	(nil, f) := sys->tokenize(pools(), " ");
	for(; f != nil; f = tl f) {
		(n, kv) := sys->tokenize(hd f, "=");
		if(n == 2 && hd kv == pool)
			return big hd tl kv;
	}
	return big 0;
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
		for(i := 1; i < 8; i++)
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
	(nil, state, nil) := status(pid);
	if(s == nil && state == "ready") {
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

# The page is done.  Its worker stays until its group is killed: killgrp is
# a write to a member's ctl, and once the worker had gone it reached
# nobody.  Each page's clients (victims, which never end) went on then
# through every page after it, holding its memory and queueing for the
# lock on layout: pages behind them were "hung", or out of memory.
finished(done: chan of int)
{
	done <-= 1;
	<-chan of int;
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
		finished(done);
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
	# half the pages through their files too, as an agent has them
	agents := 0;
	if((seed >> 1) % 2 == 0)
		agents = serveagents(s, url, seed, left);
	for(i := 0; i < crowd; i++)
		spawn other(s, seed * 31 + i, w, h, nops * 2, left);
	for(i = 0; i < nops; i++)
		act(s, img, url, w, h);
	for(i = 0; i < crowd + agents; i++)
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
	finished(done);
}

# ---- the session as files (charonfs(2)), used by agents: badly ----

FMNT: con "/mnt/charon";
# (they begin nothing after this: some of what they do waits, image 10 s
# for a page's scripts and the tool 30 s for a load, and enough of those
# was taken for a hang)
agentend := 0;

Rnd: adt {
	r:	int;
	n:	fn(g: self ref Rnd, n: int): int;
	any:	fn(g: self ref Rnd, a: array of string): string;
	two:	fn(g: self ref Rnd, a, b: int): int;
};

Rnd.n(g: self ref Rnd, n: int): int
{
	g.r = g.r * 1103515245 + 12345;
	if(n <= 0)
		return 0;
	k := (g.r >> 8) & 16r7fffff;
	return k % n;
}

Rnd.any(g: self ref Rnd, a: array of string): string
{
	k := g.n(len a);
	return a[k];
}

serveagents(s: ref Session, url: string, seed: int, left: chan of int): int
{
	fs := load Charonfs Charonfs->PATH;
	if(fs == nil || fs->init() != nil)
		raise "fail:charonfs";
	sys->pctl(Sys->FORKNS, nil);
	if((e := fs->serve(browser, s, disp, FMNT)) != nil) {
		sys->fprint(stderr, "noserve %s\n", e);
		return 0;
	}
	g := ref Rnd(seed ^ 16r5bd1e995);
	agentend = sys->millisec() + 8000;
	n := 1 + g.n(3);
	for(i := 0; i < n; i++)
		spawn agent(s, ref Rnd(seed * 131 + i), url, 10 + g.n(30), left);
	spawn victims(s, ref Rnd(seed * 137), url);
	if(g.n(2) == 0) {
		n++;
		spawn tooluser(s, ref Rnd(seed * 139), url, 3 + g.n(6), left);
	}
	return n;
}

agent(s: ref Session, g: ref Rnd, url: string, n: int, left: chan of int)
{
	for(; n > 0 && sys->millisec() - agentend < 0; n--) {
		fileop(s, g, url);
		sys->sleep(g.n(20));
	}
	left <-= 1;
}

# clients killed wherever they are: in a read, a write, an open
victims(s: ref Session, g: ref Rnd, url: string)
{
	for(;;) {
		pidc := chan of int;
		spawn victim(s, ref Rnd(g.n(1<<22)), url, pidc);
		pid := <-pidc;
		sys->sleep(g.n(120));
		fd := sys->open(sys->sprint("/prog/%d/ctl", pid), Sys->OWRITE);
		if(fd != nil)
			sys->fprint(fd, "kill");
	}
}

victim(s: ref Session, g: ref Rnd, url: string, pidc: chan of int)
{
	pidc <-= sys->pctl(0, nil);
	for(;;) {
		if(g.n(6) == 0) {	# event's reads wait
			fd := sys->open(FMNT + "/event", Sys->OREAD);
			b := array[1 + g.n(200)] of byte;
			while(fd != nil && sys->read(fd, b, len b) > 0)
				;
		}
		fileop(s, g, url);
	}
}

# a number as an agent gives one: mostly a node there is
anum(s: ref Session, g: ref Rnd): string
{
	case g.n(12) {
	0 =>	return "-1";
	1 =>	return "0";
	2 =>	return "2147483647";
	3 =>	return "-2147483648";
	4 =>	return "99999999999999999999";
	5 =>	return g.any(array[] of {"", "x", "1e9", "0x10", "1.5", "NaN", "+3", " 7", "\u0664", "--2"});
	6 or 7 or 8 =>	return string (1 + g.n(6));
	}
	return string (1 + g.n(nodes(s)));
}

atext(g: ref Rnd): string
{
	case g.n(8) {
	0 =>	return "";
	1 =>	return "a";
	2 =>	return "<b>&amp;\"'\n1 2 text forged value\n\toption x y";
	3 =>	return "\u0000\u00ff\ufffd\u202e\u2028\r";
	4 =>	return "\u067e\u069a\u062a\u0648 \U0001f600\u200d";
	5 or 6 =>
		n := g.n(400);
		if(g.n(3) == 0)
			n = 7900 + g.n(12000);
		t := "";
		for(; n > 0; n--)
			t[len t] = ' ' + g.n(95);
		return t;
	}
	return "e";
}

actl(s: ref Session, g: ref Rnd, url: string): string
{
	case g.n(26) {
	0 =>	return "open " + url;
	1 =>	return "open " + g.any(array[] of {"", "about:blank", "x", "http://127.0.0.1:9/", "data:text/html,<input name=a>", "javascript:1", "file:///nonesuch", "http://", "://", "http://[::1", "http://127.0.0.1:99999/"});
	2 =>	return "back";
	3 =>	return "forward";
	4 =>	return "history " + anum(s, g);
	5 =>	return "reload";
	6 =>	return "stop";
	7 =>	return "follow " + anum(s, g);
	8 or 9 =>	return "click " + anum(s, g) + g.any(array[] of {"", "", " x", " 0123456789abcdef"});
	10 or 11 or 12 =>	return "set " + anum(s, g) + " " + atext(g);
	13 =>	return "submit " + anum(s, g) + " " + anum(s, g);
	14 =>	return "signin " + anum(s, g) + " " + atext(g);
	15 =>	return "width " + anum(s, g);
	16 =>	return "size " + g.any(array[] of {"1x1", "4096x1", "5x4096", "37x600", "800x600", "0x0", "x", "9999x9999", "800x600x2", "-5x5"});
	17 =>	return "scroll " + anum(s, g);
	18 =>	return "select " + g.any(array[] of {"all", "none", "word", "word 5 5", "word -5 99999999", "0 0 300 300", "300 300 0 0", "1 2 3", "-9 -9 2147483647 2147483647", ""});
	19 =>	return "zoom " + g.any(array[] of {"1", "2", "0.25", "0", "-1", "NaN", "1e308", "1e-308", "Infinity", "x"});
	20 =>	return g.any(array[] of {"images ", "fonts ", "effects ", "scripts "}) + g.any(array[] of {"on", "off", "click", "web", "system", "", "x"});
	21 =>	return "loadimages";
	22 =>	return "gate " + g.any(array[] of {"off", "", "on"});
	23 =>	return atext(g);
	}
	return g.any(array[] of {"\n", " ", "open\nopen", "stop\nreload\nback", "OPEN x", "set", "set 5", "submit", "click"});
}

files := array[] of {"url", "title", "status", "text", "links", "forms", "find", "image", "settings", "console", "errors", "selection", "history", "request", "hidden", "ctl"};
nodefiles := array[] of {"tag", "attrs", "text", "style", "box", "children"};

fileop(s: ref Session, g: ref Rnd, url: string)
{
	case g.n(16) {
	0 or 1 or 2 or 3 =>
		fd := sys->open(FMNT + "/ctl", g.two(Sys->OWRITE, Sys->ORDWR|Sys->OTRUNC));
		if(fd == nil)
			return;
		b := array of byte actl(s, g, url);
		if(g.n(6) == 0 && len b > 0)	# bytes changed
			b[g.n(len b)] = byte g.n(256);
		if(g.n(5) == 0 && len b > 1) {	# in two writes
			k := g.n(len b);
			sys->write(fd, b[0:k], k);
			sys->write(fd, b[k:], len b - k);
		} else if(g.n(8) == 0)
			sys->pwrite(fd, b, len b, big g.n(1<<22) * big 4096);
		else
			sys->write(fd, b, len b);
	4 or 5 or 6 =>
		f := g.any(files);
		shape(f, slurp(FMNT + "/" + f));
	7 =>	# odd offsets and lengths
		fd := sys->open(FMNT + "/" + g.any(files), Sys->OREAD);
		if(fd == nil)
			return;
		for(i := 0; i < 5; i++) {
			b := array[g.n(3) * g.n(5000) + g.n(4)] of byte;
			o := big g.n(3000);
			if(g.n(4) == 0)
				o = big g.n(1<<22) << g.n(40);
			sys->pread(fd, b, len b, o);
		}
	8 or 9 or 10 =>
		slurp(FMNT + "/dom/" + anum(s, g) + "/" + g.any(nodefiles));
	11 or 12 =>	# written and read back on one descriptor
		f := "request";
		w := g.any(array[] of {"submit ", "click ", "signin "}) + anum(s, g) + " " + anum(s, g);
		if(g.n(2) == 0) {
			f = "find";
			w = atext(g);
		}
		fd := sys->open(FMNT + "/" + f, Sys->ORDWR);
		if(fd == nil)
			return;
		for(i := g.n(3); i >= 0; i--) {
			b := array of byte w;
			sys->write(fd, b, len b);
			sys->seek(fd, big 0, Sys->SEEKSTART);
			r := array[8192] of byte;
			for(k := 0; k < 20 && sys->read(fd, r, len r) > 0; k++)
				;
		}
	13 =>
		fd := sys->open(FMNT + g.any(array[] of {"", "/dom", "/dom/1", "/dom/3"}), Sys->OREAD);
		for(i := 0; fd != nil && i < 30; i++) {
			(n, nil) := sys->dirread(fd);
			if(n <= 0)
				break;
		}
	14 =>	# what no client may do
		f := FMNT + "/" + g.any(files);
		d := sys->nulldir;
		d.name = "x";
		d.length = big 0;
		sys->wstat(f, d);
		sys->remove(f);
		sys->create(FMNT + "/dom/" + anum(s, g), Sys->ORDWR, Sys->DMDIR|8r777);
		sys->open(f, Sys->ORDWR|Sys->ORCLOSE);
	15 =>
		sys->stat(FMNT + "/dom/" + anum(s, g) + g.any(array[] of {"", "/..", "/../..", "/text/x", "/nonesuch"}));
	}
}

Rnd.two(g: self ref Rnd, a, b: int): int
{
	if(g.n(4) == 0)
		return b;
	return a;
}

slurp(f: string): string
{
	fd := sys->open(f, Sys->OREAD);
	if(fd == nil)
		return nil;
	buf := array[8192] of byte;
	a := array[65536] of byte;
	n := 0;
	while((k := sys->read(fd, buf, len buf)) > 0) {
		if(n + k > len a)
			return nil;	# (long: read far enough)
		a[n:] = buf[0:k];
		n += k;
	}
	return string a[0:n];
}

# What an agent takes a line for, a page must not be able to write: a
# line of forms, links or history that is none of theirs is a fault
shape(f, s: string)
{
	if(s == nil)
		return;
	case f {
	"url" or "title" or "status" =>
		for(i := 0; i < len s - 1; i++)
			if(s[i] == '\n')
				raise "charonfs: " + f + " is more than a line";
	"forms" or "links" or "history" =>
		start := 1;
		for(i := 0; i < len s; i++) {
			c := s[i];
			if(start && !(c >= '0' && c <= '9' || c == '-' || c == '\t' && f == "forms"))
				raise "charonfs: a line of " + f + " that is none";
			start = c == '\n';
		}
	}
}

# the agent's own tool, its calls read first by the gate, as veltrosrv does
tooluser(s: ref Session, g: ref Rnd, url: string, n: int, left: chan of int)
{
	tool := load Tool "/dis/veltro/tools/charon.dis";
	if(tool != nil && tool->init() == nil)
		for(; n > 0 && sys->millisec() - agentend < 0; n--) {
			a := "";
			case g.n(12) {
			0 =>	a = "navigate " + g.any(array[] of {url, "http://127.0.0.1:9/", "file:///etc", "", "http://"});
			1 or 2 =>	a = "read " + g.any(array[] of {"", "body", "hidden", "url", "title", "links", "forms", "x", "../ctl"});
			3 =>	a = "search " + atext(g);
			4 =>	a = "status";
			5 or 6 =>	a = "set " + anum(s, g) + " " + atext(g);
			7 =>	a = "click " + anum(s, g);
			8 =>	a = "submit " + anum(s, g) + " " + anum(s, g);
			9 =>	a = "signin " + anum(s, g) + " u";
			10 =>	a = g.any(array[] of {"back", "forward", "reload", "stop", "follow 1", "follow -1", "follow x"});
			11 =>	a = atext(g);
			}
			if(g.n(2) == 0) {
				(b, nil, nil) := tool->effect(a);
				if(b != nil && g.n(3) != 0)
					a = b;
			}
			tool->exec(a);
		}
	left <-= 1;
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
			s.viewing(0, k % ph);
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
		s.scrollto(0, y);
		s.viewing(0, y);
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
	(p, nil) = page->go(url, "GET", nil, nil, w, h, nil);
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
