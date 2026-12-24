implement Lockfs;
include "sys.m";
	sys: Sys;
	stderr: ref Sys->FD;
include "draw.m";
include "styx.m";
	styx: Styx;
	Tmsg, Rmsg: import styx;
include "styxlib.m";
	styxlib: Styxlib;
	Dirtab, Styxserver, Chan,
	devdir,
	Eperm, Ebadfid, Eexists, Enotdir, Enotfound, Einuse: import styxlib;
include "arg.m";
include "keyring.m";
	keyring: Keyring;
include "security.m";
	auth: Auth;
include "dial.m";
	dial: Dial;

Lockfs: module {
	init: fn(nil: ref Draw->Context, argv: list of string);
	dirgen: fn(srv: ref Styxlib->Styxserver, c: ref Styxlib->Chan,
			tab: array of Styxlib->Dirtab, i: int): (int, Sys->Dir);
};

Elocked: con "file is locked";
Ebadname: con "bad file name";
Eopen: con "fid open for I/O";
Enotopen: con "file not open";

devgen: Dirgenmod;

Openreq: adt {
	srv: ref Styxserver;
	tag: int;
	omode: int;
	c: ref Chan;
	uproc: Uproc;
};

Lockqueue: adt {
	h: list of ref Openreq; 
	t: list of ref Openreq;
	put: fn(q: self ref Lockqueue, s: ref Openreq);
	get: fn(q: self ref Lockqueue): ref Openreq;
	peek: fn(q: self ref Lockqueue): ref Openreq;
	flush: fn(q: self ref Lockqueue, srv: ref Styxserver, tag: int);
	drop: fn(q: self ref Lockqueue, c: ref Chan);
	waits: fn(q: self ref Lockqueue, c: ref Chan): int;
};

Lockfile: adt {
	waitq: ref Lockqueue;
	fd: ref Sys->FD;
	readers: int;
	writers: int;
	d: Sys->Dir;
};

Ureq: adt {
	fname: string;
	pick {
	Open =>
		omode: int;
	Create =>
		omode: int;
		perm: int;
	Remove =>
	Wstat =>
		dir: Sys->Dir;
	}
};

Uproc: type chan of (ref Ureq, chan of (ref Sys->FD, string));

maxqidpath := big 1;
locks: list of ref Lockfile;
lockdir: string;
authinfo: ref Keyring->Authinfo;
timefd: ref Sys->FD;

MAXCONN: con 20;
MAXAUTH: con 32;		# connections authenticating at once
AUTHTIME: con 10*1000;	# ms each has for it
MAXHELD: con 64*1024;	# bytes a client may leave unread and be served
LINGER: con 5*1000;		# ms to write what is left to a client that has gone

# what is on its way to a client, so that the server never waits for one
Out: adt {
	held: int;		# bytes not written yet
};

authslots: chan of int;

verbose := 0;

usage()
{
	sys->fprint(stderr, "usage: lockfs [-A] [-a alg]... [-p addr] dir [mountpoint]\n");
	raise "fail:usage";
}

badmodule(p: string)
{
	sys->fprint(stderr, "lockfs: cannot load %s: %r\n", p);
	raise "fail:bad module";
}

