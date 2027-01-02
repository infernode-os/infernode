#
# frames.b - a page's frames as pages of their own (part of browser.b).
#
# A frame shown is a Session within its page's: it is loaded, laid out,
# scrolled, clicked in and left as a page in a window is, and what it
# shows is a picture its page paints in the frame's box, made again when
# the frame says it has changed.  docs/CHARON-FRAMES.md has what a frame
# may do; here a frame runs no scripts of its own (stage 3): those of
# one of its page's origin are run by the page's engine (framescripts).
#
# Locks: a page's is taken before its frame's, never after.  A frame
# with something to tell its page (up) marks itself and passes the
# event to the page's listeners, under no lock but its own.
#
# Whoever may be a page's script's process (laidout) opens nothing: what
# it started would go when the realm does, and has the realm's name
# space.  syncframes is the browser's own processes': the loader, the
# realm's helper, the window's.
#

MAXFRAMES: con 16;	# in one window, however nested; past that a frame is a picture (Page's)
MAXDEPTH: con 3;
MAXHIDDEN: con 64;	# and of those with no box, which a page's scripts read
MAXGONE: con 1024;	# and of those taken out of the page and not closed yet

# the window's own page, of whichever frame
topof(s: ref Session): ref Session
{
	for(i := 0; i < 2*MAXDEPTH && s.parent != nil; i++)
		s = s.parent;
	return s;
}

nframes(s: ref Session): int
{
	n := 0;
	for(l := s.frames; l != nil; l = tl l)
		n += 1 + nframes((hd l).s);
	return n;
}

frameof(s: ref Session, node: int): ref Frame
{
	for(l := s.frames; l != nil; l = tl l)
		if((hd l).node == node)
			return hd l;
	return nil;
}

# the pages s is in, its own first
overs(s: ref Session): list of string
{
	r: list of string;
	for(p := s.parent; p != nil; p = p.parent)
		r = p.url :: r;
	l: list of string;
	for(; r != nil; r = tl r)
		l = hd r :: l;
	return l;
}

# an <iframe>, a <frame>, or an <object> or <embed> whose data is a
# document (page's objectframes says which)
isframeel(d: ref Doc, n: int): int
{
	nd := d.nodes[n];
	if(nd.kind != Dom->Element || nd.ns != Dom->HTML)
		return 0;
	case nd.tag {
	Dom->Tiframe or Dom->Tframe =>
		return 1;
	Dom->Tobject or Dom->Tembed =>
		return d.hasattr(n, "\u0000framed");
	}
	return 0;
}

# the frames' boxes
fboxes(d: ref Doc, b: ref Box, acc: list of ref Box): list of ref Box
{
	if(b == nil)
		return acc;
	if(b.kind == Layout->Kreplaced && b.node > 0 && b.node < d.n && b.pse == 0 && isframeel(d, b.node))
		acc = b :: acc;
	for(l := layout->inner(b); l != nil; l = tl l)
		acc = fboxes(d, hd l, acc);
	return acc;
}

hasframes(d: ref Doc): int
{
	for(i := 1; i < d.n; i++)
		if(isframeel(d, i))
			return 1;
	return 0;
}

# what a frame's element says it shows: the same words, the same page
framesrc(d: ref Doc, n: int): string
{
	if(d.nodes[n].tag == Dom->Tobject || d.nodes[n].tag == Dom->Tembed)
		return d.attr(n, "\u0000framed");
	if(d.hasattr(n, "srcdoc"))
		return "\u0000" + d.attr(n, "srcdoc");
	return trim(d.attr(n, "src"));
}

# the screen a frame's page of s is on is as large as the page's that
# all are in: 1, it is another size now
devices(s: ref Session, pg: ref Pg): int
{
	t := topof(s);
	if(pg.env.devw == t.width && pg.env.devh == t.height)
		return 0;
	(pg.env.devw, pg.env.devh) = (t.width, t.height);
	return 1;
}

# the colour scheme frame n of pg has, which what it shows, c, takes for
# the one the user prefers (Color Adjustment 1 2.2): 1, it is another now
prefers(pg: ref Pg, n: int, c: ref Pg): int
{
	st: ref Style->St;
	if(pg.computed == nil || n >= len pg.computed.st || (st = pg.computed.st[n]) == nil || c.env.dark == st.dark)
		return 0;
	c.env.dark = st.dark;
	return 1;
}

# the margins frame n of d gives the body of what it shows: 1, they are others now
margins(d: ref Doc, n: int, fd: ref Doc): int
{
	(w, h) := (d.attr(n, "marginwidth"), d.attr(n, "marginheight"));
	if(fd.bodym != nil && fd.bodym[0] == w && fd.bodym[1] == h || fd.bodym == nil && w == nil && h == nil)
		return 0;
	fd.bodym = array[] of {w, h};
	return 1;
}

