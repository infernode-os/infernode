implement WebfsFuzz;

#
# webfs_fuzz - grind webfs(4) as a page's fetchers do, all at once and
# badly, and see that it still serves: tools/webfs-fuzz runs it against
# tests/host/webfs/hostile.py.
#
#	webfs_fuzz [-s seed] [-t secs] [-w workers] [-m mnt] base
#
# base is the hostile server's address (http://127.0.0.1:port).  Each
# worker, for secs seconds, does one thing after another chosen by the
# seed:
#
#	a good fetch (a length, chunks, gzip, redirects, slowly, no
#	length), read in pieces of random size, every byte checked; a POST
#	whose body, written in pieces, is given back and checked;
#	a bad one (cut short, hung up on, a chunk that is no number, a
#	redirect to itself, 300 headers, an error status), which may fail
#	but must answer;
#	one that never answers, or stops half way, given up on (its
#	reader killed) after a random time;
#	a connection made and never opened; a ctl written and its body
#	never read; a ctl written, then its body a while later;
#	the connection's other files read in any order; the directory
#	listed; things written to ctl that it should refuse.
#
# A killer kills a worker in the middle of whatever it is doing every
# so often, and another starts in its place.
#
# It fails on a good fetch with a wrong byte or length, an operation
# that should answer and does not within Deadline, and at the end, with
# the workers gone, if webfs does not make a connection and fetch a
# hundred bodies right, each within Deadline.
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "arg.m";

WebfsFuzz: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

Deadline: con 30*1000;

web := "/mnt/web";
base: string;
fails := 0;
ops := 0;
goods := 0;
stderr: ref Sys->FD;

# each worker its own generator, so a seed says what each does
Rng: adt {
	x:	int;
	next:	fn(r: self ref Rng, n: int): int;
};

Rng.next(r: self ref Rng, n: int): int
{
	r.x = r.x * 1103515245 + 12345;
	v := (r.x >> 8) & 16r7FFFFF;
	if(n <= 0)
		return v;
	return v % n;
}

fail(s: string)
{
	fails++;
	sys->print("webfs-fuzz: FAIL %s\n", s);
}

clone(): int
{
	fd := sys->open(web + "/clone", Sys->OREAD);
	if(fd == nil)
		return -1;
	buf := array[32] of byte;
	n := sys->read(fd, buf, len buf);
	if(n <= 0)
		return -1;
	return int string buf[0:n];
}

ctl(id: int, s: string): int
{
	fd := sys->open(sys->sprint("%s/%d/ctl", web, id), Sys->OWRITE);
	if(fd == nil)
		return -1;
	b := array of byte s;
	return sys->write(fd, b, len b);
}

readfile(name: string): string
{
	fd := sys->open(name, Sys->OREAD);
	if(fd == nil)
		return nil;
	buf := array[8192] of byte;
	n := sys->read(fd, buf, len buf);
	if(n <= 0)
		return "";
	return string buf[0:n];
}

# the body of connection id, read in pieces; (bytes, nil) or (nil, why)
readbody(id: int, r: ref Rng): (array of byte, string)
{
	fd := sys->open(sys->sprint("%s/%d/body", web, id), Sys->OREAD);
	if(fd == nil)
		return (nil, sys->sprint("open body: %r"));
	all := array[0] of byte;
	for(;;) {
		buf := array[1 + r.next(16384)] of byte;
		n := sys->read(fd, buf, len buf);
		if(n < 0)
			return (nil, sys->sprint("read body: %r"));
		if(n == 0)
			break;
		a := array[len all + n] of byte;
		a[0:] = all;
		a[len all:] = buf[0:n];
		all = a;
	}
	return (all, nil);
}

# a body of n bytes as hostile.py makes it
right(b: array of byte, n: int): string
{
	if(len b != n)
		return sys->sprint("%d bytes, not %d", len b, n);
	for(i := 0; i < n; i++)
		if(int b[i] != ((i * 7 + n) & 255))
			return sys->sprint("byte %d of %d is %d, not %d", i, n, int b[i], (i * 7 + n) & 255);
	return nil;
}

# One good fetch, checked.  nil, or what was wrong.
good(r: ref Rng): string
{
	n := r.next(3000);
	if(r.next(6) == 0)
		n = r.next(300000);
	path: string;
	case r.next(7) {
	0 =>	path = sys->sprint("/chunked/%d", n);
	1 =>	path = sys->sprint("/gzip/%d", n);
	2 =>	path = sys->sprint("/redir/%d/%d", 1 + r.next(4), n);
	3 =>	path = sys->sprint("/slow/%d", n);
	4 =>	path = sys->sprint("/nolen/%d", n);
	* =>	path = sys->sprint("/ok/%d", n);
	}
	id := clone();
	if(id <= 0)
		return sys->sprint("%s: clone: %r", path);
	if(ctl(id, "url " + base + path) < 0)
		return sys->sprint("%s: connection %d: writing its url: %r", path, id);
	if(r.next(4) == 0)
		sys->sleep(r.next(200));
	(b, err) := readbody(id, r);
	if(err != nil)
		return sys->sprint("%s: connection %d: %s (status %s)", path, id, err, readfile(sys->sprint("%s/%d/status", web, id)));
	if((e := right(b, n)) != nil)
		return sys->sprint("%s: connection %d: %s", path, id, e);
	st := readfile(sys->sprint("%s/%d/status", web, id));
	if(len st < 3 || st[0:3] != "200")
		return sys->sprint("%s: connection %d: status %q", path, id, st);
	return nil;
}

