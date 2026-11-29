implement Crossbench;

#
# crossbench -- what each crossing a composition uses costs: a Limbo
# channel, a system call, a pipe, a file served by file2chan, a 9P
# server written in Limbo, the kernel's export over a pipe and over TCP,
# loading a module, spawning a thread, running a command; each on the
# same core and, where it can be, from another Dis VM (vm(1), #X).
#
#	crossbench run DIR [tail]	DIR holds crossbench.dis; prints one line per
#				crossing: microseconds per round trip (min
#				and max of three), or MB/s
#
# The other roles are started by run, here or in another VM through
# #X/vm/N/run, as vmstress(1) starts its own; the name space is shared,
# so a pipe (#|) or a served file (#s) bound under DIR is the same file
# in every VM.
#
#	crossbench pipeecho FILE	echo what is written to the pipe end
#	crossbench sink FILE BYTES	read BYTES, then write one byte back
#	crossbench srvread DIR NAME	file2chan: every read answered, one byte
#	crossbench styxsrv FILE		a 9P server (styxservers) on the pipe end
#					FILE: one file, x, whose reads are a byte
#	crossbench done FILE		write a byte to FILE and exit
#	crossbench remote MNT [LABEL]	the same through a mounted export of #c
#					(made outside: loopback or another machine,
#					plain or encrypted): a read, an open, read
#					and close, and bulk writes to its null
#	crossbench sdg KEYDIR ADDR MNT [LABEL]
#					remote's measurements through an sdg(2)
#					session with sdgsrv(8) at ADDR (UDP),
#					serving an export of #c, mounted on MNT
#	crossbench plumb PORT		a message to the running plumber and back
#					on PORT (a rule routing dst PORT there)
#
# Not a test: it measures and reports, and asserts nothing. The scripts
# that set up the other cases (loopback and LAN 9P, plain and encrypted,
# sdg, the plumber, the JIT suites) and the way to run them on a board are
# in tests/bench/crossings.
#
# Measured 2026-11-29, microseconds a round trip (least of three runs):
#
#					Pi 5, native	minipc, emu -c1
#					(kernel sha1	(amd64, one VM)
#					 f3a37b36)
#	Limbo channel			  0.35		  0.08
#	write a byte to /dev/null	  2.1		  5.4
#	read a kernel device file	  2.2		  5.8
#	spawn a thread, hear it exit	  3.9		  4.7
#	pipe, same VM			 15.0		 25.5
#	pipe, VM 0 <-> VM 1		 22.5		  -
#	file2chan read, same VM		 11.5		 24.1
#	file2chan read, server in VM 1	 11.8		  -
#	9P, styxservers server, same VM	 22.3		 30.8
#	9P open, read, close, same	255.7		425.5
#	9P, styxservers server in VM 1	 19.0		  -
#	9P, export(2) over a pipe	 11.0		 22.2
#	9P, export(2) over TCP loopback	 20.6		 29.2
#	9P, the file server DIR is on	 32.3		  6.0
#	  (the Pi's /tmp is memfs; minipc's is the host's disk through #U)
#	bind a directory, unmount it	183.2		497.6
#	spawn with FORKNS		 92.4		110.8
#	pipe through a host program	  -		 40.5
#	  (os cat: what a host service's crossing costs)
#	plumber, a message there and back 52.9		 65.0
#	  (the Pi's with the plumber's output on /dev/null: plumber(8)
#	   prints two lines a message, -v or not; minipc's to a terminal)
#	load a module nothing holds	 36.3		290
#	load a module already loaded	 14.0		 17.7
#	run a command			 83.8		318
#	run a command in VM 1		258.5		  -
#	pipe, bulk			~0.75-1.6 GB/s	0.78 GB/s
#	  (one run each; the Pi's varied by twice between runs)
#
# 9P through export(2) of #c, mounted outside (crossbench remote),
# microseconds a round trip and MB/s of 8K writes, one writer:
#
#					read	open,read,	bulk write
#						close
#	Pi 5 TCP loopback, plain	 20.8	 216.7		278 MB/s
#	Pi 5 TCP loopback, AES-256-GCM	 26.0	 246.5		 96 MB/s
#	minipc emu loopback, plain	 29.6	 209.0		246 MB/s
#	minipc emu loopback, AES-GCM	 41.3	 278.4		155 MB/s
#	minipc -> Pi 5, LAN, plain	157.8	1349.8		 31 MB/s
#	minipc -> Pi 5, LAN, AES-GCM	170.7	1443.8		 11 MB/s
#	hephaestus -> Pi 5, LAN, plain	1063	7776		  8 MB/s
#	Pi 5 sdg (UDP) loopback		 81.7	 752.7		 11.7 MB/s
#	minipc emu sdg loopback		 98.0	 867.2		 10.7 MB/s
#	minipc -> Pi 5, LAN, sdg	243.4	1864.0		  4.1 MB/s
#	Pi 5 hosted (Raspberry Pi OS, emu -c1), the same evening:
#	Pi 5 emu loopback, plain	 26.9	 407.5		259 MB/s
#	Pi 5 emu loopback, AES-GCM	 40.0	 491.9		 97 MB/s
#	minipc -> Pi 5 emu, LAN, plain	167.1	1422.6		 37 MB/s
#	minipc -> Pi 5 emu, LAN, AES-GCM 192.9	1566.3		 30 MB/s
#	Pi 5 emu sdg loopback		100.3	 912.2		  9.5 MB/s
#	minipc -> Pi 5 emu, LAN, sdg	279.1	2019.8		  3.6 MB/s
#	  (the rest of the hosted Pi 5, and the JIT suites, are in
#	   docs/arm64-jit/BENCHMARK-arm64-bcm2712.md)
#	  (ping minipc -> Pi 5 0.21 min, 0.32 avg ms; hephaestus -> Pi 5
#	   0.74 min, 0.81 avg, and it was busy: its figures are its own)
#
# A crossing between VMs costs microseconds, not milliseconds; a
# command's run is mostly its module's load when nothing else holds it.
# Over the LAN a read costs the network's round trip and little more,
# but an open, read and close costs about eight of them; and one writer
# with one message in flight is held to the round trip, encrypted or
# not.
# The exception is encrypted bulk served by the native kernel, 11 MB/s:
# the emulator under Linux on the same board serves 30, and both encrypt
# at 96 on the loopback, so the loss is in the native kernel's path to
# the wire: its devssl (which writes from the caller; the emulator's
# queues records to a kproc) or os/ip. Not yet told apart.
#

