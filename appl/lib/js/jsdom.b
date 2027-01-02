#
# jsdom.b - a web page's realm (Js->page): the natives the DOM
# is built on, the event loop, fetching, and the realm's confinement.
# Included by js.b.
#
# The DOM's interfaces (Node, Element, Event, URL, fetch, ...) are
# written in JavaScript, in /lib/js/dom.js, over the natives here, which
# name nodes by their index in the host's Dom->Doc.  The prelude is a
# function given the natives; it returns the hooks the loop calls:
#
#	start()			run the document's scripts, then its load events
#	timer(id)		a timer set with N.timer has fired
#	fetched(id, status, statustext, url, header, body, err, raw)
#	event(kind, node, x, y, key)	from the host; true if the default was prevented
#	resolve(base, ref)	a URL resolved, for module specifiers
#

pgh: ref Js->Host;
pgd: ref Dom->Doc;
stillat := -1.0;	# dn_still's
pghooks := -1;		# the prelude's hooks object
pgfatal: string;	# why the realm must end (out of memory); the loop returns it
Nomem: con "out of memory";	# as the Dis VM raises it: "out of memory: heap"
pgt0 := 0;		# when the page started, for performance.now()
# where a page's time went (/env/jstime): the preludes, its scripts
# (parsed, compiled, run), every task, and when the last one ended
jstime := 0;
jsevery := 2000;
tprelude, nscripts, scriptchars, tparse, tcompile, trun, tbusy, twait, ntasks, tlastbusy, treported, nselect, tselect, nbox, tbox, ncomputed, tcomputed: int;
pgpending: list of ref Pending;	# what a task asked of the host, done when it ends
tickc: chan of int;	# a sleeper is done (its bucket)
duec: chan of int;	# a timer is due
fetchc: chan of ref Fetched;

Pending: adt {
	pick {
	Navigate =>
		url:	string;
		replace:	int;
		method:	string;
		ctype:	string;
		body:	array of byte;
	History =>
		op, at, state:	string;
		n:	int;
	}
};

Fetched: adt {
	id:	int;
	status:	int;
	statustext:	string;
	url:	string;
	header:	string;
	ctype:	string;
	body:	array of byte;
	err:	string;
	part:	int;	# of a live one: 1 its header, 2 more of its body, 3 its end
};

Prelude: con "/lib/js/dom.js";
# parts of it, each put where it has a line that is "// " and its name
Preludeparts := array[] of {"custom.js", "url.js", "urlpattern.js", "streams.js", "fetch.js", "events.js", "observable.js", "scheduler.js", "xpath.js", "geometry.js", "cssrules.js", "canvas.js", "svg.js", "smil.js", "forms.js", "tables.js", "media.js", "popover.js", "interest.js", "observers.js", "typedom.js", "animate.js", "worker.js", "keys.js", "edit.js", "drag.js", "touch.js", "internals.js", "partial.js", "sanitizer.js", "csp.js", "trusted.js", "frames.js", "framerun.js", "perf.js", "clone.js", "idb.js", "subtle.js", "xml.js", "modules.js", "idl.js"};

Intlsrc: con "/lib/js/intl.js";

# run the page's realm until it closes, then free it: a realm left to
# the collector waits for the emulator to be idle
page(h: ref Js->Host): string
{
	err: string;
	{
		err = page1(h);
	} exception e {
	"*" =>
		shutdown();
		raise e;
	}
	shutdown();
	return err;
}

page1(h: ref Js->Host): string
{
	err := init();
	if(err != nil)
		return err;
	dom = load Dom Dom->PATH;
	if(dom == nil)
		return sys->sprint("cannot load %s: %r", Dom->PATH);
	csp = load Csp Csp->PATH;
	if(csp != nil)
		csp->init(dom);
	# what the realm would otherwise load when first used, which the
	# confined namespace will not have
	if(daytime == nil)
		daytime = load Daytime Daytime->PATH;
	# the clock and the time zone, which are /dev/time and /locale
	now();
	daytime->local(daytime->now());
	if(keyring == nil)
		keyring = load Keyring Keyring->PATH;
	if(jspq == nil)
		jspq = load Jspq Jspq->PATH;
	if(originfs == nil)
		originfs = load Originfs Originfs->PATH;
	if(inflate == nil && (fl := load Filter Filter->INFLATEPATH) != nil) {
		fl->init();
		inflate = fl;
	}
	if(deflate == nil && (fl = load Filter Filter->DEFLATEPATH) != nil) {
		fl->init();
		deflate = fl;
	}
	jitnever();	# a page's scripts are interpreted: no Dis code is made from them (jstier.b)
	(jt, nil) := sys->stat("/env/jstime");
	jstime = jt >= 0;
	# its value, if a number, is how many ms of the page's time pass
	# between reports (2000); 0 is a report after every task
	jsevery = 2000;
	stillat = -1.0;
	if((afd := sys->open("/env/animtime", Sys->OREAD)) != nil) {
		ab := array[32] of byte;
		if((an := sys->read(afd, ab, len ab)) > 0)
			stillat = real string ab[0:an] * 1000.0;
	}
	if(jstime && (jfd := sys->open("/env/jstime", Sys->OREAD)) != nil) {
		jb := array[16] of byte;
		jn := sys->read(jfd, jb, len jb);
		if(jn > 0 && int jb[0] >= '0' && int jb[0] <= '9')
			jsevery = int string jb[0:jn];
	}
	tprelude = nscripts = scriptchars = tparse = tcompile = trun = tbusy = twait = ntasks = tlastbusy = treported = nselect = tselect = nbox = tbox = ncomputed = tcomputed = 0;
	tlazy = nlazy = 0;
	tlzparse = tlzscope = tlzcode = tlzkeep = 0;
	# scripts' code is kept for the session's later pages (jspagecode.b)
	# unless /env/jspagecode says 0; 2: and compared with this realm's own
	pgmode = 1;
	npgscripts = npgfns = npgmiss = npgfail = tpgshadow = pgdiffs = 0;
	pgtab = nil;
	if((pfd := sys->open("/env/jspagecode", Sys->OREAD)) != nil) {
		pb := array[4] of byte;
		if(sys->read(pfd, pb, len pb) > 0 && int pb[0] >= '0' && int pb[0] <= '2')
			pgmode = int pb[0] - '0';
	}
	if(originfs == nil)
		return sys->sprint("cannot load %s: %r", Originfs->PATH);
	jsparse->parse("/(?:)/u; class C { #x; m() { return this.#x; } }", 0, 0);	# its checker and the regular expressions
	# (the session's first realm reads them: the image it makes has
	# them whole.  Read and put together by each, they were half of
	# what a worker took to start)
	isrc, src: string;
	if(h.shared == nil || h.shared.code == nil) {
		serr: string;
		(isrc, src, serr) = readprelude();
		if(serr != nil)
			return serr;
	}
	pgh = h;
	pgshared = h.shared;
	pgfatal = nil;
	pgclosed = 0;
	lowgc = -1;
	pgd = h.doc;
	pgt0 = sys->millisec();
	cookfd = nil;
	cookvers = -1;
	ckok = 0;
	jarq = nil;
	pgpending = nil;
	tickc = chan of int;
	duec = chan[1] of int;
	dueq = 0;
	timers = nil;
	ntimers = timerseq = 0;
	busy = array[Nbucket] of {* => 0};
	wakes = array[Nbucket] of int;
	nfetching = 0;
	fetchq = fetchqt = nil;
	fetchc = chan of ref Fetched;
	importhost = pageimport;
	metahost = pagemeta;
	setoutput(pageconsole);
	if((err = confine(h.grants, h.tree, originfs->origin(h.url))) != nil)
		return err;
	if(h.stress > 0)
		stress(h.stress);
	if(h.profile > 0) {
		longtask = longreport;
		profile(h.profile);
	}
	starts: chan of int;
	if(h.inworker && h.shared != nil)
		starts = h.shared.starts;
	if(starts != nil)
		maystart(starts, h.shared);
	tp0 := sys->millisec();
	# half of what the start-up scripts make is let go again: collected
	# before the tables grow past what is left, a realm (a page's, and
	# each of its workers') takes a third less
	(objlim, strlim) := (gcobjlimit, gcstrlimit);
	gcobjlimit = 28000;
	# the image of the start-up scripts, if this is the host's first
	# realm: made before the lock is taken, as it asks nothing of the
	# page.  Made under it, nothing could be painted or clicked for as
	# long as it took, seconds interpreted (the first page with scripts
	# of a session)
	preludefrom = 0;
	if((sh := h.shared) != nil && src != nil && sh.code == nil) {
		preludefrom = 2;
		(nimg, berr) := buildimage(array[] of {isrc, src});
		if(nimg == nil)
			sys->fprint(sys->fildes(2), "js: no image of the prelude: %s\n", berr);
		else
			sh.code = nimg;	# (whole: another realm sees all of it or none)
	}
	h.lock(h.id);
	{
		# from the host's image of them
		if(sh != nil) {
			if(preludefrom != 2)
				preludefrom = 1;
			if(!useimage(sh.code)) {
				img = nil;
				preludefrom = 0;
				if(src == nil)
					(isrc, src) = (imgsource(sh.code, 0), imgsource(sh.code, 1));
			}
			# the pages' own scripts' code is kept there too, for
			# realms that start with these atoms
			if(img != nil && pgmode != 0)
				pgsetup(sh, originfs->origin(h.url));
		}
		f: V;
		whole: ref Code;	# the function that is all of dom.js
		if(img != nil) {
			# (its copies of the sources: this realm's are let go)
			(isrc, src) = (nil, nil);
			c0 := imgroot(0);
			keepcode(c0);
			call(runcode(c0), undef, nil);
			c1 := imgroot(1);
			keepcode(c1);
			f = runcode(c1);
			if(len c1.funcs == 1)
				whole = c1.funcs[0];
		} else {
			call(selfhost(isrc), undef, nil);
			f = selfhost(src);
		}
		hk := call1(f, undef, objv(domnatives()));
		if(hk.t != Tobj)
			typeerr("the DOM prelude returned no hooks");
		pghooks = keep(hk.x);
		if(whole != nil) {
			# it has run, and is not run again: its code (a megabyte
			# and a half, in every worker too) is let go; the
			# functions it made have theirs
			whole.ops = nil;
			whole.consts = nil;
			whole.funcs = nil;
			whole.pos = nil;
			whole.lits = nil;
			(whole.ics, whole.icref) = (nil, nil);
			(whole.icslot, whole.icst, whole.icproto, whole.icgen) = (nil, nil, nil, nil);
		}
	} exception {
	"js:throw" =>
		h.unlock(h.id);
		if(starts != nil)
			started(starts);
		return "the DOM prelude: " + showexc(thrown);
	}
	(gcobjlimit, gcstrlimit) = (objlim, strlim);
	if(h.inworker)
		collect();	# (a page may have dozens, each of which would keep what starting left)
	if(starts != nil)
		started(starts);
	tprelude = sys->millisec() - tp0;
	h.unlock(h.id);
	hook("start", nil);
	if(h.profile > 0)
		pageconsole("profile of the load:\n" + profiled(30));
	for(;;) {
	if(pgfatal != nil)
		return pgfatal;
	if(pgclosed)
		return nil;
	armtimers();
	alt {
	e := <-h.events =>
		if((e = unframed(e)) == nil)
			continue;
		pick ev := e {
		Quit =>
			if(jstime) {
				pageconsole(timereport());
				pageconsole(memreport());
			}
			return nil;
		Click =>
			ev.reply <-= hook("event", array[] of {strv("click"), num(real ev.node), num(real ev.x), num(real ev.y), num(real ev.only)});
		Press =>
			ev.reply <-= hook("event", array[] of {strv("press"), num(real ev.node), num(real ev.x), num(real ev.y), undef});
		Wheel =>
			ev.reply <-= hook("event", array[] of {strv("wheel"), num(real ev.node), num(real ev.x), num(real ev.y), strv(string ev.dx + " " + string ev.dy)});
		Touch =>
			hookint = 0;
			hook("event", array[] of {strv("touch"), num(real ev.node), num(real ev.x), num(real ev.y), strv(fingerhow[ev.how] + " " + string ev.id)});
			ev.reply <-= hookint;
		Button =>
			ev.reply <-= hook("event", array[] of {strv("button"), num(real ev.node), num(real ev.x), num(real ev.y), strv(string ev.how + " " + string ev.button)});
		Input =>
			ev.reply <-= hook("event", array[] of {strv("input"), num(real ev.node), undef, undef, undef});
		Submit =>
			ev.reply <-= hook("event", array[] of {strv("submit"), num(real ev.form), num(real ev.submitter), undef, undef});
		Key =>
			ev.reply <-= hook("event", array[] of {strv("key"), num(real ev.node), num(real ev.how), undef, num(real ev.key)});
		Move =>
			hook("event", array[] of {strv("move"), num(real ev.node), num(real ev.x), num(real ev.y), undef});
		Resize =>
			hook("event", array[] of {strv("resize"), undef, undef, undef, undef});
		Scroll =>
			hook("event", array[] of {strv("scroll"), num(real ev.node), undef, undef, undef});
		History =>
			hook("traversed", array[] of {strv(ev.url), strv(ev.state), num(real ev.pos), num(real ev.length), num(real ev.seq)});
		Message =>
			hook("message", array[] of {num(real ev.from), strv(ev.data)});
		Frame =>
			hook("framed", array[] of {num(real ev.node)});
		}
	b := <-tickc =>
		busy[b] = 0;
	<-duec =>
		dueq = 0;
		hook("timer", array[] of {num(real nexttimer())});
	f := <-fetchc =>
		case f.part {
		1 =>
			hook("fetchhead", array[] of {inum(f.id), inum(f.status), strv(f.statustext), strv(tojs(f.url)), strv(f.header)});
			continue;
		2 =>
			hook("fetchpart", array[] of {inum(f.id), strv(bytestr(f.body))});
			continue;
		3 =>
			unlive(f.id);
			nfetching--;
			startfetches();
			hook("fetchend", array[] of {inum(f.id), strnil(f.err)});
			continue;
		}
		unlive(f.id);
		nfetching--;
		startfetches();
		body := undef;
		raw := undef;
		if(f.body != nil) {
			t := jslex->utf16(f.body);
			body = strv(t);
			# bytes that are not UTF-8 (an image, a binary format) go
			# as well, a byte a character, for arrayBuffer() and blob()
			if(!sameb(utf8bytes(t), f.body))
				raw = strv(bytestr(f.body));
		}
		hook("fetched", array[] of {num(real f.id), num(real f.status), strv(f.statustext),
			strv(tojs(f.url)), strv(f.header), body, strnil(f.err), raw});
	}
	}
}

# ---- frames ----
#
# A frame of the page's own origin has a document its scripts may have
# (contentDocument).  Theirs is a copy: nodes of the page's own Doc
# under a Document of their own, as any document a script makes is, so
# nothing here ever holds a frame's page, and one that has gone to
# another site cannot be reached by a handle kept.  What scripts change
# in the copy is done to the frame's page before anything is asked of
# it and as each task ends (mirrored); what the user typed in the frame
# comes back the same way.
#
# docs/CHARON-FRAMES.md, stage 2.

Mirror: adt {
	el:	int;	# the frame's element
	root:	int;	# its document here
	id:	int;	# the frame's number, for the host's functions
	blank:	int;	# its page is this one's scripts' alone: made if there is none
	quirks:	int;	# and in which mode (-1: as it came)
	child:	ref Dom->Doc;	# the frame's
	there:	array of int;	# this Doc's nodes in it
	here:	array of int;	# and its in this Doc
	gen:	int;	# this Doc's gen when they agreed, and the frame's
	cgen:	int;

	ours:	fn(m: self ref Mirror, y: int): int;
	theirs:	fn(m: self ref Mirror, x: int): int;
	pair:	fn(m: self ref Mirror, x, y: int);
};
mirrors: list of ref Mirror;

Mirror.ours(m: self ref Mirror, y: int): int
{
	if(y <= 0 || y >= len m.here)
		return 0;
	return m.here[y];
}

Mirror.theirs(m: self ref Mirror, x: int): int
{
	if(x <= 0 || x >= len m.there)
		return 0;
	return m.there[x];
}

Mirror.pair(m: self ref Mirror, x, y: int)
{
	m.there = room(m.there, x);
	m.here = room(m.here, y);
	m.there[x] = y;
	m.here[y] = x;
}

room(a: array of int, i: int): array of int
{
	if(i < len a)
		return a;
	b := array[i + i/2 + 64] of {* => 0};
	b[0:] = a;
	return b;
}

# the frame whose document x is in, nil if none
mirrorof(x: int): ref Mirror
{
	if(mirrors == nil)
		return nil;
	for(k := 0; k < 1000; k++) {
		while((p := pgd.nodes[x].parent) != 0)
			x = p;
		if(x == 1)
			return nil;
		for(l := mirrors; l != nil; l = tl l)
			if((hd l).root == x)
				return hd l;
		for(s := pgd.shadows; s != nil; s = tl s)
			if((hd s).t1 == x)
				break;
		if(s == nil)
			return nil;
		x = (hd s).t0;
	}
	return nil;
}

# node x to the host: whose page's, and which there.  (0, 0) in a frame
# there is no page of now: the host knows no page 0.
hostnode(x: int): (int, int)
{
	m := mirrorof(x);
	if(m == nil)
		return (pgh.id, x);
	if(!agree(m))
		return (0, 0);
	return (m.id, m.theirs(x));
}

hostof(x: int): int
{
	if(x == 0)
		return pgh.id;
	(id, nil) := hostnode(x);
	return id;
}

