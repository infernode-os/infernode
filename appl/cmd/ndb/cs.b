implement Cs;

#
# Connection server translates net!machine!service into
# /net/tcp/clone 135.104.9.53!564
#

include "sys.m";
	sys:	Sys;

include "draw.m";

include "srv.m";
	srv: Srv;

include "bufio.m";
include "attrdb.m";
	attrdb: Attrdb;
	Attr, Db, Dbentry, Tuples: import attrdb;

include "ip.m";
	ip: IP;
	IPaddr: import ip;
include "ipattr.m";
	ipattr: IPattr;

include "arg.m";

Cs: module
{
	init:	fn(nil: ref Draw->Context, nil: list of string);
};

# signature of dial-on-demand module
CSdial: module
{
	init:	fn(nil: ref Draw->Context): string;
	connect:	fn(): string;
};

Reply: adt
{
	fid:	int;
	cancel:	chan of int;	# buffered: cs's loop tells the query its client has gone
	addrs:	list of string;
	err:	string;
};

Ecancelled: con "cs: request cancelled";

Cached: adt
{
	expire:	int;
	query:	string;
	addrs:	list of string;
};

Ncache: con 16;
cache:= array[Ncache] of ref Cached;
nextcache := 0;

rlist: list of ref Reply;

ndbfile := "/lib/ndb/local";
ndb: ref Db;
mntpt := "/net";
svcname := "#scs";
myname: string;

stderr: ref Sys->FD;

verbose := 0;
dialmod: CSdial;

init(ctxt: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	stderr = sys->fildes(2);
	attrdb = load Attrdb Attrdb->PATH;
	if(attrdb == nil)
		cantload(Attrdb->PATH);
	attrdb->init();
	ip = load IP IP->PATH;
	if(ip == nil)
		cantload(IP->PATH);
	ip->init();
	ipattr = load IPattr IPattr->PATH;
	if(ipattr == nil)
		cantload(IPattr->PATH);
	ipattr->init(attrdb, ip);

	arg := load Arg Arg->PATH;
	if (arg == nil)
		cantload(Arg->PATH);
	arg->init(args);
	arg->setusage("cs [-v] [-x mntpt] [-f database] [-d dialmod]");
	while((c := arg->opt()) != 0)
		case c {
		'v' or 'D' =>
			verbose++;
		'd' =>	# undocumented hack to replace svc/cs/cs
			f := arg->arg();
			if(f != nil){
				dialmod = load CSdial f;
				if(dialmod == nil)
					cantload(f);
			}
		'f' =>
			ndbfile = arg->earg();
		'x' =>
			mntpt = arg->earg();
			svcname = "#scs"+svcpt(mntpt);
		* =>
			arg->usage();
		}

	if(arg->argv() != nil)
		arg->usage();
	arg = nil;

	srv = load Srv Srv->PATH;	# hosted Inferno only
	if(srv != nil)
		srv->init();

	sys->remove(svcname+"/cs");
	sys->unmount(svcname, mntpt);
	if(sys->bind(svcname, mntpt, Sys->MBEFORE) < 0)
		error(sys->sprint("can't bind #s on %s: %r", mntpt));
	file := sys->file2chan(mntpt, "cs");
	if(file == nil)
		error(sys->sprint("can't make %s/cs: %r", mntpt));
	publish(svcname, mntpt+"/cs");
	(sok, sd) := sys->stat(mntpt+"/cs");
	if(sok >= 0)
		myfile = sd.qid.path;
	sys->pctl(Sys->FORKFD|Sys->NEWPGRP, nil);
	refresh();
	if(dialmod != nil){
		e := dialmod->init(ctxt);
		if(e != nil)
			error(sys->sprint("can't initialise dial-on-demand: %s", e));
	}
	spawn cs(file);
}

svcpt(s: string): string
{
	for(i:=0; i<len s; i++)
		if(s[i] == '/')
			s[i] = '_';
	return s;
}

