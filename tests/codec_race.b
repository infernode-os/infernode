implement CodecRace;

#
# codec(3)'s device (#Ψ, emu/port/devcodec.c) used by several Progs at
# once, as any program holding its files may.  Two sets, by argument:
#
# (none)  where the host has no codec (the stub: every encode and decode
#         refused):
#  - ReadRace: readers of a conversation's data while its ctl is written
#    `decode' again and again.  Each refused command freed the output
#    queue it had just put in the conversation, and a reader that had
#    seen it read from the freed queue: the emulator faulted in under a
#    second.
#  - CloseRace (with the fake too, where each conversation is closed
#    with two thousand frames in its queue, so that its close takes a
#    while): conversations cloned and closed while others open their
#    status files.  A status opened between the last close's count
#    reaching 0 and the slot being given up kept a file on a slot the
#    next clone was then given; closing it ended the new owner's
#    session.  Seen here as a clone given the number of a conversation
#    still open, an owner refused its own status, or a status open on
#    a conversation that is not there.  (An owner was also refused its
#    own files when a walk to them counted the conversations in use
#    while their number changed, and missed it.)
#  - Refused: a refused command leaves the conversation idle and its
#    data refusing, saying so.
#
# fake    with the stub's $INFERNODE_CODEC_FAKE (what is written comes
#         out as it went in):
#  - Writers: three writers to one conversation's data with nobody
#    reading.  Two waited at one Rendez: the kernel's "double sleep"
#    panic, the emulator gone.  They wait in turn, nothing is dropped,
#    and every unit comes out once read.
#  - KilledWriter: a writer killed while it waits goes, and the
#    conversation works after.
#  - BigEncode: `encode h264 3840 2160' is taken and a frame goes
#    through.  It was refused (a frame is past the 8 MB an access unit
#    may be) after the conversation was marked started with no input
#    buffer: the next write to data faulted at nil.
#  - LongUnit: a decoder's access unit past 8 MB is refused, and the
#    conversation still answers.
#
# Not a _test: the failures it is for end the emulator, so
# tests/host/codec_race_test.sh runs it in emulators of its own.
#

include "sys.m";
	sys: Sys;
include "draw.m";
include "testing.m";
	testing: Testing;
	T: import testing;

