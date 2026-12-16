implement GcFdcloseTest;

#
# gc_fdclose_test - the collector is not stopped by a file it closes.
#
# An FD in a cycle is garbage only the collector frees, and freeing it
# closes its file.  A close of a file on a 9P server waits for the
# server's answer to its clunk; the collector's sweep closed the file
# as it freed the FD, holding the collector's lock, so a server that
# never answered stopped the sweep where it was, for good, and with it
# all collection: nothing in a cycle was freed in that emulator again.
# Two programs that serve each other files and are dropped together do
# it to each other (a web page's script engine and the file servers it
# started, killed with it: the FD on a server whose own end of the pipe
# is garbage not yet swept), and Charon given random use for a minute
# and a half filled a 1 GB heap so.
#
# Here a server answers everything but a clunk.  A file on it, open, is
# left in a cycle and dropped; then a thousand cycles of this module's
# own are dropped, and must be freed as gc_cycle_test's are.  A file
# dropped by a program, not by the collector, is closed before the
# program goes on, as it always was: the server sees its clunk at once.
# That close keeps the collector out while it waits (the program is part
# way through an instruction), so on a server that never answers it
# stopped collection for good as well, and the program with it: now the
# clunk is given up after five seconds, and the program goes on.
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "styx.m";
	styx: Styx;
	Tmsg, Rmsg: import styx;

include "testing.m";
	testing: Testing;
	T: import testing;

GcFdcloseTest: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/gc_fdclose_test.b";
Ncycles: con 1000;
Waitms: con 120*1000;

passed := 0;
failed := 0;
skipped := 0;

C: adt {
	me:	ref C;
	n:	int;
};

# an open file that only the collector will close
F: adt {
	me:	ref F;
	fd:	ref Sys->FD;
};

run(name: string, testfn: ref fn(t: ref T))
{
	t := testing->newTsrc(name, SRCFILE);
	{
		testfn(t);
	} exception e {
	"fail:fatal" =>
		;
	"fail:skip" =>
		;
	"*" =>
		t.error("exception: " + e);
	}

	if(testing->done(t))
		passed++;
	else if(t.skipped)
		skipped++;
	else
		failed++;
}

ROOT: con 0;
FILE: con 1;

# Answers a version, an attach, a walk, an open and a stat; a clunk of
# the file only when answer is set, and tells clunked of each it gets.
serve(fd: ref Sys->FD, pidc: chan of int, answer: int, clunked: chan of int)
{
	sys->pctl(Sys->FORKNS, nil);
	pidc <-= sys->pctl(0, nil);
	rootqid := Sys->Qid(big ROOT, 0, Sys->QTDIR);
	fileqid := Sys->Qid(big FILE, 0, Sys->QTFILE);
	files: list of int;
	for(;;){
		m := Tmsg.read(fd, 8192);
		if(m == nil)
			return;
		r: ref Rmsg;
		pick x := m {
		Version =>
			r = ref Rmsg.Version(x.tag, x.msize, "9P2000");
		Attach =>
			r = ref Rmsg.Attach(x.tag, rootqid);
		Walk =>
			if(len x.names == 0)
				r = ref Rmsg.Walk(x.tag, nil);
			else if(len x.names == 1 && x.names[0] == "f"){
				files = x.newfid :: files;
				r = ref Rmsg.Walk(x.tag, array[] of {fileqid});
			}else
				r = ref Rmsg.Error(x.tag, "file does not exist");
		Open =>
			r = ref Rmsg.Open(x.tag, fileqid, 0);
		Stat =>
			d := sys->zerodir;
			d.name = "f";
			d.uid = d.gid = d.muid = "none";
			d.qid = fileqid;
			d.mode = 8r666;
			r = ref Rmsg.Stat(x.tag, d);
		Clunk =>
			isfile := 0;
			for(l := files; l != nil; l = tl l)
				if(hd l == x.fid)
					isfile = 1;
			if(isfile){
				alt {
				clunked <-= 1 =>
					;
				* =>
					;
				}
				if(!answer)
					continue;	# never
			}
			r = ref Rmsg.Clunk(x.tag);
		Flush =>
			r = ref Rmsg.Flush(x.tag);
		* =>
			r = ref Rmsg.Error(m.tag, "not here");
		}
		b := r.pack();
		if(sys->write(fd, b, len b) != len b)
			return;
	}
}

# a server mounted at mnt in this name space; its pid
mount(t: ref T, mnt: string, answer: int, clunked: chan of int): int
{
	p := array[2] of ref Sys->FD;
	if(sys->pipe(p) < 0)
		t.fatal(sys->sprint("pipe: %r"));
	pidc := chan of int;
	spawn serve(p[0], pidc, answer, clunked);
	pid := <-pidc;
	p[0] = nil;
	sys->create(mnt, Sys->OREAD, Sys->DMDIR|8r777);
	if(sys->mount(p[1], nil, mnt, Sys->MREPL, nil) < 0)
		t.fatal(sys->sprint("mount on %s: %r", mnt));
	return pid;
}

kill(pid: int)
{
	fd := sys->open(sys->sprint("/prog/%d/ctl", pid), Sys->OWRITE);
	if(fd != nil)
		sys->fprint(fd, "kill");
}

# this module's C's alive, from /dev/heaptypes (as gc_cycle_test counts)
mine(): int
{
	fd := sys->open("/dev/heaptypes", Sys->OREAD);
	if(fd == nil)
		return -1;
	text := "";
	b := array[8192] of byte;
	n: int;
	while((n = sys->read(fd, b, len b)) > 0)
		text += string b[0:n];
	if(n < 0)
		return -1;
	count := 0;
	(nil, l) := sys->tokenize(text, "\n");
	for(; l != nil; l = tl l){
		(nt, f) := sys->tokenize(hd l, " ");
		if(nt < 6)
			continue;
		a := array[6] of string;
		for(i := 0; i < 6; i++){
			a[i] = hd f;
			f = tl f;
		}
		if(a[2] == "obj" && a[4] == "type" && suffix(a[3], "/gc_fdclose_test.dis"))
			count += int a[0];
	}
	return count;
}

