implement Dossrv;

include "sys.m";
	sys: Sys;

include "draw.m";

include "arg.m";

include "daytime.m";
	daytime: Daytime;

include "styx.m";
	styx: Styx;
	Tmsg, Rmsg: import styx;

Dossrv: module
{
        init:   fn(ctxt: ref Draw->Context, args: list of string);
        system:   fn(ctxt: ref Draw->Context, args: list of string): string;
};

arg0 := "dossrv";

deffile: string;
pflag := 0;
debug := 0;

usage(iscmd: int): string
{
	sys->fprint(sys->fildes(2), "usage: %s [-v] [-s] [-F] [-c] [-S secpertrack] [-f devicefile] [-m mountpoint]\n", arg0);
	if(iscmd)
		raise "fail:usage";
	return "usage";
}

init(nil: ref Draw->Context, args: list of string)
{
	e := init2(nil, args, 1);
	if(e != nil){
		sys->fprint(sys->fildes(2), "%s: %s\n", arg0, e);
		raise "fail:error";
	}
}

system(nil: ref Draw->Context, args: list of string): string
{
	e := init2(nil, args, 0);
	if(e != nil)
		sys->fprint(sys->fildes(2), "%s: %s\n", arg0, e);
	return e;
}

nomod(s: string): string
{
	return sys->sprint("can't load %s: %r", s);
}

init2(nil: ref Draw->Context, args: list of string, iscmd: int): string
{
	sys = load Sys Sys->PATH;

	pipefd := array[2] of ref Sys->FD;

	srvfile := "/n/dos"; 
	deffile = "";	# no default, for safety
	sectors := 0;
	stdin := 0;

	arg := load Arg Arg->PATH;
	if(arg == nil)
		return nomod(Arg->PATH);
	arg->init(args);
	arg0 = arg->progname();
	while((o := arg->opt()) != 0) {
		case o {
		'v' =>
			if(debug & STYX_MESS)
				debug |= VERBOSE;
			debug |= STYX_MESS;
		'F' =>
			debug |= FAT_INFO;
		'c' =>
			debug |= CLUSTER_INFO;
			iodebug = 1;
		'S' =>
			s := arg->arg();
			if(s != nil && s[0]>='0' && s[0]<='9')
				sectors = int s;
			else
				return usage(iscmd);
		's' =>
			stdin = 1;
		'f' =>
			deffile = arg->arg();
			if(deffile == nil)
				return usage(iscmd);
		'm' =>
			srvfile = arg->arg();
			if(srvfile == nil)
				return usage(iscmd);
		'p' =>
			pflag++;
		* =>
			return usage(iscmd);
		}
	}
	args = arg->argv();
	arg = nil;

	if(deffile == "" || !stdin && srvfile == "")
		return usage(iscmd);

	styx = load Styx Styx->PATH;
	if(styx == nil)
		return nomod(Styx->PATH);
	styx->init();

	daytime = load Daytime Daytime->PATH;
	if(daytime == nil)
		return nomod(Daytime->PATH);

	iotrackinit(sectors);

	if(!stdin) {
		if(sys->pipe(pipefd) < 0)
			return sys->sprint("can't create pipe: %r");
	}else{
		pipefd[0] = nil;
		pipefd[1] = sys->fildes(1);
	}

	dossetup();

	spawn dossrv(pipefd[1]);

	if(!stdin) {
		if(sys->mount(pipefd[0], nil, srvfile, sys->MREPL|sys->MCREATE, deffile) < 0)
			return sys->sprint("mount %s: %r", srvfile);
	}

	return nil;
}

#
# Styx server
#

	Enevermind,
	Eformat,
	Eio,
	Enomem,
	Enonexist,
	Enotdir,
	Enofid,
	Efidopen,
	Efidinuse,
	Eexist,
	Eperm,
	Enofilsys,
	Eauth,
	Econtig,
	Efull,
	Eopen,
	Enamelen,
	Ephase: con iota;

errmsg := array[] of {
	Enevermind	=> "never mind",
	Eformat		=> "unknown format",
	Eio		=> "I/O error",
	Enomem		=> "server out of memory",
	Enonexist	=> "file does not exist",
	Enotdir => "not a directory",
	Enofid => "no such fid",
	Efidopen => "fid already open",
	Efidinuse => "fid in use",
	Eexist		=> "file exists",
	Eperm		=> "permission denied",
	Enofilsys	=> "no file system device specified",
	Eauth		=> "authentication failed",
	Econtig =>	"out of contiguous disk space",
	Efull =>	"file system full",
	Eopen =>	"invalid open mode",
	Enamelen =>	"file name too long",
	Ephase => "phase error -- directory entry not found",
};

e(n: int): ref Rmsg.Error
{
	if(n < 0 || n >= len errmsg)
		return ref Rmsg.Error(0, "it's thermal problems");
	return ref Rmsg.Error(0, errmsg[n]);
}

dossrv(rfd: ref Sys->FD)
{
	sys->pctl(Sys->NEWFD, rfd.fd :: 2 :: nil);
	rfd = sys->fildes(rfd.fd);
	while((t := Tmsg.read(rfd, 0)) != nil){
		if(debug & STYX_MESS)
			chat(sys->sprint("%s...", t.text()));

		if(tagof t == tagof Tmsg.Readerror)
			panic(sys->sprint("mount read error: %s", t.text()));
		r: ref Rmsg;
		{
			r = request(t);
		} exception x {
		"fail:*" =>
			raise x;
		"*" =>
			# what the volume holds is not to be able to do this; if it
			# does, it costs this request and not every file served
			sys->fprint(sys->fildes(2), "dossrv: exception: %s\n", x);
			r = e(Eio);
		}
		pick m := r {
		Error =>
			r.tag = t.tag;
		}
		rbuf := r.pack();
		if(rbuf == nil)
			panic("Rmsg.pack");
		if(debug & STYX_MESS)
			chat(sys->sprint("%s\n", r.text()));
		if(sys->write(rfd, rbuf, len rbuf) != len rbuf)
			panic("mount write");
	}

	if(debug & STYX_MESS)
		chat("server EOF\n");
}

request(t: ref Tmsg): ref Rmsg
{
	pick m := t {
	Version =>
 		return rversion(m);
	Auth =>
		return rauth(m);
	Flush =>
 		return rflush(m);
	Attach =>
 		return rattach(m);
	Walk =>
 		return rwalk(m);
	Open =>
 		return ropen(m);
	Create =>
 		return rcreate(m);
	Read =>
 		return rread(m);
	Write =>
 		return rwrite(m);
	Clunk =>
 		return rclunk(m);
	Remove =>
 		return rremove(m);
	Stat =>
 		return rstat(m);
	Wstat =>
 		return rwstat(m);
	}
	return e(Eio);
}

rversion(t: ref Tmsg.Version): ref Rmsg
{
	(msize, version) := styx->compatible(t, Styx->DEFMSIZE, Styx->VERSION);
	return ref Rmsg.Version(t.tag, msize, version);
}

rauth(t: ref Tmsg.Auth): ref Rmsg
{
	return ref Rmsg.Error(t.tag, "authentication not required");
}

rflush(t: ref Tmsg.Flush): ref Rmsg
{
	return ref Rmsg.Flush(t.tag);
}

rattach(t: ref Tmsg.Attach): ref Rmsg
{
	root := xfile(t.fid, Clean);
	if(root == nil)
		return e(Eio);
	if(t.aname == nil)
		t.aname = deffile;
	(xf, ec) := getxfs(t.aname);
	root.xf = xf;
	if(xf == nil) {
		if(root!=nil)
			xfile(t.fid, Clunk);
		return ref Rmsg.Error(t.tag, ec);
	}
	if(xf.fmt == 0 && dosfs(xf) < 0){
		if(root!=nil)
			xfile(t.fid, Clunk);
		return e(Eformat);
	}

	root.qid = Sys->Qid(big 0, 0, Sys->QTDIR);
	root.xf.rootqid = root.qid;
	return ref Rmsg.Attach(t.tag, root.qid);
}

clone(ofl: ref Xfile, newfid: int): ref Xfile
{
	nfl := xfile(newfid, Clean);
	next := nfl.next;
	*nfl = *ofl;
	nfl.ptr = nil;
	nfl.next = next;
	nfl.fid = newfid;
	nfl.flags = 0;
	refxfs(nfl.xf, 1);
	if(ofl.ptr != nil){
		dp := ref *ofl.ptr;
		dp.p = nil;
		dp.d = nil;
		nfl.ptr = dp;
	}
	return nfl;
}

walk1(f: ref Xfile, name: string): ref Rmsg.Error
{
	if((f.qid.qtype & Sys->QTDIR) == 0){
		if(debug)
			chat(sys->sprint("qid.path=0x%bx...", f.qid.path));
		return e(Enotdir);
	}

	if(name == ".")	# can't happen
		return nil;

	if(name== "..") {
		if(f.qid.path == f.xf.rootqid.path) {
			if (debug)
				chat("walkup from root...");
			return nil;
		}
		(r,dp) := walkup(f);
		if(r < 0)
			return e(Enonexist);

		f.ptr = dp;
		if(dp.addr == 0) {
			f.qid = f.xf.rootqid;
		} else {
			f.qid.path = QIDPATH(dp);
			f.qid.qtype = Sys->QTDIR;
		}
	} else {
		if(getfile(f) < 0)
			return e(Enonexist);
		start := f.xf.ptr.rootclust;
		if(f.ptr.addr != 0)
			start = getstart(f.xf, Dosdir.arr2Dd(f.ptr.p.iobuf[f.ptr.offset:f.ptr.offset+DOSDIRSIZE]));
		(r,dp) := searchdir(f, name, 0, 1, nil);
		putfile(f);
		if(r < 0)
			return e(Enonexist);

		f.ptr = dp;
		f.qid.path = QIDPATH(dp);
		f.qid.qtype = Sys->QTFILE;
		if(dp.addr == 0)
			f.qid.path = f.xf.rootqid.path;
		else {
			d := Dosdir.arr2Dd(dp.p.iobuf[dp.offset:dp.offset+DOSDIRSIZE]);
			if((int d.attr & DDIR) !=  0){
				f.qid.qtype = Sys->QTDIR;
				dp.loop = isabove(f.xf, getstart(f.xf, d), start);
			}
		}
		putfile(f);
	}
	return nil;
}

#
# Whether the directory at cluster c is the one at start, or one of those
# that is in, by their ".." entries. Only damage makes it so, and what
# went down such a tree went down for ever.
#
isabove(xf: ref Xfs, c, start: int): int
{
	bp := xf.ptr;
	for(i := 0; c != 0 && i < 128; i++){
		if(c == start || c == bp.rootclust)
			return 1;
		if(start == 0 || start == bp.rootclust)
			break;
		p := getsect(xf, clust2sect(bp, start));
		if(p == nil)
			break;
		if(p.iobuf[DOSDIRSIZE] == byte '.' && p.iobuf[DOSDIRSIZE+1] == byte '.')
			start = getstart(xf, Dosdir.arr2Dd(p.iobuf[DOSDIRSIZE:2*DOSDIRSIZE]));
		else
			start = 0;
		putsect(p);
	}
	return 0;
}

rwalk(t: ref Tmsg.Walk): ref Rmsg
{
	f := xfile(t.fid, Asis);
	if(f==nil) {
		if(debug)
			chat("no xfile...");
		return e(Enofid);
	}
	nf: ref Xfile;
	if(t.newfid != t.fid && xfile(t.newfid, Asis) != nil)
		return e(Efidinuse);
	if(t.newfid != t.fid)
		f = nf = clone(f, t.newfid);
	qids: array of Sys->Qid;
	if(len t.names > 0){
		savedqid := f.qid;
		savedptr := f.ptr;
		qids = array[len t.names] of Sys->Qid;
		for(i := 0; i < len t.names; i++){
			e := walk1(f, t.names[i]);
			if(e != nil){
				f.qid = savedqid;
				f.ptr = savedptr;
				if(nf != nil)
					xfile(t.newfid, Clunk);
				if(i == 0)
					return e;
				return ref Rmsg.Walk(t.tag, qids[0:i]);
			}
			qids[i] = f.qid;
		}
	}
	return ref Rmsg.Walk(t.tag, qids);
}

ropen(t: ref Tmsg.Open): ref Rmsg
{
	attr: int;

	omode := 0;
	f := xfile(t.fid, Asis);
	if(f == nil)
		return e(Enofid);
	if((f.flags&Omodes) != 0)
		return e(Efidopen);

	dp := f.ptr;
	if(dp.paddr && (t.mode & Styx->ORCLOSE) != 0) {
		# check on parent directory of file to be deleted
		p := getsect(f.xf, dp.paddr);
		if(p == nil)
			return e(Eio);
		# 11 is the attr byte offset in a FAT directory entry
		attr = int p.iobuf[dp.poffset+11];
		putsect(p);
		if((attr & int DRONLY) != 0)
			return e(Eperm);
		omode |= Orclose;
	} else if(t.mode & Styx->ORCLOSE)
		omode |= Orclose;

	if(getfile(f) < 0)
		return e(Enonexist);

	if(dp.addr != 0) {
		d := Dosdir.arr2Dd(dp.p.iobuf[dp.offset:dp.offset+DOSDIRSIZE]);
		attr = int d.attr;
	} else
		attr = int DDIR;

	case t.mode & 7 {
	Styx->OREAD or
	Styx->OEXEC =>
		omode |= Oread;
	Styx->ORDWR =>
		omode |= Oread;
		omode |= Owrite;
		if(attr & int (DRONLY|DDIR)) {
			putfile(f);
			return e(Eperm);
		}
	Styx->OWRITE =>
		omode |= Owrite;
		if(attr & int (DRONLY|DDIR)) {
			putfile(f);
			return e(Eperm);
		}
	* =>
		putfile(f);
		return e(Eopen);
	}

	if(t.mode & Styx->OTRUNC) {
		if((attr & int DDIR)!=0 || (attr & int DRONLY) != 0) {
			putfile(f);
			return e(Eperm);
		}

		if(truncfile(f) < 0) {
			putfile(f);
			return e(Eio);
		}
	}

	f.flags |= omode;
	putfile(f);
	return ref Rmsg.Open(t.tag, f.qid, Styx->DEFIOUNIT);
}

mkdentry(xf: ref Xfs, ndp: ref Dosptr, name: string, sname: string, islong: int, nattr: byte, start: int, length: array of byte): int
{
	ndp.p = getsect(xf, ndp.addr);
	if(ndp.p == nil)
		return Eio;
	if(islong && putlongname(xf, ndp, name, sname) < 0){
		if(ndp.p != nil)
			putfileptr(ndp);
		return Eio;
	}

	nd := ref Dosdir(".       ","   ",byte 0,array[10] of { * => byte 0},
			array[2] of { * => byte 0}, array[2] of { * => byte 0},
			array[2] of { * => byte 0},array[4] of { * => byte 0});

	nd.attr = nattr;
	puttime(nd);
	putstart(xf, nd, start);	# both halves: on FAT32 the high one lives in "reserved"
	nd.length[0: ] = length[0: 4];

	(nd.name, nd.ext) = (sname[0:8], sname[8:11]);
	ndp.p.iobuf[ndp.offset: ] = Dosdir.Dd2arr(nd);
	ndp.p.flags |= BMOD;
	return 0;
}

