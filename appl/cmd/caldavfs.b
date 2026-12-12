implement Caldavfs;

#
# caldavfs - CalDAV calendars as a file tree
#
# Imports the calendar collections of a CalDAV server (RFC 4791) as
# directories of iCalendar files, one file per calendar object, named
# as the server names it.  The schema is the server's: its
# collections, its resource names, its iCalendar bodies.  So the tree
# belongs under /n (docs/NAMESPACE-LAYOUT.md), /n/gcal for Google
# Calendar, and nothing here interprets an event: calendar9p(4), given
# the tree as an account store, does that.
#
#	caldavfs [-D] [-i seconds] [-m mountpt] [name=]url ...
#
# Each url is a calendar collection: for Google,
# https://apidata.googleusercontent.com/caldav/v2/<calendar id>/events
# (the primary calendar's id is the account's address).  Its directory
# is name, or else the url's last path segment, or, where that is
# "events", the one before it, decoded.
#
# Filesystem layout:
#
#   <mountpt>/
#       ctl            (w)  sync: every calendar now; sync <name>: one.
#                           The write returns when it is done, or
#                           fails with the reason.
#       status         (r)  a line per calendar:
#                           <name> url=<url> events=<n> synced=<epoch>
#                           [error=<why the last sync failed>]
#       <name>/        one calendar collection
#           displayname  (r)  the server's name for it
#           <file>.ics   (rw) one calendar object (an event and its
#                           exceptions)
#
# Reading a file gives the object as last fetched; what a listing or
# stat shows comes from the last sync, so neither waits on the network.
# A sync asks for what changed since the one before (RFC 6578
# sync-collection), or lists the collection where the server has
# forgotten that point, and fetches the changed objects in batches
# (calendar-multiget).  Syncs run every -i seconds (120 by default), on
# a write to ctl, and after each change made here.
#
# Changes go to the server, never only here:
#   - A file made in a calendar directory (create, writes, then close)
#     is PUT under its name.  What was written from offset 0 to the end
#     is the object, checked first as iCalendar holding an event.
#   - A file opened for writing and written is PUT in place of the
#     object, If-Match the version this copy is of: an object changed
#     on the server since is not overwritten (the reason says to sync).
#   - Removing a file is a DELETE, If-Match likewise.
# A file written is sent when it is closed or, first, when it is read
# on the same descriptor: that read waits for the server and returns
# "ok <etag>" or fails with the reason (mail9p(4)'s compose).  A close
# cannot say what happened: then the reason is printed.  Each PUT and
# DELETE is a line in the audit log, where the install has one.
#
# Credentials come from factotum(4) at each request: a proto=oauth key
# (service=caldav dom=<host>), as auth/oauth(8) makes with the gcal
# connector, sent as a bearer token; else a proto=pass key with the
# same service and dom, sent as HTTP Basic.  Neither is ever in the
# tree.  Only https URLs are taken.
#
# Agent exposure: none.  The tree holds every event and writes to the
# server without a proposal, so it is the trusted side's, as mail9p's
# full view is: an agent reaches a calendar through calendar9p's
# today, upcoming and draft, and nsconstruct grants nothing under /n
# it was not told to.
#
# The network work runs in one process, a request at a time; the serve
# loop owns every table, and the navigator only reads them, as in
# calendar9p.
#

include "sys.m";
	sys: Sys;
	Qid: import Sys;

include "draw.m";

include "arg.m";

include "styx.m";
	styx: Styx;
	Tmsg, Rmsg: import styx;

include "styxservers.m";
	styxservers: Styxservers;
	Fid, Styxserver, Navigator, Navop: import styxservers;
	Enotfound, Eperm, Ebadarg, Eexists, Enotdir: import styxservers;

include "string.m";
	str: String;

include "daytime.m";
	daytime: Daytime;

include "webclient.m";
	webclient: Webclient;
	Header, Response: import webclient;

include "factotum.m";
	fac: Factotum;

include "encoding.m";
	base64: Encoding;

include "audit.m";
	audit: Audit;

include "ics.m";
	ics: Ics;

include "caldav.m";
	caldav: Caldav;
	Resp: import Caldav;

Caldavfs: module {
	init: fn(nil: ref Draw->Context, args: list of string);
};

# Qid paths: bits 0..7 file type, 8..19 calendar, 32..63 object slot.
Qroot, Qctl, Qstatus, Qcal, Qdispname, Qitem: con iota;

MAXITEM: con 1024*1024;		# an object written here
MAXANSWER: con 64*1024*1024;	# a server's answer
TIMEOUT: con 120*1000;		# a request, start to end
BATCH: con 50;			# objects per calendar-multiget

Item: adt {
	name:    string;	# the file's name: the href's last segment, decoded
	href:    string;	# as the server gave it
	etag:    string;
	data:    array of byte;	# nil: not fetched
	mtime:   int;
	vers:    int;
	pending: int;		# being made here: not listed until the server has it
};

Cal: adt {
	name:    string;
	url:     string;	# the collection, ending in /
	display: string;
	token:   string;	# sync-token of the last sync
	items:   array of ref Item;
	nitems:  int;
	mtime:   int;
	vers:    int;
	synced:  int;
	err:     string;
};

stderr: ref Sys->FD;
user: string;
cals: array of ref Cal;
starttime: int;

# What the network process is given, and gives back.
Snap: adt {
	idx:   int;
	url:   string;
	token: string;
	known: list of (string, string);	# (href, etag) of each object
};

Upsert: adt {
	name, href, etag: string;
	data: array of byte;
};

Syncres: adt {
	idx:     int;
	err:     string;
	full:    int;	# a listing: what it does not name is gone
	token:   string;
	display: string;
	upserts: list of ref Upsert;
	gone:    list of string;	# hrefs
	seen:    list of string;	# hrefs, when full
};

Job: adt {
	id: int;
	pick {
	Sync =>
		snaps: list of ref Snap;
	Put =>
		cal:   int;
		slot:  int;
		url:   string;
		etag:  string;	# nil: a new object
		data:  array of byte;
	Delete =>
		cal:   int;
		slot:  int;
		url:   string;
		etag:  string;
	Get =>
		cal:   int;
		slot:  int;
		url:   string;
	}
};

Result: adt {
	id:     int;
	err:    string;
	syncs:  list of ref Syncres;
	etag:   string;
	data:   array of byte;
	there:  int;	# a PUT's object is at the URL it was sent to
};

