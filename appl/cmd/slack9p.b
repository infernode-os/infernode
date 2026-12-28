implement Slack9p;

#
# slack9p - Slack workspaces as a 9P file system at /mnt/slack (slack9p(4))
#
#	/mnt/slack/
#		ctl			connect ws [api=url] | disconnect ws; read: a line a workspace
#		ws/
#			event		each message, as it comes: "where ts user text"
#			channels/name/	info history feed post
#			dm/user/	the same, for a direct conversation
#
# The Web API (https://slack.com/api) for what is asked; Socket Mode
# (apps.connections.open, a WebSocket) for what happens.  The tokens are
# factotum's: the user token as service=slack dom=ws, Socket Mode's app
# token as service=slack-socket dom=ws.  A file bound is the capability:
# a channel's feed alone reads it, its post alone writes to it.
#

include "sys.m";
	sys: Sys;

include "legacy.m";

include "draw.m";

include "arg.m";

include "bufio.m";
	bufio: Bufio;

include "string.m";
	str: String;

include "json.m";
	json: JSON;
	JValue: import json;

include "webclient.m";
	webclient: Webclient;
	Header, Response: import webclient;

include "websocket.m";
	websocket: Websocket;
	Conn: import websocket;

include "factotum.m";
	factotum: Factotum;

include "styx.m";
	styx: Styx;
	Tmsg, Rmsg: import styx;

include "styxservers.m";
	styxservers: Styxservers;
	Fid, Styxserver, Navigator, Navop: import styxservers;

Slack9p: module
{
	init:	fn(nil: ref Draw->Context, args: list of string);
};

# qid paths: type in bits 0-7, workspace 8-15, conversation 16-31 (+1)
Qroot, Qctl, Qws, Qevent, Qchans, Qdms, Qconv, Qinfo, Qhistory, Qfeed, Qpost: con iota;

MAXWS: con 255;
MAXCONV: con 4096;	# conversations of one workspace: its path has 16 bits for them
MAXID: con 64;		# a conversation id
KEEP: con 200;		# messages kept for each conversation, and for event
DEFAPI: con "https://slack.com/api";

Msg: adt {
	seq:	int;
	line:	string;
};

Conv: adt {
	id:	string;
	name:	string;
	dm:	int;
	topic:	string;
	purpose:	string;
	members:	int;
	msgs:	list of ref Msg;	# newest first, at most KEEP
	seq:	int;
};

Ws: adt {
	name:	string;
	api:	string;
	state:	string;		# connecting, connected, disconnected
	why:	string;
	team:	string;
	userid:	string;
	user:	string;
	socket:	string;		# up, down, none
	users:	list of (string, string);	# id, name
	convs:	array of ref Conv;
	nconv:	int;
	events:	list of ref Msg;
	evseq:	int;
	gen:	int;		# which connection: a result for an older one is dropped
	sockpid:	int;
};

# a read waiting for a message, or for the Web API
Wait: adt {
	m:	ref Tmsg.Read;
	path:	big;
	flushed:	int;
};

# a write to post, waiting for the Web API
Posting: adt {
	m:	ref Tmsg.Write;
	flushed:	int;
};

# what a reader of feed or event has had
Pos: adt {
	fid:	int;
	path:	big;
	seq:	int;
	rest:	array of byte;	# of lines begun, what a read had no room for
};

# history, fetched for a fid at its first read
Hist: adt {
	fid:	int;
	data:	array of byte;
};

Result: adt {
	pick {
	Connected =>
		ws:	string;
		gen:	int;
		err:	string;
		team, userid, user:	string;
		users:	list of (string, string);
		convs:	list of ref Conv;
	Socket =>
		ws:	string;
		gen:	int;
		state:	string;
		pid:	int;
	Event =>
		ws:	string;
		gen:	int;
		chanid, ts, userid, text:	string;
	History =>
		w:	ref Wait;
		data:	string;
		err:	string;
	Posted =>
		p:	ref Posting;
		err:	string;
	}
};

stderr: ref Sys->FD;
srv: ref Styxserver;
user: string;
wss := array[MAXWS] of ref Ws;
waits: list of ref Wait;
postings: list of ref Posting;
poss: list of ref Pos;
hists: list of ref Hist;
results: chan of ref Result;
lk: chan of int;
vers := 0;
defapi := DEFAPI;

usage()
{
	sys->fprint(stderr, "usage: slack9p [-D] [-m mountpoint] [-a apiurl]\n");
	raise "fail:usage";
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	stderr = sys->fildes(2);
	bufio = load Bufio Bufio->PATH;
	str = load String String->PATH;
	json = load JSON JSON->PATH;
	webclient = load Webclient Webclient->PATH;
	websocket = load Websocket Websocket->PATH;
	factotum = load Factotum Factotum->PATH;
	styxservers = load Styxservers Styxservers->PATH;
	if(bufio == nil || str == nil || json == nil || webclient == nil ||
	   websocket == nil || factotum == nil || styxservers == nil)
		fatal(sys->sprint("cannot load a module: %r"));
	json->init(bufio);
	factotum->init();
	styx = load Styx Styx->PATH;
	if(styx == nil)
		fatal(sys->sprint("cannot load %s: %r", Styx->PATH));
	styx->init();
	styxservers->init(styx);

	arg := load Arg Arg->PATH;
	arg->init(args);
	mountpt := "/mnt/slack";
	while((o := arg->opt()) != 0)
		case o {
		'D' =>	styxservers->traceset(1);
		'm' =>	mountpt = arg->earg();
		'a' =>	defapi = arg->earg();
		* =>	usage();
		}
	if(arg->argv() != nil)
		usage();

	user = readfile("/dev/user");
	if(user == nil)
		user = "inferno";
	lk = chan[1] of int;
	results = chan of ref Result;

	sys->pctl(Sys->FORKFD, nil);
	fds := array[2] of ref Sys->FD;
	if(sys->pipe(fds) < 0)
		fatal(sys->sprint("pipe: %r"));
	navops := chan of ref Navop;
	spawn navigator(navops);
	tchan: chan of ref Tmsg;
	(tchan, srv) = Styxserver.new(fds[0], Navigator.new(navops), big Qroot);
	srv.replychan = chan of ref Rmsg;
	spawn replier(srv.replychan);
	fds[0] = nil;
	# the serve loop loads Slack's HTTP and WebSocket clients, in a
	# name space of its own (legacynet), and says whether it could
	errc := chan of string;
	spawn serveloop(tchan, errc);
	if((e := <-errc) != nil)
		fatal(e);
	if(sys->mount(fds[1], nil, mountpt, Sys->MREPL, nil) < 0)
		fatal(sys->sprint("mount %s: %r", mountpt));
}

