implement Pipefs;

#
# a file system above a directory, its files read and written through commands.
#
# reading: the command runs at open with the file as its standard input,
# its output kept in a temporary file, so that it can be read at any offset.
# writing: the command runs from the first write, with the file as its standard
# output, and has ended when the file is closed.
#

include "sys.m";
	sys: Sys;
	FD, Qid: import sys;

include "draw.m";

include "styx.m";
	styx: Styx;
	Rmsg, Tmsg: import styx;

include "sh.m";
	sh: Sh;

include "arg.m";

Pipefs: module
{
	init: fn(nil: ref Draw->Context, nil: list of string);
};

Maxmsg: con 64*1024 + Styx->IOHDRSZ;

Efid: con "unknown fid";
Einuse: con "fid in use";
Enotopen: con "file not open for that";
Eopen: con "file already open";

Fid: adt {
	fid:	int;
	path:	string;	# in the original name space
	qid:	Qid;	# as we number it
	lk:	chan of int;
	mode:	int;	# -1 if not open
	remove:	int;	# at clunk
	# a directory
	ents:	array of array of byte;
	nent:	int;
	doff:	big;
	# a file, reading
	tfd:	ref FD;
	# a file, writing
	ofd:	ref FD;	# the original, until the command has it
	fresh:	int;	# it was made or emptied: write it, though nothing is written to us
	win:	ref FD;
	done:	chan of int;
};

Req: adt {
	tag:	int;
	flushed:	int;
	pgrp:	int;	# of a command its answer waits for
};

root: string;
rcmd, wcmd: string;
srvfd: ref FD;
msize := Maxmsg;
lock: chan of int;	# holds what follows
fids := array[64] of list of ref Fid;
reqs: list of ref Req;
qids := array[256] of list of (int, int, big, big);
nextqid := big 1;
ntemp := 0;

init(nil: ref Draw->Context, argv: list of string)
{
	sys = load Sys Sys->PATH;
	if((styx = load Styx Styx->PATH) == nil)
		fatal("can't load " + Styx->PATH);
	if((sh = load Sh Sh->PATH) == nil)
		fatal("can't load " + Sh->PATH);
	if((arg := load Arg Arg->PATH) == nil)
		fatal("can't load " + Arg->PATH);

	arg->init(argv);
	arg->setusage("pipefs [-a|-b] [-c] [-r command] [-w command] dir mountpoint");
	mntopt := Sys->MREPL;
	copt := 0;
	while((c := arg->opt()) != 0)
		case c {
		'a' =>	mntopt = Sys->MAFTER;
		'b' =>	mntopt = Sys->MBEFORE;
		'c' =>	copt = 1;
		'r' =>	rcmd = arg->earg();
		'w' =>	wcmd = arg->earg();
		* =>	arg->usage();
		}
	argv = arg->argv();
	if(len argv != 2 || rcmd == nil && wcmd == nil)
		arg->usage();
	if(copt)
		mntopt |= Sys->MCREATE;
	if(rcmd == nil)
		rcmd = "/dis/cat.dis";
	if(wcmd == nil)
		wcmd = "/dis/cat.dis";
	root = hd argv;
	mntpt := hd tl argv;
	(ok, d) := sys->stat(root);
	if(ok < 0)
		fatal("can't stat " + root);
	if((d.mode & Sys->DMDIR) == 0){
		sys->werrstr("not a directory");
		fatal(root);
	}
	if(root[0] != '/' && root[0] != '#')
		root = "./" + root;

	styx->init();
	lock = chan[1] of int;
	p := array[2] of ref FD;
	if(sys->pipe(p) < 0)
		fatal("can't make a pipe");
	srvfd = p[1];
	sync := chan of int;
	spawn serve(sync);
	<-sync;
	p[1] = nil;
	srvfd = nil;
	sync <-= 1;
	if(sys->mount(p[0], nil, mntpt, mntopt, nil) < 0)
		fatal("can't mount on " + mntpt);
}

