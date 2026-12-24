implement AuditverifyTest;

#
# Unit tests for the offline audit-log verifier (appl/cmd/auditverify.b).
# Deterministic — no mount, no auditfs, no factotum: chains are built
# by hand with the auditchain module (so every stored hash is correct
# by construction), written to files under /tmp, and fed to the real
# auditverify command module. Covers the adversarial cases the live
# integration test cannot conveniently stage:
#
#   - a rewrite that strips signatures / checkpoint records must FAIL
#     under -k (signatures are mandatory when the public key is given)
#   - a truncated chain must FAIL against an off-host head copy (-a)
#   - a forged checkpoint whose head does not match the chain must FAIL
#   - a log begun in the first form (SHA-256) verifies and goes on in the
#     second; a record of the first after one of the second must FAIL
#   - the time of a checkpoint is signed, and what no signature covers said
#
# The one mldsa87 signer key is generated once and shared by all tests.
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "keyring.m";
	kr: Keyring;

include "testing.m";
	testing: Testing;
	T: import testing;

include "auditchain.m";
	ac: Auditchain;

AuditverifyTest: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

# the command under test, loaded by its canonical path
Auditverify: module
{
	init: fn(ctxt: ref Draw->Context, args: list of string);
};

AVPATH: con "/dis/auditverify.dis";
SRCFILE: con "/tests/auditverify_test.b";

sk: ref Keyring->SK;		# shared mldsa87 signer
pubfile: con "/tmp/avtest.pub";

passed := 0;
failed := 0;
skipped := 0;

run(name: string, testfn: ref fn(t: ref T))
{
	t := testing->newTsrc(name, SRCFILE);
	{
		testfn(t);
	} exception {
	"fail:fatal" =>	;
	"fail:skip" =>	;
	* =>		t.failed = 1;
	}
	if(testing->done(t))
		passed++;
	else if(t.skipped)
		skipped++;
	else
		failed++;
}

# runverify drives the real command; 0 = verified ok, -1 = it raised.
runverify(args: list of string): int
{
	av := load Auditverify AVPATH;
	if(av == nil)
		return -999;
	{
		av->init(nil, "auditverify" :: args);
		return 0;
	} exception {
	"fail:*" =>
		return -1;
	}
}

writefile(path, s: string)
{
	fd := sys->create(path, Sys->OWRITE, 8r600);
	if(fd == nil)
		raise "fail:cannot create " + path;
	b := array of byte s;
	if(sys->write(fd, b, len b) != len b)
		raise "fail:short write " + path;
}

# mkrec seals one record exactly as auditfs does: extend the chain over
# the canonical fields, store the hash between event and message.
mkrec(prev: array of byte, seq, t: int, source, event, msg: string): (array of byte, string)
{
	h := ac->extend(prev, array of byte ac->canon(seq, t, source, event, msg));
	line := sys->sprint("%d %d %s %s %s %s\n", seq, t, source, event, ac->hex(h), msg);
	return (h, line);
}

# mkcheck seals a checkpoint record at sequence number cseq whose signed
# tip is the current chain head (covering records 1..cseq-1).
mkcheck(prev: array of byte, cseq, t: int, signit: int): (array of byte, string)
{
	head := ac->hex(prev);
	msg := sys->sprint("head=%s seq=%d", head, cseq-1);
	if(signit) {
		content := array of byte sys->sprint("audit-checkpoint %s %d %d", head, cseq-1, t);
		cert := kr->sign(sk, 0, kr->sha384(content, len content, nil, nil), "sha384");
		if(cert == nil)
			raise "fail:sign failed";
		msg += " sig=" + ac->hex(array of byte kr->certtostr(cert));
	}
	return mkrec(prev, cseq, t, "-", "checkpoint", msg);
}

# chainof builds n plain records and returns (tip, text).
chainof(n: int): (array of byte, string)
{
	prev := ac->genesis();
	s := "";
	for(i := 1; i <= n; i++) {
		line: string;
		(prev, line) = mkrec(prev, i, 1000+i, "login", "unlock", sys->sprint("user=u%d", i));
		s += line;
	}
	return (prev, s);
}

testIntactOk(t: ref T)
{
	(nil, s) := chainof(3);
	writefile("/tmp/avtest.intact", s);
	t.asserteq(runverify("/tmp/avtest.intact" :: nil), 0, "intact chain verifies");
}

