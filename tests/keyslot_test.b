implement KeyslotTest;

#
# keyslot(2): a secret wrapped once for each thing that may open it.  The
# known answers are Python's, from the manual's description
# (tests/host/keyslot/model.py); the devices are tests/fakekey.b.
#

include "sys.m";
	sys: Sys;
include "draw.m";
include "keyring.m";
	kr: Keyring;
include "keyslot.m";
	ks: Keyslot;
	Slot: import ks;
include "testing.m";
	testing: Testing;
	T: import testing;

KeyslotTest: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

Fakekey: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/keyslot_test.b";
VOL: con "0123456789abcdef";

KATRECOVERY: con "slot 'my safe' recovery 1800000000 nopin - - - c8c9cacbcccdcecfd0d1d2d3d4d5d6d7d8d9dadbdcdddedfe0e1e2e3e4e5e6e7 f9803072d6120a851d50d6b82c50486fad9a3b4a2a0395d793fddf1751af3cd9b0fe52c2d2edbc06166ed5a7d2fcdecd";
KATKEY: con "6465-6667-6869-6a6b-6c6d-6e6f-7071-7273-7475-7677-7879-7a7b-7c7d-7e7f-8081-8283-d74d";
KATDEVICE: con "slot yubi device 4000000000 nopin /tmp/katkey b987e5c24beaca53dd1c63d7a9fdc605 32333435363738393a3b3c3d3e3f404142434445464748494a4b4c4d4e4f5051 969798999a9b9c9d9e9fa0a1a2a3a4a5a6a7a8a9aaabacadaeafb0b1b2b3b4b5 9faee54da66bed514f3e517fbaa11a7eb406281bb8c608f1553120b3b2c736b4a09fd0e653ac24887a5b2550f2e03abd";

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

