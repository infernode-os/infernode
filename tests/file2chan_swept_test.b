implement File2chanSweptTest;

#
# A file2chan file whose server has been collected.
#
# The kernel's file refers to its server's channels without counting
# them, so that a server that has gone lets its file go.  A server that
# leaves its FileIO in a cycle leaves it to the collector, whose sweep
# goes by address, a step at a time, with Progs run between: it could
# free a channel's buffer, an object of its own, some steps before the
# channel, and a file closed or read then was given the channel still.
# The close's notice, or the request, was stored through the freed
# buffer, wherever that pointed (devsrv.c, both kernels; the Windows
# CI's intermittent "alloc:D2B" and access violations).
#
# Each test leaves many such servers for the collector and closes or
# reads their files while it is at them.  Without the check the emulator
# ends, or its heap is found corrupt, in one of the rounds.
#
# - Swept: the client's file is garbage too, so that the collector closes
#   it, between two steps of its sweep; and the heap is laid out for the
#   step before to have freed the buffer and the one after to come to the
#   channel
# - Closed: every file closes, and the files go from their directory
# - Read: every read of such a file ends, and with an error
# - Works: a server made afterwards answers
#

include "sys.m";
	sys: Sys;
include "draw.m";
include "testing.m";
	testing: Testing;
	T: import testing;