testTamperFails(t: ref T)
{
	prev := ac->genesis();
	(h1, l1) := mkrec(prev, 1, 1001, "login", "unlock", "user=alice");
	# record 2 edited in place: the message changes, the stored hash doesn't
	(nil, forged) := mkrec(h1, 2, 1002, "login", "unlock", "user=bob");
	forged = replace(forged, "user=bob", "user=mallory");
	writefile("/tmp/avtest.tampered", l1 + forged);
	t.asserteq(runverify("/tmp/avtest.tampered" :: nil), -1, "edited record breaks the chain");
}

testAnchorOk(t: ref T)
{
	(tip, s) := chainof(5);
	writefile("/tmp/avtest.a5", s);
	writefile("/tmp/avtest.head5", sys->sprint("%s 5\n", ac->hex(tip)));
	t.asserteq(runverify("-a" :: "/tmp/avtest.head5" :: "/tmp/avtest.a5" :: nil), 0,
		"chain verifies against its own head");
}

testAnchorMidchainOk(t: ref T)
{
	# an OLDER head copy must still anchor a chain that has since grown
	prev := ac->genesis();
	s := "";
	head3 := "";
	for(i := 1; i <= 5; i++) {
		line: string;
		(prev, line) = mkrec(prev, i, 1000+i, "login", "unlock", sys->sprint("user=u%d", i));
		s += line;
		if(i == 3)
			head3 = ac->hex(prev);
	}
	writefile("/tmp/avtest.grown", s);
	writefile("/tmp/avtest.head3", sys->sprint("%s 3\n", head3));
	t.asserteq(runverify("-a" :: "/tmp/avtest.head3" :: "/tmp/avtest.grown" :: nil), 0,
		"older head copy anchors a grown chain");
}

testAnchorTruncationFails(t: ref T)
{
	(tip, nil) := chainof(5);
	(nil, s3) := chainof(3);	# same chain cut back to 3 records — internally valid
	writefile("/tmp/avtest.trunc", s3);
	writefile("/tmp/avtest.headt", sys->sprint("%s 5\n", ac->hex(tip)));
	t.asserteq(runverify("/tmp/avtest.trunc" :: nil), 0,
		"truncated chain is internally consistent (why anchoring exists)");
	t.asserteq(runverify("-a" :: "/tmp/avtest.headt" :: "/tmp/avtest.trunc" :: nil), -1,
		"truncated chain fails against the off-host head");
}

testAnchorRewriteFails(t: ref T)
{
	(tip, nil) := chainof(5);
	# a full rewrite: same length, different content, all hashes recomputed
	prev := ac->genesis();
	s := "";
	for(i := 1; i <= 5; i++) {
		line: string;
		(prev, line) = mkrec(prev, i, 2000+i, "login", "unlock", sys->sprint("user=evil%d", i));
		s += line;
	}
	writefile("/tmp/avtest.rewrite", s);
	writefile("/tmp/avtest.headr", sys->sprint("%s 5\n", ac->hex(tip)));
	t.asserteq(runverify("/tmp/avtest.rewrite" :: nil), 0,
		"a rewrite with recomputed hashes is internally consistent");
	t.asserteq(runverify("-a" :: "/tmp/avtest.headr" :: "/tmp/avtest.rewrite" :: nil), -1,
		"the rewrite fails against the off-host head");
}

testSignedCheckpointOk(t: ref T)
{
	prev := ac->genesis();
	s := "";
	line: string;
	(prev, line) = mkrec(prev, 1, 1001, "login", "unlock", "user=alice");
	s += line;
	(prev, line) = mkcheck(prev, 2, 1002, 1);
	s += line;
	(prev, line) = mkrec(prev, 3, 1003, "login", "unlock", "user=bob");
	s += line;
	writefile("/tmp/avtest.signed", s);
	t.asserteq(runverify("-k" :: pubfile :: "/tmp/avtest.signed" :: nil), 0,
		"signed checkpoint verifies under -k");
}