include "sys.m";
	sys: Sys;
include "draw.m";
include "sh.m";
include "sdg.m";
	sdg: Sdg;
include "plumbmsg.m";
	plumbmsg: Plumbmsg;
	Msg: import plumbmsg;
include "styx.m";
	styx: Styx;
	Tmsg, Rmsg: import Styx;
include "styxservers.m";
	styxservers: Styxservers;
	Styxserver, Navigator: import styxservers;
	nametree: Nametree;
	Tree: import nametree;

Crossbench: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

WINDOW: con 1000;		# ms each timing runs at least
BULK: con 256*1024*1024;		# bytes for a throughput run

stderr: ref Sys->FD;
me: string;
dir: string;

# what the timed loops use
c1, c2: chan of int;
nullfd, pfd, f2cfd, styxfd, devfd, expfd, tcpfd, memfd, donefd: ref Sys->FD;
loaded: Command;
openpath: string;
nsdir: string;
osfd: ref Sys->FD;
pmsg: ref Msg;
vmpids: list of int;	# the roles run started in VM 1, killed at its end
vmok := 0;
only := 0;	# run DIR tail: only the command runs and the bulk pipes
one := array[1] of {byte 'x'};

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	stderr = sys->fildes(2);
	args = tl args;
	if(args == nil)
		usage();
	cmd := hd args;
	args = tl args;
	case cmd {
	"run" =>
		if(len args < 1 || len args > 2)
			usage();
		only = tl args != nil;
		run(hd args);
	"pipeecho" =>
		pipeecho(arg(args, 0));
	"sink" =>
		sink(arg(args, 0), int arg(args, 1));
	"srvread" =>
		srvread(arg(args, 0), arg(args, 1));
	"styxsrv" =>
		styxsrv(arg(args, 0));
	"sdg" =>
		label := "";
		if(len args > 3)
			label = arg(args, 3);
		sdgmount(arg(args, 0), arg(args, 1), arg(args, 2));
		remote(arg(args, 2), label);
	"plumb" =>
		if(args == nil)
			usage();
		plumbrt(hd args);
	"remote" =>
		if(args == nil)
			usage();
		label := "";
		if(tl args != nil)
			label = hd tl args;
		remote(hd args, label);
	"done" =>
		fd := sys->open(arg(args, 0), Sys->OWRITE);
		if(fd != nil)
			sys->write(fd, one, 1);
	* =>
		usage();
	}
}