# "node from to ..." of one page's nodes, or a query ("\0at x y") of at's
hosttext(sel: string, at: int): (int, string)
{
	if(mirrors == nil)
		return (pgh.id, sel);
	if(at != 0)
		return (hostof(at), sel);
	if(sel == nil || sel[0] < '0' || sel[0] > '9')
		return (pgh.id, sel);
	(nil, l) := sys->tokenize(sel, " ");
	x := int hd l;
	if(x < 1 || x >= pgd.n || (m := mirrorof(x)) == nil)
		return (pgh.id, sel);
	if(!agree(m))
		return (0, sel);
	r := "";
	for(; len l >= 3; l = tl tl tl l) {
		x = int hd l;
		if(x < 1 || x >= pgd.n || (y := m.theirs(x)) == 0)
			continue;
		if(r != nil)
			r += " ";
		r += string y + " " + hd tl l + " " + hd tl tl l;
	}
	return (m.id, r);
}

# the host asked of the page's frame el: it holds the frame until the
# task has ended (runtask), whatever it said
framesheld := 0;
askframe(el: int, op, a: string): (int, ref Dom->Doc, string)
{
	framesheld = 1;
	m := mirrorof(el);
	if(m == nil)
		return pgh.frame(pgh.id, el, op, a);
	# (one in a frame's page: that page's, by its number there)
	if(!agree(m) || (y := m.theirs(el)) == 0)
		return (0, nil, "no frame");
	return pgh.frame(m.id, y, op, a);
}

# an event of a frame's page as one of this Doc's, whose nodes are the
# copy's; nil if there is none, whoever waits for an answer told
unframed(e: ref Event): ref Event
{
	pick f := e {
	Framed =>
		m: ref Mirror;
		for(l := mirrors; l != nil && m == nil; l = tl l)
			if((hd l).el == f.node)
				m = hd l;
		pgh.lock(pgh.id);
		ok := m != nil && f.node < pgd.n && agree(m);
		reply: chan of int;
		pick ev := f.e {
		Click =>
			reply = ev.reply;
			if(ok)
				ok = (ev.node = m.ours(ev.node)) != 0;
		Press =>
			reply = ev.reply;
			if(ok && ev.node > 0)
				ok = (ev.node = m.ours(ev.node)) != 0;
		Touch =>
			reply = ev.reply;
			if(ok && ev.node > 0)
				ok = (ev.node = m.ours(ev.node)) != 0;
		Button =>
			reply = ev.reply;
			if(ok && ev.node > 0)
				ok = (ev.node = m.ours(ev.node)) != 0;
		Input =>
			reply = ev.reply;
			if(ok)
				ok = (ev.node = m.ours(ev.node)) != 0;
		Submit =>
			reply = ev.reply;
			if(ok) {
				ok = (ev.form = m.ours(ev.form)) != 0;
				if(ev.submitter != 0)
					ev.submitter = m.ours(ev.submitter);
			}
		Key =>
			reply = ev.reply;
			if(ok)
				ev.node = m.root;
		Move =>
			if(ok && ev.node != 0)
				ok = (ev.node = m.ours(ev.node)) != 0;
		Frame =>
			if(ok)
				ok = (ev.node = m.ours(ev.node)) != 0;
		Framed =>
			if(ok)
				ok = (ev.node = m.ours(ev.node)) != 0;
		* =>
			ok = 0;
		}
		if(framesheld) {
			framesheld = 0;
			pgh.frame(pgh.id, 0, "done", nil);
		}
		pgh.unlock(pgh.id);
		if(ok)
			return unframed(f.e);	# (it may be of a frame in that one)
		if(reply != nil)
			reply <-= 0;
		return nil;
	}
	return e;
}

# m's two documents made to agree, and its page held; 0 if there is no
# page to agree with
agree(m: ref Mirror): int
{
	arg := "";
	if(m.blank)
		arg = "blank";
	(id, d, how) := askframe(m.el, "open", arg);
	if(d == nil)
		return 0;
	m.id = id;
	if(d != m.child) {
		if(!m.blank || how != "new")
			return 0;	# (it has another page now, which this is not of)
		m.child = d;
		m.there = m.here = nil;
		while((c := d.nodes[1].first) != 0)
			d.remove(c);
		m.pair(m.root, 1);
		m.gen = -1;
		m.cgen = d.gen;
	}
	if(m.quirks >= 0 && d.quirks != m.quirks) {
		d.quirks = m.quirks;
		dom->restyle(d, 1);
		d.nchanged = -1;
	}
	if(d.gen != m.cgen)
		typedback(m);
	if(pgd.gen != m.gen) {
		tothere(m, m.root);
		shadowsthere(m);
		if(csp != nil)	# (a policy its own <meta> says is its own to keep)
			csp->metas(d, d.url);
		m.gen = pgd.gen;
		m.cgen = d.gen;
	}
	return 1;
}

# a task has changed the document: the frames shown are to follow
mirrored()
{
	keep: list of ref Mirror;
	for(l := mirrors; l != nil; l = tl l) {
		m := hd l;
		if(m.el < pgd.n && inpage(m.el)) {
			keep = m :: keep;
			if(m.gen != pgd.gen)
				agree(m);
		}
	}
	mirrors = keep;	# (one taken out of the page has none)
}

inpage(x: int): int
{
	for(k := 0; k < 1000; k++) {
		while((p := pgd.nodes[x].parent) != 0)
			x = p;
		if(x == 1)
			return 1;
		for(s := pgd.shadows; s != nil; s = tl s)
			if((hd s).t1 == x)
				break;
		if(s != nil) {
			x = (hd s).t0;
			continue;
		}
		for(l := mirrors; l != nil; l = tl l)
			if((hd l).root == x)
				break;
		if(l == nil)
			return 0;
		x = (hd l).el;	# (a frame's in a frame's page)
	}
	return 0;
}

# an attribute's value there: those of the engine's own that name a node
# by its number are of this Doc's
attrthere(m: ref Mirror, k, v: string): (int, string)
{
	if(k == "\u0000content")
		return (0, nil);
	if(k == "\u0000form") {
		y := m.theirs(int v);
		return (y != 0, string y);
	}
	return (1, v);
}

# what has changed in x and under it since they agreed, changed there
tothere(m: ref Mirror, x: int)
{
	(s, d) := (pgd, m.child);
	y := m.there[x];
	(nx, ny) := (s.nodes[x], d.nodes[y]);
	if(nx.mgen > m.gen) {
		case nx.kind {
		Dom->Element =>
			if(nx.attrs != ny.attrs) {
				gone: list of string;
				for(l := ny.attrs; l != nil; l = tl l)
					if(!s.hasattr(x, (hd l).t0))
						gone = (hd l).t0 :: gone;
				for(; gone != nil; gone = tl gone)
					d.delattr(y, hd gone);
				for(l = nx.attrs; l != nil; l = tl l) {
					(ok, v) := attrthere(m, (hd l).t0, (hd l).t1);
					if(ok)
						d.setattr(y, (hd l).t0, v);
				}
			}
		Dom->Text or Dom->Comment =>
			if(nx.text != ny.text)
				d.settext(y, nx.text);
		}
		cur := ny.first;
		for(c := nx.first; c != 0; c = s.nodes[c].next) {
			z := m.theirs(c);
			if(z == 0)
				z = maked(m, c);
			if(z == cur) {
				cur = d.nodes[cur].next;
				continue;
			}
			if(d.nodes[z].parent != 0)
				d.remove(z);
			d.insert(y, z, cur);
		}
		while(cur != 0) {
			nc := d.nodes[cur].next;
			if((o := m.ours(cur)) == 0 || s.nodes[o].parent != x) {
				d.remove(cur);
				forget(m, cur);
			}
			cur = nc;
		}
	}
	for(c := nx.first; c != 0; c = s.nodes[c].next)
		if(s.nodes[c].kind == Dom->Element || s.nodes[c].mgen > m.gen)
			tothere(m, c);
}

# x made there, with all it holds
maked(m: ref Mirror, x: int): int
{
	(s, d) := (pgd, m.child);
	nx := s.nodes[x];
	y := d.create(nx.kind, nx.name, nx.ns);
	m.pair(x, y);
	r: list of (string, string);
	for(l := nx.attrs; l != nil; l = tl l) {
		(ok, v) := attrthere(m, (hd l).t0, (hd l).t1);
		if(ok)
			r = ((hd l).t0, v) :: r;
	}
	at: list of (string, string);
	for(; r != nil; r = tl r)
		at = hd r :: at;
	d.nodes[y].attrs = at;
	d.nodes[y].text = nx.text;
	for(c := nx.first; c != 0; c = s.nodes[c].next) {
		z := m.theirs(c);
		if(z != 0 && d.nodes[z].parent != 0)
			d.remove(z);	# (it was moved in here)
		else if(z == 0)
			z = maked(m, c);
		d.append(y, z);
	}
	return y;
}

# what was y there, and in it, taken out: put in again it is made anew
forget(m: ref Mirror, y: int)
{
	if((x := m.ours(y)) != 0)
		m.there[x] = 0;
	if(y < len m.here)
		m.here[y] = 0;
	for(c := m.child.nodes[y].first; c != 0; c = m.child.nodes[c].next)
		forget(m, c);
}

# the shadow trees of what is there, and the sheets its trees adopted
shadowsthere(m: ref Mirror)
{
	(s, d) := (pgd, m.child);
	if(s.shadows != nil) {
		done: list of int;
		for(more := 1; more; ) {
			more = 0;
			for(l := s.shadows; l != nil; l = tl l) {
				(h, r) := hd l;
				if(m.theirs(h) == 0 || member(r, done))
					continue;
				done = r :: done;
				more = 1;
				if(m.theirs(r) != 0)
					tothere(m, r);
				else
					d.attachshadow(m.theirs(h), maked(m, r));
			}
		}
	}
	for(al := s.adopted; al != nil; al = tl al) {
		(r, sheets) := hd al;
		if((y := m.theirs(r)) != 0 && d.adoptedof(y) != sheets)
			d.adopt(y, sheets);
	}
}

member(x: int, l: list of int): int
{
	for(; l != nil; l = tl l)
		if(hd l == x)
			return 1;
	return 0;
}

# what its user did there, to its controls: their attributes, a textarea's text
typedback(m: ref Mirror)
{
	(s, d) := (pgd, m.child);
	for(y := 1; y < d.n; y++) {
		if(d.nodes[y].mgen <= m.cgen || (x := m.ours(y)) == 0 || s.nodes[x].mgen > m.gen)
			continue;
		(nx, ny) := (s.nodes[x], d.nodes[y]);
		if(ny.kind == Dom->Text) {
			if(nx.text != ny.text)
				s.settext(x, ny.text);
			continue;
		}
		if(ny.kind != Dom->Element)
			continue;
		for(l := ny.attrs; l != nil; l = tl l)
			if((hd l).t0 != "\u0000form")
				s.setattr(x, (hd l).t0, (hd l).t1);
		gone: list of string;
		for(l = nx.attrs; l != nil; l = tl l)
			if(!d.hasattr(y, (hd l).t0) && (hd l).t0 != "\u0000content" && (hd l).t0 != "\u0000form")
				gone = (hd l).t0 :: gone;
		for(; gone != nil; gone = tl gone)
			s.delattr(x, hd gone);
	}
	m.cgen = d.gen;
}

unbind(el: int)
{
	keep: list of ref Mirror;
	for(l := mirrors; l != nil; l = tl l)
		if((hd l).el != el)
			keep = hd l :: keep;
	mirrors = keep;
}

# framebind(el, root, quirks): the document at root, a script's own, is what
# frame el shows until it loads another; root 0: el has none
dn_framebind(nil: V, a, n: int, nil: V, nil: int): V
{
	el := nodearg(a, n, 0);
	root := nodearg0(a, n, 1);
	q := toint32(arg(a, n, 2));
	for(l := mirrors; l != nil; l = tl l)
		if((hd l).el == el && (hd l).root == root) {
			(hd l).quirks = q;	# (written again)
			return undef;
		}
	unbind(el);
	if(root != 0 && pgh.frame != nil && pgd.nodes[root].kind == Dom->Document)
		mirrors = ref Mirror(el, root, 0, 1, q, nil, nil, nil, -1, 0) :: mirrors;
	return undef;
}

# frameload(el): the page frame el has loaded: [its document here, or 0
# if it is not the page's to have; and what the host says of it]
dn_frameload(nil: V, a, n: int, nil: V, nil: int): V
{
	el := nodearg(a, n, 0);
	if(pgh.frame == nil)
		return null;
	(ok, d, what) := askframe(el, "load", nil);
	if(!ok && what == "nothing")
		return objv(arrayof(array[] of {inum(-1)}));	# (it shows what it did)
	if(mirrorof(el) != nil) {	# (a frame in a frame's page: loading yet, or here already)
		if(!ok && (what == "loading" || what == "no frame"))
			return null;
		for(ml := mirrors; ok && ml != nil; ml = tl ml)
			if((hd ml).el == el && (hd ml).child == d && !(hd ml).blank)
				return null;
	}
	unbind(el);
	if(!ok || d == nil)
		return objv(arrayof(array[] of {inum(0), strv(tojs(what))}));
	m := ref Mirror(el, 0, 0, 0, -1, d, nil, nil, 0, 0);
	m.root = fromthere(m, 1);
	for(done := 0; done < len d.shadows; ) {
		was := done;
		for(l := d.shadows; l != nil; l = tl l) {
			(h, r) := hd l;
			if(m.ours(h) != 0 && m.ours(r) == 0) {
				pgd.attachshadow(m.ours(h), fromthere(m, r));
				done++;
			}
		}
		if(done == was)
			break;
	}
	(m.gen, m.cgen) = (pgd.gen, d.gen);
	mirrors = m :: mirrors;
	return objv(arrayof(array[] of {inum(m.root), strv(tojs(what))}));
}

# frameruns(el): whether the scripts of the page frame el has may be run
# here, as this page's scripts run (framerun.js): the host's to say
dn_frameruns(nil: V, a, n: int, nil: V, nil: int): V
{
	el := nodearg(a, n, 0);
	if(pgh.frame == nil)
		return bool(0);
	for(l := mirrors; l != nil; l = tl l)
		if((hd l).el == el && (hd l).blank)
			agree(hd l);	# (a page of the scripts' own making is there once it is asked for)
	(ok, nil, nil) := askframe(el, "runs", nil);
	return bool(ok);
}

# frameglobal(o, w): the environment of scripts whose global object is o,
# and whose this is w (jsglobal.b): for evalin alone
dn_frameglobal(nil: V, a, n: int, nil: V, nil: int): V
{
	o := arg(a, n, 0);
	if(o.t != Tobj)
		return undef;
	return objv(framedenv(o.x, arg(a, n, 1)));
}

# frameeval(env, asked): the eval of that global's
dn_frameeval(nil: V, a, n: int, nil: V, nil: int): V
{
	e := arg(a, n, 0);
	if(e.t != Tobj || okind[e.x] != Kenv)
		return undef;
	return objv(framedevalfn(e.x, truthy(arg(a, n, 1))));
}

# evalin(env, source, name, refer): eval's, for a script of that global's
dn_evalin(nil: V, a, n: int, nil: V, nil: int): V
{
	e := arg(a, n, 0);
	if(e.t != Tobj || okind[e.x] != Kenv)
		return undef;
	sp0 := sp;
	nf := nframe;
	{
		refer: string;
		if(arg(a, n, 3).t == Tstr)
			refer = str(arg(a, n, 3).x);
		v := runframed(e.x, tostring(arg(a, n, 1)), fromjs(tostring(arg(a, n, 2))), refer);
		sp = sp0;
		return objv(arrayof(array[] of {inum(0), v}));
	} exception {
	"js:throw" =>
		framedin = 0;
		sp = sp0;
		nframe = nf;
		return objv(arrayof(array[] of {inum(1), thrown}));
	}
	return undef;
}

# referrer(): what an import() in the script that is running is of
dn_referrer(nil: V, nil, nil: int, nil: V, nil: int): V
{
	for(i := nframe - 1; i >= 0; i--)
		if((u := refersto(frames[i].code)) != nil && u != Prelude)
			return strv(u);
	return undef;
}

# incumbent(): this of the second global whose script it is that is
# running, past our own functions; undefined, the page's
dn_incumbent(nil: V, a, n: int, nil: V, nil: int): V
{
	g := framedglobal(truthy(arg(a, n, 0)));
	if(g < 0)
		return undef;
	return objv(g);
}

fromthere(m: ref Mirror, y: int): int
{
	ny := m.child.nodes[y];
	x := pgd.create(ny.kind, ny.name, ny.ns);
	m.pair(x, y);
	nx := pgd.nodes[x];
	nx.attrs = ny.attrs;
	nx.text = ny.text;
	if(m.child.hasattr(y, "\u0000form"))
		if((f := m.ours(int m.child.attr(y, "\u0000form"))) != 0)
			pgd.setattr(x, "\u0000form", string f);
		else
			pgd.delattr(x, "\u0000form");
	for(c := ny.first; c != 0; c = m.child.nodes[c].next)
		pgd.append(x, fromthere(m, c));
	return x;
}

# framego(el, url): the frame sent there, once this task is done; "", given
# an empty page now; "stay", not loaded when it comes into view;
# "again", to what its element says, the same as before
dn_framego(nil: V, a, n: int, nil: V, nil: int): V
{
	if(pgh.frame == nil)
		return undef;
	if((u := jsarg(a, n, 1)) == "")
		askframe(nodearg(a, n, 0), "blank", nil);
	else if(u == "stay" || u == "again")
		askframe(nodearg(a, n, 0), u, nil);
	else
	{
		if(n > 2)	# by POST: its type and body
			u += "\n" + jsarg(a, n, 2) + "\n" + jsarg(a, n, 3);
		askframe(nodearg(a, n, 0), "go", u);
	}
	return undef;
}

