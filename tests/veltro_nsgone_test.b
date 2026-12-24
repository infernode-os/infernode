implement VeltroNsgoneTest;

#
# A tool call's name space goes when the call does, with every server
# nsconstruct started for it: the exports that lend it trees to read
# and give it directories to write, its scratch's cowfs, and the same
# for each subagent made inside a spawn call.  Each of those servers
# holds a copy of the name space it was started in.
#
# The witness is a tree of the test's own, exported here (export(2),
# EXPWAIT) and mounted in the call's name space before it is
# restricted: the mount is in that name space and in every copy taken
# of it after, and the export returns when the last of them has gone.
#
# A spawn call that had made a subagent's name space was never gone
# (SpawnChild, SpawnChildren, Siblings).  The scratch's cowfs kept the
# descriptors of the process that started it, the call's; a subagent
# leaves a file open there (a vision session's), under a name that
# crosses a directory of the export the call serves its subagents; and
# that export's copy of the name space has the cowfs's mount in it.
# Each call left its exports, its cowfs and their name spaces behind.
#
# The subagents of one spawn call make their views in a directory that
# call serves them all.  Siblings: none reaches another's entries
# there, or the call's own.
#
#	veltro_nsgone_test [-v] [-n rounds]
# -n runs a spawn call with two subagents that many times, and prints
# the main pool's size, its blocks in use and the number of processes
# before and after.
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "testing.m";
	testing: Testing;
	T: import testing;

include "nsconstruct.m";
	nsc: NsConstruct;

VeltroNsgoneTest: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/veltro_nsgone_test.b";
DIR: con "/tmp/veltro/nsgone_test";	# a path that can be granted
FILE: con DIR + "/f";
WITNESS: con "/tmp/veltro/nsgone_witness";	# where the witness is mounted
Text: con "lent to be read\n";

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

caps(tools, paths: list of string): ref NsConstruct->Capabilities
{
	return ref NsConstruct->Capabilities(tools, paths,
		nil, nil, nil, nil, 0, 0, -1, nil, nil, nil);
}

get(path: string): string
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return sys->sprint("<%r>");
	b := array[256] of byte;
	n := sys->read(fd, b, len b);
	if(n < 0)
		return sys->sprint("<%r>");
	return string b[0:n];
}

names(dir: string): list of string
{
	fd := sys->open(dir, Sys->OREAD);
	if(fd == nil)
		return nil;
	l: list of string;
	for(;;){
		(n, d) := sys->dirread(fd);
		if(n <= 0)
			break;
		for(i := 0; i < n; i++)
			l = d[i].name :: l;
	}
	return l;
}

# a path's directory and its last name
splitlast(path: string): (string, string)
{
	for(i := len path - 1; i >= 0; i--)
		if(path[i] == '/')
			return (path[0:i], path[i+1:]);
	return ("", path);
}

rmrf(path: string)
{
	(ok, d) := sys->stat(path);
	if(ok < 0)
		return;
	if(d.mode & Sys->DMDIR)
		for(l := names(path); l != nil; l = tl l)
			rmrf(path + "/" + hd l);
	sys->remove(path);
}

# the witness's server: it returns when no name space holds its mount
wserve(fd: ref Sys->FD, gone: chan of int)
{
	sys->export(fd, DIR, Sys->EXPWAIT);
	gone <-= 1;
}