# The frames there are made to agree with the page as it is laid out: a
# new one opened, one whose element shows something else sent there,
# one whose element has gone closed.
syncframes(s: ref Session)
{
	closing, opening: list of ref Frame;
	lock(s);
	pg := s.pg;
	if(pg != nil && !s.over && (s.frames != nil || pg.objects != nil || hasframes(pg.doc))) {
		{
			page->objectframes(pg);
			(opening, closing) = wantframes(s, pg);
		} exception e {
		"*" =>
			fault(s, "the frames of", e);
		}
	}
	unlock(s);
	for(; closing != nil; closing = tl closing)
		endframe(hd closing);
	for(; opening != nil; opening = tl opening)
		openframe(s, pg, hd opening);
}

wantframes(s: ref Session, pg: ref Pg): (list of ref Frame, list of ref Frame)
{
	d := pg.doc;
	opening, closing, keep: list of ref Frame;
	depth := 0;
	for(p := s; p.parent != nil; p = p.parent)
		depth++;
	n := nframes(topof(s));
	boxes := fboxes(d, pg.root, nil);
	for(l := s.frames; l != nil; l = tl l) {
		f := hd l;
		if(f.node >= d.n || !isframeel(d, f.node) || !attachedto(d, f.node)) {
			closing = f :: closing;
			n -= 1 + nframes(f.s);
			continue;
		}
		if((src := framesrc(d, f.node)) != f.src) {
			f.src = src;
			f.lazy = lazyframe(pg, f.node, boxes);
			if(!f.lazy)
				opening = f :: opening;
		} else if(f.lazy && !lazyframe(pg, f.node, boxes)) {
			f.lazy = 0;
			opening = f :: opening;
		}
		keep = f :: keep;
	}
	s.frames = keep;
	stills: list of int;
	for(bl := boxes; bl != nil; bl = tl bl) {
		b := hd bl;
		if(frameof(s, b.node) != nil)
			continue;
		q := framerect(b);
		(w, h) := (q.dx(), q.dy());
		if(w <= 0 || h <= 0 || depth >= MAXDEPTH)
			continue;
		if(n >= MAXFRAMES) {
			stills = b.node :: stills;
			continue;
		}
		f := newframe(s, d, b.node, w, h);
		if(lazyframe(pg, b.node, boxes))
			f.lazy = 1;
		else
			opening = f :: opening;
		n++;
	}
	pg.stills = stills;
	if(d.scripted && realmof(s) != nil || standin(s) != nil && hasframes(d))
		for(i := 1; i < d.n && n < MAXHIDDEN; i++)
			if(isframeel(d, i) && frameof(s, i) == nil && attachedto(d, i)) {
				f := newframe(s, d, i, 0, 0);
				if(lazyframe(pg, i, boxes))
					f.lazy = 1;
				else
					opening = f :: opening;
				n++;
			}
	return (opening, closing);
}

# a loading=lazy frame that is not near the view, or has no box (HTML
# 4.8.5): one with scripts to load it later, as an image is (islazy)
lazyframe(pg: ref Pg, n: int, boxes: list of ref Box): int
{
	d := pg.doc;
	if(!d.scripted || d.nodes[n].tag != Dom->Tiframe || lower(d.attr(n, "loading")) != "lazy")
		return 0;
	src := framesrc(d, n);
	if(src == "" || src == "about:blank" || lower(scheme(src)) == "javascript")
		return 0;
	for(; boxes != nil; boxes = tl boxes)
		if((hd boxes).node == n)
			return !boxnear(pg, hd boxes);
	return 1;
}

boxnear(pg: ref Pg, b: ref Box): int
{
	return page->nearview(pg, absy(b), b.h);
}

# whether a script may have one more.  Those whose elements it has taken
# out are closed as the page is next laid out (syncframes), and until
# then do not count: a page that made and dropped a frame at a time had
# 64 and then none.
roomfor(s: ref Session, d: ref Doc): int
{
	n := nframes(topof(s));
	depth := 0;
	for(p := s; p.parent != nil; p = p.parent)
		depth++;
	if(depth >= MAXDEPTH)
		return 0;
	if(n < MAXHIDDEN)
		return 1;
	gone := ngone(s, d);
	if((t := topof(s)) != s && t.pg != nil)
		gone += ngone(t, t.pg.doc);
	return gone <= MAXGONE && n - gone < MAXHIDDEN;
}

# s's frames that are no longer in its document d, and those in them
ngone(s: ref Session, d: ref Doc): int
{
	n := 0;
	for(l := s.frames; l != nil; l = tl l)
		if((hd l).node >= d.n || !attachedto(d, (hd l).node))
			n += 1 + nframes((hd l).s);
	return n;
}

newframe(s: ref Session, d: ref Doc, n, w, h: int): ref Frame
{
	c := Session.new(w, h);
	c.parent = s;
	c.pnode = n;
	f := ref Frame(n, c, framesrc(d, n), nil, 1, 0, 0, 0, 0, 0, 0, 0, 0);
	s.frames = f :: s.frames;
	return f;
}