# what the realm holds, roughly (for /env/jstime): objects and their
# slots and elements, strings, compiled code and its source
memreport(): string
{
	nslots := big 0;
	nelems := big 0;
	live := 0;
	for(i := 0; i < nobj; i++) {
		if(i < len oslots && oslots[i] != nil) {
			nslots += big len oslots[i];
			live++;
		}
		if(i < len oelems && oelems[i] != nil)
			nelems += big len oelems[i];
	}
	nchars := big 0;
	nlive := 0;
	for(i = 0; i < nstr && i < len sflat; i++)
		if(sflat[i] != nil) {
			nchars += big len sflat[i];
			nlive++;
		}
	(ncode, nops, nconst, nsrc) := (0, big 0, big 0, big 0);
	for(i = 0; i < len globalcodes; i++)
		(ncode, nops, nconst) = codesize(globalcodes[i], ncode, nops, nconst);
	for(i = 0; i < len globalcodes; i++)
		if(globalcodes[i].whole != nil)
			nsrc += big len globalcodes[i].whole;
	# shapes: the tree from the root (each with what its arrays and index
	# cost when they are its own), and objects' own (dictionaries)
	(nsh, shw, maxtr) := shapesize(rootshape, nil, 0, big 0, 0);
	ndict := 0;
	dictw := big 0;
	for(i = 0; i < nobj && i < len oshape; i++)
		if(okind[i] != Kfree && oshape[i] != nil && oshape[i].owned) {
			ndict++;
			dictw += big (2 * len oshape[i].keys + len oshape[i].index);
		}
	return sys->sprint("memory: %d objects (%d with slots): %bd slots, %bd elements (%bd MB); %d strings, %bd characters; %d functions, %bd operations, %bd constants; %bd characters of source; tables of %d and %d rows; %d shapes of %bd words, most transitions %d; %d dictionaries of %bd words",
		nobj, live, nslots, nelems, (nslots + nelems) * big 24 / big (1024*1024), nlive, nchars, ncode, nops, nconst, nsrc,
		len okind, len sflat, nsh, shw, maxtr, ndict, dictw);
}

shapesize(sh, parent: ref Shape, n: int, w: big, maxtr: int): (int, big, int)
{
	n++;
	w += big 12;
	if(parent == nil || sh.keys != parent.keys)
		w += big (2 * len sh.keys);
	if(sh.index != nil && (parent == nil || sh.index != parent.index))
		w += big len sh.index;
	w += big (4 * sh.ntrans + len sh.transtab);
	if(sh.ntrans > maxtr)
		maxtr = sh.ntrans;
	for(l := sh.trans; l != nil; l = tl l) {
		(nil, nil, ts) := hd l;
		(n, w, maxtr) = shapesize(ts, sh, n, w, maxtr);
	}
	return (n, w, maxtr);
}

codesize(c: ref Code, n: int, ops, consts: big): (int, big, big)
{
	if(c == nil)
		return (n, ops, consts);
	n++;
	ops += big len c.ops;
	consts += big len c.consts;
	for(i := 0; i < len c.funcs; i++)
		(n, ops, consts) = codesize(c.funcs[i], n, ops, consts);
	return (n, ops, consts);
}

preludefrom := 0;	# 1: the host's image; 2: and this realm made it

timereport(): string
{
	how := "";
	case preludefrom {
	1 =>	how = ", from the session's image";
	2 =>	how = ", and making the session's image";
	}
	kept := "";
	if(pgtab != nil)
		kept = sys->sprint(" (kept code: %d scripts and %d functions taken, %d functions compiled here in %d ms, %d not kept; the session keeps %d characters of scripts and %d words of code)", npgscripts, npgfns, npgmiss, tpgshadow, npgfail, pgtab.chars, pgtab.words);
	(nsk, nil, nil, skc) := jsparse->skimstats();
	return sys->sprint("time: prelude %d ms%s; %d scripts, %d characters: parse %d ms, compile %d ms, run %d ms; lazy compiles %d, %d ms (parsing %d, scopes %d, code %d, keeping %d); %d bodies of %d characters passed over",
		tprelude, how, nscripts, scriptchars, tparse, tcompile, trun, nlazy, tlazy, tlzparse, tlzscope, tlzcode, tlzkeep, nsk, skc) + kept +
		sys->sprint("; querySelector %d, %d ms; boxes %d, %d ms; computed styles %d, %d ms; %d tasks, busy %d ms, %d ms more waiting for the page, last ended at %d ms",
		nselect, tselect, nbox, tbox, ncomputed, tcomputed, ntasks, tbusy, twait, tlastbusy);
}

longreport(s: string)
{
	pageconsole("a task has run 8 seconds:\n" + s);
}

strnil(s: string): V
{
	if(s == nil)
		return undef;
	return strv(s);
}

# The promises a task left rejected with nothing to tell of it: the
# page's scripts look at them again in a task of their own, and what is
# still so then is told to its window (unhandledrejection), and the
# console unless a listener there says not to, as an uncaught exception
# is.  One told of that something is told of after all: rejectionhandled.
rejections()
{
	if(unhandled == nil && latehandled == nil)
		return;
	f := getv(objv(pghooks), intern("rejected"));
	for(l := takeunhandled(); l != nil; l = tl l) {
		(p, why, at) := hd l;
		if(f.t == Tobj)
			call4(f, objv(pghooks), objv(p), why, bool(1), at);
		else
			pageconsole("Uncaught (in promise) " + showexc(why));
	}
	lh: list of int;
	for(m := latehandled; m != nil; m = tl m)
		lh = hd m :: lh;
	latehandled = nil;
	for(; lh != nil; lh = tl lh)
		if(f.t == Tobj)
			call3(f, objv(pghooks), objv(hd lh), promisedata(hd lh).result, bool(0));
}

# One task: the hook called with the host's lock held, then its
# microtasks; what it asked of the host is done once the lock is let
# go.  Its result, as a truth value.
fingerhow := array[] of {"start", "move", "end", "cancel", "clicked"};
hookint: int;	# what the last hook gave, if a number

hook(name: string, args: array of V): int
{
	h := pgh;
	tw := sys->millisec();
	h.lock(h.id);
	gen := pgd.gen;
	r := 0;
	tasksince = sys->millisec();
	twait += tasksince - tw;	# (the page was being styled, laid out or painted)
	sp0 := sp;
	nf := nframe;
	{
		f := getv(objv(pghooks), intern(name));
		lastnative = "hook " + name;
		if(f.t == Tobj)
{
			v := call(f, objv(pghooks), args);
			r = truthy(v);
			if(v.t == Tnum)
				hookint = int v.n;
		}
		runjobs();
		rejections();
		if(pgd.gen != gen) {
			f = getv(objv(pghooks), intern("changed"));
			if(f.t == Tobj)
				call(f, objv(pghooks), nil);
		}
		if(mirrors != nil && pgd.gen != gen)
			mirrored();
	} exception e {
	"js:throw" =>
		sp = sp0;
		nframe = nf;
		pageconsole("uncaught " + showexc(thrown));
	"*" =>
		where := tracetext(errtrace());
		if(failcode != nil) {
			op := "?";
			if(failpc >= 0 && failpc < len failcode.ops && failcode.ops[failpc] >= 0 && failcode.ops[failpc] < len opnames)
				op = opnames[failcode.ops[failpc]];
			where = " (op " + op + " in " + failcode.name + " at " + codeplace(failcode, failpc + 1) + "; last native " + lastnative + ")" + where;
		}
		failcode = nil;
		sp = sp0;
		nframe = nf;
		# out of memory, the emulator's or nearly: the realm ends
		# (page1's loop), since what it holds is what there is none of
		if(e == Lowmem || len e >= len Nomem && e[0:len Nomem] == Nomem) {
			if(pgfatal == nil)
				pageconsole("the page's scripts were stopped: they used all the memory there is");
			pgfatal = "out of memory";
		} else
			pageconsole("internal error: " + e + where);
	}
	if(framesheld && h.frame != nil) {	# (the frames it held for this task are let go)
		framesheld = 0;
		h.frame(h.id, 0, "done", nil);
	}
	jarflush();
	ntasks++;
	tbusy += sys->millisec() - tasksince;
	tlastbusy = sys->millisec() - pgt0;
	tasksince = 0;
	h.unlock(h.id);
	if(jstime && tlastbusy - treported >= jsevery) {
		# (as it goes: the last said is where the time went, though
		# the page be closed in the middle of a task)
		treported = tlastbusy;
		r := timereport() + "\n" + memreport();
		if(pgh.profile > 0)
			r += "\n" + profiled(25);
		pageconsole(r);
	}
	asked();
	if(pgd.gen != gen)
		h.changed(h.id);
	return r;
}

# what the scripts have asked of the host, asked
asked()
{
	h := pgh;
	for(l := rev(pgpending); l != nil; l = tl l)
		pick p := hd l {
		Navigate =>
			h.navigate(h.id, p.url, p.replace, p.method, p.ctype, p.body);
		History =>
			h.history(h.id, p.op, p.at, p.state, p.n);
		}
	pgpending = nil;
}

rev(l: list of ref Pending): list of ref Pending
{
	r: list of ref Pending;
	for(; l != nil; l = tl l)
		r = hd l :: r;
	return r;
}

pageconsole(s: string)
{
	if(pgh != nil && pgh.console != nil)
		pgh.console(pgh.id, fromjs(s));
}

# ---- confinement (§6.1) ----
#
# A new process group and namespace holding only the grants, in an
# empty tree (the host's Host.tree, which it removes when the page is
# gone) that then replaces the root; no file descriptors but standard
# error; no devices.  What is granted to be read is bound into the
# tree, and the tree is mounted from a read-only export of itself
# (export(2)): the export refuses every change, in what was granted and
# in the tree's own directories.  What is granted to be written is
# mounted on that.  webfs is not granted as it is: the realm gets an
# origin filter in front of it (originfs.b, §6.2), in its process group,
# so it ends with the page.

confine(grants: list of (string, string, int), shadow, origin: string): string
{
	sys->pctl(Sys->NEWPGRP|Sys->FORKNS|Sys->NEWENV, nil);
	sys->create("/tmp/.js", Sys->OREAD, Sys->DMDIR|8r700);
	if(mkdirs(shadow) < 0)
		return sys->sprint("confine: %s: %r", shadow);
	for(l := grants; l != nil; l = tl l) {
		(dst, src, rw) := hd l;
		if(mkdirs(shadow + dst) < 0)
			return sys->sprint("confine: %s: %r", dst);
		if(dst != Webfs && !rw && sys->bind(src, shadow + dst, Sys->MREPL) < 0)
			return sys->sprint("confine: bind %s %s: %r", src, dst);
	}
	if((e := lend(shadow)) != nil)
		return "confine: " + e;
	for(l = grants; l != nil; l = tl l) {
		(dst, src, rw) := hd l;
		if(dst == Webfs) {
			p := array[2] of ref Sys->FD;
			if(sys->pipe(p) < 0)
				return sys->sprint("confine: pipe: %r");
			ready := chan of string;
			spawn originfs->serve(p[1], origin, src, ready);
			if((e = <-ready) != nil)
				return "confine: " + e;
			p[1] = nil;
			if(sys->mount(p[0], nil, shadow + dst, Sys->MREPL, nil) < 0)
				return sys->sprint("confine: mount the origin filter: %r");
			continue;
		}
		if(rw && sys->bind(src, shadow + dst, Sys->MREPL|Sys->MCREATE) < 0)
			return sys->sprint("confine: bind %s %s: %r", src, dst);
	}
	# (no /tmp: nothing a page's script runs writes files, and no code
	# is made from it for there to be a module to write)
	if(sys->bind(shadow, "/", Sys->MREPL) < 0)
		return sys->sprint("confine: bind %s /: %r", shadow);
	sys->pctl(Sys->NEWFD, 2 :: nil);
	sys->pctl(Sys->NODEVS, nil);
	return nil;
}

# dir mounted from a read-only export of itself.  The export is made in
# a copy of the name space taken before the mount, with no devices: it
# holds no mount of itself, follows no host symbolic link, and ends
# when the realm's name space goes.
lend(dir: string): string
{
	p := array[2] of ref Sys->FD;
	if(sys->pipe(p) < 0)
		return sys->sprint("pipe: %r");
	errc := chan of string;
	spawn lender(dir, p[0], errc);
	p[0] = nil;
	if((e := <-errc) != nil)
		return sys->sprint("export %s: %s", dir, e);
	if(sys->mount(p[1], nil, dir, Sys->MREPL, nil) < 0)
		return sys->sprint("mount %s: %r", dir);
	return nil;
}

lender(dir: string, fd: ref Sys->FD, errc: chan of string)
{
	e: string;
	if(sys->pctl(Sys->FORKNS|Sys->NEWENV|Sys->NODEVS, nil) < 0
	|| sys->export(fd, dir, Sys->EXPASYNC|Sys->EXPREADONLY) < 0)
		e = sys->sprint("%r");
	fd = nil;
	errc <-= e;
}

mkdirs(path: string): int
{
	(ok, nil) := sys->stat(path);
	if(ok >= 0)
		return 0;
	for(i := len path - 1; i > 0; i--)
		if(path[i] == '/')
			break;
	if(i > 0 && mkdirs(path[0:i]) < 0)
		return -1;
	fd := sys->create(path, Sys->OREAD, Sys->DMDIR|8r755);
	if(fd == nil)
		return -1;
	return 0;
}

# the start-up scripts: Intl's, and dom.js with its parts each in place
readprelude(): (string, string, string)
{
	(src, err) := readsrc(Prelude);
	if(err != nil)
		return (nil, nil, err);
	n := len src;
	parts := array[len Preludeparts] of string;
	for(i := 0; i < len Preludeparts; i++) {
		(psrc, perr) := readsrc("/lib/js/" + Preludeparts[i]);
		if(perr != nil)
			return (nil, nil, perr);
		parts[i] = psrc;
		n += len psrc;
	}
	# (in one pass: a part spliced in at a time copied it all each time)
	whole := "";
	from := 0;
	for(c := 0; c + 5 < len src; c++)
		if(src[c] == '\n' && src[c+1] == '/' && src[c+2] == '/' && src[c+3] == ' ') {
			for(e := c + 4; e < len src && src[e] >= 'a' && src[e] <= 'z'; e++)
				;
			if(e + 3 >= len src || src[e:e+4] != ".js\n")
				continue;
			for(i = 0; i < len parts && (parts[i] == nil || Preludeparts[i] != src[c+4:e+3]); i++)
				;
			if(i == len parts)
				continue;
			whole += src[from:c+1];
			whole += parts[i];
			parts[i] = nil;
			from = c + 1;
		}
	whole += src[from:];
	if(len whole != n)
		return (nil, nil, Prelude + " does not say where each of its parts goes");
	src = whole;
	(isrc, ierr) := readsrc(Intlsrc);
	return (isrc, src, ierr);
}

readsrc(path: string): (string, string)
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return (nil, sys->sprint("cannot open %s: %r", path));
	return (jslex->utf16(readfd(fd)), nil);
}

# all of a file (the buffer doubles: a script of megabytes is read in
# linear time, not copied again at every block)
readfd(fd: ref Sys->FD): array of byte
{
	buf := array[65536] of byte;
	n := 0;
	for(;;) {
		if(n == len buf) {
			nb := array[2 * len buf] of byte;
			nb[0:] = buf;
			buf = nb;
		}
		k := sys->read(fd, buf[n:], len buf - n);
		if(k <= 0)
			break;
		n += k;
	}
	return buf[0:n];
}

# ---- strings ----
#
# The engine's strings are UTF-16, a character past U+FFFF two of theirs;
# the document's hold each character whole.  (They were passed as they
# were: an emoji the page's markup had was one long to its scripts, and
# equal to none of theirs.)  A half alone stays as it is.

tojs(s: string): string
{
	n := len s;
	for(i := 0; i < n; i++)
		if(s[i] > 16rFFFF)
			break;
	if(i == n)
		return s;
	r := s[0:i];
	for(; i < n; i++) {
		c := s[i];
		if(c > 16rFFFF) {
			c -= 16r10000;
			r[len r] = 16rD800 + (c >> 10);
			c = 16rDC00 + (c & 16r3FF);
		}
		r[len r] = c;
	}
	return r;
}

fromjs(s: string): string
{
	n := len s;
	for(i := 0; i < n; i++)
		if((c := s[i]) >= 16rD800 && c <= 16rDBFF)
			break;
	if(i == n)
		return s;
	r := s[0:i];
	for(; i < n; i++) {
		c := s[i];
		if(c >= 16rD800 && c <= 16rDBFF && i+1 < n && s[i+1] >= 16rDC00 && s[i+1] <= 16rDFFF) {
			c = 16r10000 + ((c - 16rD800) << 10) + (s[i+1] - 16rDC00);
			i++;
		}
		r[len r] = c;
	}
	return r;
}

# bytes as a string of one character each (0 to 255), and back
bytestr(b: array of byte): string
{
	s := "";
	for(i := 0; i < len b; i++)
		s[i] = int b[i];
	return s;
}

strbytes(s: string): array of byte
{
	b := array[len s] of byte;
	for(i := 0; i < len s; i++)
		b[i] = byte s[i];
	return b;
}