serve(sync: chan of int)
{
	# a name space without our own mount in it: that may cover the directory we read
	infd := srvfd.fd;
	sys->pctl(Sys->FORKNS | Sys->NEWPGRP | Sys->NEWFD, 0 :: 1 :: 2 :: infd :: nil);
	sync <-= 1;
	<-sync;
	srvfd = sys->fildes(infd);
	fd := srvfd;
Conversation:
	while((t := Tmsg.read(fd, msize)) != nil){
		pick m := t {
		Readerror =>
			sys->fprint(sys->fildes(2), "pipefs: %s\n", m.error);
			break Conversation;
		Version =>
			clunkall();
			n := m.msize;
			if(n > Maxmsg)
				n = Maxmsg;
			if(n < 256){
				send(ref Rmsg.Error(t.tag, "message size too small"));
				continue;
			}
			msize = n;
			v := "unknown";
			if(len m.version >= 6 && m.version[0:6] == Styx->VERSION)
				v = Styx->VERSION;
			send(ref Rmsg.Version(t.tag, msize, v));
		Flush =>
			flush(m);
		* =>
			r := ref Req(t.tag, 0, 0);
			lock <-= 1;
			reqs = r :: reqs;
			<-lock;
			spawn request(t, r);
		}
	}
	clunkall();
}

clunkall()
{
	lock <-= 1;
	all := fids;
	fids = array[len all] of list of ref Fid;
	<-lock;
	for(i := 0; i < len all; i++)
		for(; all[i] != nil; all[i] = tl all[i])
			spawn drop(hd all[i]);
}

drop(f: ref Fid)
{
	f.lk <-= 1;
	clunk(f);
	<-f.lk;
}

flush(m: ref Tmsg.Flush)
{
	lock <-= 1;
	pgrp := 0;
	for(l := reqs; l != nil; l = tl l)
		if((hd l).tag == m.oldtag && !(hd l).flushed){
			(hd l).flushed = 1;
			pgrp = (hd l).pgrp;
		}
	send(ref Rmsg.Flush(m.tag));
	<-lock;
	if(pgrp != 0)
		killgrp(pgrp);
}

killgrp(pid: int)
{
	fd := sys->open("/prog/" + string pid + "/ctl", Sys->OWRITE);
	if(fd != nil)
		sys->fprint(fd, "killgrp");
}

send(r: ref Rmsg)
{
	{
		b := r.pack();
		if(b == nil)
			b = (ref Rmsg.Error(r.tag, "cannot pack reply")).pack();
		sys->write(srvfd, b, len b);
	}exception{
	"write on closed pipe" =>
		;
	}
}

request(t: ref Tmsg, q: ref Req)
{
	r: ref Rmsg;
	err: string;
	{
		(r, err) = answer(t, q);
	}exception e {
	"*" =>
		err = e;
	}
	if(err != nil)
		r = ref Rmsg.Error(t.tag, err);
	lock <-= 1;
	nl: list of ref Req;
	for(l := reqs; l != nil; l = tl l)
		if(hd l != q)
			nl = hd l :: nl;
	reqs = nl;
	if(!q.flushed)
		send(r);
	<-lock;
}

syserr(): string
{
	return sys->sprint("%r");
}

getfid(fid: int): ref Fid
{
	lock <-= 1;
	for(l := fids[(fid & 16r7fffffff) % len fids]; l != nil; l = tl l)
		if((hd l).fid == fid)
			break;
	<-lock;
	if(l == nil)
		return nil;
	return hd l;
}

newfid(fid: int, path: string, qid: Qid): ref Fid
{
	f := ref Fid;
	f.fid = fid;
	f.path = path;
	f.qid = qid;
	f.lk = chan[1] of int;
	f.mode = -1;
	h := (fid & 16r7fffffff) % len fids;
	lock <-= 1;
	for(l := fids[h]; l != nil; l = tl l)
		if((hd l).fid == fid)
			break;
	if(l == nil)
		fids[h] = f :: fids[h];
	else
		f = nil;
	<-lock;
	return f;
}

delfid(f: ref Fid)
{
	h := (f.fid & 16r7fffffff) % len fids;
	nl: list of ref Fid;
	lock <-= 1;
	for(l := fids[h]; l != nil; l = tl l)
		if(hd l != f)
			nl = hd l :: nl;
	fids[h] = nl;
	<-lock;
}

# files of several devices can be under one directory, with qids alike
mapqid(d: Sys->Dir): Qid
{
	h := (int d.qid.path ^ d.dev) & (len qids - 1);
	lock <-= 1;
	for(l := qids[h]; l != nil; l = tl l){
		(dtype, dev, path, nil) := hd l;
		if(path == d.qid.path && dtype == d.dtype && dev == d.dev)
			break;
	}
	if(l == nil){
		qids[h] = (d.dtype, d.dev, d.qid.path, nextqid++) :: qids[h];
		l = qids[h];
	}
	<-lock;
	return Qid((hd l).t3, d.qid.vers, d.qid.qtype);
}

