implement TLSServerTest;

#
# The TLS 1.3 server (tls->server, appl/lib/crypt/tls.b) against the
# module's own client over a pipe: the handshake completes with the
# client verifying the server's CertificateVerify (its key pinned), data
# both ways past a record, each suite and group the server takes, a
# HelloRetryRequest; the server's key read from PEM, SEC1 and PKCS #8,
# checkserver refusing a key that is not the certificate's; and 3000
# ClientHellos made from a real one by changing, cutting and lengthening
# it, which the server refuses or answers without raising anything (a
# write on a pipe its client closed raised, found under tools/sanemu's
# slower emu) and without waiting for ever.
#
# tests/host/httpd_test.sh takes the server to curl and OpenSSL.
#
# And what a machine's image carries (bridge(6)): with the core alone
# bound (tests/bridgens.b), client and server are SecP384r1MLKEM1024,
# TLS 1.3 and TLS_AES_256_GCM_SHA384 with P-384 keys, a P-256 key
# serves and signs nothing, a client with no group of the core's is
# refused, and X509 checks a path by the core's schemes alone.
#
# The key here is a test key for a certificate made for this test
# (CN=localhost, 100 years), kept as hex DER, not PEM: a PEM private key
# in a package refuses the release (tools/release-scrub.sh).
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "keyring.m";
	kr: Keyring;

include "tls.m";
	tls: TLS;
	Conn, Config, ServerConfig: import tls;
	# the server's end and the client's of serve and connect: tls,
	# but in testCoreAlone one loaded where the core alone is bound
	stls, ctls: TLS;

include "testing.m";
	testing: Testing;
	T: import testing;

include "asn1.m";
include "pkcs.m";
include "x509.m";
	x509: X509;

TLSServerTest: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/tls_server_test.b";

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

CERTPEM: con
	"-----BEGIN CERTIFICATE-----\n" +
	"MIIBmzCCAUGgAwIBAgIUGHGp9gPp2Ui7RZ464BSqpIkXD74wCgYIKoZIzj0EAwIw\n" +
	"FDESMBAGA1UEAwwJbG9jYWxob3N0MCAXDTI2MTExMzE5MDgxMloYDzIxMjYxMDIw\n" +
	"MTkwODEyWjAUMRIwEAYDVQQDDAlsb2NhbGhvc3QwWTATBgcqhkjOPQIBBggqhkjO\n" +
	"PQMBBwNCAAR/LMp8S2ExHcJxi4RdkRvkYVTFwfnG5eJd+xhRn+wXBdWI/fgWeGCy\n" +
	"fhz4gMRha0JXMJ0QWA/QohkNRtdOOyDJo28wbTAdBgNVHQ4EFgQUadLLdkko98Tx\n" +
	"RQaO/ydpvHeI0mQwHwYDVR0jBBgwFoAUadLLdkko98TxRQaO/ydpvHeI0mQwDwYD\n" +
	"VR0TAQH/BAUwAwEB/zAaBgNVHREEEzARgglsb2NhbGhvc3SHBH8AAAEwCgYIKoZI\n" +
	"zj0EAwIDSAAwRQIgY1VPpMaOX0EaNEzaXA00bnBqYVapgzbE0h+ksP0jCpoCIQDH\n" +
	"pABn3TNwvhhBzdUf+X6B35uAp/SQlc94hTVCIGC8nw==\n" +
	"-----END CERTIFICATE-----\n" +
	"";

# The certificate's key: PKCS #8 (openssl req -newkey) and SEC1 (openssl ec)
KEYPKCS8: con "308187020100301306072a8648ce3d020106082a8648ce3d030107046d306b02010104204b4d2e92e9bad634c7652f359dd8e4d774016aee5ac710c02e375db85023db18a144034200047f2cca7c4b61311dc2718b845d911be46154c5c1f9c6e5e25dfb18519fec1705d588fdf8167860b27e1cf880c4616b4257309d10580fd0a2190d46d74e3b20c9";
KEYSEC1: con "307702010104204b4d2e92e9bad634c7652f359dd8e4d774016aee5ac710c02e375db85023db18a00a06082a8648ce3d030107a144034200047f2cca7c4b61311dc2718b845d911be46154c5c1f9c6e5e25dfb18519fec1705d588fdf8167860b27e1cf880c4616b4257309d10580fd0a2190d46d74e3b20c9";
# Another P-256 key (openssl ecparam -genkey), not the certificate's
OTHERKEY: con "30770201010420c9dec5918b75bb58d5a8b4164ed854dac216f24cb5f8e8bf5e0ce85ebb7c4990a00a06082a8648ce3d030107a1440342000460cb93b10d13a1a81c717a5d4cb5e777678ea84e4efd4a0e471500267ba911b25d6ebf7c790e18dc69d89356df64cadfe4cf757d116b3b87fb84065c3ecc5b47";
# SHA-256 of the certificate's SubjectPublicKeyInfo
PIN: con "9f80a5421aaa2bc1b5ec475a06b1546cf8984c67c2a38501ddc82d1b5aae5aed";

AES128:		con 16r1301;
AES256:		con 16r1302;
CHACHA:		con 16r1303;
CNSAHYB:	con 16r11ED;	# SecP384r1MLKEM1024
MLKEM768:	con 16r11EC;
X25519:		con 16r001D;
P256:		con 16r0017;

hex(s: string): array of byte
{
	b := array[len s / 2] of byte;
	for(i := 0; i < len b; i++)
		b[i] = byte ((hv(s[2*i]) << 4) | hv(s[2*i+1]));
	return b;
}

hv(c: int): int
{
	if(c >= 'a')
		return c - 'a' + 10;
	return c - '0';
}

serverconfig(t: ref T): ref ServerConfig
{
	certs := tls->pemblocks(CERTPEM, "CERTIFICATE");
	if(certs == nil)
		t.fatal("pemblocks found no certificate");
	(key, err) := tls->p256key(hex(KEYPKCS8));
	if(err != nil)
		t.fatal("p256key: " + err);
	return ref ServerConfig(certs, key, "http/1.1" :: nil, 0, nil, nil, nil, 0, nil);
}

clientconfig(): ref Config
{
	c := tls->defaultconfig();
	c.servername = "localhost";
	c.pinspki = hex(PIN);
	return c;
}

# A server on one end of a pipe; its result, and what it read
Result: adt {
	conn:	ref Conn;
	err:	string;
	exc:	string;
};

serve(fd: ref Sys->FD, cfg: ref ServerConfig, rc: chan of ref Result)
{
	r := ref Result;
	{
		(r.conn, r.err) = stls->server(fd, cfg);
	} exception e {
	"*" =>
		r.exc = e;
	}
	rc <-= r;
}

timer(ms: int, c: chan of int)
{
	sys->sleep(ms);
	c <-= 1;
}

# Client and server over a pipe: (client conn, server conn)
connect(t: ref T, scfg: ref ServerConfig, ccfg: ref Config): (ref Conn, ref Conn)
{
	p := array[2] of ref Sys->FD;
	if(sys->pipe(p) < 0)
		t.fatal(sys->sprint("pipe: %r"));
	rc := chan of ref Result;
	spawn serve(p[1], scfg, rc);
	(cc, cerr) := ctls->client(p[0], ccfg);
	tc := chan of int;
	spawn timer(10000, tc);
	r: ref Result;
	alt {
	r = <-rc =>
		;
	<-tc =>
		t.fatal("server did not finish its handshake");
	}
	if(r.exc != nil)
		t.fatal("server raised " + r.exc);
	if(cerr != nil)
		t.fatal(sys->sprint("client: %s (server: %s)", cerr, r.err));
	if(r.err != nil)
		t.fatal("server: " + r.err);
	return (cc, r.conn);
}