testUnsignedCheckpointFailsStrict(t: ref T)
{
	prev := ac->genesis();
	s := "";
	line: string;
	(prev, line) = mkrec(prev, 1, 1001, "login", "unlock", "user=alice");
	s += line;
	(prev, line) = mkcheck(prev, 2, 1002, 0);
	s += line;
	writefile("/tmp/avtest.unsigned", s);
	t.asserteq(runverify("/tmp/avtest.unsigned" :: nil), 0,
		"unsigned checkpoint passes without -k (chain-only reading)");
	t.asserteq(runverify("-k" :: pubfile :: "/tmp/avtest.unsigned" :: nil), -1,
		"unsigned checkpoint FAILS under -k (a rewrite could mint one)");
}

testStrippedCheckpointsFailStrict(t: ref T)
{
	# the whole-file rewrite that drops every checkpoint record: the
	# chain is internally valid, but with the public key in hand it
	# must NOT verify — nothing ties it to the audit key.
	(nil, s) := chainof(4);
	writefile("/tmp/avtest.stripped", s);
	t.asserteq(runverify("-k" :: pubfile :: "/tmp/avtest.stripped" :: nil), -1,
		"a chain with no signed checkpoints fails under -k");
}

testForgedCheckpointHeadFails(t: ref T)
{
	# a checkpoint whose head token is not the chain tip at that point
	prev := ac->genesis();
	s := "";
	line: string;
	(prev, line) = mkrec(prev, 1, 1001, "login", "unlock", "user=alice");
	s += line;
	msg := sys->sprint("head=%s seq=1", ac->hex(ac->genesis()));	# wrong tip
	(prev, line) = mkrec(prev, 2, 1002, "-", "checkpoint", msg);
	s += line;
	writefile("/tmp/avtest.forged", s);
	t.asserteq(runverify("/tmp/avtest.forged" :: nil), -1,
		"checkpoint head mismatch fails even without -k");
}

testWrongKeyFails(t: ref T)
{
	# a checkpoint signed by a DIFFERENT key must not verify
	other := kr->genSK("mldsa87", "other", 0);
	if(other == nil)
		t.fatal("genSK for second key failed");
	saved := sk;
	sk = other;
	prev := ac->genesis();
	s := "";
	line: string;
	(prev, line) = mkrec(prev, 1, 1001, "login", "unlock", "user=alice");
	s += line;
	(prev, line) = mkcheck(prev, 2, 1002, 1);
	s += line;
	sk = saved;
	writefile("/tmp/avtest.wrongkey", s);
	t.asserteq(runverify("-k" :: pubfile :: "/tmp/avtest.wrongkey" :: nil), -1,
		"checkpoint signed by another key fails under -k");
}

# A sound chain with text outside ASCII, a rune of it cut by the end of
# one of the verifier's reads: each read was made a string by itself,
# the rune became two bad ones, and the chain was "broken" there.
testNonAsciiAcrossReads(t: ref T)
{
	pad := "";
	npad := "";	# the first record's padding, a byte more each try
	s: string;
	for(try := 0; try < 200; try++) {
		prev := ac->genesis();
		s = "";
		for(i := 1; i <= 60; i++) {
			line: string;
			if(i > 1)
				pad = "";
			msg := sys->sprint("agent=x tool=%scafé-日本語日本語日本語日本語日本語日本語日本語日本語日本語日本語日本語日本語日本語日本語日本語日本語日本語日本語-%d", pad, i);
			(prev, line) = mkrec(prev, i, 1000+i, "veltro", "toolcall", msg);
			s += line;
		}
		b := array of byte s;
		if(len b > 8192 && (int b[8192] & 16rC0) == 16r80)
			break;
		pad = npad + "a";
		npad = pad;
	}
	b := array of byte s;
	t.assert(len b > 8192 && (int b[8192] & 16rC0) == 16r80, "a rune lies across the first 8192 bytes");
	writefile("/tmp/avtest.utf", s);
	t.asserteq(runverify("/tmp/avtest.utf" :: nil), 0, "a sound chain of non-ASCII records verifies");
}

