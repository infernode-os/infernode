implement Vacfs;

include "sys.m";
	sys: Sys;
	sprint: import sys;
include "draw.m";
include "arg.m";
include "dial.m";
	dial: Dial;
include "string.m";
	str: String;
include "daytime.m";
	dt: Daytime;
include "venti.m";
	venti: Venti;
	Root, Entry, Score, Session: import venti;
	Roottype, Dirtype, Pointertype0, Datatype: import venti;
include "keyslot.m";
include "ventiring.m";
	vr: Ventiring;
include "vac.m";
	vac: Vac;
	Direntry, Vacdir, Vacfile: import vac;
include "styx.m";
	styx: Styx;
	Tmsg, Rmsg: import styx;
include "styxservers.m";
	styxservers: Styxservers;
	Styxserver, Fid, Navigator, Navop, Enotfound: import styxservers;

Vacfs: module {
	init:	fn(nil: ref Draw->Context, args: list of string);
};

addr := "$venti";
dflag: int;
kflag: int;
pflag: int;
session: ref Session;

ss: ref Styxserver;

Elem: adt {
	qid:	int;
	de: 	ref Direntry;
	size:	big;
	pick {
	File =>	vf: 	ref Vacfile;
	Dir =>	vd:	ref Vacdir;
		pqid:	int;
		offset:	int;
		nprev:	int;
		prev:	array of ref Sys->Dir;
	}

	new:	fn(nqid: int, vd: ref Vacdir, de: ref Direntry, pqid: int): ref Elem;
	stat:	fn(e: self ref Elem): ref Sys->Dir;
};

Qdir: adt {
	qid:	int;
	cqids:	list of (string, int); # name, qid
};

elems := array[512] of list of ref Elem;
qids := array[512] of list of ref Qdir;
lastqid := 0;
qidscores: list of (string, int);


childget(qid: int, name: string): ref Elem
{
	for(l := qids[qid % len qids]; l != nil; l = tl l) {
		if((hd l).qid != qid)
			continue;
		for(m := (hd l).cqids; m != nil; m = tl m) {
			(cname, cq) := hd m;
			if(name == cname)
				return get(cq);
		}
	}
	return nil;
}

childput(qid: int, name: string): int
{
	qd: ref Qdir;
	for(l := qids[qid % len qids]; l != nil; l = tl l)
		if((hd l).qid == qid) {
			qd = hd l;
			break;
		}
	if(qd == nil) {
		qd = ref Qdir(qid, nil);
		qids[qid % len qids] = qd::qids[qid % len qids];
	}
	qd.cqids = (name, ++lastqid)::qd.cqids;
	return lastqid;
}

scoreget(score: string): ref Elem
{
	for(l := qidscores; l != nil; l = tl l) {
		(s, n) := hd l;
		if(s == score)
			return get(n);
	}
	return nil;
}

scoreput(score: string): int
{
	qidscores = (score, ++lastqid)::qidscores;
	return lastqid;
}


Elem.new(nqid: int, vd: ref Vacdir, de: ref Direntry, pqid: int): ref Elem
{
	(e, me) := vd.open(de);
	if(e == nil)
		return nil;
	if(de.mode & Vac->Modedir)
		return ref Elem.Dir(nqid, de, e.size, Vacdir.new(session, e, me), pqid, 0, 0, nil);
	return ref Elem.File(nqid, de, e.size, Vacfile.new(session, e));
}

Elem.stat(e: self ref Elem): ref Sys->Dir
{
	d := e.de.mkdir();
	d.qid.path = big e.qid;
	d.length = e.size;
	return d;
}

walk(ed: ref Elem.Dir, name: string): (ref Elem, string)
{
	if(name == "..")
		return (get(ed.pqid), nil);

	if(ed.qid == 0) {
		ne := scoreget(name);
		if(ne == nil) {
			(ok, score) := Score.parse(name);
			if(ok != 0)
				return (nil, "bad score: "+name);

			(vd, de, err) := openroot(score);
			if(err != nil)
				return (nil, err);

			nqid := scoreput(name);
			ne = ref Elem.Dir(nqid, de, big 0, vd, ed.qid, 0, 0, nil);
			set(ne);
		}
		return (ne, nil);
	}

	de := ed.vd.walk(name);
	if(de == nil)
		return (nil, why());
	ne := childget(ed.qid, de.elem);
	if(ne == nil) {
		nqid := childput(ed.qid, de.elem);
		ne = Elem.new(nqid, ed.vd, de, ed.qid);
		if(ne == nil)
			return (nil, why());
		set(ne);
	}
	return (ne, nil);
}