init(nil: ref Draw->Context, argv: list of string)
{
	sys = load Sys Sys->PATH;
	stderr = sys->fildes(2);
	styx = load Styx Styx->PATH;
	if (styx == nil)
		badmodule(Styx->PATH);
	dial = load Dial Dial->PATH;
	if (dial == nil)
		badmodule(Dial->PATH);
	styx->init();
	styxlib = load Styxlib Styxlib->PATH;
	if (styxlib == nil)
		badmodule(Styxlib->PATH);
	styxlib->init(styx);
	devgen = load Dirgenmod "$self";
	if (devgen == nil)
		badmodule("self as Dirgenmod");
	timefd = sys->open("/dev/time", sys->OREAD);
	if (timefd == nil) {
		sys->fprint(stderr, "lockfs: cannot open /dev/time: %r\n");
		raise "fail:no time";
	}
	arg := load Arg Arg->PATH;
	if (arg == nil)
		badmodule(Arg->PATH);
	arg->init(argv);

	addr := "";
	doauth := 1;
	algs: list of string;
	while ((opt := arg->opt()) != 0) {
		case opt {
		'p' =>
			addr = arg->arg();
		'a' =>
			alg := arg->arg();
			if (alg == nil)
				usage();
			algs = alg :: algs;
		'A' =>
			doauth = 0;
		'v' =>
			verbose = 1;
		* =>
			usage();
		}
	}
	argv = arg->argv();
	if (argv == nil || (addr != nil && tl argv != nil) || (!doauth && algs != nil))
		usage();
	if (addr == nil)
		doauth = 0;		# no authentication necessary for local mount
	if (doauth) {
		auth = load Auth Auth->PATH;
		if (auth == nil)
			badmodule(Auth->PATH);
		if ((e := auth->init()) != nil) {
			sys->fprint(stderr, "lockfs: cannot init auth: %s\n", e);
			raise "fail:errors";
		}
		keyring = load Keyring Keyring->PATH;
		if (keyring == nil)
			badmodule(Keyring->PATH);
		keyfile := "/usr/" + user() + "/keyring/default";
		authinfo = keyring->readauthinfo(keyfile);
		if (authinfo == nil) {
			sys->fprint(stderr, "lockfs: cannot read %s: %r\n", keyfile);
			raise "fail:no key";
		}
	}

	mountpoint := lockdir = hd argv;
	if (tl argv != nil)
		mountpoint = hd tl argv;
	if (addr != nil) {
		if (doauth && algs == nil)
			algs = "aes_256_gcm" :: nil;
		srvrq := chan of (ref Sys->FD, string, Uproc);
		srvsync := chan of (int, string);
		spawn listener(addr, srvrq, srvsync, algs);
		(srvpid, err) := <-srvsync;
		srvsync = nil;
		if (srvpid == -1) {
			sys->fprint(stderr, "lockfs: failed to start listener: %s\n", err);
			raise "fail:errors";
		}
		sync := chan of int;
		spawn server(srvrq, sync);
		<-sync;
	} else {
		rq := chan of (ref Sys->FD, string, Uproc);
		fds := array[2] of ref Sys->FD;
		sys->pipe(fds);
		sync := chan of int;
		spawn server(rq, sync);
		<-sync;
		rq <-= (fds[0], "lock", nil);
		rq <-= (nil, nil, nil);
		if (sys->mount(fds[1], nil, mountpoint, Sys->MREPL | Sys->MCREATE, nil) == -1) {
			sys->fprint(stderr, "lockfs: cannot mount: %r\n");
			raise "fail:cannot mount";
		}
	}
}

server(srvrq: chan of (ref Sys->FD, string, Uproc), sync: chan of int)
{
	sys->pctl(Sys->FORKNS, nil);
	sync <-= 1;
	down := 0;
	nclient := 0;
	tchans := array[MAXCONN] of chan of ref Tmsg;
	ready := array[MAXCONN] of chan of ref Tmsg;	# those of tchans to take from now
	outs := array[MAXCONN] of ref Out;
	drained := chan[1] of int;
	srv := array[MAXCONN] of ref Styxserver;
	uprocs := array[MAXCONN] of Uproc;
	lockinit();
Service:
	for (;;) {
	# a client that does not read its replies is not asked for more
	for (r := 0; r < len ready; r++)
		if (outs[r] != nil && outs[r].held <= MAXHELD)
			ready[r] = tchans[r];
		else
			ready[r] = nil;
	alt {
	<-drained =>
		;
	(fd, reqstr, uprocch) := <-srvrq =>
		if (fd == nil) {
			if (verbose && reqstr != nil)
				sys->print("lockfs: localserver going down (reason: %s)\n", reqstr);
			down = 1;
		} else {
			if (verbose)
				sys->print("lockfs: got new connection (s == '%s')\n", reqstr);
			for (i := 0; i < len tchans; i++)
				if (tchans[i] == nil) {
					(tchans[i], srv[i]) = Styxserver.new(fd);
					(srv[i].fd, outs[i]) = output(fd, drained);
					if(verbose)
						sys->print("svc started\n");
					uprocs[i] = uprocch;
					break;
				}
			if (i == len tchans) {
				sys->fprint(stderr, "lockfs: too many clients\n");	# XXX expand arrays
				if (uprocch != nil)
					uprocch <-= (nil, nil);
			} else
				nclient++;
		}
	(n, gm) := <-ready =>
		if (handletmsg(srv[n], gm, uprocs[n]) == -1) {
			tchans[n] = nil;
			srv[n] = nil;
			outs[n] = nil;
			if (uprocs[n] != nil) {
				uprocs[n] <-= (nil, nil);
				uprocs[n] = nil;
			}
			if (nclient-- <= 1 && down)
				break Service;
		}
	}
	}
	if (verbose)
		sys->print("lockfs: finished\n");
}