arg(a: list of string, i: int): string
{
	for(; a != nil; a = tl a)
		if(i-- == 0)
			return hd a;
	usage();
	return nil;
}

usage()
{
	sys->fprint(stderr, "usage: crossbench run DIR [tail] | remote MNT [LABEL] | sdg KEYDIR ADDR MNT [LABEL] | plumb PORT | pipeecho FILE | sink FILE BYTES | srvread DIR NAME | styxsrv FILE | done FILE\n");
	raise "fail:usage";
}

fatal(s: string)
{
	sys->fprint(stderr, "crossbench: %s: %r\n", s);
	if(dir != nil)		# run's, or a role it spawned here: all of it goes
		cleanup();
	raise "fail:error";
}

mkdir(d: string)
{
	sys->create(d, Sys->OREAD, Sys->DMDIR | 8r777);
}

bindpipe(d: string)
{
	mkdir(d);
	if(sys->bind("#|", d, Sys->MREPL) < 0)
		fatal("bind #| " + d + "");
}

openf(f: string, mode: int): ref Sys->FD
{
	fd := sys->open(f, mode);
	if(fd == nil)
		fatal("open " + f + "");
	return fd;
}

vmstart(n: int, args: list of string): int
{
	fd := sys->open(sys->sprint("#X/vm/%d/run", n), Sys->ORDWR);
	if(fd == nil)
		return -1;
	s := "";
	for(; args != nil; args = tl args){
		if(s != "")
			s += " ";
		s += hd args;
	}
	b := array of byte s;
	if(sys->write(fd, b, len b) != len b)
		return -1;
	pb := array[32] of byte;
	r := sys->pread(fd, pb, len pb, big 0);
	if(r > 0)
		return int string pb[0:r];
	return 0;
}

# a role in VM 1 that lasts the run: killed when it ends
vmrole(args: list of string)
{
	pid := vmstart(1, args);
	if(pid > 0)
		vmpids = pid :: vmpids;
}

# what run started goes with it: the roles in VM 1 by their pids, and
# those here with this program's own process group, last
cleanup()
{
	for(; vmpids != nil; vmpids = tl vmpids)
		writefile(sys->sprint("/prog/%d/ctl", hd vmpids), "kill");
	writefile(sys->sprint("/prog/%d/ctl", sys->pctl(0, nil)), "killgrp");
}

writefile(f, s: string)
{
	fd := sys->open(f, Sys->OWRITE);
	if(fd != nil)
		sys->fprint(fd, "%s", s);
}

# n operations of f take at least WINDOW ms; microseconds per operation,
# the least and most of three such runs
timeit(name: string, f: ref fn(n: int))
{
	n := 16;
	for(;;){
		t := sys->millisec();
		f(n);
		t = sys->millisec() - t;
		if(t >= WINDOW)
			break;
		if(t < 10)
			n *= 16;
		else
			n = n * (WINDOW + WINDOW/4) / t;
	}
	lo := -1.0;
	hi := 0.0;
	for(i := 0; i < 3; i++){
		t := sys->millisec();
		f(n);
		t = sys->millisec() - t;
		us := real t * 1000.0 / real n;
		if(lo < 0.0 || us < lo)
			lo = us;
		if(us > hi)
			hi = us;
	}
	sys->print("%-44s %10.2f %10.2f us   (%d per run)\n", name, lo, hi, n);
}

