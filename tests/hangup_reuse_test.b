implement HangupReuseTest;

#
# A tcp conversation hung up while another process is about to read,
# write or listen on it.  The host gives a closed socket's number to the
# next one made: a call that had taken the number just before the hangup
# then waited on, or read from, somebody else's.
#
# The same when the conversation is closed instead: an open of listen
# waiting in accept holds no count of the conversation, so the last close
# of its ctl closed the socket under it.  A close does not wake an
# accept: the listener waited on for good, holding the conversation's
# listen lock, and whoever was given the conversation next, announced on
# it and listened, waited behind it.
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "testing.m";
	testing: Testing;
	T: import testing;

HangupReuseTest: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/hangup_reuse_test.b";
Ms: con 4000;		# each case goes on so long
Wait: con 8000;		# and nothing in it takes this long
Tick: con 500;		# how often that is looked at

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

# One for a whole case, never one a round: a Prog asleep has a thread of
# the host's, and thousands of rounds left as many asleep at once.  The
# threads outlast the sleep: they made every test after this one slower,
# or there were no more to be had ("panic: thr_create failed").
ticker(c: chan of int)
{
	for(;;){
		sys->sleep(Tick);
		c <-= 1;
	}
}

announce(t: ref T): (Sys->Connection, string)
{
	(ok, c) := sys->announce("tcp!127.0.0.1!0");
	if(ok < 0)
		t.skip(sys->sprint("no loopback tcp: %r"));
	fd := sys->open(c.dir + "/local", Sys->OREAD);
	buf := array[64] of byte;
	n := sys->read(fd, buf, len buf);
	(nil, f) := sys->tokenize(string buf[0:n], "!\n");
	return (c, hd tl f);
}

# Not mended there: a hangup closes the socket at once, and a Windows
# handle cannot be kept with another socket put under it (so_hangheld
# in emu/Nt and emu/FreeBSD).
nothere(t: ref T)
{
	h := readfile("/env/emuhost");
	if(h == "Nt" || h == "FreeBSD")
		t.skip("a hung up socket's number is not kept on " + h);
}

# ---- a listener whose announcement is hung up is told, whenever it is

listenproc(c: Sys->Connection, go, done: chan of int)
{
	<-go;
	(ok, nil) := sys->listen(c);
	done <-= ok;
}

testListen(t: ref T)
{
	nothere(t);
	tick := chan of int;
	spawn ticker(tick);
	end := sys->millisec() + Ms;
	for(n := 0; sys->millisec() - end < 0; n++){
		(c, port) := announce(t);
		go := chan of int;
		done := chan[1] of int;
		spawn listenproc(c, go, done);
		go <-= 1;
		for(i := n%8; i > 0; i--)
			sys->sleep(0);
		sys->fprint(c.cfd, "hangup");
		(nil, nil) = sys->dial("tcp!127.0.0.1!" + port, nil);
		start := sys->millisec();
		for(told := 0; !told; )
			alt{
			ok := <-done =>
				if(ok != -1)
					t.fatal(sys->sprint("round %d: a call was taken after the hangup", n));
				told = 1;
			<-tick =>
				if(sys->millisec() - start > Wait)
					t.fatal(sys->sprint("round %d: the listener was not told of the hangup", n));
			}
	}
	t.log(sys->sprint("%d rounds", n));
}

# ---- a listener whose announcement is closed is told, and the
# conversation works for whoever has it next

# by name: holding the Connection would hold its ctl, and the conversation
dirlisten(dir: string, started, done: chan of int)
{
	c: Sys->Connection;
	c.dir = dir;
	started <-= 1;
	(ok, nc) := sys->listen(c);
	nc.cfd = nc.dfd = nil;
	done <-= ok;
}

dialproc(addr: string)
{
	(nil, nil) = sys->dial(addr, nil);
}

# what done says, or that it said nothing for Wait
await(done, tick: chan of int): (int, int)
{
	start := sys->millisec();
	for(;;)
		alt{
		ok := <-done =>
			return (ok, 0);
		<-tick =>
			if(sys->millisec() - start > Wait)
				return (0, 1);
		}
}