# A request answered when a job is done.
Waiter: adt {
	job:     int;
	tag:     int;
	flushed: int;
	pick {
	Write =>
		count: int;
	Read =>
		rd: ref Tmsg.Read;
	Remove =>
		removed: int;	# unused: a variant needs a field
	}
};

# What is written to an object's file, between its open and its close.
Gathering, Sending, Done: con iota;
Wbuf: adt {
	fid:    int;
	cal:    int;
	slot:   int;
	isnew:  int;
	etag:   string;	# the version written over
	parts:  list of array of byte;
	n:      int;
	bad:    string;
	state:  int;
	result: string;
	job:    int;
};

srv: ref Styxserver;
waiters: list of ref Waiter;
wbufs: list of ref Wbuf;
jobq: list of ref Job;		# oldest last
workerbusy := 0;
nextjob := 1;
interval := 120;

usage()
{
	sys->fprint(stderr, "usage: caldavfs [-D] [-i seconds] [-m mountpt] [name=]url ...\n");
	raise "fail:usage";
}

nomod(s: string)
{
	sys->fprint(stderr, "caldavfs: can't load %s: %r\n", s);
	raise "fail:load";
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	sys->pctl(Sys->FORKFD|Sys->NEWPGRP, nil);
	stderr = sys->fildes(2);

	styx = load Styx Styx->PATH;
	if(styx == nil) nomod(Styx->PATH);
	styx->init();
	styxservers = load Styxservers Styxservers->PATH;
	if(styxservers == nil) nomod(Styxservers->PATH);
	styxservers->init(styx);
	str = load String String->PATH;
	if(str == nil) nomod(String->PATH);
	daytime = load Daytime Daytime->PATH;
	if(daytime == nil) nomod(Daytime->PATH);
	webclient = load Webclient Webclient->PATH;
	if(webclient == nil) nomod(Webclient->PATH);
	if((e := webclient->init()) != nil) {
		sys->fprint(stderr, "caldavfs: webclient: %s\n", e);
		raise "fail:webclient";
	}
	fac = load Factotum Factotum->PATH;
	if(fac == nil) nomod(Factotum->PATH);
	fac->init();
	base64 = load Encoding Encoding->BASE64PATH;
	if(base64 == nil) nomod(Encoding->BASE64PATH);
	ics = load Ics Ics->PATH;
	if(ics == nil) nomod(Ics->PATH);
	if((e = ics->init()) != nil) {
		sys->fprint(stderr, "caldavfs: ics: %s\n", e);
		raise "fail:ics";
	}
	caldav = load Caldav Caldav->PATH;
	if(caldav == nil) nomod(Caldav->PATH);
	if((e = caldav->init()) != nil) {
		sys->fprint(stderr, "caldavfs: caldav: %s\n", e);
		raise "fail:caldav";
	}
	# the audit trail, when this install has one: a no-op otherwise
	audit = load Audit Audit->PATH;
	if(audit != nil)
		audit->init();

	arg := load Arg Arg->PATH;
	if(arg == nil) nomod(Arg->PATH);
	arg->init(args);
	mountpt := "/n/caldav";
	while((o := arg->opt()) != 0)
		case o {
		'D' => styxservers->traceset(1);
		'i' =>
			interval = int arg->earg();
			if(interval < 30)
				interval = 30;
		'm' => mountpt = arg->earg();
		*   => usage();
		}
	args = arg->argv();
	arg = nil;
	if(args == nil)
		usage();

	n := 0;
	for(l := args; l != nil; l = tl l)
		n++;
	cals = array[n] of ref Cal;
	n = 0;
	for(; args != nil; args = tl args) {
		(c, err) := newcal(hd args);
		if(err != nil) {
			sys->fprint(stderr, "caldavfs: %s: %s\n", hd args, err);
			raise "fail:usage";
		}
		for(i := 0; i < n; i++)
			if(cals[i].name == c.name) {
				sys->fprint(stderr, "caldavfs: two calendars named %s: name one with name=url\n", c.name);
				raise "fail:usage";
			}
		cals[n++] = c;
	}

	user = rf("/dev/user");
	if(user == nil)
		user = "inferno";
	starttime = daytime->now();

	# The first sync, before the mount: a tree mounted is one that
	# has been read, or says in status why it could not be.
	snaps: list of ref Snap;
	for(i := len cals - 1; i >= 0; i--)
		snaps = snap(i) :: snaps;
	for(rl := dosync(snaps); rl != nil; rl = tl rl) {
		applysync(hd rl);
		if((hd rl).err != nil)
			sys->fprint(stderr, "caldavfs: %s: %s\n", cals[(hd rl).idx].name, (hd rl).err);
	}

	fds := array[2] of ref Sys->FD;
	if(sys->pipe(fds) < 0) {
		sys->fprint(stderr, "caldavfs: can't create pipe: %r\n");
		raise "fail:pipe";
	}
	navops := chan of ref Navop;
	spawn navigator(navops);
	tchan: chan of ref Tmsg;
	(tchan, srv) = Styxserver.new(fds[0], Navigator.new(navops), big Qroot);
	srv.msize = 65536 + Styx->IOHDRSZ;
	fds[0] = nil;

	jobc := chan of ref Job;
	donec := chan of ref Result;
	spawn worker(jobc, donec);
	tickc := chan of int;
	spawn ticker(tickc);
	pidc := chan of int;
	spawn serveloop(tchan, jobc, donec, tickc, pidc);
	<-pidc;

	if(sys->mount(fds[1], nil, mountpt, Sys->MREPL|Sys->MCREATE, nil) < 0) {
		sys->fprint(stderr, "caldavfs: mount %s: %r\n", mountpt);
		raise "fail:mount";
	}
}

# A calendar from "[name=]url".
newcal(a: string): (ref Cal, string)
{
	name: string;
	url := a;
	for(i := 0; i < len a; i++) {
		if(a[i] == '=') {
			name = a[0:i];
			url = a[i+1:];
			break;
		}
		if(a[i] == ':' || a[i] == '/')
			break;
	}
	if(!prefix(url, "https://"))
		return (nil, "not an https URL (credentials go only over TLS)");
	if(caldav->urlhost(url) == nil)
		return (nil, "no host in the URL");
	if(url[len url - 1] != '/')
		url += "/";
	if(name == nil) {
		p := caldav->urlpath(url);
		(nil, sl) := sys->tokenize(p, "/");
		last, prev: string;
		for(; sl != nil; sl = tl sl) {
			prev = last;
			last = hd sl;
		}
		name = last;
		if(last == "events" && prev != nil)
			name = prev;
		name = caldav->unescape(name);
	}
	if(!safename(name) || name == "ctl" || name == "status")
		return (nil, "no usable directory name: give one as name=url");
	return (ref Cal(name, url, nil, nil, array[16] of ref Item, 0, 0, 0, 0, "not synced"), nil);
}