get(qid: int): ref Elem
{
	for(l := elems[qid % len elems]; l != nil; l = tl l)
		if((hd l).qid == qid)
			return hd l;
	return nil;
}

set(e: ref Elem)
{
	elems[e.qid % len elems] = e::elems[e.qid % len elems];
}

getfile(qid: int): ref Elem.File
{
	pick file := get(qid) {
	File =>	return file;
	}
	fail("internal error, getfile");
	return nil;
}

getdir(qid: int): ref Elem.Dir
{
	pick d := get(qid) {
	Dir =>	return d;
	}
	fail("internal error, getdir");
	return nil;
}

# the ring of venti keys -k reads, $ventikeys
ring(): string
{
	vr = load Ventiring Ventiring->PATH;
	if(vr == nil)
		fail(sprint("loading %s: %r", Ventiring->PATH));
	if((err := vr->init()) != nil)
		fail(err);
	path := vr->defpath();
	if(path == nil)
		fail("-k needs $ventikeys, the ring of keys");
	return path;
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	arg := load Arg Arg->PATH;
	dial = load Dial Dial->PATH;
	str = load String String->PATH;
	dt = load Daytime Daytime->PATH;
	venti = load Venti Venti->PATH;
	styx = load Styx Styx->PATH;
	styxservers = load Styxservers Styxservers->PATH;
	vac = load Vac Vac->PATH;
	venti->init();
	vac->init();
	styx->init();
	styxservers->init(styx);

	sys->pctl(sys->NEWPGRP, nil);
	if(venti == nil || vac == nil)
		fail("loading venti,vac");

	arg->init(args);
	arg->setusage(arg->progname()+" [-Ddkp] [-a addr] [[tag:]score]");
	while((ch := arg->opt()) != 0)
		case ch {
		'D' =>	styxservers->traceset(1);
		'a' =>	addr = arg->earg();
		'd' =>	vac->dflag = dflag++;
		'k' =>	kflag++;
		'p' =>	pflag++;
		* =>	arg->usage();
		}
	args = arg->argv();
	if(len args > 1)
		arg->usage();

	score: ref Score;
	if(len args == 1) {
		(tag, scorestr) := str->splitstrr(hd args, ":");
		if(tag != nil)
			tag = tag[:len tag-1];
		if(tag == nil)
			tag = "vac";
		if(tag != "vac")
			fail("bad score type: "+tag);
		(ok, s) := Score.parse(scorestr);
		if(ok != 0)
			fail("bad score: "+scorestr);
		score = ref s;
	}

	ringpath: string;
	if(kflag)
		ringpath = ring();

	(fd, cfd) := connect(addr);
	say("have connection");

	session = Session.newlimit(fd, cfd, 60*1000);
	if(session == nil)
		fail(sprint("handshake: %r"));
	if(kflag) {
		err: string;
		(session.keys, err) = vr->readkeys(ringpath);
		if(err != nil)
			fail(err);
		if(session.keys == nil)
			fail(ringpath + ": no keys in the ring");
	}
	say("have handshake");

	rqid := 0;
	red: ref Elem;
	if(args == nil) {
		de := Direntry.new();
		de.uid = de.gid = de.mid = user();
		de.ctime = de.atime = de.mtime = dt->now();
		de.mode = Vac->Modedir|8r755;
		de.emode = Sys->DMDIR|8r755;
		red = ref Elem.Dir(rqid, de, big 0, nil, rqid, 0, 0, nil);
	} else {
		(vd, de, err) := openroot(*score);
		if(err != nil)
			fail(err);
		rqid = ++lastqid;
		red = ref Elem.Dir(rqid, de, big 0, vd, rqid, 0, 0, nil);
	}
	set(red);
	say(sprint("have root, qid=%d", rqid));

	navchan := chan of ref Navop;
	nav := Navigator.new(navchan);
	spawn navigator(navchan);

	msgc: chan of ref Tmsg;
	(msgc, ss) = Styxserver.new(sys->fildes(0), nav, big rqid);

	for(;;) {
		mm := <-msgc;
		if(mm == nil)
			fail("eof");

		pick m := mm {
		Readerror =>
			fail("read error: "+m.error);

		Read =>
			if(dflag) say(sprint("have read, offset=%ubd count=%d", m.offset, m.count));
			(c, err) := ss.canread(m);
			if(c == nil){
				ss.reply(ref Rmsg.Error(m.tag, err));
				break;
			}
			if(c.qtype & Sys->QTDIR){
				ss.default(m);
				break;
			}

			ef := getfile(int c.path);
			n := m.count;
			a := array[n] of byte;
			(have, rerr) := readfile(ef, a, m.offset);
			if(have < 0) {
				ss.reply(ref Rmsg.Error(m.tag, rerr));
				break;
			}
			ss.reply(ref Rmsg.Read(m.tag, a[:have]));

		Open =>
			(c, mode, f, err) := canopen(m);
			if(c == nil){
				ss.reply(ref Rmsg.Error(m.tag, err));
				break;
			}
			c.open(mode, f.qid);
			ss.reply(ref Rmsg.Open(m.tag, f.qid, ss.iounit()));


		* =>
			ss.default(m);
		}
	}
}

