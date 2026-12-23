implement Dbfs;

#
# Copyright © 1999 Vita Nuova Limited.  All rights reserved.
# Revisions copyright © 2002 Vita Nuova Holdings Limited.  All rights reserved.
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
	Enotfound, Eperm, Ebadarg: import styxservers;

include "bufio.m";
	bufio: Bufio;
	Iobuf: import bufio;

Record: adt {
	id:		int;		# file number in directory
	x:		int;		# index in file
	dirty:	int;		# modified but not written
	vers:		int;		# version
	data:		array of byte;

	new:		fn(x: array of byte): ref Record;
	print:	fn(r: self ref Record, fd: ref Sys->FD);
	qid:		fn(r: self ref Record): Sys->Qid;
};

Database: adt {
	name:	string;
	records:	array of ref Record;
	vers:		int;

	findrec:	fn(db: self ref Database, id: int): ref Record;
};

Dbfs: module
{
	init: fn(nil: ref Draw->Context, nil: list of string);
};

Qdir, Qnew, Qdata: con iota;

clockfd: ref Sys->FD;
stderr: ref Sys->FD;
database: ref Database;
user: string;
Eremoved: con "file removed";
Etoolong: con "record too long";

usage()
{
	sys->fprint(stderr, "Usage: dbfs [-a|-b|-ac|-bc] [-D] file mountpoint\n");
	raise "fail:usage";
}

nomod(s: string)
{
	sys->fprint(stderr, "dbfs: can't load %s: %r\n", s);
	raise "fail:load";
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	sys->pctl(Sys->FORKFD|Sys->NEWPGRP, nil);
	stderr = sys->fildes(2);
	styx = load Styx Styx->PATH;
	if(styx == nil)
		nomod(Styx->PATH);
	styx->init();
	styxservers = load Styxservers Styxservers->PATH;
	if(styxservers == nil)
		nomod(Styxservers->PATH);
	styxservers->init(styx);
	bufio = load Bufio Bufio->PATH;
	if(bufio == nil)
		nomod(Bufio->PATH);

	arg := load Arg Arg->PATH;
	if(arg == nil)
		nomod(Arg->PATH);
	arg->init(args);
	flags := Sys->MREPL;
	copt := 0;
	empty := 0;
	while((o := arg->opt()) != 0)
		case o {
		'a' =>	flags = Sys->MAFTER;
		'b' =>	flags = Sys->MBEFORE;
		'c' =>	copt = 1;
		'e' =>	empty = 1;
		'D' =>	styxservers->traceset(1);
		* =>		usage();
		}
	args = arg->argv();
	arg = nil;

	if(len args != 2)
		usage();
	if(copt)
		flags |= Sys->MCREATE;
	file := hd args;
	args = tl args;
	mountpt := hd args;

	df := sys->open(file, Sys->OREAD);
	if(df == nil && sys->stat(file).t0 < 0 && sys->stat(file+".new").t0 >= 0){
		# stopped between the two steps of dbsync's rename
		sys->fprint(stderr, "dbfs: %s is not there: taking %s.new, left by a change that was interrupted\n", file, file);
		if(rename(file+".new", file) < 0){
			sys->fprint(stderr, "dbfs: can't rename %s.new: %r\n", file);
			raise "fail:rename";
		}
		df = sys->open(file, Sys->OREAD);
	}
	if(df == nil && empty){
		(rc, nil) := sys->stat(file);
		if(rc < 0)
			df = sys->create(file, Sys->OREAD, 8r600);
	}
	if(df == nil){
		sys->fprint(stderr, "dbfs: can't open %s: %r\n", file);
		raise "fail:open";
	}
	(db, err) := dbread(ref Database(file, nil, 0), df);
	if(db == nil){
		sys->fprint(stderr, "dbfs: can't read %s: %s\n", file, err);
		raise "fail:dbread";
	}
	df = nil;
#	dbprint(db);
	database = db;

	sys->pctl(Sys->FORKFD, nil);

	user = rf("/dev/user");
	if(user == nil)
		user = "inferno";

	fds := array[2] of ref Sys->FD;
	if(sys->pipe(fds) < 0){
		sys->fprint(stderr, "dbfs: can't create pipe: %r\n");
		raise "fail:pipe";
	}

	navops := chan of ref Navop;
	spawn navigator(navops);

	(tchan, srv) := Styxserver.new(fds[0], Navigator.new(navops), big Qdir);
	fds[0] = nil;

	pidc := chan of int;
	spawn serveloop(tchan, srv, pidc, navops);
	<-pidc;

	if(sys->mount(fds[1], nil, mountpt, flags, nil) < 0) {
		sys->fprint(stderr, "dbfs: mount failed: %r\n");
		raise "fail:mount";
	}
}