safename(s: string): int
{
	if(s == nil || s[0] == '.' || len s > 255)
		return 0;
	for(i := 0; i < len s; i++)
		if(s[i] == '/' || s[i] < ' ' || s[i] == 16r7f)
			return 0;
	return 1;
}

prefix(s, p: string): int
{
	return len s >= len p && s[0:len p] == p;
}

ticker(c: chan of int)
{
	for(;;) {
		sys->sleep(interval * 1000);
		c <-= 1;
	}
}

#
# Qids.
#

MKPATH(ft, cal, slot: int): big
{
	return big ft | (big (cal & 16rFFF) << 8) | (big slot << 32);
}
FTYPE(p: big): int { return int (p & big 16rFF); }
CAL(p: big): int   { return int ((p >> 8) & big 16rFFF); }
SLOT(p: big): int  { return int ((p >> 32) & big 16rFFFFFFFF); }

getcal(i: int): ref Cal
{
	if(i < 0 || i >= len cals)
		return nil;
	return cals[i];
}

getitem(c: ref Cal, slot: int): ref Item
{
	if(c == nil || slot < 0 || slot >= c.nitems)
		return nil;
	return c.items[slot];
}

finditem(c: ref Cal, name: string): (int, ref Item)
{
	for(i := 0; i < c.nitems; i++)
		if(c.items[i] != nil && c.items[i].name == name)
			return (i, c.items[i]);
	return (-1, nil);
}

finditembyhref(c: ref Cal, href: string): (int, ref Item)
{
	path := caldav->unescape(caldav->urlpath(href));
	for(i := 0; i < c.nitems; i++) {
		it := c.items[i];
		if(it != nil && !it.pending && caldav->unescape(caldav->urlpath(it.href)) == path)
			return (i, it);
	}
	return (-1, nil);
}

newslot(c: ref Cal, it: ref Item): int
{
	if(c.nitems >= len c.items) {
		na := array[len c.items * 2] of ref Item;
		na[0:] = c.items[0:c.nitems];
		c.items = na;
	}
	c.items[c.nitems] = it;
	return c.nitems++;
}

#
# The tree.
#

navigator(navops: chan of ref Navop)
{
	while((m := <-navops) != nil) {
		pick n := m {
		Stat =>
			n.reply <-= dirgen(n.path);
		Walk =>
			ft := FTYPE(n.path);
			ci := CAL(n.path);
			case ft {
			Qroot =>
				case n.name {
				".." =>
					;
				"ctl" =>
					n.path = big Qctl;
				"status" =>
					n.path = big Qstatus;
				* =>
					found := -1;
					for(i := 0; i < len cals; i++)
						if(cals[i].name == n.name)
							found = i;
					if(found < 0) {
						n.reply <-= (nil, Enotfound);
						continue;
					}
					n.path = MKPATH(Qcal, found, 0);
				}
				n.reply <-= dirgen(n.path);
			Qcal =>
				case n.name {
				".." =>
					n.path = big Qroot;
				"displayname" =>
					n.path = MKPATH(Qdispname, ci, 0);
				* =>
					c := getcal(ci);
					if(c == nil) {
						n.reply <-= (nil, Enotfound);
						continue;
					}
					(slot, it) := finditem(c, n.name);
					if(it == nil || it.pending) {
						n.reply <-= (nil, Enotfound);
						continue;
					}
					n.path = MKPATH(Qitem, ci, slot);
				}
				n.reply <-= dirgen(n.path);
			* =>
				if(n.name != "..") {
					n.reply <-= (nil, Enotdir);
					continue;
				}
				case ft {
				Qdispname or Qitem =>
					n.path = MKPATH(Qcal, ci, 0);
				* =>
					n.path = big Qroot;
				}
				n.reply <-= dirgen(n.path);
			}
		Readdir =>
			entries: list of big;
			ft := FTYPE(m.path);
			case ft {
			Qroot =>
				for(i := len cals - 1; i >= 0; i--)
					entries = MKPATH(Qcal, i, 0) :: entries;
				entries = big Qctl :: big Qstatus :: entries;
			Qcal =>
				ci := CAL(m.path);
				c := getcal(ci);
				if(c != nil)
					for(i := c.nitems - 1; i >= 0; i--)
						if(c.items[i] != nil && !c.items[i].pending)
							entries = MKPATH(Qitem, ci, i) :: entries;
				entries = MKPATH(Qdispname, ci, 0) :: entries;
			}
			i := 0;
			for(e := entries; e != nil && n.count > 0; e = tl e) {
				if(i >= n.offset) {
					(d, nil) := dirgen(hd e);
					if(d != nil) {
						n.reply <-= (d, nil);
						n.count--;
					}
				}
				i++;
			}
			n.reply <-= (nil, nil);
		}
	}
}

mkdir(path: big, vers, qtype: int, name: string, perm, mtime: int, length: int): ref Sys->Dir
{
	d := ref sys->zerodir;
	d.qid = Sys->Qid(path, vers, qtype);
	if(qtype & Sys->QTDIR)
		perm |= Sys->DMDIR;
	d.mode = perm;
	d.name = name;
	d.uid = user;
	d.gid = user;
	d.muid = user;
	d.atime = mtime;
	d.mtime = mtime;
	d.length = big length;
	return d;
}

lastchange(): int
{
	t := starttime;
	for(i := 0; i < len cals; i++)
		if(cals[i].mtime > t)
			t = cals[i].mtime;
	return t;
}

