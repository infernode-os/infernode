implement LockfsTest;

#
# lockfs(4) spoken to in Styx by two clients at once: a lock is had by
# opening a file and in no other way, is given up when its fid, its
# connection or its wait ends, and the names clients give stay in the
# directory served.  A client that does not read its replies, or does not
# finish authenticating, holds nobody else.
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "styx.m";
	styx: Styx;
	Tmsg, Rmsg: import styx;

include "dial.m";
	dial: Dial;

include "keyring.m";
	kr: Keyring;
	IPint: import kr;

include "security.m";
	auth: Auth;

include "testing.m";
	testing: Testing;
	T: import testing;

LockfsTest: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

Cmd: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/lockfs_test.b";
WAIT: con 5000;		# ms for an answer there must be
QUIET: con 300;		# ms for one there must not be

passed := 0;
failed := 0;
skipped := 0;
port := 0;
dir: string;

Client: adt {
	fd, cfd: ref Sys->FD;
	rc: chan of ref Rmsg;
	tag: int;

	new: fn(t: ref T): ref Client;
	send: fn(c: self ref Client, m: ref Tmsg);
	recv: fn(c: self ref Client, ms: int): ref Rmsg;
	recvby: fn(c: self ref Client, tc: chan of int): ref Rmsg;
	rpc: fn(c: self ref Client, m: ref Tmsg): ref Rmsg;
	walk: fn(c: self ref Client, fid: int, name: string): ref Rmsg;
	open: fn(c: self ref Client, fid, mode: int): ref Rmsg;
	write: fn(c: self ref Client, fid: int, s: string): ref Rmsg;
	read: fn(c: self ref Client, fid: int): ref Rmsg;
	clunk: fn(c: self ref Client, fid: int): ref Rmsg;
};

run(name: string, f: ref fn(t: ref T))
{
	t := testing->newTsrc(name, SRCFILE);
	{
		f(t);
	} exception e {
	"fail:fatal" or "fail:skip" =>
		;
	"*" =>
		t.error("exception: " + e);
	}
	if(testing->done(t))
		passed++;
	else if(t.skipped)
		skipped++;
	else
		failed++;
}

reader(fd: ref Sys->FD, rc: chan of ref Rmsg)
{
	while((m := Rmsg.read(fd, 0)) != nil && tagof m != tagof Rmsg.Readerror)
		rc <-= m;
	rc <-= nil;
}

timer(ms: int, c: chan of int)
{
	sys->sleep(ms);
	c <-= 1;
}

Client.new(t: ref T): ref Client
{
	conn := dial->dial(sys->sprint("tcp!127.0.0.1!%d", port), nil);
	if(conn == nil)
		t.fatal(sys->sprint("dial: %r"));
	c := ref Client(conn.dfd, conn.cfd, chan[16] of ref Rmsg, 1);
	spawn reader(c.fd, c.rc);
	c.send(ref Tmsg.Version(65535, 8192+24, "9P2000"));
	if(c.recv(WAIT) == nil)
		t.fatal("no answer to Tversion");
	c.rpc(ref Tmsg.Attach(0, 0, ~0, "none", ""));
	return c;
}

Client.send(c: self ref Client, m: ref Tmsg)
{
	a := m.pack();
	sys->write(c.fd, a, len a);
}

Client.recv(c: self ref Client, ms: int): ref Rmsg
{
	tc := chan[1] of int;
	spawn timer(ms, tc);
	return c.recvby(tc);
}

Client.recvby(c: self ref Client, tc: chan of int): ref Rmsg
{
	alt {
	m := <-c.rc =>
		return m;
	<-tc =>
		return nil;
	}
}

Client.rpc(c: self ref Client, m: ref Tmsg): ref Rmsg
{
	m.tag = ++c.tag;
	c.send(m);
	return c.recv(WAIT);
}

Client.walk(c: self ref Client, fid: int, name: string): ref Rmsg
{
	return c.rpc(ref Tmsg.Walk(0, 0, fid, array[] of {name}));
}

Client.open(c: self ref Client, fid, mode: int): ref Rmsg
{
	return c.rpc(ref Tmsg.Open(0, fid, mode));
}

Client.write(c: self ref Client, fid: int, s: string): ref Rmsg
{
	return c.rpc(ref Tmsg.Write(0, fid, big 0, array of byte s));
}

Client.read(c: self ref Client, fid: int): ref Rmsg
{
	return c.rpc(ref Tmsg.Read(0, fid, big 0, 100));
}

