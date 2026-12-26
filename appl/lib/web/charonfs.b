implement Charonfs;

#
# charonfs.b - a browsing session as files (see charonfs.m).
#

include "sys.m";
	sys: Sys;
	Qid: import Sys;
include "draw.m";
	draw: Draw;
	Display, Image, Rect, Point: import draw;
include "styx.m";
	styx: Styx;
	Tmsg, Rmsg: import styx;
include "styxservers.m";
	styxservers: Styxservers;
	Fid, Styxserver, Navigator, Navop: import styxservers;
	Enotfound, Eperm, Ebadarg: import styxservers;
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
include "post9p.m";
	post9p: Post9p;
	Post: import post9p;
include "web/charonfs.m";

Qroot, Qctl, Qurl, Qtitle, Qstatus, Qtext, Qlinks, Qforms, Qfind, Qimage, Qevent,
Qdom, Qnode, Qtag, Qattrs, Qntext, Qstyle, Qbox, Qchildren, Qrole, Qlabel, Qsettings, Qconsole, Qerrors, Qsel, Qhist, Qreq, Qhidden: con iota;

rootfiles := array[] of {Qctl, Qurl, Qtitle, Qstatus, Qtext, Qlinks, Qforms, Qfind, Qimage, Qevent, Qdom, Qsettings, Qconsole, Qerrors, Qsel, Qhist, Qreq, Qhidden};
nodefiles := array[] of {Qtag, Qattrs, Qntext, Qstyle, Qbox, Qchildren, Qrole, Qlabel};

names := array[] of {
	"/", "ctl", "url", "title", "status", "text", "links", "forms", "find", "image", "event",
	"dom", "", "tag", "attrs", "text", "style", "box", "children", "role", "label", "settings", "console", "errors", "selection", "history", "request", "hidden",
};

# an open event file
Evq: adt {
	srv:	ref Styxserver;	# the connection it is open on
	fid:	int;
	lines:	list of string;	# reversed
	n:	int;	# of them
	reads:	list of ref Tmsg.Read;	# waiting, reversed
};

sess: ref Session;
display: ref Display;
user: string;
query: string;	# the last thing written to find
seltext: string;	# the text selected, by ctl's select
evqs: list of ref Evq;

# A command is one write to ctl, and a write longer than a 9P message
# reaches us as several: the rest of a long "set" was run as a command
# of its own ("open ..." in a value typed for a page went there).  A
# command longer than any client's message is cut short of is refused,
# so the first piece of a cut write is, and the writer told.
Maxctl: con 8000;
# Lines kept for a reader of event that is not reading.
Maxevents: con 1024;
# A view's sides: image is this many pixels, four bytes each.
Maxside: con 4096;

init(): string
{
	sys = load Sys Sys->PATH;
	draw = load Draw Draw->PATH;
	styx = load Styx Styx->PATH;
	styxservers = load Styxservers Styxservers->PATH;
	if(styx == nil || styxservers == nil)
		return sys->sprint("cannot load modules: %r");
	styx->init();
	styxservers->init(styx);
	return nil;
}

serve(b: Browser, s: ref Session, d: ref Display, mountpt: string): string
{
	browser = b;
	sess = s;
	display = d;
	user = readfile("/dev/user");
	if(user == nil)
		user = "inferno";
	if(mountpt == nil)
		return nil;
	fds := array[2] of ref Sys->FD;
	if(sys->pipe(fds) < 0)
		return sys->sprint("pipe: %r");
	serveconn(fds[0]);
	if(sys->mount(fds[1], nil, mountpt, Sys->MREPL, nil) < 0)
		return sys->sprint("mount %s: %r", mountpt);
	return nil;
}

# Serve one 9P connection on fd.
serveconn(fd: ref Sys->FD)
{
	navops := chan of ref Navop;
	spawn navigator(navops);
	(tchan, srv) := Styxserver.new(fd, Navigator.new(navops), big Qroot);
	evc := sess.listen();
	pidc := chan of int;
	spawn serveloop(tchan, srv, evc, navops, pidc);
	<-pidc;
}

# ---- posting: /srv, Inferno style (post9p(2)) ----
#
# #s<spec> is one directory per spec (and user) across every name
# space, so a file posted in #scharon is where any process of this
# user can find the session, whatever its name space was built from:
#	mount -A '#scharon/fs' /mnt/charon
# Each open of the posted file is its own 9P connection.

