implement CryptTest;

#
# crypt(1): what it encrypts it gives back, whatever the length; and a
# file cut anywhere is refused, as is one changed (unless it is still
# given back exactly), what was written of it being the beginning of what
# was encrypted.  The records of a file are each
# authenticated and nothing said which was the last: a file cut short was
# decrypted as far as it went, and that was success.
#
# And the header, in clear, names the algorithm: one that said "clear",
# which ssl(3) takes with no key, was decrypted under any key.
#
# crypt_test [-v] [-n files] [-s seed]
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "rand.m";
	rand: Rand;

include "testing.m";
	testing: Testing;
	T: import testing;

CryptTest: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

Command: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/crypt_test.b";

passed := 0;
failed := 0;
skipped := 0;
files := 2;	# each run makes a key, half a second and more
seed := 1;

# "an older file\n" under abc, by crypt as it was before the end mark
Old: con "303031350a616c67206165735f3235365f67636d303038350a70626b6466325f736861333834203230303030302033623536373630353538623865613730306565626434653936316663323463386266396466613638663266656262343933356530386665373731396165636637801e9a2263c45be6a24d6f774f540d27848acbd67e01c654f102454983cc3a7b";

# "a current file\n" under abc, by crypt as it was with the end mark and
# before the algorithm went into the key: aes_256_gcm, then hmac_sha384
Ended: con "303031350a616c67206165735f3235365f67636d303038390a70626b6466325f73686133383420323030303030203964343936393366356566653633636461663963626363326336633030333737306461396162663364323162616638363461323332653534616637373132356620656e64801f36f7db46e0540d2ece3fb3f935de486dcb91d7690f53e69ea3830050c6afa580214e1c6da3bae5493d5f28c36c24ffc04445baf1e90c358cfe4d5ee48924381645c0";
Endedhmac: con "303031350a616c6720686d61635f736861333834303038390a70626b6466325f73686133383420323030303030203565313561303632326632626339653838616261633130666231303266613734303139666437613431303832373634306362323662366233393132623433336420656e64803f0030317e06f22ed499376dba22ce8beb8aa4d7da9a5d08839f85f020f5ee8e12ae8f4cb95144702b2142b3411da28a31612063757272656e742066696c650a80418da5bb2e36213900525b8a421bc3aa61db106636d67e0d3ab09c116a1ae80fc5f47407138b4f9b6722c081c0a946ac37637279707420656e64000000000000000f";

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

feed(fd: ref Sys->FD, b: array of byte)
{
	{
		for(o := 0; o < len b; ){
			n := len b - o;
			if(n > 5000)
				n = 5000;
			if(sys->write(fd, b[o:o+n], n) != n)
				break;
			o += n;
		}
	} exception {
	"write on closed pipe" =>
		;
	}
}

command(args: list of string, in, out: ref Sys->FD, done: chan of string)
{
	sys->pctl(Sys->NEWPGRP|Sys->FORKFD, nil);
	null := sys->open("/dev/null", Sys->OWRITE);
	sys->dup(in.fd, 0);
	sys->dup(out.fd, 1);
	sys->dup(null.fd, 2);
	in = out = null = nil;
	sys->pctl(Sys->NEWFD, 0 :: 1 :: 2 :: nil);
	c := load Command "/dis/crypt.dis";
	{
		c->init(nil, args);
	} exception e {
	"*" =>
		done <-= e;
		exit;
	}
	done <-= nil;
}