# Records taken out and the rest rehashed with their old numbers: every
# hash is right, and the gap was not looked for.
testSeqGapFails(t: ref T)
{
	prev := ac->genesis();
	s := "";
	line: string;
	(prev, line) = mkrec(prev, 1, 1001, "login", "unlock", "user=alice");
	s += line;
	(prev, line) = mkrec(prev, 2, 1002, "login", "unlock", "user=bob");
	s += line;
	(prev, line) = mkrec(prev, 4, 1004, "login", "unlock", "user=dave");
	s += line;
	writefile("/tmp/avtest.gap", s);
	t.asserteq(runverify("/tmp/avtest.gap" :: nil), -1, "a gap in the sequence numbers fails");

	prev = ac->genesis();
	s = "";
	(prev, line) = mkrec(prev, 1, 1001, "login", "unlock", "user=alice");
	s += line;
	(prev, line) = mkrec(prev, 2, 1002, "login", "unlock", "user=bob");
	s += line;
	(prev, line) = mkrec(prev, 2, 1003, "login", "unlock", "user=carol");
	s += line;
	writefile("/tmp/avtest.rep", s);
	t.asserteq(runverify("/tmp/avtest.rep" :: nil), -1, "a sequence number given twice fails");

	prev = ac->genesis();
	(prev, line) = mkrec(prev, 5, 1001, "login", "unlock", "user=alice");
	writefile("/tmp/avtest.from5", line);
	t.asserteq(runverify("/tmp/avtest.from5" :: nil), -1, "a chain that does not begin at 1 fails");
}

# A checkpoint's seq= is signed with its head and was never compared
# with where the checkpoint is.
testCheckpointSeqFails(t: ref T)
{
	prev := ac->genesis();
	s := "";
	line: string;
	(prev, line) = mkrec(prev, 1, 1001, "login", "unlock", "user=alice");
	s += line;
	(prev, line) = mkrec(prev, 2, 1002, "login", "unlock", "user=bob");
	s += line;
	head := ac->hex(prev);
	content := array of byte sys->sprint("audit-checkpoint %s %d %d", head, 7, 1003);
	cert := kr->sign(sk, 0, kr->sha256(content, len content, nil, nil), "sha256");
	if(cert == nil)
		t.fatal("sign failed");
	msg := sys->sprint("head=%s seq=7 sig=%s", head, ac->hex(array of byte kr->certtostr(cert)));
	(prev, line) = mkrec(prev, 3, 1003, "-", "checkpoint", msg);
	s += line;
	writefile("/tmp/avtest.cseq", s);
	t.asserteq(runverify("/tmp/avtest.cseq" :: nil), -1,
		"a checkpoint naming another sequence number fails");
	t.asserteq(runverify("-k" :: pubfile :: "/tmp/avtest.cseq" :: nil), -1,
		"and under -k, though its signature is good");
}

# A line is a record only as the server writes it.
testNotTheLineWrittenFails(t: ref T)
{
	(nil, s) := chainof(3);
	writefile("/tmp/avtest.blank", replace(s, " user=u2", "  user=u2"));
	t.asserteq(runverify("/tmp/avtest.blank" :: nil), -1, "a blank added between fields fails");
	writefile("/tmp/avtest.zero", replace(s, "\n2 1002 ", "\n02 1002 "));
	t.asserteq(runverify("/tmp/avtest.zero" :: nil), -1, "a number written another way fails");
	writefile("/tmp/avtest.junk", replace(s, "\n2 1002 ", "\n2x 1002 "));
	t.asserteq(runverify("/tmp/avtest.junk" :: nil), -1, "a number with something after it fails");

	(tip, s5) := chainof(5);
	writefile("/tmp/avtest.a5b", s5);
	writefile("/tmp/avtest.head5x", sys->sprint("%s 5x\n", ac->hex(tip)));
	t.asserteq(runverify("-a" :: "/tmp/avtest.head5x" :: "/tmp/avtest.a5b" :: nil), -1,
		"an anchor whose number has something after it is refused");
}

# The first form as it was, made here from its description and not by
# auditchain: SHA-256 throughout, a checkpoint's time not signed.
old256(s: array of byte): array of byte
{
	d := array[Keyring->SHA256dlen] of byte;
	kr->sha256(s, len s, d, nil);
	return d;
}

oldrec(prev: array of byte, seq, t: int, source, event, msg: string): (array of byte, string)
{
	r := array of byte sys->sprint("%d %d %s %s %s", seq, t, source, event, msg);
	b := array[len prev + len r] of byte;
	b[0:] = prev;
	b[len prev:] = r;
	h := old256(b);
	return (h, sys->sprint("%d %d %s %s %s %s\n", seq, t, source, event, ac->hex(h), msg));
}