stat(path: string): (string, Sys->Dir)
{
	(ok, d) := sys->stat(path);
	if(ok < 0)
		return (syserr(), d);
	d.qid = mapqid(d);
	return (nil, d);
}

answer(t: ref Tmsg, q: ref Req): (ref Rmsg, string)
{
	pick m := t {
	Auth =>
		return (nil, "authentication not required");
	Attach =>
		(err, d) := stat(root);
		if(err != nil)
			return (nil, err);
		if(newfid(m.fid, root, d.qid) == nil)
			return (nil, Einuse);
		return (ref Rmsg.Attach(m.tag, d.qid), nil);
	}

	fid := Styx->NOFID;
	pick m := t {
	Walk =>	fid = m.fid;
	Open =>	fid = m.fid;
	Create =>	fid = m.fid;
	Read =>	fid = m.fid;
	Write =>	fid = m.fid;
	Clunk =>	fid = m.fid;
	Remove =>	fid = m.fid;
	Stat =>	fid = m.fid;
	Wstat =>	fid = m.fid;
	}
	f := getfid(fid);
	if(f == nil)
		return (nil, Efid);
	pick m := t {
	Read =>
		if(f.tfd != nil){	# several at once
			if(m.offset < big 0)
				return (nil, "bad offset");
			b := array[iocount(m.count)] of byte;
			n := sys->pread(f.tfd, b, len b, m.offset);
			if(n < 0)
				return (nil, syserr());
			return (ref Rmsg.Read(m.tag, b[0:n]), nil);
		}
	Stat =>		# not held up by a write
		(err, d) := stat(f.path);
		if(err != nil)
			return (nil, err);
		return (ref Rmsg.Stat(m.tag, d), nil);
	}
	f.lk <-= 1;
	r: ref Rmsg;
	err: string;
	{
		(r, err) = fidreq(f, t, q);
	}exception e {
	"*" =>
		err = e;
	}
	<-f.lk;
	return (r, err);
}

iocount(n: int): int
{
	if(n < 0 || n > msize - Styx->IOHDRSZ)
		return msize - Styx->IOHDRSZ;
	return n;
}

fidreq(f: ref Fid, t: ref Tmsg, q: ref Req): (ref Rmsg, string)
{
	pick m := t {
	Walk =>
		return walk(f, m);
	Open =>
		if(f.mode != -1)
			return (nil, Eopen);
		if((err := open(f, m.mode, q)) != nil)
			return (nil, err);
		return (ref Rmsg.Open(m.tag, f.qid, 0), nil);
	Create =>
		if(f.mode != -1)
			return (nil, Eopen);
		if((err := create(f, m, q)) != nil)
			return (nil, err);
		return (ref Rmsg.Create(m.tag, f.qid, 0), nil);
	Read =>
		if(f.mode == -1 || (f.qid.qtype & Sys->QTDIR) == 0)
			return (nil, Enotopen);
		return dirread(f, m);
	Write =>
		if(f.ofd == nil && f.win == nil)
			return (nil, Enotopen);
		if(len m.data == 0)	# would be end of file to the command
			return (ref Rmsg.Write(m.tag, 0), nil);
		if(f.win == nil && (err := startwrite(f, m.offset)) != nil)
			return (nil, err);
		n := sys->write(f.win, m.data, len m.data);
		if(n < 0)
			return (nil, syserr());
		return (ref Rmsg.Write(m.tag, n), nil);
	Clunk =>
		delfid(f);
		if((err := clunk(f)) != nil)
			return (nil, err);
		return (ref Rmsg.Clunk(m.tag), nil);
	Remove =>
		delfid(f);
		f.remove = 0;
		clunk(f);
		if(sys->remove(f.path) < 0)
			return (nil, syserr());
		return (ref Rmsg.Remove(m.tag), nil);
	Wstat =>
		if(badname(m.stat.name) && m.stat.name != nil)
			return (nil, "bad file name");
		if(sys->wstat(f.path, m.stat) < 0)
			return (nil, syserr());
		if(m.stat.name != nil && f.path != root)
			f.path = parent(f.path) + "/" + m.stat.name;
		return (ref Rmsg.Wstat(m.tag), nil);
	}
	return (nil, "unknown message");
}