sameb(a, b: array of byte): int
{
	if(len a != len b)
		return 0;
	for(i := 0; i < len a; i++)
		if(a[i] != b[i])
			return 0;
	return 1;
}

# UTF-16 as UTF-8 (a lone surrogate as U+FFFD)
utf8bytes(s: string): array of byte
{
	n := 0;
	for(i := 0; i < len s; i++) {
		c := s[i];
		if(c < 16r80)
			n++;
		else if(c < 16r800)
			n += 2;
		else if(c >= 16rD800 && c <= 16rDBFF && i + 1 < len s && s[i+1] >= 16rDC00 && s[i+1] <= 16rDFFF) {
			n += 4;
			i++;
		} else if(c >= 16r10000)
			n += 4;	# whole, as the document's text has it: an emoji (page-fuzz 2501452)
		else
			n += 3;
	}
	b := array[n] of byte;
	k := 0;
	for(i = 0; i < len s; i++) {
		c := s[i];
		if(c >= 16rD800 && c <= 16rDBFF && i + 1 < len s && s[i+1] >= 16rDC00 && s[i+1] <= 16rDFFF) {
			c = 16r10000 + ((c - 16rD800) << 10) + (s[i+1] - 16rDC00);
			i++;
		} else if(c >= 16rD800 && c <= 16rDFFF)
			c = 16rFFFD;
		if(c < 16r80)
			b[k++] = byte c;
		else if(c < 16r800) {
			b[k++] = byte (16rC0 | (c >> 6));
			b[k++] = byte (16r80 | (c & 16r3F));
		} else if(c < 16r10000) {
			b[k++] = byte (16rE0 | (c >> 12));
			b[k++] = byte (16r80 | ((c >> 6) & 16r3F));
			b[k++] = byte (16r80 | (c & 16r3F));
		} else {
			b[k++] = byte (16rF0 | (c >> 18));
			b[k++] = byte (16r80 | ((c >> 12) & 16r3F));
			b[k++] = byte (16r80 | ((c >> 6) & 16r3F));
			b[k++] = byte (16r80 | (c & 16r3F));
		}
	}
	return b;
}

jsarg(a, n, i: int): string
{
	return fromjs(tostring(arg(a, n, i)));
}

# ---- the natives ----

domnatives(): int
{
	o := newplain();
	method(o, "kind", 1, dn_kind);
	method(o, "name", 1, dn_name);
	method(o, "ns", 1, dn_ns);
	method(o, "parent", 1, dn_parent);
	method(o, "first", 1, dn_first);
	method(o, "shown", 2, dn_shown);
	method(o, "last", 1, dn_last);
	method(o, "next", 1, dn_next);
	method(o, "prev", 1, dn_prev);
	method(o, "attr", 2, dn_attr);
	method(o, "setattr", 3, dn_setattr);
	method(o, "delattr", 2, dn_delattr);
	method(o, "cspmeta", 2, dn_cspmeta);
	method(o, "cspinline", 3, dn_cspinline);
	method(o, "csptold", 0, dn_csptold);
	method(o, "attrs", 1, dn_attrs);
	method(o, "data", 1, dn_data);
	method(o, "setdata", 2, dn_setdata);
	method(o, "textof", 1, dn_textof);
	method(o, "create", 3, dn_create);
	method(o, "insert", 3, dn_insert);
	method(o, "remove", 1, dn_remove);
	method(o, "children", 2, dn_children);
	method(o, "onmiss", 2, dn_onmiss);
	method(o, "descendants", 3, dn_descendants);
	method(o, "match", 3, dn_match);
	method(o, "attachshadow", 2, dn_attachshadow);
	method(o, "adopt", 2, dn_adopt);
	method(o, "shadowroots", 0, dn_shadowroots);
	method(o, "select", 3, dn_select);
	method(o, "parse", 3, dn_parse);
	method(o, "fragment", 5, dn_fragment);
	method(o, "parsedoc", 2, dn_parsedoc);
	method(o, "parser", 3, dn_parselive);
	method(o, "charset", 0, dn_charset);
	method(o, "encquery", 1, dn_encquery);
	method(o, "markup", 3, dn_markup);
	method(o, "box", 1, dn_box);
	method(o, "image", 1, dn_image);
	method(o, "computed", 2, dn_computed);
	method(o, "taskno", 0, dn_taskno);
	method(o, "live", 1, dn_live);
	method(o, "still", 0, dn_still);
	method(o, "media", 1, dn_media);
	method(o, "viewport", 0, dn_viewport);
	method(o, "elscroll", 5, dn_elscroll);
	method(o, "now", 0, dn_now);
	method(o, "timer", 2, dn_timer);
	method(o, "fetch", 7, dn_fetch);
	method(o, "fetchstop", 1, dn_fetchstop);
	method(o, "fetchsync", 1, dn_fetchsync);
	method(o, "fetchwait", 5, dn_fetchwait);
	method(o, "navigate", 2, dn_navigate);
	method(o, "scroll", 2, dn_scroll);
	method(o, "history", 4, dn_history);
	method(o, "log", 1, dn_log);
	method(o, "eval", 2, dn_eval);
	method(o, "modparse", 3, dn_modparse);
	method(o, "modset", 3, dn_modset);
	method(o, "modlink", 1, dn_modlink);
	method(o, "modeval", 1, dn_modeval);
	method(o, "modns", 1, dn_modns);
	method(o, "modmeta", 2, dn_modmeta);
	method(o, "digest", 2, dn_digest);
	method(o, "bytes", 2, dn_bytes);
	method(o, "htmldda", 1, dn_htmldda);
	method(o, "handled", 2, dn_handled);
	method(o, "random", 1, dn_random);
	method(o, "gen", 0, dn_gen);
	method(o, "storeload", 1, dn_storeload);
	method(o, "jaradd", 1, dn_jaradd);
	method(o, "cookies", 4, dn_cookies);
	method(o, "crypt", 8, dn_crypt);
	method(o, "flate", 3, dn_flate);
	method(o, "evalhook", 1, dn_evalhook);
	method(o, "pct", 2, dn_pct);
	method(o, "idna", 1, dn_idna);
	method(o, "hasjar", 0, dn_hasjar);
	method(o, "storesave", 2, dn_storesave);
	method(o, "drain", 0, dn_drain);
	method(o, "fixproto", 1, dn_fixproto);
	method(o, "loaded", 0, dn_loaded);
	method(o, "focus", 1, dn_focus);
	method(o, "press", 1, dn_press);
	method(o, "textrects", 2, dn_textrects);
	method(o, "nodeat", 2, dn_nodeat);
	method(o, "rects", 1, dn_rects);
	method(o, "bbox", 1, dn_bbox);
	method(o, "canvas", 3, dn_canvas);
	method(o, "frameload", 1, dn_frameload);
	method(o, "framebind", 3, dn_framebind);
	method(o, "frameruns", 1, dn_frameruns);
	method(o, "frameglobal", 2, dn_frameglobal);
	method(o, "evalin", 3, dn_evalin);
	method(o, "incumbent", 0, dn_incumbent);
	method(o, "frameeval", 2, dn_frameeval);
	method(o, "referrer", 0, dn_referrer);
	method(o, "framego", 2, dn_framego);
	method(o, "worker", 3, dn_worker);
	value(o, "inworker", bool(pgh.inworker));
	value(o, "url", strv(tojs(pgh.url)));
	value(o, "quirks", bool(pgh.doc.quirks == 1));
	value(o, "xml", bool(pgh.doc.xml));
	return o;
}

# A realm takes half as much again while it starts as it keeps: a page
# that makes dozens of workers at once has them start a few at a time.
# One ended as it starts leaves its place taken: after three seconds
# it is another's.  And none starts while the heap is nearly full, for
# ten: what the page before had may not have been let go yet.
maystart(starts: chan of int, sh: ref Js->Shared)
{
	for(t := 0; t < 10000 && sh.lowmem > 1; t += 10)
		sys->sleep(10);
	for(t = 0; t < 3000; t += 10)
		alt {
		starts <-= 1 =>
			return;
		* =>
			sys->sleep(10);
		}
	started(starts);
	alt {
	starts <-= 1 =>
		;
	* =>
		;
	}
}

started(starts: chan of int)
{
	alt {
	<-starts =>
		;
	* =>
		;
	}
}

nodearg(a, n, i: int): int
{
	v := arg(a, n, i);
	if(v.t != Tnum)
		typeerr("not a node");
	x := int v.n;
	if(x < 1 || x >= pgd.n)
		typeerr("not a node");
	return x;
}

# a node or 0
nodearg0(a, n, i: int): int
{
	v := arg(a, n, i);
	if(v.t != Tnum || int v.n == 0)
		return 0;
	return nodearg(a, n, i);
}

inum(i: int): V
{
	return V(Tnum, 0, real i);
}

# Content Security Policy, what of it is the host's (csp.m): a <meta>
# that says one, of a page at the address given
dn_cspmeta(nil: V, a, n: int, nil: V, nil: int): V
{
	if(csp != nil)
		csp->meta(pgd, nodearg(a, n, 0), jsarg(a, n, 1));
	return undef;
}

# whether text counts, inline in a node: the directive, node, text
dn_cspinline(nil: V, a, n: int, nil: V, nil: int): V
{
	if(csp == nil || pgd.policies == nil)
		return bool(1);
	return bool(csp->inline(pgd, jsarg(a, n, 0), nodearg(a, n, 1), jsarg(a, n, 2)));
}

# what the host has refused since last asked, in order: of each the
# directive, what was not had, how it began, the element or 0, the
# policy and whether it only reports, and for what a frame of the page's
# was not let have, its document here
dn_csptold(nil: V, nil, nil: int, nil: V, nil: int): V
{
	r := csptolds(pgd, nil, nil);
	for(m := mirrors; m != nil; m = tl m)
		if((hd m).child != nil)
			r = csptolds((hd m).child, hd m, r);
	v := array[len r] of V;
	for(i := len r; r != nil; r = tl r)
		v[--i] = hd r;
	return objv(arrayof(v));
}

csptolds(d: ref Dom->Doc, m: ref Mirror, r: list of V): list of V
{
	o: list of ref Dom->Told;
	for(l := d.csptold; l != nil && !(hd l).said; l = tl l) {
		(hd l).said = 1;
		o = hd l :: o;
	}
	for(; o != nil; o = tl o) {
		t := hd o;
		(n, root) := (t.node, 0);
		if(m != nil) {
			root = m.root;
			if(n != 0)
				n = m.ours(n);
		}
		r = objv(arrayof(array[] of {strv(t.what), strv(t.blocked), strv(t.sample), inum(n), strv(t.p.text), bool(t.p.report), inum(root)})) :: r;
	}
	return r;
}

dn_kind(nil: V, a, n: int, nil: V, nil: int): V
{
	return inum(pgd.nodes[nodearg(a, n, 0)].kind);
}

dn_name(nil: V, a, n: int, nil: V, nil: int): V
{
	return strv(tojs(pgd.nodes[nodearg(a, n, 0)].name));
}

dn_ns(nil: V, a, n: int, nil: V, nil: int): V
{
	return inum(pgd.nodes[nodearg(a, n, 0)].ns);
}

dn_parent(nil: V, a, n: int, nil: V, nil: int): V
{
	return inum(pgd.nodes[nodearg(a, n, 0)].parent);
}

# an interface's own attributes and operations made enumerable (Web IDL
# 3.7): of a prototype, or with a second argument true of a constructor.
# Every interface has it done as the realm starts, thousands of names
dn_shown(nil: V, a, n: int, nil: V, nil: int): V
{
	o := arg(a, n, 0);
	if(o.t != Tobj || okind[o.x] == Kproxy)
		return undef;
	ctor := truthy(arg(a, n, 1));
	sh := ownshape(o.x);
	for(i := 0; i < sh.n; i++) {
		if((sh.attrs[i] & (Aenum|Aconf)) != Aconf || int atomsym[sh.keys[i]])
			continue;
		s := atomstr[sh.keys[i]];
		if(s == "constructor" || s != nil && s[0] == '_' || ctor && (s == "prototype" || s == "name" || s == "length"))
			continue;
		sh.attrs[i] |= Aenum;
	}
	if(!truthy(arg(a, n, 2)))
		return undef;
	# (and a getter called get, as a defineProperty's is, by its attribute's name)
	keys := array[sh.n] of int;
	keys[0:] = sh.keys[0:sh.n];
	for(i = 0; i < len keys; i++) {
		if(int atomsym[keys[i]])
			continue;
		(ok, v, at) := getownprop(o.x, keys[i]);
		if(!ok || (at & Aacc) == 0)
			continue;
		k := strv(atomstr[keys[i]]);
		if(v.x >= 0)
			named(v.x, "get", k, 1);
		if(v.n >= 0.0)
			named(int v.n, "set", k, 2);
	}
	return undef;
}

named(f: int, was: string, k: V, how: int)
{
	(ok, v, at) := getownprop(f, aname);
	if(ok && (at & Aacc) == 0 && v.t == Tstr && tostring(v) == was)
		setfnname(objv(f), k, how);
}

dn_first(nil: V, a, n: int, nil: V, nil: int): V
{
	return inum(pgd.nodes[nodearg(a, n, 0)].first);
}

dn_last(nil: V, a, n: int, nil: V, nil: int): V
{
	return inum(pgd.nodes[nodearg(a, n, 0)].last);
}

dn_next(nil: V, a, n: int, nil: V, nil: int): V
{
	return inum(pgd.nodes[nodearg(a, n, 0)].next);
}

dn_prev(nil: V, a, n: int, nil: V, nil: int): V
{
	return inum(pgd.nodes[nodearg(a, n, 0)].prev);
}

dn_attr(nil: V, a, n: int, nil: V, nil: int): V
{
	x := nodearg(a, n, 0);
	name := jsarg(a, n, 1);
	if(pgd.under != nil) {
		(has, v) := pgd.own(x, name);
		if(has)
			return strv(tojs(v));
		return null;
	}
	for(l := pgd.nodes[x].attrs; l != nil; l = tl l)
		if((hd l).t0 == name)
			return strv(tojs((hd l).t1));
	return null;
}

dn_setattr(nil: V, a, n: int, nil: V, nil: int): V
{
	x := nodearg(a, n, 0);
	pgd.setattr(x, jsarg(a, n, 1), jsarg(a, n, 2));
	return undef;
}

dn_delattr(nil: V, a, n: int, nil: V, nil: int): V
{
	x := nodearg(a, n, 0);
	pgd.delattr(x, jsarg(a, n, 1));
	return undef;
}

# [name, value, name, value, ...]
# an element's attributes as its page has them: without the engine's own
# (popover-open, a namespace: a zero first), and a control's state as it
# was given, not as it is (Dom->WAS)
attrsof(nd: ref Dom->Node): list of (string, string)
{
	own := 0;
	for(l := nd.attrs; l != nil && !own; l = tl l)
		own = (hd l).t0 != nil && (hd l).t0[0] == 0;
	if(!own)
		return nd.attrs;
	r, was: list of (string, string);
	for(l = nd.attrs; l != nil; l = tl l) {
		(k, v) := hd l;
		if(k == nil || k[0] != 0 || len k > 4 && k[0:4] == "\u0000ns ")	# (one in a namespace of its own: dom.js's foreignattr)
			r = hd l :: r;
		else if(len k > len Dom->WAS && k[0:len Dom->WAS] == Dom->WAS)
			was = (k[len Dom->WAS:], v) :: was;
	}
	out: list of (string, string);
	for(; r != nil; r = tl r) {
		(k, v) := hd r;
		left: list of (string, string);
		keep := 1;
		for(; was != nil; was = tl was)
			if((hd was).t0 == k) {
				keep = (hd was).t1 != nil;
				if(keep)
					v = (hd was).t1[1:];
			} else
				left = hd was :: left;
		was = left;
		if(keep)
			out = (k, v) :: out;
	}
	for(; was != nil; was = tl was)
		if((hd was).t1 != nil)
			out = ((hd was).t0, (hd was).t1[1:]) :: out;
	return out;
}

dn_attrs(nil: V, a, n: int, nil: V, nil: int): V
{
	x := nodearg(a, n, 0);
	l := attrsof(pgd.nodes[x]);
	r := array[2 * len l] of V;
	i := 0;
	for(; l != nil; l = tl l) {
		(nm, v) := hd l;
		if(pgd.under != nil) {	# (its own, not as an animation has them)
			has: int;
			(has, v) = pgd.own(x, nm);
			if(!has)
				continue;
		}
		r[i++] = strv(tojs(nm));
		r[i++] = strv(tojs(v));
	}
	return objv(arrayof(r[0:i]));
}

dn_data(nil: V, a, n: int, nil: V, nil: int): V
{
	return strv(tojs(pgd.nodes[nodearg(a, n, 0)].text));
}

dn_setdata(nil: V, a, n: int, nil: V, nil: int): V
{
	x := nodearg(a, n, 0);
	pgd.settext(x, jsarg(a, n, 1));
	return undef;
}

dn_textof(nil: V, a, n: int, nil: V, nil: int): V
{
	return strv(tojs(pgd.textof(nodearg(a, n, 0))));
}

dn_create(nil: V, a, n: int, nil: V, nil: int): V
{
	kind := toint32(arg(a, n, 0));
	if(kind < Dom->Document || kind > Dom->Comment)
		typeerr("no such kind of node");
	ns := toint32(arg(a, n, 2));
	x := pgd.create(kind, jsarg(a, n, 1), ns);
	if(kind == Dom->Document && pgd.nodes[x].name != "#document")
		pgd.nodes[x].name = "#document-fragment";	# (what is in it has no root: style.b's docroot)
	return inum(x);
}