CodecRace: module
{
	init:	fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/codec_race.b";
DIR: con "#Ψ/codec";
NCONV: con 16;	# devcodec.c's Nconv
RACEMS: con 3000;
CLOSEMS: con 4000;	# the window is a few instructions wide with no codec (a hit in some runs), a queue's freeing with the fake (hundreds)
AU: con 300;	# a unit's bytes: under a 16 by 16 frame's 384

passed := 0;
failed := 0;
skipped := 0;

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

Conv: adt {
	n:	int;
	dir:	string;
	ctl:	ref Sys->FD;
};

clone(): (ref Conv, string)
{
	ctl := sys->open(DIR + "/clone", Sys->ORDWR);
	if(ctl == nil)
		return (nil, sys->sprint("clone: %r"));
	b := array[32] of byte;
	n := sys->pread(ctl, b, len b, big 0);
	if(n <= 0)
		return (nil, sys->sprint("clone's ctl read: %r"));
	c := int string b[0:n];
	return (ref Conv(c, DIR + "/" + string c, ctl), nil);
}

newconv(t: ref T): ref Conv
{
	(c, e) := clone();
	if(c == nil)
		t.fatal(e);
	return c;
}

cmd(c: ref Conv, s: string): string
{
	b := array of byte s;
	if(sys->write(c.ctl, b, len b) != len b)
		return sys->sprint("%r");
	return nil;
}

readfile(name: string): string
{
	fd := sys->open(name, Sys->OREAD);
	if(fd == nil)
		return nil;
	b := array[1024] of byte;
	n := sys->read(fd, b, len b);
	if(n <= 0)
		return nil;
	return string b[0:n];
}

hascodec(): int
{
	return readfile(DIR + "/offers") != nil;
}

stop := 0;

# data read until told to stop; each read is refused (not started) at once
reader(dir: string, done: chan of int)
{
	fd := sys->open(dir + "/data", Sys->OREAD);
	b := array[64] of byte;
	n := 0;
	while(!stop && fd != nil){
		sys->read(fd, b, len b);
		n++;
	}
	done <-= n;
}

readrace(t: ref T)
{
	c := newconv(t);
	if(cmd(c, "decode h264 16 16") == nil)
		t.skip("the host decodes: no command is refused here");
	stop = 0;
	done := chan of int;
	nr := 3;
	for(i := 0; i < nr; i++)
		spawn reader(c.dir, done);
	n := 0;
	for(t0 := sys->millisec(); sys->millisec() - t0 < RACEMS; n++)
		cmd(c, "decode h264 16 16");
	stop = 1;
	reads := 0;
	for(i = 0; i < nr; i++)
		reads += <-done;
	t.log(sys->sprint("%d refused commands beside %d reads of data", n, reads));
	t.assert(n > 100 && reads > 100, sys->sprint("commands and reads ran beside each other (%d, %d)", n, reads));
	s := readfile(c.dir + "/status");
	t.assert(s != nil && len s >= 4 && s[0:4] == "idle", "the conversation still answers, idle: " + s);
}

held := array[NCONV] of {* => 0};
twice := 0;
refused := 0;
clones := 0;
stale := 0;
fill: array of byte;	# with the fake: frames to leave in a conversation's queue, so that its close has them to free
gone := 0;

# a conversation cloned, held a moment and closed, again and again
cloner(done: chan of int)
{
	while(!stop){
		(c, nil) := clone();
		if(c == nil){
			sys->sleep(1);
			continue;
		}
		clones++;
		if(c.n < 0 || c.n >= NCONV)
			continue;
		if(held[c.n])
			twice++;	# a slot given out while its conversation is open
		held[c.n]++;
		fd := sys->open(c.dir + "/status", Sys->OREAD);
		if(fd == nil)
			refused++;	# its owner refused its own file: the slot was given up under it
		fd = nil;
		if(fill != nil && cmd(c, "encode h264 16 16 30 100000") == nil){
			fd = sys->open(c.dir + "/data", Sys->OWRITE);
			if(fd != nil)
				sys->write(fd, fill, len fill);
			fd = nil;
		}
		held[c.n]--;
		c = nil;
	}
	done <-= 1;
}

# the status of one slot opened and closed, again and again, from the
# slot's own directory: the open is then one walk from a place reached
# while the slot was in use, as a program that keeps a conversation's
# directory may make it at any time
opener(ready, done: chan of int)
{
	sys->pctl(Sys->FORKNS, nil);
	(c, nil) := clone();
	if(c == nil || sys->chdir(c.dir) < 0){
		ready <-= -1;
		done <-= 1;
		return;
	}
	ready <-= c.n;
	dir := c.dir;
	c = nil;
	while(!stop){
		fd := sys->open("status", Sys->OREAD);
		if(fd != nil){
			stale++;
			# a conversation with a file open is there, by name too
			(ok, nil) := sys->stat(dir);
			if(ok < 0)
				gone++;
		}
		fd = nil;
	}
	done <-= 1;
}

closerace(t: ref T)
{
	fill = nil;
	c := newconv(t);
	if(!hascodec() && cmd(c, "encode h264 16 16 30 100000") == nil)
		fill = array[2000 * 384] of {* => byte 16r80};	# 2000 frames of 16 by 16, a block each once out
	c = nil;
	stop = 0;
	twice = refused = clones = stale = gone = 0;
	done := chan of int;
	np := 0;
	# the openers first, each in the directory of a slot the cloners will be given
	ready := chan of int;
	for(i := 0; i < 2; i++){
		spawn opener(ready, done);
		np++;
	}
	for(i = 0; i < 2; i++)
		if(<-ready < 0)
			t.error("an opener could not clone and chdir");
	for(i = 0; i < 2; i++){
		spawn cloner(done);
		np++;
	}
	sys->sleep(CLOSEMS);
	stop = 1;
	for(i = 0; i < np; i++)
		<-done;
	t.log(sys->sprint("%d clones beside %d opens of a status", clones, stale));
	t.assert(clones > 100 && stale > 0, sys->sprint("clones and opens ran beside each other (%d, %d)", clones, stale));
	t.asserteq(gone, 0, "no status opened on a conversation that had closed");
	t.asserteq(twice, 0, "no slot given to a clone while its conversation was open");
	t.asserteq(refused, 0, "no owner refused its own status");
	# every slot is free again, and each clone has a number of its own
	seen := array[NCONV] of {* => 0};
	cs := array[NCONV] of ref Conv;
	for(i = 0; i < NCONV; i++){
		(nc, e) := clone();
		if(nc == nil){
			t.error(sys->sprint("clone %d of %d after the race: %s", i, NCONV, e));
			break;
		}
		cs[i] = nc;
		if(nc.n >= 0 && nc.n < NCONV && seen[nc.n]++)
			t.error(sys->sprint("conversation %d given twice", nc.n));
	}
}

refusedidle(t: ref T)
{
	c := newconv(t);
	e := cmd(c, "encode h264 3840 2160 30 2000000");
	if(e == nil)
		t.skip("the host encodes: no command is refused here");
	t.log("refused: " + e);
	s := readfile(c.dir + "/status");
	t.assert(s != nil && len s >= 4 && s[0:4] == "idle", "idle after a refused command: " + s);
	fd := sys->open(c.dir + "/data", Sys->ORDWR);
	t.assert(fd != nil, "data opens");
	b := array[64] of {* => byte 0};
	t.assert(sys->write(fd, b, len b) < 0, "a write to data refused");
	t.assert(sys->read(fd, b, len b) < 0, "a read of data refused");
	e = cmd(c, "flush");
	t.assert(e != nil, "flush refused: " + e);
}

# one access unit: a key picture's slice, first_mb_in_slice 0, then bytes that are no start code
unit(k: int): array of byte
{
	a := array[AU] of {* => byte 16r55};
	a[0] = byte 0;
	a[1] = byte 0;
	a[2] = byte 1;
	a[3] = byte 16r65;
	a[4] = byte 16r80;
	a[5] = byte k;
	return a;
}

wrote := array[8] of {* => 0};
werr: string;

writer(dir: string, me, n: int, pid: chan of int, done: chan of int)
{
	pid <-= sys->pctl(0, nil);
	fd := sys->open(dir + "/data", Sys->OWRITE);
	for(i := 0; i < n && fd != nil; i++){
		a := unit(me);
		if(sys->write(fd, a, len a) != len a){
			werr = sys->sprint("writer %d: %r", me);
			break;
		}
		wrote[me]++;
	}
	done <-= me;
}

total(): int
{
	n := 0;
	for(i := 0; i < len wrote; i++)
		n += wrote[i];
	return n;
}

# units read from data until it has given want of them, or its end
drain(fd: ref Sys->FD, want: int, r: chan of (int, int))
{
	b := array[4096] of byte;
	n := 0;
	bad := 0;
	while(n < want && (m := sys->read(fd, b, len b)) > 0){
		if(m != AU || int b[3] != 16r65)
			bad++;
		n++;
	}
	r <-= (n, bad);
}

timer(ms: int, c: chan of int)
{
	sys->sleep(ms);
	c <-= 0;
}

fakeconv(t: ref T): ref Conv
{
	if(hascodec())
		t.skip("the host has a codec; the stub's fake is not here");
	c := newconv(t);
	e := cmd(c, "decode h264 16 16 aligned");
	if(e != nil)
		t.skip("no fake codec ($INFERNODE_CODEC_FAKE): " + e);
	return c;
}

field(s, name: string): int
{
	(nil, l) := sys->tokenize(s, " \n");
	for(; l != nil && tl l != nil; l = tl l)
		if(hd l == name)
			return int hd tl l;
	return -1;
}

writers(t: ref T)
{
	c := fakeconv(t);
	nw := 3;
	each := 10;
	for(i := 0; i < len wrote; i++)
		wrote[i] = 0;
	werr = nil;
	pid := chan[nw] of int;
	done := chan[nw] of int;
	for(i = 0; i < nw; i++)
		spawn writer(c.dir, i, each, pid, done);
	sys->sleep(500);
	# a decoder's limit is four frames (1536 bytes): six units pass it, and the writers wait
	t.asserteq(total(), 6, "with nobody reading, the writers wait once the queue is past its limit");
	s := readfile(c.dir + "/status");
	t.assert(s != nil, "status answers while they wait: " + s);
	fd := sys->open(c.dir + "/data", Sys->OREAD);
	if(fd == nil)
		t.fatal(sys->sprint("data: %r"));
	r := chan of (int, int);
	spawn drain(fd, nw*each, r);
	tc := chan of int;
	spawn timer(20000, tc);
	alt{
	(n, bad) := <-r =>
		t.asserteq(n, nw*each, "every unit written comes out");
		t.asserteq(bad, 0, "each whole");
	<-tc =>
		t.fatal(sys->sprint("the reader has not had them all in 20 s (%d written)", total()));
	}
	for(i = 0; i < nw; i++)
		<-done;
	t.assert(werr == nil, "no write refused: " + werr);
	s = readfile(c.dir + "/status");
	t.asserteq(field(s, "dropped"), 0, "nothing dropped: " + s);
	t.asserteq(field(s, "out"), nw*each, "out counts them");
}

kill(pid: int)
{
	fd := sys->open(sys->sprint("/prog/%d/ctl", pid), Sys->OWRITE);
	if(fd != nil)
		sys->fprint(fd, "kill");
}

exists(pid: int): int
{
	(ok, nil) := sys->stat(sys->sprint("/prog/%d", pid));
	return ok >= 0;
}

killedwriter(t: ref T)
{
	c := fakeconv(t);
	for(i := 0; i < len wrote; i++)
		wrote[i] = 0;
	werr = nil;
	pid := chan[3] of int;
	done := chan[3] of int;
	spawn writer(c.dir, 0, 6, pid, done);	# fills the queue past its limit
	<-pid;
	<-done;
	t.asserteq(wrote[0], 6, "six units fill the queue");
	spawn writer(c.dir, 1, 1, pid, done);
	p1 := <-pid;
	sys->sleep(200);
	spawn writer(c.dir, 2, 1, pid, done);
	p2 := <-pid;
	sys->sleep(300);
	t.assert(wrote[1] == 0 && wrote[2] == 0, "two more writers wait");
	kill(p1);	# the one asleep for room
	sys->sleep(500);
	t.assert(!exists(p1), "a writer killed while it waits for room is gone");
	t.assert(exists(p2) && wrote[2] == 0, "the other waits on");
	fd := sys->open(c.dir + "/data", Sys->OREAD);
	if(fd == nil)
		t.fatal(sys->sprint("data: %r"));
	r := chan of (int, int);
	spawn drain(fd, 7, r);
	tc := chan of int;
	spawn timer(10000, tc);
	alt{
	(n, bad) := <-r =>
		t.asserteq(n, 7, "the queue's six and the waiting writer's one are read");
		t.asserteq(bad, 0, "each whole");
	<-tc =>
		t.fatal("the reader has not had them in 10 s");
	}
	<-done;
	t.asserteq(wrote[2], 1, "the writer that waited has written");
	# and the conversation goes on
	spawn writer(c.dir, 3, 2, pid, done);
	<-pid;
	<-done;
	spawn drain(fd, 2, r);
	(n, nil) := <-r;
	t.asserteq(n, 2, "two more written and read");
	s := readfile(c.dir + "/status");
	t.asserteq(field(s, "dropped"), 0, "nothing dropped: " + s);
}

bigencode(t: ref T)
{
	c := fakeconv(t);
	c = newconv(t);
	w := 3840;
	h := 2160;
	e := cmd(c, sys->sprint("encode h264 %d %d 30 2000000", w, h));
	if(e != nil)
		t.fatal("encode h264 3840 2160 refused: " + e);
	s := readfile(c.dir + "/status");
	t.assert(s != nil && len s >= 23 && s[0:23] == "encode h264 3840 2160 3", "status: " + s);
	fs := w*h + 2*(w/2)*(h/2);
	fd := sys->open(c.dir + "/data", Sys->ORDWR);
	if(fd == nil)
		t.fatal(sys->sprint("data: %r"));
	chunk := array[1024*1024] of byte;
	for(i := 0; i < len chunk; i++)
		chunk[i] = byte i;
	for(o := 0; o < fs; ){
		m := fs - o;
		if(m > len chunk)
			m = len chunk;
		if(sys->write(fd, chunk[0:m], m) != m)
			t.fatal(sys->sprint("write at %d of a frame's %d: %r", o, fs));
		o += m;
	}
	got := 0;
	bad := 0;
	b := array[65536] of byte;
	while(got < fs && (m := sys->read(fd, b, len b)) > 0){
		for(i = 0; i < m; i += 4099)
			if(b[i] != byte ((got + i) % len chunk))
				bad++;
		got += m;
	}
	t.asserteq(got, fs, "the frame comes out whole");
	t.asserteq(bad, 0, "as it went in");
	# the largest size there is is taken too, and one past it is not
	c = newconv(t);
	e = cmd(c, "encode h264 4096 4096 30 2000000");
	t.assert(e == nil, "encode h264 4096 4096 taken: " + e);
	c = newconv(t);
	e = cmd(c, "encode h264 4098 4096 30 2000000");
	t.assert(e != nil, "encode h264 4098 4096 refused: " + e);
	s = readfile(c.dir + "/status");
	t.assert(s != nil && len s >= 4 && s[0:4] == "idle", "and the conversation idle: " + s);
	e = cmd(c, "decode h264 16 16");
	t.assert(e == nil, "and started by the next command: " + e);
}

longunit(t: ref T)
{
	c := fakeconv(t);
	c = newconv(t);
	e := cmd(c, "decode h264 16 16");
	if(e != nil)
		t.fatal("decode: " + e);
	fd := sys->open(c.dir + "/data", Sys->ORDWR);
	if(fd == nil)
		t.fatal(sys->sprint("data: %r"));
	chunk := array[1024*1024] of {* => byte 16r55};
	chunk[0] = byte 0;
	chunk[1] = byte 0;
	chunk[2] = byte 1;
	chunk[3] = byte 16r65;
	chunk[4] = byte 16r80;
	n := 0;
	err: string;
	for(i := 0; i < 12; i++){
		if(sys->write(fd, chunk, len chunk) != len chunk){
			err = sys->sprint("%r");
			break;
		}
		n++;
		chunk[2] = byte 16r55;	# the megabytes after the first begin no unit
	}
	t.asserteq(n, 8, "eight megabytes of one access unit taken");
	t.assert(err != nil, "the ninth refused: " + err);
	s := readfile(c.dir + "/status");
	t.assert(s != nil && len s >= 11 && s[0:11] == "decode h264", "the conversation still answers: " + s);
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
	fake := 0;
	only: list of string;
	if(args != nil)
		args = tl args;
	for(a := args; a != nil; a = tl a){
		if(hd a == "-v")
			testing->verbose(1);
		else if(hd a == "fake")
			fake = 1;
		else
			only = hd a :: only;	# the tests named, alone
	}
	(ok, nil) := sys->stat(DIR + "/clone");
	if(ok < 0){
		sys->print("SKIP: no #Ψ on this host\n");
		raise "skip:no #Ψ on this host";
	}
	names := array[] of {"ReadRace", "CloseRace", "Refused", "Writers", "KilledWriter", "BigEncode", "LongUnit"};
	fns := array[] of {readrace, closerace, refusedidle, writers, killedwriter, bigencode, longunit};
	for(i := 0; i < len names; i++){
		if(only == nil){
			if(fake != (i >= 3) && i != 1)	# CloseRace both ways
				continue;
		}else if(!member(names[i], only))
			continue;
		run(names[i], fns[i]);
	}
	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}

member(s: string, l: list of string): int
{
	for(; l != nil; l = tl l)
		if(hd l == s)
			return 1;
	return 0;
}
