implement JspqTest;

#
# ML-KEM and ML-DSA as a page's crypto.subtle has them (jspq(.b)): keys
# from their seeds, signatures and secrets against answers made elsewhere
# (OpenSSL's, web-platform-tests') and against Keyring's ML-KEM, each
# taking what the other made; and what is not a key, a signature or a
# ciphertext refused.
#

include "sys.m";
	sys: Sys;
include "draw.m";
include "keyring.m";
	kr: Keyring;
include "testing.m";
	testing: Testing;
	T: import testing;
include "../appl/lib/js/jspq.m";
	pq: Jspq;

JspqTest: module
{
	init:	fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/jspq_test.b";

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

bytes(s: string): array of byte
{
	a := array[len s / 2] of byte;
	for(i := 0; i < len a; i++) {
		a[i] = byte toint(s[2*i:2*i+2]);
	}
	return a;
}

toint(s: string): int
{
	v := 0;
	for(i := 0; i < len s; i++) {
		c := s[i];
		if(c >= 'a')
			c -= 'a' - 10;
		else
			c -= '0';
		v = v*16 + c;
	}
	return v;
}

hex(a: array of byte): string
{
	s := "";
	for(i := 0; i < len a; i++)
		s += sys->sprint("%.2x", int a[i]);
	return s;
}

sum(a: array of byte): string
{
	d := array[Keyring->SHA256dlen] of byte;
	kr->sha256(a, len a, d, nil);
	return hex(d);
}

upto(n: int): array of byte
{
	a := array[n] of byte;
	for(i := 0; i < n; i++)
		a[i] = byte i;
	return a;
}

copy(a: array of byte): array of byte
{
	b := array[len a] of byte;
	b[0:] = a;
	return b;
}

testSha3(t: ref T)
{
	d := array[32] of byte;
	for(n := 0; n < 300; n += 7) {
		kr->sha3_256(upto(n), n, d);
		if(hex(d) != hex(pq->sha3_256(upto(n))))
			t.error(sys->sprint("SHA3-256 of %d bytes is not Keyring's", n));
	}
	t.assertseq(hex(pq->shake256(nil, 32)), "46b9dd2b0ba88d13233b3feb743eeb243fcd52ea62b81b82b50c27646ed5762f", "SHAKE256 of nothing");
}

testKemKeys(t: ref T)
{
	(ek, nil) := pq->kemkey(2, bytes("a526c1a4847a68ad53d6e31fe7b798e4608c4117538308cdf5c07ae2f45e866d763cadcb194bbd901625a3354e95b95082eba1318da00b2898128e1e38fc81d3"));
	t.assertseq(sum(ek), "05da6bf3c3214ffeb92feed9676872406a98b683a14f17b4adae5abb5256686c", "ML-KEM-512's key of a seed");
	(ek, nil) = pq->kemkey(3, upto(64));
	t.assertseq(sum(ek), "0b7934c83125c788995e2ba6bd761e33046b3e40571be53e023309a29f398cc9", "ML-KEM-768's");
	(ek, nil) = pq->kemkey(4, upto(64));
	t.assertseq(sum(ek), "c7b8fa0aa471d5ae18922d6ccad5b31e1d84f92ae723abfd13747018740a8530", "ML-KEM-1024's");
	t.assert(pq->kemok(4, ek), "a public key is one");
	t.assert(!pq->kemok(3, ek), "... of its own size alone");
	ek[0] = byte 16rff;
	ek[1] |= byte 15;
	t.assert(!pq->kemok(4, ek), "a coefficient past the modulus is none");
}

theirs(k: int, ek: array of byte): (array of byte, array of byte)
{
	if(k == 3)
		return kr->mlkem768_encaps(ek);
	return kr->mlkem1024_encaps(ek);
}

opened(k: int, dk, c: array of byte): array of byte
{
	if(k == 3)
		return kr->mlkem768_decaps(dk, c);
	return kr->mlkem1024_decaps(dk, c);
}

testKemKeyring(t: ref T)
{
	for(k := 3; k <= 4; k++)
		for(i := 0; i < 3; i++) {
			seed := upto(64);
			seed[i] ^= byte 16r55;
			(ek, dk) := pq->kemkey(k, seed);
			(c, ss) := theirs(k, ek);
			t.assertseq(hex(pq->kemdec(k, dk, c)), hex(ss), "what Keyring sends is opened");
			(c, ss) = pq->kemenc(k, ek, seed[0:32]);
			t.assertseq(hex(opened(k, dk, c)), hex(ss), "what is sent Keyring opens");
			c[i*400] ^= byte 1;
			r := pq->kemdec(k, dk, c);
			t.assertsne(hex(r), hex(ss), "one changed gives another secret");
			t.assertseq(hex(r), hex(opened(k, dk, c)), "... the one Keyring gives");
			t.assert(pq->kemdec(k, dk, c[1:]) == nil, "one cut short is refused");
		}
	(ek, dk) := pq->kemkey(2, upto(64));
	(c, ss) := pq->kemenc(2, ek, upto(32));
	t.asserteq(len c, 768, "ML-KEM-512 sends 768 bytes");
	t.assertseq(hex(pq->kemdec(2, dk, c)), hex(ss), "and opens them");
}

# (set, seed, message, context, randomness, the SHA-256 of the signature)
KATS := array[] of {
	(65, "dfa99b650eaf36dc759ce0151a77d4ec3ee57a9591e29d35e634f8214a625d69", "", "", "0000000000000000000000000000000000000000000000000000000000000000", "f72696389cd27cdc0083f487332262f141c3139ad72b423db17f4659808bc827"),
	(65, "dfa99b650eaf36dc759ce0151a77d4ec3ee57a9591e29d35e634f8214a625d69", "", "e4c4e7fac427e1ea51289ade7539347d31525ed422c0629027db0d420b8df9206869f83e3b932ba91c7bb3be5af4aacd9cbd7d75a907fa030d1cbbe46050f210408e6f801ff14198db0422f7d4d79cbf2fef9e033680dd2e802613ee5ebf55e67542aa4ab1b7a01b54b1bfbefa8fc24deb7117978e3fd55a4b3d97a2e35c449d059d9071a61bb92e38f72bc4450fb4b8dcaf77dc9acbac887b45cb5b0083524d239a3fb80e3f1753004e11894c73a43d4ce934abfbae57af30e4e783", "c17d7b0d37dc37ae77a0525ce4cc032b018efb57730afc675f0bd206d6ad47da", "6598a9aa4a9a0e24a9a3a4cc58e50d54b4e485e4fd27948029f5df1924f89f25"),
	(87, "49a4d812b67f062a71d22c9af34c642ff6bf7f8a2666bf4d2f9a3c8bdb6a5e6b", "", "", "0000000000000000000000000000000000000000000000000000000000000000", "1fe4c6cec51240cd26a00904e2ffd21600b8efd2d43380a7e43231631fcc2ae0"),
	(87, "49a4d812b67f062a71d22c9af34c642ff6bf7f8a2666bf4d2f9a3c8bdb6a5e6b", "", "77708caef0ff874175a27d266a3ffbbb40b3162e597697e81176dc9832dbe2808931663efa58785c759f816b1e48ba", "b9568eab6cb95d6d2a3088f96459e2b4718a8617f15ec5e5bada575bb54574b6", "9c1d8033502be2e83d244ffe91f94010b69b569fdea16a1891b036dd0e41712b")
};

testDsa(t: ref T)
{
	(pk, nil) := pq->dsakey(44, upto(32));
	t.assertseq(sum(pk), "9f107644c1084526af3bc8098680b05499a2325a644e388fb4f970e058d19d46", "ML-DSA-44's key of a seed");
	(pk, nil) = pq->dsakey(65, upto(32));
	t.assertseq(sum(pk), "d666806e11cee19a7c989f7445f90dd419cf4d2d51db8c0fdb4c0f0a542238c9", "ML-DSA-65's");
	(pk, nil) = pq->dsakey(87, upto(32));
	t.assertseq(sum(pk), "91dc389cfaa01470b7f66eee45a4ae9026d154817c754dfe22298b3fa241ffcd", "ML-DSA-87's");
	for(i := 0; i < len KATS; i++) {
		(set, seed, m, ctx, rnd, want) := KATS[i];
		sk: array of byte;
		(pk, sk) = pq->dsakey(set, bytes(seed));
		sig := pq->dsasign(set, sk, bytes(m), bytes(ctx), bytes(rnd));
		t.assertseq(sum(sig), want, sys->sprint("ML-DSA-%d's signature is OpenSSL's", set));
		t.assert(pq->dsaverify(set, pk, bytes(m), bytes(ctx), sig), "... and verifies");
	}
}

testDsaRefused(t: ref T)
{
	sets := array[] of {44, 65, 87};
	for(i := 0; i < len sets; i++) {
		set := sets[i];
		(pk, sk) := pq->dsakey(set, upto(32));
		m := array of byte "what is signed";
		ctx := array of byte "for what";
		sig := pq->dsasign(set, sk, m, ctx, upto(32));
		t.assert(pq->dsaverify(set, pk, m, ctx, sig), "a signature verifies");
		t.assert(!pq->dsaverify(set, pk, m, nil, sig), "with no other context");
		t.assert(!pq->dsaverify(set, pk, array of byte "what is Signed", ctx, sig), "of no other message");
		t.assert(!pq->dsaverify(set, pk, m, ctx, sig[1:]), "whole alone");
		for(at := 0; at < len sig; at += len sig / 23) {
			s := copy(sig);
			s[at] ^= byte 1;
			if(pq->dsaverify(set, pk, m, ctx, s))
				t.error(sys->sprint("ML-DSA-%d: byte %d changed and it verifies", set, at));
		}
		s := copy(sig);	# (the hints' unused places are zeros: a signature has one form)
		for(at = len s - 9; int s[at] != 0 && at > 0; at--)
			;
		s[at] = byte 1;
		t.assert(!pq->dsaverify(set, pk, m, ctx, s), "in the one form it has");
		t.assert(pq->dsasign(set, sk, m, array[256] of {* => byte 0}, upto(32)) == nil, "a context of 256 bytes is refused");
	}
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	kr = load Keyring Keyring->PATH;
	testing = load Testing Testing->PATH;
	pq = load Jspq Jspq->PATH;
	if(testing == nil || pq == nil) {
		sys->fprint(sys->fildes(2), "cannot load: %r\n");
		raise "fail:load";
	}
	testing->init();
	pq->init();
	for(; args != nil; args = tl args)
		if(hd args == "-v")
			testing->verbose(1);
	run("Sha3", testSha3);
	run("KemKeys", testKemKeys);
	run("KemKeyring", testKemKeyring);
	run("Dsa", testDsa);
	run("DsaRefused", testDsaRefused);
	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
