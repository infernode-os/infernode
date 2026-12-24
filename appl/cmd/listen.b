implement Listen;
include "sys.m";
	sys: Sys;
include "draw.m";
include "arg.m";
include "keyring.m";
	keyring: Keyring;
include "security.m";
	auth: Auth;
include "sh.m";
	sh: Sh;
	Context: import sh;

Listen: module {
	init: fn(nil: ref Draw->Context, argv: list of string);
};

badmodule(p: string)
{
	sys->fprint(stderr(), "listen: cannot load %s: %r\n", p);
	raise "fail:bad module";
}

serverkey: ref Keyring->Authinfo;
verbose := 0;
authtimeout := 30000;
authlimit := 32;
authslots: chan of int;
authrate := 8;
ratewindow := 0;
ratecount := 0;

#
# Pre-auth slots per source address (#729). authslots bounds how many
# handshakes are in flight in all; without a per-source bound one host
# could open authlimit silent connections and hold every slot until the
# auth timeout, locking everyone else out. A source at perlimit has its
# next connection hung up at once, so it holds at most perlimit of the
# slots and the rest stay available. -P 0 turns the bound off.
#
perlimit := 4;
Srccount: adt {
	host:	string;
	n:	int;
};
srccounts: list of ref Srccount;
srclock: chan of int;

srcacquire(host: string): int
{
	srclock <-= 1;
	for(l := srccounts; l != nil; l = tl l)
		if((hd l).host == host){
			if(perlimit > 0 && (hd l).n >= perlimit){
				<-srclock;
				return 0;
			}
			(hd l).n++;
			<-srclock;
			return 1;
		}
	srccounts = ref Srccount(host, 1) :: srccounts;
	<-srclock;
	return 1;
}

srcrelease(host: string)
{
	srclock <-= 1;
	nl: list of ref Srccount;
	for(l := srccounts; l != nil; l = tl l){
		c := hd l;
		if(c.host == host)
			c.n--;
		if(c.n > 0)
			nl = c :: nl;
	}
	srccounts = nl;
	<-srclock;
}

# the host part of /net/tcp/N/remote ("10.0.2.2!40312\n")
srchost(dir: string): string
{
	(nil, f) := sys->tokenize(readfile(dir + "/remote"), "!\n");
	if(f == nil)
		return "?";
	return hd f;
}

