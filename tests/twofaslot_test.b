implement TwofaslotTest;

#
# Regression / accreditation tests for the YubiKey-gated secstore key-slot model
# (see docs/second-factor-auth.md, docs/yubikey-2fa-operations.md). These assert the
# security PROPERTIES that must never regress, using only the recovery-slot path
# and the crypto primitives — NO hardware touch required, so they run in CI.
#
# Hardware paths (UV derive determinism, key-slot unlock, backup-key login) need a
# physical touch and live in the manual t2uv-style harness, not here.
#

include "sys.m";
	sys: Sys;
include "draw.m";
include "dial.m";			# secstore.m / twofaslot.m reference Dial->Connection
include "keyring.m";
include "security.m";
	random: Random;
include "testing.m";
	testing: Testing;
	T: import testing;
include "secstore.m";
	secstore: Secstore;
include "twofaslot.m";
	twofaslot: Twofaslot;

TwofaslotTest: module {
	init: fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE:  con "/tests/twofaslot_test.b";
TESTUSER: con "twofa_regress";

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
	"*" =>
		t.failed = 1;
	}

	if(testing->done(t))
		passed++;
	else if(t.skipped)
		skipped++;
	else
		failed++;
}

eqb(a, b: array of byte): int
{
	if(a == nil || b == nil || len a != len b)
		return 0;
	for(i := 0; i < len a; i++)
		if(a[i] != b[i])
			return 0;
	return 1;
}

slotdir(): string
{
	return Twofaslot->Slotbase + "/" + TESTUSER + "/2fa";
}

cleanslots()
{
	dir := slotdir();
	fd := sys->open(dir, Sys->OREAD);
	if(fd != nil){
		for(;;){
			(n, d) := sys->dirread(fd);
			if(n <= 0)
				break;
			for(i := 0; i < n; i++)
				sys->remove(dir + "/" + d[i].name);
		}
		fd = nil;
	}
	sys->remove(dir);
	sys->remove(Twofaslot->Slotbase + "/" + TESTUSER);
}

# The slot envelope: a random data key wraps and unwraps cleanly under a KEK.
testDataKeyEnvelope(t: ref T)
{
	DK := random->randombuf(Random->ReallyRandom, 32);
	t.assert(DK != nil && len DK == 32, "generate a 32-byte data key");
	rootkey := secstore->mkfilekey3(TESTUSER, "pw");
	R := random->randombuf(Random->ReallyRandom, 32);
	kek := secstore->mkkek2fa(rootkey, R);
	t.assert(kek != nil && len kek == 48, "mkkek2fa yields a 48-byte KEK (HMAC-SHA-384)");
	t.asserteq(len secstore->oldkek2fa(rootkey, R), 32, "and the old one, HMAC-SHA256, 32 bytes");
	wrap := secstore->encrypt3(DK, kek);
	t.assert(wrap != nil, "encrypt3 wraps the data key");
	out := secstore->decrypt3(wrap, kek, nil, nil);
	t.assert(eqb(out, DK), "decrypt3 recovers the exact data key");
	t.assert(!eqb(secstore->decrypt3(wrap, rootkey, nil, nil), DK),
		"a different key cannot unwrap the data key");
}

# mkkek2fa is deterministic in (rootkey, R) and sensitive to both inputs.
testMkkek2faDeterminism(t: ref T)
{
	rootkey := secstore->mkfilekey3(TESTUSER, "pw");
	R := array[32] of byte;
	for(i := 0; i < 32; i++)
		R[i] = byte i;
	k1 := secstore->mkkek2fa(rootkey, R);
	k2 := secstore->mkkek2fa(rootkey, R);
	t.assert(eqb(k1, k2), "mkkek2fa is deterministic for the same (rootkey,R)");
	R2 := array[32] of byte;
	for(i = 0; i < 32; i++)
		R2[i] = byte (i + 1);
	t.assert(!eqb(k1, secstore->mkkek2fa(rootkey, R2)), "a different R yields a different KEK");
	root2 := secstore->mkfilekey3(TESTUSER, "other-password");
	t.assert(!eqb(k1, secstore->mkkek2fa(root2, R)), "a different rootkey yields a different KEK");
}