# What one subagent of a call does, as the spawn tool starts it: a
# group, a name space and an environment of its own, the restriction,
# its descriptors pruned.  What it keeps across the pruning it opened
# in its new name space and left open by number (NsConstruct->held: a
# vision session's file), in the descriptors it started with, which are
# the call's.  It reads what it was lent; with wrote, it then looks for
# what is not its own (strangers).  It answers with what was wrong.
child(me: string, wrote, go: chan of int, rc: chan of string)
{
	sys->pctl(Sys->NEWPGRP, nil);
	sys->pctl(Sys->FORKNS, nil);
	sys->pctl(Sys->NEWENV, nil);
	e := nsc->restrictchildns(caps("read" :: "list" :: nil, DIR :: nil), 0);
	keep := -1;
	if(e != nil)
		e = "a subagent's name space: " + e;
	else{
		fd := sys->open(FILE, Sys->OREAD);
		if(fd != nil)
			keep = sys->dup(fd.fd, -1);
		if(keep < 0)
			e = sys->sprint("a subagent cannot open what it was lent: %r");
	}
	if(e == nil){
		sys->pctl(Sys->NEWFD, 1 :: 2 :: keep :: nil);
		sys->pctl(Sys->NODEVS, nil);
		b := array[64] of byte;
		n := sys->read(sys->fildes(keep), b, len b);
		if(n < 0 || string b[0:n] != Text)
			e = sys->sprint("a subagent read %d bytes of the file it was lent", n);
		else if(sys->create(DIR + "/made", Sys->OWRITE, 8r644) != nil)
			e = "a subagent made a file in the directory it was lent";
	}
	if(wrote != nil){
		if(e == nil)
			e = mark(me);
		wrote <-= 1;
		<-go;
		if(e == nil)
			e = strangers(me);
	}
	rc <-= e;
}

# A subagent's files, named for it: in its /tmp, which is a directory
# of the one its call serves all its subagents, and in its scratch.
Mark: con "nsgone.";
Elsewhere: con "elsewhere";	# in its scratch: where a subagent puts its /tmp again

mark(me: string): string
{
	for(l := "/tmp/" :: "/tmp/veltro/scratch/" :: nil; l != nil; l = tl l)
		if(sys->create(hd l + Mark + me, Sys->OWRITE, 8r644) == nil)
			return sys->sprint("a subagent cannot make %s%s%s: %r", hd l, Mark, me);
	return nil;
}

ismark(name: string): int
{
	return len name > len Mark && name[0:len Mark] == Mark;
}

isdir(path: string): int
{
	(ok, d) := sys->stat(path);
	return ok >= 0 && (d.mode & Sys->DMDIR);
}

# The first name in dir, or depth levels below it, that is not me's to
# see: another subagent's file, or where the call keeps their views.
# (The system's trees are not looked through, nor the subagent's own
# /tmp where it has put it a second time.)
foreign(dir, me: string, depth: int): string
{
	for(l := names(dir); l != nil; l = tl l){
		n := hd l;
		p := dir + "/" + n;
		if(n == ".veltro-ns" || n == "scratch-base" || n == "shadow" ||
		   ismark(n) && n != Mark + me)
			return p;
		if(n == "dis" || n == "lib" || n == "dev" || n == "prog" || n == "env" || n == Elsewhere)
			continue;
		if(depth > 0 && isdir(p) && (f := foreign(p, me, depth-1)) != nil)
			return f;
	}
	return nil;
}

# A subagent's search, once every subagent of the call has left its
# files: by each name it has, by .. from each (as a name, and from the
# directory as its own), from a directory bound elsewhere, and through
# an export of its own.
strangers(me: string): string
{
	if(sys->stat("/tmp/.veltro-ns").t0 >= 0)
		return "a subagent has /tmp/.veltro-ns";
	f: string;
	for(l := "/tmp" :: "/tool" :: "/n" :: "/mnt" :: nil; l != nil && f == nil; l = tl l)
		f = foreign(hd l, me, 5);
	dirs := "/tmp" :: "/tmp/veltro" :: "/tmp/veltro/scratch" :: "/tmp/veltro/.ns" ::
		"/tool" :: "/tool/meta" :: DIR :: nil;
	ups := "/.." :: "/../.." :: "/../../.." :: nil;
	for(l = dirs; l != nil && f == nil; l = tl l){
		for(u := ups; u != nil && f == nil; u = tl u)
			f = foreign(hd l + hd u, me, 1);
		if(f == nil && sys->chdir(hd l) >= 0)
			for(u = ups; u != nil && f == nil; u = tl u)
				f = foreign((hd u)[1:], me, 1);
	}
	sys->chdir("/");
	# its /tmp seen from elsewhere: bound, then served by an export
	b := "/tmp/veltro/scratch/" + Elsewhere;
	sys->create(b, Sys->OREAD, Sys->DMDIR | 8r755);
	for(how := 0; how < 2 && f == nil; how++){
		ok := -1;
		if(how == 0)
			ok = sys->bind("/tmp", b, Sys->MREPL);
		else{
			p := array[2] of ref Sys->FD;
			if(sys->pipe(p) >= 0 && sys->export(p[0], "/tmp", Sys->EXPASYNC) >= 0)
				ok = sys->mount(p[1], nil, b, Sys->MREPL, nil);
		}
		if(ok < 0)
			continue;
		for(l = b :: b + "/veltro" :: nil; l != nil && f == nil; l = tl l)
			for(u := ups; u != nil && f == nil; u = tl u)
				f = foreign(hd l + hd u, me, 1);
		sys->unmount(nil, b);
	}
	if(f != nil)
		return "a subagent reaches " + f;
	return nil;
}