posting: ref Post;

post(spec: string): (string, string)
{
	if(sess == nil)
		return (nil, "not serving");
	if(post9p == nil && (lerr := loadpost9p()) != nil)
		return (nil, lerr);
	conns := chan of ref Sys->FD;
	(p, err) := post9p->post(spec, conns);
	if(p == nil)
		return (nil, err);
	spawn connserver(conns, p.quit);
	posting = p;
	(nil, name) := splitlast(p.path);
	return (name, nil);
}

postas(spec, name: string): string
{
	if(sess == nil)
		return "not serving";
	if(post9p == nil && (lerr := loadpost9p()) != nil)
		return lerr;
	conns := chan of ref Sys->FD;
	(p, err) := post9p->postas(spec, name, conns);
	if(p == nil)
		return err;
	spawn connserver(conns, p.quit);
	posting = p;
	return nil;
}

unpost()
{
	if(posting == nil)
		return;
	posting.unpost();
	posting = nil;
}

loadpost9p(): string
{
	post9p = load Post9p Post9p->PATH;
	if(post9p == nil)
		return sys->sprint("cannot load %s: %r", Post9p->PATH);
	post9p->init();
	return nil;
}

# each connection made through the posted file, served
connserver(conns: chan of ref Sys->FD, nil: chan of int)
{
	for(;;)
		serveconn(<-conns);
}

splitlast(p: string): (string, string)
{
	for(i := len p - 1; i >= 0; i--)
		if(p[i] == '/')
			return (p[0:i], p[i+1:]);
	return (nil, p);
}

path(n, t: int): big
{
	return big n << 8 | big t;
}

ftype(p: big): int
{
	return int (p & big 16rFF);
}

fnode(p: big): int
{
	return int (p >> 8);
}

serveloop(tchan: chan of ref Tmsg, srv: ref Styxserver, evc: chan of string, navops: chan of ref Navop, pidc: chan of int)
{
	pidc <-= sys->pctl(Sys->NEWFD, srv.fd.fd :: 2 :: nil);
Serve:
	for(;;) alt {
	gm := <-tchan =>
		if(gm == nil)
			break Serve;
		if(tagof gm == tagof Tmsg.Readerror)
			break Serve;
		{
			handle(srv, gm);
		} exception e {
		"*" =>
			# it may have been refused memory holding the session,
			# which the page's scripts and its window wait for
			sess.letgo();
			srv.reply(ref Rmsg.Error(gm.tag, "internal error: " + e));
		}
	e := <-evc =>
		for(l := evqs; l != nil; l = tl l) {
			q := hd l;
			if(q.srv != srv)
				continue;
			if(q.n >= Maxevents)
				dropoldest(q);
			q.lines = e :: q.lines;
			q.n++;
			drain(srv, q);
		}
	}
	# the connection is gone: so are its event files
	r: list of ref Evq;
	for(l := evqs; l != nil; l = tl l)
		if((hd l).srv != srv)
			r = hd l :: r;
	evqs = r;
	sess.unlisten(evc);
	navops <-= nil;
}