# A descriptor for replies to a client at fd, which takes whatever is
# written to it at once: one client that stopped reading held the server,
# and so every lock, for them all.
output(fd: ref Sys->FD, drained: chan of int): (ref Sys->FD, ref Out)
{
	p := array[2] of ref Sys->FD;
	if (sys->pipe(p) < 0)
		return (fd, ref Out(0));	# as good as it can be
	o := ref Out(0);
	in := chan of array of byte;
	spawn outreader(p[1], in);
	spawn outqueue(fd, in, o, drained);
	return (p[0], o);
}

outreader(fd: ref Sys->FD, in: chan of array of byte)
{
	buf := array[Styx->DEFMSIZE] of byte;
	while ((n := sys->read(fd, buf, len buf)) > 0) {
		a := array[n] of byte;
		a[0:] = buf[0:n];
		in <-= a;
	}
	in <-= nil;
}

outqueue(fd: ref Sys->FD, in: chan of array of byte, o: ref Out, drained: chan of int)
{
	wc := chan of array of byte;
	done := chan[1] of int;
	pidc := chan of int;
	spawn outwriter(fd, wc, done, pidc);
	fd = nil;
	pid := <-pidc;
	h, t: list of array of byte;	# t is the later, last first
	busy := 0;		# bytes being written
	tmo := chan[1] of int;
	eof := 0;
	while (!eof || busy || h != nil || t != nil) {
		if (!busy) {
			if (h == nil)
				for (; t != nil; t = tl t)
					h = hd t :: h;
			if (h != nil) {
				a := hd h;
				h = tl h;
				busy = len a;
				wc <-= a;
			}
		}
		alt {
		a := <-in =>
			if (a == nil) {
				eof = 1;
				if (busy || t != nil)
					spawn timer(LINGER, tmo);
			} else {
				o.held += len a;
				t = a :: t;
			}
		<-done =>
			o.held -= busy;
			busy = 0;
			alt {
			drained <-= 1 =>
				;
			* =>
				;	# it is to look already
			}
		<-tmo =>
			kill(pid);
			return;
		}
	}
	wc <-= nil;
}

outwriter(fd: ref Sys->FD, wc: chan of array of byte, done, pidc: chan of int)
{
	pidc <-= sys->pctl(0, nil);
	while ((a := <-wc) != nil) {
		{
			sys->write(fd, a, len a);
		} exception {
		"write on closed pipe" =>
			;
		}
		done <-= 1;
	}
}

timer(ms: int, c: chan of int)
{
	sys->sleep(ms);
	c <-= 1;
}

kill(pid: int)
{
	fd := sys->open("#p/" + string pid + "/ctl", Sys->OWRITE);
	if (fd != nil)
		sys->fprint(fd, "kill");
}

dirgen(nil: ref Styxserver, nil: ref Styxlib->Chan,
				nil: array of Dirtab, s: int): (int, Sys->Dir)
{
	d: Sys->Dir;
	ll := locks;
	for (i := 0; i < s && ll != nil; i++)
		ll = tl ll;
	if (ll == nil)
		return (-1, d);
	return (1, (hd ll).d);
}
		