Client.clunk(c: self ref Client, fid: int): ref Rmsg
{
	return c.rpc(ref Tmsg.Clunk(0, fid));
}

# what an answer is: "" for none, "error: ..." for a refusal, or "ok"
# and what was read
say(m: ref Rmsg): string
{
	if(m == nil)
		return "";
	pick r := m {
	Error =>
		return "error: " + r.ename;
	Read =>
		return "ok " + string r.data;
	}
	return "ok";
}

ok(t: ref T, m: ref Rmsg, what: string)
{
	t.assertseq(say(m), "ok", what);
}

refused(t: ref T, m: ref Rmsg, what: string)
{
	s := say(m);
	t.assert(len s > 6 && s[0:6] == "error:", what + " refused, not " + sys->sprint("%q", s));
}

contents(f: string): string
{
	fd := sys->open(f, Sys->OREAD);
	if(fd == nil)
		return "none";
	buf := array[100] of byte;
	n := sys->read(fd, buf, len buf);
	if(n < 0)
		return "error";
	return string buf[0:n];
}

put(f, s: string)
{
	fd := sys->create(f, Sys->OWRITE, 8r644);
	if(fd != nil)
		sys->fprint(fd, "%s", s);
}

testLock(t: ref T)
{
	a := Client.new(t);
	b := Client.new(t);
	m := a.walk(1, "f");
	pick w := m {
	Walk =>
		t.assert(len w.qids == 1 && w.qids[0].qtype == Sys->QTFILE, "a file's qid is a file's");
	* =>
		t.fatal("walk: " + say(m));
	}
	ok(t, b.walk(1, "f"), "walk");
	ok(t, a.open(1, Sys->OREAD), "one reads");
	ok(t, b.open(1, Sys->OREAD), "another reads");
	t.assertseq(say(b.read(1)), "ok fff", "its contents");
	ok(t, b.clunk(1), "clunk");
	ok(t, b.walk(1, "f"), "walk");
	b.send(ref Tmsg.Open(77, 1, Sys->OWRITE));
	t.assertseq(say(b.recv(QUIET)), "", "a writer waits for the reader");
	t.assertseq(say(a.read(1)), "ok fff", "who still reads");
	ok(t, a.clunk(1), "clunk");
	ok(t, b.recv(WAIT), "and then has it");
	ok(t, b.write(1, "ggg"), "write");
	ok(t, b.clunk(1), "clunk");
	t.assertseq(contents(dir + "/f"), "ggg", "written");
}

# A fid not open read and wrote through whatever fd the file's holder had.
testNotOpen(t: ref T)
{
	a := Client.new(t);
	b := Client.new(t);
	ok(t, a.walk(1, "g"), "walk");
	ok(t, b.walk(1, "g"), "walk");
	refused(t, b.write(1, "zzz"), "write, nobody having it open,");
	ok(t, a.open(1, Sys->ORDWR), "open");
	refused(t, b.read(1), "read of a fid not open");
	refused(t, b.write(1, "zzz"), "write to a fid not open");
	refused(t, a.open(1, Sys->OREAD), "a second open");
	ok(t, a.clunk(1), "clunk");
	ok(t, a.walk(1, "g"), "walk");
	ok(t, a.open(1, Sys->OREAD), "open to read");
	refused(t, a.write(1, "zzz"), "write to a fid open to read");
	t.assertseq(contents(dir + "/g"), "ggggg", "unchanged");
}

# Names went after the directory's as they came.
testNames(t: ref T)
{
	a := Client.new(t);
	put(dir + "/../out", "outside");
	put(dir + "/late", "late");
	names := array[] of {"../out", "../new", "..", ".", "x/y", "f", "late"};
	for(i := 0; i < len names; i++){
		ok(t, a.rpc(ref Tmsg.Walk(0, 0, 10+i, nil)), "clone");
		refused(t, a.rpc(ref Tmsg.Create(0, 10+i, names[i], 8r644, Sys->OWRITE)), "create of " + names[i]);
	}
	t.assertseq(contents(dir + "/../out"), "outside", "outside unchanged");
	t.assertseq(contents(dir + "/late"), "late", "a file made since unchanged");
	t.assertseq(contents(dir + "/../new"), "none", "none made outside");
	ok(t, a.walk(2, "w"), "walk");
	d := sys->nulldir;
	d.name = "../moved";
	refused(t, a.rpc(ref Tmsg.Wstat(0, 2, d)), "rename out of the directory");
	d.name = "g";
	refused(t, a.rpc(ref Tmsg.Wstat(0, 2, d)), "rename to another's name");
	d = sys->nulldir;
	d.mode = 8r600;
	d.name = nil;
	ok(t, a.rpc(ref Tmsg.Wstat(0, 2, d)), "change of mode");
	m := a.rpc(ref Tmsg.Stat(0, 2));
	pick s := m {
	Stat =>
		t.assertseq(s.stat.name, "w", "its name still");
		t.asserteq(s.stat.mode & (Sys->DMDIR|8r777), 8r600, "its mode");
	* =>
		t.error("stat: " + say(m));
	}
	d = sys->nulldir;
	d.name = "w2";
	ok(t, a.rpc(ref Tmsg.Wstat(0, 2, d)), "rename");
	t.assertseq(contents(dir + "/w2"), "www", "renamed");
	ok(t, a.walk(3, "w2"), "walk to its new name");
}

