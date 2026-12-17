implement TlssuiteTest;

#
# The TLS cipher suites (tlssuite.m), each a module of its own in
# /dis/lib/crypt/suite, as tls.b loads them.  Every one the tree
# builds is there, saying what it is: its id, its version, its key
# exchange, its hash, its lengths and its counts of records.  For
# every one that is there: what seal gives is the plaintext's length
# and the tag's, and open gives the plaintext back, at the lengths
# that cross a block and a record's most; a changed byte of the
# ciphertext, the tag, the nonce, the associated data or the key,
# and a ciphertext shorter than a tag, give nil; seal's answer is
# what Keyring's AEAD gives for the same key, nonce and data.  Known
# answers: OpenSSL's AES-GCM (tests/host/gcm/vectors.txt, those with
# a 12-byte IV and a key of the suite's length, two of them kept
# here), NIST's (SP 800-38D, as tls_crypto_test.b has it) and RFC
# 8439's ChaCha20-Poly1305.  The library the AES-GCM suites share
# (tlsgcm.m) is asked the same.
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "bufio.m";
	bufio: Bufio;
	Iobuf: import bufio;

include "keyring.m";
	kr: Keyring;

include "readdir.m";

include "tlsgcm.m";

include "tlssuite.m";

include "testing.m";
	testing: Testing;
	T: import testing;

TlssuiteTest: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/tlssuite_test.b";
VECTORS: con "/tests/host/gcm/vectors.txt";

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
		t.error("exception: " + e);
	}

	if(testing->done(t))
		passed++;
	else if(t.skipped)
		skipped++;
	else
		failed++;
}

GCM, CHACHA: con iota;

# What each suite the tree builds is
Known: adt {
	id:	int;
	name:	string;
	tls13:	int;
	kex:	int;
	hash:	int;
	keylen:	int;
	ivlen:	int;
	explicit:	int;
	soft:	big;
	hard:	big;
	aead:	int;
};

SOFT: con big (1<<23);
HARD: con big 23000000;

known := array[] of {
	Known(16r1301, "aes-128-gcm-sha256", 1, 0, 32, 16, 12, 0, SOFT, HARD, GCM),
	Known(16r1302, "aes-256-gcm-sha384", 1, 0, 48, 32, 12, 0, SOFT, HARD, GCM),
	Known(16r1303, "chacha20-poly1305-sha256", 1, 0, 32, 32, 12, 0, SOFT, big 0, CHACHA),
	Known(16rC02B, "ecdhe-ecdsa-aes-128-gcm-sha256", 0, Tlssuite->ECDHE, 32, 16, 4, 8, big 0, big 0, GCM),
	Known(16rC02C, "ecdhe-ecdsa-aes-256-gcm-sha384", 0, Tlssuite->ECDHE, 48, 32, 4, 8, big 0, big 0, GCM),
	Known(16rC02F, "ecdhe-rsa-aes-128-gcm-sha256", 0, Tlssuite->ECDHE, 32, 16, 4, 8, big 0, big 0, GCM),
	Known(16rC030, "ecdhe-rsa-aes-256-gcm-sha384", 0, Tlssuite->ECDHE, 48, 32, 4, 8, big 0, big 0, GCM),
	Known(16r009C, "rsa-aes-128-gcm-sha256", 0, Tlssuite->RSA, 32, 16, 4, 8, big 0, big 0, GCM),
	Known(16r009D, "rsa-aes-256-gcm-sha384", 0, Tlssuite->RSA, 48, 32, 4, 8, big 0, big 0, GCM),
};

Piece: adt {
	name:	string;
	m:	Tlssuite;
	k:	ref Known;	# nil: a suite this test knows nothing of
};

pieces: list of ref Piece;

loadpieces(): string
{
	readdir := load Readdir Readdir->PATH;
	if(readdir == nil)
		return sys->sprint("cannot load Readdir: %r");
	(dirs, nil) := readdir->init(Tlssuite->DIR, Readdir->NAME|Readdir->COMPACT);
	for(i := len dirs - 1; i >= 0; i--) {
		n := dirs[i].name;
		if(len n <= 4 || n[len n-4:] != ".dis")
			continue;
		m := load Tlssuite Tlssuite->DIR + "/" + n;
		if(m == nil)
			return sys->sprint("cannot load %s/%s: %r", Tlssuite->DIR, n);
		e := m->init();
		if(e != nil)
			return n + ": init: " + e;
		p := ref Piece(n[0:len n-4], m, nil);
		for(j := 0; j < len known; j++)
			if(known[j].id == m->id())
				p.k = ref known[j];
		pieces = p :: pieces;
	}
	return nil;
}

