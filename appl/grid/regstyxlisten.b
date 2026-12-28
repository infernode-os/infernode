implement Styxlisten;

#
# Copyright © 2003 Vita Nuova Holdings Limited.  All rights reserved.
#

include "sys.m";
	sys: Sys;
include "draw.m";
include "keyring.m";
	keyring: Keyring;
include "security.m";
	auth: Auth;
include "registries.m";
	registries: Registries;
	Registry, Service, Attributes: import registries;
include "arg.m";
include "sh.m";

Styxlisten: module {
	init: fn(nil: ref Draw->Context, argv: list of string);
};

badmodule(p: string)
{
	sys->fprint(stderr(), "styxlisten: cannot load %s: %r\n", p);
	raise "fail:bad module";
}

verbose := 0;
authtimeout := 30000;
authlimit := 32;
authslots: chan of int;
authrate := 8;
ratewindow := 0;
ratecount := 0;
registered: ref Registries->Registered;

init(ctxt: ref Draw->Context, argv: list of string)
{
	sys = load Sys Sys->PATH;
	auth = load Auth Auth->PATH;
	if (auth == nil)
		badmodule(Auth->PATH);
	if ((e := auth->init()) != nil)
		error("auth init failed: " + e);
	keyring = load Keyring Keyring->PATH;
	if (keyring == nil)
		badmodule(Keyring->PATH);

	arg := load Arg Arg->PATH;
	if (arg == nil)
		badmodule(Arg->PATH);

	arg->init(argv);
	arg->setusage("styxlisten [-a alg]... [-Atsv] [-L maxauth] [-R authrate] [-T ms] [-r attr val]... [-f keyfile] address cmd [arg...]");

	algs: list of string;
	doauth := 1;
	synchronous := 0;
	trusted := 0;
	keyfile := "";
	regattrs: list of (string, string);

	while ((opt := arg->opt()) != 0) {
		case opt {
		'v' =>
			verbose = 1;
		'a' =>
			algs = arg->earg() :: algs;
		'f' =>
			keyfile = arg->earg();
			if (keyfile == nil)
				arg->usage();
			if (! (keyfile[0] == '/' || (len keyfile > 2 &&  keyfile[0:2] == "./")))
				keyfile = "/usr/" + user() + "/keyring/" + keyfile;
		't' =>
			trusted = 1;
		'T' =>
			authtimeout = int arg->earg();
			if(authtimeout < 1000)
				authtimeout = 1000;
		'L' =>
			authlimit = int arg->earg();
			if(authlimit < 1)
				arg->usage();
		'R' =>
			authrate = int arg->earg();
			if(authrate < 1)
				arg->usage();
		'r' =>
			a := arg->earg();
			v := arg->earg();
			regattrs = (a, v) :: regattrs;
		's' =>
			synchronous = 1;
		'A' =>
			doauth = 0;
		}
	}
	argv = arg->argv();
	if (len argv < 2)
		arg->usage();
	arg = nil;
	if(regattrs != nil){
		registries = load Registries Registries->PATH;
		if(registries == nil)
			badmodule(Registries->PATH);
		registries->init();
	}

	if (doauth && algs == nil)
		algs = getalgs();
	addr := netmkaddr(hd argv, "tcp", "styx");
	cmd := tl argv;

	authinfo: ref Keyring->Authinfo;
	if (doauth) {
		authslots = chan[authlimit] of int;
		if (keyfile == nil)
			keyfile = "/usr/" + user() + "/keyring/default";
		authinfo = keyring->readauthinfo(keyfile);
		if (authinfo == nil)
			error(sys->sprint("cannot read %s: %r", keyfile));
	}

	(ok, c) := sys->announce(addr);
	if (ok == -1)
		error(sys->sprint("cannot announce on %s: %r", addr));

	if(regattrs != nil){
		registry := Registry.new("/mnt/registry");
		if(registry == nil)
			registry = Registry.connect(nil, nil, nil);
		if(registry == nil)
			error(sys->sprint("cannot register: %r"));
		err: string;
		(registered, err) = registry.register(addr, Attributes.new(regattrs), 0);
		if(registered == nil)
			error("cannot register "+addr+": "+err);
	}
	# /mnt/keys is hidden from the command in a name space of the
	# listener's own, as listen(1) does: with none taken, the unmount
	# took it from whoever started the listener as well.
	if(!trusted){
		if(sys->pctl(Sys->FORKNS, nil) < 0)
			error(sys->sprint("cannot fork the name space: %r"));
		sys->unmount(nil, "/mnt/keys");	# should do for now
		# become none?
	}

	lsync := chan[1] of int;
	if(synchronous)
		listener(c, popen(ctxt, cmd, lsync), authinfo, algs, lsync);
	else
		spawn listener(c, popen(ctxt, cmd, lsync), authinfo, algs, lsync);
}

