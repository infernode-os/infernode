implement ProgOwnerTest;

#
# prog(3): who may open a Prog's files.
#
# A Prog that has written none to /dev/user (as a confined agent does)
# is no longer its starter's, and ctl's mode gives it to its owner
# alone.  The host owner must still be able to stop it: tools9p ends a
# call nobody waits for by writing its /prog/n/ctl.  So the host owner
# opens any Prog's files as their owner, whatever mode the Prog has
# given them; none is refused the host owner's, and is one user however
# many Progs are it.
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "testing.m";
	testing: Testing;
	T: import testing;

ProgOwnerTest: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/prog_owner_test.b";

passed := 0;
failed := 0;
skipped := 0;

# What a test starts waits here once it has nothing to do.
quit: chan of int;

run(name: string, testfn: ref fn(t: ref T))
{
	t := testing->newTsrc(name, SRCFILE);
	{
		testfn(t);
	} exception {
	"fail:fatal" =>
		;
	"fail:skip" =>
		;
	* =>
		t.failed = 1;
	}
	dismiss();

	if(testing->done(t))
		passed++;
	else if(t.skipped)
		skipped++;
	else
		failed++;
}

# Let go what a failed check left waiting (a Prog that should have been
# stopped and was not), so that the emulator can exit.
dismiss()
{
	for(;;)
		alt {
		quit <-= 1 =>
			;
		* =>
			return;
		}
}

# An open a Prog is asked to try: the answer is "" or why it failed.
Req: adt {
	path:	string;
	mode:	int;
	reply:	chan of string;
};

# Become none: cons(3) lets the host owner write its user once, one way.
becomenone(): string
{
	fd := sys->open("/dev/user", Sys->OWRITE);
	if(fd == nil)
		return sys->sprint("open /dev/user: %r");
	if(sys->fprint(fd, "none") < 0)
		return sys->sprint("write /dev/user: %r");
	return nil;
}

# Try the opens asked for, until stopped.
serve(reqs: chan of ref Req)
{
	for(;;) alt {
	r := <-reqs =>
		if(sys->open(r.path, r.mode) == nil)
			r.reply <-= sys->sprint("%r");
		else
			r.reply <-= "";
	<-quit =>
		exit;
	}
}

# A Prog of the host owner's.
owned(pidc: chan of int, reqs: chan of ref Req)
{
	pidc <-= sys->pctl(0, nil);
	serve(reqs);
}

# A Prog that is none.
agent(pidc: chan of (int, string), reqs: chan of ref Req)
{
	err := becomenone();
	pidc <-= (sys->pctl(0, nil), err);
	serve(reqs);
}

# A Prog that is none and has taken every permission off its own files.
# The mode is its name space's, so it takes a name space of its own.
closedagent(pidc: chan of (int, string), reqs: chan of ref Req)
{
	pid := sys->pctl(Sys->FORKNS, nil);
	err := becomenone();
	if(err == nil) {
		d := sys->nulldir;
		d.mode = 0;
		if(sys->wstat(ctlname(pid), d) < 0)
			err = sys->sprint("wstat: %r");
	}
	pidc <-= (pid, err);
	serve(reqs);
}

# A tool call as tools9p starts one: a group of its own, then none,
# then whatever it runs.  With deep set, one of its Progs makes a group
# of its own and starts another there, as a command a call runs may.
call(pidc: chan of (list of int, string), deep: int)
{
	pid := sys->pctl(Sys->NEWPGRP, nil);
	err := becomenone();
	c := chan of list of int;
	spawn member(c, 0);
	pids := <-c;
	spawn member(c, deep);
	for(l := <-c; l != nil; l = tl l)
		pids = hd l :: pids;
	pidc <-= (pid :: pids, err);
	<-quit;
}

member(c: chan of list of int, deep: int)
{
	pid := sys->pctl(0, nil);
	if(deep) {
		sys->pctl(Sys->NEWPGRP, nil);
		gc := chan of list of int;
		spawn member(gc, 0);
		c <-= pid :: <-gc;
	} else
		c <-= pid :: nil;
	<-quit;
}

ctlname(pid: int): string
{
	return sys->sprint("/prog/%d/ctl", pid);
}

# The user a Prog runs as (status's third field), nil if it is gone.
userof(pid: int): string
{
	fd := sys->open(sys->sprint("/prog/%d/status", pid), Sys->OREAD);
	if(fd == nil)
		return nil;
	buf := array[256] of byte;
	n := sys->read(fd, buf, len buf);
	if(n <= 0)
		return nil;
	(nf, f) := sys->tokenize(string buf[0:n], " ");
	if(nf < 3)
		return nil;
	return hd tl tl f;
}

# 1 once the Prog is gone, 0 if it is still there after three seconds.
gone(pid: int): int
{
	for(i := 0; i < 300; i++) {
		(ok, nil) := sys->stat(sys->sprint("/prog/%d", pid));
		if(ok < 0)
			return 1;
		sys->sleep(10);
	}
	return 0;
}

ask(reqs: chan of ref Req, path: string, mode: int): string
{
	r := ref Req(path, mode, chan of string);
	reqs <-= r;
	return <-r.reply;
}