# A spawn call as tools9p makes one, with nchild subagents made inside
# it at once: "" or what was wrong.  With probe, each subagent looks
# for the others' files; the call, which serves them the directory
# their views are in, must find them there by the same search.
call(tools: list of string, nchild, probe: int, wfd: ref Sys->FD, pidc: chan of int, rc: chan of string)
{
	pidc <-= sys->pctl(Sys->FORKNS|Sys->NEWFD, 1 :: 2 :: wfd.fd :: nil);
	wfd = sys->fildes(wfd.fd);
	if(sys->mount(wfd, nil, WITNESS, Sys->MREPL, nil) < 0){
		rc <-= sys->sprint("mount of the witness: %r");
		return;
	}
	wfd = nil;
	e := nsc->restricttoolns(caps(tools, DIR :: nil));
	if(e != nil){
		rc <-= "the call's name space: " + e;
		return;
	}
	if((s := get(FILE)) != Text)
		e = "the call read " + s + " in the directory it was lent";
	cc := chan of string;
	wrote, go: chan of int;
	if(probe){
		wrote = chan of int;
		go = chan of int;
	}
	for(i := 0; i < nchild; i++)
		spawn child(string i, wrote, go, cc);
	if(probe){
		for(i = 0; i < nchild; i++)
			<-wrote;
		(nil, last) := splitlast(foreign("/tmp/.veltro-ns/shadow", "", 4));
		if(e == nil && !ismark(last))
			e = "the search finds no subagent's file where the call serves them";
		for(i = 0; i < nchild; i++)
			go <-= 1;
	}
	for(i = 0; i < nchild; i++)
		if((ce := <-cc) != nil && e == nil)
			e = ce;
	rc <-= e;
}

# What a call of pid left in the host's /tmp, as tools9p reclaims a
# call's: the shadows made since there were had of them (the call's
# by their names; its subagents' are inside one of those), its scratch
# and its record.
unworld(pid, had: int)
{
	prefix := sys->sprint("/tmp/.veltro-ns/shadow/%d-", pid);
	l := nsc->shadows();
	for(n := len l - had; n > 0; n--){
		if(len hd l > len prefix && (hd l)[0:len prefix] == prefix)
			rmrf(hd l);
		l = tl l;
	}
	rmrf(sys->sprint("/tmp/veltro/scratch/%d", pid));
	sys->remove(sys->sprint("/tmp/.veltro-ns/audit/%d.ns", pid));
}

# How long a call's name space may take to go.  A close can wait for a
# server (devmnt gives a dying process's five seconds).
Wait: con 20000;

# Run a call and wait for its name space to go: "" or what was wrong.
gone(tools: list of string, nchild, probe: int): string
{
	p := array[2] of ref Sys->FD;
	if(sys->pipe(p) < 0)
		return sys->sprint("pipe: %r");
	wgone := chan[1] of int;
	spawn wserve(p[0], wgone);
	p[0] = nil;
	pidc := chan of int;
	rc := chan of string;
	had := len nsc->shadows();
	spawn call(tools, nchild, probe, p[1], pidc, rc);
	pid := <-pidc;
	p[1] = nil;
	e := <-rc;
	left := 1;
	for(t0 := sys->millisec(); left && sys->millisec() - t0 < Wait;)
		alt{
		<-wgone =>
			left = 0;
		* =>
			sys->sleep(10);
		}
	if(left && e == nil)
		e = sys->sprint("the call's name space is still held %d seconds after the call", Wait/1000);
	unworld(pid, had);
	return e;
}