replier(c: chan of ref Rmsg)
{
	while((m := <-c) != nil)
		srv.replydirect(m);
}

lock()	{ lk <-= 1; }
unlock()	{ <-lk; }

#
# Paths
#

mkpath(t, w, c: int): big
{
	return big t | (big w << 8) | (big (c+1) << 16);
}
QTYPE(p: big): int	{ return int (p & big 16rFF); }
QWS(p: big): int	{ return int ((p >> 8) & big 16rFF); }
QCONV(p: big): int	{ return int ((p >> 16) & big 16rFFFF) - 1; }

getws(i: int): ref Ws
{
	if(i < 0 || i >= MAXWS)
		return nil;
	return wss[i];
}

getconv(p: big): (ref Ws, ref Conv)
{
	w := getws(QWS(p));
	if(w == nil)
		return (nil, nil);
	c := QCONV(p);
	if(c < 0 || c >= w.nconv)
		return (w, nil);
	return (w, w.convs[c]);
}

#
# The navigator: names and stats, the state read under the lock
#

navigator(navops: chan of ref Navop)
{
	while((m := <-navops) != nil) {
		lock();
		pick n := m {
		Stat =>
			n.reply <-= dirgen(n.path);
		Walk =>
			n.reply <-= walk1(n.path, n.name);
		Readdir =>
			i := 0;
			count := n.count;
			for(l := children(n.path); l != nil && count > 0; l = tl l) {
				(d, nil) := dirgen(hd l);
				if(d == nil)
					continue;
				if(i++ >= n.offset) {
					n.reply <-= (d, nil);
					count--;
				}
			}
			n.reply <-= (nil, nil);
		}
		unlock();
	}
}

children(p: big): list of big
{
	l: list of big;
	w := getws(QWS(p));
	case QTYPE(p) {
	Qroot =>
		for(i := MAXWS-1; i >= 0; i--)
			if(wss[i] != nil)
				l = mkpath(Qws, i, -1) :: l;
		l = mkpath(Qctl, 0, -1) :: l;
	Qws =>
		l = mkpath(Qevent, QWS(p), -1) :: mkpath(Qchans, QWS(p), -1) ::
			mkpath(Qdms, QWS(p), -1) :: nil;
	Qchans or Qdms =>
		if(w != nil)
			for(i := w.nconv-1; i >= 0; i--)
				if(w.convs[i].dm == (QTYPE(p) == Qdms))
					l = mkpath(Qconv, QWS(p), i) :: l;
	Qconv =>
		for(t := Qpost; t >= Qinfo; t--)
			l = mkpath(t, QWS(p), QCONV(p)) :: l;
	}
	return l;
}

walk1(p: big, name: string): (ref Sys->Dir, string)
{
	if(name == "..") {
		case QTYPE(p) {
		Qws =>	return dirgen(mkpath(Qroot, 0, -1));
		Qchans or Qdms or Qevent =>	return dirgen(mkpath(Qws, QWS(p), -1));
		Qconv =>
			(nil, c) := getconv(p);
			if(c != nil && c.dm)
				return dirgen(mkpath(Qdms, QWS(p), -1));
			return dirgen(mkpath(Qchans, QWS(p), -1));
		}
		return dirgen(p);
	}
	for(l := children(p); l != nil; l = tl l) {
		(d, nil) := dirgen(hd l);
		if(d != nil && d.name == name)
			return (d, nil);
	}
	return (nil, "file does not exist");
}

dirgen(p: big): (ref Sys->Dir, string)
{
	t := QTYPE(p);
	w := getws(QWS(p));
	name: string;
	perm := 8r444;
	case t {
	Qroot =>	return (mkdir(p, "/", 8r555|Sys->DMDIR), nil);
	Qctl =>	return (mkdir(p, "ctl", 8r666), nil);
	Qws =>
		if(w == nil)
			return (nil, "file does not exist");
		return (mkdir(p, w.name, 8r555|Sys->DMDIR), nil);
	}
	if(w == nil)
		return (nil, "file does not exist");
	case t {
	Qevent =>	name = "event";
	Qchans =>	return (mkdir(p, "channels", 8r555|Sys->DMDIR), nil);
	Qdms =>	return (mkdir(p, "dm", 8r555|Sys->DMDIR), nil);
	* =>
		(nil, c) := getconv(p);
		if(c == nil)
			return (nil, "file does not exist");
		case t {
		Qconv =>	return (mkdir(p, c.name, 8r555|Sys->DMDIR), nil);
		Qinfo =>	name = "info";
		Qhistory =>	name = "history";
		Qfeed =>	name = "feed";
		Qpost =>	name = "post"; perm = 8r222;
		* =>	return (nil, "file does not exist");
		}
	}
	return (mkdir(p, name, perm), nil);
}

mkdir(p: big, name: string, perm: int): ref Sys->Dir
{
	d := ref sys->zerodir;
	d.name = name;
	d.uid = d.gid = d.muid = user;
	d.qid.path = p;
	d.qid.vers = vers;
	if(perm & Sys->DMDIR)
		d.qid.qtype = Sys->QTDIR;
	d.mode = perm;
	return d;
}

