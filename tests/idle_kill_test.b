implement IdleKillTest;

#
# A Prog with a kill to come is ended on its own stack.
#
# The VM's idle collector lets the VM go to close the files it finds,
# and when it has it back there may be Progs ready.  The process went on
# to its idle sleep all the same.  That sleep did not wait, but it asks
# whether the Prog the process works for is being killed, and with none
# in hand the answer was the first ready Prog's (upkilled).  If that one
# had a kill to come, sleep raised, and the Prog was ended with whatever
# registers the process had last: another Prog's stack was freed, in
# use, and its own left ("alloc:D2B", stray pointers in fresh frames:
# the Windows CI's intermittent crash; there every compiled Prog that
# returned from its first function left a kill to come.  emu/port/dis.c,
# os/port/dis.c, vmachine).
#
# - Groups: groups of Progs that wait, killed by an exception of their
#   leader's (each then has a kill to come and is ready) while the idle
#   collector has files to close: every one gets its exception, in its
#   own frame, and none of the others is disturbed
#

include "sys.m";
	sys: Sys;
include "draw.m";
include "testing.m";
	testing: Testing;
	T: import testing;

IdleKillTest: module
{
	init:	fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/idle_kill_test.b";
Members: con 8;

passed := 0;
failed := 0;
skipped := 0;
seconds := 8;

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
	if(testing->done(t))
		passed++;
	else if(t.skipped)
		skipped++;
	else
		failed++;
}

Loop: adt {
	me:	cyclic ref Loop;
	fd:	ref Sys->FD;
};

# files only the collector will close
litter(stop: chan of int)
{
	for(;;){
		alt {
		<-stop =>
			return;
		* =>
			;
		}
		for(i := 0; i < 20; i++){
			l := ref Loop;
			l.fd = sys->open("/dev/null", Sys->OREAD);
			l.me = l;
		}
		sys->sleep(2);
	}
}

# its own values, checked when its exception comes
member(id: int, up: chan of int, never: chan of int, c: chan of string)
{
	s := "member " + string id;
	a := array[] of {id, id+1, id+2};
	{
		up <-= 1;	# in here: the exception may come before the wait
		<-never;
	} exception {
	"fail:group" =>
		if(s != "member " + string id || a[0] != id || a[2] != id+2)
			c <-= "a member's frame is not its own";
		else
			c <-= nil;
		return;
	* =>
		c <-= "a member was given another exception";
		return;
	}
	c <-= "a member was not woken by its exception";
}

leader(id: int, c: chan of string)
{
	pid := sys->pctl(Sys->NEWPGRP, nil);
	fd := sys->open("/prog/" + string pid + "/ctl", Sys->OWRITE);
	if(fd == nil || sys->fprint(fd, "exceptions propagate") < 0){
		for(i := 0; i < Members; i++)
			c <-= sys->sprint("cannot propagate: %r");
		return;
	}
	fd = nil;
	up := chan of int;
	never := chan of int;
	for(i := 0; i < Members; i++)
		spawn member(id*Members+i, up, never, c);
	for(i = 0; i < Members; i++)
		<-up;
	sys->sleep(1);
	raise "fail:group";
}

timer(ms: int, c: chan of int)
{
	sys->sleep(ms);
	c <-= 1;
}

testGroups(t: ref T)
{
	stop := chan of int;
	spawn litter(stop);
	n := 0;
	end := sys->millisec() + seconds*1000;
	while(sys->millisec() - end < 0){
		c := chan[4*Members] of string;
		for(i := 0; i < 4; i++)
			spawn leader(n++, c);
		late := chan[1] of int;
		spawn timer(30000, late);
		for(i = 0; i < 4*Members; i++)
			alt {
			e := <-c =>
				if(e != nil)
					t.error(e);
			<-late =>
				t.fatal(sys->sprint("%d members not heard from", 4*Members-i));
			}
	}
	stop <-= 1;
	t.log(sys->sprint("%d groups", n));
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

	run("Groups", testGroups);

	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