handle(srv: ref Styxserver, gm: ref Tmsg)
{
	pick m := gm {
	Open =>
		f := srv.open(m);
		if(f == nil)
			break;
		t := ftype(f.path);
		if(t == Qevent)
			evqs = ref Evq(srv, f.fid, nil, 0, nil) :: evqs;
		else if(t != Qctl && t != Qfind && t != Qreq && (f.qtype & Sys->QTDIR) == 0)
			f.data = contents(t, fnode(f.path));
	Read =>
		(f, err) := srv.canread(m);
		if(f == nil) {
			srv.reply(ref Rmsg.Error(m.tag, err));
			break;
		}
		if(f.qtype & Sys->QTDIR) {
			srv.read(m);
			break;
		}
		case ftype(f.path) {
		Qevent =>
			q := findq(srv, f.fid);
			if(q == nil) {
				srv.reply(ref Rmsg.Error(m.tag, "event file not open"));
				break;
			}
			q.reads = m :: q.reads;
			drain(srv, q);
		Qctl =>
			srv.reply(styxservers->readbytes(m, nil));
		Qfind =>
			if(m.offset == big 0)
				f.data = array of byte sess.find(query);
			srv.reply(styxservers->readbytes(m, f.data));
		* =>
			srv.reply(styxservers->readbytes(m, f.data));
		}
	Write =>
		(f, err) := srv.canwrite(m);
		if(f == nil) {
			srv.reply(ref Rmsg.Error(m.tag, err));
			break;
		}
		if(len m.data > Maxctl) {
			srv.reply(ref Rmsg.Error(m.tag, sys->sprint("write too long: %d bytes at most", Maxctl)));
			return;
		}
		s := string m.data;
		while(len s > 0 && (s[len s - 1] == '\n' || s[len s - 1] == ' '))
			s = s[0:len s - 1];
		case ftype(f.path) {
		Qctl =>
			if((err = ctl(s)) != nil) {
				srv.reply(ref Rmsg.Error(m.tag, err));
				return;
			}
		Qfind =>
			query = s;
		Qreq =>
			# this fid's answer: the request the command would post
			f.data = array of byte sess.request(s);
		* =>
			srv.reply(ref Rmsg.Error(m.tag, Eperm));
			return;
		}
		srv.reply(ref Rmsg.Write(m.tag, len m.data));
	Flush =>
		for(l := evqs; l != nil; l = tl l) {
			q := hd l;
			if(q.srv != srv)
				continue;
			r: list of ref Tmsg.Read;
			for(rl := q.reads; rl != nil; rl = tl rl)
				if((hd rl).tag != m.oldtag)
					r = hd rl :: r;
			q.reads = nil;
			for(; r != nil; r = tl r)
				q.reads = hd r :: q.reads;
		}
		srv.default(gm);
	Clunk =>
		dropq(srv, m.fid);
		srv.clunk(m);
	Remove =>
		dropq(srv, m.fid);
		srv.remove(m);
	* =>
		srv.default(gm);
	}
}

findq(srv: ref Styxserver, fid: int): ref Evq
{
	for(l := evqs; l != nil; l = tl l)
		if((hd l).srv == srv && (hd l).fid == fid)
			return hd l;
	return nil;
}

dropq(srv: ref Styxserver, fid: int)
{
	r: list of ref Evq;
	for(l := evqs; l != nil; l = tl l)
		if((hd l).srv != srv || (hd l).fid != fid)
			r = hd l :: r;
	evqs = r;
}

# Answer waiting reads with waiting lines, oldest first.
drain(srv: ref Styxserver, q: ref Evq)
{
	if(q.reads == nil || q.lines == nil)
		return;
	reads: list of ref Tmsg.Read;
	for(r := q.reads; r != nil; r = tl r)
		reads = hd r :: reads;
	lines: list of string;
	for(l := q.lines; l != nil; l = tl l)
		lines = hd l :: lines;
	for(; reads != nil && lines != nil; reads = tl reads) {
		m := hd reads;
		b := array of byte (hd lines + "\n");
		lines = tl lines;
		q.n--;
		if(len b > m.count)
			b = b[0:m.count];
		srv.reply(ref Rmsg.Read(m.tag, b));
	}
	q.reads = nil;
	for(; reads != nil; reads = tl reads)
		q.reads = hd reads :: q.reads;
	q.lines = nil;
	for(; lines != nil; lines = tl lines)
		q.lines = hd lines :: q.lines;
}

# The oldest line goes.
dropoldest(q: ref Evq)
{
	r: list of string;
	for(l := q.lines; l != nil && tl l != nil; l = tl l)
		r = hd l :: r;
	q.lines = nil;
	for(; r != nil; r = tl r)
		q.lines = hd r :: q.lines;
	q.n--;
}