eq(a, b: array of byte): int
{
	if(a == nil || b == nil || len a != len b)
		return 0;
	for(i := 0; i < len a; i++)
		if(a[i] != b[i])
			return 0;
	return 1;
}

copy(a: array of byte): array of byte
{
	b := array[len a] of byte;
	b[0:] = a;
	return b;
}

cat(a, b: array of byte): array of byte
{
	c := array[len a + len b] of byte;
	c[0:] = a;
	c[len a:] = b;
	return c;
}

unhex(s: string): array of byte
{
	if(s == "-")
		return array[0] of byte;
	b := array[len s/2] of byte;
	for(i := 0; i < len b; i++) {
		v := 0;
		for(k := 0; k < 2; k++) {
			c := s[2*i+k];
			if(c >= 'a')
				v = v*16 + c - 'a' + 10;
			else
				v = v*16 + c - '0';
		}
		b[i] = byte v;
	}
	return b;
}

# bytes that are the same each run and differ by what they are for
fill(n, salt: int): array of byte
{
	b := array[n] of byte;
	for(i := 0; i < n; i++)
		b[i] = byte (i * 131 + salt * 29 + (i >> 8) * 7 + 1);
	return b;
}

# the nonce tls.b gives a piece: its IV and, where a record carries
# part of it, that part
noncelen(m: Tlssuite): int
{
	return m->ivlen() + m->explicitlen();
}

# every suite the tree builds is there, and says what it is
testPresent(t: ref T)
{
	for(j := 0; j < len known; j++) {
		k := ref known[j];
		found := 0;
		for(l := pieces; l != nil; l = tl l) {
			if((hd l).name != k.name)
				continue;
			found = 1;
			m := (hd l).m;
			t.asserteq(m->id(), k.id, k.name + ": its id");
			t.asserteq(m->tls13(), k.tls13, k.name + ": whether it is TLS 1.3's");
			t.asserteq(m->kex(), k.kex, k.name + ": its key exchange");
			t.asserteq(m->hash(), k.hash, k.name + ": its hash");
			t.asserteq(m->keylen(), k.keylen, k.name + ": its key's length");
			t.asserteq(m->ivlen(), k.ivlen, k.name + ": its IV's length");
			t.asserteq(m->explicitlen(), k.explicit, k.name + ": the nonce a record carries");
			t.asserteq(m->taglen(), 16, k.name + ": its tag's length");
			t.assert(m->keysoft() == k.soft, k.name + sys->sprint(": records before a new key: %bd", m->keysoft()));
			t.assert(m->keyhard() == k.hard, k.name + sys->sprint(": records before a reader stops: %bd", m->keyhard()));
		}
		t.assert(found, k.name + " is in " + Tlssuite->DIR);
	}
	# the core's one suite is in /dis itself; the rest are a bridge's
	# (bridge(6)): cnsa1's the two of TLS 1.2 with ECDHE and AES-256
	for(i := 0; i < len known; i++) {
		n := known[i].name;
		want := "web";
		if(n == "aes-256-gcm-sha384")
			want = nil;
		else if(n == "ecdhe-ecdsa-aes-256-gcm-sha384" || n == "ecdhe-rsa-aes-256-gcm-sha384")
			want = "cnsa1";
		for(b := "cnsa1" :: "web" :: nil; b != nil; b = tl b)
			t.asserteq(sys->stat("/bridge/" + hd b + Tlssuite->DIR + "/" + n + ".dis").t0 >= 0, hd b == want,
				n + ": whether it is the " + hd b + " bridge's");
	}
}