# n in the document, in the light tree or a shadow tree of it
attachedto(d: ref Doc, n: int): int
{
	for(i := 0; i < 10000 && n > 1; i++)
		n = flatparent(d, n);
	return n == 1;
}

# f sent to what its element shows (under no lock)
openframe(s: ref Session, pg: ref Pg, f: ref Frame)
{
	c := f.s;
	src := f.src;
	if(src != "" && src[0] == 0) {
		c.srcdoc = src[1:];
		navto(c, "about:srcdoc", "GET", nil, nil, Hnone);
		return;
	}
	c.srcdoc = nil;
	if(len src > 11 && lower(src[0:11]) == "about:blank" && (src[11] == '#' || src[11] == '?'))
		src = "about:blank";	# (its scripts have the rest: framerec, frames.js)
	if((src == "" || src == "about:blank" || lower(scheme(src)) == "blob") && (realmof(s) != nil || src == "" && standin(s) != nil)) {
		# its scripts have it (hframe), as they left it
		if(!f.blank) {
			lock(s);
			if(s.pg == pg)
				blankpage(s, f);
			unlock(s);
		}
		return;
	}
	f.blank = 0;
	if(src == "" || src == "about:blank") {
		navto(c, "about:blank", "GET", nil, nil, Hnone);
		return;
	}
	url := resolve(pg.doc.url, src);
	if(lower(scheme(url)) == "javascript")
		return;
	# a page is in itself no more than once (HTML 7.4.2.1)
	for(p := s; p != nil; p = p.parent)
		if(unfrag(p.url) == unfrag(url) && p.url != "")
			return;
	if(pg.doc.policies != nil && !csp->url(pg.doc, "frame-src", f.node, url, 0)) {
		navto(c, "data:,", "GET", nil, nil, Hnone);	# (a page of nothing, another origin's)
		return;
	}
	navto(c, url, "GET", nil, nil, Hnone);
}

endframe(f: ref Frame)
{
	c := f.s;
	nostandin(c);
	c.close();
	c.parent = nil;
	f.img = nil;
}

# the frames of a page that is left (none of s's locks held)
endframes(l: list of ref Frame)
{
	for(; l != nil; l = tl l)
		endframe(hd l);
}

# What a frame has to say that its page's window is to hear: that it is
# to be drawn again.
up(s: ref Session, e: string)
{
	p := s.parent;
	if(p == nil || (f := frameof(p, s.pnode)) == nil || f.s != s)
		return;
	(nil, w) := sys->tokenize(e, " ");
	if(w == nil)
		return;
	case hd w {
	"update" or "shown" or "scroll" or "done" or "error" or "stopped" =>
		f.dirty = 1;
		tellall(p, "update");
	}
	case hd w {
	"done" or "error" or "stopped" =>
		if(!f.blank && !f.nothing)
			spawn framedone(p, f);
	}
}

# Why frame s shows nothing, among its page's errors, as a picture's is:
# the frame has a page of its own to say so on, which the page's files do
# not give.  (None of the locks held.)
frameerror(s: ref Session, e: string)
{
	p := s.parent;
	if(p == nil)
		return;
	lock(p);
	if(p.pg != nil && (f := frameof(p, s.pnode)) != nil && f.s == s)
		p.pg.errors = e :: p.pg.errors;
	unlock(p);
}

# What frame c was sent to has no page: it shows what it did, and its
# page's scripts, which were waiting for it, are told that alone (c's
# lock not held).
framenothing(c: ref Session)
{
	p := c.parent;
	if(p == nil) {
		event(c, "stopped");
		return;
	}
	lock(p);
	f := frameof(p, c.pnode);
	if(f != nil && f.s == c) {
		f.nothing = 1;
		if(c.pg != nil && c.pg.url == "about:blank")
			f.blank = 2;	# (theirs still)
	} else
		f = nil;
	unlock(p);
	event(c, "stopped");
	if(f != nil && (realmof(p) != nil || standin(p) != nil))
		tellframe(p, f.node);
}

# frame f of p has loaded: it is given its document's height if it is to
# have it (frame-sizing), and then p's scripts are told
framedone(p: ref Session, f: ref Frame)
{
	lock(p);
	pg := p.pg;
	sized := 0;
	if(pg != nil && f.s.pg != nil && f.node < pg.doc.n && pg.computed != nil && f.node < len pg.computed.st &&
	   (st := pg.computed.st[f.node]) != nil && (st.framesizing & 3) == 2) {
		reply := chan[1] of string;
		spawn sizemarked(pg, f.node, f.s.pg, reply);
		e := <-reply;
		sized = e == "sized";
		if(e != nil && !sized)
			fault(p, "sizing a frame", e);
	}
	unlock(p);
	if(sized)
		event(p, "update");
	if(realmof(p) != nil || standin(p) != nil)
		tellframe(p, f.node);
}

