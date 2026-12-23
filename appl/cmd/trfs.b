implement Trfs;

include "sys.m";
	sys: Sys;

include "draw.m";

include "styx.m";
	styx: Styx;
	Rmsg, Tmsg: import styx;

Trfs: module
{
	init: fn(nil: ref Draw->Context, nil: list of string);
};

Fid: adt {
	fid:	int;
	isdir:	int;
	aux:	int;
};

Table: adt[T] {
	items: array of list of (int, T);
	nilval: T;

	new: fn(nslots: int, nilval: T): ref Table[T];
	add:	fn(t: self ref Table, id: int, x: T): int;
	del:	fn(t: self ref Table, id: int): T;
	find:	fn(t: self ref Table, id: int): T;
};

NBspace: con 16r2423;	# Unicode `no-break' space (looks like a faint box in some fonts)
NBspacelen: con 3;		# length of it in utf-8

msize: int;
lock: chan of int;
fids: ref Table[ref Fid];
tfids: ref Table[ref Fid];

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	styx = load Styx Styx->PATH;
	
	if(len args != 3){
		sys->fprint(sys->fildes(2), "usage: trfs dir mountpoint\n");
		raise "fail:usage";
	}
	dir := hd tl args;
	mntpt := hd tl tl args;
	p := array[2] of ref Sys->FD;
	q := array[2] of ref Sys->FD;
	fids = Table[ref Fid].new(11, nil);
	tfids = Table[ref Fid].new(11, nil);
	lock = chan[1] of int;

	styx->init();
	sys->pipe(p);
	sys->pipe(q);
	if(sys->export(q[0], dir, Sys->EXPASYNC) < 0)
		fatal("can't export " + dir);
	spawn trfsin(p[1], q[1], pids := chan of int);
	spawn trfsout(p[1], q[1], pids);
	if(sys->mount(p[0], nil, mntpt, Sys->MREPL|Sys->MCREATE, nil) < 0)
		fatal("can't mount on " + mntpt);
}

# Each has both pipes, and reads one: with the client gone the other half
# went on holding the exported tree's pipe, so that it, the export and
# all it had open stayed for good.  So the one to end ends the other.
trfsin(cfd, sfd: ref Sys->FD, pids: chan of int)
{
	pids <-= sys->pctl(0, nil);
	other := <-pids;
	{
		in(cfd, sfd);
	} exception {
	"write on closed pipe" =>
		;
	}
	kill(other);
}

in(cfd, sfd: ref Sys->FD)
{
	while((t:=Tmsg.read(cfd, msize)) != nil){
		pick m := t {
		Clunk or
		Remove =>
			fids.del(m.fid);
		Create =>
			fid := ref Fid(m.fid, 0, 0);
			fids.add(m.fid, fid);
			addtfid(m.tag, fid);
			m.name = tr(m.name, NBspace, ' ');
		Open =>
			fid := ref Fid(m.fid, 0, 0);
			fids.add(m.fid, fid);
			addtfid(m.tag, fid);
		Flush =>
			# The client has abandoned oldtag.  Its pending entry goes
			# when the flush is answered: the answer to oldtag may come
			# before that, and must be translated as any other; after it
			# the tag may be used again.
			addtfid(m.tag, ref Fid(m.oldtag, 0, 0));
		Read =>
			fid := fids.find(m.fid);
			addtfid(m.tag, fid);
			# fid is nil for a read on a fid we never saw opened (for
			# example one whose Open drew an Rerror).  Dereferencing it
			# killed this proc, and with trfsin dead nothing forwards
			# client messages any more: every later access through the
			# mount hangs and the exported server keeps all its fids open.
			if(fid != nil && fid.isdir){
				m.count /= NBspacelen;	# translated strings might grow by this much
				if(m.offset == big 0)
					fid.aux = 0;
				m.offset -= big fid.aux;
			}
		Walk =>
			for(i:=0; i<len m.names; i++)
				m.names[i] = tr(m.names[i], NBspace, ' ');
		Wstat =>
			m.stat.name = tr(m.stat.name, NBspace, ' ');
		}
		sys->write(sfd, t.pack(), t.packedsize());
	}
}
		