# what is sealed is opened, at every length that matters, and is as
# long as it says
testRoundTrip(t: ref T)
{
	sizes := array[] of {1, 2, 15, 16, 17, 31, 32, 33, 255, 4096, 16384, 16385};
	aadlens := array[] of {0, 5, 13};
	for(l := pieces; l != nil; l = tl l) {
		p := hd l;
		m := p.m;
		key := fill(m->keylen(), 1);
		nonce := fill(noncelen(m), 2);
		t.asserteq(len nonce, 12, p.name + ": the nonce is twelve bytes");
		for(i := 0; i < len sizes; i++) {
			pt := fill(sizes[i], 3 + i);
			for(a := 0; a < len aadlens; a++) {
				aad := fill(aadlens[a], 4);
				sealed := m->seal(key, nonce, aad, pt);
				if(sealed == nil) {
					t.error(sys->sprint("%s: seal gave nothing for %d bytes", p.name, len pt));
					continue;
				}
				t.asserteq(len sealed, len pt + m->taglen(), sys->sprint("%s: %d bytes sealed are those and the tag", p.name, len pt));
				t.assert(!eq(sealed[0:len pt], pt) || len pt < 2, sys->sprint("%s: %d bytes are not sent as they are", p.name, len pt));
				back := m->open(key, nonce, aad, sealed);
				t.assert(eq(back, pt), sys->sprint("%s: %d bytes with %d of associated data open as they were", p.name, len pt, len aad));
				again := m->seal(key, nonce, aad, pt);
				t.assert(eq(again, sealed), sys->sprint("%s: the same again for the same key, nonce and data", p.name));
			}
		}
		# its arguments are left as they were
		t.assert(eq(key, fill(m->keylen(), 1)) && eq(nonce, fill(noncelen(m), 2)), p.name + ": the key and the nonce are not written on");
	}
}

# anything changed, and open gives nothing
testTamper(t: ref T)
{
	for(l := pieces; l != nil; l = tl l) {
		p := hd l;
		m := p.m;
		key := fill(m->keylen(), 5);
		nonce := fill(noncelen(m), 6);
		aad := fill(13, 7);
		pt := fill(37, 8);
		sealed := m->seal(key, nonce, aad, pt);
		if(sealed == nil || !eq(m->open(key, nonce, aad, sealed), pt)) {
			t.error(p.name + ": does not open what it sealed");
			continue;
		}
		bad := 0;
		# each byte of the ciphertext and of the tag, a bit at a time
		for(i := 0; i < len sealed; i++)
			for(b := 0; b < 8; b++) {
				c := copy(sealed);
				c[i] ^= byte (1 << b);
				if(m->open(key, nonce, aad, c) != nil)
					bad++;
			}
		t.asserteq(bad, 0, p.name + ": a changed bit of the ciphertext or the tag is refused");
		bad = 0;
		for(i = 0; i < len nonce; i++) {
			c := copy(nonce);
			c[i] ^= byte 1;
			if(m->open(key, c, aad, sealed) != nil)
				bad++;
		}
		t.asserteq(bad, 0, p.name + ": a changed byte of the nonce");
		bad = 0;
		for(i = 0; i < len aad; i++) {
			c := copy(aad);
			c[i] ^= byte 16r80;
			if(m->open(key, nonce, c, sealed) != nil)
				bad++;
		}
		t.asserteq(bad, 0, p.name + ": a changed byte of the associated data");
		t.assert(m->open(key, nonce, aad[0:12], sealed) == nil, p.name + ": associated data cut short");
		t.assert(m->open(key, nonce, cat(aad, array[1] of {byte 0}), sealed) == nil, p.name + ": associated data with a byte more");
		bad = 0;
		for(i = 0; i < len key; i++) {
			c := copy(key);
			c[i] ^= byte 4;
			if(m->open(c, nonce, aad, sealed) != nil)
				bad++;
		}
		t.asserteq(bad, 0, p.name + ": a changed byte of the key");
		# cut, and too short to hold a tag
		t.assert(m->open(key, nonce, aad, sealed[0:len sealed - 1]) == nil, p.name + ": a tag a byte short");
		t.assert(m->open(key, nonce, aad, sealed[1:]) == nil, p.name + ": a ciphertext a byte short");
		for(i = 0; i < m->taglen(); i++)
			if(m->open(key, nonce, aad, sealed[0:i]) != nil)
				t.error(sys->sprint("%s: %d bytes, fewer than a tag, opened", p.name, i));
		# the tag alone is the tag of other data
		t.assert(m->open(key, nonce, aad, sealed[len pt:]) == nil, p.name + ": the tag with no ciphertext");
	}
}