rcreate(t: ref Tmsg.Create): ref Rmsg
{
	bp: ref Dosbpb;
	omode:=0;
	start:=0;
	sname := "";
	islong :=0;

	f := xfile(t.fid, Asis);
	if(f == nil)
		return e(Enofid);
	if((f.flags&Omodes) != 0)
		return e(Efidopen);
	if(getfile(f)<0)
		return e(Eio);

	pdp := f.ptr;
	if(pdp.addr != 0)
		pd := Dosdir.arr2Dd(pdp.p.iobuf[pdp.offset:pdp.offset+DOSDIRSIZE]);
	else
		pd = nil;

	if(pd != nil)
		attr := int pd.attr;
	else
		attr = DDIR;

	if(!(attr & DDIR) || (attr & DRONLY)) {
		putfile(f);
		return e(Eperm);
	}

	if(t.mode & Styx->ORCLOSE)
		omode |= Orclose;

	case (t.mode & 7) {
	Styx->OREAD or
	Styx->OEXEC =>
		omode |= Oread;
	Styx->OWRITE or
	Styx->ORDWR =>
		if ((t.mode & 7) == Styx->ORDWR)
			omode |= Oread;
		omode |= Owrite;
		if(t.perm & Sys->DMDIR){
			putfile(f);
			return e(Eperm);
		}
	* =>
		putfile(f);
		return e(Eopen);
	}

	# a name no listing could show again
	if(badname(t.name)) {
		putfile(f);
		return e(Eperm);
	}
	need: int;
	(sname, need) = newname(f, t.name, nil);
	if(sname == nil) {
		putfile(f);
		return e(Enamelen);
	}
	islong = need > 1;

	(r,ndp) := searchdir(f, t.name, need, 1, nil);
	if(r < 0) {
		putfile(f);
		return e(searcherr(r));
	}

	# allocate first cluster, if making directory
	if(t.perm & Sys->DMDIR) {
		bp = f.xf.ptr;
		start = falloc(f.xf);
		if(start <= 0) {
			putfile(f);
			return e(Efull);
		}
	}

	 # now we're committed
	if(pd != nil) {
		puttime(pd);
		pdp.p.flags |= BMOD;
	}

	f.ptr = ndp;
	ndp.p = getsect(f.xf, ndp.addr);
	if(ndp.p == nil ||
	   islong && putlongname(f.xf, ndp, t.name, sname) < 0){
		putsect(pdp.p);
		if(ndp.p != nil)
			putsect(ndp.p);
		return e(Eio);
	}

	nd := ref Dosdir(".       ","   ",byte 0,array[10] of { * => byte 0},
			array[2] of { * => byte 0}, array[2] of { * => byte 0},
			array[2] of { * => byte 0},array[4] of { * => byte 0});

	if((t.perm & 8r222) == 0)
		nd.attr |= byte DRONLY;

	puttime(nd);
	#
	# All 32 bits of the start cluster. 5388d97e fixed rename's copy
	# of this through putstart() and missed create: a directory made
	# once allocation had passed cluster 65535 recorded only the low
	# half, pointed at some other file's data, and its listing was
	# that file's bytes read as directory entries.
	#
	putstart(f.xf, nd, start);

	(nd.name, nd.ext) = (sname[0:8], sname[8:11]);

	f.qid.path = QIDPATH(ndp);
	if(t.perm & Sys->DMDIR) {
		nd.attr |= byte DDIR;
		f.qid.qtype |= Sys->QTDIR;
		xp := getsect(f.xf, bp.dataaddr+(start-2)*bp.clustsize);
		if(xp == nil) {
			if(ndp.p!=nil)
				putfile(f);
			putsect(pdp.p);
			return e(Eio);
		}
		xd := ref *nd;
		xd.name = ".       ";
		xd.ext = "   ";
		xp.iobuf[0:] = Dosdir.Dd2arr(xd);
		if(pd!=nil)
			xd = ref *pd;
		else{
			xd = ref Dosdir("..      ","   ",byte 0,
				array[10] of { * => byte 0},
				array[2] of { * => byte 0},
				array[2] of { * => byte 0},
				array[2] of { * => byte 0},
				array[4] of { * => byte 0});

			puttime(xd);
			xd.attr = byte DDIR;
		}
		xd.name="..      ";
		xd.ext="   ";
		xp.iobuf[DOSDIRSIZE:] = Dosdir.Dd2arr(xd);
		xp.flags |= BMOD;
		putsect(xp);
	}else
		f.qid.qtype = Sys->QTFILE;

	ndp.p.flags |= BMOD;
	tmp := Dosdir.Dd2arr(nd);
	ndp.p.iobuf[ndp.offset:]= tmp;
	putfile(f);
	putsect(pdp.p);

	f.flags |= omode;
	return ref Rmsg.Create(t.tag, f.qid, Styx->DEFIOUNIT);
}

rread(t: ref Tmsg.Read): ref Rmsg
{
	r: int;
	data: array of byte;

	if(((f:=xfile(t.fid, Asis))==nil) ||
	    (f.flags&Oread == 0))
		return e(Eio);

	#
	# An offset is 64 bits and a file here is at most 4GB: cut to an
	# int, one past 2^31 was negative, and a sector's bytes were
	# sliced from a negative index (the server ended, and what it had
	# not yet written was lost). No more is read than one message
	# holds, whatever the count.
	#
	if(t.offset < big 0)
		return e(Eio);
	if(t.offset > Maxlen || (f.qid.qtype & Sys->QTDIR) != 0 && t.offset > big Maxoff)
		return ref Rmsg.Read(t.tag, array[0] of byte);
	count := t.count;
	if(count < 0)
		count = 0;
	if(count > Styx->DEFIOUNIT)
		count = Styx->DEFIOUNIT;

	if((f.qid.qtype & Sys->QTDIR) != 0) {
		if(getfile(f) < 0)
			return e(Eio);
		(r, data) = readdir(f, int t.offset, count);
	} else {
		if(getfile(f) < 0)
			return e(Eio);
		(r,data) = readfile(f, t.offset, count);
	}
	putfile(f);

	if(r < 0)
		return e(Eio);
	return ref Rmsg.Read(t.tag, data[0:r]);
}

rwrite(t: ref Tmsg.Write): ref Rmsg
{
	if(((f:=xfile(t.fid, Asis))==nil) ||
	   !(f.flags&Owrite))
		return e(Eio);
	# as rread: and a write may not take a file past what its length counts
	if(t.offset < big 0 || t.offset > Maxlen - big len t.data)
		return e(Efull);
	if(getfile(f) < 0)
		return e(Eio);
	r := writefile(f, t.data, t.offset, len t.data);
	putfile(f);
	if(r < 0){
		if(r == -2)
			return e(Efull);
		return e(Eio);
	}
	return ref Rmsg.Write(t.tag, r);
}

rclunk(t: ref Tmsg.Clunk): ref Rmsg
{
	f := xfile(t.fid, Asis);
	if(f != nil && (f.flags & Orclose))
		rremove(ref Tmsg.Remove(t.tag, t.fid));	# which clunks it, removed or not
	else {
		xfile(t.fid, Clunk);
		sync();
	}
	return ref Rmsg.Clunk(t.tag);
}

#
# Mark an entry removed, and the slots of its long name before it, which
# may begin in one of the sectors before. The slots are its own as far as
# the first (16r40): what is before that, or an entry of another kind, is
# another file's. (An entry that was the second of its sector, after one
# with a long name that ended the sector before, had that name removed
# with it.)
#
doremove(f: ref Xfs, dp: ref Dosptr)
{
	rmentry(f, dp);
	dosptrgone(f, dp);
}

rmentry(f: ref Xfs, dp: ref Dosptr)
{
	dp.p.iobuf[dp.offset] = byte DOSEMPTY;
	dp.p.flags |= BMOD;
	more := rmslots(dp.p, dp.offset);
	for(l := dp.prevs; more && l != nil; l = tl l){
		p := getsect(f, hd l);
		if(p == nil)
			break;
		more = rmslots(p, f.ptr.sectsize);
		putsect(p);
	}
}

# long name slots back from o; whether there may be more before the sector
rmslots(p: ref Iosect, o: int): int
{
	while((o -= DOSDIRSIZE) >= 0){
		ord := int p.iobuf[o];
		if((int p.iobuf[o+11] & DMLONG) != DLONG || ord == DOSEMPTY)
			return 0;
		p.iobuf[o] = byte DOSEMPTY;
		p.flags |= BMOD;
		if(ord & 16r40)
			return 0;
	}
	return 1;
}

rremove(t: ref Tmsg.Remove): ref Rmsg
{
	f := xfile(t.fid, Asis);
	if(f == nil)
		return e(Enofid);

	if(f.old != nil){	# gone already: another file has its name
		xfile(t.fid, Clunk);
		sync();
		return e(Eio);
	}

	if(!f.ptr.addr) {
		if(debug)
			chat("root...");
		xfile(t.fid, Clunk);
		sync();
		return e(Eperm);
	}

	#
	# A damaged entry, reached by its badent alias, is removed by
	# zapping the DIRECTORY ENTRY ALONE. Every other word of it is
	# garbage: its attributes cannot veto (a random DRONLY bit is
	# not a decision anyone made), and truncfile() must not run --
	# the start-cluster word is garbage too, and freeing a random
	# chain through the FAT is the one way this cleanup could
	# deepen the damage it exists to undo. Whatever clusters the
	# entry may once have owned are deliberately leaked for an
	# offline fsck to sweep.
	#
	# Damaged is decided from the name ON THE DISK, not the name
	# handed out. This used to match the prefix of the presented
	# name, and a perfectly healthy file that happened to be called
	# badent-1 -- a legal name, and one a person cleaning up after
	# this very code might well type -- was removed by this path,
	# with its cluster chain left allocated and unreachable.
	#
	if(getfile(f) >= 0){
		bd := rawstat(f);
		if(badname(bd.name)){
			p := f.ptr.p;
			doremove(f.xf, f.ptr);
			putsect(p);
			f.ptr.p = nil;
			xfile(t.fid, Clunk);
			if(sync() < 0)
				return e(Eio);
			return ref Rmsg.Remove(t.tag);
		}
		putfile(f);
	}

	# check on parent directory of file to be deleted
	parp := getsect(f.xf, f.ptr.paddr);
	if(parp == nil) {
		xfile(t.fid, Clunk);
		sync();
		return e(Eio);
	}

	pard := Dosdir.arr2Dd(parp.iobuf[f.ptr.poffset:f.ptr.poffset+DOSDIRSIZE]);
	if(f.ptr.paddr && (int pard.attr & DRONLY)) {
		if(debug)
			chat("parent read-only...");
		putsect(parp);
		xfile(t.fid, Clunk);
		sync();
		return e(Eperm);
	}

	if(getfile(f) < 0){
		if(debug)
			chat("getfile failed...");
		putsect(parp);
		xfile(t.fid, Clunk);
		sync();
		return e(Eio);
	}

	dattr := int f.ptr.p.iobuf[f.ptr.offset+11];
	if(dattr & DDIR && emptydir(f) < 0){
		if(debug)
			chat("non-empty dir...");
		putfile(f);
		putsect(parp);
		xfile(t.fid, Clunk);
		sync();
		return e(Eperm);
	}
	if(f.ptr.paddr == 0 && dattr&DRONLY) {
		if(debug)
			chat("read-only file in root directory...");
		putfile(f);
		putsect(parp);
		xfile(t.fid, Clunk);
		sync();
		return e(Eperm);
	}

	#
	# The clusters go first: doremove leaves no fid with this entry,
	# whose slot the next create may have.
	#
	err := 0;
	if(truncfile(f) < 0)
		err = Eio;
	doremove(f.xf, f.ptr);

	if(f.ptr.paddr) {
		puttime(pard);
		parp.flags |= BMOD;
	}

	parp.iobuf[f.ptr.poffset:] = Dosdir.Dd2arr(pard);
	putsect(parp);
	putfile(f);
	xfile(t.fid, Clunk);
	if(sync() < 0)
		err = Eio;
	if(err)
		return e(err);
	return ref Rmsg.Remove(t.tag);
}

rstat(t: ref Tmsg.Stat): ref Rmsg
{
	f := xfile(t.fid, Asis);
	if(f == nil)
		return e(Enofid);
	if(getfile(f) < 0)
		return e(Eio);
	dir := dostat(f);
	putfile(f);
	return ref Rmsg.Stat(t.tag, *dir);
}

#
# The entry as it is on the disk: the name is the real one, however
# damaged. dostat() below is this plus the badent alias, and is what
# every reply to a client goes through. rremove needs this one, because
# "is the name an alias?" cannot be answered from the aliased name -- a
# real file is free to be CALLED badent-anything.
#
rawstat(f: ref Xfile): ref Sys->Dir
{
	e := f.ptr.p.iobuf[f.ptr.offset:f.ptr.offset+DOSDIRSIZE];
	dir := getdir(e, f.ptr.addr, f.ptr.offset);

	# The slots in front of the entry, gathered walking back from it, so
	# the one farthest back -- slot N -- ends up first in the list.
	slots: list of array of byte;
	p := f.ptr.p;
	o := f.ptr.offset;
	prevs := f.ptr.prevs;	# a long name may start in a sector before
	for(;;){
		while((o -= DOSDIRSIZE) >= 0 && (int p.iobuf[o+11] & DMLONG) == DLONG)
			slots = slotcopy(p.iobuf[o:o+DOSDIRSIZE]) :: slots;
		if(p != f.ptr.p)
			putsect(p);
		if(o >= 0 || prevs == nil || (p = getsect(f.xf, hd prevs)) == nil)
			break;
		prevs = tl prevs;
		o = f.xf.ptr.sectsize;
	}

	# Only the run that ends at the entry is its name: an orphan set in
	# front of it starts over at its own 16r40 slot and is dropped there.
	lfn := ref Lfn(nil, -1, 0);
	for(; slots != nil; slots = tl slots)
		lfnslot(lfn, hd slots);
	if((ln := lfntake(lfn, e)) != nil)
		dir.name = ln;
	return dir;
}

slotcopy(a: array of byte): array of byte
{
	c := array[DOSDIRSIZE] of byte;
	c[0:] = a[0:DOSDIRSIZE];
	return c;
}

dostat(f: ref Xfile): ref Sys->Dir
{
	dir := rawstat(f);
	if(f.ptr.addr != 0)
		fixname(dir);
	return dir;
}

#
# FAT damage tolerance.
#
# A directory entry whose name cannot legally cross Styx -- control
# characters, '/', an empty string: the shapes an interrupted write
# leaves behind -- used to make its whole PARENT unlistable: the
# kernel refuses the name at dirread and the client sees "bad
# character in file name" for the directory, hiding every healthy
# entry beside the damaged one. Damage to one entry must cost one
# entry. On the way out such a name is replaced by a stable alias
# derived from the entry's on-disk location (which is exactly what
# the qid already encodes), so the listing survives, the damaged
# entry is VISIBLE, and walk/remove understand the alias -- rm can
# take it out.
#
badentname(qp: big): string
{
	return sys->sprint("badent-%bux", qp);
}

#
# Is this on-disk name one the kernel would refuse at dirread? The
# single definition of "damaged", shared by the alias on the way out
# and by rremove deciding whether it is looking at damage.
#
badname(name: string): int
{
	if(name == "" || name == "." || name == "..")
		return 1;
	for(i := 0; i < len name; i++){
		c := name[i];
		if(c < 16r20 || c == 16r7f || c == '/' || c >= 16rD800 && c < 16rE000)
			return 1;
	}
	return 0;
}

fixname(dir: ref Sys->Dir)
{
	if(badname(dir.name))
		dir.name = badentname(dir.qid.path);
}

# the file of exactly this name in f, other than own, if it may be replaced; its sector held
replaced(f: ref Xfile, name: string, own: ref Dosptr): ref Dosptr
{
	(r, dp) := searchdir(f, name, 0, 1, own);
	if(r < 0)
		return nil;
	tf := ref *f;
	tf.ptr = dp;
	dir := dostat(tf);
	if(dir.name == name && (dir.mode & (Sys->DMDIR|8r222)) == 8r222)
		return dp;
	putfileptr(dp);
	return nil;
}