dn_insert(nil: V, a, n: int, nil: V, nil: int): V
{
	p := nodearg(a, n, 0);
	c := nodearg(a, n, 1);
	b := nodearg0(a, n, 2);
	pgd.insert(p, c, b);
	return undef;
}

dn_remove(nil: V, a, n: int, nil: V, nil: int): V
{
	pgd.remove(nodearg(a, n, 0));
	return undef;
}

# the children of x, all or only its elements
# the function that says what the document's named properties are, asked
# where it has none of its own (Js's get)
dn_onmiss(nil: V, a, n: int, nil: V, nil: int): V
{
	(o, f) := (arg(a, n, 0), arg(a, n, 1));
	if(o.t == Tobj && iscallable(f))
		(missobj, missfn) = (o.x, f);
	return undef;
}

dn_children(nil: V, a, n: int, nil: V, nil: int): V
{
	x := nodearg(a, n, 0);
	elems := truthy(arg(a, n, 1));
	k := 0;
	for(c := pgd.nodes[x].first; c != 0; c = pgd.nodes[c].next)
		if(!elems || pgd.nodes[c].kind == Dom->Element)
			k++;
	r := array[k] of V;
	k = 0;
	for(c = pgd.nodes[x].first; c != 0; c = pgd.nodes[c].next)
		if(!elems || pgd.nodes[c].kind == Dom->Element)
			r[k++] = inum(c);
	return objv(arrayof(r));
}

# the elements under x in document order: those with a name ("*": all),
# or (by "class") those having every one of a set of classes, or (by
# "id") the first with an id
dn_descendants(nil: V, a, n: int, nil: V, nil: int): V
{
	x := nodearg(a, n, 0);
	how := jsarg(a, n, 1);
	what := jsarg(a, n, 2);
	classes: list of string;
	if(how == "classq")	# (without case, as a quirks page's are)
		(nil, classes) = sys->tokenize(lowerascii(what), " \t\n\r\f");
	if(how == "class")
		(nil, classes) = sys->tokenize(what, " \t\n\r\f");
	lname := lowerascii(what);
	r: list of int;
	k := 0;
	for(m := pgd.nodes[x].first; m != 0; m = nextin(m, x)) {
		nd := pgd.nodes[m];
		if(nd.kind != Dom->Element)
			continue;
		case how {
		"name" =>
			if(what != "*" && (pgd.xml || nd.ns != Dom->HTML || lname == what || nd.name != lname) && (nd.name != what || nd.ns == Dom->HTML && !pgd.xml && lname != what))
				continue;
		"class" =>
			if(classes == nil || !hasclasses(pgd.attr(m, "class"), classes))
				continue;
		"classq" =>
			if(classes == nil || !hasclasses(lowerascii(pgd.attr(m, "class")), classes))
				continue;
		"id" =>
			if(what == "" || pgd.attr(m, "id") != what)
				continue;
			return inum(m);
		"ids" =>	# (every one, where a page has several)
			if(what == "" || pgd.attr(m, "id") != what)
				continue;
		"nameattr" =>
			if(pgd.attr(m, "name") != what)
				continue;
		}
		r = m :: r;
		k++;
	}
	if(how == "id")
		return inum(0);
	v := array[k] of V;
	for(; r != nil; r = tl r)
		v[--k] = inum(hd r);
	return objv(arrayof(v));
}

nextin(m, top: int): int
{
	if(pgd.nodes[m].first != 0)
		return pgd.nodes[m].first;
	while(m != top && m != 0) {
		if(pgd.nodes[m].next != 0)
			return pgd.nodes[m].next;
		m = pgd.nodes[m].parent;
	}
	return 0;
}

hasclasses(attr: string, want: list of string): int
{
	(nil, have) := sys->tokenize(attr, " \t\n\r\f");
	for(; want != nil; want = tl want) {
		l := have;
		for(; l != nil; l = tl l)
			if(hd l == hd want)
				break;
		if(l == nil)
			return 0;
	}
	return 1;
}

lowerascii(s: string): string
{
	for(i := 0; i < len s; i++)
		if(s[i] >= 'A' && s[i] <= 'Z')
			break;
	if(i == len s)
		return s;
	r := s;
	for(; i < len r; i++)
		if(r[i] >= 'A' && r[i] <= 'Z')
			r[i] += 'a' - 'A';
	return r;
}

# 1, 0, or -1 if not a valid selector
# host's shadow root is fragment root: style and layout use the flat tree
dn_attachshadow(nil: V, a, n: int, nil: V, nil: int): V
{
	host := nodearg(a, n, 0);
	root := nodearg(a, n, 1);
	if(pgd.nodes[host].kind != Dom->Element || pgd.nodes[root].kind != Dom->Document)
		typeerr("not a host and a shadow root");
	pgd.attachshadow(host, root);
	return undef;
}

# the document's shadow roots as the page came (declarative ones):
# [host, root, mode, ...]
dn_shadowroots(nil: V, nil, nil: int, nil: V, nil: int): V
{
	r: list of V;
	k := 0;
	for(l := pgd.shadows; l != nil; l = tl l) {
		(h, s) := hd l;
		r = strv(tojs(pgd.attr(s, "mode"))) :: inum(s) :: inum(h) :: r;
		k += 3;
	}
	v := array[k] of V;
	for(i := 0; r != nil; r = tl r)
		v[i++] = hd r;
	# (r was built backwards in threes: put each three in order)
	for(i = 0; i + 2 < k; i += 3)
		(v[i], v[i+2]) = (v[i+2], v[i]);
	return objv(arrayof(v));
}

# the text of the style sheets root (a shadow root, or the document) has adopted
dn_adopt(nil: V, a, n: int, nil: V, nil: int): V
{
	root := nodearg(a, n, 0);
	l := arg(a, n, 1);
	if(l.t != Tobj)
		typeerr("not an array");
	k := int lengthof(l);
	t := array[k] of string;
	for(i := 0; i < k; i++)
		t[i] = fromjs(tostring(getidx(l, real i)));
	pgd.adopt(root, t);
	return undef;
}

dn_match(nil: V, a, n: int, nil: V, nil: int): V
{
	x := nodearg(a, n, 0);
	scope := 0;
	if((sv := arg(a, n, 2)).t == Tnum)
		scope = int sv.n;
	return inum(pgh.match(pgh.id, x, jsarg(a, n, 1), scope));
}

# all: an array of nodes; else the first, or 0; null if not a valid selector
dn_select(nil: V, a, n: int, nil: V, nil: int): V
{
	x := nodearg(a, n, 0);
	all := truthy(arg(a, n, 2));
	st0 := sys->millisec();
	(ok, l) := pgh.select(pgh.id, x, jsarg(a, n, 1), all);
	nselect++;
	tselect += sys->millisec() - st0;
	if(ok < 0)
		return null;
	if(!all) {
		if(l == nil)
			return inum(0);
		return inum(hd l);
	}
	r := array[len l] of V;
	for(i := 0; l != nil; l = tl l)
		r[i++] = inum(hd l);
	return objv(arrayof(r));
}

# markup parsed into new nodes of the document, not in the tree: an
# array of the top ones
# the nodes of a body's content; whole, a document's [html, head, body],
# the html element without its children
dn_parse(nil: V, a, n: int, nil: V, nil: int): V
{
	s := jsarg(a, n, 0);
	whole := truthy(arg(a, n, 1));
	how := whole;
	if(!whole && truthy(arg(a, n, 2)))	# (no scripts run there: dom.js's scriptless)
		how = 4;
	src := pgh.parse(pgh.id, s, how);
	if(src == nil)
		return objv(arrayof(array[0] of V));
	if(whole) {
		v := array[3] of {* => inum(0)};
		if((h := src.find(1, Dom->Thtml)) != 0) {
			y := pgd.create(src.nodes[h].kind, src.nodes[h].name, src.nodes[h].ns);
			pgd.nodes[y].attrs = src.nodes[h].attrs;
			v[0] = inum(y);
		}
		if((hn := src.find(1, Dom->Thead)) != 0)
			v[1] = inum(copynode(src, hn));
		if((b := src.find(1, Dom->Tbody)) != 0)
			v[2] = inum(copynode(src, b));
		return objv(arrayof(v));
	}
	return kidsof(src, src.find(1, Dom->Tbody));
}

# copies of what node x of src has in it, an array of the top ones
kidsof(src: ref Dom->Doc, x: int): V
{
	r: list of int;
	k := 0;
	if(x != 0)
		for(c := src.nodes[x].first; c != 0; c = src.nodes[c].next) {
			r = copynode(src, c) :: r;
			k++;
		}
	v := array[k] of V;
	for(; r != nil; r = tl r)
		v[--k] = inum(hd r);
	return objv(arrayof(v));
}

# markup as the content of an element: its name, namespace, html.m's
# flags and its encoding attribute
dn_fragment(nil: V, a, n: int, nil: V, nil: int): V
{
	src := pgh.fragment(pgh.id, jsarg(a, n, 0), jsarg(a, n, 1), toint32(arg(a, n, 2)), toint32(arg(a, n, 3)), jsarg(a, n, 4));
	if(src == nil)
		return objv(arrayof(array[0] of V));
	return kidsof(src, src.nodes[1].first);
}

# a whole document, HTML or XML, read from markup: its node, not in the
# page's tree, and whether it is in quirks mode
# what the page was decoded from
dn_charset(nil: V, nil, nil: int, nil: V, nil: int): V
{
	return strv(tojs(pgd.charset));
}

# a query as the page's encoding has it
dn_encquery(nil: V, a, n: int, nil: V, nil: int): V
{
	u := pgd.encquery("http:" + jsarg(a, n, 0));
	return strv(u[5:]);
}

# a form's body: its bytes, a character each
bodyarg(a, n, i: int): array of byte
{
	s := jsarg(a, n, i);
	b := array[len s] of byte;
	for(i = 0; i < len s; i++)
		b[i] = byte s[i];
	return b;
}

# parser(op, n, s): [what html.m's call answered, the last node there was before it]
dn_parselive(nil: V, a, n: int, nil: V, nil: int): V
{
	op := toint32(arg(a, n, 0));
	x := toint32(arg(a, n, 1));
	s := "";
	if(op == 1)
		s = jsarg(a, n, 2);
	was := pgd.n - 1;
	r := pgh.live(pgh.id, op, x, s);
	return objv(arrayof(array[] of {inum(r), inum(was)}));
}
dn_parsedoc(nil: V, a, n: int, nil: V, nil: int): V
{
	s := jsarg(a, n, 0);
	whole := 3;
	if(truthy(arg(a, n, 1)))
		whole = 2;	# (XML)
	else if(truthy(arg(a, n, 2)))
		whole = 1;	# (its scripts are to run)
	src := pgh.parse(pgh.id, s, whole);
	if(src == nil)
		typeerr("the document cannot be read");
	return objv(arrayof(array[] of {inum(copynode(src, 1)), bool(src.quirks == 1), inum(src.quirks)}));
}

# whether HTML has an entity of the name s
entityis(s: string): int
{
	src := pgh.parse(pgh.id, "x&" + s + ";", 1);	# (one that is a blank alone is no text of a page)
	if(src == nil)
		return 0;
	for(x := 1; x < len src.nodes; x++)
		if(src.nodes[x] != nil && src.nodes[x].kind == Dom->Text)
			return src.nodes[x].text != "x&" + s + ";";
	return 0;
}

copynode(src: ref Dom->Doc, x: int): int
{
	s := src.nodes[x];
	y := pgd.create(s.kind, s.name, s.ns);
	d := pgd.nodes[y];
	d.attrs = s.attrs;
	d.text = s.text;
	if(s.tag == Dom->Tform && s.ns == Dom->HTML)
		copied = (x, y);
	else if(src.hasattr(x, "\u0000form")) {	# (html.b's mark: its form by its number here)
		(was, now) := copied;
		if(int src.attr(x, "\u0000form") == was)
			pgd.setattr(y, "\u0000form", string now);
		else
			pgd.delattr(y, "\u0000form");
	}
	for(c := s.first; c != 0; c = src.nodes[c].next)
		pgd.append(y, copynode(src, c));
	return y;
}
copied: (int, int);	# the last form copynode copied, and what it made

# node x as HTML (§13.3): itself and what it holds, or only what it holds
# the first node in x: of a template whose contents a script has asked
# for, the first of those, which are apart (dom.js's templatecontent)
held(x: int): int
{
	if(pgd.nodes[x].tag == Dom->Ttemplate && pgd.hasattr(x, "\u0000content"))
		x = int pgd.attr(x, "\u0000content");
	return pgd.nodes[x].first;
}

dn_markup(nil: V, a, n: int, nil: V, nil: int): V
{
	x := nodearg(a, n, 0);
	outer := truthy(arg(a, n, 1));
	noscripttext = !truthy(arg(a, n, 2));
	parts: list of string;
	if(outer)
		parts = markup(x, parts);
	else if(pgd.nodes[x].kind != Dom->Element || pgd.nodes[x].ns != Dom->HTML || !voidel(pgd.nodes[x].name))
		for(c := held(x); c != 0; c = pgd.nodes[c].next)
			parts = markup(c, parts);
	return strv(tojs(joinrev(parts)));
}

# the strings of l, last first, joined: halves at a time, so that
# each character is copied O(log n) times, not O(n)
joinrev(l: list of string): string
{
	a := array[len l] of string;
	for(i := len a - 1; l != nil; l = tl l)
		a[i--] = hd l;
	return joinarr(a);
}

joinarr(a: array of string): string
{
	case len a {
	0 =>
		return "";
	1 =>
		return a[0];
	}
	m := len a / 2;
	return joinarr(a[0:m]) + joinarr(a[m:]);
}

voidel(name: string): int
{
	case name {
	"area" or "base" or "basefont" or "bgsound" or "br" or "col" or "embed" or "frame" or
	"hr" or "img" or "input" or "keygen" or "link" or "meta" or "param" or "source" or
	"track" or "wbr" =>
		return 1;
	}
	return 0;
}

rawtext(name: string): int
{
	case name {
	"style" or "script" or "xmp" or "iframe" or "noembed" or "noframes" or "plaintext" =>
		return 1;
	"noscript" =>
		return noscripttext;
	}
	return 0;
}
noscripttext := 1;	# whether scripts run where what is being written out is

# attribute k's name as it is written: with its prefix, if a script gave
# it one in a namespace (dom.js's newprefix)
qualname(nd: ref Dom->Node, k: string): string
{
	pre := "\u0000";
	for(l := nd.attrs; l != nil; l = tl l)
		if((hd l).t0 == "\u0000pre " + k)
			pre = (hd l).t1;
	i: int;
	loc := k;
	if(k != nil && k[0] == 0) {
		for(i = len k; i > 0 && k[i-1] != ' '; i--)
			;
		loc = k[i:];
	} else if(pre != "\u0000")
		for(i = 0; i < len k; i++)
			if(k[i] == ':') {
				loc = k[i+1:];
				break;
			}
	if(pre == "\u0000" || pre == nil)
		return loc;
	return pre + ":" + loc;
}

markup(x: int, parts: list of string): list of string
{
	nd := pgd.nodes[x];
	case nd.kind {
	Dom->Element =>
		s := "<" + nd.name;
		if(pgd.hasattr(x, "\u0000is") && !pgd.hasattr(x, "is"))	# (what it was made with, dom.js's keptis)
			s += " is=\"" + escapehtml(pgd.attr(x, "\u0000is"), 1) + "\"";
		for(l := attrsof(nd); l != nil; l = tl l)
			s += " " + htmlname(nd, (hd l).t0) + "=\"" + escapehtml((hd l).t1, 1) + "\"";
		parts = s + ">" :: parts;
		if(nd.ns == Dom->HTML && voidel(nd.name))
			return parts;
		for(c := held(x); c != 0; c = pgd.nodes[c].next)
			parts = markup(c, parts);
		parts = "</" + nd.name + ">" :: parts;
	Dom->Text =>
		p := pgd.nodes[nd.parent];
		if(nd.parent != 0 && p.kind == Dom->Element && p.ns == Dom->HTML && rawtext(p.name))
			parts = nd.text :: parts;
		else
			parts = escapehtml(nd.text, 0) :: parts;
	Dom->Comment =>
		if(len nd.name > 1 && nd.name[0] == '?')	# a processing instruction
			parts = "<" + nd.name + " " + nd.text + "?>" :: parts;
		else
			parts = "<!--" + nd.text + "-->" :: parts;
	Dom->Doctype =>
		parts = "<!DOCTYPE " + nd.name + ">" :: parts;
	Dom->Document =>
		for(c := held(x); c != 0; c = pgd.nodes[c].next)
			parts = markup(c, parts);
	}
	return parts;
}

# an attribute's name in HTML: the XML, XMLNS and XLink namespaces' by
# the prefixes HTML knows, whatever it was given (13.3)
htmlname(nd: ref Dom->Node, k: string): string
{
	if(len k > 4 && k[0:4] == "xml:" || len k > 6 && (k[0:6] == "xmlns:" || k[0:6] == "xlink:"))
		return k;
	return qualname(nd, k);
}

escapehtml(s: string, attr: int): string
{
	for(i := 0; i < len s; i++)
		if(needesc(s[i]))
			break;
	if(i == len s)
		return s;
	r := s[0:i];
	for(; i < len s; i++) {
		c := s[i];
		case c {
		'&' =>
			r += "&amp;";
		16rA0 =>
			r += "&nbsp;";
		'<' =>
			r += "&lt;";
		'>' =>
			r += "&gt;";
		'"' =>
			if(attr)
				r += "&quot;";
			else
				r[len r] = c;
		* =>
			r[len r] = c;
		}
	}
	return r;
}

