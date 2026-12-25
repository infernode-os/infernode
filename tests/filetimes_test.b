implement FiletimesTest;

#
# A file's times set by wstat and fwstat are the times it then has:
# through the descriptor it was made by, still open; after a write
# through that descriptor, and once it is closed; with the file open
# elsewhere; one that may only be read; a directory; and one time set
# leaves the other as it was.
#
# On Windows (emu/Nt/devfs.c, fssettime) the file was opened to set its
# times with no sharing, which an open file refuses, a read-only one and
# a directory too, and the refusal was not said: wstat succeeded and the
# time was today's (touch -t of a new file, always). The time that was
# not asked for was set as well, to the last second of 1969.
#

include "sys.m";
	sys: Sys;
include "draw.m";
include "testing.m";
	testing: Testing;
	T: import testing;

FiletimesTest: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/filetimes_test.b";
When: con 1000000000;
Before: con 900000000;

passed := 0;
failed := 0;
skipped := 0;
dir := "";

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

times(atime, mtime: int): Sys->Dir
{
	d := sys->nulldir;
	d.atime = atime;
	d.mtime = mtime;
	return d;
}

mtime(t: ref T, f: string): int
{
	(ok, d) := sys->stat(f);
	if(ok < 0)
		t.fatal(sys->sprint("stat %s: %r", f));
	return d.mtime;
}

make(t: ref T, f: string, mode: int): ref Sys->FD
{
	fd := sys->create(f, Sys->ORDWR, mode);
	if(fd == nil)
		t.fatal(sys->sprint("create %s: %r", f));
	return fd;
}

testNewOpen(t: ref T)
{
	f := dir + "/new";
	fd := make(t, f, 8r666);
	t.asserteq(sys->fwstat(fd, times(~0, When)), 0, sys->sprint("fwstat of a file just made: %r"));
	t.asserteq(mtime(t, f), When, "its time, still open");
	fd = nil;
	t.asserteq(mtime(t, f), When, "its time, closed");
}

testWritten(t: ref T)
{
	f := dir + "/written";
	fd := make(t, f, 8r666);
	b := array of byte "what tar writes before it sets the time";
	t.asserteq(sys->write(fd, b, len b), len b, "write");
	t.asserteq(sys->fwstat(fd, times(~0, When)), 0, sys->sprint("fwstat after a write: %r"));
	fd = nil;
	t.asserteq(mtime(t, f), When, "its time once closed");
}

testOpenElsewhere(t: ref T)
{
	f := dir + "/elsewhere";
	make(t, f, 8r666);
	rfd := sys->open(f, Sys->OREAD);
	wfd := sys->open(f, Sys->OWRITE);
	if(rfd == nil || wfd == nil)
		t.fatal(sys->sprint("open: %r"));
	t.asserteq(sys->wstat(f, times(~0, When)), 0, sys->sprint("wstat with the file open twice: %r"));
	t.asserteq(mtime(t, f), When, "its time");
}

testReadOnly(t: ref T)
{
	f := dir + "/readonly";
	make(t, f, 8r444);
	t.asserteq(sys->wstat(f, times(~0, When)), 0, sys->sprint("wstat of a file of mode 0444: %r"));
	t.asserteq(mtime(t, f), When, "its time");
}

testDirectory(t: ref T)
{
	f := dir + "/directory";
	fd := sys->create(f, Sys->OREAD, Sys->DMDIR|8r777);
	if(fd == nil)
		t.fatal(sys->sprint("create: %r"));
	fd = nil;
	t.asserteq(sys->wstat(f, times(~0, When)), 0, sys->sprint("wstat of a directory: %r"));
	t.asserteq(mtime(t, f), When, "its time");
}

testOther(t: ref T)
{
	f := dir + "/other";
	make(t, f, 8r666);
	if(sys->wstat(f, times(Before, Before)) < 0)
		t.fatal(sys->sprint("wstat of both: %r"));
	(nil, d) := sys->stat(f);
	if(d.atime != Before)
		t.skip("no access times kept here");
	t.asserteq(sys->wstat(f, times(~0, When)), 0, "wstat of mtime alone");
	(nil, d) = sys->stat(f);
	t.asserteq(d.mtime, When, "mtime set");
	t.asserteq(d.atime, Before, "atime as it was");
	t.asserteq(sys->wstat(f, times(When, ~0)), 0, "wstat of atime alone");
	(nil, d) = sys->stat(f);
	t.asserteq(d.atime, When, "atime set");
	t.asserteq(d.mtime, When, "mtime as it was");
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

	dir = sys->sprint("/tmp/filetimes.%d.%d", sys->pctl(0, nil), sys->millisec());
	if(sys->create(dir, Sys->OREAD, Sys->DMDIR|8r777) == nil){
		sys->fprint(sys->fildes(2), "filetimes_test: %s: %r\n", dir);
		raise "fail:no directory";
	}
	run("NewOpen", testNewOpen);
	run("Written", testWritten);
	run("OpenElsewhere", testOpenElsewhere);
	run("ReadOnly", testReadOnly);
	run("Directory", testDirectory);
	run("Other", testOther);
	for(l := "new" :: "written" :: "elsewhere" :: "readonly" :: "directory" :: "other" :: nil; l != nil; l = tl l)
		sys->remove(dir + "/" + hd l);
	sys->remove(dir);

	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
