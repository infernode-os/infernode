implement VentiSealTest;

#
# Sealed venti blocks (venti(2)): what the client writes with a key is
# encrypted before the server has it, and what it reads is opened again.
#
#   Vectors       three blocks byte for byte against a model written in
#                 Python from the manual's description
#                 (tests/host/venti_seal/model.py)
#   OtherSiv      a block whose tag is right and whose siv is not its
#                 plaintext's refused (GCM alone would take it)
#   Changed       every byte of a sealed block changed in turn, a block
#                 cut or lengthened, or read as another type: refused
#   Keys          the same bytes: one block under one key, another under
#                 another; the wrong key and a destroyed one refused,
#                 naming the key
#   Sizes         1 byte to the most a block holds; none and one more refused
#   OnServer      through a session: nothing of the plaintext reaches the
#                 server, it comes back whole, a second write is the same
#                 score, and no bytes are still the zero score
#   PlainRefused  with keys, a block that is not sealed is refused; with
#                 none, a sealed root says it is sealed and under what
#   PlainAsBefore a session with no key writes what it is given
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "keyring.m";
	kr: Keyring;

include "venti.m";
	venti: Venti;
	Vmsg, Score, Session, Sealkey: import venti;

include "testing.m";
	testing: Testing;
	T: import testing;

VentiSealTest: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/venti_seal_test.b";

passed := 0;
failed := 0;
skipped := 0;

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

K: array of byte;