rwstat(t: ref Tmsg.Wstat): ref Rmsg
{
	f := xfile(t.fid, Asis);
	if(f == nil)
		return e(Enofid);

	if(f.old != nil || getfile(f) < 0)
		return e(Eio);

	dp := f.ptr;

	if(dp.addr == 0){	# root
		putfile(f);
		return e(Eperm);
	}

	changes := 0;
	dir := dostat(f);
	wdir := ref t.stat;

	#
	# The Styx convention this server ignored for twenty years:
	# empty strings and all-ones numeric fields in a wstat mean
	# "leave unchanged". Taking them literally instead made every
	# nulldir-based tool fail with permission denied -- chmod
	# (empty uid compared against "dos"), mv's cross-name rename,
	# gettar's mode/mtime restore -- and each grew a workaround
	# before the actual rule was consulted. Normalise the dont-care
	# fields to the current values first; every check below then
	# judges what the CLIENT actually asked to change.
	#
	if(wdir.uid == "")
		wdir.uid = dir.uid;
	if(wdir.gid == "")
		wdir.gid = dir.gid;
	if(wdir.name == "")
		wdir.name = dir.name;
	if(wdir.mode == ~0)
		wdir.mode = dir.mode;
	if(wdir.mtime == ~0)
		wdir.mtime = dir.mtime;
	if(wdir.atime == ~0)
		wdir.atime = dir.atime;
	if(wdir.length == big -1)
		wdir.length = dir.length;

	if(dir.uid != wdir.uid || dir.gid != wdir.gid){
		putfile(f);
		return e(Eperm);
	}

	#
	# A length is set as a create or a write would leave it. (One asked
	# for was agreed to, and nothing done.)
	#
	if(dir.length != wdir.length){
		if((dir.mode & (Sys->DMDIR|8r222)) != 8r222){
			putfile(f);
			return e(Eperm);
		}
		if(wdir.length < big 0 || wdir.length > Maxlen){
			putfile(f);
			return e(Efull);
		}
		if((r := setlength(f, wdir.length)) != 0){
			putfile(f);
			return e(r);
		}
	}

	if(dir.mtime != wdir.mtime || ((dir.mode^wdir.mode) & 8r777))
		changes = 1;

	#
	# FAT stores one permission bit: read-only. Rejecting a wstat
	# whose user/group/other classes differ pretended this server
	# could express a distinction it cannot -- and made every
	# archive extractor's mode restore (0644 is asymmetric) fail
	# noisily for no one's benefit. The owner bits decide the one
	# real question, writable or not; the rest is accepted and
	# forgotten, which is what storing it on FAT would amount to
	# anyway.
	#
	wdir.mode = (wdir.mode & ~8r777) | ((wdir.mode >> 6) & 7) * 8r111;

	if(dir.name != wdir.name){
		if(badname(wdir.name)){
			putfile(f);
			return e(Eperm);
		}

		#
		# grab parent directory of file to be changed and check for write perm
		# rename also disallowed for read-only files in root directory
		#
		parp := getsect(f.xf, dp.paddr);
		if(parp == nil){
			putfile(f);
			return e(Eio);
		}
		# pard := Dosdir.arr2Dd(parp.iobuf[dp.poffset: dp.poffset+DOSDIRSIZE]);
		pardattr := int parp.iobuf[dp.poffset+11];
		dpd := Dosdir.arr2Dd(dp.p.iobuf[dp.offset: dp.offset+DOSDIRSIZE]);
		if(dp.paddr != 0 && int pardattr & DRONLY
		|| dp.paddr == 0 && int dpd.attr & DRONLY){
			putsect(parp);
			putfile(f);
			return e(Eperm);
		}

		#
		# retrieve info from old entry
		#
		oaddr := dp.addr;
		ooffset := dp.offset;
		d := dpd;
		#
		# The whole start cluster. Taking the two low bytes alone
		# renamed every FAT32 file past cluster 65535 into garbage.
		#
		start := getstart(f.xf, d);
		#
		# A copy, not d.length itself: arr2Dd slices the sector
		# buffer, so d.length IS the old entry's bytes, and the old
		# slot is about to be reused for the new name's entries.
		# The length of the renamed file used to be whatever a
		# long-name entry left there.
		#
		length := array[4] of byte;
		length[0:] = d.length[0:4];
		attr := d.attr;

		#
		# temporarily release file to allow other directory ops:
		# walk to parent, validate new name
		# then remove old entry
		#
		putfile(f);
		pf := ref *f;
		pdp := ref Dosptr(dp.paddr, dp.poffset, 0, 0, 0, 0, nil, nil, parp, nil, 0);
		pf.ptr = pdp;
		#
		# A name that a file here has already is that file replaced, as
		# a Unix host has it (mv(1)); stat(5) would have it an error, and
		# a directory, a read-only file or a name in another case is.
		#
		tdp := replaced(pf, wdir.name, dp);
		if(tdp != nil && (int attr & DDIR) == 0){
			entry := array[DOSDIRSIZE] of byte;
			if(getfile(f) < 0){
				putfileptr(tdp);
				putsect(parp);
				return e(Eio);
			}
			entry[0:] = dp.p.iobuf[dp.offset:dp.offset+DOSDIRSIZE];
			rmentry(f.xf, dp);
			putfile(f);
			# the old name first: cut between, the clusters are lost and no file shares them
			sync();
			dp = tdp;
			replace(f.xf, dp, entry);
		}else{
			if(tdp != nil)
				putfileptr(tdp);
			#
			# The short alias must be unique in the PARENT: pf.
			# Searching f -- the file itself -- walked the file's
			# data as if it were a directory, and on a fid whose
			# sector had just been released that was a panic in
			# fileclust before a single byte was renamed.
			#
			(sname, need) := newname(pf, wdir.name, dp);
			if(sname == nil){
				putsect(parp);
				return e(Enamelen);
			}
			islong := need > 1;
			#
			# Room for the new name BEFORE the old entry goes. A rename
			# that cannot complete has to leave the file where it was;
			# removing first and discovering the directory was full
			# second is how a file on the card vanished. The file itself
			# does not stand in its own way: a name may change its case.
			#
			(r0, nil) := searchdir(pf, wdir.name, need, 1, dp);
			if(r0 < 0){
				putsect(parp);
				return e(searcherr(r0));
			}

			if(getfile(f) < 0){
				putsect(parp);
				return e(Eio);
			}
			rmentry(f.xf, dp);
			putfile(f);

			#
			# search for dir entry again, since we may be able to use the old slot,
			# and we need the sectors the new one's entries are in.
			#
			r := 0;
			(r, dp) = searchdir(pf, wdir.name, need, 1, nil);
			if(r < 0){
				putsect(parp);
				return e(Ephase);
			}
			if((r = mkdentry(pf.xf, dp, wdir.name, sname, islong, attr, start, length)) != 0){
				putsect(parp);
				return e(r);
			}
		}
		putsect(parp);

		#
		# relocate up other fids to the same file, if it moved
		#
		dp.loop = f.ptr.loop;
		f.ptr = dp;
		f.qid.path = QIDPATH(dp);
		if(oaddr != dp.addr || ooffset != dp.offset)
			dosptrreloc(f, dp, oaddr, ooffset);
		changes = 1;
		# f = nil;
	}

	if(changes){
		d := Dosdir.arr2Dd(dp.p.iobuf[dp.offset:dp.offset+DOSDIRSIZE]);
		putdir(d, wdir);
		dp.p.iobuf[dp.offset: ] = Dosdir.Dd2arr(d);
		dp.p.flags |= BMOD;
	}
	if(f != nil)
		putfile(f);
	if(sync() < 0)
		return e(Eio);
	return ref Rmsg.Wstat(t.tag);
}

#
# FAT file system format
#

Dospart: adt {
	active: byte;
	hstart: byte;
	cylstart: array of byte;
	typ: byte;
	hend: byte;
	cylend: array of byte;
	start: array of byte;
	length: array of byte;
};

Dosboot: adt {
	arr2Db:	fn(arr: array of byte): ref Dosboot;
	magic:	array of byte;
	version:	array of byte;
	sectsize:	array of byte;
	clustsize:	byte;
	nresrv:	array of byte;
	nfats:	byte;
	rootsize:	array of byte;
	volsize:	array of byte;
	mediadesc:	byte;
	fatsize:	array of byte;
	trksize:	array of byte;
	nheads:	array of byte;
	nhidden:	array of byte;
	bigvolsize:	array of byte;
	driveno:	byte;
	bootsig:	byte;
	volid:	array of byte;
	label:	array of byte;
};

Dosbpb: adt {
	sectsize: int;	# in bytes 
	clustsize: int;	# in sectors 
	nresrv: int;	# sectors 
	nfats: int;	# usually 2 
	rootsize: int;	# number of entries 
	volsize: int;	# in sectors 
	mediadesc: int;
	fatsize: int;	# in sectors 
	fatclusters: int;
	fatbits: int;	# 12, 16 or 32
	rootclust: int;	# FAT32 only: the root is a cluster chain, not an area
	fsinfo: int;	# FAT32 only: sector of the FSInfo free-count hint, or 0
	fsinfodone: int;	# the hint has been marked unknown this mount
	fataddr: int; #big;	# sector number 
	rootaddr: int; #big;
	dataaddr: int; #big;
	freeptr: int; #big;	# next free cluster candidate 
};

Dosdir: adt {
	Dd2arr:	fn(d: ref Dosdir): array of byte;
	arr2Dd:	fn(arr: array of byte): ref Dosdir;
	name:	string;
	ext:		string;
	attr:		byte;
	reserved:	array of byte;
	time:		array of byte;
	date:		array of byte;
	start:		array of byte;
	length:	array of byte;
};

Dosptr: adt {
	addr:	int;	# of file's directory entry 
	offset:	int;
	paddr:	int;	# of parent's directory entry 
	poffset:	int;
	iclust:	int;	# ordinal within file 
	clust:	int;
	prevs:	list of int;	# the sectors before addr in the directory, nearest first: a long name may start there
	nexts:	list of int;	# in a new entry's place, the sectors after addr that it goes on to
	p:	ref Iosect;
	d:	ref Dosdir;
	loop:	int;	# a directory that is one of those it is in: taken as empty
};

Asis, Clean, Clunk: con iota;

FAT12: con byte 16r01;
FAT16: con byte 16r04;
FATHUGE: con byte 16r06;
FAT32: con byte 16r0b;		# the partition types every FAT32 stick and card carries,
FAT32LBA: con byte 16r0c;	# which this file system reads and the MBR check did not
FAT16LBA: con byte 16r0e;	# accept: a USB disk with one was "no active partition"
DMDDO: con 16r54;
DRONLY: con 16r01;
DHIDDEN: con 16r02;
DSYSTEM: con 16r04;
DVLABEL: con 16r08;
DDIR: con 16r10;
DARCH: con 16r20;
DLONG: con DRONLY | DHIDDEN | DSYSTEM | DVLABEL;
DMLONG: con DLONG | DDIR | DARCH;

DOSDIRSIZE: con 32;
DOSEMPTY: con 16rE5;
DOSRUNES: con 13;

FATRESRV: con 2;

Oread: con  1;
Owrite: con  2;
Orclose: con  4;
Omodes: con  3;

VERBOSE, STYX_MESS, FAT_INFO, CLUSTER_INFO: con (1 << iota);

nowt, nowt1: int;
tzoff: int;

#
# because we map all incoming short names from all upper to all lower case,
# and FAT cannot store mixed case names in short name form,
# we'll declare upper case as unacceptable to decide whether a long name
# is needed on output.  thus, long names are always written in the case
# in the system call, and are always read back as written; short names
# are produced by the common case of writing all lower case letters
#
isdos := array[256] of {
	'a' to 'z' => 1, 'A' to 'Z' => 0, '0' to '9' => 1,
	'$' => 1, '%' => 1, '-' => 1, '_' => 1, '@' => 1,
	'~' => 1, '`' => 1, '!' => 1, '(' => 1, ')' => 1, '{' => 1, '}' => 1, '^' => 1,
	'#' => 1, '&' => 1,
	* => 0
};

dossetup()
{
	nowt = daytime->now();
	nowt1 = sys->millisec();
	tzoff = daytime->local(0).tzoff;
}

# make xf into a Dos file system... or die trying to.
dosfs(xf: ref Xfs): int
{
	mbroffset := 0;
	i: int;
	p: ref Iosect;

Dmddo:
	for(;;) {
		for(i=2; i>0; i--) {
			p = getsect(xf, 0);
			if(p == nil)
				return -1;

			if((mbroffset == 0) && (p.iobuf[0] == byte 16re9))
				break;
			
			# Check if the jump displacement (magic[1]) is too 
			# short for a FAT. DOS 4.0 MBR has a displacement of 8.
			if(p.iobuf[0] == byte 16reb &&
			   p.iobuf[2] == byte 16r90 &&
			   p.iobuf[1] != byte 16r08)
				break;

			if(i < 2 ||
			   p.iobuf[16r1fe] != byte 16r55 ||
			   p.iobuf[16r1ff] != byte 16raa) {
				i = 0;
				break;
			}

			dp := 16r1be;
			for(j:=4; j>0; j--) {
				if(debug) {
					chat(sys->sprint("16r%2.2ux (%d,%d) 16r%2.2ux (%d,%d) %d %d...",
					int p.iobuf[dp], int p.iobuf[dp+1], 
					bytes2short(p.iobuf[dp+2: dp+4]),
					int p.iobuf[dp+4], int p.iobuf[dp+5], 
					bytes2short(p.iobuf[dp+6: dp+8]),
					bytes2int(p.iobuf[dp+8: dp+12]), 
					bytes2int(p.iobuf[dp+12:dp+16])));
				}

				# Check for a disc-manager partition in the MBR.
				# Real MBR is at lba 63. Unfortunately it starts
				# with 16rE9, hence the check above against magic.
				if(int p.iobuf[dp+4] == DMDDO) {
					mbroffset = 63*Sectorsize;
					putsect(p);
					purgebuf(xf);
					xf.offset += big mbroffset;
					break Dmddo;
				}
				
				# Make sure it really is the right type, other
				# filesystems can look like a FAT
				# (e.g. OS/2 BOOT MANAGER).
				if(p.iobuf[dp+4] == FAT12 ||
				   p.iobuf[dp+4] == FAT16 ||
				   p.iobuf[dp+4] == FATHUGE ||
				   p.iobuf[dp+4] == FAT32 ||
				   p.iobuf[dp+4] == FAT32LBA ||
				   p.iobuf[dp+4] == FAT16LBA)
					break;
				dp+=16;
			}

			if(j <= 0) {
				if(debug)
					chat("no active partition...");
				putsect(p);
				return -1;
			}

			# the starting sector is 32 bits unsigned; the byte offset needs 64
			offset := (big bytes2int(p.iobuf[dp+8:dp+12]) & big 16rFFFFFFFF) * big Sectorsize;
			putsect(p);
			purgebuf(xf);
			xf.offset = big mbroffset + offset;
		}
		break;
	}
	if(i <= 0) {
		if(debug)
			chat("bad magic...");
		putsect(p);
		return -1;
	}

	b := Dosboot.arr2Db(p.iobuf);
	if(debug & FAT_INFO)
		bootdump(b);

	bp := ref Dosbpb;
	xf.ptr = bp;
	xf.fmt = 1;

	bp.sectsize = bytes2short(b.sectsize);
	bp.clustsize = int b.clustsize;
	bp.nresrv = bytes2short(b.nresrv);
	bp.nfats = int b.nfats;
	bp.rootsize = bytes2short(b.rootsize);
	bp.volsize = bytes2short(b.volsize);
	if(bp.volsize == 0)
		bp.volsize = bytes2int(b.bigvolsize);
	bp.mediadesc = int b.mediadesc;
	bp.fatsize = bytes2short(b.fatsize);

	#
	# FAT32 announces itself by leaving the OLD fields empty.
	#
	# A zero sectors-per-FAT means the real value is in the 32-bit
	# field at offset 36, and a zero root-entry count means there is no
	# reserved root area at all: the root is an ordinary cluster chain
	# starting at the cluster named at offset 44. Neither field is in
	# the Dosboot adt, which describes the original BPB, so they are
	# read straight out of the sector.
	#
	bp.rootclust = 0;
	if(bp.fatsize == 0 && bp.rootsize == 0) {
		bp.fatsize = bytes2int(p.iobuf[36:40]);
		bp.rootclust = bytes2int(p.iobuf[44:48]);
		bp.fsinfo = bytes2short(p.iobuf[48:50]);
	}

	#
	# These numbers are whatever the card says, and everything after
	# is computed from them. A sector size of 0 was a division by
	# zero here; one of 4096 indexed a 512-byte sector at 523 in the
	# first directory read; no FATs, no clusters or no sectors gave
	# addresses that were nowhere. Each ended the server, and with it
	# every other file system it was serving.
	#
	if(bp.sectsize != Sectorsize || bp.clustsize <= 0 || (bp.clustsize & (bp.clustsize-1)) != 0 ||
	   bp.nresrv <= 0 || bp.nfats <= 0 || bp.nfats > 8 || bp.fatsize <= 0 ||
	   bp.rootsize < 0 || bp.volsize <= 0){
		chat("implausible boot sector...");
		putsect(p);
		return -1;
	}
	i = bp.rootsize*DOSDIRSIZE + bp.sectsize-1;
	i /= bp.sectsize;
	# as bigs: the sum is of 32-bit fields
	bdata := big bp.nresrv + big bp.nfats*big bp.fatsize + big i;
	if(bdata >= big bp.volsize){
		chat("no room for data in the volume...");
		putsect(p);
		return -1;
	}
	bp.fataddr = int bp.nresrv;
	bp.rootaddr = bp.fataddr + bp.nfats*bp.fatsize;
	bp.dataaddr = bp.rootaddr + i;
	bp.fatclusters = FATRESRV+(bp.volsize - bp.dataaddr)/bp.clustsize;
	if(bp.rootclust != 0)
		bp.fatbits = 32;
	else if(bp.fatclusters < 4087)
		bp.fatbits = 12;
	else
		bp.fatbits = 16;
	#
	# No more clusters than the FAT has entries for: a volume said to
	# be larger than its FAT maps had cluster numbers that passed the
	# check against fatclusters and lay past the FAT's end.
	#
	maxcl := (big bp.fatsize * big bp.sectsize * big 8) / big bp.fatbits;
	if(maxcl > big 16r0FFFFFF7)
		maxcl = big 16r0FFFFFF7;
	if(big bp.fatclusters > maxcl)
		bp.fatclusters = int maxcl;
	if(bp.fatclusters <= FATRESRV || (bp.rootclust != 0 && !okclust(bp, bp.rootclust))){
		chat("no clusters, or a root that is none of them...");
		putsect(p);
		return -1;
	}
	bp.freeptr = 2;
	if(debug & FAT_INFO){
		chat(sys->sprint("fatbits=%d (%d clusters)...",
			bp.fatbits, bp.fatclusters));
		for(i=0; i< int b.nfats; i++)
			chat(sys->sprint("fat %d: %d...",
				i, bp.fataddr+i*bp.fatsize));
		chat(sys->sprint("root: %d...", bp.rootaddr));
		chat(sys->sprint("data: %d...", bp.dataaddr));
	}
	putsect(p);
	return 0;
}

