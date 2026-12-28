implement OsTest;

#
# os(1), a host command run from here: all that it writes on its standard
# error and output arrives, its status with it, and os ends when the
# command has, or when no one is left to read its output.
#
# os_test [-v] [-n runs]
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "string.m";
	str: String;

include "testing.m";
	testing: Testing;
	T: import testing;

OsTest: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

Command: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/os_test.b";

passed := 0;
failed := 0;
skipped := 0;
runs := 100;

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

command(args: list of string, out, err: ref Sys->FD, done: chan of string)
{
	sys->pctl(Sys->NEWPGRP|Sys->FORKFD, nil);
	null := sys->open("/dev/null", Sys->OREAD);
	sys->dup(null.fd, 0);
	sys->dup(out.fd, 1);
	sys->dup(err.fd, 2);
	null = out = err = nil;
	sys->pctl(Sys->NEWFD, 0 :: 1 :: 2 :: nil);
	c := load Command "/dis/os.dis";
	{
		c->init(nil, args);
	} exception e {
	"*" =>
		done <-= e;
		exit;
	}
	done <-= nil;
}

reader(fd: ref Sys->FD, most: int, c: chan of string)
{
	s := "";
	buf := array[8192] of byte;
	while(len s < most && (n := sys->read(fd, buf, len buf)) > 0)
		s += string buf[0:n];
	fd = nil;
	c <-= s;
}

timer(c: chan of int, ms: int)
{
	sys->sleep(ms);
	c <-= 1;
}

Timedout: con "it did not end";

# the status, output and errors of `os sh -c script', no more than most
# of the output read
host(script: string, most: int): (string, string, string)
{
	o := array[2] of ref Sys->FD;
	e := array[2] of ref Sys->FD;
	sys->pipe(o);
	sys->pipe(e);
	done := chan[1] of string;
	spawn command("os" :: "sh" :: "-c" :: script :: nil, o[0], e[0], done);
	o[0] = e[0] = nil;
	oc := chan[1] of string;
	ec := chan[1] of string;
	spawn reader(o[1], most, oc);
	spawn reader(e[1], 1<<30, ec);
	o[1] = e[1] = nil;
	spawn timer(tick := chan[1] of int, 15000);
	alt{
	s := <-done =>
		return (s, <-oc, <-ec);
	<-tick =>
		return (Timedout, nil, nil);
	}
}

All: con 1<<30;

# its copier was killed as the output ended: one run in seven lost it
testErrors(t: ref T)
{
	lost := 0;
	least := 16r7fffffff;
	for(i := 0; i < runs; i++){
		was := sys->millisec();
		(s, o, e) := host(sys->sprint("echo out%d; echo err%d >&2", i, i), All);
		if((ms := sys->millisec() - was) < least)
			least = ms;
		if(s != nil || o != sys->sprint("out%d\n", i))
			t.error(sys->sprint("run %d: status '%s', output '%s'", i, s, o));
		if(e != sys->sprint("err%d\n", i))
			lost++;
	}
	t.asserteq(lost, 0, sys->sprint("of %d runs, those whose standard error was lost", runs));
	# os's timer, holding the output, kept every run half a second.  Not
	# their time together: starting a command takes longer the larger
	# emu has grown (260 ms late in the suite under the sanitizers)
	t.assert(least < 500, sys->sprint("and its output is not kept open after it ended (the quickest took %d ms)", least));
}

testMuch(t: ref T)
{
	(s, o, e) := host("i=0; while [ $i -lt 5000 ]; do echo line $i >&2; echo line $i; i=$((i+1)); done", All);
	t.assertnil(s, "the status");
	want := "";
	for(i := 0; i < 5000; i++)
		want += sys->sprint("line %d\n", i);
	t.assert(o == want, "5000 lines of output, whole");
	t.assert(e == want, "5000 lines of errors, whole");
}

# what os says of a command that ended with status n: devcmd's words,
# which on Windows are its own (emu/Nt/cmd.c)
ended(n: int): string
{
	fd := sys->open("/env/emuhost", Sys->OREAD);
	b := array[16] of byte;
	if(fd != nil && (m := sys->read(fd, b, len b)) > 0 && string b[0:m] == "Nt")
		return sys->sprint("fail:host: status %d", n);
	return sys->sprint("fail:host: exit: %d", n);
}

testStatus(t: ref T)
{
	(s, nil, e) := host("echo why >&2; exit 3", All);
	t.assertseq(s, ended(3), "the command's status");
	t.assertseq(e, "why\n", "and why");
	# the output is closed first, the errors go on, with pauses
	(s, nil, e) = host("exec >&-; for i in 1 2 3 4 5; do sleep 0.2; echo $i >&2; done; exit 4", All);
	t.assertseq(s, ended(4), "the status, the output closed long before");
	t.assertseq(e, "1\n2\n3\n4\n5\n", "and all it said since");
}

# something left running holds the standard error open
testLeft(t: ref T)
{
	was := sys->millisec();
	(s, o, nil) := host("sleep 8 >/dev/null & echo done", All);
	t.assertnil(s, "the status");
	t.assertseq(o, "done\n", "the output");
	t.assert(sys->millisec() - was < 6000, "a process left with the standard error is not waited for");
}

# os waited for ever for a command that waited to write
testNoReader(t: ref T)
{
	(s, nil, nil) := host("while echo y; do :; done", 2);
	t.assertsne(s, Timedout, "os ends when no one reads its output");
	t.assertsne(s, nil, "and says it did not write it all");
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	str = load String String->PATH;
	testing = load Testing Testing->PATH;
	if(testing == nil || str == nil){
		sys->fprint(sys->fildes(2), "cannot load modules: %r\n");
		raise "fail:load";
	}
	testing->init();
	testing->own();

	for(a := args; a != nil; a = tl a)
		case hd a {
		"-v" =>
			testing->verbose(1);
		"-n" =>
			if(tl a != nil){
				a = tl a;
				(runs, nil) = str->toint(hd a, 10);
			}
		}

	# a host with a sh, that commands may be run on
	(s, o, nil) := host("echo yes", All);
	if(s != nil || o != "yes\n"){
		sys->print("SKIP: no host sh to run (%s)\n", s);
		testing->reap();
		return;
	}
	run("Errors", testErrors);
	run("Much", testMuch);
	run("Status", testStatus);
	run("Left", testLeft);
	run("NoReader", testNoReader);

	testing->reap();
	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