# As mount(1) has it, a file is a connection already made: dial(1)'s, say,
# which has authenticated it.
connect(addr: string): (ref Sys->FD, ref Sys->FD)
{
	if(sys->tokenize(addr, "!").t0 == 1 && (addr[0] == '/' || addr[0] == '#' || addr[0] == '.')) {
		fd := sys->open(addr, Sys->ORDWR);
		if(fd == nil)
			fail(sprint("opening %s: %r", addr));
		return (fd, ctlof(sys->fd2path(fd), 0));
	}
	addr = dial->netmkaddr(addr, "net", "venti");
	cc := dial->dial(addr, nil);
	if(cc == nil)
		fail(sprint("dialing %s: %r", addr));
	return (cc.dfd, cc.cfd);
}

# The ctl file a connection is hung up by: beside its data file or, as ssl(3)
# has no hangup, beside that of the connection under it.
ctlof(data: string, depth: int): ref Sys->FD
{
	(dir, file) := str->splitstrr(data, "/");
	if(file != "data" || depth > 4)
		return nil;
	fd := sys->open(dir+"lower", Sys->OREAD);
	if(fd != nil) {
		n := sys->read(fd, buf := array[256] of byte, len buf);
		if(n <= 0)
			return nil;
		(lower, nil) := str->splitl(string buf[:n], "\n");
		return ctlof(lower, depth+1);
	}
	return sys->open(dir+"ctl", Sys->OWRITE);
}

canopen(m: ref Tmsg.Open): (ref Fid, int, ref Sys->Dir, string)
{
	c := ss.getfid(m.fid);
	if(c == nil)
		return (nil, 0, nil, Styxservers->Ebadfid);
	if(c.isopen)
		return (nil, 0, nil, Styxservers->Eopen);
	(f, err) := ss.t.stat(c.path);
	if(f == nil)
		return (nil, 0, nil, err);
	mode := styxservers->openmode(m.mode);
	if(mode == -1)
		return (nil, 0, nil, Styxservers->Ebadarg);
	if(mode != Sys->OREAD && f.qid.qtype & Sys->QTDIR)
		return (nil, 0, nil, Styxservers->Eperm);
	if(!pflag && !styxservers->openok(c.uname, m.mode, f.mode, f.uid, f.gid))
		return (nil, 0, nil, Styxservers->Eperm);
	if(m.mode & Sys->ORCLOSE)
		return (nil, 0, nil, Styxservers->Eperm);
	return (c, mode, f, err);
}

# What an archive holds is whatever its maker put there.  A block that is not
# what its place calls for is an error to who asked, and the server goes on: an
# exception here ended the process that answers, with the mount still there,
# and every request after waited for ever.
openroot(score: Score): (ref Vacdir, ref Direntry, string)
{
	{
		return vac->vdroot(session, score);
	} exception e {
	"*" =>
		return (nil, nil, "bad archive: "+e);
	}
}

# The error string, for who asked.  Never none: an empty one ends a directory
# (it is what styxservers has at the end of one), and is no error elsewhere.
why(): string
{
	e := sprint("%r");
	if(e == nil)
		e = "cannot be read, and no reason given";
	return e;
}