# MB/s through a pipe end whose far end is a sink
throughput(name, file: string)
{
	fd := openf(file, Sys->ORDWR);
	b := array[Sys->ATOMICIO] of byte;
	for(i := 0; i < len b; i++)
		b[i] = byte i;
	t := sys->millisec();
	for(sent := 0; sent < BULK; sent += len b)
		if(sys->write(fd, b, len b) != len b)
			fatal(name + ": write");
	if(sys->read(fd, b, 1) != 1)
		fatal(name + ": no answer from the sink");
	t = sys->millisec() - t;
	sys->print("%-44s %10.1f MB/s  (%d MB in %d ms)\n", name,
		real BULK / (1024.0*1024.0) / (real t / 1000.0), BULK/(1024*1024), t);
}

run(d: string)
{
	dir = d;
	sys->pctl(Sys->NEWPGRP, nil);
	me = dir + "/crossbench.dis";
	if(sys->stat(me).t0 < 0)
		fatal(me + " is not there: run copies itself to other VMs from DIR");
	(ok, nil) := sys->stat("#X/vm/1");
	vmok = ok >= 0;

	bindpipe(dir + "/p0");
	bindpipe(dir + "/p1");
	bindpipe(dir + "/b0");
	bindpipe(dir + "/b1");
	bindpipe(dir + "/q0");
	bindpipe(dir + "/q1");
	bindpipe(dir + "/e0");
	bindpipe(dir + "/d");
	mkdir(dir + "/s");
	if(sys->bind("#s", dir + "/s", Sys->MREPL) < 0)
		fatal("bind #s");
	mkdir(dir + "/c");
	if(sys->bind("#c", dir + "/c", Sys->MREPL) < 0)
		fatal("bind #c");

	# the far ends: here, and in VM 1
	spawn pipeecho(dir + "/p0/data1");
	spawn sink(dir + "/b0/data1", BULK);
	spawn srvread(dir + "/s", "r0");
	spawn styxsrv(dir + "/q0/data1");
	if(vmok){
		vmrole(me :: "pipeecho" :: dir + "/p1/data1" :: nil);
		vmrole(me :: "sink" :: dir + "/b1/data1" :: string BULK :: nil);
		vmrole(me :: "srvread" :: dir + "/s" :: "r1" :: nil);
		vmrole(me :: "styxsrv" :: dir + "/q1/data1" :: nil);
	}
	sys->sleep(2000);

	sys->print("crossing                                         min        max\n");
	if(only){
		tail();
		sys->print("crossbench: done\n");
		cleanup();
		return;
	}

	c1 = chan of int;
	c2 = chan of int;
	spawn chanecho();
	timeit("Limbo channel, round trip", chanrt);

	nullfd = openf("/dev/null", Sys->OWRITE);
	timeit("system call: write a byte to /dev/null", nullwrite);

	devfd = openf(dir + "/c/user", Sys->OREAD);
	timeit("system call: read a kernel device file", preadloop);

	spawn spawnone(nil);
	timeit("spawn a thread and hear it exit", spawnloop);

	pfd = openf(dir + "/p0/data", Sys->ORDWR);
	timeit("pipe, round trip, same VM", pipert);
	if(vmok){
		pfd = openf(dir + "/p1/data", Sys->ORDWR);
		timeit("pipe, round trip, VM 0 <-> VM 1", pipert);
	}

	f2cfd = openf(dir + "/s/r0", Sys->OREAD);
	timeit("file2chan read, same VM", f2cloop);
	if(vmok){
		f2cfd = openf(dir + "/s/r1", Sys->OREAD);
		timeit("file2chan read, server in VM 1", f2cloop);
	}

	styxfd = mountstyx(dir + "/q0/data", dir + "/m0");
	timeit("9P read, Limbo server (styxservers), same VM", styxloop);
	openpath = dir + "/m0/x";
	timeit("9P open, read, close, Limbo server, same VM", openloop);
	if(vmok){
		styxfd = mountstyx(dir + "/q1/data", dir + "/m1");
		timeit("9P read, Limbo server in VM 1", styxloop);
	}

	# the kernel's 9P server, export(2), on a pipe and on TCP
	efd := openf(dir + "/e0/data1", Sys->ORDWR);
	if(sys->export(efd, dir + "/c", Sys->EXPASYNC) < 0)
		fatal("export");
	efd = nil;
	mkdir(dir + "/me");
	mfd := openf(dir + "/e0/data", Sys->ORDWR);
	if(sys->mount(mfd, nil, dir + "/me", Sys->MREPL, nil) < 0)
		fatal("mount export");
	mfd = nil;
	expfd = openf(dir + "/me/user", Sys->OREAD);
	timeit("9P read, export(2) over a pipe", exploop);

	tcpfd = tcpmount();
	if(tcpfd != nil)
		timeit("9P read, export(2) over TCP loopback, plain", tcploop);

	# a file of the Limbo server mounted at /tmp, when DIR is there
	mf := dir + "/one";
	fd := sys->create(mf, Sys->ORDWR, 8r666);
	if(fd != nil){
		sys->write(fd, one, 1);
		memfd = fd;
		timeit("9P read, the file server DIR is on", memloop);
	}

	tail();
	sys->print("crossbench: done\n");
	cleanup();
}