dirgen(path: big): (ref Sys->Dir, string)
{
	case FTYPE(path) {
	Qroot =>
		return (mkdir(path, 0, Sys->QTDIR, "/", 8r555, lastchange(), 0), nil);
	Qctl =>
		return (mkdir(path, 0, Sys->QTFILE, "ctl", 8r200, starttime, 0), nil);
	Qstatus =>
		return (mkdir(path, 0, Sys->QTFILE, "status", 8r444, lastchange(), 0), nil);
	Qcal =>
		c := getcal(CAL(path));
		if(c == nil)
			break;
		return (mkdir(path, c.vers, Sys->QTDIR, c.name, 8r755, c.mtime, 0), nil);
	Qdispname =>
		c := getcal(CAL(path));
		if(c == nil)
			break;
		return (mkdir(path, c.vers, Sys->QTFILE, "displayname", 8r444, c.mtime, len array of byte dispname(c)), nil);
	Qitem =>
		it := getitem(getcal(CAL(path)), SLOT(path));
		if(it == nil)
			break;
		n := 0;
		if(it.data != nil)
			n = len it.data;
		return (mkdir(path, it.vers, Sys->QTFILE, it.name, 8r644, it.mtime, n), nil);
	}
	return (nil, Enotfound);
}

dispname(c: ref Cal): string
{
	if(c.display == nil)
		return c.name + "\n";
	return c.display + "\n";
}

genstatus(): string
{
	s := "";
	for(i := 0; i < len cals; i++) {
		c := cals[i];
		n := 0;
		for(j := 0; j < c.nitems; j++)
			if(c.items[j] != nil && !c.items[j].pending)
				n++;
		s += sys->sprint("%s url=%s events=%d synced=%d", c.name, c.url, n, c.synced);
		if(c.err != nil)
			s += " error=" + oneline(c.err);
		s += "\n";
	}
	return s;
}

oneline(s: string): string
{
	r := "";
	for(i := 0; i < len s && i < 300; i++)
		if(s[i] < ' ' || s[i] == 16r7f)
			r[len r] = ' ';
		else
			r[len r] = s[i];
	return r;
}

#
# The serve loop: every table is its alone to change.
#

serveloop(tchan: chan of ref Tmsg, jobc: chan of ref Job, donec: chan of ref Result,
	tickc: chan of int, pidc: chan of int)
{
	pidc <-= sys->pctl(0, nil);
	for(;;) {
		if(!workerbusy && jobq != nil) {
			j := lastjob();
			workerbusy = 1;
			jobc <-= j;
		}
		alt {
		<-tickc =>
			queuesync(-1);
		r := <-donec =>
			workerbusy = 0;
			done(r);
		m := <-tchan =>
			if(m == nil)
				exit;
			if(tagof m == tagof Tmsg.Readerror)
				exit;
			serve(m);
		}
	}
}

lastjob(): ref Job
{
	# jobq is newest first: take the oldest
	kept: list of ref Job;
	j: ref Job;
	for(l := jobq; l != nil; l = tl l)
		if(tl l == nil)
			j = hd l;
		else
			kept = hd l :: kept;
	jobq = nil;
	for(; kept != nil; kept = tl kept)
		jobq = hd kept :: jobq;
	return j;
}

queue(j: ref Job): int
{
	j.id = nextjob++;
	jobq = j :: jobq;
	given = j :: given;
	return j.id;
}

# Sync calendar ci, or all of them (ci < 0).
queuesync(ci: int): int
{
	snaps: list of ref Snap;
	for(i := len cals - 1; i >= 0; i--)
		if(ci < 0 || i == ci)
			snaps = snap(i) :: snaps;
	return queue(ref Job.Sync(0, snaps));
}

snap(i: int): ref Snap
{
	c := cals[i];
	known: list of (string, string);
	for(j := 0; j < c.nitems; j++)
		if((it := c.items[j]) != nil && !it.pending)
			known = (it.href, it.etag) :: known;
	return ref Snap(i, c.url, c.token, known);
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
		mode := styxservers->openmode(gm.mode);
		if(mode < 0) {
			srv.reply(ref Rmsg.Error(gm.tag, Ebadarg));
			return;
		}
		(d, err) := dirgen(c.path);
		if(d == nil) {
			srv.reply(ref Rmsg.Error(gm.tag, err));
			return;
		}
		want := 0;
		case mode & 3 {
		Sys->OREAD => want = 8r400;
		Sys->OWRITE => want = 8r200;
		Sys->ORDWR => want = 8r600;
		}
		if((d.mode & want) != want || (gm.mode & Sys->ORCLOSE)) {
			srv.reply(ref Rmsg.Error(gm.tag, Eperm));
			return;
		}
		c.open(mode, d.qid);
		srv.reply(ref Rmsg.Open(gm.tag, d.qid, srv.iounit()));

	Create =>
		create(gm);

	Read =>
		read(gm);

	Write =>
		write(gm);

	Clunk =>
		w := takewbuf(gm.fid);
		if(w != nil && w.state == Gathering) {
			if(w.bad == nil && w.n > 0)
				commit(w, nil);
			else if(w.isnew)
				freeslot(w);	# nothing written: nothing made
		}
		srv.clunk(gm);

	Remove =>
		remove(gm);

	Flush =>
		for(l := waiters; l != nil; l = tl l)
			if((hd l).tag == gm.oldtag)
				(hd l).flushed = 1;
		srv.default(gm);

	* =>
		srv.default(gm);
	}
}

read(gm: ref Tmsg.Read)
{
	(c, err) := srv.canread(gm);
	if(c == nil) {
		srv.reply(ref Rmsg.Error(gm.tag, err));
		return;
	}
	if(c.qtype & Sys->QTDIR) {
		srv.read(gm);
		return;
	}
	case FTYPE(c.path) {
	Qctl =>
		srv.reply(styxservers->readbytes(gm, nil));
	Qstatus =>
		srv.reply(styxservers->readstr(gm, genstatus()));
	Qdispname =>
		cal := getcal(CAL(c.path));
		if(cal == nil) {
			srv.reply(ref Rmsg.Error(gm.tag, Enotfound));
			return;
		}
		srv.reply(styxservers->readstr(gm, dispname(cal)));
	Qitem =>
		w := findwbuf(gm.fid);
		if(w != nil && (w.n > 0 || w.bad != nil || w.state != Gathering)) {
			readresult(gm, w);
			return;
		}
		cal := getcal(CAL(c.path));
		it := getitem(cal, SLOT(c.path));
		if(it == nil || it.pending) {
			srv.reply(ref Rmsg.Error(gm.tag, Enotfound));
			return;
		}
		if(it.data != nil) {
			srv.reply(styxservers->readbytes(gm, it.data));
			return;
		}
		id := queue(ref Job.Get(0, CAL(c.path), SLOT(c.path), itemurl(cal, it)));
		waiters = ref Waiter.Read(id, gm.tag, 0, gm) :: waiters;
	* =>
		srv.reply(ref Rmsg.Error(gm.tag, Enotfound));
	}
}