readfile(ef: ref Elem.File, a: array of byte, offset: big): (int, string)
{
	{
		have := ef.vf.pread(a, len a, offset);
		if(have < 0)
			return (have, why());
		return (have, nil);
	} exception e {
	"*" =>
		return (-1, "bad archive: "+e);
	}
}

navigator(c: chan of ref Navop)
{
	for(;;) {
		navop := <- c;
		{
			navigate(navop);
		} exception e {
		"*" =>
			navop.reply <-= (nil, "bad archive: "+e);
		}
	}
}

navigate(navop: ref Navop)
{
	if(dflag) say(sprint("have navop, path=%bd", navop.path));
	pick n := navop {
	Stat =>
		if(dflag) say(sprint("have stat"));
		n.reply <-= (get(int n.path).stat(), nil);

	Walk =>
		if(dflag) say(sprint("have walk, name=%q", n.name));
		ed := getdir(int n.path);
		(ne, err) := walk(ed, n.name);
		if(err != nil) {
			n.reply <-= (nil, err);
			break;
		}
		n.reply <-= (ne.stat(), nil);

	Readdir =>
		if(dflag) say(sprint("have readdir path=%bd offset=%d count=%d", n.path, n.offset, n.count));
		if(n.path == big 0) {
			n.reply <-= (nil, nil);
			break;
		}
		ed := getdir(int n.path);
		# ed.prev[0:ed.nprev] are the entries at ed.offset on, already
		# read from the directory, which is positioned after them.
		# A request is answered from them first: styxservers asks
		# again for an entry that did not fit its last reply, and only
		# entries newly read were answered, so the one at each
		# reply's end was lost ("ls" of a large directory missed one
		# entry in every message).
		if(n.offset == 0 || n.offset < ed.offset) {
			ed.vd.rewind();
			ed.offset = 0;
			ed.nprev = 0;
			ed.prev = array[0] of ref Sys->Dir;
		}
		want := n.offset+n.count;
		err := 0;
		while(ed.offset+ed.nprev < want) {
			(ok, de) := ed.vd.readdir();
			if(ok < 0) {
				say(sprint("readdir error: %r"));
				n.reply <-= (nil, "reading directory: "+why());
				err = 1;
				break;
			}
			if(de == nil)
				break;
			ne := childget(ed.qid, de.elem);
			if(ne == nil) {
				nqid := childput(ed.qid, de.elem);
				ne = Elem.new(nqid, ed.vd, de, ed.qid);
				if(ne == nil) {
					n.reply <-= (nil, why());
					err = 1;
					break;
				}
				set(ne);
			}
			if(ed.nprev == len ed.prev) {
				np := array[2*ed.nprev+16] of ref Sys->Dir;
				np[0:] = ed.prev[0:ed.nprev];
				ed.prev = np;
			}
			ed.prev[ed.nprev++] = ne.stat();
		}
		if(err) {
			# from the start when it is asked for again: the
			# directory is past the entry that could not be had,
			# and would go on without it
			ed.vd.rewind();
			ed.offset = 0;
			ed.nprev = 0;
			ed.prev = array[0] of ref Sys->Dir;
			return;
		}
		# those before the offset are not asked for again
		if((k := n.offset-ed.offset) > 0) {
			if(k > ed.nprev)
				k = ed.nprev;
			ed.prev = ed.prev[k:];
			ed.nprev -= k;
			ed.offset += k;
		}
		for(i := 0; i < ed.nprev && i < n.count; i++)
			n.reply <-= (ed.prev[i], nil);
		n.reply <-= (nil, nil);
	}
}

user(): string
{
	fd := sys->open("/dev/user", Sys->OREAD);
	if(fd != nil)
	if((n := sys->read(fd, d := array[128] of byte, len d)) > 0)
		return string d[:n];
	return "nobody";
}

pid(): int
{
	return sys->pctl(0, nil);
}

killgrp(pid: int)
{
	sys->fprint(sys->open(sprint("/prog/%d/ctl", pid), sys->OWRITE), "killgrp");
}

say(s: string)
{
	if(dflag)
		warn(s);
}

fd2: ref Sys->FD;
warn(s: string)
{
	if(fd2 == nil)
		fd2 = sys->fildes(2);
	sys->fprint(fd2, "%s\n", s);
}

fail(s: string)
{
	warn(s);
	killgrp(pid());
	raise "fail:"+s;
}