handletmsg(srv:  ref Styxserver, gm: ref Tmsg, uproc: Uproc): int
{
{
	if (gm == nil)
		gm = ref Tmsg.Readerror(-1, "eof");
	if(verbose)
		sys->print("<- %s\n", gm.text());
	pick m := gm {
	Readerror =>
		release(srv);
		if (m.error != "eof")
			sys->fprint(stderr, "lockfs: read error: %s\n", m.error);
		return -1;
	Version =>
		# begins the connection again: nothing of it is kept
		release(srv);
		srv.devversion(m);
	Auth =>
		srv.devauth(m);
	Walk =>
		c := fid2chan(srv, m.fid);
		if (c.open) {
			reply(srv, ref Rmsg.Error(m.tag, Eopen));
			break;
		}
		cc := ref *c;
		qids := array[len m.names] of Sys->Qid;
		err: string;
		for (i := 0; i < len m.names; i++) {
			if ((cc.qid.qtype & Sys->QTDIR) == 0) {
				err = Enotdir;
				break;
			}
			if (m.names[i] != "..") {	# it's just one level
				l := name2lock(m.names[i]);
				if (l == nil) {
					err = Enotfound;
					break;
				}
				cc.qid = l.d.qid;
				cc.path = l.d.name;
			}
			qids[i] = cc.qid;
		}
		if (err != nil) {
			if (i == 0)
				reply(srv, ref Rmsg.Error(m.tag, err));
			else
				reply(srv, ref Rmsg.Walk(m.tag, qids[0:i]));
			break;
		}
		if(m.newfid != m.fid){
			nc := srv.clone(cc, m.newfid);
			if(nc == nil){
				reply(srv, ref Rmsg.Error(m.tag, Einuse));
				break;
			}
		}else{
			if ((l := qid2lock(c.qid)) != nil)
				l.waitq.drop(c);
			c.qid = cc.qid;
			c.path = cc.path;
		}
		reply(srv, ref Rmsg.Walk(m.tag, qids));
	Open =>
		c := fid2chan(srv, m.fid);
		if (c.open) {
			reply(srv, ref Rmsg.Error(m.tag, Eopen));
			break;
		}
		if (c.qid.qtype & Sys->QTDIR) {
			if (m.mode != Sys->OREAD) {
				reply(srv, ref Rmsg.Error(m.tag, Eperm));
				break;
			}
			c.open = 1;
			c.mode = Sys->OREAD;
			reply(srv, ref Rmsg.Open(m.tag, c.qid, Styx->DEFIOUNIT));
			break;
		}
		if (m.mode & Sys->ORCLOSE) {
			reply(srv, ref Rmsg.Error(m.tag, Eperm));
			break;
		}
		l := qid2lock(c.qid);
		if (l == nil) {
			reply(srv, ref Rmsg.Error(m.tag, Enotfound));
			break;
		}
		if (l.waitq.waits(c)) {
			# two opens of one fid would be two locks and one close
			reply(srv, ref Rmsg.Error(m.tag, Eopen));
			break;
		}
		req := ref Openreq(srv, m.tag, m.mode, c, uproc);
		if (l.fd == nil || (!writes(m.mode) && l.writers == 0))
			openlockfile(l, req);
		else
			l.waitq.put(req);
		req = nil;
	Create =>
		c := fid2chan(srv, m.fid);
		if (c.open) {
			reply(srv, ref Rmsg.Error(m.tag, Eopen));
			break;
		}
		if ((c.qid.qtype & Sys->QTDIR) == 0) {
			reply(srv, ref Rmsg.Error(m.tag, Enotdir));
			break;
		}
		if ((m.perm & Sys->DMDIR) || (m.mode & Sys->ORCLOSE)) {
			reply(srv, ref Rmsg.Error(m.tag, Eperm));
			break;
		}
		if ((err := newname(m.name)) != nil) {
			reply(srv, ref Rmsg.Error(m.tag, err));
			break;
		}
		fd: ref Sys->FD;
		(fd, err) = create(uproc, lockdir + "/" + m.name, m.mode, m.perm);
		if (fd == nil) {
			reply(srv, ref Rmsg.Error(m.tag, err));
			break;
		}
		(ok, d) := sys->fstat(fd);
		if (ok == -1) {
			reply(srv, ref Rmsg.Error(m.tag, sys->sprint("%r")));
			break;
		}
		l := ref Lockfile(ref Lockqueue, fd, 0, 0, d);
		l.d.qid = (maxqidpath++, 0, Sys->QTFILE);
		l.d.mtime = l.d.atime = now();
		if (writes(m.mode))
			l.writers = 1;
		else
			l.readers = 1;
		locks = l :: locks;
		c.qid = l.d.qid;
		c.path = l.d.name;
		c.open = 1;
		c.mode = m.mode;
		reply(srv, ref Rmsg.Create(m.tag, c.qid, Styx->DEFIOUNIT));
	Read =>
		c := fid2chan(srv, m.fid);
		if (!c.open || (c.mode & 3) == Sys->OWRITE) {
			reply(srv, ref Rmsg.Error(m.tag, Enotopen));
			break;
		}
		if (c.qid.qtype & Sys->QTDIR)
			srv.devdirread(m, devgen, nil);
		else {
			l := qid2lock(c.qid);
			if (l == nil)
				reply(srv, ref Rmsg.Error(m.tag, Enotfound));
			else {
				count := m.count;
				if (count < 0 || count > srv.msize - Styx->IOHDRSZ)
					count = srv.msize - Styx->IOHDRSZ;
				d := array[count] of byte;
				n := sys->pread(l.fd, d, count, m.offset);
				if (n < 0)
					reply(srv, ref Rmsg.Error(m.tag, sys->sprint("%r")));
				else {
					reply(srv, ref Rmsg.Read(m.tag, d[0:n]));
					l.d.atime = now();
				}
			}
		}
	Write =>
		c := fid2chan(srv, m.fid);
		if (c.qid.qtype & Sys->QTDIR) {
			reply(srv, ref Rmsg.Error(m.tag, Eperm));
			break;
		}
		if (!c.open || (c.mode & 3) != Sys->OWRITE && (c.mode & 3) != Sys->ORDWR) {
			reply(srv, ref Rmsg.Error(m.tag, Enotopen));
			break;
		}
		l := qid2lock(c.qid);
		if (l == nil) {
			reply(srv, ref Rmsg.Error(m.tag, Enotfound));
			break;
		}
		n := sys->pwrite(l.fd, m.data, len m.data, m.offset);
		if (n < 0)
			reply(srv, ref Rmsg.Error(m.tag, sys->sprint("%r")));
		else {
			reply(srv, ref Rmsg.Write(m.tag, n));
			nlength := m.offset + big n;
			if (nlength > l.d.length)
				l.d.length = nlength;
			l.d.mtime = now();
			l.d.qid.vers++;
		}
	Clunk =>
		c := srv.devclunk(m);
		if (c != nil)
			closed(c);
	Flush =>
		for (ll := locks; ll != nil; ll = tl ll)
			(hd ll).waitq.flush(srv, m.oldtag);
		reply(srv, ref Rmsg.Flush(m.tag));
	Stat =>
		srv.devstat(m, devgen, nil);
	Remove =>
		c := fid2chan(srv, m.fid);
		srv.chanfree(c);
		closed(c);
		if (c.qid.qtype & Sys->QTDIR) {
			reply(srv, ref Rmsg.Error(m.tag, Eperm));
			break;
		}
		l := qid2lock(c.qid);
		if (l == nil) {
			reply(srv, ref Rmsg.Error(m.tag, Enotfound));
			break;
		}
		if (l.fd != nil) {
			reply(srv, ref Rmsg.Error(m.tag, Elocked));
			break;
		}
		if ((err := remove(uproc, lockdir + "/" + l.d.name)) != nil) {
			reply(srv, ref Rmsg.Error(m.tag, err));
			break;
		}
		ll: list of ref Lockfile;
		for (; locks != nil; locks = tl locks)
			if (hd locks != l)
				ll = hd locks :: ll;
		locks = ll;
		reply(srv, ref Rmsg.Remove(m.tag));
	Wstat =>
		c := fid2chan(srv, m.fid);
		if (c.qid.qtype & Sys->QTDIR) {
			reply(srv, ref Rmsg.Error(m.tag, Eperm));
			break;
		}
		l := qid2lock(c.qid);
		if (l == nil) {
			reply(srv, ref Rmsg.Error(m.tag, Enotfound));
			break;
		}
		name := l.d.name;
		err: string;
		if (m.stat.name != nil && m.stat.name != name) {
			name = m.stat.name;
			err = newname(name);
		}
		# its length is its contents, which are the writer's
		if (err == nil && m.stat.length != big ~0 && m.stat.length != l.d.length
		    && !(c.open && writes(c.mode)) && l.fd != nil)
			err = Elocked;
		if (err == nil)
			err = wstat(uproc, lockdir + "/" + l.d.name, m.stat);
		if (err != nil) {
			reply(srv, ref Rmsg.Error(m.tag, err));
			break;
		}
		(ok, d) := sys->stat(lockdir + "/" + name);
		if (ok == -1) {
			reply(srv, ref Rmsg.Error(m.tag, sys->sprint("%r")));
			break;
		}
		d.qid = l.d.qid;
		l.d = d;
		reply(srv, ref Rmsg.Wstat(m.tag));
	Attach =>
		srv.devattach(m);
	}
	return 0;
}
exception e{
	"panic:*" =>
		sys->fprint(stderr, "lockfs: %s\n", e);
		reply(srv, ref Rmsg.Error(gm.tag, e[len "panic:":]));
		return 0;
	"*" =>
		# one client's request does not end the others' server
		sys->fprint(stderr, "lockfs: %s\n", e);
		return 0;
}
}