# The recovery slot round-trips the data key end-to-end (no hardware).
testRecoverySlotRoundTrip(t: ref T)
{
	cleanslots();
	DK := random->randombuf(Random->ReallyRandom, 32);
	creds := secstore->mkcreds(TESTUSER, "pw");
	recpass := "correct horse battery staple";
	e := twofaslot->writeslots(TESTUSER, creds.root6, DK, nil, recpass, "");
	t.assertnil(e, "writeslots writes a recovery slot");
	t.asserteq(twofaslot->is2fa(TESTUSER), 1, "account reads as 2FA once a slot exists");
	(dk2, ue) := twofaslot->unlock(TESTUSER, creds, recpass, "");
	t.assertnil(ue, "unlock via the recovery passphrase succeeds");
	t.assert(eqb(dk2, DK), "the recovery slot recovers the exact data key");
	cleanslots();
	t.asserteq(twofaslot->is2fa(TESTUSER), 0, "account is not 2FA after the slots are gone");
}

# A wrong recovery passphrase cannot recover the data key.
testWrongRecoveryFails(t: ref T)
{
	cleanslots();
	DK := random->randombuf(Random->ReallyRandom, 32);
	creds := secstore->mkcreds(TESTUSER, "pw");
	twofaslot->writeslots(TESTUSER, creds.root6, DK, nil, "right-passphrase", "");
	(dk2, ue) := twofaslot->unlock(TESTUSER, creds, "wrong-passphrase", "");
	t.assert(dk2 == nil, "a wrong recovery passphrase yields no data key");
	t.assertnotnil(ue, "a wrong recovery passphrase returns an error");
	cleanslots();
}

# THE core AAL3 property: a data-key-encrypted factotum blob is NOT decryptable
# with the password — so a 2FA account can never silently fall back to password
# strength (closes the downgrade gap).
testNoSilentDowngrade(t: ref T)
{
	DK := random->randombuf(Random->ReallyRandom, 32);
	rootkey := secstore->mkfilekey3(TESTUSER, "pw");
	filekey := secstore->mkfilekey2("pw");
	legacy := secstore->mkfilekey("pw");
	plaintext := array of byte "key proto=pass service=x !password=s\n";
	blob := secstore->encrypt3(plaintext, DK);
	t.assert(blob != nil, "factotum blob encrypted under the data key");
	out := secstore->decrypt3(blob, rootkey, filekey, legacy);
	t.assert(out == nil, "password-derived keys CANNOT decrypt a DK-encrypted blob");
	t.assert(eqb(secstore->decrypt3(blob, DK, nil, nil), plaintext),
		"the data key still decrypts its own blob");
}

# writeslots is additive: adding a slot never deletes a pre-existing one
# (the no-single-point-of-failure invariant behind '2fa addkey').
testWriteslotsAdditive(t: ref T)
{
	cleanslots();
	sys->create(Twofaslot->Slotbase, Sys->OREAD, Sys->DMDIR | int 8r700);
	sys->create(Twofaslot->Slotbase + "/" + TESTUSER, Sys->OREAD, Sys->DMDIR | int 8r700);
	dir := slotdir();
	sys->create(dir, Sys->OREAD, Sys->DMDIR | int 8r700);
	fd := sys->create(dir + "/key", Sys->OWRITE, 8r600);
	if(fd != nil){
		b := array of byte "kind key\ncred deadbeef\nsalt 0011\nwrap 00\n";
		sys->write(fd, b, len b);
		fd = nil;
	}
	DK := random->randombuf(Random->ReallyRandom, 32);
	rootkey := secstore->mkfilekey6(TESTUSER, "pw");
	twofaslot->writeslots(TESTUSER, rootkey, DK, nil, "recpass", "");
	(ok, nil) := sys->stat(dir + "/key");
	t.assert(ok >= 0, "writeslots preserved the pre-existing key slot");
	(ok2, nil) := sys->stat(dir + "/recovery");
	t.assert(ok2 >= 0, "writeslots added the recovery slot alongside it");
	cleanslots();
}

# SGCM2 as secstore(2) wrote it before version 6: the file key is
# HMAC-SHA256 of the root, "secstore file" and the salt
sgcm2(plain, root: array of byte): array of byte
{
	kr := load Keyring Keyring->PATH;
	magic := array of byte "SGCM2\n";
	salt := random->randombuf(Random->NotQuiteRandom, 16);
	nonce := random->randombuf(Random->NotQuiteRandom, 12);
	label := array of byte "secstore file";
	data := array[len label + len salt] of byte;
	data[0:] = label;
	data[len label:] = salt;
	key := array[Keyring->SHA256dlen] of byte;
	kr->hmac_sha256(data, len data, root, key, nil);
	aad := array[len magic + len salt] of byte;
	aad[0:] = magic;
	aad[len magic:] = salt;
	(ct, tag) := kr->aesgcmencrypt(kr->aesgcmsetup(key, nonce), plain, aad);
	out := array[len magic + 16 + 12 + len ct + len tag] of byte;
	out[0:] = magic;
	out[len magic:] = salt;
	out[len magic+16:] = nonce;
	out[len magic+28:] = ct;
	out[len magic+28+len ct:] = tag;
	return out;
}

