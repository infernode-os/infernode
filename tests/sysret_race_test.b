implement SysretRaceTest;

#
# Is a Sys builtin's old result still in the program's variable while
# it is freed?
#
# "g = sys->open(...)" with g a module global gives the builtin the
# address of g itself as the place for its result.  open, create and
# fildes began by destroying what was there and only then emptied it;
# pipe did the same to the two elements of the caller's array, and
# dial, announce and listen to the dfd and cfd of the Connection they
# return into.  Dropping the last reference to an FD closes the file
# with the VM let go (freeFD), so another Prog ran while g still named
# the FD being freed.  A copy of g made then is a reference to a cell
# that is freed a moment later: the cell is given out again as
# something else while the copy still names it as an FD, and dropping
# the copy frees it a second time (panic: alloc:D2B).
#
# Each case has a maker Prog assigning a builtin's result to a global
# as fast as it can, and the test copying the global the whole time.
# With a copy in hand it lets the maker's call finish, allocates adts
# the size of an FD filled with a value no fd has, and looks at the
# copy's fd: if it reads that value the "ref Sys->FD" names one of the
# test's own adts.  The test stops at the first such copy and keeps it
# (and the adts), since dropping either is the double free; on an
# emulator with the fault the panic then comes when the test's Progs
# go, after the failure is reported.  A copy the allocator did not hand
# out again shows only as that panic.
#
#   emu -c0 -r . /dis/tests/sysret_race_test.dis
#   emu -c1 -r . /dis/tests/sysret_race_test.dis
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "testing.m";
	testing: Testing;
	T: import testing;

SysretRaceTest: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/sysret_race_test.b";

# How long each case runs.
Runms: con 1500;

# What the adts allocated over a freed FD hold: no fd's number.
Magic: con 16r41414141;

Kopen, Kcreate, Kfildes, Kpipe0, Kpipe1, Kannounce: con iota;

# as large as an FD's cell: its number and its fd group
Small: adt {
	a, b:	int;
};

passed := 0;
failed := 0;
skipped := 0;

# the builtins' results, where the reader can see them
g: ref Sys->FD;
gp := array[2] of ref Sys->FD;
gc: (int, Sys->Connection);

# a copy found dangling, and what was allocated over it: never dropped
evidence: list of ref Sys->FD;
evsmall: list of array of ref Small;

tmpfile: string;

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
	"*" =>
		t.failed = 1;
	}

	if(testing->done(t))
		passed++;
	else if(t.skipped)
		skipped++;
	else
		failed++;
}

# Assign the builtin's result straight to the global until told to
# stop, then say how many calls were made.
maker(kind: int, stop: chan of int, done: chan of int)
{
	n := 0;
	for(;;){
		alt {
		<-stop =>
			done <-= n;
			return;
		* =>
			;
		}
		case kind {
		Kopen =>
			g = sys->open("/dev/null", Sys->OREAD);
		Kcreate =>
			g = sys->create(tmpfile, Sys->OWRITE, 8r600);
		Kfildes =>
			g = sys->fildes(1);
		Kpipe0 or Kpipe1 =>
			sys->pipe(gp);
		Kannounce =>
			gc = sys->announce("tcp!127.0.0.1!0");
		}
		n++;
	}
}

# the reader's copy of the global
look(kind: int): ref Sys->FD
{
	case kind {
	Kpipe0 =>
		return gp[0];
	Kpipe1 =>
		return gp[1];
	Kannounce =>
		(nil, c) := gc;
		return c.cfd;
	}
	return g;
}

race(t: ref T, kind: int)
{
	stop := chan of int;
	done := chan of int;
	spawn maker(kind, stop, done);

	keep := array[8] of ref Small;
	bad := "";
	looks := 0;
	seen := 0;
	for(t0 := sys->millisec(); sys->millisec() - t0 < Runms && bad == ""; looks++){
		h := look(kind);
		if(h == nil){
			# a turn for the maker now and then, wherever the slice ends
			if((looks & 16rFFFF) == 0)
				sys->sleep(0);
			continue;
		}
		seen++;
		sys->sleep(0);		# let the maker's call finish
		for(i := 0; i < len keep; i++)
			keep[i] = ref Small(Magic, Magic);
		if(h.fd == Magic){
			bad = sys->sprint("a copy of the variable names a freed FD: its fd reads 16r%ux, an adt allocated since", h.fd);
			evidence = h :: evidence;
			evsmall = keep :: evsmall;
			keep = array[8] of ref Small;
		}else if(h.fd < 0 || h.fd > 16rFFFFF)
			bad = sys->sprint("a copy of the variable has fd %d", h.fd);
		for(i = 0; i < len keep; i++)
			keep[i] = nil;
		h = nil;
	}
	stop <-= 1;
	made := <-done;
	if(bad == ""){
		# with the maker stopped, nothing else names these
		g = nil;
		gp[0] = nil;
		gp[1] = nil;
		gc = (0, (nil, nil, nil));
	}
	t.log(sys->sprint("%d calls, %d looks, %d with a value", made, looks, seen));
	t.assert(made > 0, "the builtin was called");
	t.assertseq(bad, "", "the old result is out of the variable before it is freed");
}

testOpen(t: ref T)
{
	race(t, Kopen);
}

testCreate(t: ref T)
{
	tmpfile = sys->sprint("/tmp/sysret_race_test.%d", sys->pctl(0, nil));
	fd := sys->create(tmpfile, Sys->OWRITE, 8r600);
	if(fd == nil)
		t.skip(sys->sprint("cannot create %s: %r", tmpfile));
	fd = nil;
	race(t, Kcreate);
	sys->remove(tmpfile);
}

testFildes(t: ref T)
{
	race(t, Kfildes);
}

testPipeFirst(t: ref T)
{
	race(t, Kpipe0);
}

testPipeSecond(t: ref T)
{
	race(t, Kpipe1);
}

testAnnounce(t: ref T)
{
	(ok, nil) := sys->announce("tcp!127.0.0.1!0");
	if(ok < 0)
		t.skip(sys->sprint("cannot announce on the loopback: %r"));
	race(t, Kannounce);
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

	for(a := args; a != nil; a = tl a) {
		if(hd a == "-v")
			testing->verbose(1);
	}

	run("Open", testOpen);
	run("Create", testCreate);
	run("Fildes", testFildes);
	run("PipeFirst", testPipeFirst);
	run("PipeSecond", testPipeSecond);
	run("Announce", testAnnounce);

	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