QIDPATH(dp: ref Dosptr): big
{
	return entpath(dp.addr, dp.offset);
}

# as bigs: past 64GB a sector's number times 16 is more than an int
entpath(addr, offset: int): big
{
	return big addr*big (Sectorsize/DOSDIRSIZE) + big (offset/DOSDIRSIZE);
}

isroot(addr: int): int
{
	return addr == 0;
}

getfile(f: ref Xfile): int
{
	dp := f.ptr;
	if(dp.p!=nil)
		panic("getfile");
	if(f.old != nil){
		f.old.t.refn++;
		dp.p = f.old;
		dp.d = nil;
		return 0;
	}
	if(dp.addr < 0)	# removed, by another fid
		return -1;
	p := getsect(f.xf, dp.addr);
	if(p == nil)
		return -1;

	dp.d = nil;
	if(!isroot(dp.addr)) {
		if(f.qid.path != QIDPATH(dp)){
			if(debug) {
				chat(sys->sprint("qid mismatch f=0x%x d=0x%x...",
					int f.qid.path, int QIDPATH(dp)));
			}
			putsect(p);
			return -1;
		}
	#	dp.d = Dosdir.arr2Dd(p.iobuf[dp.offset:dp.offset+DOSDIRSIZE]);
	}
	dp.p = p;
	return 0;
}

putfile(f: ref Xfile)
{
	putfileptr(f.ptr);
}

putfileptr(dp: ref Dosptr)
{
	if(dp.p==nil)
		panic("putfile");
	putsect(dp.p);
	dp.p = nil;
	dp.d = nil;
}

#
# A FAT32 start cluster is 32 bits, split across the directory entry:
# the low half at offset 26 and the HIGH half at offset 20, which is
# inside what the original format called reserved. arr2Dd already
# captures bytes 12..21 as "reserved", so reserved[8] and reserved[9]
# are those two bytes and no change to the entry layout is needed.
#
getstart(xf: ref Xfs, d: ref Dosdir): int
{
	bp := xf.ptr;

	start := bytes2short(d.start);
	if(bp.fatbits == 32)
		start |= bytes2short(d.reserved[8:10])<<16;
	#
	# An entry's start is the card's to say. One that is no cluster
	# of the volume (1, or past the last) was used as it stood: a
	# sector before the data area or past the volume's end, read as
	# the file and written as the file (cluster 1 is the last sector
	# of the root or of the FAT), and a server ended by the FAT's
	# range check when the file was removed or grown. Such a file
	# has no clusters.
	#
	if(start != 0 && !okclust(bp, start))
		return 0;
	return start;
}

# whether c is the number of a cluster of the volume
okclust(bp: ref Dosbpb, c: int): int
{
	return c >= FATRESRV && c < bp.fatclusters;
}

putstart(xf: ref Xfs, d: ref Dosdir, start: int)
{
	bp := xf.ptr;

	d.start[0] = byte start;
	d.start[1] = byte (start>>8);
	if(bp.fatbits == 32){
		d.reserved[8] = byte (start>>16);
		d.reserved[9] = byte (start>>24);
	}
}

#
# return the disk cluster for the iclust cluster in f
#
fileclust(f: ref Xfile, iclust: int, cflag: int): int
{

#	bp := f.xf.ptr;
	dp := f.ptr;
	if(isroot(dp.addr))
		return -1;		# root directory for old FAT format does not start on a cluster boundary
	#
	# No file has more clusters than there are: a length that says so,
	# or a chain that comes round to itself, was followed for gigabytes,
	# and a write there took every free cluster to find there were too few.
	#
	if(dp.loop || iclust < 0 || iclust >= f.xf.ptr.fatclusters)
		return -1;
	d := dp.d;
	if(d == nil){
		if(dp.p == nil)
			panic("fileclust");
		d = Dosdir.arr2Dd(dp.p.iobuf[dp.offset:dp.offset+DOSDIRSIZE]);
	}
	next := 0;
	start := getstart(f.xf, d);
	if(start == 0) {
		if(!cflag)
			return -1;
		start = falloc(f.xf);
		if(start <= 0)
			return -1;
		puttime(d);
		putstart(f.xf, d, start);
		dp.p.iobuf[dp.offset:] = Dosdir.Dd2arr(d);
		dp.p.flags |= BMOD;
		dp.clust = 0;
	}

	clust, nskip: int;
	if(dp.clust == 0 || iclust < dp.iclust) {
		clust = start;
		nskip = iclust;
	} else {
		clust = dp.clust;
		nskip = iclust - dp.iclust;
	}

	if(debug & CLUSTER_INFO  && nskip > 0)
		chat(sys->sprint("clust %d, skip %d...", clust, nskip));

	if(clust <= 0)
		return -1;

	if(nskip > 0) {
		while(--nskip >= 0) {
			next = getfat(f.xf, clust);
			if(debug & CLUSTER_INFO)
				chat(sys->sprint(".%d", next));
			#
			# getfat() answers -1 at the end of a chain and 0 for a
			# cluster the FAT holds as FREE. A chain that runs into a
			# free cluster is broken -- a start cluster recorded by
			# the low-16-bit create bug pointed exactly here -- and
			# extending it would hand that cluster to falloc() again
			# and write a fresh directory into another file's data.
			# Refuse; the directory reads as damaged instead.
			#
			if(next == 0){
				chat(sys->sprint("cluster chain from %d runs into free cluster %d\n", dp.clust, clust));
				return -1;
			}
			if(next < 0){
				if(!cflag)
					break;
				next = falloc(f.xf);
				if(next <= 0)
					return -1;
				putfat(f.xf, clust, next);
			}
			clust = next;
		}
		if(next <= 0)
			return -1;
		dp.clust = clust;
		dp.iclust = iclust;
	}
	if(debug & CLUSTER_INFO)
		chat(sys->sprint(" clust(%d)=0x%x...", iclust, clust));
	return clust;
}

#
# return the disk sector for the isect disk sector in f,
# allocating space if necessary and cflag is set
#
#
# Walk a cluster chain from start, nskip links along.
#
# Uncached, unlike fileclust, and that is fine for what uses it: the
# FAT32 root directory, which is walked from the beginning each time and
# is a handful of clusters. fileclust cannot serve here because it takes
# the starting cluster from a directory ENTRY, and the root does not
# have one -- that is the whole difference between FAT32's root and
# every other directory.
#
chainclust(xf: ref Xfs, start: int, nskip: int): int
{
	clust := start;

	while(--nskip >= 0) {
		clust = getfat(xf, clust);
		if(clust <= 0)
			return -1;
	}
	return clust;
}

#
# The FAT32 root's cluster with ordinal iclust, allocating (zeroed, by
# falloc) and linking whatever the chain lacks on the way there.
#
growroot(xf: ref Xfs, iclust: int): int
{
	clust := xf.ptr.rootclust;
	for(i := 0; i < iclust; i++){
		next := getfat(xf, clust);
		if(next <= 0){
			next = falloc(xf);
			if(next <= 0)
				return -1;
			putfat(xf, clust, next);
		}
		clust = next;
	}
	return clust;
}

fileaddr(f: ref Xfile, isect: int, cflag: int): int
{
	bp := f.xf.ptr;
	dp := f.ptr;
	if(isroot(dp.addr)) {
		#
		# On FAT32 the root is an ordinary cluster chain, so it is
		# followed like any other directory and has no fixed size
		# to bound it -- the chain ending is what bounds it.
		#
		if(bp.rootclust != 0) {
			clust := chainclust(f.xf, bp.rootclust,
				isect/bp.clustsize);
			if(clust < 0){
				#
				# Past the end of the chain. A FAT32 root is a
				# cluster chain like any other directory and
				# grows the same way; this used to answer "file
				# system full" for a root whose one cluster had
				# filled with entries, and a rename into it lost
				# the file (the old entry was already gone).
				#
				if(!cflag)
					return -1;
				clust = growroot(f.xf, isect/bp.clustsize);
				if(clust < 0)
					return -1;
			}
			return clust2sect(bp, clust) + isect%bp.clustsize;
		}
		if(isect*bp.sectsize >= bp.rootsize*DOSDIRSIZE)
			return -1;
		return bp.rootaddr + isect;
	}
	clust := fileclust(f, isect/bp.clustsize, cflag);
	if(clust < 0)
		return -1;
	return clust2sect(bp, clust) + isect%bp.clustsize;
}

#
# Look for a directory entry matching name: a file's long name, or its
# short one if it has no other; with lflag 0, the short name of every file,
# name being the eleven characters of one.
#
# With need 0, the entry, its sector held. Otherwise the place for a new
# one of need entries in a row, the directory grown if it has none: -1 if
# there is a file of the name, other than own; -2 if there is no room; -3
# if the directory cannot be read.
#
searchdir(f: ref Xfile, name: string, need: int, lflag: int, own: ref Dosptr): (int, ref Dosptr)
{
	xf := f.xf;
	bp := xf.ptr;
	dp :=  ref Dosptr(0,0,0,0,0,0,nil,nil,nil,nil,0);
	dp.paddr = f.ptr.addr;
	dp.poffset = f.ptr.offset;
	lfn := ref Lfn(nil, -1, 0);

	if(!lflag)
		name = short2name(name);

	# the free entries in a row: how many, the sectors they are in (the
	# last first), where in the first of those they begin
	have := 0;
	run: list of int;
	prevs: list of int;
	isect := 0;
Scan:
	for(; isect < Maxdirsect; isect++) {
		addr := fileaddr(f, isect, 0);
		if(addr < 0)
			break;
		p := getsect(xf, addr);
		if(p == nil)
			return (-3, nil);
		if(have > 0 && have < need)
			run = addr :: run;
		for(o:=0; o<bp.sectsize; o+=DOSDIRSIZE) {
			dattr := int p.iobuf[o+11];
			dname0 := int p.iobuf[o];
			if(dname0 == 16r00 || dname0 == DOSEMPTY) {
				lfnreset(lfn);
				if(have == 0){
					run = addr :: nil;
					dp.offset = o;
					dp.prevs = prevs;
				}
				if(dname0 == DOSEMPTY){
					have++;
					continue;
				}
				# nothing is after this
				if(debug)
					chat("end dir(0)...");
				putsect(p);
				if(have < need)
					have += (bp.sectsize-o)/DOSDIRSIZE;
				isect++;
				break Scan;
			}
			if(have < need)
				have = 0;

			if((dattr & DMLONG) == DLONG) {
				lfnslot(lfn, p.iobuf[o:o+DOSDIRSIZE]);
				continue;
			}
			if(dattr & DVLABEL) {
				lfnreset(lfn);
				continue;
			}

			buf := "";
			if(lflag)
				buf = lfntake(lfn, p.iobuf[o:o+DOSDIRSIZE]);
			lfnreset(lfn);
			if(buf == nil)
				buf = getname(p.iobuf[o:o+DOSDIRSIZE]);

			if(debug)
				chat(sys->sprint("cmp: [%s] [%s]", buf, name));
			if(mystrcmp(buf, name) != 0
			   && (!lflag || name != badentname(entpath(addr, o))))
				continue;
			if(own != nil && own.addr == addr && own.offset == o)
				continue;
			if(debug)
				chat("found\n");

			if(need) {
				putsect(p);
				return (-1,nil);
			}

			dp.addr = addr;
			dp.prevs = prevs;
			dp.offset = o;
			dp.p = p;
			return (0, dp);
		}
		putsect(p);
		prevs = addr :: nearest(prevs);
	}
	if(!need)
		return (-1, nil);

	# the row may go on past what is used of the directory, and past its end
	for(; have < need; have += bp.sectsize/DOSDIRSIZE) {
		addr := -1;
		if(isect < Maxdirsect)
			addr = fileaddr(f, isect++, 1);
		if(addr < 0)
			return (-2, nil);
		if(have == 0){
			run = nil;
			dp.offset = 0;
			dp.prevs = prevs;
		}
		run = addr :: run;
	}
	for(; tl run != nil; run = tl run)
		dp.nexts = hd run :: dp.nexts;
	dp.addr = hd run;
	return (0, dp);
}

searcherr(r: int): int
{
	case r {
	-1 =>	return Eexist;
	-2 =>	return Efull;
	* =>	return Eio;
	}
}

# the first of a list, or nothing: a name's 21 entries are in three sectors at most
nearest(l: list of int): list of int
{
	if(l == nil)
		return nil;
	return hd l :: nil;
}

#
# What a file called name is to have in directory f: the eleven characters
# of a short name no other file there has, and how many entries it takes. A
# name that is itself a short one takes one, unless that is what another
# file's long name is short for: then it is kept as a long one. own is the
# file, when it has an entry already. A nil name: too long for a FAT.
#
newname(f: ref Xfile, name: string, own: ref Dosptr): (string, int)
{
	n := len utf16(name);
	if(n > 255)
		return (nil, 0);
	if(isshort(name)){
		(b, x) := dosname(name);
		if(!hasshort(f, b+x, own))
			return (b+x, 1);
	}
	for(i := 1;; i++){
		sname := long2short(name, i);
		if(!hasshort(f, sname, own))
			return (sname, 1 + (n+DOSRUNES-1)/DOSRUNES);
	}
}

hasshort(f: ref Xfile, sname: string, own: ref Dosptr): int
{
	(r, dp) := searchdir(f, sname, 0, 0, own);
	if(r < 0)
		return 0;
	putsect(dp.p);
	return 1;
}

# the eleven characters of a short name as getname() gives them
short2name(sname: string): string
{
	a := array[11] of byte;
	for(i := 0; i < len a; i++)
		a[i] = byte sname[i];
	return getname(a);
}