badname(s: string): int
{
	if(s == nil || s == "." || s == "..")
		return 1;
	for(i := 0; i < len s; i++)
		if(s[i] == '/')
			return 1;
	return 0;
}

# of a path below the root
parent(path: string): string
{
	for(i := len path - 1; i > len root; i--)
		if(path[i] == '/')
			break;
	return path[0:i];
}

walk(f: ref Fid, m: ref Tmsg.Walk): (ref Rmsg, string)
{
	if(f.mode != -1)
		return (nil, Eopen);
	path := f.path;
	qid := f.qid;
	r := array[len m.names] of Qid;
	for(i := 0; i < len m.names; i++){
		n := m.names[i];
		err: string;
		d: Sys->Dir;
		npath := path;
		if((qid.qtype & Sys->QTDIR) == 0)
			err = "not a directory";
		else if(n == ".."){
			if(path != root)
				npath = parent(path);
		}else if(badname(n))
			err = "file does not exist";
		else
			npath = path + "/" + n;
		if(err == nil)
			(err, d) = stat(npath);
		if(err != nil){
			if(i == 0)
				return (nil, err);
			return (ref Rmsg.Walk(m.tag, r[0:i]), nil);
		}
		path = npath;
		qid = r[i] = d.qid;
	}
	if(m.newfid == m.fid){
		f.path = path;
		f.qid = qid;
	}else if(newfid(m.newfid, path, qid) == nil)
		return (nil, Einuse);
	return (ref Rmsg.Walk(m.tag, r), nil);
}

open(f: ref Fid, mode: int, q: ref Req): string
{
	if(f.qid.qtype & Sys->QTDIR){
		if((mode & 3) != Sys->OREAD || mode & (Sys->OTRUNC | Sys->ORCLOSE))
			return "is a directory";
		if(sys->open(f.path, Sys->OREAD) == nil)
			return syserr();
		f.mode = mode;
		return nil;
	}
	trunc := mode & Sys->OTRUNC;
	ofd: ref FD;
	if((mode & 3) == Sys->OWRITE || (mode & 3) == Sys->ORDWR || trunc){
		ofd = sys->open(f.path, Sys->OWRITE | trunc);
		if(ofd == nil)
			return syserr();
	}
	if((mode & 3) != Sys->OWRITE){
		ifd := sys->open(f.path, Sys->OREAD);
		if(ifd == nil)
			return syserr();
		(tfd, err) := readall(ifd, q);
		if(err != nil)
			return err;
		f.tfd = tfd;
	}
	if((mode & 3) == Sys->OWRITE || (mode & 3) == Sys->ORDWR){
		f.ofd = ofd;
		f.fresh = trunc;
	}
	f.mode = mode;
	f.remove = mode & Sys->ORCLOSE;
	return nil;
}

create(f: ref Fid, m: ref Tmsg.Create, q: ref Req): string
{
	if((f.qid.qtype & Sys->QTDIR) == 0)
		return "not a directory";
	if(badname(m.name))
		return "bad file name";
	path := f.path + "/" + m.name;
	fd: ref FD;
	if(m.perm & Sys->DMDIR)
		fd = sys->create(path, Sys->OREAD, m.perm);
	else
		fd = sys->create(path, Sys->OWRITE, m.perm);
	if(fd == nil)
		return syserr();
	(err, d) := stat(path);
	if(err != nil)
		return err;
	if((m.perm & Sys->DMDIR) == 0 && (m.mode & 3) != Sys->OWRITE){
		(tfd, rerr) := readall(sys->open("/dev/null", Sys->OREAD), q);
		if(rerr != nil)
			return rerr;
		f.tfd = tfd;
	}
	f.path = path;
	f.qid = d.qid;
	f.mode = m.mode;
	f.remove = m.mode & Sys->ORCLOSE;
	if((m.perm & Sys->DMDIR) == 0 && ((m.mode & 3) == Sys->OWRITE || (m.mode & 3) == Sys->ORDWR)){
		f.ofd = fd;
		f.fresh = 1;
	}
	return nil;
}