#
# The file is for every program of the name space, whoever it runs
# as (a listener's command runs as its caller); the directory stays
# its owner's, so that nobody else can attach it and put a file of
# their own (a dns, a tcp) before /net's.  The directory used to be
# made 0777 before it was bound: on a first start nothing held it, so
# it was made again 0770 by the bind and the file was the owner's
# alone; started again while the old one was still bound, it stayed
# 0777 and anyone could post into it.  Both are now set once the
# directory is bound and the file made, the same at every start.
#
publish(dir: string, file: string)
{
	d := Sys->nulldir;
	d.mode = Sys->DMDIR|8r770;
	if(sys->wstat(dir, d) < 0)
		sys->fprint(sys->fildes(2), "cs: can't set mode of %s: %r\n", dir);
	d = Sys->nulldir;
	d.mode = 8r666;
	if(sys->wstat(file, d) < 0)
		sys->fprint(sys->fildes(2), "cs: can't publish %s: %r\n", file);
}

cantload(m: string)
{
	error(sys->sprint("cannot load %s: %r", m));
}

error(s: string)
{
	sys->fprint(sys->fildes(2), "cs: %s\n", s);
	raise "fail:error";
}

refresh()
{
	myname = sysname();
	# what was answered from the old data is not kept
	nets = nil;
	for(i := 0; i < len cache; i++)
		cache[i] = nil;
	#
	# Built afresh each time, as at the start, and put in place whole:
	# reopening only the files already held never opened a site file
	# made after cs started (the login profile starts cs before it
	# binds the user's lib/ndb over the system's), nor followed a
	# changed database= list.
	#
	ndb2 := Db.open(ndbfile);
	if(ndb2 == nil){
		# no site file (lib/ndb/local is made per site, and a
		# machine booted from a fresh card has none): the
		# service map the tree ships, the Internet's ports and
		# Inferno's, so tcp!host!https still means port 443
		err := sys->sprint("%r");
		ndb2 = Db.open("/lib/ndb/common");
		if((inf := Db.open("/lib/ndb/inferno")) != nil){
			if(ndb2 != nil)
				ndb2 = ndb2.append(inf);
			else
				ndb2 = inf;
		}
		if(ndb2 == nil)
			sys->fprint(sys->fildes(2), "cs: warning: can't open %s: %s\n", ndbfile, err);	# continue without it
	}
	db := Db.open(mntpt+"/ndb");
	if(db != nil)
		db = db.append(ndb2);
	else
		db = ndb2;
	ndb = db;
	# a file that cannot be read, or lines of one that are not
	# attributes, are not left out without a word
	if(ndb != nil)
		for(dbs := ndb.dbs; dbs != nil; dbs = tl dbs)
			for(el := (hd dbs).errs; el != nil; el = tl el)
				sys->fprint(sys->fildes(2), "cs: %s\n", hd el);
}

sysname(): string
{
	t := rf("/dev/sysname");
	if(t != nil)
		return t;
	t = rf("#e/sysname");
	if(t == nil){
		s := rf(mntpt+"/ndb");
		if(s != nil){
			db := Db.sopen(s);
			if(db != nil){
				(e, nil) := db.find(nil, "sys");
				if(e != nil)
					t = e.findfirst("sys");
			}
		}
	}
	if(t != nil){
		fd := sys->open("/dev/sysname", Sys->OWRITE);
		if(fd != nil)
			sys->fprint(fd, "%s", t);
	}
	return t;
}

rf(name: string): string
{
	fd := sys->open(name, Sys->OREAD);
	buf := array[512] of byte;
	n := sys->read(fd, buf, len buf);
	if(n <= 0)
		return nil;
	return string buf[0:n];
}

#
# A cs started again removes the file of the one before and makes its
# own: nothing more would ever come to the old one's loop, which waited
# for it for good, with its database and its name space.  The loop now
# looks every few seconds whether the file it serves is still the one
# there, and ends when it is not.  It looks in its own service
# directory, not in /net: what is first at /net/cs may be a server put
# in front of this one (csfilter(8)), which asks this one still.
#
Lookevery: con 5000;
myfile := big -1;

ticker(c: chan of int)
{
	c <-= sys->pctl(Sys->NEWFD, nil);
	for(;;){
		sys->sleep(Lookevery);
		c <-= 1;
	}
}

replaced(): int
{
	if(myfile == big -1)
		return 0;
	(ok, d) := sys->stat(svcname+"/cs");
	return ok < 0 || d.qid.path != myfile;
}

#
# No more than Maxqueries are being answered at once: each is a Prog,
# and one waiting for dns stays until its client goes.  There was no
# bound; a program with the file could have cs make them without end.
#
Maxqueries: con 64;
nqueries := 0;

