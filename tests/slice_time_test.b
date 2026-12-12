implement SliceTimeTest;

#
# A Prog's time slice is bounded in time, not only in instructions.
#
# A slice was 2048 instructions (backward branches and calls, compiled)
# whatever they cost, and an instruction that makes and clears an array
# of megabytes is one.  A kproc that comes back from a system call waits
# for the VM until the Progs running have had three slices
# (emu/port/dis.c:/^vmachine), so beside two Progs that only allocate
# 4MB arrays every system call of every other Prog took 240 ms
# interpreted and more than half a second compiled: a page's scripts
# asking a file server anything while the page's sources and images
# were allocated.  A large block is now charged to the slice that asks
# for it (libinterp/heap.c:/^nheapok), and the scheduler times the
# slices of a Prog that runs them out and cuts its count when one ran
# long, doubling it back when they are short again (for what no charge
# sees).  The same call takes 1.2 to 1.5 ms, the worst 3 to 6: three
# or four of those instructions.
#
# Each test times fstats of /dev/null (each leaves the VM and comes
# back for it) beside two Progs.  Arrays is the one that failed.  Lists
# (300,000 cells dropped by one instruction, some milliseconds that no
# count can divide) and Spins (ordinary instructions, whose slices stay
# whole) were inside the limit before and are held there.
# tests/host/slice_time_test.sh runs it under -c0 and -c1.
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "testing.m";
	testing: Testing;
	T: import testing;

SliceTimeTest: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/slice_time_test.b";

passed := 0;
failed := 0;
skipped := 0;

# The calls timed, and the most each may take on average: beside the
# arrays it was 240 ms and is 1.5 to 3; beside the lists 0.3 to 1.6,
# beside the loops under 0.1.
NCALLS: con 200;
LIMITUS: con 10000;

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

stop := 0;
work := array[4] of {* => 0};

arrays(n: int, done: chan of int)
{
	while(!stop) {
		a := array[4<<20] of byte;
		a[n] = byte 1;
		work[n]++;
	}
	done <-= 1;
}

lists(n: int, done: chan of int)
{
	while(!stop) {
		l: list of ref (int, string);
		for(i := 0; i < 300000; i++)
			l = ref (i, "x") :: l;
		l = nil;
		work[n]++;
	}
	done <-= 1;
}

spins(n: int, done: chan of int)
{
	x := 0;
	while(!stop) {
		x += n;
		if(x < 0)
			x = 0;
		work[n]++;
	}
	done <-= 1;
}

# microseconds a call, beside two Progs of kind
beside(t: ref T, kind: string): int
{
	fd := sys->open("/dev/null", Sys->OREAD);
	if(fd == nil)
		t.fatal(sys->sprint("/dev/null: %r"));
	stop = 0;
	work[0] = work[1] = 0;
	done := chan of int;
	for(i := 0; i < 2; i++)
		case kind {
		"arrays" =>
			spawn arrays(i, done);
		"lists" =>
			spawn lists(i, done);
		* =>
			spawn spins(i, done);
		}
	sys->sleep(10);	# let them start; nothing is waited for to settle
	worst := 0;
	t0 := sys->millisec();
	tp := t0;
	for(i = 0; i < NCALLS; i++) {
		sys->fstat(fd);
		tn := sys->millisec();
		if(tn - tp > worst)
			worst = tn - tp;
		tp = tn;
	}
	ms := tp - t0;
	stop = 1;
	<-done;
	<-done;
	us := ms * 1000 / NCALLS;
	t.log(sys->sprint("beside two Progs making %s: %d calls in %d ms, %d us each, the worst %d ms; they went round %d and %d times",
		kind, NCALLS, ms, us, worst, work[0], work[1]));
	return us;
}

testArrays(t: ref T)
{
	us := beside(t, "arrays");
	t.assert(us < LIMITUS, sys->sprint("a system call beside Progs allocating 4MB arrays took %d us", us));
	t.assert(work[0] > 0 && work[1] > 0, "the allocating Progs ran");
}

testLists(t: ref T)
{
	us := beside(t, "lists");
	t.assert(us < LIMITUS, sys->sprint("a system call beside Progs dropping long lists took %d us", us));
	t.assert(work[0] > 0 && work[1] > 0, "the list Progs ran");
}

# Progs of ordinary instructions keep their slices: beside two that
# only count, a call is as quick as it was, and after the heavy Progs
# of the tests before have gone nothing is left slow.
testSpins(t: ref T)
{
	us := beside(t, "loops");
	t.assert(us < LIMITUS, sys->sprint("a system call beside Progs that only count took %d us", us));
	t.assert(work[0] > 1000 && work[1] > 1000, "the counting Progs ran");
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

	run("Arrays", testArrays);
	run("Lists", testLists);
	run("Spins", testSpins);

	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
