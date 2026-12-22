implement TlsgroupTest;

#
# The TLS key-exchange groups (tlsgroup.m), each a module of its own in
# /dis/lib/crypt/group, as tls.b loads them: for every one that is
# there, a client's keygen, a server's answer and the client's finish
# give both sides one secret of the group's length; the shares are the
# lengths the module says; a share of the wrong length, one of all
# zeros, a point not on the curve (the P-curves, alone and in the CNSA
# hybrid) and an X25519 point of small order are refused by answer and
# by finish; two keys are not one.
#

include "sys.m";
	sys: Sys;

include "legacy.m";

include "draw.m";

include "readdir.m";

include "tlsgroup.m";

include "testing.m";
	testing: Testing;
	T: import testing;

TlsgroupTest: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/tlsgroup_test.b";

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

# What is known of each group: its secret's length, and where in a
# client's and a server's share there is a SEC1 point (-1: none) or an
# X25519 key (-1: none)
Known: adt {
	id:	int;
	name:	string;
	secretlen:	int;
	ptlen:	int;	# a point's length, at offset 0 of either share; 0: none
	cx, sx:	int;	# offset of the X25519 key in a client's and a server's share; -1: none
};

known := array[] of {
	Known(16r001D, "x25519", 32, 0, 0, 0),
	Known(16r0017, "secp256r1", 32, 65, -1, -1),
	Known(16r0018, "secp384r1", 48, 97, -1, -1),
	Known(16r11EC, "x25519mlkem768", 32 + 32, 0, 1184, 1088),
	Known(16r11ED, "secp384r1mlkem1024", 48 + 32, 97, -1, -1),
};

Piece: adt {
	name:	string;
	m:	Tlsgroup;
	k:	ref Known;	# nil: a group this test knows nothing of
};

pieces: list of ref Piece;