#
# The serve loop: 9P, and what the Web API and the sockets bring
#

serveloop(tchan: chan of ref Tmsg, errc: chan of string)
{
	if((e := legacynet()) != nil) {
		errc <-= e;
		return;
	}
	errc <-= nil;
	for(;;) alt {
	m := <-tchan =>
		if(m == nil || tagof m == tagof Tmsg.Readerror) {
			for(i := 0; i < MAXWS; i++)
				if(wss[i] != nil)
					stopsock(wss[i]);
			return;
		}
		{
			serve(m);
		} exception e {
		"*" =>
			sys->fprint(stderr, "slack9p: %s\n", e);
			srv.reply(ref Rmsg.Error(m.tag, "slack9p: " + e));
		}
	r := <-results =>
		lock();
		result(r);
		unlock();
	}
}

serve(m: ref Tmsg)
{
	pick gm := m {
	Open =>
		c := srv.getfid(gm.fid);
		if(c == nil) {
			srv.open(gm);
			return;
		}
		t := QTYPE(c.path);
		if(t == Qfeed || t == Qevent) {
			# a reader has what comes after its open
			lock();
			poss = ref Pos(gm.fid, c.path, lastseq(c.path), nil) :: poss;
			unlock();
		}
		srv.open(gm);
	Read =>
		(c, err) := srv.canread(gm);
		if(c == nil) {
			srv.reply(ref Rmsg.Error(gm.tag, err));
			return;
		}
		if(c.qtype & Sys->QTDIR) {
			srv.read(gm);
			return;
		}
		lock();
		read(gm, c.path);
		unlock();
	Write =>
		(c, err) := srv.canwrite(gm);
		if(c == nil) {
			srv.reply(ref Rmsg.Error(gm.tag, err));
			return;
		}
		lock();
		write(gm, c.path);
		unlock();
	Flush =>
		lock();
		for(l := waits; l != nil; l = tl l)
			if((hd l).m.tag == gm.oldtag)
				(hd l).flushed = 1;
		waits = dropflushed(waits);
		for(pl := postings; pl != nil; pl = tl pl)
			if((hd pl).m.tag == gm.oldtag)
				(hd pl).flushed = 1;
		unlock();
		srv.default(gm);
	Clunk =>
		lock();
		forget(gm.fid);
		unlock();
		srv.clunk(gm);
	Remove =>
		srv.reply(ref Rmsg.Error(gm.tag, "permission denied"));
	* =>
		srv.default(gm);
	}
}

dropflushed(l: list of ref Wait): list of ref Wait
{
	r: list of ref Wait;
	for(; l != nil; l = tl l)
		if(!(hd l).flushed || QTYPE((hd l).path) == Qhistory)	# a history's fetch comes back and finds it flushed
			r = hd l :: r;
	return r;
}

forget(fid: int)
{
	np: list of ref Pos;
	for(; poss != nil; poss = tl poss)
		if((hd poss).fid != fid)
			np = hd poss :: np;
	poss = np;
	nh: list of ref Hist;
	for(; hists != nil; hists = tl hists)
		if((hd hists).fid != fid)
			nh = hd hists :: nh;
	hists = nh;
}

read(m: ref Tmsg.Read, p: big)
{
	w := getws(QWS(p));
	case QTYPE(p) {
	Qctl =>
		s := "";
		for(i := 0; i < MAXWS; i++)
			if((x := wss[i]) != nil)
				s += status(x) + "\n";
		srv.reply(styxservers->readbytes(m, array of byte s));
		return;
	}
	if(w == nil) {
		srv.reply(ref Rmsg.Error(m.tag, "file does not exist"));
		return;
	}
	(nil, c) := getconv(p);
	case QTYPE(p) {
	Qinfo =>
		if(c == nil) {
			srv.reply(ref Rmsg.Error(m.tag, "file does not exist"));
			return;
		}
		s := "id " + c.id + "\nname " + c.name + "\n";
		if(c.topic != nil)
			s += "topic " + oneline(c.topic) + "\n";
		if(c.purpose != nil)
			s += "purpose " + oneline(c.purpose) + "\n";
		if(c.members > 0)
			s += "members " + string c.members + "\n";
		srv.reply(styxservers->readbytes(m, array of byte s));
	Qhistory =>
		if(c == nil) {
			srv.reply(ref Rmsg.Error(m.tag, "file does not exist"));
			return;
		}
		for(h := hists; h != nil; h = tl h)
			if((hd h).fid == m.fid) {
				srv.reply(styxservers->readbytes(m, (hd h).data));
				return;
			}
		if(w.state != "connected") {
			srv.reply(ref Rmsg.Error(m.tag, w.name + ": not connected"));
			return;
		}
		wt := ref Wait(m, p, 0);
		waits = wt :: waits;
		spawn history(w, c.id, wt);
	Qfeed or Qevent =>
		if(!deliver(m, p))
			waits = ref Wait(m, p, 0) :: waits;
	* =>
		srv.reply(ref Rmsg.Error(m.tag, "permission denied"));
	}
}

write(m: ref Tmsg.Write, p: big)
{
	case QTYPE(p) {
	Qctl =>
		err := ctl(string m.data);
		if(err != nil)
			srv.reply(ref Rmsg.Error(m.tag, err));
		else
			srv.reply(ref Rmsg.Write(m.tag, len m.data));
	Qpost =>
		(w, c) := getconv(p);
		if(c == nil) {
			srv.reply(ref Rmsg.Error(m.tag, "file does not exist"));
			return;
		}
		if(w.state != "connected") {
			srv.reply(ref Rmsg.Error(m.tag, w.name + ": not connected"));
			return;
		}
		text := string m.data;
		while(len text > 0 && text[len text-1] == '\n')
			text = text[0:len text-1];
		if(text == "") {
			srv.reply(ref Rmsg.Error(m.tag, "empty message"));
			return;
		}
		po := ref Posting(m, 0);
		postings = po :: postings;
		spawn post(w, c.id, text, po);
	* =>
		srv.reply(ref Rmsg.Error(m.tag, "permission denied"));
	}
}