# a POST: the body of n bytes written to postbody in pieces, and given back
post(r: ref Rng): string
{
	n := r.next(5000);
	if(r.next(5) == 0)
		n = r.next(200000);
	id := clone();
	if(id <= 0)
		return sys->sprint("post: clone: %r");
	if(ctl(id, "url " + base + "/echo") < 0 || ctl(id, "method POST") < 0)
		return sys->sprint("post: connection %d: its ctl: %r", id);
	b := array[n] of byte;
	for(i := 0; i < n; i++)
		b[i] = byte (i * 7 + n);
	fd := sys->open(sys->sprint("%s/%d/postbody", web, id), Sys->OWRITE);
	if(fd == nil)
		return sys->sprint("post: connection %d: open postbody: %r", id);
	for(o := 0; o < n; ) {
		m := 1 + r.next(8192);
		if(m > n - o)
			m = n - o;
		if(sys->write(fd, b[o:o+m], m) != m)
			return sys->sprint("post: connection %d: writing %d of %d at %d: %r", id, m, n, o);
		o += m;
	}
	fd = nil;
	(got, err) := readbody(id, r);
	if(err != nil)
		return sys->sprint("post of %d: connection %d: %s", n, id, err);
	if((e := right(got, n)) != nil)
		return sys->sprint("post of %d: connection %d: given back %s", n, id, e);
	return nil;
}

# a fetch that may fail, but answers
bad(r: ref Rng): string
{
	path: string;
	case r.next(6) {
	0 =>	path = sys->sprint("/trunc/%d", 2 + r.next(50000));
	1 =>	path = "/reset";
	2 =>	path = "/badchunk";
	3 =>	path = "/loop";
	4 =>	path = "/bighdr";
	* =>	path = sys->sprint("/status/%d", 400 + r.next(200));
	}
	id := clone();
	if(id <= 0)
		return sys->sprint("%s: clone: %r", path);
	if(ctl(id, "url " + base + path) < 0)
		return sys->sprint("%s: connection %d: writing its url: %r", path, id);
	readbody(id, r);
	readfile(sys->sprint("%s/%d/status", web, id));
	return nil;
}

# what does not answer: its reader is killed by its caller
never(r: ref Rng, pidc: chan of int)
{
	pidc <-= sys->pctl(0, nil);
	path := "/hang";
	if(r.next(2) == 0)
		path = sys->sprint("/stall/%d", 2 + r.next(50000));
	id := clone();
	if(id <= 0 || ctl(id, "url " + base + path) < 0)
		return;
	readbody(id, r);
}

# everything else, none of which may wait
other(r: ref Rng): string
{
	case r.next(7) {
	0 =>
		clone();	# and nothing more
	1 =>
		id := clone();
		if(id > 0)
			ctl(id, sys->sprint("url %s/ok/%d", base, r.next(1000)));	# and its body never read
	2 =>
		id := clone();
		if(id <= 0)
			break;
		d := sys->sprint("%s/%d/", web, id);
		names := array[] of {"status", "contenttype", "url", "header", "parsed/host", "parsed/path", "ctl"};
		for(i := 0; i < 4; i++)
			readfile(d + names[r.next(len names)]);
	3 =>
		fd := sys->open(web, Sys->OREAD);
		if(fd != nil)
			for(;;) {
				(n, nil) := sys->dirread(fd);
				if(n <= 0)
					break;
			}
	4 =>
		id := clone();
		if(id <= 0)
			break;
		junk := array[] of {"", "url", "url ", "url not a url", "url http://", "url http://127.0.0.1:1/", "method", "method \n\n", "header", "header no colon", "header X: " , "types", "cookies maybe", "nonsense here", "url file:///etc/passwd"};
		for(i := 0; i < 3; i++)
			ctl(id, junk[r.next(len junk)]);
		h := "header X-Long: ";
		for(i = 0; i < 12; i++)
			h += h[15:] + "abcdefghijklmnopqrstuvwxyz";
		if(r.next(3) == 0)
			ctl(id, h);
	5 =>
		# a connection that is not there
		readfile(sys->sprint("%s/%d/status", web, 900000 + r.next(1000)));
		ctl(900000 + r.next(1000), "url " + base + "/ok/1");
	* =>
		# a second url on a connection that has fetched
		id := clone();
		if(id <= 0)
			break;
		n := r.next(2000);
		if(ctl(id, sys->sprint("url %s/ok/%d", base, n)) < 0)
			break;
		readbody(id, r);
		m := r.next(2000);
		if(ctl(id, sys->sprint("url %s/chunked/%d", base, m)) < 0)
			return sys->sprint("connection %d: a second url: %r", id);
		(b, err) := readbody(id, r);
		if(err != nil)
			return sys->sprint("connection %d: the second body: %s", id, err);
		if((e := right(b, m)) != nil)
			return sys->sprint("connection %d: the second body: %s", id, e);
	}
	return nil;
}

