implement HotpatchTest;

#
# What a machine does when an update to a crypto module
# arrives while it is talking: TLS's cipher suites are modules
# (tlssuite.m) that tls.b loads from /dis/lib/crypt/suite, and an
# update is a tree served over 9P and bound over that directory, as an
# update would deliver it.  The patched suite
# (tests/hotpatch/aes-256-gcm-sha384.b, built by
# tests/host/hotpatch_test.sh) is the real AES-256-GCM, the same on
# the wire, and marks every record it seals or opens, so the test can
# see which connections run which code.
#
# The steps run in order, in one name space of the test's own:
#   Baseline           a connection on the shipped suite; no marks
#   PatchUnderTraffic  the update mounted and bound while that
#                      connection carries data: nothing lost
#   LiveConnUnchanged  the live connection still works and still runs
#                      the code it was made with (no marks)
#   FreshLoadPatched   a TLS loaded after the update runs the patch,
#                      and talks to a server that has not been patched
#   LongRunningOld     a TLS initialised before the update (a server
#                      that has been up all along) keeps the old suites
#   ReinitPatched      the same TLS after init() again: the patch, with
#                      no restart of the process
#   LiveSwitches       the first connection, made before the update,
#                      runs the patch from its next record once its
#                      ends' TLS have been initialised again: a record
#                      finds its suite by id among those loaded
#                      (tls.b's suitefor), so no reconnect is needed
#   Rollback           the update unmounted and init() again: new and
#                      live connections back on the shipped suite
#   BrokenPatch        an update holding a corrupt suite: new
#                      connections refused with a reason, the live one
#                      unharmed while nothing re-initialises
#   ReinitUnderBroken  a process that calls init() under that update
#                      loses the suite its live connections use
#   SignatureChecked   a module marked signed (SMAGIC) whose signature
#                      is garbage: reported, whether it loads or not
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "tls.m";
	tls: TLS;
	Conn, Config, ServerConfig: import tls;

include "tlssuite.m";

include "legacy.m";

include "testing.m";
	testing: Testing;
	T: import testing;

HotpatchTest: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/hotpatch_test.b";

passed := 0;
failed := 0;
skipped := 0;

HOT:	con "/tmp/hotpatch";
PATCHED:	con HOT + "/patch/aes-256-gcm-sha384.dis";
MARKS:	con HOT + "/marks";
SUITE:	con "aes-256-gcm-sha384.dis";
AES256:	con 16r1302;

# the test server's certificate, key and pin (tests/tls_server_test.b)
CERTPEM: con
	"-----BEGIN CERTIFICATE-----\n" +
	"MIIBmzCCAUGgAwIBAgIUGHGp9gPp2Ui7RZ464BSqpIkXD74wCgYIKoZIzj0EAwIw\n" +
	"FDESMBAGA1UEAwwJbG9jYWxob3N0MCAXDTI2MTExMzE5MDgxMloYDzIxMjYxMDIw\n" +
	"MTkwODEyWjAUMRIwEAYDVQQDDAlsb2NhbGhvc3QwWTATBgcqhkjOPQIBBggqhkjO\n" +
	"PQMBBwNCAAR/LMp8S2ExHcJxi4RdkRvkYVTFwfnG5eJd+xhRn+wXBdWI/fgWeGCy\n" +
	"fhz4gMRha0JXMJ0QWA/QohkNRtdOOyDJo28wbTAdBgNVHQ4EFgQUadLLdkko98Tx\n" +
	"RQaO/ydpvHeI0mQwHwYDVR0jBBgwFoAUadLLdkko98TxRQaO/ydpvHeI0mQwDwYD\n" +
	"VR0TAQH/BAUwAwEB/zAaBgNVHREEEzARgglsb2NhbGhvc3SHBH8AAAEwCgYIKoZI\n" +
	"zj0EAwIDSAAwRQIgY1VPpMaOX0EaNEzaXA00bnBqYVapgzbE0h+ksP0jCpoCIQDH\n" +
	"pABn3TNwvhhBzdUf+X6B35uAp/SQlc94hTVCIGC8nw==\n" +
	"-----END CERTIFICATE-----\n" +
	"";