emptydir(f: ref Xfile): int
{
	for(isect:=0; isect < Maxdirsect; isect++) {
		addr := fileaddr(f, isect, 0);
		if(addr < 0)
			break;

		p := getsect(f.xf, addr);
		if(p == nil)
			return -1;

		for(o:=0; o<f.xf.ptr.sectsize; o+=DOSDIRSIZE) {
			dname0 := p.iobuf[o];
			dattr := int p.iobuf[o+11];

			if(dname0 == byte 16r00) {
				putsect(p);
				return 0;
			}

			if(dname0 == byte DOSEMPTY || dname0 == byte '.')
				continue;

			if(dattr & DVLABEL)
				continue;		# ignore any long name entries: it's empty if there are no short ones

			putsect(p);
			return -1;
		}
		putsect(p);
	}
	return 0;
}

readdir(f:ref Xfile, offset: int, count: int): (int, array of byte)
{
	xf := f.xf;
	bp := xf.ptr;
	rcnt := 0;
	buf := array[Styx->DEFIOUNIT] of byte;
	lfn := ref Lfn(nil, -1, 0);

	if(count <= 0)
		return (0, nil);
	if(count > len buf)
		count = len buf;

	# no further than a directory can be long: a chain of clusters
	# that comes round to itself made one with no end, read for ever
Read:
	for(isect:=0; isect < Maxdirsect; isect++) {
		addr := fileaddr(f, isect, 0);
		if(addr < 0)
			break;
		p := getsect(xf, addr);
		if(p == nil)
			return (-1,nil);

		for(o:=0; o<bp.sectsize; o+=DOSDIRSIZE) {
			dname0 := int p.iobuf[o];
			dattr := int p.iobuf[o+11];

			if(dname0 == 16r00) {
				putsect(p);
				break Read;
			}

			if(dname0 == DOSEMPTY) {
				lfnreset(lfn);
				continue;
			}

			if(dname0 == '.') {
				dname1 := int p.iobuf[o+1];
				if(dname1 == ' ' || dname1 == 0)
					continue;
				dname2 := int p.iobuf[o+2];
				if(dname1 == '.' &&
				  (dname2 == ' ' || dname2 == 0))
					continue;
			}

			if((dattr & DMLONG) == DLONG) {
				lfnslot(lfn, p.iobuf[o:o+DOSDIRSIZE]);
				continue;
			}
			if(dattr & DVLABEL) {
				lfnreset(lfn);
				continue;
			}

			dir := getdir(p.iobuf[o:o+DOSDIRSIZE], addr, o);
			if((ln := lfntake(lfn, p.iobuf[o:o+DOSDIRSIZE])) != nil)
				dir.name = ln;
			fixname(dir);
			d := styx->packdir(*dir);
			if(offset > 0) {
				offset -= len d;
				continue;
			}
			if(rcnt+len d > count){
				putsect(p);
				break Read;
			}
			buf[rcnt:] = d;
			rcnt += len d;
			if(rcnt >= count) {
				putsect(p);
				break Read;
			}
		}
		putsect(p);
	}

	return (rcnt, buf[0:rcnt]);
}

walkup(f: ref Xfile): (int, ref Dosptr)
{
	bp := f.xf.ptr;
	dp := f.ptr;
	ndp:= ref Dosptr(0,0,0,0,0,0,nil,nil,nil,nil,0);
	ndp.addr = dp.paddr;
	ndp.offset = dp.poffset;

	if(debug)
		chat(sys->sprint("walkup: paddr=0x%x...", dp.paddr));

	if(dp.paddr == 0)
		return (0,ndp);

	p := getsect(f.xf, dp.paddr);
	if(p == nil)  
		return (-1,nil);

	if(debug)
		dirdump(p.iobuf[dp.poffset:dp.poffset+DOSDIRSIZE],dp.paddr,dp.poffset);

	xd := Dosdir.arr2Dd(p.iobuf[dp.poffset:dp.poffset+DOSDIRSIZE]);
	start := getstart(f.xf, xd);
	if(debug & CLUSTER_INFO)
		if(debug)
			chat(sys->sprint("start=0x%x...", start));
	putsect(p);
	if(start == 0)
		return (-1,nil);

	#
	# check that parent's . points to itself
	#
	p = getsect(f.xf, bp.dataaddr + (start-2)*bp.clustsize);
	if(p == nil)
		return (-1,nil);

	if(debug)
		dirdump(p.iobuf,0,0);

	xd = Dosdir.arr2Dd(p.iobuf);
	if(p.iobuf[0]!= byte '.' ||
	   p.iobuf[1]!= byte ' ' ||
	   start != getstart(f.xf, xd)) { 
 		if(p!=nil) 
			putsect(p);
		return (-1,nil);
	}

	if(debug)
		dirdump(p.iobuf[DOSDIRSIZE:],0,0);

	#
	# parent's .. is the next entry, and has start of parent's parent
	#
	xd = Dosdir.arr2Dd(p.iobuf[DOSDIRSIZE:]);
	if(p.iobuf[32] != byte '.' || p.iobuf[33] != byte '.') { 
 		if(p != nil) 
			putsect(p);
		return (-1,nil);
	}

	#
	# we're done if parent is root
	#
	pstart := getstart(f.xf, xd);
	putsect(p);
	if(pstart == 0)
		return (0, ndp);

	#
	# check that parent's . points to itself
	#
	p = getsect(f.xf, clust2sect(bp, pstart));
	if(p == nil) {
		if(debug)
			chat(sys->sprint("getsect %d failed\n", pstart));
		return (-1,nil);
	}
	if(debug)
		dirdump(p.iobuf,0,0);
	xd = Dosdir.arr2Dd(p.iobuf);
	if(p.iobuf[0]!= byte '.' ||
	   p.iobuf[1]!=byte ' ' || 
	   pstart!=getstart(f.xf, xd)) { 
 		if(p != nil) 
			putsect(p);
		return (-1,nil);
	}

	#
	# parent's parent's .. is the next entry, and has start of parent's parent's parent
	#
	if(debug)
		dirdump(p.iobuf[DOSDIRSIZE:],0,0);

	xd = Dosdir.arr2Dd(p.iobuf[DOSDIRSIZE:]);
	if(xd.name[0] != '.' || xd.name[1] !=  '.') { 
 		if(p != nil) 
			putsect(p);
		return (-1,nil);
	}
	ppstart :=getstart(f.xf, xd);
	putsect(p);

	#
	# Search the parent's parent's parent for the entry of the parent's
	# parent: the directory that starts where that does. Its ".." names
	# cluster 0 when it is the root, which on FAT32 is a chain like any
	# other's and on the others the area kept for it. (Only the first
	# cluster was searched, again and again; and the low half of a
	# FAT32 start was compared, with any entry's.)
	#
	clust := ppstart;
	if(clust == 0)
		clust = bp.rootclust;
	k: int;
	for(so := 0; so < Maxdirsect; so++) {
		if(clust == 0) {
			if(so*bp.sectsize >= bp.rootsize*DOSDIRSIZE)
				break;
			k = bp.rootaddr + so;
		} else {
			if(so != 0 && so%bp.clustsize == 0 && (clust = getfat(f.xf, clust)) <= 0)
				break;
			k = clust2sect(bp, clust) + so%bp.clustsize;
		}
		p = getsect(f.xf, k);
		if(p == nil)
			break;
		for(o := 0; o<bp.sectsize; o+=DOSDIRSIZE) {
			c := int p.iobuf[o];
			if(c == 16r00){
				putsect(p);
				return (-1, nil);
			}
			if(c == DOSEMPTY || c == '.' || (int p.iobuf[o+11] & (DVLABEL|DDIR)) != DDIR)
				continue;
			if(getstart(f.xf, Dosdir.arr2Dd(p.iobuf[o:o+DOSDIRSIZE])) == pstart) {
				putsect(p);
				ndp.paddr = k;
				ndp.poffset = o;
				return (0, ndp);
			}
		}
		putsect(p);
	}
	return (-1, nil);
}

readfile(f: ref Xfile, offset: big, count: int): (int, array of byte)
{
	xf := f.xf;
	bp := xf.ptr;
	dp := f.ptr;

	length := bytes2len(dp.p.iobuf[dp.offset+28:dp.offset+32]);
	rcnt := 0;
	if(offset < big 0 || offset >= length)
		return (0,nil);
	if(count > Styx->DEFIOUNIT)
		count = Styx->DEFIOUNIT;
 	buf := array[Styx->DEFIOUNIT] of byte;
	if(big count >= length - offset)
		count = int (length - offset);
	isect := int (offset/big bp.sectsize);
	o := int (offset%big bp.sectsize);
	while(count > 0) {
		addr := fileaddr(f, isect++, 0);
		if(addr < 0)
			break;
		c := bp.sectsize - o;
		if(c > count)
			c = count;
		p := getsect(xf, addr);
		if(p == nil)
			return (-1, nil);
		buf[rcnt:] = p.iobuf[o:o+c];
		putsect(p);
		count -= c;
		rcnt += c;
		o = 0;
	}
	return (rcnt, buf[0:rcnt]);
}

writefile(f: ref Xfile, buf: array of byte, offset: big, count: int): int
{
	xf := f.xf;
	bp := xf.ptr;
	dp := f.ptr;
	addr := 0;
	c: int;
	rcnt := 0;
	p: ref Iosect;

	d := dp.d;
	if(d == nil)
		d = Dosdir.arr2Dd(dp.p.iobuf[dp.offset:dp.offset+DOSDIRSIZE]);
	dlen := bytes2len(d.length);
	if(count > 0 && offset > dlen)
		zerotail(f, dlen);
	isect := int (offset/big bp.sectsize);

	o := int (offset%big bp.sectsize);
	while(count > 0) {
		addr = fileaddr(f, isect++, 1);
		if(addr < 0)
			break;
		c = bp.sectsize - o;
		if(c > count)
			c = count;
		if(c == bp.sectsize){
			p = getosect(xf, addr);
			if(p == nil)
				return -1;
			p.flags = 0;
		}else{
			p = getsect(xf, addr);
			if(p == nil)
				return -1;
		}
		p.iobuf[o:] = buf[rcnt:rcnt+c];
		p.flags |= BMOD;
		putsect(p);
		count -= c;
		rcnt += c;
		o = 0;
	}
	if(addr < 0){
		# full: what clusters were had and hold nothing go back
		length := offset + big rcnt;
		if(rcnt == 0 || length < dlen)
			length = dlen;
		trimchain(f, length);
	}
	if(rcnt <= 0 && addr < 0)
		return -2;
	if(rcnt > 0 && offset + big rcnt > dlen)
		len2bytes(d.length, offset + big rcnt);
	#
	# Stamp the time if we can, but WRITE THE ENTRY BACK REGARDLESS.
	#
	# The data sectors were written at the top of this function. The
	# directory entry is what records how much of the file is now
	# valid, so if anything between the two aborts, the bytes are on
	# the card and nothing points at them -- a file that has silently
	# not grown, which is far worse than one with a doubtful date.
	# puttime is the only thing in that gap and it depends on the
	# clock, which on a machine with no RTC is exactly the thing least
	# to be relied on.
	#
	{
		puttime(d);
	} exception {
	* =>
		;	# a bad clock must not cost us the file
	}
	dp.p.flags |= BMOD;
	dp.p.iobuf[dp.offset:] = Dosdir.Dd2arr(d);
	return rcnt;
}

#
# What is past a file's end in its last cluster is whatever was there: it
# is zeroed before the file grows over it.
#
zerotail(f: ref Xfile, length: big)
{
	bp := f.xf.ptr;
	csize := big (bp.clustsize*bp.sectsize);
	for(end := (length+csize-big 1)/csize*csize; length < end; ){
		addr := fileaddr(f, int (length/big bp.sectsize), 0);
		if(addr < 0)
			return;
		p := getsect(f.xf, addr);
		if(p == nil)
			return;
		for(o := int (length%big bp.sectsize); o < bp.sectsize; o++){
			p.iobuf[o] = byte 0;
			length++;
		}
		p.flags |= BMOD;
		putsect(p);
	}
}

# end the file's chain with the cluster its length ends in
trimchain(f: ref Xfile, length: big)
{
	xf := f.xf;
	csize := big (xf.ptr.clustsize*xf.ptr.sectsize);
	d := Dosdir.arr2Dd(f.ptr.p.iobuf[f.ptr.offset:f.ptr.offset+DOSDIRSIZE]);
	clust := getstart(xf, d);
	if(length > big 0){
		clust = fileclust(f, int ((length-big 1)/csize), 0);
		if(clust < 0)
			return;
		next := getfat(xf, clust);
		if(next > 0)
			putfat(xf, clust, int 16rffffffff);
		clust = next;
	}else{
		putstart(xf, d, 0);
		f.ptr.p.flags |= BMOD;
	}
	freechain(xf, clust);
	forgetclust(f);
}

freechain(xf: ref Xfs, clust: int)
{
	while(clust > 0) {
		next := getfat(xf, clust);
		putfat(xf, clust, 0);
		clust = next;
	}
}

setlength(f: ref Xfile, length: big): int
{
	d := Dosdir.arr2Dd(f.ptr.p.iobuf[f.ptr.offset:f.ptr.offset+DOSDIRSIZE]);
	dlen := bytes2len(d.length);
	if(length > dlen){
		zerotail(f, dlen);
		if(fileaddr(f, int ((length-big 1)/big f.xf.ptr.sectsize), 1) < 0){
			trimchain(f, dlen);
			return Efull;
		}
	}else
		trimchain(f, length);
	len2bytes(d.length, length);
	puttime(d);
	f.ptr.p.flags |= BMOD;
	return 0;
}

truncfile(f: ref Xfile): int
{
	xf := f.xf;
#	bp := xf.ptr;
	dp := f.ptr;
	d := Dosdir.arr2Dd(dp.p.iobuf[dp.offset:dp.offset+DOSDIRSIZE]);

	clust := getstart(f.xf, d);
	putstart(f.xf, d, 0);
	if(!dp.loop)
		freechain(xf, clust);
	len2bytes(d.length, big 0);

	dp.p.iobuf[dp.offset:] = Dosdir.Dd2arr(d);
	forgetclust(f);
	dp.p.flags |= BMOD;

	return 0;
}

getdir(arr: array of byte, addr,offset: int) :ref Sys->Dir 
{
	dp := ref Sys->Dir;

	if(arr == nil || addr == 0) {
		dp.name = "/";
		dp.qid.path = big 0;
		dp.qid.qtype = Sys->QTDIR;
		dp.length = big 0;
		dp.mode = Sys->DMDIR|8r777;
	}
	else {
		dp.name = getname(arr);
		for(i:=0; i < len dp.name; i++)
			if(dp.name[i]>='A' && dp.name[i]<='Z')
				dp.name[i] = dp.name[i]-'A'+'a';

		# dp.qid.path = bytes2short(d.start); 
		dp.qid.path = entpath(addr, offset);
		dattr := int arr[11];

		if(dattr & DRONLY)
			dp.mode = 8r444;
		else
			dp.mode = 8r666;

		dp.atime = gtime(arr);
		dp.mtime = dp.atime;
		if(dattr & DDIR) {
			dp.length = big 0;
			dp.qid.qtype |= Styx->QTDIR;
			dp.mode |= Sys->DMDIR|8r111;
		}
		else 
			dp.length = bytes2len(arr[28:32]);

		if(dattr & DSYSTEM){
			dp.mode |= Styx->DMEXCL;
			dp.qid.qtype |= Styx->QTEXCL;
		}
	}

	dp.qid.vers = 0;
	dp.dtype = 0;
	dp.dev = 0;
	dp.uid = "dos";
	dp.gid = "srv";

	return dp;
}

putdir(d: ref Dosdir, dp: ref Sys->Dir)
{
	if(dp.mode & 2)
		d.attr &= byte ~DRONLY;
	else
		d.attr |= byte DRONLY;

	if(dp.mode & Styx->DMEXCL)
		d.attr |= byte DSYSTEM;
	else
		d.attr &= byte ~DSYSTEM;
	xputtime(d, dp.mtime);
}