listener(c: Sys->Connection, mfd: ref Sys->FD, authinfo: ref Keyring->Authinfo, algs: list of string, lsync: chan of int)
{
	lsync <-= sys->pctl(0, nil);
	statfd := sys->open(c.dir + "/status", Sys->OREAD);
	wait := 0;
	for (;;) {
		(n, nc) := sys->listen(c);
		if (n == -1) {
			e := sys->sprint("%r");
			if(stillannounced(statfd)){
				if(wait == 0){
					sys->fprint(stderr(), "styxlisten: cannot take a call, trying again: %s\n", e);
					wait = 50;
				}
				if((wait *= 2) > 1000)
					wait = 1000;
				sys->sleep(wait);
				continue;
			}
			error("listen failed: " + e);
		}
		wait = 0;
		if (verbose)
			sys->fprint(stderr(), "styxlisten: got connection from %s",
					readfile(nc.dir + "/remote"));
		dfd := sys->open(nc.dir + "/data", Sys->ORDWR);
		if (dfd != nil) {
			if (algs == nil) {
				sync := chan of int;
				spawn exportproc(sync, mfd, nil, dfd);
				<-sync;
			} else
				if(!rateallow()) {
					nethangup(nc.cfd);
					dfd = nil;
					nc.cfd = nil;
				} else
				alt {
				authslots <-= 1 =>
					spawn authenticator(dfd, nc.cfd, authinfo, mfd, algs);
				* =>
					nethangup(nc.cfd);
					dfd = nil;
					nc.cfd = nil;
				}
		}
	}
}

# A call that cannot be taken is not the end of the service: as in
# listen(1), while the address is still announced (statfd is its status
# file, opened when it was, as there may be no descriptor for it now) the
# next is tried after a rest.
stillannounced(statfd: ref Sys->FD): int
{
	if(statfd == nil)
		return 0;
	buf := array[256] of byte;
	n := sys->pread(statfd, buf, len buf, big 0);
	if(n <= 0)
		return 0;
	(nil, f) := sys->tokenize(string buf[0:n], " \t\n");
	for(; f != nil; f = tl f)
		case hd f {
		"Announced" or "Listen" or "Open" =>
			return 1;
		}
	return 0;
}

rateallow(): int
{
	now := sys->millisec();
	if(ratecount == 0 || now < ratewindow || now-ratewindow >= 1000) {
		ratewindow = now;
		ratecount = 0;
	}
	if(ratecount >= authrate)
		return 0;
	ratecount++;
	return 1;
}

# authenticate a connection and set the user id.
authenticator(dfd, cfd: ref Sys->FD, authinfo: ref Keyring->Authinfo, mfd: ref Sys->FD, algs: list of string)
{
	# authenticate and change user id appropriately
	cancel := chan[1] of int;
	spawn authwatchdog(cancel, sys->pctl(0, nil), cfd, authtimeout);
	(fd, err) := auth->server(algs, authinfo, dfd, 1);
	cancel <-= 1;
	if (fd == nil) {
		if (verbose)
			sys->fprint(stderr(), "styxlisten: authentication failed: %s\n", err);
		return;
	}
	if (verbose)
		sys->fprint(stderr(), "styxlisten: client authenticated as %s\n", err);
	sync := chan of int;
	spawn exportproc(sync, mfd, err, dfd);
	<-sync;
}