# (by a process restricted as a realm is: layone, browser.b)
sizemarked(pg: ref Pg, n: int, sub: ref Pg, reply: chan of string)
{
	markrestricted();
	{
		spawn sizeone(pg, n, sub, reply);
	} exception {
	"*" =>
		reply <-= "out of memory: no process to size a frame";
	}
}

sizeone(pg: ref Pg, n: int, sub: ref Pg, reply: chan of string)
{
	r: string;
	{
		if(page->sizeframe(pg, n, sub))
			r = "sized";
	} exception e {
	"*" =>
		r = "exception: " + e;
	}
	reply <-= r;
}

# a page's scripts told that its frame has loaded: when they can be told
tellframe(p: ref Session, node: int)
{
	e: ref Event = ref Event.Frame(node);
	for(top := p; top.parent != nil && realmof(top) == nil; top = top.parent)
		e = ref Event.Framed(top.pnode, e);	# (a frame's in a frame's page)
	r := realmof(top);
	t := chan[1] of int;
	while(r != nil && realmof(top) == r && !r.ended) {
		spawn timeout(t, 2000);
		alt {
		r.events <-= e =>
			return;
		<-t =>
			;
		}
	}
}

# ---- a frame as its page's scripts have it (stage 2) ----
#
# The scripts have a copy of the document of a frame of the page's own
# origin (jsdom.b's Mirror), and the host's functions answer for a frame
# by the number they are given for it here: of a stand-in for the realm
# it has not got, which holds its session as a realm would its own.

standins: list of ref Realm;

standin(s: ref Session): ref Realm
{
	for(l := standins; l != nil; l = tl l)
		if((hd l).s == s)
			return hd l;
	return nil;
}

nostandin(s: ref Session)
{
	lockrealms();
	keep: list of ref Realm;
	for(l := standins; l != nil; l = tl l)
		if((hd l).s != s)
			keep = hd l :: keep;
	standins = keep;
	unlockrealms();
}

# Whether the scripts of s's page may have frame c's document: of the
# same scheme, host and port, by the address it came from in the end;
# or, for a page whose words are s's own, s's.  Asked at each use: c may
# have gone elsewhere since.  A data: or file: page is of no one's
# origin, nor is one in a sandbox that does not say otherwise.
mayreach(s, c: ref Session): int
{
	pg := s.pg;
	if(pg == nil || c.pg == nil || c.parent != s || c.pnode >= pg.doc.n)
		return 0;
	if(ofnoorigin(c))
		return 0;
	if(ofitspage(c))
		return 1;
	u := c.pg.url;
	sch := lower(scheme(u));
	if(sch != "http" && sch != "https")
		return 0;
	return page->mayread(pg.url, u);
}

# the realm that hears of what is done to s: its own, or, for a frame
# whose scripts its page's realm runs, that
hears(s: ref Session): ref Realm
{
	if((r := realmof(s)) != nil)
		return r;
	if(s.runs == nil || s.runs != s.pg || (p := s.parent) == nil || (r = realmof(p)) == nil || r.pg != p.pg)
		return nil;
	return r;
}

# e, an event of s's, as r is to be told it: its place in the page is
# that of the frame's view in its own (what a script asks is from the view)
framedto(r: ref Realm, s: ref Session, e: ref Event): ref Event
{
	if(r.s == s)
		return e;
	(dx, dy) := (r.s.scrollx - s.scrollx, r.s.scroll - s.scroll);
	pick ev := e {
	Click =>
		(ev.x, ev.y) = (ev.x + dx, ev.y + dy);
	Press =>
		if(ev.x >= 0)
			(ev.x, ev.y) = (ev.x + dx, ev.y + dy);
	Wheel =>
		(ev.x, ev.y) = (ev.x + dx, ev.y + dy);
	Touch =>
		(ev.x, ev.y) = (ev.x + dx, ev.y + dy);
	Button =>
		(ev.x, ev.y) = (ev.x + dx, ev.y + dy);
	Move =>
		(ev.x, ev.y) = (ev.x + dx, ev.y + dy);
	}
	return ref Event.Framed(s.pnode, e);
}

# whether frame c is in a sandbox that gives its page no origin
ofnoorigin(c: ref Session): int
{
	if((s := c.parent) == nil || (pg := s.pg) == nil || c.pnode >= pg.doc.n)
		return 0;
	return c.box != nil && !contains(c.box, " allow-same-origin ");
}

# whether frame c's page is made of the words of the page it is in
ofitspage(c: ref Session): int
{
	return c.made == c.pg || prefix(c.pg.url, "about:");
}

# the frames of s's that its scripts held let go, those in them first;
# whether any was changed
letgo(s: ref Session): int
{
	any := 0;
	for(l := s.frames; l != nil; l = tl l) {
		f := hd l;
		if(!f.held)
			continue;
		changed := letgo(f.s);
		f.held = 0;
		if(f.s.pg != nil && f.s.pg.doc.gen != f.gen) {
			changed = 1;
			csp->metas(f.s.pg.doc, f.s.pg.url);	# (written there by its scripts)
		}
		unlock(f.s);
		if(changed) {
			any = f.dirty = 1;
			spawn syncframes(f.s);	# (a frame in it may be to show something else)
		}
	}
	return any;
}