KEYPKCS8: con "308187020100301306072a8648ce3d020106082a8648ce3d030107046d306b02010104204b4d2e92e9bad634c7652f359dd8e4d774016aee5ac710c02e375db85023db18a144034200047f2cca7c4b61311dc2718b845d911be46154c5c1f9c6e5e25dfb18519fec1705d588fdf8167860b27e1cf880c4616b4257309d10580fd0a2190d46d74e3b20c9";
PIN: con "9f80a5421aaa2bc1b5ec475a06b1546cf8984c67c2a38501ddc82d1b5aae5aed";

# The scenario's state, carried from step to step
tlsold:	TLS;		# loaded and initialised before the update
tlssrv:	TLS;		# the long-running server's
live:	ref Pair;	# the connection made before the update
havelive := 0;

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
		t.error("raised " + e);
	}
	if(testing->done(t))
		passed++;
	else if(t.skipped)
		skipped++;
	else
		failed++;
}

hex(s: string): array of byte
{
	b := array[len s / 2] of byte;
	for(i := 0; i < len b; i++)
		b[i] = byte ((hv(s[2*i]) << 4) | hv(s[2*i+1]));
	return b;
}

hv(c: int): int
{
	if(c >= 'a')
		return c - 'a' + 10;
	return c - '0';
}

# A TLS loaded now, from whatever the name space holds now
loadtls(t: ref T): TLS
{
	m := load TLS TLS->PATH;
	if(m == nil)
		t.fatal(sys->sprint("load TLS: %r"));
	if((e := m->init()) != nil)
		t.fatal("tls init: " + e);
	return m;
}

serverconfig(t: ref T, m: TLS): ref ServerConfig
{
	certs := m->pemblocks(CERTPEM, "CERTIFICATE");
	if(certs == nil)
		t.fatal("pemblocks found no certificate");
	(key, err) := m->p256key(hex(KEYPKCS8));
	if(err != nil)
		t.fatal("p256key: " + err);
	return ref ServerConfig(certs, key, nil, 0, nil, nil, nil, 0, nil);
}

clientconfig(m: TLS): ref Config
{
	c := m->defaultconfig();
	c.servername = "localhost";
	c.pinspki = hex(PIN);
	c.suites = AES256 :: nil;	# the suite the update patches
	return c;
}

# A connection with the TLS each end was made by: its methods are
# called through that instance (m->c.read), whose loaded suites its
# records use
Pair: adt {
	cm:	TLS;
	cc:	ref Conn;
	sm:	TLS;
	sc:	ref Conn;
};

Result: adt {
	conn:	ref Conn;
	err:	string;
	exc:	string;
};

serve(m: TLS, fd: ref Sys->FD, cfg: ref ServerConfig, rc: chan of ref Result)
{
	r := ref Result;
	{
		(r.conn, r.err) = m->server(fd, cfg);
	} exception e {
	"*" =>
		r.exc = e;
	}
	rc <-= r;
}

timer(ms: int, c: chan of int)
{
	sys->sleep(ms);
	c <-= 1;
}

# A client of TLS cm and a server of TLS sm over a pipe; the client's
# error, if any, else the pair
dial(t: ref T, cm, sm: TLS): (string, ref Conn, ref Conn)
{
	p := array[2] of ref Sys->FD;
	if(sys->pipe(p) < 0)
		t.fatal(sys->sprint("pipe: %r"));
	rc := chan of ref Result;
	spawn serve(sm, p[1], serverconfig(t, sm), rc);
	(cc, cerr) := cm->client(p[0], clientconfig(cm));
	if(cerr != nil) {
		p[0] = p[1] = nil;
		return (cerr, nil, nil);
	}
	tc := chan of int;
	spawn timer(10000, tc);
	r: ref Result;
	alt {
	r = <-rc =>
		;
	<-tc =>
		t.fatal("server did not finish its handshake");
	}
	if(r.exc != nil)
		t.fatal("server raised " + r.exc);
	if(r.err != nil)
		t.fatal("server: " + r.err);
	return (nil, cc, r.conn);
}