timerproc(c: chan of int, ms: int)
{
	sys->sleep(ms);
	c <-= 1;
}

nethangup(cfd: ref Sys->FD)
{
	if(cfd != nil)
		sys->fprint(cfd, "hangup");
}

authwatchdog(cancel: chan of int, pid: int, cfd: ref Sys->FD, ms: int)
{
	tmo := chan[1] of int;
	spawn timerproc(tmo, ms);
	alt {
	<-cancel =>
		<-authslots;
		return;
	<-tmo =>
		<-authslots;
		nethangup(cfd);
		kill(pid, "kill");
	}
}

exportproc(sync: chan of int, fd: ref Sys->FD, uname: string, dfd: ref Sys->FD)
{
	sys->pctl(Sys->NEWFD | Sys->NEWNS, 2 :: fd.fd :: dfd.fd :: nil);
	fd = sys->fildes(fd.fd);
	dfd = sys->fildes(dfd.fd);
	sync <-= 1;

	# XXX unfortunately we cannot pass through the aname from
	# the original attach, an inherent shortcoming of this scheme.
	if (sys->mount(fd, nil, "/", Sys->MREPL|Sys->MCREATE, nil) == -1)
		error(sys->sprint("cannot mount for user '%s': %r\n", uname));

	sys->export(dfd, "/", Sys->EXPWAIT);
}

error(e: string)
{
	sys->fprint(stderr(), "styxlisten: %s\n", e);
	raise "fail:error";
}
	
popen(ctxt: ref Draw->Context, argv: list of string, lsync: chan of int): ref Sys->FD
{
	sync := chan of int;
	fds := array[2] of ref Sys->FD;
	sys->pipe(fds);
	spawn runcmd(ctxt, argv, fds[0], sync, lsync);
	<-sync;
	return fds[1];
}

runcmd(ctxt: ref Draw->Context, argv: list of string, stdin: ref Sys->FD,
		sync: chan of int, lsync: chan of int)
{
	# its own end of the pipe and the standard files, and nothing else,
	# as styxlisten(1) has it: with a copy of the whole table (FORKFD)
	# the command held the listener's end too, and never saw the end of
	# its input when the listener had gone
	sys->pctl(Sys->NEWFD, 0 :: 1 :: 2 :: stdin.fd :: nil);
	sys->dup(stdin.fd, 0);
	stdin = nil;
	sync <-= 0;
	sh := load Sh Sh->PATH;
	e := sh->run(ctxt, argv);
	kill(<-lsync, "kill");		# kill listener, as command has exited
	if(verbose){
		if(e != nil)
			sys->fprint(stderr(), "styxlisten: command exited with error: %s\n", e);
		else
			sys->fprint(stderr(), "styxlisten: command exited\n");
	}
}

kill(pid: int, how: string)
{
	sys->fprint(sys->open("/prog/"+string pid+"/ctl", Sys->OWRITE), "%s", how);
}

user(): string
{
	if ((s := readfile("/dev/user")) == nil)
		return "none";
	return s;
}

readfile(f: string): string
{
	fd := sys->open(f, sys->OREAD);
	if(fd == nil)
		return nil;

	buf := array[1024] of byte;
	n := sys->read(fd, buf, len buf);
	if(n < 0)
		return nil;

	return string buf[0:n];	
}

getalgs(): list of string
{
	return "aes_256_gcm" :: nil;
}

stderr(): ref Sys->FD
{
	return sys->fildes(2);
}

netmkaddr(addr, net, svc: string): string
{
	if(net == nil)
		net = "net";
	(n, nil) := sys->tokenize(addr, "!");
	if(n <= 1){
		if(svc== nil)
			return sys->sprint("%s!%s", net, addr);
		return sys->sprint("%s!%s!%s", net, addr, svc);
	}
	if(svc == nil || n > 2)
		return addr;
	return sys->sprint("%s!%s", addr, svc);
}