rf(f: string): string
{
	fd := sys->open(f, Sys->OREAD);
	if(fd == nil)
		return nil;
	b := array[Sys->NAMEMAX] of byte;
	n := sys->read(fd, b, len b);
	if(n < 0)
		return nil;
	return string b[0:n];
}

readall(fd: ref Sys->FD): (array of byte, string)
{
	b := array[0] of byte;
	n := 0;
	for(;;){
		if(n == len b){
			a := array[2*n + Sys->ATOMICIO] of byte;
			a[0:] = b;
			b = a;
		}
		m := sys->read(fd, b[n:], len b - n);
		if(m < 0)
			return (nil, sys->sprint("%r"));
		if(m == 0)
			break;
		n += m;
	}
	return (b[0:n], nil);
}

dbread(db: ref Database, fd: ref Sys->FD): (ref Database, string)
{
	# as bytes: what is not UTF-8 is kept as it is
	(b, e) := readall(fd);
	if(e != nil)
		return (nil, e);

	# a record is (.+\n)*\n
	rl: list of ref Record;
	nr := 0;
	while(len b > 0){
		for(o := 0; o < len b; ){
			l := linelen(b[o:]);
			if(l == 1 && b[o] == byte '\n')
				break;
			o += l;
		}
		if(o > 0){
			d := array[o] of byte;
			d[0:] = b[0:o];
			if(d[o-1] != byte '\n'){	# the file's last newline is missing
				d = array[o+1] of byte;
				d[0:] = b[0:o];
				d[o] = byte '\n';
			}
			rl = ref Record(nr, nr, 0, 0, d) :: rl;
			nr++;
		}
		if(o < len b)
			o++;
		b = b[o:];
	}
	db.records = array[nr] of ref Record;
	for(; rl != nil; rl = tl rl)
		db.records[--nr] = hd rl;
	return (db, nil);
}

# the length of the first line, its newline included
linelen(b: array of byte): int
{
	for(i := 0; i < len b; i++)
		if(b[i] == byte '\n')
			return i+1;
	return len b;
}

#
# The file is written whole beside the old one and renamed over it: made
# anew in place, as it was, it was empty until it had all been written,
# and with the disk full there was neither the old database nor the new.
# Where that cannot be made it is still done in place, and what was there
# put back if there is no room for the new.
#
dbsync(db: ref Database): string
{
	new := db.name + ".new";
	(ok, od) := sys->stat(db.name);
	mode := 8r666;
	if(ok >= 0)
		mode = od.mode & 8r777;
	fd := sys->create(new, Sys->OWRITE, mode);
	if(fd == nil)
		return inplace(db);
	e := dbwrite(db, fd);
	if(e != nil){
		fd = nil;
		sys->remove(new);
		return e;
	}
	(nil, nd) := sys->fstat(fd);
	fd = nil;
	if(rename(new, db.name) < 0){
		# not every file system renames onto a name in use
		if(ok >= 0)
			sys->remove(db.name);
		if(rename(new, db.name) < 0)
			return sys->sprint("cannot rename %s: %r", new);
	}
	# a file bound over the name is still what the name is
	(ok, od) = sys->stat(db.name);
	if(ok < 0 || od.qid.path != nd.qid.path)
		return inplace(db);
	return nil;
}

inplace(db: ref Database): string
{
	old: array of byte;
	fd := sys->open(db.name, Sys->OREAD);
	if(fd != nil){
		e: string;
		(old, e) = readall(fd);
		if(e != nil)
			return e;
	}
	e := dbwrite(db, sys->create(db.name, Sys->OWRITE, 8r666));
	if(e != nil && len old > 0){
		fd = sys->create(db.name, Sys->OWRITE, 8r666);
		if(fd == nil || sys->write(fd, old, len old) != len old)
			sys->fprint(stderr, "dbfs: %s is damaged: %r\n", db.name);
	}
	return e;
}

