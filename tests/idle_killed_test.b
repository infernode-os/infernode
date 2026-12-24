implement IdleKilledTest;

#
# idle_killed_test - an exception is raised in the Prog it is for, on
# its own stack, however the VM came to be idle.
#
# With no Prog ready the VM collects, then sleeps until one is.  A file
# the collector closes lets the VM go while it is closed, and another
# Prog may then run, and leave on the run queue one with an exception
# pending (a member of its group raised, and the group's exceptions
# propagate).  The idle VM's sleep asked whether "its" Prog was being
# killed, and with none running took the head of the queue for it.  It
# raised "interrupted" there and then, with the registers of the last
# Prog that had run: two Progs went on on one stack, or another's frames
# were destroyed under it ("alloc:D2B", "dereference of nil").
#
# Here files are left in cycles for the collector while the VM is idle,
# and Progs waiting on a channel are given a member's exception: each
# must have that exception and no other, and its own strings.  Others
# only end, and must have ended with no error.
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "testing.m";
	testing: Testing;
	T: import testing;

IdleKilledTest: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/idle_killed_test.b";
Secs: con 8;
Ngroup: con 4;

passed := 0;
failed := 0;
skipped := 0;
leavec: chan of int;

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

# an open file that only the collector closes
F: adt {
	me:	ref F;
	fd:	array of ref Sys->FD;
};

leave()
{
	leavec <-= 1;
	<-leavec;
}

# in a Prog of its own, with descriptors of its own: a collector that is
# behind (macOS on amd64) leaves it with none free, not the tests
leaver()
{
	sys->pctl(Sys->NEWFD, nil);
	while(<-leavec){
		leavefiles();
		leavec <-= 1;
	}
}

leavefiles()
{
	for(i := 0; i < 60; i++){
		f := ref F(nil, array[2] of ref Sys->FD);
		f.me = f;
		if(sys->pipe(f.fd) < 0)
			return;
	}
}

# a group whose exceptions propagate: its leader waits on a channel, and
# gets what a member raises
leader(id, ms: int, r: chan of string)
{
	pid := sys->pctl(Sys->NEWPGRP, nil);
	fd := sys->open("#p/" + string pid + "/ctl", Sys->OWRITE);
	if(fd == nil || sys->fprint(fd, "exceptions propagate") < 0){
		r <-= sys->sprint("%d: ctl: %r", id);
		return;
	}
	fd = nil;
	a := "leader " + string id;
	b := a + " again";
	got := "";
	{
		spawn raiser("fail:boom " + string id, ms);
		<-chan of int;
	} exception e {
	"*" =>
		got = e;
	}
	s := sys->sprint("leader %d", id);
	if(a != s || b != s + " again")
		r <-= sys->sprint("%d: its strings are %q %q", id, a, b);
	else if(got != "fail:boom " + string id)
		r <-= sys->sprint("%d: raised %q", id, got);
	else
		r <-= nil;
}

raiser(s: string, ms: int)
{
	sys->sleep(ms);
	raise s;
}

testRaised(t: ref T)
{
	r := chan of string;
	end := sys->millisec() + Secs*1000;
	rounds := 0;
	while(sys->millisec() - end < 0){
		for(i := 0; i < Ngroup; i++)
			spawn leader(i, 1 + (rounds+i)%5, r);
		leave();
		for(i = 0; i < Ngroup; i++)
			if((e := <-r) != nil)
				t.error("leader " + e);
		if(t.failed)
			t.fatal(sys->sprint("in round %d", rounds));
		rounds++;
	}
	t.log(sys->sprint("%d rounds", rounds));
}

# does nothing for a while and ends: on Windows a compiled Prog that ends
# is left on the run queue with a kill pending, to end from C
finisher(ms: int, pidc: chan of int)
{
	pidc <-= sys->pctl(0, nil);
	sys->sleep(ms);
}

testEnded(t: ref T)
{
	w := sys->open("#p/" + string sys->pctl(0, nil) + "/wait", Sys->OREAD);
	if(w == nil)
		t.fatal(sys->sprint("wait: %r"));
	b := array[Sys->WAITLEN] of byte;
	pidc := chan of int;
	end := sys->millisec() + Secs*1000;
	rounds := 0;
	while(sys->millisec() - end < 0 && !t.failed){
		for(i := 0; i < Ngroup; i++){
			spawn finisher(1 + (rounds+i)%5, pidc);
			<-pidc;
		}
		leave();
		for(i = 0; i < Ngroup; i++){
			n := sys->read(w, b, len b);
			if(n <= 0)
				t.fatal(sys->sprint("read wait: %r"));
			e := string b[0:n];
			if(e[len e - 1] != ':')
				t.error("a Prog that ended: " + e);
		}
		rounds++;
	}
	t.log(sys->sprint("%d rounds", rounds));
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	testing = load Testing Testing->PATH;
	if(testing == nil){
		sys->fprint(sys->fildes(2), "cannot load testing module: %r\n");
		raise "fail:cannot load testing";
	}
	testing->init();
	for(a := args; a != nil; a = tl a)
		if(hd a == "-v")
			testing->verbose(1);

	leavec = chan of int;
	spawn leaver();
	run("Raised", testRaised);
	run("Ended", testEnded);
	leavec <-= 0;

	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
