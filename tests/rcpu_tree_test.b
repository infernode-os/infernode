implement RcpuTreeTest;

#
# The tree rcpu(1) serves to the far end, by its own code: "rcpu -t"
# serves it on standard input, here a pipe this test mounts, so the
# test is the far end (a 9front cpu server, or any program run there)
# and its system calls reach rcpu's export as that end's 9P messages
# would.
#
# The tree was host directories, /tmp/rcpu.<pid> and its mnt, made
# read-only.  The export serves as their owner, so the far end gave
# mnt its write permission back (Twstat), made files of any size and
# name under it on this machine's disk, and renamed the tree to any
# free name in /tmp, where it stayed after the session.  It is a memory
# file system of the session's own now:
#
#   - no /tmp/rcpu.* on this machine while the session runs or after it
#   - a wstat of mnt's mode and a create under it: whatever they are
#     answered, nothing of that name is on this machine's /tmp, and what
#     can be written is bounded
#   - a wstat renaming the root: no directory of that name in /tmp
#   - the files rcpu(1) names are there; fonts, a read-only export of
#     this machine's, refuses a create, an open for writing and a wstat
#   - the session over, rcpu's processes and the memory file system's
#     are gone
#
# 9front itself (tests/host/dp9ik_live_test.sh, NINEFRONT=1) is not run
# here.
#

include "sys.m";
	sys: Sys;
include "draw.m";
include "testing.m";
	testing: Testing;
	T: import testing;

RcpuTreeTest: module
{
	init:	fn(nil: ref Draw->Context, args: list of string);
};