trfsout(cfd, sfd: ref Sys->FD, pids: chan of int)
{
	other := <-pids;
	pids <-= sys->pctl(0, nil);
	{
		out(cfd, sfd);
	} exception {
	"write on closed pipe" =>
		;
	}
	kill(other);
}

kill(pid: int)
{
	fd := sys->open("/prog/" + string pid + "/ctl", Sys->OWRITE);
	if(fd == nil)
		fd = sys->open("#p/" + string pid + "/ctl", Sys->OWRITE);
	if(fd != nil)
		sys->fprint(fd, "kill");
}

out(cfd, sfd: ref Sys->FD)
{
	b := array[Styx->DEFIOUNIT] of byte;
	while((r := Rmsg.read(sfd, msize)) != nil){
		pick m := r {
		Version =>
			msize = m.msize;
			if(msize > len b)
				b = array[msize] of byte;	# a bit more than needed but doesn't matter
		Error =>
			# An Rerror still consumes the tag of the Open/Create/Read
			# that provoked it.  Without this case the tag stayed in
			# tfids for ever, so tfids grew without bound and the next
			# request that reused the tag got the stale Fid back —
			# eventually handing a nil to the cases below.
			deltfid(m.tag);
		Flush =>
			f := deltfid(m.tag);
			if(f != nil)
				deltfid(f.fid);
		Create or
		Open =>
			fid := deltfid(m.tag);
			if(fid != nil)
				fid.isdir = m.qid.qtype & Sys->QTDIR;
		Read =>
			fid := deltfid(m.tag);
			if(fid != nil && fid.isdir){
				bs := 0;
				for(n := 0; n < len m.data; ){
					(ds, d) := styx->unpackdir(m.data[n:]);
					if(ds <= 0)
						break;
					d.name = tr(d.name, ' ', NBspace);
					b[bs:] = styx->packdir(d);
					bs += styx->packdirsize(d);
					n += ds;
				}
				fid.aux += bs-n;
				m.data = b[0:bs];
			}
		Stat =>
			m.stat.name = tr(m.stat.name, ' ', NBspace);
		}
		sys->write(cfd, r.pack(), r.packedsize());
	}
}

tr(name: string, c1, c2: int): string
{
	for(i:=0; i<len name; i++)
		if(name[i] == c1)
			name[i] = c2;
	return name;
}

Table[T].new(nslots: int, nilval: T): ref Table[T]
{
	if(nslots == 0)
		nslots = 13;
	return ref Table[T](array[nslots] of list of (int, T), nilval);
}

Table[T].add(t: self ref Table[T], id: int, x: T): int
{
	# Replace, don't ignore.  Tags and fid numbers are both reused, and
	# silently keeping the previous entry meant a new Open inherited the
	# old Fid's isdir/aux — which corrupts the directory-read offset
	# arithmetic in trfsin/trfsout (fid.aux is accumulated per fid).
	t.del(id);
	slot := (id & 16r7fffffff) % len t.items;
	t.items[slot] = (id, x) :: t.items[slot];
	return 1;
}

Table[T].del(t: self ref Table[T], id: int): T
{
	p: list of (int, T);
	slot := (id & 16r7fffffff) % len t.items;
	for(q := t.items[slot]; q != nil; q = tl q){
		if((hd q).t0 == id){
			t.items[slot] = join(p, tl q);
			return (hd q).t1;
		}
		p = hd q :: p;
	}
	return t.nilval;
}

Table[T].find(t: self ref Table[T], id: int): T
{
	for(p := t.items[(id & 16r7fffffff) % len t.items]; p != nil; p = tl p)
		if((hd p).t0 == id)
			return (hd p).t1;
	return t.nilval;
}

join[T](x, y: list of (int, T)): list of (int, T)
{
	for(; x != nil; x = tl x)
		y = hd x :: y;
	return y;
}

addtfid(t: int, fid: ref Fid)
{
	lock <-= 1;
	tfids.add(t, fid);
	<- lock;
}

deltfid(t: int): ref Fid
{
	lock <-= 1;
	r := tfids.del(t);
	<- lock;
	return r;
}

fatal(s: string)
{
	sys->fprint(sys->fildes(2), "trfs: %s: %r\n", s);
	raise "fail:error";
}