# to another name in the same directory
rename(old, new: string): int
{
	d := sys->nulldir;
	d.name = new;
	for(i := len new - 1; i >= 0; i--)
		if(new[i] == '/'){
			d.name = new[i+1:];
			break;
		}
	return sys->wstat(old, d);
}

dbwrite(db: ref Database, fd: ref Sys->FD): string
{
	if(fd == nil)
		return sys->sprint("%r");
	f := bufio->fopen(fd, Sys->OWRITE);
	if(f == nil)
		return sys->sprint("%r");
	for(i := 0; i < len db.records; i++){
		r := db.records[i];
		if(r != nil && len r.data > 0)
			if(f.write(r.data, len r.data) != len r.data || f.putc('\n') == Bufio->ERROR)
				return sys->sprint("%r");
	}
	if(f.flush() == Bufio->ERROR)
		return sys->sprint("%r");
	return nil;
}

dbprint(db: ref Database)
{
	stdout := sys->fildes(1);
	for(i := 0; i < len db.records; i++){
		db.records[i].print(stdout);
		sys->print("\n");
	}
}

Database.findrec(db: self ref Database, id: int): ref Record
{
	for(i:=0; i<len db.records; i++)
		if((r := db.records[i]) != nil && r.id == id)
			return r;
	return nil;
}

Record.new(fields: array of byte): ref Record
{
	n := len database.records;
	r := ref Record(n, n, 0, 0, fields);
	a := array[n+1] of ref Record;
	if(n)
		a[0:] = database.records[0:];
	a[n] = r;
	database.records = a;
	database.vers++;
	return r;
}

Record.print(r: self ref Record, fd: ref Sys->FD)
{
	if(r.data != nil)
		sys->write(fd, r.data, len r.data);
}

Record.qid(r: self ref Record): Sys->Qid
{
	return Sys->Qid(QPATH(r.x, Qdata), r.vers, Sys->QTFILE);
}

serveloop(tchan: chan of ref Tmsg, srv: ref Styxserver, pidc: chan of int, navops: chan of ref Navop)
{
	pidc <-= sys->pctl(Sys->FORKNS|Sys->NEWFD, 1::2::srv.fd.fd::nil);
Serve:
	while((gm := <-tchan) != nil){
		pick m := gm {
		Readerror =>
			sys->fprint(stderr, "dbfs: fatal read error: %s\n", m.error);
			break Serve;
		Open =>
			c := srv.getfid(m.fid);
			if(c == nil || TYPE(c.path) != Qnew){
				srv.open(m);		# default action
				break;
			}
			if(c.uname != user) {
				srv.reply(ref Rmsg.Error(m.tag, Eperm));
				break;
			}
			mode := styxservers->openmode(m.mode);
			if(mode < 0) {
				srv.reply(ref Rmsg.Error(m.tag, Ebadarg));
				break;
			}
			# generate new file, change Fid's qid to match
			r := Record.new(array[0] of byte);
			qid := r.qid();
			c.open(mode, qid);
			srv.reply(ref Rmsg.Open(m.tag, qid, srv.iounit()));
		Read =>
			(c, err) := srv.canread(m);
			if(c == nil){
				srv.reply(ref Rmsg.Error(m.tag, err));
				break;
			}
			if(c.qtype & Sys->QTDIR){
				srv.read(m);	# does readdir
				break;
			}
			r := database.records[FILENO(c.path)];
			if(r == nil || r.data == nil)
				srv.reply(ref Rmsg.Error(m.tag, Eremoved));
			else
				srv.reply(styxservers->readbytes(m, r.data));
		Write =>
			(c, merr) := srv.canwrite(m);
			if(c == nil){
				srv.reply(ref Rmsg.Error(m.tag, merr));
				break;
			}
			# the next message of a longer write would replace this one
			if(len m.data >= srv.iounit()){
				srv.reply(ref Rmsg.Error(m.tag, Etoolong));
				break;
			}
			(value, err) := data2rec(m.data);
			if(err != nil){
				srv.reply(ref Rmsg.Error(m.tag, err));
				break;
			}
			fno := FILENO(c.path);
			r := database.records[fno];
			if(r == nil || r.data == nil){
				srv.reply(ref Rmsg.Error(m.tag, Eremoved));
				break;
			}
			old := r.data;
			r.data = value;
			r.vers++;
			if((err = dbsync(database)) == nil)
				srv.reply(ref Rmsg.Write(m.tag, len m.data));
			else{
				r.data = old;
				srv.reply(ref Rmsg.Error(m.tag, err));
			}
		Clunk =>
			# a transaction-oriented dbfs could delay updating the record until clunk
			srv.clunk(m);
		Remove =>
			c := srv.getfid(m.fid);
			if(c == nil || c.qtype & Sys->QTDIR || TYPE(c.path) != Qdata){
				# let it diagnose all the errors
				srv.remove(m);
				break;
			}
			r := database.records[FILENO(c.path)];
			srv.delfid(c);
			if(r == nil || r.data == nil){
				srv.reply(ref Rmsg.Error(m.tag, Eremoved));
				break;
			}
			old := r.data;
			r.data = nil;
			database.vers++;
			if((err := dbsync(database)) == nil)
				srv.reply(ref Rmsg.Remove(m.tag));
			else{
				r.data = old;
				srv.reply(ref Rmsg.Error(m.tag, err));
			}
		Wstat =>
			srv.default(gm);	# TO DO?
		* =>
			srv.default(gm);
		}
	}
	navops <-= nil;		# shut down navigator
}