ctl(s: string): string
{
	(cmd, arg) := split(s);
	case cmd {
	"open" =>
		if(arg == "")
			return "usage: open <url>";
		sess.open(arg);
	"back" =>
		return sess.goback();
	"forward" =>
		return sess.goforward();
	"history" =>
		n := int arg;
		if(n == 0)
			return "usage: history n (n < 0 back, n > 0 forward)";
		return sess.gohistory(n);
	"reload" =>
		sess.reload();
	"stop" =>
		sess.stop();
	"follow" =>
		return sess.follow(num(arg));
	"click" =>
		(n, a) := split(arg);
		sess.approve(a);
		e := sess.click(num(n));
		sess.approve(nil);
		return e;
	"set" =>
		(n, v) := split(arg);
		return sess.set(num(n), v);
	"submit" =>
		(f, rest) := split(arg);
		(b, a) := split(rest);
		sess.approve(a);
		e := sess.submit(num(f), num(b));
		sess.approve(nil);
		return e;
	"signin" =>
		(f, user) := split(arg);
		return sess.signin(num(f), user);
	"gate" =>
		if(arg != "on")
			return "usage: gate on";
		sess.gateon();
	"width" =>
		if(num(arg) <= 0 || num(arg) > Maxside)
			return "bad width";
		sess.resize(num(arg), sess.height);
	"size" =>
		(nil, l) := sys->tokenize(arg, "x ");
		if(len l != 2 || num(hd l) <= 0 || num(hd tl l) <= 0)
			return "usage: size <w>x<h>";
		if(num(hd l) > Maxside || num(hd tl l) > Maxside)
			return sys->sprint("size: %d pixels a side at most", Maxside);
		sess.resize(num(hd l), num(hd tl l));
	"scroll" =>
		(nil, sl) := sys->tokenize(arg, " ");
		x := 0;
		if(len sl == 2)
			x = num(hd tl sl);
		if(sl == nil || len sl > 2)
			return "usage: scroll <y> [<x>]";
		sess.scrollto(x, num(hd sl));
	"wheel" =>
		(nil, wl) := sys->tokenize(arg, " ");
		if(len wl != 4)
			return "usage: wheel <x> <y> <dx> <dy>";
		(wx, wy) := (int hd wl, int hd tl wl);
		wl = tl tl wl;
		if(!sess.wheel(wx, wy, int hd wl, int hd tl wl))
			sess.scrollto(sess.scrollx + int hd wl, sess.scroll + int hd tl wl);
	"hover" =>
		(nil, hl) := sys->tokenize(arg, " ");
		if(len hl != 2)
			return "usage: hover <x> <y>";
		sess.hover(int hd hl, int hd tl hl);
	"select" =>
		return select(arg);
	"zoom" =>
		r := real arg;
		if(r <= 0.0)
			return "usage: zoom ratio";
		sess.zoom(r);
	"images" or "fonts" or "effects" or "scripts" =>
		return sess.configure(cmd + " " + arg);
	"loadimages" =>
		sess.images();
	"save" =>
		return browser->savesettings();
	* =>
		return "unknown command " + cmd;
	}
	return nil;
}

# the pages back (-n) and forward (n) of this one (0), a line each,
# the furthest back first
histtext(): string
{
	# back is nearest first: each line goes before the ones after it
	s := "";
	i := -1;
	for(l := sess.back; l != nil; l = tl l)
		s = sys->sprint("%d %s\n", i--, (hd l).t0) + s;
	if(sess.url != "")
		s += "0 " + sess.url + "\n";
	i = 1;
	for(l = sess.fwd; l != nil; l = tl l)
		s += sys->sprint("%d %s\n", i++, (hd l).t0);
	return s;
}

# select x0 y0 x1 y1, select word x y, select all, select none:
# points in the page's coordinates, as box and find give them
select(arg: string): string
{
	(nil, l) := sys->tokenize(arg, " \t");
	n := array[len l] of int;
	w := "";
	if(l != nil)
		w = hd l;
	for(i := 0; l != nil; l = tl l)
		n[i++] = num(hd l);
	case w {
	"all" =>
		(seltext, nil) = sess.selection((0, 0), (0, 0), 0, 1);
	"none" =>
		seltext = nil;
	"word" =>
		if(len n != 3)
			return "usage: select word x y";
		p := Point(n[1], n[2]);
		(seltext, nil) = sess.selection(p, p, 1, 0);
	* =>
		if(len n != 4)
			return "usage: select x0 y0 x1 y1 | word x y | all | none";
		(seltext, nil) = sess.selection((n[0], n[1]), (n[2], n[3]), 0, 0);
	}
	return nil;
}