needesc(c: int): int
{
	return c == '&' || c == '<' || c == '>' || c == '"' || c == 16rA0;
}

# [shown, x, y, width, height]
dn_box(nil: V, a, n: int, nil: V, nil: int): V
{
	x := nodearg(a, n, 0);
	bt0 := sys->millisec();
	(id, hx) := hostnode(x);
	(shown, bx, by, bw, bh) := pgh.box(id, hx);
	nbox++;
	tbox += sys->millisec() - bt0;
	return objv(arrayof(array[] of {inum(shown), inum(bx), inum(by), inum(bw), inum(bh)}));
}

# [state, natural width, natural height]: Host.image
dn_image(nil: V, a, n: int, nil: V, nil: int): V
{
	x := nodearg0(a, n, 0);
	if(pgh.image == nil)
		return objv(arrayof(array[] of {inum(x == 0), inum(0), inum(0)}));
	(id, hx) := (pgh.id, x);
	if(x != 0)
		(id, hx) = hostnode(x);
	else if(truthy(arg(a, n, 1)))
		hx = -1;	# (its sheets alone)
	(st, w, h) := pgh.image(id, hx);
	return objv(arrayof(array[] of {inum(st), inum(w), inum(h)}));
}

dn_textrects(nil: V, a, n: int, nil: V, nil: int): V
{
	if(pgh.textrects == nil)
		return objv(arrayof(array[0] of V));
	(id, sel) := hosttext(jsarg(a, n, 0), nodearg0(a, n, 2));
	r := pgh.textrects(id, sel, truthy(arg(a, n, 1)));
	if(len sel > 1 && sel[0] == 0 && (at := nodearg0(a, n, 2)) != 0 && (m := mirrorof(at)) != nil)
		for(k := 0; k < len r; k++)	# (nodes, of its page)
			r[k] = m.ours(r[k]);
	v := array[len r] of V;
	for(i := 0; i < len r; i++)
		v[i] = inum(r[i]);
	return objv(arrayof(v));
}

dn_computed(nil: V, a, n: int, nil: V, nil: int): V
{
	x := nodearg(a, n, 0);
	ct0 := sys->millisec();
	(id, hx) := hostnode(x);
	prop := jsarg(a, n, 1);
	if(len prop > 11 && prop[0:11] == "\u0000rangetext ") {	# (the nodes it names, as the host has them)
		(nil, w) := sys->tokenize(prop[11:], " ");
		prop = prop[0:11];
		for(; len w >= 3; w = tl tl tl w)
			prop += sys->sprint("%d %s %s ", hostnode(int hd w).t1, hd tl w, hd tl tl w);
	}
	cv := pgh.computed(id, hx, prop);
	ncomputed++;
	tcomputed += sys->millisec() - ct0;
	return strv(tojs(cv));
}

# which task this is
dn_taskno(nil: V, nil, nil: int, nil: V, nil: int): V
{
	return inum(ntasks);
}

# whether there is an element of that number
dn_live(nil: V, a, n: int, nil: V, nil: int): V
{
	x := toint32(arg(a, n, 0));
	return bool(x > 0 && x < pgd.n && pgd.nodes[x].kind == Dom->Element);
}

# the moment a picture of the page is asked for (/env/animtime), ms; -1: none
dn_still(nil: V, nil, nil: int, nil: V, nil: int): V
{
	return num(stillat);
}

dn_media(nil: V, a, n: int, nil: V, nil: int): V
{
	return bool(pgh.media(hostof(nodearg0(a, n, 1)), jsarg(a, n, 0)) > 0);
}

# viewport(node): of the page node is in, a frame's or (none given) this one
dn_viewport(nil: V, a, n: int, nil: V, nil: int): V
{
	(w, h, sx, sy) := pgh.viewport(hostof(nodearg0(a, n, 0)));
	return objv(arrayof(array[] of {inum(w), inum(h), inum(sx), inum(sy)}));
}

# elscroll(n, x, y, set, node): element n's scroll container, scrolled to
# x, y with set, to show node if one is given: [x, y, clientWidth, clientHeight, scrollWidth, scrollHeight],
# or null when it is not one
dn_elscroll(nil: V, a, n: int, nil: V, nil: int): V
{
	x := nodearg(a, n, 0);
	if(pgh.elscroll == nil)
		return null;
	set := truthy(arg(a, n, 3));
	if(set && n > 4)
		set |= toint32(arg(a, n, 4)) << 1;
	(id, hx) := hostnode(x);
	(sx, sy, cw, ch, sw, sh) := pgh.elscroll(id, hx, toint32(arg(a, n, 1)), toint32(arg(a, n, 2)), set);
	if(cw < 0)
		return null;	# (sx is negative scrolled from a right-hand origin: rtl)
	return objv(arrayof(array[] of {inum(sx), inum(sy), inum(cw), inum(ch), inum(sw), inum(sh)}));
}

# nodeat(x, y): the element at a point of the page, 0 for none
dn_nodeat(nil: V, a, n: int, nil: V, nil: int): V
{
	if(pgh.nodeat == nil)
		return inum(0);
	r := nodearg0(a, n, 2);
	at := pgh.nodeat(hostof(r), toint32(arg(a, n, 0)), toint32(arg(a, n, 1)));
	if(r != 0 && (m := mirrorof(r)) != nil)
		at = m.ours(at);
	return inum(at);
}

# rects(n): the element's boxes, four numbers each
dn_rects(nil: V, a, n: int, nil: V, nil: int): V
{
	x := nodearg(a, n, 0);
	v: array of int;
	if(pgh.rects != nil) {
		(id, hx) := hostnode(x);
		v = pgh.rects(id, hx);
	}
	r := array[len v] of V;
	for(i := 0; i < len v; i++)
		r[i] = inum(v[i]);
	return objv(arrayof(r));
}

dn_bbox(nil: V, a, n: int, nil: V, nil: int): V
{
	x := nodearg(a, n, 0);
	v: array of real;
	if(pgh.bbox != nil) {
		(id, hx) := hostnode(x);
		v = pgh.bbox(id, hx);
	}
	r := array[len v] of V;
	for(i := 0; i < len v; i++)
		r[i] = num(v[i]);
	return objv(arrayof(r));
}

pgclosed := 0;	# a worker's close()

# worker(op, n, s): Host.worker; "close" ends this one after its task
dn_worker(nil: V, a, n: int, nil: V, nil: int): V
{
	op := jsarg(a, n, 0);
	if(op == "close") {
		pgclosed = pgh.inworker;
		return undef;
	}
	s := tostring(arg(a, n, 2));
	if(op == "new")
		s = fromjs(s);
	return num(real pgh.worker(pgh.id, op, toint32(arg(a, n, 1)), s));
}

# canvas(op, numbers, a string or a typed array): null where it may not be;
# the bytes it gives as an array, clamped for ImageData; [numbers,
# string] or strings; or numbers (Host.canvas)
dn_canvas(nil: V, a, n: int, nil: V, nil: int): V
{
	op := jsarg(a, n, 0);
	v := arg(a, n, 1);
	x := array[0] of real;
	if(v.t == Tobj) {
		x = array[int lengthof(v)] of real;
		for(i := 0; i < len x; i++)
			x[i] = tonumber(getidx(v, real i));
	}
	s := "";
	if((sv := arg(a, n, 2)).t == Tstr)
		s = string utf8bytes(jsarg(a, n, 2));	# (one character each, however far up)
	d: array of byte;
	dv := arg(a, n, 2);
	if(dv.t == Tobj && okind[dv.x] == Ktyped) {
		t := tadata(dv.x);
		l := talength(t) * tysize[t.ty];
		if(l > 0)
			d = bufof(t).b[t.off:t.off+l];
	}
	if(pgh.canvas == nil)
		return objv(arrayof(nil));
	(ok, rn, rs, rb) := pgh.canvas(pgh.id, op, x, s, d);
	if(!ok)
		return null;
	if(rb != nil) {
		ty := Tu8;
		if(op == "get")
			ty = Tu8c;
		h := newta(ty, len rb, typroto[ty]);
		bufof(tadata(h)).b[0:] = rb;
		return objv(h);
	}
	r := array[len rs] of V;
	for(i := 0; i < len rs; i++)
		r[i] = strv(tojs(rs[i]));
	if(rn == nil)
		return objv(arrayof(r));
	q := array[len rn] of V;
	for(i = 0; i < len rn; i++)
		q[i] = num(rn[i]);
	nv := objv(arrayof(q));
	if(len rs == 0)
		return nv;
	push(nv);
	av := objv(arrayof(array[] of {nv, r[0]}));
	sp--;
	return av;
}

dn_now(nil: V, nil, nil: int, nil: V, nil: int): V
{
	return inum(sys->millisec() - pgt0);
}

dn_timer(nil: V, a, n: int, nil: V, nil: int): V
{
	id := toint32(arg(a, n, 0));
	ms := toint32(arg(a, n, 1));
	if(ms < 0)
		ms = 0;
	settimer(id, ms);
	return undef;
}

# A page's timers, a heap by when they are due (those due together in the
# order they were set).  What waits for them is a few processes and not
# one each: a sleeping process has a process of the kernel's, of which a
# board has a thousand for all it runs, so a page of a thousand timers
# stopped the machine (page-fuzz-native 3000148).
Timer: adt {
	at, seq, id:	int;
};
timers: array of Timer;
ntimers := 0;
timerseq := 0;
dueq := 0;		# duec has been sent to, and not yet received from

# The sleepers: at most one in each bucket, k's sleeping less than
# 2^(k+1) ms; busy, and when each wakes
Nbucket: con 30;
busy: array of int;
wakes: array of int;

settimer(id, ms: int)
{
	if(ms > (1<<30) - 1)
		ms = (1<<30) - 1;	# twelve days: the clock's int wraps past it
	if(timers == nil || ntimers >= len timers) {
		t := array[2*ntimers + 16] of Timer;
		t[0:] = timers[0:ntimers];
		timers = t;
	}
	t := Timer(sys->millisec() + ms, timerseq++, id);
	i := ntimers++;
	while(i > 0 && sooner(t, timers[(i-1)/2])) {
		timers[i] = timers[(i-1)/2];
		i = (i-1)/2;
	}
	timers[i] = t;
}

sooner(a, b: Timer): int
{
	if(a.at != b.at)
		return a.at - b.at < 0;
	return a.seq - b.seq < 0;
}

# the first timer's id, taken off
nexttimer(): int
{
	id := timers[0].id;
	t := timers[--ntimers];
	i := 0;
	while((c := 2*i + 1) < ntimers) {
		if(c+1 < ntimers && sooner(timers[c+1], timers[c]))
			c++;
		if(!sooner(timers[c], t))
			break;
		timers[i] = timers[c];
		i = c;
	}
	timers[i] = t;
	return id;
}

# say so if the first timer is due, or see that something wakes by then
armtimers()
{
	if(ntimers == 0 || dueq)
		return;
	at := timers[0].at;
	ms := at - sys->millisec();
	if(ms <= 0) {
		dueq = 1;
		duec <-= 1;
		return;
	}
	for(k := 0; k < Nbucket; k++)
		if(busy[k] && wakes[k] - at <= 0)
			return;
	for(k = 0; k < Nbucket-1 && (2<<k) <= ms; k++)
		;
	while(k >= 0 && busy[k])
		k--;
	if(k < 0)
		return;		# (bucket 0's wakes in 1 ms)
	if(ms >= 2<<k)
		ms = (2<<k) - 1;	# part of the way: a larger bucket's sleeper wakes too late
	busy[k] = 1;
	wakes[k] = sys->millisec() + ms;
	spawn sleeper(tickc, k, ms);
}

sleeper(c: chan of int, k, ms: int)
{
	sys->sleep(ms);
	c <-= k;
}

dn_navigate(nil: V, a, n: int, nil: V, nil: int): V
{
	(method, ctype, body) := ("GET", "", array[0] of byte);
	if(n > 2) {	# a form posted: navigate(url, replace, method, type, body)
		method = jsarg(a, n, 2);
		ctype = jsarg(a, n, 3);
		body = bodyarg(a, n, 4);
	}
	pgpending = ref Pending.Navigate(jsarg(a, n, 0), truthy(arg(a, n, 1)), method, ctype, body) :: pgpending;
	if(truthy(arg(a, n, 5)))	# (a place in the page: the view is there as the script goes on)
		asked();
	return undef;
}

# history(op, url, state, n): [where in it, of how many, the state there] of op ""
dn_history(nil: V, a, n: int, nil: V, nil: int): V
{
	op := jsarg(a, n, 0);
	if(op != "") {
		# (in its place among the navigations: a fragment set and put
		# back by replaceState was put back and then gone to)
		pgpending = ref Pending.History(op, jsarg(a, n, 1), jsarg(a, n, 2), toint32(arg(a, n, 3))) :: pgpending;
		return undef;
	}
	(p, l, st) := pgh.history(pgh.id, "", "", "", 0);
	return objv(arrayof(array[] of {num(real p), num(real l), strv(st)}));
}

dn_scroll(nil: V, a, n: int, nil: V, nil: int): V
{
	pgh.scroll(hostof(nodearg0(a, n, 2)), toint32(arg(a, n, 0)), toint32(arg(a, n, 1)));
	return undef;
}

dn_log(nil: V, a, n: int, nil: V, nil: int): V
{
	pageconsole(tostring(arg(a, n, 0)));
	return undef;
}

# run the jobs waiting (promise reactions), as after each script
# fixproto(o): o's prototype is never another
dn_fixproto(nil: V, a, n: int, nil: V, nil: int): V
{
	v := arg(a, n, 0);
	if(v.t == Tobj)
		fixedprotos = v.x :: fixedprotos;
	return undef;
}

dn_drain(nil: V, nil, nil: int, nil: V, nil: int): V
{
	runjobs();
	return undef;
}

# the element with the focus (0: none): the host restyles
dn_focus(nil: V, a, n: int, nil: V, nil: int): V
{
	x := nodearg0(a, n, 0);
	if(pgh.focus == nil)
		return undef;
	if(focusin == 0)
		focusin = pgh.id;
	id := focusin;
	if(x != 0)
		(id, x) = hostnode(x);
	if(id == 0)
		return undef;
	if(id != focusin)	# (from the page to a frame, or back: the one has it no more)
		pgh.focus(focusin, 0);
	focusin = id;
	pgh.focus(id, x);
	return undef;
}
focusin := 0;	# the page, or the frame's, whose element has the focus

# the element the pointer is down on (0: none): the host's focus takes
# it as -1 less the node
dn_press(nil: V, a, n: int, nil: V, nil: int): V
{
	x := nodearg0(a, n, 0);
	if(pgh.focus != nil)
		pgh.focus(pgh.id, -1 - x);
	return undef;
}

# the window's load event dispatched: the host is told
dn_loaded(nil: V, nil, nil: int, nil: V, nil: int): V
{
	if(pgh.loaded != nil)
		pgh.loaded(pgh.id);
	return undef;
}

# s with what a URL's part may not hold as it stands percent-encoded
# (the URL standard's encode sets): controls, blanks, DEL, the
# characters of set, and everything past ASCII as its UTF-8.  Most
# strings need nothing and come back as they are; the prelude built
# every one a character at a time, at each URL a script resolved.
# a host's name as the DNS has it (idna(2)), null if none has it
dn_idna(nil: V, a, n: int, nil: V, nil: int): V
{
	s := tostring(arg(a, n, 0));
	h := "";
	for(i := 0; i < len s; i++) {
		c := s[i];
		if(c >= 16rD800 && c <= 16rDBFF && i+1 < len s && s[i+1] >= 16rDC00 && s[i+1] <= 16rDFFF)
			c = 16r10000 + ((c - 16rD800) << 10) + (s[++i] - 16rDC00);
		h[len h] = c;
	}
	r: string;
	if(pgh != nil && pgh.idna != nil)
		r = pgh.idna(h);
	if(r == nil)
		return null;
	return strv(r);
}

dn_pct(nil: V, a, n: int, nil: V, nil: int): V
{
	v := arg(a, n, 0);
	s := tostring(v);
	set := tostring(arg(a, n, 1));
	ns := len s;
	for(k := 0; k < ns; k++) {
		c := s[k];
		if(c <= 16r20 || c >= 16r7f || inset(set, c))
			break;
	}
	if(k == ns)
		return strv(s);
	hex := "0123456789ABCDEF";
	r := s[0:k];
	for(; k < ns; k++) {
		c := s[k];
		if(c > 16r20 && c < 16r7f && !inset(set, c)) {
			r[len r] = c;
			continue;
		}
		e := k + 1;
		if(c >= 16rD800 && c <= 16rDBFF && e < ns)
			e++;
		b := utf8bytes(s[k:e]);
		for(j := 0; j < len b; j++) {
			r[len r] = '%';
			r[len r] = hex[int b[j] >> 4];
			r[len r] = hex[int b[j] & 15];
		}
		k = e - 1;
	}
	return strv(r);
}

inset(set: string, c: int): int
{
	for(i := 0; i < len set; i++)
		if(set[i] == c)
			return 1;
	return 0;
}

# The page's cookie file (webfs's jar as its origin may see it), kept
# open: its version says whether the text read from it is still so.
cookfd: ref Sys->FD;
cookvers := -1;
cookjar: string;
# the last answer, for whom, and from when until when it holds
ckhost, ckpath: string;
cksecure := 0;
ckfrom, ckuntil: real;
ckval: string;
ckok := 0;
cktask := -1;	# the task and the time the jar was last asked
cktime := 0;
jarq: string;	# cookies set and not yet written