cs(file: ref Sys->FileIO)
{
	tick := chan of int;
	donec := chan[Maxqueries] of int;
	spawn ticker(tick);
	tickpid := <-tick;
	for (;;) {
		alt {
		<-tick =>
			if(replaced()){
				if(verbose)
					sys->fprint(stderr, "cs: %s/cs is another's now: this one ends\n", mntpt);
				# Queries still running answer their writers and
				# end by themselves; with this loop's channels
				# dropped, whoever still has the old file open is
				# told it has hung up.
				kill(tickpid);
				exit;
			}
		<-donec =>
			nqueries--;
		(nil, buf, fid, wc) := <-file.write =>
			cleanfid(fid);	# each write cancels previous requests
			if(wc != nil && dialmod != nil){	# not for a close, which has nobody to tell
				e := dialmod->connect();
				if(e != nil){
					if(len e > 5 && e[0:5]=="fail:")
						e = e[5:];
					if(e == "")
						e = "unknown error";
					wc <-= (0, "cs: dial on demand: "+e);
					break;
				}
			}
			if(wc != nil){
				nbytes := len buf;
				query := string buf;
				if(query == "refresh"){
					refresh();
					wc <-= (nbytes, nil);
					break;
				}
				if(nqueries >= Maxqueries){
					wc <-= (0, "cs: too many queries outstanding");
					break;
				}
				now := time();
				r := ref Reply;
				r.fid = fid;
				r.cancel = chan[1] of int;
				nqueries++;
				spawn request(r, query, nbytes, now, wc, donec);
				rlist = r :: rlist;
			}

		(off, nbytes, fid, rc) := <-file.read =>
			if(rc != nil){
				r := findfid(fid);
				if(r != nil)
					reply(r, off, nbytes, rc);
				else
					rc <-= (nil, "unknown request");
			} else
				;	# cleanfid(fid);		# compensate for csendq in file2chan
		}
	}
}

findfid(fid: int): ref Reply
{
	for(rl := rlist; rl != nil; rl = tl rl){
		r := hd rl;
		if(r.fid == fid)
			return r;
	}
	return nil;
}

#
# A query whose client has gone, or has written another, is dropped
# from the list and told so; its Prog is not killed.  It used to be,
# wherever it was: in the middle of a database search it died holding
# the database's lock, and then no name was translated for anyone; and
# the client whose write it was to answer waited for ever.  The query
# now always answers its write (the reply channel is buffered, so that
# cannot block), and only the Prog reading /net/dns for it, which
# holds nothing of cs's, is killed.
#
cleanfid(fid: int)
{
	rl := rlist;
	rlist = nil;
	for(; rl != nil; rl = tl rl){
		r := hd rl;
		if(r.fid != fid)
			rlist = r :: rlist;
		else
			alt{
			r.cancel <-= 1 =>
				;
			* =>
				;	# told already
			}
	}
}

kill(pid: int)
{
	fd := sys->open("#p/"+string pid+"/ctl", Sys->OWRITE);
	if(fd != nil)
		sys->fprint(fd, "kill");
}

request(r: ref Reply, query: string, nbytes: int, now: int, wc: chan of (int, string), donec: chan of int)
{
	# Run the translation under an exception handler.  A fault in the
	# resolver (e.g. a nil dereference deep in the ndb/ip lookup path)
	# must never kill this worker silently: if it dies before the
	# wc reply below, the file2chan write never completes and the
	# caller's sys->dial blocks forever with no timeout (INFR-134).
	# Convert any fault into a normal dial error instead.
	{
		if(query != nil && query[0] == '!'){
			# general query
			(r.addrs, r.err) = genquery(query[1:]);
		}else{
			(r.addrs, r.err) = xlate(query, now, r.cancel);
			if(r.addrs == nil && r.err == nil)
				r.err = "cs: can't translate address";
		}
	} exception ex {
	"*" =>
		r.addrs = nil;
		r.err = "cs: " + ex;
	}
	alt{
	<-r.cancel =>
		r.addrs = nil;
		r.err = Ecancelled;
	* =>
		;
	}
	if(r.err != nil){
		if(verbose)
			sys->fprint(stderr, "cs: %q: %s\n", query, r.err);
		wc <-= (0, r.err);
	} else
		wc <-= (nbytes, nil);
	donec <-= 1;	# cannot block: there is room for every query there may be
}