contents(t, n: int): array of byte
{
	s := "";
	case t {
	Qurl =>
		s = sess.url + "\n";
	Qtitle =>
		s = sess.title + "\n";
	Qstatus =>
		s = sess.status + "\n";
	Qtext =>
		s = sess.text();
	Qhidden =>
		s = sess.hidden();
	Qlinks =>
		s = browser->linkstext(sess.links());
	Qforms =>
		s = browser->fieldstext(sess.fields());
	Qimage =>
		return image();
	Qsettings =>
		s = browser->settings();
	Qconsole =>
		if(sess.pg != nil)
			s = lines(sess.pg.console);
	Qerrors =>
		if(sess.pg != nil)
			s = lines(sess.pg.errors);
	Qsel =>
		s = seltext;
	Qhist =>
		s = histtext();
	Qtag or Qattrs or Qntext or Qstyle or Qbox or Qchildren or Qrole or Qlabel =>
		(r, nil) := sess.dom(n, names[t]);
		s = r;
	}
	return array of byte s;
}

IMAGEWAIT: con 100;	# paints tried, each waiting up to 100ms for the page

# the viewport as an image(6).  A picture is up to 4096 pixels a side,
# made twice over (the image, its file): by a process restricted as the
# page's readers are (browser.b's Rd), not by this server, which took it
# from the eighth of memory left for the rest.
image(): array of byte
{
	if(sess.pg == nil || display == nil)
		return nil;
	reply := chan[1] of (array of byte, string);
	spawn imagemark(reply);
	(a, err) := <-reply;
	if(err != nil)
		raise err;
	return a;
}

imagemark(reply: chan of (array of byte, string))
{
	browser->markrestricted();
	{
		spawn imageone(reply);
	} exception {
	"*" =>
		reply <-= (nil, "out of memory: no process to draw the page");
	}
}

imageone(reply: chan of (array of byte, string))
{
	a: array of byte;
	err: string;
	{
		(a, err) = image0();
	} exception e {
	"*" =>
		sess.letgo();
		a = nil;
		err = e;
	}
	reply <-= (a, err);
}

image0(): (array of byte, string)
{
	img := display.newimage(Rect((0, 0), (sess.width, sess.height)), Draw->RGB24, 0, Draw->White);
	if(img == nil)
		return (nil, sys->sprint("out of memory: no image for the page: %r"));
	# the page's scripts may hold it: the window keeps what it showed
	# then, but a reader of this file has nothing else, and was given a
	# blank page (usa.gov's, while its scripts ran on after it loaded).
	# It waits for them, a while.
	for(i := 0; !sess.paint(img, Point(0, sess.scroll)) && i < IMAGEWAIT; i++)
		;
	fds := array[2] of ref Sys->FD;
	if(sys->pipe(fds) < 0)
		return (nil, sys->sprint("%r"));
	c := chan[1] of (array of byte, string);
	spawn slurp(fds[1], c);
	fds[1] = nil;	# the reader's alone: refused memory, it goes, and the write ends
	werr: string;
	{
		if(display.writeimage(fds[0], img) < 0)
			werr = sys->sprint("%r");
	} exception e {
	"*" =>
		werr = e;
	}
	fds[0] = nil;
	(a, err) := <-c;
	if(err == nil)
		err = werr;
	return (a, err);
}

slurp(fd: ref Sys->FD, c: chan of (array of byte, string))
{
	{
		r := array[Sys->ATOMICIO] of byte;
		n := 0;
		for(;;) {
			if(n == len r) {
				nr := array[2*n] of byte;
				nr[0:] = r;
				r = nr;
			}
			m := sys->read(fd, r[n:], len r - n);
			if(m <= 0)
				break;
			n += m;
		}
		c <-= (r[0:n], nil);
	} exception {
	"out of memory*" =>
		fd = nil;
		c <-= (nil, "out of memory: heap");
	}
}

# ---- the tree ----

# a list kept most recent first, one line each, oldest first
lines(l: list of string): string
{
	r: list of string;
	for(; l != nil; l = tl l)
		r = hd l :: r;
	s := "";
	for(; r != nil; r = tl r)
		s += oneline(hd r) + "\n";
	return s;
}

oneline(s: string): string
{
	for(i := 0; i < len s; i++)
		if(s[i] == '\n')
			s[i] = ' ';
	return s;
}

