implement LazyLoadTest;

#
# A module loaded when first wanted is there for others to use only
# once it is ready.  "if(m == nil){ m = load M; m->init(); }" gives it
# to every process of the program at the load, and init lets the VM go:
# a second one that came then used it with its tables not made.  In
# webfs that was the decompressor, and the first answers of a page:
# two gzipped ones at once, and the second was "dereference of nil" in
# inflate, its reader waiting for ever for a process that had died.
# Charon's web fonts, SVG images, character sets and PNGs had the same.
# And inflate's init, called again by each program sharing it, emptied
# the tables under whatever was being inflated.
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "testing.m";
	testing: Testing;
	T: import testing;

include "webclient.m";

include "filter.m";

LazyLoadTest: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/lazyload_test.b";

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

announce(t: ref T): (Sys->Connection, string)
{
	(ok, c) := sys->announce("tcp!127.0.0.1!0");
	if(ok < 0)
		t.skip(sys->sprint("announce: %r"));
	port := "";
	(nil, l) := sys->tokenize(readfile(c.dir + "/local"), "!\n");
	if(l != nil && tl l != nil)
		port = hd tl l;
	if(port == "")
		t.fatal("no local port: " + readfile(c.dir + "/local"));
	return (c, "http://127.0.0.1:" + port + "/");
}

hasend(s: string): int
{
	for(i := 0; i + 3 < len s; i++)
		if(s[i:i+4] == "\r\n\r\n")
			return 1;
	return 0;
}

readfile(f: string): string
{
	fd := sys->open(f, Sys->OREAD);
	if(fd == nil)
		return "";
	buf := array[2048] of byte;
	n := sys->read(fd, buf, len buf);
	if(n <= 0)
		return "";
	return string buf[0:n];
}

filter(f: Filter, param: string, data: array of byte): (array of byte, string)
{
	rq := f->start(param);
	out := array[0] of byte;
	off := 0;
	for(;;) pick m := <-rq {
	Fill =>
		n := len data - off;
		if(n > len m.buf)
			n = len m.buf;
		m.buf[0:] = data[off:off+n];
		off += n;
		m.reply <-= n;
	Result =>
		o := array[len out + len m.buf] of byte;
		o[0:] = out;
		o[len out:] = m.buf;
		out = o;
		m.reply <-= 0;
	Finished =>
		return (out, nil);
	Error =>
		return (out, m.e);
	Info =>
		;
	}
}

N: con 6;		# answers that arrive together
ROUNDS: con 60;

# N requests read, then all of them answered
serveall(c: Sys->Connection, z: array of byte)
{
	fds := array[N] of ref Sys->FD;
	for(i := 0; i < N; i++) {
		(ok, nc) := sys->listen(c);
		if(ok < 0)
			return;
		fds[i] = sys->open(nc.dir + "/data", Sys->ORDWR);
		req := "";
		buf := array[4096] of byte;
		while(!hasend(req)) {
			k := sys->read(fds[i], buf, len buf);
			if(k <= 0)
				break;
			req += string buf[0:k];
		}
	}
	h := array of byte sys->sprint("HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Encoding: gzip\r\nContent-Length: %d\r\nConnection: close\r\n\r\n", len z);
	r := array[len h + len z] of byte;
	r[0:] = h;
	r[len h:] = z;
	for(i = 0; i < N; i++)
		sys->write(fds[i], r, len r);
}

getter(w: Webclient, url: string, res: chan of (string, string))
{
	(r, err) := w->requestjar("GET", url, nil, nil, nil);	# as webfs asks: it unpacks
	if(r == nil)
		res <-= (nil, err);
	else
		res <-= (string r.body, err);
}

timer(c: chan of int, ms: int)
{
	sys->sleep(ms);
	c <-= 1;
}

TEXT: con "a page's first answers, unpacked at once";

testFirstTogether(t: ref T)
{
	deflate := load Filter Filter->DEFLATEPATH;
	if(deflate == nil)
		t.fatal(sys->sprint("cannot load deflate: %r"));
	deflate->init();
	(z, err) := filter(deflate, "h", array of byte TEXT);
	t.assertnil(err, "gzip");
	(c, url) := announce(t);
	for(k := 0; k < ROUNDS; k++) {
		w := load Webclient Webclient->PATH;	# (its own data: nothing loaded yet)
		if(w == nil || (e := w->init()) != nil)
			t.fatal("webclient: " + e);
		spawn serveall(c, z);
		res := chan[N] of (string, string);
		for(i := 0; i < N; i++)
			spawn getter(w, url, res);
		tmo := chan[1] of int;
		spawn timer(tmo, 10000);
		for(i = 0; i < N; i++)
			alt {
			(s, e2) := <-res =>
				t.assertnil(e2, "its error");
				t.assertseq(s, TEXT, "its text");
			<-tmo =>
				t.fatal(sys->sprint("round %d: %d of %d answers never came back", k, N - i, N));
			}
	}
}

reinit(f: Filter, stop: chan of int)
{
	for(;;) alt {
	<-stop =>
		return;
	* =>
		f->init();
	}
}

testInitWhileInflating(t: ref T)
{
	deflate := load Filter Filter->DEFLATEPATH;
	inflate := load Filter Filter->INFLATEPATH;
	if(deflate == nil || inflate == nil)
		t.fatal(sys->sprint("cannot load: %r"));
	deflate->init();
	inflate->init();
	d := array[60000] of byte;
	for(i := 0; i < len d; i++)
		d[i] = byte (32 + (i*i/7 + i/13) % 90);
	(z, err) := filter(deflate, "z", d);
	t.assertnil(err, "zlib");
	stop := chan of int;
	spawn reinit(inflate, stop);
	bad := 0;
	for(k := 0; k < 20; k++) {
		(out, e) := filter(inflate, "z", z);
		if(e != nil || string out != string d) {
			if(bad++ == 0)
				t.log("first: " + e);
		}
	}
	stop <-= 1;
	t.asserteq(bad, 0, "inflated wrong, of 20, with init called meanwhile");
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	testing = load Testing Testing->PATH;
	if(testing == nil) {
		sys->fprint(sys->fildes(2), "cannot load testing module: %r\n");
		raise "fail:cannot load testing";
	}
	testing->init();
	for(a := args; a != nil; a = tl a)
		if(hd a == "-v")
			testing->verbose(1);

	run("FirstTogether", testFirstTogether);
	run("InitWhileInflating", testInitWhileInflating);

	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
