implement StopWrite;

#
# Large writes to slow readers, for tests/host/stopwrite_test.sh, which
# stops and continues the emulator through them: stopwrite fifo.  To a
# TCP connection, to a host command's input and to a host FIFO, each
# prints how many writes were short and how much arrived or was written.
# Then a Prog blocked in a write nothing reads is killed.
#

include "sys.m";
	sys: Sys;

include "draw.m";

StopWrite: module
{
	init:	fn(nil: ref Draw->Context, args: list of string);
};

N: con 100;
SZ: con 200000;

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	(fd, rfd) := connect();
	d := chan of int;
	spawn reader(rfd, d);
	rfd = nil;
	writes("tcp", fd);
	fd = nil;
	sys->print("ARRIVED %d\n", <-d);

	sys->bind("#C", "/", Sys->MBEFORE);
	cfd := sys->open("/cmd/clone", Sys->ORDWR);
	b := array[20] of byte;
	n := sys->read(cfd, b, len b);
	sys->fprint(cfd, "exec python3 -c 'import sys, time\nwhile sys.stdin.buffer.read1(30000): time.sleep(.002)'");
	writes("cmd", sys->open("/cmd/" + string b[0:n] + "/data", Sys->OWRITE));
	writes("fifo", sys->open(hd tl args, Sys->OWRITE));

	(fd, rfd) = connect();
	pidc := chan of int;
	spawn stuck(fd, pidc);
	fd = nil;
	pid := <-pidc;
	sys->sleep(1000);
	k := sys->open(sys->sprint("/prog/%d/ctl", pid), Sys->OWRITE);
	sys->fprint(k, "kill");
	for(i := 0; i < 50 && sys->open(sys->sprint("/prog/%d/status", pid), Sys->OREAD) != nil; i++)
		sys->sleep(100);
	if(i < 50)
		sys->print("KILLED\n");
	sys->fprint(sys->open("#c/sysctl", Sys->OWRITE), "halt");
}

connect(): (ref Sys->FD, ref Sys->FD)
{
	for(p := 20000 + sys->millisec() % 12000; p < 32700; p++){
		(ok, c) := sys->announce(sys->sprint("tcp!127.0.0.1!%d", p));
		if(ok < 0)
			continue;
		(ok1, k) := sys->dial(sys->sprint("tcp!127.0.0.1!%d", p), nil);
		(ok2, l) := sys->listen(c);
		if(ok1 < 0 || ok2 < 0)
			break;
		return (k.dfd, sys->open(l.dir + "/data", Sys->ORDWR));
	}
	raise "fail:no connection";
}

reader(fd: ref Sys->FD, d: chan of int)
{
	b := array[8192] of byte;
	t := 0;
	for(i := 0; (n := sys->read(fd, b, len b)) > 0; i++){
		t += n;
		if(i % 10 == 0)
			sys->sleep(3);
	}
	d <-= t;
}

writes(what: string, fd: ref Sys->FD)
{
	b := array[SZ] of byte;
	short := tot := 0;
	for(i := 0; i < N; i++){
		n := sys->write(fd, b, len b);
		if(n != len b)
			short++;
		if(n > 0)
			tot += n;
	}
	sys->print("WROTE %s %d short %d\n", what, tot, short);
}

stuck(fd: ref Sys->FD, pidc: chan of int)
{
	pidc <-= sys->pctl(0, nil);
	b := array[16 * 1024 * 1024] of byte;
	for(;;)
		sys->write(fd, b, len b);
}