# A wait given up was not: a flush looked for its own tag, and a fid
# clunked or a connection begun again left its open waiting, to take the
# lock when its turn came and never give it back.
testGivenUp(t: ref T)
{
	a := Client.new(t);
	b := Client.new(t);
	whats := array[] of {"flushed", "clunked", "connection begun again", "connection gone"};
	for(i := 0; i < len whats; i++){
		what := whats[i];
		ok(t, a.walk(1, "h"), "walk");
		ok(t, a.open(1, Sys->OWRITE), "open");
		ok(t, b.walk(1, "h"), "walk");
		b.send(ref Tmsg.Open(77, 1, Sys->OWRITE));
		t.assertseq(say(b.recv(QUIET)), "", "it waits");
		case i {
		0 =>
			ok(t, b.rpc(ref Tmsg.Flush(0, 77)), "flush");
		1 =>
			ok(t, b.clunk(1), "clunk");
		2 =>
			ok(t, b.rpc(ref Tmsg.Version(0, 8192+24, "9P2000")), "version");
		3 =>
			sys->fprint(b.cfd, "hangup");
			b = nil;
			sys->sleep(QUIET);
		}
		ok(t, a.clunk(1), "clunk");
		ok(t, a.walk(1, "h"), "walk");
		ok(t, a.open(1, Sys->OWRITE), "open, the waiting one " + what);
		ok(t, a.clunk(1), "clunk");
		if(i == 0)
			ok(t, b.clunk(1), "clunk");
		if(i == 2)
			b = Client.new(t);
	}
}

# Removing answered an error with no reason when it worked, and success
# when it did not.
testRemove(t: ref T)
{
	a := Client.new(t);
	b := Client.new(t);
	ok(t, a.walk(1, "r"), "walk");
	ok(t, b.walk(1, "r"), "walk");
	ok(t, a.open(1, Sys->OREAD), "open");
	refused(t, b.rpc(ref Tmsg.Remove(0, 1)), "remove of a file another has");
	ok(t, a.rpc(ref Tmsg.Remove(0, 1)), "remove of one's own");
	t.assertseq(contents(dir + "/r"), "none", "removed");
	refused(t, a.walk(2, "r"), "walk to it");
}

# One odd request ended the server for everybody.
testOdd(t: ref T)
{
	a := Client.new(t);
	b := Client.new(t);
	ok(t, a.walk(1, "f"), "walk");
	ok(t, a.open(1, Sys->OREAD), "open");
	counts := array[] of {~0, 16r7fffffff, 1 << 31};
	for(i := 0; i < len counts; i++)
		t.assertseq(say(a.rpc(ref Tmsg.Read(0, 1, big 0, counts[i]))), "ok ggg", "a count past any message");
	ok(t, a.rpc(ref Tmsg.Walk(0, 0, 2, nil)), "clone");
	ok(t, a.open(2, Sys->OREAD), "open the directory");
	for(i = 0; i < len counts; i++){
		s := say(a.rpc(ref Tmsg.Read(0, 2, big 0, counts[i])));
		t.assert(len s > 50 && s[0:3] == "ok ", "the directory by a count past any message");
	}
	t.assertseq(say(a.rpc(ref Tmsg.Read(0, 2, big 1 << 31, 1000))), "ok ", "the directory past its end");
	refused(t, a.rpc(ref Tmsg.Clunk(0, 99)), "clunk of no fid");
	m := a.rpc(ref Tmsg.Walk(0, 0, 3, array[] of {"f", "x"}));
	pick w := m {
	Walk =>
		t.asserteq(len w.qids, 1, "a walk through a file stops there");
	* =>
		t.error("walk: " + say(m));
	}
	refused(t, a.clunk(3), "its fid is none:");
	ok(t, b.walk(1, "f"), "the other goes on");
}

