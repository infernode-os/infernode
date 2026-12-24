implement AesxtsTest;

#
# Keyring's XTS-AES-256 (aesxtssetup, aesxts; libsec/aesxts.c): the known
# answers of tests/host/xts/vectors.txt where the file is (OpenSSL's, and
# a reference from IEEE 1619: gen.py there), the standard's vector 10
# kept here, and what is refused.  tests/host/armcrypto_test.sh has the C
# beneath it under sanitizers and for constant time.
#

include "sys.m";
	sys: Sys;
include "draw.m";
include "bufio.m";
	bufio: Bufio;
	Iobuf: import bufio;
include "keyring.m";
	kr: Keyring;
include "testing.m";
	testing: Testing;
	T: import testing;

AesxtsTest: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/aesxts_test.b";
VECTORS: con "/tests/host/xts/vectors.txt";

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

unhex(s: string): array of byte
{
	a := array[len s/2] of byte;
	for(i := 0; i < len a; i++)
		a[i] = byte (hexv(s[2*i])<<4 | hexv(s[2*i+1]));
	return a;
}

hexv(c: int): int
{
	if(c >= '0' && c <= '9')
		return c-'0';
	return c-'a'+10;
}

hex(a: array of byte): string
{
	s := "";
	for(i := 0; i < len a; i++)
		s += sys->sprint("%.2ux", int a[i]);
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

# IEEE Std 1619-2007 Annex B, vector 10: the key is digits of e and of pi
STDKEY: con "2718281828459045235360287471352662497757247093699959574966967627"+
	"3141592653589793238462643383279502884197169399375105820974944592";

testStandard(t: ref T)
{
	s := kr->aesxtssetup(unhex(STDKEY));
	t.assert(s != nil, "the standard's key");
	b := array[512] of byte;
	for(i := 0; i < len b; i++)
		b[i] = byte i;
	kr->aesxts(s, big 16rff, b, len b, Keyring->Encrypt);
	t.assertseq(hex(b[0:16]), "1c3b3a102f770386e4836c99e370cf9b", "vector 10's first block");
	kr->aesxts(s, big 16rff, b, len b, Keyring->Decrypt);
	ok := 1;
	for(i = 0; i < len b; i++)
		if(b[i] != byte i)
			ok = 0;
	t.assert(ok, "and back");
	# only buf[0:n]
	c := array[64] of {* => byte 7};
	kr->aesxts(s, big 1, c, 32, Keyring->Encrypt);
	t.assert(c[32] == byte 7 && c[63] == byte 7 && !(c[0] == byte 7 && c[1] == byte 7), "no more than n bytes");
}

testVectors(t: ref T)
{
	f := bufio->open(VECTORS, Bufio->OREAD);
	if(f == nil)
		t.skip(VECTORS + " is not here");
	n := 0;
	while((l := f.gets('\n')) != nil){
		(nf, fl) := sys->tokenize(l, " \n");
		if(nf != 5 || hd fl != "xts")
			continue;
		key := unhex(hd tl fl);
		unit := big hd tl tl fl;
		pt := unhex(hd tl tl tl fl);
		ct := unhex(hd tl tl tl tl fl);
		s := kr->aesxtssetup(key);
		b := array[len pt] of byte;
		b[0:] = pt;
		kr->aesxts(s, unit, b, len b, Keyring->Encrypt);
		if(!same(b, ct))
			t.error(sys->sprint("vector %d: %d bytes of unit %bud not the vector's", n, len pt, unit));
		kr->aesxts(s, unit, b, len b, Keyring->Decrypt);
		if(!same(b, pt))
			t.error(sys->sprint("vector %d does not decrypt", n));
		n++;
	}
	t.assert(n >= 90, sys->sprint("%d vectors", n));
}

refused(t: ref T, what: string, f: ref fn(): int)
{
	{
		r := f();
		t.error(what + sys->sprint(": taken (%d)", r));
	} exception e {
	"*" =>
		t.log(what + ": " + e);
	}
}

goodkey(): array of byte
{
	return unhex(STDKEY);
}

k0(): int { kr->aesxtssetup(nil); return 0; }
k32(): int { kr->aesxtssetup(goodkey()[0:32]); return 0; }
k63(): int { kr->aesxtssetup(goodkey()[0:63]); return 0; }
k65(): int { kr->aesxtssetup(array[65] of {* => byte 1}); return 0; }
ksame(): int { kr->aesxtssetup(array[64] of {* => byte 9}); return 0; }
n0(): int { kr->aesxts(kr->aesxtssetup(goodkey()), big 0, array[16] of byte, 0, 0); return 0; }
n15(): int { kr->aesxts(kr->aesxtssetup(goodkey()), big 0, array[16] of byte, 15, 0); return 0; }
n17(): int { kr->aesxts(kr->aesxtssetup(goodkey()), big 0, array[32] of byte, 17, 0); return 0; }
npast(): int { kr->aesxts(kr->aesxtssetup(goodkey()), big 0, array[16] of byte, 32, 0); return 0; }
nneg(): int { kr->aesxts(kr->aesxtssetup(goodkey()), big 0, array[16] of byte, -16, 0); return 0; }
nilbuf(): int { kr->aesxts(kr->aesxtssetup(goodkey()), big 0, nil, 16, 0); return 0; }
nilstate(): int { kr->aesxts(nil, big 0, array[16] of byte, 16, 0); return 0; }
dir2(): int { kr->aesxts(kr->aesxtssetup(goodkey()), big 0, array[16] of byte, 16, 2); return 0; }
toobig(): int { kr->aesxts(kr->aesxtssetup(goodkey()), big 0, array[(1<<24)+16] of byte, (1<<24)+16, 0); return 0; }

testRefused(t: ref T)
{
	refused(t, "no key", k0);
	refused(t, "a 32-byte key (AES-128)", k32);
	refused(t, "a 63-byte key", k63);
	refused(t, "a 65-byte key", k65);
	refused(t, "a key of equal halves", ksame);
	refused(t, "a unit of no bytes", n0);
	refused(t, "a unit of 15 bytes", n15);
	refused(t, "a unit of 17 bytes", n17);
	refused(t, "a unit past its array", npast);
	refused(t, "a negative length", nneg);
	refused(t, "no buffer", nilbuf);
	refused(t, "no state", nilstate);
	refused(t, "a direction that is neither", dir2);
	refused(t, "a unit past 2^20 blocks", toobig);
	# the most a unit may be is taken
	b := array[1<<24] of byte;
	s := kr->aesxtssetup(goodkey());
	kr->aesxts(s, big 3, b, len b, Keyring->Encrypt);
	kr->aesxts(s, big 3, b, len b, Keyring->Decrypt);
	z := 0;
	for(i := 0; i < len b; i += 4099)
		z |= int b[i];
	t.asserteq(z, 0, "2^20 blocks there and back");
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	bufio = load Bufio Bufio->PATH;
	kr = load Keyring Keyring->PATH;
	testing = load Testing Testing->PATH;
	if(testing == nil){
		sys->fprint(sys->fildes(2), "cannot load testing module: %r\n");
		raise "fail:cannot load testing";
	}
	testing->init();
	for(a := args; a != nil; a = tl a)
		if(hd a == "-v")
			testing->verbose(1);

	run("Standard", testStandard);
	run("Vectors", testVectors);
	run("Refused", testRefused);

	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