oldcheck(prev: array of byte, cseq, t: int): (array of byte, string)
{
	head := ac->hex(prev);
	content := array of byte sys->sprint("audit-checkpoint %s %d", head, cseq-1);
	cert := kr->sign(sk, 0, kr->sha384(content, len content, nil, nil), "sha384");
	return oldrec(prev, cseq, t, "-", "checkpoint",
		sys->sprint("head=%s seq=%d sig=%s", head, cseq-1, ac->hex(array of byte kr->certtostr(cert))));
}

testFirstForm(t: ref T)
{
	line: string;
	prev := old256(array of byte "infernode-audit-v1");
	writefile("/tmp/avtest.ohead0", ac->hex(prev) + " 0\n");
	(prev, line) = oldrec(prev, 1, 1001, "login", "unlock", "user=alice");
	s := line;
	(prev, line) = oldcheck(prev, 2, 1002);
	s += line;
	oldtip := prev;
	writefile("/tmp/avtest.old", s);
	writefile("/tmp/avtest.ohead2", ac->hex(prev) + " 2\n");
	t.asserteq(runverify("-k" :: pubfile :: "-a" :: "/tmp/avtest.ohead2" :: "/tmp/avtest.old" :: nil), 0,
		"a log of the first form verifies, signed and anchored");
	t.asserteq(runverify("-a" :: "/tmp/avtest.ohead0" :: "/tmp/avtest.old" :: nil), 0,
		"and from its empty head");

	# carried on in the second form
	(prev, line) = mkrec(prev, 3, 1003, "login", "unlock", "user=bob");
	s += line;
	(prev, line) = mkcheck(prev, 4, 1004, 1);
	s += line;
	writefile("/tmp/avtest.carried", s);
	t.asserteq(runverify("-k" :: pubfile :: "-a" :: "/tmp/avtest.ohead2" :: "/tmp/avtest.carried" :: nil), 0,
		"the same log carried on in the second verifies, against its old head");
	(nil, line) = oldrec(prev, 5, 1005, "login", "unlock", "user=eve");
	writefile("/tmp/avtest.back", s + line);
	t.asserteq(runverify("/tmp/avtest.back" :: nil), -1, "a record going back to SHA-256 fails");

	# the second form begun from anything but the last record's hash
	(nil, line) = mkrec(old256(oldtip), 3, 1003, "login", "unlock", "user=bob");
	olds := s[0:find(s, "\n3 ") + 1];
	writefile("/tmp/avtest.wrongtip", olds + line);
	t.asserteq(runverify("/tmp/avtest.wrongtip" :: nil), -1, "a second form from another tip fails");
}

# The time of the last checkpoint had nothing over it.
testCheckpointTimeSigned(t: ref T)
{
	line: string;
	(tip, s) := chainof(2);
	head := ac->hex(tip);
	content := array of byte sys->sprint("audit-checkpoint %s 2 1003", head);
	cert := kr->sign(sk, 0, kr->sha384(content, len content, nil, nil), "sha384");
	msg := sys->sprint("head=%s seq=2 sig=%s", head, ac->hex(array of byte kr->certtostr(cert)));
	(nil, line) = mkrec(tip, 3, 1003, "-", "checkpoint", msg);
	writefile("/tmp/avtest.time", s + line);
	t.asserteq(runverify("-k" :: pubfile :: "/tmp/avtest.time" :: nil), 0, "the time signed verifies");
	(nil, line) = mkrec(tip, 3, 9999, "-", "checkpoint", msg);
	writefile("/tmp/avtest.time2", s + line);
	t.asserteq(runverify("-k" :: pubfile :: "/tmp/avtest.time2" :: nil), -1,
		"another time, its hash made again, fails");
	(nil, line) = mkrec(tip, 3, 1003, "x", "checkpoint", msg);
	writefile("/tmp/avtest.src", s + line);
	t.asserteq(runverify("-k" :: pubfile :: "/tmp/avtest.src" :: nil), -1, "another source fails");
	(nil, line) = mkrec(tip, 3, 1003, "-", "checkpoint", msg + " note=x");
	writefile("/tmp/avtest.word", s + line);
	t.asserteq(runverify("-k" :: pubfile :: "/tmp/avtest.word" :: nil), -1, "a word added fails");

	# the first form's signature, without the time, is not the second's
	(nil, line) = oldcheck(tip, 3, 1003);
	sig := line[len line - 1 - 2*len array of byte kr->certtostr(cert):len line - 1];
	(nil, line) = mkrec(tip, 3, 1003, "-", "checkpoint", sys->sprint("head=%s seq=2 sig=%s", head, sig));
	writefile("/tmp/avtest.notime", s + line);
	t.asserteq(runverify("-k" :: pubfile :: "/tmp/avtest.notime" :: nil), -1,
		"a signature over head and number alone fails");
}