dirslot(n: int): int
{
	for(i := 0; i < len database.records; i++){
		r := database.records[i];
		if(r != nil && r.data != nil){
			if(n == 0)
				return i;
			n--;
		}
	}
	return -1;
}

dir(qid: Sys->Qid, name: string, length: big, uid: string, perm: int): ref Sys->Dir
{
	d := ref sys->zerodir;
	d.qid = qid;
	if(qid.qtype & Sys->QTDIR)
		perm |= Sys->DMDIR;
	d.mode = perm;
	d.name = name;
	d.uid = uid;
	d.gid = uid;
	d.length = length;
	return d;
}

dirgen(p: big): (ref Sys->Dir, string)
{
	case TYPE(p) {
	Qdir =>
		return (dir(Qid(QPATH(0, Qdir),database.vers,Sys->QTDIR), "/", big 0, user, 8r700), nil);
	Qnew =>
		return (dir(Qid(QPATH(0, Qnew),0,Sys->QTFILE), "new", big 0, user, 8r600), nil);
	* =>
		n := FILENO(p);
		if(n < 0 || n >= len database.records)
			return (nil, nil);
		r := database.records[n];
		if(r == nil || r.data == nil)
			return (nil, Enotfound);
		return (dir(r.qid(), sys->sprint("%d", r.id), big len r.data, user, 8r600), nil);
	}
}

navigator(navops: chan of ref Navop)
{
	while((m := <-navops) != nil){
		pick n := m {
		Stat =>
			n.reply <-= dirgen(n.path);
		Walk =>
			if(int n.path != Qdir){
				n.reply <-= (nil, "not a directory");
				break;
			}
			case n.name {
			".." =>
				;	# nop
			"new" =>
				n.path = QPATH(0, Qnew);
			* =>
				if(n.name != string int n.name || n.name[0] == '-'){
					n.reply <-= (nil, Enotfound);
					continue;
				}
				r := database.findrec(int n.name);
				if(r == nil){
					n.reply <-= (nil, Enotfound);
					continue;
				}
				n.path = QPATH(r.x, Qdata);
			}
			n.reply <-= dirgen(n.path);
		Readdir =>
			if(int m.path != Qdir){
				n.reply <-= (nil, "not a directory");
				break;
			}
			for(i := n.offset; --n.count >= 0; i++){
				if(i == 0){
					n.reply <-= dirgen(QPATH(0,Qnew));
					continue;
				}
				j := dirslot(i-1);	# n² but the file will be small
				if(j < 0)
					break;
				n.reply <-= dirgen(QPATH(j,Qdata));
			}
			n.reply <-= (nil, nil);
		}
	}
}

QPATH(w, q: int): big
{
	return big ((w<<8)|q);
}

TYPE(path: big): int
{
	return int path & 16rFF;
}

FILENO(path: big) : int
{
	return (int path >> 8) & 16rFFFFFF;
}

#
# a record is (.+\n)*, without final empty line
#
data2rec(data: array of byte): (array of byte, string)
{
	for(b := data; len b > 0;){
		l := linelen(b);
		if(l == 1 && b[0] == byte '\n' || b[l-1] != byte '\n')
			return (nil, "partial or malformed record");	# possibly truncated
		b = b[l:];
	}
	return (data, nil);
}
