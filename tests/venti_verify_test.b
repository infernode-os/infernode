implement VentiVerifyTest;

#
# The venti client (appl/lib/venti.b) takes from a server only what is
# what it asked for.  A block's address is its score, and the reader
# computes the score of the bytes it is given: a server that answers a
# read with other bytes, or a write with another score, is refused.
# The server is trusted to keep blocks and hand them back, never to say
# what they are; that is what lets a store, a mirror or a cache be
# trusted with availability alone.
#
# The servers here speak the venti protocol over a pipe with the
# module's own packing, and lie only where a test tells them to.
#
#   HonestRead    a block read by its score comes back whole
#   EmptyBlock    the zero score and no bytes
#   LyingRead     other bytes for a score: refused, saying so
#   ShortRead     the block cut short: refused
#   HonestWrite   the server's score is the block's
#   LyingWrite    another score for a written block: refused
#   OldFormat     a server speaking Plan 9's venti-02 (SHA-1 scores): refused
#                 at the handshake, not misread
#   Messages      bytes that are no message, each kind cut, lengthened and
#                 changed (-n of them, -s seed): an error, not an exception
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "keyring.m";
	kr: Keyring;

include "venti.m";
	venti: Venti;
	Vmsg, Score, Session: import venti;

include "daytime.m";

include "rand.m";
	rand: Rand;

include "testing.m";
	testing: Testing;
	T: import testing;

VentiVerifyTest: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/venti_verify_test.b";

passed := 0;
failed := 0;
skipped := 0;
rounds := 20000;
seed := 0;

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

# What a server does with each request
Honest, Lie, Short, Silent: con iota;

blkscore(d: array of byte): Score
{
	digest := array[Keyring->SHA384dlen] of byte;
	kr->sha384(d, len d, digest, nil);
	return Score(digest);
}

# A venti server on fd, answering reads from blocks and writes by
# mode, until the client goes
server(fd: ref Sys->FD, blocks: list of array of byte, mode: int)
{
	# the version line: the client's, then ours
	b := array[1] of byte;
	while(sys->read(fd, b, 1) == 1 && b[0] != byte '\n')
		;
	v := array of byte "venti-384-test\n";
	sys->write(fd, v, len v);
	for(;;) {
		(m, err) := Vmsg.read(fd);
		if(m == nil || err != nil)
			return;
		r: ref Vmsg;
		pick t := m {
		Thello =>
			r = ref Vmsg.Rhello(0, t.tid, "test", 0, 0);
		Tread =>
			d: array of byte;
			for(l := blocks; l != nil; l = tl l)
				if(blkscore(hd l).eq(t.score))
					d = hd l;
			if(d == nil) {
				r = ref Vmsg.Rerror(0, t.tid, "no such block");
				break;
			}
			if(mode == Silent) {
				r = ref Vmsg.Rerror(0, t.tid, "");
				break;
			}
			case mode {
			Lie =>
				d = array of byte "not the block that was asked for";
			Short =>
				d = d[0:len d - 1];
			}
			r = ref Vmsg.Rread(0, t.tid, d);
		Twrite =>
			s := blkscore(t.data);
			case mode {
			Lie =>
				s = blkscore(array of byte "another block");
			}
			r = ref Vmsg.Rwrite(0, t.tid, s);
		Tsync =>
			r = ref Vmsg.Rsync(0, t.tid);
		* =>
			r = ref Vmsg.Rerror(0, m.tid, "not served");
		}
		p := r.pack();
		if(p == nil || sys->write(fd, p, len p) != len p)
			return;
	}
}