write(gm: ref Tmsg.Write)
{
	(c, err) := srv.canwrite(gm);
	if(c == nil) {
		srv.reply(ref Rmsg.Error(gm.tag, err));
		return;
	}
	case FTYPE(c.path) {
	Qctl =>
		(nf, fl) := sys->tokenize(string gm.data, " \t\r\n");
		if(nf == 0 || hd fl != "sync" || nf > 2) {
			srv.reply(ref Rmsg.Error(gm.tag, "ctl: sync, or sync <calendar>"));
			return;
		}
		ci := -1;
		if(nf == 2) {
			for(i := 0; i < len cals; i++)
				if(cals[i].name == hd tl fl)
					ci = i;
			if(ci < 0) {
				srv.reply(ref Rmsg.Error(gm.tag, "ctl: no calendar " + hd tl fl));
				return;
			}
		}
		id := queuesync(ci);
		waiters = ref Waiter.Write(id, gm.tag, 0, len gm.data) :: waiters;
	Qitem =>
		w := findwbuf(gm.fid);
		if(w == nil) {
			cal := getcal(CAL(c.path));
			it := getitem(cal, SLOT(c.path));
			if(it == nil) {
				srv.reply(ref Rmsg.Error(gm.tag, Enotfound));
				return;
			}
			w = ref Wbuf(gm.fid, CAL(c.path), SLOT(c.path), 0, it.etag, nil, 0, nil, Gathering, nil, 0);
			wbufs = w :: wbufs;
		}
		if(w.state != Gathering)
			w.bad = "the object has been sent: open the file again to write it again";
		else if(w.bad == nil && gm.offset != big w.n)
			w.bad = "an object is written from its start to its end";
		else if(w.bad == nil && w.n + len gm.data > MAXITEM)
			w.bad = sys->sprint("an object is at most %d bytes", MAXITEM);
		if(w.bad != nil) {
			w.parts = nil;
			srv.reply(ref Rmsg.Error(gm.tag, w.bad));
			return;
		}
		w.parts = gm.data :: w.parts;
		w.n += len gm.data;
		srv.reply(ref Rmsg.Write(gm.tag, len gm.data));
	* =>
		srv.reply(ref Rmsg.Error(gm.tag, Eperm));
	}
}

create(gm: ref Tmsg.Create)
{
	(c, mode, nil, err) := srv.cancreate(gm);
	if(c == nil) {
		srv.reply(ref Rmsg.Error(gm.tag, err));
		return;
	}
	ci := CAL(c.path);
	cal := getcal(ci);
	if(FTYPE(c.path) != Qcal || cal == nil || (gm.perm & Sys->DMDIR) || (gm.mode & Sys->ORCLOSE)) {
		srv.reply(ref Rmsg.Error(gm.tag, Eperm));
		return;
	}
	if(!safename(gm.name) || !suffix(gm.name, ".ics") || gm.name == "displayname") {
		srv.reply(ref Rmsg.Error(gm.tag, "an object's file is a name ending in .ics"));
		return;
	}
	(nil, old) := finditem(cal, gm.name);
	if(old != nil) {
		srv.reply(ref Rmsg.Error(gm.tag, Eexists));
		return;
	}
	now := daytime->now();
	it := ref Item(gm.name, caldav->urlpath(cal.url) + caldav->escape(gm.name), nil, nil, now, 0, 1);
	slot := newslot(cal, it);
	qid := Sys->Qid(MKPATH(Qitem, ci, slot), 0, Sys->QTFILE);
	c.open(mode, qid);
	wbufs = ref Wbuf(gm.fid, ci, slot, 1, nil, nil, 0, nil, Gathering, nil, 0) :: wbufs;
	srv.reply(ref Rmsg.Create(gm.tag, qid, srv.iounit()));
}

# Where an object is: its href is a path on the calendar's origin, or
# a URL there (send() refuses any other origin).
itemurl(c: ref Cal, it: ref Item): string
{
	if(prefix(it.href, "/"))
		return caldav->urlorigin(c.url) + it.href;
	return it.href;
}

suffix(s, x: string): int
{
	return len s > len x && s[len s - len x:] == x;
}

remove(gm: ref Tmsg.Remove)
{
	(c, nil, err) := srv.canremove(gm);
	if(c == nil) {
		if((f := srv.getfid(gm.fid)) != nil)
			srv.delfid(f);
		srv.reply(ref Rmsg.Error(gm.tag, err));
		return;
	}
	srv.delfid(c);	# Remove clunks the fid, whatever comes of it
	w := takewbuf(gm.fid);
	if(w != nil && w.isnew && w.state == Gathering)
		freeslot(w);
	ci := CAL(c.path);
	it := getitem(getcal(ci), SLOT(c.path));
	if(FTYPE(c.path) != Qitem || it == nil || it.pending) {
		srv.reply(ref Rmsg.Error(gm.tag, Eperm));
		return;
	}
	id := queue(ref Job.Delete(0, ci, SLOT(c.path), itemurl(getcal(ci), it), it.etag));
	waiters = ref Waiter.Remove(id, gm.tag, 0, 0) :: waiters;
}

findwbuf(fid: int): ref Wbuf
{
	for(l := wbufs; l != nil; l = tl l)
		if((hd l).fid == fid)
			return hd l;
	return nil;
}

takewbuf(fid: int): ref Wbuf
{
	w: ref Wbuf;
	kept: list of ref Wbuf;
	for(l := wbufs; l != nil; l = tl l)
		if((hd l).fid == fid)
			w = hd l;
		else
			kept = hd l :: kept;
	wbufs = kept;
	return w;
}

freeslot(w: ref Wbuf)
{
	cal := getcal(w.cal);
	if(cal != nil && w.slot >= 0 && w.slot < cal.nitems && cal.items[w.slot] != nil && cal.items[w.slot].pending)
		cal.items[w.slot] = nil;
}

readresult(gm: ref Tmsg.Read, w: ref Wbuf)
{
	if(w.bad != nil) {
		srv.reply(ref Rmsg.Error(gm.tag, w.bad));
		return;
	}
	case w.state {
	Gathering =>
		commit(w, gm);
	Sending =>
		srv.reply(ref Rmsg.Error(gm.tag, "the object is being sent"));
	Done =>
		if(w.result != nil)
			srv.reply(ref Rmsg.Error(gm.tag, w.result));
		else
			srv.reply(styxservers->readstr(gm, "ok\n"));
	}
}

