implement File2chanSweptTest;

#
# file2chan_swept_test - a file whose server is garbage, closed while
# the collector is part way through freeing it.
#
# A server that has gone leaves its FileIO, the two channels in it and
# each channel's buffer to be freed.  Where they are in a cycle, or a
# killed process's were, the collector's sweep frees them, in the order
# of their addresses and a few blocks at a time, letting programs run
# in between: a channel's buffer can be gone and the channel not yet.
# The kernel tells a file's server of each close (and sends it each
# read and write) on those channels, and looked only whether the
# channel had been freed: it put the message in the freed buffer,
# destroying as pointers whatever was there by then.  Windows CI's
# suite often went so (a fault in freeptrs), at whatever ran after a
# test that killed a factotum; its emulator run under Wine did, 6 times
# in 54, and the cores showed factotum's needkey file closed so.
#
# Here servers are dropped by the hundred, each in a cycle with an open
# file of its own, which the collector closes, and one that a client
# goes on closing, reading and writing, among blocks of the size of a
# buffer, whose contents are looked at.
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "testing.m";
	testing: Testing;
	T: import testing;

File2chanSweptTest: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/file2chan_swept_test.b";
DIR: con "/chan";
Nfile: con 200;		# servers dropped at once
Rounds: con 12;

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

# a server and an open file of its own, which only the collector frees
S: adt {
	me:	ref S;
	io:	ref Sys->FileIO;
	fd:	ref Sys->FD;
};

# a block about as large as a channel's buffer, all pointers
B: adt {
	s:	array of string;
};

seq := 0;

mkblock(i: int): ref B
{
	b := ref B(array[64 + i%24] of string);
	for(j := 0; j < len b.s; j++)
		b.s[j] = "s" + string (i+j);
	return b;
}

okblock(b: ref B, i: int): int
{
	if(len b.s != 64 + i%24)
		return 0;
	for(j := 0; j < len b.s; j++)
		if(b.s[j] != "s" + string (i+j))
			return 0;
	return 1;
}

# Nfile servers made and dropped; the files a client has open on them
drop(t: ref T, keep: array of ref B): array of ref Sys->FD
{
	fds := array[Nfile] of ref Sys->FD;
	for(i := 0; i < Nfile; i++){
		# leave holes for the buffers, before and after the channels
		k := (i*7 + seq) % len keep;
		keep[k] = nil;
		name := "swept" + string seq++;
		io := sys->file2chan(DIR, name);
		if(io == nil)
			t.fatal(sys->sprint("file2chan: %r"));
		keep[k] = mkblock(k);
		s := ref S(nil, io, sys->open(DIR+"/"+name, Sys->ORDWR));
		s.me = s;
		fds[i] = sys->open(DIR+"/"+name, Sys->ORDWR);
		if(s.fd == nil || fds[i] == nil)
			t.fatal(sys->sprint("open %s: %r", name));
	}
	return fds;
}

testClosed(t: ref T)
{
	use(t, 0);
}

testAsked(t: ref T)
{
	use(t, 1);
}

use(t: ref T, ask: int)
{
	keep := array[600] of ref B;
	for(i := 0; i < len keep; i++)
		keep[i] = mkblock(i);
	bad := 0;
	for(r := 0; r < Rounds; r++){
		fds := drop(t, keep);
		# the clients' ends go one by one as the collector works
		for(i = 0; i < Nfile; i++){
			if(ask){
				pidc := chan of int;
				spawn asker(fds[i], i&1, pidc);
				<-pidc;
			}
			fds[i] = nil;
			if(i%4 == 0)
				sys->sleep(1);
			k := (i*13 + r) % len keep;
			if(!okblock(keep[k], k))
				bad++;
			keep[k] = mkblock(k);
		}
	}
	for(i = 0; i < len keep; i++)
		if(!okblock(keep[i], i))
			bad++;
	t.asserteq(bad, 0, "blocks changed by a message to a server that had gone");
}

# A request to a server that never answers and is garbage: refused, or
# ended when the collector frees the channel it waits on.
asker(fd: ref Sys->FD, wr: int, pidc: chan of int)
{
	pidc <-= sys->pctl(0, nil);
	b := array[8] of byte;
	if(wr)
		sys->write(fd, b, len b);
	else
		sys->read(fd, b, len b);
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
	if(sys->bind("#s", DIR, Sys->MREPL) < 0){
		sys->fprint(sys->fildes(2), "bind #s: %r\n");
		raise "fail:bind";
	}

	run("Closed", testClosed);
	run("Asked", testAsked);

	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