loadpieces(): string
{
	readdir := load Readdir Readdir->PATH;
	if(readdir == nil)
		return sys->sprint("cannot load Readdir: %r");
	(dirs, nil) := readdir->init(Tlsgroup->DIR, Readdir->NAME|Readdir->COMPACT);
	for(i := len dirs - 1; i >= 0; i--) {
		n := dirs[i].name;
		if(len n <= 4 || n[len n-4:] != ".dis")
			continue;
		m := load Tlsgroup Tlsgroup->DIR + "/" + n;
		if(m == nil)
			return sys->sprint("cannot load %s/%s: %r", Tlsgroup->DIR, n);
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

# every group the tree builds is there, under its own name and id
testPresent(t: ref T)
{
	for(j := 0; j < len known; j++) {
		found := 0;
		for(l := pieces; l != nil; l = tl l)
			if((hd l).name == known[j].name) {
				found = 1;
				t.asserteq((hd l).m->id(), known[j].id, known[j].name + ": its id");
			}
		t.assert(found, known[j].name + " is in " + Tlsgroup->DIR);
	}
}

# both sides have one secret
testAgree(t: ref T)
{
	for(l := pieces; l != nil; l = tl l) {
		p := hd l;
		m := p.m;
		for(i := 0; i < 4; i++) {
			(priv, cshare) := m->keygen();
			if(priv == nil || cshare == nil) {
				t.error(p.name + ": keygen gave nothing");
				break;
			}
			t.asserteq(len cshare, m->clientlen(), p.name + ": a client's share is clientlen");
			(sshare, ssecret) := m->answer(cshare);
			if(sshare == nil || ssecret == nil) {
				t.error(p.name + ": answer refused a share keygen made");
				break;
			}
			t.asserteq(len sshare, m->serverlen(), p.name + ": a server's share is serverlen");
			csecret := m->finish(priv, sshare);
			t.assert(csecret != nil, p.name + ": finish took the server's share");
			t.assert(eq(csecret, ssecret), p.name + ": client and server have the same secret");
			if(p.k != nil)
				t.asserteq(len ssecret, p.k.secretlen, p.name + ": the secret's length");
			else
				t.log(sys->sprint("%s (0x%04x): not a group this test knows; secret %d bytes", p.name, m->id(), len ssecret));
			z := 0;
			for(j := 0; j < len ssecret; j++)
				z |= int ssecret[j];
			t.assert(z != 0, p.name + ": the secret is not zeros");
		}
	}
}

refused(t: ref T, p: ref Piece, priv, cshare, sshare: array of byte, what: string)
{
	if(cshare != nil || sshare == nil) {
		(a, b) := p.m->answer(cshare);
		t.assert(a == nil && b == nil, p.name + ": answer refuses " + what);
	}
	if(sshare != nil || cshare == nil)
		t.assert(p.m->finish(priv, sshare) == nil, p.name + ": finish refuses " + what);
}

# a key and both shares of an exchange that works
exchange(t: ref T, p: ref Piece): (array of byte, array of byte, array of byte)
{
	(priv, cshare) := p.m->keygen();
	if(priv == nil || cshare == nil)
		t.fatal(p.name + ": keygen gave nothing");
	(sshare, nil) := p.m->answer(cshare);
	if(sshare == nil)
		t.fatal(p.name + ": answer refused a share keygen made");
	return (priv, cshare, sshare);
}

testWrongLength(t: ref T)
{
	for(l := pieces; l != nil; l = tl l) {
		p := hd l;
		(priv, cshare, sshare) := exchange(t, p);
		refused(t, p, priv, nil, nil, "no share");
		refused(t, p, priv, cshare[0:0], sshare[0:0], "an empty share");
		refused(t, p, priv, cshare[0:len cshare-1], sshare[0:len sshare-1], "a share a byte short");
		long := array[len cshare + 1] of {* => byte 0};
		long[0:] = cshare;
		refused(t, p, priv, long, nil, "a client's share a byte long");
		long = array[len sshare + 1] of {* => byte 0};
		long[0:] = sshare;
		refused(t, p, priv, nil, long, "a server's share a byte long");
		if(len cshare != len sshare) {
			# each side's share is not the other's
			refused(t, p, priv, sshare, cshare, "the other side's share");
		}
		t.assert(p.m->finish(nil, sshare) == nil, p.name + ": finish refuses no private value");
		t.assert(p.m->finish(priv[0:len priv-1], sshare) == nil, p.name + ": finish refuses a private value a byte short");
		# and the exchange still works
		t.assert(p.m->finish(priv, sshare) != nil, p.name + ": the share itself is taken");
	}
}

testZeros(t: ref T)
{
	for(l := pieces; l != nil; l = tl l) {
		p := hd l;
		(priv, nil, nil) := exchange(t, p);
		refused(t, p, priv, array[p.m->clientlen()] of {* => byte 0},
			array[p.m->serverlen()] of {* => byte 0}, "a share of zeros");
	}
}

# A point with one bit of y changed is not on the curve: for its x
# there are y and -y alone, of different parity (the prime is odd), and
# bit 1 changes y and keeps its parity.
testOffCurve(t: ref T)
{
	n := 0;
	for(l := pieces; l != nil; l = tl l) {
		p := hd l;
		if(p.k == nil || p.k.ptlen == 0)
			continue;
		n++;
		(priv, cshare, sshare) := exchange(t, p);
		cbad := copy(cshare);
		cbad[p.k.ptlen-1] ^= byte 2;
		sbad := copy(sshare);
		sbad[p.k.ptlen-1] ^= byte 2;
		refused(t, p, priv, cbad, sbad, "a point not on the curve");
		# not uncompressed (0x04): a compressed point's mark
		cbad = copy(cshare);
		cbad[0] = byte 2;
		sbad = copy(sshare);
		sbad[0] = byte 2;
		refused(t, p, priv, cbad, sbad, "a point that is not uncompressed");
		t.assert(p.m->finish(priv, sshare) != nil, p.name + ": the point itself is taken");
	}
	if(n == 0)
		t.skip("no P-curve group is there");
}

# X25519's points of small order give a secret of zeros, which anyone
# knows (RFC 7748 6.1, RFC 8446 7.4.2): u = 1, and u = p-1 (order 2)
testSmallOrder(t: ref T)
{
	n := 0;
	for(l := pieces; l != nil; l = tl l) {
		p := hd l;
		if(p.k == nil || p.k.cx < 0)
			continue;
		n++;
		(priv, cshare, sshare) := exchange(t, p);
		one := array[32] of {* => byte 0};
		one[0] = byte 1;
		pm1 := array[32] of {* => byte 16rFF};	# 2^255 - 19 - 1, little-endian
		pm1[0] = byte 16rEC;
		pm1[31] = byte 16r7F;
		pts := array[] of {one, pm1};
		for(i := 0; i < len pts; i++) {
			cbad := copy(cshare);
			cbad[p.k.cx:] = pts[i];
			sbad := copy(sshare);
			sbad[p.k.sx:] = pts[i];
			refused(t, p, priv, cbad, sbad, sys->sprint("an X25519 point of small order (%d)", i));
		}
	}
	if(n == 0)
		t.skip("no X25519 group is there");
}

testFresh(t: ref T)
{
	for(l := pieces; l != nil; l = tl l) {
		p := hd l;
		(priv1, share1) := p.m->keygen();
		(priv2, share2) := p.m->keygen();
		if(priv1 == nil || priv2 == nil)
			t.fatal(p.name + ": keygen gave nothing");
		t.assert(!eq(share1, share2), p.name + ": two keygens, two shares");
		t.assert(!eq(priv1, priv2), p.name + ": two keygens, two private values");
		# a server's answers to one share differ too
		(s1, k1) := p.m->answer(share1);
		(s2, k2) := p.m->answer(share1);
		t.assert(s1 != nil && s2 != nil && !eq(s1, s2), p.name + ": two answers, two shares");
		t.assert(k1 != nil && k2 != nil && !eq(k1, k2), p.name + ": two answers, two secrets");
		# and one client's key does not finish another's exchange alike
		t.assert(!eq(p.m->finish(priv2, s1), k1), p.name + ": another key gets another secret");
	}
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	# every piece, as an exception has them (legacy(2)): a bare
	# emulator is in the core
	legacy := load Legacy Legacy->PATH;
	if(legacy == nil || (lerr := legacy->bind()) != nil)
		raise sys->sprint("fail:legacy pieces: %s: %r", lerr);
	testing = load Testing Testing->PATH;
	if(testing == nil) {
		sys->fprint(sys->fildes(2), "cannot load testing module: %r\n");
		raise "fail:cannot load testing";
	}
	testing->init();
	for(a := args; a != nil; a = tl a)
		if(hd a == "-v")
			testing->verbose(1);

	e := loadpieces();
	if(e != nil) {
		sys->fprint(sys->fildes(2), "tlsgroup_test: %s\n", e);
		raise "fail:cannot load the groups";
	}

	run("Present", testPresent);
	run("Agree", testAgree);
	run("WrongLength", testWrongLength);
	run("Zeros", testZeros);
	run("OffCurve", testOffCurve);
	run("SmallOrder", testSmallOrder);
	run("Fresh", testFresh);

	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