reply(r: ref Reply, off: int, nbytes: int, rc: chan of (array of byte, string))
{
	if(r.err != nil){
		rc <-= (nil, r.err);
		return;
	}
	addr: string = nil;
	if(r.addrs != nil){
		addr = hd r.addrs;
		r.addrs = tl r.addrs;
	}
	off = 0;	# this version ignores offset
	rc <-= reads(addr, off, nbytes);
}

#
# return the file2chan reply for a read of the given string
#
reads(str: string, off, nbytes: int): (array of byte, string)
{
	bstr := array of byte str;
	slen := len bstr;
	if(off < 0 || off >= slen)
		return (nil, nil);
	if(off + nbytes > slen)
		nbytes = slen - off;
	if(nbytes <= 0)
		return (nil, nil);
	return (bstr[off:off+nbytes], nil);
}

lookcache(query: string, now: int): ref Cached
{
	for(i:=0; i<len cache; i++){
		c := cache[i];
		if(c != nil && c.query == query && now < c.expire){
			if(verbose)
				sys->print("cache: %q -> %q\n", query, hd c.addrs);
			return c;
		}
	}
	return nil;
}

putcache(query: string, addrs: list of string, now: int)
{
	ce := ref Cached;
	if(now == 0)
		return;	# no clock: it would never expire
	ce.expire = now+120;
	ce.query = query;
	ce.addrs = addrs;
	cache[nextcache] = ce;
	nextcache = (nextcache+1)%Ncache;
}

xlate(address: string, now: int, cancel: chan of int): (list of string, string)
{
	n: int;
	l, rl, results: list of string;
	repl, netw, mach, service: string;

	ce := lookcache(address, now);
	if(ce != nil && ce.addrs != nil)
		return (ce.addrs, nil);

	(n, l) = sys->tokenize(address, "!\n");
	if(n < 2)
		return (nil, "bad format request");

	netw = hd l;
	if(netw == "net")
		netw = "tcp";	# TO DO: better (needs lib/ndb)
	if(!isnetwork(netw))
		return (nil, "network unavailable "+netw);
	l = tl l;

	if(!isipnet(netw)) {
		repl = mntpt + "/" + netw + "/clone ";
		for(;;){
			repl += hd l;
			if((l = tl l) == nil)
				break;
			repl += "!";
		}
		return (repl :: nil, nil);	# no need to cache
	}

	if(n != 3)
		return (nil, "bad format request");
	mach = hd l;
	service = hd tl l;

	if(!isnumeric(service)) {
		s := xlatesvc(netw, service);
		if(s == nil){
			if(srv != nil)
				s = srv->ipn2p(netw, service);
			if(s == nil)
				return (nil, "cs: can't translate service");
		}
		service = s;
	}

	attr := ipattr->dbattr(mach);
	if(mach == "*")
		l = "" :: nil;
	else if(attr != "ip") {
		# Symbolic server == "$SVC"
		if(mach[0] == '$' && len mach > 1 && ndb != nil){
			(s, nil) := ipattr->findnetattr(ndb, "sys", myname, mach[1:]);
			if(s == nil){
				names := dblook("infernosite", "", mach[1:]);
				if(names == nil)
					return (nil, "cs: can't translate "+mach);
				s = hd names;
			}
			mach = s;
			attr = ipattr->dbattr(mach);
		}
		if(attr == "sys"){
			results = dblook("sys", mach, "ip");
			if(results != nil)
				attr = "ip";
		}
		if(attr != "ip"){
			err: string;
			(results, err) = querydns(mach, "ip", cancel);
			if(err != nil)
				return (nil, err);
		}else if(results == nil)
			results = mach :: nil;
		l = results;
		if(l == nil){
			if(srv != nil)
				l = srv->iph2a(mach);
			if(l == nil)
				return (nil, "cs: unknown host");
		}
	} else
		l = mach :: nil;

	while(l != nil) {
		s := hd l;
		l = tl l;
		dnetw := netw;
		if(s != nil){
			(divert, err) := ipattr->findnetattr(ndb, "ip", s, "divert-"+netw);
			if(err == nil && divert != nil){
				dnetw = divert;
				if(!isnetwork(dnetw))
					return (nil, "network unavailable "+dnetw);	# XXX should only give up if all addresses fail?
			}
		}

		if(s != "")
			s[len s] = '!';
		s += service;

		repl = mntpt+"/"+dnetw+"/clone "+s;
		if(verbose)
			sys->fprint(stderr, "cs: %q!%q!%q -> %q\n", netw, mach, service, repl);

		rl = repl :: rl;
	}
	rl = reverse(rl);
	putcache(address, rl, now);
	return (rl, nil);
}