readn(c: ref Conn, n: int): array of byte
{
	b := array[n] of byte;
	for(i := 0; i < n; ) {
		m := c.read(b[i:], n - i);
		if(m <= 0)
			return b[0:i];
		i += m;
	}
	return b;
}

pattern(n, seed: int): array of byte
{
	b := array[n] of byte;
	for(i := 0; i < n; i++)
		b[i] = byte (i * 7 + seed + (i >> 8));
	return b;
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

testKeys(t: ref T)
{
	certs := tls->pemblocks(CERTPEM, "CERTIFICATE");
	t.asserteq(len certs, 1, "one certificate in the PEM");
	t.asserteq(len tls->pemblocks(CERTPEM, "PRIVATE KEY"), 0, "no key block in a certificate's PEM");
	(k8, e8) := tls->p256key(hex(KEYPKCS8));
	t.assertnil(e8, "PKCS #8 key parsed");
	(k1, e1) := tls->p256key(hex(KEYSEC1));
	t.assertnil(e1, "SEC1 key parsed");
	t.assert(k8 != nil && k1 != nil && same(k8, k1), "PKCS #8 and SEC1 give the same scalar");
	t.assertnil(tls->checkserver(ref ServerConfig(certs, k8, nil, 0, nil, nil, nil, 0, nil)), "the key is the certificate's");
	(ko, eo) := tls->p256key(hex(OTHERKEY));
	t.assertnil(eo, "the other key parsed");
	t.assertnotnil(tls->checkserver(ref ServerConfig(certs, ko, nil, 0, nil, nil, nil, 0, nil)), "another key refused for the certificate");
	(nil, eb) := tls->p256key(hex(KEYPKCS8)[0:40]);
	t.assertnotnil(eb, "a cut key refused");
	t.assertnotnil(tls->checkserver(ref ServerConfig(nil, k8, nil, 0, nil, nil, nil, 0, nil)), "no certificate refused");
}

# KeyUpdate between the module's own client and server, after a real
# handshake (RFC 8446 4.6.3; tests/tls_record_test.b has each message
# against keys of the test's own).  A writer changes its key when it
# has sealed 2^23 records, and the other end reads on; a reader whose
# peer's key has opened that many has its writer ask for a new one,
# and the peer's writer answers before its next data.  A client never
# sent a KeyUpdate; a server sent its answer from its reader.
testKeyUpdate(t: ref T)
{
	suites := TLS->TLS_AES_128_GCM_SHA256 :: TLS->TLS_AES_256_GCM_SHA384 :: nil;
	for(; suites != nil; suites = tl suites) {
		cfg := clientconfig();
		cfg.suites = hd suites :: nil;
		(cc, sc) := connect(t, serverconfig(t), cfg);
		done := chan of int;
		ckey := cc.st.writekey;
		skey := sc.st.writekey;
		srkey := sc.st.readkey;

		# the client's key at its limit: its next record is a KeyUpdate
		cc.st.writeseq = big (1<<23);
		sc.st.readseq = big (1<<23);
		msg := pattern(40000, 5);
		spawn writer(cc, msg, done);
		got := readn(sc, len msg);
		<-done;
		t.assert(same(got, msg), sys->sprint("suite %x: 40000 bytes across the client's KeyUpdate", hd suites));
		t.assert(!same(cc.st.writekey, ckey) && same(cc.st.writekey, sc.st.readkey) && !same(sc.st.readkey, srkey),
			"the client writes under a new key, which the server reads with");
		t.assert(cc.st.writeseq < big 8, "and its sequence numbers begin again");

		t.asserteq(sc.st.kuask, 0, "a peer that changes its key at the limit is asked for nothing");

		# a peer past the limit: the server takes its record, and its writer will ask
		ckey = cc.st.writekey;
		skey = sc.st.writekey;
		cc.st.writeseq = big (1<<23) + big 5;
		sc.st.readseq = big (1<<23) + big 5;
		spawn writer(cc, pattern(10, 4), done);
		got = readn(sc, 10);
		<-done;
		t.assert(same(got, pattern(10, 4)) && !same(cc.st.writekey, ckey), "data across the client's second KeyUpdate");
		t.asserteq(sc.st.kuask, 1, "the server has opened more than 2^23 records under one key: its writer is to ask for another");

		# the server asks the client for a new key, and the client's writer gives one
		ckey = cc.st.writekey;
		spawn writer(sc, pattern(20, 6), done);	# the server's KeyUpdate, asking, then its data
		got = readn(cc, 20);
		<-done;
		t.assert(same(got, pattern(20, 6)) && !same(sc.st.writekey, skey), "the server's KeyUpdate and its data read by the client");
		t.asserteq(cc.st.kureply, 1, "the client's reader has told its writer to answer");
		t.assert(same(cc.st.writekey, ckey), "and has not written itself");
		spawn writer(cc, pattern(30, 7), done);
		got = readn(sc, 30);
		<-done;
		t.assert(same(got, pattern(30, 7)) && !same(cc.st.writekey, ckey) && cc.st.kureply == 0, "the client's next write is under a new key, after its KeyUpdate, which the server takes");
		spawn writer(sc, pattern(30, 8), done);
		got = readn(cc, 30);
		<-done;
		t.assert(same(got, pattern(30, 8)), "and the connection goes on both ways");

		sc.close();
		b := array[10] of byte;
		t.asserteq(cc.read(b, len b), 0, "close_notify read as end of file");
		t.asserteq(cc.read(b, len b), 0, "and again at the next read");
	}
}

testHandshake(t: ref T)
{
	(cc, sc) := connect(t, serverconfig(t), clientconfig());
	t.asserteq(cc.version, TLS->TLS13, "TLS 1.3");
	t.asserteq(cc.group, CNSAHYB, "the CNSA hybrid chosen by default: two InferNode machines agree on it with no setting");
	t.assertseq(sc.servername, "localhost", "the server has the client's SNI");

	# both ways, past a record (16K) each
	msg := pattern(70000, 1);
	done := chan of int;
	spawn writer(cc, msg, done);
	got := readn(sc, len msg);
	<-done;
	t.assert(same(got, msg), "70000 bytes client to server");
	msg = pattern(50001, 3);
	spawn writer(sc, msg, done);
	got = readn(cc, len msg);
	<-done;
	t.assert(same(got, msg), "50001 bytes server to client");

	sc.close();
	b := array[10] of byte;
	t.asserteq(cc.read(b, len b), 0, "close_notify read as end of file");
}

writer(c: ref Conn, b: array of byte, done: chan of int)
{
	c.write(b, len b);
	done <-= 1;
}

testSuites(t: ref T)
{
	for(s := AES128 :: AES256 :: CHACHA :: nil; s != nil; s = tl s) {
		cfg := clientconfig();
		cfg.suites = hd s :: nil;
		cfg.minver = TLS->TLS13;
		(cc, sc) := connect(t, serverconfig(t), cfg);
		t.asserteq(cc.suite, hd s, sys->sprint("suite %04x agreed", hd s));
		m := pattern(1000, hd s);
		sc.write(m, len m);
		t.assert(same(readn(cc, len m), m), sys->sprint("data under suite %04x", hd s));
	}
}

testPreference(t: ref T)
{
	# the client puts AES-128-GCM first (defaultconfig); a server
	# preferring ChaCha20 gets it, one preferring nothing takes AES
	scfg := serverconfig(t);
	scfg.suites = CHACHA :: AES128 :: nil;
	(cc, nil) := connect(t, scfg, clientconfig());
	t.asserteq(cc.suite, CHACHA, "the server's preference taken");
	scfg.suites = AES256 :: nil;
	(cc, nil) = connect(t, scfg, clientconfig());
	t.asserteq(cc.suite, AES256, "a preference the client offers further down");
	scfg.suites = nil;
	(cc, nil) = connect(t, scfg, clientconfig());
	t.asserteq(cc.suite, AES128, "no preference: the client's first");
	cfg := clientconfig();
	cfg.suites = AES256 :: nil;
	cfg.minver = TLS->TLS13;
	scfg.suites = CHACHA :: nil;
	(cc, nil) = connect(t, scfg, cfg);
	t.asserteq(cc.suite, AES256, "a preference the client does not offer: the client's");

	f := tls->fastsuites();
	t.asserteq(len f, 3, "fastsuites names the three suites");
	s := "";
	for(; f != nil; f = tl f)
		s += sys->sprint(" %04x", hd f);
	t.log("fastest first:" + s);
	t.assert(contains(s, "1301") && contains(s, "1302") && contains(s, "1303"), "each once");
}

contains(s, t: string): int
{
	for(i := 0; i + len t <= len s; i++)
		if(s[i:i+len t] == t)
			return 1;
	return 0;
}

setenv(name, val: string)
{
	if(val == nil) {
		sys->remove("/env/" + name);
		return;
	}
	fd := sys->create("/env/" + name, Sys->OWRITE, 8r600);
	if(fd != nil)
		sys->fprint(fd, "%s", val);
}

cnsaserverconfig(t: ref T): ref ServerConfig
{
	(key, err) := tls->eckey(hex(N_SRVKEY8));
	if(err != nil)
		t.fatal("eckey: " + err);
	return ref ServerConfig(hex(N_SRV) :: nil, key, "http/1.1" :: nil, 0, nil, nil, nil, 0, nil);
}

cnsaclientconfig(): ref Config
{
	c := tls->defaultconfig();
	c.servername = "localhost";
	c.pinspki = hex(N_SRVPIN);
	return c;
}

# A P-384 server answers a default client with the CNSA hybrid; its key
# from SEC1 and PKCS #8 alike
testP384(t: ref T)
{
	(k1, e1) := tls->eckey(hex(N_SRVKEY));
	(k8, e8) := tls->eckey(hex(N_SRVKEY8));
	t.assert(e1 == nil && e8 == nil && len k1 == 48 && same(k1, k8), "a P-384 key from SEC1 and PKCS #8: " + e1 + e8);
	(nil, pe) := tls->p256key(hex(N_SRVKEY8));
	t.assertnotnil(pe, "p256key refuses a P-384 key");
	(kp, nil) := tls->eckey(hex(KEYPKCS8));
	t.asserteq(len kp, 32, "eckey takes P-256 too");
	scfg := cnsaserverconfig(t);
	t.assertnil(tls->checkserver(scfg), "checkserver takes a P-384 key and its certificate");
	bad := cnsaserverconfig(t);
	bad.certs = hex(N_P256) :: nil;
	t.assertnotnil(tls->checkserver(bad), "checkserver refuses a P-384 key with a P-256 certificate");

	(cc, sc) := connect(t, scfg, cnsaclientconfig());
	t.asserteq(cc.group, CNSAHYB, "default client and server: the CNSA hybrid");
	m := pattern(20000, 7);
	spawn writer(cc, m, chan[1] of int);
	t.assert(same(readn(sc, len m), m), "data under a P-384 certificate");
}

Bridgens: module
{
	init:	fn(nil: ref Draw->Context, argv: list of string);
};

# A TLS and an X509 loaded where the core alone is bound
core: TLS;
corex: X509;

# f, in a name space of its own with no bridge over /dis
# (tests/bridgens.b), core and corex loaded there
corealone(t: ref T, f: ref fn(t: ref T))
{
	c := chan of string;
	spawn corealone0(t, f, c);
	e := <-c;
	stls = ctls = tls;
	core = nil;
	corex = nil;
	if(e != nil)
		raise e;
}

corealone0(t: ref T, f: ref fn(t: ref T), c: chan of string)
{
	e: string;
	{
		if(sys->pctl(Sys->FORKNS, nil) < 0)
			t.fatal(sys->sprint("pctl FORKNS: %r"));
		b := load Bridgens "/dis/tests/bridgens.dis";
		if(b == nil)
			t.fatal(sys->sprint("load /dis/tests/bridgens.dis: %r"));
		b->init(nil, "bridgens" :: nil);
		core = load TLS TLS->PATH;
		if(core == nil || (ie := core->init()) != nil)
			t.fatal(sys->sprint("TLS with the core alone: %s %r", ie));
		corex = load X509 X509->PATH;
		if(corex == nil || (ie = corex->init()) != nil)
			t.fatal(sys->sprint("X509 with the core alone: %s %r", ie));
		f(t);
	} exception x {
	"*" =>
		e = x;
	}
	c <-= e;
}

# A TLS that has X25519 and no other group, beside whatever else this
# name space holds: loaded with the web bridge's x25519 alone bound
# over the groups' directory, which is then as it was
x25519alone(t: ref T): TLS
{
	dir := sys->sprint("/tmp/tlssrvgroup.%d", sys->pctl(0, nil));
	gdir := "/dis/lib/crypt/group";
	if(sys->create(dir, Sys->OREAD, Sys->DMDIR | 8r755) == nil)
		t.fatal(sys->sprint("mkdir %s: %r", dir));
	src := sys->open("/bridge/web" + gdir + "/x25519.dis", Sys->OREAD);
	dst := sys->create(dir + "/x25519.dis", Sys->OWRITE, 8r644);
	m: TLS;
	if(src != nil && dst != nil) {
		buf := array[8192] of byte;
		while((n := sys->read(src, buf, len buf)) > 0)
			sys->write(dst, buf, n);
		dst = nil;
		if(sys->bind(dir, gdir, Sys->MREPL) >= 0) {
			m = load TLS TLS->PATH;
			if(m != nil && m->init() != nil)
				m = nil;
			sys->unmount(dir, gdir);
		}
	}
	sys->remove(dir + "/x25519.dis");
	sys->remove(dir);
	if(m == nil)
		t.fatal(sys->sprint("no TLS with X25519 alone: %r"));
	return m;
}

# What client and server say when they do not agree
refused(scfg: ref ServerConfig, ccfg: ref Config): (string, string)
{
	p := array[2] of ref Sys->FD;
	sys->pipe(p);
	rc := chan of ref Result;
	spawn serve(p[1], scfg, rc);
	p[1] = nil;
	(nil, cerr) := ctls->client(p[0], ccfg);
	p[0] = nil;
	r := <-rc;
	if(r.exc != nil)
		return (cerr, "exception " + r.exc);
	return (cerr, r.err);
}

# The core alone, as a machine whose image carries no bridge has it
# (and /env/cnsamode is no part of it: it says 0 throughout)
testCoreAlone(t: ref T)
{
	setenv("cnsamode", "0");
	{
		corealone(t, corealonetls);
	} exception e {
	"*" =>
		setenv("cnsamode", nil);
		raise e;
	}
	setenv("cnsamode", nil);
}

corealonetls(t: ref T)
{
	# a P-256 server does not start: refused before anything is read
	p := array[2] of ref Sys->FD;
	sys->pipe(p);
	(nil, err) := core->server(p[1], serverconfig(t));
	t.assert(contains(err, "no signature scheme signs with the server's key"), "a P-256 server does not start: " + err);
	t.assert(contains(core->checkserver(serverconfig(t)), "no signature scheme signs with"), "and checkserver says so");

	# both ends the core's: the hybrid, TLS 1.3, AES-256
	stls = ctls = core;
	(cc, sc) := connect(t, cnsaserverconfig(t), cnsaclientconfig());
	t.asserteq(cc.group, CNSAHYB, "SecP384r1MLKEM1024");
	t.asserteq(cc.version, TLS->TLS13, "TLS 1.3");
	t.asserteq(cc.suite, AES256, "TLS_AES_256_GCM_SHA384");
	t.asserteq(sc.suite, AES256, "the server's the same");
	m := pattern(30000, 9);
	spawn writer(sc, m, chan[1] of int);
	t.assert(same(readn(cc, len m), m), "data between two ends with the core alone");

	# the server's suite preference names what is not there
	scfg := cnsaserverconfig(t);
	scfg.suites = AES128 :: CHACHA :: nil;
	(cc, nil) = connect(t, scfg, cnsaclientconfig());
	t.asserteq(cc.suite, AES256, "AES-256 whatever the server's preference");

	# client certificates: a P-384 one from the CA, and the
	# CertificateRequest asking for the core's schemes alone
	scfg = cnsaserverconfig(t);
	scfg.clientroots = hex(N_CA) :: nil;
	ccfg := cnsaclientconfig();
	ccfg.clientcert = hex(N_CLI);
	(ccfg.clientkey, nil) = tls->eckey(hex(N_CLIKEY));
	(nil, sc) = connect(t, scfg, ccfg);
	t.assert(sc.peercerts != nil, "a P-384 client certificate taken");
	t.assertseq(tls->certcn(hd sc.peercerts), "cnsa-client", "its name");
	# a P-256 one: the client has no scheme that signs with its key
	ccfg.clientcert = hex(C_GOOD);
	(ccfg.clientkey, nil) = tls->p256key(hex(K_GOOD));
	(cerr, serr) := refused(scfg, ccfg);
	t.assert(contains(cerr, "no signature scheme signs with the client's key"), "a P-256 client key not signed with: " + cerr);
	t.assertnotnil(serr, "and the server has no client: " + serr);

	# a client with the core alone to a server that has everything and
	# a P-256 key: the client takes no P-256 signature, and the server
	# has nothing to sign with
	ctls = core;
	stls = tls;
	(cerr, serr) = refused(serverconfig(t), clientconfig());
	t.assert(contains(serr, "client does not take signature scheme 0x0403"), "a P-256 server has no scheme the core's client takes: " + serr);
	t.assertnotnil(cerr, "and the client has no server: " + cerr);

	# a client that has everything, to a server with the core alone:
	# the CNSA hybrid, with no setting at either end
	ctls = tls;
	stls = core;
	(cc, nil) = connect(t, cnsaserverconfig(t), cnsaclientconfig());
	t.asserteq(cc.group, CNSAHYB, "a default client to the core's server: SecP384r1MLKEM1024");
	t.asserteq(cc.suite, AES256, "and TLS_AES_256_GCM_SHA384");

	# a client whose one group is X25519: none in common
	ctls = x25519alone(t);
	(cerr, serr) = refused(cnsaserverconfig(t), cnsaclientconfig());
	t.assert(contains(serr, "no key exchange group in common"), "a client with X25519 alone refused by the core's server: " + serr);
	t.assertnotnil(cerr, "and the client has no server: " + cerr);
	stls = ctls = tls;
}

# X.509 paths where the core's signature schemes alone are bound: a
# signature over SHA-256, or by P-256, has no scheme to be checked by.
# (A leaf's own key signs nothing on its path: a P-256 leaf under a
# P-384 CA is a good path, and it is TLS that has no scheme for its
# CertificateVerify, above.)
testCoreChains(t: ref T)
{
	corealone(t, corealonechains);
}

corealonechains(t: ref T)
{
	now := 1800000000;
	srv := X509->Usage_ServerAuth;
	(ok, err) := corex->verify_certchain_roots(hex(N_SRV) :: nil, hex(N_CA) :: nil, nil, now, srv);
	t.assert(ok, "P-384 over SHA-384 to a P-384 root: " + err);
	(ok, err) = x509->verify_certchain_roots(hex(N_SRV256) :: nil, hex(N_CA) :: nil, nil, now, srv);
	t.assert(ok, "the same over SHA-256 with every scheme bound: " + err);
	(ok, err) = corex->verify_certchain_roots(hex(N_SRV256) :: nil, hex(N_CA) :: nil, nil, now, srv);
	t.assert(!ok && contains(err, "no signature scheme is available for 1.2.840.10045.4.3.2"), "over SHA-256 refused with the core alone: " + err);
	(ok, err) = corex->verify_certchain_roots(hex(N_P256) :: nil, hex(N_CA) :: nil, nil, now, srv);
	t.assert(ok, "a P-256 leaf a P-384 CA signed over SHA-384 is a path: " + err);
	(ok, err) = corex->verify_certchain_roots(hex(C_GOOD) :: nil, hex(C_CA) :: nil, nil, now, X509->Usage_ClientAuth);
	t.assert(!ok && contains(err, "no signature scheme is available"), "a P-256 chain over SHA-256 refused with the core alone: " + err);
	(ok, err) = corex->verify_certchain_roots(hex(N_CLI) :: nil, hex(N_CA) :: nil, nil, now, X509->Usage_ClientAuth);
	t.assert(ok, "a P-384 client chain taken: " + err);
}

# A ClientHello as the client sends it
capture(t: ref T): array of byte
{
	p := array[2] of ref Sys->FD;
	sys->pipe(p);
	pidc := chan of int;
	spawn hello(p[0], pidc);
	pid := <-pidc;
	hdr := array[5] of byte;
	if(sys->readn(p[1], hdr, 5) != 5)
		t.fatal("no record");
	n := (int hdr[3] << 8) | int hdr[4];
	rec := array[5 + n] of byte;
	rec[0:] = hdr;
	if(sys->readn(p[1], rec[5:], n) != n)
		t.fatal("short record");
	kill(pid);
	return rec;
}

hello(fd: ref Sys->FD, pidc: chan of int)
{
	pidc <-= sys->pctl(0, nil);
	tls->client(fd, clientconfig());
}

kill(pid: int)
{
	fd := sys->open("#p/" + string pid + "/ctl", Sys->OWRITE);
	if(fd != nil)
		sys->fprint(fd, "kill");
}

seed := 1;
rand(n: int): int
{
	seed = seed * 1103515245 + 12345;
	return ((seed >> 8) & 16r7FFFFF) % n;
}

testMutatedHellos(t: ref T)
{
	ch := capture(t);
	t.log(sys->sprint("ClientHello record of %d bytes", len ch));
	cfg := serverconfig(t);
	ok := 0;
	refused := 0;
	for(i := 0; i < 3000; i++) {
		m := array[len ch] of byte;
		m[0:] = ch;
		case i % 4 {
		0 or 1 =>
			# a few bytes changed, past the record header mostly
			for(k := 1 + rand(4); k > 0; k--)
				m[rand(len m)] = byte rand(256);
		2 =>
			m = m[0:rand(len m)];
		3 =>
			# a length made larger or smaller
			o := 5 + rand(len m - 6);
			m[o] = byte (int m[o] + 1 - 2 * rand(2));
		}
		p := array[2] of ref Sys->FD;
		sys->pipe(p);
		rc := chan of ref Result;
		spawn serve(p[1], cfg, rc);
		sys->write(p[0], m, len m);
		# the server must give up once the client has gone
		spawn drain(p[0]);
		p[0] = nil;
		tc := chan of int;
		spawn timer(5000, tc);
		r: ref Result;
		alt {
		r = <-rc =>
			;
		<-tc =>
			t.fatal(sys->sprint("mutation %d: the server waited for ever", i));
		}
		if(r.exc != nil)
			t.fatal(sys->sprint("mutation %d: the server raised %s", i, r.exc));
		if(r.err != nil)
			refused++;
		else
			ok++;
	}
	t.log(sys->sprint("%d refused, %d not (waiting for a client gone)", refused, ok));
	t.assert(refused > 2000, "most mutations refused");
}

# Read what the server sends until it is done, then close: the server's
# reads then see end of file
drain(fd: ref Sys->FD)
{
	sys->sleep(20);
	fd = nil;
}

# Client certificates (made by openssl for this test, 100 years, all
# P-256): a CA, an intermediate it issued, and another CA; leaves for
# client authentication from the CA (alice-laptop), from the
# intermediate (bob-phone), from the other CA (alice-laptop again), one
# the CA revoked (mallory, in CRL_CA), and one the CA issued for
# server authentication only (extended key usage serverAuth)
C_CA: con "308201993082013fa0030201020214196a2d61f36e65cc8eff505ce9617478dcefd7b5300a06082a8648ce3d04030230193117301506035504030c0e5465737420436c69656e742043413020170d3236313131343132313830385a180f32313236313032313132313830385a30193117301506035504030c0e5465737420436c69656e742043413059301306072a8648ce3d020106082a8648ce3d03010703420004aa880a5ff981acb64602b3a0eea84400f3f58ac0331e332eeea5ed75cb9b4a8a9e9bd902c0d1d492a213f7151255eecf90c30c84ebe2e596494214550b3f0bd6a3633061301d0603551d0e041604146125065e840393ea604ea639682ba297f960e352301f0603551d230418301680146125065e840393ea604ea639682ba297f960e352300f0603551d130101ff040530030101ff300e0603551d0f0101ff040403020106300a06082a8648ce3d040302034800304502210097c70c69ddf3ed803c7f23e647129f662b35e4028f05ede14be8c88a9d5b07dc02207c5949d3da81027dc18937a631ab4e03dbfb389a91784a72ad9c85df66bd0165";
C_OTHER: con "3082018d30820133a003020102021408cd17f8f955d5591b2c1a1a3f60d6b854990689300a06082a8648ce3d04030230133111300f06035504030c084f746865722043413020170d3236313131343132313830385a180f32313236313032313132313830385a30133111300f06035504030c084f746865722043413059301306072a8648ce3d020106082a8648ce3d03010703420004b16f72a728a21ca51add28f05396c92425e48b0497eb77473e2bd9fa96d892a8f5bd33935738da08032f61bd4cc1e95360ea88254e5c25e2054865444f57b656a3633061301d0603551d0e04160414e79176ad6228a2cb50ac55622102ddb5cf4033aa301f0603551d23041830168014e79176ad6228a2cb50ac55622102ddb5cf4033aa300f0603551d130101ff040530030101ff300e0603551d0f0101ff040403020106300a06082a8648ce3d0403020348003045022049a4f3e8a06d70f45a47930cee835aa4cd50a6611074412a76d6ef44f3e979410221008c0145d822b3f8a55bb2206d301e4876a5e737fbda12ce2d6ae78a556f02374e";
C_INT: con "3082019d30820142a003020102021418af9f5c7d4db39bd0727e74465834f543b09292300a06082a8648ce3d04030230193117301506035504030c0e5465737420436c69656e742043413020170d3236313131343132313830385a180f32313236313032313132313830385a301c311a301806035504030c115465737420496e7465726d6564696174653059301306072a8648ce3d020106082a8648ce3d03010703420004e7ee18ab84252d3f5f9db7cf54052236513495787e890455f6b9124923ef547184f3a717959d055448b1793847c2bcabf5951fd1617aeeeb5a0980cdf98b7c9ea3633061300f0603551d130101ff040530030101ff300e0603551d0f0101ff040403020106301d0603551d0e04160414c8754ffedc8b2197ea7a0f788fdbbf201c6b97a2301f0603551d230418301680146125065e840393ea604ea639682ba297f960e352300a06082a8648ce3d0403020349003046022100d24f6c8338f5fdda36f468d03c0f09e7b0d494006ef5a1a1a7a8af2530d42a52022100e347b6f097256c56112c2ede8b6d812bada07a76df9f9c803e3d7482f09a685d";
C_GOOD: con "308201a53082014ca003020102021418af9f5c7d4db39bd0727e74465834f543b09293300a06082a8648ce3d04030230193117301506035504030c0e5465737420436c69656e742043413020170d3236313131343132313830385a180f32313236313032313132313830385a30173115301306035504030c0c616c6963652d6c6170746f703059301306072a8648ce3d020106082a8648ce3d0301070342000446c8aa13fd7d8e28026e0dbba21adad1d73eccc82d10fcc073920200ec981752c7ef0796f128c04d22085139f071e71bfdcb7cb27481393942015ae50e6e323da372307030090603551d1304023000300e0603551d0f0101ff04040302078030130603551d25040c300a06082b06010505070302301d0603551d0e0416041401c409fc60b89d4e3eccd3f34da452c3f057e1ae301f0603551d230418301680146125065e840393ea604ea639682ba297f960e352300a06082a8648ce3d040302034700304402202a40b50bc594180ca1417668682426f2403d5d3e06aa834c8b1cef9c97697a3a02203d2dd30c043df7b7624711f0062ebc594beda207993b8c5f6a5b37f419fc40eb";
C_SRVONLY: con "308201a230820148a003020102021418af9f5c7d4db39bd0727e74465834f543b09294300a06082a8648ce3d04030230193117301506035504030c0e5465737420436c69656e742043413020170d3236313131343132313830385a180f32313236313032313132313830385a30133111300f06035504030c08612d7365727665723059301306072a8648ce3d020106082a8648ce3d030107034200045d19ec2de7e6bcd4a9f25caedb323b567443fcf24313027ca894bbe3f76f62a6f7b7e0ed98539954638a70a52ff27d0fe2d14dec8da5116a9fa450f4daa43b8ba372307030090603551d1304023000300e0603551d0f0101ff04040302078030130603551d25040c300a06082b06010505070301301d0603551d0e04160414bd5977e8d18ce12917e27c0baa2dc7f4ff325906301f0603551d230418301680146125065e840393ea604ea639682ba297f960e352300a06082a8648ce3d0403020348003045022100e41b6208248c4125a468b6e2b6f912686d7c4d72546ec679168c3ac5c6ec0633022048f0b492d2acb0ecb07cea68624a82172f9b392027678781816698fefbeed313";
C_VIAINT: con "308201a63082014ca00302010202142d7ffd1c76bf2e662dfaed8c82690c59d3c3d2f3300a06082a8648ce3d040302301c311a301806035504030c115465737420496e7465726d6564696174653020170d3236313131343132313830385a180f32313236313032313132313830385a30143112301006035504030c09626f622d70686f6e653059301306072a8648ce3d020106082a8648ce3d03010703420004113706c92660c8f2993e72de96bd7d604a6456e356aa9752428e9de337a2995d355cb0b7bfc6fcda71a002e3186ccb183d769d720337b11c91b1610d64ac90c2a372307030090603551d1304023000300e0603551d0f0101ff04040302078030130603551d25040c300a06082b06010505070302301d0603551d0e04160414852536cdff70c14a9960c334907e09d51a0b7d2c301f0603551d23041830168014c8754ffedc8b2197ea7a0f788fdbbf201c6b97a2300a06082a8648ce3d0403020348003045022100b4199bc468be79a17fe02335a2dd38dfebd583a9381f5fab77ae8b8141f4b6220220162fadcb4257a10c63d20947fc5c7dd80d53fe29f7695b1ec26511cbdc16bb3a";
C_REVOKED: con "308201a130820147a003020102021418af9f5c7d4db39bd0727e74465834f543b09295300a06082a8648ce3d04030230193117301506035504030c0e5465737420436c69656e742043413020170d3236313131343132313830395a180f32313236313032313132313830395a30123110300e06035504030c076d616c6c6f72793059301306072a8648ce3d020106082a8648ce3d03010703420004fff161eb363f613c1f080b96e923ba2e764887bf93e28bf9a1482e2ba2a87834ee572bcdcb290d6f2311f61010844d378447136bfefd3e62d59636356b608800a372307030090603551d1304023000300e0603551d0f0101ff04040302078030130603551d25040c300a06082b06010505070302301d0603551d0e0416041403dd64eff268a2239834bc21ae0d83d50623bcb4301f0603551d230418301680146125065e840393ea604ea639682ba297f960e352300a06082a8648ce3d040302034800304502206b3ddb67d5ccf23c42e9394af0f4945a1c7936ca48f2db4d87fb19d63427d002022100a9046d89a86a2f438afded6c1912f17c12ece819b656069c99095604b207279d";
C_OTHERGOOD: con "308201a030820146a00302010202140f3c69e50c97a2adcde187e2b16b773a2ec70c00300a06082a8648ce3d04030230133111300f06035504030c084f746865722043413020170d3236313131343132313830395a180f32313236313032313132313830395a30173115301306035504030c0c616c6963652d6c6170746f703059301306072a8648ce3d020106082a8648ce3d0301070342000446c8aa13fd7d8e28026e0dbba21adad1d73eccc82d10fcc073920200ec981752c7ef0796f128c04d22085139f071e71bfdcb7cb27481393942015ae50e6e323da372307030090603551d1304023000300e0603551d0f0101ff04040302078030130603551d25040c300a06082b06010505070302301d0603551d0e0416041401c409fc60b89d4e3eccd3f34da452c3f057e1ae301f0603551d23041830168014e79176ad6228a2cb50ac55622102ddb5cf4033aa300a06082a8648ce3d0403020348003045022100bdef6da02656502a9435d1d4f7f4ff99818309b576df37befb8611e6937bf62b02200975cd8882f343440d6288bead77b1f426e1377e3436e19eca4144823306219d";
K_GOOD: con "30770201010420fae7029beb493e7b0ced5ac741ead0941cdd5abdd94ab91b33d725eabff8fba3a00a06082a8648ce3d030107a1440342000446c8aa13fd7d8e28026e0dbba21adad1d73eccc82d10fcc073920200ec981752c7ef0796f128c04d22085139f071e71bfdcb7cb27481393942015ae50e6e323d";
K_SRVONLY: con "307702010104205e667e63570eb3b5bb9f135d28af559d9c2213719e4509da6126e1cbb39b8a81a00a06082a8648ce3d030107a144034200045d19ec2de7e6bcd4a9f25caedb323b567443fcf24313027ca894bbe3f76f62a6f7b7e0ed98539954638a70a52ff27d0fe2d14dec8da5116a9fa450f4daa43b8b";
K_REVOKED: con "30770201010420c4b988ff4e7247936a583e4b2b8502d192219721a2324ec5451bd76cd38d8edca00a06082a8648ce3d030107a14403420004fff161eb363f613c1f080b96e923ba2e764887bf93e28bf9a1482e2ba2a87834ee572bcdcb290d6f2311f61010844d378447136bfefd3e62d59636356b608800";
CRL_CA: con "3081de308184020101300a06082a8648ce3d04030230193117301506035504030c0e5465737420436c69656e74204341170d3236313131343132313830395a180f32313236313032313132313830395a30273025021418af9f5c7d4db39bd0727e74465834f543b09295170d3236313131343132313830395aa00f300d300b0603551d14040402021000300a06082a8648ce3d0403020349003046022100ad21730c73f23433549deb3e9932f9736c04c9a803cfe751f8afd47d31a0d0e9022100a0c950738ae8394bc83e53acff3126f851ad2c50af88f2970a056372682cedcf";
CRL_OTHER: con "3081d6307e020101300a06082a8648ce3d04030230133111300f06035504030c084f74686572204341170d3236313131343132313830395a180f32313236313032313132313830395a30273025021418af9f5c7d4db39bd0727e74465834f543b09295170d3236313131343132313830395aa00f300d300b0603551d14040402021001300a06082a8648ce3d04030203480030450220208ad70ff9103a45c78f1f8263845bb43352b3722971ba6ba6a8f53c47eb4ff702210090a875709936706e94bdba25a82797580010fb514b5ae7c4ec4fbf0bb771d2dd";

# The core's fixtures, made with OpenSSL 3.0 for this test (100 years):
# a P-384 CA over SHA-384, its P-384 server (CN and SAN localhost,
# serverAuth) and client (CN cnsa-client, clientAuth) certificates over
# SHA-384; the server's certificate again over SHA-256, and a P-256 one
# over SHA-384, neither CNSA's.  Keys as hex DER, not PEM, as above.
N_CA: con "308201d230820158a0030201020214285808a597da728cc8a4ce557c1e6e7c65ee2910300a06082a8648ce3d04030330173115301306035504030c0c434e534120546573742043413020170d3236313133303031333632375a180f32313236313130363031333632375a30173115301306035504030c0c434e534120546573742043413076301006072a8648ce3d020106052b810400220362000453566f11c3dea49486027fef72dfbef9959ad5307c1e56f10f77c861602c6ad9ac52903c83f4daeb986a44d6f40783afc71c59e5501ee0002b080003b621bba895a479298a1b18386c981eb5a1d0a8bef310fe036abbaee8eccaaf4469b2c4dda3633061301f0603551d230418301680145ae92f6ce836c5f7567368774023fc2362fcf8a1300f0603551d130101ff040530030101ff300e0603551d0f0101ff040403020106301d0603551d0e041604145ae92f6ce836c5f7567368774023fc2362fcf8a1300a06082a8648ce3d040303036800306502306a8d157f88e0f14f9d5751fcd269e89e8645454fa8bb250542f04141a76ebac6804a53843d732ee9b1679f27b5bc274d023100b006917313a9ada08ec13bd1813aa364f1730a793942f87543194894791f0f1deb11413122d0258074b77ecc971b532f";
N_SRV: con "308201ea30820170a003020102020819d72e81658b2d1b300a06082a8648ce3d04030330173115301306035504030c0c434e534120546573742043413020170d3236313133303031333632385a180f32313236313130363031333632385a30143112301006035504030c096c6f63616c686f73743076301006072a8648ce3d020106052b8104002203620004383b45cf6613612e502f4d51f9e0d91f5f494ceeaec86ec933c1308093ecb58d87db646f5b5c9901c494ebfbf9bb5b5ac638d7dfc01eadc32707c827b247a9a5ef52e9b0012b6ce12ee17f0f8554e8c93df03a623c77ded3df08069d2b70829ca3818930818630090603551d1304023000300e0603551d0f0101ff04040302078030130603551d25040c300a06082b0601050507030130140603551d11040d300b82096c6f63616c686f7374301d0603551d0e041604148af2efb6a8c3e968929bae32f0e24e9df41fc0be301f0603551d230418301680145ae92f6ce836c5f7567368774023fc2362fcf8a1300a06082a8648ce3d0403030368003065023100ac0dad574e993686c0fa42d8a6ee217707c7d5f14fd74cce912e2c382c097da762f657ce8169237f75414a3a96b453470230489c214addddc1297274164ccee807e62bc59fe35b8722c9d995137815583eefbad66bd8e08e5987ea0cb15c25eca223";
N_SRVKEY: con "3081a40201010430c184eb6eb2b59d4d05aaf3a0501ce64d6d8234fee8a19585e62dcd488afaef5c3922444cd4a80621f6c850ad18e0d722a00706052b81040022a16403620004383b45cf6613612e502f4d51f9e0d91f5f494ceeaec86ec933c1308093ecb58d87db646f5b5c9901c494ebfbf9bb5b5ac638d7dfc01eadc32707c827b247a9a5ef52e9b0012b6ce12ee17f0f8554e8c93df03a623c77ded3df08069d2b70829c";
N_SRVKEY8: con "3081b6020100301006072a8648ce3d020106052b8104002204819e30819b0201010430c184eb6eb2b59d4d05aaf3a0501ce64d6d8234fee8a19585e62dcd488afaef5c3922444cd4a80621f6c850ad18e0d722a16403620004383b45cf6613612e502f4d51f9e0d91f5f494ceeaec86ec933c1308093ecb58d87db646f5b5c9901c494ebfbf9bb5b5ac638d7dfc01eadc32707c827b247a9a5ef52e9b0012b6ce12ee17f0f8554e8c93df03a623c77ded3df08069d2b70829c";
N_SRVPIN: con "8145bdd41d24159699d2b30844d83d4f4ffb8d67bdfa99b1204137d4024e8f7f";
N_CLI: con "308201d53082015ba00302010202090084e8a016a6724f49300a06082a8648ce3d04030330173115301306035504030c0c434e534120546573742043413020170d3236313133303031333632385a180f32313236313130363031333632385a30163114301206035504030c0b636e73612d636c69656e743076301006072a8648ce3d020106052b8104002203620004fca911022e90a22ba55d1f97f572e5ebd42831cf3e0132201ca792be0e45623df94e27f7b859629c02e6d892d47a8961692bed8c60f9cb8da140c6d7fa49ea3a14c7972fae76fa4a5076acc35d089236838c670fd1d7cb0a6bf445e87ec5e05ca372307030090603551d1304023000300e0603551d0f0101ff04040302078030130603551d25040c300a06082b06010505070302301d0603551d0e04160414ec82174defb823c221be2016fa54b3bf972c6702301f0603551d230418301680145ae92f6ce836c5f7567368774023fc2362fcf8a1300a06082a8648ce3d0403030368003065023100afbea1c0e41e5236f067414c2e5ece735830a7dbe952bb06a06831b45e8a9120777d4dd7c514a0f4507b8564fc1d3b78023069ce72641561f61fb288b12998143e6c6d7443a13117ab1a19ffa416f3b74c5053f67564d72d950be953f9552ae7748e";
N_CLIKEY: con "3081a40201010430413d62fee1b603eef02e67ce515dc5fe85f93fccfcfba1c2980bace3f24be951a8f05990b77dde719e1c626347a5369aa00706052b81040022a16403620004fca911022e90a22ba55d1f97f572e5ebd42831cf3e0132201ca792be0e45623df94e27f7b859629c02e6d892d47a8961692bed8c60f9cb8da140c6d7fa49ea3a14c7972fae76fa4a5076acc35d089236838c670fd1d7cb0a6bf445e87ec5e05c";
N_SRV256: con "308201eb30820171a00302010202090083b675db021aa7ee300a06082a8648ce3d04030230173115301306035504030c0c434e534120546573742043413020170d3236313133303031333632385a180f32313236313130363031333632385a30143112301006035504030c096c6f63616c686f73743076301006072a8648ce3d020106052b8104002203620004383b45cf6613612e502f4d51f9e0d91f5f494ceeaec86ec933c1308093ecb58d87db646f5b5c9901c494ebfbf9bb5b5ac638d7dfc01eadc32707c827b247a9a5ef52e9b0012b6ce12ee17f0f8554e8c93df03a623c77ded3df08069d2b70829ca3818930818630090603551d1304023000300e0603551d0f0101ff04040302078030130603551d25040c300a06082b0601050507030130140603551d11040d300b82096c6f63616c686f7374301d0603551d0e041604148af2efb6a8c3e968929bae32f0e24e9df41fc0be301f0603551d230418301680145ae92f6ce836c5f7567368774023fc2362fcf8a1300a06082a8648ce3d040302036800306502303247e5ea426333051285d5a95cba4704ce008ac2e4454a155a97f1185d23a009d760dd9be9a39f555f237cb21f532433023100989c7c28e6040fb6c6911793e868a7bdc902d07befe216fbacbda6421b5f89c77db8b83871ad9fc1152f975f7cb4cbb1";
N_P256: con "308201cd30820154a003020102020900b2d04df7d4d56bb1300a06082a8648ce3d04030330173115301306035504030c0c434e534120546573742043413020170d3236313133303031333632385a180f32313236313130363031333632385a30143112301006035504030c096c6f63616c686f73743059301306072a8648ce3d020106082a8648ce3d03010703420004665c014bc79b6d8a8acecc4b87b0fd0c46a7f8f0f1374af0a4f24615bb7fab892cbab1eed8ac2192ee5710efb28fea157cbc52f2f83c727e0a8f9317fefb167aa3818930818630090603551d1304023000300e0603551d0f0101ff04040302078030130603551d25040c300a06082b0601050507030130140603551d11040d300b82096c6f63616c686f7374301d0603551d0e0416041435281adcb2d6c16bf067345dacfd1c5502a3d98a301f0603551d230418301680145ae92f6ce836c5f7567368774023fc2362fcf8a1300a06082a8648ce3d040303036700306402300acecf8eaa9dac43ffadf965101e8b7439e4c2328f65a489d8ae246b1ed920697bd3b2b038fe27dab90b954f9d6e7f6402307fd3f8b0868e1c612e09743f91b6adae54923ff1c10506b9c3267afe731396e9f0650933c42993afb7dae0faf989e304";

clientcfg(cert, key: string): ref Config
{
	c := clientconfig();
	c.suites = AES128 :: nil;
	c.minver = TLS->TLS13;
	if(cert != nil) {
		c.clientcert = hex(cert);
		(k, err) := tls->p256key(hex(key));
		if(err != nil)
			raise "fail:key: " + err;
		c.clientkey = k;
	}
	return c;
}

# A handshake that should be refused: (server's error, client's error)
refusedhs(scfg: ref ServerConfig, ccfg: ref Config): (string, string)
{
	p := array[2] of ref Sys->FD;
	sys->pipe(p);
	rc := chan of ref Result;
	spawn serve(p[1], scfg, rc);
	(cc, cerr) := tls->client(p[0], ccfg);
	r := <-rc;
	# a TLS 1.3 client finishes its side of the handshake before the
	# server judges its certificate: it hears the alert on its first read
	if(cerr == nil && cc != nil) {
		b := array[16] of byte;
		if(cc.read(b, len b) > 0)
			cerr = nil;
		else
			cerr = "refused on its first read";
	}
	p[0] = nil;
	if(r.exc != nil)
		return ("raised " + r.exc, cerr);
	return (r.err, cerr);
}

testClientCerts(t: ref T)
{
	roots := hex(C_CA) :: nil;
	scfg := serverconfig(t);
	scfg.clientroots = roots;

	(nil, sc) := connect(t, scfg, clientcfg(C_GOOD, K_GOOD));
	t.assert(sc.peercerts != nil && same(hd sc.peercerts, hex(C_GOOD)), "the client's certificate, verified, on the server's Conn");
	t.assertseq(tls->certcn(hd sc.peercerts), "alice-laptop", "its common name");
	fp := tls->certfingerprint(hd sc.peercerts);
	t.assert(len fp == 7 + 64 && fp[0:7] == "sha256:", "its fingerprint: " + fp);

	(nil, sc) = connect(t, scfg, clientcfg(nil, nil));
	t.assert(sc.peercerts == nil, "asked, not required: a client with none goes on without");

	scfg.clientneed = 1;
	(serr, cerr) := refusedhs(scfg, clientcfg(nil, nil));
	t.assert(contains(serr, "no certificate"), "required: a client with none refused: " + serr);
	t.assertnotnil(cerr, "and the client told");
	scfg.clientneed = 0;

	(serr, nil) = refusedhs(scfg, clientcfg(C_SRVONLY, K_SRVONLY));
	t.assert(contains(serr, "client authentication"), "a certificate for server authentication refused: " + serr);
	(serr, nil) = refusedhs(scfg, clientcfg(C_OTHERGOOD, K_GOOD));
	t.assert(contains(serr, "refused"), "a certificate from another CA refused: " + serr);
	(serr, nil) = refusedhs(scfg, clientcfg(C_GOOD, K_SRVONLY));
	t.assert(contains(serr, "does not verify"), "a certificate with another's key refused (CertificateVerify): " + serr);

	# revocation: the CA's CRL names mallory
	(nil, sc) = connect(t, scfg, clientcfg(C_REVOKED, K_REVOKED));
	t.assert(sc.peercerts != nil, "no CRL given: mallory taken");
	scfg.clientcrls = hex(CRL_CA) :: nil;
	(serr, nil) = refusedhs(scfg, clientcfg(C_REVOKED, K_REVOKED));
	t.assert(contains(serr, "revoked"), "the CA's CRL given: mallory refused: " + serr);
	(nil, sc) = connect(t, scfg, clientcfg(C_GOOD, K_GOOD));
	t.assert(sc.peercerts != nil, "and alice still taken");
	# a CRL is its own CA's business (RFC 5280 6.3.3): another CA's
	# says nothing of this CA's clients (it refused them all), and one
	# in this CA's name that the CA did not sign refuses them all
	scfg.clientcrls = hex(CRL_OTHER) :: nil;
	(nil, sc) = connect(t, scfg, clientcfg(C_GOOD, K_GOOD));
	t.assert(sc.peercerts != nil, "another CA's CRL given: alice taken");
	forged := hex(CRL_CA);
	forged[len forged - 5] ^= byte 1;	# in its signature
	scfg.clientcrls = forged :: nil;
	(serr, nil) = refusedhs(scfg, clientcfg(C_GOOD, K_GOOD));
	t.assert(contains(serr, "CRL not signed"), "a CRL in the CA's name that it did not sign: every client of the CA refused: " + serr);
	scfg.clientcrls = nil;

	# the clock: 2200 is past every certificate's end, 1970 before its start
	for(l := "7258118400000000" :: "1000000" :: nil; l != nil; l = tl l) {
		f := "/tmp/tls_server_clock." + string sys->pctl(0, nil);
		fd := sys->create(f, Sys->ORDWR, 8r600);
		if(fd == nil)
			t.fatal(sys->sprint("create %s: %r", f));	# else the handshake has no clock to refuse by
		sys->fprint(fd, "%s", hd l);
		scfg.clock = fd;
		(serr, nil) = refusedhs(scfg, clientcfg(C_GOOD, K_GOOD));
		t.assert(contains(serr, "expired or not yet valid"), "the clock at " + hd l + " us: refused: " + serr);
		sys->remove(f);
	}
	scfg.clock = nil;

	# chains, through x509 itself (this client sends one certificate)
	(ok, err) := x509->verify_certchain_roots(hex(C_VIAINT) :: hex(C_INT) :: nil, roots, nil, 1800000000, X509->Usage_ClientAuth);
	t.assert(ok, "a leaf with its intermediate, to the root: " + err);
	(ok, err) = x509->verify_certchain_roots(hex(C_VIAINT) :: nil, roots, nil, 1800000000, X509->Usage_ClientAuth);
	t.assert(!ok, "without its intermediate refused: " + err);
	(ok, err) = x509->verify_certchain_roots(hex(C_GOOD) :: nil, hex(C_OTHER) :: nil, nil, 1800000000, X509->Usage_ClientAuth);
	t.assert(!ok, "a root that did not issue it refused: " + err);
	(ok, err) = x509->verify_certchain_roots(hex(C_GOOD) :: nil, nil, nil, 1800000000, X509->Usage_ClientAuth);
	t.assert(!ok, "no roots: refused: " + err);
	(ok, err) = x509->verify_certchain_roots(hex(C_GOOD) :: nil, roots, nil, 1800000000, X509->Usage_ClientAuth);
	t.assert(ok, "the same leaf to its root: " + err);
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
	for(a := args; a != nil; a = tl a)
		if(hd a == "-v")
			testing->verbose(1);
	tls = load TLS TLS->PATH;
	if(tls == nil) {
		sys->fprint(sys->fildes(2), "cannot load tls: %r\n");
		raise "fail:cannot load tls";
	}
	err := tls->init();
	if(err != nil)
		raise "fail:" + err;
	x509 = load X509 X509->PATH;
	if(x509 == nil || x509->init() != nil)
		raise "fail:cannot load x509";
	stls = ctls = tls;

	run("Keys", testKeys);
	run("Handshake", testHandshake);
	run("KeyUpdate", testKeyUpdate);
	run("Suites", testSuites);
	run("Preference", testPreference);
	run("ClientCerts", testClientCerts);
	run("P384", testP384);
	run("CoreAlone", testCoreAlone);
	run("CoreChains", testCoreChains);
	run("MutatedHellos", testMutatedHellos);

	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