# A client that has gone may have closed the pipe a reply is written to.
reply(srv: ref Styxserver, m: ref Rmsg)
{
	{
		srv.reply(m);
	} exception {
	"*" =>
		;
	}
}

# whether an open with mode may change the file
writes(mode: int): int
{
	m := mode & 3;
	return m == Sys->OWRITE || m == Sys->ORDWR || (mode & Sys->OTRUNC) != 0;
}

# why name cannot be a new file's in the directory; nil if it can.
# It is put after the directory's to make a path, so must be one name.
newname(name: string): string
{
	if (name == nil || name == "." || name == "..")
		return Ebadname;
	for (i := 0; i < len name; i++)
		if (name[i] == '/' || name[i] == 0)
			return Ebadname;
	if (name2lock(name) != nil)
		return Eexists;
	(ok, nil) := sys->stat(lockdir + "/" + name);
	if (ok != -1)		# made since lockfs began: a create would empty it
		return Eexists;
	return nil;
}

name2lock(name: string): ref Lockfile
{
	for (ll := locks; ll != nil; ll = tl ll)
		if ((hd ll).d.name == name)
			return hd ll;
	return nil;
}

# c is a fid no more: give up what it holds and what it waits for
closed(c: ref Chan)
{
	l := qid2lock(c.qid);
	if (l == nil)
		return;
	l.waitq.drop(c);
	if (c.open) {
		c.open = 0;
		unlocked(l);
	}
}

