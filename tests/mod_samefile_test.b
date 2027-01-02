implement ModSamefileTest;

#
# A module file reached by two ways is one module (libinterp/readmod.c).
#
# A confined name space has /dis from an export, where a file has a
# device and qids of its own.  The loader knew a file it had already
# loaded by those alone, so every module of every tool call an agent
# made was parsed and compiled again, and again for the next program
# outside.  It now looks at the bytes too, by their hash.
#
# Shared: one large module held twice, loaded from a directory and then
# from an export of that directory mounted over it, takes the kernel's
# main pool once.
# Changed: a file of other bytes at the same name, in the export too,
# is the new module and not the one loaded before.
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "testing.m";
	testing: Testing;
	T: import testing;

ModSamefileTest: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

Command: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

# string(2) has the one, daytime(2) the other
Str: module
{
	tolower: fn(s: string): string;
};

Day: module
{
	now: fn(): int;
};

SRCFILE: con "/tests/mod_samefile_test.b";
BIG: con "/dis/limbo.dis";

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

# bytes in use in the kernel's main pool, from /dev/memory
mainused(t: ref T): int
{
	fd := sys->open("/dev/memory", Sys->OREAD);
	if(fd == nil)
		t.skip(sys->sprint("no /dev/memory: %r"));
	buf := array[2048] of byte;
	n := sys->read(fd, buf, len buf);
	if(n <= 0)
		t.fatal(sys->sprint("/dev/memory: %r"));
	(nil, lines) := sys->tokenize(string buf[0:n], "\n");
	for(; lines != nil; lines = tl lines) {
		(nf, f) := sys->tokenize(hd lines, " \t");
		if(nf < 2)
			continue;
		used := int hd f;
		for(; tl f != nil; f = tl f)
			;
		if(hd f == "main")
			return used;
	}
	t.fatal("no main pool in /dev/memory");
	return 0;
}

copy(t: ref T, from, dst: string)
{
	in := sys->open(from, Sys->OREAD);
	if(in == nil)
		t.skip(sys->sprint("no %s: %r", from));
	out := sys->create(dst, Sys->OWRITE|Sys->OTRUNC, 8r666);
	if(out == nil)
		t.fatal(sys->sprint("create %s: %r", dst));
	buf := array[8192] of byte;
	while((n := sys->read(in, buf, len buf)) > 0)
		if(sys->write(out, buf, n) != n)
			t.fatal(sys->sprint("write %s: %r", dst));
}

# in a name space of its own: the mount is not to be seen in what it serves
exporter(dir: string, fd: ref Sys->FD, forked: chan of int)
{
	sys->pctl(Sys->FORKNS, nil);
	forked <-= 1;
	sys->export(fd, dir, Sys->EXPWAIT);
}

# dir's files again, by 9P, over dir
overmount(t: ref T, dir: string)
{
	p := array[2] of ref Sys->FD;
	if(sys->pipe(p) < 0)
		t.fatal(sys->sprint("pipe: %r"));
	(ok, before) := sys->stat(dir + "/m.dis");
	spawn exporter(dir, p[0], forked := chan of int);
	<-forked;
	if(sys->mount(p[1], nil, dir, Sys->MREPL, nil) < 0)
		t.fatal(sys->sprint("mount: %r"));
	(ok2, after) := sys->stat(dir + "/m.dis");
	if(ok < 0 || ok2 < 0 || after.dtype != 'M')
		t.fatal(sys->sprint("%s/m.dis is not by the mount: %r", dir));
	t.log(sys->sprint("device %c, then %c", before.dtype, after.dtype));
}

scratch(t: ref T, name: string): string
{
	sys->pctl(Sys->FORKNS, nil);
	dir := sys->sprint("/tmp/modsame.%d.%s", sys->pctl(0, nil), name);
	if(sys->create(dir, Sys->OREAD, Sys->DMDIR|8r777) == nil)
		t.fatal(sys->sprint("create %s: %r", dir));
	return dir;
}

clean(dir: string)
{
	sys->unmount(nil, dir);
	sys->remove(dir + "/m.dis");
	sys->remove(dir);
}

testShared(t: ref T)
{
	dir := scratch(t, "shared");
	{
		copy(t, BIG, dir + "/m.dis");
		u0 := mainused(t);
		a := load Command dir + "/m.dis";
		if(a == nil)
			t.fatal(sys->sprint("load: %r"));
		once := mainused(t) - u0;
		t.log(sys->sprint("loaded once: %d bytes of the main pool", once));
		if(once < 200000)
			t.fatal(sys->sprint("the module took %d bytes: too few to tell by", once));
		overmount(t, dir);
		u1 := mainused(t);
		b := load Command dir + "/m.dis";
		if(b == nil)
			t.fatal(sys->sprint("load by the mount: %r"));
		again := mainused(t) - u1;
		t.log(sys->sprint("by the mount: %d bytes more", again));
		t.assert(again < once/4, sys->sprint("the same file by another way is the module loaded already (%d bytes more, %d the first time)", again, once));
		if(a == nil || b == nil)
			t.error("a module let go");
	} exception e {
	"*" =>
		clean(dir);
		raise e;
	}
	clean(dir);
}

testChanged(t: ref T)
{
	dir := scratch(t, "changed");
	{
		copy(t, "/dis/lib/string.dis", dir + "/m.dis");
		s := load Str dir + "/m.dis";
		if(s == nil)
			t.fatal(sys->sprint("load: %r"));
		overmount(t, dir);
		s2 := load Str dir + "/m.dis";
		if(s2 == nil)
			t.fatal(sys->sprint("load by the mount: %r"));
		t.assertseq(s2->tolower("ABC"), "abc", "the module by the mount runs");
		copy(t, "/dis/lib/daytime.dis", dir + "/m.dis");
		d := load Day dir + "/m.dis";
		t.assert(d != nil, sys->sprint("a file of other bytes is the new module: %r"));
		if(d != nil)
			t.assert(d->now() != 0, "and runs");
		t.assert((load Str dir + "/m.dis") == nil, "the old one is not given for it");
		t.assertseq(s->tolower("DEF"), "def", "one still held goes on");
	} exception e {
	"*" =>
		clean(dir);
		raise e;
	}
	clean(dir);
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
	for(a := args; a != nil; a = tl a)
		if(hd a == "-v")
			testing->verbose(1);

	run("Shared", testShared);
	run("Changed", testChanged);

	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