# Write msg to a Prog's ctl as the caller; "" or why it could not.
ctl(pid: int, msg: string): string
{
	fd := sys->open(ctlname(pid), Sys->OWRITE);
	if(fd == nil)
		return sys->sprint("open: %r");
	if(sys->fprint(fd, "%s", msg) < 0)
		return sys->sprint("write: %r");
	return "";
}

# Start a Prog that is none; fatal if it could not become it.
startagent(t: ref T, closed: int): (int, chan of ref Req)
{
	pidc := chan of (int, string);
	reqs := chan of ref Req;
	if(closed)
		spawn closedagent(pidc, reqs);
	else
		spawn agent(pidc, reqs);
	(pid, err) := <-pidc;
	if(err != nil) {
		ctl(pid, "kill");
		t.fatal("a Prog could not become none: " + err);
	}
	return (pid, reqs);
}

testOwnerStopsNone(t: ref T)
{
	(pid, nil) := startagent(t, 0);
	t.assertseq(userof(pid), "none", "the Prog is none");
	t.assertsne(userof(sys->pctl(0, nil)), "none", "the Prog that started it is not");
	t.assertseq(ctl(pid, "kill"), "", "the host owner writes kill to its ctl");
	t.assert(gone(pid), "and it is gone");
}

testNoneRefusedOwners(t: ref T)
{
	pidc := chan of int;
	oreqs := chan of ref Req;
	spawn owned(pidc, oreqs);
	opid := <-pidc;
	(pid, reqs) := startagent(t, 0);

	t.assertseq(ask(reqs, ctlname(opid), Sys->OWRITE), "permission denied",
		"none is refused the ctl of a Prog of the host owner's");
	t.assertseq(ask(reqs, ctlname(sys->pctl(0, nil)), Sys->OWRITE), "permission denied",
		"and that of the Prog that started it");
	t.assertseq(ask(reqs, "/dev/user", Sys->OWRITE), "permission denied",
		"and cannot write /dev/user to be anyone else");
	t.assertseq(userof(opid), userof(sys->pctl(0, nil)), "the host owner's Prog is still there");
	t.assertseq(ask(oreqs, ctlname(pid), Sys->OWRITE), "",
		"which opens none's ctl, as any Prog of the host owner's");

	ctl(pid, "kill");
	ctl(opid, "kill");
	t.assert(gone(pid) && gone(opid), "both stopped");
}

testNoneIsOneUser(t: ref T)
{
	(a, areqs) := startagent(t, 0);
	(b, nil) := startagent(t, 0);

	t.assertseq(ask(areqs, ctlname(a), Sys->OWRITE), "", "none opens its own ctl");
	t.assertseq(ask(areqs, ctlname(b), Sys->OWRITE), "",
		"and that of another Prog that is none: they are one user");

	ctl(a, "kill");
	ctl(b, "kill");
	t.assert(gone(a) && gone(b), "both stopped");
}

testModeNoBar(t: ref T)
{
	(pid, reqs) := startagent(t, 1);
	t.assertseq(ask(reqs, ctlname(pid), Sys->OWRITE), "permission denied",
		"a Prog that took every permission off its files cannot open its own ctl");
	t.assertseq(ask(reqs, sys->sprint("/prog/%d/ns", pid), Sys->OREAD), "permission denied",
		"nor read its own ns");
	fd := sys->open(sys->sprint("/prog/%d/ns", pid), Sys->OREAD);
	t.assert(fd != nil, sys->sprint("the host owner reads its ns all the same: %r"));
	t.assertseq(ctl(pid, "kill"), "", "and writes kill to its ctl");
	t.assert(gone(pid), "and it is gone");
}

testGroup(t: ref T, msg: string, deep: int)
{
	pidc := chan of (list of int, string);
	spawn call(pidc, deep);
	(pids, err) := <-pidc;
	if(err != nil) {
		for(l := pids; l != nil; l = tl l)
			ctl(hd l, "kill");
		t.fatal("the call could not become none: " + err);
	}
	for(l := pids; l != nil; l = tl l)
		t.assertseq(userof(hd l), "none", sys->sprint("Prog %d of the call is none", hd l));
	t.assertseq(ctl(hd pids, msg), "", "the host owner writes " + msg + " to the call's ctl");
	for(l = pids; l != nil; l = tl l)
		t.assert(gone(hd l), sys->sprint("Prog %d of the call is gone", hd l));
}

testKillgrp(t: ref T)
{
	testGroup(t, "killgrp", 0);
}

testKilltree(t: ref T)
{
	testGroup(t, "killtree", 1);
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	testing = load Testing Testing->PATH;
	if(testing == nil) {
		sys->fprint(sys->fildes(2), "cannot load testing module: %r\n");
		raise "fail:cannot load testing";
	}
	testing->init();
	quit = chan of int;
	for(a := args; a != nil; a = tl a)
		if(hd a == "-v")
			testing->verbose(1);

	run("OwnerStopsNone", testOwnerStopsNone);
	run("NoneRefusedOwners", testNoneRefusedOwners);
	run("NoneIsOneUser", testNoneIsOneUser);
	run("ModeNoBar", testModeNoBar);
	run("Killgrp", testKillgrp);
	run("Killtree", testKilltree);

	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