init(drawctxt: ref Draw->Context, argv: list of string)
{
	sys = load Sys Sys->PATH;
	keyring = load Keyring Keyring->PATH;
	auth = load Auth Auth->PATH;
	if (auth == nil)
		badmodule(Auth->PATH);
	sh = load Sh Sh->PATH;
	if (sh == nil)
		badmodule(Sh->PATH);
	arg := load Arg Arg->PATH;
	if (arg == nil)
		badmodule(Arg->PATH);
	auth->init();
	algs: list of string;
	arg->init(argv);
	keyfile: string;
	initscript: string;
	doauth := 1;
	synchronous := 0;
	trusted := 0;
	arg->setusage("listen [-i {initscript}] [-Ast] [-L maxauth] [-P persource] [-R authrate] [-T ms] [-k keyfile] [-a alg]... addr command [arg...]");
	while ((opt := arg->opt()) != 0) {
		case opt {
		'a' =>
			algs = arg->earg() :: algs;
		'A' =>
			doauth = 0;
		'f' or
		'k' =>
			keyfile = arg->earg();
			if (keyfile == nil)
				arg->usage();	# -k '' indexed an empty string
			if (! (keyfile[0] == '/' || (len keyfile > 2 &&  keyfile[0:2] == "./")))
				keyfile = "/usr/" + user() + "/keyring/" + keyfile;
		'i' =>
			initscript = arg->earg();
		'v' =>
			verbose = 1;
		's' =>
			synchronous = 1;
		't' =>
			trusted = 1;
		'T' =>
			authtimeout = number(arg->earg(), 0);
			if(authtimeout < 1000)
				authtimeout = 1000;
		'L' =>
			authlimit = number(arg->earg(), 1);
		'R' =>
			authrate = number(arg->earg(), 1);
		'P' =>
			perlimit = number(arg->earg(), 0);
		* =>
			arg->usage();
		}
	}
	# -A with an algorithm asked for both ways at once, and the -a won
	# without a word: the listener authenticated (styxlisten refused)
	if (!doauth && algs != nil) {
		sys->fprint(stderr(), "listen: -A (no authentication) and -a (the algorithm of an authenticated connection) contradict each other\n");
		raise "fail:usage";
	}
	if (doauth && algs == nil)
		algs = "aes_256_gcm" :: nil;
	if (doauth && algs == nil) {
		sys->fprint(stderr(), "listen: authentication requested, but no SSL algorithms are available\n");
		raise "fail:no auth algorithms";
	}
	# What is hidden from the command below (the key file, /mnt/keys)
	# is hidden in a name space of the listener's own.  With -A there
	# was none, and the unmount took /mnt/keys from whoever started
	# the listener as well.
	if(!trusted && sys->pctl(Sys->FORKNS, nil) < 0) {
		sys->fprint(stderr(), "listen: cannot fork key namespace: %r\n");
		raise "fail:key namespace";
	}
	if (algs != nil) {
		checkalgs(algs);
		warnuser();
		authslots = chan[authlimit] of int;
		srclock = chan[1] of int;
		if (keyfile == nil)
			keyfile = "/usr/" + user() + "/keyring/default";
		# Keep key masking private to this listener.  Children need the
		# in-memory Authinfo, never the credential file itself.
		serverkey = keyring->readauthinfo(keyfile);
		if (serverkey == nil) {
			sys->fprint(stderr(), "listen: cannot read %s: %r\n", keyfile);
			raise "fail:bad keyfile";
		}
		if(!trusted && sys->bind("/dev/null", keyfile, Sys->MREPL) < 0) {
			sys->fprint(stderr(), "listen: cannot hide %s: %r\n", keyfile);
			raise "fail:exposed keyfile";
		}
	}
	if(!trusted){
		sys->unmount(nil, "/mnt/keys");	# should do for now
		# become none?
	}

	argv = arg->argv();
	n := len argv;
	if (n < 2)
		arg->usage();
	arg = nil;

	sync := chan[1] of string;
	spawn listen(drawctxt, hd argv, tl argv, algs,  initscript, sync);
	e := <-sync;
	if(e != nil)
		raise "fail:" + e;
	if(synchronous){
		e = <-sync;
		if(e != nil)
			raise "fail:" + e;
	}
}

listen(drawctxt: ref Draw->Context, addr: string, argv: list of string,
		algs: list of string, initscript: string, sync: chan of string)
{
	{
		listen1(drawctxt, addr, argv, algs, initscript, sync);
	} exception e {
	"fail:*" =>
		sync <-= e[5:];
	"*" =>
		# whoever started this waits to hear how it went
		sys->fprint(stderr(), "listen: %s\n", e);
		sync <-= e;
	}
}