connect(t: ref T, cm, sm: TLS): ref Pair
{
	(e, cc, sc) := dial(t, cm, sm);
	if(e != nil)
		t.fatal("client: " + e);
	return ref Pair(cm, cc, sm, sc);
}

pattern(n, seed: int): array of byte
{
	b := array[n] of byte;
	for(i := 0; i < n; i++)
		b[i] = byte (i * 7 + seed + (i >> 8));
	return b;
}

readn(tm: TLS, c: ref Conn, n: int): array of byte
{
	b := array[n] of byte;
	for(i := 0; i < n; ) {
		m := tm->c.read(b[i:], n - i);
		if(m <= 0)
			return b[0:i];
		i += m;
	}
	return b;
}

same(a, b: array of byte): int
{
	if(len a != len b)
		return 0;
	for(i := 0; i < len a; i++)
		if(a[i] != b[i])
			return 0;
	return 1;
}

# n bytes each way across a connection, checked
writer(tm: TLS, c: ref Conn, b: array of byte, done: chan of int)
{
	done <-= tm->c.write(b, len b);
}

# n bytes each way; 1 if both arrived intact
exchange0(p: ref Pair, n, seed: int): (int, int)
{
	out := pattern(n, seed);
	done := chan of int;
	spawn writer(p.cm, p.cc, out, done);
	got := readn(p.sm, p.sc, n);
	<-done;
	up := same(got, out);
	back := pattern(n, seed + 1);
	spawn writer(p.sm, p.sc, back, done);
	got = readn(p.cm, p.cc, n);
	<-done;
	return (up, same(got, back));
}

# exchange0 under a deadline: (up, down), each -1 if it did not end
exchanger(p: ref Pair, n, seed: int, r: chan of (int, int))
{
	r <-= exchange0(p, n, seed);
}

exchangeby(p: ref Pair, n, seed, ms: int): (int, int)
{
	r := chan of (int, int);
	tc := chan of int;
	spawn exchanger(p, n, seed, r);
	spawn timer(ms, tc);
	alt {
	x := <-r =>
		return x;
	<-tc =>
		return (-1, -1);
	}
}

exchange(t: ref T, p: ref Pair, n, seed: int, what: string)
{
	(up, down) := exchange0(p, n, seed);
	t.assert(up, what + ": client to server, " + string n + " bytes intact");
	t.assert(down, what + ": server to client, " + string n + " bytes intact");
}

resetmarks(t: ref T)
{
	if(sys->create(MARKS, Sys->OWRITE, 8r666) == nil)
		t.fatal(sys->sprint("create %s: %r", MARKS));
}

marks(): int
{
	(ok, d) := sys->stat(MARKS);
	if(ok < 0)
		return -1;
	return int d.length;
}

copyfile(src, dst: string): string
{
	f := sys->open(src, Sys->OREAD);
	if(f == nil)
		return sys->sprint("open %s: %r", src);
	o := sys->create(dst, Sys->OWRITE, 8r644);
	if(o == nil)
		return sys->sprint("create %s: %r", dst);
	buf := array [8192] of byte;
	while((n := sys->read(f, buf, len buf)) > 0)
		if(sys->write(o, buf, n) != n)
			return sys->sprint("write %s: %r", dst);
	if(n < 0)
		return sys->sprint("read %s: %r", src);
	return nil;
}

readfile(f: string): array of byte
{
	fd := sys->open(f, Sys->OREAD);
	if(fd == nil)
		return nil;
	(ok, d) := sys->fstat(fd);
	if(ok < 0)
		return nil;
	b := array[int d.length] of byte;
	if(sys->read(fd, b, len b) != len b)
		return nil;
	return b;
}

writefile(f: string, b: array of byte): string
{
	fd := sys->create(f, Sys->OWRITE, 8r644);
	if(fd == nil)
		return sys->sprint("create %s: %r", f);
	if(sys->write(fd, b, len b) != len b)
		return sys->sprint("write %s: %r", f);
	return nil;
}