hexs(a: array of byte): string
{
	s := "";
	for(i := 0; i < len a; i++)
		s += sys->sprint("%.2ux", int a[i]);
	return s;
}

# A recovery slot made before version 6 of the store (its wrap SGCM2
# under mkfilekey3 of the passphrase) unlocks, and is wrapped again under
# version 6's (mkfilekey6, SGCM3); it still unlocks after.
testOldSlotMoved(t: ref T)
{
	cleanslots();
	DK := random->randombuf(Random->ReallyRandom, 32);
	recpass := "an old recovery passphrase";
	wrap := sgcm2(DK, secstore->mkfilekey3(TESTUSER, recpass));
	t.assert(eqb(secstore->decrypt3(wrap, secstore->mkfilekey3(TESTUSER, recpass), nil, nil), DK), "SGCM2 is still read");
	sys->create(Twofaslot->Slotbase, Sys->OREAD, Sys->DMDIR | int 8r700);
	sys->create(Twofaslot->Slotbase + "/" + TESTUSER, Sys->OREAD, Sys->DMDIR | int 8r700);
	dir := slotdir();
	sys->create(dir, Sys->OREAD, Sys->DMDIR | int 8r700);
	fd := sys->create(dir + "/recovery", Sys->OWRITE, 8r600);
	b := array of byte ("kind recovery\ncred -\nsalt -\nwrap " + hexs(wrap) + "\n");
	if(fd == nil || sys->write(fd, b, len b) != len b)
		t.fatal(sys->sprint("can't write the old slot: %r"));
	fd = nil;
	creds := secstore->mkcreds(TESTUSER, "pw");
	(dk2, ue) := twofaslot->unlock(TESTUSER, creds, recpass, "");
	t.assertnil(ue, "an old recovery slot unlocks");
	t.assert(eqb(dk2, DK), "with its data key");
	fd = sys->open(dir + "/recovery", Sys->OREAD);
	buf := array[16384] of byte;
	n := 0;
	if(fd != nil)
		n = sys->read(fd, buf, len buf);
	text := "";
	if(n > 0)
		text = string buf[0:n];
	t.assert(contains(text, "wrap " + hexs(array of byte "SGCM3\n")), "and is written again in SGCM3");
	(dk3, ue3) := twofaslot->unlock(TESTUSER, creds, recpass, "");
	t.assertnil(ue3, "the moved slot unlocks");
	t.assert(eqb(dk3, DK), "with the same data key");
	cleanslots();
}

contains(s, sub: string): int
{
	for(i := 0; i + len sub <= len s; i++)
		if(s[i:i+len sub] == sub)
			return 1;
	return 0;
}


# 2fa(8)'s command reads the password, passphrase and PIN with the
# console's echo off (they were shown as they were typed): it says so to
# consctl, a file of the test's here, for each of them, and with no
# consctl to say it to it asks for nothing.
Command: module { init: fn(nil: ref Draw->Context, argv: list of string); };

writefile(f, s: string): int
{
	fd := sys->create(f, Sys->OWRITE, 8r600);
	b := array of byte s;
	if(fd == nil || sys->write(fd, b, len b) != len b)
		return -1;
	return 0;
}

readfile(f: string): string
{
	fd := sys->open(f, Sys->OREAD);
	if(fd == nil)
		return nil;
	buf := array[8192] of byte;
	n := sys->readn(fd, buf, len buf);
	if(n < 0)
		return nil;
	return string buf[0:n];
}

disable2fa(d: string, consctl: int, done: chan of string)
{
	sys->pctl(Sys->FORKNS|Sys->FORKFD, nil);
	# a line a read, as a console gives them
	if(sys->bind("#s", "/chan", Sys->MREPL) < 0 || (io := sys->file2chan("/chan", "typed")) == nil){
		done <-= sys->sprint("cannot make the typing: %r");
		return;
	}
	quit := chan of int;
	spawn typist(io, "pw\n" :: "recovery\n" :: "\n" :: nil, quit);
	why := disable2fa1(d, consctl, sys->open("/chan/typed", Sys->OREAD));
	quit <-= 1;
	done <-= why;
}