jarfd(): ref Sys->FD
{
	if(cookfd == nil)
		cookfd = sys->open(Webfs + "/cookies", Sys->ORDWR);
	return cookfd;
}

# whether there is a jar (a webfs): asked once by the prelude
dn_hasjar(nil: V, nil, nil: int, nil: V, nil: int): V
{
	return bool(jarfd() != nil);
}

# document.cookie's value for a page at host and path (secure: it came
# by https) at now, in ms: the jar's cookies a script may see, by RFC
# 6265's rules, the longest paths first; null if there is no jar.  The
# prelude did this itself, line by line from the whole jar, at every
# read, and pages read document.cookie hundreds of times: it was a
# third of the time a news page's scripts ran.  The jar is read again
# only when its file's version has changed, and the answer made again
# only then or when a cookie of it has run out, or a script has set one.
dn_cookies(nil: V, a, n: int, nil: V, nil: int): V
{
	host := tostring(arg(a, n, 0));
	path := tostring(arg(a, n, 1));
	secure := truthy(arg(a, n, 2));
	now := tonumber(arg(a, n, 3));
	fd := jarfd();
	if(fd == nil)
		return null;
	# Asked of the jar once a task (and again if the task is a long
	# one): the cookies are a task's to see unchanged, and each asking
	# is a round trip through two file servers.
	ms := sys->millisec();
	if(cookvers < 0 || cktask != ntasks || ms - cktime > 100) {
		jarflush();
		(ok, st) := sys->fstat(fd);
		if(ok < 0 || st.qid.vers != cookvers) {
			sys->seek(fd, big 0, Sys->SEEKSTART);
			cookjar = jslex->utf16(readfd(fd));
			cookvers = -1;
			if(ok >= 0)
				cookvers = st.qid.vers;
			ckok = 0;
		}
		cktask = ntasks;
		cktime = ms;
	}
	if(ckok && now >= ckfrom && now < ckuntil && secure == cksecure && host == ckhost && path == ckpath)
		return strv(ckval);
	jar := cookjar;
	until := inf;
	# (path length, name=value), in the jar's order
	sel: list of (int, string);
	nsel := 0;
	f := array[7] of string;
	i := 0;
	nj := len jar;
	while(i <= nj) {
		for(e := i; e < nj && jar[e] != '\n'; e++)
			;
		# the line's fields, at single blanks; those missing are "0"
		nf := 0;
		st := i;
		for(k := i; k <= e; k++)
			if(k == e || jar[k] == ' ') {
				if(nf < len f)
					f[nf] = jar[st:k];
				nf++;
				st = k + 1;
			}
		i = e + 1;
		if(nf < 3)
			continue;
		for(k = nf; k < len f; k++)
			f[k] = "0";
		(dom, cpath, nv, exp, sec, http, hostonly) := (f[0], f[1], f[2], f[3], f[4], f[5], f[6]);
		if(http == "1" || sec == "1" && !secure)
			continue;
		x := real exp * 1000.0;
		if(x != 0.0 && x <= now)
			continue;
		if(x != 0.0 && x < until)
			until = x;
		if(host != dom && (hostonly == "1" || !endswith(host, "." + dom)))
			continue;
		lp := len cpath;
		if(!(path == cpath || len path > lp && path[0:lp] == cpath && (lp > 0 && cpath[lp-1] == '/' || path[lp] == '/')))
			continue;
		sel = (lp, nv) :: sel;
		nsel++;
	}
	out := "";
	if(nsel > 0) {
		# longest path first, and as the jar has them among equals
		c := array[nsel] of (int, string);
		for(k := nsel - 1; k >= 0; k--) {
			c[k] = hd sel;
			sel = tl sel;
		}
		for(k = 1; k < nsel; k++) {
			t := c[k];
			for(j := k; j > 0 && c[j-1].t0 < t.t0; j--)
				c[j] = c[j-1];
			c[j] = t;
		}
		out = c[0].t1;
		for(k = 1; k < nsel; k++)
			out += "; " + c[k].t1;
	}
	(ckhost, ckpath, cksecure, ckfrom, ckuntil) = (host, path, secure, now, until);
	ckval = out;
	ckok = cookvers >= 0;
	return strv(out);
}

endswith(s, suffix: string): int
{
	return len s >= len suffix && s[len s - len suffix:] == suffix;
}

dn_jaradd(nil: V, a, n: int, nil: V, nil: int): V
{
	line := jarg(a, n, 0);
	for(i := 0; i < len line; i++)
		if(line[i] == '\n')
			return bool(0);
	if(jarfd() == nil)
		return bool(0);
	# written when the task is done, or before the jar is read again or
	# anything is fetched (jarflush); the text in hand has it at once
	jarq += line + "\n";
	if(cookvers >= 0) {
		cookjar = jarapply(cookjar, tostring(arg(a, n, 0)));
		ckok = 0;
	}
	return bool(1);
}

# The cookies a page's scripts set since the last flush, to the jar in
# one write.  A round trip to the jar is through two file servers, and
# took milliseconds while a page loads: one for each cookie set, and one
# for each read of document.cookie, were a quarter of a news page's
# script time.  If the jar refuses one (the write fails), each is
# written on its own.
jarflush()
{
	if(jarq == nil)
		return;
	q := jarq;
	jarq = nil;
	fd := jarfd();
	if(fd == nil)
		return;
	b := utf8bytes(q);
	if(sys->write(fd, b, len b) == len b)
		return;
	(nil, lines) := sys->tokenize(q, "\n");
	for(; lines != nil; lines = tl lines) {
		b = utf8bytes(hd lines);
		sys->write(fd, b, len b);
	}
}

# the jar's text with line added as the jar will add it: in place of a
# cookie of its domain, path, name and kind, and last
jarapply(jar, line: string): string
{
	(d, p, nm, ho) := jarkey(line, 0, len line);
	out := "";
	nj := len jar;
	for(i := 0; i < nj; ) {
		for(e := i; e < nj && jar[e] != '\n'; e++)
			;
		(d1, p1, nm1, ho1) := jarkey(jar, i, e);
		if(!(d1 == d && p1 == p && nm1 == nm && ho1 == ho))
			out += jar[i:e] + "\n";
		i = e + 1;
	}
	return out + line + "\n";
}

# of a jar line s[i:e]: its domain, path, cookie's name and seventh field
jarkey(s: string, i, e: int): (string, string, string, string)
{
	f := array[7] of string;
	nf := 0;
	st := i;
	for(k := i; k <= e; k++)
		if(k == e || s[k] == ' ') {
			if(nf < len f)
				f[nf] = s[st:k];
			nf++;
			st = k + 1;
		}
	if(nf < 3)
		return (nil, nil, nil, nil);
	nm := f[2];
	for(k = 0; k < len nm; k++)
		if(nm[k] == '=') {
			nm = nm[0:k];
			break;
		}
	if(nf < 7)
		f[6] = "0";
	return (f[0], f[1], nm, f[6]);
}

jarg(a, n, i: int): string
{
	return jsarg(a, n, i);
}

# the origin's storage, granted at /mnt/store if this origin has any:
# a file's text, or null if there is no store
Store: con "/mnt/store";

storefile(name: string): string
{
	for(i := 0; i < len name; i++)
		if(!(name[i] >= 'a' && name[i] <= 'z'))
			typeerr("bad store name");
	return Store + "/" + name;
}

dn_storeload(nil: V, a, n: int, nil: V, nil: int): V
{
	(ok, nil) := sys->stat(Store);
	if(ok < 0)
		return null;
	fd := sys->open(storefile(jsarg(a, n, 0)), Sys->OREAD);
	if(fd == nil)
		return strv("");
	return strv(jslex->utf16(readfd(fd)));
}

dn_storesave(nil: V, a, n: int, nil: V, nil: int): V
{
	(ok, nil) := sys->stat(Store);
	if(ok < 0)
		return bool(0);
	f := storefile(jsarg(a, n, 0));
	b := utf8bytes(jsarg(a, n, 1));
	if(len b > Storemax)
		throwerr(RangeError, "QuotaExceededError: the origin's storage is full");
	tmp := f + ".new";
	fd := sys->create(tmp, Sys->OWRITE, 8r600);
	if(fd == nil || sys->write(fd, b, len b) != len b)
		return bool(0);
	fd = nil;
	sys->remove(f);
	d := sys->nulldir;
	d.name = f[len Store + 1:];
	if(sys->wstat(tmp, d) < 0)
		return bool(0);
	return bool(1);
}

Storemax: con 5*1024*1024;	# a browser's usual localStorage quota

dn_gen(nil: V, nil, nil: int, nil: V, nil: int): V
{
	return inum(pgd.gen);
}

# [0, completion value] or [1, what was thrown]
dn_eval(nil: V, a, n: int, nil: V, nil: int): V
{
	src := tostring(arg(a, n, 0));
	name := tostring(arg(a, n, 1));
	t0 := sys->millisec();
	sp0 := sp;
	nf := nframe;
	{
		(c, err, tp, tc) := scriptcode(src, fromjs(name));
		if(err != nil)
			return objv(arrayof(array[] of {inum(1), objv(newerror(SyntaxError, name + ":" + err + near(src, err)))}));
		keepcode(c);
		if(arg(a, n, 2).t == Tstr)
			setrefer(c, str(arg(a, n, 2).x));
		t2 := sys->millisec();
		v := runcode(c);
		t3 := sys->millisec();
		nscripts++;
		scriptchars += len src;
		tparse += tp;
		tcompile += tc;
		trun += t3 - t2;
		slow(name, len src, t0, t0 + tp, t2);
		sp = sp0;
		return objv(arrayof(array[] of {inum(0), v}));
	} exception {
	"js:throw" =>
		sp = sp0;
		nframe = nf;
		return objv(arrayof(array[] of {inum(1), thrown}));
	}
	return undef;
}

Slowms: con 1000;

# a script that took long, said so with where the time went
slow(name: string, size, t0, t1, t2: int)
{
	t3 := sys->millisec();
	if(t3 - t0 >= Slowms)
		pageconsole(sys->sprint("slow script %s (%d characters): parse %d ms, compile %d ms, run %d ms",
			name, size, t1 - t0, t2 - t1, t3 - t2));
}

# the text around a parse error's "line:col: ..."
near(src, err: string): string
{
	(n, l) := sys->tokenize(err, ":");
	if(n < 2)
		return "";
	line := int hd l;
	col := int hd tl l;
	p := 0;
	for(i := 1; i < line && p < len src; p++)
		if(src[p] == '\n')
			i++;
	p += col - 1;
	if(p < 0 || p > len src)
		return "";
	a := p - 40;
	if(a < 0)
		a = 0;
	b := p + 40;
	if(b > len src)
		b = len src;
	t := src[a:b];
	for(i = 0; i < len t; i++)
		if(t[i] == '\n' || t[i] == '\t')
			t[i] = ' ';
	return " near «" + t + "»";
}

# modules (modules.js, which has what they are of, fetches them and says
# which imports which)

# modparse(name, source, inline, env): [its number, the specifiers it imports,
# each with its type after a NUL if it has one]; env, of a second global (frameglobal)
dn_modparse(nil: V, a, n: int, nil: V, nil: int): V
{
	(url, src, inline) := (jsarg(a, n, 0), tostring(arg(a, n, 1)), truthy(arg(a, n, 2)));
	if((e := arg(a, n, 3)).t == Tobj && okind[e.x] == Kenv)
		modtop = e.x;
	m: ref Mod;
	{
		m = parsemodule(url, src, inline);
	} exception x {
	"*" =>
		modtop = -1;
		framedin = 0;
		raise x;
	}
	modtop = -1;
	r := array[1 + len m.requested] of V;
	r[0] = inum(m.id);
	i := 1;
	for(l := revstrs(m.requested); l != nil; l = tl l)
		r[i++] = strv(hd l);
	return objv(arrayof(r));
}

modarg(a, n, i: int): ref Mod
{
	k := toint32(arg(a, n, i));
	if(k < 1 || k >= nmod || mods[k] == nil)
		throwerr(TypeError, "no such module");
	return mods[k];
}

# modset(id, specifier, dep): what a specifier of a module's is; in the order it has them
dn_modset(nil: V, a, n: int, nil: V, nil: int): V
{
	m := modarg(a, n, 0);
	spec := tostring(arg(a, n, 1));
	if(lookupres(m, spec) < 0)
		m.resolved = (spec, modarg(a, n, 2).id) :: m.resolved;
	return undef;
}

# modlink(id): it and all it imports, or a SyntaxError
dn_modlink(nil: V, a, n: int, nil: V, nil: int): V
{
	linkmodule(modarg(a, n, 0));
	return undef;
}

# modeval(id): the promise of its evaluation
dn_modeval(nil: V, a, n: int, nil: V, nil: int): V
{
	return objv(evaluatemodule(modarg(a, n, 0)));
}

dn_modns(nil: V, a, n: int, nil: V, nil: int): V
{
	return objv(namespace(modarg(a, n, 0)));
}

# modmeta(id, value): import.meta.value of a module made of one (JSON, text, a style sheet)
dn_modmeta(nil: V, a, n: int, nil: V, nil: int): V
{
	m := modarg(a, n, 0);
	m.meta = newobj(Kord, -1);
	defown(m.meta, intern("value"), Adefault, arg(a, n, 1));
	return undef;
}

pageimport(spec, kind, referrer: string, id: int): V
{
	f := getv(objv(pghooks), intern("importcall"));
	return call(f, objv(pghooks), array[] of {strv(spec), strv(kind), strv(referrer), inum(id)});
}

pagemeta(url: string, meta: int)
{
	f := getv(objv(pghooks), intern("importmeta"));
	call2(f, objv(pghooks), objv(meta), strv(url));
}

# a Uint8Array's bytes (another array's: its numbers), and one of some
bytesarg(v: V): array of byte
{
	if(v.t != Tobj)
		return array[0] of byte;
	if(okind[v.x] == Ktyped) {
		t := tadata(v.x);
		if(tysize[t.ty] == 1) {
			l := talength(t);
			b := array[l] of byte;
			if(l > 0)
				b[0:] = bufof(t).b[t.off:t.off+l];
			return b;
		}
	}
	b := array[int lengthof(v)] of byte;
	for(i := 0; i < len b; i++)
		b[i] = byte int tonumber(getidx(v, real i));
	return b;
}

u8array(b: array of byte): V
{
	h := newta(Tu8, len b, typroto[Tu8]);
	if(len b > 0)
		bufof(tadata(h)).b[0:] = b;
	return objv(h);
}

# bytes(what, x), what scripts do to files and bodies, which a loop in
# one of theirs is slow at:
#	utf8	a string's bytes		text	and back
#	bin	a string's, one a character	str	and back
#	btoa	a string's in base64, undefined if it has a character past 255
#	atob	and back, of what has been found to be base64
# the object given made as document.all is: undefined to typeof, false
# where a truth value is wanted (ECMA-262 B.3.6)
dn_htmldda(nil: V, a, n: int, nil: V, nil: int): V
{
	v := arg(a, n, 0);
	if(v.t == Tobj)
		oflags[v.x] |= Ohtmldda;
	return v;
}

# the function asked before code is made from strings (jsbuiltin.b)
dn_evalhook(nil: V, a, n: int, nil: V, nil: int): V
{
	evalhook = arg(a, n, 0);
	if(evalhook.t == Tobj)
		keep(evalhook.x);
	return undef;
}

# whether anything is told of a promise; with a second argument, its
# scripts are being told that nothing is
dn_handled(nil: V, a, n: int, nil: V, nil: int): V
{
	v := arg(a, n, 0);
	if(v.t != Tobj)
		return bool(1);
	return bool(promisehandled(v.x, truthy(arg(a, n, 1))));
}

dn_bytes(nil: V, a, n: int, nil: V, nil: int): V
{
	case jsarg(a, n, 0) {
	"utf8" =>
		return u8array(utf8bytes(tostring(arg(a, n, 1))));
	"bin" =>
		return u8array(strbytes(tostring(arg(a, n, 1))));
	"text" =>
		return strv(tojs(utf8text(bytesarg(arg(a, n, 1)))));
	"str" =>
		return strv(latin1(bytesarg(arg(a, n, 1))));
	"entity" =>	# whether HTML has one of the name
		return bool(pgh.parse != nil && entityis(tostring(arg(a, n, 1))));
	"btoa" =>
		s := tostring(arg(a, n, 1));
		for(i := 0; i < len s; i++)
			if(s[i] > 255)
				return undef;
		return strv(base64(strbytes(s)));
	"atob" =>
		return strv(latin1(base64dec(strbytes(tostring(arg(a, n, 1))))));
	}
	return undef;
}

latin1(b: array of byte): string
{
	c := array[len b] of byte;
	hi := 0;
	for(i := 0; i < len b; i++)
		if(b[i] >= byte 16r80 || b[i] == byte 0) {
			c[i] = byte ' ';
			hi = 1;
		} else
			c[i] = b[i];
	s := string c;
	if(hi)
		for(i = 0; i < len b; i++)
			if(b[i] >= byte 16r80 || b[i] == byte 0)
				s[i] = int b[i];
	return s;
}

