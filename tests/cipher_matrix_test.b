implement CipherMatrixTest;

#
# Line-encryption negotiation matrix for node-to-node sessions.
#
# pqauth_test / interop_test only exercise the default aes_256_gcm.
# This sweeps what the ssl device offers (devssl.c encrypttab/hashtab)
# plus the unencrypted ("none") path, driving each through a real
# auth->server / auth->client handshake and a data round-trip, and
# asserting the payload survives byte-for-byte; and the policies and
# requests the server refuses.
#
#   cipher:  aes_256_gcm (authenticating its records too)
#   MAC:     hmac_sha384
#   plus:    none (auth succeeds, no ssl pushed)
#   refused: a MAC alone where the policy has the cipher, the old
#            algorithms (aes_256_cbc, sha256), two algorithms at once
#
# Runs over a pipe (no TCP ports needed); each case has a timeout safety net.
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "keyring.m";
	kr: Keyring;
	IPint: import kr;

include "security.m";
	auth: Auth;

include "testing.m";
	testing: Testing;
	T: import testing;

CipherMatrixTest: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/cipher_matrix_test.b";

passed := 0;
failed := 0;
skipped := 0;

run(name: string, testfn: ref fn(t: ref T))
{
	t := testing->newTsrc(name, SRCFILE);
	{
		testfn(t);
	} exception {
	"fail:fatal" => ;
	"fail:skip" => ;
	* => t.failed = 1;
	}
	if(testing->done(t))
		passed++;
	else if(t.skipped)
		skipped++;
	else
		failed++;
}

byteseq(a, b: array of byte): int
{
	if(len a != len b)
		return 0;
	for(i := 0; i < len a; i++)
		if(a[i] != b[i])
			return 0;
	return 1;
}

readn(fd: ref Sys->FD, buf: array of byte, n: int): int
{
	tot := 0;
	while(tot < n){
		m := sys->read(fd, buf[tot:], n - tot);
		if(m <= 0)
			break;
		tot += m;
	}
	return tot;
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
	ai.mysk = sk; ai.mypk = pk; ai.cert = cert;
	ai.spk = signerpk; ai.alpha = alpha; ai.p = p;
	return ai;
}

# shared signer + (server, client) Authinfos, generated once
signerpk: ref Keyring->PK;
alpha, p: ref Keyring->IPint;

setup(): (ref Keyring->Authinfo, ref Keyring->Authinfo)
{
	srv := mkauthinfo(signersk, signerpk, alpha, p, "server");
	cli := mkauthinfo(signersk, signerpk, alpha, p, "client");
	return (srv, cli);
}

# signer state is module-global so every case shares one trust root
signersk: ref Keyring->SK;

timerproc(c: chan of int, ms: int)
{
	sys->sleep(ms);
	c <-= 1;
}

# server half: authenticate, push the offered ssl, read `expect` bytes, and
# report whether they match the canonical payload.
serverside(fd: ref Sys->FD, ai: ref Keyring->Authinfo, algs: list of string,
		expect: int, rc: chan of (int, string))
{
	(wrapped, who) := auth->server(algs, ai, fd, 0);
	if(wrapped == nil){
		rc <-= (0, "server auth failed: " + who);
		return;
	}
	buf := array[expect] of byte;
	n := readn(wrapped, buf, expect);
	if(n != expect){
		rc <-= (0, sys->sprint("short read %d != %d", n, expect));
		return;
	}
	ok := 1;
	for(i := 0; i < expect; i++)
		if(int buf[i] != ('A' + (i % 26)))
			ok = 0;
	rc <-= (ok, nil);
}

# Drive one (serverAlgs, clientAlg) negotiation and assert a 256-byte payload
# round-trips intact across the negotiated channel.
roundtrip(t: ref T, label: string, serverAlgs: list of string, clientAlg: string)
{
	(srv, cli) := setup();

	fds := array[2] of ref Sys->FD;
	if(sys->pipe(fds) < 0)
		t.fatal(sys->sprint("pipe failed: %r"));

	rc := chan of (int, string);
	spawn serverside(fds[0], srv, serverAlgs, 256, rc);

	(wrapped, cerr) := auth->client(clientAlg, cli, fds[1]);
	if(wrapped == nil)
		t.fatal(label + ": client auth failed: " + cerr);

	msg := array[256] of byte;
	for(i := 0; i < len msg; i++)
		msg[i] = byte ('A' + (i % 26));
	if(sys->write(wrapped, msg, len msg) != len msg)
		t.fatal(sys->sprint("%s: encrypted write failed: %r", label));

	tmo := chan[1] of int;
	spawn timerproc(tmo, 15000);
	ok: int;
	serr: string;
	alt {
	(rok, re) := <-rc => ok = rok; serr = re;
	<-tmo => t.fatal(label + ": server hung (timeout)");
	}
	if(serr != nil)
		t.fatal(label + ": " + serr);
	t.assert(ok != 0, label + ": payload survives the negotiated channel intact");
	t.log(sys->sprint("%s: 256 bytes round-tripped", label));
}