status(w: ref Ws): string
{
	s := w.name + " " + w.state;
	if(w.why != nil)
		s += " (" + oneline(w.why) + ")";
	if(w.team != nil)
		s += " team=" + quote(w.team);
	if(w.user != nil)
		s += " user=" + w.user;
	s += " socket=" + w.socket;
	s += sys->sprint(" channels=%d", w.nconv);
	return s;
}

#
# feed and event: a reader has each message after the last it had
#

lastseq(p: big): int
{
	w := getws(QWS(p));
	if(w == nil)
		return 0;
	if(QTYPE(p) == Qevent)
		return w.evseq;
	(nil, c) := getconv(p);
	if(c == nil)
		return 0;
	return c.seq;
}

deliver(m: ref Tmsg.Read, p: big): int
{
	pos: ref Pos;
	for(l := poss; l != nil; l = tl l)
		if((hd l).fid == m.fid)
			pos = hd l;
	if(pos == nil)
		return 0;
	if(pos.rest != nil) {
		sendrest(m, pos);
		return 1;
	}
	w := getws(QWS(p));
	if(w == nil) {
		srv.reply(ref Rmsg.Error(m.tag, "workspace gone"));
		return 1;
	}
	msgs: list of ref Msg;
	if(QTYPE(p) == Qevent)
		msgs = w.events;
	else {
		(nil, c) := getconv(p);
		if(c == nil) {
			srv.reply(ref Rmsg.Error(m.tag, "file does not exist"));
			return 1;
		}
		msgs = c.msgs;
	}
	# the oldest message after pos, and as many after it as fit
	pend: list of ref Msg;
	for(; msgs != nil && (hd msgs).seq > pos.seq; msgs = tl msgs)
		pend = hd msgs :: pend;
	if(pend == nil)
		return 0;
	s := "";
	n := 0;
	for(; pend != nil; pend = tl pend) {
		x := hd pend;
		nb := len array of byte x.line;
		if(s != "" && n + nb > m.count)
			break;
		s += x.line;
		n += nb;
		pos.seq = x.seq;
	}
	# a line longer than the read is given in pieces, the rest kept
	pos.rest = array of byte s;
	sendrest(m, pos);
	return 1;
}

# As much of pos.rest as the read takes, cut between runes.
sendrest(m: ref Tmsg.Read, pos: ref Pos)
{
	b := pos.rest;
	n := m.count;
	if(n <= 0) {
		srv.reply(ref Rmsg.Read(m.tag, array[0] of byte));
		return;
	}
	if(len b <= n) {
		pos.rest = nil;
		srv.reply(ref Rmsg.Read(m.tag, b));
		return;
	}
	while(n > 0 && (int b[n] & 16rC0) == 16r80)
		n--;
	if(n == 0)
		n = m.count;	# a read shorter than a rune
	pos.rest = b[n:];
	srv.reply(ref Rmsg.Read(m.tag, b[0:n]));
}

wake(p: big)
{
	nw: list of ref Wait;
	for(l := waits; l != nil; l = tl l) {
		x := hd l;
		t := QTYPE(x.path);
		if((t == Qfeed && x.path == p || t == Qevent && QWS(x.path) == QWS(p)) && deliver(x.m, x.path))
			continue;
		nw = x :: nw;
	}
	waits = nw;
}

#
# ctl
#

ctl(s: string): string
{
	(nil, f) := sys->tokenize(s, " \t\r\n");
	if(f == nil)
		return "empty command";
	verb := hd f;
	f = tl f;
	case verb {
	"connect" =>
		if(f == nil)
			return "usage: connect workspace [api=url]";
		name := hd f;
		if(!goodname(name))
			return "not a workspace name: " + name;
		api := defapi;
		for(f = tl f; f != nil; f = tl f) {
			if(len hd f > 4 && (hd f)[0:4] == "api=")
				api = (hd f)[4:];
			else
				return "unknown: " + hd f;
		}
		free := -1;
		for(i := 0; i < MAXWS; i++) {
			if(wss[i] != nil && wss[i].name == name)
				return name + " is connected: disconnect it first";
			if(wss[i] == nil && free < 0)
				free = i;
		}
		if(free < 0)
			return "too many workspaces";
		w := ref Ws;
		w.name = name;
		w.api = api;
		w.state = "connecting";
		w.socket = "none";
		w.convs = array[16] of ref Conv;
		w.gen = vers + 1;
		wss[free] = w;
		vers++;
		spawn connect(w.name, w.api, w.gen);
		return nil;
	"disconnect" =>
		if(f == nil)
			return "usage: disconnect workspace";
		for(i := 0; i < MAXWS; i++)
			if(wss[i] != nil && wss[i].name == hd f) {
				stopsock(wss[i]);
				wss[i] = nil;
				vers++;
				# readers waiting on it are told
				nw: list of ref Wait;
				for(l := waits; l != nil; l = tl l)
					if(QWS((hd l).path) == i) {
						# once: a history on its way was answered again
						# when it came, and the tag was another read's
						if(!(hd l).flushed)
							srv.reply(ref Rmsg.Error((hd l).m.tag, hd f + ": disconnected"));
						(hd l).flushed = 1;
					} else
						nw = hd l :: nw;
				waits = nw;
				return nil;
			}
		return "no workspace " + hd f;
	}
	return "unknown command: " + verb;
}

# A conversation id as it is taken from Slack: a name, and short.
goodid(s: string): int
{
	if(len s > MAXID || !goodname(s))
		return 0;
	for(i := 0; i < len s; i++)
		if(s[i] == ' ' || s[i] >= 16r7f)
			return 0;
	return 1;
}

saidbad := 0;
saidfull := 0;

