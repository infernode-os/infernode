implement DiskcryptTest;

#
# diskcrypt(2), an encrypted volume on a file: what is written is read
# back at any offset and length (Model: random reads and writes against
# an array, -n of them, -s seed), the device holds none of it in clear,
# the header's two copies (one lost, damaged or older is made again; both
# lost is no volume), what is no key refused, slots changed, and a unit
# torn between two writes reading as the parts of each.
# tests/host/diskcrypt_test.sh has Python read a volume from the
# description, and gefs on one.
#

include "sys.m";
	sys: Sys;
include "draw.m";
include "keyring.m";
include "keyslot.m";
	ks: Keyslot;
	Slot: import ks;
include "diskcrypt.m";
	dc: Diskcrypt;
	Vol, Header: import dc;
include "testing.m";
	testing: Testing;
	T: import testing;

DiskcryptTest: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/diskcrypt_test.b";
DIR: con "/tmp/diskcrypt_test";
Size: con 6*1024*1024;

passed := 0;
failed := 0;
skipped := 0;
steps := 600;
seed := 1;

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

rnd(n: int): int
{
	seed = seed*1103515245 + 12345;
	return ((seed>>8) & 16r7fffff) % n;
}

# an empty device of Size bytes
blank(name: string): string
{
	f := DIR + "/" + name;
	fd := sys->create(f, Sys->ORDWR, 8r600);
	z := array[65536] of {* => byte 0};
	for(i := 0; i < Size; i += len z)
		sys->pwrite(fd, z, len z, big i);
	return f;
}

mk(t: ref T, name: string): (string, ref Vol, array of byte, list of string)
{
	f := blank(name);
	(v, secret, texts, err) := dc->create(f, 0);
	if(err != nil)
		t.fatal("create: " + err);
	return (f, v, secret, texts);
}

raw(f: string, off: big, n: int): array of byte
{
	b := array[n] of byte;
	if(sys->pread(sys->open(f, Sys->OREAD), b, n, off) != n)
		return nil;
	return b;
}