hframe(id, n: int, op, arg: string): (int, ref Doc, string)
{
	r := realmbyid(id);
	if(r == nil || r.parent != nil || (s := r.s) == nil || s.pg != r.pg)
		return (0, nil, "the page has gone");
	if(op == "done") {
		if(letgo(s))
			alt {
			r.reqs <-= ref Req.Changed =>
				;
			* =>
				;
			}
		return (1, nil, nil);
	}
	d := r.pg.doc;
	# a frame in a frame's page: its document, where every page from
	# the scripts' to it is of their origin.  Where it goes, and whether
	# scripts run in it, is not theirs to say.
	if(s.parent != nil) {
		if(op != "load" && op != "open" && (op != "blank" || framesrc(d, n) != "") || arg != nil && arg != "blank")
			return (0, nil, "a frame's frame");
		for(p := s; p.parent != nil; p = p.parent)
			if(!mayreach(p.parent, p))
				return (0, nil, "a frame's frame");
	}
	if(n < 1 || n >= d.n || !isframeel(d, n))
		return (0, nil, "not a frame");
	f := frameof(s, n);
	case op {
	"go" =>
		(url, ctype, body) := (arg, "", array[0] of byte);
		for(i := 0; i < len arg && arg[i] != '\n'; i++)
			;
		if(i < len arg) {
			url = arg[0:i];
			for(j := i + 1; j < len arg && arg[j] != '\n'; j++)
				;
			ctype = arg[i+1:j];
			if(j < len arg)
{	# (a character a byte)
				body = array[len arg - j - 1] of byte;
				for(i = 0; i < len body; i++)
					body[i] = byte arg[j+1+i];
			}
		}
		# (one put in by this task: syncframes has not seen it, and
		# what it was sent to was lost)
		if(f == nil && roomfor(s, d) && attachedto(d, n))
			newframe(s, d, n, 0, 0);
		request(r, ref Req.Frame(n, url, ctype, body));
		return (1, nil, nil);
	"open" =>
		if(f == nil) {
			if(arg != "blank" || !roomfor(s, d) || !attachedto(d, n))
				return (0, nil, "no frame");
			f = newframe(s, d, n, 0, 0);
			f.src = "";	# (syncframes sends it where its element says)
		}
	}
	if(f == nil && op == "stay" && roomfor(s, d) && attachedto(d, n))
		f = newframe(s, d, n, 0, 0);	# (one put in by this task)
	if(f == nil)
		return (0, nil, "no frame");
	if(op == "again") {	# (its element says the same once more: syncframes sends it there)
		f.src = "\u0001";
		request(r, ref Req.Changed);
		return (1, nil, nil);
	}
	if(op == "stay") {
		# (not to be loaded when it is seen: nor by syncframes, as one it has not looked at)
		f.src = framesrc(d, n);
		f.lazy = 0;
		return (1, nil, nil);
	}
	c := f.s;
	if(op == "load" && f.nothing) {
		f.nothing = 0;
		return (0, nil, "nothing");	# (it shows what it did)
	}
	if(!f.held) {
		lock(c);
		f.held = 1;
		if(c.pg != nil)
			f.gen = c.pg.doc.gen;
	}
	how := "";
	if(op == "blank") {
		supersede(c);
		c.status = "done";
		f.src = framesrc(d, n);
		blankpage(s, f);
		f.blank = 1;	# (the next to open it finds it new)
		return (1, nil, nil);
	}
	if(op == "open" && arg == "blank" && (c.pg == nil || s.parent != nil && !f.blank && c.pg.url == "about:blank" && (framesrc(d, n) == "" || !prefix(c.status, "loading")))) {
		if(c.pg != nil)
			supersede(c);	# (loaded as its page's own, before the scripts asked for it)
		blankpage(s, f);
		how = "new";
	} else if(op == "open" && arg == "blank" && f.blank == 1) {
		f.blank = 2;	# (made by syncframes, and not yet anyone's)
		how = "new";
	}
	if(op == "load" && s.parent != nil && (c.pg == nil || f.blank && framesrc(d, n) != "" || prefix(c.status, "loading")))
		return (0, nil, "loading");	# (framedone tells of it)
	if(!mayreach(s, c)) {
		# (how many frames it has, and their names, are anyone's to
		# ask of its window: HTML 7.2.3.1)
		how = "another origin's";
		if(op == "load" && c.pg != nil)
			for(i := 1; i < c.pg.doc.n; i++)
				if(isframeel(c.pg.doc, i) && attachedto(c.pg.doc, i))
					how += "\n" + nobreaks(c.pg.doc.attr(i, "name"));
		return (0, nil, how);
	}
	pr := standin(c);
	if(pr == nil || pr.pg != c.pg) {
		nostandin(c);
		timed := c.pg.timed;
		pr = newrealm(c, c.gen, c.pg);
		c.pg.later = 1;
		c.pg.timed = timed;	# (its animations are its page's own to run: it has no scripts)
		pr.pid = -1;
		pr.laygone = 1;
		lockrealms();
		standins = pr :: standins;
		unlockrealms();
	}
	f.id = pr.id;
	if(op == "runs") {
		# its scripts may be run as the page's are: they are of its
		# origin; in a sandbox only by its leave; and not where a
		# policy of the frame's own is to be asked of each (a
		# srcdoc's has those of its <meta>s alone); and of what is
		# markup, not whatever is shown as if it were.  (A csp=
		# attribute would be a policy to hold each to as well)
		if(page->setting("framescripts") != "same" || !sandboxlets(c, "allow-scripts") || !csp->allgiven(c.pg.doc) || s.pg.doc.hasattr(c.pnode, "csp") || !ofitspage(c) && !ismarkup(c.pg.ctype))
			return (0, nil, "its scripts do not run");
		c.runs = c.pg;
		return (1, nil, nil);
	}
	if(op == "load") {
		p := c.pg;
		u := c.url;
		if(ofitspage(c)) {
			u = "about:blank";
			if(f.src != "" && f.src[0] == 0)
				u = "about:srcdoc";
		}
		return (1, p.doc, sys->sprint("%s\n%s\n%s\n%d\n%d", u, p.ctype, p.doc.charset, p.doc.quirks, p.doc.xml));
	}
	framesize(r, f);
	if(margins(d, n, c.pg.doc) + devices(s, c.pg) + prefers(s.pg, n, c.pg)) {
		c.pg.computed = nil;
		pr.styled = pr.laidout = -1;
	}
	return (f.id, c.pg.doc, how);
}