Res: adt {
	what:	string;
	err:	string;
};

doop(kind: int, r: ref Rng, res: chan of ref Res, pidc: chan of int)
{
	pidc <-= sys->pctl(0, nil);
	what, err: string;
	case kind {
	0 =>
		what = "a good fetch";
		if(r.next(8) == 0)
			err = post(r);
		else
			err = good(r);
	1 =>
		what = "a bad fetch";
		err = bad(r);
	* =>
		what = "an odd use";
		err = other(r);
	}
	res <-= ref Res(what, err);
}

timer(c: chan of int, ms: int, pidc: chan of int)
{
	pidc <-= sys->pctl(0, nil);
	sys->sleep(ms);
	c <-= 1;
}

kill(pid: int)
{
	fd := sys->open(sys->sprint("/prog/%d/ctl", pid), Sys->OWRITE);
	if(fd != nil)
		sys->fprint(fd, "kill");
}

# an operation that must answer by Deadline
checked(kind: int, r: ref Rng): int
{
	res := chan[1] of ref Res;
	late := chan[1] of int;
	pidc := chan of int;
	spawn doop(kind, r, res, pidc);
	op := <-pidc;
	spawn timer(late, Deadline, pidc);
	tp := <-pidc;
	alt {
	x := <-res =>
		kill(tp);
		if(x.err != nil) {
			fail(x.what + ": " + x.err);
			return 0;
		}
		if(kind == 0)
			goods++;
	<-late =>
		fail(sys->sprint("an operation (kind %d) had not answered in %d s", kind, Deadline/1000));
		kill(op);
		return 0;
	}
	return 1;
}

worker(n, seed, until: int, donec: chan of int, pidc: chan of int)
{
	pidc <-= sys->pctl(0, nil);
	r := ref Rng(seed * 7919 + n * 104729 + 1);
	while(sys->millisec() - until < 0) {
		ops++;
		k := r.next(20);
		if(k < 9)
			checked(0, r);
		else if(k < 13)
			checked(1, r);
		else if(k < 15) {
			pc := chan of int;
			spawn never(r, pc);
			p := <-pc;
			sys->sleep(r.next(1500));
			kill(p);
		} else
			checked(2, r);
	}
	donec <-= n;
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	stderr = sys->fildes(2);
	arg := load Arg Arg->PATH;
	seed := 1;
	secs := 20;
	nw := 12;
	arg->init(args);
	arg->setusage("webfs_fuzz [-s seed] [-t secs] [-w workers] [-m mnt] base");
	while((c := arg->opt()) != 0)
		case c {
		's' =>	seed = int arg->earg();
		't' =>	secs = int arg->earg();
		'w' =>	nw = int arg->earg();
		'm' =>	web = arg->earg();
		* =>	arg->usage();
		}
	args = arg->argv();
	if(len args != 1)
		arg->usage();
	base = hd args;

	# it serves at all
	r0 := ref Rng(seed);
	if((e := good(r0)) != nil) {
		sys->print("webfs-fuzz: FAIL before anything: %s\n", e);
		raise "fail:webfs";
	}

	until := sys->millisec() + secs * 1000;
	donec := chan[nw] of int;
	pidc := chan of int;
	pids := array[nw] of int;
	for(i := 0; i < nw; i++) {
		spawn worker(i, seed, until, donec, pidc);
		pids[i] = <-pidc;
	}
	# the killer: a worker gone in the middle of what it was doing, and another in its place
	kr := ref Rng(seed + 99);
	killed := 0;
	while(sys->millisec() - until < -1500) {
		sys->sleep(300 + kr.next(700));
		w := kr.next(nw);
		kill(pids[w]);
		killed++;
		spawn worker(nw + killed, seed, until, donec, pidc);
		pids[w] = <-pidc;
	}
	# those still running end of themselves, or are late
	late := chan[1] of int;
	spawn timer(late, secs * 1000 + 2 * Deadline, pidc);
	tp := <-pidc;
	left := nw;
waiting:
	while(left > 0)
		alt {
		<-donec =>
			left--;
		<-late =>
			fail(sys->sprint("%d workers had not finished %d s after their time", left, 2 * Deadline / 1000));
			break waiting;
		}
	kill(tp);
	for(i = 0; i < nw; i++)
		kill(pids[i]);
	sys->sleep(1000);

	# and it still serves
	after := 0;
	for(i = 0; i < 100; i++)
		if(checked(0, r0))
			after++;
	if(after != 100)
		fail(sys->sprint("afterwards %d fetches of 100 were right", after));
	sys->print("webfs-fuzz: seed %d: %d operations by %d workers (%d killed), %d good fetches checked, %d right afterwards\n",
		seed, ops, nw, killed, goods, after);
	if(fails > 0) {
		sys->print("webfs-fuzz: FAILED (%d)\n", fails);
		raise "fail:webfs";
	}
	sys->print("webfs-fuzz: PASS\n");
}