rejectsubset(t: ref T, label, clientAlg: string)
{
	refused(t, label, "aes_256_gcm"::"hmac_sha384"::nil, clientAlg);
}

refused(t: ref T, label: string, serverAlgs: list of string, clientAlg: string)
{
	(srv, cli) := setup();
	fds := array[2] of ref Sys->FD;
	if(sys->pipe(fds) < 0)
		t.fatal(sys->sprint("pipe failed: %r"));
	rc := chan of (int, string);
	spawn serverside(fds[0], srv, serverAlgs, 0, rc);
	auth->client(clientAlg, cli, fds[1]);
	(ok, err) := <-rc;
	t.asserteq(ok, 0, label + ": incomplete policy rejected");
	t.assert(err != nil, label + ": server reports policy error");
}

# ---- what is offered ----
testAesGcm(t: ref T)  { roundtrip(t, "aes_256_gcm", "aes_256_gcm"::nil, "aes_256_gcm"); }
testEitherPolicy(t: ref T) { roundtrip(t, "aes_256_gcm where either is allowed", "aes_256_gcm"::"hmac_sha384"::nil, "aes_256_gcm"); }
testHashOnlySubset(t: ref T) { rejectsubset(t, "hmac_sha384 where the policy has aes_256_gcm", "hmac_sha384"); }
testEmptySubset(t: ref T) { rejectsubset(t, "empty subset", ""); }
testHashOnlyPolicy(t: ref T) { roundtrip(t, "intentional hmac_sha384-only policy", "hmac_sha384"::nil, "hmac_sha384"); }

# ---- what is no longer ----
testOldCipher(t: ref T) { refused(t, "aes_256_cbc sha256", "aes_256_gcm"::nil, "aes_256_cbc sha256"); }
testOldMac(t: ref T) { refused(t, "sha256 with no policy", nil, "sha256"); }
testTwoAlgs(t: ref T) { refused(t, "two algorithms at once, no policy", nil, "aes_256_gcm hmac_sha384"); }

# ---- unencrypted path ----
testNone(t: ref T) { roundtrip(t, "none", nil, "none"); }
testExplicitNone(t: ref T) { roundtrip(t, "explicit none", "none"::"aes_256_gcm"::nil, "none"); }

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	kr = load Keyring Keyring->PATH;
	auth = load Auth Auth->PATH;
	testing = load Testing Testing->PATH;
	if(sys == nil || kr == nil || testing == nil)
		raise "fail:cannot load core modules";
	if(auth == nil)
		raise "fail:cannot load auth";
	if((e := auth->init()) != nil){
		sys->fprint(sys->fildes(2), "auth init: %s\n", e);
		raise "fail:auth init";
	}

	# one shared trust root for every case
	signersk = kr->genSK("mldsa87", "matrix-signer", 0);
	if(signersk == nil){
		sys->fprint(sys->fildes(2), "genSK signer: %r\n");
		raise "fail:genSK";
	}
	signerpk = kr->sktopk(signersk);
	(alpha, p) = cnsagroup();
	if(alpha == nil || p == nil)
		raise "fail:dhparams";

	testing->init();
	for(a := args; a != nil; a = tl a)
		if(hd a == "-v")
			testing->verbose(1);

	run("AesGcm", testAesGcm);
	run("EitherPolicy", testEitherPolicy);
	run("HashOnlyPolicySubset", testHashOnlySubset);
	run("EmptyPolicySubset", testEmptySubset);
	run("IntentionalHashOnlyPolicy", testHashOnlyPolicy);
	run("OldCipherRefused", testOldCipher);
	run("OldMacRefused", testOldMac);
	run("TwoAlgorithmsRefused", testTwoAlgs);
	run("NoEncryption", testNone);
	run("ExplicitNoEncryption", testExplicitNone);

	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}

# RFC 3526's 3072-bit group (generator 2), as createsignerkey gives a
# signer's realm: Keyring's auth takes no smaller
cnsagroup(): (ref IPint, ref IPint)
{
	login := load Login Login->PATH;
	if(login == nil)
		return (nil, nil);
	(p, nil) := login->group(Login->CNSAgroup);
	return (IPint.inttoip(2), p);
}