# "ok" said nothing of records after the last signature.
testUnsignedTailSaid(t: ref T)
{
	line: string;
	(prev, s) := chainof(1);
	(prev, line) = mkcheck(prev, 2, 1002, 1);
	s += line;
	writefile("/tmp/avtest.covered", s);
	t.assertseq(saidby("/tmp/avtest.covered"),
		"ok: 2 records, 1 checkpoints, 1 signatures verified, signed to seq 1 at 1002\n", "all signed");
	(prev, line) = mkrec(prev, 3, 1003, "login", "unlock", "user=mallory");
	s += line;
	(nil, line) = mkrec(prev, 4, 1004, "login", "unlock", "user=mallory");
	s += line;
	writefile("/tmp/avtest.tail", s);
	t.assertseq(saidby("/tmp/avtest.tail"),
		"ok: 4 records, 1 checkpoints, 1 signatures verified, signed to seq 1 at 1002, 2 after it not signed\n",
		"two records no signature covers");
}

# what auditverify -k prints of a file
saidby(path: string): string
{
	p := array[2] of ref Sys->FD;
	sys->pipe(p);
	done := chan of int;
	spawn verifyto(path, p[1], done);
	p[1] = nil;
	buf := array[512] of byte;
	n := sys->read(p[0], buf, len buf);
	<-done;
	if(n < 0)
		n = 0;
	return string buf[0:n];
}

verifyto(path: string, fd: ref Sys->FD, done: chan of int)
{
	sys->pctl(Sys->FORKFD, nil);
	sys->dup(fd.fd, 1);
	fd = nil;
	runverify("-k" :: pubfile :: path :: nil);
	done <-= 1;
}

find(s, pat: string): int
{
	for(i := 0; i + len pat <= len s; i++)
		if(s[i:i+len pat] == pat)
			return i;
	return -1;
}

replace(s, pat, sub: string): string
{
	for(i := 0; i + len pat <= len s; i++)
		if(s[i:i+len pat] == pat)
			return s[0:i] + sub + s[i+len pat:];
	return s;
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	testing = load Testing Testing->PATH;
	if(testing == nil) {
		sys->fprint(sys->fildes(2), "cannot load testing module: %r\n");
		raise "fail:cannot load testing";
	}
	kr = load Keyring Keyring->PATH;
	if(kr == nil)
		raise "fail:cannot load keyring";
	ac = load Auditchain Auditchain->PATH;
	if(ac == nil)
		raise "fail:cannot load auditchain";
	ac->init();

	testing->init();
	for(a := args; a != nil; a = tl a)
		if(hd a == "-v")
			testing->verbose(1);

	sk = kr->genSK("mldsa87", "audit", 0);
	if(sk == nil)
		raise "fail:genSK mldsa87 failed";
	writefile(pubfile, kr->pktostr(kr->sktopk(sk)));

	run("FirstForm", testFirstForm);
	run("CheckpointTimeSigned", testCheckpointTimeSigned);
	run("UnsignedTailSaid", testUnsignedTailSaid);
	run("IntactOk", testIntactOk);
	run("TamperFails", testTamperFails);
	run("AnchorOk", testAnchorOk);
	run("AnchorMidchainOk", testAnchorMidchainOk);
	run("AnchorTruncationFails", testAnchorTruncationFails);
	run("AnchorRewriteFails", testAnchorRewriteFails);
	run("SignedCheckpointOk", testSignedCheckpointOk);
	run("UnsignedCheckpointFailsStrict", testUnsignedCheckpointFailsStrict);
	run("StrippedCheckpointsFailStrict", testStrippedCheckpointsFailStrict);
	run("ForgedCheckpointHeadFails", testForgedCheckpointHeadFails);
	run("WrongKeyFails", testWrongKeyFails);
	run("NonAsciiAcrossReads", testNonAsciiAcrossReads);
	run("SeqGapFails", testSeqGapFails);
	run("CheckpointSeqFails", testCheckpointSeqFails);
	run("NotTheLineWrittenFails", testNotTheLineWrittenFails);

	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