goodname(s: string): int
{
	if(s == "" || s == "." || s == ".." || s == "ctl")
		return 0;
	for(i := 0; i < len s; i++)
		if(s[i] == '/' || s[i] < ' ')
			return 0;
	return 1;
}

stopsock(w: ref Ws)
{
	w.gen = -1;
	if(w.sockpid > 0) {
		fd := sys->open(sys->sprint("/prog/%d/ctl", w.sockpid), Sys->OWRITE);
		if(fd != nil)
			sys->fprint(fd, "killgrp");
		w.sockpid = 0;
	}
}

findws(name: string, gen: int): (int, ref Ws)
{
	for(i := 0; i < MAXWS; i++)
		if(wss[i] != nil && wss[i].name == name && wss[i].gen == gen)
			return (i, wss[i]);
	return (-1, nil);
}

#
# Results, applied by the serve loop
#

result(r: ref Result)
{
	pick x := r {
	Connected =>
		(nil, w) := findws(x.ws, x.gen);
		if(w == nil)
			return;
		if(x.err != nil) {
			w.state = "disconnected";
			w.why = x.err;
			return;
		}
		w.state = "connected";
		w.why = nil;
		w.team = x.team;
		w.userid = x.userid;
		w.user = x.user;
		w.users = x.users;
		for(l := x.convs; l != nil; l = tl l)
			addconv(w, hd l);
		vers++;
		if(havekey("slack-socket", w.name)) {
			w.socket = "connecting";
			spawn socket(w.name, w.api, w.gen);
		}
	Socket =>
		(nil, w) := findws(x.ws, x.gen);
		if(w == nil) {
			if(x.pid > 0)
				killgrp(x.pid);
			return;
		}
		w.socket = x.state;
		if(x.pid > 0)
			w.sockpid = x.pid;
	Event =>
		(wi, w) := findws(x.ws, x.gen);
		if(w == nil)
			return;
		c: ref Conv;
		ci := -1;
		for(i := 0; i < w.nconv; i++)
			if(w.convs[i].id == x.chanid) {
				c = w.convs[i];
				ci = i;
			}
		if(c == nil) {
			# a conversation made since the connection: named by its id,
			# which is a file's name
			if(!goodid(x.chanid)) {
				if(!saidbad++)
					sys->fprint(stderr, "slack9p: %s: a message for a conversation whose id is no name: ignored, with any like it\n", w.name);
				return;
			}
			c = ref Conv(x.chanid, x.chanid, x.chanid[0] == 'D', nil, nil, 0, nil, 0);
			ci = addconv(w, c);
			if(ci < 0)
				return;
			vers++;
		}
		line := x.ts + " " + username(w, x.userid) + " " + fold(slacktext(w, x.text)) + "\n";
		c.seq++;
		c.msgs = keep(ref Msg(c.seq, line) :: c.msgs);
		where := "#" + c.name;
		if(c.dm)
			where = "@" + c.name;
		w.evseq++;
		w.events = keep(ref Msg(w.evseq, where + " " + line) :: w.events);
		wake(mkpath(Qfeed, wi, ci));
	History =>
		w := x.w;
		dropwait(w);
		if(w.flushed)
			return;
		if(x.err != nil) {
			srv.reply(ref Rmsg.Error(w.m.tag, x.err));
			return;
		}
		b := array of byte x.data;
		hists = ref Hist(w.m.fid, b) :: hists;
		srv.reply(styxservers->readbytes(w.m, b));
	Posted =>
		np: list of ref Posting;
		for(; postings != nil; postings = tl postings)
			if(hd postings != x.p)
				np = hd postings :: np;
		postings = np;
		if(x.p.flushed)
			return;
		if(x.err != nil)
			srv.reply(ref Rmsg.Error(x.p.m.tag, x.err));
		else
			srv.reply(ref Rmsg.Write(x.p.m.tag, len x.p.m.data));
	}
}

dropwait(w: ref Wait)
{
	nw: list of ref Wait;
	for(l := waits; l != nil; l = tl l)
		if(hd l != w)
			nw = hd l :: nw;
	waits = nw;
}

addconv(w: ref Ws, c: ref Conv): int
{
	for(i := 0; i < w.nconv; i++)
		if(w.convs[i].id == c.id)
			return i;
	if(w.nconv >= MAXCONV) {
		if(!saidfull++)
			sys->fprint(stderr, "slack9p: %s: more than %d conversations: the rest, and their messages, are ignored\n", w.name, MAXCONV);
		return -1;
	}
	if(w.nconv == len w.convs) {
		a := array[2 * len w.convs] of ref Conv;
		a[0:] = w.convs;
		w.convs = a;
	}
	# a name taken by another conversation keeps its id beside it
	for(i = 0; i < w.nconv; i++)
		if(w.convs[i].name == c.name && w.convs[i].dm == c.dm)
			c.name += "." + c.id;
	w.convs[w.nconv] = c;
	return w.nconv++;
}

keep(l: list of ref Msg): list of ref Msg
{
	r: list of ref Msg;
	n := 0;
	for(; l != nil && n < KEEP; l = tl l) {
		r = hd l :: r;
		n++;
	}
	o: list of ref Msg;
	for(; r != nil; r = tl r)
		o = hd r :: o;
	return o;
}

username(w: ref Ws, id: string): string
{
	for(l := w.users; l != nil; l = tl l) {
		(uid, n) := hd l;
		if(uid == id)
			return n;
	}
	if(id == nil)
		return "?";
	return id;
}

#
# The Web API, called from processes of their own
#

token(service, ws: string): (string, string)
{
	proto := "pass";
	if(havekey(service, ws) == 2)
		proto = "oauth";
	else if(!havekey(service, ws))
		return (nil, sys->sprint("no key in factotum for service=%s dom=%s", service, ws));
	(nil, t) := factotum->getuserpasswd("proto=" + proto + " service=" + service + " dom=" + ws);
	if(t == nil)
		return (nil, sys->sprint("factotum gave no token for service=%s dom=%s", service, ws));
	return (t, nil);
}