mkdir(t: ref T, d: string)
{
	(ok, nil) := sys->stat(d);
	if(ok >= 0)
		return;
	if(sys->create(d, Sys->OREAD, Sys->DMDIR | 8r755) == nil)
		t.fatal(sys->sprint("mkdir %s: %r", d));
}

names(dir: string): list of string
{
	fd := sys->open(dir, Sys->OREAD);
	if(fd == nil)
		return nil;
	l: list of string;
	for(;;) {
		(n, d) := sys->dirread(fd);
		if(n <= 0)
			break;
		for(i := 0; i < n; i++)
			l = d[i].name :: l;
	}
	return l;
}

# The update: a tree with every shipped suite but the patched one
# replaced, as an update would
mktree(t: ref T, tree: string, patch: string)
{
	mkdir(t, tree);
	for(l := names(Tlssuite->DIR); l != nil; l = tl l) {
		n := hd l;
		if(n == SUITE)
			continue;
		if((e := copyfile(Tlssuite->DIR + "/" + n, tree + "/" + n)) != nil)
			t.fatal(e);
	}
	if((e := copyfile(patch, tree + "/" + SUITE)) != nil)
		t.fatal(e);
}

exporter(fd: ref Sys->FD, dir: string)
{
	sys->export(fd, dir, Sys->EXPWAIT | Sys->EXPREADONLY);
}

# Serve a tree over 9P (read-only, as an update would be),
# mount it, and bind it over the suites
deliver(t: ref T, tree, mnt: string)
{
	mkdir(t, mnt);
	p := array[2] of ref Sys->FD;
	if(sys->pipe(p) < 0)
		t.fatal(sys->sprint("pipe: %r"));
	spawn exporter(p[1], tree);
	if(sys->mount(p[0], nil, mnt, Sys->MREPL, nil) < 0)
		t.fatal(sys->sprint("mount the update: %r"));
	if(sys->bind(mnt, Tlssuite->DIR, Sys->MREPL) < 0)
		t.fatal(sys->sprint("bind the update over %s: %r", Tlssuite->DIR));
}

retract(t: ref T, mnt: string)
{
	if(sys->unmount(nil, Tlssuite->DIR) < 0)
		t.error(sys->sprint("unmount %s: %r", Tlssuite->DIR));
	sys->unmount(nil, mnt);
}

needlive(t: ref T)
{
	if(!havelive)
		t.fatal("no live connection (an earlier step failed)");
}

testBaseline(t: ref T)
{
	tlsold = loadtls(t);
	tlssrv = loadtls(t);
	resetmarks(t);
	live = connect(t, tlsold, tlssrv);
	havelive = 1;
	exchange(t, live, 20000, 1, "before the update");
	t.asserteq(marks(), 0, "the shipped suite marks nothing");
}

# A stream of chunks across the live connection, the update arriving
# in the middle of it
streamer(tm: TLS, c: ref Conn, chunks, size: int, done: chan of int)
{
	n := 0;
	for(i := 0; i < chunks; i++) {
		if(tm->c.write(pattern(size, i), size) != size)
			break;
		n++;
		sys->sleep(5);
	}
	done <-= n;
}

sink(tm: TLS, c: ref Conn, chunks, size: int, done: chan of int)
{
	good := 0;
	for(i := 0; i < chunks; i++)
		if(same(readn(tm, c, size), pattern(size, i)))
			good++;
	done <-= good;
}

testPatchUnderTraffic(t: ref T)
{
	needlive(t);
	CHUNKS: con 200;
	SIZE: con 1000;
	sent := chan of int;
	recvd := chan of int;
	spawn streamer(live.cm, live.cc, CHUNKS, SIZE, sent);
	spawn sink(live.sm, live.sc, CHUNKS, SIZE, recvd);
	sys->sleep(200);	# under way
	mktree(t, HOT + "/tree", PATCHED);
	deliver(t, HOT + "/tree", HOT + "/mnt");
	tc := chan of int;
	spawn timer(30000, tc);
	(ns, nr) := (-1, -1);
	for(k := 0; k < 2; k++)
		alt {
		ns = <-sent =>
			;
		nr = <-recvd =>
			;
		<-tc =>
			t.fatal("the stream did not finish");
		}
	t.asserteq(ns, CHUNKS, "every chunk written across the update");
	t.asserteq(nr, CHUNKS, "every chunk read intact across the update");
	got := readfile(Tlssuite->DIR + "/" + SUITE);
	want := readfile(PATCHED);
	t.assert(got != nil && same(got, want), "the suite directory now holds the patched module");
}

