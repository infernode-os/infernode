implement UnionLockTest;

#
# union_lock_test - a union directory is not locked while one of its
# servers is asked something.
#
# A name looked up in a union, a file made in one and a reading of one
# each asked the member's server with the union's lock held.  A bind on
# that directory then took the name space's lock and waited for the
# union's, and every look-up in the name space waited behind it: the
# server's own too, if it needed one to answer.  Nothing went on again.
#
# Here a server in this name space, asked anything, first has another
# Prog bind on the union, gives it time to wait, and then looks up a
# name itself.  It must answer.
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "styx.m";
	styx: Styx;
	Tmsg, Rmsg: import styx;

include "testing.m";
	testing: Testing;
	T: import testing;

UnionLockTest: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/union_lock_test.b";
TOP: con "/tmp/union_lock_test";
D: con TOP + "/union";
EXTRA: con TOP + "/extra";
Limit: con 8000;	# ms

armed := 0;

passed := 0;
failed := 0;
skipped := 0;

run(name: string, testfn: ref fn(t: ref T))
{
	t := testing->newTsrc(name, SRCFILE);
	{
		testfn(t);
	} exception e {
	"fail:fatal" =>
		;
	"fail:skip" =>
		;
	"*" =>
		t.error("exception: " + e);
	}

	if(testing->done(t))
		passed++;
	else if(t.skipped)
		skipped++;
	else
		failed++;
}

binder(ready: chan of int)
{
	ready <-= 1;
	if(sys->bind(EXTRA, D, Sys->MAFTER) >= 0)
		sys->unmount(EXTRA, D);
}

# what a server may do before it answers, with a bind waiting
busy()
{
	ready := chan of int;
	spawn binder(ready);
	<-ready;
	sys->sleep(50);
	sys->stat("/dev/null");
}

ROOTQ, FILEQ: con iota;

dirof(q: int): Sys->Dir
{
	d := sys->zerodir;
	d.name = "/";
	d.uid = d.gid = d.muid = "inferno";
	d.qid = Sys->Qid(big q, 0, Sys->QTDIR);
	d.mode = Sys->DMDIR|8r777;
	if(q == FILEQ){
		d.name = "member";
		d.qid.qtype = Sys->QTFILE;
		d.mode = 8r666;
	}
	return d;
}

server(fd: ref Sys->FD)
{
	fids := array[256] of {* => ROOTQ};
	for(;;){
		m := Tmsg.read(fd, 8192);
		if(m == nil)
			return;
		if(armed)
			busy();
		r: ref Rmsg;
		pick x := m {
		Readerror =>
			return;
		Version =>
			r = ref Rmsg.Version(x.tag, 8192, "9P2000");
		Attach =>
			fids[x.fid & 255] = ROOTQ;
			r = ref Rmsg.Attach(x.tag, dirof(ROOTQ).qid);
		Walk =>
			if(len x.names == 0){
				fids[x.newfid & 255] = fids[x.fid & 255];
				r = ref Rmsg.Walk(x.tag, nil);
			}else if(len x.names == 1 && x.names[0] == "member"){
				fids[x.newfid & 255] = FILEQ;
				r = ref Rmsg.Walk(x.tag, array[] of {dirof(FILEQ).qid});
			}else
				r = ref Rmsg.Error(x.tag, "file does not exist");
		Open =>
			r = ref Rmsg.Open(x.tag, dirof(fids[x.fid & 255]).qid, 0);
		Create =>
			fids[x.fid & 255] = FILEQ;
			r = ref Rmsg.Create(x.tag, dirof(FILEQ).qid, 0);
		Read =>
			b: array of byte;
			if(fids[x.fid & 255] == ROOTQ && x.offset == big 0)
				b = styx->packdir(dirof(FILEQ));
			r = ref Rmsg.Read(x.tag, b);
		Stat =>
			r = ref Rmsg.Stat(x.tag, dirof(fids[x.fid & 255]));
		Clunk =>
			r = ref Rmsg.Clunk(x.tag);
		Flush =>
			r = ref Rmsg.Flush(x.tag);
		* =>
			r = ref Rmsg.Error(x.tag, "not served");
		}
		b := r.pack();
		if(sys->write(fd, b, len b) != len b)
			return;
	}
}

look(): string
{
	(ok, nil) := sys->stat(D + "/member");
	if(ok < 0)
		return sys->sprint("stat: %r");
	(ok, nil) = sys->stat(D + "/nomember");
	if(ok >= 0)
		return "a name no member has was found";
	return nil;
}

make(): string
{
	if(sys->create(D + "/new", Sys->OWRITE, 8r666) == nil)
		return sys->sprint("create: %r");
	return nil;
}

lists(): string
{
	fd := sys->open(D, Sys->OREAD);
	if(fd == nil)
		return sys->sprint("open: %r");
	names := "";
	for(;;){
		(n, d) := sys->dirread(fd);
		if(n <= 0)
			break;
		for(i := 0; i < n; i++)
			names += " " + d[i].name;
	}
	if(names != " local member")
		return "the union has" + names;
	return nil;
}

# in a name space of its own: one that has stopped stops only its own
attempt(op: ref fn(): string, pidc: chan of int, r: chan of string)
{
	pidc <-= sys->pctl(Sys->NEWPGRP|Sys->FORKNS, nil);
	p := array[2] of ref Sys->FD;
	if(sys->pipe(p) < 0){
		r <-= sys->sprint("pipe: %r");
		return;
	}
	armed = 0;
	spawn server(p[1]);
	if(sys->bind(TOP + "/first", D, Sys->MREPL) < 0 ||
	   sys->mount(p[0], nil, D, Sys->MAFTER|Sys->MCREATE, nil) < 0){
		r <-= sys->sprint("mount: %r");
		return;
	}
	armed = 1;
	e := op();
	armed = 0;
	r <-= e;
}

timer(c: chan of int, ms: int)
{
	sys->sleep(ms);
	c <-= 1;
}

try(t: ref T, op: ref fn(): string)
{
	pidc := chan of int;
	r := chan[1] of string;
	tick := chan[1] of int;
	spawn attempt(op, pidc, r);
	pid := <-pidc;
	spawn timer(tick, Limit);
	alt {
	e := <-r =>
		if(e != nil)
			t.error(e);
	<-tick =>
		t.error("no answer: the name space has stopped");
	}
	fd := sys->open("#p/" + string pid + "/ctl", Sys->OWRITE);
	if(fd != nil)
		sys->fprint(fd, "killgrp");
}

testLook(t: ref T)
{
	try(t, look);
}

testMake(t: ref T)
{
	try(t, make);
}

testList(t: ref T)
{
	try(t, lists);
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	testing = load Testing Testing->PATH;
	styx = load Styx Styx->PATH;
	if(testing == nil || styx == nil){
		sys->fprint(sys->fildes(2), "cannot load testing or styx module: %r\n");
		raise "fail:cannot load testing";
	}
	testing->init();
	styx->init();
	for(a := args; a != nil; a = tl a)
		if(hd a == "-v")
			testing->verbose(1);

	for(l := TOP :: D :: EXTRA :: TOP + "/first" :: nil; l != nil; l = tl l)
		sys->create(hd l, Sys->OREAD, Sys->DMDIR|8r777);
	sys->create(TOP + "/first/local", Sys->OWRITE, 8r666);

	run("Look", testLook);
	run("Make", testMake);
	run("List", testList);

	sys->remove(TOP + "/first/local");
	for(l = TOP + "/first" :: EXTRA :: D :: TOP :: nil; l != nil; l = tl l)
		sys->remove(hd l);

	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
