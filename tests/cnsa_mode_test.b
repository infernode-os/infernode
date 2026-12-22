implement CnsaModeTest;

#
# CNSA 2.0's rule for the keys made and taken by InferNode's own
# authentication (docs/compliance/CNSA-2.0.md): ML-DSA-87 for
# signatures, SHA-384 or SHA-512 under them, a Diffie-Hellman modulus
# of 3072 bits or more.  It was a mode (/env/cnsamode) and is now the
# one form: there is no switch.
#
# When it was a mode it chose only what a program made when it was
# asked for nothing: in it, createsignerkey -a rsa -b 512 made a 512-bit
# RSA signer, the key file's modulus was 2048 bits, mkauthinfo signed
# with whatever key it was given.  Each now asks login(2)'s cnsakey,
# cnsaalg and cnsahash, always.  (logind and the login client are in
# login_test.b.)
#

include "sys.m";
	sys: Sys;
include "draw.m";
include "keyring.m";
	kr: Keyring;
	IPint: import kr;
include "security.m";
	login: Login;
include "testing.m";
	testing: Testing;
	T: import testing;

CnsaModeTest: module
{
	init:	fn(nil: ref Draw->Context, args: list of string);
};

Command: module
{
	init:	fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/cnsa_mode_test.b";

passed := 0;
failed := 0;
skipped := 0;

dir: string;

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

# A command in an environment of its own, its complaints kept off the
# console: nil if it ended well, or how it ended.
cmd(args: list of string): string
{
	c := chan of string;
	spawn cmdproc(args, c);
	return <-c;
}

cmdproc(args: list of string, c: chan of string)
{
	sys->pctl(Sys->FORKENV|Sys->FORKNS|Sys->NEWFD, 0 :: 1 :: 2 :: nil);
	# mkauthinfo and createsignerkey say why on the console
	sys->bind("/dev/null", "/dev/cons", Sys->MREPL);
	null := sys->open("/dev/null", Sys->OWRITE);
	if(null != nil)
		sys->dup(null.fd, 2);
	m := load Command "/dis/auth/" + hd args + ".dis";
	if(m == nil){
		c <-= sys->sprint("can't load %s: %r", hd args);
		return;
	}
	{
		m->init(nil, args);
	} exception e {
	"*" =>
		c <-= e;
		return;
	}
	c <-= nil;
}

exists(f: string): int
{
	(ok, nil) := sys->stat(f);
	return ok >= 0;
}

refused(t: ref T, what: string, file: string, args: list of string)
{
	sys->remove(file);
	r := cmd(args);
	t.assert(r != nil, what + " is refused");
	t.assert(!exists(file), what + " writes no key file");
}

testCreatesignerkey(t: ref T)
{
	f := dir + "/sk";
	# an algorithm other than ML-DSA-87, or a size, is refused
	refused(t, "-a rsa -b 2048", f, "createsignerkey" :: "-a" :: "rsa" :: "-b" :: "2048" :: "-f" :: f :: "signer" :: nil);
	refused(t, "-a ed25519", f, "createsignerkey" :: "-a" :: "ed25519" :: "-f" :: f :: "signer" :: nil);
	refused(t, "-a mldsa65", f, "createsignerkey" :: "-a" :: "mldsa65" :: "-f" :: f :: "signer" :: nil);
	refused(t, "-a slhdsa256s", f, "createsignerkey" :: "-a" :: "slhdsa256s" :: "-f" :: f :: "signer" :: nil);
	refused(t, "-b 4096", f, "createsignerkey" :: "-b" :: "4096" :: "-f" :: f :: "signer" :: nil);
	refused(t, "-c -a ed25519", f, "createsignerkey" :: "-c" :: "-a" :: "ed25519" :: "-f" :: f :: "signer" :: nil);
	refused(t, "-a ed25519 -c", f, "createsignerkey" :: "-a" :: "ed25519" :: "-c" :: "-f" :: f :: "signer" :: nil);
	refused(t, "-a rsa -b 3072 -c", f, "createsignerkey" :: "-a" :: "rsa" :: "-b" :: "3072" :: "-c" :: "-f" :: f :: "signer" :: nil);
	refused(t, "-a rsa -b 512", f, "createsignerkey" :: "-a" :: "rsa" :: "-b" :: "512" :: "-f" :: f :: "signer" :: nil);
	refused(t, "-a ed25519 -b 2048", f, "createsignerkey" :: "-a" :: "ed25519" :: "-b" :: "2048" :: "-f" :: f :: "signer" :: nil);

	# what it makes, asked for nothing, -a mldsa87 or -c (taken,
	# changing nothing): ML-DSA-87, SHA-384, RFC 3526's 3072-bit group
	cases := array[] of {
		("createsignerkey" :: "-f" :: f :: "signer" :: nil, "no options"),
		("createsignerkey" :: "-a" :: "mldsa87" :: "-f" :: f :: "signer" :: nil, "-a mldsa87"),
		("createsignerkey" :: "-c" :: "-f" :: f :: "signer" :: nil, "-c"),
	};
	for(i := 0; i < len cases; i++){
		(args, what) := cases[i];
		sys->remove(f);
		t.assertnil(cmd(args), what + ": a key is made");
		info := kr->readauthinfo(f);
		if(info == nil){
			t.error(what + ": no key file");
			continue;
		}
		t.assertseq(info.mysk.sa.name, "mldsa87", what + ": the algorithm");
		t.assertseq(info.cert.ha, "sha384", what + ": the certificate's hash");
		t.asserteq(info.p.bits(), 3072, what + ": the modulus's bits");
		(p, nil) := login->group(15);
		t.assert(info.p.eq(p), what + ": the modulus is RFC 3526's group 15");
		t.assertnil(login->cnsakey(info), what + ": the key file is CNSA's");
	}
}

# an Ed25519 signer's key file, which createsignerkey no longer makes
edsigner(f: string): int
{
	sk := kr->genSK("ed25519", "signer", 0);
	if(sk == nil)
		return -1;
	pk := kr->sktopk(sk);
	b := array of byte kr->pktostr(pk);
	cert := kr->sign(sk, 0, kr->sha256(b, len b, nil, nil), "sha256");
	(p, nil) := login->group(14);
	info := ref Keyring->Authinfo(sk, pk, cert, pk, IPint.inttoip(2), p);
	return kr->writeauthinfo(f, info);
}

testMkauthinfo(t: ref T)
{
	ed := dir + "/sk.ed";
	pq := dir + "/sk.pq";
	out := dir + "/ai";
	t.assert(edsigner(ed) >= 0, "an Ed25519 signer");
	t.assertnil(cmd("createsignerkey" :: "-f" :: pq :: "signer" :: nil), "an ML-DSA-87 signer");

	refused(t, "mkauthinfo with an Ed25519 signer", out, "mkauthinfo" :: "-k" :: "key=" + ed :: "alice" :: out :: nil);

	sys->remove(out);
	t.assertnil(cmd("mkauthinfo" :: "-k" :: "key=" + pq :: "alice" :: out :: nil), "mkauthinfo with a CNSA signer");
	info := kr->readauthinfo(out);
	if(info != nil){
		t.assertnil(login->cnsakey(info), "the key made is CNSA's");
		t.assertseq(info.mypk.owner, "alice", "and alice's");
	}else
		t.error("mkauthinfo: no key file");
}

# login(2)'s statement of the rule
testRule(t: ref T)
{
	t.assertnil(login->cnsaalg("mldsa87"), "ML-DSA-87 is taken");
	algs := array[] of {"ed25519", "mldsa65", "slhdsa192s", "slhdsa256s", "rsa", "elgamal", "dsa", "", "MLDSA87"};
	for(i := 0; i < len algs; i++)
		t.assert(login->cnsaalg(algs[i]) != nil, "algorithm \"" + algs[i] + "\" is refused");
	t.assertnil(login->cnsahash("sha384"), "SHA-384 is taken");
	t.assertnil(login->cnsahash("sha512"), "SHA-512 is taken");
	hashes := array[] of {"sha256", "sha1", "md5", ""};
	for(i = 0; i < len hashes; i++)
		t.assert(login->cnsahash(hashes[i]) != nil, "hash \"" + hashes[i] + "\" is refused");
	t.assert(login->cnsakey(nil) != nil, "no key is refused");

	# an ML-DSA-87 key file with something else wrong
	f := dir + "/sk.rule";
	t.assertnil(cmd("createsignerkey" :: "-f" :: f :: "signer" :: nil), "an ML-DSA-87 signer");
	info := kr->readauthinfo(f);
	if(info == nil)
		t.fatal("no key file");
	t.assertnil(login->cnsakey(info), "its key file is taken");
	(p14, nil) := login->group(14);
	p15 := info.p;
	info.p = p14;
	e := login->cnsakey(info);
	t.assert(e != nil && contains(e, "2048"), "with a 2048-bit modulus it is refused: " + e);
	info.p = p15;
	pk := array of byte kr->pktostr(info.mypk);
	cert := info.cert;
	info.cert = kr->sign(info.mysk, 0, kr->sha256(pk, len pk, nil, nil), "sha256");
	e = login->cnsakey(info);
	t.assert(e != nil && contains(e, "SHA-384"), "with a certificate under SHA-256 it is refused: " + e);
	info.cert = cert;
	spk := info.spk;
	info.spk = kr->sktopk(kr->genSK("ed25519", "signer", 0));
	e = login->cnsakey(info);
	t.assert(e != nil && contains(e, "signer's key"), "with an Ed25519 signer's key it is refused: " + e);
	info.spk = spk;
	t.assertnil(login->cnsakey(info), "and put back it is taken");
}

contains(s, sub: string): int
{
	for(i := 0; i + len sub <= len s; i++)
		if(s[i:i+len sub] == sub)
			return 1;
	return 0;
}

mkdir(name: string): int
{
	fd := sys->create(name, Sys->OREAD, Sys->DMDIR|8r700);
	return fd != nil;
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
	kr = load Keyring Keyring->PATH;
	login = load Login Login->PATH;
	if(kr == nil || login == nil){
		sys->fprint(sys->fildes(2), "cannot load modules: %r\n");
		raise "fail:cannot load modules";
	}

	sys->pctl(Sys->FORKNS|Sys->FORKENV, nil);
	for(i := 0; i < 100; i++){
		dir = sys->sprint("/tmp/cnsarule.%d.%d.%d", sys->pctl(0, nil), sys->millisec(), i);
		if(mkdir(dir))
			break;
	}

	run("Createsignerkey", testCreatesignerkey);
	run("Mkauthinfo", testMkauthinfo);
	run("Rule", testRule);

	# the scratch files
	names := array[] of {"sk", "sk.ed", "sk.pq", "sk.rule", "ai"};
	for(i = 0; i < len names; i++)
		sys->remove(dir + "/" + names[i]);
	sys->remove(dir);

	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