# Send what was written to an object's file: rd, if not nil, waits
# for the answer.
commit(w: ref Wbuf, rd: ref Tmsg.Read)
{
	cal := getcal(w.cal);
	it := getitem(cal, w.slot);
	data := array[w.n] of byte;
	o := w.n;
	for(l := w.parts; l != nil; l = tl l) {
		o -= len hd l;
		data[o:] = hd l;
	}
	w.parts = nil;
	err: string;
	if(it == nil)
		err = "the object is no longer in the calendar: sync and write it again";
	else
		err = checkics(data);
	if(err != nil) {
		w.state = Done;
		w.result = err;
		if(w.isnew)
			freeslot(w);
		if(rd != nil)
			srv.reply(ref Rmsg.Error(rd.tag, err));
		else
			sys->fprint(stderr, "caldavfs: %s/%s: not sent: %s\n", cal.name, it.name, err);
		return;
	}
	url := itemurl(cal, it);
	etag := w.etag;
	if(w.isnew)
		etag = nil;
	w.state = Sending;
	w.job = queue(ref Job.Put(0, w.cal, w.slot, url, etag, data));
	sending = w :: sending;
	if(rd != nil)
		waiters = ref Waiter.Read(w.job, rd.tag, 0, rd) :: waiters;
}

checkics(data: array of byte): string
{
	s := string data;
	t := s;
	while(len t > 0 && (t[0] == ' ' || t[0] == '\t' || t[0] == '\r' || t[0] == '\n'))
		t = t[1:];
	if(!prefix(t, "BEGIN:VCALENDAR"))
		return "not iCalendar: an object begins BEGIN:VCALENDAR";
	for(i := 0; i < len s; i++)
		if(s[i] == 16rFFFD)
			return "not iCalendar: not UTF-8 text";
	(evs, err) := ics->parse(s);
	if(err != nil)
		return "not iCalendar: " + err;
	if(evs == nil)
		return "no event in the object (only events are kept here)";
	uid := (hd evs).uid;
	for(; evs != nil; evs = tl evs)
		if((hd evs).uid != uid)
			return "an object holds one event (and its exceptions): one UID";
	if(uid == nil)
		return "the event has no UID";
	return nil;
}

#
# Answers from the network process.
#

done(r: ref Result)
{
	for(rl := r.syncs; rl != nil; rl = tl rl)
		applysync(hd rl);
	isput := 0;
	j := takegiven(r.id);
	if(j != nil)
	pick x := j {
	Put =>
		isput = 1;
		donewrite(x, r);
	Delete =>
		cal := getcal(x.cal);
		if(r.err == nil && cal != nil && x.slot < cal.nitems && cal.items[x.slot] != nil) {
			cal.items[x.slot] = nil;
			changed(cal);
		}
		if(r.err != nil && !waitedfor(r.id))
			sys->fprint(stderr, "caldavfs: remove %s: %s\n", x.url, r.err);
		queuesync(x.cal);
	Get =>
		it := getitem(getcal(x.cal), x.slot);
		if(it != nil && r.err == nil) {
			it.data = r.data;
			if(r.etag != nil)
				it.etag = r.etag;
			it.vers++;
		}
	}
	kept: list of ref Waiter;
	for(l := waiters; l != nil; l = tl l) {
		wt := hd l;
		if(wt.job != r.id) {
			kept = wt :: kept;
			continue;
		}
		if(wt.flushed)
			continue;
		pick x := wt {
		Write =>
			err := r.err;
			if(err == nil)
				for(sl := r.syncs; sl != nil; sl = tl sl)
					if((hd sl).err != nil)
						err = cals[(hd sl).idx].name + ": " + (hd sl).err;
			if(err != nil)
				srv.reply(ref Rmsg.Error(x.tag, err));
			else
				srv.reply(ref Rmsg.Write(x.tag, x.count));
		Read =>
			if(r.err != nil)
				srv.reply(ref Rmsg.Error(x.tag, r.err));
			else if(isput) {
				reply := "ok\n";
				if(r.etag != nil)
					reply = "ok " + r.etag + "\n";
				srv.reply(styxservers->readstr(x.rd, reply));
			} else
				srv.reply(styxservers->readbytes(x.rd, r.data));
		Remove =>
			if(r.err != nil)
				srv.reply(ref Rmsg.Error(x.tag, r.err));
			else
				srv.reply(ref Rmsg.Remove(x.tag));
		}
	}
	waiters = kept;
}

# Every job given and not yet answered.
given: list of ref Job;

takegiven(id: int): ref Job
{
	j: ref Job;
	kept: list of ref Job;
	for(l := given; l != nil; l = tl l)
		if((hd l).id == id)
			j = hd l;
		else
			kept = hd l :: kept;
	given = kept;
	return j;
}

# The objects being sent, whether or not their files are still open.
sending: list of ref Wbuf;

takesending(id: int): ref Wbuf
{
	w: ref Wbuf;
	kept: list of ref Wbuf;
	for(l := sending; l != nil; l = tl l)
		if((hd l).job == id)
			w = hd l;
		else
			kept = hd l :: kept;
	sending = kept;
	return w;
}

donewrite(x: ref Job.Put, r: ref Result)
{
	w := takesending(r.id);
	if(w != nil) {
		w.state = Done;
		w.result = r.err;
	}
	cal := getcal(x.cal);
	it := getitem(cal, x.slot);
	if(it != nil) {
		if(r.err == nil && r.there) {
			it.pending = 0;
			it.etag = r.etag;
			it.data = r.data;
			it.mtime = daytime->now();
			it.vers++;
			changed(cal);
		} else if(it.pending)
			cal.items[x.slot] = nil;	# not there: the sync finds where it went, if anywhere
	}
	if(r.err != nil && !waitedfor(r.id))
		sys->fprint(stderr, "caldavfs: %s: not saved: %s\n", x.url, r.err);
	queuesync(x.cal);
}

waitedfor(id: int): int
{
	for(l := waiters; l != nil; l = tl l)
		if((hd l).job == id && !(hd l).flushed)
			return 1;
	return 0;
}

changed(c: ref Cal)
{
	c.mtime = daytime->now();
	c.vers++;
}