# crypt with args on in: its status and its output
crypt(args: list of string, in: array of byte): (string, array of byte)
{
	i := array[2] of ref Sys->FD;
	o := array[2] of ref Sys->FD;
	sys->pipe(i);
	sys->pipe(o);
	done := chan[1] of string;
	spawn command("crypt" :: args, i[0], o[0], done);
	i[0] = o[0] = nil;
	# a pipe is read to its end when no one has its other: the feeder
	# keeps ours until it has written all
	spawn feed(i[1], in);
	i[1] = nil;
	buf := array[8192] of byte;
	got := array[0] of byte;
	while((n := sys->read(o[1], buf, len buf)) > 0){
		g := array[len got + n] of byte;
		g[0:] = got;
		g[len got:] = buf[0:n];
		got = g;
	}
	return (<-done, got);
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

prefix(a, b: array of byte): int
{
	return len a <= len b && same(a, b[0:len a]);
}

copy(a: array of byte): array of byte
{
	b := array[len a] of byte;
	b[0:] = a;
	return b;
}

Key: con "a key";

testRoundTrip(t: ref T)
{
	sizes := array[] of {0, 17, 8175, 8192, 40000};
	for(l := "aes_256_gcm" :: "hmac_sha384" :: nil; l != nil; l = tl l)
		for(i := 0; i < len sizes; i++){
			if(hd l == "hmac_sha384" && i != 3)
				continue;
			b := array[sizes[i]] of byte;
			for(j := 0; j < len b; j++)
				b[j] = byte rand->rand(256);
			(e, c) := crypt("-a" :: hd l :: "-k" :: Key :: nil, b);
			t.assertnil(e, sys->sprint("%s: %d bytes encrypted", hd l, len b));
			p: array of byte;
			(e, p) = crypt("-d" :: "-k" :: Key :: nil, c);
			t.assert(e == nil && same(p, b), sys->sprint("%s: %d bytes given back", hd l, len b));
		}
}

testDamage(t: ref T)
{
	for(i := 0; i < files; i++){
		b := array[rand->rand(30000)] of byte;
		for(j := 0; j < len b; j++)
			b[j] = byte rand->rand(256);
		alg := "aes_256_gcm";
		if(i % 2 == 1)
			alg = "hmac_sha384";
		(nil, c) := crypt("-a" :: alg :: "-k" :: Key :: nil, b);
		for(k := 0; k < 4; k++){
			what: string;
			d: array of byte;
			at := rand->rand(len c);
			if(k < 2){
				what = sys->sprint("cut to %d of %d", at, len c);
				d = c[0:at];
			}else{
				bit := rand->rand(8);
				what = sys->sprint("bit %d of byte %d of %d changed", bit, at, len c);
				d = copy(c);
				d[at] ^= byte (1<<bit);
			}
			(e, p) := crypt("-d" :: "-k" :: Key :: nil, d);
			# a few bits of the header, in clear, say nothing: the
			# newline of a count, the case of a digit of the salt
			t.assert(e != nil || k >= 2 && same(p, b), sys->sprint("%s, %d bytes, %s: refused", alg, len b, what));
			t.assert(prefix(p, b), sys->sprint("%s, %d bytes, %s: only what was encrypted is written", alg, len b, what));
		}
	}
}

find(b: array of byte, s: string): int
{
	w := array of byte s;
	for(i := 0; i + len w <= len b; i++)
		if(same(b[i:i+len w], w))
			return i;
	return -1;
}

# the header is in clear: what can be done to it
testHeader(t: ref T)
{
	b := array of byte "pay the bearer";
	(nil, c) := crypt("-k" :: Key :: nil, b);
	i := find(c, " end alg");
	if(i < 0)
		t.fatal("no end alg in the header");
	# the message's length is written before it, as decimal text
	(hs, he) := (find(c, "pbkdf2_sha384"), i + 8);
	n := he - hs;
	old := sys->sprint("%.4d\n", n);
	at := find(c, old);
	t.assertne(at, -1, "the header's message is found");
	d := array[len c - 8] of byte;
	d[0:] = c[0:i];
	d[i:] = c[he:];
	d[at:] = array of byte sys->sprint("%.4d\n", n-8);
	(e, p) := crypt("-d" :: "-k" :: Key :: nil, d);
	t.assert(e != nil && len p == 0, "a file whose header no longer says it has an end is refused");
	d = array[len c - 4] of byte;
	d[0:] = c[0:i+4];
	d[i+4:] = c[he:];
	d[at:] = array of byte sys->sprint("%.4d\n", n-4);
	(e, p) = crypt("-d" :: "-k" :: Key :: nil, d);
	t.assert(e != nil && len p == 0, "a file whose header no longer says the algorithm is in the key is refused");

	j := find(c, "200000");
	d = copy(c);
	d[j:] = array of byte "999999";
	(e, nil) = crypt("-d" :: "-k" :: "other" :: nil, d);
	t.assert(e != nil, "other iterations are another key");
	# as many as there is room for: refused, not worked at for an hour
	big1 := array[len c + 5] of byte;
	big1[0:] = c[0:j];
	big1[j:] = array of byte "20000000000";
	big1[j+11:] = c[j+6:];
	big1[at:] = array of byte sys->sprint("%.4d\n", n+5);
	was := sys->millisec();
	(e, nil) = crypt("-d" :: "-k" :: Key :: nil, big1);
	t.assert(e != nil && sys->millisec() - was < 5000, "a header that asks for years of work is refused at once");
}

# a message as msgio writes it
msg(s: string): array of byte
{
	return array of byte (sys->sprint("%.4d\n", len array of byte s) + s);
}

# an ssl(3) record with no cipher and no digest: the length, then the bytes
record(b: array of byte): array of byte
{
	r := array[2 + len b] of byte;
	r[0] = byte (16r80 | len b >> 8);
	r[1] = byte len b;
	r[2:] = b;
	return r;
}

cat(l: list of array of byte): array of byte
{
	n := 0;
	for(m := l; m != nil; m = tl m)
		n += len hd m;
	b := array[n] of byte;
	n = 0;
	for(; l != nil; l = tl l){
		b[n:] = hd l;
		n += len hd l;
	}
	return b;
}

# a file with no key in it: its header names alg, its records are in
# clear, and its end mark (no secret) is right
forged(alg, kdf: string, body: array of byte): array of byte
{
	mark := array[9 + 8] of {* => byte 0};
	mark[0:] = array of byte "crypt end";
	mark[9 + 7] = byte len body;
	return cat(msg("alg " + alg) :: msg("pbkdf2_sha384 200000 109cec46ca651ea1254c1b66ae99754e7a3013ec87c8bbea391cc366270d79d4" + kdf) :: record(body) :: record(mark) :: nil);
}

# the header names the algorithm, and whoever makes the file writes it
testAlgorithm(t: ref T)
{
	body := array of byte "attacker text\n";
	kdfs := array[] of {" end alg", " end", ""};
	names := array[] of {"clear", "none", "null", "", "clear clear", "aes_256_gcm clear", "clear aes_256_gcm", "hmac_sha384 clear", "CLEAR", "rc4_256", "sha1", "md5"};
	for(i := 0; i < len names; i++)
		for(k := 0; k < len kdfs; k++){
			(e, p) := crypt("-d" :: "-k" :: "the owner's key" :: nil, forged(names[i], kdfs[k], body));
			t.assert(e != nil && len p == 0, sys->sprint("a file in clear whose header says \"alg %s\" and \"%s\" is refused under a key, nothing written (status %q, %d bytes written)", names[i], kdfs[k], e, len p));
		}
	# and the algorithms that do take the key do not take its records
	for(k = 0; k < len kdfs; k++){
		(e, p) := crypt("-d" :: "-k" :: "the owner's key" :: nil, forged("aes_256_gcm", kdfs[k], body));
		t.assert(e != nil && len p == 0, "a file in clear whose header says aes_256_gcm is refused");
		(e, p) = crypt("-d" :: "-k" :: "the owner's key" :: nil, forged("hmac_sha384", kdfs[k], body));
		t.assert(e != nil && len p == 0, "a file in clear whose header says hmac_sha384 is refused");
	}

	# nor is one made
	for(i = 0; i < len names; i++){
		(e, c) := crypt("-a" :: names[i] :: "-k" :: Key :: nil, body);
		t.assert(e != nil && len c == 0, sys->sprint("-a '%s' is refused, nothing written", names[i]));
	}

	# the name is in the key: a header changed to the other algorithm
	# (their names are as long) is another key, whatever the records
	(nil, c) := crypt("-k" :: Key :: nil, body);
	at := find(c, "alg aes_256_gcm");
	t.assertne(at, -1, "the header names aes_256_gcm");
	d := copy(c);
	d[at:] = array of byte "alg hmac_sha384";
	(e, p) := crypt("-d" :: "-k" :: Key :: nil, d);
	t.assert(e != nil && len p == 0, "a header changed to hmac_sha384 is refused");
	(nil, c) = crypt("-a" :: "hmac_sha384" :: "-k" :: Key :: nil, body);
	at = find(c, "alg hmac_sha384");
	d = copy(c);
	d[at:] = array of byte "alg aes_256_gcm";
	(e, p) = crypt("-d" :: "-k" :: Key :: nil, d);
	t.assert(e != nil && len p == 0, "a header changed to aes_256_gcm is refused");
}

testKeys(t: ref T)
{
	b := array of byte "pay the bearer";
	(e, c) := crypt("-k" :: Key :: nil, b);
	(e, nil) = crypt("-d" :: "-k" :: "a kez" :: nil, c);
	t.assert(e != nil, "the wrong key is refused");
	(e, nil) = crypt("-k" :: "" :: nil, b);
	t.assert(e != nil, "no key is refused");

	f := "/tmp/crypt_test.key";
	fd := sys->create(f, Sys->OWRITE, 8r600);
	if(fd == nil)
		t.fatal(sys->sprint("cannot make %s: %r", f));
	sys->fprint(fd, "%s\n", Key);
	fd = nil;
	(e, c) = crypt("-f" :: f :: nil, b);
	p: array of byte;
	(e, p) = crypt("-d" :: "-k" :: Key :: nil, c);
	t.assert(e == nil && same(p, b), "a key file's last newline is not of the key");
	sys->remove(f);
}

testOlder(t: ref T)
{
	b := unhex(Old);
	(e, p) := crypt("-d" :: "-k" :: "abc" :: nil, b);
	t.assertnil(e, "a file by the crypt before this one is decrypted");
	t.assertseq(string p, "an older file\n", "and is what it was");

	# and one by the crypt that marked the end, the algorithm not yet in the key
	(e, p) = crypt("-d" :: "-k" :: "abc" :: nil, unhex(Ended));
	t.assert(e == nil && string p == "a current file\n", "a file with the end mark alone is decrypted (aes_256_gcm)");
	(e, p) = crypt("-d" :: "-k" :: "abc" :: nil, unhex(Endedhmac));
	t.assert(e == nil && string p == "a current file\n", "a file with the end mark alone is decrypted (hmac_sha384)");
	(e, p) = crypt("-d" :: "-k" :: "abd" :: nil, unhex(Ended));
	t.assert(e != nil && len p == 0, "and not under another key");
}

unhex(s: string): array of byte
{
	b := array[len s / 2] of byte;
	for(i := 0; i < len b; i++)
		b[i] = byte (hexd(s[2*i])*16 + hexd(s[2*i+1]));
	return b;
}

hexd(c: int): int
{
	if(c >= 'a')
		return c - 'a' + 10;
	return c - '0';
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	testing = load Testing Testing->PATH;
	rand = load Rand Rand->PATH;
	if(testing == nil || rand == nil){
		sys->fprint(sys->fildes(2), "cannot load modules: %r\n");
		raise "fail:load";
	}
	testing->init();
	testing->own();

	for(a := args; a != nil; a = tl a)
		case hd a {
		"-v" =>
			testing->verbose(1);
		"-n" =>
			if(tl a != nil){
				a = tl a;
				files = int hd a;
			}
		"-s" =>
			if(tl a != nil){
				a = tl a;
				seed = int hd a;
			}
		}
	rand->init(seed);

	run("RoundTrip", testRoundTrip);
	run("Damage", testDamage);
	run("Header", testHeader);
	run("Algorithm", testAlgorithm);
	run("Keys", testKeys);
	run("Older", testOlder);

	testing->reap();
	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
