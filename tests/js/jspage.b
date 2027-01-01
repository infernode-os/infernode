implement Jspage;

#
# jspage - a page loaded in a browsing session with its scripts on,
# and its text printed once they have run.
#
#	jspage [-w ms] [-d] [-k] [-n] [-q] [-f off|same|on] [-c node] url ...
#
# -w: how long to let the page's scripts run after it is shown (1000 ms);
# -c: click node first; -d: print the document tree, not its text;
# -k: return, not halt the emulator (for prof(1) around it); -n: scripts
# off; -q: print neither text nor title, only how long the page took to
# be shown.  Several urls are loaded one after another in the one
# session (the first page's realm compiles the engine's start-up
# scripts for the rest: Js->Shared).
# What the page wrote to its console goes to standard error, a line
# each as "js: url: text", once its scripts have had their time.
#

include "sys.m";
	sys: Sys;
include "draw.m";
	draw: Draw;
	Display, Rect, Point: import draw;
include "web/dom.m";
	dom: Dom;
	Doc: import dom;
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

Jspage: module
{
	init:	fn(nil: ref Draw->Context, args: list of string);
};

Command: module
{
	init:	fn(nil: ref Draw->Context, args: list of string);
};

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	draw = load Draw Draw->PATH;
	stderr := sys->fildes(2);
	wait := 1000;
	dump := 0;
	click := 0;
	keep := 0;
	noscripts := 0;
	quiet := 0;
	frames := "same";
	for(args = tl args; args != nil && len hd args > 1 && (hd args)[0] == '-'; args = tl args)
		case hd args {
		"-w" =>
			args = tl args;
			wait = int hd args;
		"-d" =>
			dump = 1;
		"-k" =>
			keep = 1;
		"-n" =>
			noscripts = 1;
		"-q" =>
			quiet = 1;
		"-f" =>
			args = tl args;
			frames = hd args;
		"-c" =>
			args = tl args;
			click = int hd args;
		* =>
			sys->fprint(stderr, "usage: jspage [-w ms] [-d] [-k] [-n] [-q] [-f off|same|on] [-c node] url ...\n");
			raise "fail:usage";
		}
	if(args == nil) {
		sys->fprint(stderr, "usage: jspage [-w ms] [-d] [-k] [-n] [-q] [-f off|same|on] [-c node] url ...\n");
		raise "fail:usage";
	}
	disp := Display.allocate(nil);
	browser = load Browser Browser->PATH;
	dom = load Dom Dom->PATH;
	if(disp == nil || browser == nil) {
		sys->fprint(stderr, "jspage: no display or browser: %r\n");
		raise "fail:init";
	}
	if((err := browser->init(disp)) != nil) {
		sys->fprint(stderr, "jspage: %s\n", err);
		raise "fail:init";
	}
	startwebfs();
	s := Session.new(1024, 768);
	if(noscripts)
		s.configure("scripts off");
	else
		s.configure("scripts on");
	s.configure("framescripts " + frames);
	ev := s.listen();
	# the page painted at each update, as a window paints it (the page
	# is laid out when painted)
	donec := chan[8] of string;
	img := disp.newimage(Rect((0, 0), (1024, 768)), Draw->RGB24, 0, Draw->White);
	spawn painter(s, ev, img, donec);
	for(; args != nil; args = tl args) {
		# (what the page before, and leaving it, said is not this page's)
	Drain:
		for(;;) alt {
		<-donec =>
			;
		* =>
			break Drain;
		}
		t0 := sys->millisec();
		s.open(hd args);
		e := <-donec;
		if(e[0] == 'e')
			sys->fprint(stderr, "jspage: %s\n", e);
		sys->fprint(stderr, "jspage: shown in %d ms\n", sys->millisec() - t0);
		s.text();	# (once its script engine has started: a session's first takes seconds)
		sys->sleep(wait);
		if(quiet)
			sys->fprint(stderr, "jspage: memory:\n%s%s", memory(), readall("#%/memgc"));
		if(click) {
			if((err := s.click(click)) != nil)
				sys->fprint(stderr, "jspage: click: %s\n", err);
			sys->sleep(wait);
		}
		pg := s.pg;
		if(quiet)
			;
		else if(dump)
			sys->print("%s", s.pg.doc.dump());
		else
			sys->print("%s\n", s.text());
		if(!quiet)
			sys->print("title: %s\n", pg.title);
		s.stop();
		s.open("about:blank");
		sys->sleep(1500);	# (the page's realm says where its time went as it ends)
		# the console once the realm has ended, so that its report
		# (/env/jstime) is in it
		if(pg != nil) {
			cl: list of string;
			for(l := pg.console; l != nil; l = tl l)
				cl = hd l :: cl;
			for(; cl != nil; cl = tl cl)
				sys->fprint(stderr, "js: %s: %s\n", pg.url, hd cl);
		}
	}
	if(!keep)
		halt();
}

# reads the session's events, never blocking (an event a listener does
# not take is lost: "done" among them), and has the page painted at
# each update by paint, which takes one at a time
painter(s: ref Session, ev: chan of string, img: ref Draw->Image, donec: chan of string)
{
	want := chan[1] of int;
	spawn paint(s, img, want);
	for(;;) {
		e := <-ev;
		if(len e >= 4 && e[0:4] == "done" || len e >= 5 && e[0:5] == "error") {
			alt {
			donec <-= e =>
				;
			* =>
				;
			}
		} else if(!(len e >= 6 && e[0:6] == "update"))
			continue;
		alt {
		want <-= 1 =>
			;
		* =>
			;	# one is waiting already
		}
	}
}

paint(s: ref Session, img: ref Draw->Image, want: chan of int)
{
	for(;;) {
		<-want;
		if(img != nil)
			s.paint(img, Point(0, 0));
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
}

memory(): string
{
	return readall("/dev/memory");
}

readall(f: string): string
{
	fd := sys->open(f, Sys->OREAD);
	if(fd == nil)
		return "";
	buf := array[1024] of byte;
	n := sys->read(fd, buf, len buf);
	if(n <= 0)
		return "";
	return string buf[0:n];
}