applysync(r: ref Syncres)
{
	c := getcal(r.idx);
	if(c == nil)
		return;
	c.err = r.err;
	if(r.err != nil)
		return;
	c.synced = daytime->now();
	c.token = r.token;
	if(r.display != nil)
		c.display = r.display;
	n := 0;
	for(ul := r.upserts; ul != nil; ul = tl ul) {
		u := hd ul;
		(slot, it) := finditembyhref(c, u.href);
		if(it == nil) {
			(nil, clash) := finditem(c, u.name);
			if(clash != nil)
				continue;	# two hrefs, one name: the first is kept
			it = ref Item(u.name, u.href, nil, nil, 0, 0, 0);
			slot = newslot(c, it);
		}
		if(it.etag == u.etag && it.data != nil && u.data == nil)
			continue;
		if(u.data != nil || it.etag != u.etag)
			it.data = u.data;
		it.etag = u.etag;
		it.mtime = daytime->now();
		it.vers++;
		n++;
	}
	for(gl := r.gone; gl != nil; gl = tl gl) {
		(slot, it) := finditembyhref(c, hd gl);
		if(it != nil) {
			c.items[slot] = nil;
			n++;
		}
	}
	if(r.full) {
		for(i := 0; i < c.nitems; i++) {
			it := c.items[i];
			if(it == nil || it.pending)
				continue;
			p := caldav->unescape(caldav->urlpath(it.href));
			keep := 0;
			for(sl := r.seen; sl != nil; sl = tl sl)
				if(caldav->unescape(caldav->urlpath(hd sl)) == p)
					keep = 1;
			if(!keep) {
				c.items[i] = nil;
				n++;
			}
		}
	}
	if(n > 0)
		changed(c);
}

#
# The network process: a job at a time, touching no table.
#

worker(jobc: chan of ref Job, donec: chan of ref Result)
{
	while((j := <-jobc) != nil) {
		r: ref Result;
		{
			r = runjob(j);
		} exception e {
		"*" =>
			r = ref Result(j.id, "caldavfs: " + e, nil, nil, nil, 0);
			pick s := j {
			Sync =>
				for(sl := s.snaps; sl != nil; sl = tl sl)
					r.syncs = ref Syncres((hd sl).idx, e, 0, nil, nil, nil, nil, nil) :: r.syncs;
			}
		}
		r.id = j.id;
		donec <-= r;
	}
}

runjob(j: ref Job): ref Result
{
	r := ref Result(j.id, nil, nil, nil, nil, 0);
	pick x := j {
	Sync =>
		r.syncs = dosync(x.snaps);
	Put =>
		(etag, there, err) := doput(x.url, x.etag, x.data);
		r.err = err;
		r.etag = etag;
		r.there = there;
		r.data = x.data;
		st := "ok";
		if(err != nil)
			st = "failed";
		auditlog("put", sys->sprint("url=%s new=%d result=%s", auditval(x.url), x.etag == nil, st));
	Delete =>
		r.err = dodelete(x.url, x.etag);
		st := "ok";
		if(r.err != nil)
			st = "failed";
		auditlog("delete", sys->sprint("url=%s result=%s", auditval(x.url), st));
	Get =>
		(data, etag, err) := doget(x.url);
		r.data = data;
		r.etag = etag;
		r.err = err;
	}
	return r;
}

auditlog(event, msg: string)
{
	if(audit != nil)
		audit->log("caldavfs", event, msg);
}

auditval(s: string): string
{
	if(audit != nil)
		return audit->value(s);
	return s;
}

dosync(snaps: list of ref Snap): list of ref Syncres
{
	rl: list of ref Syncres;
	for(; snaps != nil; snaps = tl snaps)
		rl = sync1(hd snaps) :: rl;
	out: list of ref Syncres;
	for(; rl != nil; rl = tl rl)
		out = hd rl :: out;
	return out;
}

sync1(s: ref Snap): ref Syncres
{
	r := ref Syncres(s.idx, nil, 0, nil, nil, nil, nil, nil);
	collpath := caldav->urlpath(s.url);
	want: list of string;	# hrefs to fetch
	etags: list of (string, string);

	delta := 0;
	if(s.token != nil) {
		(resp, err) := http("REPORT", s.url, "0", caldav->synccollection(s.token));
		if(err != nil) {
			r.err = err;
			return r;
		}
		if(resp.statuscode == 207) {
			(rs, token, merr) := caldav->multistatus(string resp.body);
			if(merr != nil) {
				r.err = merr;
				return r;
			}
			delta = 1;
			r.token = token;
			for(; rs != nil; rs = tl rs) {
				x := hd rs;
				if(!caldav->inside(x.href, collpath))
					continue;
				if(x.status == 404) {
					r.gone = x.href :: r.gone;
					continue;
				}
				if(x.status != 200)
					continue;
				if(x.etag == nil || x.etag != knownetag(s, x.href))
					want = x.href :: want;
				etags = (x.href, x.etag) :: etags;
			}
			if(r.token == nil)
				r.token = s.token;
		} else if(resp.statuscode != 403 && resp.statuscode != 409 &&
			resp.statuscode != 400 && resp.statuscode != 410) {
			r.err = httperr("sync", resp);
			return r;
		}
		# else the server has forgotten the token: list it again
	}
	if(!delta) {
		r.full = 1;
		(resp, err) := http("PROPFIND", s.url, "0", caldav->propfindcoll());
		if(err != nil) {
			r.err = err;
			return r;
		}
		if(resp.statuscode != 207) {
			r.err = httperr("list", resp);
			return r;
		}
		(rs, nil, merr) := caldav->multistatus(string resp.body);
		if(merr != nil) {
			r.err = merr;
			return r;
		}
		for(; rs != nil; rs = tl rs)
			if(!caldav->inside((hd rs).href, collpath)) {
				if((hd rs).displayname != nil)
					r.display = (hd rs).displayname;
				r.token = (hd rs).synctoken;
			}
		(resp, err) = http("PROPFIND", s.url, "1", caldav->propfindmembers());
		if(err != nil) {
			r.err = err;
			return r;
		}
		if(resp.statuscode != 207) {
			r.err = httperr("list", resp);
			return r;
		}
		(rs, nil, merr) = caldav->multistatus(string resp.body);
		if(merr != nil) {
			r.err = merr;
			return r;
		}
		for(; rs != nil; rs = tl rs) {
			x := hd rs;
			if(!caldav->inside(x.href, collpath) || x.collection || x.status != 200)
				continue;
			if(caldav->hrefname(x.href) == nil)
				continue;
			r.seen = x.href :: r.seen;
			if(x.etag == nil || x.etag != knownetag(s, x.href))
				want = x.href :: want;
			etags = (x.href, x.etag) :: etags;
		}
	}

	# fetch what changed, in batches
	got: list of ref Upsert;
	while(want != nil) {
		batch: list of string;
		for(k := 0; want != nil && k < BATCH; k++) {
			batch = hd want :: batch;
			want = tl want;
		}
		(resp, err) := http("REPORT", s.url, "1", caldav->multiget(batch));
		if(err != nil) {
			r.err = err;
			return r;
		}
		if(resp.statuscode != 207) {
			r.err = httperr("fetch", resp);
			return r;
		}
		(rs, nil, merr) := caldav->multistatus(string resp.body);
		if(merr != nil) {
			r.err = merr;
			return r;
		}
		for(bl := batch; bl != nil; bl = tl bl) {
			href := hd bl;
			name := caldav->hrefname(href);
			if(name == nil || name == "displayname")
				continue;
			u := ref Upsert(name, href, lookup(etags, href), nil);
			for(xl := rs; xl != nil; xl = tl xl) {
				x := hd xl;
				if(samepath(x.href, href) && x.status == 200) {
					if(x.etag != nil)
						u.etag = x.etag;
					if(x.caldata != nil)
						u.data = array of byte x.caldata;
				}
			}
			got = u :: got;
		}
	}
	r.upserts = got;
	return r;
}