# One that asks and never reads the answers held every other client.
testUnread(t: ref T)
{
	N: con 4000;
	a := Client.new(t);
	b := Client.new(t);
	ok(t, a.walk(1, "u1"), "walk");
	ok(t, a.open(1, Sys->ORDWR), "open");
	ok(t, a.write(1, string array[8000] of {* => byte 'x'}), "write");
	# its reader stops once rc's 16 are full
	for(i := 0; i < N; i++)
		a.send(ref Tmsg.Read(100+i, 1, big 0, 8000));
	sys->sleep(500);
	ok(t, b.walk(1, "u3"), "another client's walk");
	ok(t, b.open(1, Sys->OREAD), "another client's open");
	# one timer for them all: thousands asleep are more than Windows has
	tc := chan[1] of int;
	spawn timer(6*WAIT, tc);
	for(i = 0; i < N; i++){
		m := a.recvby(tc);
		if(m == nil || m.tag != 100+i || tagof m != tagof Rmsg.Read){
			t.error(sys->sprint("answer %d of %d: %s", i, N, say(m)));
			break;
		}
		pick r := m {
		Read =>
			if(len r.data != 8000){
				t.error(sys->sprint("answer %d has %d bytes", i, len r.data));
				i = N;
			}
		}
	}
	ok(t, a.clunk(1), "it goes on");
	# and one that goes with answers unread gives up its locks
	ok(t, a.walk(1, "u2"), "walk");
	ok(t, a.open(1, Sys->ORDWR), "open");
	ok(t, a.write(1, string array[8000] of {* => byte 'x'}), "write");
	for(i = 0; i < N; i++)
		a.send(ref Tmsg.Read(100+i, 1, big 0, 8000));
	sys->fprint(a.cfd, "hangup");
	ok(t, b.walk(2, "u2"), "walk");
	# what it had asked is done first, the 4000 reads the answers above had
	# 6*WAIT for: 7 s of it on a machine that took 11 for those
	b.send(ref Tmsg.Open(77, 2, Sys->ORDWR));
	ok(t, b.recv(6*WAIT), "the lock of one that hung up");
}

cnsagroup(): (ref IPint, ref IPint)
{
	login := load Login Login->PATH;
	if(login == nil)
		return (nil, nil);
	(p, nil) := login->group(Login->CNSAgroup);
	return (IPint.inttoip(2), p);
}

mkauthinfo(signersk: ref Keyring->SK, signerpk: ref Keyring->PK,
		alpha, p: ref Keyring->IPint, name: string): ref Keyring->Authinfo
{
	sk := kr->genSKfromPK(signerpk, name);
	pk := kr->sktopk(sk);
	pkbuf := array of byte kr->pktostr(pk);
	state := kr->sha384(pkbuf, len pkbuf, nil, nil);
	cert := kr->sign(signersk, 0, state, "sha384");
	ai := ref Keyring->Authinfo;
	ai.mysk = sk;
	ai.mypk = pk;
	ai.cert = cert;
	ai.spk = signerpk;
	ai.alpha = alpha;
	ai.p = p;
	return ai;
}

# in a name space where /usr/$user/keyring/default is a key of the test's
authlockfs(top: string, c: chan of string)
{
	sys->pctl(Sys->FORKNS, nil);
	if(sys->bind(top + "/usr", "/usr", Sys->MREPL) < 0){
		c <-= sys->sprint("bind: %r");
		return;
	}
	lockfs := load Cmd "/dis/lockfs.dis";
	{
		lockfs->init(nil, "lockfs" :: "-p" :: sys->sprint("tcp!127.0.0.1!%d", port+1) :: dir :: nil);
	} exception e {
	"fail:*" =>
		c <-= e;
		return;
	}
	c <-= nil;
}

eof(fd: ref Sys->FD, c: chan of int)
{
	buf := array[8192] of byte;
	while(sys->read(fd, buf, len buf) > 0)
		;
	c <-= 1;
}