testLiveConnUnchanged(t: ref T)
{
	needlive(t);
	resetmarks(t);
	exchange(t, live, 20000, 3, "the live connection after the update");
	t.asserteq(marks(), 0, "the live connection still runs the code it was made with");
}

testFreshLoadPatched(t: ref T)
{
	resetmarks(t);
	fresh := loadtls(t);
	c := connect(t, fresh, tlssrv);
	exchange(t, c, 20000, 5, "a TLS loaded after the update, to an unpatched server");
	t.assert(marks() > 0, "it runs the patched suite (" + string marks() + " records marked)");
}

testLongRunningOld(t: ref T)
{
	resetmarks(t);
	c := connect(t, tlsold, tlssrv);
	exchange(t, c, 20000, 7, "two TLSs initialised before the update");
	t.asserteq(marks(), 0, "a TLS initialised before the update keeps the suites it read");
}

testReinitPatched(t: ref T)
{
	resetmarks(t);
	if((e := tlssrv->init()) != nil)
		t.fatal("init again: " + e);
	c := connect(t, tlsold, tlssrv);
	exchange(t, c, 20000, 9, "the server after init() again");
	t.assert(marks() > 0, "the same process runs the patch after init() again, not restarted (" + string marks() + " records)");
}

testLiveSwitches(t: ref T)
{
	needlive(t);
	resetmarks(t);
	exchange(t, live, 20000, 11, "the first connection after its server's init() again");
	ns := marks();
	t.assert(ns > 0, "its server's end runs the patch from its next record (" + string ns + ")");
	if((e := tlsold->init()) != nil)
		t.fatal("client init again: " + e);
	resetmarks(t);
	exchange(t, live, 20000, 12, "the first connection after its client's init() again too");
	t.assert(marks() > ns, "both ends patched, no reconnect (" + string marks() + " records marked)");
}

testRollback(t: ref T)
{
	needlive(t);
	retract(t, HOT + "/mnt");
	resetmarks(t);
	exchange(t, live, 4000, 13, "the live connection, the update unmounted");
	t.assert(marks() > 0, "a TLS initialised under the update keeps its suites until init() again (" + string marks() + ")");
	for(l := tlsold :: tlssrv :: nil; l != nil; l = tl l)
		if((e := (hd l)->init()) != nil)
			t.fatal("init again: " + e);
	resetmarks(t);
	exchange(t, live, 20000, 15, "the live connection after the rollback and init() again");
	back := loadtls(t);
	exchange(t, connect(t, back, tlssrv), 4000, 16, "a new connection after the rollback");
	t.asserteq(marks(), 0, "live and new connections back on the shipped suite");
}

testBrokenPatch(t: ref T)
{
	needlive(t);
	bad := HOT + "/bad";
	mkdir(t, bad);
	for(l := names(bad); l != nil; l = tl l)
		sys->remove(bad + "/" + hd l);
	junk := array[512] of byte;
	for(i := 0; i < len junk; i++)
		junk[i] = byte (i * 31 + 7);
	if((e := writefile(bad + "/" + SUITE, junk)) != nil)
		t.fatal(e);
	deliver(t, bad, HOT + "/badmnt");
	m := load TLS TLS->PATH;
	if(m == nil)
		t.fatal(sys->sprint("load TLS: %r"));
	ie := m->init();
	(ce, nil, nil) := dial(t, m, tlssrv);
	t.assert(ie != nil || ce != nil, "a new connection under a corrupt update is refused");
	if(ce != nil)
		t.log("refused: " + ce);
	exchange(t, live, 20000, 17, "the live connection under a corrupt update, nothing re-initialised");
	# leave it mounted for ReinitUnderBroken
}