suffix(s, suf: string): int
{
	return len s >= len suf && s[len s - len suf:] == suf;
}

makecycles(n: int)
{
	for(i := 0; i < n; i++){
		c := ref C(nil, i);
		c.me = c;
	}
}

# several, so that some lie either side of whatever else is swept
dropfiles(t: ref T, mnt: string, n: int)
{
	for(i := 0; i < n; i++){
		fd := sys->open(mnt + "/f", Sys->OREAD);
		if(fd == nil)
			t.fatal(sys->sprint("open %s/f: %r", mnt));
		f := ref F(nil, fd);
		f.me = f;
	}
}

testSweptFileDoesNotStopCollector(t: ref T)
{
	sys->pctl(Sys->FORKNS, nil);
	clunked := chan[64] of int;
	pid := mount(t, "/tmp/gcfdclose1", 0, clunked);
	before := mine();
	if(before < 0)
		t.fatal(sys->sprint("cannot read /dev/heaptypes: %r"));
	dropfiles(t, "/tmp/gcfdclose1", 8);
	makecycles(Ncycles);
	made := mine();
	if(made - before < Ncycles/2)
		t.skip(sys->sprint("the cycles were freed as they were made (%d -> %d)", before, made));

	freed := 0;
	for(waited := 0; waited < Waitms; waited += 1000){
		now := mine();
		if(now - before < Ncycles/10){
			t.log(sys->sprint("freed after %d ms: %d of this module's objects left", waited, now));
			freed = 1;
			break;
		}
		sys->sleep(1000);
	}
	if(!freed)
		t.error(sys->sprint("with files on a server that answers no clunk in cycles, %d cycles were not freed in %d s: %d of this module's objects, %d before",
			Ncycles, Waitms/1000, mine(), before));
	n := 0;
	for(;;){
		alt {
		<-clunked =>
			n++;
			continue;
		* =>
			;
		}
		break;
	}
	t.assert(n > 0, "the collector closed the files it freed (the server had their clunks)");
	t.log(sys->sprint("%d clunks sent", n));
	kill(pid);
}

# what a program drops is closed before it goes on
testDroppedFileClosedAtOnce(t: ref T)
{
	sys->pctl(Sys->FORKNS, nil);
	clunked := chan[4] of int;
	pid := mount(t, "/tmp/gcfdclose2", 1, clunked);
	fd := sys->open("/tmp/gcfdclose2/f", Sys->OREAD);
	if(fd == nil)
		t.fatal(sys->sprint("open: %r"));
	fd = nil;
	alt {
	<-clunked =>
		;
	* =>
		t.error("a file dropped was not closed by the time its reference was gone");
	}
	# and one inside something else dropped
	fd = sys->open("/tmp/gcfdclose2/f", Sys->OREAD);
	if(fd == nil)
		t.fatal(sys->sprint("open: %r"));
	l := (1, fd) :: nil;
	fd = nil;
	l = nil;
	alt {
	<-clunked =>
		;
	* =>
		t.error("a file in a list dropped was not closed by the time the list was gone");
	}
	kill(pid);
}

dropper(mnt: string, done: chan of int)
{
	fd := sys->open(mnt + "/f", Sys->OREAD);
	if(fd == nil){
		done <-= -1;
		return;
	}
	t0 := sys->millisec();
	fd = nil;
	done <-= sys->millisec() - t0;
}

timer(c: chan of int, ms: int)
{
	sys->sleep(ms);
	c <-= 1;
}

testDroppedFileNotHeldForGood(t: ref T)
{
	sys->pctl(Sys->FORKNS, nil);
	clunked := chan[4] of int;
	pid := mount(t, "/tmp/gcfdclose3", 0, clunked);
	done := chan[1] of int;
	late := chan[1] of int;
	spawn dropper("/tmp/gcfdclose3", done);
	spawn timer(late, 20*1000);
	alt {
	ms := <-done =>
		if(ms < 0)
			t.error(sys->sprint("open: %r"));
		else {
			t.log(sys->sprint("the drop took %d ms", ms));
			t.assert(ms >= 1000, "the clunk was waited for");
		}
	<-late =>
		t.error("a program that dropped a file on a server that answers no clunk was still held after 20 s");
	}
	# and the collector runs after it
	before := mine();
	makecycles(Ncycles);
	freed := 0;
	for(waited := 0; waited < Waitms && !freed; waited += 1000){
		if(mine() - before < Ncycles/10)
			freed = 1;
		else
			sys->sleep(1000);
	}
	t.assert(freed, "cycles are freed after it");
	kill(pid);
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	styx = load Styx Styx->PATH;
	testing = load Testing Testing->PATH;
	if(testing == nil){
		sys->fprint(sys->fildes(2), "cannot load testing module: %r\n");
		raise "fail:cannot load testing";
	}
	if(styx == nil){
		sys->fprint(sys->fildes(2), "cannot load styx: %r\n");
		raise "fail:cannot load styx";
	}
	styx->init();
	testing->init();
	for(a := args; a != nil; a = tl a)
		if(hd a == "-v")
			testing->verbose(1);

	run("DroppedFileClosedAtOnce", testDroppedFileClosedAtOnce);
	run("SweptFileDoesNotStopCollector", testSweptFileDoesNotStopCollector);
	run("DroppedFileNotHeldForGood", testDroppedFileNotHeldForGood);

	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