# Whether factotum lists a key (2: an oauth one), read from its ctl,
# which lists no secret: asking for a key it has not got would have it
# ask the user
havekey(service, ws: string): int
{
	text := readfile("/mnt/factotum/ctl");
	(nil, lines) := sys->tokenize(text, "\n");
	found := 0;
	for(; lines != nil; lines = tl lines) {
		(nil, at) := sys->tokenize(hd lines, " ");
		p, s, d: string;
		for(; at != nil; at = tl at) {
			(n, v) := str->splitl(hd at, "=");
			if(v != nil)
				v = unq(v[1:]);
			case n {
			"proto" =>	p = v;
			"service" =>	s = v;
			"dom" =>	d = v;
			}
		}
		if(s == service && d == ws) {
			if(p == "oauth")
				return 2;
			if(p == "pass")
				found = 1;
		}
	}
	return found;
}

call(api, method, tok: string, args: list of (string, string)): (ref JValue, string)
{
	body := "";
	for(; args != nil; args = tl args) {
		(n, v) := hd args;
		if(body != "")
			body += "&";
		body += pct(n) + "=" + pct(v);
	}
	hdrs := Header("Authorization", "Bearer " + tok) ::
		Header("Content-Type", "application/x-www-form-urlencoded; charset=utf-8") :: nil;
	(r, err) := webclient->request("POST", api + "/" + method, hdrs, array of byte body);
	if(r == nil)
		return (nil, method + ": " + err);
	if(r.statuscode == 429)
		return (nil, method + ": rate limited, retry after " + r.hdrval("Retry-After") + "s");
	(jv, jerr) := json->readjson(bufio->aopen(r.body));
	if(jv == nil || !jv.isobject())
		return (nil, sys->sprint("%s: %d %s %s", method, r.statuscode, r.status, jerr));
	if(!istrue(jv.get("ok"))) {
		e := jstr(jv, "error");
		if(e == nil)
			e = "not ok";
		return (nil, method + ": " + e);
	}
	return (jv, nil);
}

connect(ws, api: string, gen: int)
{
	(tok, terr) := token("slack", ws);
	if(tok == nil) {
		results <-= ref Result.Connected(ws, gen, terr, nil, nil, nil, nil, nil);
		return;
	}
	(a, err) := call(api, "auth.test", tok, nil);
	if(a == nil) {
		results <-= ref Result.Connected(ws, gen, err, nil, nil, nil, nil, nil);
		return;
	}
	users: list of (string, string);
	cursor := "";
	do {
		args := ("limit", "200") :: nil;
		if(cursor != "")
			args = ("cursor", cursor) :: args;
		(u, uerr) := call(api, "users.list", tok, args);
		if(u == nil) {
			results <-= ref Result.Connected(ws, gen, uerr, nil, nil, nil, nil, nil);
			return;
		}
		for(m := jarr(u.get("members")); m != nil; m = tl m)
			users = (jstr(hd m, "id"), jstr(hd m, "name")) :: users;
		cursor = nextcursor(u);
	} while(cursor != "");
	convs: list of ref Conv;
	cursor = "";
	do {
		args := ("types", "public_channel,private_channel,im,mpim") ::
			("exclude_archived", "true") :: ("limit", "200") :: nil;
		if(cursor != "")
			args = ("cursor", cursor) :: args;
		(cl, cerr) := call(api, "users.conversations", tok, args);
		if(cl == nil) {
			results <-= ref Result.Connected(ws, gen, cerr, nil, nil, nil, nil, nil);
			return;
		}
		for(m := jarr(cl.get("channels")); m != nil; m = tl m) {
			ch := hd m;
			c := ref Conv;
			c.id = jstr(ch, "id");
			if(!goodid(c.id))
				continue;
			c.name = jstr(ch, "name");
			if(istrue(ch.get("is_im"))) {
				c.dm = 1;
				uid := jstr(ch, "user");
				c.name = uid;
				for(ul := users; ul != nil; ul = tl ul) {
					(i, n) := hd ul;
					if(i == uid)
						c.name = n;
				}
			}
			if(c.name == nil || !goodname(c.name))
				c.name = c.id;
			if((t := ch.get("topic")) != nil)
				c.topic = jstr(t, "value");
			if((p := ch.get("purpose")) != nil)
				c.purpose = jstr(p, "value");
			c.members = jint(ch, "num_members");
			convs = c :: convs;
		}
		cursor = nextcursor(cl);
	} while(cursor != "");
	rc: list of ref Conv;
	for(; convs != nil; convs = tl convs)
		rc = hd convs :: rc;
	results <-= ref Result.Connected(ws, gen, nil, jstr(a, "team"), jstr(a, "user_id"), jstr(a, "user"), users, rc);
}

nextcursor(jv: ref JValue): string
{
	if((m := jv.get("response_metadata")) != nil)
		return jstr(m, "next_cursor");
	return "";
}

history(w: ref Ws, chanid: string, wt: ref Wait)
{
	(tok, terr) := token("slack", w.name);
	if(tok == nil) {
		results <-= ref Result.History(wt, nil, terr);
		return;
	}
	(h, err) := call(w.api, "conversations.history", tok, ("channel", chanid) :: ("limit", "100") :: nil);
	if(h == nil) {
		results <-= ref Result.History(wt, nil, err);
		return;
	}
	lines: list of string;		# the API gives the newest first
	lock();
	for(m := jarr(h.get("messages")); m != nil; m = tl m)
		lines = jstr(hd m, "ts") + " " + username(w, jstr(hd m, "user")) + " " +
			fold(slacktext(w, jstr(hd m, "text"))) + "\n" :: lines;
	unlock();
	s := "";
	for(; lines != nil; lines = tl lines)
		s += hd lines;
	results <-= ref Result.History(wt, s, nil);
}