# all of a connection's fids
release(srv: ref Styxserver)
{
	cl := srv.chanlist();
	# first what they wait for, so that no lock is given to them
	for (ll := locks; ll != nil; ll = tl ll)
		(hd ll).waitq.flush(srv, -1);
	for (; cl != nil; cl = tl cl) {
		srv.chanfree(hd cl);
		closed(hd cl);
	}
}

unlocked(l: ref Lockfile)
{
	if (l.readers > 0)
		l.readers--;
	else
		l.writers--;
	if (l.readers > 0)
		return;

	l.fd = nil;

	# unblock all readers at the head of the queue.
	# XXX should we queuejump other readers?
	while ((nreq := l.waitq.peek()) != nil && l.writers == 0) {
		if (writes(nreq.omode) && l.readers > 0)
			break;
		l.waitq.get();
		openlockfile(l, nreq);
	}
}

openlockfile(l: ref Lockfile, req: ref Openreq): int
{
	(fd, err) := open(req.uproc, lockdir + "/" + l.d.name, req.omode);
	if (fd == nil) {
		reply(req.srv, ref Rmsg.Error(req.tag, err));
		return -1;
	}
	l.fd = fd;
	req.c.open = 1;
	req.c.mode = req.omode;
	if (req.omode & Sys->OTRUNC)
		l.d.length = big 0;
	if (writes(req.omode))
		l.writers++;
	else
		l.readers++;
	reply(req.srv, ref Rmsg.Open(req.tag, l.d.qid, Styx->DEFIOUNIT));
	return 0;
}

qid2lock(q: Sys->Qid): ref Lockfile
{
	for (ll := locks; ll != nil; ll = tl ll)
		if ((hd ll).d.qid.path == q.path)
			return hd ll;
	return nil;
}

lockinit()
{
	fd := sys->open(lockdir, Sys->OREAD);
	if (fd == nil)
		return;

	lockl: list of ref Lockfile;
	# XXX if O(n²) behaviour is a problem, use Readdir module
	for(;;){
		(n, e) := sys->dirread(fd);
		if(n <= 0)
			break;
		for (i := 0; i < n; i++) {
			for (l := lockl; l != nil; l = tl l)
				if ((hd l).d.name == e[i].name)
					break;
			if (l == nil) {
				e[i].qid = (maxqidpath++, 0, Sys->QTFILE);
				lockl = ref Lockfile(ref Lockqueue, nil, 0, 0, e[i]) :: lockl;
			}
		}
	}
	# remove all directories from list
	for (locks = nil; lockl != nil; lockl = tl lockl)
		if (((hd lockl).d.mode & Sys->DMDIR) == 0)
			locks = hd lockl :: locks;
}