listen1(drawctxt: ref Draw->Context, addr: string, argv: list of string,
		algs: list of string, initscript: string, sync: chan of string)
{
	sys->pctl(Sys->FORKFD, nil);

	ctxt := Context.new(drawctxt);
	(ok, acon) := sys->announce(addr);
	if (ok == -1) {
		sys->fprint(stderr(), "listen: failed to announce on '%s': %r\n", addr);
		sync <-= "cannot announce";
		exit;
	}
	ctxt.set("user", nil);
	if (initscript != nil) {
		ctxt.setlocal("net", ref Sh->Listnode(nil, acon.dir) :: nil);
		ctxt.run(ref Sh->Listnode(nil, initscript) :: nil, 0);
		initscript = nil;
	}

	# make sure the shell command is parsed only once.
	cmd := sh->stringlist2list(argv);
	if((hd argv) != nil && (hd argv)[0] == '{'){
		(c, e) := sh->parse(hd argv);
		if(c == nil){
			sys->fprint(stderr(), "listen: %s\n", e);
			sync <-= "parse error";
			exit;
		}
		cmd = ref Sh->Listnode(c, hd argv) :: tl cmd;
	}

	sync <-= nil;
	listench := chan of (int, Sys->Connection);
	spawn listener(listench, acon, addr);
	for (;;) {
		alt {
		(lok, c) := <-listench =>
			if (lok == -1){
				sync <-= "listen";
				exit;
			}
			if (algs != nil) {
				alt {
				authslots <-= 1 =>
					host := srchost(c.dir);
					if(!srcacquire(host)) {
						<-authslots;
						if(verbose)
							sys->fprint(stderr(), "listen: pre-auth limit per source (%d) reached for %s on %s\n", perlimit, host, addr);
						nethangup(c.cfd);
						c.dfd = c.cfd = nil;
					} else if(!rateallow(host)) {
						srcrelease(host);
						<-authslots;
						if(verbose)
							sys->fprint(stderr(), "listen: pre-auth rate limit reached on %s for %s\n", addr, host);
						nethangup(c.cfd);
						c.dfd = c.cfd = nil;
					} else {
						spawn authenticatedcommand(c, algs, addr, ctxt, cmd, host);
						# the connection is the child's now: holding
						# its fds here kept it open after the session
						c.dfd = c.cfd = nil;
					}
				* =>
					if(verbose)
						sys->fprint(stderr(), "listen: pre-auth limit reached on %s\n", addr);
					nethangup(c.cfd);
					c.dfd = c.cfd = nil;
				}
				continue;
			}
			# A process of its own, as an authenticated connection
			# has: run here, the command held the listener, and a
			# connection arriving while it ran was not taken until
			# it ended. One idle client kept every other waiting
			# (a soak's sink stalled behind connections held open).
			spawn plaincommand(c, ctxt, cmd);
			c.dfd = c.cfd = nil;
		}
	}
}

plaincommand(c: Sys->Connection, ctxt: ref Context, cmd: list of ref Sh->Listnode)
{
	# the connection's files alone, and the Context copied here, for
	# the reasons given in authenticatedcommand
	keep := 0 :: 1 :: 2 :: c.dfd.fd :: nil;
	if(c.cfd != nil)
		keep = c.cfd.fd :: keep;
	sys->pctl(Sys->NEWFD, keep);
	ctxt = ctxt.copy(1);
	ctxt.set("net", ref Sh->Listnode(nil, c.dir) :: nil);
	sys->dup(c.dfd.fd, 0);
	sys->dup(c.dfd.fd, 1);
	c.dfd = c.cfd = nil;
	ctxt.run(cmd, 0);
}

# One address may start at most half of a second's exchanges (and
# always one): the budget was one count for every caller, so eight
# connections a second from one address, each within its own limit of
# exchanges in flight, used all of it and every other caller was hung
# up.  Called only by the listener's own process.
Srcrate: adt {
	host:	string;
	n:	int;
};
srcrates: list of ref Srcrate;

rateallow(host: string): int
{
	now := sys->millisec();
	if(ratecount == 0 || now < ratewindow || now-ratewindow >= 1000) {
		ratewindow = now;
		ratecount = 0;
		srcrates = nil;
	}
	if(ratecount >= authrate)
		return 0;
	share := (authrate+1)/2;
	sr: ref Srcrate;
	for(l := srcrates; l != nil; l = tl l)
		if((hd l).host == host)
			sr = hd l;
	if(sr == nil){
		sr = ref Srcrate(host, 0);
		srcrates = sr :: srcrates;
	}
	if(sr.n >= share)
		return 0;
	sr.n++;
	ratecount++;
	return 1;
}

listener(listench: chan of (int, Sys->Connection), c: Sys->Connection, addr: string)
{
	statfd := sys->open(c.dir + "/status", Sys->OREAD);
	wait := 0;
	for (;;) {
		(ok, nc) := sys->listen(c);
		if (ok == -1) {
			e := sys->sprint("%r");
			if (!stillannounced(statfd)) {
				sys->fprint(stderr(), "listen: listen error on '%s': %s\n", addr, e);
				listench <-= (-1, nc);
				exit;
			}
			if (wait == 0) {
				sys->fprint(stderr(), "listen: cannot take a call on '%s', trying again: %s\n", addr, e);
				wait = 50;
			}
			if ((wait *= 2) > 1000)
				wait = 1000;
			sys->sleep(wait);
			continue;
		}
		wait = 0;
		if (verbose)
			sys->fprint(stderr(), "listen: got connection on %s from %s",
					addr, readfile(nc.dir + "/remote"));
		nc.dfd = sys->open(nc.dir + "/data", Sys->ORDWR);
		if (nc.dfd == nil)
			sys->fprint(stderr(), "listen: cannot open %s: %r\n", nc.dir + "/data");
		else{
			if(nc.cfd != nil)
				sys->fprint(nc.cfd, "keepalive");
			listench <-= (ok, nc);
		}
		# nor here, while the next listen blocks
		nc.dfd = nc.cfd = nil;
	}
}