tail()
{
	nsdir = dir + "/nsb";
	mkdir(nsdir);
	timeit("bind a directory and unmount it", bindloop);
	timeit("spawn with a name space of its own (FORKNS)", forknsloop);
	if(sys->stat("#C").t0 >= 0){
		osfd = startos();
		if(osfd != nil)
			timeit("pipe through a host program (os cat)", osloop);
	}

	timeit("load a module, nothing else holding it", loadloop);
	loaded = load Command "/dis/echo.dis";
	timeit("load a module, already loaded", loadloop);
	loaded = nil;
	timeit("run a command (load, spawn, init, exit)", cmdloop);
	if(vmok){
		donefd = openf(dir + "/d/data", Sys->OREAD);
		# held open here, so the pipe is not hung up when a job's end closes
		donew := openf(dir + "/d/data1", Sys->OWRITE);
		timeit("run a command in VM 1, hear it finish", vmrunloop);
		donew = nil;
	}

	throughput("pipe, bulk, same VM", dir + "/b0/data");
	if(vmok)
		throughput("pipe, bulk, VM 0 -> VM 1", dir + "/b1/data");
}

chanecho()
{
	for(;;)
		c2 <-= <-c1;
}

chanrt(n: int)
{
	for(i := 0; i < n; i++){
		c1 <-= i;
		<-c2;
	}
}

nullwrite(n: int)
{
	for(i := 0; i < n; i++)
		sys->write(nullfd, one, 1);
}

preadloop(n: int)
{
	b := array[32] of byte;
	for(i := 0; i < n; i++)
		sys->pread(devfd, b, len b, big 0);
}

spawnone(c: chan of int)
{
	if(c != nil)
		c <-= 1;
}

spawnloop(n: int)
{
	c := chan of int;
	for(i := 0; i < n; i++){
		spawn spawnone(c);
		<-c;
	}
}

pipert(n: int)
{
	b := array[1] of byte;
	for(i := 0; i < n; i++){
		if(sys->write(pfd, one, 1) != 1 || sys->read(pfd, b, 1) != 1)
			fatal("pipe round trip");
	}
}

f2cloop(n: int)
{
	b := array[1] of byte;
	for(i := 0; i < n; i++)
		if(sys->pread(f2cfd, b, 1, big 0) != 1)
			fatal("file2chan read");
}