testReinitUnderBroken(t: ref T)
{
	# instances of its own, made before the corrupt update arrived, so
	# the scenario's live connection is not the one lost
	(ok, nil) := sys->stat(HOT + "/badmnt/" + SUITE);
	if(ok < 0)
		t.fatal("the corrupt update is not mounted (BrokenPatch failed)");
	sys->unmount(nil, Tlssuite->DIR);
	a := loadtls(t);
	b := loadtls(t);
	p := connect(t, a, b);
	exchange(t, p, 4000, 19, "a connection made before the corrupt update");
	if(sys->bind(HOT + "/badmnt", Tlssuite->DIR, Sys->MREPL) < 0)
		t.fatal(sys->sprint("bind the corrupt update again: %r"));
	ie := b->init();
	(up, down) := exchangeby(p, 4000, 21, 5000);
	if(up == 1 && down == 1)
		sys->print("NOTE: a server re-initialised under a corrupt update kept its live connection\n");
	else {
		sys->print("FINDING: a server that calls init() under a corrupt update loses the suite its live connections use: they stop (tls.b lostsuite); the update client must verify a tree before binding it and before telling services to reload\n");
		t.log(sys->sprint("init: %s; then up=%d down=%d", ie, up, down));
	}
	retract(t, HOT + "/badmnt");
}

# The loader's place for a signature (dis(6), SMAGIC): an operand of
# four bytes for the magic, then the signature's length and bytes
operand4(v: int): array of byte
{
	return array[] of {byte (16rC0 | ((v >> 24) & 16r3F)), byte (v >> 16), byte (v >> 8), byte v};
}

testSignatureChecked(t: ref T)
{
	b := readfile(PATCHED);
	if(b == nil || len b < 8)
		t.fatal("cannot read " + PATCHED);
	if(int b[0] & 16rC0 != 16rC0)
		t.fatal("the module's magic is not a four-byte operand");
	SMAGIC: con 923426;
	sig := array[48] of byte;
	for(i := 0; i < len sig; i++)
		sig[i] = byte (16rA5 ^ i);
	s := array[4 + 1 + len sig + len b - 4] of byte;
	s[0:] = operand4(SMAGIC);
	s[4] = byte len sig;
	s[5:] = sig;
	s[5 + len sig:] = b[4:];
	f := HOT + "/signed-garbage.dis";
	if((e := writefile(f, s)) != nil)
		t.fatal(e);
	m := load Tlssuite f;
	if(m != nil) {
		sys->print("FINDING: a module marked signed (SMAGIC) with a garbage signature loads: the loader's verifysigner is a stub that accepts any signature (libinterp/sign.c)\n");
		t.log("loaded: no signature is verified");
	} else
		sys->print("NOTE: a module with a garbage signature is refused: %r\n");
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

	(ok, nil) := sys->stat(PATCHED);
	if(ok < 0) {
		t := testing->newTsrc("Hotpatch", SRCFILE);
		{
			t.skip(PATCHED + " is not built: tests/host/hotpatch_test.sh builds it");
		} exception {
		"fail:skip" =>
			;
		}
		testing->done(t);
		testing->summary(0, 0, 1);
		return;
	}

	# a name space of the test's own: nothing it binds is seen outside
	sys->pctl(Sys->FORKNS, nil);
	# the test's server has a P-256 key, which the core signs nothing with
	legacy := load Legacy Legacy->PATH;
	if(legacy == nil || (e := legacy->bind()) != nil){
		sys->fprint(sys->fildes(2), "legacy pieces: %s %r\n", e);
		raise "fail:legacy";
	}

	run("Baseline", testBaseline);
	run("PatchUnderTraffic", testPatchUnderTraffic);
	run("LiveConnUnchanged", testLiveConnUnchanged);
	run("FreshLoadPatched", testFreshLoadPatched);
	run("LongRunningOld", testLongRunningOld);
	run("ReinitPatched", testReinitPatched);
	run("LiveSwitches", testLiveSwitches);
	run("Rollback", testRollback);
	run("BrokenPatch", testBrokenPatch);
	run("ReinitUnderBroken", testReinitUnderBroken);
	run("SignatureChecked", testSignatureChecked);

	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