typist(io: ref Sys->FileIO, lines: list of string, quit: chan of int)
{
	for(;;) alt {
	<-quit =>
		return;
	(nil, nil, nil, rc) := <-io.read =>
		if(rc == nil)
			continue;
		if(lines == nil){
			rc <-= (nil, nil);
			continue;
		}
		rc <-= (array of byte hd lines, nil);
		lines = tl lines;
	(nil, nil, nil, wc) := <-io.write =>
		if(wc != nil)
			wc <-= (0, "read only");
	}
}

disable2fa1(d: string, consctl: int, in: ref Sys->FD): string
{
	out := sys->create(d + "/out", Sys->OWRITE, 8r600);
	if(in == nil || out == nil || sys->dup(in.fd, 0) < 0 || sys->dup(out.fd, 1) < 0 || sys->dup(out.fd, 2) < 0 ||
	   sys->bind(d + "/user", "/dev/user", Sys->MREPL) < 0){
		return sys->sprint("cannot set up: %r");
	}
	if(consctl && sys->bind(d + "/consctl", "/dev/consctl", Sys->MREPL) < 0 ||
	   !consctl && sys->bind(d + "/none", "/dev", Sys->MREPL) < 0){	# an empty /dev
		return sys->sprint("cannot bind the console: %r");
	}
	c := load Command "/dis/2fa.dis";
	if(c == nil){
		return sys->sprint("cannot load 2fa: %r");
	}
	{
		c->init(nil, "2fa" :: "disable" :: nil);
	} exception e {
	"fail:*" =>
		return e;
	}
	return "returned";
}

testEchoOff(t: ref T)
{
	d := sys->sprint("/tmp/twofatest.%d", sys->pctl(0, nil));
	dfd := sys->create(d, Sys->OREAD, Sys->DMDIR|8r700);
	nfd := sys->create(d + "/none", Sys->OREAD, Sys->DMDIR|8r700);
	if(dfd == nil || nfd == nil || writefile(d+"/consctl", "") < 0 ||
	   writefile(d+"/user", TESTUSER) < 0)
		t.fatal(sys->sprint("cannot make %s: %r", d));
	dfd = nfd = nil;
	done := chan of string;
	spawn disable2fa(d, 1, done);
	t.assertseq(<-done, "returned", "2fa disable, asked its three questions");
	t.assertseq(readfile(d+"/consctl"), "rawonrawoff", "echo off for a question and on again");	# each opens it anew
	t.assertseq(readfile(d+"/out"), "secstore password: \nrecovery passphrase (blank if the key is present): \n" +
		"FIDO2 PIN (blank for touch-only): \n2fa disabled for "+TESTUSER+" (password-only)\n", "what it printed");
	spawn disable2fa(d, 0, done);
	t.assertseq(<-done, "fail:no input", "a console whose echo cannot be turned off");
	for(l := "out" :: "consctl" :: "user" :: "none" :: nil; l != nil; l = tl l)
		sys->remove(d + "/" + hd l);
	sys->remove(d);
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	testing = load Testing Testing->PATH;
	secstore = load Secstore Secstore->PATH;
	twofaslot = load Twofaslot Twofaslot->PATH;
	random = load Random Random->PATH;

	if(testing == nil){ sys->fprint(sys->fildes(2), "cannot load testing: %r\n"); raise "fail:load"; }
	if(secstore == nil){ sys->fprint(sys->fildes(2), "cannot load secstore: %r\n"); raise "fail:load"; }
	if(twofaslot == nil){ sys->fprint(sys->fildes(2), "cannot load twofaslot: %r\n"); raise "fail:load"; }
	if(random == nil){ sys->fprint(sys->fildes(2), "cannot load random: %r\n"); raise "fail:load"; }

	testing->init();
	secstore->init();
	twofaslot->init();

	for(a := args; a != nil; a = tl a)
		if(hd a == "-v")
			testing->verbose(1);

	run("DataKeyEnvelope", testDataKeyEnvelope);
	run("Mkkek2faDeterminism", testMkkek2faDeterminism);
	run("RecoverySlotRoundTrip", testRecoverySlotRoundTrip);
	run("WrongRecoveryFails", testWrongRecoveryFails);
	run("NoSilentDowngrade", testNoSilentDowngrade);
	run("OldSlotMoved", testOldSlotMoved);
	run("WriteslotsAdditive", testWriteslotsAdditive);
	run("EchoOff", testEchoOff);

	cleanslots();

	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