poke(f: string, off: big, b: array of byte)
{
	sys->pwrite(sys->open(f, Sys->OWRITE), b, len b, off);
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

testModel(t: ref T)
{
	(f, v, secret, nil) := mk(t, "model");
	n := int v.hdr.datalen;
	t.asserteq(n, Size - Diskcrypt->Dataoff - Diskcrypt->Hdrsize, "the data's length");
	# what a new volume holds is whatever the device did, deciphered: write it all first
	model := array[n] of byte;
	for(i := 0; i < n; i++)
		model[i] = byte rnd(256);
	for(i = 0; i < n; i += 65536)
		if(v.write(model[i:], min(65536, n-i), big i) != min(65536, n-i))
			t.fatal(sys->sprint("filling: %r"));
	for(i = 0; i < steps; i++){
		off := rnd(n);
		l := 1 + rnd(40000);
		case rnd(4) {
		0 =>	off -= off % Diskcrypt->Unit;	# whole units, as a file system writes
			l = (1 + rnd(8)) * Diskcrypt->Unit;
		1 =>	l = 1 + rnd(40);
		}
		if(off + l > n)
			l = n - off;
		if(rnd(2)){
			b := array[l] of byte;
			for(j := 0; j < l; j++)
				b[j] = byte rnd(256);
			if(v.write(b, l, big off) != l)
				t.fatal(sys->sprint("step %d: write %d at %d: %r", i, l, off));
			model[off:] = b;
		}else{
			b := array[l] of byte;
			if(v.read(b, l, big off) != l)
				t.fatal(sys->sprint("step %d: read %d at %d: %r", i, l, off));
			if(!same(b, model[off:off+l]))
				t.fatal(sys->sprint("step %d: %d bytes at %d are not what was written", i, l, off));
		}
	}
	# opened again, all of it
	(v2, err) := dc->open(f, secret, 1);
	t.assertnil(err, "opened again");
	b := array[n] of byte;
	for(i = 0; i < n; i += 65536)
		v2.read(b[i:], min(65536, n-i), big i);
	t.assert(same(b, model), "all of it read back by another opening");
	# the device has none of it: no unit of the device is the model's
	d := raw(f, big Diskcrypt->Dataoff, n);
	clear := 0;
	for(i = 0; i < n; i += 16)
		if(same(d[i:i+16], model[i:i+16]))
			clear++;
	t.asserteq(clear, 0, "blocks in clear on the device");

	# the ends
	e := array[100] of byte;
	t.asserteq(v.read(e, 100, big n), 0, "a read at the end");
	t.asserteq(v.read(e, 100, big (n-30)), 30, "a read across the end");
	t.asserteq(v.read(e, 100, big n + big 1000000), 0, "a read past the end");
	t.asserteq(v.write(e, 100, big (n-30)), -1, "a write across the end");
	t.asserteq(v.write(e, 100, big -4096), -1, "a write before the start");
	t.asserteq(v.read(e, 100, big -1), -1, "a read before the start");
	t.asserteq(v2.write(e, 100, big 0), -1, "a write to a volume open to read");
	# and nothing outside the data was written by any of it
	(nil, err) = dc->open(f, secret, 1);
	t.assertnil(err, "the headers are as they were");
}

min(a, b: int): int
{
	if(a < b)
		return a;
	return b;
}

testKeys(t: ref T)
{
	(f, v, secret, texts) := mk(t, "keys");
	t.asserteq(len texts, 2, "two recovery keys");
	t.asserteq(len v.hdr.slots, 2, "two slots");
	(l, err) := dc->headers(f);
	t.assert(err == nil && len l == 2, "both copies read");
	# each recovery key gives the secret, and the secret opens it
	for(sl := (hd l).slots; sl != nil; sl = tl sl){
		(s, e) := ks->recover(hd sl, (hd l).id, hd texts);
		if((hd sl).name == "recovery1")
			t.assert(s != nil && same(s, secret), "the first key opens its slot: " + e);
		else
			t.assert(s == nil, "and not the other's");
	}
	wrong := array[len secret] of byte;
	wrong[0:] = secret;
	wrong[5] ^= byte 1;
	(nil, err) = dc->open(f, wrong, 1);
	t.assert(err != nil, "a secret one bit off: " + err);
	(nil, err) = dc->open(f, secret[0:31], 1);
	t.assert(err != nil, "a short secret: " + err);
	(nil, err) = dc->open(f, nil, 1);
	t.assert(err != nil, "no secret");

	# another volume's key is another key: the same plaintext, other bytes
	(g, w, nil, nil) := mk(t, "keys2");
	p := array[4096] of {* => byte 'x'};
	v.write(p, len p, big 0);
	w.write(p, len p, big 0);
	t.assert(!same(raw(f, big Diskcrypt->Dataoff, 4096), raw(g, big Diskcrypt->Dataoff, 4096)), "two volumes, two ciphertexts");
	# and the same in two units of one
	v.write(p, len p, big 4096);
	t.assert(!same(raw(f, big Diskcrypt->Dataoff, 4096), raw(f, big (Diskcrypt->Dataoff+4096), 4096)), "two units, two ciphertexts");

	# create refuses what it would destroy
	(nil, nil, nil, err) = dc->create(f, 0);
	t.assert(err != nil, "a volume made over a volume: " + err);
	(nil, nil, nil, err) = dc->create(f, 1);
	t.assert(err != nil, "even forced: " + err);
	h := blank("used");
	poke(h, big 100, array of byte "a file system");
	(nil, nil, nil, err) = dc->create(h, 0);
	t.assert(err != nil, "a device that is not empty: " + err);
	(nil, nil, nil, err) = dc->create(h, 1);
	t.assertnil(err, "unless forced");
	small := DIR + "/small";
	sys->pwrite(sys->create(small, Sys->ORDWR, 8r600), array[1024*1024] of {* => byte 0}, 1024*1024, big 0);
	(nil, nil, nil, err) = dc->create(small, 0);
	t.assert(err != nil, "a megabyte: " + err);
	(nil, nil, nil, err) = dc->create(DIR + "/absent", 0);
	t.assert(err != nil, "no device: " + err);
}

testHeader(t: ref T)
{
	(f, v, secret, nil) := mk(t, "header");
	p := array of byte "what the volume holds";
	v.write(p, len p, big 12345);
	a := raw(f, big 0, Diskcrypt->Hdrsize);
	t.assert(same(a, raw(f, v.hdr.backup, Diskcrypt->Hdrsize)), "the two copies are the same");
	zero := array[Diskcrypt->Hdrsize] of {* => byte 0};

	holds := "";
	# the first copy gone, as when a disk's start is written over
	poke(f, big 0, zero);
	(l, err) := dc->headers(f);
	t.assert(err == nil && len l == 1, "one copy left is a volume");
	(w, e) := dc->open(f, secret, 1);
	t.assertnil(e, "opened to read by the copy at the end");
	t.assert(same(raw(f, big 0, 16), zero[0:16]), "which writes nothing");
	(w, e) = dc->open(f, secret, 0);
	t.assertnil(e, "opened to write");
	t.assert(same(raw(f, big 0, Diskcrypt->Hdrsize), a), "and the first copy is made again");
	b := array[len p] of byte;
	w.read(b, len b, big 12345);
	holds = string b;
	t.assertseq(holds, string p, "the data as it was");

	# the copy at the end gone
	poke(f, v.hdr.backup, zero);
	(w, e) = dc->open(f, secret, 0);
	t.assertnil(e, "opened by the first copy");
	t.assert(same(raw(f, v.hdr.backup, Diskcrypt->Hdrsize), a), "and the copy at the end made again");

	# one byte of the first copy changed, in each kind of line
	for(i := 0; i < len a && a[i] != byte 0; i += 37){
		c := array[1] of {a[i] ^ byte 1};
		poke(f, big i, c);
		(w, e) = dc->open(f, secret, 0);
		if(e != nil)
			t.error(sys->sprint("byte %d of the first copy changed: %s", i, e));
		else if(!same(raw(f, big 0, Diskcrypt->Hdrsize), a))
			t.error(sys->sprint("byte %d of the first copy changed: not put right", i));
	}
	# a byte past the text, where there are zeros
	poke(f, big 60000, array[1] of {byte 7});
	(w, e) = dc->open(f, secret, 0);
	t.assert(e == nil && same(raw(f, big 0, Diskcrypt->Hdrsize), a), "a byte in the padding");

	# both changed: no volume, whatever the secret
	poke(f, big 20, array[1] of {a[20] ^ byte 1});
	poke(f, v.hdr.backup + big 20, array[1] of {a[20] ^ byte 1});
	(nil, e) = dc->open(f, secret, 0);
	t.assert(e != nil, "both copies changed alike: " + e);
	poke(f, big 0, a);
	poke(f, v.hdr.backup, a);

	# slots changed: a third, then back to two; never fewer
	(w, e) = dc->open(f, secret, 0);
	(s3, text3, e3) := ks->recovery(w.hdr.id, "third", secret);
	t.assertnil(e3, "a third slot");
	three := s3 :: w.hdr.slots;
	wrong := array[len secret] of {* => byte 3};
	t.assert(w.setslots(wrong, three) != nil, "slots are not changed without the secret");
	t.assertnil(w.setslots(secret, three), "slots changed");
	t.asserteq(w.hdr.gen, 2, "which is the header's second form");
	(l, nil) = dc->headers(f);
	t.assert(len l == 2 && (hd l).gen == 2 && (hd tl l).gen == 2 && len (hd l).slots == 3, "in both copies");
	(sec, re) := ks->recover(hd (hd l).slots, (hd l).id, text3);
	t.assert(sec != nil && same(sec, secret), "the new key opens it: " + re);
	t.assert(w.setslots(secret, s3 :: nil) != nil, "one slot is too few");
	many: list of ref Slot;
	for(i = 0; i < Diskcrypt->Maxslots+1; i++)
		many = s3 :: many;
	t.assert(w.setslots(secret, many) != nil, "seventeen too many");
	(l, nil) = dc->headers(f);
	t.assert((hd l).gen == 2, "and neither changed the header");

	# an older copy at the start, as when a write of the header was cut after the first
	poke(f, big 0, a);
	(l, nil) = dc->headers(f);
	t.assert((hd l).gen == 2 && (hd tl l).gen == 1, "the newer copy first");
	(w, e) = dc->open(f, secret, 0);
	t.assert(e == nil && w.hdr.gen == 2 && len w.hdr.slots == 3, "the newer copy is the header");
	(l, nil) = dc->headers(f);
	t.assert((hd tl l).gen == 2, "and the older made the same");
	b = array[len p] of byte;
	w.read(b, len b, big 12345);
	t.assertseq(string b, string p, "the data as it was, through all of it");

	# what is not a header
	poke(f, big 0, zero);
	poke(f, w.hdr.backup, zero);
	(nil, e) = dc->headers(f);
	t.assert(e != nil, "no header: " + e);
	(nil, e) = dc->open(f, secret, 0);
	t.assert(e != nil, "nothing opened");
}

# numbers no volume has, in both copies: refused before any is used
testHostile(t: ref T)
{
	(f, v, secret, nil) := mk(t, "hostile");
	a := raw(f, big 0, Diskcrypt->Hdrsize);
	for(n := 0; a[n] != byte '\n'; n++)
		;
	first := string a[0:n];
	(nil, w) := sys->tokenize(first, " ");
	id := hd tl tl w;
	lines := array[] of {
		"diskcrypt 2 " + id + " 1 4096 1048576 4194304 6225920",	# another form
		"diskcrypt 1 " + id + " 1 512 1048576 4194304 6225920",	# another unit
		"diskcrypt 1 " + id + " 1 4096 0 4194304 6225920",		# data over the header
		"diskcrypt 1 " + id + " 1 4096 4096 4194304 6225920",
		"diskcrypt 1 " + id + " 1 4096 1048576 99999999999 6225920",	# past the device
		"diskcrypt 1 " + id + " 1 4096 1048576 4194304 99999999993856",
		"diskcrypt 1 " + id + " 1 4096 1048576 4194305 6225920",	# not whole units
		"diskcrypt 1 " + id + " 1 4096 1048577 4194304 6225920",
		"diskcrypt 1 " + id + " 1 4096 1048576 0 6225920",
		"diskcrypt 1 " + id + " 0 4096 1048576 4194304 6225920",
		"diskcrypt 1 " + id + " -1 4096 1048576 4194304 6225920",
		"diskcrypt 1 " + id + " 1 4096 1048576 -4096 6225920",
		"diskcrypt 1 " + id + " 1 4096 01048576 4194304 6225920",
		"diskcrypt 1 " + id + " 1 4096 1048576 4194304 6225920 7",
		"diskcrypt 1 " + id + " 1 4096 1048576 4194304",
		"diskcrypt 1 zz 1 4096 1048576 4194304 6225920",
		"diskcrypt 1 " + id + " 99999999999999999999 4096 1048576 4194304 6225920",
	};
	for(i := 0; i < len lines; i++){
		b := array[Diskcrypt->Hdrsize] of {* => byte 0};
		l := array of byte lines[i];
		b[0:] = l;
		rest := len a - n;
		if(rest > len b - len l)
			rest = len b - len l;
		b[len l:] = a[n:n+rest];
		poke(f, big 0, b);
		poke(f, v.hdr.backup, b);
		(nil, e) := dc->open(f, secret, 0);
		if(e == nil)
			t.error("taken: " + lines[i]);
		(hl, nil) := dc->headers(f);
		if(hl != nil)
			t.error("read as a header: " + lines[i]);
	}
	# bytes that are no text, a header with no end, one of slots alone
	junk := array[Diskcrypt->Hdrsize] of byte;
	for(i = 0; i < len junk; i++)
		junk[i] = byte (rnd(255) + 1);
	poke(f, big 0, junk);
	poke(f, v.hdr.backup, junk);
	(nil, e) := dc->open(f, secret, 0);
	t.assert(e != nil, "64K of noise: " + e);
	poke(f, big 0, a);
	(nil, e) = dc->open(f, secret, 0);
	t.assertnil(e, "and the true header back opens it");
}

# A unit cut between an old write and a new one is, block for block, one
# or the other: XTS's blocks do not depend on each other.
testTorn(t: ref T)
{
	(f, v, nil, nil) := mk(t, "torn");
	old := array[4096] of {* => byte 'o'};
	new := array[4096] of {* => byte 'n'};
	v.write(old, 4096, big 8192);
	co := raw(f, big (Diskcrypt->Dataoff+8192), 4096);
	v.write(new, 4096, big 8192);
	# the device kept the first 1024 bytes of the new write
	poke(f, big (Diskcrypt->Dataoff+8192+1024), co[1024:]);
	b := array[4096] of byte;
	v.read(b, 4096, big 8192);
	t.assert(same(b[0:1024], new[0:1024]) && same(b[1024:], old[1024:]), "a torn unit is the new part and the old part");
	# cut inside a block: that block is noise, the others as they were
	v.write(new, 4096, big 8192);
	poke(f, big (Diskcrypt->Dataoff+8192+1000), co[1000:]);
	v.read(b, 4096, big 8192);
	t.assert(same(b[0:992], new[0:992]) && same(b[1008:], old[1008:]) && !same(b[992:1008], new[992:1008]) && !same(b[992:1008], old[992:1008]),
		"cut inside a block, that block alone is neither");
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
	for(a := tl args; a != nil; a = tl a)
		case hd a {
		"-v" =>
			testing->verbose(1);
		"-n" =>
			a = tl a;
			steps = int hd a;
		"-s" =>
			a = tl a;
			seed = int hd a;
		}
	dc = load Diskcrypt Diskcrypt->PATH;
	ks = load Keyslot Keyslot->PATH;
	if(dc == nil || ks == nil){
		sys->fprint(sys->fildes(2), "cannot load diskcrypt: %r\n");
		raise "fail:cannot load diskcrypt";
	}
	if((err := dc->init()) != nil){
		sys->fprint(sys->fildes(2), "%s\n", err);
		raise "fail:init";
	}
	ks->init();
	sys->create(DIR, Sys->OREAD, Sys->DMDIR|8r700);

	run("Model", testModel);
	run("Keys", testKeys);
	run("Header", testHeader);
	run("Hostile", testHostile);
	run("Torn", testTorn);

	for(l := "model" :: "keys" :: "keys2" :: "used" :: "small" :: "header" :: "hostile" :: "torn" :: nil; l != nil; l = tl l)
		sys->remove(DIR + "/" + hd l);
	sys->remove(DIR);
	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