# a short name may have a blank in it; those at its end are not of it
getname(arr: array of byte): string
{
	p := getpart(arr[0:8]);
	if(len p > 0 && p[0] == 16r05)
		p[0] = 16re5;
	if((x := getpart(arr[8:11])) != nil)
		p += "." + x;
	return p;
}

getpart(a: array of byte): string
{
	p: string;
	for(i := 0; i < len a && a[i] != byte 0; i++)
		p[len p] = int a[i];
	while(p != nil && p[len p-1] == ' ')
		p = p[0:len p-1];
	return p;
}

dosname(p: string): (string, string)
{
	name := "        ";
	for(i := 0; i < len p && i < 8; i++) {
		c := p[i];
		if(c >= 'a' && c <= 'z')
			c += 'A'-'a';
		else if(c == '.')
			break;
		name[i] = c;
	}
	ext := "   ";
	for(j := len p - 1; j >= i; j--) {
		if(p[j] == '.') {
			q := 0;
			for(j++; j < len p && q < 3; j++) {
				c := p[j];
				if(c >= 'a' && c <= 'z')
					c += 'A'-'a';
				ext[q++] = c;
			}
			break;
		}
	}
	return (name, ext);
}

mystrcmp(s1, s2: string): int
{
	n := len s1;
	if(n != len s2)
		return 1;

	for(i := 0; i < n; i++) {
		c := s1[i];
		if(c >= 'A' && c <= 'Z')
			c -= 'A'-'a';
		d := s2[i];
		if(d >= 'A' && d <= 'Z')
			d -= 'A'-'a';
		if(c != d)
			return 1;
	}
	return 0;
}

#
# whether a name can be a short one, one to eight characters and, after a
# point, one to three
#
isshort(s: string): int
{
	n := 0;		# in this part
	max := 8;
	for(i := 0; i < len s; i++)
		if(s[i] == '.'){
			if(n == 0 || max == 3)
				return 0;
			max = 3;
			n = 0;
		}else if(s[i] >= len isdos || !isdos[s[i]] || ++n > max)
			return 0;
	return n > 0;
}

#
# A long name is slots N..1 in front of its 8.3 entry, slot N marked
# 16r40, every slot carrying the checksum of that 8.3 name.  Slots that
# are out of sequence or whose checksum does not match are orphans -- a
# create that failed after putlongname, or another system's leftovers --
# and belong to nothing: taking them as they come glued an orphan onto
# the next file's name ("NotoSansCJKNotoSansCJK"), and a set whose sum
# is not its 8.3 entry's is not that file's name at all (#673).  Such a
# file answers to its 8.3 name, as it does everywhere else.
#
Lfn: adt {
	name:	string;
	next:	int;	# ordinal the next slot must carry: 0 when complete, -1 when none
	sum:	int;
};

lfnreset(l: ref Lfn)
{
	l.name = nil;
	l.next = -1;
}

lfnslot(l: ref Lfn, e: array of byte)
{
	ord := int e[0];
	if(ord & 16r40){
		l.name = getnamesect(e);
		l.next = (ord & 16r3f) - 1;
		l.sum = int e[13];
		return;
	}
	if(l.next <= 0 || ord != l.next || int e[13] != l.sum){
		lfnreset(l);
		return;
	}
	l.name = getnamesect(e) + l.name;
	l.next--;
}

# the long name for 8.3 entry e, if the slots before it are really its
lfntake(l: ref Lfn, e: array of byte): string
{
	s: string;
	if(l.next == 0 && l.sum == entsum(e))
		s = joinpairs(l.name);
	lfnreset(l);
	return s;
}

# the long-name checksum of an 8.3 entry, as it is on the disk
entsum(e: array of byte): int
{
	sum := 0;
	for(i := 0; i < 11; i++)
		sum = ((((sum&1)<<7) | ((sum&16rfe)>>1)) + int e[i]) & 16rff;
	return sum;
}

getnamesect(arr: array of byte): string
{
	s: string;
	c: int;

	for(i := 1; i < 11; i += 2) {
		c = int arr[i] | (int arr[i+1] << 8);
		if(c == 0)
			return s;
		s[len s] = c;
	}
	for(i = 14; i < 26; i += 2) {
		c = int arr[i] | (int arr[i+1] << 8);
		if(c == 0)
			return s;
		s[len s] = c;
	}
	for(i = 28; i < 32; i += 2) {
		c = int arr[i] | (int arr[i+1] << 8);
		if(c == 0)
			return s;
		s[len s] = c;
	}
	return s;
}

#
# a string as a long name keeps it, a rune past 16rFFFF as two; and back
# (such a rune was cut to its low half, and the file had another's name)
#
utf16(s: string): array of int
{
	n := len s;
	for(i := 0; i < len s; i++)
		if(s[i] > 16rFFFF)
			n++;
	a := array[n] of int;
	n = 0;
	for(i = 0; i < len s; i++){
		c := s[i];
		if(c > 16rFFFF){
			a[n++] = 16rD800 | (c-16r10000)>>10;
			c = 16rDC00 | (c-16r10000)&16r3FF;
		}
		a[n++] = c;
	}
	return a;
}

joinpairs(s: string): string
{
	t: string;
	for(i := 0; i < len s; i++){
		c := s[i];
		if(c >= 16rD800 && c < 16rDC00 && i+1 < len s && s[i+1] >= 16rDC00 && s[i+1] < 16rE000)
			c = 16r10000 + ((c&16r3FF)<<10 | s[++i]&16r3FF);
		t[len t] = c;
	}
	return t;
}

#
# The val'th short name to try for a long one: what a short name can have
# of it, up to six characters, a ~ and the number. A directory with four
# files of names so alike has two characters and a hash of the name
# instead, so that a thousand of them do not take a thousand searches each.
# (Anything was put in a short name: a rune as its low byte, which for some
# is the mark of a directory's end or of an entry removed.)
#
long2short(src: string, val: int): string
{
	for(ext := len src-1; ext >= 0 && src[ext] != '.'; ext--)
		;
	x := "";
	if(ext < 0)
		ext = len src;
	else
		x = shortpart(src[ext+1:], 3);
	tag := "~" + string val;
	b := "";
	if(val > 4){
		h := val;
		for(i := 0; i < len src; i++)
			h = h*31 + src[i];
		b = sys->sprint("%s%.4uX", shortpart(src[0:ext], 2), h & 16rFFFF);
		tag = "~1";
	}else
		b = shortpart(src[0:ext], 8 - len tag);
	return sys->sprint("%-8s%-3s", b+tag, x);
}

shortpart(s: string, n: int): string
{
	t: string;
	for(i := 0; i < len s && len t < n; i++){
		c := s[i];
		if(c == '.' || c == ' ' || c == '\t')
			continue;
		if(c >= 'a' && c <= 'z')
			c += 'A'-'a';
		else if((c < 'A' || c > 'Z') && (c >= len isdos || !isdos[c]))
			c = '_';
		t[len t] = c;
	}
	return t;
}

getfat(xf: ref Xfs, n: int): int
{
	bp := xf.ptr;
	k := 0; 

	if(n < 2 || n >= bp.fatclusters)
		return -1;
	fb := bp.fatbits;
	# within the FAT by dosfs's bound on fatclusters; asked again
	# here, as bigs, and answered rather than died on
	if((big fb * big n) >> 3 >= big bp.fatsize * big bp.sectsize)
		return -1;
	k = (fb*n) >> 3;

	sect := k/bp.sectsize + bp.fataddr;
	o := k%bp.sectsize;
	p := getsect(xf, sect);
	if(p == nil)
		return -1;
	k = int p.iobuf[o++];
	if(o >= bp.sectsize) {
		putsect(p);
		p = getsect(xf, sect+1);
		if(p == nil)
			return -1;
		o = 0;
	}
	k |= int p.iobuf[o++]<<8;
	if(fb == 32){
		# fat32 is really fat28
		k |= int p.iobuf[o++] << 16;
		k |= (int p.iobuf[o] & 16r0F) << 24;
		fb = 28;
	}
	putsect(p);
	if(fb == 12) {
		if(n&1)
			k >>= 4;
		else
			k &= 16rfff;
	}

	if(debug & FAT_INFO)
		chat(sys->sprint("fat(0x%x)=0x%x...", n, k));

	#
	# check for out of range
	#
	if(k >= (1<<fb) - 8)
		return -1;
	# and for a link to what is no cluster: the chain ends there
	if(k != 0 && !okclust(bp, k))
		return -1;
	return k;
}

#
# A FAT32 volume keeps a free-cluster count and a next-free hint in its
# FSInfo sector. Nothing here keeps them up to date, so before the FAT
# first changes they are set to 0xFFFFFFFF, "unknown", which the
# specification allows and every reader must handle: it counts the FAT
# itself. Left alone they would be wrong after the first write (fsck
# reports it, and a host could believe the disk fuller or emptier than
# it is).
#
fsinfounknown(xf: ref Xfs)
{
	bp := xf.ptr;
	bp.fsinfodone = 1;
	if(bp.fsinfo <= 0 || bp.fsinfo >= bp.nresrv)
		return;
	p := getsect(xf, bp.fsinfo);
	if(p == nil)
		return;
	b := p.iobuf;
	if(len b < 512 || string b[0:4] != "RRaA" || string b[484:488] != "rrAa" ||
	   int b[510] != 16r55 || int b[511] != 16rAA){
		putsect(p);
		return;
	}
	for(i := 488; i < 496; i++)
		b[i] = byte 16rFF;
	p.flags |= BMOD;
	putsect(p);
}

putfat(xf: ref Xfs, n, val: int)
{
	bp := xf.ptr;
	# not a cluster of this volume: nothing is written, and the
	# server goes on (it ended here, for a number off the card)
	if(n < 2 || n >= bp.fatclusters ||
	   (big bp.fatbits * big n) >> 3 >= big bp.fatsize * big bp.sectsize){
		chat(sys->sprint("putfat: cluster %d is not in the FAT\n", n));
		return;
	}
	if(bp.fatbits == 32 && !bp.fsinfodone)
		fsinfounknown(xf);
	k := (bp.fatbits*n) >> 3;
	sect := k/bp.sectsize + bp.fataddr;
	for(; sect<bp.rootaddr; sect+=bp.fatsize) {
		o := k%bp.sectsize;
		p := getsect(xf, sect);
		if(p == nil)
			continue;
		case bp.fatbits {
		12 =>
			if(n&1) {
				p.iobuf[o] &= byte 16r0f;
				p.iobuf[o++] |= byte (val<<4);
				if(o >= bp.sectsize) {
					p.flags |= BMOD;
					putsect(p);
					p = getsect(xf, sect+1);
					if(p == nil)
						continue;
					o = 0;
				}
				p.iobuf[o] = byte (val>>4);
			}
			else {
				p.iobuf[o++] = byte val;
				if(o >= bp.sectsize) {
					p.flags |= BMOD;
					putsect(p);
					p = getsect(xf, sect+1);
					if(p == nil)
						continue;
					o = 0;
				}
				p.iobuf[o] &= byte 16rf0;
				p.iobuf[o] |= byte ((val>>8)&16r0f);
			}
		16 =>
			p.iobuf[o++] = byte val;
			p.iobuf[o] = byte (val>>8);
		32 =>	# fat32 is really fat28
			p.iobuf[o++] = byte val;
			p.iobuf[o++] = byte (val>>8);
			p.iobuf[o++] = byte (val>>16);
			p.iobuf[o] = byte ((int p.iobuf[o] & 16rF0) | ((val>>24) & 16r0F));
		* =>
			panic("putfat fatbits");
		}

		p.flags |= BMOD;
		putsect(p);
	}
}

falloc(xf: ref Xfs): int
{
	bp := xf.ptr;
	n := bp.freeptr;
	for(;;) {
		if(getfat(xf, n) == 0 && n != bp.rootclust)	# whatever the FAT says of the root
			break;
		if(++n >= bp.fatclusters)
			n = FATRESRV;
		if(n == bp.freeptr)
			return 0;
	}
	bp.freeptr = n+1;
	if(bp.freeptr >= bp.fatclusters)
		bp.freeptr = FATRESRV;
	putfat(xf, n, int 16rffffffff);
	k := clust2sect(bp, n);
	for(i:=0; i<bp.clustsize; i++) {
		p := getosect(xf, k+i);
		if(p == nil)
			return -1;
		for(j:=0; j<len p.iobuf; j++)
			p.iobuf[j] = byte 0;
		p.flags = BMOD;
		putsect(p);
	}
	return n;
}

clust2sect(bp: ref Dosbpb, clust: int): int
{
	return bp.dataaddr + (clust - FATRESRV)*bp.clustsize;
}

sect2clust(bp: ref Dosbpb, sect: int): int
{
	c := (sect - bp.dataaddr) / bp.clustsize + FATRESRV;
	# assert(sect == clust2sect(bp, c));
	return c;
}

bootdump(b: ref Dosboot)
{
	chat(sys->sprint("magic: 0x%2.2x 0x%2.2x 0x%2.2x\n",
		int b.magic[0], int b.magic[1], int b.magic[2]));
	chat(sys->sprint("version: \"%8.8s\"\n", string b.version));
	chat(sys->sprint("sectsize: %d\n", bytes2short(b.sectsize)));
	chat(sys->sprint("allocsize: %d\n", int b.clustsize));
	chat(sys->sprint("nresrv: %d\n", bytes2short(b.nresrv)));
	chat(sys->sprint("nfats: %d\n", int b.nfats));
	chat(sys->sprint("rootsize: %d\n", bytes2short(b.rootsize)));
	chat(sys->sprint("volsize: %d\n", bytes2short(b.volsize)));
	chat(sys->sprint("mediadesc: 0x%2.2x\n", int b.mediadesc));
	chat(sys->sprint("fatsize: %d\n", bytes2short(b.fatsize)));
	chat(sys->sprint("trksize: %d\n", bytes2short(b.trksize)));
	chat(sys->sprint("nheads: %d\n", bytes2short(b.nheads)));
	chat(sys->sprint("nhidden: %d\n", bytes2int(b.nhidden)));
	chat(sys->sprint("bigvolsize: %d\n", bytes2int(b.bigvolsize)));
	chat(sys->sprint("driveno: %d\n", int b.driveno));
	chat(sys->sprint("bootsig: 0x%2.2x\n", int b.bootsig));
	chat(sys->sprint("volid: 0x%8.8x\n", bytes2int(b.volid)));
	chat(sys->sprint("label: \"%11.11s\"\n", string b.label));
}

xputtime(d: ref Dosdir, s: int)
{
	#
	# Ask the clock, do not extrapolate from when we mounted.
	#
	# This used to take the time once in dossetup() and add elapsed
	# milliseconds to it, which is a fair optimisation on a machine
	# whose clock is already right when a filesystem is mounted. It is
	# wrong here: the card is mounted during boot and the clock is set
	# afterwards, from the network, so every file written was stamped
	# relative to 1 January 1970 plus however long the machine had
	# been up -- "Jan 01 00:01" on a system that knew perfectly well
	# it was 2026.
	#
	# A read of /dev/time per timestamp is nothing beside the block
	# I/O it accompanies.
	#
	if(s == 0)
		t := daytime->local(daytime->now());
	else
		t = daytime->local(s);
	x := (t.hour<<11) | (t.min<<5) | (t.sec>>1);
	d.time[0] = byte x;
	d.time[1] = byte (x>>8);
	#
	# FAT counts years from 1980 and cannot represent anything
	# earlier, so a date before then is clamped rather than encoded.
	#
	# Without this, t.year-80 goes NEGATIVE and shifts a negative
	# number into the date field -- and a machine with no
	# battery-backed clock starts at 1970, so that is every file
	# written before the network sets the time. A wrong-but-valid
	# 1980 stamp is a great deal better than a field whose value
	# depends on how a negative shift happens to land.
	#
	yr := t.year - 80;
	if(yr < 0){
		yr = 0;
		t.mon = 0;
		t.mday = 1;
	}
	x = (yr<<9) | ((t.mon+1)<<5) | t.mday;
	d.date[0] = byte x;
	d.date[1] = byte (x>>8);
}