#
# The read of /net/dns can take as long as the Internet likes, so it
# is made by a Prog of its own, which is the one killed if the client
# goes away meanwhile.
#
querydns(name: string, rtype: string, cancel: chan of int): (list of string, string)
{
	pidc := chan of int;
	resc := chan[1] of (list of string, string);
	spawn dnsproc(name, rtype, pidc, resc);
	pid := <-pidc;
	alt{
	(rl, err) := <-resc =>
		return (rl, err);
	<-cancel =>
		kill(pid);
		return (nil, Ecancelled);
	}
}

dnsproc(name: string, rtype: string, pidc: chan of int, resc: chan of (list of string, string))
{
	pidc <-= sys->pctl(0, nil);
	resc <-= askdns(name, rtype);
}

askdns(name: string, rtype: string): (list of string, string)
{
	fd := sys->open(mntpt+"/dns", Sys->ORDWR);
	if(fd == nil)
		return (nil, nil);
	if(sys->fprint(fd, "%s %s", name, rtype) < 0)
		return (nil, sys->sprint("%r"));
	rl: list of string;
	buf := array[256] of byte;
	sys->seek(fd, big 0, 0);
	odd := 0;
	while((n := sys->read(fd, buf, len buf)) > 0){
		# name rtype value.  The value went into the answer as it
		# came; an answer to an address query is an address, and
		# what is not is left out and said (once the answers have
		# all been read: a line each would be the sender's to fill
		# the log with).
		(nf, fld) := sys->tokenize(string buf[0:n], " \t\n");
		if(nf != 3 || hd tl fld != rtype || rtype == "ip" && !isaddr(hd tl tl fld)){
			if(odd++ == 0)
				sys->fprint(stderr, "cs: odd result from dns for %q: %q\n", name, string buf[0:n]);
			continue;
		}
		rl = hd tl tl fld :: rl;
	}
	# dns answered, with nothing that can be used: that is its answer,
	# and nobody else is asked
	if(rl == nil && odd > 0)
		return (nil, "cs: dns gave no usable answer for " + name);
	return (reverse(rl), nil);
}

# an IP address written out: four numbers of a byte each, or v6's digits
# and colons that parse (IPaddr.parse alone takes 300.1.2.3.4.5)
isaddr(s: string): int
{
	v6 := 0;
	for(i := 0; i < len s; i++){
		c := s[i];
		if(c == ':')
			v6 = 1;
		else if(!(c >= '0' && c <= '9' || c == '.' || c >= 'a' && c <= 'f' || c >= 'A' && c <= 'F'))
			return 0;
	}
	if(v6)
		return IPaddr.parse(s).t0 >= 0;
	(n, f) := sys->tokenize(s, ".");
	if(n != 4 || len s > 15)
		return 0;
	for(; f != nil; f = tl f){
		d := hd f;
		if(len d > 3 || !isnumeric(d) || int d > 255)
			return 0;
	}
	# and no empty field between two dots
	for(i = 0; i < len s; i++)
		if(s[i] == '.' && (i == 0 || i == len s-1 || s[i+1] == '.'))
			return 0;
	return 1;
}

dblook(attr: string, val: string, rattr: string): list of string
{
	rl: list of string;
	if(ndb == nil)
		return nil;
	ptr: ref Attrdb->Dbptr;
	for(;;){
		e: ref Dbentry;
		(e, ptr) = ndb.findbyattr(ptr, attr, val, rattr);
		if(e == nil)
			break;
		for(l := e.findbyattr(attr, val, rattr); l != nil; l = tl l){
			(nil, al) := hd l;
			for(; al != nil; al = tl al)
				if(!inlist((hd al).val, rl))
					rl = (hd al).val :: rl;
		}
	}
	return reverse(rl);
}