samepath(a, b: string): int
{
	return caldav->unescape(caldav->urlpath(a)) == caldav->unescape(caldav->urlpath(b));
}

knownetag(s: ref Snap, href: string): string
{
	for(l := s.known; l != nil; l = tl l) {
		(h, e) := hd l;
		if(samepath(h, href))
			return e;
	}
	return nil;
}

lookup(l: list of (string, string), href: string): string
{
	for(; l != nil; l = tl l) {
		(h, e) := hd l;
		if(samepath(h, href))
			return e;
	}
	return nil;
}

doput(url, etag: string, data: array of byte): (string, int, string)
{
	hdrs := Header("Content-Type", "text/calendar; charset=utf-8") :: nil;
	if(etag != nil)
		hdrs = Header("If-Match", etag) :: hdrs;
	(resp, err) := request("PUT", url, hdrs, data);
	if(err != nil)
		return (nil, 0, err);
	case resp.statuscode {
	200 or 201 or 204 =>
		;
	412 =>
		return (nil, 0, "the object changed on the server since it was read: sync and write it again");
	* =>
		return (nil, 0, httperr("put", resp));
	}
	newetag := resp.hdrval("ETag");
	# is it where it was sent?  A server may keep a new object under
	# a name of its own, and not every server gives the new ETag
	(presp, perr) := http("PROPFIND", url, "0", caldav->propfindmembers());
	if(perr == nil && presp.statuscode == 404)
		return (nil, 0, nil);
	if(perr == nil && presp.statuscode == 207) {
		(rs, nil, nil) := caldav->multistatus(string presp.body);
		for(; rs != nil; rs = tl rs)
			if((hd rs).etag != nil)
				newetag = (hd rs).etag;
	}
	return (newetag, 1, nil);
}

dodelete(href, etag: string): string
{
	hdrs: list of Header;
	if(etag != nil)
		hdrs = Header("If-Match", etag) :: nil;
	(resp, err) := request("DELETE", href, hdrs, nil);
	if(err != nil)
		return err;
	case resp.statuscode {
	200 or 204 or 404 =>
		return nil;
	412 =>
		return "the object changed on the server since it was read: sync and remove it again";
	}
	return httperr("delete", resp);
}

doget(href: string): (array of byte, string, string)
{
	(resp, err) := request("GET", href, nil, nil);
	if(err != nil)
		return (nil, nil, err);
	if(resp.statuscode != 200)
		return (nil, nil, httperr("get", resp));
	return (resp.body, resp.hdrval("ETag"), nil);
}

request(method, url: string, hdrs: list of Header, body: array of byte): (ref Response, string)
{
	return send(method, url, hdrs, body);
}

http(method, url, depth, body: string): (ref Response, string)
{
	hdrs := Header("Depth", depth) :: Header("Content-Type", "application/xml; charset=utf-8") :: nil;
	return send(method, url, hdrs, array of byte body);
}

send(method, url: string, hdrs: list of Header, body: array of byte): (ref Response, string)
{
	if(!prefix(url, "https://"))
		return (nil, "not an https URL: " + oneline(url));
	ok := 0;
	for(i := 0; i < len cals; i++)
		if(caldav->urlorigin(cals[i].url) == caldav->urlorigin(url))
			ok = 1;
	if(!ok)
		return (nil, "the server named an object elsewhere: " + oneline(url));
	(auth, aerr) := authorization(caldav->urlhost(url));
	if(aerr != nil)
		return (nil, aerr);
	hdrs = Header("Authorization", auth) :: hdrs;
	(resp, err) := webclient->requestbounded(method, url, hdrs, body, 0, TIMEOUT, MAXANSWER);
	if(err != nil)
		return (nil, caldav->urlhost(url) + ": " + err);
	if(resp.truncated)
		return (nil, caldav->urlhost(url) + ": the answer is too long");
	if(resp.statuscode == 401)
		return (nil, caldav->urlhost(url) + " refused the sign-in (401): sign in again (auth/oauth)");
	return (resp, nil);
}

authorization(host: string): (string, string)
{
	spec := "service=caldav dom=" + host;
	if(fac->haskey("proto=oauth " + spec)) {
		(nil, token) := fac->getuserpasswd("proto=oauth " + spec);
		if(token == nil)
			return (nil, "factotum gave no token for " + host + ": sign in again (auth/oauth)");
		return ("Bearer " + token, nil);
	}
	(u, p) := fac->getuserpasswd("proto=pass " + spec);
	if(u == nil)
		return (nil, "no proto=oauth or proto=pass key in factotum for " + spec);
	return ("Basic " + base64->enc(array of byte (u + ":" + p)), nil);
}

httperr(what: string, r: ref Response): string
{
	s := sys->sprint("%s: the server answered %d", what, r.statuscode);
	if(r.status != nil)
		s += " " + oneline(r.status);
	return s;
}

rf(path: string): string
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return nil;
	buf := array[256] of byte;
	n := sys->read(fd, buf, len buf);
	if(n <= 0)
		return nil;
	return string buf[0:n];
}