File2chanSweptTest: module
{
	init:	fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/file2chan_swept_test.b";
DIR: con "/tmp/f2c_swept";
Nservers: con 200;
Rounds: con 6;

passed := 0;
failed := 0;
skipped := 0;
serial := 0;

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

# what refers to itself is freed only by the collector
Server: adt {
	me:	cyclic ref Server;
	io:	ref Sys->FileIO;
	fill:	array of byte;
	fd:	ref Sys->FD;
};

# the size of an FD or a FileIO
Small: adt {
	a, b:	int;
};

# Nservers files, each open, and their servers garbage
abandon(t: ref T): array of ref Sys->FD
{
	fds := array[Nservers] of ref Sys->FD;
	for(i := 0; i < Nservers; i++){
		name := "f" + string serial++;
		s := ref Server;
		s.io = sys->file2chan(DIR, name);
		if(s.io == nil)
			t.fatal(sys->sprint("file2chan %s: %r", name));
		s.fill = array[64] of byte;
		s.me = s;
		fds[i] = sys->open(DIR + "/" + name, Sys->ORDWR);
		if(fds[i] == nil)
			t.fatal(sys->sprint("open %s: %r", name));
	}
	return fds;
}

nfiles(): int
{
	n := 0;
	fd := sys->open(DIR, Sys->OREAD);
	for(;;){
		(k, nil) := sys->dirread(fd);
		if(k <= 0)
			return n;
		n += k;
	}
}

# the files' servers all collected, within a minute
gone(): int
{
	for(i := 0; i < 600; i++){
		if(nfiles() == 0)
			return 1;
		sys->sleep(100);
	}
	return 0;
}

# the sizes, less an array's own words, of a FileIO channel's buffer and of a channel
Bufsize: con 512;
Chansize: con 24;

#
# Free room for the buffers and the clients' FDs, then live blocks
# enough for several steps of the sweep, then free room for the channels:
# the pool gives a block the free one that fits it best.
#
sweptround(t: ref T)
{
	n := Nservers;
	bufs := array[2*n] of array of byte;
	smalls := array[n] of ref Small;
	keep := array[4000] of ref Small;
	chans := array[2*n] of array of byte;
	servers := array[n] of ref Server;
	for(i := 0; i < n; i++){
		servers[i] = ref Server;
		bufs[2*i] = array[Bufsize] of byte;
		smalls[i] = ref Small;
		bufs[2*i+1] = array[Bufsize] of byte;
	}
	for(i = 0; i < len keep; i++)
		keep[i] = ref Small;
	for(i = 0; i < 2*n; i++)
		chans[i] = array[Chansize] of byte;
	for(i = 0; i < 2*n; i += 2)	# not beside one another: they would join
		bufs[i] = nil;
	for(i = 0; i < 2*n; i += 2)
		chans[i] = nil;
	base := serial;
	for(i = 0; i < n/2; i++){
		servers[i].io = sys->file2chan(DIR, "f" + string serial++);
		if(servers[i].io == nil)
			t.fatal(sys->sprint("file2chan: %r"));
	}
	smalls = nil;
	for(i = 0; i < n/2; i++){
		servers[i].fd = sys->open(DIR + "/f" + string (base+i), Sys->ORDWR);
		if(servers[i].fd == nil)
			t.fatal(sys->sprint("open: %r"));
		# notices in the buffer: the next one's place in it depends on
		# the size of an element, which is read from what was freed
		for(j := 0; j < 5; j++)
			sys->open(DIR + "/f" + string (base+i), Sys->OREAD);
		servers[i].me = servers[i];
	}
	servers = nil;
	if(!gone())
		t.fatal(sys->sprint("%d files of collected servers still there", nfiles()));
	if(keep[0] == nil)	# in use until here
		t.error("the spacing went");
}

testSwept(t: ref T)
{
	for(r := 0; r < Rounds; r++)
		sweptround(t);
}

testClosed(t: ref T)
{
	for(r := 0; r < Rounds; r++){
		fds := abandon(t);
		for(i := 0; i < len fds; i++){
			fds[i] = nil;
			if(i%2 == 0)
				sys->sleep(1);	# idle: the collector's turn
		}
	}
	if(!gone())
		t.error(sys->sprint("%d files of collected servers still there", nfiles()));
}

reader(fd: ref Sys->FD, c: chan of (int, string))
{
	n := sys->read(fd, array[16] of byte, 16);
	c <-= (n, sys->sprint("%r"));
}

timer(ms: int, c: chan of int)
{
	sys->sleep(ms);
	c <-= 1;
}

testRead(t: ref T)
{
	c := chan[Nservers] of (int, string);
	for(r := 0; r < Rounds; r++){
		fds := abandon(t);
		for(i := 0; i < len fds; i++){
			spawn reader(fds[i], c);
			fds[i] = nil;
			if(i%2 == 0)
				sys->sleep(1);
		}
		late := chan[1] of int;
		spawn timer(60000, late);
		for(i = 0; i < len fds; i++)
			alt {
			(n, e) := <-c =>
				if(n >= 0)
					t.error(sys->sprint("a read of a collected server's file gave %d", n));
				else if(e == nil)
					t.error("a read failed with no reason");
			<-late =>
				t.fatal(sys->sprint("%d reads still waiting", len fds - i));
			}
	}
}

serve(io: ref Sys->FileIO, done: chan of int)
{
	for(;;) alt {
	(nil, nil, nil, rc) := <-io.read =>
		if(rc != nil)
			rc <-= (array of byte "here", nil);
	(nil, nil, nil, wc) := <-io.write =>
		if(wc == nil){
			done <-= 1;
			return;
		}
	}
}

testWorks(t: ref T)
{
	io := sys->file2chan(DIR, "last");
	if(io == nil)
		t.fatal(sys->sprint("file2chan: %r"));
	done := chan[1] of int;
	spawn serve(io, done);
	fd := sys->open(DIR + "/last", Sys->OREAD);
	if(fd == nil)
		t.fatal(sys->sprint("open: %r"));
	buf := array[16] of byte;
	n := sys->read(fd, buf, len buf);
	if(n < 0)
		t.fatal(sys->sprint("read: %r"));
	t.assertseq(string buf[0:n], "here", "the server's answer");
	fd = nil;
	<-done;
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
	sys->create(DIR, Sys->OREAD, Sys->DMDIR|8r777);
	if(sys->bind("#sf2cswept" + string sys->pctl(0, nil), DIR, Sys->MREPL) < 0){
		sys->fprint(sys->fildes(2), "cannot bind #s: %r\n");
		raise "fail:bind";
	}

	run("Swept", testSwept);
	run("Closed", testClosed);
	run("Read", testRead);
	run("Works", testWorks);

	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