puttime(d: ref Dosdir)
{
	xputtime(d, 0);
}

gtime(a: array of byte): int
{
	tm := ref Daytime->Tm;
	i := bytes2short(a[22:24]);	# dos time
	tm.hour = i >> 11;
	tm.min = (i>>5) & 63;
	tm.sec = (i & 31) << 1;
	i = bytes2short(a[24:26]);	# dos date
	tm.year = 80 + (i>>9);
	tm.mon = ((i>>5) & 15) - 1;
	tm.mday = i & 31;
	#
	# A date that is none, which is what a zero is and a damaged entry
	# has: the oldest time there is. (The month was an index, and one
	# entry with such a date ended the server when it was listed.)
	#
	if(tm.mon < 0 || tm.mon > 11 || tm.mday < 1 || tm.hour > 23 || tm.min > 59 || tm.sec > 59)
		return 0;
	tm.tzoff = tzoff;	# DOS time is local time
	return daytime->tm2epoch(tm);
}

dirdump(arr: array of byte, addr, offset: int)
{
	if(!debug)
		return;
	attrchar:= "rhsvda67";
	d := Dosdir.arr2Dd(arr);
	buf := sys->sprint("\"%.8s.%.3s\" ", d.name, d.ext);
	p_i:=7;

	for(i := 16r80; i != 0; i >>= 1) {
		if((d.attr & byte i) ==  byte i)
			ch := attrchar[p_i];
		else 
			ch = '-'; 
		buf += sys->sprint("%c", ch);
		p_i--;
	}

	i = bytes2short(d.time);
	buf += sys->sprint(" %2.2d:%2.2d:%2.2d", i>>11, (i>>5)&63, (i&31)<<1);
	i = bytes2short(d.date);
	buf += sys->sprint(" %2.2d.%2.2d.%2.2d", 80+(i>>9), (i>>5)&15, i&31);
	buf += sys->sprint(" %d %d", bytes2short(d.start), bytes2short(d.length));
	buf += sys->sprint(" %d %d\n",addr,offset);
	chat(buf);
}

putnamesect(longname: array of int, curslot: int, first: int, sum: int, a: array of byte)
{
	for(i := 0; i < DOSDIRSIZE; i++)
		a[i] = byte 16rFF;
	if(first)
		a[0] = byte (16r40 | curslot);
	else 
		a[0] = byte curslot;
	a[11] = byte DLONG;
	a[12] = byte 0;
	a[13] = byte sum;
	a[26] = byte 0;
	a[27] = byte 0;
	# a[1:1+10] = characters 1 to 5
	n := len longname;
	j := (curslot-1)*DOSRUNES;
	for(i = 1; i < 1+10; i += 2){
		c := 0;
		if(j < n)
			c = longname[j++];
		a[i] = byte c;
		a[i+1] = byte (c >> 8);
		if(c == 0)
			return;
	}
	# a[14:14+12] = characters 6 to 11
	for(i = 14; i < 14+12; i += 2){
		c := 0;
		if(j < n)
			c = longname[j++];
		a[i] = byte c;
		a[i+1] = byte (c >> 8);
		if(c == 0)
			return;
	}
	# a[28:28+4] characters 12 to 13
	for(i = 28; i < 28+4; i += 2){
		c := 0;
		if(j < n)
			c = longname[j++];
		a[i] = byte c;
		a[i+1] = byte (c>>8);
		if(c == 0)
			return;
	}
}

putlongname(xf: ref Xfs, ndp: ref Dosptr, longname: string, sname: string): int
{
	name := utf16(longname);
	bp := xf.ptr;
	first := 1;
	sum := aliassum(sname);
	for(nds := (len name+DOSRUNES-1)/DOSRUNES; nds > 0; nds--) {
		putnamesect(name, nds, first, sum, ndp.p.iobuf[ndp.offset:]);
		first = 0;
		ndp.offset += DOSDIRSIZE;
		if(ndp.offset == bp.sectsize) {
			if(debug)
				chat(sys->sprint("long name %s entry %d/%d crossing sector, addr=%d", longname, nds, (len name+DOSRUNES-1)/DOSRUNES, ndp.addr));
			ndp.p.flags |= BMOD;
			putsect(ndp.p);
			ndp.p = nil;
			ndp.d = nil;

			# the next long entry, or the short one, is in the next
			# of the sectors searchdir found for them
			if(ndp.nexts == nil)
				return -1;
			ndp.prevs = ndp.addr :: nearest(ndp.prevs);
			ndp.addr = hd ndp.nexts;
			ndp.nexts = tl ndp.nexts;
			ndp.p = getsect(xf, ndp.addr);
			if(ndp.p == nil)
				return -1;
			ndp.offset = 0;
		}
	}
	return 0;
}

bytes2int(a: array of byte): int 
{
	return (((((int a[3] << 8) | int a[2]) << 8) | int a[1]) << 8) | int a[0];
}

# a file's length: 32 bits, and none of them a sign
bytes2len(a: array of byte): big
{
	return big bytes2int(a) & Maxlen;
}

len2bytes(a: array of byte, n: big)
{
	for(i := 0; i < 4; i++)
		a[i] = byte (n >> 8*i);
}

bytes2short(a: array of byte): int 
{
	return (int a[1] << 8) | int a[0];
}

chat(s: string)
{
	if(debug)
		sys->fprint(sys->fildes(2), "%s", s);
}

panic(s: string)
{
	sys->fprint(sys->fildes(2), "dosfs: panic: %s\n", s);
	if(pflag)
		<-chan of int;	# hang here
	raise "fail:panic";
}

Dosboot.arr2Db(arr: array of byte): ref Dosboot
{
	db := ref Dosboot;
	db.magic = arr[0:3];
	db.version = arr[3:11];
	db.sectsize = arr[11:13];
	db.clustsize = arr[13];
	db.nresrv = arr[14:16];
	db.nfats = arr[16];
	db.rootsize = arr[17:19];
	db.volsize = arr[19:21];
	db.mediadesc = arr[21];
	db.fatsize = arr[22:24];
	db.trksize = arr[24:26];
	db.nheads = arr[26:28];
	db.nhidden = arr[28:32];
	db.bigvolsize = arr[32:36];
	db.driveno = arr[36];
	db.bootsig = arr[38];
	db.volid = arr[39:43];
	db.label = arr[43:54];
	return db;
}

Dosdir.arr2Dd(arr: array of byte): ref Dosdir
{
	dir := ref Dosdir;
	for(i := 0; i < 8; i++)
		dir.name[len dir.name] = int arr[i];
	for(; i < 11; i++)
		dir.ext[len dir.ext] = int arr[i];
	dir.attr = arr[11];
	dir.reserved = arr[12:22];
	dir.time = arr[22:24];
	dir.date = arr[24:26];
	dir.start = arr[26:28];
	dir.length = arr[28:32];
	return dir;
}

Dosdir.Dd2arr(d: ref Dosdir): array of byte
{
	a := array[32] of byte;
	i:=0;
	for(j := 0; j < len d.name; j++)
		a[i++] = byte d.name[j];
	for(; j<8; j++)
		a[i++]= byte 0;
	for(j=0; j<len d.ext; j++)
		a[i++] = byte d.ext[j];
	for(; j<3; j++)
		a[i++]= byte 0;
	a[i++] = d.attr;
	for(j=0; j<10; j++)
		a[i++] = d.reserved[j];
	for(j=0; j<2; j++)
		a[i++] = d.time[j];
	for(j=0; j<2; j++)
		a[i++] = d.date[j];
	for(j=0; j<2; j++)
		a[i++] = d.start[j];
	for(j=0; j<4; j++)
		a[i++] = d.length[j];
	return a;
}

#
# checksum of short name for use in long name directory entries
# assumes sname is already padded correctly to 8+3
#
aliassum(sname: string): int
{
	i := 0;
	for(sum:=0; i<11; i++)
		sum = (((sum&1)<<7)|((sum&16rfe)>>1))+sname[i];
	return sum;
}

#
# track i/o
#

# An Xfs represents the root of an external file system, anchored
# to the server and the client
Xfs: adt {
	next:cyclic ref Xfs;
	name: string;	# of file containing external f.s. 
	qid: Sys->Qid;	# of file containing external f.s. 
	refn: int;		# attach count 
	rootqid: Sys->Qid;	# of inferno constructed root directory 
	dev: ref Sys->FD;  # FD of the file containing external f.s.
	fmt: int;		# successfully read format
	offset: big;		# BYTE offset of the file system in the device: past 2GB on a big disk
	ptr: ref Dosbpb;
};

# An Xfile represents the mapping of fid's & qid's to the server.
Xfile: adt {
	next: cyclic ref Xfile;		# in hash bucket 
	client: int;
	fid: int;
	flags: int;
	qid: Sys->Qid;
	xf: ref Xfs;
	ptr: ref Dosptr;
	old: ref Iosect;	# open as another file was put in its place: its entry, at 0 (replace)
};

Iosect: adt
{
	next: cyclic ref Iosect;
	flags: int;
	t: cyclic ref Iotrack;
	iobuf: array of byte;
};

Iotrack: adt 
{
	flags: int;
	xf: ref Xfs;
	addr: int;
	next: cyclic ref Iotrack;		# in lru list 
	prev: cyclic ref Iotrack;
	hnext: cyclic ref Iotrack;		# in hash list 
	hprev: cyclic ref Iotrack;
	refn: int;
	tp: cyclic ref Track;
};

Track: adt
{
	create: fn(): ref Track;
	p: cyclic array of ref Iosect;
	buf: array of byte;
};

BMOD: con	1<<0;
BIMM: con	1<<1;
BSTALE: con	1<<2;

#
# The sector cache: NIOBUF tracks of sect2trk sectors, found through
# HIOB hash buckets. It was 20 tracks of 9 -- 90 KB, a floppy's worth,
# from when that was what this served. A native board's whole /dis and
# /lib come off a FAT card through here, so every program started
# looks itself up in /dis (some 250 names, long-name slots and all)
# and the FAT under it, and 90 KB does not hold that: on a Pi 5 with
# fifteen busy loops, every lookup went back to the card, and reading
# /lib/certs's 122 roots took 54 s, long enough for a TLS server to
# give up on a handshake waiting for them. With 256 tracks (1.1 MB) it
# took 1.6-2.8 s on the same load, and 0.15 s against three loops that
# start programs where 90 KB took 5.9 s.
#
HIOB: con 127;	# a prime
NIOBUF: con 256;

Sectorsize: con 512;
Maxoff: con 16r7FFFFFFF;	# the last offset an int holds
Maxlen: con big 16rFFFFFFFF;	# a file's length is 32 bits
Maxdirsect: con 65536*DOSDIRSIZE/Sectorsize;	# a directory has at most 65536 entries
Sect2trk: con 9;	# default

hiob := array[HIOB+1] of ref Iotrack;		# hash buckets + lru list
iobuf := array[NIOBUF] of ref Iotrack;		# the real ones
freelist: ref Iosect;
sect2trk := Sect2trk;
trksize := Sect2trk*Sectorsize;

FIDMOD: con 127;	# prime
xhead:		ref Xfs;
client:		int;

xfiles := array[FIDMOD] of ref Xfile;
iodebug := 0;

iotrackinit(sectors: int)
{
	if(sectors <= 0)
		sectors = 9;
	sect2trk = sectors;
	trksize = sect2trk*Sectorsize;

	freelist = nil;

	for(i := 0;i < FIDMOD; i++)
		xfiles[i] = ref Xfile(nil,0,0,0,Sys->Qid(big 0,0,0),nil,nil,nil);

	for(i = 0; i <= HIOB; i++)
		hiob[i] = ref Iotrack;

	for(i = 0; i < HIOB; i++) {
		hiob[i].hprev = hiob[i];
		hiob[i].hnext = hiob[i];
		hiob[i].refn = 0;
		hiob[i].addr = 0;
	}
	hiob[i].prev = hiob[i];
	hiob[i].next = hiob[i];
	hiob[i].refn = 0;
	hiob[i].addr = 0;

	for(i=0;i<NIOBUF;i++)
		iobuf[i] = ref Iotrack;

	for(i=0; i<NIOBUF; i++) {
		iobuf[i].hprev = iobuf[i].hnext = iobuf[i];
		iobuf[i].prev = iobuf[i].next = iobuf[i];
		iobuf[i].refn=iobuf[i].addr=0;
		iobuf[i].flags = 0;
		if(hiob[HIOB].next != iobuf[i]) {
			iobuf[i].prev.next = iobuf[i].next;
			iobuf[i].next.prev = iobuf[i].prev;
			iobuf[i].next = hiob[HIOB].next;
			iobuf[i].prev = hiob[HIOB];
			hiob[HIOB].next.prev = iobuf[i];
			hiob[HIOB].next = iobuf[i];
		}
		iobuf[i].tp =  Track.create();
	}
}

Track.create(): ref Track
{
	t := ref Track;
	t.p = array[sect2trk] of ref Iosect;
	t.buf = array[trksize] of byte;
	return t;
}

getsect(xf: ref Xfs, addr: int): ref Iosect
{
	return getiosect(xf, addr, 1);
}

getosect(xf: ref Xfs, addr: int): ref Iosect
{
	return getiosect(xf, addr, 0);
}

# get the sector corresponding to the address addr.
getiosect(xf: ref Xfs, addr , rflag: int): ref Iosect
{
	# no sector before the first, or past the volume's last once it
	# is known: a negative one indexed the track's table
	if(addr < 0 || (xf.fmt && xf.ptr != nil && addr >= xf.ptr.volsize))
		return nil;

	# offset from beginning of track.
	toff := addr %  sect2trk;

	# address of beginning of track.
	taddr := addr -  toff;
	t := getiotrack(xf, taddr);

	if(rflag && t.flags&BSTALE) {
		if(tread(t) < 0)
			return nil;

		t.flags &= ~BSTALE;
	}

	t.refn++;
	if(t.tp.p[toff] == nil) {
		p := newsect();
		t.tp.p[toff] = p;
		p.flags = t.flags&BSTALE;
		p.t = t;
		p.iobuf = t.tp.buf[toff*Sectorsize:(toff+1)*Sectorsize];
	}
	return t.tp.p[toff];
}

putsect(p: ref Iosect)
{
	t: ref Iotrack;

	t = p.t;
	t.flags |= p.flags;
	p.flags = 0;
	t.refn--;
	if(t.refn < 0)
		panic("putsect: refcount");

	if(t.flags & BIMM) {
		if(t.flags & BMOD)
			twrite(t);
		t.flags &= ~(BMOD|BIMM);
	}
}

# get the track corresponding to addr
# (which is the address of the beginning of a track
getiotrack(xf: ref Xfs, addr: int): ref Iotrack
{
	p: ref Iotrack;
	mp := hiob[HIOB];
	
	if(iodebug)
		chat(sys->sprint("iotrack %d,%d...", xf.dev.fd, addr));

	# find bucket in hash table.
	h := (xf.dev.fd<<24) ^ addr;
	if(h < 0)
		h = ~h;
	h %= HIOB;
	hp := hiob[h];

	out: for(;;){
		loop: for(;;) {
		 	# look for it in the active list
			for(p = hp.hnext; p != hp; p=p.hnext) {
				if(p.addr != addr || p.xf != xf)
					continue;
				if(p.addr == addr && p.xf == xf) {
					break out;
				}
				continue loop;
			}
		
		 	# not found
		 	# take oldest unref'd entry
			for(p = mp.prev; p != mp; p=p.prev)
				if(p.refn == 0 )
					break;
			if(p == mp) {
				if(iodebug)
					chat("iotrack all ref'd\n");
				continue loop;
			}

			if((p.flags & BMOD)!= 0) {
				twrite(p);
				p.flags &= ~(BMOD|BIMM);
				continue loop;
			}
			purgetrack(p);
			p.addr = addr;
			p.xf = xf;
			p.flags = BSTALE;
			break out;
		}
	}

	if(hp.hnext != p) {
		p.hprev.hnext = p.hnext;
		p.hnext.hprev = p.hprev;			
		p.hnext = hp.hnext;
		p.hprev = hp;
		hp.hnext.hprev = p;
		hp.hnext = p;
	}
	if(mp.next != p) {
		p.prev.next = p.next;
		p.next.prev = p.prev;
		p.next = mp.next;
		p.prev = mp;
		mp.next.prev = p;
		mp.next = p;			
	}
	return p;
}