authenticatedcommand(c: Sys->Connection, algs: list of string, addr: string,
		ctxt: ref Context, cmd: list of ref Sh->Listnode, host: string)
{
	# A table of its own with only the connection's files in it: the
	# dups onto 0 and 1 below went into the table it shared with the
	# listener, which then held the connection open until the next one
	# replaced it; and a copy of the listener's (FORKFD) held its
	# announcement's ctl and listen files, so a connection that outlived
	# its listen kept the address, and a listen started again on it was
	# refused ("address in use") until that connection ended.
	keep := 0 :: 1 :: 2 :: c.dfd.fd :: nil;
	if(c.cfd != nil)
		keep = c.cfd.fd :: keep;
	sys->pctl(Sys->NEWFD, keep);
	# The copy is made here, in the connection's own process: a
	# Context's wait file is that of the process that copies it.  Made
	# in the listener, every connection's shell waited for its command
	# on the listener's wait file, never saw it end, and kept the
	# connection open, so a cpu(1) session never ended (#732).
	ctxt = ctxt.copy(1);
	err: string;
	cancel := chan[1] of int;
	decided := chan[1] of int;
	spawn authwatchdog(cancel, decided, sys->pctl(0, nil), c.cfd, authtimeout, host);
	# A process group and a name space of its own, taken before
	# auth->server makes this process the caller's: a Prog's ctl kills
	# its process group (killgrp) and sets the mode of every Prog's
	# files in its name space (prog(3)), and the caller, in the
	# listener's, ended the listener and whoever started it with a
	# write to the ctl of this process, which was the caller's own.
	# The kernel now refuses both to a user who is not the host owner;
	# this keeps the caller's processes apart from the listener's
	# anyway, and what the command binds out of the listener's name
	# space.  After the watchdog is started: it and its timer are the
	# listener's, and stay in its group.
	sys->pctl(Sys->NEWPGRP|Sys->FORKNS, nil);
	(c.dfd, err) = auth->server(algs, serverkey, c.dfd, 1);
	alt {
	decided <-= 1 =>
		;
	* =>
		return;	# the deadline came first: the watchdog has hung up
	}
	cancel <-= 1;
	if (c.dfd == nil) {
		sys->fprint(stderr(), "listen: auth on %s failed: %s\n", addr, err);
		return;
	}
	if (verbose)
		sys->fprint(stderr(), "listen: authenticated on %s as %s\n", addr, err);
	ctxt.set("user", sh->stringlist2list(err :: nil));
	ctxt.set("net", ref Sh->Listnode(nil, c.dir) :: nil);
	sys->dup(c.dfd.fd, 0);
	sys->dup(c.dfd.fd, 1);
	c.dfd = c.cfd = nil;
	ctxt.run(cmd, 0);
}

timerproc(c: chan of int, ms: int)
{
	# it only sleeps: holding the connection's fd table here kept the
	# connection open for the whole auth timeout after a session ended
	sys->pctl(Sys->NEWFD, nil);
	sys->sleep(ms);
	c <-= 1;
}

nethangup(cfd: ref Sys->FD)
{
	if(cfd != nil)
		sys->fprint(cfd, "hangup");
}

kill(pid: int, how: string)
{
	if(pid <= 0)
		return;
	fd := sys->open("/prog/" + string pid + "/ctl", Sys->OWRITE);
	if(fd != nil)
		sys->fprint(fd, "%s", how);
}