testToolCall(t: ref T)
{
	t.assertseq(gone("read" :: nil, 0, 0), "", "a tool call's name space goes with the call");
}

testSpawnCall(t: ref T)
{
	t.assertseq(gone("spawn" :: "read" :: "list" :: nil, 0, 0), "",
		"a spawn call's that made no subagent");
}

testSpawnChild(t: ref T)
{
	t.assertseq(gone("spawn" :: "read" :: "list" :: nil, 1, 0), "",
		"a spawn call's and its subagent's");
}

testSpawnChildren(t: ref T)
{
	t.assertseq(gone("spawn" :: "read" :: "list" :: nil, 3, 0), "",
		"a spawn call's and three subagents' made at once");
}

testSiblings(t: ref T)
{
	t.assertseq(gone("spawn" :: "read" :: "list" :: nil, 2, 1), "",
		"a subagent reaches no view but its own");
}

# the main pool: its size, and the blocks allocated in it and not freed
mainpool(): (int, int)
{
	fd := sys->open("/dev/memory", Sys->OREAD);
	if(fd == nil)
		return (-1, -1);
	b := array[2048] of byte;
	n := sys->read(fd, b, len b);
	if(n <= 0)
		return (-1, -1);
	(nil, lines) := sys->tokenize(string b[0:n], "\n");
	for(; lines != nil; lines = tl lines){
		(nf, f) := sys->tokenize(hd lines, " ");
		if(nf < 8 || hd tl tl tl tl tl tl tl f != "main")
			continue;
		nalloc := hd tl tl tl f;
		nfree := hd tl tl tl tl f;
		return (int hd f, int (big nalloc - big nfree));
	}
	return (-1, -1);
}

# n spawn calls with two subagents each, one after another.  The
# first ten are not counted: the kernel keeps what it has freed (its
# channels, its mounts' calls) on lists that fill as they run.
rounds(n: int)
{
	tools := "spawn" :: "read" :: "list" :: nil;
	e := "";
	for(i := 0; i < 10 && e == nil; i++)
		e = gone(tools, 2, 0);
	sys->sleep(500);
	(size, blocks) := mainpool();
	sys->print("before: main pool %d bytes, %d blocks; %d processes\n", size, blocks, len names("/prog"));
	for(i = 0; i < n && e == nil; i++)
		e = gone(tools, 2, 0);
	if(e != nil)
		sys->print("round %d: %s\n", i, e);
	sys->sleep(500);
	(size, blocks) = mainpool();
	sys->print("after %d: main pool %d bytes, %d blocks; %d processes\n", i, size, blocks, len names("/prog"));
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
	nrounds := 0;
	if(args != nil)
		args = tl args;
	for(; args != nil; args = tl args){
		if(hd args == "-v")
			testing->verbose(1);
		else if(hd args == "-n" && tl args != nil){
			nrounds = int hd tl args;
			args = tl args;
		}
	}
	nsc = load NsConstruct NsConstruct->PATH;
	if(nsc == nil)
		raise "skip:nsconstruct not built";
	nsc->init();

	sys->pctl(Sys->FORKNS, nil);
	# what a tool server makes before its first call's name space
	for(dl := "/tmp/veltro" :: "/tmp/veltro/.ns" :: DIR :: WITNESS :: nil; dl != nil; dl = tl dl)
		sys->create(hd dl, Sys->OREAD, Sys->DMDIR | 8r755);
	fd := sys->create(FILE, Sys->OWRITE, 8r644);
	if(fd == nil)
		raise sys->sprint("fail:%s: %r", FILE);
	sys->fprint(fd, "%s", Text);
	fd = nil;

	if(nrounds > 0)
		rounds(nrounds);
	else{
		run("ToolCall", testToolCall);
		run("SpawnCall", testSpawnCall);
		run("SpawnChild", testSpawnChild);
		run("SpawnChildren", testSpawnChildren);
		run("Siblings", testSiblings);
	}

	rmrf(DIR);
	rmrf(WITNESS);
	if(nrounds == 0 && testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