hex(d: array of byte): string
{
	s := "";
	for(i := 0; i < len d; i++)
		s += sys->sprint("%.2ux", int d[i]);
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

pattern(n: int): array of byte
{
	d := array[n] of byte;
	for(i := 0; i < n; i++)
		d[i] = byte (i*7);
	return d;
}

testVectors(t: ref T)
{
	k := Sealkey.new(K);
	t.assertseq(hex(venti->seal(k, venti->Datatype, array of byte "hello, venti")), "767365616c31f50a0ef40847f9be6e39dcbad2444d005c207a6d0d78a2cc7d3078c5326d772f3bb7b85574e3dacde20ab6286d84b09b79413015131f6b228991524d61ad769353661612cc25948632fb2e287390", "a data block");
	t.assertseq(hex(venti->seal(k, venti->Roottype, array of byte "x")), "767365616c31f50a0ef40847f9be6e39dcbad2444d005c206d99c8d9fe9e7bf212c82e08b6964f6b9b625fdedc6dd48eb9e3e23669ab8b0381bc5308e28d3b2e553ee6cb861c774ef3", "a root block of a byte");
	d := venti->seal(k, venti->Datatype, pattern(8192));
	digest := array[Keyring->SHA384dlen] of byte;
	kr->sha384(d, len d, digest, nil);
	t.assertseq(hex(digest), "535b6e0fb9072c57fb05d35fc47230122401447b6947267b92e5bca947e6ba6d32bb3e2f6256111dc048663da8e9cf0d", "8192 bytes");
}

# sealed with the key, its tag right, but its siv not made from what it holds
testOtherSiv(t: ref T)
{
	h := "767365616c31f50a0ef40847f9be6e39dcbad2444d005c200000000000000000000000000000000000000000000000000000000000000000feeeae8957d9aca5e3177c3f203206563bd557efe0e88e2bf5fc1ba9";
	b := array[len h/2] of byte;
	for(i := 0; i < len b; i++)
		b[i] = byte (nib(h[2*i])<<4 | nib(h[2*i+1]));
	(p, err) := venti->unseal(Sealkey.new(K) :: nil, venti->Datatype, b);
	t.assert(p == nil && contains(err, "is not what its key"), "refused: " + err);
}

nib(c: int): int
{
	if(c >= 'a')
		return c-'a'+10;
	return c-'0';
}

testChanged(t: ref T)
{
	k := Sealkey.new(K);
	d := pattern(100);
	b := venti->seal(k, venti->Datatype, d);
	(p, err) := venti->unseal(k :: nil, venti->Datatype, b);
	t.assert(same(p, d), "opens: " + err);
	taken := 0;
	for(i := 0; i < len b; i++){
		b[i] ^= byte 1;
		(p, nil) = venti->unseal(k :: nil, venti->Datatype, b);
		if(p != nil)
			taken++;
		b[i] ^= byte 1;
	}
	t.asserteq(taken, 0, "blocks opened with a bit changed");
	for(i = 0; i < len b; i++)
		if(venti->unseal(k :: nil, venti->Datatype, b[0:i]).t0 != nil)
			taken++;
	t.asserteq(taken, 0, "blocks opened cut short");
	long := array[len b + 1] of {* => byte 0};
	long[0:] = b;
	t.assert(venti->unseal(k :: nil, venti->Datatype, long).t0 == nil, "a block with a byte after it refused");
	t.assert(venti->unseal(k :: nil, venti->Dirtype, b).t0 == nil, "a data block is not a directory's");
}

testKeys(t: ref T)
{
	k := Sealkey.new(K);
	k2 := Sealkey.new(pattern(32));
	d := pattern(1000);
	b := venti->seal(k, venti->Datatype, d);
	t.assert(same(b, venti->seal(Sealkey.new(K), venti->Datatype, d)), "one key, one block");
	b2 := venti->seal(k2, venti->Datatype, d);
	t.assert(!same(b, b2), "another key, another block");
	t.assert(!same(b[72-16:], b2[72-16:]), "and other ciphertext");
	(p, err) := venti->unseal(k2 :: nil, venti->Datatype, b);
	t.assert(p == nil && contains(err, k.idtext()), "another key refused, naming the block's: " + err);
	(p, err) = venti->unseal(k2 :: k :: nil, venti->Datatype, b);
	t.assert(same(p, d), "found among several");
	gone := Sealkey.lost(k.id, "destroyed on 2030-01-01");
	(p, err) = venti->unseal(k2 :: gone :: nil, venti->Datatype, b);
	t.assert(p == nil && contains(err, "destroyed on 2030-01-01"), "a destroyed key says so: " + err);
	t.assert(venti->seal(gone, venti->Datatype, d) == nil, "nothing sealed under a destroyed key");
	t.assert(Sealkey.new(K[0:31]) == nil, "a key of 31 bytes refused");
}

testSizes(t: ref T)
{
	k := Sealkey.new(K);
	most := venti->Maxlumpsize - venti->Sealsize;
	for(l := 1 :: 2 :: 15 :: 16 :: 17 :: 8192 :: most :: nil; l != nil; l = tl l){
		d := pattern(hd l);
		b := venti->seal(k, venti->Datatype, d);
		t.asserteq(len b, hd l + venti->Sealsize, "sealed length");
		t.assert(same(venti->unseal(k :: nil, venti->Datatype, b).t0, d), sys->sprint("%d bytes back", hd l));
	}
	t.assert(venti->seal(k, venti->Datatype, pattern(most+1)) == nil, "one byte too many refused");
	t.assert(venti->seal(k, venti->Datatype, array[0] of byte) == nil, "no bytes refused");
}

contains(s, sub: string): int
{
	for(i := 0; i + len sub <= len s; i++)
		if(s[i:i+len sub] == sub)
			return 1;
	return 0;
}

score(d: array of byte): Score
{
	digest := array[Keyring->SHA384dlen] of byte;
	kr->sha384(d, len d, digest, nil);
	return Score(digest);
}

# a venti server keeping what it is given; each block written goes to seen
server(fd: ref Sys->FD, seen: chan of array of byte)
{
	b := array[1] of byte;
	while(sys->read(fd, b, 1) == 1 && b[0] != byte '\n')
		;
	v := array of byte "venti-384-test\n";
	sys->write(fd, v, len v);
	blocks: list of array of byte;
	for(;;){
		(m, err) := Vmsg.read(fd);
		if(m == nil || err != nil)
			return;
		r: ref Vmsg;
		pick x := m {
		Thello =>
			r = ref Vmsg.Rhello(0, x.tid, "test", 0, 0);
		Tread =>
			d: array of byte;
			for(l := blocks; l != nil; l = tl l)
				if(score(hd l).eq(x.score))
					d = hd l;
			if(d == nil || len d > x.n)
				r = ref Vmsg.Rerror(0, x.tid, "no such block, or longer than asked");
			else
				r = ref Vmsg.Rread(0, x.tid, d);
		Twrite =>
			blocks = x.data :: blocks;
			seen <-= x.data;
			r = ref Vmsg.Rwrite(0, x.tid, score(x.data));
		* =>
			r = ref Vmsg.Rerror(0, m.tid, "not served");
		}
		p := r.pack();
		if(p == nil || sys->write(fd, p, len p) != len p)
			return;
	}
}

session(t: ref T): (ref Session, chan of array of byte)
{
	p := array[2] of ref Sys->FD;
	if(sys->pipe(p) < 0)
		t.fatal(sys->sprint("pipe: %r"));
	seen := chan[16] of array of byte;
	spawn server(p[1], seen);
	p[1] = nil;
	s := Session.new(p[0]);
	if(s == nil)
		t.fatal(sys->sprint("session: %r"));
	return (s, seen);
}

testOnServer(t: ref T)
{
	(s, seen) := session(t);
	s.key = Sealkey.new(K);
	d := pattern(8192);
	(ok, sc) := s.write(venti->Datatype, d);
	t.asserteq(ok, 0, "written");
	b := <-seen;
	t.asserteq(len b, 8192 + venti->Sealsize, "what the server has is sealed");
	t.assert(sc.eq(score(b)), "its score is that of what the server has");
	runs := 0;
	for(i := 0; i + 16 <= len b; i++)
		if(same(b[i:i+16], d[0:16]))
			runs++;
	t.asserteq(runs, 0, "the plaintext seen by the server");
	t.assert(same(s.read(sc, venti->Datatype, 8192), d), sys->sprint("read back: %r"));
	(nil, sc2) := s.write(venti->Datatype, d);
	<-seen;
	t.assert(sc.eq(sc2), "written again, the same score");
	t.assert(s.read(sc, venti->Dirtype, 8192) == nil, "not read as another type");
	(ok, sc) = s.write(venti->Datatype, array[0] of byte);
	t.assert(ok == 0 && sc.eq(Score.zero()), "no bytes, the zero score");
	<-seen;
	z := s.read(Score.zero(), venti->Datatype, 8192);
	t.assert(z != nil && len z == 0, "and read back");
}

testPlainRefused(t: ref T)
{
	(s, seen) := session(t);
	d := pattern(venti->Rootsize);
	(nil, plain) := s.write(venti->Roottype, d);
	<-seen;
	s.key = Sealkey.new(K);
	(nil, sealed) := s.write(venti->Roottype, d);
	<-seen;
	s.key = nil;
	t.assert(same(s.read(plain, venti->Roottype, venti->Rootsize), d), "a plain root without keys");
	t.assert(s.read(sealed, venti->Roottype, venti->Rootsize) == nil, "a sealed root without keys refused");
	e := sys->sprint("%r");
	t.assert(contains(e, "sealed under key " + Sealkey.new(K).idtext()), "saying so: " + e);
	s.keys = Sealkey.new(K) :: nil;
	t.assert(same(s.read(sealed, venti->Roottype, venti->Rootsize), d), "and with its key read");
	t.assert(s.read(plain, venti->Roottype, venti->Rootsize) == nil, "a plain root with keys refused");
	e = sys->sprint("%r");
	t.assert(contains(e, "not sealed"), "saying so: " + e);
}

testPlainAsBefore(t: ref T)
{
	(s, seen) := session(t);
	d := pattern(500);
	(nil, sc) := s.write(venti->Datatype, d);
	t.assert(same(<-seen, d), "the server has the bytes themselves");
	t.assert(same(s.read(sc, venti->Datatype, 500), d), "and gives them back");
	# data that begins as a sealed block does is only data
	b := venti->seal(Sealkey.new(K), venti->Datatype, d);
	(nil, sc) = s.write(venti->Datatype, b);
	<-seen;
	t.assert(same(s.read(sc, venti->Datatype, len b), b), "a sealed block stored as data comes back as it is");
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	kr = load Keyring Keyring->PATH;
	testing = load Testing Testing->PATH;
	venti = load Venti Venti->PATH;
	if(testing == nil || venti == nil){
		sys->fprint(sys->fildes(2), "cannot load modules: %r\n");
		raise "fail:load";
	}
	testing->init();
	venti->init();
	for(a := args; a != nil; a = tl a)
		if(hd a == "-v")
			testing->verbose(1);
	K = array[32] of byte;
	for(i := 0; i < 32; i++)
		K[i] = byte i;

	run("Vectors", testVectors);
	run("OtherSiv", testOtherSiv);
	run("Changed", testChanged);
	run("Keys", testKeys);
	run("Sizes", testSizes);
	run("OnServer", testOnServer);
	run("PlainRefused", testPlainRefused);
	run("PlainAsBefore", testPlainAsBefore);

	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