styxloop(n: int)
{
	b := array[1] of byte;
	for(i := 0; i < n; i++)
		if(sys->pread(styxfd, b, 1, big 0) != 1)
			fatal("9P read");
}

exploop(n: int)
{
	b := array[32] of byte;
	for(i := 0; i < n; i++)
		if(sys->pread(expfd, b, len b, big 0) <= 0)
			fatal("export read");
}

tcploop(n: int)
{
	b := array[32] of byte;
	for(i := 0; i < n; i++)
		if(sys->pread(tcpfd, b, len b, big 0) <= 0)
			fatal("tcp read");
}

memloop(n: int)
{
	b := array[1] of byte;
	for(i := 0; i < n; i++)
		if(sys->pread(memfd, b, 1, big 0) != 1)
			fatal("read " + dir + "/one");
}

loadloop(n: int)
{
	for(i := 0; i < n; i++){
		m := load Command "/dis/echo.dis";
		if(m == nil)
			fatal("load /dis/echo.dis");
		m = nil;
	}
}

cmdloop(n: int)
{
	c := chan of int;
	for(i := 0; i < n; i++){
		spawn runcmd(c);
		<-c;
	}
}

runcmd(c: chan of int)
{
	m := load Command "/dis/echo.dis";
	if(m != nil)
		m->init(nil, "echo" :: "-n" :: nil);
	c <-= 1;
}

vmrunloop(n: int)
{
	b := array[1] of byte;
	for(i := 0; i < n; i++){
		if(vmstart(1, me :: "done" :: dir + "/d/data1" :: nil) < 0)
			fatal("start in VM 1");
		if(sys->read(donefd, b, 1) != 1)
			fatal("done pipe");
	}
}

mountstyx(pipe, mnt: string): ref Sys->FD
{
	mkdir(mnt);
	fd := openf(pipe, Sys->ORDWR);
	if(sys->mount(fd, nil, mnt, Sys->MREPL, nil) < 0)
		fatal("mount " + pipe + "");
	return openf(mnt + "/x", Sys->OREAD);
}

tcpmount(): ref Sys->FD
{
	port := 17400 + sys->pctl(0, nil) % 500;
	addr := sys->sprint("tcp!127.0.0.1!%d", port);
	(ok, c) := sys->announce(addr);
	if(ok < 0){
		sys->fprint(stderr, "crossbench: announce %s: %r (TCP skipped)\n", addr);
		return nil;
	}
	spawn tcpserve(c);
	(dok, dc) := sys->dial(addr, nil);
	if(dok < 0){
		sys->fprint(stderr, "crossbench: dial %s: %r (TCP skipped)\n", addr);
		return nil;
	}
	mkdir(dir + "/mt");
	if(sys->mount(dc.dfd, nil, dir + "/mt", Sys->MREPL, nil) < 0){
		sys->fprint(stderr, "crossbench: mount over TCP: %r (TCP skipped)\n");
		return nil;
	}
	return openf(dir + "/mt/user", Sys->OREAD);
}

tcpserve(c: Sys->Connection)
{
	(ok, nc) := sys->listen(c);
	if(ok < 0)
		return;
	dfd := sys->open(nc.dir + "/data", Sys->ORDWR);
	if(dfd != nil)
		sys->export(dfd, dir + "/c", Sys->EXPASYNC);
}

openloop(n: int)
{
	b := array[1] of byte;
	for(i := 0; i < n; i++){
		fd := sys->open(openpath, Sys->OREAD);
		if(fd == nil || sys->read(fd, b, 1) <= 0)
			fatal("open and read " + openpath);
	}
}

bindloop(n: int)
{
	for(i := 0; i < n; i++){
		if(sys->bind("#e", nsdir, Sys->MREPL) < 0)
			fatal("bind #e " + nsdir);
		if(sys->unmount(nil, nsdir) < 0)
			fatal("unmount " + nsdir);
	}
}