post(w: ref Ws, chanid, text: string, p: ref Posting)
{
	(tok, terr) := token("slack", w.name);
	if(tok == nil) {
		results <-= ref Result.Posted(p, terr);
		return;
	}
	(nil, err) := call(w.api, "chat.postMessage", tok, ("channel", chanid) :: ("text", escape(text)) :: nil);
	results <-= ref Result.Posted(p, err);
}

#
# Socket Mode: the events, from a process of its own, reconnected when
# Slack asks or the connection fails
#

socket(ws, api: string, gen: int)
{
	sys->pctl(Sys->NEWPGRP, nil);
	pid := sys->pctl(0, nil);
	results <-= ref Result.Socket(ws, gen, "connecting", pid);
	backoff := 1;
	for(;;) {
		err := socket1(ws, api, gen);
		results <-= ref Result.Socket(ws, gen, "down", 0);
		if(err != nil)
			sys->fprint(stderr, "slack9p: %s: socket: %s\n", ws, err);
		sys->sleep(backoff * 1000);
		if(backoff < 60)
			backoff *= 2;
		if(err == nil)
			backoff = 1;
	}
}

haspfx(s, pfx: string): int
{
	return len s >= len pfx && s[0:len pfx] == pfx;
}

# An API URL that is plain HTTP to this machine (a test's).
plainlocal(api: string): int
{
	if(!haspfx(api, "http://"))
		return 0;
	h := api[len "http://":];
	for(i := 0; i < len h; i++)
		if(h[i] == '/' || h[i] == '?' || h[i] == '#')
			break;
	h = h[0:i];
	if(haspfx(h, "[::1]"))
		h = h[len "[::1]":];
	else if(haspfx(h, "127.0.0.1"))
		h = h[len "127.0.0.1":];
	else if(haspfx(h, "localhost"))
		h = h[len "localhost":];
	else
		return 0;
	if(h == "")
		return 1;
	if(h[0] != ':')
		return 0;
	for(i = 1; i < len h; i++)
		if(h[i] < '0' || h[i] > '9')
			return 0;
	return 1;
}

socket1(ws, api: string, gen: int): string
{
	(tok, terr) := token("slack-socket", ws);
	if(tok == nil)
		return terr;
	(o, err) := call(api, "apps.connections.open", tok, nil);
	if(o == nil)
		return err;
	url := jstr(o, "url");
	if(url == nil)
		return "apps.connections.open: no url";
	# Socket Mode carries every message: in clear only where the API
	# itself was asked in clear, on this machine
	if(!haspfx(url, "wss://") && !(haspfx(url, "ws://") && plainlocal(api)))
		return "apps.connections.open: its url is not wss://: not dialled";
	(c, derr) := websocket->dial(url, nil);
	if(c == nil)
		return "dial: " + derr;
	pidc := chan of int;
	msgs := chan of (ref Websocket->Msg, string);
	spawn sockreader(c, msgs, pidc);
	rpid := <-pidc;
	tick := chan of int;
	spawn ticker(tick, pidc);
	tpid := <-pidc;
	err = socket2(ws, gen, c, msgs, tick);
	kill(rpid);
	kill(tpid);
	return err;
}

sockreader(c: ref Conn, msgs: chan of (ref Websocket->Msg, string), pidc: chan of int)
{
	pidc <-= sys->pctl(0, nil);
	do {
		(m, err) := c.read();
		msgs <-= (m, err);
		if(m == nil)
			return;
	} while(1);
}

ticker(c, pidc: chan of int)
{
	pidc <-= sys->pctl(0, nil);
	for(;;) {
		sys->sleep(Quiet);
		c <-= 1;
	}
}

# A connection whose network has gone is not closed: it only says no
# more, and Socket Mode was "up", with no message, for good.  One that
# has been quiet is pinged, and given up if it is still quiet Quiet later.
Quiet: con 15000;

socket2(ws: string, gen: int, c: ref Conn, msgs: chan of (ref Websocket->Msg, string), tick: chan of int): string
{
	heard := c.heard;
	pinged := 0;
	for(;;) {
		m: ref Websocket->Msg;
		rerr: string;
		alt {
		(m, rerr) = <-msgs =>
			;
		<-tick =>
			if(c.heard != heard) {
				heard = c.heard;
				pinged = 0;
			} else if(pinged)
				return "no answer: connecting again";
			else {
				if((perr := c.ping(nil)) != nil)
					return "ping: " + perr;
				pinged = 1;
			}
			continue;
		}
		if(m == nil)
			return rerr;
		if(m.op != Websocket->Otext)
			continue;
		(jv, nil) := json->readjson(bufio->aopen(m.data));
		if(jv == nil || !jv.isobject())
			continue;
		case jstr(jv, "type") {
		"hello" =>
			results <-= ref Result.Socket(ws, gen, "up", 0);
		"disconnect" =>
			c.close(Websocket->Cnormal, "asked");
			return nil;
		"events_api" =>
			# acknowledged at once, or Slack sends it again
			if((id := jstr(jv, "envelope_id")) != nil)
				c.writetext("{\"envelope_id\":\"" + id + "\"}");
			p := jv.get("payload");
			if(p == nil || (e := p.get("event")) == nil)
				continue;
			if(jstr(e, "type") != "message")
				continue;
			case jstr(e, "subtype") {
			"" or "thread_broadcast" or "file_share" or "me_message" =>
				results <-= ref Result.Event(ws, gen, jstr(e, "channel"), jstr(e, "ts"),
					jstr(e, "user"), jstr(e, "text"));
			}
		* =>
			if((id := jstr(jv, "envelope_id")) != nil)
				c.writetext("{\"envelope_id\":\"" + id + "\"}");
		}
	}
}

kill(pid: int)
{
	fd := sys->open(sys->sprint("/prog/%d/ctl", pid), Sys->OWRITE);
	if(fd != nil)
		sys->fprint(fd, "kill");
}