dir(p: big, name: string, perm: int): ref Sys->Dir
{
	d := ref sys->zerodir;
	d.qid.path = p;
	t := ftype(p);
	if(t == Qroot || t == Qdom || t == Qnode) {
		d.qid.qtype = Sys->QTDIR;
		perm |= Sys->DMDIR;
	}
	d.mode = perm;
	d.name = name;
	d.uid = d.gid = user;
	return d;
}

dirgen(p: big): (ref Sys->Dir, string)
{
	t := ftype(p);
	n := fnode(p);
	case t {
	Qroot or Qdom =>
		return (dir(p, names[t], 8r555), nil);
	Qnode =>
		if(!isnode(n))
			return (nil, Enotfound);
		return (dir(p, string n, 8r555), nil);
	Qctl =>
		return (dir(p, names[t], 8r222), nil);
	Qfind or Qreq =>
		return (dir(p, names[t], 8r666), nil);
	}
	if(t < len names)
		return (dir(p, names[t], 8r444), nil);
	return (nil, Enotfound);
}

isnode(n: int): int
{
	pg := sess.pg;
	return pg != nil && n > 0 && n < pg.doc.n;
}

navigator(navops: chan of ref Navop)
{
	while((m := <-navops) != nil) {
		pick o := m {
		Stat =>
			o.reply <-= dirgen(o.path);
		Walk =>
			t := ftype(o.path);
			if(o.name == "..") {
				case t {
				Qnode =>
					o.reply <-= dirgen(path(0, Qdom));
				* =>
					o.reply <-= dirgen(path(0, Qroot));
				}
				continue;
			}
			case t {
			Qroot =>
				for(i := 0; i < len rootfiles; i++)
					if(names[rootfiles[i]] == o.name)
						break;
				if(i < len rootfiles)
					o.reply <-= dirgen(path(0, rootfiles[i]));
				else
					o.reply <-= (nil, Enotfound);
			Qdom =>
				n := num(o.name);
				if(string n != o.name || !isnode(n))
					o.reply <-= (nil, Enotfound);
				else
					o.reply <-= dirgen(path(n, Qnode));
			Qnode =>
				for(i := 0; i < len nodefiles; i++)
					if(names[nodefiles[i]] == o.name)
						break;
				if(i < len nodefiles)
					o.reply <-= dirgen(path(fnode(o.path), nodefiles[i]));
				else
					o.reply <-= (nil, Enotfound);
			* =>
				o.reply <-= (nil, "not a directory");
			}
		Readdir =>
			# (an entry is never answered nil but as the end: a node
			# gone since, its page left for a smaller one, was, and
			# whoever listed dom stopped there, with the next sent to
			# nobody and every file of the session waiting for ever)
			t := ftype(o.path);
			case t {
			Qroot =>
				for(i := o.offset; i < len rootfiles && o.count > 0; i++) {
					o.reply <-= dirgen(path(0, rootfiles[i]));
					o.count--;
				}
			Qdom =>
				nn := 0;
				if(sess.pg != nil)
					nn = sess.pg.doc.n;
				for(i := o.offset + 1; i < nn && o.count > 0; i++) {
					(d, nil) := dirgen(path(i, Qnode));
					if(d == nil)
						break;
					o.reply <-= (d, nil);
					o.count--;
				}
			Qnode =>
				for(i := o.offset; i < len nodefiles && o.count > 0; i++) {
					o.reply <-= dirgen(path(fnode(o.path), nodefiles[i]));
					o.count--;
				}
			}
			o.reply <-= (nil, nil);
		}
	}
}

# ---- small things ----

split(s: string): (string, string)
{
	for(i := 0; i < len s; i++)
		if(s[i] == ' ' || s[i] == '\t') {
			j := i;
			while(j < len s && (s[j] == ' ' || s[j] == '\t'))
				j++;
			return (s[0:i], s[j:]);
		}
	return (s, "");
}

num(s: string): int
{
	n := 0;
	for(i := 0; i < len s && s[i] >= '0' && s[i] <= '9'; i++)
		n = n*10 + s[i] - '0';
	if(i == 0)
		return -1;
	return n;
}

readfile(f: string): string
{
	fd := sys->open(f, Sys->OREAD);
	if(fd == nil)
		return nil;
	b := array[128] of byte;
	n := sys->read(fd, b, len b);
	if(n <= 0)
		return nil;
	return string b[0:n];
}