# seal gives what Keyring's AEAD gives, tag after ciphertext
testKeyring(t: ref T)
{
	for(l := pieces; l != nil; l = tl l) {
		p := hd l;
		if(p.k == nil) {
			t.log(sys->sprint("%s (0x%04x): not a suite this test knows", p.name, p.m->id()));
			continue;
		}
		m := p.m;
		key := fill(m->keylen(), 9);
		nonce := fill(noncelen(m), 10);
		aad := fill(5, 11);
		pt := fill(1000, 12);
		ct, tag: array of byte;
		if(p.k.aead == CHACHA)
			(ct, tag) = kr->ccpolyencrypt(pt, aad, key, nonce);
		else
			(ct, tag) = kr->aesgcmencrypt(kr->aesgcmsetup(key, nonce), pt, aad);
		t.assert(eq(m->seal(key, nonce, aad, pt), cat(ct, tag)), p.name + ": Keyring's ciphertext and tag");
	}
}

# one AES-GCM vector asked of everything that is AES-GCM with its
# key's length, and of the library: how many were asked
gcm1(t: ref T, gcm: Tlsgcm, what: string, fl: list of string): int
{
	key := unhex(hd fl); fl = tl fl;
	iv := unhex(hd fl); fl = tl fl;
	aad := unhex(hd fl); fl = tl fl;
	pt := unhex(hd fl); fl = tl fl;
	ct := unhex(hd fl); fl = tl fl;
	tag := unhex(hd fl);
	if(len iv != 12 || len pt == 0)
		return 0;
	want := cat(ct, tag);
	n := 0;
	if(len key == 16 || len key == 32) {
		n++;
		if(!eq(gcm->seal(key, iv, aad, pt), want) || !eq(gcm->open(key, iv, aad, want), pt))
			t.error(sys->sprint("tlsgcm: %s: key %d, aad %d, data %d bytes: not the known answer", what, len key, len aad, len pt));
	}
	for(l := pieces; l != nil; l = tl l) {
		p := hd l;
		if(p.k == nil || p.k.aead != GCM || p.k.keylen != len key)
			continue;
		n++;
		if(!eq(p.m->seal(key, iv, aad, pt), want))
			t.error(sys->sprint("%s: %s: aad %d, data %d bytes: seal is not the known answer", p.name, what, len aad, len pt));
		if(!eq(p.m->open(key, iv, aad, want), pt))
			t.error(sys->sprint("%s: %s: aad %d, data %d bytes: the known answer is not opened", p.name, what, len aad, len pt));
	}
	return n;
}

# NIST SP 800-38D's test case 4 (AES-128, with associated data), and
# one of OpenSSL's for AES-256 from tests/host/gcm/vectors.txt
builtin := array[] of {
	"feffe9928665731c6d6a8f9467308308 cafebabefacedbaddecaf888 feedfacedeadbeeffeedfacedeadbeefabaddad2 "+
	"d9313225f88406e5a55909c5aff5269a86a7a9531534f7da2e4c303d8a318a721c3c0c95956809532fcf0e2449a6b525b16aedf5aa0de657ba637b39 "+
	"42831ec2217774244b7221b784d0d49ce3aa212f2c02a4e035c17e2329aca12e21d514b25466931c7d8f6a5aac84aa051ba30b396a0aac973d58e091 "+
	"5bc94fbc3221a5db94fae95ae7121a47",
	"58935bfcd5061b67c302194ccfd34d492c17033c1ffac808a5218cb57ed0dc35 ee7e62e2179188e3e8eb02c9 999cc89b38c28ed71f16c10459e9c0b5 "+
	"f24f9f1a5594dd9d9dc3542960a5115f7f95c5c26a51bdf5 37b17b6a42e736663e481dc77d5c2dfbb00e2e7adf16b009 1be10bb097bd0931b2cb0320b4337476",
};