ismarkup(ctype: string): int
{
	for(i := 0; i < len ctype && ctype[i] != ';'; i++)
		;
	t := lower(trim(ctype[0:i]));
	return t == "text/html" || t == "text/xml" || t == "application/xml" || len t > 4 && t[len t - 4:] == "+xml";
}

# frame f as large as its element's box now is (both pages held)
framesize(r: ref Realm, f: ref Frame)
{
	laidout(r);
	if(r.pg.root == nil)
		return;
	(w, h) := (0, 0);
	r.pg.take();
	for(l := layout->boxes(r.pg.root, f.node); l != nil; l = tl l)
		if((hd l).kind == Layout->Kreplaced && (hd l).pse == 0) {
			q := framerect(hd l);
			(w, h) = (q.dx(), q.dy());
			break;
		}
	r.pg.give();
	c := f.s;
	if(c.width == w && c.height == h || c.pg == nil)
		return;
	(c.width, c.height) = (w, h);
	dolay(c, c.pg, Lrelayout, w, h);
	f.dirty = 1;
	f.img = nil;
}

# f given a page with nothing in it, which is its page's scripts' to
# fill (both pages held, or s and nobody at f)
blankpage(s: ref Session, f: ref Frame)
{
	c := f.s;
	boxes(c);
	c.box = c.nextbox;
	old := c.pg;
	c.pg = page->parse(array of byte "<html><head></head><body></body></html>", "text/html", "about:blank", c.width, c.height);
	c.pg.doc.url = s.pg.doc.url;
	csp->give(c.pg.doc, s.pg.doc, s.parent == nil);
	c.pg.live = 1;
	if(!prefix(c.status, "loading"))
		(c.url, c.title, c.status) = ("about:blank", "", "done");
	f.blank = 1;
	if(f.held) {
		f.blank = 2;
		f.gen = -1;
	}
	f.dirty = 1;
	if(old != nil)
		left(old, c.pg);
}

# until s's frames have loaded, or the page is left; a frame that does
# not answer is not waited for long
awaitframes(s: ref Session, g: int)
{
	t := sys->millisec();
	for(;;) {
		busy := 0;
		for(l := s.frames; l != nil; l = tl l)
			if(prefix((hd l).s.status, "loading"))
				busy = 1;
		if(!busy || g != s.gen || sys->millisec() - t > 30000)
			return;
		sys->sleep(10);
	}
}

# where a frame's page shows, on the page it is in
framerect(b: ref Box): Rect
{
	(x, y) := (absx(b) + b.bl + b.pl, absy(b) + b.bt + b.pt);
	if(b.svg && (b.st.objectfit || b.st.viewbox != nil)) {	# (an <object>'s, as its picture would be)
		(ox, oy, w, h) := layout->objectplace(b);
		return ((x + ox, y + oy), (x + ox + w, y + oy + h));
	}
	return ((x, y), (x + b.w - b.bl - b.br - b.pl - b.pr, y + b.h - b.bt - b.bb - b.pt - b.pb));
}