killgrp(pid: int)
{
	fd := sys->open(sys->sprint("/prog/%d/ctl", pid), Sys->OWRITE);
	if(fd != nil)
		sys->fprint(fd, "killgrp");
}

#
# Text
#

# Slack's markup, made plain: <@U1> as @name, <#C1|name> as #name,
# <url|label> as label (url), and its three escapes
slacktext(w: ref Ws, s: string): string
{
	r := "";
	for(i := 0; i < len s; i++) {
		if(s[i] != '<') {
			r[len r] = s[i];
			continue;
		}
		j := i + 1;
		while(j < len s && s[j] != '>')
			j++;
		if(j == len s) {
			r += s[i:];
			break;
		}
		t := s[i+1:j];
		(a, b) := str->splitl(t, "|");
		if(b != nil)
			b = b[1:];
		if(len a > 1 && a[0] == '@')
			r += "@" + username(w, a[1:]);
		else if(len a > 1 && a[0] == '#') {
			if(b == nil)	# as Slack may send it
				b = convname(w, a[1:]);
			r += "#" + b;
		} else if(len a > 1 && a[0] == '!' && b != nil && hascaret(a))
			r += b;		# a group or a date: its label
		else if(len a > 1 && a[0] == '!')
			r += "@" + a[1:];
		else if(b != nil)
			r += b + " (" + a + ")";
		else
			r += a;
		i = j;
	}
	return unescape(r);
}

hascaret(s: string): int
{
	for(i := 0; i < len s; i++)
		if(s[i] == '^')
			return 1;
	return 0;
}

convname(w: ref Ws, id: string): string
{
	for(i := 0; i < w.nconv; i++)
		if(w.convs[i].id == id)
			return w.convs[i].name;
	return id;
}

unescape(s: string): string
{
	r := "";
	for(i := 0; i < len s; i++) {
		if(s[i] == '&') {
			if(i+5 <= len s && s[i:i+5] == "&amp;") { r[len r] = '&'; i += 4; continue; }
			if(i+4 <= len s && s[i:i+4] == "&lt;") { r[len r] = '<'; i += 3; continue; }
			if(i+4 <= len s && s[i:i+4] == "&gt;") { r[len r] = '>'; i += 3; continue; }
		}
		r[len r] = s[i];
	}
	return r;
}

# what is posted: Slack takes &, < and > only as escapes
escape(s: string): string
{
	r := "";
	for(i := 0; i < len s; i++)
		case s[i] {
		'&' =>	r += "&amp;";
		'<' =>	r += "&lt;";
		'>' =>	r += "&gt;";
		* =>	r[len r] = s[i];
		}
	return r;
}

# a message's lines after the first, each begun with a tab
fold(s: string): string
{
	r := "";
	for(i := 0; i < len s; i++) {
		if(s[i] == '\r')
			continue;
		r[len r] = s[i];
		if(s[i] == '\n')
			r[len r] = '\t';
	}
	return r;
}

oneline(s: string): string
{
	r := "";
	for(i := 0; i < len s; i++)
		if(s[i] == '\n' || s[i] == '\r')
			r[len r] = ' ';
		else
			r[len r] = s[i];
	return r;
}

quote(s: string): string
{
	return str->quoted(s :: nil);
}

unq(s: string): string
{
	if(len s >= 2 && s[0] == '\'' && s[len s-1] == '\'')
		return s[1:len s-1];
	return s;
}

pct(s: string): string
{
	b := array of byte s;
	r := "";
	for(i := 0; i < len b; i++) {
		c := int b[i];
		if(c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' ||
		   c == '-' || c == '.' || c == '_' || c == '~')
			r[len r] = c;
		else
			r += sys->sprint("%%%.2X", c);
	}
	return r;
}

jstr(jv: ref JValue, n: string): string
{
	if(jv == nil || !jv.isobject())
		return nil;
	v := jv.get(n);
	if(v == nil)
		return nil;
	pick s := v {
	String =>	return s.s;
	Int =>	return string s.value;
	}
	return nil;
}

jint(jv: ref JValue, n: string): int
{
	v := jv.get(n);
	if(v == nil)
		return 0;
	pick x := v {
	Int =>	return int x.value;
	}
	return 0;
}

istrue(v: ref JValue): int
{
	return v != nil && v.istrue();
}

jarr(v: ref JValue): list of ref JValue
{
	if(v == nil)
		return nil;
	pick a := v {
	Array =>
		l: list of ref JValue;
		for(i := len a.a - 1; i >= 0; i--)
			l = a.a[i] :: l;
		return l;
	}
	return nil;
}

readfile(f: string): string
{
	fd := sys->open(f, Sys->OREAD);
	if(fd == nil)
		return nil;
	s := "";
	buf := array[8192] of byte;
	cut := 0;	# bytes of a character that a read's end cut
	while((n := sys->read(fd, buf[cut:], len buf - cut)) > 0){
		whole := sys->utfbytes(buf, cut + n);
		s += string buf[0:whole];
		buf[0:] = buf[whole:cut + n];
		cut += n - whole;
	}
	return s;
}

fatal(s: string)
{
	sys->fprint(stderr, "slack9p: %s\n", s);
	raise "fail:error";
}

# slack9p is an exception to the core (/lib/sh/core): Slack speaks the
# public web's TLS.  Its serve loop, and the sockets it starts, have
# the legacy pieces (legacy(2)), and the HTTP and WebSocket clients are
# initialised there, as the TLS under them loads its pieces then; the
# caller's name space, where /mnt/slack is mounted, keeps the core.
legacynet(): string
{
	legacy := load Legacy Legacy->PATH;
	if(legacy == nil)
		return sys->sprint("cannot load %s: %r", Legacy->PATH);
	if((e := legacy->bind()) != nil)
		return e;
	if((e = webclient->init()) != nil)
		return "webclient: " + e;
	if((e = websocket->init()) != nil)
		return "websocket: " + e;
	return nil;
}