purgetrack(t: ref Iotrack)
{
	refn := sect2trk;
	for(i := 0; i < sect2trk; i++) {
		if(t.tp.p[i] == nil) {
			--refn;
			continue;
		}
		freesect(t.tp.p[i]);
		--refn;
		t.tp.p[i]=nil;
	}
	if(t.refn != refn)
		panic("purgetrack");
	if(refn!=0)
		panic("refn not 0");
}

twrite(t: ref Iotrack): int
{
	if(iodebug)
		chat(sys->sprint("[twrite %d...", t.addr));

	if((t.flags & BSTALE)!= 0) {
		refn:=0;
		for(i:=0; i<sect2trk; i++)
			if(t.tp.p[i]!=nil)
				++refn;

		if(refn < sect2trk) {
			if(tread(t) < 0) {
				if (iodebug)
					chat("error]");
				return -1;
			}
		}
		else
			t.flags &= ~BSTALE;
	}

	if(devwrite(t.xf, t.addr, t.tp.buf) < 0) {
		if(iodebug)
			chat("error]");
		return -1;
	}

	if(iodebug)
		chat(" done]");

	return 0;
}

tread(t: ref Iotrack): int
{
	refn := 0;
	rval: int;

	for(i := 0; i < sect2trk; i++)
		if(t.tp.p[i] != nil)
			++refn;

	if(iodebug)
		chat(sys->sprint("[tread %d...", t.addr));

	tbuf := t.tp.buf;
	if(refn != 0)
		tbuf = array[trksize] of byte;

	rval = devread(t.xf, t.addr, tbuf);
	if(rval < 0) {
		if(iodebug)
			chat("error]");
		return -1;
	}

	if(refn != 0) {
		for(i=0; i < sect2trk; i++) {
			if(t.tp.p[i] == nil) {
				t.tp.buf[i*Sectorsize:]=tbuf[i*Sectorsize:(i+1)*Sectorsize];
				if(iodebug)
					chat(sys->sprint("%d ", i));
			}
		}
	}

	if(iodebug)
		chat("done]");

	t.flags &= ~BSTALE;
	return 0;
}

purgebuf(xf: ref Xfs)
{
	for(p := 0; p < NIOBUF; p++) {
		if(iobuf[p].xf != xf)
			continue;
		if(iobuf[p].xf == xf) {
			if((iobuf[p].flags & BMOD) != 0)
				twrite(iobuf[p]);

			iobuf[p].flags = BSTALE;
			purgetrack(iobuf[p]);
		}
	}
}

# -1 if something could not be written
sync(): int
{
	r := 0;
	for(p := 0; p < NIOBUF; p++) {
		if(!(iobuf[p].flags & BMOD))
			continue;

		if(iobuf[p].flags & BMOD){
			if(twrite(iobuf[p]) < 0)
				r = -1;
			iobuf[p].flags &= ~(BMOD|BIMM);
		}
	}
	return r;
}


newsect(): ref Iosect
{
	if((p := freelist)!=nil)	{
		freelist = p.next;
		p.next = nil;
	} else
		p = ref Iosect(nil, 0, nil,nil);

	return p;
}

freesect(p: ref Iosect)
{
	p.next = freelist;
	freelist = p;
}


# devio from here
deverror(name: string, xf: ref Xfs, addr,n,nret: int): int
{
	if(nret < 0) {
		# the volume is served no more, and what was still to be
		# written to it is lost: nothing else says so to whoever
		# closed a file since
		sys->fprint(sys->fildes(2), "dossrv: %s: %s error at sector %d: %r: no longer served; changes not yet written are lost\n",
			xf.name, name, addr);
		xf.dev = nil;
		return -1;
	}
	#
	# Short: the volume is larger than what it is on (a card's image cut
	# short, a boot sector that is wrong). That sector is not there, and
	# the rest of the volume, and every other one served, still are.
	#
	if(iodebug)
		chat(sys->sprint("dev %d sector %d, %s: %d, should be %d\n",
			xf.dev.fd, addr, name, nret, n));
	return -1;
}

#
# How many bytes of the track starting at sector addr lie inside the
# volume. Tracks are sect2trk sectors aligned to sector 0, and a volume
# whose sector count is not a multiple of that (eight geometries in
# nine) has a short last track. The device, or the partition on the
# board, answers a read past its end with a short count, and deverror()
# made that a panic: the server died the first time the last track was
# flushed -- which is when the card fills -- and took every dirty FAT
# and directory sector in the cache with it. Where a partition follows,
# the read succeeds instead and the write scribbles into the neighbour.
#
# The volume size comes from the BPB once dosfs() has read it and from
# the device length before that; whichever is smaller bounds the I/O.
# Sectors beyond the bound read as zero and are never written.
#
devvalid(xf: ref Xfs, addr: int): int
{
	limit := -1;
	if(xf.ptr != nil && xf.ptr.volsize > 0)
		limit = xf.ptr.volsize;
	(ok, d) := sys->fstat(xf.dev);
	if(ok >= 0 && d.length > big 0){
		#
		# In 64 bits, and the offset is already bytes. Taken as an int
		# a 3TB device's sector count wrapped, the bound came out wrong
		# and every sector read as zero -- no file system to mount.
		#
		bdl := (d.length - xf.offset) / big Sectorsize;
		if(bdl > big 16r7FFFFFFF)
			bdl = big 16r7FFFFFFF;
		dl := int bdl;
		if(limit < 0 || dl < limit)
			limit = dl;
	}
	if(limit < 0)
		return trksize;
	n := limit - addr;
	if(n > sect2trk)
		n = sect2trk;
	if(n <= 0)
		return 0;
	return n*Sectorsize;
}

devread(xf: ref Xfs, addr: int, buf: array of byte): int
{
	if(xf.dev==nil)
		return -1;

	nvalid := devvalid(xf, addr);
	if(nvalid <= 0)
		return deverror("read", xf, addr, trksize, 0);
	# in 64 bits before the multiply: a sector past 2GB into the device overflowed
	sys->seek(xf.dev, xf.offset + big addr * big Sectorsize, sys->SEEKSTART);
	nread := sys->read(xf.dev, buf, nvalid);
	if(nread != nvalid)
		return deverror("read", xf, addr, nvalid, nread);
	for(i := nvalid; i < trksize; i++)
		buf[i] = byte 0;

	return 0;
}

devwrite(xf: ref Xfs, addr: int, buf: array of byte): int
{
	if(xf.dev == nil)
		return -1;

	nvalid := devvalid(xf, addr);
	if(nvalid <= 0)
		return deverror("write", xf, addr, trksize, 0);
	sys->seek(xf.dev, xf.offset + big addr * big Sectorsize, 0);
	nwrite := sys->write(xf.dev, buf[0:nvalid], nvalid);
	if(nwrite != nvalid)
		return deverror("write", xf, addr, nvalid, nwrite);

	return 0;
}

devcheck(xf: ref Xfs): int
{
	buf := array[Sectorsize] of byte;

	if(xf.dev == nil)
		return -1;

	sys->seek(xf.dev, big 0, sys->SEEKSTART);
	if(sys->read(xf.dev, buf, Sectorsize) != Sectorsize){
		xf.dev = nil;
		return -1;
	}

	return 0;
}

# setup and return the Xfs associated with "name"

getxfs(name: string): (ref Xfs, string)
{
	if(name == nil)
		return (nil, "no file system device specified");

	
	 # If the name passed is of the form 'name:offset' then
	 # offset is used to prime xf->offset. This allows accessing
	 # a FAT-based filesystem anywhere within a partition.
	 # Typical use would be to mount a filesystem in the presence
	 # of a boot manager programm at the beginning of the disc.
	
	offset := big 0;
	for(i := 0;i < len name; i++)
		if(name[i]==':')
			break;

	if(i < len name) {
		offset = big name[i+1:];
		if(offset < big 0)
			return (nil, "invalid device offset to file system");
		offset *= big Sectorsize;
		name = name[0:i];
	}

	fd := sys->open(name, Sys->ORDWR);
	if(fd == nil) {
		if(iodebug)
			chat(sys->sprint("getxfs: open(%s) failed: %r\n", name));
		return (nil, sys->sprint("can't open %s: %r", name));
	}

	(rval,dir) := sys->fstat(fd);
	if(rval < 0)
		return (nil, sys->sprint("can't stat %s: %r", name));
	
	# lock down the list of xf's.
	fxf: ref Xfs;
	for(xf := xhead; xf != nil; xf = xf.next) {
		if(xf.refn == 0) {
			if(fxf == nil)
				fxf = xf;
			continue;
		}
		if(xf.qid.path != dir.qid.path || xf.qid.vers != dir.qid.vers)
			continue;

		if(xf.name!= name || xf.dev == nil)
			continue;

		if(devcheck(xf) < 0) # look for media change
			continue;

		if(offset != big 0 && xf.offset != offset)
			continue;

		if(iodebug)
			chat(sys->sprint("incref \"%s\", dev=%d...",
				xf.name, xf.dev.fd));

		++xf.refn;
		return (xf, nil);
	}
	
	# this xf doesn't exist, make a new one and stick it on the list.
	if(fxf == nil){
		fxf = ref Xfs;
		fxf.next = xhead;
		xhead = fxf;
	}

	if(iodebug)
		chat(sys->sprint("alloc \"%s\", dev=%d...", name, fd.fd));

	fxf.name = name;
	fxf.refn = 1;
	fxf.qid = dir.qid;
	fxf.dev = fd;
	fxf.fmt = 0;
	fxf.offset = offset;
	return (fxf, nil);
}

refxfs(xf: ref Xfs, delta: int)
{
	xf.refn += delta;
	if(xf.refn == 0) {
		if (iodebug)
			chat(sys->sprint("free \"%s\", dev=%d...",
				xf.name, xf.dev.fd));

		purgebuf(xf);
		if(xf.dev !=nil)
			xf.dev = nil;
	}
}

xfile(fid, flag: int): ref Xfile
{
	pf: ref Xfile;

	# find hashed file list in LRU? table.
	k := ((fid^client) & 16r7FFFFFFF)%FIDMOD;	# a fid may have its top bit set

	# find if this fid is in the hashed file list.
	f:=xfiles[k];
	for(pf = nil; f != nil; f = f.next) {
		if(f.fid == fid && f.client == client)
			break;
		pf=f;
	}
	
	# move this fid to the front of the list if it was further down.
	if(f != nil && pf != nil){
		pf.next = f.next;
		f.next = xfiles[k];
		xfiles[k] = f;
	}

	case flag {
	* =>
		panic("xfile");
	Asis =>
		if(f != nil && f.xf != nil && f.xf.dev == nil)
			return nil;
		return f;
	Clean =>
		break;
	Clunk =>
		if(f != nil) {
			xfiles[k] = f.next;
			clean(f);
		}
		return nil;
	}

	# clean it up ..
	if(f != nil)
		return clean(f);

	# f wasn't found in the hashtable, make a new one and add it
	f = ref Xfile;
	f.next = xfiles[k];
	xfiles[k] = f;
	# sort out the fid, etc.
	f.fid = fid;
	f.client = client;
	f.flags = 0;
	f.qid = Sys->Qid(big 0, 0, Styx->QTFILE);
	f.xf = nil;
	f.ptr = ref Dosptr(0,0,0,0,0,0,nil,nil,nil,nil,0);
	return f;
}

clean(f: ref Xfile): ref Xfile
{
	if(f.old != nil)
		dropold(f);
	f.ptr = nil;
	if(f.xf != nil) {
		refxfs(f.xf, -1);
		f.xf = nil;
	}
	f.flags = 0;
	f.qid = Sys->Qid(big 0, 0, 0);
	return f;
}

#
# the file at <addr, offset> has moved
# relocate the dos entries of all fids in the same file, and what those of
# files in it have as their parent
#
dosptrreloc(f: ref Xfile, dp: ref Dosptr, addr: int, offset: int)
{
	for(i:=0; i < FIDMOD; i++){
		for(p := xfiles[i]; p != nil; p = p.next){
			xdp := p.ptr;
			if(p == f || p.xf != f.xf || xdp == nil)
				continue;
			if(xdp.addr == addr && xdp.offset == offset){
				(iclust, clust, loop) := (xdp.iclust, xdp.clust, xdp.loop);
				*xdp = *dp;
				(xdp.iclust, xdp.clust, xdp.loop) = (iclust, clust, loop);
				xdp.p = nil;
				p.qid.path = QIDPATH(xdp);
			}else if(addr != 0 && xdp.paddr == addr && xdp.poffset == offset)
				(xdp.paddr, xdp.poffset) = (dp.addr, dp.offset);
		}
	}
}

#
# The file whose entry is dp, its sector held, is now the one that entry
# is of (the 32 bytes at an entry, a copy), in one write of dp's sector.
# The entry keeps its place, so whoever has the name bound has the new
# file; whoever has the old one open keeps that, on an entry in memory
# alone, and its clusters are free when the last of them has done.
#
replace(xf: ref Xfs, dp: ref Dosptr, entry: array of byte)
{
	old := ref Iosect(nil, 0, ref Iotrack(0, xf, -1, nil, nil, nil, nil, 0, nil), array[DOSDIRSIZE] of byte);
	old.iobuf[0:] = dp.p.iobuf[dp.offset:dp.offset+DOSDIRSIZE];
	dp.p.iobuf[dp.offset+11:] = entry[11:DOSDIRSIZE];	# all but the name
	dp.p.t.flags |= BMOD;
	sync();	# before its clusters are another's
	kept := 0;
	for(i := 0; i < FIDMOD; i++)
		for(p := xfiles[i]; p != nil; p = p.next){
			if(p.xf != xf || p.ptr == nil || p.ptr.addr != dp.addr || p.ptr.offset != dp.offset)
				continue;
			if(p.flags & Omodes){
				p.old = old;
				p.ptr = ref *p.ptr;
				p.ptr.addr = -2;	# nowhere
				p.ptr.offset = 0;
				p.ptr.prevs = p.ptr.nexts = nil;
				kept = 1;
			}else
				p.ptr.iclust = p.ptr.clust = 0;
		}
	if(!kept)
		freechain(xf, getstart(xf, Dosdir.arr2Dd(old.iobuf)));
}

# f has done with the file it had open when that was replaced
dropold(f: ref Xfile)
{
	old := f.old;
	f.old = nil;
	for(i := 0; i < FIDMOD; i++)
		for(p := xfiles[i]; p != nil; p = p.next)
			if(p.old == old)
				return;
	if(f.xf != nil && f.xf.dev != nil)
		freechain(f.xf, getstart(f.xf, Dosdir.arr2Dd(old.iobuf)));
}

#
# The file at dp has been removed: no other fid has it any longer. (One
# that was open went on writing to its entry, clusters and all, and to the
# file that had the entry next.)
#
dosptrgone(xf: ref Xfs, dp: ref Dosptr)
{
	for(i:=0; i < FIDMOD; i++)
		for(p := xfiles[i]; p != nil; p = p.next)
			if(p.xf == xf && p.ptr != nil && p.ptr != dp && p.ptr.addr == dp.addr && p.ptr.offset == dp.offset)
				p.ptr.addr = -1;
}

#
# Clusters of f have been freed: no fid remembers being at one. (One that
# had the file open wrote on in a cluster another file had been given.)
#
forgetclust(f: ref Xfile)
{
	for(i:=0; i < FIDMOD; i++)
		for(p := xfiles[i]; p != nil; p = p.next)
			if(p.xf == f.xf && p.ptr != nil && p.ptr.addr == f.ptr.addr && p.ptr.offset == f.ptr.offset)
				p.ptr.iclust = p.ptr.clust = 0;
	f.ptr.iclust = f.ptr.clust = 0;
}