# The pictures of the frames in view brought up to now, and shown in
# their boxes (s's lock held, its page laid out)
paintframes(s: ref Session, view: Rect)
{
	pg := s.pg;
	for(bl := fboxes(pg.doc, pg.root, nil); bl != nil; bl = tl bl) {
		b := hd bl;
		if((f := frameof(s, b.node)) == nil)
			continue;
		r := framerect(b);
		(w, h) := (r.dx(), r.dy());
		if(w <= 0 || h <= 0)
			continue;
		(f.x, f.y) = (r.min.x, r.min.y);
		if(f.lazy && boxnear(pg, b))
			spawn syncframes(s);
		c := f.s;
		if(c.width != w || c.height != h) {
			c.resize(w, h);
			f.dirty = 1;
		}
		if(c.pg != nil && prefers(pg, b.node, c.pg)) {
			c.pg.computed = nil;
			dolay(c, c.pg, Lrestyle, 0, 0);
			f.dirty = 1;
		}
		if(f.img != nil && (f.img.r.dx() != w || f.img.r.dy() != h))
			f.img = nil;
		if((f.dirty || f.img == nil) && (r.Xrect(view) || f.img == nil))
			framepic(f, b, w, h);
		b.img = f.img;
		b.text = nil;
		b.alien = c.pg != nil && (ofnoorigin(c) || site(c.url) != site(s.url) || c.pg.root != nil && layout->alienin(c.pg.root));
	}
}

# f's page painted anew, on nothing, the page behind it showing, unless
# their colour schemes differ (Color Adjustment 1 2.4)
framepic(f: ref Frame, b: ref Box, w, h: int)
{
	c := f.s;
	cpg := c.pg;
	img: ref Draw->Image;
	if(cpg == nil || cpg.root != nil && cpg.root.st != nil && b.st != nil && cpg.root.st.dark == b.st.dark) {
		img = screen.newimage(Rect((0, 0), (w, h)), Draw->RGBA32, 0, Draw->Transparent);
		if(cpg != nil)
			cpg.inframe = 1;
	} else {
		img = screen.newimage(Rect((0, 0), (w, h)), Draw->RGB24, 0, Draw->White);
		cpg.inframe = 0;
	}
	if(img == nil)
		return;
	f.dirty = 0;
	if(cpg != nil && !c.paint(img, Point(c.scrollx, c.scroll))) {
		f.dirty = 1;	# (its scripts have it: what it showed stays)
		if(f.img != nil)
			return;
	}
	f.img = img;
}

# a URL's scheme, host and port
site(u: string): string
{
	(nil, r) := (scheme(u), u);
	for(i := 0; i + 2 < len r && r[i:i+3] != "://"; i++)
		;
	if(i + 2 >= len r)
		return u;
	for(i += 3; i < len r && r[i] != '/' && r[i] != '?' && r[i] != '#'; i++)
		;
	return lower(r[0:i]);
}

# The frame shown at (x, y) of s's page, and where that is on the
# frame's own page
inframe(s: ref Session, x, y: int): (ref Frame, int, int)
{
	if(s.frames == nil || x < 0 && y < 0)
		return (nil, 0, 0);
	n := s.nodeat(x, y);
	if((f := frameof(s, n)) == nil || (pg := s.pg) == nil)
		return (nil, 0, 0);
	for(l := pg.boxes(n); l != nil; l = tl l) {
		b := hd l;
		if(b.kind != Layout->Kreplaced || b.pse != 0)
			continue;
		r := framerect(b);
		if(Point(x, y).in(r))
			return (f, x - r.min.x + f.s.scrollx, y - r.min.y + f.s.scroll);
		break;
	}
	return (nil, 0, 0);
}

# the page at (x, y), a frame's or s itself, and where on s's page its
# own 0, 0 is as it is now scrolled
Session.within(s: self ref Session, x, y: int): (ref Session, Point)
{
	o := Point(0, 0);
	for(i := 0; i < 2*MAXDEPTH; i++) {
		(f, fx, fy) := inframe(s, x, y);
		if(f == nil)
			break;
		o = o.add((x - fx, y - fy));
		(s, x, y) = (f.s, fx, fy);
	}
	return (s, o);
}

# the wheel turned over a frame: what scrolls in it, or it itself, or
# (0) nothing of it, and the page it is in may
wheelframe(s: ref Session, f: ref Frame, x, y, dx, dy: int): int
{
	c := f.s;
	if(c.wheel(x, y, dx, dy))
		return 1;
	pg := s.pg;
	if(c.pg == nil || pg != nil && f.node < pg.doc.n && lower(pg.doc.attr(f.node, "scrolling")) == "no")
		return 0;
	return panned(c, dx, dy);
}

# the page of c scrolled by dx, dy, as far as it goes; 0 if it does not
panned(c: ref Session, dx, dy: int): int
{
	(nx, ny) := (c.scrollx + dx, c.scroll + dy);
	if(nx > (m := c.pagewidth() - c.width))
		nx = m;
	if(nx < (m = c.pageleft()))
		nx = m;
	if(ny > (m = c.pageheight() - c.height))
		ny = m;
	if(ny < 0 && ny < (m = c.pagetop()))
		ny = m;
	if(nx == c.scrollx && ny == c.scroll)
		return 0;
	c.scrollto(nx, ny);
	return 1;
}