forknsone(c: chan of int)
{
	sys->pctl(Sys->FORKNS, nil);
	c <-= 1;
}

forknsloop(n: int)
{
	c := chan of int;
	for(i := 0; i < n; i++){
		spawn forknsone(c);
		<-c;
	}
}

# a host cat on a pipe: what a host service's crossing costs (hosted only)
startos(): ref Sys->FD
{
	p := array[2] of ref Sys->FD;
	if(sys->pipe(p) < 0)
		return nil;
	spawn runos(p[1]);
	p[1] = nil;
	b := array[1] of byte;
	# the first round trip waits for the host process to start
	if(sys->write(p[0], one, 1) != 1 || sys->read(p[0], b, 1) != 1){
		sys->fprint(stderr, "crossbench: os cat did not answer: %r (skipped)\n");
		return nil;
	}
	return p[0];
}

runos(fd: ref Sys->FD)
{
	sys->pctl(Sys->NEWFD, fd.fd :: 2 :: nil);
	sys->dup(fd.fd, 0);
	sys->dup(fd.fd, 1);
	fd = nil;
	m := load Command "/dis/os.dis";
	if(m != nil)
		m->init(nil, "os" :: "cat" :: nil);
}

osloop(n: int)
{
	b := array[1] of byte;
	for(i := 0; i < n; i++)
		if(sys->write(osfd, one, 1) != 1 || sys->read(osfd, b, 1) != 1)
			fatal("os cat round trip");
}

# through a mount made outside: MNT is an export of #c
remote(mnt, label: string)
{
	devfd = openf(mnt + "/user", Sys->OREAD);
	timeit("9P read" + label, preadloop);
	openpath = mnt + "/user";
	timeit("9P open, read, close" + label, openloop);
	fd := openf(mnt + "/null", Sys->OWRITE);
	b := array[Sys->ATOMICIO] of byte;
	t := sys->millisec();
	sent := 0;
	while(sys->millisec() - t < 2*WINDOW){
		for(i := 0; i < 64; i++)
			if(sys->write(fd, b, len b) != len b)
				fatal("write " + mnt + "/null");
		sent += 64 * len b;
	}
	t = sys->millisec() - t;
	sys->print("%-44s %10.1f MB/s  (%d MB in %d ms, %d-byte writes)\n", "9P bulk write" + label,
		real sent / (1024.0*1024.0) / (real t / 1000.0), sent/(1024*1024), t, len b);
}

# a session with sdgsrv(8), as sdgsrv_test makes one: relay 9P over it
# onto a pipe, and mount the pipe's other end
sdgmount(kd, addr, mnt: string)
{
	sdg = load Sdg Sdg->PATH;
	if(sdg == nil)
		fatal("load " + Sdg->PATH);
	if((e := sdg->init()) != nil)
		fatal("sdg init: " + e);
	keys := ref Sdg->Keys(hexfile(kd + "/sdg.key"), hexfile(kd + "/sdg.brick"),
		hexfile(kd + "/sdg.psk"), kd + "/sdg.ctr");
	if(keys.key == nil)
		fatal("no " + kd + "/sdg.key");
	p := array[2] of ref Sys->FD;
	if(sys->pipe(p) < 0)
		fatal("pipe");
	if((e = sdg->relay(addr, keys, p[1])) != nil)
		fatal("sdg relay " + addr + ": " + e);
	p[1] = nil;
	(got, nil) := sys->fversion(p[0], 8192, "9P2000");
	if(got <= 0)
		fatal("fversion over sdg");
	mkdir(mnt);
	if(sys->mount(p[0], nil, mnt, Sys->MREPL, nil) < 0)
		fatal("mount over sdg on " + mnt);
}