session(t: ref T, blocks: list of array of byte, mode: int): ref Session
{
	p := array[2] of ref Sys->FD;
	if(sys->pipe(p) < 0)
		t.fatal(sys->sprint("pipe: %r"));
	spawn server(p[1], blocks, mode);
	p[1] = nil;
	s := Session.new(p[0]);
	if(s == nil)
		t.fatal(sys->sprint("session: %r"));
	return s;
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

BLOCK: con "a block of a venti archive";

testHonestRead(t: ref T)
{
	blk := array of byte BLOCK;
	s := session(t, blk :: nil, Honest);
	d := s.read(blkscore(blk), Venti->Datatype, 8192);
	t.assert(d != nil, sys->sprint("read: %r"));
	t.assert(same(d, blk), "the block comes back whole");
}

testEmptyBlock(t: ref T)
{
	s := session(t, array[0] of byte :: nil, Honest);
	d := s.read(Score.zero(), Venti->Datatype, 8192);
	t.assert(d != nil, sys->sprint("read of the zero score: %r"));
	t.asserteq(len d, 0, "the zero score is no bytes");
	t.assertseq(Score.zero().text(), blkscore(array[0] of byte).text(), "the zero score is the score of no bytes: SHA-384 of nothing");
}

testLyingRead(t: ref T)
{
	blk := array of byte BLOCK;
	s := session(t, blk :: nil, Lie);
	d := s.read(blkscore(blk), Venti->Datatype, 8192);
	t.assert(d == nil, "other bytes for a score are refused");
	e := sys->sprint("%r");
	t.assert(contains(e, "is not that block"), "and the error says why: " + e);
}

testShortRead(t: ref T)
{
	blk := array of byte BLOCK;
	s := session(t, blk :: nil, Short);
	t.assert(s.read(blkscore(blk), Venti->Datatype, 8192) == nil, "a block cut short is refused");
}

# vacfs took an error of no text for the end of a directory
testSilentRead(t: ref T)
{
	blk := array of byte BLOCK;
	s := session(t, blk :: nil, Silent);
	sys->werrstr("");
	t.assert(s.read(blkscore(blk), Venti->Datatype, 8192) == nil, "a block refused with no reason is refused");
	t.assertnotnil(sys->sprint("%r"), "and the error is not an empty one");
}

testHonestWrite(t: ref T)
{
	s := session(t, nil, Honest);
	blk := array of byte BLOCK;
	(ok, score) := s.write(Venti->Datatype, blk);
	t.asserteq(ok, 0, sys->sprint("write: %r"));
	t.assertseq(score.text(), blkscore(blk).text(), "the score is the block's");
}

testLyingWrite(t: ref T)
{
	s := session(t, nil, Lie);
	(ok, nil) := s.write(Venti->Datatype, array of byte BLOCK);
	t.asserteq(ok, -1, "another score for a written block is refused");
	e := sys->sprint("%r");
	t.assert(contains(e, "another score"), "and the error says why: " + e);
}

# A server that speaks only Plan 9's version 02
oldserver(fd: ref Sys->FD)
{
	b := array[1] of byte;
	while(sys->read(fd, b, 1) == 1 && b[0] != byte '\n')
		;
	v := array of byte "venti-02-plan9\n";
	sys->write(fd, v, len v);
}

testOldFormat(t: ref T)
{
	p := array[2] of ref Sys->FD;
	if(sys->pipe(p) < 0)
		t.fatal(sys->sprint("pipe: %r"));
	spawn oldserver(p[1]);
	p[1] = nil;
	s := Session.new(p[0]);
	t.assert(s == nil, "a venti-02 (SHA-1) server is refused at the handshake");
	t.log(sys->sprint("refused: %r"));
	t.asserteq(Venti->Scoresize, 48, "scores are SHA-384's 48 bytes");
}

testMessages(t: ref T)
{
	d := array[40] of {* => byte 7};
	s := blkscore(d);
	ms := array[] of {
		(ref Vmsg.Thello(1, 0, "384", "u", 0, array[3] of {* => byte 1}, array[4] of {* => byte 2})).pack(),
		(ref Vmsg.Rhello(0, 0, "sid", 0, 0)).pack(),
		(ref Vmsg.Tread(1, 0, s, 0, 40)).pack(),
		(ref Vmsg.Rread(0, 0, d)).pack(),
		(ref Vmsg.Twrite(1, 0, 0, d)).pack(),
		(ref Vmsg.Rwrite(0, 0, s)).pack(),
		(ref Vmsg.Rerror(0, 0, "an error")).pack(),
		(ref Vmsg.Tsync(1, 0)).pack(),
	};
	rand->init(seed);
	t.log(sys->sprint("seed %d", seed));
	taken := 0;
	for(i := 0; i < rounds; i++) {
		m := ms[rand->rand(len ms)];
		n := len m;
		if(rand->rand(2))
			n = 4+rand->rand(len m+8);
		b := array[n] of {* => byte rand->rand(256)};
		if(n < len m)
			b[0:] = m[0:n];
		else
			b[0:] = m;
		for(k := rand->rand(4); k > 0; k--)
			b[2+rand->rand(n-2)] = byte rand->rand(256);
		# mostly the size it has: another is refused at once
		if(rand->rand(8)) {
			b[0] = byte ((n-2)>>8);
			b[1] = byte (n-2);
		}
		{
			(nil, v) := Vmsg.unpack(b);
			if(v != nil)
				taken++;
		} exception e {
		"*" =>
			t.fatal(sys->sprint("message %d of seed %d, type %d, %d bytes: raised %s", i, seed, int b[2], n, e));
		}
	}
	t.assert(taken > 0 && taken < rounds, sys->sprint("%d of %d taken", taken, rounds));
}

contains(s, sub: string): int
{
	for(i := 0; i + len sub <= len s; i++)
		if(s[i:i+len sub] == sub)
			return 1;
	return 0;
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	kr = load Keyring Keyring->PATH;
	testing = load Testing Testing->PATH;
	if(testing == nil) {
		sys->fprint(sys->fildes(2), "cannot load testing module: %r\n");
		raise "fail:cannot load testing";
	}
	testing->init();
	rand = load Rand Rand->PATH;
	seed = (load Daytime Daytime->PATH)->now();
	for(a := args; a != nil; a = tl a)
		case hd a {
		"-v" =>
			testing->verbose(1);
		"-n" or "-s" =>
			if(tl a == nil)
				break;
			if(hd a == "-n")
				rounds = int hd tl a;
			else
				seed = int hd tl a;
			a = tl a;
		}
	venti = load Venti Venti->PATH;
	if(venti == nil) {
		sys->fprint(sys->fildes(2), "cannot load %s: %r\n", Venti->PATH);
		raise "fail:cannot load venti";
	}
	venti->init();

	run("HonestRead", testHonestRead);
	run("EmptyBlock", testEmptyBlock);
	run("LyingRead", testLyingRead);
	run("ShortRead", testShortRead);
	run("SilentRead", testSilentRead);
	run("HonestWrite", testHonestWrite);
	run("LyingWrite", testLyingWrite);
	run("OldFormat", testOldFormat);
	run("Messages", testMessages);

	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