# as TextDecoder has it: U+FFFD for each byte that begins nothing
utf8text(b: array of byte): string
{
	for(i := 0; i < len b; i++)
		if(b[i] >= byte 16r80 || b[i] == byte 0)
			break;
	if(i == len b)
		return string b;
	s := latin1(b[0:i]);
	while(i < len b) {
		c := int b[i];
		(cp, n) := (16rFFFD, 1);
		if(c < 16r80)
			cp = c;
		else if(c >= 16rC2 && c < 16rE0)
			(cp, n) = (c & 31, 2);
		else if(c >= 16rE0 && c < 16rF0)
			(cp, n) = (c & 15, 3);
		else if(c >= 16rF0 && c < 16rF5)
			(cp, n) = (c & 7, 4);
		if(n > 1) {
			ok := i + n <= len b;
			for(j := 1; ok && j < n; j++) {
				if((int b[i+j] & 16rC0) != 16r80)
					ok = 0;
				else
					cp = cp << 6 | int b[i+j] & 63;
			}
			if(!ok || n == 3 && (cp < 16r800 || cp >= 16rD800 && cp <= 16rDFFF) || n == 4 && (cp < 16r10000 || cp > 16r10FFFF))
				(cp, n) = (16rFFFD, 1);
		}
		s[len s] = cp;
		i += n;
	}
	return s;
}

# digest(name, bytes a character each): the SHA of them in base64 (Subresource Integrity)
dn_digest(nil: V, a, n: int, nil: V, nil: int): V
{
	b := strbytes(jsarg(a, n, 1));
	d: array of byte;
	case jsarg(a, n, 0) {
	"sha256" =>
		d = array[Keyring->SHA256dlen] of byte;
		keyring->sha256(b, len b, d, nil);
	"sha384" =>
		d = array[Keyring->SHA384dlen] of byte;
		keyring->sha384(b, len b, d, nil);
	"sha512" =>
		d = array[Keyring->SHA512dlen] of byte;
		keyring->sha512(b, len b, d, nil);
	* =>
		return undef;
	}
	return strv(base64(d));
}

base64(d: array of byte): string
{
	c := array of byte "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
	r := array[(len d + 2) / 3 * 4] of {* => byte '='};
	k := 0;
	for(i := 0; i < len d; i += 3) {
		x := int d[i] << 16;
		if(i + 1 < len d)
			x |= int d[i+1] << 8;
		if(i + 2 < len d)
			x |= int d[i+2];
		r[k] = c[(x >> 18) & 63];
		r[k+1] = c[(x >> 12) & 63];
		if(i + 1 < len d)
			r[k+2] = c[(x >> 6) & 63];
		if(i + 2 < len d)
			r[k+3] = c[x & 63];
		k += 4;
	}
	return string r;
}

dn_random(nil: V, a, n: int, nil: V, nil: int): V
{
	k := toint32(arg(a, n, 0));
	if(k < 0 || k > 65536)
		throwerr(RangeError, "too many random bytes");
	b := array[k] of byte;
	if(k > 0) {
		# a number of so many bits has its top one set: that byte is
		# not one of them (one byte in each answer was 128 or more)
		r := IPint.random(8*k+8, 8*k+8).iptobebytes();
		b[0:] = r[len r - k:];
	}
	v := array[k] of V;
	for(i := 0; i < k; i++)
		v[i] = inum(int b[i]);
	return objv(arrayof(v));
}

# ---- fetching ----

# fetch(id, method, url, header lines, body, binary, live): the result comes
# to the fetched hook, or that of a live one, unless it fails before there
# is a header, to fetchhead, fetchpart and fetchend
dn_fetch(nil: V, a, n: int, nil: V, nil: int): V
{
	id := toint32(arg(a, n, 0));
	method := jsarg(a, n, 1);
	url := jsarg(a, n, 2);
	hdr := jsarg(a, n, 3);
	body: array of byte;
	if(arg(a, n, 4).t == Tstr) {
		if(truthy(arg(a, n, 5)))
			body = strbytes(jsarg(a, n, 4));	# bytes, a character each
		else
			body = utf8bytes(jsarg(a, n, 4));
	}
	jarflush();
	q := ref Tofetch(id, method, url, hdr, body, truthy(arg(a, n, 6))) :: nil;
	if(fetchq == nil)
		fetchq = q;
	else
		fetchqt = hd q :: fetchqt;
	startfetches();
	return undef;
}

# Fetches a page's scripts have asked for wait their turn past Maxfetch at
# once: each is a process while it lasts, as a timer was (above)
Maxfetch: con 64;
Tofetch: adt {
	id:	int;
	method, url, hdr:	string;
	body:	array of byte;
	live:	int;
};
nfetching := 0;
# the live ones running: what each is stopped by, once there is that
Livefetch: adt {
	id:	int;
	stop:	int;
	ctl:	ref Sys->FD;
};
lives: list of ref Livefetch;
fetchq, fetchqt: list of ref Tofetch;	# the first ones in order, then the last ones backwards

startfetches()
{
	while(nfetching < Maxfetch && fetchq != nil) {
		q := hd fetchq;
		fetchq = tl fetchq;
		if(fetchq == nil)
			for(; fetchqt != nil; fetchqt = tl fetchqt)
				fetchq = hd fetchqt :: fetchq;
		nfetching++;
		l: ref Livefetch;
		if(q.live)
			lives = (l = ref Livefetch(q.id, 0, nil)) :: lives;
		spawn fetcher(fetchc, q.id, q.method, q.url, q.hdr, q.body, l);
	}
}

unlive(id: int)
{
	k: list of ref Livefetch;
	for(l := lives; l != nil; l = tl l)
		if((hd l).id != id)
			k = hd l :: k;
	lives = k;
}

# fetchstop(id): nobody wants the rest of it
dn_fetchstop(nil: V, a, n: int, nil: V, nil: int): V
{
	id := toint32(arg(a, n, 0));
	for(l := lives; l != nil; l = tl l)
		if((hd l).id == id) {
			(hd l).stop = 1;
			if((c := (hd l).ctl) != nil)
				sys->fprint(c, "stop");
			return undef;
		}
	# or it is waiting its turn
	q: list of ref Tofetch;
	for(; fetchqt != nil; fetchqt = tl fetchqt)
		if((hd fetchqt).id != id)
			q = hd fetchqt :: q;
	r: list of ref Tofetch;
	for(; fetchq != nil; fetchq = tl fetchq)
		if((hd fetchq).id != id)
			r = hd fetchq :: r;
	for(; r != nil; r = tl r)
		q = hd r :: q;
	fetchq = q;
	return undef;
}

fetcher(c: chan of ref Fetched, id: int, method, url, hdr: string, body: array of byte, l: ref Livefetch)
{
	f: ref Fetched;
	{
		why: string;
		if(!reads(method) && pgh != nil && pgh.maysend != nil)
			why = pgh.maysend(pgh.id, method, url);
		if(why != nil)
			f = ref Fetched(id, 0, "", url, "", "", nil, why, 0);
		else if(l != nil) {
			f = ref Fetched(id, 0, "", url, "", "", nil, nil, 0);
			fd := webfsget(f, method, hdr, body, l);
			if(f.err == nil) {
				f.part = 1;
				c <-= f;
				f = follow(c, id, fd);
			}
		} else
			f = webget(id, method, url, hdr, body);
	} exception e {
	"*" =>
		part := 0;
		if(f != nil && f.part != 0)
			part = 3;
		f = ref Fetched(id, 0, "", url, "", "", nil, "internal error: " + e, part);
	}
	if(l != nil)
		l.ctl = nil;
	c <-= f;
}

# a live one's body as it comes, and its end
follow(c: chan of ref Fetched, id: int, fd: ref Sys->FD): ref Fetched
{
	end := ref Fetched(id, 0, "", "", "", "", nil, nil, 3);
	if(fd == nil)
		return end;
	for(;;) {
		b := array[32768] of byte;
		n := sys->read(fd, b, len b);
		if(n < 0)
			end.err = sys->sprint("%r");
		if(n <= 0)
			return end;
		c <-= ref Fetched(id, 0, "", "", "", "", b[0:n], nil, 2);
	}
}

# a request that only reads: GET or HEAD (none given is GET)
reads(method: string): int
{
	m := "";
	for(i := 0; i < len method; i++) {
		c := method[i];
		if(c >= 'a' && c <= 'z')
			c += 'A' - 'a';
		m[len m] = c;
	}
	return m == "" || m == "GET" || m == "HEAD";
}

# fetchwait(method, url, header lines, body or null, whether that is bytes):
# what fetch gives, [status, its text, url, header, body, error or
# undefined, its bytes if they are not UTF-8], waited for: a synchronous XMLHttpRequest
dn_fetchwait(nil: V, a, n: int, nil: V, nil: int): V
{
	jarflush();
	c := chan[1] of ref Fetched;
	body: array of byte;
	if(arg(a, n, 3).t == Tstr) {
		if(truthy(arg(a, n, 4)))
			body = strbytes(jsarg(a, n, 3));
		else
			body = utf8bytes(jsarg(a, n, 3));
	}
	fetcher(c, 0, jsarg(a, n, 0), jsarg(a, n, 1), jsarg(a, n, 2), body, nil);
	f := <-c;
	raw := undef;
	t := jslex->utf16(f.body);
	if(!sameb(utf8bytes(t), f.body))
		raw = strv(bytestr(f.body));
	return objv(arrayof(array[] of {inum(f.status), strv(f.statustext), strv(tojs(f.url)), strv(f.header), strv(t), strnil(f.err), raw}));
}

# fetchsync(url): [status, content type, body, url] or [0, error]
dn_fetchsync(nil: V, a, n: int, nil: V, nil: int): V
{
	jarflush();
	hdr: string;
	if(n > 1)
		hdr = jsarg(a, n, 1);	# (importScripts': a classic script's mode)
	f := webget(0, "GET", jsarg(a, n, 0), hdr, nil);
	if(f.err != nil)
		return objv(arrayof(array[] of {inum(0), strv(f.err)}));
	return objv(arrayof(array[] of {inum(f.status), strv(f.ctype),
		strv(jslex->utf16(f.body)), strv(tojs(f.url))}));
}

webget(id: int, method, url, hdr: string, body: array of byte): ref Fetched
{
	f := ref Fetched(id, 0, "", url, "", "", nil, nil, 0);
	(scheme, rest) := urlscheme(url);
	case scheme {
	"data" =>
		(f.ctype, f.body, f.err) = dataurl(rest);
		if(f.err == nil) {
			f.status = 200;
			f.statustext = "OK";
			f.header = "Content-Type: " + f.ctype + "\r\n";
		}
	"file" =>
		path := rest;
		if(len path > 2 && path[0:2] == "//") {
			for(i := 2; i < len path && path[i] != '/'; i++)
				;
			path = path[i:];
		}
		for(i := 0; i < len path; i++)
			if(path[i] == '?' || path[i] == '#')
				break;
		path = path[0:i];
		fd := sys->open(path, Sys->OREAD);
		if(fd == nil)
			f.err = sys->sprint("%s: %r", path);
		else {
			f.body = readfd(fd);
			f.status = 200;
			f.statustext = "OK";
		}
	"http" or "https" =>
		webfsget(f, method, hdr, body, nil);
	* =>
		f.err = "cannot fetch " + scheme + ": URLs";
	}
	return f;
}

urlscheme(url: string): (string, string)
{
	for(i := 0; i < len url; i++) {
		c := url[i];
		if(c == ':')
			return (lowerascii(url[0:i]), url[i+1:]);
		if(!(c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || i > 0 && (c >= '0' && c <= '9' || c == '+' || c == '-' || c == '.')))
			break;
	}
	return ("", url);
}

dataurl(s: string): (string, array of byte, string)
{
	for(i := 0; i < len s; i++)
		if(s[i] == ',')
			break;
	if(i == len s)
		return (nil, nil, "bad data: URL");
	meta := s[0:i];
	data := s[i+1:];
	b64 := 0;
	if(len meta >= 7 && lowerascii(meta[len meta - 7:]) == ";base64") {
		b64 = 1;
		meta = meta[0:len meta - 7];
	}
	if(meta == "")
		meta = "text/plain;charset=US-ASCII";
	else if(meta[0] == ';')
		meta = "text/plain" + meta;
	for(i = 0; i < len meta; i++)
		if(meta[i] < ' ')
			meta[i] = ' ';	# (it goes in a header)
	raw := pctdecode(data);
	if(!b64)
		return (meta, raw, nil);
	return (meta, base64dec(raw), nil);
}

pctdecode(s: string): array of byte
{
	b := array of byte s;
	r := array[len b] of byte;
	k := 0;
	for(i := 0; i < len b; i++) {
		if(b[i] == byte '%' && i + 2 < len b && hexv(int b[i+1]) >= 0 && hexv(int b[i+2]) >= 0) {
			r[k++] = byte (hexv(int b[i+1]) * 16 + hexv(int b[i+2]));
			i += 2;
		} else
			r[k++] = b[i];
	}
	return r[0:k];
}

base64dec(b: array of byte): array of byte
{
	r := array[len b * 3 / 4 + 3] of byte;
	k := 0;
	acc := 0;
	nb := 0;
	for(i := 0; i < len b; i++) {
		c := int b[i];
		v: int;
		if(c >= 'A' && c <= 'Z')
			v = c - 'A';
		else if(c >= 'a' && c <= 'z')
			v = c - 'a' + 26;
		else if(c >= '0' && c <= '9')
			v = c - '0' + 52;
		else if(c == '+' || c == '-')
			v = 62;
		else if(c == '/' || c == '_')
			v = 63;
		else
			continue;
		acc = (acc << 6) | v;
		nb += 6;
		if(nb >= 8) {
			nb -= 8;
			r[k++] = byte (acc >> nb);
		}
	}
	return r[0:k];
}

Webfs: con "/mnt/web";

# the answer in f; a live one's (l) body is left to be read, from what is given
webfsget(f: ref Fetched, method, hdr: string, body: array of byte, l: ref Livefetch): ref Sys->FD
{
	cfd := sys->open(Webfs + "/clone", Sys->OREAD);
	if(cfd == nil) {
		f.err = sys->sprint("no network: %r");
		return nil;
	}
	buf := array[32] of byte;
	n := sys->read(cfd, buf, len buf);
	if(n <= 0) {
		f.err = sys->sprint("webfs clone: %r");
		return nil;
	}
	id := trimsp(string buf[0:n]);
	dir := Webfs + "/" + id;
	ctl := sys->open(dir + "/ctl", Sys->OWRITE);
	if(ctl == nil || sys->fprint(ctl, "url %s", f.url) < 0) {
		f.err = sys->sprint("webfs: %r");
		return nil;
	}
	# the header lines, and "cookies off" for a request that must not carry
	# the jar's (a script's cross-origin request without credentials)
	# and the request's mode and credentials, for the origin filter
	(nil, hl) := sys->tokenize(hdr, "\n");
	for(; hl != nil; hl = tl hl)
		if(hd hl == "cookies off" || len hd hl > 5 && (hd hl)[0:5] == "mode " ||
		   len hd hl > 4 && (hd hl)[0:4] == "own " ||
		   len hd hl > 6 && (hd hl)[0:6] == "cache " ||
		   len hd hl > 9 && (hd hl)[0:9] == "redirect " ||
		   len hd hl > 12 && (hd hl)[0:12] == "credentials ") {
			if(sys->fprint(ctl, "%s", hd hl) < 0) {
				f.err = sys->sprint("webfs: %s: %r", hd hl);
				return nil;
			}
		} else if(sys->fprint(ctl, "header %s", hd hl) < 0) {
			f.err = sys->sprint("webfs: header: %r");
			return nil;
		}
	if(method != "GET" && method != "") {
		if(sys->fprint(ctl, "method %s", method) < 0) {
			f.err = sys->sprint("webfs: method %s: %r", method);
			return nil;
		}
		# a body goes only with a request maysend was asked about: one
		# that reads (a HEAD, or a GET in another case) carries none
		if(body != nil && !reads(method)) {
			pfd := sys->open(dir + "/postbody", Sys->OWRITE);
			if(pfd == nil || sys->write(pfd, body, len body) != len body) {
				f.err = sys->sprint("webfs postbody: %r");
				return nil;
			}
		}
	}
	if(l != nil) {
		if(sys->fprint(ctl, "live on") < 0) {
			f.err = sys->sprint("webfs: live on: %r");
			return nil;
		}
		l.ctl = ctl;
		if(l.stop) {
			f.err = "given up";
			return nil;
		}
	}
	bfd := sys->open(dir + "/body", Sys->OREAD);
	if(bfd != nil && l == nil)
		f.body = readfd(bfd);
	status := readline(dir + "/status");
	if(len status > 6 && status[0:6] == "error:") {
		f.err = trimsp(status[6:]);
		return nil;
	}
	# "200 HTTP/1.1 200 OK"
	(nil, sl) := sys->tokenize(status, " ");
	if(sl != nil) {
		f.status = int hd sl;
		if(tl sl != nil && tl tl sl != nil) {
			st := "";
			for(l := tl tl tl sl; l != nil; l = tl l) {
				if(st != "")
					st += " ";
				st += hd l;
			}
			f.statustext = st;
		}
	}
	if((u := readline(dir + "/url")) != "")
		f.url = u;
	f.ctype = readline(dir + "/contenttype");
	hfd := sys->open(dir + "/header", Sys->OREAD);
	if(hfd != nil)
		f.header = string readfd(hfd);
	if(l != nil)
		return bfd;
	return nil;
}

readline(path: string): string
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return "";
	return trimsp(string readfd(fd));
}

trimsp(s: string): string
{
	i := 0;
	while(i < len s && (s[i] == ' ' || s[i] == '\n' || s[i] == '\r' || s[i] == '\t'))
		i++;
	j := len s;
	while(j > i && (s[j-1] == ' ' || s[j-1] == '\n' || s[j-1] == '\r' || s[j-1] == '\t'))
		j--;
	return s[i:j];
}