Command: module
{
	init:	fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/rcpu_tree_test.b";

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

hasprefix(s, p: string): int
{
	return len s >= len p && s[0:len p] == p;
}

has(s, sub: string): int
{
	for(i := 0; i + len sub <= len s; i++)
		if(s[i:i+len sub] == sub)
			return 1;
	return 0;
}

# the names in a directory that begin with a prefix
named(dir, prefix: string): list of string
{
	l: list of string;
	fd := sys->open(dir, Sys->OREAD);
	if(fd == nil)
		return nil;
	for(;;){
		(n, d) := sys->dirread(fd);
		if(n <= 0)
			break;
		for(i := 0; i < n; i++)
			if(hasprefix(d[i].name, prefix))
				l = d[i].name :: l;
	}
	return l;
}

# Progs running a module of the name given
progs(mod: string): int
{
	n := 0;
	for(l := named("/prog", ""); l != nil; l = tl l){
		fd := sys->open("/prog/" + hd l + "/status", Sys->OREAD);
		if(fd == nil)
			continue;
		b := array[256] of byte;
		m := sys->read(fd, b, len b);
		if(m <= 0)
			continue;
		(nil, f) := sys->tokenize(string b[0:m], " \t\n");
		last := "";
		for(; f != nil; f = tl f)
			last = hd f;
		if(last == mod)
			n++;
	}
	return n;
}

rmall(d: string)
{
	for(l := named(d, ""); l != nil; l = tl l)
		rmall(d + "/" + hd l);
	w := sys->nulldir;
	w.mode = Sys->DMDIR|8r700;
	sys->wstat(d, w);
	sys->remove(d);
}

rcpu(fd: ref Sys->FD, c: chan of int)
{
	# its end of the pipe and no other: with the test's end too, the
	# pipe would never hang up
	c <-= sys->pctl(Sys->NEWPGRP|Sys->FORKNS|Sys->NEWFD, fd.fd :: 1 :: 2 :: nil);
	sys->dup(fd.fd, 0);
	fd = nil;
	m := load Command "/dis/rcpu.dis";
	if(m == nil)
		return;
	{
		m->init(nil, "rcpu" :: "-t" :: nil);
	} exception {
	"*" =>
		;
	}
}

exists(f: string): int
{
	return sys->stat(f).t0 >= 0;
}

testTree(t: ref T)
{
	if(named("/tmp", "rcpu.") != nil)
		t.skip("a /tmp/rcpu.* is here already (a session of this machine's, or one left)");
	nrcpu := progs("Rcpu");
	nmemfs := progs("MemFS");
	mnt := sys->sprint("/tmp/rcputree.%d.%d", sys->pctl(0, nil), sys->millisec());
	owned := sys->sprint("rcpu_owned.%d", sys->pctl(0, nil));
	if(sys->create(mnt, Sys->OREAD, Sys->DMDIR|8r700) == nil)
		t.fatal(sys->sprint("mkdir %s: %r", mnt));
	p := array[2] of ref Sys->FD;
	if(sys->pipe(p) < 0)
		t.fatal(sys->sprint("pipe: %r"));
	c := chan of int;
	spawn rcpu(p[0], c);
	grp := <-c;
	p[0] = nil;
	if(sys->mount(p[1], nil, mnt, Sys->MREPL|Sys->MCREATE, nil) < 0){
		sys->remove(mnt);
		t.fatal(sys->sprint("rcpu -t served nothing to mount: %r"));
	}
	p[1] = nil;

	# what rcpu(1) says is there
	for(l := list of {"/fd/10", "/fd/11", "/fd/12", "/dev/cons", "/mnt/cpunote/data", "/env/rstatus"}; l != nil; l = tl l)
		t.assert(exists(mnt + hd l), hd l + " is served");
	# the command's output and its status go where they did
	ofd := sys->open(mnt + "/fd/11", Sys->OWRITE);
	t.assert(ofd != nil && sys->fprint(ofd, "") >= 0, "fd/11 opens for writing");
	ofd = sys->open(mnt + "/env/rstatus", Sys->OWRITE);
	t.assert(ofd != nil && sys->fprint(ofd, "") >= 0, "env/rstatus opens for writing");
	ofd = nil;
	if(exists("/fonts")){
		t.assert(exists(mnt + "/fonts"), "fonts is served");
		t.assert(sys->create(mnt + "/fonts/evil", Sys->OWRITE, 8r644) == nil, "a create in fonts is refused");
		t.assert(!exists("/fonts/evil"), "and made nothing in /fonts");
		sys->remove("/fonts/evil");
		# a font that is there: read, and not opened to be written
		font := "";
		for(fl := named("/fonts", ""); fl != nil && font == ""; fl = tl fl)
			for(ff := named("/fonts/" + hd fl, ""); ff != nil && font == ""; ff = tl ff)
				if(len hd ff > 5 && (hd ff)[len hd ff - 5:] == ".font")
					font = "/fonts/" + hd fl + "/" + hd ff;
		t.assert(font != "", "/fonts holds a font to try");
		if(font != ""){
			t.assert(sys->open(mnt + font, Sys->OREAD) != nil, font + " is read");
			wfd := sys->open(mnt + font, Sys->OWRITE);
			werr := sys->sprint("%r");
			t.assert(wfd == nil, "it does not open for writing");
			t.assert(has(werr, "read only"), "the export it comes from is read-only: " + werr);
			t.assert(sys->open(mnt + font, Sys->ORDWR) == nil, "nor for reading and writing");
			t.asserteq(sys->wstat(mnt + font, sys->nulldir), -1, "and a wstat of it is refused");
		}
	}

	# the tree is not this machine's /tmp
	t.assert(named("/tmp", "rcpu.") == nil, "no /tmp/rcpu.* while the session runs");

	# mnt given its write permission back, and a file made under it
	w := sys->nulldir;
	w.mode = Sys->DMDIR|8r700;
	rw := sys->wstat(mnt + "/mnt", w);
	fd := sys->create(mnt + "/mnt/evil", Sys->OWRITE, 8r644);
	t.log(sys->sprint("wstat mnt: %d; create mnt/evil: %d", rw, fd != nil));
	total := 0;
	if(fd != nil){
		b := array[8192] of { * => byte 'x' };
		for(i := 0; i < 128; i++){	# a megabyte, if it is taken
			n := sys->write(fd, b, len b);
			if(n <= 0)
				break;
			total += n;
		}
		t.log(sys->sprint("%d bytes taken", total));
		t.assert(total <= 64*1024, sys->sprint("what the far end can store is bounded (%d bytes were taken)", total));
	}
	fd = nil;
	onhost := 0;
	for(l = named("/tmp", "rcpu."); l != nil; l = tl l)
		if(exists("/tmp/" + hd l + "/mnt/evil"))
			onhost = 1;
	t.assert(!onhost && !exists("/tmp/mnt/evil"), "the file made under mnt is not on this machine's /tmp");

	# the root renamed
	w = sys->nulldir;
	w.name = owned;
	rr := sys->wstat(mnt, w);
	t.log(sys->sprint("rename root to %s: %d", owned, rr));
	t.assert(!exists("/tmp/" + owned), "a wstat of the root's name made no /tmp/" + owned);
	# and the tree is still served
	t.assert(exists(mnt + "/fd/10"), "the tree is served after it");

	# the session over
	sys->unmount(nil, mnt);
	sys->sleep(1500);
	t.assert(named("/tmp", "rcpu.") == nil, "no /tmp/rcpu.* after the session");
	t.assert(!exists("/tmp/" + owned), "and no /tmp/" + owned);
	t.asserteq(progs("Rcpu"), nrcpu, "rcpu's processes are gone");
	t.asserteq(progs("MemFS"), nmemfs, "and the memory file system's");

	kfd := sys->open("#p/" + string grp + "/ctl", Sys->OWRITE);
	if(kfd != nil)
		sys->fprint(kfd, "killgrp");
	sys->remove(mnt);
	# what the code before left, so that the next run starts clean
	rmall("/tmp/" + owned);
	for(l = named("/tmp", "rcpu."); l != nil; l = tl l)
		rmall("/tmp/" + hd l);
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
	sys->pctl(Sys->FORKNS, nil);

	run("Tree", testTree);

	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