secret(): array of byte
{
	d := array[32] of byte;
	for(i := 0; i < len d; i++)
		d[i] = byte i;
	return d;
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

has(s, sub: string): int
{
	for(i := 0; i+len sub <= len s; i++)
		if(s[i:i+len sub] == sub)
			return 1;
	return 0;
}

# a key of its own directory, gone with this process's group
fake(t: ref T, name, mode, sec: string): string
{
	dir := "/tmp/" + name;
	fk := load Fakekey "/dis/tests/fakekey.dis";
	if(fk == nil)
		t.fatal(sys->sprint("fakekey: %r"));
	fd := sys->create(dir, Sys->OREAD, Sys->DMDIR|8r700);
	fd = nil;
	if(sys->bind("#s" + name, dir, Sys->MREPL|Sys->MCREATE) < 0)
		t.fatal(sys->sprint("bind: %r"));
	fk->init(nil, "fakekey" :: mode :: sec :: dir :: nil);
	return dir;
}

testKnown(t: ref T)
{
	s := Slot.parse(KATRECOVERY);
	t.assert(s != nil, "a slot is read");
	t.assertseq(s.name, "my safe", "its name");
	t.assertseq(s.text(), KATRECOVERY, "and written as it was");
	(d, err) := ks->recover(s, VOL, KATKEY);
	t.assertnil(err, "opened by its recovery key");
	t.assert(same(d, secret()), "it has Python's secret");

	dir := fake(t, "katkey", "touch", "kat");
	s = Slot.parse(KATDEVICE);
	t.assert(s != nil, "a device's slot is read");
	t.assertseq(s.text(), KATDEVICE, "and written as it was, its date past an int");
	# a key has a credential once it has been enrolled
	(nil, err) = ks->device(VOL, "x", dir, secret(), nil, 5000);
	t.assertnil(err, "enrolled");
	t.assertseq(s.dir, dir, "its directory");
	(d, err) = ks->open(s, VOL, nil, 5000);
	t.assertnil(err, "opened by the device");
	t.assert(same(d, secret()), "it has Python's secret");
}

KATPASS: con "slot login password 1900000000 nopin - 200000 0a0b0c0d0e0f101112131415161718191a1b1c1d1e1f20212223242526272829 3c3d3e3f404142434445464748494a4b4c4d4e4f505152535455565758595a5b 24e9b2f4731f8c8e4dcea72ad21adeb3066a425bb74999323fc90d94324fc6d611ddfaadc9eb08c7e541db2c92cc3d1b";
KATPW: con "correct horse 電池";

# a password's slot: Python's (hashlib's PBKDF2), and ones made here
testPassword(t: ref T)
{
	s := Slot.parse(KATPASS);
	t.assert(s != nil, "a password's slot is read");
	t.assertseq(s.text(), KATPASS, "and written as it was");
	(d, err) := ks->passopen(s, VOL, KATPW);
	t.assertnil(err, "opened by its password");
	t.assert(same(d, secret()), "it has Python's secret");
	(d, err) = ks->passopen(s, VOL, KATPW + " ");
	t.assert(d == nil && err != nil, "another password: " + err);
	(d, err) = ks->passopen(s, "another volume", KATPW);
	t.assert(d == nil, "another volume");
	(d, err) = ks->passopen(s, VOL, "");
	t.assert(d == nil && err != nil, "no password: " + err);
	(d, err) = ks->recover(s, VOL, KATKEY);
	t.assert(d == nil, "not a recovery key's slot");
	(d, err) = ks->open(s, VOL, nil, 1000);
	t.assert(d == nil, "nor a device's");

	# a changed character in each field it has: no slot, or not opened
	(nil, f) := sys->tokenize(KATPASS, " ");
	off := 0;
	n := 0;
	for(i := 0; f != nil; f = tl f){
		w := hd f;
		at := off + len w - 1;
		if(i == 7)
			at = off;	# 200000 to 100000: fewer iterations, another key
		x := KATPASS;
		if(x[at] == '1')
			x[at] = '2';
		else
			x[at] = '1';
		ps := Slot.parse(x);
		if(ps != nil){
			(d, nil) = ks->passopen(ps, VOL, KATPW);
			t.assert(d == nil, sys->sprint("field %d changed: not opened", i));
			n++;
		}
		off += len w + 1;
		i++;
	}
	t.assert(n >= 4, sys->sprint("%d changed slots were still slots", n));

	# iterations that are none: refused before any are done
	for(l := "0" :: "1" :: "99999" :: "5000001" :: "20000000000" :: "0200000" :: "200000x" :: "-" :: "2e5" :: nil; l != nil; l = tl l){
		x := KATPASS[0:len "slot login password 1900000000 nopin - "] + hd l + KATPASS[len "slot login password 1900000000 nopin - 200000":];
		t.assert(Slot.parse(x) == nil, "no slot with iterations " + hd l);
	}
	t.assert(Slot.parse("slot login password 1900000000 pin" + KATPASS[len "slot login password 1900000000 nopin":]) == nil, "a password slot takes no PIN");

	(s, err) = ks->password(VOL, "mine", "pass word", secret());
	t.assertnil(err, "a slot made");
	t.assertseq(s.kind, "password", "its kind");
	t.assertseq(s.cred, string Keyslot->Passiter, "its iterations");
	s2 := Slot.parse(s.text());
	t.assert(s2 != nil, "read back");
	(d, err) = ks->passopen(s2, VOL, "pass word");
	t.assertnil(err, "opened");
	t.assert(same(d, secret()), "with the secret");
	(d, err) = ks->passopen(s2, VOL, "pass ward");
	t.assert(d == nil, "not by another");
	(s3, nil) := ks->password(VOL, "mine", "pass word", secret());
	t.assert(s3 != nil && s3.text() != s.text(), "the same password twice, two slots");
	(s, err) = ks->password(VOL, "short", "1234567", secret());
	t.assert(s == nil && err != nil, "a password of 7 characters: " + err);
	(s, err) = ks->password(VOL, "a\nb", "12345678", secret());
	t.assert(s == nil && err != nil, "a name with a line in it");
}

testRecovery(t: ref T)
{
	(a, ta, err) := ks->recovery(VOL, "a", secret());
	t.assertnil(err, "made");
	(b, tb, nil) := ks->recovery(VOL, "b", secret());
	t.assertsne(ta, tb, "each its own key");
	(d, nil) := ks->recover(a, VOL, ta);
	t.assert(same(d, secret()), "opens");
	(d, err) = ks->recover(a, VOL, tb);
	t.assert(d == nil && has(err, "not that recovery key's"), "another slot's key does not: " + err);
	(d, nil) = ks->recover(b, "0123456789abcdee", tb);
	t.assert(d == nil, "nor its own for another volume");
	slip := ta;
	if(slip[0] == '1')
		slip[0] = '2';
	else
		slip[0] = '1';
	(d, err) = ks->recover(a, VOL, slip);
	t.assert(d == nil && has(err, "not copied right"), "a slip is said to be one: " + err);
	spaced := "";
	for(i := 0; i < len ta; i++)
		if(ta[i] == '-')
			spaced += " ";
		else
			spaced[len spaced] = ta[i];
	(d, nil) = ks->recover(a, VOL, spaced + "\n");
	t.assert(same(d, secret()), "typed with blanks");
	for(l := nil :: "" :: "0" :: "hello" :: ta[1:] :: ta + "00" :: nil; l != nil; l = tl l){
		(d, err) = ks->recover(a, VOL, hd l);
		t.assert(d == nil && err != nil, "refused: " + hd l);
	}
	(nil, nil, err) = ks->recovery(VOL, "c", array[31] of byte);
	t.assertnotnil(err, "a secret of another size");
}

testDevice(t: ref T)
{
	dir := fake(t, "fk1", "touch", "one");
	other := fake(t, "fk2", "touch", "two");
	(s, err) := ks->device(VOL, "yubi key", dir, secret(), nil, 5000);
	t.assertnil(err, "made");
	s = Slot.parse(s.text());
	t.assert(s != nil && !s.pin, "read back, with no PIN");
	d: array of byte;
	(d, err) = ks->open(s, VOL, nil, 5000);
	t.assertnil(err, "opened");
	t.assert(same(d, secret()), "the secret");
	(d, nil) = ks->open(s, "another", nil, 5000);
	t.assert(d == nil, "not for another volume");
	s.dir = other;
	(d, err) = ks->open(s, VOL, nil, 5000);
	t.assert(d == nil && has(err, "NO_CREDENTIALS"), "another key: " + err);
	s.dir = "/tmp/nosuchkey";
	(d, err) = ks->open(s, VOL, nil, 5000);
	t.assert(d == nil && err != nil, "none: " + err);
	(d, err) = ks->recover(s, VOL, KATKEY);
	t.assert(d == nil && err != nil, "a recovery key does not open it");
}

testPin(t: ref T)
{
	dir := fake(t, "fk3", "123456", "three");
	(s, err) := ks->device(VOL, "p", dir, secret(), "654321", 5000);
	t.assert(s == nil && has(err, "PIN_INVALID"), "enrolled with a wrong PIN: " + err);
	(s, err) = ks->device(VOL, "p", dir, secret(), "123456", 5000);
	t.assertnil(err, "made");
	t.assert(s.pin, "it says it wants one");
	d: array of byte;
	(d, err) = ks->open(s, VOL, nil, 5000);
	t.assert(d == nil && has(err, "needs the device's PIN"), "none given: " + err);
	(d, err) = ks->open(s, VOL, "000000", 5000);
	t.assert(d == nil && has(err, "PIN_INVALID"), "wrong: " + err);
	(d, nil) = ks->open(s, VOL, "123456", 5000);
	t.assert(same(d, secret()), "right");
	t.assert(!has(s.text(), "123456"), "and the PIN is not in the slot");
}

nprogs(): int
{
	fd := sys->open("/prog", Sys->OREAD);
	n := 0;
	while((m := sys->dirread(fd)).t0 > 0)
		n += m.t0;
	return n;
}

testNobody(t: ref T)
{
	dir := fake(t, "fk4", "hang", "four");
	before := nprogs();
	start := sys->millisec();
	(s, err) := ks->device(VOL, "h", dir, secret(), nil, 300);
	t.assert(s == nil && has(err, "no answer in 1 seconds"), "given up: " + err);
	t.assert(sys->millisec()-start < 5000, "in time");
	for(i := 0; i < 20 && nprogs() > before; i++)
		sys->sleep(100);
	t.assert(nprogs() <= before, "and nothing left waiting");
}

# each character of a slot changed: it is no slot, or does not open
testChanged(t: ref T)
{
	n := 0;
	for(i := 0; i < len KATRECOVERY; i++){
		x := KATRECOVERY;
		if(x[i] == '0')
			x[i] = '1';
		else
			x[i] = '0';
		s := Slot.parse(x);
		if(s == nil)
			continue;
		(d, nil) := ks->recover(s, VOL, KATKEY);
		if(d != nil)
			t.error(sys->sprint("opened with character %d changed", i));
		n++;
	}
	t.assert(n > 100, sys->sprint("%d were still slots", n));
	for(l := "" :: "slot" :: KATRECOVERY[0:len KATRECOVERY-2] :: KATRECOVERY + " x" ::
	    "slot a b 1 nopin - - - 00 00" :: "slot '" :: nil; l != nil; l = tl l)
		t.assert(Slot.parse(hd l) == nil, "no slot: " + hd l);
	bad := "a\nb" :: "" :: "a\u0085" :: nil;
	for(; bad != nil; bad = tl bad){
		(s, nil, err) := ks->recovery(VOL, hd bad, secret());
		t.assert(s == nil && err != nil, "a name with a line in it, or none");
	}
	(s, err) := ks->device(VOL, "a", "mnt/2fa", secret(), nil, 1000);
	t.assert(s == nil && err != nil, "a directory not from /: " + err);
}

# sealed to a public key: Python opens one too (tests/host/venti_seal_test.sh)
testSeal(t: ref T)
{
	(pk, sk) := kr->mlkem1024_keygen();
	(nil, other) := kr->mlkem1024_keygen();
	for(n := 0; n < 5000; n = n*7+1){
		d := array[n] of {* => byte n};
		(c, err) := ks->seal(pk, "what", d);
		t.assertnil(err, "sealed");
		t.asserteq(len c, Keyring->MLKEM1024_CTLEN+n+16, "its size");
		(p, e) := ks->unseal(sk, "what", c);
		t.assert(e == nil && same(p, d), sys->sprint("%d bytes opened", n));
	}
	(c, nil) := ks->seal(pk, "what", secret());
	(c2, nil) := ks->seal(pk, "what", secret());
	t.assert(!same(c, c2), "twice is not the same");
	(p, e) := ks->unseal(sk, "whit", c);
	t.assert(p == nil && e != nil, "not as something else");
	(p, e) = ks->unseal(other, "what", c);
	t.assert(p == nil && e != nil, "not by another key: " + e);
	for(i := 0; i < len c; i += 13){
		c[i] ^= byte 4;
		(p, nil) = ks->unseal(sk, "what", c);
		if(p != nil)
			t.error(sys->sprint("opened with byte %d changed", i));
		c[i] ^= byte 4;
	}
	for(l := 0 :: 1 :: 1568 :: 1583 :: len c-1 :: nil; l != nil; l = tl l){
		(p, e) = ks->unseal(sk, "what", c[0:hd l]);
		t.assert(p == nil && e != nil, "cut short");
	}
	(p, e) = ks->unseal(sk[1:], "what", c);
	t.assert(p == nil && e != nil, "a private key that is none: " + e);
	(p, e) = ks->seal(pk[1:], "what", c);
	t.assert(p == nil && e != nil, "a public key that is none: " + e);
	(p, e) = ks->seal(array[len pk] of {* => byte 255}, "what", c);
	t.assert(p == nil && e != nil, "nor one of its size: " + e);
}

sealfile(pkf, out: string)
{
	pk := array[Keyring->MLKEM1024_PKLEN] of byte;
	if(sys->readn(sys->open(pkf, Sys->OREAD), pk, len pk) != len pk)
		raise "fail:public key";
	(c, err) := ks->seal(pk, "a test", array of byte "sealed for Python");
	if(err != nil)
		raise "fail:" + err;
	sys->write(sys->create(out, Sys->OWRITE, 8r600), c, len c);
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
	sys->pctl(Sys->NEWPGRP|Sys->FORKNS, nil);
	ks = load Keyslot Keyslot->PATH;
	if(ks == nil || (err := ks->init()) != nil){
		sys->fprint(sys->fildes(2), "keyslot: %s %r\n", err);
		raise "fail:cannot load keyslot";
	}
	kr = load Keyring Keyring->PATH;
	if(len args == 4 && hd tl args == "-seal"){
		sealfile(hd tl tl args, hd tl tl tl args);
		return;
	}
	run("Known", testKnown);
	run("Seal", testSeal);
	run("Recovery", testRecovery);
	run("Password", testPassword);
	run("Device", testDevice);
	run("Pin", testPin);
	run("Nobody", testNobody);
	run("Changed", testChanged);
	for(l := "katkey" :: "fk1" :: "fk2" :: "fk3" :: "fk4" :: nil; l != nil; l = tl l){
		sys->unmount(nil, "/tmp/" + hd l);
		sys->remove("/tmp/" + hd l);
	}
	n := testing->summary(passed, failed, skipped);
	fd := sys->open("/prog/" + string sys->pctl(0, nil) + "/ctl", Sys->OWRITE);
	if(fd != nil)
		sys->fprint(fd, "killgrp");
	if(n > 0)
		raise "fail:tests failed";
}