# Any number of calls could be made that never authenticated, and each
# was kept for good.
testAuth(t: ref T)
{
	kr = load Keyring Keyring->PATH;
	auth = load Auth Auth->PATH;
	if(kr == nil || auth == nil || (e := auth->init()) != nil)
		t.fatal("cannot load what authenticates: " + e);
	signer := kr->genSK("mldsa87", "lockfs-signer", 0);
	(alpha, p) := cnsagroup();
	if(signer == nil || alpha == nil || p == nil)
		t.fatal("cannot make a signer or a group");
	user := contents("/dev/user");
	ai := mkauthinfo(signer, kr->sktopk(signer), alpha, p, user);
	d := top + "/usr";
	for(l := "" :: "/" + user :: "/keyring" :: nil; l != nil; l = tl l){
		d += hd l;
		sys->create(d, Sys->OREAD, Sys->DMDIR|8r755);
	}
	if(kr->writeauthinfo(d + "/default", ai) < 0)
		t.fatal(sys->sprint("cannot write the key: %r"));
	c := chan of string;
	spawn authlockfs(top, c);
	if((e = <-c) != nil)
		t.fatal("lockfs: " + e);
	addr := sys->sprint("tcp!127.0.0.1!%d", port+1);

	good := dial->dial(addr, nil);
	if(good == nil)
		t.fatal(sys->sprint("dial: %r"));
	(fd, who) := auth->client("aes_256_gcm", ai, good.dfd);
	if(fd == nil)
		t.fatal("authenticate: " + who);
	a := ref Client(fd, good.cfd, chan[16] of ref Rmsg, 1);
	spawn reader(a.fd, a.rc);
	a.send(ref Tmsg.Version(65535, 8192+24, "9P2000"));
	if(a.recv(WAIT) == nil)
		t.fatal("no answer to Tversion");
	ok(t, a.rpc(ref Tmsg.Attach(0, 0, ~0, "none", "")), "attach");

	silent := dial->dial(addr, nil);
	if(silent == nil)
		t.fatal(sys->sprint("dial: %r"));
	gone := chan[1] of int;
	spawn eof(silent.dfd, gone);
	tc := chan[1] of int;
	spawn timer(15000, tc);
	alt {
	<-gone =>
		;
	<-tc =>
		t.error("a call that says nothing is kept");
	}
	ok(t, a.walk(1, "g"), "one that authenticated is not hung up on");
}

top: string;

# a port nothing has, and the next with it, below those the host gives to
# connections going out (32768 and up on Linux: one of them had it)
freeport(p: int): int
{
	for(p = 20000 + p % 12000; p < 32700; p++){
		(ok, c) := sys->announce(sys->sprint("tcp!127.0.0.1!%d", p));
		(ok1, c1) := sys->announce(sys->sprint("tcp!127.0.0.1!%d", p+1));
		c.cfd = c1.cfd = nil;
		if(ok >= 0 && ok1 >= 0)
			break;
	}
	return p;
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
	testing->own();
	styx = load Styx Styx->PATH;
	dial = load Dial Dial->PATH;
	lockfs := load Cmd "/dis/lockfs.dis";
	if(styx == nil || dial == nil || lockfs == nil){
		sys->fprint(sys->fildes(2), "cannot load what is tested: %r\n");
		raise "fail:load";
	}
	styx->init();
	# /tmp may be the host's, and another emulator's test have this pid
	now := int (big contents("/dev/time") & big 16r3fffffff);
	top = sys->sprint("/tmp/lockfs_test.%d.%d", sys->pctl(0, nil), now);
	dir = top + "/d";
	sys->create(top, Sys->OREAD, Sys->DMDIR|8r755);
	sys->create(dir, Sys->OREAD, Sys->DMDIR|8r755);
	put(dir + "/f", "fff");
	put(dir + "/g", "ggggg");
	put(dir + "/h", "hhh");
	put(dir + "/r", "rrr");
	put(dir + "/u1", "u");
	put(dir + "/u2", "u");
	put(dir + "/u3", "u");
	put(dir + "/w", "www");
	port = freeport(now);
	lockfs->init(nil, "lockfs" :: "-A" :: "-p" :: sys->sprint("tcp!127.0.0.1!%d", port) :: dir :: nil);

	run("Lock", testLock);
	run("NotOpen", testNotOpen);
	run("Names", testNames);
	run("GivenUp", testGivenUp);
	run("Remove", testRemove);
	run("Odd", testOdd);
	run("Unread", testUnread);
	run("Auth", testAuth);

	testing->reap();
	names := array[] of {"/d/f", "/d/g", "/d/h", "/d/r", "/d/u1", "/d/u2", "/d/u3", "/d/w", "/d/w2", "/d/late", "/d", "/out", "/new", "/moved", ""};
	u := "/usr/" + contents("/dev/user");
	for(l := u + "/keyring/default" :: u + "/keyring" :: u :: "/usr" :: nil; l != nil; l = tl l)
		sys->remove(top + hd l);
	for(i := 0; i < len names; i++)
		sys->remove(top + names[i]);
	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
