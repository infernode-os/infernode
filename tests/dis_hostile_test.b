implement DisHostileTest;

#
# dis_hostile_test - Dis->loadobj on files that are no whole module: cut
# short at each byte, bytes changed, counts of anything.  dis(2) says an
# error is the string of its tuple; it raised out of its caller instead
# (disdump, mdb, wm/rt and the debugger went), or made arrays of
# whatever size the file asked for.
#

include "sys.m";
	sys: Sys;
include "draw.m";
include "rand.m";
	rand: Rand;
include "testing.m";
	testing: Testing;
	T: import testing;
include "dis.m";
	dis: Dis;
	Mod: import dis;

DisHostileTest: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/dis_hostile_test.b";
FILE: con "/tmp/dis_hostile_test.dis";

passed := 0;
failed := 0;
skipped := 0;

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

readfile(t: ref T, path: string): array of byte
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		t.skip(sys->sprint("%s: %r", path));
	buf := array[64*1024] of byte;
	n := sys->read(fd, buf, len buf);
	return buf[0:n];
}

# What came of loading b, and of printing each instruction it had: "" for
# a module or an error in its place, or what was raised.
try(b: array of byte): string
{
	fd := sys->create(FILE, Sys->OWRITE, 8r600);
	if(fd == nil || sys->write(fd, b, len b) != len b)
		return sys->sprint("%s: %r", FILE);
	fd = nil;
	{
		(m, err) := dis->loadobj(FILE);
		if((m == nil) == (err == nil))
			return "neither a module nor an error, or both";
		if(m != nil)
			for(i := 0; i < len m.inst; i++)
				dis->inst2s(m.inst[i]);
	} exception e {
	"*" =>
		return "raised " + e;
	}
	return "";
}

testCut(t: ref T)
{
	b := readfile(t, "/dis/echo.dis");
	for(i := 0; i < len b; i++)
		if((e := try(b[0:i])) != "")
			t.fatal(sys->sprint("cut at %d of %d: %s", i, len b, e));
}

testChanged(t: ref T)
{
	b := readfile(t, "/dis/echo.dis");
	rand->init(1);
	c := array[len b] of byte;
	for(i := 0; i < 1500; i++){
		c[0:] = b;
		s := "";
		for(j := 0; j < 1 + i%4; j++){
			# past the magic number; the counts, half the time
			at := 4 + rand->rand(len b - 4);
			if(i & 1)
				at = 4 + rand->rand(24);
			c[at] = byte rand->rand(256);
			s += sys->sprint(" %d=%#x", at, int c[at]);
		}
		if((e := try(c)) != "")
			t.fatal("bytes" + s + ": " + e);
	}
}

testWhole(t: ref T)
{
	(m, err) := dis->loadobj("/dis/echo.dis");
	t.assertseq(err, nil, "no error for a module");
	t.assert(m != nil && len m.inst > 0 && m.name == "Echo", "the module");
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
	dis = load Dis Dis->PATH;
	rand = load Rand Rand->PATH;
	if(dis == nil || rand == nil){
		sys->fprint(sys->fildes(2), "cannot load dis or rand: %r\n");
		raise "fail:load";
	}
	dis->init();

	run("Whole", testWhole);
	run("Cut", testCut);
	run("Changed", testChanged);
	sys->remove(FILE);

	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
