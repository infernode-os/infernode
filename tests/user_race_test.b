implement UserRaceTest;

#
# Can one process read another's user name while that process replaces it?
#
# A process's user name (its Osenv's) is replaced by the process
# itself: a write to /dev/user, Keyring's auth.  The old string was
# freed there and then, by a thread that does not hold the VM, while
# devprog, holding it, was reading that process's name for another: the
# owner of its /prog files (a stat, a directory read), the name in its
# status, the comparison that decides who may open its ctl or wstat it.
# A use after free in a permission check; since every confined tool
# call writes none to /dev/user, no longer a once-a-login event.
#
# The failure is a read of freed memory, which tools/sanemu's emulator
# reports within the first second (heap-use-after-free in proggen,
# freed by kstrdup from setid) and whose suite runs this; on the plain
# emulator the test is that every name read is the name, and that the
# run finishes: a changer writes its own name to /dev/user as fast
# as it can (the host owner may, and stays the host owner) while others
# read its /prog files the whole time, one of them as another user.
#
#   emu -c0 -r . /dis/tests/user_race_test.dis
#   emu -c1 -r . /dis/tests/user_race_test.dis
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "testing.m";
	testing: Testing;
	T: import testing;

UserRaceTest: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/user_race_test.b";

# How long the changer keeps writing.
Runms: con 3000;

# Readers of the changer's /prog files that are the host owner's.
Nreaders: con 3;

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

readfile(f: string): string
{
	fd := sys->open(f, Sys->OREAD);
	if(fd == nil)
		return nil;
	buf := array[256] of byte;
	n := sys->read(fd, buf, len buf);
	if(n <= 0)
		return nil;
	return string buf[0:n];
}

# Write its own name to /dev/user until told to stop, then say how
# many times it did.
changer(name: string, pidc: chan of int, stop: chan of int, done: chan of int)
{
	pidc <-= sys->pctl(0, nil);
	b := array of byte name;
	n := 0;
	for(;;) {
		alt {
		<-stop =>
			done <-= n;
			return;
		* =>
			;
		}
		fd := sys->open("/dev/user", Sys->OWRITE);
		if(fd == nil || sys->write(fd, b, len b) != len b) {
			done <-= -1;
			<-stop;
			return;
		}
		n++;
	}
}

# Read the changer's name where devprog gives it, until told to stop:
# "" or the first thing read that was not the name.
reader(pid: int, name: string, stop: chan of int, done: chan of string)
{
	dir := sys->sprint("/prog/%d", pid);
	bad := "";
	for(;;) {
		alt {
		<-stop =>
			done <-= bad;
			return;
		* =>
			;
		}
		(ok, d) := sys->stat(dir + "/ctl");
		if(ok >= 0 && d.uid != name && bad == "")
			bad = "ctl's owner: " + d.uid;
		(ok, d) = sys->stat(dir);
		if(ok >= 0 && d.uid != name && bad == "")
			bad = "the directory's owner: " + d.uid;
		(nf, f) := sys->tokenize(readfile(dir + "/status"), " ");
		if(nf >= 3 && hd tl tl f != name && bad == "")
			bad = "status's user: " + hd tl tl f;
	}
}

# The same as another user, whose opens and wstats of the changer's
# files are decided by comparing the two names: "" or what was allowed.
stranger(pid: int, stop: chan of int, done: chan of string)
{
	fd := sys->open("/dev/user", Sys->OWRITE);
	if(fd == nil || sys->fprint(fd, "alice") < 0) {
		done <-= sys->sprint("could not become alice: %r");
		<-stop;
		return;
	}
	fd = nil;
	ctl := sys->sprint("/prog/%d/ctl", pid);
	d := sys->nulldir;
	d.mode = 8r600;
	bad := "";
	for(;;) {
		alt {
		<-stop =>
			done <-= bad;
			return;
		* =>
			;
		}
		if(sys->open(ctl, Sys->OWRITE) != nil && bad == "")
			bad = "alice opened the changer's ctl";
		if(sys->wstat(ctl, d) >= 0 && bad == "")
			bad = "alice's wstat of the changer's ctl was taken";
	}
}

testUserWhileRead(t: ref T)
{
	name := readfile("/dev/user");
	if(name == nil)
		t.skip(sys->sprint("cannot read /dev/user: %r"));
	if(readfile("/dev/hostowner") != name)
		t.skip("not the host owner: /dev/user is written once");

	pidc := chan of int;
	cstop := chan of int;
	cdone := chan of int;
	spawn changer(name, pidc, cstop, cdone);
	pid := <-pidc;

	rstop := chan of int;
	rdone := chan of string;
	for(i := 0; i < Nreaders; i++)
		spawn reader(pid, name, rstop, rdone);
	spawn stranger(pid, rstop, rdone);

	sys->sleep(Runms);
	for(i = 0; i < Nreaders+1; i++)
		rstop <-= 1;
	for(i = 0; i < Nreaders+1; i++)
		t.assertseq(<-rdone, "", "a reader had the changer's name, and no more than its permissions, every time");
	cstop <-= 1;
	n := <-cdone;
	if(n < 0)
		cstop <-= 1;
	t.assert(n > 0, sys->sprint("the changer wrote its name (%d times)", n));
	t.log(sys->sprint("%d writes of /dev/user", n));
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

	run("UserWhileRead", testUserWhileRead);

	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