# the pictures that move in s's frames, in view: as advance
advanceframes(s: ref Session, view, r: Rect, wait: int): (Rect, int)
{
	for(l := s.frames; l != nil; l = tl l) {
		f := hd l;
		if(f.img == nil)
			continue;
		at := f.img.r.addpt((f.x, f.y));
		(v, ok) := at.clip(view);
		if(!ok)
			continue;
		o := Point(f.x - f.s.scrollx, f.y - f.s.scroll);
		(cr, cw) := f.s.advance(v.subpt(o));
		if(cw >= 0 && (wait < 0 || cw < wait))
			wait = cw;
		if(cr.dx() <= 0 || cr.dy() <= 0)
			continue;
		f.dirty = 1;
		if(r.dx() <= 0)
			r = cr.addpt(o);
		else
			r = r.combine(cr.addpt(o));
	}
	return (r, wait);
}

# ---- where a link or a form in s opens ----

# the page a target names (HTML 7.3.1.7): s's own, the one it is in,
# the window's, or the frame of that name.  Charon has no second window:
# what would open one opens in this one.  nil: s is a frame its page
# lets no such thing be done by.
targetof(s: ref Session, name: string): ref Session
{
	t := s;
	case lower(name) {
	"" or "_self" =>
		return s;
	"_parent" =>
		if(s.parent != nil)
			t = s.parent;
	"_top" or "_blank" =>
		t = topof(s);
	* =>
		if((t = named(topof(s), name)) == nil)
			t = topof(s);
	}
	if(t != s && s.parent != nil && t.parent == nil && !sandboxlets(s, "allow-top-navigation") && !sandboxlets(s, "allow-top-navigation-by-user-activation") && !(lower(name) == "_blank" && sandboxlets(s, "allow-popups")))
		return nil;
	return t;
}

named(s: ref Session, name: string): ref Session
{
	pg := s.pg;
	if(pg == nil)
		return nil;
	for(l := s.frames; l != nil; l = tl l) {
		f := hd l;
		if(f.node < pg.doc.n && pg.doc.attr(f.node, "name") == name)
			return f.s;
	}
	for(l = s.frames; l != nil; l = tl l)
		if((r := named((hd l).s, name)) != nil)
			return r;
	return nil;
}

# whether the frame s is in, and those that is in, let it: no sandbox, or one with the word
sandboxlets(s: ref Session, word: string): int
{
	for(; s.parent != nil; s = s.parent) {
		pg := s.parent.pg;
		if(pg == nil || s.pnode >= pg.doc.n)
			return 0;
		if(s.box != nil && !contains(s.box, " " + word + " "))
			return 0;
	}
	return 1;
}

# frame c is being sent somewhere: the sandbox its element has now is
# what it will show is in, whatever becomes of the attribute (HTML
# 7.4.2.2); the page there until that comes keeps the one it is in
boxes(c: ref Session)
{
	c.nextbox = nil;
	if(c.parent == nil || (pg := c.parent.pg) == nil || c.pnode >= pg.doc.n || !pg.doc.hasattr(c.pnode, "sandbox"))
		return;
	c.nextbox = " " + lower(squash(pg.doc.attr(c.pnode, "sandbox"))) + " ";
}

# where a link or form element n of d opens, by its attribute a or the
# document's <base target>
targetname(d: ref Doc, n: int, a: string): string
{
	if((t := d.attr(n, a)) != nil)	# (an empty one is none, as browsers have it)
		return t;
	for(i := 1; i < d.n; i++)
		if(d.nodes[i].kind == Dom->Element && d.nodes[i].tag == Dom->Tbase && d.hasattr(i, "target"))
			return d.attr(i, "target");
	return "";
}

# navigate, in the page target names: url is asked for by s's page
navigatein(s: ref Session, target, url, method, ctype: string, body: array of byte): string
{
	t := targetof(s, target);
	if(t == nil)
		return "the frame may not open that (its sandbox)";
	if(t == s)
		return navigate(s, url, method, ctype, body, Hnew);
	if(!page->mayload(s.url, url))
		return navigate(s, url, method, ctype, body, Hnew);	# (which says why not)
	navto(t, url, method, ctype, body, Hnew);
	return nil;
}

# ---- Back and Forward ----

# the frame whose move was the last, if it was after s's own (which
# would have ended it): its is the one Back takes back
lastmoved(s: ref Session, back: int): ref Session
{
	r: ref Session;
	for(l := s.frames; l != nil; l = tl l) {
		c := (hd l).s;
		if(back && c.back != nil || !back && c.fwd != nil)
			if(r == nil || c.navat > r.navat)
				r = c;
		if((q := lastmoved(c, back)) != nil && (r == nil || q.navat > r.navat))
			r = q;
	}
	if(r != nil && back && s.back != nil && s.navat > r.navat)
		return nil;
	return r;
}