authwatchdog(cancel, decided: chan of int, pid: int, cfd: ref Sys->FD, ms: int, host: string)
{
	tmo := chan[1] of int;
	spawn timerproc(tmo, ms);
	alt {
	<-cancel =>
		<-authslots;
		srcrelease(host);
		return;
	<-tmo =>
		# with both ready alt takes either: an exchange that ended at
		# its deadline was killed all the same.  Whichever of the two
		# puts its word in decided first has the connection.
		alt {
		decided <-= 1 =>
			<-authslots;
			srcrelease(host);
			nethangup(cfd);
			kill(pid, "kill");
			sys->fprint(stderr(), "listen: auth with %s not finished in %d ms: hung up\n", host, ms);
		* =>
			<-cancel;
			<-authslots;
			srcrelease(host);
		}
	}
}

# A call that cannot be taken is not the end of the service.  While the
# address is still announced (statfd is its status file, opened when it
# was, as there may be no descriptor for it now) the next is tried after
# a rest, longer each time up to a second, and what is wrong is said
# once.  Whoever could open connections until the system had no
# descriptors left ended the listener for good, for everybody.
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

# an option's number: int alone took "x" for 0, which for -P is no limit
number(s: string, least: int): int
{
	n := big 0;
	for(i := 0; i < len s && s[i] >= '0' && s[i] <= '9' && n <= big 16r7fffffff; i++)
		n = n * big 10 + big (s[i] - '0');
	if(s == nil || i < len s || n < big least || n > big 16r7fffffff){
		sys->fprint(stderr(), "%s: %#q: not a number from %d to %d\n", PROG, s, least, 16r7fffffff);
		raise "fail:usage";
	}
	return int n;
}

stderr(): ref Sys->FD
{
	return sys->fildes(2);
}

user(): string
{
	u := readfile("/dev/user");
	if (u == nil)
		return "nobody";
	return u;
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

PROG: con "listen";

# The algorithms a listener is given are checked when it starts, not at
# each call.  A name ssl(3) does not have (a mistyped one; the rc4_256
# and sha1 of old scripts) was passed on as it was, and a list of such
# names let a caller that named nothing have a clear session.  "none"
# may stand beside an algorithm: each caller's choice is confirmed under
# the secret the two ends authenticated with and is part of the keys
# (security-auth(2)), so nobody on the path can change it.  (While the
# choice went in clear that mixture needed -M; the option is gone.)
checkalgs(algs: list of string)
{
	known := getalgs();
	bad := "";
	for(l := algs; l != nil; l = tl l){
		a := hd l;
		if(a != "none" && a != "clear" && !member(a, known))
			bad += " " + a;
	}
	if(bad != nil){
		have := "";
		for(; known != nil; known = tl known)
			have += " " + hd known;
		sys->fprint(stderr(), "%s: -a:%s: not an algorithm of ssl(3), which has:%s\n", PROG, bad, have);
		raise "fail:bad algorithm";
	}
}

# Each caller is to run as itself: Auth->server writes the caller's name
# to /dev/user, which the system takes only from the host owner.  A
# listener started by anyone else serves every caller under its own
# name, with its own rights to files; it said nothing of it.
warnuser()
{
	me := readfile("/dev/user");
	owner := readfile("/dev/hostowner");
	if(owner != nil && me != owner)
		sys->fprint(stderr(), "%s: running as %s, not the host owner %s: cannot become the callers it authenticates, so each is served as %s\n", PROG, me, owner, me);
}

member(s: string, l: list of string): int
{
	for(; l != nil; l = tl l)
		if(hd l == s)
			return 1;
	return 0;
}

getalgs(): list of string
{
	sslctl := readfile("#D/clone");
	if (sslctl == nil) {
		sslctl = readfile("#D/ssl/clone");
		if (sslctl == nil)
			return nil;
		sslctl = "#D/ssl/" + sslctl;
	} else
		sslctl = "#D/" + sslctl;
	(nil, algs) := sys->tokenize(readfile(sslctl + "/encalgs") + " " + readfile(sslctl + "/hashalgs"), " \t\n");
	# Plaintext is an explicit policy (-A, or -a none), never an
	# authenticated default.  auth->server requires a client to choose both
	# an encryption and an integrity algorithm when both classes are offered.
	return algs;
}
