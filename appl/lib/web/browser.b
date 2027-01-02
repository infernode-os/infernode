implement Browser;

#
# browser.b - a browsing session (see browser.m).
#

include "sys.m";
	sys: Sys;
include "draw.m";
	draw: Draw;
	Point, Rect, Display: import draw;
include "web/dom.m";
	dom: Dom;
include "web/csp.m";
	csp: Csp;
	Doc: import dom;
include "web/css.m";
	css: Css;
include "web/html.m";
	html: Html;
include "web/style.m";
	style: Style;
include "web/declared.m";
	decl: Declared;
include "web/innertext.m";
	innertext: Innertext;
include "web/aria.m";
	aria: Aria;
	Styles, St: import style;
	Len: import style;
	Vars: import style;
include "outlinefont.m";
include "web/fonts.m";
include "web/layout.m";
	layout: Layout;
	Box, Line, Frag: import layout;
include "animimage.m";
include "web/page.m";
	page: Page;
	Pg: import page;
include "web/browser.m";
include "web/canvas.m";
include "web/cssom.m";
	cssom: Cssom;
include "js.m";
	js: Js;	# a type only: each page loads its own
include "keyring.m";
	keyring: Keyring;
include "security.m";
	random: Random;
include "factotum.m";

include "idna.m";
	Event: import js;

# how a navigation changes history
Hnew, Hback, Hforward, Hreload, Hnone: con iota;

screen: ref Draw->Display;

pagemod(): Page
{
	return page;
}

init(d: ref Draw->Display): string
{
	screen = d;
	sys = load Sys Sys->PATH;
	draw = load Draw Draw->PATH;
	dom = load Dom Dom->PATH;
	csp = load Csp Csp->PATH;
	if(dom != nil && csp != nil)
		csp->init(dom);
	style = load Style Style->PATH;
	decl = load Declared Declared->PATH;
	innertext = load Innertext Innertext->PATH;
	aria = load Aria Aria->PATH;
	page = load Page Page->PATH;
	css = load Css Css->PATH;
	html = load Html Html->PATH;
	cssom = load Cssom Cssom->PATH;
	if(dom == nil || cssom == nil || innertext == nil || aria == nil || style == nil || page == nil || css == nil || html == nil)
		return sys->sprint("cannot load modules: %r");
	cssom->init(style, css, 1.0);	# its modules loaded now: later it is asked in a page's name space
	# and the same of the declared values' (a page's scripts ask them)
	if(decl == nil)
		return sys->sprint("cannot load %s: %r", Declared->PATH);
	if((e := decl->init(style, css)) != nil)
		return e;
	if(realmtag == nil)
		realmtag = mktag();
	realmlk = chan[1] of int;
	stlk = chan[1] of int;
	if(locktick == nil) {
		locktick = chan of int;
		spawn lockticker();
		idnac = chan of Idna;
		spawn idnaready();
	}
	if(jsshared == nil) {
		jsshared = ref Js->Shared(nil, nil, 0, big 0, chan[2] of int);
		# opened here: later there may be no devices, and no /dev/memory
		# in the name space (charon.b's nodevices, /lib/charon/confine)
		mfd := sys->open("/dev/memory", Sys->OREAD);
		if(mfd == nil)
			mfd = sys->open("#c/memory", Sys->OREAD);
		if(mfd != nil)
			spawn memwatch(mfd, jsshared);
	}
	html->init();
	html->scripting(1);	# what it parses is a running script's (hparse)
	css->init();
	if((err := style->init()) != nil)
		return err;
	if((err = page->init(d)) != nil)
		return err;
	# pages at the display's pixels to the point, where the emulator
	# draws at the screen's density (Retina: $displayscale, as Xenith
	# sizes its own text by)
	if((ds := real envstr("displayscale")) >= 1.1)
		page->scale(ds);
	# page's own: a Layout of our own would know nothing of where page
	# put things (sticky boxes as last painted, for a click)
	layout = page->layoutmod();
	innertext->init(dom, layout->transform);
	aria->init(dom, ariashown);
	return nil;
}

Session.new(width, height: int): ref Session
{
	return ref Session(nil, "", "", "", nil, nil, width, height, 0, 0, Point(0, 0), 0, nil, chan[1] of int, nil, 0, 0, 1, 0, nil, nil, nil, nil, nil, nil, nil, nil, 0, 0, (0, 0, 0), 0, nil, nil, 0, "", 0, 0, nil, nil, 0, nil, nil, nil, nil, 0, nil, nil, nil, nil, nil, 0);
}

# The session's lock.  A page's realm takes it for each task, and a
# realm is killed when the page goes (killgrp, which takes effect when
# the realm next runs): one could take the lock between being told to
# go and going, and nothing could have the session again.  So the
# process holding it is known, and one that is gone is taken back from.
#
# A waiter blocks on the lock, so waiters are served in turn (one
# polling for it lost to a realm taking it task after task: a page's
# Back waited out its 45 s); a tick now and then has one of them look
# whether the holder has gone.
#
# The taker's pid is had before the lock: taken and then asked for
# (pctl, a call), a process killed between the two held the lock with
# no holder recorded, which takeback could not tell from none, and the
# session was stuck for good (a page left as its script took the lock).
# A waiter that blocked is ready, holding the lock, before it records
# itself; killed then, the lock is held by nobody known, and a waiter
# that sees that for unheld ticks takes it back: a live holder records
# itself as soon as it runs.
Unheld: con 8;	# ticks, two seconds

lock(s: ref Session)
{
	me := sys->pctl(0, nil);
	zero := 0;
	for(;;) alt {
	s.lk <-= 1 =>
		s.lkpid = me;
		return;
	<-locktick =>
		if(s.lkpid != 0) {
			zero = 0;
			takeback(s);
		} else if(++zero >= Unheld) {
			zero = 0;
			stlk <-= 1;
			if(s.lkpid == 0)
				alt {
				<-s.lk =>
					;
				* =>
					;
				}
			<-stlk;
		}
	}
}

# a tick, every so often, to one process waiting for a lock
locktick: chan of int;

lockticker()
{
	for(;;) {
		sys->sleep(250);
		alt {
		locktick <-= 1 =>
			;
		* =>
			;
		}
	}
}

# after an operation raised in this process: what it held is let go
Session.letgo(s: self ref Session)
{
	if(s.lkpid == sys->pctl(0, nil))
		unlock(s);
}

unlock(s: ref Session)
{
	s.lkpid = 0;
	<-s.lk;
}

stlk: chan of int;	# (taking a lock back from a process that is gone)

takeback(s: ref Session)
{
	h := s.lkpid;
	if(h <= 0 || alive(h))
		return;
	stlk <-= 1;
	if(s.lkpid == h && !alive(h)) {
		alt {
		<-s.lk =>
			s.lkpid = 0;
		* =>
			;
		}
	}
	<-stlk;
}

# whether process pid is still there; a process in a name space with no
# devices (a page's realm) cannot see, and takes it that it is
alive(pid: int): int
{
	if(progstatus(pid))
		return 1;
	return !progstatus(sys->pctl(0, nil));
}

# by name first: a browser that has given up devices (charon.b's
# nodevices) still has /prog, and cannot attach #p
progstatus(pid: int): int
{
	fd := sys->open(sys->sprint("/prog/%d/status", pid), Sys->OREAD);
	if(fd == nil)
		fd = sys->open(sys->sprint("#p/%d/status", pid), Sys->OREAD);
	if(fd == nil)
		return 0;
	# one that broke is kept, and lets go of nothing
	buf := array[256] of byte;
	n := sys->read(fd, buf, len buf);
	if(n <= 0)
		return 1;
	(nil, f) := sys->tokenize(string buf[0:n], " \t");
	for(i := 0; i < 4 && f != nil; i++)
		f = tl f;
	return f == nil || hd f != "broken";
}

event(s: ref Session, e: string)
{
	lock(s);
	tellall(s, e);
	unlock(s);
}

# with the lock held
tellall(s: ref Session, e: string)
{
	for(l := s.listeners; l != nil; l = tl l)
		alt {
		hd l <-= e =>
			;
		* =>
			;	# a listener that does not keep up misses events
		}
	if(s.parent != nil)
		up(s, e);
}

Session.listen(s: self ref Session): chan of string
{
	c := chan[64] of string;
	lock(s);
	s.listeners = c :: s.listeners;
	unlock(s);
	return c;
}

Session.unlisten(s: self ref Session, c: chan of string)
{
	lock(s);
	r: list of chan of string;
	for(l := s.listeners; l != nil; l = tl l)
		if(hd l != c)
			r = hd l :: r;
	s.listeners = r;
	unlock(s);
}

# ---- navigation ----

Session.open(s: self ref Session, url: string)
{
	navto(s, typed(s, url), "GET", nil, nil, Hnew);
}

Session.show(s: self ref Session, data: array of byte, ctype, url: string): string
{
	if(ctype == nil)
		ctype = "text/html";
	pg: ref Pg;
	{
		pg = page->parse(data, ctype, url, s.width, s.height);
	} exception e {
	"*" =>
		return "internal error: " + e;
	}
	endrealm(s);
	lock(s);
	if(s.over) {
		unlock(s);
		closepg(pg);
		return "the session is closed";
	}
	supersede(s);	# whatever was loading
	if(unfrag(pg.url) != unfrag(s.url))
		history(s, s.url, Hnew, 0);
	old := s.pg;
	s.pg = pg;
	s.url = pg.url;
	s.title = pg.title;
	s.status = "done";
	unlock(s);
	endrealm(s);	# one that started since (startrealm)
	left(old, pg);
	event(s, "done " + s.url);
	return nil;
}

# What the user typed, as a URL.
typed(s: ref Session, u: string): string
{
	u = trim(u);
	if(u == "")
		return "about:blank";
	if(scheme(u) != nil)
		return u;
	if(u[0] == '/')
		return "file://" + u;
	if(s.url != "" && (u[0] == '#' || u[0] == '.' || u[0] == '?'))
		return resolve(s.url, u);
	return "https://" + u;
}

Session.goback(s: self ref Session): string
{
	return s.gohistory(-1);
}

Session.goforward(s: self ref Session): string
{
	return s.gohistory(1);
}

Session.gohistory(s: self ref Session, n: int): string
{
	lock(s);
	h := s.fwd;
	hist := Hforward;
	if(n < 0) {
		h = s.back;
		hist = Hback;
		n = -n;
	}
	if(n == 1 && s.frames != nil && (c := lastmoved(s, hist == Hback)) != nil) {
		unlock(s);
		if(hist == Hback)
			return c.gohistory(-1);
		return c.gohistory(1);
	}
	if(n <= 0 || len h < n) {	# (the most negative int is its own negation)
		unlock(s);
		if(hist == Hback)
			return "no previous page";
		return "no next page";
	}
	for(i := 1; i < n; i++)
		h = tl h;
	(u, nil, nil, nil) := hd h;
	s.hops = n;
	unlock(s);
	navto(s, u, "GET", nil, nil, hist);
	return nil;
}

Session.reload(s: self ref Session)
{
	if(s.parent != nil && s.url == s.parent.url)
		navto(s, "about:srcdoc", "GET", nil, nil, Hreload);
	else if(s.url != "")
		navto(s, s.url, "GET", nil, nil, Hreload);
}

# Whatever is loading is not to be the page any more, and need not be
# laid out (the session's lock held)
supersede(s: ref Session)
{
	s.gen++;
	if(s.want != nil)
		s.want.on = 0;
	s.want = ref Page->Want(1, nil, 0, nil, nil);
	if(s.parent != nil && s.parent.pg != nil) {
		(s.want.fp, s.want.fe, s.want.over) = (s.parent.pg, s.pnode, overs(s));
		s.want.from = s.parent.url;
		if(s.pg != nil)
			s.want.from = s.url;
	}
}

Session.stop(s: self ref Session)
{
	lock(s);
	supersede(s);
	stopped := prefix(s.status, "loading");
	if(stopped)
		s.status = "done";
	unlock(s);
	if(stopped)
		event(s, "stopped");
}

# key k typed at what has the page's focus: 1 if the page or its editing took it
Session.key(s: self ref Session, k, how: int): int
{
	if(s.keyf != nil && s.keyf.parent == s)
		return s.keyf.key(k, how);
	reply := chan[1] of int;
	if(s.pg == nil || hears(s) == nil)
		return 0;
	return ask(s, ref Event.Key(0, k, how, reply), reply);
}

Session.escape(s: self ref Session): int
{
	full := 0;
	if(!trylock(s, 500))
		return 0;
	if((pg := s.pg) != nil && pg.doc != nil)
		for(i := 1; i < pg.doc.n && !full; i++)
			full = pg.doc.nodes[i].kind == Dom->Element && pg.doc.hasattr(i, Dom->FULLSCREEN);
	unlock(s);
	if(!full)
		return 0;
	reply := chan[1] of int;
	ask(s, ref Event.Key(0, 27, 0, reply), reply);
	return 1;
}

# The session ends: what it was loading stops, and its page goes.  It
# shows no other: whoever still had it (an agent with its files, a tool's
# click) could send it somewhere after, and the page that came, its
# scripts running, was nobody's to close.
Session.close(s: self ref Session)
{
	lock(s);
	s.over = 1;
	unlock(s);
	s.stop();
	endrealm(s);
	lock(s);
	old := s.pg;
	s.pg = nil;
	fl := s.frames;
	s.frames = nil;
	unlock(s);
	endframes(fl);
	left(old, nil);
}

# A page the session has left, for another or none, is closed
left(old, now: ref Pg)
{
	if(old != nil && old != now)
		closepg(old);
}

# A page done with.  Each module that loads Style has an instance of
# its own, and this one's keeps the matcher a page's scripts' selectors
# were last matched with (hmatch, hselect), which holds the document:
# Page's close cannot reach it, and a page left for one whose scripts
# ask nothing stayed, every node (five pages visited: 35000 nodes).
closepg(pg: ref Pg)
{
	pg.close();
	style->forgetdoc(pg.doc);
}

Session.resize(s: self ref Session, width, height: int)
{
	lock(s);
	s.width = width;
	s.height = height;
	if(s.pg != nil) {
		{
			dolay(s, s.pg, Lrelayout, width, height);
		} exception e {
		"*" =>
			unlock(s);
			raise e;
		}
	}
	unlock(s);
}

# A browser's zoom: the page laid out again at another ratio of device
# pixels to the CSS px, as a denser screen has it (its media queries
# seeing a narrower viewport), and the pages after it at that ratio too
Session.zoom(s: self ref Session, r: real): real
{
	if(r <= 0.0)
		return page->dpr();	# asked, not changed
	lock(s);
	page->scale(r);
	r = page->dpr();
	if(s.pg != nil && s.pg.env.dpr != r) {
		s.pg.env.dpr = r;
		s.pg.computed = nil;	# every length: restyled whole, not what changed
		{
			dolay(s, s.pg, Lupdate, 0, 0);
		} exception e {
		"*" =>
			unlock(s);
			raise e;
		}
	}
	unlock(s);
	for(l := s.frames; l != nil; l = tl l)
		(hd l).s.zoom(r);
	return r;
}

# Where the page shown takes the session: a link followed or clicked, a
# form sent, a refresh, a script's word.  Whoever asked (the user's
# click, an agent's "follow 3", the page itself), the address is the
# page's, so it goes only where the page may send the browser
# (page->mayload): a page from the network had a link to
# file:///usr/someone/notes followed, and the file was the next page.
# What the user asks for by name (open, back, forward, reload) is
# navto.  nil, or why not.
navigate(s: ref Session, url, method, ctype: string, body: array of byte, hist: int): string
{
	if(!page->mayload(s.url, url)) {
		sch := lower(scheme(url));
		if(sch == "")
			sch = "file";
		return "a page from the network may not open a " + sch + ": address";
	}
	navto(s, url, method, ctype, body, hist);
	return nil;
}

# A URL's tabs and line ends taken out, as the URL Standard has it, and
# its other control characters escaped: url and history are files with
# a line for a URL, and one with a newline wrote a line of its own.
nobreaks(u: string): string
{
	for(i := 0; i < len u; i++)
		if(u[i] < ' ' || u[i] == 16r7f)
			break;
	if(i == len u)
		return u;
	r := u[0:i];
	for(; i < len u; i++) {
		c := u[i];
		if(c == '\t' || c == '\n' || c == '\r')
			continue;
		if(c < ' ' || c == 16r7f)
			r += sys->sprint("%%%.2X", c);
		else
			r[len r] = c;
	}
	return r;
}

navto(s: ref Session, url, method, ctype: string, body: array of byte, hist: int)
{
	url = nobreaks(url);
	if(url == "about:blank" && s.parent == nil)
		url = "data:text/html,";
	# (the page's realm may be stuck holding the lock: it goes first,
	# unless only the view moves within the page, which keeps it)
	if(!samedoc(s, url, method, hist)) {
		endrealm(s);
		boxes(s);
	}
	lock(s);
	if(s.over) {
		unlock(s);
		return;
	}
	# (a page still bringing in its pictures goes on: a script's
	# location.hash as it loaded left them unfetched)
	filling := prefix(s.status, "loading images ") && samedoc(s, url, method, hist);
	if(!filling)
		supersede(s);
	g := s.gen;
	if(s.pg != nil && (r := realmof(s)) != nil)
		r.g = g;	# a fragment keeps the page and its scripts
	# a link to elsewhere in this page moves the view, not the page
	if(samedoc(s, url, method, hist)) {
		frag := fragment(url);
		prev := s.url;
		at := wasat(s, hist);
		history(s, prev, hist, 1);
		s.url = url;
		moved := hist == Hback || hist == Hforward;
		if(moved && s.manual)
			at = s.at;
		if(at.y < 0)
			if(!s.placed)
				at = Point(0, target1(s, s.pg, frag));
		if(at.y < 0)
			at = Point(s.scrollx, s.scroll);	# (a fragment that is nowhere)
		s.at = at;
		(s.scrollx, s.scroll) = (at.x, at.y);
		if(!filling)
			s.status = "done";
		if(moved && (r = realmof(s)) != nil)
			spawn tellhist(r, ref Event.History(url, s.state, len s.back, len s.back + 1 + len s.fwd, s.hseq));
		unlock(s);
		event(s, "shown " + url);
		event(s, "done " + url);
		return;
	}
	s.status = "loading " + url;
	want := s.want;
	unlock(s);
	endrealm(s);	# one that started since (startrealm)
	event(s, "loading " + url);
	spawn loader(s, g, want, url, method, ctype, body, hist);
}

# whether going to url moves within the document shown: to a fragment
# of it, or by Back and Fwd to another entry of its (a script's
# pushState has any address).  Which document an entry is of it says;
# an address of the same page may be one loaded again since.
samedoc(s: ref Session, url, method: string, hist: int): int
{
	if(s.pg == nil || method != "GET" || hist == Hreload)
		return 0;
	if(hist == Hback || hist == Hforward) {
		(ok, nil, d, nil) := entry(s, hist);
		return ok && d == s.docid;
	}
	return hasfrag(url) && unfrag(url) == unfrag(s.url);
}

# the entry Back or Fwd goes to
entry(s: ref Session, hist: int): (int, Point, int, string)
{
	h := s.back;
	if(hist == Hforward)
		h = s.fwd;
	for(i := 1; i < s.hops && h != nil; i++)
		h = tl h;
	if(h == nil)
		return (0, Point(0, -1), 0, "");
	(nil, at, d, st) := hd h;
	return (1, at, d, st);
}

tellhist(r: ref Realm, e: ref Event)
{
	t := chan of int;
	spawn timeout(t, 5000);	# (a realm in a long task, or gone)
	alt {
	r.events <-= e =>
		;
	<-t =>
		;
	}
}

docids := 0;
navats := 0;

# the history as going from prev, by hist, leaves it; same: to another
# place in the same document
history(s: ref Session, prev: string, hist, same: int)
{
	if(s.parent != nil && prev != "" && prev == s.parent.url) {	# (a frame's own words have its page's address)
		prev = "about:blank";
		if(s.srcdoc != nil)
			prev = "about:srcdoc";
	}
	was := (prev, s.at, s.docid, s.state);
	(d, st) := (s.docid, "");
	case hist {
	Hback or Hforward =>
		(nil, nil, d, st) = entry(s, hist);
	Hreload =>
		st = s.state;
	* =>
		if(!same)
			d = ++docids;
	}
	if(d == 0)
		d = ++docids;
	if(!same)
		s.manual = s.hseq = 0;
	(s.docid, s.state) = (d, st);
	case hist {
	Hnew =>
		s.navat = ++navats;
		if(prev != "")
			s.back = was :: s.back;
		s.fwd = nil;
	Hback =>
		# the page left, then those passed over, go forward, as a
		# step at a time would have put them
		if(prev != "")
			s.fwd = was :: s.fwd;
		for(i := 1; i < s.hops && s.back != nil; i++) {
			s.fwd = hd s.back :: s.fwd;
			s.back = tl s.back;
		}
		if(s.back != nil)
			s.back = tl s.back;
	Hforward =>
		if(prev != "")
			s.back = was :: s.back;
		for(i := 1; i < s.hops && s.fwd != nil; i++) {
			s.back = hd s.fwd :: s.back;
			s.fwd = tl s.fwd;
		}
		if(s.fwd != nil)
			s.fwd = tl s.fwd;
	}
	s.hops = 1;
}

# where the view was on the page Back or Fwd goes to, as history has it
# (y -1 when it is neither)
wasat(s: ref Session, hist: int): Point
{
	if(hist != Hback && hist != Hforward)
		return Point(0, -1);
	return entry(s, hist).t1;
}

loader(s: ref Session, g: int, want: ref Page->Want, url, method, ctype: string, body: array of byte, hist: int)
{
	if(s.parent != nil && prefix(url, "about:")) {
		# a page whose words and address are its page's (HTML 7.4.3)
		(url, method, ctype, body) = ("about:blank", "about", nil, array of byte s.srcdoc);
	}
	(pg, err) := gorestricted(url, method, ctype, body, s.width, s.height, 0, want);
	if(pg == nil && err == Page->NOCONTENT) {
		if(s.pg != nil) {	# (HTML 7.4.5: the page shown stays)
			lock(s);
			here := g == s.gen;
			if(here)
				s.status = "done";
			unlock(s);
			if(here)
				framenothing(s);
			return;
		}
		url = "about:blank";
		(pg, err) = gorestricted(url, "GET", nil, nil, s.width, s.height, 0, want);
	}
	made: ref Pg;
	if(method == "about")
		made = pg;
	fl: list of ref Frame;
	ep: ref Pg;
	if(pg == nil && want.on)	# a page saying so, where the page would have been
		(ep, nil) = gorestricted(errorpage(url, err), "GET", nil, nil, s.width, s.height, 1, nil);
	if(pg == nil && (over := s.parent) != nil) {	# (said where the page it is in has its errors, before that is done)
		lock(over);
		if(over.pg != nil && g == s.gen)
			over.pg.errors = url + ": " + err :: over.pg.errors;
		unlock(over);
	}
	lock(s);
	if(g != s.gen) {
		unlock(s);
		# superseded or stopped.  The page made is closed, as one that
		# is left is: unclosed, its boxes (which point at their parents)
		# and through them its document wait for the collector, and
		# twenty links clicked one after another held twenty pages.
		if(pg != nil)
			closepg(pg);
		if(ep != nil)
			closepg(ep);
		return;
	}
	if(pg == nil) {
		old := s.pg;
		if(ep != nil) {
			history(s, s.url, hist, 0);
			fl = s.frames;
			s.frames = nil;
			s.pg = ep;
			s.box = s.nextbox;
			s.url = url;	# so that reload tries it again
			s.title = ep.title;
			s.scroll = s.scrollx = 0;
			s.at = Point(0, 0);
		}
		s.status = "error " + err;
		unlock(s);
		endframes(fl);
		left(old, s.pg);
		frameerror(s, url + ": " + err);
		event(s, "error " + err);
		return;
	}
	at := wasat(s, hist);
	history(s, s.url, hist, 0);
	old := s.pg;
	fl = s.frames;
	s.frames = nil;
	s.hoverf = s.pressf = s.keyf = nil;
	s.pg = pg;
	s.box = s.nextbox;
	s.made = made;
	s.url = pg.url;
	if((frag := fragment(url)) != nil && fragment(s.url) == nil)
		s.url += "#" + frag;
	s.title = pg.title;
	if(at.y < 0 && frag != nil)
		at = Point(0, target1(s, pg, frag));
	if(at.y < 0)
		at = Point(0, 0);
	s.at = at;
	(s.scrollx, s.scroll) = (at.x, at.y);
	pg.lazy = 1;	# its lazy images as the view comes near them
	pg.live = 1;
	if(s.parent != nil && (sf := frameof(s.parent, s.pnode)) != nil)
		sf.blank = 0;
	pg.view = at.y;
	u := s.url;
	s.status = "loading images " + u;
	unlock(s);
	endframes(fl);
	left(old, pg);
	event(s, "shown " + u);
	startrealm(s, g, pg);
	# the page is up; what it shows comes in behind it
	{
		syncframes(s);
		images(s, g, pg);
		syncframes(s);	# (as many as the pictures' sizes make room for)
		awaitframes(s, g);
		reply := chan[1] of string;
		spawn laymarked(pg, Lframes, 0, 0, reply);
		if((e := <-reply) != nil) {
			if(len e >= 13 && e[0:13] == "out of memory")
				toconsole(pg, "the page's frames were not loaded: " + e);
			else
				raise e;
		}
	} exception e {
	"*" =>
		sys->fprint(sys->fildes(2), "charon: %s: %s\n", u, e);
	}
	lock(s);
	if(g != s.gen) {
		unlock(s);
		return;
	}
	s.status = "done";
	unlock(s);
	event(s, "done " + u);
	refresh(s, g, pg);
}

# A page is done, and painted, before its script engine has started: a
# session's first takes seconds to, interpreted, and holds no lock as
# it does (jsdom.b's page1).  What reads the page waits here until it
# has: what is read then is what the page's scripts are making of it,
# and not the page before a script of it had run.  Not for the scripts
# themselves, which can run as long as they like.
Maxbegin: con 60000;	# ms

awaitrealm(s: ref Session, g: int)
{
	t0 := sys->millisec();
	while(g == s.gen && !s.over && (r := realmof(s)) != nil && !r.begun && !r.ended && sys->millisec() - t0 < Maxbegin)
		sys->sleep(10);
}

# Fetch and decode the page's images NFETCH at a time, and lay the page
# out again with those that have come, at most every BATCHMS, so that
# it fills in as they arrive.
NFETCH: con 6;
BATCHMS: con 250;

images(s: ref Session, g: int, pg: ref Pg)
{
	# the images it wants, and below where it shows them, are looked for
	# in every node: restricted, as the page's text is read (Rd).  In
	# this process, not restricted, a document its scripts made was
	# refused 3.8MB, with the session's lock held.
	rd := ref Rd(Rwanted, pg, nil, nil, nil, 0, Point(0, 0), Point(0, 0), 0, 0, nil, nil, nil, nil, nil);
	lock(s);
	err := readmarked(rd);
	urls := rd.urls;
	if((r := realmof(s)) != nil && r.pg == pg) {
		urls = claim(r, urls);
		r.imaging = 1;
	}
	urls = unsent(pg, urls);
	unlock(s);
	readerr(s, pg, "the images of", err);
	fetchpics(s, g, pg, urls);
}

# what of urls has not been sent for for pg; the rest it now has (the
# session's lock held): a view moved asks again for what is near it
unsent(pg: ref Pg, urls: list of string): list of string
{
	n: list of string;
	for(; urls != nil; urls = tl urls)
		if(!member(hd urls, pg.sent)) {
			pg.sent = hd urls :: pg.sent;
			n = hd urls :: n;
		}
	return rev(n);
}

# what of urls is not fetched or being fetched for the realm's page; the
# rest it now has (the session's lock held)
claim(r: ref Realm, urls: list of string): list of string
{
	n: list of string;
	for(; urls != nil; urls = tl urls)
		if(!member(hd urls, r.pics)) {
			r.pics = hd urls :: r.pics;
			n = hd urls :: n;
		}
	return rev(n);
}

# /env/pagetime: each image's fetch and decode said too (the decode
# waits its turn: one decodes at a time)
imgtime := 0;

fetchpics(s: ref Session, g: int, pg: ref Pg, urls: list of string)
{
	n := len urls;
	if(n == 0)
		return;
	s.fetching++;
	{
		fetchpics0(s, g, pg, urls, n);
	} exception {
	"*" =>
		;
	}
	s.fetching--;
}

# urls to be fetched for the page by the realm's helper: what laid the
# page out may be the realm itself, in its own name space, where a
# picture from another origin is refused as a script's fetch of it would
# be, and no decoder can be loaded.  Counted in fetching already
askpics(r: ref Realm, urls: list of string)
{
	for(n := 0; n < 500 && r.g == r.s.gen && (h := helperof(r)) != nil; n++)
		alt {
		h.reqs <-= ref Req.Pics(r, urls) =>
			return;
		* =>
			sys->sleep(10);
		}
	r.s.fetching--;
}

latepics(s: ref Session, g: int, pg: ref Pg, urls: list of string)
{
	fetchpics(s, g, pg, urls);
	s.fetching--;
}

fetchpics0(s: ref Session, g: int, pg: ref Pg, urls: list of string, n: int)
{
	(ok, nil) := sys->stat("/env/pagetime");
	imgtime = ok >= 0;
	# the sizes the layout shows them at, where it knows them: each is
	# decoded no smaller than that rather than the screen's width
	rd := ref Rd(Rsizes, pg, nil, nil, nil, 0, Point(0, 0), Point(0, 0), 0, 0, nil, nil, urls, nil, nil);
	readmarked(rd);
	sizes := rd.sizes;	# none, if refused
	if(imgtime)
		sys->fprint(sys->fildes(2), "page: images: %d of %d at a size the layout gives\n", len sizes, n);
	work := chan[n] of string;
	for(; urls != nil; urls = tl urls)
		work <-= hd urls;
	res := chan of ref Page->Pic;
	nw := NFETCH;
	if(nw > n)
		nw = n;
	spawn picmarked(s, g, pg, work, res, sizes, nw);
	tick := chan of int;
	stop := chan[1] of int;
	spawn ticker(tick, stop);
	batch: list of ref Page->Pic;
	live := 1;
	for(got := 0; got < n; ) alt {
	pic := <-res =>
		got++;
		if(pic != nil)
			batch = pic :: batch;
	<-tick =>
		if(batch != nil && live) {
			live = apply(s, g, pg, batch, got, n);
			batch = nil;
		}
	}
	stop <-= 1;
	if(batch != nil && live)
		apply(s, g, pg, batch, n, n);
}

picsome(s: ref Session, g: int, pg: ref Pg, urls: list of string)
{
	pics: list of ref Page->Pic;
	for(; urls != nil; urls = tl urls) {
		u := hd urls;
		pic: ref Page->Pic;
		{
			(data, ctype, err, final) := page->fetchimage(pg, u);
			pic = page->picture(u, data, ctype, err);
			pic.final = final;
		} exception e {
		"*" =>
			pic = ref Page->Pic(u, nil, nil, "internal error: " + e, nil, 0, 0, nil, nil, nil, nil, nil, 0, 0, 0);
		}
		pics = pic :: pics;
	}
	apply(s, g, pg, pics, len pics, len pics);
}

Session.images(s: self ref Session)
{
	pg := s.pg;
	if(pg == nil)
		return;
	pg.wantall();
	spawn images(s, s.gen, pg);
}

setting(name: string): string
{
	return page->setting(name);
}

Session.configure(s: self ref Session, line: string): string
{
	(nil, l) := sys->tokenize(line, " \t\n");
	if(l == nil)
		return "usage: name value";
	was := page->setting(hd l);
	if((err := page->set(line)) != nil)
		return err;
	now := page->setting(hd l);
	if(now == was || s.pg == nil)
		return nil;
	case hd l {
	"images" =>
		if(now == "on")
			spawn images(s, s.gen, s.pg);
	"fonts" =>
		s.reload();
	"effects" =>
		event(s, "update 0 0");	# drawn again, as it is
	"scripts" =>
		s.reload();	# its scripts run, or the page as it is without them
	}
	return nil;
}

settings(): string
{
	return page->settings();
}

savesettings(): string
{
	return page->save();
}

apply(s: ref Session, g: int, pg: ref Pg, batch: list of ref Page->Pic, got, n: int): int
{
	lock(s);
	if(g != s.gen) {
		unlock(s);
		return 0;
	}
	# placed by a process restricted as a realm is: placing them lays
	# the page out again, which in this process, not restricted, took
	# the heap's last eighth (page-fuzz 982283)
	reply := chan[1] of string;
	spawn installmarked(pg, batch, reply);
	if((e := <-reply) != nil)
		fault(s, "placing images", e);
	unlock(s);
	event(s, sys->sprint("update %d %d", got, n));
	return 1;
}

installmarked(pg: ref Pg, batch: list of ref Page->Pic, reply: chan of string)
{
	markrestricted();
	{
		spawn installone(pg, batch, reply);
	} exception {
	"*" =>
		reply <-= "out of memory: no process to place the images";
	}
}

installone(pg: ref Pg, batch: list of ref Page->Pic, reply: chan of string)
{
	err: string;
	{
		pg.install(batch);
	} exception e {
	"*" =>
		err = e;
		if(err == nil)
			err = "exception";
	}
	reply <-= err;
}

picfetcher(s: ref Session, g: int, pg: ref Pg, work: chan of string, res: chan of ref Page->Pic, sizes: list of (string, int, int))
{
	for(;;) alt {
	u := <-work =>
		if(g != s.gen) {
			res <-= nil;	# superseded: count it, fetch nothing
			continue;
		}
		pic: ref Page->Pic;
		perr: string;
		{
			t0 := sys->millisec();
			(data, ctype, err, final) := page->fetchimage(pg, u);
			t1 := sys->millisec();
			(mw, mh) := (0, 0);
			for(sl := sizes; sl != nil; sl = tl sl)
				if((hd sl).t0 == u) {
					(nil, mw, mh) = hd sl;
					break;
				}
			pic = page->picturefor(u, data, ctype, err, mw, mh);
			pic.final = final;
			if(imgtime)
				sys->fprint(sys->fildes(2), "page: image %s: fetched %d ms, decoded %d ms (%d bytes, %s)\n",
					u, t1-t0, sys->millisec()-t1, len data, ctype);
		} exception e {
		"*" =>
			pic = nil;
			perr = e;
		}
		if(perr != nil) {
			# made outside the handler: the fetcher is restricted, and a
			# refusal there broke it, and its picture was waited for
			# for ever
			{
				pic = ref Page->Pic(u, nil, nil, "internal error: " + perr, nil, 0, 0, nil, nil, nil, nil, nil, 0, 0, 0);
			} exception {
			"*" =>
				pic = nil;
			}
			perr = nil;
		}
		res <-= pic;
	* =>
		return;
	}
}

# The image fetchers, restricted (prog(3)) as the realm is: a page's
# pictures decoded at once take what they take of the heap, and a
# refusal is the picture's error, not the browser's or a window's.  If
# none can be spawned, each picture is counted as not had.
picmarked(s: ref Session, g: int, pg: ref Pg, work: chan of string, res: chan of ref Page->Pic, sizes: list of (string, int, int), nw: int)
{
	markrestricted();
	n := 0;
	for(i := 0; i < nw; i++) {
		{
			spawn picfetcher(s, g, pg, work, res, sizes);
			n++;
		} exception {
		"*" =>
			;
		}
	}
	if(n == 0)
		for(;;) alt {
		<-work =>
			res <-= nil;
		* =>
			return;
		}
}

# A page fetched, parsed, styled and laid out in a process restricted as
# the realm is.  A page with no scripts is as large as its source makes
# it: 200000 divs took the whole of a 128MB heap in the loader, which
# is the browser's, and what refused it was whatever asked next.
gorestricted(url, method, ctype: string, body: array of byte, w, h, req: int, want: ref Page->Want): (ref Pg, string)
{
	reply := chan[1] of (ref Pg, string, int);
	spawn gomarked(url, method, ctype, body, w, h, req, want, reply);
	(pg, err, raised) := <-reply;
	# the error made here, not restricted: in the restricted process a
	# handler that made a string was refused again and broke, and the
	# loader waited for its answer for ever
	if(raised && (len err < 13 || err[0:13] != "out of memory"))
		err = "internal error: " + err;
	return (pg, err);
}

gomarked(url, method, ctype: string, body: array of byte, w, h, req: int, want: ref Page->Want, reply: chan of (ref Pg, string, int))
{
	markrestricted();
	{
		spawn goone(url, method, ctype, body, w, h, req, want, reply);
	} exception {
	"*" =>
		reply <-= (nil, "out of memory: the page's loader could not be started", 1);
	}
}

# its handlers allocate nothing: it is restricted, and refused
goone(url, method, ctype: string, body: array of byte, w, h, req: int, want: ref Page->Want, reply: chan of (ref Pg, string, int))
{
	pg: ref Pg;
	err: string;
	raised := 0;
	if(!req && envint("/env/charonbreak")) {
		# (a fuzzer's: the raise breaks here, its stack whole; a
		# refusal of memory is the page's, as below)
		{
			(pg, err) = page->go(url, method, ctype, body, w, h, want);
		} exception e {
		"out of memory*" =>
			pg = nil;
			err = e;
			raised = 1;
		}
		reply <-= (pg, err, raised);
		return;
	}
	{
		if(req)
			(pg, err) = page->request(url, method, ctype, body, w, h);
		else
			(pg, err) = page->go(url, method, ctype, body, w, h, want);
	} exception e {
	"*" =>
		pg = nil;
		err = e;
		raised = 1;
	}
	reply <-= (pg, err, raised);
}

ticker(tick, stop: chan of int)
{
	for(;;) {
		sys->sleep(BATCHMS);
		alt {
		<-stop =>
			return;
		tick <-= 1 =>
			;
		}
	}
}

# <meta http-equiv=refresh content="N[; url=U]"> (HTML §4.2.5.3): go to
# U, or load this page again, after N seconds, unless something else
# has happened to the session by then.
refresh(s: ref Session, g: int, pg: ref Pg)
{
	if(!sandboxlets(s, "allow-scripts"))
		return;	# (nothing by itself in a sandbox without them)
	d := pg.doc;
	for(n := 1; n < d.n; n++) {
		nd := d.nodes[n];
		said := "";
		if(n == 1)	# (the Refresh header's: page.b's document)
			said = d.attr(1, "\u0000refresh");
		else if(nd.kind == Dom->Element && nd.ns == Dom->HTML && nd.tag == Dom->Tmeta && lower(d.attr(n, "http-equiv")) == "refresh")
			said = d.attr(n, "content");
		if(said == nil)
			continue;
		(secs, u) := refreshcontent(said);
		if(secs < 0)
			continue;
		if(u == "")
			u = unfrag(pg.url);
		else
			u = d.encquery(resolve(d.url, u));
		spawn refresher(s, g, u, secs);
		return;
	}
}

refresher(s: ref Session, g: int, url: string, secs: int)
{
	if(secs > 0)
		sys->sleep(secs * 1000);
	lock(s);
	live := s.gen == g;
	unlock(s);
	if(live && (e := navigate(s, url, "GET", nil, nil, Hnew)) != nil)
		sys->fprint(sys->fildes(2), "charon: refresh to %s: %s\n", url, e);
}

# "5; url=http://x", "0;URL='x'", "3" -> (seconds, url); seconds -1 if it
# is none (HTML 4.2.5.3's shared declarative refresh steps)
refreshcontent(c: string): (int, string)
{
	for(i := 0; i < len c && isws(c[i]); i++)
		;
	secs := 0;
	for(j := i; j < len c && c[j] >= '0' && c[j] <= '9'; j++)
		if(secs < 1000000)
			secs = secs * 10 + c[j] - '0';
	if(j == i && (j >= len c || c[j] != '.'))
		return (-1, nil);
	while(j < len c && (c[j] >= '0' && c[j] <= '9' || c[j] == '.'))
		j++;	# a fraction is ignored
	if(j < len c && !isws(c[j]) && c[j] != ';' && c[j] != ',')
		return (-1, nil);
	while(j < len c && isws(c[j]))
		j++;
	if(j < len c && (c[j] == ';' || c[j] == ','))
		j++;
	while(j < len c && isws(c[j]))
		j++;
	u := c[j:];
	if(u == "")
		return (secs, "");
	if(u[0] == 'u' || u[0] == 'U') {
		k := 3;
		if(len u < 4 || lower(u[0:3]) != "url")
			return (secs, trim(u));
		while(k < len u && isws(u[k]))
			k++;
		if(k >= len u || u[k] != '=')
			return (secs, trim(u));	# (a URL that begins so)
		for(k++; k < len u && isws(u[k]); k++)
			;
		u = u[k:];
	}
	if(u != "" && (u[0] == '\'' || u[0] == '"')) {
		for(k := 1; k < len u && u[k] != u[0]; k++)
			;
		u = u[1:k];
	}
	return (secs, trim(u));
}

isws(c: int): int
{
	return c == ' ' || c == '\t' || c == '\n' || c == '\r' || c == '\f';
}

# The page shown for one that could not be fetched.
errorpage(url, err: string): string
{
	h := "<!doctype html><title>Cannot load page</title>" +
		"<body style='font-family: sans-serif; margin: 2em 3em; color: #333'>" +
		"<h1 style='font-size: 1.4em; font-weight: normal'>Cannot load this page</h1>" +
		"<p style='overflow-wrap: anywhere; color: #555'>" + htmlesc(url) + "</p>" +
		"<p style='overflow-wrap: anywhere'>" + htmlesc(err) + "</p>";
	if(contains(err, "invalid IP address") || contains(err, "cs: ") || contains(err, "/net/cs"))
		h += "<p>The host name was not translated to an address: nothing is serving /net/cs " +
			"(ndb/cs, and on a machine without a host system ndb/dns too).</p>";
	return "data:text/html;charset=utf-8," + pctenc(h);
}

htmlesc(s: string): string
{
	r := "";
	for(i := 0; i < len s; i++)
		case s[i] {
		'<' => r += "&lt;";
		'>' => r += "&gt;";
		'&' => r += "&amp;";
		'\'' => r += "&#39;";
		'"' => r += "&quot;";
		* => r[len r] = s[i];
		}
	return r;
}

# percent-encode all but what a data: URL can carry plainly
pctenc(s: string): string
{
	b := array of byte s;
	r := "";
	for(i := 0; i < len b; i++) {
		c := int b[i];
		if(c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' || c == ' ' || c == '-' || c == '.' || c == ':' || c == ';' || c == '/' || c == '=' || c == ',')
			r[len r] = c;
		else
			r += sys->sprint("%%%.2X", c);
	}
	return r;
}

# Make the element the fragment names the :target, and return its y.
target(pg: ref Pg, frag: string): int
{
	return pg.target(frag);
}

absy(b: ref Box): int
{
	y := 0;
	for(; b != nil; b = b.parent)
		y += b.y;
	return y;
}

absx(b: ref Box): int
{
	x := 0;
	for(; b != nil; b = b.parent)
		x += b.x;
	return x;
}

# ---- the page as text ----

Session.text(s: self ref Session): string
{
	awaitrealm(s, s.gen);
	freshen(s);
	pg := s.pg;
	if(pg == nil)
		return "";
	rd := ref Rd(Rtext, pg, nil, nil, nil, 0, Point(0, 0), Point(0, 0), 0, 0, nil, nil, nil, nil, nil);
	lock(s);	# a layout lets go of the boxes it replaced
	err := readmarked(rd);
	unlock(s);
	readerr(s, pg, "the text of", err);
	return rd.text;
}

textof(pg: ref Pg): string
{
	a := ref Acc(nil, nil);
	blocktext(pg, pg.root, nil, a);
	r := "";
	for(l := rev(a.vis); l != nil; l = tl l)
		r += hd l + "\n";
	return r;
}

# What a reader of the whole page makes (Session.text, links, fields).
# A document the page's scripts made is as large as the realm's share
# of the heap, and a reader of all of it, in the asker's process (the
# window's, the file server's, an agent's), took what was left: the
# forms of a page cloned into itself were refused 16MB, and the reader
# broke (page-fuzz 880985).  So it reads in a process restricted as
# the realm is, and a refusal is an empty answer, said on the page's
# console.
Rd: adt {
	op:	int;
	pg:	ref Pg;
	text:	string;
	links:	list of ref Link;
	fields:	array of ref Field;
	n:	int;	# Rshown's node
	p0, p1:	Point;	# Rsel's: what the selection is between,
	words, every:	int;	# how it is taken,
	rects:	list of Rect;	# and where it is drawn
	chosen:	list of (int, string);	# Rfields': the files chosen
	urls:	list of string;	# Rwanted's; Rsizes' are given
	sizes:	list of (string, int, int);
	dst:	ref Draw->Image;	# Rpaint's: the page drawn on it, scrolled by p0
};

Rtext, Rhidden, Rlinks, Rfields, Rshown, Rsel, Rfind, Rwanted, Rsizes, Rpaint: con iota;

readmarked(rd: ref Rd): string
{
	reply := chan[1] of string;
	spawn readmark(rd, reply);
	return <-reply;
}

readmark(rd: ref Rd, reply: chan of string)
{
	markrestricted();
	{
		spawn readone(rd, reply);
	} exception {
	"*" =>
		reply <-= "out of memory: no process to read the page";
	}
}

readone(rd: ref Rd, reply: chan of string)
{
	err: string;
	{
		case rd.op {
		Rtext =>
			rd.text = textof(rd.pg);
		Rhidden =>
			rd.text = hiddenof(rd.pg);
		Rlinks =>
			rd.links = linksof(rd.pg.doc);
		Rfields =>
			rd.fields = fieldsof(rd.pg.doc, rd.chosen);
		Rshown =>
			rd.text = shown(rd.pg.doc, dom->flat(rd.pg.doc), rd.n, 0);
		Rfind =>
			rd.text = findlines(textof(rd.pg), rd.text);
		Rsel =>
			(rd.text, rd.rects) = selection1(rd.pg, rd.p0, rd.p1, rd.words, rd.every);
		Rwanted =>
			rd.urls = rd.pg.wanted();
		Rsizes =>
			rd.sizes = rd.pg.shown(rd.urls);
		Rpaint =>
			rd.pg.paint(rd.dst, rd.p0);
		}
	} exception e {
	"*" =>
		err = e;
		if(err == nil)
			err = "exception";
	}
	reply <-= err;
}

# a reader's error: none, a refusal of memory (said, and nothing read),
# or raised again
readerr(s: ref Session, pg: ref Pg, what, err: string)
{
	if(err == nil)
		return;
	if(len err >= 13 && err[0:13] == "out of memory") {
		toconsole(pg, what + " the page could not be read: " + err);
		fault(s, "reading " + what, err);
		return;
	}
	raise err;
}

# What text cannot show a person: so a page cannot put words before an
# agent reading text that its reader would not see (a prompt in white
# on white, behind opacity 0, off the page).  They are kept here, each
# with why, for an agent that wants them.
Session.hidden(s: self ref Session): string
{
	awaitrealm(s, s.gen);
	freshen(s);
	pg := s.pg;
	if(pg == nil)
		return "";
	rd := ref Rd(Rhidden, pg, nil, nil, nil, 0, Point(0, 0), Point(0, 0), 0, 0, nil, nil, nil, nil, nil);
	lock(s);
	err := readmarked(rd);
	unlock(s);
	readerr(s, pg, "the hidden text of", err);
	return rd.text;
}

hiddenof(pg: ref Pg): string
{
	a := ref Acc(nil, nil);
	blocktext(pg, pg.root, nil, a);
	r := "";
	for(l := rev(a.hid); l != nil; l = tl l)
		r += hd l + "\n";
	return r;
}

# text a walk finds, reversed: what is seen, and what is not ("why\ttext")
Acc: adt {
	vis:	list of string;
	hid:	list of string;
};

# The text of b and its descendants, one string per block.  why, if not
# nil, is why b's content cannot be seen (an ancestor's).
blocktext(pg: ref Pg, b: ref Box, why: string, a: ref Acc)
{
	if(why == nil)
		why = boxhidden(pg, b);
	if(b.orth != nil) {
		# laid out across its parent: its text is its inner box's
		blocktext(pg, b.orth, why, a);
		return;
	}
	if(b.st != nil && b.st.visibility != Style->Vvisible && b.kids == nil)
		return;
	if(b.kind == Layout->Krow) {
		row := "";
		for(i := 0; i < len b.kids; i++) {
			c := ref Acc(nil, nil);
			blocktext(pg, b.kids[i], why, c);
			t := join(rev(c.vis), " ");
			if(row != "")
				row += "\t";
			row += t;
			for(hl := rev(c.hid); hl != nil; hl = tl hl)
				a.hid = hd hl :: a.hid;
		}
		if(trim(row) != "")
			a.vis = row :: a.vis;
		return;
	}
	if(len b.lines > 0) {
		pre := b.st != nil && (b.st.whitespace == Style->Wpre ||
			b.st.whitespace == Style->Wprewrap || b.st.whitespace == Style->Wbreakspaces);
		bx := absx(b);
		by := absy(b);
		t := "";
		hid: list of (string, string);	# why, its text in this block
		for(i := 0; i < len b.lines; i++) {
			(lt, lh) := linetext(pg, b.lines[i], why, bx, by);
			for(; lh != nil; lh = tl lh)
				hid = addhid(hid, hd lh);
			if(pre) {
				if(lt != "")
					a.vis = lt :: a.vis;
				continue;
			}
			if(t != "" && lt != "" && t[len t - 1] != ' ' && lt[0] != ' ')
				t += " ";
			t += lt;
		}
		t = squash(t);
		if(t != "")
			a.vis = t :: a.vis;
		for(hl := rev2(hid); hl != nil; hl = tl hl)
			if((ht := squash((hd hl).t1)) != "")
				a.hid = (hd hl).t0 + "\t" + ht :: a.hid;
		# floats and positioned boxes among the inline content
		for(i = 0; i < len b.kids; i++) {
			k := b.kids[i];
			if(!k.inl && k.kind != Layout->Ktext && k.kind != Layout->Kmarker && k.parent == b)
				blocktext(pg, k, why, a);
		}
	} else
		for(i := 0; i < len b.kids; i++)
			if(b.kids[i].parent == b)
				blocktext(pg, b.kids[i], why, a);
	# a positioned box is its containing block's (its parent), though
	# kept among its own parent's kids: there it was read twice
	for(l := b.pos; l != nil; l = tl l)
		blocktext(pg, hd l, why, a);
}

addhid(l: list of (string, string), h: (string, string)): list of (string, string)
{
	return addhidat(l, h, 1);
}

# sep: whether a blank comes between this and the text before it of
# the same reason, if neither has one
addhidat(l: list of (string, string), h: (string, string), sep: int): list of (string, string)
{
	(why, t) := h;
	r: list of (string, string);
	found := 0;
	for(; l != nil; l = tl l) {
		(w, x) := hd l;
		if(w == why && !found) {
			if(sep && x != "" && t != "" && x[len x - 1] != ' ' && t[0] != ' ')
				x += " ";
			x += t;
			found = 1;
		}
		r = (w, x) :: r;
	}
	if(!found)
		r = h :: r;
	return rev2(r);
}

rev2(l: list of (string, string)): list of (string, string)
{
	r: list of (string, string);
	for(; l != nil; l = tl l)
		r = hd l :: r;
	return r;
}

# a line's text that is seen, and what of it is not, by why
linetext(pg: ref Pg, ln: ref Line, why: string, bx, by: int): (string, list of (string, string))
{
	t := "";
	hid: list of (string, string);
	end := -1;
	hend := -1;
	for(i := 0; i < len ln.frags; i++) {
		f := ln.frags[i];
		piece := "";
		fw := why;
		case f.kind {
		Layout->Ftext =>
			piece = f.text;
			if(fw == nil)
				fw = fraghidden(pg, f, bx, by);
		Layout->Fatomic =>
			if(fw == nil && f.box != nil)
				fw = boxhidden(pg, f.box);
			if(fw == nil) {
				c := ref Acc(nil, nil);
				piece = atomtext(pg, f.box, c);
				for(hl := rev(c.hid); hl != nil; hl = tl hl) {
					(w, x) := splittab(hd hl);
					hid = addhid(hid, (w, x));
				}
			} else {
				# all of it, seen there or not, is not seen here
				c := ref Acc(nil, nil);
				t0 := atomtext(pg, f.box, c);
				for(hl := rev(c.hid); hl != nil; hl = tl hl) {
					(nil, x) := splittab(hd hl);
					if(t0 != "")
						t0 += " ";
					t0 += x;
				}
				hid = addhid(hid, (fw, t0));
			}
			fw = nil;
		}
		if(piece == "")
			continue;
		if(fw != nil) {
			hid = addhidat(hid, (fw, piece), f.x > hend + 1);
			hend = f.x + f.w;
			continue;
		}
		if(t != "" && f.x > end + 1 && t[len t - 1] != ' ' && piece[0] != ' ')
			t += " ";
		t += piece;
		end = f.x + f.w;
	}
	return (t, hid);
}

splittab(s: string): (string, string)
{
	for(i := 0; i < len s; i++)
		if(s[i] == '\t')
			return (s[0:i], s[i+1:]);
	return ("", s);
}

atomtext(pg: ref Pg, b: ref Box, a: ref Acc): string
{
	if(b.kind == Layout->Kreplaced) {
		if(b.node != 0 && pg.doc.nodes[b.node].tag == Dom->Timg)
			return pg.doc.attr(b.node, "alt");
		# a password is drawn a bullet a character; read, it says
		# only that there is one, not how long (masked)
		if(b.node != 0 && pg.doc.nodes[b.node].tag == Dom->Tinput && pg.doc.attr(b.node, "value") != "" &&
		   (lower(pg.doc.attr(b.node, "type")) == "password" || issecret(pg.doc, b.node)))
			return masked(b.text);
		return b.text;
	}
	blocktext(pg, b, nil, a);
	return join(rev(a.vis), " ");
}

# Why a box's content cannot be seen, whatever it holds: nil if it can.
# Off the page by where it is only if it has an area (a box of none is
# where its content is not), and only above or left of it: what is
# past its right or bottom edge is scrolled to.
boxhidden(pg: ref Pg, b: ref Box): string
{
	st := b.st;
	if(st == nil)
		return nil;
	if(st.opacity <= 0.0)
		return "opacity 0";
	if(b.node != 0 && b.kind != Layout->Ktext && (b.w <= 1 || b.h <= 1) &&
	   (st.overflowx != Style->Ovisible || st.overflowy != Style->Ovisible))
		return "clipped";
	if(b.w > 0 && b.h > 0 && b.parent != nil) {
		x := absx(b);
		y := absy(b);
		if(x + b.w <= 0 || y + b.h <= 0)
			return "off the page";
	}
	return nil;
}

# Why a run of text cannot be seen: nil if it can.  bx, by: where its
# block is on the page.
fraghidden(pg: ref Pg, f: ref Frag, bx, by: int): string
{
	b := f.box;
	if(b == nil || b.st == nil)
		return nil;
	st := b.st;
	if(st.visibility != Style->Vvisible)
		return "visibility";
	if(st.fontsize < 1.0)
		return "no size";
	x := bx + f.x;
	y := by + f.y;
	if(f.w > 0 && x + f.w <= 0 || f.h > 0 && y + f.h <= 0)
		return "off the page";
	if((st.color & 16rff) == 0)
		return "transparent";
	(known, bg) := behind(pg, b);
	if(known && near(st.color, bg))
		return "background colour";
	return nil;
}

# The opaque colour behind a box: its own or an ancestor's background,
# white at the root; not known where an image or a colour that lets through
# what is behind it comes first (not known here: 0). Only its ancestors
# are looked at, so a positioned box another of them holds, which may
# be drawn under the text (Bootstrap's navigation
# bar is a gradient in an ::after at z-index -1), makes it unknown.
behind(nil: ref Pg, b: ref Box): (int, int)
{
	from: ref Box;
	for(; b != nil; (from, b) = (b, b.parent)) {
		for(pl := b.pos; pl != nil; pl = tl pl)
			if(hd pl != from && paints(hd pl))
				return (0, 0);
		st := b.st;
		if(st == nil)
			continue;
		if(st.bg != nil && len st.bg > 0 && hasimage(st))
			return (0, 0);
		a := st.bgcolor & 16rff;
		if(a == 16rff)
			return (1, st.bgcolor);
		if(a != 0)
			return (0, 0);
	}
	return (1, int 16rffffffff);
}

paints(b: ref Box): int
{
	st := b.st;
	return st != nil && (st.bgcolor & 16rff) != 0 || st != nil && st.bg != nil && hasimage(st);
}

hasimage(st: ref Style->St): int
{
	for(i := 0; i < len st.bg; i++)
		if(st.bg[i] != nil && st.bg[i].img != nil)
			return 1;
	return 0;
}

# two colours a reader cannot tell apart: every channel within 8 of 255
near(c1, c2: int): int
{
	for(sh := 8; sh <= 24; sh += 8) {
		d := ((c1 >> sh) & 16rff) - ((c2 >> sh) & 16rff);
		if(d < -8 || d > 8)
			return 0;
	}
	return 1;
}

Session.find(s: self ref Session, what: string): string
{
	if(what == "")
		return "";
	awaitrealm(s, s.gen);
	freshen(s);
	pg := s.pg;
	if(pg == nil)
		return "";
	# the page's text split and searched restricted, as it is read (Rd)
	rd := ref Rd(Rfind, pg, lower(what), nil, nil, 0, Point(0, 0), Point(0, 0), 0, 0, nil, nil, nil, nil, nil);
	err := readmarked(rd);
	if(err != nil)
		rd.text = nil;
	readerr(s, pg, "the text of", err);
	return rd.text;
}

findlines(text, w: string): string
{
	r := "";
	(nil, l) := sys->tokenize(text, "\n");
	for(; l != nil; l = tl l)
		if(contains(lower(hd l), w))
			r += hd l + "\n";
	return r;
}

# ---- links ----

Session.links(s: self ref Session): array of ref Link
{
	awaitrealm(s, s.gen);
	pg := s.pg;
	if(pg == nil)
		return nil;
	rd := ref Rd(Rlinks, pg, nil, nil, nil, 0, Point(0, 0), Point(0, 0), 0, 0, nil, nil, nil, nil, nil);
	lock(s);	# the page's scripts change the document holding it
	err := readmarked(rd);
	unlock(s);
	readerr(s, pg, "the links of", err);
	return toarray(rd.links);
}

linksof(d: ref Doc): list of ref Link
{
	r: list of ref Link;
	for(n := 1; n < d.n; n++) {
		nd := d.nodes[n];
		if(nd.kind != Dom->Element || nd.ns != Dom->HTML)
			continue;
		case nd.tag {
		Dom->Ta or Dom->Tarea =>
			if(!d.hasattr(n, "href")) {
				if(scriptonly(d, n))
					r = ref Link(n, "-", linktext(d, n)) :: r;
				continue;
			}
			u := d.encquery(resolve(d.url, d.attr(n, "href")));
			if(lower(scheme(u)) == "javascript") {
				# a link a script acts on: follow clicks it
				r = ref Link(n, "-", linktext(d, n)) :: r;
				continue;
			}
			r = ref Link(n, u, linktext(d, n)) :: r;
		Dom->Tiframe or Dom->Tframe =>
			# a frame's document is not in text (charon(1), BUGS):
			# its address is a link to it, so a reader can go there
			src := d.attr(n, "src");
			if(src == "")
				continue;
			u := d.encquery(resolve(d.url, src));
			case lower(scheme(u)) {
			"http" or "https" or "file" =>
				t := d.attr(n, "title");
				if(t == "")
					t = d.attr(n, "name");
				r = ref Link(n, u, squash("[frame] " + t)) :: r;
			}
		* =>
			if(!iscontrol(d, n) && scriptonly(d, n))
				r = ref Link(n, "-", linktext(d, n)) :: r;
		}
	}
	return r;
}

# A link's or control's text as shown, else its image's alt, its
# aria-label, its title.
linktext(d: ref Doc, n: int): string
{
	t := squash(labeltext(d, n));
	if(t == "") {
		if((img := d.find(n, Dom->Timg)) != 0)
			t = d.attr(img, "alt");
		if(t == "")
			t = d.attr(n, "aria-label");
		if(t == "")
			t = d.attr(n, "title");
		if(t == "")
			t = d.attr(n, "alt");
	}
	return squash(t);
}

# An element a person clicks that only a page's script acts on: it has
# an onclick, or says it is a button or link (an ARIA role) and has no
# address.  A listener added by addEventListener leaves no attribute
# and is not seen here.  follow clicks it, as it follows a link.
scriptonly(d: ref Doc, n: int): int
{
	if(d.hasattr(n, "onclick"))
		return 1;
	case lower(d.attr(n, "role")) {
	"button" or "link" or "menuitem" or "tab" or "option" or "switch" =>
		return 1;
	}
	return 0;
}

toarray(l: list of ref Link): array of ref Link
{
	a := array[len l] of ref Link;
	for(i := len a - 1; i >= 0; i--) {
		a[i] = hd l;
		l = tl l;
	}
	return a;
}

linkstext(a: array of ref Link): string
{
	r := "";
	for(i := 0; i < len a; i++)
		r += sys->sprint("%d %s %s\n", i+1, word(a[i].url), a[i].text);
	return r;
}

# A field of a line that the page chose: one word.  Blanks and control
# characters are written %XX (a name or URL with a newline in it was a
# line of its own, which a reader took for another link or control;
# with a blank, the fields after it were anyone's guess).
word(s: string): string
{
	for(i := 0; i < len s; i++)
		if(s[i] <= ' ' || s[i] == 16r7f)
			break;
	if(i == len s)
		return s;
	r := s[0:i];
	for(; i < len s; i++) {
		c := s[i];
		if(c <= ' ' || c == 16r7f)
			r += sys->sprint("%%%.2X", c);
		else
			r[len r] = c;
	}
	return r;
}

Session.follow(s: self ref Session, n: int): string
{
	a := s.links();
	if(n < 1 || n > len a)
		return sys->sprint("no link %d", n);
	if(a[n-1].url == "-")
		return s.click(a[n-1].node);	# a script acts on it
	return navigate(s, a[n-1].url, "GET", nil, nil, Hnew);
}

# ---- forms ----

iscontrol(d: ref Doc, n: int): int
{
	nd := d.nodes[n];
	if(nd.kind != Dom->Element || nd.ns != Dom->HTML)
		return 0;
	case nd.tag {
	Dom->Tinput or Dom->Tselect or Dom->Ttextarea or Dom->Tbutton =>
		return 1;
	}
	return 0;
}

# form numbers: forms[n] is the number of the form node n is in, 0 if
# none, -1 if n is not in the document.  The tree is walked from the
# document (node 1), in its order, then each shadow tree whose host is
# in it: a node's index is when it was made, and a page's scripts make
# nodes in any order, move them, and keep some out of the document (a
# framework's copies of a form it is not showing), which are not the
# page's controls.  A template's content is not in the document either
# (HTML §4.13.1), though its nodes are the template's children here.
# A control with a form attribute is in the form with that id, or in
# none (§4.10.17.3).  order is the nodes in the document, in its order.
formnumbers(d: ref Doc): (array of int, array of int, array of int)
{
	# the nodes in order in an array, not a list: four bytes a node
	# and not a list cell's 56, as this runs in whoever asks (the
	# session's reader of forms, not restricted) on a document the
	# realm's scripts made as large as its share allows (a page that
	# cloned itself into itself: the list filled the rest of the heap,
	# and the browser was refused memory)
	forms := array[d.n] of {* => -1};
	order := array[d.n] of int;
	nodes: list of int;	# the form elements, reversed
	nf := 0;
	no := 0;
	(nf, nodes, no) = formwalk(d, 1, forms, nf, nodes, order, no);
	for(more := 1; more; ) {
		more = 0;
		for(l := d.shadows; l != nil; l = tl l) {
			(host, root) := hd l;
			if(host > 0 && host < d.n && forms[host] >= 0 && root > 0 && root < d.n && forms[root] < 0) {
				(nf, nodes, no) = formwalk(d, root, forms, nf, nodes, order, no);
				more = 1;
			}
		}
	}
	fnode := array[nf+1] of {* => 0};
	for(i := nf; nodes != nil; nodes = tl nodes)
		fnode[i--] = hd nodes;
	a := order[0:no];
	owners(d, forms, a);
	return (forms, fnode, a);
}

# formnumbers for a click, a set or a submit, which are in the process of
# whoever asked: made in one restricted as a page's readers are (Rd), and
# nil if there is no memory for it, when there is no form to be found.  A
# page's scripts make a document that takes megabytes here, and the
# browser was refused them.
Forms: adt {
	forms, fnode, order:	array of int;
};

formnums(d: ref Doc): (array of int, array of int, array of int)
{
	f := ref Forms;
	reply := chan[1] of string;
	spawn formsmark(d, f, reply);
	err := <-reply;
	if(err != nil) {
		if(len err >= 13 && err[0:13] == "out of memory")
			return (nil, nil, nil);
		raise err;
	}
	return (f.forms, f.fnode, f.order);
}

formsmark(d: ref Doc, f: ref Forms, reply: chan of string)
{
	markrestricted();
	{
		spawn formsone(d, f, reply);
	} exception {
	"*" =>
		reply <-= "out of memory";
	}
}

formsone(d: ref Doc, f: ref Forms, reply: chan of string)
{
	err: string;
	{
		(f.forms, f.fnode, f.order) = formnumbers(d);
	} exception e {
	"*" =>
		err = e;
		if(err == nil)
			err = "exception";
	}
	reply <-= err;
}

# number the forms under root, and the nodes in them
formwalk(d: ref Doc, root: int, forms: array of int, nf: int, nodes: list of int, order: array of int, no: int): (int, list of int, int)
{
	# Within forms, which is as long as the document was when the
	# walk began: a node made after (by a page's script, if the caller
	# does not hold the lock) is left out with what follows it, and
	# the walk takes no more steps than there are nodes.  It indexed
	# forms with every node there was ("array bounds error").
	nn := len forms;
	forms[root] = 0;
	n := d.nodes[root].first;
	for(k := 0; n > 0 && n < nn && k < 2*nn; k++) {
		nd := d.nodes[n];
		if(nd.kind == Dom->Element && nd.ns == Dom->HTML && nd.tag == Dom->Tform) {
			nf++;
			nodes = n :: nodes;
			forms[n] = nf;
		} else if(nd.parent > 0 && nd.parent < nn)
			forms[n] = forms[nd.parent];
		else
			forms[n] = 0;
		if(no < len order)
			order[no++] = n;
		if(nd.first > 0 && nd.first < nn && !(nd.kind == Dom->Element && nd.ns == Dom->HTML && nd.tag == Dom->Ttemplate)) {
			n = nd.first;
			continue;
		}
		while(n != root && n > 0 && n < nn && (d.nodes[n].next <= 0 || d.nodes[n].next >= nn))
			n = d.nodes[n].parent;
		if(n == root || n <= 0 || n >= nn)
			break;
		n = d.nodes[n].next;
	}
	return (nf, nodes, no);
}

# controls whose form attribute names their form: the first element in
# the document with that id, if it is a form
owners(d: ref Doc, forms, order: array of int)
{
	want: list of string;
	for(i := 0; i < len order; i++) {
		n := order[i];
		if(!iscontrol(d, n))
			continue;
		if(d.hasattr(n, "form"))
			want = d.attr(n, "form") :: want;
		else if((k := int d.attr(n, "\u0000form")) > 0 && k < len forms &&
		    d.nodes[k].tag == Dom->Tform && forms[k] > 0)
			forms[n] = forms[k];	# (the parser's: html.b's informof)
	}
	if(want == nil)
		return;
	found: list of (string, int);
	for(i = 0; i < len order && want != nil; i++) {
		n := order[i];
		if(d.nodes[n].kind != Dom->Element || (id := d.attr(n, "id")) == "" || !member(id, want))
			continue;
		want = remove(id, want);
		nd := d.nodes[n];
		if(nd.ns == Dom->HTML && nd.tag == Dom->Tform)
			found = (id, forms[n]) :: found;
	}
	for(i = 0; i < len order; i++) {
		n := order[i];
		if(!iscontrol(d, n) || !d.hasattr(n, "form"))
			continue;
		id := d.attr(n, "form");
		forms[n] = 0;
		for(l := found; l != nil; l = tl l)
			if((hd l).t0 == id)
				forms[n] = (hd l).t1;
	}
}

member(s: string, l: list of string): int
{
	for(; l != nil; l = tl l)
		if(hd l == s)
			return 1;
	return 0;
}

remove(s: string, l: list of string): list of string
{
	r: list of string;
	for(; l != nil; l = tl l)
		if(hd l != s)
			r = hd l :: r;
	return r;
}

# n's text as shown, through the flat tree f (a slot's text is what the
# page put in it, a host's its shadow tree's), leaving out style sheets
# and scripts; the document's own tree if f is nil or n is not shown
shown(d: ref Doc, f: ref Dom->Flat, n, max: int): string
{
	if(f == nil || n >= len f.first || f.first[n] == 0 && f.parent[n] == 0) {
		if(max > 0)
			return labeltext(d, n);
		return d.textof(n);
	}
	s := "";
	m := f.first[n];
	while(m > 0 && m < d.n && (max <= 0 || len s < max)) {
		nd := d.nodes[m];
		if(nd.kind == Dom->Text)
			s += nd.text;
		if(f.first[m] != 0 && !(nd.kind == Dom->Element && (nd.tag == Dom->Tstyle || nd.tag == Dom->Tscript))) {
			m = f.first[m];
			continue;
		}
		while(m != n && m != 0 && f.next[m] == 0)
			m = f.parent[m];
		if(m == n || m == 0)
			break;
		m = f.next[m];
	}
	return s;
}

kindof(d: ref Doc, n: int): string
{
	case d.nodes[n].tag {
	Dom->Tselect =>
		return "select";
	Dom->Ttextarea =>
		return "textarea";
	Dom->Tbutton =>
		t := lower(d.attr(n, "type"));
		if(t == "reset" || t == "button")
			return t;
		return "submit";
	}
	t := lower(d.attr(n, "type"));
	case t {
	"" or "text" or "search" or "email" or "url" or "tel" or "password" or "number" or
	"hidden" or "checkbox" or "radio" or "submit" or "reset" or "button" or "image" or
	"file" or "range" or "color" or "date" or "time" or "datetime-local" or "month" or "week" =>
		if(t == "")
			t = "text";
		return t;
	}
	return "text";
}

field(d: ref Doc, form, n: int, chosen: list of (int, string)): ref Field
{
	f := ref Field(form, n, kindof(d, n), d.attr(n, "name"), nil, 0, nil, disabled(d, n), d.hasattr(n, "readonly"),
		d.nodes[n].tag == Dom->Tselect && d.hasattr(n, "multiple"), nil, issecret(d, n));
	case f.kind {
	"file" =>
		for(; chosen != nil; chosen = tl chosen)
			if((hd chosen).t0 == n)
				f.value = (hd chosen).t1;
	"select" =>
		first := "";
		got := 0;
		ops: list of (string, string, int);
		for(o := d.nodes[n].first; o != 0; o = nextin(d, o, n)) {
			if(d.nodes[o].tag != Dom->Toption)
				continue;
			label := squash(labeltext(d, o));
			v := label;
			if(d.hasattr(o, "value"))
				v = d.attr(o, "value");
			sel := d.hasattr(o, "selected");
			if(first == "" && ops == nil)
				first = v;
			if(sel && !got) {
				f.value = v;
				got = 1;
			}
			ops = (v, label, sel) :: ops;
		}
		# a select of one choice with none marked shows and sends its
		# first; one of several with none chosen sends nothing (HTML
		# 4.10.7, 4.10.21.4: it sent its first, a choice nobody made)
		if(!got && !f.multiple)
			f.value = first;
		for(; ops != nil; ops = tl ops)
			f.options = hd ops :: f.options;
	"textarea" =>
		f.value = d.textof(n);
	"button" or "submit" or "reset" =>
		f.value = d.attr(n, "value");
		if(d.nodes[n].tag == Dom->Tbutton && f.value == "")
			f.value = squash(labeltext(d, n));
	"checkbox" or "radio" =>
		f.value = d.attr(n, "value");
		if(!d.hasattr(n, "value"))
			f.value = "on";
		f.checked = d.hasattr(n, "checked");
	* =>
		f.value = d.attr(n, "value");
	}
	return f;
}

# A label's text: a link's, an option's, a button's, the title's.  It
# is read off the start of what is in n, up to Maxlabel characters: a
# document a page's script has cloned into itself has links holding
# all of it, and their text, made whole for each, took the heap (the
# session's reader was refused it and died).
Maxlabel: con 4096;

labeltext(d: ref Doc, n: int): string
{
	s := "";
	for(m := d.nodes[n].first; m != 0 && len s < Maxlabel; m = nextin(d, m, n))
		if(d.nodes[m].kind == Dom->Text) {
			t := d.nodes[m].text;
			if(len s + len t > Maxlabel)
				t = t[0:Maxlabel - len s];
			s += t;
		}
	return s;
}

nextin(d: ref Doc, n, top: int): int
{
	if(d.nodes[n].first != 0)
		return d.nodes[n].first;
	while(n != top && n != 0) {
		if(d.nodes[n].next != 0)
			return d.nodes[n].next;
		n = d.nodes[n].parent;
	}
	return 0;
}

Session.fields(s: self ref Session): array of ref Field
{
	awaitrealm(s, s.gen);
	pg := s.pg;
	if(pg == nil)
		return nil;
	rd := ref Rd(Rfields, pg, nil, nil, nil, 0, Point(0, 0), Point(0, 0), 0, 0, nil, chosenof(s, pg), nil, nil, nil);
	lock(s);	# the page's scripts change the document holding it
	err := readmarked(rd);
	unlock(s);
	readerr(s, pg, "the forms of", err);
	return rd.fields;
}

fieldsof(d: ref Doc, chosen: list of (int, string)): array of ref Field
{
	labels := labelsof(d);
	r: list of ref Field;
	(forms, nil, order) := formnumbers(d);
	fl: ref Dom->Flat;	# made when a button needs it
	for(k := 0; k < len order; k++)
		if(iscontrol(d, n := order[k])) {
			f := field(d, forms[n], n, chosen);
			f.label = accname(d, n, labels);
			# a button's label, as shown: a component's is often what
			# the page put in its slot
			if(d.shadows != nil && d.nodes[n].tag == Dom->Tbutton && !d.hasattr(n, "value")) {
				if(fl == nil)
					fl = dom->flat(d);
				if(fl != nil)
					f.value = squash(shown(d, fl, n, Maxlabel));
			}
			r = f :: r;
		}
	a := array[len r] of ref Field;
	for(i := len a - 1; i >= 0; i--) {
		a[i] = hd r;
		r = tl r;
	}
	return a;
}

# A control disabled itself or by a disabled fieldset it is in, outside
# that fieldset's first legend (HTML §4.10.18.5)
disabled(d: ref Doc, n: int): int
{
	if(d.hasattr(n, "disabled"))
		return 1;
	c := n;
	for(p := d.nodes[n].parent; p > 0; p = d.nodes[p].parent) {
		nd := d.nodes[p];
		if(nd.tag == Dom->Tfieldset && nd.ns == Dom->HTML && d.hasattr(p, "disabled")) {
			l := nd.first;
			while(l != 0 && d.nodes[l].kind != Dom->Element)
				l = d.nodes[l].next;
			if(l == 0 || l != c || d.nodes[l].tag != Dom->Tlegend)
				return 1;
		}
		c = p;
	}
	return 0;
}

fieldstext(a: array of ref Field): string
{
	r := "";
	for(i := 0; i < len a; i++) {
		f := a[i];
		name := word(f.name);
		if(name == "")
			name = "-";
		v := oneline(f.value);
		if(f.kind == "password" || f.secret)
			v = masked(v);
		kind := f.kind;
		if(f.multiple)
			kind = "select-multiple";	# as HTML's type names it
		r += sys->sprint("%d %d %s %s %s", f.form, f.node, kind, name, v);
		if(f.checked)
			r += " checked";
		if(f.disabled)
			r += " disabled";
		if(f.readonly)
			r += " readonly";
		r += "\n";
		# what a person reads it as, where that is not already its value
		if(f.label != "" && f.label != f.value)
			r += "\tlabel " + oneline(f.label) + "\n";
		for(o := f.options; o != nil; o = tl o) {
			(v, label, sel) := hd o;
			r += "\toption " + word(v) + " " + oneline(label);
			if(sel)
				r += " selected";
			r += "\n";
		}
	}
	return r;
}

# The labels of a document's controls (HTML 4.10.4): a label's for names
# a control by its id, in the label's own tree; with none, it labels the
# first control inside it.  (node, text) pairs.
labelsof(d: ref Doc): list of (int, string)
{
	Nh: con 1021;
	ids := array[Nh] of list of (string, int);	# by id: a list of them all was walked for each label
	for(c := d.n - 1; c >= 1; c--)
		if(iscontrol(d, c) && (id := d.attr(c, "id")) != "")
			ids[idhash(id, Nh)] = (id, c) :: ids[idhash(id, Nh)];	# in document order
	r: list of (int, string);
	for(m := d.n - 1; m >= 1; m--) {
		nd := d.nodes[m];
		if(nd.kind != Dom->Element || nd.ns != Dom->HTML || nd.tag != Dom->Tlabel)
			continue;
		c := 0;
		if(d.hasattr(m, "for")) {
			id := d.attr(m, "for");
			for(l := ids[idhash(id, Nh)]; l != nil && c == 0; l = tl l)
				if((hd l).t0 == id && scopeof(d, (hd l).t1) == scopeof(d, m))
					c = (hd l).t1;
		} else
			for(c = nextin(d, m, m); c != 0 && !iscontrol(d, c); c = nextin(d, c, m))
				;
		if(c != 0 && (t := squash(plaintext(d, m))) != "")
			r = (c, t) :: r;	# in document order
	}
	return r;
}

idhash(s: string, n: int): int
{
	h := 0;
	for(i := 0; i < len s; i++)
		h = (h * 33 + s[i]) & 16rffffff;
	return h % n;
}

# The text in n, leaving out what the controls in it show (a select's
# options, a textarea's text, a button's label), scripts and styles.
# (held to Maxlabel characters, as labeltext is; not by recursion, for a
# deep tree)
plaintext(d: ref Doc, n: int): string
{
	t := "";
	m := n;
	while(m > 0 && m < d.n && len t < Maxlabel) {
		nd := d.nodes[m];
		in := 0;
		if(nd.kind == Dom->Text) {
			x := nd.text;
			if(len t + len x > Maxlabel)
				x = x[0:Maxlabel - len t];
			t += x;
		} else if(nd.kind == Dom->Element)
			case nd.tag {
			Dom->Tselect or Dom->Ttextarea or Dom->Tbutton or Dom->Tscript or Dom->Tstyle =>
				;
			* =>
				in = nd.first;
			}
		if(in == 0) {
			while(m != n && m != 0 && d.nodes[m].next == 0)
				m = d.nodes[m].parent;
			if(m == n || m == 0)
				break;
			in = d.nodes[m].next;
		}
		m = in;
	}
	return t;
}

# A control's name as a person reads it, in short from accname 1.2:
# the text of what aria-labelledby names, aria-label, its labels in
# document order, then title and placeholder.
accname(d: ref Doc, n: int, labels: list of (int, string)): string
{
	t := "";
	if((ids := d.attr(n, "aria-labelledby")) != "") {
		(nil, l) := sys->tokenize(ids, " \t\n");
		for(; l != nil; l = tl l)
			if((e := byid(d, hd l)) != 0)
				t += " " + plaintext(d, e);
		if((t = squash(t)) != "")
			return t;
	}
	if((t = squash(d.attr(n, "aria-label"))) != "")
		return t;
	for(; labels != nil; labels = tl labels)
		if((hd labels).t0 == n)
			t += " " + (hd labels).t1;
	if((t = squash(t)) != "")
		return t;
	if((t = squash(d.attr(n, "title"))) != "")
		return t;
	return squash(d.attr(n, "placeholder"));
}

# What a password field holds, as the page's files show it: whether it
# holds anything, not what or how much.  The files are read by whatever
# has the window's name space, an agent among them; the page is drawn
# masked too (layout), and its own scripts still see the value.
# A field signin filled (Doc.secret) is masked so whatever its type
# becomes: a page's own show-password button makes it a text field,
# and forms, its attrs, the page's text and the request then gave the
# password to whoever clicked it.
masked(v: string): string
{
	if(v == "")
		return "";
	return "********";
}

issecret(d: ref Doc, n: int): int
{
	if(insecret(d, n))
		return 1;
	# An input holding what a secret field holds is that secret in
	# another node: a page whose show-password button puts a new text
	# field in the old one's place (rather than changing its type)
	# gave the password to forms, attrs, the text and the request.
	if(n <= 0 || n >= d.n || d.nodes[n] == nil || d.nodes[n].tag != Dom->Tinput)
		return 0;
	v := d.attr(n, "value");
	if(v == "")
		return 0;
	for(l := d.secret; l != nil; l = tl l) {
		m := hd l;
		if(m > 0 && m < d.n && d.nodes[m] != nil && d.attr(m, "value") == v)
			return 1;
	}
	return 0;
}

# n is a field signin filled
insecret(d: ref Doc, n: int): int
{
	for(l := d.secret; l != nil; l = tl l)
		if(hd l == n)
			return 1;
	return 0;
}

Session.set(s: self ref Session, n: int, value: string): string
{
	pg := s.pg;
	if(pg == nil)
		return "no page";
	d := pg.doc;
	lock(s);	# the page's scripts change the document holding it
	err: string;
	{
		if(n <= 0 || n >= d.n || !iscontrol(d, n))
			err = sys->sprint("node %d is not a form control", n);
		else if(disabled(d, n))
			err = sys->sprint("node %d is disabled", n);
		else {
			if(kindof(d, n) == "file")
				err = choose(s, pg, n, value);
			else
				err = setfield(d, n, value);
			if(err == nil)
				update(s, pg);
		}
	} exception e {
	"*" =>
		unlock(s);
		raise e;
	}
	unlock(s);
	if(err != nil)
		return err;
	if(err == nil) {
		event(s, "update");
		if(hears(s) != nil) {
			reply := chan[1] of int;
			ask(s, ref Event.Input(n, reply), reply);
		}
	}
	return err;
}

# change a control's state, which is kept as the attribute that gives
# its first: what that was is kept for a reset
wasmark(d: ref Doc, n: int, name: string)
{
	if(d.hasattr(n, Dom->WAS + name))
		return;
	v := "";
	if(d.hasattr(n, name))
		v = "=" + d.attr(n, name);
	d.setattr(n, Dom->WAS + name, v);
}

setstate(d: ref Doc, n: int, name, v: string)
{
	wasmark(d, n, name);
	d.setattr(n, name, v);
}

unsetstate(d: ref Doc, n: int, name: string)
{
	wasmark(d, n, name);
	d.delattr(n, name);
}

# a form's controls as the page gave them (HTML �4.10.21.4)
resetform(d: ref Doc, form: int)
{
	(forms, nil, nil) := formnumbers(d);
	names := array[] of {"value", "checked"};
	for(n := 1; n < d.n; n++) {
		if(!iscontrol(d, n) || forms[n] != form)
			continue;
		for(k := 0; k < len names; k++)
			unmark(d, n, names[k]);
		if(d.nodes[n].tag == Dom->Tselect)
			for(o := d.nodes[n].first; o != 0; o = nextin(d, o, n))
				unmark(d, o, "selected");
	}
}

unmark(d: ref Doc, n: int, name: string)
{
	if(d.nodes[n].kind != Dom->Element || !d.hasattr(n, Dom->WAS + name))
		return;
	v := d.attr(n, Dom->WAS + name);
	if(v == "")
		d.delattr(n, name);
	else
		d.setattr(n, name, v[1:]);
	d.delattr(n, Dom->WAS + name);
}

setfield(d: ref Doc, n: int, value: string): string
{
	case kindof(d, n) {
	"checkbox" =>
		case lower(value) {
		"" or "0" or "off" or "false" or "no" or "unchecked" =>
			unsetstate(d, n, "checked");
		* =>
			setstate(d, n, "checked", "");
		}
	"radio" =>
		case lower(value) {
		"" or "0" or "off" or "false" or "no" or "unchecked" =>
			unsetstate(d, n, "checked");
		* =>
			# one of a group: the others in its form with its name go off
			(forms, nil, nil) := formnums(d);
			name := d.attr(n, "name");
			for(m := 1; m < len forms; m++)
				if(m != n && iscontrol(d, m) && kindof(d, m) == "radio" &&
				   forms[m] == forms[n] && name != "" && d.attr(m, "name") == name)
					unsetstate(d, m, "checked");
			setstate(d, n, "checked", "");
		}
	"select" =>
		found := 0;
		for(o := d.nodes[n].first; o != 0; o = nextin(d, o, n)) {
			if(d.nodes[o].tag != Dom->Toption)
				continue;
			v := squash(labeltext(d, o));
			if(d.hasattr(o, "value"))
				v = d.attr(o, "value");
			if(v == value && !found) {
				setstate(d, o, "selected", "");
				found = 1;
			} else if(!d.hasattr(n, "multiple") || value == "")
				unsetstate(d, o, "selected");
		}
		# several may be chosen: no value is none of them
		if(!found && !(value == "" && d.hasattr(n, "multiple")))
			return "no option " + value;
	"textarea" =>
		while((c := d.nodes[n].first) != 0)
			d.remove(c);
		t := d.create(Dom->Text, nil, Dom->HTML);
		d.settext(t, value);
		d.append(n, t);
	"submit" or "reset" or "button" or "image" =>
		return "cannot set a " + kindof(d, n);
	* =>
		setstate(d, n, "value", value);
	}
	return nil;
}

# A file input is given a file by its name in Uploads, the directory
# the person lends the browser's name space for the purpose (charon(1)).
# A name is one name: nothing else the browser can read is named by it.
# The choice is the session's, kept apart from the document, so the
# page's scripts cannot make it, as HTML has it; it goes with the page.
# The file is read when the form is sent.
choose(s: ref Session, pg: ref Pg, n: int, name: string): string
{
	if(s.chosenpg != pg) {
		s.chosen = nil;
		s.chosenpg = pg;
	}
	l: list of (int, string);
	for(c := s.chosen; c != nil; c = tl c)
		if((hd c).t0 != n)
			l = hd c :: l;
	s.chosen = l;
	if(name == "")
		return nil;
	if(name == "." || name == ".." || contains(name, "/") || name[0] == '#')
		return "a file is named by its name in " + Uploads + " alone";
	(ok, dir) := sys->stat(Uploads + "/" + name);
	if(ok < 0)
		return sys->sprint("no file %s in %s: %r", name, Uploads);
	if(dir.mode & Sys->DMDIR)
		return name + " is a directory";
	if(dir.length > big Maxupload)
		return name + " is larger than " + string Maxupload + " bytes";
	s.chosen = (n, name) :: s.chosen;
	return nil;
}

chosenof(s: ref Session, pg: ref Pg): list of (int, string)
{
	if(s.chosenpg != pg)
		return nil;
	return s.chosen;
}

Uploads: con "/n/upload";
Maxupload: con 64*1024*1024;

# a chosen file's bytes, read as the form is sent
upload(name: string): (array of byte, string)
{
	fd := sys->open(Uploads + "/" + name, Sys->OREAD);
	if(fd == nil)
		return (nil, sys->sprint("cannot open %s: %r", name));
	(ok, dir) := sys->fstat(fd);
	if(ok < 0 || dir.length > big Maxupload)
		return (nil, name + " is larger than " + string Maxupload + " bytes");
	b := array[int dir.length] of byte;
	got := 0;
	while(got < len b && (m := sys->read(fd, b[got:], len b - got)) > 0)
		got += m;
	if(got < len b)
		return (nil, sys->sprint("%s: read %d of %d bytes: %r", name, got, len b));
	return (b, nil);
}

Session.submit(s: self ref Session, form, submitter: int): string
{
	pg := s.pg;
	if(pg == nil)
		return "no page";
	d := pg.doc;
	# the form, then what it sends, read holding the lock (the page's
	# scripts change the document holding it), and not while a script
	# is asked whether to send it, which takes the lock to answer
	lock(s);
	fe := 0;
	{
		(nil, fnode, nil) := formnums(d);
		if(form >= 1 && form < len fnode)
			fe = fnode[form];
	} exception e {
	"*" =>
		unlock(s);
		raise e;
	}
	unlock(s);
	if(fe <= 0)
		return sys->sprint("no form %d", form);
	if(hears(s) != nil) {
		reply := chan[1] of int;
		if(ask(s, ref Event.Submit(fe, submitter, reply), reply) || s.pg != pg)
			return nil;
	}
	# read after the page's submit event, which may have changed it
	r: ref Formreq;
	err: string;
	lock(s);
	{
		(nil, fnode, nil) := formnums(d);
		if(form >= len fnode || fnode[form] != fe)
			err = sys->sprint("form %d is gone", form);
		else
			(r, err) = formreq(d, form, submitter, chosenof(s, pg));
		if(err == nil)
			err = secretcheck(s, pg, form, r);
	} exception e {
	"*" =>
		unlock(s);
		raise e;
	}
	unlock(s);
	if(err != nil)
		return err;
	tgt := targetname(d, fe, "target");
	if(submitter > 0 && submitter < d.n && d.hasattr(submitter, "formtarget"))
		tgt = d.attr(submitter, "formtarget");
	if(!sandboxlets(s, "allow-forms"))
		return "form not sent: the frame's sandbox lets it send none";
	if(r.method == "POST") {
		if((err = gatecheck(s, r)) != nil)
			return err;
		if(r.enctype == "multipart/form-data") {
			(ctype, body, merr) := multipart(r.fields);
			if(merr != nil)
				return "form not sent: " + merr;
			return navigatein(s, tgt, r.url, "POST", ctype, body);
		}
		return navigatein(s, tgt, r.url, "POST", r.enctype, array of byte urlencoded(r.fields));
	}
	return navigatein(s, tgt, r.url, "GET", nil, nil);
}

Session.signin(s: self ref Session, form: int, user: string): string
{
	pg := s.pg;
	if(pg == nil)
		return "no page";
	d := pg.doc;
	lock(s);	# the page's scripts change the document holding it
	err, host: string;
	pw, uf: int;
	{
		(err, host, pw, uf) = signinform(s, pg, form);
	} exception e {
	"*" =>
		unlock(s);
		raise e;
	}
	unlock(s);
	if(err != nil)
		return err;
	for(i := 0; i < len user; i++)
		if(user[i] <= ' ' || user[i] == '\'' || user[i] == '=' || user[i] == 16r7f)
			return "not filled: a user name is one word";
	spec := "proto=pass service=web dom=" + host;
	if(user != "")
		spec += " user=" + user;
	fac := load Factotum Factotum->PATH;
	if(fac == nil)
		return sys->sprint("not filled: cannot load factotum: %r");
	fac->init();
	(u, p) := fac->getuserpasswd(spec);
	if(p == nil)
		return sys->sprint("not filled: no key %s in factotum: %r", spec);
	# The lock was let go to ask factotum, which may wait for a person
	# (needkey).  The values went in by node number into whatever page
	# the session then showed: a page that had replaced the one
	# checked (a refresh, a script, another connection's command) got
	# the password in its node of that number, and if that was a
	# select the error named the value.  They go into the document
	# that was checked, if it is still the page shown and the form
	# still what it was, under one hold of the lock; no error here is
	# made from a value.
	lock(s);
	{
		if(s.pg != pg || pg.closed)
			err = "not filled: the page was left while the key was fetched";
		else {
			(e2, host2, pw2, uf2) := signinform(s, pg, form);
			if(e2 != nil || host2 != host || pw2 != pw || uf2 != uf)
				err = "not filled: the form changed while the key was fetched";
		}
		if(err == nil) {
			if(!insecret(d, pw))
				d.secret = pw :: d.secret;	# before it holds the value
			if(uf != 0 && u != "" && setfield(d, uf, u) != nil || setfield(d, pw, p) != nil)
				err = "not filled: a field of the form could not be set";
			else {
				if(s.filledpg != pg)
					s.filled = nil;
				s.filledpg = pg;
				s.filled = pw :: s.filled;
				s.filledhost = host;
			}
			update(s, pg);
		}
	} exception e {
	"*" =>
		unlock(s);
		raise e;
	}
	unlock(s);
	if(err != nil)
		return err;
	event(s, "update");
	# the page's scripts hear of each, as when a person types
	for(l := uf :: pw :: nil; l != nil; l = tl l) {
		r := realmof(s);
		if(hd l == 0 || r == nil || r.pg != pg)
			continue;
		reply := chan[1] of int;
		ask(s, ref Event.Input(hd l, reply), reply);
	}
	return nil;
}

# the form signin fills: (why not, the page's host, its password field
# and its user's)
signinform(s: ref Session, pg: ref Pg, form: int): (string, string, int, int)
{
	d := pg.doc;
	(forms, fnode, order) := formnums(d);
	if(form < 1 || form >= len fnode)
		return (sys->sprint("no form %d", form), nil, 0, 0);
	(r, err) := formreq(d, form, 0, chosenof(s, pg));
	if(err != nil)
		return (err, nil, 0, 0);
	if(r.method != "POST")
		return ("not filled: a password goes only into a form sent by POST", nil, 0, 0);
	# the page's own address (where it was fetched from, after
	# redirects), not d.url, which <base href> sets: a page at one
	# host saying <base href="https://bank/"> was taken for bank's,
	# its form's action resolved there too, and given bank's password
	if(lower(scheme(pg.url)) != "https" || lower(scheme(r.url)) != "https")
		return ("not filled: a password goes only into an https page's form sent over https", nil, 0, 0);
	host := urlhost(pg.url);
	if(host == nil || urlhost(r.url) != host)
		return ("not filled: the form is sent to " + urlhost(r.url) + ", not to the page's host " + host, nil, 0, 0);
	if(urlport(r.url) != urlport(pg.url))
		return ("not filled: the form is sent to port " + urlport(r.url) + ", not to the page's own, " + urlport(pg.url), nil, 0, 0);
	pw := 0;
	uf := 0;
	for(i := 0; i < len order; i++) {
		n := order[i];
		if(forms[n] != form || !iscontrol(d, n) || disabled(d, n))
			continue;
		case kindof(d, n) {
		"password" =>
			if(pw != 0)
				return ("not filled: the form has two password fields (a new password?)", nil, 0, 0);
			pw = n;
		"text" or "email" =>
			if(pw == 0)
				uf = n;
		}
	}
	if(pw == 0)
		return ("not filled: the form has no password field", nil, 0, 0);
	return (nil, host, pw, uf);
}

# a form holding what signin filled is sent by POST over https to the
# host whose key it was, and nowhere else (another button's formaction
# or formmethod could send it elsewhere, or put it in a URL)
secretcheck(s: ref Session, pg: ref Pg, form: int, r: ref Formreq): string
{
	if(s.filledpg != pg || s.filled == nil)
		return nil;
	(forms, nil, nil) := formnums(pg.doc);
	if(forms == nil)
		return "form not sent: out of memory";
	for(l := s.filled; l != nil; l = tl l) {
		n := hd l;
		if(n >= len forms || forms[n] != form)
			continue;
		if(r.method != "POST" || lower(scheme(r.url)) != "https" || urlhost(r.url) != s.filledhost ||
		   urlhost(pg.url) != s.filledhost || urlport(r.url) != urlport(pg.url))
			return "form not sent: it holds the password of " + s.filledhost + ", which goes only to it, by POST over https";
	}
	return nil;
}

# a URL's host, in lower case, without user or port; nil if it has
# anything a host name or address has not
urlhost(u: string): string
{
	for(i := 0; i + 2 < len u; i++)
		if(u[i] == ':') {
			if(u[i+1] != '/' || u[i+2] != '/')
				return nil;
			u = u[i+3:];
			break;
		}
	for(i = 0; i < len u; i++)
		if(u[i] == '/' || u[i] == '?' || u[i] == '#') {
			u = u[0:i];
			break;
		}
	for(i = len u - 1; i >= 0; i--)
		if(u[i] == '@') {
			u = u[i+1:];
			break;
		}
	if(u != nil && u[0] == '[') {
		for(i = 0; i < len u; i++)
			if(u[i] == ']')
				break;
		u = u[0:i+1];
	} else
		for(i = 0; i < len u; i++)
			if(u[i] == ':') {
				u = u[0:i];
				break;
			}
	u = lower(u);
	for(i = 0; i < len u; i++) {
		c := u[i];
		if(!(c >= 'a' && c <= 'z' || c >= '0' && c <= '9' || c == '.' || c == '-' || c == '[' || c == ']' || c == ':'))
			return nil;
	}
	return u;
}

# a URL's port, as written or its scheme's own; "" if it is not a number
urlport(u: string): string
{
	sch := lower(scheme(u));
	for(i := 0; i + 2 < len u; i++)
		if(u[i] == ':') {
			if(u[i+1] != '/' || u[i+2] != '/')
				return "";
			u = u[i+3:];
			break;
		}
	for(i = 0; i < len u; i++)
		if(u[i] == '/' || u[i] == '?' || u[i] == '#') {
			u = u[0:i];
			break;
		}
	for(i = len u - 1; i >= 0; i--)
		if(u[i] == '@') {
			u = u[i+1:];
			break;
		}
	p := "";
	for(i = len u - 1; i >= 0; i--) {
		if(u[i] == ']')
			break;
		if(u[i] == ':') {
			p = u[i+1:];
			break;
		}
	}
	if(p == "")
		case sch {
		"https" =>
			return "443";
		"http" =>
			return "80";
		* =>
			return "";
		}
	for(i = 0; i < len p; i++)
		if(p[i] < '0' || p[i] > '9')
			return "";
	return string int p;
}

# A form's submission, as HTML has it made (§4.10.21.3): where, how, and
# the entries, in the document's order.  A GET's url carries them.
Formreq: adt {
	method:	string;	# GET or POST
	url:	string;
	enctype:	string;	# a POST's
	fields:	list of (string, string, string);	# name, value, kind: "file", "password" or ""
};

formreq(d: ref Doc, form, submitter: int, chosen: list of (int, string)): (ref Formreq, string)
{
	(forms, fnode, order) := formnums(d);
	if(form < 1 || form >= len fnode)
		return (nil, sys->sprint("no form %d", form));
	fe := fnode[form];
	action := d.attr(fe, "action");
	method := lower(d.attr(fe, "method"));
	if(submitter > 0 && submitter < d.n) {
		if(d.hasattr(submitter, "formaction"))
			action = d.attr(submitter, "formaction");
		if(d.hasattr(submitter, "formmethod"))
			method = lower(d.attr(submitter, "formmethod"));
	}
	# no action, or an empty one, is the document's URL (HTML
	# §4.10.21.3); resolve leaves an empty reference empty
	url := d.url;
	if(action != "")
		url = d.encquery(resolve(d.url, action));
	enctype := lower(d.attr(fe, "enctype"));
	if(submitter > 0 && submitter < d.n && d.hasattr(submitter, "formenctype"))
		enctype = lower(d.attr(submitter, "formenctype"));
	post := method == "post";
	multi := post && enctype == "multipart/form-data";
	q: list of (string, string, string);	# reversed
	for(i := 0; i < len order; i++) {
		n := order[i];
		if(forms[n] != form || !iscontrol(d, n) || disabled(d, n))
			continue;
		f := field(d, form, n, chosen);
		if(f.name == "")
			continue;
		sk := "";
		if(f.secret)
			sk = "password";	# shown masked, whatever its kind now is
		case f.kind {
		"submit" or "image" =>
			if(n != submitter)
				continue;
			q = (f.name, f.value, sk) :: q;
		"file" =>
			# multipart: the file, or a part saying none is chosen, as
			# a browser's does; otherwise its name alone (HTML 4.10.21.4)
			if(multi)
				q = (f.name, f.value, "file") :: q;
			else
				q = (f.name, f.value, "") :: q;
		"reset" or "button" =>
			continue;
		"checkbox" or "radio" =>
			if(f.checked)
				q = (f.name, f.value, sk) :: q;
		"select" =>
			for(o := f.options; o != nil; o = tl o)
				if((hd o).t2)
					q = (f.name, (hd o).t0, "") :: q;
			if(f.options != nil && !anyselected(f.options) && !f.multiple)
				q = (f.name, f.value, "") :: q;
		"password" =>
			q = (f.name, f.value, "password") :: q;
		* =>
			q = (f.name, f.value, sk) :: q;
		}
	}
	fl: list of (string, string, string);
	for(; q != nil; q = tl q)
		fl = hd q :: fl;
	if(post) {
		if(!multi)
			enctype = "application/x-www-form-urlencoded";
		return (ref Formreq("POST", url, enctype, fl), nil);
	}
	u := unfrag(url);
	for(i = 0; i < len u; i++)
		if(u[i] == '?') {
			u = u[0:i];
			break;
		}
	return (ref Formreq("GET", u + "?" + urlencoded(fl), nil, fl), nil);
}

urlencoded(fl: list of (string, string, string)): string
{
	qs := "";
	for(; fl != nil; fl = tl fl)
		qs = pair(qs, (hd fl).t0, (hd fl).t1);
	return qs;
}

# The form a command would submit, and by which control: (0, 0) for one
# that submits none.  A click as Session.click takes it, up the tree to
# a submit button of a form, or through a label to its control.
cmdform(d: ref Doc, cmd: string): (int, int)
{
	(nil, w) := sys->tokenize(cmd, " \t");
	if(w == nil)
		return (0, 0);
	case hd w {
	"submit" =>
		if(tl w == nil)
			return (0, 0);
		f := int hd tl w;
		b := 0;
		if(tl tl w != nil)
			b = int hd tl tl w;
		return (f, b);
	"click" =>
		if(tl w == nil)
			return (0, 0);
		return clickform(d, int hd tl w, 0);
	}
	return (0, 0);
}

clickform(d: ref Doc, n, depth: int): (int, int)
{
	if(n <= 0 || n >= d.n || depth > 4)
		return (0, 0);
	incontrol := 0;	# (a label does nothing for a click in its control: click)
	for(m := n; m > 1; m = flatparent(d, m)) {
		nd := d.nodes[m];
		if(nd.kind != Dom->Element || nd.ns != Dom->HTML)
			continue;
		if(nd.tag == Dom->Tlabel && incontrol)
			continue;
		if(iscontrol(d, m))
			incontrol = 1;
		case nd.tag {
		Dom->Ta or Dom->Tarea =>
			if(d.hasattr(m, "href"))
				return (0, 0);
		Dom->Tlabel =>
			if((id := d.attr(m, "for")) != nil) {
				for(c := 1; c < d.n; c++)
					if(iscontrol(d, c) && d.attr(c, "id") == id && scopeof(d, c) == scopeof(d, m))
						return clickform(d, c, depth+1);
			}
			for(c := nextin(d, m, m); c != 0; c = nextin(d, c, m))
				if(iscontrol(d, c))
					return clickform(d, c, depth+1);
		Dom->Tinput or Dom->Tbutton =>
			if(disabled(d, m))
				return (0, 0);
			case kindof(d, m) {
			"submit" or "image" =>
				(forms, nil, nil) := formnums(d);
				if(m >= len forms)
					return (0, 0);
				return (forms[m], m);
			}
			return (0, 0);
		Dom->Tsummary =>
			return (0, 0);
		}
	}
	return (0, 0);
}

Session.request(s: self ref Session, cmd: string): string
{
	pg := s.pg;
	if(pg == nil)
		return "";
	d := pg.doc;
	r: ref Formreq;
	err: string;
	lock(s);	# the page's scripts change the document holding it
	{
		(form, submitter) := cmdform(d, cmd);
		if(form > 0)
			(r, err) = formreq(d, form, submitter, chosenof(s, pg));
	} exception e {
	"*" =>
		unlock(s);
		raise e;
	}
	unlock(s);
	if(err != nil || r == nil || r.method != "POST")
		return "";
	t := "POST " + word(r.url) + "\n" + "enctype " + r.enctype + "\n";
	for(l := r.fields; l != nil; l = tl l) {
		(name, value, kind) := hd l;
		case kind {
		"password" =>
			value = masked(value);
		"file" =>
			if(value == "")
				value = "(no file)";
			else
				value = "file " + value + " from " + Uploads;
		}
		t += "field " + word(name) + " " + oneline(value) + "\n";
	}
	lock(s);
	if(s.gatekey == nil)
		s.gatekey = newkey();
	nonce := string ++approvals;
	s.issued = nonce :: firstn(s.issued, Maxissued-1);
	a := nonce + "." + reqmac(s.gatekey, nonce, r);
	unlock(s);
	return t + "approval " + a + "\n";
}

approvals := 0;
Maxissued: con 16;

Session.gateon(s: self ref Session)
{
	s.gate = 1;
}

Session.approve(s: self ref Session, approval: string)
{
	setapproval(s, approval, 0);
}

Session.byperson(s: self ref Session)
{
	setapproval(s, nil, 1);
}

# kept by process: a command's approval is its own, not that of another
# command running beside it (the window's and the files')
setapproval(s: ref Session, a: string, person: int)
{
	pid := sys->pctl(0, nil);
	lock(s);
	l: list of (int, string, int);
	for(al := s.approvals; al != nil; al = tl al)
		if((hd al).t0 != pid)
			l = hd al :: l;
	if(a != nil || person)
		l = (pid, a, person) :: l;
	s.approvals = l;
	unlock(s);
}

# A POST of a gated session: let go only with the approval the command
# carries, issued by request for this request exactly; it is used up.
gatecheck(s: ref Session, r: ref Formreq): string
{
	if(!(s = topof(s)).gate)	# (a frame's are the window's)
		return nil;
	pid := sys->pctl(0, nil);
	a := "";
	lock(s);
	l: list of (int, string, int);
	for(al := s.approvals; al != nil; al = tl al) {
		(p, ap, person) := hd al;
		if(p != pid)
			l = hd al :: l;
		else if(person) {
			unlock(s);
			return nil;	# the person at the window sends it
		} else
			a = ap;
	}
	s.approvals = l;
	if(a == "") {
		unlock(s);
		return "form not sent: a post needs the user's approval (request)";
	}
	(nonce, mac) := splitdot(a);
	found := 0;
	rest: list of string;
	for(il := s.issued; il != nil; il = tl il)
		if(hd il == nonce && !found)
			found = 1;
		else
			rest = hd il :: rest;
	s.issued = nil;
	for(; rest != nil; rest = tl rest)
		s.issued = hd rest :: s.issued;
	ok := found && s.gatekey != nil && mac == reqmac(s.gatekey, nonce, r);
	unlock(s);
	if(!ok)
		return "form not sent: it is not the request approved";
	return nil;
}

splitdot(a: string): (string, string)
{
	for(i := 0; i < len a; i++)
		if(a[i] == '.')
			return (a[0:i], a[i+1:]);
	return (a, "");
}

firstn(l: list of string, n: int): list of string
{
	r: list of string;
	for(; l != nil && n > 0; l = tl l) {
		r = hd l :: r;
		n--;
	}
	l = nil;
	for(; r != nil; r = tl r)
		l = hd r :: l;
	return l;
}

newkey(): array of byte
{
	if(random == nil)
		random = load Random Random->PATH;
	if(random == nil)
		raise "fail:cannot load Random";
	return random->randombuf(Random->ReallyRandom, 32);
}

# HMAC-SHA-256 under the session's key of the nonce and the request:
# every part counted, so none can be moved into another
reqmac(key: array of byte, nonce: string, r: ref Formreq): string
{
	if(keyring == nil)
		keyring = load Keyring Keyring->PATH;
	b := array of byte (counted(nonce) + counted(r.method) + counted(r.url) + counted(r.enctype));
	st := keyring->hmac_sha256(b, len b, key, nil, nil);
	for(l := r.fields; l != nil; l = tl l) {
		(name, value, kind) := hd l;
		b = array of byte (counted(name) + counted(value) + counted(kind));
		st = keyring->hmac_sha256(b, len b, key, nil, st);
	}
	dig := array[Keyring->SHA256dlen] of byte;
	keyring->hmac_sha256(nil, 0, key, dig, st);
	h := "";
	for(i := 0; i < len dig; i++)
		h += sys->sprint("%.2ux", int dig[i]);
	return h;
}

counted(s: string): string
{
	return string len array of byte s + ":" + s;
}

# multipart/form-data (RFC 7578), as HTML has a form encoded: a part a
# field, its name with quotes and line ends written %XX
multipart(fl: list of (string, string, string)): (string, array of byte, string)
{
	files: list of array of byte;	# each chosen file's, in order
	for(l := fl; l != nil; l = tl l) {
		(nil, value, kind) := hd l;
		if(kind == "file" && value != "") {
			(b, err) := upload(value);
			if(err != nil)
				return (nil, nil, err);
			files = b :: files;
		}
	}
	files = revbytes(files);
	bound := "----charon";
	for(;;) {
		bound += sys->sprint("%.8ux", sys->millisec() * 40503 + len bound);
		clash := 0;
		for(l = fl; l != nil; l = tl l)
			if(contains((hd l).t1, bound))
				clash = 1;
		for(f := files; f != nil; f = tl f)
			if(contains(string hd f, bound))
				clash = 1;
		if(!clash)
			break;
	}
	parts: list of array of byte;
	n := 0;
	for(; fl != nil; fl = tl fl) {
		(name, value, kind) := hd fl;
		h := "--" + bound + "\r\nContent-Disposition: form-data; name=\"" + partname(name) + "\"";
		data := array of byte value;
		if(kind == "file") {
			h += "; filename=\"" + partname(value) + "\"\r\nContent-Type: " + filetype(value);
			data = nil;
			if(value != "") {
				data = hd files;
				files = tl files;
			}
		}
		parts = array of byte (h + "\r\n\r\n") :: parts;
		parts = data :: parts;
		parts = array of byte "\r\n" :: parts;
	}
	parts = array of byte ("--" + bound + "--\r\n") :: parts;
	for(p := parts; p != nil; p = tl p)
		n += len hd p;
	b := array[n] of byte;
	for(p = parts; p != nil; p = tl p) {
		n -= len hd p;
		b[n:] = hd p;
	}
	return ("multipart/form-data; boundary=" + bound, b, nil);
}

revbytes(l: list of array of byte): list of array of byte
{
	r: list of array of byte;
	for(; l != nil; l = tl l)
		r = hd l :: r;
	return r;
}

# a file's type by its name, for the sites that look at it
filetype(name: string): string
{
	ext := "";
	for(i := len name - 1; i >= 0 && name[i] != '.'; i--)
		;
	if(i >= 0)
		ext = lower(name[i+1:]);
	case ext {
	"txt" => return "text/plain";
	"html" or "htm" => return "text/html";
	"csv" => return "text/csv";
	"pdf" => return "application/pdf";
	"png" => return "image/png";
	"jpg" or "jpeg" => return "image/jpeg";
	"gif" => return "image/gif";
	"webp" => return "image/webp";
	"svg" => return "image/svg+xml";
	"json" => return "application/json";
	"zip" => return "application/zip";
	}
	return "application/octet-stream";
}

partname(s: string): string
{
	r := "";
	for(i := 0; i < len s; i++)
		case s[i] {
		'"' =>	r += "%22";
		'\r' =>	r += "%0D";
		'\n' =>	r += "%0A";
		* =>	r[len r] = s[i];
		}
	return r;
}

anyselected(l: list of (string, string, int)): int
{
	for(; l != nil; l = tl l)
		if((hd l).t2)
			return 1;
	return 0;
}

pair(q, name, value: string): string
{
	if(q != "")
		q += "&";
	return q + formencode(name) + "=" + formencode(value);
}

# application/x-www-form-urlencoded
formencode(s: string): string
{
	r := "";
	b := array of byte s;
	for(i := 0; i < len b; i++) {
		c := int b[i];
		if(c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' ||
		   c == '*' || c == '-' || c == '.' || c == '_')
			r[len r] = c;
		else if(c == ' ')
			r[len r] = '+';
		else
			r += sys->sprint("%%%.2X", c);
	}
	return r;
}

Session.scrollto(s: self ref Session, x, y: int)
{
	if(y < 0 && y < (ty := s.pagetop()))
		y = ty;
	if(x < 0 && x < (lx := s.pageleft()))
		x = lx;
	lock(s);
	(ox, oy) := (s.scrollx, s.scroll);
	s.scroll = y;
	s.scrollx = x;
	if(s.pg != nil)
		(s.pg.wx, s.pg.wy) = (x, y);
	restyled := viewat(s.pg, x, y);
	if((pg := s.pg) != nil && !pg.wheeling && (x != ox || y != oy) && pg.root != nil && pg.root.st != nil && pg.root.st.snaptype != 0) {
		# the window comes to rest at a snap position too, once still
		if(s.wheelbox.t0 != -1)
			s.wheelbox = (-1, ox, oy);
		spawn settle(s, pg, ++s.wheeled);
	}
	unlock(s);
	if(restyled)
		event(s, "update");
	lazynear(s, y);
	event(s, scrollevent(x, y));
	tellscroll(s);
}

scrollevent(x, y: int): string
{
	if(x != 0)
		return sys->sprint("scroll %d %d", y, x);
	return "scroll " + string y;
}

Session.viewing(s: self ref Session, x, y: int)
{
	s.at = Point(x, y);	# (not under the lock, which a busy page may hold: the window's to scroll)
	lazynear(s, y);
	if(s.pg != nil)
		(s.pg.wx, s.pg.wy) = (x, y);
	if(s.scroll != y || s.scrollx != x) {
		s.scrollx = x;
		s.scroll = y;	# what its scripts see: window.scrollY, where things are in the view
		tellscroll(s);
	}
}

# The page's scripts told it has scrolled (the window's scroll event,
# its IntersectionObservers): once for however many times it scrolls
# before they take it.  They were never told of the user's scrolling:
# what a page loads or shows as it comes into view did not come.
tellscroll(s: ref Session)
{
	r := realmof(s);
	if(r == nil || r.scrolling)
		return;
	r.scrolling = 1;
	spawn telling(r, 0);
}

telling(r: ref Realm, n: int)
{
	t := chan of int;
	spawn timeout(t, 5000);	# (a realm in a long task, or gone)
	alt {
	r.events <-= ref Event.Scroll(n) =>
		;
	<-t =>
		;
	}
	r.scrolling = 0;
}

# the view at y: the lazy images it has come near sent for (with no
# window, as charonfs's scroll leaves it, viewing is never called)
lazynear(s: ref Session, y: int)
{
	pg := s.pg;
	if(pg != nil && pg.lazy && (y - pg.view >= LAZYSTEP || pg.view - y >= LAZYSTEP)) {
		pg.view = y;
		spawn images(s, s.gen, pg);
	}
}

LAZYSTEP: con 200;	# pixels the view moves before its lazy images are looked at again

# A fault in the engine while the session's lock is held: said, and
# the lock let go as ever.  Raised out of a section holding it, it was
# not: Xenith caught the fault (an array bound in painting
# www.sanook.com) and went on, and its next paint waited for the lock
# it held itself.
fault(s: ref Session, what, e: string)
{
	sys->fprint(sys->fildes(2), "charon: %s %s: %s\n", what, s.url, e);
}

# where a #fragment is, made the :target (the lock held)
target1(s: ref Session, pg: ref Pg, frag: string): int
{
	{
		return target(pg, frag);
	} exception e {
	"*" =>
		fault(s, "going to #" + frag + " in", e);
	}
	return 0;
}

# the page laid out again after a change the session made (the lock held)
update(s: ref Session, pg: ref Pg)
{
	{
		dolay(s, pg, Lupdate, 0, 0);
	} exception e {
	"*" =>
		fault(s, "laying out", e);
	}
	if(pg == s.pg)
		holdview(s);
}

# ---- pointing ----

Session.nodeat(s: self ref Session, x, y: int): int
{
	freshen(s);
	pg := s.pg;
	if(pg == nil)
		return 0;
	# boxat follows paint's stacking order with paint's own state: not
	# while the window paints (a script holding the lock for long gets
	# the click all the same)
	locked := trylock(s, 500);
	n := 0;
	{
		layout->scrolledto(Point(s.scrollx, s.scroll), s.width, s.height);
		n = pg.nodeat(x, y);
	} exception e {
	"*" =>
		if(locked)
			unlock(s);
		raise e;
	}
	if(locked)
		unlock(s);
	return n;
}

# a press on frame fr of s: what had the focus on s's page has it no more
unfocus(s: ref Session, fr: ref Frame)
{
	if(realmof(s) == nil)
		return;
	reply := chan[1] of int;
	ask(s, ref Event.Press(-fr.node, 0, 0, reply), reply);
}

Session.hover(s: self ref Session, x, y: int)
{
	(fr, fx, fy) := inframe(s, x, y);
	if((was := s.hoverf) != nil && (fr == nil || fr.s != was)) {
		s.hoverf = nil;
		was.hover(-1, -1);
	}
	if(fr != nil) {
		s.hoverf = fr.s;
		fr.s.hover(fx, fy);
	}
	n := 0;
	if(x >= 0 && y >= 0)
		n = s.nodeat(x, y);
	if(!trylock(s, 1000))
		return;
	pg := s.pg;
	changed := 0;
	r := realmof(s);
	if(r != nil && r.pg != pg)
		r = nil;
	if(pg != nil) {
		{
			while(n > 0 && n < pg.doc.n && pg.doc.nodes[n].kind != Dom->Element)
				n = pg.doc.nodes[n].parent;
			pname := "";
			if(n > 0 && n < pg.doc.n)
				(pname, nil) = markerat(pg, n, x, y);
			changed = psehover(pg, n, pname);
			gn := 0;
			if(n > 0 && pg.computed != nil && pg.computed.smgroup != nil && pg.root != nil) {
				hb: ref Box;
				pg.take();
				{
					(nil, hb) = layout->boxat(pg.root, Point(x, y));
				} exception e {
				"*" =>
					pg.give();
					raise e;
				}
				pg.give();
				for(; hb != nil && gn == 0; hb = hb.parent)
					if(hb.pse == 3)
						gn = hb.node;
			}
			if((gn != 0 || pg.env.pse != nil) && (mst := markst(pg)).group != gn) {
				restyled(pg.doc, mst.group);
				restyled(pg.doc, gn);
				mst.group = gn;
				changed = 1;
			}
			changed |= pg.hover(n);
			if(changed && r == nil)
				update(s, pg);	# (with scripts, laid out when next drawn or asked of)
		} exception e {
		"*" =>
			fault(s, "the pointer", e);
		}
	}
	unlock(s);
	if(changed)
		event(s, "update");
	if(r == nil && (r = hears(s)) == nil)
		return;
	t := chan of int;
	spawn timeout(t, 2000);
	alt {
	r.events <-= framedto(r, s, ref Event.Move(n, x, y)) =>
		;
	<-t =>
		;
	}
}

Session.press(s: self ref Session, x, y: int)
{
	if((was := s.pressf) != nil && (x < 0 || y < 0)) {
		s.pressf = nil;
		was.press(-1, -1);
		return;
	}
	(fr, fx, fy) := inframe(s, x, y);
	if(fr != nil) {
		s.pressf = fr.s;
		unfocus(s, fr);
		fr.s.press(fx, fy);
		return;
	}
	n := 0;
	if(x >= 0 && y >= 0)
		n = s.nodeat(x, y);
	if(!trylock(s, 1000))
		return;
	pg := s.pg;
	changed := 0;
	if(pg != nil) {
		{
			d := pg.doc;
			while(n > 0 && n < d.n && d.nodes[n].kind != Dom->Element)
				n = d.nodes[n].parent;
			changed = pg.press(n);
			if(x < 0 || y < 0)
				s.held = nil;
			else
				s.held = grip(pg, n, x, y);	# (nodeat has laid it out)
			if(n > 0 && realmof(s) == nil && (m := baseselect(d, n)) != 0 && !d.hasattr(m, Dom->SELOPEN)) {	# (else keys.js's pickerpress)
				openselect(d, m);
				s.pressed = m;	# (the click it becomes is not to close it)
				changed = 1;
			}
			if(changed && realmof(s) == nil)
				update(s, pg);
		} exception e {
		"*" =>
			fault(s, "the pointer", e);
		}
	}
	unlock(s);
	if(changed)
		event(s, "update");
	if(hears(s) != nil) {	# its scripts' mousedown and mouseup
		reply := chan[1] of int;
		while(n > 0 && pg != nil && n < pg.doc.n && pg.doc.nodes[n].kind != Dom->Element)
			n = pg.doc.nodes[n].parent;
		ask(s, ref Event.Press(n, x, y, reply), reply);
	}
}

Gripsize: con 15;	# how far in from the corner an element is taken hold of to resize it

# the element n is or is in that (x, y) is on the resize corner of
# (Basic User Interface 4 §4.3); nil for none
grip(pg: ref Pg, n, x, y: int): ref Grip
{
	d := pg.doc;
	for(; n > 1; n = d.nodes[n].parent) {
		if(d.nodes[n].kind != Dom->Element)
			continue;
		b: ref Box;
		for(l := pg.boxes(n); l != nil && b == nil; l = tl l)
			if(!pseudo(pg, n, hd l) && (hd l).kind != Layout->Kinline)
				b = hd l;
		if(b == nil || b.st.overflowx == Style->Ovisible && b.kind != Layout->Kreplaced)
			continue;
		(rx, ry) := (absx(b), absy(b));
		r := pagerect(pg.root, b, ((rx, ry), (rx + b.w, ry + b.h)));
		if(!Point(x, y).in(r) || x < r.max.x - pxof(Gripsize) || y < r.max.y - pxof(Gripsize))
			continue;
		(nil, how) := pg.declared(n, nil, "resize" :: nil, 0);
		ways := 0;
		case how {
		"both" =>	ways = 3;
		"horizontal" =>	ways = 1;
		"vertical" =>	ways = 2;
		"inline" or "block" =>
			ways = 1 + int (how == "block");
			if(pg.computed.st[n].wmode != Style->WMhtb)	# (a vertical box is laid out as a turned one)
				ways = 3 - ways;
		}
		if(ways == 0)
			continue;
		(w, h) := (b.w, b.h);
		if(!b.st.borderbox) {
			w -= b.bl + b.br + b.pl + b.pr;
			h -= b.bt + b.bb + b.pt + b.pb;
		}
		return ref Grip(pg, n, x, y, w, h, ways, d.attr(n, "style"), 0);
	}
	return nil;
}

pxof(n: int): int
{
	return int (real n * page->dpr());
}

Session.oncorner(s: self ref Session, x, y: int): int
{
	(fr, fx, fy) := inframe(s, x, y);
	if(fr != nil)
		return fr.s.oncorner(fx, fy);
	n := s.nodeat(x, y);
	if(n <= 0 || !trylock(s, 500))
		return 0;
	g: ref Grip;
	if(s.pg != nil && n < s.pg.doc.n)
		g = grip(s.pg, n, x, y);
	unlock(s);
	return g != nil;
}

Session.drag(s: self ref Session, x, y: int): int
{
	if(s.pressf != nil)
		for(l := s.frames; l != nil; l = tl l)
			if((hd l).s == s.pressf)
				return s.pressf.drag(x - (hd l).x + s.pressf.scrollx, y - (hd l).y + s.pressf.scroll);
	g := s.held;
	if(g == nil || g.pg != s.pg)
		return 0;
	if(x == g.x && y == g.y && !g.moved)
		return 1;
	if(!trylock(s, 1000))
		return 1;
	changed := 0;
	if(s.pg == g.pg && g.node < g.pg.doc.n) {
		{
			t := g.style;
			if(t != "")
				t += "; ";
			if(g.ways & 1)
				t += "width: " + csspx(g.w + x - g.x) + "; ";
			if(g.ways & 2)
				t += "height: " + csspx(g.h + y - g.y) + "; ";
			g.moved = changed = 1;
			g.pg.doc.setattr(g.node, "style", t);
			update(s, g.pg);
		} exception e {
		"*" =>
			fault(s, "resizing", e);
		}
	}
	unlock(s);
	if(changed)
		event(s, "update");
	return 1;
}

csspx(n: int): string
{
	if(n < 0)
		n = 0;
	return sys->sprint("%gpx", real n / page->dpr());
}

# the select whose button n is in, its list the page's to style
# (appearance: base-select, its ::picker(select)'s too); 0 for none
baseselect(d: ref Doc, n: int): int
{
	o := 0;
	for(m := n; m > 1; m = d.nodes[m].parent) {
		nd := d.nodes[m];
		if(nd.kind != Dom->Element || nd.ns != Dom->HTML)
			continue;
		if(nd.tag == Dom->Toption)
			o = m;
		if(nd.tag == Dom->Tselect) {
			if(disabled(d, m) || (int d.attr(m, Dom->SELBASE) & 2) == 0)
				return 0;
			if(o != 0 && d.hasattr(m, Dom->SELOPEN))
				return 0;	# (an option of its list; of one that is closed, what the button shows of it)
			return m;
		}
	}
	return 0;
}

openselect(d: ref Doc, m: int)
{
	d.setattr(m, Dom->SELOPEN, string ((1<<20) + d.gen));	# (over what scripts have opened)
}

Session.paint(s: self ref Session, dst: ref Draw->Image, scroll: Point): int
{
	# a page's script may hold the lock for seconds: the window keeps
	# what it shows rather than wait (the realm says "update" when done)
	r := realmof(s);
	if(r != nil) {
		if(!trylock(s, 100))
			return 0;
	} else
		lock(s);
	# laid out as the page's scripts left the document: here, as a
	# browser does it for a frame, not after each task that changed it
	was := s.scroll;
	if(r == nil && s.parent != nil)
		r = standin(s);
	if(r != nil && r.pg == s.pg)
		laidout(r);
	holdview(s);
	scroll.y += s.scroll - was;	# (the window is told: drawn there already)
	if(s.pg != nil && s.frames != nil) {
		{
			paintframes(s, Rect(scroll, scroll.add(dst.r.size())));
		} exception e {
		"*" =>
			fault(s, "painting the frames of", e);
		}
	}
	if(s.pg != nil) {
		# restricted, as the page is read (Rd): what is turned or
		# filtered is painted through arrays of its own size, and the
		# session's own process took them from the last eighth
		e := readmarked(ref Rd(Rpaint, s.pg, nil, nil, nil, 0, scroll, Point(0, 0), 0, 0, nil, nil, nil, nil, dst));
		if(e != nil)
			fault(s, "painting", e);
	}
	unlock(s);
	return 1;
}

Session.advance(s: self ref Session, view: Rect): (Rect, int)
{
	(r, wait) := advance0(s, view);
	if(s.frames != nil)
		return advanceframes(s, view, r, wait);
	return (r, wait);
}

advance0(s: ref Session, view: Rect): (Rect, int)
{
	none := Rect((0, 0), (0, 0));
	if(s.pg == nil || !s.pg.moves() && (s.pg.asks == nil || s.pg.vx == view.min.x && s.pg.vy == view.min.y))
		return (none, -1);
	if(!trylock(s, 100))
		return (none, 100);	# (a page's script is at work: when it is done)
	r := none;
	wait := -1;
	{
		(r, wait) = advance1(s, view);
	} exception e {
	"*" =>
		fault(s, "moving pictures in", e);
	}
	unlock(s);
	return (r, wait);
}

advance1(s: ref Session, view: Rect): (Rect, int)
{
	none := Rect((0, 0), (0, 0));
	p := s.pg;
	if(p == nil)
		return (none, -1);
	if(p.asks != nil && (p.vx != view.min.x || p.vy != view.min.y)) {
		viewat(p, view.min.x, view.min.y);
		return (view, 0);
	}
	on: list of int;
	at: list of (int, Rect);
	for(l := p.moving(); l != nil; l = tl l) {
		if(hd l == 0) {
			on = 0 :: on;
			continue;
		}
		r := none;
		p.take();
		{
			for(bl := layout->boxes(p.root, hd l); bl != nil; bl = tl bl) {
				q := Rect((absx(hd bl), absy(hd bl)), (absx(hd bl) + (hd bl).w, absy(hd bl) + (hd bl).h));
				(tfd, u) := layout->seenrect(hd bl);
				if(tfd)
					q = u;
				if(r.dx() <= 0)
					r = q;
				else
					r = r.combine(q);
			}
		} exception e {
		"*" =>
			p.give();
			raise e;
		}
		p.give();
		if(r.Xrect(view)) {
			on = hd l :: on;
			at = (hd l, r) :: at;
		}
	}
	if(on == nil)
		return (none, -1);
	(moved, wait) := p.animate(on, sys->millisec());
	d := none;
	for(; moved != nil; moved = tl moved) {
		if(hd moved == 0)
			return (view, wait);
		for(m := at; m != nil; m = tl m)
			if((hd m).t0 == hd moved) {
				(r, nil) := (hd m).t1.clip(view);
				if(d.dx() <= 0)
					d = r;
				else
					d = d.combine(r);
			}
	}
	if(d.dx() > 0 && p.pinned())
		d = view;	# (what stays in the window is painted for all of it)
	return (d, wait);
}

# the page laid out as its document now is, if its scripts changed it
# since (for what reads the boxes without painting)
freshen(s: ref Session)
{
	r := realmof(s);
	if(r == nil)
		r = standin(s);	# (a frame its page's scripts changed)
	if(r == nil || r.pg != s.pg || r.pg.doc.gen == r.laidout)
		return;
	if(!trylock(s, 100))
		return;
	if(r.pg == s.pg)
		laidout(r);
	unlock(s);
}

# The lock, if it can be had within ms milliseconds.  It waits in the
# lock's queue, as lock does: asking every 10 ms whether it was free
# lost to a page's scripts, which take it again the moment they let it
# go, task after task (BBC News: no paint for six seconds at a time
# while its scripts ran, though no task was that long, and a scroll
# then showed nothing).
trylock(s: ref Session, ms: int): int
{
	me := sys->pctl(0, nil);	# (before the lock: see lock)
	alt {
	s.lk <-= 1 =>
		s.lkpid = me;
		return 1;
	* =>
		;
	}
	takeback(s);
	t := chan[1] of int;
	spawn after(t, ms);
	alt {
	s.lk <-= 1 =>
		s.lkpid = me;
		return 1;
	<-t =>
		return 0;
	}
}

after(t: chan of int, ms: int)
{
	sys->sleep(ms);
	t <-= 1;
}

Session.boxes(s: self ref Session, n: int): list of ref Layout->Box
{
	pg := s.pg;
	if(pg == nil)
		return nil;
	return pg.boxes(n);
}

Session.boxof(s: self ref Session, n: int): (int, Draw->Rect)
{
	freshen(s);
	pg := s.pg;
	if(pg == nil)
		return (0, ((0, 0), (0, 0)));
	for(l := pg.boxes(n); l != nil; l = tl l) {
		b := hd l;
		if(pseudo(pg, n, b))
			continue;
		if(b.kind == Layout->Kinline && (fr := inlinerects(b)) != nil)
			return (1, pagerect(pg.root, b, hd fr));	# where it starts
		x := absx(b);
		y := absy(b);
		return (1, pagerect(pg.root, b, ((x, y), (x + b.w, y + b.h))));
	}
	return (0, ((0, 0), (0, 0)));
}

# A box of n's ::before, ::after or ::marker, which boxes counts as n's
# and may give first (the Guardian's links' ::after, their underline):
# where n is, its box file and a script's getBoundingClientRect, is
# n's own boxes
pseudo(pg: ref Pg, n: int, b: ref Box): int
{
	if(b.pse != 0)
		return 1;
	c := pg.computed;
	if(c == nil || b.st == nil || n >= len c.st || b.st == c.st[n])
		return 0;
	return c.before != nil && b.st == c.before[n] ||
		c.after != nil && b.st == c.after[n] ||
		c.marker != nil && b.st == c.marker[n] ||
		c.scrollmarker != nil && b.st == c.scrollmarker[n] ||
		c.smgroup != nil && b.st == c.smgroup[n] ||
		c.colmarker != nil && (cm := c.colmarker[n]) != nil && (b.st == cm[0] || b.st == cm[1]) ||
		c.sbutton != nil && (sb := c.sbutton[n]) != nil && (b.st == sb[0] || b.st == sb[1] || b.st == sb[2] || b.st == sb[3]);
}

# An inline box's area, in page coordinates: a box has no extent of its
# own, its fragments in the lines of the block it is in do (a fragment
# a line, in order).  A link's box was 0 by 0 at its block's origin.
inlinerects(b: ref Box): list of Draw->Rect
{
	c := b.parent;
	while(c != nil && c.lines == nil)
		c = c.parent;
	if(c == nil)
		return nil;
	x := absx(c);
	y := absy(c);
	r: list of Draw->Rect;
	for(i := len c.lines - 1; i >= 0; i--) {
		ln := c.lines[i];
		for(k := len ln.frags - 1; k >= 0; k--) {
			f := ln.frags[k];
			if(f.kind == Layout->Fspan && f.box == b)
				r = Draw->Rect((x + f.x, y + f.y), (x + f.x + f.w, y + f.y + f.h)) :: r;
		}
	}
	return r;
}

# where an inline element with blocks in it is: its pieces' fragments
# and the blocks, those with nothing between them one, each as wide as
# what holds it, in order (CSSOM View 6); nil for any other
inlineparts(root: ref Box, n: int): list of (ref Box, Draw->Rect)
{
	l := layout->splits(root, n);
	if(l == nil)
		return nil;
	r: list of (ref Box, Draw->Rect);
	blk := 0;
	for(; l != nil; l = tl l) {
		b := hd l;
		if(b.kind == Layout->Kinline) {
			for(fr := inlinerects(b); fr != nil; fr = tl fr)
				r = (b, hd fr) :: r;
			blk = 0;
			continue;
		}
		c := b.parent;
		if(c == nil)
			continue;
		x := absx(c) + c.bl + c.pl;
		y := absy(b);
		w := c.w - c.bl - c.br - c.pl - c.pr;
		if(w < 0)
			w = 0;
		q := Draw->Rect((x, y), (x + w, y + b.h));
		if(blk)
			r = (b, (hd r).t1.combine(q)) :: tl r;
		else {
			if(r == nil)
				r = (b, Draw->Rect((x, y), (x, y))) :: nil;	# (the piece before it, with nothing in it)
			r = (b, q) :: r;
		}
		blk = 1;
	}
	if(blk) {
		(b, q) := hd r;
		r = (b, Draw->Rect((q.min.x, q.max.y), (q.min.x, q.max.y))) :: r;
	}
	o: list of (ref Box, Draw->Rect);
	for(; r != nil; r = tl r)
		o = hd r :: o;
	return o;
}

Session.linkat(s: self ref Session, x, y: int): string
{
	(fr, fx, fy) := inframe(s, x, y);
	if(fr != nil)
		return fr.s.linkat(fx, fy);
	pg := s.pg;
	if(pg == nil)
		return nil;
	d := pg.doc;
	n := s.nodeat(x, y);
	if(n >= d.n)
		return nil;	# (another page's, come meanwhile)
	for(m := n; m > 1; m = d.nodes[m].parent) {
		nd := d.nodes[m];
		if(nd.kind == Dom->Element && nd.ns == Dom->HTML && (nd.tag == Dom->Ta || nd.tag == Dom->Tarea) && d.hasattr(m, "href"))
			return d.encquery(resolve(d.url, d.attr(m, "href")));
	}
	return nil;
}

Session.findat(s: self ref Session, what: string, after: int): (int, Draw->Rect)
{
	freshen(s);
	pg := s.pg;
	if(pg == nil || what == "")
		return (0, ((0, 0), (0, 0)));
	ok := 0;
	r := Rect((0, 0), (0, 0));
	lock(s);	# (a layout lets go of the boxes it replaces)
	{
		(ok, r) = findin(pg.root, lower(what), after, 0, 0);
	} exception e {
	"*" =>
		unlock(s);
		raise e;
	}
	unlock(s);
	return (ok, r);
}

# The first text fragment below y=after containing what, in page
# coordinates; ox, oy are b's parent's position.
findin(b: ref Box, what: string, after, ox, oy: int): (int, Draw->Rect)
{
	x := ox + b.x;
	y := oy + b.y;
	for(i := 0; i < len b.lines; i++) {
		ln := b.lines[i];
		for(j := 0; j < len ln.frags; j++) {
			f := ln.frags[j];
			# a fragment's y is its box's, not its line's
			if(f.kind == Layout->Ftext && y + f.y > after && contains(lower(f.text), what))
				return (1, ((x + f.x, y + f.y), (x + f.x + f.w, y + f.y + f.h)));
		}
	}
	for(i = 0; i < len b.kids; i++) {
		if(inpos(b.kids[i]))
			continue;
		(ok, r) := findin(b.kids[i], what, after, x, y);
		if(ok)
			return (ok, r);
	}
	for(l := b.pos; l != nil; l = tl l) {
		(ok, r) := findin(hd l, what, after, x, y);
		if(ok)
			return (ok, r);
	}
	return (0, ((0, 0), (0, 0)));
}

# ---- selection ----

# A text fragment where it is drawn: its line's band in page coordinates,
# its x, and the block whose lines it is in (a new block, a new line of
# the text copied; a line wrapped in one, a space)
Sel: adt {
	x, y, h:	int;	# the line's band: where a point is on it
	fy, fh:	int;	# the fragment's own: where it is drawn
	f:	ref Layout->Frag;
	line:	int;
	blk:	ref Box;
};

Session.selection(s: self ref Session, p0, p1: Point, words, every: int): (string, list of Rect)
{
	freshen(s);
	pg := s.pg;
	if(pg == nil || pg.root == nil)
		return ("", nil);
	locked := trylock(s, 500);
	# read restricted, as the page's text is (Rd): the fragments of a
	# page its scripts made large were listed in the asker's process,
	# and it was refused (page-fuzz 924192)
	rd := ref Rd(Rsel, pg, nil, nil, nil, 0, p0, p1, words, every, nil, nil, nil, nil, nil);
	err := readmarked(rd);
	if(locked)
		unlock(s);
	if(err != nil) {
		rd.text = nil;
		rd.rects = nil;
	}
	readerr(s, pg, "the selection on", err);
	return (rd.text, rd.rects);
}

selline := 0;

selection1(pg: ref Pg, p0, p1: Point, words, every: int): (string, list of Rect)
{
	selline = 0;
	items := selfrags(pg.root, 0, 0, nil);
	a := array[len items] of ref Sel;
	for(i := len a; items != nil; items = tl items)
		a[--i] = hd items;
	if(len a == 0)
		return ("", nil);
	(i0, o0) := (0, 0);
	(i1, o1) := (len a - 1, len a[len a - 1].f.text);
	if(!every) {
		(i0, o0) = selhit(a, p0);
		(i1, o1) = selhit(a, p1);
		if(i1 < i0 || i1 == i0 && o1 < o0)
			(i0, o0, i1, o1) = (i1, o1, i0, o0);
		if(words) {
			o0 = wordstart(a[i0].f.text, o0);
			o1 = wordend(a[i1].f.text, o1);
		}
	}
	text := "";
	rects: list of Rect;
	for(i = i0; i <= i1; i++) {
		it := a[i];
		t := it.f.text;
		b := 0;
		e := len t;
		if(i == i0)
			b = o0;
		if(i == i1)
			e = o1;
		if(b > e)
			b = e;
		if(i > i0) {
			p := a[i-1];
			if(p.blk != it.blk) {
				text = trimblanks(text);
				if(text != "" && text[len text - 1] != '\n')
					text += "\n";
			} else if(p.line != it.line && text != "" && text[len text - 1] != ' ' && (len t == 0 || t[0] != ' '))
				text += " ";
		}
		piece := t[b:e];
		if(text == "" || text[len text - 1] == '\n') {
			# a line begins with what is not a blank (a field's empty line is none)
			k := 0;
			while(k < len piece && (piece[k] == ' ' || piece[k] == '\t'))
				k++;
			piece = piece[k:];
		}
		text += piece;
		if(e > b) {
			x0 := it.x + fragx(it.f, b);
			x1 := it.x + fragx(it.f, e);
			rects = Rect((x0, it.fy), (x1, it.fy + it.fh)) :: rects;
		}
	}
	# what ends it a blank or a block's end, not text (a field's empty line)
	n := len text;
	while(n > 0 && (text[n-1] == ' ' || text[n-1] == '\n' || text[n-1] == '\t'))
		n--;
	return (text[0:n], rects);
}

# s without the blanks that end it
trimblanks(s: string): string
{
	n := len s;
	while(n > 0 && (s[n-1] == ' ' || s[n-1] == '\t'))
		n--;
	return s[0:n];
}

# the page's text fragments in document order, where they are drawn
selfrags(b: ref Box, ox, oy: int, acc: list of ref Sel): list of ref Sel
{
	x := ox + b.x;
	y := oy + b.y;
	if(b.st != nil && b.st.visibility != Style->Vvisible && b.kids == nil)
		return acc;
	for(i := 0; i < len b.lines; i++) {
		ln := b.lines[i];
		selline++;
		for(j := 0; j < len ln.frags; j++) {
			f := ln.frags[j];
			if(f.kind == Layout->Ftext && f.text != "")
				acc = ref Sel(x + f.x, y + ln.y, ln.h, y + f.y, f.h, f, selline, b) :: acc;
		}
	}
	for(i = 0; i < len b.kids; i++)
		if(!inpos(b.kids[i]))
			acc = selfrags(b.kids[i], x, y, acc);
	for(l := b.pos; l != nil; l = tl l)
		acc = selfrags(hd l, x, y, acc);
	return acc;
}

# an absolutely positioned box: walked from its containing block's pos
# list, where its place is (it is among its parent's kids too: a walk
# taking both took each twice, twice as many at each level nested,
# page-fuzz 822900)
inpos(k: ref Box): int
{
	return k.kind != Layout->Ktext && k.kind != Layout->Kmarker && k.st != nil &&
		(k.st.position == Style->Pabsolute || k.st.position == Style->Pfixed);
}

# where in its fragment's text a character offset is drawn, from its left
fragx(f: ref Layout->Frag, k: int): int
{
	if(k <= 0)
		return 0;
	if(k >= len f.text)
		return f.w;
	if(f.face == nil)
		return f.w * k / len f.text;
	fonts := layout->fontmod();
	Typeface: import fonts;
	return int f.face.width(f.text[0:k]);
}

# the fragment and character a point is at: in a line's band, the
# fragment under it or the nearest along it; above or below every line,
# the next line's start (or the last's end)
selhit(a: array of ref Sel, p: Point): (int, int)
{
	best := -1;
	bestd := 1 << 30;
	for(i := 0; i < len a; i++) {
		it := a[i];
		if(p.y < it.y || p.y >= it.y + it.h)
			continue;
		d := 0;
		if(p.x < it.x)
			d = it.x - p.x;
		else if(p.x >= it.x + it.f.w)
			d = p.x - (it.x + it.f.w) + 1;
		if(d < bestd) {
			best = i;
			bestd = d;
		}
		if(d == 0)
			break;
	}
	if(best < 0) {
		for(i = 0; i < len a; i++)
			if(a[i].y >= p.y)
				return (i, 0);
		return (len a - 1, len a[len a - 1].f.text);
	}
	it := a[best];
	t := it.f.text;
	if(p.x <= it.x)
		return (best, 0);
	if(p.x >= it.x + it.f.w)
		return (best, len t);
	# the first character whose middle is past the point.  Its middle
	# grows with its offset, so it is found by halving: measuring each
	# character's in turn measured the text before it each time, the
	# square of the fragment's length (a word of 6000 characters held
	# the session for over a minute)
	lo := 0;
	hi := len t;
	while(lo < hi) {
		k := (lo + hi) / 2;
		mid := (fragx(it.f, k) + fragx(it.f, k + 1)) / 2;
		if(it.x + mid > p.x)
			hi = k;
		else
			lo = k + 1;
	}
	return (best, lo);
}

wordchar(c: int): int
{
	return c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' || c == '_' || c == '\'' || c >= 16rC0;
}

wordstart(t: string, k: int): int
{
	if(k > len t)
		k = len t;
	while(k > 0 && wordchar(t[k-1]))
		k--;
	return k;
}

wordend(t: string, k: int): int
{
	while(k < len t && wordchar(t[k]))
		k++;
	return k;
}

Session.pageheight(s: self ref Session): int
{
	freshen(s);
	if(s.pg == nil)
		return 0;
	return s.pg.pageheight();
}

Session.pagewidth(s: self ref Session): int
{
	freshen(s);
	if(s.pg == nil)
		return s.width;
	(w, may) := s.pg.pagewidth();
	if(!may || w <= s.width + 1)	# (a pixel: rounding's)
		return s.width;
	return w;
}

Session.pageleft(s: self ref Session): int
{
	freshen(s);
	if(s.pg == nil)
		return 0;
	(nil, may) := s.pg.pagewidth();
	x := s.pg.pageleft();
	if(!may || x >= -1)
		return 0;
	return x;
}

Session.pagetop(s: self ref Session): int
{
	freshen(s);
	if(s.pg == nil || (y := s.pg.pagetop()) >= -1)
		return 0;
	return y;
}

Session.pinned(s: self ref Session): int
{
	freshen(s);
	if(s.pg == nil)
		return 0;
	return s.pg.pinned();
}

Session.clickat(s: self ref Session, x, y: int): string
{
	(fr, fx, fy) := inframe(s, x, y);
	if(fr != nil) {
		s.keyf = fr.s;
		unfocus(s, fr);
		return fr.s.clickat(fx, fy);
	}
	s.keyf = nil;
	return clickon(s, x, y, 0);
}

# told: its scripts have heard of the click on what scrolls when clicked
clickon(s: ref Session, x, y, told: int): string
{
	if(s.held != nil && s.drag(x, y)) {
		s.held = nil;
		return nil;
	}
	n := s.nodeat(x, y);
	pg := s.pg;
	s.clicked = ref Point(x, y);
	if(pg == nil || !trylock(s, 500))
		return s.click(n);
	(ok, tx, ty, what, moved) := (0, 0, 0, 0, 0);
	slider: ref Box;
	{
		b: ref Box;
		pg.take();
		{
			(nil, b) = layout->boxat(pg.root, Point(x, y));
			if(b != nil && b.node == n && n > 0 && b.kind == Layout->Kreplaced && kindof(pg.doc, n) == "range" && !disabled(pg.doc, n))
				slider = b;
			if(!told)
				(ok, nil, nil, nil, nil) = layout->markeract(pg.root, pg.computed, b, s.scrollx, s.scroll);
		} exception e {
		"*" =>
			pg.give();
			raise e;
		}
		pg.give();
		if(ok && realmof(s) != nil) {
			# its element hears of the click first, and may have it
			# do nothing; it is then where it is after that
			unlock(s);
			reply := chan[1] of int;
			if(ask(s, ref Event.Click(n, x, y, 3, reply), reply) || s.pg != pg)
				return nil;
			return clickon(s, x, y, 1);
		}
		if(ok || told)
			(ok, tx, ty, what, moved) = activate(s, pg, b);
	} exception e {
	"*" =>
		fault(s, "a scroll marker", e);
	}
	unlock(s);
	if(slider != nil)
		return slid(s, slider, x, y);
	if(!ok) {
		if(told)
			return nil;
		return s.click(n);
	}
	if(ok == 2) {
		s.scrollto(tx, ty);
		keeppin(pg, 0, what);
		pg.scrolled();
	}
	r := realmof(s);
	if(moved != 0 && r != nil && r.pg == pg && !r.scrolling) {
		r.scrolling = 1;
		spawn telling(r, moved);
	}
	event(s, "update");
	return nil;
}

# a slider goes to where it is clicked, along the line it is in
slid(s: ref Session, b: ref Box, x, y: int): string
{
	(got, r) := s.boxof(b.node);
	if(!got)
		return nil;
	at := x - r.min.x;
	if(b.w == r.dy() && b.w != r.dx()) {
		at = y - r.min.y;
		if(b.st.wmode == Style->WMslr)
			at = r.max.y - y;
	}
	return s.set(b.node, layout->slideto(b, at));
}

# the slider at x, y, if one is there
sliderat(s: ref Session, x, y: int): ref Box
{
	pg := s.pg;
	if(pg == nil || !trylock(s, 500))
		return nil;
	b: ref Box;
	{
		pg.take();
		{
			(nil, b) = layout->boxat(pg.root, Point(x, y));
		} exception e {
		"*" =>
			pg.give();
			raise e;
		}
		pg.give();
	} exception e {
	"*" =>
		fault(s, "a slider", e);
	}
	unlock(s);
	if(b == nil || b.node <= 0 || b.kind != Layout->Kreplaced || kindof(pg.doc, b.node) != "range" || disabled(pg.doc, b.node))
		return nil;
	return b;
}

Session.click(s: self ref Session, n: int): string
{
	return click0(s, n, 0);
}

click0(s: ref Session, n, only: int): string
{
	pg := s.pg;
	if(pg == nil)
		return "no page";
	d := pg.doc;
	if(n <= 0 || n >= d.n)
		return sys->sprint("no node %d", n);
	# what a click outside it closes: what was open before the page's own
	# handlers run, not what they open (checkmark-animation-002)
	was: list of int;
	for(o := 1; o < d.n; o++)
		if(d.nodes[o].attrs != nil && (d.hasattr(o, Dom->SELOPEN) || d.hasattr(o, Dom->POPOPEN)))
			was = o :: was;
	if(hears(s) != nil) {
		reply := chan[1] of int;
		at := s.clicked;
		s.clicked = nil;
		if(at == nil) {
			(nil, br) := s.boxof(n);
			at = ref br.min;
		}
		if(ask(s, ref Event.Click(n, at.x, at.y, only, reply), reply) || s.pg != pg) {
			# a handler prevented it, or went elsewhere, or it is
			# done (a list that was open closes all the same)
			if(s.pg == pg)
				popovers(s, pg, n, was);
			return nil;
		}
	}
	if(popovers(s, pg, n, was))
		return nil;
	lock(s);
	us: list of string;
	{
		us = pg.want(n);
	} exception e {
	"*" =>
		fault(s, "a click", e);
	}
	unlock(s);
	if(us != nil) {
		# an image left to be clicked for: this click loads it (and
		# what is shown with it), and does not follow a link it is in
		spawn picsome(s, s.gen, pg, us);
		return nil;
	}
	# what the click does is found holding the lock (the page's scripts
	# change the document holding it), and done without
	act, m: int;
	u: string;
	lock(s);
	{
		(act, m, u) = clickdoes(d, n);
		if(act == CLsummary) {
			if(d.hasattr(m, "open"))
				d.delattr(m, "open");
			else
				d.setattr(m, "open", "");
			update(s, pg);
		} else if(act == CLreset) {
			resetform(d, m);
			update(s, pg);
		}
	} exception e {
	"*" =>
		unlock(s);
		raise e;
	}
	unlock(s);
	case act {
	CLlink =>
		if(lower(scheme(u)) == "javascript")
			return "javascript: links need a script engine";
		return navigatein(s, targetname(d, m, "target"), u, "GET", nil, nil);
	CLcontrol =>
		return click0(s, m, 1);	# a label's
	CLset =>
		return s.set(m, u);
	CLoption =>
		if(d.hasattr(m, "multiple") && (err := s.set(m, "")) != nil)
			return err;
		return s.set(m, u);
	CLsummary or CLreset =>
		event(s, "update");
	* =>
		if(act > 0)
			return s.submit(act, m);
	}
	return nil;
}

# what a click on node n does: a form's number to submit (by the button
# m), or
CLnone, CLlink, CLcontrol, CLset, CLsummary, CLoption, CLreset: con -iota;

clickdoes(d: ref Doc, n: int): (int, int, string)
{
	# up the tree as shown: a component's text given to a slot in its
	# shadow tree is in what holds the slot (a label, a link)
	# A label does nothing for a click from a control in it, its own
	# or another (HTML 4.10.4): a select in a label naming it went up
	# to the label, which clicked the select, which went up to the
	# label, for ever (page-fuzz 883708)
	incontrol := 0;
	for(m := n; m > 1; m = flatparent(d, m)) {
		nd := d.nodes[m];
		if(nd.kind != Dom->Element || nd.ns != Dom->HTML)
			continue;
		case nd.name {	# interactive: what it is in does nothing for a click on it
		"embed" or "iframe" =>
			return (CLnone, 0, nil);
		"audio" or "video" =>
			if(d.hasattr(m, "controls"))
				return (CLnone, 0, nil);
		}
		if(nd.tag == Dom->Tlabel && incontrol)
			continue;
		if(iscontrol(d, m))
			incontrol = 1;
		case nd.tag {
		Dom->Ta or Dom->Tarea =>
			if(d.hasattr(m, "href"))
				return (CLlink, m, d.encquery(resolve(d.url, d.attr(m, "href"))));
		Dom->Tlabel =>
			# for names an id in the label's own tree: a web
			# component's shadow root has its own ids (JSTOR's
			# checkboxes each hold a "checkbox-element")
			if((id := d.attr(m, "for")) != nil) {
				for(c := 1; c < d.n; c++)
					if(iscontrol(d, c) && d.attr(c, "id") == id && scopeof(d, c) == scopeof(d, m))
						return (CLcontrol, c, nil);
			}
			for(c := nextin(d, m, m); c != 0; c = nextin(d, c, m))
				if(iscontrol(d, c))
					return (CLcontrol, c, nil);
		Dom->Toption =>
			# one of a list box's (one that drops down has no boxes for them)
			for(sel := d.nodes[m].parent; sel > 0 && d.nodes[sel].tag != Dom->Tselect; sel = d.nodes[sel].parent)
				;
			if(sel <= 0 || disabled(d, sel) || disabled(d, m) || layout->listrows(d, sel) == 0 && !style->inbase(d, m))
				return (CLnone, 0, nil);
			if(d.hasattr(sel, Dom->SELOPEN))
				d.delattr(sel, Dom->SELOPEN);	# (its page's own list, as open: chosen from, it closes)
			v := squash(labeltext(d, m));
			if(d.hasattr(m, "value"))
				v = d.attr(m, "value");
			return (CLoption, sel, v);
		Dom->Tinput or Dom->Tbutton =>
			if(disabled(d, m))
				return (CLnone, 0, nil);
			case kindof(d, m) {
			"submit" or "image" =>
				(forms, nil, nil) := formnums(d);
				if(m < len forms && forms[m] > 0)
					return (forms[m], m, nil);
			"checkbox" =>
				if(d.hasattr(m, "checked"))
					return (CLset, m, "off");
				return (CLset, m, "on");
			"radio" =>
				return (CLset, m, "on");
			"reset" =>
				(forms, nil, nil) := formnums(d);
				if(m < len forms && forms[m] > 0)
					return (CLreset, forms[m], nil);
			}
			return (CLnone, 0, nil);
		Dom->Tsummary =>
			p := d.nodes[m].parent;
			if(p > 0 && d.nodes[p].tag == Dom->Tdetails)
				return (CLsummary, p, nil);
			return (CLnone, 0, nil);
		}
	}
	return (CLnone, 0, nil);
}

# Popovers (HTML §6.12) without a script: a button with popovertarget
# shows, hides or toggles the element it names; a click outside an open
# auto popover closes it (light dismiss).  Whether the click was taken.
popovers(s: ref Session, pg: ref Pg, n: int, was: list of int): int
{
	d := pg.doc;
	changed := 0;
	invoked := 0;
	scripted := realmof(s) != nil;	# (popover.js has seen to the page's popovers; a select's list is ours)
	for(m := n; m > 1 && !invoked && !scripted; m = d.nodes[m].parent) {
		nd := d.nodes[m];
		if(nd.kind != Dom->Element || nd.ns != Dom->HTML || (nd.tag != Dom->Tbutton && nd.tag != Dom->Tinput))
			continue;
		if((id := d.attr(m, "popovertarget")) == nil || d.hasattr(m, "disabled"))
			continue;
		t := byid(d, id);
		if(t == 0 || !d.hasattr(t, "popover"))
			continue;
		open := d.hasattr(t, Dom->POPOPEN);
		case lower(d.attr(m, "popovertargetaction")) {
		"show" =>
			if(!open) {
				d.setattr(t, Dom->POPFROM, string m);
				d.setattr(t, Dom->POPOPEN, "");
				changed = 1;
			}
		"hide" =>
			if(open) {
				d.delattr(t, Dom->POPOPEN);
				changed = 1;
			}
		* =>
			if(open)
				d.delattr(t, Dom->POPOPEN);
			else
				{
					d.setattr(t, Dom->POPFROM, string m);
					d.setattr(t, Dom->POPOPEN, "");
				}
			changed = 1;
		}
		invoked = t;
	}
	pressed := s.pressed;
	s.pressed = 0;
	if(pressed != 0 && inside(d, n, pressed))
		invoked = pressed;
	if(!invoked && (m = baseselect(d, n)) != 0) {
		if(m != pressed && !scripted) {
			if(d.hasattr(m, Dom->SELOPEN))
				d.delattr(m, Dom->SELOPEN);
			else
				openselect(d, m);
			changed = 1;
		}
		invoked = m;
	}
	# light dismiss: open auto popovers, and selects' lists, the click is not inside
	for(; was != nil; was = tl was) {
		p := hd was;
		if(p == invoked || inside(d, n, p))
			continue;
		if(d.hasattr(p, Dom->SELOPEN)) {
			d.delattr(p, Dom->SELOPEN);
			changed = 1;
		}
		if(!scripted && d.hasattr(p, Dom->POPOPEN) && lower(d.attr(p, "popover")) != "manual") {
			d.delattr(p, Dom->POPOPEN);
			changed = 1;
		}
	}
	if(changed) {
		lock(s);
		update(s, pg);
		unlock(s);
		event(s, "update");
	}
	return invoked != 0;
}

# n's parent as shown, worked out for n alone: what Dom->flat gives,
# without its arrays of every node (a click made them for the one node
# it walks up from, in the clicker's process: 16MB of a page a script
# had cloned into itself, refused, and the clicker broke, page-fuzz
# 880985).  A light child of a shadow host is in the first slot of the
# host's tree with the name it asks for, a shadow root's child is in its
# host, and anything else in its parent.
flatparent(d: ref Doc, n: int): int
{
	p := d.nodes[n].parent;
	if(d.shadows == nil || p <= 0 || p >= d.n)
		return p;
	root := 0;
	for(l := d.shadows; l != nil; l = tl l) {
		(h, r) := hd l;
		if(r == p)
			return h;
		if(h == p)
			root = r;
	}
	if(root <= 0 || root >= d.n)
		return p;
	k := d.nodes[n].kind;
	want := "";
	if(k == Dom->Element)
		want = d.attr(n, "slot");
	else if(k != Dom->Text)
		return p;
	j := 0;	# (bounded: a tree a script is changing)
	if(d.hasattr(root, "\u0000manual")) {	# (slot.assign()'s)
		for(e := d.nodes[root].first; e > 0 && e < d.n && j++ < d.n; e = dom->within(d, e, root))
			if(d.nodes[e].kind == Dom->Element && d.nodes[e].name == "slot") {
				(nil, gl) := sys->tokenize(d.attr(e, "\u0000assigned"), " ");
				for(; gl != nil; gl = tl gl)
					if(int hd gl == n)
						return e;
			}
		return p;
	}
	for(c := d.nodes[root].first; c > 0 && c < d.n && j++ < d.n; c = dom->within(d, c, root))
		if(d.nodes[c].kind == Dom->Element && d.nodes[c].name == "slot" && d.attr(c, "name") == want)
			return c;
	return p;	# assigned to no slot: not shown
}

# the tree n is in: the document's (1), or a shadow root's
scopeof(d: ref Doc, n: int): int
{
	j := 0;
	while(n > 0 && n < d.n && d.nodes[n].parent > 0 && j++ < d.n)
		n = d.nodes[n].parent;
	for(l := d.shadows; l != nil; l = tl l)
		if((hd l).t1 == n)
			return n;
	return 1;
}

byid(d: ref Doc, id: string): int
{
	for(i := 1; i < d.n; i++)
		if(d.nodes[i].kind == Dom->Element && d.attr(i, "id") == id)
			return i;
	return 0;
}

inside(d: ref Doc, n, p: int): int
{
	for(; n > 0; n = d.nodes[n].parent)
		if(n == p)
			return 1;
	return 0;
}

# ---- the document, node by node ----

kindnames := array[] of {
	"block", "inline", "text", "br", "replaced", "flex", "grid", "table", "row", "cell", "marker",
};

Session.dom(s: self ref Session, n: int, what: string): (string, string)
{
	awaitrealm(s, s.gen);
	if(what == "box" || what == "role" || what == "label")
		freshen(s);
	pg := s.pg;
	if(pg == nil)
		return (nil, "no page");
	r, err: string;
	lock(s);
	{
		(r, err) = domfile(s, pg, n, what);
	} exception e {
	"*" =>
		unlock(s);
		raise e;
	}
	unlock(s);
	return (r, err);
}

domfile(s: ref Session, pg: ref Pg, n: int, what: string): (string, string)
{
	d := pg.doc;
	if(n <= 0 || n >= d.n)
		return (nil, "no such node");
	nd := d.nodes[n];
	case what {
	"tag" =>
		case nd.kind {
		Dom->Element =>
			return (nd.name + "\n", nil);
		Dom->Text =>
			return ("#text\n", nil);
		Dom->Comment =>
			return ("#comment\n", nil);
		Dom->Doctype =>
			return ("#doctype\n", nil);
		}
		return ("#document\n", nil);
	"role" =>	# what it is, and what it is called, to someone who does not see it
		return (aria->role(d, pg.computed, n) + "\n", nil);
	"label" =>
		return (oneline(aria->name(d, pg.computed, n)) + "\n", nil);
	"attrs" =>
		r := "";
		pw := nd.tag == Dom->Tinput && iscontrol(d, n) && kindof(d, n) == "password" || issecret(d, n);
		for(l := nd.attrs; l != nil; l = tl l) {
			if(len (hd l).t0 > 0 && (hd l).t0[0] == 0)
				continue;	# (a mark of ours, not the page's)
			v := oneline((hd l).t1);
			if(pw && (hd l).t0 == "value")
				v = masked(v);
			r += (hd l).t0 + " " + v + "\n";
		}
		return (r, nil);
	"text" =>
		if(nd.kind == Dom->Text || nd.kind == Dom->Comment)
			return (nd.text, nil);
		rd := ref Rd(Rshown, pg, nil, nil, nil, n, Point(0, 0), Point(0, 0), 0, 0, nil, nil, nil, nil, nil);
		readerr(s, pg, "the text of a node of", readmarked(rd));
		return (rd.text, nil);
	"style" =>
		if(pg.computed == nil || n >= len pg.computed.st || pg.computed.st[n] == nil)
			return ("", nil);
		return (style->dump(pg.computed.st[n]), nil);
	"box" =>
		r := "";
		for(l := pg.boxes(n); l != nil; l = tl l) {
			b := hd l;
			if(pseudo(pg, n, b))
				continue;
			k := "?";
			if(b.kind >= 0 && b.kind < len kindnames)
				k = kindnames[b.kind];
			if(b.kind == Layout->Kinline && (fr := inlinerects(b)) != nil) {
				for(; fr != nil; fr = tl fr) {
					fq := pagerect(pg.root, b, hd fr);
					r += sys->sprint("%s %d %d %d %d\n", k, fq.min.x, fq.min.y, fq.dx(), fq.dy());
				}
				continue;
			}
			(bx, by, bw, bh) := physrect(pg.root, b, absx(b), absy(b), b.w, b.h);
			r += sys->sprint("%s %d %d %d %d\n", k, bx, by, bw, bh);
		}
		return (r, nil);
	"children" =>
		r := "";
		for(c := nd.first; c != 0; c = d.nodes[c].next)
			r += string c + "\n";
		return (r, nil);
	}
	return (nil, "no such file");
}

# ---- URLs and strings ----

resolve(base, rel: string): string
{
	return style->resolveurl(base, rel);
}

# text of element n's, as its styles show it
ariashown(d: ref Doc, st: ref Style->St, n: int, s: string): string
{
	if(st.transform == 0)
		return s;
	return layout->transform(s, st.transform, 1, innertext->lang(d, n));
}

scheme(u: string): string
{
	for(i := 0; i < len u; i++) {
		c := u[i];
		if(c == ':')
			return u[0:i];
		if(!(c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || i > 0 && (c >= '0' && c <= '9' || c == '+' || c == '-' || c == '.')))
			break;
	}
	return nil;
}

# whether u has a fragment: one that is empty ("page#", which
# location.hash = "" makes) is one, and moves the view within the page,
# though fragment() gives nil for it as for none (a string that is empty
# is nil): it was a navigation, and loaded the page again
hasfrag(u: string): int
{
	for(i := 0; i < len u; i++)
		if(u[i] == '#')
			return 1;
	return 0;
}

fragment(u: string): string
{
	for(i := 0; i < len u; i++)
		if(u[i] == '#')
			return u[i+1:];
	return nil;
}

unfrag(u: string): string
{
	for(i := 0; i < len u; i++)
		if(u[i] == '#')
			return u[0:i];
	return u;
}

rev(l: list of string): list of string
{
	r: list of string;
	for(; l != nil; l = tl l)
		r = hd l :: r;
	return r;
}

join(l: list of string, sep: string): string
{
	r := "";
	for(; l != nil; l = tl l) {
		if(r != "" && hd l != "")
			r += sep;
		r += hd l;
	}
	return r;
}

# collapse white space, as rendered text does
squash(s: string): string
{
	r := "";
	sp := 0;
	for(i := 0; i < len s; i++) {
		c := s[i];
		if(c == ' ' || c == '\t' || c == '\n' || c == '\r' || c == '\f') {
			sp = 1;
			continue;
		}
		if(sp && r != "")
			r[len r] = ' ';
		sp = 0;
		r[len r] = c;
	}
	return r;
}

oneline(s: string): string
{
	r := "";
	for(i := 0; i < len s; i++)
		case s[i] {
		'\n' =>
			r += "\\n";
		'\r' =>
			;
		* =>
			r[len r] = s[i];
		}
	return r;
}

trim(s: string): string
{
	i := 0;
	while(i < len s && (s[i] == ' ' || s[i] == '\t' || s[i] == '\n'))
		i++;
	j := len s;
	while(j > i && (s[j-1] == ' ' || s[j-1] == '\t' || s[j-1] == '\n'))
		j--;
	return s[i:j];
}

lower(s: string): string
{
	r := s;
	for(i := 0; i < len r; i++)
		if(r[i] >= 'A' && r[i] <= 'Z')
			r[i] += 'a' - 'A';
	return r;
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

# ---- scripts ----
#
# A page's scripts run in a realm of their own (see Js->page): a process
# that loads the engine, confines itself to a namespace holding only
# the network, and calls back here for what needs the page laid out.
# Each session has at most one, for the page it shows; a navigation
# away kills it.  What a realm asks that needs this process's
# namespace (another page, a redraw) goes to a helper running here.

Realm: adt {
	id:	int;
	s:	ref Session;
	g:	int;
	pg:	ref Pg;
	events:	chan of ref Event;
	reqs:	chan of ref Req;
	pid:	int;		# its process, whose group it leads
	locked:	int;		# it holds the session's lock
	since:	int;		# since when (sys->millisec)
	laidout:	int;	# the document's generation when last laid out
	styled:	int;	# when last styled
	sels:	list of (string, array of ref Css->Sel);	# selectors parsed, most recent first
	imaging:	int;	# the page's images are being fetched
	loadasked:	int;	# load has asked for them
	pics:	list of string;	# the images fetched or being fetched for it
	lay:	chan of ref Lay;	# to its layouter (layouter)
	laygone:	int;	# the layouter told to go (the session's lock held)
	js:	Js;	# its engine, once loaded: shut down from here if the realm was killed (reap)
	scrolling:	int;	# it is being told of a scroll
	canvases:	chan of ref Canvasreq;	# to the process that has its canvases' bitmaps (a worker's are its page's)
	parent:	ref Realm;	# a worker's: the realm that made it
	top:	ref Realm;	# and the page's (a page's: itself)
	mail:	chan of ref Event;	# to mailer, once it has a worker or is one
	done:	chan of int;	# a worker's: it is out of realms
	ended:	int;	# endrealm has been: one still starting is to go no further
	err:	string;	# why it ended, if it was not told to
	later:	list of ref Req;	# asked while reqs was full, the last first (request)
	latern:	int;
	asking:	int;		# a process is passing them on
	asklk:	chan of int;
	titled:	int;	# the document's generation when its title was last looked at
	wheels:	int;	# its scripts listen for wheel events: 1, or 3 if they may take one
	snapway:	int;	# how its next scroll snaps (hcomputed's snapway)
	snapped:	Point;	# where the window would have
	begun:	int;	# its engine is starting with the lock held, as it first takes it (awaitrealm)
	live:	int;	# its page's parse, gone on with as its scripts write (html->resume)
};

Canvasreq: adt {
	from:	ref Realm;	# the page's or a worker's of it
	op:	string;
	a:	array of real;
	s:	string;
	d:	array of byte;
	reply:	chan of (int, array of real, array of string, array of byte);
};

# What the realm's layouter is asked to do to its page
Lay: adt {
	op:	int;
	pg:	ref Pg;
	w, h:	int;
	reply:	chan of string;	# nil, or the exception it raised
};
Lupdate, Lrestyle, Lrelayout, Lframes: con iota;

Req: adt {
	pick {
	Changed =>
	Navigate =>
		url:	string;
		replace:	int;
		method:	string;
		ctype:	string;
		body:	array of byte;
		placed:	int;	# the view is where it says already
	Scroll =>
		x, y:	int;
	History =>
		op, url, state:	string;
		n:	int;
	Loaded =>
	Frame =>	# frame node sent to url
		node:	int;
		url, ctype:	string;
		body:	array of byte;
	Sheets =>	# those the page of realm who is owed (Pg.bring)
		who:	ref Realm;
	Pics =>	# images to fetch (askpics)
		who:	ref Realm;
		urls:	list of string;
	Quit =>
	}
};

# The realms, a list replaced whole on each change, so that it is read
# with no lock (a reference's assignment is whole).  The lock is the
# writers': a realm's own process takes it to drop itself as it ends,
# and could be killed holding it (lockrealms takes it back).
realms: list of ref Realm;
realmlk: chan of int;
realmlkpid := 0;
realmids := 0;
realmtag: string;

lockrealms()
{
	me := sys->pctl(0, nil);	# (before the lock, as lock's)
	zero := 0;
	for(;;) {
		alt {
		realmlk <-= 1 =>
			realmlkpid = me;
			return;
		<-locktick =>
			;
		}
		h := realmlkpid;
		if(h == 0 && ++zero >= Unheld) {
			zero = 0;
			stlk <-= 1;
			if(realmlkpid == 0)
				alt {
				<-realmlk =>
					;
				* =>
					;
				}
			<-stlk;
			continue;
		}
		if(h != 0)
			zero = 0;
		if(h > 0 && !alive(h)) {
			stlk <-= 1;
			if(realmlkpid == h && !alive(h)) {
				alt {
				<-realmlk =>
					realmlkpid = 0;
				* =>
					;
				}
			}
			<-stlk;
		}
	}
}

unlockrealms()
{
	realmlkpid = 0;
	<-realmlk;
}

# whether the page has anything a script engine would run: scripts of
# its own, or a frame that may (its page's origin's, whose scripts its
# page's engine runs: frames.b's "runs")
hasscripts(d: ref Doc): int
{
	framed := page->setting("framescripts") == "same";
	for(n := 1; n < d.n; n++) {
		nd := d.nodes[n];
		if(nd.kind != Dom->Element)
			continue;
		if(nd.tag == Dom->Tscript && nd.ns == Dom->HTML || nd.name == "script" && nd.ns == Dom->SVG)
			return 1;
		if(framed && nd.tag == Dom->Tiframe && nd.ns == Dom->HTML && (contains(lower(d.attr(n, "srcdoc")), "<script") ||
		    d.attr(n, "src") != "" && page->mayread(d.url, resolve(d.url, d.attr(n, "src")))))
			return 1;
		for(l := nd.attrs; l != nil; l = tl l)
			if(len (hd l).t0 > 2 && (hd l).t0[0:2] == "on")
				return 1;
	}
	return 0;
}

newrealm(s: ref Session, g: int, pg: ref Pg): ref Realm
{
	r := ref Realm(++realmids, s, g, pg, chan of ref Event, chan[16] of ref Req, 0, 0, 0, pg.doc.gen, pg.doc.gen, nil, 0, 0, nil,
		chan of ref Lay, 0, nil, 0, nil, nil, nil, nil, chan[1] of int, 0, nil, nil, 0, 0, chan[1] of int, pg.doc.gen, 0, 0, Point(0, 0), 0, 0);
	pg.timed = 1;	# (lib/js/animate.js)
	if(pg.starts() || pg.animated) {
		# styled again, for its animations to be the realm's to keep
		pg.computed = nil;
		r.styled = r.laidout = -1;
	}
	return r;
}

# ---- workers ----
#
# A page's worker is a realm too: an engine of its own with a name space
# of the page's origin, a document with nothing in it, and no lock, for
# it touches nothing of the page.  What it says to the realm that made
# it, and is told, are Event.Messages, which mailer keeps for a realm
# until it is free to take them: neither waits for the other.

Maxworkers: con 64;	# a page's

hworker(id: int, op: string, n: int, s: string): int
{
	r := realmbyid(id);
	if(r == nil)
		return 0;
	case op {
	"new" =>
		# by a process of the browser's, in its name space
		(nil, a, nil, nil) := hcanvas(id, "worker", array[] of {real id}, s, nil);
		if(len a > 0)
			return int a[0];
		return 0;
	"post" =>
		w := r.parent;
		from := id;
		if(n != 0) {
			w = realmbyid(n);
			if(w != nil && w.parent != r)
				w = nil;
			from = 0;
		}
		if(w == nil)
			return 0;
		lockrealms();
		ok := w.mail != nil && realmbyid(w.id) == w;
		if(ok)
			w.mail <-= ref Event.Message(from, s);	# (mailer takes it at once)
		unlockrealms();
		return ok;
	"end" =>
		w := realmbyid(n);
		if(w != nil && w.parent == r)
			hcanvas(id, "endworker", array[] of {real n}, nil, nil);
	}
	return 0;
}

# a worker for the script at url, which must be of the origin of the realm r
newworker(r: ref Realm, url: string): int
{
	if(!prefix(url, "data:") && page->mayread(r.pg.url, url) == 0)
		return 0;
	k := 0;
	for(l := realms; l != nil; l = tl l)
		if((hd l).parent != nil && (hd l).top == r.top)
			k++;
	if(k >= Maxworkers) {
		toconsole(r.top.pg, sys->sprint("a page may have %d workers: another was refused", Maxworkers));
		return 0;
	}
	pg := ref *r.top.pg;
	pg.doc = hparse(r.id, "", 1);
	pg.url = url;
	pg.styles = Styles.new();
	pg.computed = nil;
	pg.root = nil;
	pg.pics = nil;
	pg.sheetlist = nil;
	pg.state = nil;
	pg.cqs = nil;
	pg.fonts = 0;
	pg.fontkeys = nil;
	pg.exts = nil;
	pg.bitmaps = nil;
	w := newrealm(r.s, r.g, pg);
	w.canvases = r.canvases;
	w.parent = r;
	w.top = r.top;
	w.laygone = 1;
	w.mail = chan of ref Event;
	spawn mailer(w);
	spawn workerwait(w);
	lockrealms();
	if(r.mail == nil) {
		r.mail = chan of ref Event;
		spawn mailer(r);
	}
	realms = w :: realms;
	unlockrealms();
	pidc := chan[1] of int;
	spawn restricted(w, pidc);
	if(<-pidc <= 0) {
		w.pid = -1;
		toconsole(r.top.pg, "a worker was not started: no memory for it");
		dropealm(w);
		return 0;
	}
	return w.id;
}

mailer(r: ref Realm)
{
	mail := r.mail;
	first, last: list of ref Event;	# in order, and the rest last first
	for(;;) {
		if(first == nil) {
			for(; last != nil; last = tl last)
				first = hd last :: first;
		}
		if(first == nil) {
			if((e := <-mail) == nil)
				return;
			first = e :: nil;
			continue;
		}
		alt {
		e := <-mail =>
			if(e == nil)
				return;
			last = e :: last;
		r.events <-= hd first =>
			first = tl first;
		}
	}
}

endworker(w: ref Realm)
{
	w.ended = 1;	# (as endrealm)
	alt {
	w.events <-= ref Event.Quit =>
		;
	* =>
		if(w.pid > 0)
			killgrp(w.pid);
	}
	dropealm(w);	# (and workerwait goes on)
}

# the workers of r's, and theirs
endworkers(r: ref Realm)
{
	for(l := realms; l != nil; l = tl l)
		if((hd l).parent != nil && ((hd l).parent == r || (hd l).top == r))
			endworker(hd l);
}

# what is left of a worker once it has ended, or been: one that ended
# itself runs in its own name space, and cannot clear up after itself
workerwait(w: ref Realm)
{
	<-w.done;
	dropealm(w);	# (one that ended itself has only said so: realmrun)
	endworkers(w);
	reap(w);
	w.pg.close();
}

# whether a policy of d's puts it in a sandbox that lets it run no
# scripts, or have no origin: there is no page here of an origin of its
# own, so that one has none run either
shutin(d: ref Doc): int
{
	(nil, l) := sys->tokenize(d.attr(1, "\u0000csp"), ",;");
	for(; l != nil; l = tl l) {
		(nil, w) := sys->tokenize(lower(hd l), " \t\r\n");
		if(w == nil || hd w != "sandbox")
			continue;
		has := 0;
		for(w = tl w; w != nil; w = tl w)
			case hd w {
			"allow-scripts" =>	has |= 1;
			"allow-same-origin" =>	has |= 2;
			}
		if(has != 3)
			return 1;
	}
	return 0;
}

startrealm(s: ref Session, g: int, pg: ref Pg)
{
	if(page->setting("scripts") != "on" || s.parent != nil && (page->setting("framescripts") != "on" || !sandboxlets(s, "allow-scripts")) || shutin(pg.doc))
		return;
	if(!hasscripts(pg.doc)) {
		event(s, "loaded " + pg.url);	# (nothing is to say so later)
		return;
	}
	lockrealms();
	r := newrealm(s, g, pg);
	r.canvases = chan of ref Canvasreq;
	r.top = r;
	pg.later = 1;
	realms = r :: realms;
	unlockrealms();
	# The page may have been left since it was shown.  Whoever left it
	# says so (gen) and then ends the realm there is: in the list first
	# and asked after second, this one is ended by one or the other.  It
	# was neither, and ran on with its page closed: its scripts, its
	# layouts and all they made, for as long as emu did.
	if(g != s.gen) {
		r.laygone = 1;	# (it has no layouter to tell)
		dropealm(r);
		return;
	}
	pidc := chan[1] of int;	# (the loader may be killed waiting for it)
	charonbreak = envint("/env/charonbreak");	# here: the realm allocates nothing outside its handler
	spawn realmhelper(r);
	spawn restricted(r, pidc);
	pid := <-pidc;
	if(pid <= 0) {
		r.pid = -1;
		toconsole(pg, "the page's scripts were not started: no memory for them");
		dropealm(r);
		return;
	}
	spawn watchdog(r);
}

# The realm runs restricted (prog(3)): its allocations are refused past
# seven eighths of a pool, and the browser's, a window manager's and a
# shell's are not.  A script that doubled an array filled the heap
# between two looks of the watchdog, and every process's allocation was
# refused.  A process marks only what it spawns after, so the realm is
# spawned by one that has marked itself, and goes.
restricted(r: ref Realm, pidc: chan of int)
{
	markrestricted();
	# what it spawns is restricted, and can be refused: a realm that
	# did not start, or a layouter that is not there, is said so here,
	# or the browser waited for the one's pid, or the other's answer,
	# for ever (page-fuzz 902248)
	if(r.parent == nil) {	# (a worker has no page to lay out, and its canvases are its page's)
		{
			spawn layouter(r);
		} exception {
		"*" =>
			r.laygone = 1;	# no one to tell
		}
		{
			spawn canvaser(r);
		} exception {
		"*" =>
			pidc <-= 0;	# (a script's canvas would wait for it for ever)
			return;
		}
	}
	{
		spawn realmrun(r, pidc);
	} exception {
	"*" =>
		pidc <-= 0;
	}
}

# The page's scripts make its document, and what they make is laid out
# by whoever asks next: a paint, a resize, a zoom, the realm itself.
# Those are the browser's processes and a window's, not restricted, so
# a document the scripts made too large to lay out was laid out in the
# eighth of the heap left to everything else, and took it (a table
# cloned into itself, zoomed: Style refused 18MB; then Dom 56 bytes,
# the heap full: page-fuzz 355145, 362021).  So a page with a realm
# is styled and laid out here, restricted as the realm is, by the
# caller's request: the caller holds the session's lock and waits, and
# a refusal is an exception here, answered as one.
layouter(r: ref Realm)
{
	for(;;) {
		q := <-r.lay;
		if(q == nil)
			return;
		err: string;
		{
			case q.op {
			Lupdate =>
				q.pg.update();
			Lrestyle =>
				q.pg.restyle();
			Lrelayout =>
				q.pg.relayout(q.w, q.h);
			}
		} exception e {
		"*" =>
			err = e;
			if(err == nil)
				err = "exception";
		}
		q.reply <-= err;
	}
}

# pg's op done by its realm's layouter if it has one (the lock held),
# else here; raises what it raised, but for a refusal of memory to the
# layouter, which leaves the page as it was
dolay(s: ref Session, pg: ref Pg, op, w, h: int)
{
	r := realmof(s);
	if(r == nil && s.parent != nil && (r = realmof(topof(s))) != nil && r.s.pg == r.pg && !r.laygone)
		;	# (a frame's: its page's layouter, in the browser's name space)
	else if(r != nil && r.pg != pg)
		r = nil;
	if(r != nil && !r.laygone) {
		# the answer is kept for its asker: one killed asking (its
		# realm ended) is answered all the same, and the layouter goes
		# on (it waited for good to answer no one, and the realm's end
		# waited for it holding the session's lock)
		q := ref Lay(op, pg, w, h, chan[1] of string);
		r.lay <-= q;
		layerr(s, pg, <-q.reply);
		return;
	}
	# No realm, or its layouter gone with it: still restricted.  The
	# watchdog ends a realm whose scripts filled seven eighths of the
	# heap, and the document they made stays the page's: laid out next
	# by the caller, the browser's own process, it took the last eighth
	# and the browser was refused (page-fuzz 851346)
	reply := chan[1] of string;
	spawn laymarked(pg, op, w, h, reply);
	layerr(s, pg, <-reply);
}

# a layout's error: none, a refusal of memory (the page stays as it
# was laid out, and says why), or raised again
layerr(s: ref Session, pg: ref Pg, err: string)
{
	if(err == nil)
		return;
	if(len err >= 13 && err[0:13] == "out of memory") {
		toconsole(pg, "the page could not be laid out again: " + err);
		fault(s, "laying out", err);
		return;
	}
	raise err;
}

# pg's op in a process restricted as a realm is (restricted, above)
laymarked(pg: ref Pg, op, w, h: int, reply: chan of string)
{
	markrestricted();
	{
		spawn layone(pg, op, w, h, reply);
	} exception {
	"*" =>
		reply <-= "out of memory: no process to lay the page out";
	}
}

layone(pg: ref Pg, op, w, h: int, reply: chan of string)
{
	err: string;
	{
		case op {
		Lupdate =>
			pg.update();
		Lrestyle =>
			pg.restyle();
		Lrelayout =>
			pg.relayout(w, h);
		Lframes =>
			pg.frames();
		}
	} exception e {
	"*" =>
		err = e;
		if(err == nil)
			err = "exception";
	}
	reply <-= err;
}

# the layouter told to go once the realm has: under the session's lock,
# so no one is asking it then or after
layoutergo(r: ref Realm)
{
	lock(r.s);
	if(!r.laygone) {
		r.laygone = 1;
		r.lay <-= nil;
	}
	unlock(r.s);
}

# A task that runs too long (a script in an endless loop) holds the
# session's lock, and nothing else can draw the page: the realm is
# killed and the page stays as it was.
Maxtask: con 30000;

watchdog(r: ref Realm)
{
	for(;;) {
		sys->sleep(1000);
		if(realmbyid(r.id) == nil)
			return;
		# The realm runs restricted, and a refusal where no handler
		# is round it (its first allocations, its last) broke it
		# before it let the session go: the session asked it of each
		# click and event, two seconds a time, and the page's timers
		# waited on it in their thousands (page-fuzz 902248).
		if(realmgone(r.pid)) {
			if(r.ended)
				return;	# told to go, its page left (endrealm, which drops it)
			toconsole(r.pg, "the page's scripts stopped: no memory for them");
			dropealm(r);
			return;
		}
		most := Maxtask;
		if(maxtask > 0)
			most = maxtask;
		if(r.locked && sys->millisec() - r.since > most) {
			toconsole(r.pg, sys->sprint("a script ran for %d seconds and was stopped", most / 1000));
			endrealm(r.s);
			return;
		}
		# The heap is the whole emulator's: a page's script that
		# fills it (a node cloned into itself, doubling) left every
		# process unable to allocate, the browser's and the window
		# manager's with them, and emu answered nothing.  Its scripts
		# are stopped with an eighth still free.
		(cur, max) := (heapcur, heapmax);
		if(max > big 0 && cur > max - max/big 8) {
			toconsole(r.pg, sys->sprint("a script used %bd of %bd MB of memory and was stopped", cur>>20, max>>20));
			endrealm(r.s);
			return;
		}
	}
}

# a file of prog(3)'s: a program that has given up its devices (Charon
# before its first page: charon.b's nodevices) still has /prog, and
# cannot attach #p.  The marks below asked #p alone, so in the browser
# itself nothing was restricted.
progfile(pid: int, name: string, mode: int): ref Sys->FD
{
	if((fd := sys->open(sys->sprint("/prog/%d/%s", pid, name), mode)) != nil)
		return fd;
	return sys->open(sys->sprint("#p/%d/%s", pid, name), mode);
}

# what this process spawns from here on is refused memory past seven
# eighths of a pool (prog(3))
markrestricted()
{
	if((fd := progfile(sys->pctl(0, nil), "ctl", Sys->OWRITE)) != nil)
		sys->fprint(fd, "restricted");
}

# whether a realm's process has gone, or broken
realmgone(pid: int): int
{
	fd := progfile(pid, "status", Sys->OREAD);
	if(fd == nil)
		return progfile(sys->pctl(0, nil), "status", Sys->OREAD) != nil;
	buf := array[256] of byte;
	n := sys->read(fd, buf, len buf);
	return n > 0 && contains(string buf[0:n], "broken");
}

# The heap pool's size and limit, as memwatch last read them; it alone
# reads /dev/memory.  A file opened is a number in its opener's group of
# descriptors, and a page's watchdog is in the group of whoever opened
# the page (charonfs's server has its own): it read there each second
# what had the number of the browser's /dev/memory, so it never saw the
# heap, and took 2K from the middle of a picture on its way through a pipe.
heapcur, heapmax: big;

charonbreak := 0;	# /env/charonbreak, as the last realm started

# the engine's start-up scripts compiled, by the first page's realm for the rest
jsshared: ref Js->Shared;

realmrun(r: ref Realm, pidc: chan of int)
{
	# a group of its own before it is known: endrealm kills r.pid's
	# group, and until the engine confined the realm (its own new
	# group, in confine) that was the browser's.  A page left while its
	# engine was still loading killed the session's other processes,
	# a window's among them, every one but the one leaving.
	#
	# The realm is in the list already, and can be ended: its pid is
	# set here, before it is told and before it has an engine, and then
	# it is asked whether it was.  Set by the starter once told, a page
	# left in between had its realm ended with no pid: nothing was
	# killed, reap found no process 0, and shut down the engine the
	# realm went on running -- array bounds error, dereference of nil,
	# zero divide, wherever it was (page-fuzz 2500656).
	sys->pctl(Sys->NEWPGRP, nil);
	r.pid = sys->pctl(0, nil);
	pidc <-= r.pid;
	if(r.ended)
		return;
	# nothing allocated before the pid is told and the handler is
	# round it: the realm is restricted, and a refusal there broke it
	# with its starter waiting for the pid (page-fuzz 902248)
	err: string;
	# for finding what raises (tools/page-fuzz): no handler, so that
	# the process breaks where it raised, its stack whole; but for want
	# of memory, which a restricted realm is refused by design
	# (the handlers allocate nothing: a refusal in one broke the realm)
	raised := "";
	if(charonbreak) {
		{
			err = runjs(r);
		} exception e {
		"out of memory*" =>
			err = e;
			raised = "internal error: ";
		}
	} else {
		{
			err = runjs(r);
		} exception e {
		"*" =>
			err = e;
			raised = "internal error: ";
		}
	}
	r.err = err;
	if(err != nil) {
		{
			sys->fprint(sys->fildes(2), "charon: scripts: %s: %s%s\n", r.pg.url, raised, err);
		} exception {
		"*" =>
			;	# refused too; the watchdog says so
		}
	}
	if(r.parent != nil) {
		# a worker's is workerwait
		alt {
		r.done <-= 1 =>
			;
		* =>
			;
		}
		return;
	}
	# let go by its helper, which is not restricted: dropealm here,
	# refused holding the realms' lock, would leave it held for good,
	# and did break the realm (page-fuzz 902248).  A nil allocates
	# nothing; if the helper's queue is full the watchdog lets it go.
	alt {
	r.reqs <-= nil =>
		;
	* =>
		;
	}
}

runjs(r: ref Realm): string
{
	pjs := load Js Js->PATH;
	if(pjs == nil)
		return sys->sprint("cannot load %s: %r", Js->PATH);
	r.js = pjs;
	h := ref Js->Host(r.id, envint("/env/jsstress"), envint("/env/jsprofile"), r.pg.doc, r.pg.url, r.events, grants(r.pg.url), realmtree(r.pid),
		hlock, hunlock, hchanged, hbox, hcomputed, hmedia, hmatch, hselect, hparse, hlive,
		hviewport, helscroll, hnavigate, hscroll, hconsole, hloaded, hfocus, himage, htextrects, hnodeat, hrects, hbbox, hcanvas,
		hworker, r.parent != nil, jsshared, hmaysend, hhistory, hidna, hframe, hfragment);
	return pjs->page(h);
}

# The emulator's heap is one pool, every program's.  A page's scripts
# that fill it leave none for the page's pictures, the window, or
# anything else running (bbc.com/news, some loads: 1 GB in ten seconds,
# then no images, and Tk's own process killed).  The engine cannot see
# the pool (a realm has no devices), so it is watched here, and realms
# are told how full it is (Shared.lowmem): tight with less than a third
# free, when they collect sooner; nearly full with less than a fifth,
# when the one that holds a great deal collects and, if that was not
# enough, ends (jsval.b's lowmemcheck); and with less than a twelfth,
# when it ends at once.  Nearly full, the code kept of the session's
# scripts for its later pages is let go too (180 MB after one news
# site's page): the pages shown keep theirs, the next compiles its own.
Memevery: con 100;	# ms
Memtight: con 3;
Memreserve: con 5;
Memfloor: con 48*1024*1024;
Memlast: con 12;
Memlastfloor: con 16*1024*1024;

memwatch(fd: ref Sys->FD, sh: ref Js->Shared)
{
	buf := array[2048] of byte;
	for(;;) {
		# (a third of a heap of 256 MB can go in 100 ms)
		if(sh.lowmem > 0)
			sys->sleep(Memevery / 5);
		else
			sys->sleep(Memevery);
		n := sys->pread(fd, buf, len buf, big 0);
		if(n <= 0)
			continue;
		(nil, lines) := sys->tokenize(string buf[0:n], "\n");
		for(; lines != nil; lines = tl lines) {
			(nf, f) := sys->tokenize(hd lines, " \t");
			if(nf < 8 || hd tl tl tl tl tl tl tl f != "heap")
				continue;
			cur := big hd f;
			max := big hd tl f;
			if(max <= big 0)
				continue;
			(heapcur, heapmax) = (cur, max);
			free := max - cur;
			reserve := max / big Memreserve;
			if(reserve < big Memfloor)
				reserve = big Memfloor;
			last := max / big Memlast;
			if(last < big Memlastfloor)
				last = big Memlastfloor;
			lm := 0;
			if(free < last)
				lm = 3;
			else if(free < reserve)
				lm = 2;
			else if(free < max / big Memtight)
				lm = 1;
			if(lm >= 2 && sh.lowmem < 2)
				sh.pages = nil;
			sh.memfree = free;
			sh.lowmem = lm;
		}
	}
}

# for testing the engine: /env/jsstress, its collector runs every n
# allocations; /env/jsprofile, where the time goes, sampled every n ms
envint(path: string): int
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return 0;
	buf := array[16] of byte;
	n := sys->read(fd, buf, len buf);
	if(n <= 0)
		return 0;
	return int string buf[0:n];
}

# The origin's storage (localStorage): a directory of the user's of its
# own, made when first wanted, which only that origin's realms are given
Storeroot: con "lib/charon/store";

storedir(url: string): string
{
	o := originname(url);
	if(o == nil)
		return nil;
	fd := sys->open("/dev/user", Sys->OREAD);
	if(fd == nil)
		return nil;
	buf := array[64] of byte;
	n := sys->read(fd, buf, len buf);
	if(n <= 0)
		return nil;
	d := "/usr/" + string buf[0:n] + "/" + Storeroot + "/" + o;
	(ok, nil) := sys->stat(d);
	if(ok < 0 && mkdirp(d) < 0)
		return nil;
	return d;
}

# an origin as a file name: scheme_host_port, nothing a path can misuse
originname(url: string): string
{
	sch := lower(scheme(url));
	if(sch == "file")
		return "file";
	if(sch != "http" && sch != "https")
		return nil;
	rest := url[len sch + 1:];
	if(!prefix(rest, "//"))
		return nil;
	rest = rest[2:];
	for(i := 0; i < len rest && rest[i] != '/' && rest[i] != '?' && rest[i] != '#'; i++)
		;
	auth := lower(rest[0:i]);
	for(j := len auth - 1; j >= 0 && auth[j] != '@'; j--)
		;
	auth = auth[j+1:];
	port := "80";
	if(sch == "https")
		port = "443";
	for(k := len auth - 1; k >= 0 && auth[k] >= '0' && auth[k] <= '9'; k--)
		;
	if(k >= 0 && k < len auth - 1 && auth[k] == ':') {
		port = auth[k+1:];
		auth = auth[0:k];
	}
	name := sch + "_";
	for(k = 0; k < len auth; k++) {
		c := auth[k];
		if(c >= 'a' && c <= 'z' || c >= '0' && c <= '9' || c == '-' || c == '.')
			name[len name] = c;
		else
			name[len name] = '_';
	}
	if(name == sch + "_" || prefix(name[len sch + 1:], "."))
		return nil;
	return name + "_" + port;
}

mkdirp(d: string): int
{
	(ok, nil) := sys->stat(d);
	if(ok >= 0)
		return 0;
	for(i := len d - 1; i > 0 && d[i] != '/'; i--)
		;
	if(i > 0 && mkdirp(d[0:i]) < 0)
		return -1;
	fd := sys->create(d, Sys->OREAD, Sys->DMDIR|8r700);
	if(fd == nil)
		return -1;
	return 0;
}

# what a page's realm may reach: the network, and a file: page's directory
grants(url: string): list of (string, string, int)
{
	g: list of (string, string, int);
	(ok, nil) := sys->stat(Page->WEBFS);
	if(ok >= 0)
		g = (Page->WEBFS, Page->WEBFS, 1) :: g;
	# to read: the scripts' own library, and what a layout reads, which
	# a script asking for a width has made in its name space (a face
	# that cannot be read there is stood in for from then on)
	for(l := "/lib/js" :: "/fonts" :: "/lib/web" :: "/lib/bidi" :: nil; l != nil; l = tl l) {
		(ok, nil) = sys->stat(hd l);
		if(ok >= 0)
			g = (hd l, hd l, 0) :: g;
	}
	if((sd := storedir(url)) != nil)
		g = ("/mnt/store", sd, 1) :: g;
	if(lower(scheme(url)) == "file") {
		p := url[5:];
		if(prefix(p, "//")) {
			for(i := 2; i < len p && p[i] != '/'; i++)
				;
			p = p[i:];
		}
		for(i := len p - 1; i > 0 && p[i] != '/'; i--)
			;
		if(i > 0) {
			dir := p[0:i];
			(ok, nil) = sys->stat(dir);
			if(ok >= 0 && dir != "/")
				g = (dir, dir, 0) :: g;
		}
	}
	return g;
}

dropealm(r: ref Realm)
{
	lockrealms();
	l: list of ref Realm;
	for(m := realms; m != nil; m = tl m)
		if(hd m != r)
			l = hd m :: l;
	here := len l != len realms;
	realms = l;
	if(here && r.mail != nil)
		r.mail <-= nil;
	unlockrealms();
	if(r.parent != nil) {
		if(here)
			r.done <-= 1;
		return;
	}
	(r.pg.later, r.pg.owed, r.pg.coming) = (0, nil, nil);	# (nobody is left to bring them)
	alt {
	r.reqs <-= ref Req.Quit =>
		;
	* =>
		;
	}
	if(r.pid > 0)
		sys->remove(realmtree(r.pid));
	spawn layoutergo(r);
}

realmof(s: ref Session): ref Realm
{
	for(l := realms; l != nil; l = tl l)
		if((hd l).s == s && (hd l).parent == nil)
			return hd l;
	return nil;
}

realmbyid(id: int): ref Realm
{
	for(l := realms; l != nil; l = tl l)
		if((hd l).id == id)
			return hd l;
	for(l = standins; l != nil; l = tl l)
		if((hd l).id == id)
			return hd l;
	return nil;
}

# the page's realm ended: told to quit if it is waiting, killed if not
endrealm(s: ref Session)
{
	r := realmof(s);
	if(r == nil)
		return;
	r.ended = 1;	# (before its pid is looked at: realmrun sets the one, then asks after the other)
	if(r.live)
		html->stop(r.live);
	alt {
	r.events <-= ref Event.Quit =>
		;
	* =>
		# if it holds the session's lock, or takes it before it
		# goes, the next to want it takes it back (lock)
		if(r.pid > 0)
			killgrp(r.pid);
	}
	spawn reap(r);
	dropealm(r);
	endworkers(r);
}

# A realm that quits leaves what it started: the sleepers of its timers,
# its fetches.  They run in its engine, and while one lives so does the
# engine and every value the page's scripts made (a sleeper waits
# forever to tell a realm that is gone: ten visits to bbc.com, 600 MB).
# Its group goes once it has, through any of them still there.
#
# The reaper is a group of its own: it outlives the session's.  Charon
# closes its session and exits at once, the exit a killgrp of its own
# group, which was the reaper's: the realm quit, but its sleepers, each
# stuck telling it of a timer, were never killed, and held the page's
# heap (130 MB of bbc.com's) for as long as emu ran.
#
# A realm that was killed, there or here (its page left while a task of
# its scripts ran, which is most pages left while they load), ran none
# of its engine's shutdown, and an engine holds itself: its tables of
# its own functions refer to the module, the module to them.  Nothing
# but the collector frees that, three times round the whole heap, and
# until then everything the page's scripts made stays: pages clicked
# through one after another, each left busy, filled 1 GB with engines
# nothing ran.  Once its processes are gone its engine is shut down
# from here, which lets go all it made at once.
reap(r: ref Realm)
{
	sys->pctl(Sys->NEWPGRP, nil);
	# one still starting has no pid yet, and goes when it has
	for(i := 0; i < 50 && (r.pid == 0 || r.pid > 0 && alive(r.pid)); i++)
		sys->sleep(100);
	g := r.pid;
	if(g <= 0)
		return;	# never started: it has no engine
	if(alive(g))
		killgrp(g);
	else {
		m := ingroup(g);
		if(m > 0)
			killgrp(m);
	}
	rmtree(realmtree(g));
	# Whatever was left of it was killed just now, and a killed process
	# runs no more of the engine: it is gone, or it is in a system call
	# (a fetch waiting on the network, for as long as that takes) and
	# goes when that returns.  So the engine is not waited for.
	js := r.js;
	r.js = nil;
	if(js != nil) {
		{
			js->shutdown();
		} exception {
		"*" =>
			;
		}
	}
}

# a process in group g, or 0
ingroup(g: int): int
{
	fd := sys->open("/prog", Sys->OREAD);
	if(fd == nil)
		return 0;
	for(;;) {
		(n, d) := sys->dirread(fd);
		if(n <= 0)
			return 0;
		for(i := 0; i < n; i++) {
			sf := sys->open("/prog/" + d[i].name + "/status", Sys->OREAD);
			if(sf == nil)
				continue;
			b := array[128] of byte;
			k := sys->read(sf, b, len b);
			if(k <= 0)
				continue;
			(nf, f) := sys->tokenize(string b[0:k], " \t");
			if(nf >= 2 && int hd tl f == g && int d[i].name != g)
				return int d[i].name;
		}
	}
}

killgrp(pid: int)
{
	fd := sys->open(sys->sprint("/prog/%d/ctl", pid), Sys->OWRITE);
	if(fd != nil)
		sys->fprint(fd, "killgrp");
}

# The empty tree a realm's namespace is made in (its mount points).
# /tmp may be the host's, and two emulators of one root have processes
# of the same numbers: named by the number alone, a realm that ended in
# one took away the tree a realm in the other was being made in, whose
# page then had no scripts ("confine: ... does not exist").
realmtree(pid: int): string
{
	return sys->sprint("/tmp/.js/%d.%s", pid, realmtag);
}

# this browser's part of the name
mktag(): string
{
	b := array[8] of byte;
	fd := sys->open("/dev/notquiterandom", Sys->OREAD);
	if(fd == nil || sys->read(fd, b, len b) != len b)
		return sys->sprint("t%ud", sys->millisec());
	s := "";
	for(i := 0; i < len b; i++)
		s += sys->sprint("%.2x", int b[i]);
	return s;
}

rmtree(path: string)
{
	# whole if it can go so: a link on the host does, and not what it leads to
	if(sys->remove(path) >= 0)
		return;
	(ok, d) := sys->stat(path);
	if(ok < 0)
		return;
	if(d.mode & Sys->DMDIR) {
		names: list of string;	# all, then remove: a directory changed as it is read skips some
		fd := sys->open(path, Sys->OREAD);
		if(fd != nil)
			for(;;) {
				(n, dirs) := sys->dirread(fd);
				if(n <= 0)
					break;
				for(i := 0; i < n; i++)
					names = dirs[i].name :: names;
			}
		fd = nil;
		for(; names != nil; names = tl names)
			rmtree(path + "/" + hd names);
	}
	sys->remove(path);
}

# an event to the page's realm, and whether a handler prevented its default
askfor(s: ref Session, e: ref Event, reply: chan of int)
{
	ask(s, e, reply);
}

ask(s: ref Session, e: ref Event, reply: chan of int): int
{
	r := hears(s);
	if(r == nil)
		return 0;
	if(!r.begun)
		awaitrealm(r.s, r.g);	# (it is told once it can be, not passed over)
	e = framedto(r, s, e);
	t := chan of int;
	spawn timeout(t, 2000);
	alt {
	r.events <-= e =>
		;
	<-t =>
		return 0;
	}
	alt {
	v := <-reply =>
		return v;
	<-t =>
		return 0;
	}
}

timeout(c: chan of int, ms: int)
{
	sys->sleep(ms);
	alt {
	c <-= 1 =>
		;
	* =>
		;
	}
}

# runs in this process's namespace on the realm's behalf
Stopped: con "the page's scripts were";

realmhelper(r: ref Realm)
{
	s := r.s;
	for(;;) {
		q := <-r.reqs;
		if(q == nil) {	# the realm has ended (realmrun)
			# said here: refused memory, it was refused what
			# saying so took, and the scripts stopped in silence
			said := 0;
			for(l := r.pg.console; l != nil; l = tl l)
				if(prefix(hd l, Stopped))
					said = 1;
			if(r.err != nil && !said)
				toconsole(r.pg, Stopped + " stopped: " + r.err);
			dropealm(r);
			return;
		}
		pick rq := q {
		Quit =>
			# what the realm started (its timers' sleepers, its
			# fetches) goes with it, however it ended: a realm that
			# ended itself (out of memory) is not endrealm's to reap,
			# and while one of them lives so does all it made
			spawn reap(r);
			endworkers(r);
			r.canvases <-= nil;
			return;
		Changed =>
			# laid out now rather than at the next paint, so images
			# its scripts asked for (an img's src set) are sent for
			if(r.imaging && trylock(s, 100)) {
				if(r.pg == s.pg)
					laidout(r);
				unlock(s);
			}
			event(s, "update");
			if(r.pg == s.pg) {
				syncframes(s);
				if(r.pg.stills != nil && s.status == "done")
					spawn laymarked(r.pg, Lframes, 0, 0, chan[1] of string);
			}
		Frame =>
			# sent where its page's scripts say, by that page
			if(r.pg == s.pg && (f := frameof(s, rq.node)) != nil && page->mayload(s.url, rq.url)) {
				f.lazy = 0;
				if(rq.ctype == nil) {
					f.blank = 0;
					navto(f.s, rq.url, "GET", nil, nil, Hnew);
				} else if(topof(s).gate)
					toconsole(r.pg, "a script's post is not sent: a gated session posts only a form the user approved");
				else {
					f.blank = 0;
					navto(f.s, rq.url, "POST", rq.ctype, rq.body, Hnew);
				}
			}
		Sheets =>
			spawn bringsheets(rq.who, rq.who.pg);
		Pics =>
			spawn latepics(rq.who.s, rq.who.g, rq.who.pg, rq.urls);
		Loaded =>
			event(s, "loaded " + r.pg.url);
		Navigate =>
			hist := Hnew;
			if(rq.replace)
				hist = Hnone;
			e: string;
			# It is this realm's page that asks, and its address
			# the request is judged by.  It was the session's
			# (navigate): a request still queued when the user
			# took the session to a file: page was then a file:
			# page's, and a network page's script opened a file.
			if(r.pg != s.pg)
				e = "the page has been left";
			else if(!page->mayload(r.pg.url, rq.url)) {
				sch := lower(scheme(rq.url));
				if(sch == "")
					sch = "file";
				e = "a page from the network may not open a " + sch + ": address";
			} else if(rq.method == "POST" && topof(s).gate)
				e = "a script's post is not sent: a gated session posts only a form the user approved";
			else if(rq.method == "POST")
				e = navigate(s, rq.url, "POST", rq.ctype, rq.body, hist);
			else
				{
					s.placed = rq.placed;
					e = navigate(s, rq.url, "GET", nil, nil, hist);
					s.placed = 0;
				}
			if(e != nil)
				toconsole(r.pg, "navigation to " + rq.url + " refused: " + e);
		History =>
			if(r.pg != s.pg)
				continue;
			if(rq.op == "go") {
				if(rq.n == 0)
					s.reload();
				else
					s.gohistory(rq.n);
				continue;
			}
			lock(s);
			case rq.op {
			"manual" =>
				s.manual = 1;
			"auto" =>
				s.manual = 0;
			"push" or "replace" =>
				# (an address of the page's own origin, whatever its scripts say)
				u := nobreaks(rq.url);
				if(!mayentry(r.pg.url, u))
					break;
				if(rq.op == "push")
					history(s, s.url, Hnew, 1);
				(s.url, s.state, s.hseq) = (u, rq.state, rq.n);
				if(len s.back > 2*Maxback) {
					l: list of (string, Point, int, string);
					b := s.back;
					for(i := 0; i < Maxback; i++) {
						l = hd b :: l;
						b = tl b;
					}
					s.back = nil;
					for(; l != nil; l = tl l)
						s.back = hd l :: s.back;
				}
			}
			unlock(s);
			if(rq.op == "push" || rq.op == "replace")
				event(s, "url " + s.url);
		Scroll =>
			# where it is now: a script that scrolls twice in a task
			# has moved it on since (its last place was lost to its first)
			lock(s);
			(sx, sy) := (s.scrollx, s.scroll);
			unlock(s);
			lazynear(s, sy);
			event(s, scrollevent(sx, sy));
			tellscroll(s);
		}
	}
}

# the document's title as a script left it
doctitle(d: ref Doc): string
{
	t := d.find(1, Dom->Ttitle);
	if(t == 0)
		return "";
	return squash(labeltext(d, t));
}

# the page laid out again if its document has changed (the lock held)
# the page as laid out again holds what was in view where it was, if it
# is scrolled further by pg.shift
holdview(s: ref Session)
{
	pg := s.pg;
	if(pg == nil || pg.shift == 0 && pg.shiftx == 0)
		return;
	(x, y) := (s.scrollx + pg.shiftx, s.scroll + pg.shift);
	(pg.shift, pg.shiftx) = (0, 0);
	if(x != s.scrollx) {
		(w, nil) := pg.pagewidth();
		if(x > w - s.width)
			x = w - s.width;
		if(x < (lx := pg.pageleft()))
			x = lx;
	}
	if(y > (m := pg.pageheight() - s.height))
		y = m;
	if(y < 0 && y < (ty := pg.pagetop()))
		y = ty;
	if(y == s.scroll && x == s.scrollx)
		return;
	s.scroll = pg.wy = y;
	s.scrollx = pg.wx = x;
	tellall(s, scrollevent(x, y));
	r := realmof(s);
	if(r != nil && !r.scrolling) {
		r.scrolling = 1;
		spawn telling(r, -1);	# (dom.js: told only if it is not where it was last told of)
	}
}

# laid out again: the window stays with what it was snapped to
resnap(r: ref Realm)
{
	s := r.s;
	root := r.pg.root;
	if(root == nil || root.st == nil)
		return;
	(x, y) := (s.scrollx, s.scroll);
	init := 0;
	for(al := r.pg.autos; al != nil; al = tl al)
		if((hd al).t0 == 0) {	# (its scroll-initial-target)
			for(tl0 := r.pg.touched; tl0 != nil && hd tl0 != 0; tl0 = tl tl0)
				;
			if(tl0 == nil) {
				init = 1;
				(nil, x, y) = hd al;
				(w, nil) := r.pg.pagewidth();
				if(x > w - s.width)
					x = w - s.width;
				if(y > (h := r.pg.pageheight()) - s.height)
					y = h - s.height;
				if(x < 0)
					x = 0;
				if(y < 0)
					y = 0;
			}
		}
	if(!init && root.st.snaptype == 0 && layout->snaptargets(r.pg.doc) == nil)
		return;
	if(!init && s.wheelbox.t0 == -1)
		return;	# (being scrolled: settle has it, once it is still, and a change to the page took it back to where it was)
	was := r.pg.touched;
	r.pg.take();
	{
		(x, y) = layout->snapview(root, x, y, 0, 0, s.width, s.height, 1);
	} exception {
	"*" =>
		;
	}
	r.pg.give();
	if(x == s.scrollx && y == s.scroll)
		return;
	(s.scrollx, s.scroll) = (x, y);
	(r.pg.wx, r.pg.wy) = (x, y);
	viewat(r.pg, x, y);
	r.pg.touched = was;
	alt {
	r.reqs <-= ref Req.Scroll(x, y) =>
		;
	* =>
		;
	}
}

laidout(r: ref Realm)
{
	d := r.pg.doc;
	if(d.gen == r.laidout)
		return;
	{
		dolay(r.s, r.pg, Lupdate, 0, 0);
	} exception e {
	"*" =>
		sys->fprint(sys->fildes(2), "charon: laying out after a script: %s\n", e);
	}
	r.laidout = d.gen;
	r.styled = d.gen;
	owing(r);
	if(r.s != nil && r.pg == r.s.pg) {
		holdview(r.s);
		resnap(r);
	}
	if(r.imaging)
		wantpics(r);
}

# images the page's scripts put in after its own were sent for (JSTOR's
# logo, in a header its script makes)
wantpics(r: ref Realm)
{
	us: list of string;
	{
		us = unsent(r.pg, claim(r, r.pg.wanted()));
	} exception e {
	"*" =>
		sys->fprint(sys->fildes(2), "charon: images after a script: %s\n", e);
	}
	if(us != nil) {
		r.s.fetching++;	# (counted from here: load waits for it)
		spawn askpics(r, us);
	}
}

# the images a script put in a frame, asked for as soon as one is asked
# about: nothing else looks at the frame until it is next drawn
framepics(r: ref Realm)
{
	if(standin(r.s) != r)
		return;
	r.imaging = 1;
	r.pg.lazy = 1 + hiddenframe(r.s);
	if(r.pg.doc.gen != r.laidout)
		laidout(r);
	else
		wantpics(r);
}

# whether the frame s is of is in what is display: none
hiddenframe(s: ref Session): int
{
	p := s.parent;
	if(p == nil || (r := realmof(p)) == nil || r.pg == nil)
		return 0;
	styled(r);
	d := r.pg.doc;
	c := r.pg.computed;
	for(n := s.pnode; c != nil && n > 1 && n < len c.st && n < d.n; n = d.nodes[n].parent)
		if(c.st[n] != nil && c.st[n].display == Style->Dnone)
			return 1;
	return 0;
}

# the realm whose helper (realmhelper) does what r, or a stand-in for a
# frame's, asks of the network
helperof(r: ref Realm): ref Realm
{
	s := r.s;
	for(i := 0; i < 2*MAXDEPTH && s != nil; i++) {
		if((h := realmof(s)) != nil)
			return h;
		s = s.parent;
	}
	return nil;
}

# the document's computed styles as it now is (the lock held)
styled(r: ref Realm)
{
	d := r.pg.doc;
	if(d.gen == r.styled || d.gen == r.laidout)
		return;
	if(r.pg.state != nil) {	# (some are by where things are: :target-current)
		laidout(r);
		return;
	}
	{
		dolay(r.s, r.pg, Lrestyle, 0, 0);
	} exception e {
	"*" =>
		sys->fprint(sys->fildes(2), "charon: styling after a script: %s\n", e);
	}
	r.styled = d.gen;
	owing(r);
}

# The Host functions: they run on the realm's thread, in its namespace.

hlock(id: int)
{
	r := realmbyid(id);
	if(r == nil)
		raise "fail:realm gone";
	if(r.parent != nil)
		return;
	lock(r.s);
	r.since = sys->millisec();
	r.locked = 1;
	r.begun = 1;
}

hunlock(id: int)
{
	r := realmbyid(id);
	if(r == nil)
		raise "fail:realm gone";
	if(r.parent != nil)
		return;
	# the page is laid out when it is next painted, or asked about
	# (laidout), not here: a page's scripts change the document in task
	# after task, and each was a layout of the whole (BBC: 28 in ten
	# seconds, 190 ms each)
	if(r.s.pg == r.pg && r.pg.doc.gen != r.titled) {
		r.titled = r.pg.doc.gen;	# (not when laid out: a task may lay it out itself)
		t := doctitle(r.pg.doc);
		if(t != r.pg.title) {
			r.pg.title = t;
			r.s.title = t;
		}
	}
	r.locked = 0;
	unlock(r.s);
}

hchanged(id: int)
{
	r := realmbyid(id);
	if(r == nil)
		return;
	alt {
	r.reqs <-= ref Req.Changed =>
		;
	* =>
		;	# one is waiting already
	}
}

# ---- what scripts see: CSS px, where the page is laid out in device
# pixels (Page->scale) ----

scale(r: real)
{
	page->scale(r);
}

envstr(name: string): string
{
	fd := sys->open("/env/" + name, Sys->OREAD);
	if(fd == nil)
		return nil;
	buf := array[32] of byte;
	n := sys->read(fd, buf, len buf);
	if(n <= 0)
		return nil;
	return string buf[0:n];
}

# device pixels, in CSS px
cssn(n: int): int
{
	return int (real n / page->dpr());
}

isalnum(c: int): int
{
	return c >= '0' && c <= '9' || c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c == '_' || c == '-';
}

# a script focused element n (0: none): :focus and :focus-within match
# otherwise, which the journal of changes does not say; the whole
# document is restyled (focus moves seldom)
# the text sel names, as last laid out, and (show) the page's selection
# A script's offsets into text node n, UTF-16's, as characters of it
wholechars(d: ref Doc, n, from, upto: int): (int, int, int)
{
	if(n <= 0 || n >= d.n || d.nodes[n].kind != Dom->Text)
		return (n, from, upto);
	s := d.nodes[n].text;
	(f, t, u) := (from, upto, 0);
	for(i := 0; i < len s && (u < from || u < upto); i++) {
		if(s[i] > 16rFFFF) {
			if(u < from)
				f--;
			if(u < upto)
				t--;
			u++;
		}
		u++;
	}
	return (n, f, t);
}

htextrects(id: int, sel: string, show: int): array of int
{
	r := realmbyid(id);
	if(r == nil)
		return nil;
	if(prefix(sel, "\u0000at ")) {
		(nil, pl) := sys->tokenize(sel[4:], " ");
		return hnodesat(r, int hd pl, int hd tl pl);
	}
	if(sel != nil && sel[0] == '@') {
		# every highlight there is, "@name node from to ...", the lowest first
		hl: list of (string, array of (int, int, int));
		for((nil, hs) := sys->tokenize(sel, "@"); hs != nil; hs = tl hs) {
			(hn, hl1) := sys->tokenize(hd hs, " ");
			if(hn < 1)
				continue;
			nm := hd hl1;
			hl1 = tl hl1;
			ha := array[(hn - 1) / 3] of (int, int, int);
			for(i := 0; i < len ha; i++) {
				ha[i] = wholechars(r.pg.doc, int hd hl1, int hd tl hl1, int hd tl tl hl1);
				hl1 = tl tl tl hl1;
			}
			hl = ("highlight(" + nm + ")", ha) :: hl;
		}
		r.pg.hls = nil;
		for(; hl != nil; hl = tl hl)
			r.pg.hls = hd hl :: r.pg.hls;
		alt {
		r.reqs <-= ref Req.Changed =>
			;
		* =>
			;
		}
		return nil;
	}
	if(sel != nil && sel[0] == '!') {
		# the caret, "!node offset"
		(nil, cl) := sys->tokenize(sel[1:], " ");
		c := (0, 0);
		if(len cl == 2)
			(c.t0, c.t1, nil) = wholechars(r.pg.doc, int hd cl, int hd tl cl, 0);
		if(c.t0 == r.pg.caret.t0 && c.t1 == r.pg.caret.t1)
			return nil;
		r.pg.caret = c;
		alt {
		r.reqs <-= ref Req.Changed =>
			;
		* =>
			;
		}
		return nil;
	}
	(n, l) := sys->tokenize(sel, " ");
	a := array[n / 3] of (int, int, int);
	for(i := 0; i < len a; i++) {
		a[i] = wholechars(r.pg.doc, int hd l, int hd tl l, int hd tl tl l);
		l = tl tl tl l;
	}
	if(show) {
		if(len a == 0 && r.pg.sel == nil)
			return nil;
		r.pg.sel = a;
		alt {
		r.reqs <-= ref Req.Changed =>
			;
		* =>
			;
		}
		return nil;
	}
	laidout(r);
	v := array[0] of int;
	if(r.pg.root != nil) {
		rl: list of Rect;
		on := 0;
		for(i = 0; i < len a && !on && r.pg.cisautos() & 4; i++)
			on = r.pg.unskip(a[i].t0);
		r.pg.take();
		{
			rl = layout->textrects(r.pg.root, r.pg.doc, a);
		} exception e {
		"*" =>
			r.pg.give();
			if(on)
				r.pg.reskip();
			raise e;
		}
		r.pg.give();
		if(on)
			r.pg.reskip();
		v = array[4 * len rl] of int;
		for(i = 0; rl != nil; rl = tl rl) {
			t := hd rl;
			v[i++] = cssn(t.min.x);
			v[i++] = cssn(t.min.y);
			v[i++] = cssn(t.dx());
			v[i++] = cssn(t.dy());
		}
	}
	return v;
}

# the scroll marker or button of n that is at x, y of the page: which
# it is, "" for none, and the scroller it is for
markerat(pg: ref Pg, n, x, y: int): (string, int)
{
	c := pg.computed;
	if(c == nil || n <= 0 || n >= len c.st || pg.root == nil)
		return ("", 0);
	if((c.scrollmarker == nil || c.scrollmarker[n] == nil) && (c.sbutton == nil || c.sbutton[n] == nil) && (c.colmarker == nil || c.colmarker[n] == nil))
		return ("", 0);
	name := "";
	owner := 0;
	pg.take();
	{
		(nil, b) := layout->boxat(pg.root, Point(x, y));
		m: ref Box;
		for(; b != nil && b.node == n; b = b.parent)
			if(b.pse == 4)
				m = b;
		if(m != nil && c.sbutton != nil && (sb := c.sbutton[n]) != nil)
			for(i := 0; i < len sb && i < len buttonnames; i++)
				if(sb[i] != nil && m.st == sb[i])
					(name, owner) = (buttonnames[i], n);
		if(m != nil && name == "")
			for(g := m.parent; g != nil; g = g.parent)
				if(g.pse == 3) {
					if(c.scrollmarker != nil && c.scrollmarker[n] != nil && !columnmarker(c, m))
						(name, owner) = ("scroll-marker", g.node);
					else if(columnmarker(c, m)) {
						i := 0;
						for(j := 0; j < len m.parent.kids && m.parent.kids[j] != m; j++)
							if(m.parent.kids[j].node == n && columnmarker(c, m.parent.kids[j]))
								i++;
						(name, owner) = ("column-" + string i, g.node);
					}
					break;
				}
	} exception e {
	"*" =>
		pg.give();
		raise e;
	}
	pg.give();
	return (name, owner);
}

buttonnames := array[] of {"scroll-button(block-start)", "scroll-button(inline-start)", "scroll-button(inline-end)", "scroll-button(block-end)"};

markst(pg: ref Pg): ref Style->Psest
{
	if(pg.env.pse == nil)
		pg.env.pse = ref Style->Psest(0, "", 0, "", 0, 0, 0);
	return pg.env.pse;
}

psehover(pg: ref Pg, n: int, name: string): int
{
	if(name == "")
		n = 0;
	if(pg.env.pse == nil && n == 0)
		return 0;
	p := markst(pg);
	if(p.hovern == n && p.hover == name)
		return 0;
	old := p.hovern;
	(p.hovern, p.hover) = (n, name);
	restyled(pg.doc, old);
	restyled(pg.doc, n);
	return 1;
}

restyled(d: ref Doc, n: int)
{
	if(n > 0 && n < d.n)
		dom->statechanged(d, n);
}

columnmarker(c: ref Style->Computed, b: ref Box): int
{
	return c.colmarker != nil && b.node < len c.colmarker && (cm := c.colmarker[b.node]) != nil && (b.st == cm[0] || b.st == cm[1]);
}

# the markers of scroller n's group, in the order of what they are of
markersof(pg: ref Pg, n: int): list of int
{
	r: list of int;
	c := pg.computed;
	if(c == nil || c.scrollmarker == nil)
		return nil;
	for(i := len c.scrollmarker - 1; i > 0; i--)
		if(c.scrollmarker[i] != nil && (b := markerbox(pg, i, "scroll-marker")) != nil) {
			for(g := b.parent; g != nil && g.pse != 3; g = g.parent)
				;
			if(g != nil && g.node == n)
				r = i :: r;
		}
	return r;
}

# whether an ancestor of n has a ::scroll-marker-group
hasmarkers(pg: ref Pg, n: int): int
{
	for(p := pg.doc.nodes[n].parent; p > 0; p = pg.doc.nodes[p].parent)
		if((st := pg.stylefor(p)) != nil && st.smgroup)
			return 1;
	return 0;
}

markerbox(pg: ref Pg, n: int, name: string): ref Box
{
	c := pg.computed;
	want: ref Style->St;
	if(name == "scroll-marker") {	# (its style may be a copy: blockified in its group)
		for(l := layout->boxes(pg.root, n); l != nil; l = tl l)
			if((hd l).pse == 4 && !columnmarker(c, hd l))
				for(g := (hd l).parent; g != nil; g = g.parent)
					if(g.pse == 3)
						return hd l;
		return nil;
	} else if(c.sbutton != nil && n < len c.sbutton && (sb := c.sbutton[n]) != nil)
		for(i := 0; i < len sb && i < len buttonnames; i++)
			if(buttonnames[i] == name)
				want = sb[i];
	if(want == nil)
		return nil;
	for(l := layout->boxes(pg.root, n); l != nil; l = tl l)
		if((hd l).pse == 4 && (hd l).st == want)
			return hd l;
	return nil;
}

# what activating a scroll marker or button does: its scroller scrolled,
# 1; 2 where the page is to be, to x, y; 0 if it does nothing
activate(s: ref Session, pg: ref Pg, b: ref Box): (int, int, int, int, int)
{
	(ok, ax, ay, what, moved) := (0, 0, 0, 0, 0);
	sc: ref Box;
	pg.take();
	{
		tx, ty: int;
		(ok, sc, tx, ty, what) = layout->markeract(pg.root, pg.computed, b, s.scrollx, s.scroll);
		(ax, ay) = (tx, ty);
		if(ok && sc != nil) {
			(ox, oy, nil, nil, nil, nil) := layout->scrollof(sc);
			(dx, dy) := (0, 0);
			if(what == 0)
				(dx, dy) = (tx - ox, ty - oy);
			(ax, ay) = layout->snapto(sc, tx, ty, dx, dy);
			if(ax != ox || ay != oy)
				moved = sc.node;
		}
	} exception e {
	"*" =>
		pg.give();
		raise e;
	}
	pg.give();
	if(ok && sc != nil) {
		keepscroll(pg, layout->scrollkey(sc), ax, ay);
		keeppin(pg, layout->scrollkey(sc), what);
		pg.scrolled();
	} else if(ok) {
		keeppin(pg, 0, what);
		ok = 2;
	}
	return (ok, ax, ay, what, moved);
}

hfocus(id, n: int)
{
	r := realmbyid(id);
	if(r == nil || n >= r.pg.doc.n)
		return;
	d := r.pg.doc;
	if(n < 0) {	# what is pressed, not what has the focus
		n = -1 - n;
		if(n >= r.pg.doc.n || r.pg.env.active == n)
			return;
		r.pg.env.active = n;
	} else {
		if((ps := r.pg.env.pse) != nil && ps.focusn != 0) {
			restyled(r.pg.doc, ps.focusn);
			restyled(r.pg.doc, ps.owner);
			(ps.focusn, ps.focus, ps.owner, ps.ring) = (0, "", 0, 0);
		}
		if((old := r.pg.env.focus) == n)
			return;
		r.pg.env.focus = n;
		# only what the rules say of the two and what they are in:
		# a page that moves the focus about as it changes was
		# styled whole each time (an editing test: half its time)
		(all, l) := style->refocused(d, r.pg.styles, r.pg.env, old, n);
		if(!all) {
			d.gen++;
			for(; l != nil; l = tl l)
				dom->statechanged(d, hd l);
			return;
		}
	}
	d.changed = nil;
	d.kids = nil;
	d.nchanged = -1;
	d.gen++;
}

# Element n's image as the page has it: 0, not here yet; 1, here, with
# its natural size; 2, it failed.  A page's scripts wait for an image's
# load event, or look at its complete and naturalWidth, before they
# show it: BBC lays a grey placeholder over each picture until then,
# and with complete true and a natural width of 0, which is a broken
# image's, left it there.
#
# From the tree as last laid out when the document is as it was then.
# When it has changed since, which while a page's scripts build it is
# nearly always, by the sources the element names: a picture the page
# has for one of them is the element's.  It was "not yet" until the
# next layout, and the answer mattered most just then: components made
# over the server's markup ask complete as they are made, the load
# event having come before there was anything to hear it, and BBC's
# photographs, loaded at two seconds, stayed under their placeholders
# for twenty more, or for good.
densed(w, h: int, dens: real): (int, int, int)
{
	if(dens > 0.0 && dens != 1.0)
		(w, h) = (int (real w / dens), int (real h / dens));
	return (1, w, h);
}

# pic's natural size: an SVG's by what its root says, its missing
# dimension by its ratio, or 300 by 150 as an object's
natural(pic: ref Page->Pic, dens: real): (int, int, int)
{
	if(pic.svg == nil)
		return densed(pic.nw, pic.nh, dens);
	(iw, ih, ratio, nil, nil) := layout->svgintrinsic(pic.svg);
	if(dens <= 0.0)
		dens = 1.0;
	(w, h) := (real iw / dens, real ih / dens);
	if(iw < 0 && ih < 0) {
		(w, h) = (300.0, 150.0);
		if(ratio > 0.0) {
			h = 300.0 / ratio;
			if(h > 150.0)
				(w, h) = (150.0 * ratio, 150.0);
		}
	} else if(ih < 0) {
		h = 150.0;
		if(ratio > 0.0)
			h = w / ratio;
	} else if(iw < 0) {
		w = 300.0;
		if(ratio > 0.0)
			w = h * ratio;
	}
	return (1, int w, int h);
}

# whether r's page waits for a sheet (Pg.bring), which is then sent for
owing(r: ref Realm): int
{
	pg := r.pg;
	if(pg.owed == nil)
		return 0;
	for(l := pg.owed; l != nil && member(hd l, pg.coming); l = tl l)
		;
	if(l == nil)
		return 1;	# (each on its way to a script of its: Pg.here)
	if(!pg.bringing) {
		pg.bringing = 1;
		h := helperof(r);
		if(h == nil) {
			pg.bringing = 0;
			return 1;
		}
		alt {
		h.reqs <-= ref Req.Sheets(r) =>
			;
		* =>
			pg.bringing = 0;	# (asked again)
		}
	}
	return 1;
}

bringsheets(r: ref Realm, pg: ref Pg)
{
	markrestricted();
	{
		pg.bring();
	} exception {
	"*" =>
		pg.owed = nil;	# (no memory for them: done without)
	}
	pg.bringing = 0;
	hchanged(r.id);
}

himage(id, n: int): (int, int, int)
{
	r := realmbyid(id);
	if(r != nil && n == -1) {	# has it every sheet it links?
		laidout(r);
		return (!owing(r), 0, 0);
	}
	if(r != nil && n == 0) {	# the page's own, as it came: all sent for and answered?
		if(r.imaging && !r.loadasked) {
			# (those its scripts put in, sent for first)
			r.loadasked = 1;
			laidout(r);
		}
		return (r.imaging && r.s.fetching == 0 && !owing(r), 0, 0);
	}
	if(r == nil || n <= 0 || n >= r.pg.doc.n)
		return (0, 0, 0);
	if((tag := r.pg.doc.nodes[n].tag) == Dom->Tobject || tag == Dom->Tembed) {
		laidout(r);	# (what sends for it)
		st := r.pg.objstate(n);
		if(st == 3 && ((f := frameof(r.s, n)) == nil || f.src != framesrc(r.pg.doc, n)))
			spawn syncframes(r.s);	# (a document: the frame that is to show it)
		return (st, 0, 0);
	}
	if(r.pg.root != nil && r.pg.doc.gen == r.laidout && r.pg.doc.nodes[n].tag != Dom->Tvideo)
		for(l := r.pg.boxes(n); l != nil; l = tl l) {
			b := hd l;
			if(b.url == nil)
				continue;
			for(pl := r.pg.pics; pl != nil; pl = tl pl) {
				pic := hd pl;
				if(pic.url != b.url)
					continue;
				if(pic.img != nil || pic.svg != nil)
					return natural(pic, b.dens);
				return (2, 0, 0);
			}
			framepics(r);
			return (0, 0, 0);
		}
	d := r.pg.doc;
	failed := 0;
	if(d.nodes[n].ns == Dom->SVG && (sh := imgsources(d, n)) != nil && len hd sh > 5 && (hd sh)[0:5] == "data:")
		return (1, 0, 0);	# (it is where it is)
	sl := imgsources(d, n);
	if(d.nodes[n].ns == Dom->HTML && tag == Dom->Timg && sl != nil && (tl sl != nil || !d.hasattr(n, "src") && !d.hasattr(n, "srcset"))) {
		if((cu := layout->imgchosen(d, n, r.pg.env)) != nil)
			sl = cu :: nil;	# (the one it shows alone)
		else
			return (2, 0, 0);	# (a <picture>'s sources, and none for this page)
	}
	for(; sl != nil; sl = tl sl) {
		u := resolve(d.url, hd sl);
		for(pl := r.pg.pics; pl != nil; pl = tl pl) {
			pic := hd pl;
			if(pic.url != u)
				continue;
			if(pic.img != nil || pic.svg != nil)
				return natural(pic, r.pg.density(n));
			failed = 1;
		}
	}
	if(failed)
		return (2, 0, 0);
	framepics(r);

	return (0, 0, 0);
}

# the URLs an <img> may show: its src, its srcset's, and the srcsets of
# its <picture>'s sources
imgsources(d: ref Doc, n: int): list of string
{
	nd := d.nodes[n];
	if(nd.kind != Dom->Element)
		return nil;
	l: list of string;
	if(nd.ns == Dom->SVG) {
		h := d.attr(n, "href");
		if(!d.hasattr(n, "href"))
			h = d.attr(n, "xlink:href");
		if(h != nil)
			l = h :: l;
		return l;
	}
	if(nd.tag == Dom->Tvideo && nd.ns == Dom->HTML) {
		if((v := layout->videourl(d, n)) != nil)
			l = v :: l;
		return l;
	}
	if((src := trim(d.attr(n, "src"))) != "")
		l = src :: l;
	l = srcsetof(d.attr(n, "srcset"), l);
	p := nd.parent;
	if(p != 0 && d.nodes[p].tag == Dom->Tpicture && d.nodes[p].ns == Dom->HTML)
		for(c := d.nodes[p].first; c != 0; c = d.nodes[c].next)
			if(d.nodes[c].kind == Dom->Element && d.nodes[c].tag == Dom->Tsource)
				l = srcsetof(d.attr(c, "srcset"), l);
	return l;
}

# a srcset's URLs put before l: "a.jpg 240w, b.jpg 2x" (the words that
# are not a width or a density)
srcsetof(s: string, l: list of string): list of string
{
	(nil, w) := sys->tokenize(s, " \t\n\r");
	for(; w != nil; w = tl w) {
		t := hd w;
		while(len t > 0 && t[len t - 1] == ',')
			t = t[0:len t - 1];
		while(len t > 0 && t[0] == ',')
			t = t[1:];
		if(t == "" || descriptor(t))
			continue;
		l = t :: l;
	}
	return l;
}

descriptor(t: string): int
{
	c := t[len t - 1];
	if(c != 'w' && c != 'x' && c != 'h')
		return 0;
	for(i := 0; i < len t - 1; i++)
		if(!(t[i] >= '0' && t[i] <= '9' || t[i] == '.'))
			return 0;
	return len t > 1;
}

seenbox: ref Layout->Box;	# the one hbox1 has given

# n's box as its transforms and those around it show it, in the page's
# coordinates: "x y w h"
hseen(id, n: int): string
{
	r := realmbyid(id);
	if(r == nil || n <= 0 || n >= r.pg.doc.n)
		return "";
	laidout(r);
	s := "";
	r.pg.take();
	{
		s = hseen1(r, n);
	} exception e {
	"*" =>
		r.pg.give();
		raise e;
	}
	r.pg.give();
	return s;
}

hseen1(r: ref Realm, n: int): string
{
	(sx, sy) := (r.s.scrollx, r.s.scroll);
	layout->stickscroll(sx, sy);
	seenbox = nil;
	hbox1(r, n, 0, 0);
	s := "";
	if(seenbox != nil) {
		if((sx != 0 || sy != 0) && !fixedbox(r.pg.root, seenbox))
			sx = sy = 0;
		(ok, u) := layout->seenrect(seenbox);
		for(pl := layout->splits(r.pg.root, n); ok && pl != nil; pl = tl pl) {
			(nil, q) := layout->seenrect(hd pl);
			if(u.dx() == 0 || u.dy() == 0)
				u = q;
			else if(q.dx() != 0 && q.dy() != 0)
				u = u.combine(q);
		}
		if(ok)
			s = sys->sprint("%d %d %d %d", cssn(u.min.x + sx), cssn(u.min.y + sy), cssn(u.dx()), cssn(u.dy()));
	}
	seenbox = nil;
	layout->unstick();
	return s;
}

# element n's border and content boxes' widths and heights, where the
# content is in its padding box, whether its lines run down, its zoom;
# nothing if it has no box of its own (an inline one's are its lines')
hsizes(id: int, r: ref Realm, n: int): string
{
	laidout(r);
	s := "";
	turned := 0;
	if((cs := r.pg.computed) != nil && n < len cs.st && cs.st[n] != nil)
		turned = cs.st[n].wmode != Style->WMhtb;
	r.pg.take();
	{
		seenbox = nil;
		(how, nil, nil, w, h) := hbox1(r, n, 0, 0);
		if((b := seenbox) != nil && how && b.orth != nil)
			s = sys->sprint("%d %d %g", w, h, b.st.zoom);	# (its edges are in a turned frame: below)
		else if(b != nil && how && b.kind != Layout->Kinline) {
			(cw, ch) := (w - cssn(b.bl + b.br + b.pl + b.pr), h - cssn(b.bt + b.bb + b.pt + b.pb));
			s = sys->sprint("%d %d %d %d %d %d %d %g", w, h, cw, ch, cssn(b.pl), cssn(b.pt), turned, b.st.zoom);
		}
		seenbox = nil;
	} exception e {
	"*" =>
		r.pg.give();
		raise e;
	}
	r.pg.give();
	(nw, wl) := sys->tokenize(s, " ");
	if(nw == 3) {
		e := array[4] of {* => 0.0};
		p := array[4] of {* => 0.0};
		side := array[] of {"left", "right", "top", "bottom"};
		for(i := 0; i < 4; i++) {
			e[i] = real hcomputed(id, n, "border-" + side[i] + "-width");
			p[i] = real hcomputed(id, n, "padding-" + side[i]);
		}
		z := real hd tl tl wl;
		(w, h) := (int hd wl, int hd tl wl);
		s = sys->sprint("%d %d %d %d %d %d %d %g", w, h, w - int ((e[0]+e[1]+p[0]+p[1])*z), h - int ((e[2]+e[3]+p[2]+p[3])*z),
			int (p[0]*z), int (p[2]*z), turned, z);
	}
	return s;
}

# where n, whose box is b, is from b's start, if that is not b's border
# box: a <br>, an inline element split round the blocks in it
partsin(root: ref Box, n: int, b: ref Box): ref Rect
{
	at := Point(absx(b), absy(b));
	if(b.kind == Layout->Kbr) {
		r := boxrect(b);
		return ref r.subpt(at);
	}
	some := 0;
	u := Rect((0, 0), (0, 0));
	for(l := inlineparts(root, n); l != nil; l = tl l) {
		q := (hd l).t1;
		if(u.dx() == 0 || u.dy() == 0)
			u = q;
		else if(q.dx() != 0 && q.dy() != 0)
			u = u.combine(q);
		some = 1;
	}
	if(!some)
		return nil;
	if(b.kind == Layout->Kinline && (fr := inlinerects(b)) != nil) {
		o := hd fr;
		for(fr = tl fr; fr != nil; fr = tl fr)
			o = o.combine(hd fr);
		at = o.min;
	}
	return ref u.subpt(at);
}

# what an intersection observer sees of element n (observers.js's
# meeting): w its root, or 0, the root's margins and its scrollers', and
# a rectangle in n's border box if it is that and not n
hinter(r: ref Realm, n: int, w: string): string
{
	(nf, l) := sys->tokenize(w, " ");
	if(nf < 17)
		return "";
	rn := int hd l;
	l = tl l;
	m := array[nf - 1] of real;
	for(i := 0; i < len m; i++) {
		m[i] = real hd l;
		l = tl l;
	}
	laidout(r);
	s := "";
	r.pg.take();
	{
		(sx, sy) := (r.s.scrollx, r.s.scroll);
		layout->stickscroll(sx, sy);
		root: ref Layout->Box;
		seenbox = nil;
		if(rn > 0) {
			hbox1(r, rn, 0, 0);
			root = seenbox;
			seenbox = nil;
		}
		if(rn == 0 || root != nil)
			hbox1(r, n, 0, 0);
		if((b := seenbox) != nil) {
			given: ref Rect;
			if(len m >= 20) {
				z := page->dpr();
				(x, y) := (int (m[16] * z), int (m[17] * z));
				given = ref Rect((x, y), (x + int (m[18] * z), y + int (m[19] * z)));
			}
			if(given == nil)
				given = partsin(r.pg.root, n, b);
			(how, a, c, q) := layout->interrect(b, given, root, m[0:8], m[8:16]);
			if(fixedbox(r.pg.root, b))
				sx = sy = 0;
			o := Point(sx, sy);
			s = string how + rectwords(a.subpt(o)) + rectwords(c.subpt(o)) + rectwords(q.subpt(o));
		}
		seenbox = nil;
		layout->unstick();
	} exception e {
	"*" =>
		r.pg.give();
		raise e;
	}
	r.pg.give();
	return s;
}

rectwords(r: Rect): string
{
	return sys->sprint(" %d %d %d %d", cssn(r.min.x), cssn(r.min.y), cssn(r.dx()), cssn(r.dy()));
}

# from n's border box to the window: "a b c d e f", in its px
hctm(r: ref Realm, n: int): string
{
	laidout(r);
	s := "";
	r.pg.take();
	{
		(sx, sy) := (r.s.scrollx, r.s.scroll);
		layout->stickscroll(sx, sy);
		seenbox = nil;
		hbox1(r, n, 0, 0);
		if(seenbox != nil && (m := layout->pagematrix(seenbox)) != nil) {
			if(fixedbox(r.pg.root, seenbox))
				sx = sy = 0;
			z := page->dpr();
			s = sys->sprint("%.12g %.12g %.12g %.12g %.12g %.12g", m[0], m[1], m[2], m[3], (m[4] - real sx) / z, (m[5] - real sy) / z);
		}
		seenbox = nil;
		layout->unstick();
	} exception e {
	"*" =>
		r.pg.give();
		raise e;
	}
	r.pg.give();
	return s;
}

hbox(id, n: int): (int, int, int, int, int)
{
	r := realmbyid(id);
	if(r == nil || r.pg.skipped != nil || !(r.pg.cisautos() & 4))
		return hbox0(id, n);
	laidout(r);
	on := r.pg.unskip(n);
	{
		a := hbox0(id, n);
		if(on)
			r.pg.reskip();
		return a;
	} exception e {
	"*" =>
		if(on)
			r.pg.reskip();
		raise e;
	}
}

hbox0(id, n: int): (int, int, int, int, int)
{
	r := realmbyid(id);
	if(r == nil || n <= 0 || n >= r.pg.doc.n)
		return (0, 0, 0, 0, 0);
	laidout(r);
	# as the window shows it, scrolled: a sticky box where it is stuck
	# (position-sticky-fixed-ancestor's indicator)
	(sx, sy) := (r.s.scrollx, r.s.scroll);
	b := (0, 0, 0, 0, 0);
	r.pg.take();
	{
		layout->stickscroll(sx, sy);
		seenbox = nil;
		b = hbox1(r, n, sx, sy);
		if(b.t0 != 0 && seenbox != nil && layout->seenrect(seenbox).t0)
			b.t0++;	# (where it is shown is asked for apart: hseen)
		seenbox = nil;	# (it would keep its page)
		layout->unstick();
	} exception e {
	"*" =>
		r.pg.give();
		raise e;
	}
	r.pg.give();
	return b;
}

# all the elements at a point, topmost first (textrects' "\0at x y")
hnodesat(r: ref Realm, x, y: int): array of int
{
	laidout(r);
	layout->scrolledto(Point(r.s.scrollx, r.s.scroll), r.s.width, r.s.height);
	l := r.pg.nodesat(int (real x * page->dpr()), int (real y * page->dpr()));
	a := array[len l] of int;
	for(i := 0; i < len a; i++) {
		a[i] = hd l;
		l = tl l;
	}
	return a;
}

hnodeat(id, x, y: int): int
{
	r := realmbyid(id);
	if(r == nil)
		return 0;
	laidout(r);
	layout->scrolledto(Point(r.s.scrollx, r.s.scroll), r.s.width, r.s.height);
	return r.pg.nodeat(int (real x * page->dpr()), int (real y * page->dpr()));
}

hbbox(id, n: int): array of real
{
	r := realmbyid(id);
	if(r == nil || r.pg.skipped != nil || !(r.pg.cisautos() & 4))
		return hbbox0(id, n);
	laidout(r);
	on := r.pg.unskip(n);
	{
		a := hbbox0(id, n);
		if(on)
			r.pg.reskip();
		return a;
	} exception e {
	"*" =>
		if(on)
			r.pg.reskip();
		raise e;
	}
}

hbbox0(id, n: int): array of real
{
	r := realmbyid(id);
	if(r == nil)
		return nil;
	laidout(r);
	return r.pg.svgbox(n);
}

# ---- canvases ----
#
# A realm's bitmaps are drawn on by a process of the browser's: the realm
# is confined, and what draws loads modules and reads pictures as it needs
# them.  The realm waits for each answer, with the session's lock held.

hcanvas(id: int, op: string, a: array of real, s: string, d: array of byte): (int, array of real, array of string, array of byte)
{
	r := realmbyid(id);
	if(r == nil)
		return (1, nil, nil, nil);
	c := chan[1] of (int, array of real, array of string, array of byte);	# (the realm may be gone before it is answered)
	r.canvases <-= ref Canvasreq(r, op, a, s, d, c);
	return <-c;
}

canvaser(r: ref Realm)
{
	can: Canvas;
	while((q := <-r.canvases) != nil) {
		v: (int, array of real, array of string, array of byte);
		v.t0 = 1;
		{
			if(can == nil) {
				can = load Canvas Canvas->PATH;
				if(can != nil && (e := can->init(screen)) != nil) {
					sys->fprint(sys->fildes(2), "charon: canvas: %s\n", e);
					can = nil;
				}
			}
			if(can != nil)
				v = canvasop(r, can, q);
		} exception e {
		"*" =>
			{
				sys->fprint(sys->fildes(2), "charon: canvas %s: %s\n", q.op, e);
			} exception {
			"*" =>
				;	# (restricted, and refused this too: the answer is waited for)
			}
		}
		q.reply <-= v;
	}
}

canvasop(r: ref Realm, can: Canvas, q: ref Canvasreq): (int, array of real, array of string, array of byte)
{
	pg := r.pg;		# whose canvases show the bitmaps
	mine := q.from.pg;	# whose styles, fonts and address
	a := q.a;
	none := array[0] of real;
	node := 0;
	b: ref Canvas->Bitmap;
	case q.op {
	"worker" =>	# (not a canvas's, but asked of the same process: hworker)
		if((w := realmbyid(int a[0])) == nil)
			return (1, none, nil, nil);
		return (1, array[] of {real newworker(w, q.s)}, nil, nil);
	"decode" =>
		# s: a charset or nothing, a newline, the bytes, one a character;
		# a: 0 text in that charset, 1 HTML, 2 XML, which may say its own
		for(i := 0; i < len q.s && q.s[i] != '\n'; i++)
			;
		if(i == len q.s)
			return (1, none, nil, nil);
		cs := q.s[0:i++];
		b8 := array[len q.s - i] of byte;
		for(j := 0; j < len b8; j++)
			b8[j] = byte q.s[i+j];
		kind := 0;
		if(len a > 0)
			kind = int a[0];
		case kind {
		1 =>	# (one fetched by a script is UTF-8 where nothing says: XHR 3.7)
			if((cs = html->declared(b8, cs)) == nil)
				cs = "utf-8";
		2 =>	cs = html->xmlcharset(b8, cs);
		* =>
			if(cs == nil)
				cs = "utf-8";
			cs = html->charset(b8, cs);
		}
		return (1, nil, array[] of {html->decode(b8, cs), cs}, nil);
	"encode" =>	# s: a charset, a newline, text: its bytes in that, a character each
		for(i := 0; i < len q.s && q.s[i] != '\n'; i++)
			;
		if(i == len q.s)
			return (1, none, nil, nil);
		e8 := html->encode(q.s[i+1:], q.s[0:i]);
		es := "";
		for(j := 0; j < len e8; j++)
			es[j] = int e8[j];
		return (1, nil, array[] of {es}, nil);
	"anchframe" =>
		# what a box placed by a fallback keeps to, as resize observers are told (Anchor Position 1 6.5)
		if(layout->anchtries()) {
			laidout(r);
			layout->anchframe();
		}
		return (1, none, nil, nil);
	"endworker" =>
		if((w := realmbyid(int a[0])) != nil)
			endworker(w);
		return (1, none, nil, nil);
	"new" =>
		if(len a >= 3 && a[0] < 1e6 && a[1] < 1e6)
			b = can->new(int a[0], int a[1], int a[2]);
		if(b != nil && len a > 3) {	# 1: a canvas in Display P3; 2: whatever is drawn on it
			if(a[3] == 1.0)
				can->widen(b, nil);
			b.follow = a[3] == 2.0;
		}
		if(b == nil)
			return (1, array[] of {0.0}, nil, nil);
		return (1, array[] of {real b.id}, nil, nil);
	"draw" or "show" or "free" or "get" or "set" or "png" or "jpeg" or "tainted" =>
		if(len a > 0)
			b = can->find(int a[0]);
		if(b == nil)
			return (1, none, nil, nil);
	* =>
		if(len a > 0 && a[0] > 0.0 && a[0] < real mine.doc.n)
			node = int a[0];
	}
	case q.op {
	"draw" =>	# id and those of the bitmaps it draws, named b<id> in the markup
		pics: list of (string, ref Canvas->Bitmap);
		for(i := 1; i < len a; i++)
			if((o := can->find(int a[i])) != nil) {
				pics = ("b" + string o.id, o) :: pics;
				b.taint |= o.taint;
			}
		if(b.taint)
			# (a displacement by what may not be read would show it in
			# how long it takes, and has no effect: Filter Effects 1 §9.12)
			q.s = changed(q.s, "feDisplacementMap", "feOffset");
		if((e := can->render(b, q.s, pics)) != nil)
			sys->fprint(sys->fildes(2), "charon: canvas: %s\n", e);
	"show" =>	# (by the id in its element's \0bitmap)
		l: list of (int, ref Draw->Image);
		for(bl := pg.bitmaps; bl != nil; bl = tl bl)
			if((hd bl).t0 != b.id)
				l = hd bl :: l;
		pg.bitmaps = (b.id, b.img) :: l;
		layout->unscale(b.img);
	"free" =>
		l: list of (int, ref Draw->Image);
		for(bl := pg.bitmaps; bl != nil; bl = tl bl)
			if((hd bl).t0 != b.id)
				l = hd bl :: l;
		pg.bitmaps = l;
		layout->unscale(b.img);
		can->free(b);
	"tainted" =>
		return (1, array[] of {real b.taint}, nil, nil);
	"get" =>	# id, x, y, w, h, the colour space wanted
		if(b.taint)
			return (0, nil, nil, nil);
		sp := 0;
		if(len a > 5)
			sp = int a[5];
		return (1, none, nil, can->get(b, Rect((int a[1], int a[2]), (int a[1] + int a[3], int a[2] + int a[4])), sp));
	"set" =>	# id, x, y, w, h, the part of the bitmap to be changed (x, y, w, h), and the colour space it is in
		sp := 0;
		if(len a > 9)
			sp = int a[9];
		can->set(b, Rect((int a[1], int a[2]), (int a[1] + int a[3], int a[2] + int a[4])), q.d,
			Rect((int a[5], int a[6]), (int a[5] + int a[7], int a[6] + int a[8])), sp);
	"png" =>
		if(b.taint)
			return (0, nil, nil, nil);
		return (1, none, nil, can->png(b));
	"jpeg" =>	# id, the quality from 1 to 100
		if(b.taint)
			return (0, nil, nil, nil);
		return (1, none, nil, can->jpeg(b, int a[1]));
	"pic" =>	# img or svg image node (0: s is an address), w, h an SVG is wanted at, as stored
		return (1, canvaspic(mine, can, node, int a[1], int a[2], int a[3], q.s), nil, nil);
	"text" =>	# node, right to left; s: declarations, NUL, the text
		for(i := 0; i < len q.s && q.s[i] != 0; i++)
			;
		if(i == len q.s)
			break;
		styled(q.from);	# (a font its scripts have added)
		(m, p) := page->canvastext(mine, node, q.s[0:i], q.s[i+1:], int a[1]);
		if(m == nil)
			m = array[11] of {* => 0.0};
		return (1, m, array[] of {p}, nil);
	"filter" =>	# node; s: declarations
		if(changed(q.s, "url(", "") != q.s)
			styled(q.from);	# (it may be an element of the page's)
		(t, defs) := page->canvasfilter(mine, node, q.s);
		return (1, nil, array[] of {t, defs}, nil);
	"elementat" =>	# canvas, a drawable element in it: where it is there
		if(len a < 2 || a[1] <= 0.0 || a[1] >= real mine.doc.n)
			break;
		laidout(q.from);
		return (1, page->drawnat(mine, node, int a[1]), nil, nil);
	"element" =>	# canvas, a drawable element in it, and what of it: x, y, w, h (or nothing: its border box)
		if(len a < 2 || a[1] <= 0.0 || a[1] >= real mine.doc.n)
			break;
		laidout(q.from);
		(img, m) := page->drawnelement(mine, node, int a[1], a[2:]);
		if(img == nil || (e := can->new(img.r.dx(), img.r.dy(), 0)) == nil)
			break;
		can->put(e, img);
		# what it shows may be another origin's, or say what the person
		# has visited or selected: drawn, and never read back
		e.taint = 1;
		v := array[3 + len m] of real;
		v[0:] = array[] of {real e.id, real img.r.dx(), real img.r.dy()};
		v[3:] = m;
		return (1, v, nil, nil);
	"colour" =>	# node; s: a colour
		if(node > 0 && hascurrent(q.s))
			styled(q.from);
		(ok, c, t) := page->canvascolour(mine, node, q.s);
		if(ok)
			return (1, array[] of {real (c >> 24 & 255), real (c >> 16 & 255), real (c >> 8 & 255), real (c & 255)}, array[] of {t}, nil);
	}
	return (1, none, nil, nil);
}

# whether a colour has currentcolor in it, in any case
hascurrent(s: string): int
{
	w := "currentcolor";
	for(i := 0; i + len w <= len s; i++) {
		for(j := 0; j < len w && (s[i+j] == w[j] || s[i+j] == w[j] - 'a' + 'A'); j++)
			;
		if(j == len w)
			return 1;
	}
	return 0;
}

changed(s, old, new: string): string
{
	r := "";
	j := 0;
	for(i := 0; i + len old <= len s; i++)
		if(s[i] == old[0] && s[i:i+len old] == old) {
			r += s[j:i] + new;
			j = i + len old;
			i = j - 1;
		}
	return r + s[j:];
}

# a picture as a bitmap: its number, natural size and how many pixels it has
canvaspic(pg: ref Pg, can: Canvas, node, w, h, stored: int, u: string): array of real
{
	(img, raw, readable, nw, nh, wide) := page->picpixels(pg, node, u, w, h, stored);
	if(stored && raw != nil) {
		img = raw;
		(nw, nh) = (img.r.dx(), img.r.dy());
	}
	if(img == nil || (b := can->new(img.r.dx(), img.r.dy(), 0)) == nil)
		return array[0] of real;
	can->put(b, img);
	b.taint = !readable;
	b.follow = 1;
	if(wide != nil && wide.r.dx() == b.img.r.dx() && wide.r.dy() == b.img.r.dy())
		can->widen(b, wide);
	return array[] of {real b.id, real nw, real nh, real (img.r.dx() * img.r.dy())};
}

hrects(id, n: int): array of int
{
	r := realmbyid(id);
	if(r == nil || r.pg.skipped != nil || !(r.pg.cisautos() & 4))
		return hrects0(id, n);
	laidout(r);
	on := r.pg.unskip(n);
	{
		a := hrects0(id, n);
		if(on)
			r.pg.reskip();
		return a;
	} exception e {
	"*" =>
		if(on)
			r.pg.reskip();
		raise e;
	}
}

hrects0(id, n: int): array of int
{
	r := realmbyid(id);
	if(r == nil || n <= 0 || n >= r.pg.doc.n)
		return nil;
	laidout(r);
	l: list of (int, int, int, int);
	r.pg.take();
	{
		l = hrects1(r, n);
	} exception e {
	"*" =>
		r.pg.give();
		raise e;
	}
	r.pg.give();
	a := array[4 * len l] of int;
	for(i := len a - 4; i >= 0; i -= 4) {
		(x, y, w, h) := hd l;
		l = tl l;
		a[i:] = array[] of {cssn(x), cssn(y), cssn(w), cssn(h)};
	}
	return a;
}

hrects1(r: ref Realm, n: int): list of (int, int, int, int)
{
	(sx, sy) := (r.s.scrollx, r.s.scroll);
	layout->stickscroll(sx, sy);
	l: list of (int, int, int, int);
	if((pl := inlineparts(r.pg.root, n)) != nil) {
		for(; pl != nil; pl = tl pl) {
			(b, q) := hd pl;
			if((sx != 0 || sy != 0) && !fixedbox(r.pg.root, b))
				sx = sy = 0;
			for(pr := physrects(r.pg.root, b, q); pr != nil; pr = tl pr)
				l = ((hd pr).min.x + sx, (hd pr).min.y + sy, (hd pr).dx(), (hd pr).dy()) :: l;
		}
		layout->unstick();
		return l;
	}
	for(bl := layout->boxes(r.pg.root, n); bl != nil; bl = tl bl) {
		b := hd bl;
		if(pseudo(r.pg, n, b))
			continue;
		if((sx != 0 || sy != 0) && !fixedbox(r.pg.root, b))
			sx = sy = 0;
		if(b.kind == Layout->Kinline)
			for(fr := inlinerects(b); fr != nil; fr = tl fr) {
				for(pr := physrects(r.pg.root, b, hd fr); pr != nil; pr = tl pr)
					l = ((hd pr).min.x + sx, (hd pr).min.y + sy, (hd pr).dx(), (hd pr).dy()) :: l;
			}
		else {
			for(pr := physrects(r.pg.root, b, boxrect(b)); pr != nil; pr = tl pr)
				l = ((hd pr).min.x + sx, (hd pr).min.y + sy, (hd pr).dx(), (hd pr).dy()) :: l;
		}
	}
	layout->unstick();
	return l;
}

# b's border box, or where a <br> is
boxrect(b: ref Box): Draw->Rect
{
	if(b.kind == Layout->Kbr) {
		(ok, q) := layout->brrect(b);
		if(ok)
			return q;
	}
	(x, y) := (absx(b), absy(b));
	return ((x, y), (x + b.w, y + b.h));
}

# (the page's lock held)
hbox1(r: ref Realm, n, sx, sy: int): (int, int, int, int, int)
{
	# the element's own box, not its ::before's or ::after's (which carry
	# its node, and came first: Modernizr's test for generated content
	# measured an inline ::after, 0 high, and said there was none, so
	# python.org hid its icons); an inline box by its fragments in the
	# lines, as the box file has it (a span was 0 by 0)
	if((pl := inlineparts(r.pg.root, n)) != nil) {
		(b, u) := hd pl;
		if((sx != 0 || sy != 0) && !fixedbox(r.pg.root, b))
			sx = sy = 0;
		u = pagerect(r.pg.root, b, u);
		for(; pl != nil; pl = tl pl) {
			q := pagerect(r.pg.root, (hd pl).t0, (hd pl).t1);
			if(u.dx() == 0 || u.dy() == 0)
				u = q;
			else if(q.dx() != 0 && q.dy() != 0)
				u = u.combine(q);
		}
		seenbox = b;
		how := 1;
		if((ml := layout->boxes(r.pg.root, n)) != nil && (hd ml).st.zoom != 1.0)
			how += 16;
		return (how, cssn(u.min.x + sx), cssn(u.min.y + sy), cssn(u.dx()), cssn(u.dy()));
	}
	for(l := layout->boxes(r.pg.root, n); l != nil; l = tl l) {
		b := hd l;
		if(pseudo(r.pg, n, b))
			continue;
		if((sx != 0 || sy != 0) && !fixedbox(r.pg.root, b))
			sx = sy = 0;
		seenbox = b;
		how := 1;	# (16 more: zoomed, "\0zoom")
		if(b.st.zoom != 1.0)
			how += 16;
		if(b.kind == Layout->Kinline && (fr := inlinerects(b)) != nil) {
			u := pagerect(r.pg.root, b, hd fr);	# (in vertical text: position-sticky-writing-modes)
			for(fr = tl fr; fr != nil; fr = tl fr)
				u = u.combine(pagerect(r.pg.root, b, hd fr));
			return (how, cssn(u.min.x + sx), cssn(u.min.y + sy), cssn(u.dx()), cssn(u.dy()));
		}
		br := boxrect(b);
		(x, y, w, h) := physrect(r.pg.root, b, br.min.x, br.min.y, br.dx(), br.dy());
		if(b.inl && w == b.w && b.orth == nil && (f := layout->widthfrac(b)) != 0.0) {
			# (4 and 8 more: a pixel less or more by its width alone, as offsetWidth has it)
			case cssn(int (real w + f)) - cssn(w) {
			-1 =>	return (how + 4, cssn(x + sx), cssn(y + sy), cssn(w), cssn(h));
			1 =>	return (how + 8, cssn(x + sx), cssn(y + sy), cssn(w), cssn(h));
			}
		}
		return (how, cssn(x + sx), cssn(y + sy), cssn(w), cssn(h));
	}
	return (0, 0, 0, 0, 0);
}

# whether b is in a box fixed in the viewport, which is not where the
# page has it but that far down the page as it is scrolled
fixedbox(root, b: ref Layout->Box): int
{
	while(b != nil && b != root) {
		p := b.parent;
		if(b.st != nil && b.st.position == Style->Pfixed && p != nil && (p == root || root != nil && root.orth == p))	# (a vertical page is laid out in a turned box of its root's)
			return 1;
		if(p == nil)
			p = b.shell;
		b = p;
	}
	return 0;
}

pagerect(root, b: ref Layout->Box, q: Draw->Rect): Draw->Rect
{
	(x, y, w, h) := physrect(root, b, q.min.x, q.min.y, q.dx(), q.dy());
	return ((x, y), (x + w, y + h));
}

# a rectangle of a box's tree in the page's coordinates: a box inside an
# orthogonal shell's content is laid out turned, in a tree of its own
# (the content's root has no parent), so it is turned back as the shell
# paints it, out through each shell it is in
physrect(root, b: ref Layout->Box, x, y, w, h: int): (int, int, int, int)
{
	l := physrects(root, b, Draw->Rect((x, y), (x + w, y + h)));
	u := hd l;
	for(l = tl l; l != nil; l = tl l)
		u = u.combine(hd l);
	return (u.min.x, u.min.y, u.dx(), u.dy());
}

# the same, a rectangle for each column it is in
physrects(root, b: ref Layout->Box, q: Draw->Rect): list of Draw->Rect
{
	l := q :: nil;
	for(;;) {
		o: list of Draw->Rect;
		for(; l != nil; l = tl l)
			for(m := layout->incolumns(b, hd l); m != nil; m = tl m)
				o = hd m :: o;
		t := b;
		while(t.parent != nil)
			t = t.parent;
		s: ref Layout->Box;
		if(t != root)
			s = shellof(root, t);
		for(; o != nil; o = tl o)
			if(s == nil)
				l = hd o :: l;
			else
				l = turnedout(s, t, hd o) :: l;
		if(s == nil)
			return l;
		b = s;
	}
}

# u of t's, laid out turned in the shell s, as it is on the page
turnedout(s, t: ref Layout->Box, u: Draw->Rect): Draw->Rect
{
	ox := absx(s) + s.bl + s.pl;
	oy := absy(s) + s.bt + s.pt;
	if(layout->clockwise(t))
		return ((ox + t.h - u.max.y, oy + u.min.x), (ox + t.h - u.min.y, oy + u.max.x));
	return ((ox + u.min.y, oy + t.w - u.max.x), (ox + u.max.y, oy + t.w - u.min.x));
}

# the shell whose content is the tree t
shellof(b, t: ref Layout->Box): ref Layout->Box
{
	if(b.orth == t)
		return b;
	s: ref Layout->Box;
	if(b.orth != nil && (s = shellof(b.orth, t)) != nil)
		return s;
	for(i := 0; i < len b.kids; i++)
		if((s = shellof(b.kids[i], t)) != nil)
			return s;
	return nil;
}

# what a script's style objects ask of a property (dom.js's declared and
# the like): each answer's parts with a NUL between them
hdeclared(what, s: string): string
{
	r := "";
	case what {
	"declare" =>	# name:value -> 1name, its text, each longhand and its text
		for(i := 0; i < len s && s[i] != ':'; i++)
			;
		if(i >= len s || (p := decl->name(s[0:i])) == nil)
			return "";
		(ok, t, l) := decl->declare(p, s[i+1:]);
		if(!ok)
			return "";
		r = "1" + p + "\u0000" + t;
		for(; l != nil; l = tl l)
			r += "\u0000" + (hd l).t0 + "\u0000" + (hd l).t1;
	"selector" =>	# 0, 1 in a style rule or 2 in @scope, and the @namespace rules -> its canonical text
		for(i := 1; i < len s; i++)
			if(s[i] == 0)
				break;
		if(i < len s)
			r = css->selectortext(s[i+1:], s[1:i], s[0] - '0');
	"media" =>
		r = css->mediatext(s);
	"property" =>	# name -> its own name, its longhands
		if((p := decl->name(s)) == nil)
			return "";
		r = p + "\u0000" + words(decl->longhands(p));
	"shorthands" =>	# longhand -> each shorthand and its longhands
		for(l := decl->shorthands(s); l != nil; l = tl l)
			r += hd l + " " + words(decl->longhands(hd l)) + "\u0000";
	"assemble" =>	# shorthand, each longhand's text -> its text
		n := 0;
		for(i := 0; i < len s; i++)
			if(s[i] == 0)
				n++;
		v := array[n] of string;
		p: string;
		(k, b) := (-1, 0);
		for(i = 0; i <= len s; i++)
			if(i == len s || s[i] == 0) {
				if(k < 0)
					p = s[0:i];
				else
					v[k] = s[b:i];
				k++;
				b = i+1;
			}
		r = decl->assemble(p, v);
	}
	return r;
}

words(l: list of string): string
{
	r := "";
	for(; l != nil; l = tl l) {
		if(r != "")
			r += " ";
		r += hd l;
	}
	return r;
}

# the last style asked of an element in something not shown
# whether so many styles have been asked of realm id since the document
# last changed that the page is better styled, as it now is
askedid, askedgen, askeds: int;

askedenough(r: ref Realm, id: int): int
{
	g := r.pg.doc.gen;
	if(askedid != id || askedgen != g)
		(askedid, askedgen, askeds) = (id, g, 0);
	if(++askeds < 8)
		return 0;
	styled(r);
	return r.styled == g;
}

hidst: ref Style->St;
hidid, hidn, hidgen: int;

everyname: string;	# the longhands a computed style lists

hcomputed(id, n: int, prop: string): string
{
	r := realmbyid(id);
	if(r == nil)
		return "";
	d := r.pg.doc;
	if(n <= 0 || n >= d.n)
		return "";
	if(len prop > 1 && prop[0] == 0 && prop[1] >= 'a' && prop[1] <= 's')
	for(q := list of {"declare ", "property ", "shorthands ", "assemble ", "selector ", "media "}; q != nil; q = tl q)
		if(prefix(prop, "\u0000" + hd q))
			return hdeclared((hd q)[0:len hd q - 1], prop[len hd q + 1:]);
	if(prefix(prop, "\u0000supports ")) {	# (dom.js's CSS.supports)
		if(style->holds(prop[len "\u0000supports ":]))
			return "1";
		return "";
	}
	if(prefix(prop, "\u0000importtext ")) {	# an @import's
		styled(r);
		(ok, t) := r.pg.linktext(0, prop[len "\u0000importtext ":]);
		if(ok)
			return "1" + t;
		return "";
	}
	if(prop == "\u0000sheettext") {	# a link's (cssrules.js)
		styled(r);
		(ok, t) := r.pg.linktext(n, nil);
		if(ok)
			return "1" + t;
		return "";
	}
	if(prop == "\u0000snapped") {	# what each scroller is snapped to (dom.js's snapsnow)
		laidout(r);
		s := "";
		for(l := layout->snaptargets(d); l != nil; l = tl l)
			s += sys->sprint("%d %d %d;", (hd l).t0, (hd l).t1, (hd l).t2);
		return s;
	}
	if(prop == "\u0000motions") {	# what moved (animate.js), the document styled
		styled(r);
		s := "";
		for(ml := r.pg.moved(); ml != nil; ml = tl ml)
			s += hd ml + "\u001d";
		return s;
	}
	if(prefix(prop, "\u0000underlying ")) {	# (animate.js's getKeyframes)
		w := prop[len "\u0000underlying ":];
		for(i := 0; i < len w && w[i] != ' '; i++)
			;
		if(i >= len w)
			return "";
		styled(r);
		return r.pg.underlying(n, w[0:i], w[i+1:]);
	}
	if(prefix(prop, "\u0000refused ")) {	# (animate.js's settrans)
		r.pg.refused(n, prop[len "\u0000refused ":]);
		return "";
	}
	if(prefix(prop, "\u0000scrolledby ")) {	# (dom.js's scrollBy)
		(nil, w) := sys->tokenize(prop, " ");
		if(len w == 3) {
			if(n == d.root())
				n = 0;
			scrolledby(r.pg, n, int hd tl w, int hd tl tl w);
			r.pg.scrolled();
		}
		return "";
	}
	if(prop == "\u0000motion")
		return string (page->motion() & 1);
	if(prop == "\u0000validity")
		return string (page->motion() >> 1);
	if(prefix(prop, "\u0000inherits ")) {	# whether a property is inherited
		nm := prop[len "\u0000inherits ":];
		if(prefix(nm, "--"))
			return string r.pg.mixes(nm, "", "");
		return string decl->initial(nm).t1;
	}
	if(prefix(prop, "\u0000mixes ")) {
		(k0, k1) := (-1, -1);
		for(k := 0; k < len prop; k++)
			if(prop[k] == 16r1f) {
				if(k0 < 0)
					k0 = k;
				else if(k1 < 0)
					k1 = k;
			}
		if(k1 < 0)
			return "0";
		return string r.pg.mixes(prop[len "\u0000mixes ":k0], prop[k0+1:k1], prop[k1+1:]);
	}
	if(prefix(prop, "\u0000lost ")) {	# whether this address was sent for and did not come, or not as its modifiers ask (FontFaceSet.check)
		u := prop[6:];
		for(el := r.pg.errors; el != nil; el = tl el)
			if(prefix(hd el, u) && len hd el > len u && ((hd el)[len u] == 1 || (hd el)[len u] == ':'))
				return "1";
		return "";
	}
	if(prefix(prop, "\u0000coming ")) {	# a script's request for a sheet, which is the page's too
		if(!member(u := prop[8:], r.pg.coming))
			r.pg.coming = u :: r.pg.coming;
		return "";
	}
	if(prefix(prop, "\u0000had ") && contains(prop, "\n")) {	# and what it gave: url, error, type, where it came from, and its bytes
		f := array[4] of string;
		at := 5;
		for(i := 0; i < len f; i++) {
			for(j := at; j < len prop && prop[j] != '\n'; j++)
				;
			f[i] = prop[at:j];
			at = j + 1;
			if(at > len prop)
				at = len prop;
		}
		g := ref Page->Got(f[0], array of byte prop[at:], f[2], f[1], f[3]);
		if(f[1] != nil)
			g.data = nil;
		else if(!member(f[0], r.pg.had))
			r.pg.had = f[0] :: r.pg.had;
		r.pg.here(g);
		return "";
	}
	if(prefix(prop, "\u0000had ")) {
		r.pg.here(ref Page->Got(prop[5:], nil, nil, nil, nil));
		if(!member(u := prop[5:], r.pg.had))
			r.pg.had = u :: r.pg.had;
		return "";
	}
	if(len prop > 4 && prop[0:4] == "\u0000px ") {	# a length of n's in pixels (svg.js), "" what is none
		if(contains(prop, "cq"))
			laidout(r);
		else
			styled(r);
		return r.pg.lengthof(n, prop[4:]);
	}
	if(prefix(prop, "\u0000unshown ")) {	# of these nodes, those that are not
		styled(r);
		l := "";
		for((nil, w) := sys->tokenize(prop[9:], " "); w != nil; w = tl w) {
			i := int hd w;
			if((c1 := r.pg.computed) == nil || i < 0 || i >= len c1.st || c1.st[i] == nil || c1.st[i].display == Style->Dnone)
				l += " " + hd w;
		}
		return l;
	}
	if(prop == "\u0000fixcb") {	# and what is fixed
		styled(r);
		if((c2 := r.pg.computed) != nil && n < len c2.st && (fs := c2.st[n]) != nil && fs.display != Style->Dcontents && layout->isfixedcb(fs))
			return "1";
		return "0";
	}
	if(prop == "\u0000abscb") {	# whether what is absolutely positioned in it is placed by it (dom.js's offsetparent)
		styled(r);
		if((c1 := r.pg.computed) != nil && n < len c1.st && (as := c1.st[n]) != nil && as.display != Style->Dcontents &&
		   (as.position != Style->Pstatic || as.ctx & Style->SCabs || layout->isfixedcb(as)))
			return "1";
		return "0";
	}
	if(prefix(prop, "\u0000picker")) {	# select n's list as it scrolls: its room, x y width height; "\0picker dx dy": scrolled by that (keys.js)
		laidout(r);
		pb: ref Layout->Box;
		for(bl := r.pg.boxes(n); bl != nil; bl = tl bl)
			if((hd bl).pse == 4 && isscrollbox(hd bl) && (hd bl).kind != Layout->Kinline)
				pb = hd bl;
		if(pb == nil)
			return "";
		(ox, oy, nil, nil, nil, nil) := r.pg.scrollof(pb);
		dpr := page->dpr();
		(nil, w) := sys->tokenize(prop, " ");
		if(len w == 3) {
			(bx, by) := layout->toframe(pb, int (real hd tl w * dpr), int (real hd tl tl w * dpr), 0);
			(ax, ay) := r.pg.scrollto(pb, ox + bx, oy + by);
			if(ax != ox || ay != oy) {
				keepscroll(r.pg, layout->scrollkey(pb), ax, ay);
				r.pg.scrolled();
				hchanged(id);
			}
			return "";
		}
		(px, py, pw, ph) := physrect(r.pg.root, pb, absx(pb), absy(pb), pb.w, pb.h);
		px += pb.bl; py += pb.bt; pw -= pb.bl + pb.br; ph -= pb.bt + pb.bb;
		if(fixedbox(r.pg.root, pb)) {
			px += r.s.scrollx;
			py += r.s.scroll;
		}
		return sys->sprint("%g %g %g %g", real px / dpr, real py / dpr, real pw / dpr, real ph / dpr);
	}
	if(prefix(prop, "\u0000markerat ")) {	# the scroll marker or button of n at a point of the page, and its scroller (keys.js)
		laidout(r);
		(nil, pa) := sys->tokenize(prop, " ");
		if(len pa != 3)
			return "";
		(mk, mo) := markerat(r.pg, n, int hd tl pa, int hd tl tl pa);
		if(mk == "")
			return "";
		tabs := "";
		if((os := r.pg.stylefor(mo)) != nil && os.smtabs)
			tabs = " tabs";
		return sys->sprint("%s %d%s", mk, mo, tabs);
	}
	if(prefix(prop, "\u0000psefocus ")) {	# (keys.js's markfocus)
		(nil, pa) := sys->tokenize(prop, " ");
		if(len pa != 4)
			return "";
		ps := markst(r.pg);
		r.pg.env.focus = 0;
		for(ol := ps.focusn :: ps.owner :: n :: int hd tl tl pa :: nil; ol != nil; ol = tl ol)
			restyled(d, hd ol);
		(ps.focusn, ps.focus, ps.owner, ps.ring) = (n, hd tl pa, int hd tl tl pa, int hd tl tl tl pa);
		d.gen++;
		return "";
	}
	if(prop == "\u0000markers") {	# the elements whose markers are in scroller n's group
		laidout(r);
		s := "";
		for(ml := markersof(r.pg, n); ml != nil; ml = tl ml)
			if((ss := r.pg.state) != nil && hd ml < len ss && ss[hd ml] & Style->Stcurrent)
				s += " *" + string hd ml;
			else
				s += " " + string hd ml;
		return s;
	}
	if(prop == "\u0000settling") {	# whether n, scrolled by a wheel, is still to snap (settle)
		if(r.s.wheelbox.t0 == n || r.s.wheelbox.t0 == -1 && n == r.pg.doc.root())
			return "1";
		return "";
	}
	if(prefix(prop, "\u0000wheels ")) {
		r.wheels |= int prop[len "\u0000wheels ":];
		return "";
	}
	if(prefix(prop, "\u0000snapway ")) {	# how the next scroll by a script snaps: 1 by how far was said, 2 not at all, 4 only told (dom.js's scrollgo)
		r.snapway = int prop[len "\u0000snapway ":];
		return "";
	}
	if(prefix(prop, "\u0000snapdest ")) {	# where the window would snap to
		(nil, w) := sys->tokenize(prop, " ");
		r.snapway |= 4;
		hscroll(id, int hd tl w, int hd tl tl w);
		r.snapway = 0;
		return sys->sprint("%d %d", cssn(r.snapped.x), cssn(r.snapped.y));
	}
	if(prefix(prop, "\u0000gliding ")) {	# whether any scroller is on its way
		r.pg.wheeling = r.pg.wheeling & 1 | int prop[len "\u0000gliding ":] << 1;
		return "";
	}
	if(prop == "\u0000anymarkers") {	# whether any element has a scroll marker or button (keys.js's taborder)
		laidout(r);
		if((c1 := r.pg.computed) != nil && (c1.scrollmarker != nil || c1.sbutton != nil))
			return "1";
		return "";
	}
	if(prop == "\u0000sbuttons") {	# n's scroll buttons that can be pressed
		laidout(r);
		s := "";
		for(i := 0; i < len buttonnames; i++) {
			if((bb := markerbox(r.pg, n, buttonnames[i])) == nil)
				continue;
			can := 0;
			r.pg.take();
			{
				(can, nil, nil, nil, nil) = layout->markeract(r.pg.root, r.pg.computed, bb, r.s.scrollx, r.s.scroll);
			} exception e {
			"*" =>
				r.pg.give();
				raise e;
			}
			r.pg.give();
			if(can && ((ss := r.pg.state) == nil || n >= len ss || ss[n] & Style->Stbs << i))
				s += " " + buttonnames[i];
		}
		return s;
	}
	if(prefix(prop, "\u0000colfirst ")) {	# the first element that begins in its column, or after it
		laidout(r);
		k := 0;
		r.pg.take();
		{
			k = layout->colfirst(r.pg.root, n, int prop[len "\u0000colfirst ":]);
		} exception e {
		"*" =>
			r.pg.give();
			raise e;
		}
		r.pg.give();
		return string k;
	}
	if(prefix(prop, "\u0000activate ")) {	# (its marker's or button's: where the page is to be scrolled to, if that is what scrolls)
		laidout(r);
		if((mb := markerbox(r.pg, n, prop[len "\u0000activate ":])) == nil)
			return "";
		(ok, tx, ty, nil, moved) := activate(r.s, r.pg, mb);
		hchanged(id);
		if(ok == 2)
			return sys->sprint("page %d %d", tx, ty);
		if(moved != 0)
			return string moved;
		return "";
	}
	if(prefix(prop, "\u0000pseat ")) {	# the pseudo-elements of n at a point of the page, the outermost first (internals.js's pseudotarget)
		laidout(r);
		(nil, pa) := sys->tokenize(prop, " ");
		if(len pa != 3)
			return "";
		pb: ref Box;
		r.pg.take();
		{
			(nil, pb) = layout->boxat(r.pg.root, Draw->Point(int hd tl pa, int hd tl tl pa));
		} exception e {
		"*" =>
			r.pg.give();
			raise e;
		}
		r.pg.give();
		ptext := "";
		for(; pb != nil && pb.node == n; pb = pb.parent) {
			if(pb.kind == Layout->Kmarker)
				ptext = "::marker";
			case pb.pse {
			1 =>	return "::before " + ptext;
			2 =>	return "::after " + ptext;
			3 =>	return "::scroll-marker-group";
			}
		}
		return ptext;
	}
	if(prop == "\u0000shown") {
		styled(r);
		if((c0 := r.pg.computed) != nil && n < len c0.st && c0.st[n] != nil && c0.st[n].display != Style->Dnone)
			return "1";
		return "0";
	}
	if(prefix(prop, "\u0000said ") || prefix(prop, "\u0000saidi ")) {	# what is declared of a property, by any of these names; or (i) inherited (typedom.js)
		(nil, w) := sys->tokenize(prop[1:], " ");
		styled(r);
		names := tl w;
		for(l := tl w; l != nil; l = tl l)
			for(sl := decl->shorthands(hd l); sl != nil; sl = tl sl)
				names = hd sl :: names;
		(nm, sv) := r.pg.declared(n, "", names, hd w == "saidi");
		if(nm == nil)
			return "";
		for(l = tl w; l != nil; l = tl l)
			if(hd l == nm)
				return sv;
		(ok, nil, ll) := decl->declare(nm, sv);
		for(; ok && ll != nil; ll = tl ll)
			for(l = tl w; l != nil; l = tl l)
				if((hd ll).t0 == hd l)
					return (hd ll).t1;
		return "";
	}
	asis := prefix(prop, "\u0000asis ");	# as computed, whatever a layout makes of it (typedom.js)
	if(asis)
		prop = prop[len "\u0000asis ":];
	if(asis && prop == "animation-duration") {	# (otherwise() says 0s for auto)
		styled(r);
		(nm, t) := r.pg.declared(n, "", prop :: decl->shorthands(prop), 0);
		v := "auto";
		if(nm != nil && (nm = decl->name(nm)) != nil) {
			v = "";
			(ok, nil, l) := decl->declare(nm, t);
			for(; ok && l != nil; l = tl l)
				if((hd l).t0 == prop)
					v = (hd l).t1;
		}
		if(v == "auto")
			return v;
	}
	if(prop == "\u0000transform") {	# its functions (typedom.js)
		styled(r);
		return r.pg.transformof(n);
	}
	if(prefix(prop, "\u0000regsyntax ")) {
		styled(r);
		return r.pg.custom(nil, prop[11:], 's');
	}
	if(prefix(prop, "\u0000regprop ")) {	# whether an @property's block is one's
		if(style->property(css->tokenize("--x"), css->tokenize(prop[9:]), nil) == nil)
			return "";
		return "1";
	}
	if(prefix(prop, "\u0000fnprelude "))	# an @function's prelude, taken apart (cssrules.js)
		return style->fnprelude(css->tokenize(prop[11:]));
	if(prefix(prop, "\u0000transformed ")) {	# text of n's, as its text-transform shows it
		styled(r);
		t := prop[13:];
		if((c := r.pg.computed) == nil || n >= len c.st || c.st[n] == nil)
			return t;
		return layout->transform(t, c.st[n].transform, 1, innertext->lang(d, n));
	}
	if(prop == "\u0000cisautos") {	# those whose last size is to be remembered (dom.js)
		if(!(r.pg.cisautos() & 3))
			return "";
		styled(r);
		s := "";
		if((c := r.pg.computed) != nil)
			for(i := 1; i < len c.st; i++)
				if(c.st[i] != nil && (c.st[i].cisauto || c.st[i].cvis & 1))
					s += " " + string i;
		return s;
	}
	if(prop == "\u0000cvany") {
		if(r.pg.cisautos() & 2 || r.pg.autos != nil)
			return "1";
		return "";
	}
	if(prop == "\u0000moved") {	# the scrollers layouts have scrolled since last asked
		if(r.pg.autos == nil && r.pg.automoved == nil)
			return "";
		laidout(r);
		s := "";
		for(ml := r.pg.automoved; ml != nil; ml = tl ml)
			if(hd ml > 0)
				s = " " + string hd ml + s;
		r.pg.automoved = nil;
		return s;
	}
	if(prop == "\u0000anchused") {
		laidout(r);
		s := "";
		r.pg.take();
		for(al := layout->anchused(r.pg.doc); al != nil; al = tl al)
			s += string hd al + " ";
		r.pg.give();
		return s;
	}
	if(prop == "\u0000skips") {	# whether content-visibility skips it (dom.js's skipped)
		if(!(r.pg.cisautos() & 6))
			return "";
		styled(r);
		return string r.pg.skips(n);
	}
	if(prop == "\u0000cvautos") {	# those of content-visibility: auto (dom.js's cvauto)
		if(!(r.pg.cisautos() & 2))
			return "";
		styled(r);
		s := "";
		if((c := r.pg.computed) != nil)
			for(i := 1; i < len c.st; i++)
				if(c.st[i] != nil && (c.st[i].cvis == 1 || c.st[i].cvis == 3))
					s += " " + string i;
		return s;
	}
	if(prop == "\u0000smils") {	# whether the document has had an animation element (smil.js)
		if(d.anims)
			return "1";
		return "";
	}
	if(prefix(prop, "\u0000smiltick ")) {
		r.pg.smiltick(real prop[10:]);
		return "";
	}
	if(prefix(prop, "\u0000smil ")) {	# the attribute named, at the time given: 1 and what it is, if it is animated (svg.js)
		(nil, w) := sys->tokenize(prop[6:], " ");
		if(len w != 2)
			return "";
		(aok, av) := r.pg.smilvalue(n, hd w, real hd tl w);
		if(!aok)
			return "";
		return "1" + av;
	}
	if(prop == "\u0000innertext") {
		styled(r);
		return innertext->text(r.pg.doc, r.pg.computed, n);
	}
	if(len prop > 11 && prop[0:11] == "\u0000rangetext ") {	# (of nodes, and from where to where in each)
		styled(r);
		l: list of (int, int, int);
		(nil, w) := sys->tokenize(prop[11:], " ");
		for(; len w >= 3; w = tl tl tl w)
			l = (int hd w, int hd tl w, int hd tl tl w) :: l;
		return innertext->part(r.pg.doc, r.pg.computed, n, l);
	}
	if(prop == "\u0000currentsrc") {	# (an img's currentSrc)
		if(d.nodes[n].tag == Dom->Timg && len (sz := d.attr(n, "sizes")) >= 4 && (sz[0] == 'a' || sz[0] == 'A' || sz[0] == ' ')) {
			styled(r);	# (sizes=auto: its width)
			layout->imgstyles(d, r.pg.computed);
		}
		return layout->imgchosen(d, n, r.pg.env);
	}
	if(prop == "\u0000videoms") {	# how long the video n is (media.js)
		if((v := layout->videourl(d, n)) != nil)
			for(pl := r.pg.pics; pl != nil; pl = tl pl)
				if((hd pl).url == v && (hd pl).anim != nil)
					return string (hd pl).anim.ms;
		return "";
	}
	if(prop == "\u0000follows") {	# (dom.js's scrollinto)
		laidout(r);
		return string layout->pagefollows(n);
	}
	if(prop == "\u0000density")	# (of the picture an image shows: dom.js)
		return string r.pg.density(n);
	if(prop == "\u0000ctm")	# (svg.js)
		return hctm(r, n);
	if(prop == "\u0000pathabs")	# (its d, from the origin throughout)
		return r.pg.pathabs(d.attr(n, "d"));
	if(prop == "\u0000seen")	# (dom.js's seenbox)
		return hseen(id, n);
	if(prop == "\u0000sizes")	# (observers.js)
		return hsizes(id, r, n);
	if(prefix(prop, "\u0000inter "))
		return hinter(r, n, prop[7:]);
	if(r.pg.asks != nil)
		laidout(r);	# (what a scroll timeline drives, by where things are)
	if(prefix(prop, "\u0000tl ")) {	# a timeline, and a range of it (animate.js's Tline)
		laidout(r);
		(tw, range) := (prop[len "\u0000tl ":], "");
		for(ti := 0; ti < len tw; ti++)
			if(tw[ti] == '\u001f') {
				(tw, range) = (tw[0:ti], tw[ti+1:]);
				break;
			}
		return r.pg.timeline(n, tw, range);
	}
	if(prop == "\u0000zoom") {	# by it and all round it (dom.js's zoomby)
		if(r.pg.computed == nil || n >= len r.pg.computed.st || r.pg.computed.st[n] == nil)
			return "1";
		return string r.pg.computed.st[n].zoom;
	}
	if(prop == "\u0000along") {	# how far along its scroll timeline (dom.js's scrollfinish)
		for(tl0 := r.pg.times; tl0 != nil; tl0 = tl tl0)
			if((hd tl0).n == n)
				return string (hd tl0).p;
		return "";
	}
	st: ref Style->St;
	ps := 0;
	pre := "";
	if(prefix(prop, "::")) {	# a pseudo-element's: its name, a blank, the property
		for(i := 2; i < len prop && prop[i] != ' '; i++)
			;
		which := prop[2:i];
		if(i < len prop)
			i++;
		pre = prop[0:i];
		prop = prop[i:];
		laidout(r);
		a: array of ref Style->St;
		if((c := r.pg.computed) != nil)
			case which {
			"before" =>	a = c.before;
			"after" =>	a = c.after;
			"marker" =>	a = c.marker;
			"first-letter" =>	a = c.firstletter;
			"first-line" =>	a = c.firstline;
			"placeholder" =>	a = c.placeholder;
			"selection" or "target-text" or "spelling-error" or "grammar-error" or "search-text" =>
				a = c.st;
			"backdrop" =>
				if(n < len c.st && c.st[n] != nil)
					st = c.st[n].backdrop;
			"checkmark" or "picker-icon" =>
				if(n < len c.st && c.st[n] != nil && (which == "checkmark") == (d.nodes[n].tag == Dom->Toption))
					st = c.st[n].pickicon;
			* =>
				if(prefix(which, "highlight("))
					a = c.st;
			}
		if(n < len a)
			st = a[n];
		if(st != nil && a == c.st) {
			# a highlight's: its own properties, currentcolor the element's
			es := st;
			st = es.selst;
			if(which != "selection") {
				st = nil;
				for(hl := es.hls; hl != nil; hl = tl hl)
					if((hd hl).t0 == which) {
						st = (hd hl).t1;
						break;
					}
			}
			if(st == nil) {
				st = ref *es;
				(st.bgcolor, st.bgexpr, st.decoration, st.textshadows) = (0, nil, 0, nil);
			} else if(st.color == Style->Ccurrent) {
				st = ref *st;
				st.color = es.color;
			}
		}
		if(st == nil && a != nil && a == c.st)
			;
		else if(st == nil && d.nodes[n].kind == Dom->Element) {
			# it has no box, and a style all the same
			if(pseid != id || psen != n || psegen != d.gen || psew != which || psec != c) {
				psest = nil;
				{
					psest = r.pg.pseudoof(n, which);
				} exception e {
				"*" =>
					sys->fprint(sys->fildes(2), "charon: styling a pseudo-element: %s\n", e);
				}
				(pseid, psen, psegen, psew, psec) = (id, n, d.gen, which, c);
				if(which == "scroll-marker" && !hasmarkers(r.pg, n))
					psest = nil;
			}
			st = psest;
		}
		if(st == nil) {
			if(which == "scroll-marker" && !hasmarkers(r.pg, n))
				return "";	# (in no scroller's group: there is none)
			if(prop == "content")
				case which {
				"before" or "after" =>	return "none";
				"marker" =>	return "normal";
				}
			# with no rule of its own: what it inherits
			if((c = r.pg.computed) == nil || n >= len c.st || c.st[n] == nil || which == "backdrop")
				return "";
			st = style->inherit(c.st[n]);
			if(which == "before" || which == "after")
				case c.st[n].display {
				Style->Dflex or Style->Dinlineflex or Style->Dgrid or Style->Dinlinegrid or Style->Dgridlanes or Style->Dinlinegridlanes =>
					st = ref *st;
					st.display = Style->Dblock;
				}
		}
		if(which == "marker")
			case prop {
			"display" =>
				if(!st.listinside)
					return "block";
			"content" =>
				if(st.cset & 4)
					return cssom->value(st, "list-style-image", 0, 0, 0);
				if(st.content == nil && !(st.cset & 2))
					return "normal";
			}
		ps = 3;
		case which {	# (as Box.pse)
		"before" =>	ps = 1;
		"after" =>	ps = 2;
		}
	} else if(d.gen == r.styled || d.gen == r.laidout || askedenough(r, id)) {
		c := r.pg.computed;
		if(c != nil && n < len c.st)
			st = c.st[n];
	} else {
		# changed since: this element's alone, not the document's
		{
			st = r.pg.stylefor(n);
			if(st != nil && r.pg.sized()) {
				laidout(r);
				if((c := r.pg.computed) != nil && n < len c.st && c.st[n] != nil)
					st = c.st[n];
			}
		} exception e {
		"*" =>
			sys->fprint(sys->fildes(2), "charon: styling after a script: %s\n", e);
		}
	}
	if(st == nil && !ps && d.nodes[n].kind == Dom->Element) {
		# in something not shown: it has a style all the same
		if(hidid != id || hidn != n || hidgen != d.gen) {
			hidst = nil;
			{
				hidst = r.pg.unshown(n);
			} exception e {
			"*" =>
				sys->fprint(sys->fildes(2), "charon: styling what is not shown: %s\n", e);
			}
			(hidid, hidn, hidgen) = (id, n, d.gen);
		}
		st = hidst;
	}
	if(st == nil)
		return "";
	if(st.unvis != nil)
		st = st.unvis;
	if(prefix(prop, "--"))
		return r.pg.custom(st, prop, 't');
	if(prop == "\u0000customs")
		return r.pg.custom(st, "", 'n');
	if(!ps && (prop == "fill" || prop == "stroke" || prop == "opacity") && d.nodes[n].ns == Dom->SVG)
		for(a := n; a != 0 && d.nodes[a].ns == Dom->SVG; a = d.nodes[a].parent) {
			if(d.attr(a, prop) != "" && !prefix(d.nodes[a].name, "animate") && d.nodes[a].name != "set")
				return otherwise(r, id, n, st, pre, prop);	# (an attribute the drawing reads)
			if(prop == "opacity")
				break;
		}
	# a grid's track listing is its used one (Grid 2 §7.2.6)
	if(!ps && (prop == "grid-template-columns" || prop == "grid-template-rows")) {
		laidout(r);
		for(l := r.pg.boxes(n); l != nil; l = tl l)
			if(!pseudo(r.pg, n, hd l) && (hd l).kind != Layout->Kinline) {
				v := layout->gridlisting(hd l, prop == "grid-template-columns", page->dpr() * st.zoom);
				if(v != nil)
					return v;
				break;
			}
	}
	cssom->init(style, css, page->dpr() * st.zoom);	# (values are given in its own px)
	if(prop == "") {	# their names
		if(everyname != nil)
			return everyname;
		v0 := "";
		for(nl := decl->names(); nl != nil; nl = tl nl)
			if(decl->longhands(hd nl) == nil && hd nl != "all")
				v0 += " " + hd nl;
		return everyname = v0[1:];
	}
	if(!ps && (prop == "width" || prop == "height") && d.nodes[n].ns == Dom->SVG && svggeom(d.nodes[n].name, prop) && boxesof(r, n) == nil) {
		gv := cssom->value(st, prop, 0, 0, 0);
		if(gv == "auto" && d.hasattr(n, prop))
			gv = otherwise(r, id, n, st, pre, prop);
		if(gv == "auto" && d.hasattr(n, prop) == 0 && !svgdrawn(r, d, n) || gv != "auto" && !svgdrawn(r, d, n))
			return gv;
		if(gv == "auto")
			return "0px";
		if(gv != "" && gv[len gv - 1] == '%') {
			(pw, ph) := svgport(d, n);
			if(prop == "height")
				pw = ph;
			return cssom->length(real gv[0:len gv - 1] * pw / 100.0);
		}
		return gv;
	}
	(w, h) := (0, 0);
	if(!ps && prefix(prop, "margin") && (ms := anchored(r, n, st, ps)) != nil)
		st = ms;	# (a fallback's own, position-try-004)
	if(!asis && !ps && st != nil && (prefix(prop, "padding-") || prefix(prop, "margin-") || prefix(prop, "inset-")))
		prop = cssom->physical(st, prop);
	if((!asis || st != nil && st.anch != 0) && (!ps || st != nil && st.position != Style->Pstatic || prop == "width" || prop == "height") && haslayout(prop) && (u := used(r, n, st, prop, ps)) != nil)
		return u;
	if(prop == "display" && (pre == "::first-letter " || pre == "::first-line ") && st != nil && st.display != Style->Dnone) {
		if(pre == "::first-letter " && st.float != Style->Fnone)	# (display is not for these: Pseudo 4 2)
			return "block";
		return "inline";
	}
	case prop {
	"appearance" =>
		case dom->tagname(d.nodes[n].tag) {
		"input" or "button" or "select" or "textarea" or "meter" or "progress" =>
			;
		* =>
			return otherwise(r, id, n, st, pre, prop);
		}
	"columns" or "flex-flow" or "grid-area" or "grid-template" or "grid" or "font-kerning" or "position-visibility" or
	"break-before" or "break-after" or "break-inside" or "page-break-before" or "page-break-after" or "page-break-inside" =>
		return otherwise(r, id, n, st, pre, prop);	# (as a declaration says it)
	"font-size-adjust" =>
		if(st.fsadjkind >= 0 && st.fsadj < 0.0) {
			(nt, w1) := sys->tokenize(otherwise(r, id, n, st, pre, prop), " ");
			u = cssom->num(layout->fsaspect(st));
			if(nt == 2)
				return hd w1 + " " + u;
			return u;
		}
	"max-width" or "max-height" or "max-inline-size" or "max-block-size" =>
		if((as := anchored(r, n, st, ps)) != nil)
			return cssom->value(as, prop, 0, 0, ps);
	"min-width" or "min-height" or "min-inline-size" or "min-block-size" =>
		if((as := anchored(r, n, st, ps)) != nil)
			st = as;
		# auto is a flex or grid item's; anything else's comes to nothing
		if((u := cssom->value(st, prop, 0, 0, ps)) != "auto")
			return u;
		c := r.pg.computed;
		if(st.display == Style->Dnone)
			return "0px";
		q := d.nodes[n].parent;
		while(!ps && c != nil && q > 0 && q < len c.st && c.st[q] != nil && c.st[q].display == Style->Dcontents)
			q = d.nodes[q].parent;
		if(!ps && c != nil && q > 0 && q < len c.st && c.st[q] != nil)
			case c.st[q].display {
			Style->Dflex or Style->Dinlineflex or Style->Dgrid or Style->Dinlinegrid or Style->Dgridlanes or Style->Dinlinegridlanes =>
				return u;
			}
		return "0px";
	}
	if(prop == "transform" && st.translated || prop == "transform-origin" || prop == "perspective-origin")
		(w, h) = borderbox(r, n);
	if((prop == "transform" && st.translated || prop == "transform-origin") && !ps && d.nodes[n].ns == Dom->SVG && (sb := r.pg.svgrefbox(n, st)) != nil)
		(w, h) = (int (sb[0] * page->dpr() * st.zoom), int (sb[1] * page->dpr() * st.zoom));
	if((v := cssom->value(st, prop, w, h, ps)) != "" || ps) {
		case prop {
		"clip-path" or "shape-outside" or "offset-path" =>
			# (as it would be written: a path's data, what goes unsaid)
			(ok, t, nil) := decl->declare(prop, v);
			if(ok && t != nil)
				return t;
		}
		if(v == "" && decl->name(prop) != nil)	# (what is not kept for one)
			return otherwise(r, id, n, st, pre, prop);
		return v;
	}
	return otherwise(r, id, n, st, pre, prop);
}

# The computed value of a property the engine keeps nowhere, as nothing
# it draws depends on it: what is declared of it
# whether p is a geometry property an svg element of that name has an
# attribute for (SVG 2 §8)
svggeom(name, p: string): int
{
	case p {
	"x" or "y" =>	return name == "svg" || name == "rect" || name == "image" || name == "foreignObject" || name == "use";
	"width" or "height" =>	return name == "rect" || name == "image" || name == "foreignObject";
	"rx" or "ry" =>	return name == "rect" || name == "ellipse";
	"cx" or "cy" =>	return name == "circle" || name == "ellipse";
	"r" =>	return name == "circle";
	"d" =>	return name == "path";
	}
	return 0;
}

# whether n, of an svg, is drawn where it is
svgdrawn(r: ref Realm, d: ref Doc, n: int): int
{
	c := r.pg.computed;
	for(; n != 0 && d.nodes[n].kind == Dom->Element; n = d.nodes[n].parent) {
		if(d.nodes[n].ns == Dom->SVG)
			case d.nodes[n].name {
			"defs" or "symbol" or "clipPath" or "mask" or "pattern" or "marker" or "linearGradient" or "radialGradient" or "filter" =>
				return 0;
			}
		if(c != nil && (n >= len c.st || c.st[n] == nil || c.st[n].display == Style->Dnone))
			return 0;
	}
	return 1;
}

# the size percentages of what is in an svg are of, as its attributes say
svgport(d: ref Doc, n: int): (real, real)
{
	(w, h) := (300.0, 150.0);
	for(n = d.nodes[n].parent; n != 0; n = d.nodes[n].parent)
		if(d.nodes[n].ns == Dom->SVG && d.nodes[n].name == "svg") {
			(nil, l) := sys->tokenize(d.attr(n, "viewBox"), " ,\t\n");
			if(len l == 4)
				return (real hd tl tl l, real hd tl tl tl l);
			(x, y) := (d.attr(n, "width"), d.attr(n, "height"));
			if(x != "" && x[len x - 1] != '%')
				w = real x;
			if(y != "" && y[len y - 1] != '%')
				h = real y;
			break;
		}
	return (w, h);
}

# a list with commas, each item that is a made b
swapped(v, a, b: string): string
{
	s := "";
	for((nil, l) := sys->tokenize(v, ","); l != nil; l = tl l) {
		t := hd l;
		while(len t > 0 && t[0] == ' ')
			t = t[1:];
		if(t == a)
			t = b;
		s += ", " + t;
	}
	if(s == "")
		return s;
	return s[2:];
}

otherwise(r: ref Realm, id, n: int, st: ref Style->St, pre, prop: string): string
{
	which := "";	# (a pseudo-element's name, pre being ::it and a blank)
	if(pre != "")
		which = pre[2:len pre - 1];
	if((p := decl->name(prop)) == nil)
		return "";
	if(p != prop)
		return hcomputed(id, n, pre + p);
	if((ll := decl->longhands(p)) != nil) {
		a := array[len ll] of string;
		for(i := 0; ll != nil; (i, ll) = (i+1, tl ll))
			if((a[i] = hcomputed(id, n, pre + hd ll)) == "")
				return "";
		if(p == "animation") {
			# its durations of nothing go unsaid but where there is a delay
			a[0] = swapped(a[0], "0s", "auto");
			(nil, tl1) := sys->tokenize(decl->assemble(p, a), ",");
			s := "";
			for(; tl1 != nil; tl1 = tl tl1) {
				t := hd tl1;
				while(len t > 0 && t[0] == ' ')
					t = t[1:];
				if(prefix(t, "auto "))
					t = "0s " + t[5:];
				s += ", " + t;
			}
			if(s != "")
				s = s[2:];
			return s;
		}
		return decl->assemble(p, a);
	}
	(v, inh) := decl->initial(p);
	if(p == "overlay" && pre == "") {
		d := r.pg.doc;	# in the top layer
		if(d.hasattr(n, "\u0000modal") || d.hasattr(n, Dom->FULLSCREEN) || d.hasattr(n, "popover") && d.hasattr(n, Dom->POPOPEN))
			return "auto";
		return "none";
	}
	{
		(nm, t) := r.pg.declared(n, which, p :: decl->shorthands(p), inh);
		if(nm != nil && (nm = decl->name(nm)) != nil) {
			(ok, nil, l) := decl->declare(nm, t);
			for(; ok && l != nil; l = tl l)
				if((hd l).t0 == p && (hd l).t1 != "")	# (a system font's say nothing of themselves)
					v = (hd l).t1;
		} else if(pre == "" && r.pg.doc.nodes[n].ns == Dom->SVG && svggeom(r.pg.doc.nodes[n].name, p))
			case p {
			"x" or "y" or "cx" or "cy" or "r" or "d" or "width" or "height" or "rx" or "ry" =>
				# its presentation attribute (SVG 2 §6.6)
				if((av := r.pg.doc.attr(n, p)) != "") {
					if(p == "d")
						av = "path(\"" + av + "\")";
					else if((c := av[len av - 1]) >= '0' && c <= '9' || c == '.')
						av += "px";
					(ok, nil, l) := decl->declare(p, av);
					for(; ok && l != nil; l = tl l)
						if((hd l).t0 == p)
							v = (hd l).t1;
				}
			}
		if(r.pg.doc.nodes[n].ns == Dom->SVG && p != "d" && svggeom(r.pg.doc.nodes[n].name, p)) {
			# (its em and the like as pixels)
			tk := css->tokenize(v);
			if(len tk == 1 && tk[0].kind == Css->Kdimension && tk[0].s != "px" && (u := hcomputed(id, n, "\u0000px " + v)) != "")
				return cssom->length(real u);
		}
	} exception e {
	"*" =>
		sys->fprint(sys->fildes(2), "charon: what is declared of %s: %s\n", p, e);
	}
	if(p == "d" && len v > 8 && v[0:6] == "path(\"" && v[len v - 2:] == "\")")
		return "path(\"" + r.pg.pathabs(v[6:len v - 2]) + "\")";
	case p {
	"fill-opacity" or "stroke-opacity" or "stop-opacity" or "flood-opacity" =>
		if(real v < 0.0)
			v = "0";
		else if(real v > 1.0)
			v = "1";
	"stroke-width" or "stroke-dashoffset" or "rx" or "ry" or "r" =>
		tk := css->tokenize(v);
		if(len tk == 1 && tk[0].kind == Css->Knumber)
			return cssom->length(tk[0].n);
	}
	if(prefix(p, "animation-range-") && contains(v, "%") && contains(v, "(")) {
		# a calc() of percentages alone is one (Values 4 10.13)
		tk := css->tokenize(v);
		o := "";
		for(i := 0; i < len tk; i++) {
			t := css->tostring(tk[i:i+1]);
			if(tk[i].kind == Css->Kfunction && contains(t, "%") &&
			   (z := r.pg.lengthof(n, css->tostring(perpx(tk[i:i+1], 0.0)))) != "" && real z == 0.0 &&
			   (z = r.pg.lengthof(n, css->tostring(perpx(tk[i:i+1], 1.0)))) != "")
				t = string (real z) + "%";
			o += t;
		}
		v = o;
		(ok, nil, l) := decl->declare(p, v);	# (entry 0% is entry)
		for(; ok && l != nil; l = tl l)
			if((hd l).t0 == p && (hd l).t1 != "")
				v = (hd l).t1;
	}
	if(p == "animation-duration" && hcomputed(id, n, pre + "animation-timeline") == "auto")
		return swapped(v, "auto", "0s");	# (Animations 2 4.2: as it was before there were timelines)
	if(p == "stroke-dasharray" && v != "none") {	# (its numbers are px)
		s := "";
		tk := css->tokenize(v);
		for(i := 0; i < len tk; i++)
			if(tk[i].kind == Css->Knumber)
				s += ", " + cssom->length(tk[i].n);
			else if(tk[i].kind != Css->Kws && tk[i].kind != Css->Kcomma)
				s += ", " + css->tostring(tk[i:i+1]);
		if(s != "")
			return s[2:];
	}
	if(len p > 6 && p[len p - 6:] == "-color" || p == "fill" || p == "stroke") {
		tk := css->tokenize(v);
		(ok, c) := style->color(tk);
		if(len tk == 1 && ok) {
			if((x := style->exactcolour(tk[0], st.color)) != nil && (e := style->exacttext(x)) != nil)
				return e;
			return cssom->colour(st, c);
		}
	}
	return v;
}

# v with each percentage k pixels for each of it
perpx(v: array of ref Css->Tok, k: real): array of ref Css->Tok
{
	r := array[len v] of ref Css->Tok;
	for(i := 0; i < len v; i++) {
		r[i] = ref *v[i];
		if(v[i].kind == Css->Kpercent)
			(r[i].kind, r[i].s, r[i].n, r[i].raw) = (Css->Kdimension, "px", v[i].n * k, nil);
		else if(v[i].kids != nil)
			r[i].kids = perpx(v[i].kids, k);
	}
	return r;
}

psec: ref Style->Computed;
(pseid, psen, psegen) := (0, 0, 0);	# the last pseudo-element with no box asked about
psew: string;
psest: ref Style->St;

# the used paddings and margins, each top, right, bottom and left as the
# page has them, of a box laid out turned: which side of it is which is
# told by its style, turned with it (layout's xpose); nil if it is not
sidesof(b: ref Box, st: ref Style->St): array of int
{
	t := b.st;
	from := array[] of {st.pt, st.pr, st.pb, st.pl, st.mt, st.mr, st.mb, st.ml};
	have := array[] of {t.pt, t.pr, t.pb, t.pl, t.mt, t.mr, t.mb, t.ml};
	used := array[] of {b.pt, b.pr, b.pb, b.pl, b.mt, b.mr, b.mb, b.ml};
	turns := array[] of {
		array[] of {1, 2, 3, 0},	# its top the page's right, ...
		array[] of {3, 2, 1, 0},
		array[] of {1, 0, 3, 2},
		array[] of {3, 0, 1, 2},
	};
	for(i := 0; i < len turns; i++) {
		r := array[8] of int;
		for(k := 0; k < 8; k++) {
			j := turns[i][k & 3] + (k & 4);
			(x, y) := (have[k], from[j]);
			if(x.kind != y.kind || x.px != y.px || x.pct != y.pct)
				break;
			r[j] = used[k];
		}
		if(k == 8)
			return r;
	}
	return nil;
}

haslayout(prop: string): int
{
	case prop {
	"width" or "height" or "inline-size" or "block-size" or "top" or "right" or "bottom" or "left" or
	"margin-top" or "margin-right" or "margin-bottom" or "margin-left" or "margin" or "inset" or
	"padding-top" or "padding-right" or "padding-bottom" or "padding-left" or "padding" =>
		return 1;
	}
	return 0;
}

borderbox(r: ref Realm, n: int): (int, int)
{
	laidout(r);
	for(l := boxesof(r, n); l != nil; l = tl l)
		if(!pseudo(r.pg, n, hd l))
			return ((hd l).w, (hd l).h);
	return (0, 0);
}

# n's boxes in the page, or in the canvas that draws it
boxesof(r: ref Realm, n: int): list of ref Box
{
	l := r.pg.boxes(n);
	if(l == nil && (root := page->drawnroot(r.pg, n)) != nil)
		l = page->drawnboxes(r.pg, root, n);
	return l;
}

# whether a length is one without layout
absolute(l: Style->Len): int
{
	return l.kind == Style->Lpx && l.pct == 0.0;
}

# A property whose resolved value is the used one while the element has
# a box (CSSOM 1 §9): its size, its margins and padding, and a
# positioned box's insets.  nil when the computed value will do.
used(r: ref Realm, n: int, st: ref Style->St, prop: string, pse: int): string
{
	if(r.pg.skipped != nil || !(r.pg.cisautos() & 4))
		return used0(r, n, st, prop, pse);
	laidout(r);
	on := r.pg.unskip(n);
	{
		a := used0(r, n, st, prop, pse);
		if(on)
			r.pg.reskip();
		return a;
	} exception e {
	"*" =>
		if(on)
			r.pg.reskip();
		raise e;
	}
}

used0(r: ref Realm, n: int, st: ref Style->St, prop: string, pse: int): string
{
	if(prop == "margin" || prop == "padding" || prop == "inset") {
		a := array[4] of string;
		for(i := 0; i < 4; i++) {
			p := prop + "-" + sidenames[i];
			if(prop == "inset")
				p = sidenames[i];
			if((a[i] = used(r, n, st, p, pse)) == nil)
				a[i] = cssom->value(st, p, 0, 0, 0);
		}
		if(a[3] != a[1])
			return a[0] + " " + a[1] + " " + a[2] + " " + a[3];
		if(a[2] != a[0])
			return a[0] + " " + a[1] + " " + a[2];
		if(a[1] != a[0])
			return a[0] + " " + a[1];
		return a[0];
	}
	case prop {
	"inline-size" =>
		prop = "width";
		if(st.wmode != Style->WMhtb)
			prop = "height";
	"block-size" =>
		prop = "height";
		if(st.wmode != Style->WMhtb)
			prop = "width";
	"margin-top" =>
		if(absolute(st.mt))
			return nil;
	"margin-right" =>
		if(absolute(st.mr))
			return nil;
	"margin-bottom" =>
		if(absolute(st.mb))
			return nil;
	"margin-left" =>
		if(absolute(st.ml))
			return nil;
	"padding-top" =>
		if(absolute(st.pt))
			return nil;
	"padding-right" =>
		if(absolute(st.pr))
			return nil;
	"padding-bottom" =>
		if(absolute(st.pb))
			return nil;
	"padding-left" =>
		if(absolute(st.pl))
			return nil;
	"top" or "right" or "bottom" or "left" =>
		if(st.position == Style->Pstatic)
			return nil;
	}
	laidout(r);
	b: ref Box;
	for(l := boxesof(r, n); l != nil; l = tl l)
		if(!pse && !pseudo(r.pg, n, hd l) || pse && ((hd l).st == st ||
		   pse <= 2 && (hd l).pse == pse && (hd l).kind != Layout->Ktext)) {	# (one placed by an anchor or a fallback has a style of its own)
			b = hd l;
			break;
		}
	if(b == nil)
		return nil;
	case prop {
	"width" or "height" =>
		if(b.kind == Layout->Kinline || st.ruby == Style->RBtext && r.pg.doc.nodes[n].tag != Dom->Tfieldset)
			return nil;	# (they do not apply to one)
		if(b.kind == Layout->Kmarker) {
			(mw, mh) := layout->markersize(b);
			if(mw < 0)
				return nil;
			if(prop == "height")
				mw = mh;
			return cssom->length(real mw);
		}
		(v, vh) := (b.w, b.h);
		for(t := b; t != nil; t = shellof(r.pg.root, t)) {	# turned as often as what it is in is
			while(t.parent != nil)
				t = t.parent;
			if(t == r.pg.root)
				break;
			if(shellof(r.pg.root, t) != nil)
				(v, vh) = (vh, v);
		}
		if(prop == "height")
			v = vh;
		vh = v;	# (its border box's)
		if(!st.borderbox) {
			(pt, pr, pb, pl) := (b.pt, b.pr, b.pb, b.pl);
			if(b.st.xposed && (sd := sidesof(b, st)) != nil)
				(pt, pr, pb, pl) = (sd[0], sd[1], sd[2], sd[3]);
			else if(b.st.xposed || st.wmode != Style->WMhtb)	# laid out turned: its sides are not the page's
				(pt, pr, pb, pl) = (int st.pt.resolve(0.0), int st.pr.resolve(0.0), int st.pb.resolve(0.0), int st.pl.resolve(0.0));
			if(prop == "height")
				v -= pt + pb + st.bt + st.bb;
			else
				v -= pl + pr + st.bl + st.br;
			if(v < 0)
				v = 0;
		}
		if(prop == "height" && st.height.kind == Style->Lpx && st.height.pct == 0.0 && st.height.e == nil &&
		   st.height.px - real v < 1.0 && real v - st.height.px < 1.0)
			return cssom->length(st.height.px);	# (laid out in whole pixels)
		if(prop == "height" && st.height.kind == Style->Lpx && st.height.pct != 0.0 && st.position == Style->Pstatic && st.wmode == Style->WMhtb &&
		   b.orth == nil && (cb := b.parent) != nil && cb.kind == Layout->Kblock && cb.st != nil) {
			x := st.height.resolve(real (cb.h - cb.st.bt - cb.st.bb - cb.pt - cb.pb));
			if(x - real v < 0.6 && real v - x < 0.6)
				return cssom->length(x);
		}
		z := b.zw;
		if(prop == "height")
			z = b.zh;
		if(v > 0 && b.orth == nil && st.wmode == Style->WMhtb && !b.st.xposed && z != 0.0 &&
		   (zl := pick2(prop == "width", st.width, st.height)).e != nil && zl.e.op == 'z') {
			z -= real vh;
			if(z > -0.6 && z < 0.6)
				return cssom->length(real v + z);	# (as calc-size() had it)
		}
		f := 0.0;
		if(prop == "width" && v > 0 && v < b.w + 1 && b.orth == nil && st.wmode == Style->WMhtb && !b.st.xposed)
			f = layout->widthfrac(b);	# (a script that sets it again has what it had: compute-kind-widget-no-fallback-props-001)
		return cssom->length(real v + f);
	"margin-top" or "margin-right" or "margin-bottom" or "margin-left" or "padding-top" or "padding-right" or "padding-bottom" or "padding-left" =>
		if(b.orth != nil && prop[0] == 'p')
			b = b.orth;	# (its shell has none)
		if(b.st.xposed && (sd := sidesof(b, st)) != nil) {
			i := 0;
			case prop[len prop - 3:] {
			"ght" =>	i = 1;
			"tom" =>	i = 2;
			"eft" =>	i = 3;
			}
			if(prop[0] == 'm')
				i += 4;
			return cssom->length(real sd[i]);
		}
		if((f := pctexact(r, b, st, prop)) >= 0.0)
			return cssom->length(f);
	}
	case prop {
	"margin-top" =>	return cssom->length(real b.mt);
	"margin-right" =>
		if(st.mr.kind == Style->Lauto && (f := besidefloats(b, 0)) > 0 && f > b.mr)
			return cssom->length(real f);
		return cssom->length(real b.mr);
	"margin-bottom" =>	return cssom->length(real b.mb);
	"margin-left" =>
		if(st.ml.kind == Style->Lauto && (f := besidefloats(b, 1)) > 0 && f > b.ml)
			return cssom->length(real f);
		return cssom->length(real b.ml);
	"padding-top" =>	return cssom->length(real b.pt);
	"padding-right" =>	return cssom->length(real b.pr);
	"padding-bottom" =>	return cssom->length(real b.pb);
	"padding-left" =>	return cssom->length(real b.pl);
	}
	# the insets
	(me, other) := insetsof(st, prop);
	if(b.ast != nil && !b.st.xposed) {
		# where it was placed: auto is 0 in a position-area or with
		# anchor-center, and a fallback's are its own
		(rm, ro) := insetsof(b.st, prop);
		if(b.tried > 0)
			(me, other) = (rm, ro);
		else if(me.isauto() && absolute(rm))
			return "0px";
	}
	if(absolute(me)) {
		if(b.ast != nil && b.tried > 0 && !b.st.xposed)
			return cssom->length(me.px);
		return nil;
	}
	horiz := prop == "left" || prop == "right";
	if(st.position == Style->Psticky) {
		# of the scroll container it sticks to, within its padding
		if(me.isauto())
			return nil;
		(w, h) := (r.pg.env.width, r.pg.env.height);
		for(p := above(r.pg.root, b); p != nil; p = above(r.pg.root, p))
			if(p.node > 0 && p.st != nil && (ps := r.pg.stylefor(p.node)) != nil &&
			   (ps.overflowx == Style->Ohidden || ps.overflowx == Style->Oscroll || ps.overflowx == Style->Oauto ||
			    ps.overflowy == Style->Ohidden || ps.overflowy == Style->Oscroll || ps.overflowy == Style->Oauto)) {
				q := onpage(r.pg.root, p);
				w = q.dx() - (ps.bl + ps.br) - int (ps.pl.resolve(0.0) + ps.pr.resolve(0.0));
				h = q.dy() - (ps.bt + ps.bb) - int (ps.pt.resolve(0.0) + ps.pb.resolve(0.0));
				break;
			}
		if(horiz)
			return cssom->length(me.resolve(real w));
		return cssom->length(me.resolve(real h));
	}
	if(st.position == Style->Prelative) {
		cb := above(r.pg.root, b);
		if(cb == nil)
			return nil;
		while(cb.node <= 0 && above(r.pg.root, cb) != nil)	# (one made for it, or for its turning)
			cb = above(r.pg.root, cb);
		if(cb.st != nil && (cb.st.xposed || cb.st.wmode != Style->WMhtb || b.parent == nil || b.st.xposed) && cb.node > 0 && (ps := r.pg.stylefor(cb.node)) != nil) {
			# (laid out turned: as it is on the page)
			q := onpage(r.pg.root, cb);
			size := q.dy() - ps.bt - ps.bb - int (ps.pt.resolve(0.0) + ps.pb.resolve(0.0));
			if(horiz)
				size = q.dx() - ps.bl - ps.br - int (ps.pl.resolve(0.0) + ps.pr.resolve(0.0));
			if(!me.isauto())
				return cssom->length(me.resolve(real size));
			if(!other.isauto())
				return cssom->length(-other.resolve(real size));
			return "0px";
		}
		basis := cb.h - cb.pt - cb.pb;
		if(horiz)
			basis = cb.w - cb.pl - cb.pr;
		if(cb.st != nil) {
			if(horiz)
				basis -= cb.st.bl + cb.st.br;
			else
				basis -= cb.st.bt + cb.st.bb;
		}
		if(!me.isauto())
			return cssom->length(me.resolve(real basis));
		if(!other.isauto())
			return cssom->length(-other.resolve(real basis));
		return "0px";
	}
	# absolute or fixed: from the containing block's padding box, both as
	# they are on the page (either may be laid out turned)
	cr := Draw->Rect((0, 0), (r.pg.env.width, r.pg.env.height));
	p := above(r.pg.root, b);
	if(b.cbarea != nil && b.parent != nil) {
		cr = (*b.cbarea).addpt((absx(b.parent), absy(b.parent)));
		if((l := physrects(r.pg.root, b.parent, cr)) != nil)
			cr = hd l;
		p = nil;
	}
	for(; p != nil; p = above(r.pg.root, p))
		if(p.node > 0 && (p.node != n || pse && p.pse == 0) && p.st != nil && (layout->isfixedcb(p.st) || st.position == Style->Pabsolute && (p.st.position != Style->Pstatic || p.st.ctx & Style->SCabs)) &&
		   (ps := r.pg.stylefor(p.node)) != nil) {
			cr = onpage(r.pg.root, p);
			cr = Draw->Rect((cr.min.x + ps.bl, cr.min.y + ps.bt), (cr.max.x - ps.br, cr.max.y - ps.bb));
			break;
		}
	basis := cr.dy();
	if(horiz)
		basis = cr.dx();
	if(!me.isauto() && (me.e == nil || !style->hasanchorfn(me.e)))	# (an anchor's is where it was put)
		return cssom->length(me.resolve(real basis));
	q := onpage(r.pg.root, b);
	(mt, mr, mb, ml) := (usedmargin(st.mt, b.mt), usedmargin(st.mr, b.mr), usedmargin(st.mb, b.mb), usedmargin(st.ml, b.ml));
	case prop {
	"top" =>	return cssom->length(real (q.min.y - mt - cr.min.y));
	"left" =>	return cssom->length(real (q.min.x - ml - cr.min.x));
	"bottom" =>	return cssom->length(real (cr.max.y - q.max.y - mb));
	}
	return cssom->length(real (cr.max.x - q.max.x - mr));
}

# the inset prop of st, and the one across from it
insetsof(st: ref Style->St, prop: string): (Style->Len, Style->Len)
{
	case prop {
	"bottom" =>	return (st.bottom, st.top);
	"left" =>	return (st.left, st.right);
	"right" =>	return (st.right, st.left);
	}
	return (st.top, st.bottom);
}

# the style of n with its anchor functions worked out, if it has any
anchored(r: ref Realm, n: int, st: ref Style->St, pse: int): ref Style->St
{
	if(pse || st == nil || st.anch == 0)
		return nil;
	laidout(r);
	for(l := boxesof(r, n); l != nil; l = tl l)
		if(!pseudo(r.pg, n, hd l)) {
			if((hd l).ast == nil || (hd l).st.xposed)
				return nil;
			return (hd l).st;
		}
	return nil;
}

pick2(c: int, a, b: Style->Len): Style->Len
{
	if(c)
		return a;
	return b;
}

# from a block beside floats to its containing block's edge, which an auto
# margin there is as it is told; 0 for any other box
besidefloats(b: ref Box, left: int): int
{
	q := b.parent;
	if(q == nil || q.kind != Layout->Kblock || q.orth != nil || b.orth != nil || q.st == nil || q.st.wmode != Style->WMhtb || b.st.float != Style->Fnone ||
	   b.st.position == Style->Pabsolute || b.st.position == Style->Pfixed)
		return 0;
	if(b.st.position == Style->Prelative)
		return 0;
	if(left)
		return b.x - q.bl - q.pl;
	return q.w - q.br - q.pr - b.x - b.w;
}

usedmargin(l: Style->Len, m: int): int
{
	if(absolute(l))
		return int l.px;
	return m;
}

# a padding or margin that is a percentage of an ordinary block's width, to the
# 64th of a pixel: what it is laid out with is that to the pixel.  Less
# than 0 where it is not to be told
pctexact(r: ref Realm, b: ref Box, st: ref Style->St, prop: string): real
{
	v: int;
	l: Style->Len;
	case prop {
	"padding-top" =>	(l, v) = (st.pt, b.pt);
	"padding-right" =>	(l, v) = (st.pr, b.pr);
	"padding-bottom" =>	(l, v) = (st.pb, b.pb);
	"padding-left" =>	(l, v) = (st.pl, b.pl);
	"margin-top" =>	(l, v) = (st.mt, b.mt);
	"margin-right" =>	(l, v) = (st.mr, b.mr);
	"margin-bottom" =>	(l, v) = (st.mb, b.mb);
	"margin-left" =>	(l, v) = (st.ml, b.ml);
	* =>	return -1.0;
	}
	if(st.position == Style->Pabsolute || st.position == Style->Pfixed || b.orth != nil || l.isauto())
		return -1.0;
	cb := above(r.pg.root, b);
	if(cb == nil || cb.st == nil || cb.kind != Layout->Kblock || cb.orth != nil || cb.st.xposed || cb.st.wmode != Style->WMhtb)
		return -1.0;
	w := l.resolve(real (cb.w - cb.pl - cb.pr - cb.st.bl - cb.st.br));
	if(w < 0.0 || w - real v >= 1.0 || w - real v <= -1.0)
		return -1.0;
	return real (int (w * 64.0 - 0.5)) / 64.0;	# (the conversion rounds)
}

# the box b is laid out in
above(root, b: ref Box): ref Box
{
	if(b.parent != nil)
		return b.parent;
	if(b == root)
		return nil;
	return shellof(root, b);
}

# a box's border box on the page
onpage(root, b: ref Box): Draw->Rect
{
	(x, y) := (absx(b), absy(b));
	q := Draw->Rect((x, y), (x + b.w, y + b.h));
	if((l := physrects(root, b, q)) != nil)
		return hd l;
	return q;
}

sidenames := array[] of {"top", "right", "bottom", "left"};

hmedia(id: int, query: string): int
{
	r := realmbyid(id);
	if(r == nil)
		return 0;
	return style->mediamatch(css->tokenize(query), r.pg.env);
}

sels(r: ref Realm, sel: string): array of ref Css->Sel
{
	n := 0;
	for(l := r.sels; l != nil; l = tl l) {
		if((hd l).t0 == sel)
			return (hd l).t1;
		n++;
	}
	a := css->parsesels(sel);
	if(a == nil)
		return nil;
	if(n >= 64)
		r.sels = nil;
	r.sels = (sel, a) :: r.sels;
	return a;
}

matchsels(r: ref Realm, n: int, a: array of ref Css->Sel, scope: int): int
{
	d := r.pg.doc;
	if(d.nodes[n].kind != Dom->Element)
		return 0;
	for(i := 0; i < len a; i++)
		if(a[i].pseudo == nil && style->match(d, n, a[i], r.pg.env, scope))	# (a pseudo-element is no element)
			return 1;
	return 0;
}

hmatch(id, n: int, sel: string, scope: int): int
{
	r := realmbyid(id);
	if(r == nil || n <= 0 || n >= r.pg.doc.n)
		return 0;
	a := sels(r, sel);
	if(a == nil)
		return -1;
	if(scope < 0 || scope >= r.pg.doc.n || r.pg.doc.nodes[scope].kind != Dom->Element)
		scope = 0;
	if(r.pg.state != nil && contains(sel, ":target-")) {	# (as the page is laid out and scrolled)
		laidout(r);
		style->setstate(r.pg.state);
	}
	return matchsels(r, n, a, scope);
}

hselect(id, root: int, sel: string, all: int): (int, list of int)
{
	r := realmbyid(id);
	if(r == nil)
		return (0, nil);
	a := sels(r, sel);
	if(a == nil)
		return (-1, nil);
	d := r.pg.doc;
	scope := root;
	if(d.nodes[root].kind != Dom->Element)
		scope = 0;
	found: list of int;
	for(n := d.nodes[root].first; n != 0; n = nextin(d, n, root))
		if(matchsels(r, n, a, scope)) {
			if(!all)
				return (1, n :: nil);
			found = n :: found;
		}
	l: list of int;
	for(; found != nil; found = tl found)
		l = hd found :: l;
	return (1, l);
}

hparse(id: int, markup: string, whole: int): ref Doc
{
	r := realmbyid(id);
	url := "";
	if(r != nil)
		url = r.pg.url;
	if(whole == 2)
		return html->parsexml(array of byte markup, "utf-8", url);
	if(whole == 3)
		return html->parsescriptless(markup, url);
	if(whole && whole != 4)
		return html->parsestring(markup, url);
	d: ref Doc;
	if(whole == 4)
		d = html->parsescriptless("<!DOCTYPE html><body>" + markup, url);
	else
		d = html->parsestring("<!DOCTYPE html><body>" + markup, url);
	for(i := 1; i < d.n; i++)	# (a fragment's form is in no document, and has only what is in it: html.b's informof)
		if(d.nodes[i] != nil && d.hasattr(i, "\u0000form"))
			d.delattr(i, "\u0000form");
	return d;
}

# the page's parse gone on with (html.m's resume and what follows it); op
# 0 takes it up at script n, 5 says the page is parsed
hlive(id, op, n: int, s: string): int
{
	r := realmbyid(id);
	if(r == nil)
		return -2;
	d := r.pg.doc;
	case op {
	0 =>
		if(r.live == 0)
			r.live = html->resume(d, n);
		d.src = nil;
		return r.live;
	1 =>
		return html->write(r.live, n, s);
	2 =>
		html->ended(r.live, n);
		return 0;
	3 =>
		return html->more(r.live);
	4 =>
		return html->isopen(r.live, n);
	5 =>
		html->stop(r.live);
		d.src = nil;
		return 0;
	}
	return -2;
}

# markup as the content of an element of that name (html.m's parsefragment)
hfragment(id: int, markup, name: string, ns, flags: int, enc: string): ref Doc
{
	r := realmbyid(id);
	url := "";
	if(r != nil)
		url = r.pg.url;
	return html->parsefragment(markup, url, name, ns, flags, enc);
}

hviewport(id: int): (int, int, int, int)
{
	r := realmbyid(id);
	if(r == nil)
		return (0, 0, 0, 0);
	return (cssn(r.s.width), cssn(r.s.height), cssn(r.s.scrollx), cssn(r.s.scroll));
}

# (n the root: the viewport's)
# element n's scroll container (CSSOM View's scrollTop and the like):
# its box scrolled now, and the offset kept for the next layout
# (set: 1, with twice the node it is scrolled to show, if it is for one)
helscroll(id, n, x, y, set: int): (int, int, int, int, int, int)
{
	r := realmbyid(id);
	if(r == nil || r.pg.skipped != nil || !(r.pg.cisautos() & 4))
		return helscroll0(id, n, x, y, set);
	laidout(r);
	on := r.pg.unskip(n);
	{
		a := helscroll0(id, n, x, y, set);
		if(on)
			r.pg.reskip();
		return a;
	} exception e {
	"*" =>
		if(on)
			r.pg.reskip();
		raise e;
	}
}

helscroll0(id, n, x, y, set: int): (int, int, int, int, int, int)
{
	r := realmbyid(id);
	if(r == nil || n <= 0 || n >= r.pg.doc.n)
		return (-1, -1, -1, -1, -1, -1);
	laidout(r);
	if(n == r.pg.doc.root() && !set) {	# the viewport's
		(pw, nil) := r.pg.pagewidth();
		ph := r.pg.pageheight();
		if(pw < r.s.width)
			pw = r.s.width;
		if(ph < r.s.height)
			ph = r.s.height;
		pw -= r.pg.pageleft();
		ph -= r.pg.pagetop();
		return (cssn(r.s.scrollx), cssn(r.s.scroll), cssn(r.s.width), cssn(r.s.height), cssn(pw), cssn(ph));
	}
	b: ref Layout->Box;
	for(l := r.pg.boxes(n); l != nil; l = tl l)
		if(!pseudo(r.pg, n, hd l) && (hd l).kind != Layout->Kinline) {
			if(b == nil)
				b = hd l;
			(nil, nil, cw, nil, sw, nil) := r.pg.scrollof(hd l);
			if(cw != 0 || sw != 0) {
				b = hd l;	# the one that scrolls, not a box around it and its ::scroll-marker-group (scroll-buttons-disabled-vertical-ltr)
				break;
			}
		}
	if(b == nil)
		return (-1, -1, -1, -1, -1, -1);
	d := page->dpr();
	if(b.st.zoom > 0.0)
		d *= b.st.zoom;	# (its lengths are before its zoom: scrollTo-zoom)
	if(set) {
		(nil, nil, fcw, nil, nil, nil) := r.pg.scrollof(b);
		if(!isscrollbox(b) && fcw == 0)	# (a text field scrolls its value)
			return (-1, -1, -1, -1, -1, -1);
		# (negative where its origin is at its right or bottom: rtl)
		ax, ay: int;
		r.pg.take();
		{
			k: ref Layout->Box;
			for(kl := layout->boxes(r.pg.root, set >> 1); kl != nil && set > 1; kl = tl kl)
				if(k == nil && !pseudo(r.pg, set >> 1, hd kl))
					k = hd kl;
			(fx, fy) := layout->toframe(b, int (real x * d), int (real y * d), 0);
			(ox, oy, nil, nil, nil, nil) := layout->scrollof(b);
			(dx, dy) := (0, 0);
			layout->snappaging(r.snapway & 8);
			if(r.snapway & 1)
				(dx, dy) = (fx - ox, fy - oy);
			if(r.snapway & 2)
				(ax, ay) = layout->scrollto(b, fx, fy);
			else if(r.snapway & 4)
				(ax, ay) = layout->snapdest(b, k, fx, fy, dx, dy);
			else
				(ax, ay) = layout->snapfor(b, k, fx, fy, dx, dy);
			layout->snappaging(0);
		} exception e {
		"*" =>
			layout->snappaging(0);
			r.pg.give();
			raise e;
		}
		r.pg.give();
		if(r.snapway & 4) {
			r.snapway = 0;
			(ax, ay) = layout->toframe(b, ax, ay, 1);
			return (int (real ax / d), int (real ay / d), 0, 0, 0, 0);
		}
		r.snapway = 0;
		keepscroll(r.pg, layout->scrollkey(b), ax, ay);
		keeppin(r.pg, layout->scrollkey(b), set >> 1);
		if(b.st.ellipsis)
			r.pg.doc.gen++;	# its text-overflow is where its lines end as scrolled: laid out again (text-overflow-string-in-textarea-scrolled)
		r.pg.scrolled();
		hchanged(id);
		return helscroll(id, n, 0, 0, 0);	# (its box may be another)
	}
	(sx, sy, cw, ch, sw, sh) := r.pg.scrollof(b);
	if(cw == 0 && sw == 0 && !set && !isscrollbox(b))
		(cw, ch, sw, sh) = layout->areaof(b);	# it does not scroll, but has the sizes
	(sx, sy) = layout->toframe(b, sx, sy, 1);
	if(layout->toframe(b, 1, 0, 1).t0 == 0)
		(cw, ch, sw, sh) = (ch, cw, sh, sw);
	return (int (real sx / d), int (real sy / d), int (real cw / d), int (real ch / d), int (real sw / d), int (real sh / d));
}

# the window has pg scrolled to x, y: which of the viewport's scroll
# targets is current, where the page's styles ask
viewat(pg: ref Pg, x, y: int): int
{
	if(pg == nil || pg.vx == x && pg.vy == y)
		return 0;
	(pg.vx, pg.vy) = (x, y);
	keeppin(pg, 0, 0);
	touch(pg, 0, x, y);
	if(pg.state == nil && pg.asks == nil)
		return 0;
	pg.scrolled();
	return 1;
}

# scroller n (0: the page) was scrolled to show what (0: nothing by name)
keeppin(pg: ref Pg, n, what: int)
{
	l: list of (int, int);
	for(o := pg.pins; o != nil; o = tl o)
		if((hd o).t0 != n)
			l = hd o :: l;
	if(what != 0)
		l = (n, what) :: l;
	pg.pins = l;
}

# scroller n (0: the page) was scrolled by dx, dy, by a person or a
# script that said how far and not to where (Conditional 5 4.3.4)
scrolledby(pg: ref Pg, n, dx, dy: int)
{
	d := 0;
	l: list of (int, int);
	for(o := pg.dirs; o != nil; o = tl o)
		if((hd o).t0 != n)
			l = hd o :: l;
		else
			d = (hd o).t1;
	if(dy != 0)
		d = d & (2|8) | (dy < 0) | (dy > 0) << 2;
	if(dx != 0)
		d = d & (1|4) | (dx > 0) << 1 | (dx < 0) << 3;
	pg.dirs = (n, d) :: l;
}

# scroller n (0: the page) was scrolled to x, y by a person or a script
touch(pg: ref Pg, n, x, y: int)
{
	for(l := pg.touched; l != nil && hd l != n; l = tl l)
		;
	if(l == nil)
		pg.touched = n :: pg.touched;
	al: list of (int, int, int);
	for(a := pg.autos; a != nil; a = tl a)
		if((hd a).t0 == n)
			al = (n, x, y) :: al;
		else
			al = hd a :: al;
	pg.autos = al;
}

# where n's box was scrolled to, for the layouts to come
keepscroll(pg: ref Pg, n, x, y: int)
{
	keeppin(pg, n, 0);
	touch(pg, n, x, y);
	sl: list of (int, int, int);
	for(o := pg.scrolls; o != nil; o = tl o)
		if((hd o).t0 != n)
			sl = hd o :: sl;
	if(x != 0 || y != 0)
		sl = (n, x, y) :: sl;
	pg.scrolls = sl;
}

# whether the user can scroll it: overflow: hidden is its scripts' alone
userscrolls(st: ref Style->St): int
{
	return st != nil && (st.overflowx == Style->Oauto || st.overflowx == Style->Oscroll ||
		st.overflowy == Style->Oauto || st.overflowy == Style->Oscroll);
}

Slop: con 15;	# CSS px a finger may stray and still tap

Session.touch(s: self ref Session, how, id, x, y: int)
{
	(vx, vy) := (x - s.scrollx, y - s.scroll);
	f: ref Finger;
	rest: list of ref Finger;
	for(l := s.fingers; l != nil; l = tl l)
		if((hd l).id == id)
			f = hd l;
		else
			rest = hd l :: rest;
	if(how == 0) {
		c := s;
		(cx, cy) := (x, y);
		for(i := 0; i < MAXDEPTH; i++) {
			(fr, fx, fy) := inframe(c, cx, cy);
			if(fr == nil)
				break;
			c.keyf = fr.s;
			(c, cx, cy) = (fr.s, fx, fy);
		}
		n := elementat(c, c.nodeat(cx, cy));
		f = ref Finger(id, c, n, cx - c.scrollx - vx, cy - c.scroll - vy, vx, vy, vx, vy, 0);
		s.fingers = f :: rest;
	}
	if(f == nil)
		return;
	if(how == 2 || how == 3)
		s.fingers = rest;
	c := f.s;
	slop := pxof(Slop);
	if(vx - f.x > slop || f.x - vx > slop || vy - f.y > slop || f.y - vy > slop)
		f.strayed = 1;
	(cx, cy) := (vx + f.dx + c.scrollx, vy + f.dy + c.scroll);
	act := 0;
	if(hears(c) != nil) {
		n := f.node;
		if(how == 1 || how == 2)
			n = elementat(c, c.nodeat(cx, cy));
		reply := chan[1] of int;
		act = ask(c, ref Event.Touch(n, cx, cy, how, id, reply), reply);
	} else if(rest == nil)
		case how {
		1 =>
			if(f.strayed)
				act = 12;
		2 =>
			act = !f.strayed && f.lx == f.x && f.ly == f.y;
		}
	case how {
	1 =>
		if((act & 12) == 0) {
			if(hears(c) != nil && !f.strayed)
				return;
			# what a slider does not scroll moves it
			if(f.lx != vx || f.ly != vy)
				if((b := sliderat(c, f.x + f.dx + c.scrollx, f.y + f.dy + c.scroll)) != nil && b.node == f.node)
					slid(c, b, cx, cy);
			if(f.lx != f.x || f.ly != f.y)	# (scrolling, and this way it may not)
				(f.lx, f.ly) = (vx, vy);
			return;
		}
		(dx, dy) := (0, 0);
		if(act & 4)
			dx = f.lx - vx;
		if(act & 8)
			dy = f.ly - vy;
		(f.lx, f.ly) = (vx, vy);
		if(dx == 0 && dy == 0)
			return;
		# what it came down on is what scrolls, wherever it is now
		for(;;) {
			if(wheeled(c, f.node, f.x + f.dx + c.scrollx, f.y + f.dy + c.scroll, dx, dy) || panned(c, dx, dy) || c == s)
				break;
			f.node = c.pnode;	# (a frame at its end: what it is in)
			c = c.parent;
		}
	2 =>
		if(act & 1) {
			c.hover(cx, cy);
			c.press(cx, cy);
			c.clickat(cx, cy);
			c.press(-1, -1);
			if(hears(c) != nil) {
				reply := chan[1] of int;
				ask(c, ref Event.Touch(0, 0, 0, 4, id, reply), reply);
			}
		}
	}
}

Session.button(s: self ref Session, how, button, x, y: int): int
{
	(fr, fx, fy) := inframe(s, x, y);
	if(fr != nil)
		return fr.s.button(how, button, fx, fy);
	if(hears(s) == nil)
		return 0;
	reply := chan[1] of int;
	return ask(s, ref Event.Button(elementat(s, s.nodeat(x, y)), x, y, how, button, reply), reply);
}

elementat(s: ref Session, n: int): int
{
	if(s.pg == nil)
		return 0;
	d := s.pg.doc;
	while(n > 0 && n < d.n && d.nodes[n].kind != Dom->Element)
		n = d.nodes[n].parent;
	return n;
}

Session.wheel(s: self ref Session, x, y, dx, dy: int): int
{
	(fr, fx, fy) := inframe(s, x, y);
	if(fr != nil && wheelframe(s, fr, fx, fy, dx, dy))
		return 1;
	n := s.nodeat(x, y);
	if(n == 0)
		return 0;
	if((wr := realmof(s)) != nil && wr.wheels && s.pg != nil) {	# (its scripts first)
		d := s.pg.doc;
		m := n;
		while(m > 0 && m < d.n && d.nodes[m].kind != Dom->Element)
			m = d.nodes[m].parent;
		reply := chan[1] of int;
		if(wr.wheels & 2) {
			if(ask(s, ref Event.Wheel(m, x, y, dx, dy, reply), reply))
				return 1;
		} else
			spawn askfor(s, ref Event.Wheel(m, x, y, dx, dy, reply), reply);
	}
	return wheeled(s, n, x, y, dx, dy);
}

# what is at node n scrolled by dx, dy: 1, or 0 if it is for the page
wheeled(s: ref Session, n, x, y, dx, dy: int): int
{
	if(!trylock(s, 200))
		return 0;
	pg := s.pg;
	took := 0;
	{
		if(pg != nil && pg.computed != nil)
			took = wheel1(s, pg, n, x, y, dx, dy);
	} exception e {
	"*" =>
		fault(s, "scrolling", e);
	}
	unlock(s);
	if(took == 0)
		return 0;
	event(s, "update");
	r := realmof(s);
	if(r != nil && r.pg == pg && !r.scrolling) {
		r.scrolling = 1;
		spawn telling(r, took);
	}
	return 1;
}

# the node scrolled: the nearest around n, as shown, with room to go
wheel1(s: ref Session, pg: ref Pg, n, px, py, dx, dy: int): int
{
	d := pg.doc;
	st := pg.computed.st;
	root := d.root();
	for(; n > 1 && n < d.n; n = flatparent(d, n)) {
		if(n == root || n >= len st || d.nodes[n].kind != Dom->Element)
			continue;
		c := pg.computed;
		if(!userscrolls(st[n]) && (c.before == nil || !userscrolls(c.before[n])) && (c.after == nil || !userscrolls(c.after[n])) && (c.smgroup == nil || !userscrolls(c.smgroup[n])) && (st[n] == nil || !userscrolls(st[n].picker)))
			continue;
		for(l := pg.boxes(n); l != nil; l = tl l) {
			b := hd l;
			if(!isscrollbox(b) || !userscrolls(b.st) || b.kind == Layout->Kinline)
				continue;
			if(b.pse != 0) {	# a ::before that scrolls: only under the pointer
				(bx, by, bw, bh) := physrect(pg.root, b, absx(b), absy(b), b.w, b.h);
				if(!Draw->Point(px, py).in(((bx, by), (bx + bw, by + bh))))
					continue;
			}
			(ox, oy, cw, nil, sw, nil) := pg.scrollof(b);
			if(cw == 0 && sw == 0)
				continue;
			(tx, ty) := (ox, oy);
			(fx, fy) := layout->toframe(b, dx, dy, 0);
			if(b.st.overflowx != Style->Ohidden)
				tx += fx;
			if(b.st.overflowy != Style->Ohidden)
				ty += fy;
			(ax, ay) := pg.scrollto(b, tx, ty);
			if(ax == ox && ay == oy)
				continue;	# at its end: what holds it
			if(b.st.snaptype != 0) {
				key := layout->scrollkey(b);
				if(s.wheelbox.t0 != key)
					s.wheelbox = (key, ox, oy);
				spawn settle(s, pg, ++s.wheeled);
			}
			keepscroll(pg, layout->scrollkey(b), ax, ay);
			(px, py) := layout->toframe(b, ax - ox, ay - oy, 1);
			scrolledby(pg, layout->scrollkey(b), px, py);
			pg.wheeling = 1;
			{
				pg.scrolled();
			} exception e {
			"*" =>
				pg.wheeling = 0;
				raise e;
			}
			pg.wheeling = 0;
			return n;
		}
	}
	return 0;
}

# a scroller that snaps, once the wheel has been still a moment: to
# the snap position nearest where it was left, past the one it began
# at (a notch is less than half a slide, and would go nowhere)
settle(s: ref Session, pg: ref Pg, turn: int)
{
	sys->sleep(200);
	if(s.wheeled != turn)
		return;
	if(s.pg != pg || !trylock(s, 1000)) {
		s.wheelbox = (0, 0, 0);
		return;
	}
	moved := 0;
	(key, x0, y0) := s.wheelbox;
	s.wheelbox = (0, 0, 0);
	if(key == -1) {
		(x, y) := (s.scrollx, s.scroll);
		pg.take();
		{
			(x, y) = layout->snapview(pg.root, x, y, x - x0, y - y0, s.width, s.height, 0);
		} exception e {
		"*" =>
			fault(s, "scrolling", e);
		}
		pg.give();
		if(x != s.scrollx || y != s.scroll) {
			(s.scrollx, s.scroll) = (x, y);
			(pg.wx, pg.wy) = (x, y);
			viewat(pg, x, y);
			moved = 1;
		}
		unlock(s);
		if(moved) {
			lazynear(s, y);
			event(s, scrollevent(x, y));
			event(s, "update");
			tellscroll(s);
		}
		return;
	}
	{
		n := key;
		if(n < 0)
			n = -n / 8;
		for(l := pg.boxes(n); key != 0 && l != nil; l = tl l) {
			b := hd l;
			if(layout->scrollkey(b) != key || !isscrollbox(b) || b.kind == Layout->Kinline)
				continue;
			(x, y, nil, nil, nil, nil) := pg.scrollof(b);
			ax, ay: int;
			pg.take();
			{
				(ax, ay) = layout->snapto(b, x, y, x - x0, y - y0);
			} exception e {
			"*" =>
				pg.give();
				raise e;
			}
			pg.give();
			if(ax != x || ay != y) {
				keepscroll(pg, key, ax, ay);
				pg.scrolled();
				moved = n;
			}
			break;
		}
	} exception e {
	"*" =>
		fault(s, "scrolling", e);
	}
	unlock(s);
	if(moved == 0)
		return;
	event(s, "update");
	r := realmof(s);
	if(r != nil && r.pg == pg && !r.scrolling) {
		r.scrolling = 1;
		telling(r, moved);
	}
}

isscrollbox(b: ref Layout->Box): int
{
	return b.st.overflowx != Style->Ovisible && b.st.overflowx != Style->Oclip ||
		b.st.overflowy != Style->Ovisible && b.st.overflowy != Style->Oclip;
}

# What a page's scripts ask of the browser, in its order and not waited
# for: a task that asks more than reqs has room for holds the session
# as it runs, and what would take them waits for that (a page of
# seventeen links to its own fragments, clicked in one task, was
# stopped after thirty seconds)
Maxlater: con 10000;

request(r: ref Realm, q: ref Req)
{
	r.asklk <-= 1;
	sent := 0;
	if(r.later == nil && !r.asking)
		alt {
		r.reqs <-= q =>
			sent = 1;
		* =>
			;
		}
	if(!sent && r.latern < Maxlater) {
		r.later = q :: r.later;
		r.latern++;
		if(!r.asking) {
			r.asking = 1;
			spawn passon(r);
		}
	}
	<-r.asklk;
}

passon(r: ref Realm)
{
	for(;;) {
		r.asklk <-= 1;
		l := r.later;
		(r.later, r.latern) = (nil, 0);
		if(l == nil)
			r.asking = 0;
		<-r.asklk;
		if(l == nil)
			return;
		q: list of ref Req;
		for(; l != nil; l = tl l)
			q = hd l :: q;
		for(; q != nil; q = tl q)
			r.reqs <-= hd q;
	}
}

hnavigate(id: int, url: string, replace: int, method, ctype: string, body: array of byte)
{
	r := realmbyid(id);
	if(r == nil)
		return;
	# to a fragment of the page: the view is there at once, for what the
	# script asks next and for hashchange, which may come before the
	# request is taken (s.at, the entry's left, is as it was until then).
	# It is not looked for again as that is taken: the script may have
	# gone elsewhere since
	s := r.s;
	here := r.pg == s.pg && samedoc(s, url, method, Hnew);
	if(here) {
		laidout(r);
		y := target1(s, r.pg, fragment(url));	# (it takes the page itself, to lay it out)
		if(y >= 0) {
			if(y > (m := r.pg.pageheight() - s.height))
				y = m;
			if(y < 0)
				y = 0;
			(s.scrollx, s.scroll) = (0, y);
			(r.pg.wx, r.pg.wy) = (0, y);
			viewat(r.pg, 0, y);
		}
	}
	request(r, ref Req.Navigate(url, replace, method, ctype, body, here));
}

# A host's name in a script's URL, as the DNS has it.  The tables are
# read as the browser starts (idnaready), not in a realm: its name space
# has not the modules that read them.
idnac: chan of Idna;

idnaready()
{
	m := load Idna Idna->PATH;
	if(m != nil && (m->init() != nil || (m->toascii("\u00e9")).t0 == nil))
		m = nil;
	for(;;)
		idnac <-= m;
}

hidna(host: string): string
{
	m := <-idnac;
	if(m == nil)
		return nil;
	return (m->toascii(host)).t0;
}

# A script's request that is not a GET or HEAD (fetch, XMLHttpRequest,
# sendBeacon), in a session whose posts wait for approval: refused, as
# its form.submit() is (realmhelper).  It went out unasked: a click on
# a button whose handler posts has an empty request, so nobody was
# asked, and the handler sent what the fields held.  The gate is the
# session's and may go on after the realm started, so it is asked here
# for each request.
hmaysend(id: int, method, url: string): string
{
	r := realmbyid(id);
	if(r == nil)
		return "the page has gone";	# its realm ended: nothing to ask whether it is gated
	if(!r.s.gate)
		return nil;
	e := "a script's " + word(method) + " is not sent: a gated session posts only a form the user approved";
	toconsole(r.pg, "request to " + url + " refused: " + e);
	return e;
}

Maxback: con 500;	# entries a page's scripts may leave behind it, give or take as many again

# whether a page at was may have an entry at u: one of its origin's, or
# the same file (HTML 7.4.4)
mayentry(was, u: string): int
{
	o := originname(was);
	if(o != originname(u))
		return 0;
	if(o != nil && o != "file")
		return 1;
	return beforequery(was) == beforequery(u);
}

beforequery(u: string): string
{
	for(i := 0; i < len u; i++)
		if(u[i] == '?' || u[i] == '#')
			return u[0:i];
	return u;
}

hhistory(id: int, op, url, state: string, n: int): (int, int, string)
{
	r := realmbyid(id);
	if(r == nil)
		return (0, 1, "");
	if(op == "")
		return (len r.s.back, len r.s.back + 1 + len r.s.fwd, r.s.state);
	request(r, ref Req.History(op, url, state, n));
	return (0, 0, "");
}

hloaded(id: int)
{
	r := realmbyid(id);
	if(r != nil)
		alt {
		r.reqs <-= ref Req.Loaded =>
			;
		* =>
			spawn sendloaded(r);	# the helper is busy: told when it is not
		}
}

sendloaded(r: ref Realm)
{
	r.reqs <-= ref Req.Loaded;
}

hscroll(id, x, y: int)
{
	r := realmbyid(id);
	if(r == nil)
		return;
	# there at once, as far as the page goes, for what the script asks
	# next (CSSOM View's scrollTo); the window told by the helper
	laidout(r);
	py := int (real y * page->dpr());
	if(py > (m := r.pg.pageheight() - r.s.height))
		py = m;
	if(py < 0 && py < (ty := r.pg.pagetop()))
		py = ty;
	px := int (real x * page->dpr());
	(w, nil) := r.pg.pagewidth();
	if(px > w - r.s.width)
		px = w - r.s.width;
	if(px < 0 && px < (lx := r.pg.pageleft()))
		px = lx;
	r.pg.take();
	{
		(dx, dy) := (0, 0);
		layout->snappaging(r.snapway & 8);
		if(r.snapway & 1)
			(dx, dy) = (px - r.s.scrollx, py - r.s.scroll);
		if(!(r.snapway & 2))
			(px, py) = layout->snapview(r.pg.root, px, py, dx, dy, r.s.width, r.s.height, px == r.s.scrollx && py == r.s.scroll);
		layout->snappaging(0);
	} exception e {
	"*" =>
		layout->snappaging(0);
		r.pg.give();
		raise e;
	}
	r.pg.give();
	if(r.snapway & 4) {	# (asked only: hcomputed's snapdest)
		r.snapped = Point(px, py);
		return;
	}
	r.snapway = 0;
	if(py == r.s.scroll && px == r.s.scrollx)
		return;
	r.s.scroll = py;
	r.s.scrollx = px;
	(r.pg.wx, r.pg.wy) = (px, py);
	viewat(r.pg, px, py);
	alt {
	r.reqs <-= ref Req.Scroll(px, py) =>
		;
	* =>
		;
	}
}

# what a page's scripts write to the console is the page's, as a
# browser keeps it for its developer tools (charonfs's console), not
# the terminal's
Maxconsole: con 500;

hconsole(id: int, s: string)
{
	r := realmbyid(id);
	if(r != nil)
		toconsole(r.top.pg, s);
}

toconsole(pg: ref Pg, s: string)
{
	l := s :: pg.console;
	if(len l > Maxconsole) {
		k: list of string;
		for(i := 0; i < Maxconsole && l != nil; i++) {
			k = hd l :: k;
			l = tl l;
		}
		for(l = nil; k != nil; k = tl k)
			l = hd k :: l;
	}
	pg.console = l;
}

include "frames.b";