testClose(t: ref T)
{
	nothere(t);
	tick := chan of int;
	spawn ticker(tick);
	end := sys->millisec() + Ms;
	for(n := 0; sys->millisec() - end < 0; n++){
		(c, nil) := announce(t);
		dir := c.dir;
		started := chan of int;
		done := chan[1] of int;
		spawn dirlisten(dir, started, done);
		<-started;
		# most rounds with the listener in accept, some before it is
		for(i := n%8; i > 0; i--)
			sys->sleep(0);
		if(n%4 == 3)
			sys->sleep(20);
		c.cfd = nil;	# the last close of the conversation
		(ok, late) := await(done, tick);
		if(late)
			t.fatal(sys->sprint("round %d: the listener was not told its announcement was closed", n));
		if(ok != -1)
			t.fatal(sys->sprint("round %d: a call was taken after the close", n));

		# whoever announces next (the same conversation, as often as
		# not) takes a call on it
		(c2, port2) := announce(t);
		started2 := chan of int;
		done2 := chan[1] of int;
		spawn dirlisten(c2.dir, started2, done2);
		<-started2;
		spawn dialproc("tcp!127.0.0.1!" + port2);
		(ok, late) = await(done2, tick);
		if(late)
			t.fatal(sys->sprint("round %d: the next announcement (%s after %s) never took its call", n, c2.dir, dir));
		if(ok < 0)
			t.fatal(sys->sprint("round %d: the next announcement (%s after %s) took no call: %r", n, c2.dir, dir));
		sys->fprint(c2.cfd, "hangup");
	}
	t.log(sys->sprint("%d rounds", n));
}

# ---- a reader of one connection never has what was sent on another

# every connection made to it is sent its own peer's port, for ever
echoer(c: Sys->Connection)
{
	for(;;){
		(ok, nc) := sys->listen(c);
		if(ok < 0)
			return;
		spawn sayer(nc);
		nc.cfd = nc.dfd = nil;
	}
}

sayer(nc: Sys->Connection)
{
	fd := sys->open(nc.dir + "/data", Sys->ORDWR);
	if(fd == nil)
		return;
	b := array of byte readfile(nc.dir + "/remote");
	sys->write(fd, b, len b);
	nc.cfd = nil;
	sys->read(fd, b, len b);	# until it is hung up
}

readfile(f: string): string
{
	fd := sys->open(f, Sys->OREAD);
	if(fd == nil)
		return nil;
	buf := array[128] of byte;
	n := sys->read(fd, buf, len buf);
	if(n <= 0)
		return nil;
	return string buf[0:n];
}

reader(fd: ref Sys->FD, me: string, bad: chan of string, done: chan of int)
{
	buf := array[128] of byte;
	while((n := sys->read(fd, buf, len buf)) > 0)
		if((s := string buf[0:n]) != me)
			bad <-= s[0:len s - 1];
	done <-= 1;
}

hanger(port: string, id: int, end: int, bad: chan of string, fin: chan of string)
{
	tick := chan of int;
	spawn ticker(tick);
	for(n := 0; sys->millisec() - end < 0; n++){
		(ok, c) := sys->dial("tcp!127.0.0.1!" + port, nil);
		if(ok < 0){
			sys->sleep(1);
			continue;
		}
		me := readfile(c.dir + "/local");
		done := chan[4] of int;
		for(i := 0; i < 3; i++)
			spawn reader(c.dfd, me, bad, done);
		for(i = (n+id)%8; i > 0; i--)
			sys->sleep(0);
		sys->fprint(c.cfd, "hangup");
		c.dfd = c.cfd = nil;
		start := sys->millisec();
		for(told := 0; told < 3; )
			alt{
			<-done =>
				told++;
			<-tick =>
				if(sys->millisec() - start > Wait){
					fin <-= sys->sprint("round %d: a reader was not told of the hangup", n);
					return;
				}
			}
	}
	fin <-= nil;
}

testRead(t: ref T)
{
	nothere(t);
	(c, port) := announce(t);
	spawn echoer(c);
	bad := chan[16] of string;
	fin := chan of string;
	end := sys->millisec() + Ms;
	N: con 6;
	for(i := 0; i < N; i++)
		spawn hanger(port, i, end, bad, fin);
	for(left := N; left > 0; )
		alt{
		s := <-bad =>
			t.error("a reader was given another connection's data: " + s);
		s := <-fin =>
			if(s != nil)
				t.error(s);
			left--;
		}
	sys->fprint(c.cfd, "hangup");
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
	testing->own();
	for(a := args; a != nil; a = tl a)
		if(hd a == "-v")
			testing->verbose(1);

	run("Listen", testListen);
	run("Close", testClose);
	run("Read", testRead);
	testing->reap();

	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