fid2chan(srv: ref Styxserver, fid: int): ref Chan
{
	c := srv.fidtochan(fid);
	if (c == nil)
		raise "panic:bad fid";
	return c;
}

Lockqueue.put(q: self ref Lockqueue, s: ref Openreq)
{
        q.t = s :: q.t;
}

Lockqueue.get(q: self ref Lockqueue): ref Openreq
{
        s: ref Openreq;
        if(q.h == nil)
                (q.h, q.t) = (revrqlist(q.t), nil);

        if(q.h != nil)
                (s, q.h) = (hd q.h, tl q.h);

        return s;
}

Lockqueue.peek(q: self ref Lockqueue): ref Openreq
{
	s := q.get();
	if (s != nil)
		q.h = s :: q.h;
	return s;
}

doflush(l: list of ref Openreq, srv: ref Styxserver, tag: int): list of ref Openreq
{
	oldl := l;
	nl: list of ref Openreq;
	doneone := 0;
	while (l != nil) {
		oreq := hd l;
		if (oreq.srv != srv || (tag != -1 && oreq.tag != tag))
			nl = oreq :: nl;
		else
			doneone = 1;
		l = tl l;
	}
	if (doneone)
		return revrqlist(nl);
	else
		return oldl;
}

Lockqueue.flush(q: self ref Lockqueue, srv: ref Styxserver, tag: int)
{
	q.h = doflush(q.h, srv, tag);
	q.t = doflush(q.t, srv, tag);
}

# take out what waits for c to be open
Lockqueue.drop(q: self ref Lockqueue, c: ref Chan)
{
	nl: list of ref Openreq;
	while ((r := q.get()) != nil)
		if (r.c != c)
			nl = r :: nl;
	q.t = nl;
}

Lockqueue.waits(q: self ref Lockqueue, c: ref Chan): int
{
	for (l := q.h; l != nil; l = tl l)
		if ((hd l).c == c)
			return 1;
	for (l = q.t; l != nil; l = tl l)
		if ((hd l).c == c)
			return 1;
	return 0;
}

# or inline
revrqlist(ls: list of ref Openreq) : list of ref Openreq
{
        rs: list of ref Openreq;
        while(ls != nil){
                rs = hd ls :: rs;
                ls = tl ls;
        }
        return rs;
}

# addr should be, e.g. tcp!*!2345
listener(addr: string, ch: chan of (ref Sys->FD, string, Uproc),
		sync: chan of (int, string), algs: list of string)
{
	addr = dial->netmkaddr(addr, "tcp", "33234");
	c := dial->announce(addr);
	if (c == nil) {
		sync <-= (-1, sys->sprint("cannot anounce on %s: %r", addr));
		return;
	}
	authslots = chan[MAXAUTH] of int;
	statfd := sys->open(c.dir + "/status", Sys->OREAD);
	wait := 0;
	sync <-= (sys->pctl(0, nil), nil);
	for (;;) {
		nc := dial->listen(c);
		if (nc == nil) {
			e := sys->sprint("%r");
			if(stillannounced(statfd)){
				if(wait == 0){
					sys->fprint(stderr, "lockfs: cannot take a call, trying again: %s\n", e);
					wait = 50;
				}
				if((wait *= 2) > 1000)
					wait = 1000;
				sys->sleep(wait);
				continue;
			}
			ch <-= (nil, "listen failed: " + e, nil);
			return;
		}
		wait = 0;
		dfd := sys->open(nc.dir + "/data", Sys->ORDWR);
		if (dfd != nil) {
			if (algs == nil)
				ch <-= (dfd, nil, nil);
			else alt {
			authslots <-= 1 =>
				spawn authenticator(dfd, nc.cfd, ch, algs);
			* =>
				sys->fprint(nc.cfd, "hangup");
			}
		}
	}
}