# what the reading command makes of a file
readall(ifd: ref FD, q: ref Req): (ref FD, string)
{
	if(ifd == nil)
		return (nil, syserr());
	lock <-= 1;
	n := ntemp++;
	<-lock;
	name := sys->sprint("/tmp/pipefs.%d.%d", sys->pctl(0, nil), n);
	tfd := sys->create(name, Sys->ORDWR | Sys->ORCLOSE | Sys->OEXCL, 8r600);
	if(tfd == nil)
		return (nil, sys->sprint("can't create %s: %r", name));
	(pid, done) := command(rcmd, ifd, tfd);
	lock <-= 1;
	q.pgrp = pid;
	flushed := q.flushed;
	<-lock;
	if(flushed)
		killgrp(pid);
	<-done;
	lock <-= 1;
	q.pgrp = 0;
	<-lock;
	return (tfd, nil);
}

startwrite(f: ref Fid, offset: big): string
{
	p := array[2] of ref FD;
	if(sys->pipe(p) < 0)
		return syserr();
	sys->seek(f.ofd, offset, Sys->SEEKSTART);
	(nil, f.done) = command(wcmd, p[0], f.ofd);
	f.win = p[1];
	f.ofd = nil;
	return nil;
}

# close a file, once what was written to it is there
clunk(f: ref Fid): string
{
	err: string;
	if(f.ofd != nil && f.fresh)
		err = startwrite(f, big 0);
	f.ofd = nil;
	f.tfd = nil;
	if(f.win != nil){
		f.win = nil;
		<-f.done;
	}
	f.mode = -1;
	if(f.remove)
		sys->remove(f.path);
	return err;
}

# start a command; the channel says when it has ended
command(cmd: string, in, out: ref FD): (int, chan of int)
{
	sync := chan of int;
	done := chan[1] of int;
	spawn run(cmd, in, out, sync, done);
	return (<-sync, done);
}

run(cmd: string, in, out: ref FD, sync, done: chan of int)
{
	pid := sys->pctl(Sys->NEWPGRP, nil);
	watching := chan of int;
	spawn watch(pid, watching, done);
	<-watching;
	ifd := in.fd;
	ofd := out.fd;
	sys->pctl(Sys->NEWFD, ifd :: ofd :: 2 :: nil);
	in = out = nil;
	sys->dup(ifd, 0);
	sys->dup(ofd, 1);
	if(ifd > 2)
		in = sys->fildes(ifd);
	if(ofd > 2)
		out = sys->fildes(ofd);
	in = out = nil;
	sync <-= pid;
	{
		sh->system(nil, cmd);
	}exception{
	"*" =>
		;
	}
}

# the command may be killed, and is still to be waited for
watch(pid: int, sync, done: chan of int)
{
	sys->pctl(Sys->NEWPGRP | Sys->NEWFD, nil);
	fd := sys->open("/prog/" + string pid + "/grpwait", Sys->OREAD);
	sync <-= 0;
	b := array[16] of byte;
	if(fd != nil)
		sys->read(fd, b, len b);
	done <-= 1;
}

dirread(f: ref Fid, m: ref Tmsg.Read): (ref Rmsg, string)
{
	if(m.offset == big 0){
		fd := sys->open(f.path, Sys->OREAD);
		if(fd == nil)
			return (nil, syserr());
		l: list of array of byte;
		for(;;){
			(n, d) := sys->dirread(fd);
			if(n < 0)
				return (nil, syserr());
			if(n == 0)
				break;
			for(i := 0; i < n; i++){
				d[i].qid = mapqid(d[i]);
				l = styx->packdir(d[i]) :: l;
			}
		}
		f.ents = array[len l] of array of byte;
		for(i := len l; --i >= 0; l = tl l)
			f.ents[i] = hd l;
		f.nent = 0;
		f.doff = big 0;
	}else if(m.offset != f.doff)
		return (nil, "bad offset in directory read");
	count := iocount(m.count);
	n := 0;
	for(e := f.nent; e < len f.ents && n + len f.ents[e] <= count; e++)
		n += len f.ents[e];
	if(n == 0 && e < len f.ents)
		return (nil, "count too small for a directory entry");
	b := array[n] of byte;
	n = 0;
	for(; f.nent < e; f.nent++){
		b[n:] = f.ents[f.nent];
		n += len f.ents[f.nent];
	}
	f.doff += big n;
	return (ref Rmsg.Read(m.tag, b), nil);
}

fatal(s: string)
{
	sys->fprint(sys->fildes(2), "pipefs: %s: %r\n", s);
	raise "fail:error";
}
