implement Styxmon;

include "sys.m";
	sys: Sys;
include "draw.m";
include "styx.m";
	styx: Styx;
	Tmsg, Rmsg: import styx;
include "sh.m";
include "arg.m";

Styxmon: module {
	init: fn(nil: ref Draw->Context, argv: list of string);
};

# the size of a message is the two ends' to agree: more than the kernel's mount offers
Maxmsg: con 128*1024+Styx->IOHDRSZ;

badmod(p: string)
{
	sys->fprint(sys->fildes(2), "styxmon: cannot load %s: %r\n", p);
	raise "fail:bad module";
}

tonly := 0;
ronly := 0;
init(ctxt: ref Draw->Context, argv: list of string)
{
	sys = load Sys Sys->PATH;
	styx = load Styx Styx->PATH;
	if(styx == nil)
		badmod(Styx->PATH);
	styx->init();
	arg := load Arg Arg->PATH;
	if(arg == nil)
		badmod(Arg->PATH);
	arg->init(argv);
	arg->setusage("styxmon [-rt] cmd [arg...]");
	while((opt := arg->opt()) != 0){
		case opt{
		'r' =>
			ronly = 1;
		't' =>
			tonly = 1;
		* =>
			arg->usage();
		}
	}
	argv = arg->argv();
	if(argv == nil)
		arg->usage();
	fd0 := sys->fildes(0);
	fd1 := popen(ctxt, argv);
	sync := chan of int;
	spawn msgtx(fd0, fd1, sync, "tmsg", tonly || !ronly);
	<-sync;
	spawn msgtx(fd1, fd0, sync, "rmsg", ronly || !tonly);
	<-sync;
}

msgtx(f0, f1: ref Sys->FD, sync: chan of int, what: string, show: int)
{
	sys->pctl(Sys->NEWFD|Sys->NEWNS, 2 :: f0.fd :: f1.fd :: nil);
	sync <-= 1;
	f0 = sys->fildes(f0.fd);
	f1 = sys->fildes(f1.fd);
	stderr := sys->fildes(2);
	for (;;) {
		(d, err) := styx->readmsg(f0, Maxmsg);
		if(d == nil){
			if(err != nil)
				sys->fprint(stderr, "styxmon: error from %s: %s\n", what, err);
			else
				sys->fprint(stderr, "styxmon: eof from %s\n", what);
			# end of file to the other side: the other process has it open too
			put(f1, array[0] of byte);
			exit;
		}
		if(show){
			n: int;
			text := "";
			if(styx->istmsg(d)){
				m: ref Tmsg;
				(n, m) = Tmsg.unpack(d);
				if(m != nil)
					text = m.text();
			}else{
				m: ref Rmsg;
				(n, m) = Rmsg.unpack(d);
				if(m != nil)
					text = m.text();
			}
			if(n != len d)
				sys->fprint(stderr, "styxmon: %s message error (%d/%d) %s\n", what, n, len d, text);
			else
				sys->fprint(stderr, "%s\n", text);
		}
		if(put(f1, d) != len d){
			sys->fprint(stderr, "styxmon: cannot pass on %s: %r\n", what);
			put(f0, array[0] of byte);
			exit;
		}
	}
}

put(fd: ref Sys->FD, d: array of byte): int
{
	{
		return sys->write(fd, d, len d);
	}exception e{
	"write on closed pipe" =>
		sys->werrstr(e);
		return -1;
	}
}

popen(ctxt: ref Draw->Context, argv: list of string): ref Sys->FD
{
	sync := chan of int;
	fds := array[2] of ref Sys->FD;
	sys->pipe(fds);
	spawn runcmd(ctxt, argv, fds[0], sync);
	<-sync;
	return fds[1];
}

runcmd(ctxt: ref Draw->Context, argv: list of string, stdin: ref Sys->FD, sync: chan of int)
{
	sys->pctl(Sys->FORKFD, nil);
	sys->dup(stdin.fd, 0);
	stdin = nil;
	sync <-= 0;
	sh := load Sh Sh->PATH;
	sh->run(ctxt, argv);
}