hexfile(f: string): array of byte
{
	fd := sys->open(f, Sys->OREAD);
	if(fd == nil)
		return nil;
	b := array[200] of byte;
	n := sys->read(fd, b, len b);
	if(n <= 0)
		return nil;
	s := string b[0:n];
	while(len s > 0 && (s[len s-1] == '\n' || s[len s-1] == ' '))
		s = s[0:len s-1];
	a := array[len s/2] of byte;
	for(i := 0; i < len a; i++){
		v := 0;
		for(j := 0; j < 2; j++){
			c := s[2*i+j];
			if(c >= 'a')
				v = v*16 + c - 'a' + 10;
			else
				v = v*16 + c - '0';
		}
		a[i] = byte v;
	}
	return a;
}

# a message through the plumber to PORT and received from it
plumbrt(port: string)
{
	plumbmsg = load Plumbmsg Plumbmsg->PATH;
	if(plumbmsg == nil)
		fatal("load " + Plumbmsg->PATH);
	if(plumbmsg->init(1, port, 0) < 0)
		fatal("plumbmsg init: is a plumber running, with a rule for " + port + "?");
	pmsg = ref Msg("crossbench", port, "/", "text", "", one);
	if(pmsg.send() < 0 || Msg.recv() == nil)
		fatal("plumb to " + port + " and back");
	timeit("plumber, a message sent and received", plumbloop);
}

plumbloop(n: int)
{
	for(i := 0; i < n; i++)
		if(pmsg.send() < 0 || Msg.recv() == nil)
			fatal("plumb round trip");
}

# the roles

pipeecho(file: string)
{
	fd := openf(file, Sys->ORDWR);
	b := array[Sys->ATOMICIO] of byte;
	while((n := sys->read(fd, b, len b)) > 0)
		if(sys->write(fd, b, n) != n)
			break;
}

sink(file: string, total: int)
{
	fd := openf(file, Sys->ORDWR);
	b := array[Sys->ATOMICIO] of byte;
	got := 0;
	while(got < total && (n := sys->read(fd, b, len b)) > 0)
		got += n;
	sys->write(fd, one, 1);
}

srvread(d, name: string)
{
	io := sys->file2chan(d, name);
	if(io == nil)
		fatal("file2chan " + d + "/" + name + "");
	for(;;) alt {
	(nil, data, nil, wc) := <-io.write =>
		if(wc != nil)
			wc <-= (len data, nil);
	(nil, nil, nil, rc) := <-io.read =>
		if(rc != nil)
			rc <-= (one, nil);
	}
}

Qdir, Qx: con iota;

styxsrv(file: string)
{
	styx = load Styx Styx->PATH;
	styxservers = load Styxservers Styxservers->PATH;
	nametree = load Nametree Nametree->PATH;
	if(styx == nil)
		fatal("load " + Styx->PATH);
	if(styxservers == nil)
		fatal("load " + Styxservers->PATH);
	if(nametree == nil)
		fatal("load " + Nametree->PATH);
	styx->init();
	styxservers->init(styx);
	nametree->init();
	fd := openf(file, Sys->ORDWR);
	(tree, treeop) := nametree->start();
	tree.create(big Qdir, sdir(".", Sys->DMDIR|8r555, Qdir));
	tree.create(big Qdir, sdir("x", 8r444, Qx));
	(tc, srv) := Styxserver.new(fd, Navigator.new(treeop), big Qdir);
	while((tmsg := <-tc) != nil){
		pick tm := tmsg {
		Readerror =>
			break;
		Read =>
			c := srv.getfid(tm.fid);
			if(c == nil || !c.isopen)
				srv.reply(ref Rmsg.Error(tm.tag, Styxservers->Ebadfid));
			else if(int c.path == Qdir)
				srv.read(tm);
			else
				srv.reply(ref Rmsg.Read(tm.tag, one));
		* =>
			srv.default(tmsg);
		}
	}
	tree.quit();
}

sdir(name: string, perm: int, path: int): Sys->Dir
{
	d := sys->zerodir;
	d.name = name;
	d.uid = "inferno";
	d.gid = "inferno";
	d.qid.path = big path;
	if(perm & Sys->DMDIR)
		d.qid.qtype = Sys->QTDIR;
	else
		d.qid.qtype = Sys->QTFILE;
	d.mode = perm;
	return d;
}