# A call that cannot be taken is not the end of the service: as in
# listen(1), while the address is still announced (statfd is its status
# file, opened when it was, as there may be no descriptor for it now) the
# next is tried after a rest.
stillannounced(statfd: ref Sys->FD): int
{
	if(statfd == nil)
		return 0;
	buf := array[256] of byte;
	n := sys->pread(statfd, buf, len buf, big 0);
	if(n <= 0)
		return 0;
	(nil, f) := sys->tokenize(string buf[0:n], " \t\n");
	for(; f != nil; f = tl f)
		case hd f {
		"Announced" or "Listen" or "Open" =>
			return 1;
		}
	return 0;
}

# a client that does not finish authenticating is hung up on
authtimer(cfd: ref Sys->FD, pidc: chan of int, done: chan of int)
{
	pidc <-= sys->pctl(0, nil);
	sys->sleep(AUTHTIME);
	alt {
	done <-= 1 =>
		sys->fprint(cfd, "hangup");
	* =>
		;
	}
}

# authenticate a connection, setting the user id appropriately,
# and then act as a server, performing file operations
# on behalf of the central process.
authenticator(dfd, cfd: ref Sys->FD, ch: chan of (ref Sys->FD, string, Uproc), algs: list of string)
{
	pidc := chan of int;
	done := chan[1] of int;
	spawn authtimer(cfd, pidc, done);
	cfd = nil;
	pid := <-pidc;
	(fd, err) := auth->server(algs, authinfo, dfd, 1);
	alt {
	done <-= 1 =>
		kill(pid);
	* =>
		;	# its time was up
	}
	<-authslots;
	if (fd == nil) {
		if (verbose)
			sys->fprint(stderr, "lockfs: authentication failed: %s\n", err);
		return;
	}
	uproc := chan of (ref Ureq, chan of (ref Sys->FD, string));
	ch <-= (fd, err, uproc);
	for (;;) {
		(req, reply) := <-uproc;
		if (req == nil)
			exit;
		reply <-= doreq(req);
	}
}

create(uproc: Uproc, file: string, omode: int, perm: int): (ref Sys->FD, string)
{
	return proxydoreq(uproc, ref Ureq.Create(file, omode, perm));
}

open(uproc: Uproc, file: string, omode: int): (ref Sys->FD, string)
{
	return proxydoreq(uproc, ref Ureq.Open(file, omode));
}

remove(uproc: Uproc, file: string): string
{
	return proxydoreq(uproc, ref Ureq.Remove(file)).t1;
}

wstat(uproc: Uproc, file: string, d: Sys->Dir): string
{
	return proxydoreq(uproc, ref Ureq.Wstat(file, d)).t1;
}

proxydoreq(uproc: Uproc, req: ref Ureq): (ref Sys->FD, string)
{
	if (uproc == nil)
		return doreq(req);
	reply := chan of (ref Sys->FD, string);
	uproc <-= (req, reply);
	return <-reply;
}

doreq(greq: ref Ureq): (ref Sys->FD, string)
{
	fd: ref Sys->FD;
	err: string;
	pick req := greq {
	Open =>
		if ((fd = sys->open(req.fname, req.omode)) == nil)
			err = sys->sprint("%r");
	Create =>
		if ((fd = sys->create(req.fname, req.omode, req.perm)) == nil)
			err = sys->sprint("%r");
	Remove =>
		if (sys->remove(req.fname) == -1)
			err = sys->sprint("%r");
	Wstat =>
		if (sys->wstat(req.fname, req.dir) == -1)
			err = sys->sprint("%r");
	}
	return (fd, err);
}

user(): string
{
	fd := sys->open("/dev/user", sys->OREAD);
	if(fd == nil){
		sys->fprint(stderr, "lockfs: can't open /dev/user: %r\n");
		raise "fail:no user";
	}

	buf := array[Sys->NAMEMAX] of byte;
	n := sys->read(fd, buf, len buf);
	if(n < 0) {
		sys->fprint(stderr, "lockfs: failed to read /dev/user: %r\n");
		raise "fail:no user";
	}

	return string buf[0:n];	
}

now(): int
{
	buf := array[128] of byte;
	sys->seek(timefd, big 0, 0);
	if ((n := sys->read(timefd, buf, len buf)) < 0)
		return 0;
	return int (big string buf[0:n] / big 1000000);
}