inlist(s: string, l: list of string): int
{
	for(; l != nil; l = tl l)
		if(hd l == s)
			return 1;
	return 0;
}

reverse(l: list of string): list of string
{
	t: list of string;
	for(; l != nil; l = tl l)
		t = hd l :: t;
	return t;
}

isnumeric(a: string): int
{
	i, c: int;

	for(i = 0; i < len a; i++) {
		c = a[i];
		if(c < '0' || c > '9')
			return 0;
	}
	return 1;
}

nets: list of string;

isnetwork(s: string) : int
{
	# a network is one name in the network directory.  With a slash
	# in it, any directory of cs's name space with a file called
	# clone was a network (../x), was given back as a clone file to
	# open, and was remembered for good.
	if(s == nil || s == "." || s == "..")
		return 0;
	for(i := 0; i < len s; i++)
		if(s[i] == '/')
			return 0;
	if(find(s, nets))
		return 1;
	(ok, nil) := sys->stat(mntpt+"/"+s+"/clone");
	if(ok >= 0) {
		nets = s :: nets;
		return 1;
	}
	return 0;
}

find(e: string, l: list of string) : int
{
	for(; l != nil; l = tl l)
		if (e == hd l)
			return 1;
	return 0;
}

isipnet(s: string) : int
{
	return s == "net" || s == "tcp" || s == "udp" || s == "il";
}

xlatesvc(proto: string, s: string): string
{
	if(ndb == nil || s == nil || isnumeric(s))
		return s;
	(e, nil) := ndb.findbyattr(nil, proto, s, "port");
	if(e == nil)
		return nil;
	matches := e.findbyattr(proto, s, "port");
	if(matches == nil)
		return nil;
	(ts, al) := hd matches;
	restricted := "";
	if(ts.hasattr("restricted"))
		restricted = "!r";
	if(verbose > 1)
		sys->print("%s=%q port=%s%s\n", proto, s, (hd al).val, restricted);
	return (hd al).val+restricted;
}

time(): int
{
	timefd := sys->open("/dev/time", Sys->OREAD);
	if(timefd == nil)
		return 0;
	buf := array[128] of byte;
	sys->seek(timefd, big 0, 0);
	n := sys->read(timefd, buf, len buf);
	if(n < 0)
		return 0;
	return int ((big string buf[0:n]) / big 1000000);
}

#
# general query: attr1=val1 attr2=val2 ... finds matching tuple(s)
#	where attr1 is the key and val1 can't be *
#
genquery(query: string): (list of string, string)
{
	if(ndb == nil)
		return (nil, "cs: no database");
	(tups, err) := attrdb->parseline(query, 0);
	if(err != nil)
		return (nil, "bad query: "+err);
	if(tups == nil)
		return (nil, "bad query");
	pairs := tups.pairs;
	a0 := (hd pairs).attr;
	if(a0 == "ipinfo")
		return (nil, "ipinfo not yet supported");
	v0 := (hd pairs).val;

	# if((a0 == "dom" || a0 == "ip") && v0 != nil){
	# 	query dns ...
	# }

	ptr: ref Attrdb->Dbptr;
	e: ref Dbentry;
	for(;;){
		(e, ptr) = ndb.findpair(ptr, a0, v0);
		if(e == nil)
			break;
		for(l := e.lines; l != nil; l = tl l)
			if(qmatch(hd l, tl pairs)){
				ls: list of string;
				for(l = e.lines; l != nil; l = tl l)
					ls = tuptext(hd l) :: ls;
				return (reverse(ls), nil);
			}
	}
	return  (nil, "no match");
}

#
# see if set of tuples t contains every non-* attr/val pair
#
qmatch(t: ref Tuples, av: list of ref Attr): int
{
Match:
	for(; av != nil; av = tl av){
		a := hd av;
		for(pl := t.pairs; pl != nil; pl = tl pl)
			if((hd pl).attr == a.attr &&
			    (a.val == "*" || a.val == (hd pl).val))
				continue Match;
		return 0;
	}
	return 1;
}

tuptext(t: ref Tuples): string
{
	s: string;
	for(pl := t.pairs; pl != nil; pl = tl pl){
		p := hd pl;
		if(s != nil)
			s[len s] = ' ';
		s += sys->sprint("%s=%q", p.attr, p.val);
	}
	return s;
}