testGCMKnown(t: ref T)
{
	gcm := load Tlsgcm Tlsgcm->PATH;
	if(gcm == nil)
		t.fatal(sys->sprint("cannot load %s: %r", Tlsgcm->PATH));
	if((e := gcm->init()) != nil)
		t.fatal("tlsgcm: " + e);
	asked := 0;
	for(i := 0; i < len builtin; i++) {
		(nil, fl) := sys->tokenize(builtin[i], " ");
		n := gcm1(t, gcm, sys->sprint("built-in vector %d", i), fl);
		t.assert(n >= 4, sys->sprint("built-in vector %d asked of the library and the suites with its key: %d", i, n));
		asked += n;
	}
	f := bufio->open(VECTORS, Bufio->OREAD);
	if(f == nil)
		t.log(sys->sprint("no %s here: the built-in vectors alone", VECTORS));
	else {
		nv := 0;
		while((line := f.gets('\n')) != nil) {
			(nf, fl) := sys->tokenize(line, " \t\n");
			if(nf != 7 || hd fl != "gcm")
				continue;
			n := gcm1(t, gcm, sys->sprint("vector %d of %s", ++nv, VECTORS), tl fl);
			asked += n;
		}
		t.assert(nv >= 438, sys->sprint("%d vectors read", nv));
	}
	t.log(sys->sprint("%d known answers checked", asked));
	# what the library refuses.  A key that is none of AES's seals
	# nothing: Keyring raises an exception for it, as it did when the
	# record layer called Keyring itself.
	key := fill(16, 1);
	nonce := fill(12, 2);
	sealed: array of byte;
	how := "nil";
	{
		sealed = gcm->seal(fill(15, 1), nonce, nil, fill(8, 3));
	} exception ex {
	"*" =>
		how = "exception: " + ex;
	}
	t.assert(sealed == nil, "tlsgcm: a key that is none of AES's seals nothing");
	t.log("tlsgcm: a 15-byte key is refused by " + how);
	t.assert(gcm->open(key, nonce, nil, fill(15, 3)) == nil, "tlsgcm: fewer bytes than a tag open as nothing");
}

# RFC 8439 2.8.2
testChaChaKnown(t: ref T)
{
	key := unhex("808182838485868788898a8b8c8d8e8f909192939495969798999a9b9c9d9e9f");
	nonce := unhex("070000004041424344454647");
	aad := unhex("50515253c0c1c2c3c4c5c6c7");
	pt := array of byte "Ladies and Gentlemen of the class of '99: If I could offer you only one tip for the future, sunscreen would be it.";
	want := unhex(
		"d31a8d34648e60db7b86afbc53ef7ec2"
		+ "a4aded51296e08fea9e2b5a736ee62d6"
		+ "3dbea45e8ca9671282fafb69da92728b"
		+ "1a71de0a9e060b2905d6a5b67ecd3b36"
		+ "92ddbd7f2d778b8c9803aee328091b58"
		+ "fab324e4fad675945585808b4831d7bc"
		+ "3ff4def08e4b7a9de576d26586cec64b"
		+ "6116"
		+ "1ae10b594f09e26a7e902ecbd0600691");
	n := 0;
	for(l := pieces; l != nil; l = tl l) {
		p := hd l;
		if(p.k == nil || p.k.aead != CHACHA)
			continue;
		n++;
		t.assert(eq(p.m->seal(key, nonce, aad, pt), want), p.name + ": RFC 8439's ciphertext and tag");
		t.assert(eq(p.m->open(key, nonce, aad, want), pt), p.name + ": and they open");
	}
	t.asserteq(n, 1, "one ChaCha20-Poly1305 suite asked");
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	bufio = load Bufio Bufio->PATH;
	kr = load Keyring Keyring->PATH;
	testing = load Testing Testing->PATH;
	if(testing == nil) {
		sys->fprint(sys->fildes(2), "cannot load testing module: %r\n");
		raise "fail:cannot load testing";
	}
	if(bufio == nil || kr == nil) {
		sys->fprint(sys->fildes(2), "cannot load Bufio or Keyring: %r\n");
		raise "fail:cannot load";
	}
	testing->init();
	for(a := args; a != nil; a = tl a)
		if(hd a == "-v")
			testing->verbose(1);

	e := loadpieces();
	if(e != nil) {
		sys->fprint(sys->fildes(2), "tlssuite_test: %s\n", e);
		raise "fail:cannot load the suites";
	}

	run("Present", testPresent);
	run("RoundTrip", testRoundTrip);
	run("Tamper", testTamper);
	run("Keyring", testKeyring);
	run("GCMKnown", testGCMKnown);
	run("ChaChaKnown", testChaChaKnown);

	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
