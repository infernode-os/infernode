implement St;
include "sys.m"; sys: Sys;
include "draw.m";
include "keyring.m"; kr: Keyring;
include "encoding.m"; b64: Encoding;
include "v.m";
include "styx.m"; styx: Styx; Tmsg, Rmsg: import styx;
St: module { init: fn(nil: ref Draw->Context, args: list of string); };
Any: module { };
Cmd: module { init: fn(nil: ref Draw->Context, args: list of string); };
D: con "/tmp/s/";
pass, fail, raw: int;
rd(f: string): array of byte { fd := sys->open(f, Sys->OREAD); if(fd == nil) return nil; (nil, d) := sys->fstat(fd); b := array[int d.length] of byte; if(sys->readn(fd, b, len b) != len b) return nil; return b; }
wr(f: string, b: array of byte) { fd := sys->create(f, Sys->OWRITE, 8r644); if(fd == nil || sys->write(fd, b, len b) != len b) raise "fail:write " + f; }
op4(v: int): array of byte { return array[] of {byte (16rC0 | ((v>>24)&16r3F)), byte (v>>16), byte (v>>8), byte v}; }
# the signature goes in the slot dis(6) has for it; made by Keyring->sign
sign(sk: ref Keyring->SK, exp: int, b: array of byte): array of byte
{
	d := b[4:];
	h384 := array[Keyring->SHA384dlen] of byte; kr->sha384(d, len d, h384, nil); tx := "dis sha384 "; for(k := 0; k < len h384; k++) tx += sys->sprint("%.2x", int h384[k]);
	if(raw) tx = "release " + tx;
	c := kr->sign(sk, exp, kr->sha384(array of byte tx, len tx, nil, nil), "sha384");
	(nil, l) := sys->tokenize(kr->certtostr(c), "\n");
	last := ""; for(; l != nil; l = tl l) last = hd l;
	sig := b64->dec(last); o := array of byte sk.owner;
	h := array[12 + len o] of {* => byte 0};
	h[0] = byte 3; h[5] = byte (exp>>24); h[6] = byte (exp>>16); h[7] = byte (exp>>8); h[8] = byte exp;
	h[11] = byte len o; h[12:] = o;
	n := len h + len sig;
	r := array[8 + n + len d] of byte;
	r[0:] = op4(923426); r[4:] = op4(n); r[8:] = h; r[8+len h:] = sig; r[8+n:] = d;
	return r;
}
seq := 0;
loads(b: array of byte): (int, string) { f := D + "x" + string seq++ + ".dis"; wr(f, b); m := load Any f; e := ""; if(m == nil) e = sys->sprint("%r"); sys->remove(f); return (m != nil, e); }
want(what: string, b: array of byte, ok: int) { (r, e) := loads(b); check(what, r == ok, e); }
check(what: string, ok: int, e: string) { if(ok) pass++; else fail++; s := "FAIL"; if(ok) s = "pass"; sys->print("%s  %s  %s\n", s, what, e); }
cp(b: array of byte): array of byte { c := array[len b] of byte; c[0:] = b; return c; }
walk(d: string, l: list of string): list of string { fd := sys->open(d, Sys->OREAD); for(;;){ (n, a) := sys->dirread(fd); if(n <= 0) break; for(i := 0; i < n; i++) if(a[i].mode & Sys->DMDIR){ if(a[i].name != "tests") l = walk(d+"/"+a[i].name, l); } else if(len a[i].name > 4 && a[i].name[len a[i].name-4:] == ".dis") l = d+"/"+a[i].name :: l; } return l; }
child(f: string, c: chan of string) { m := load Any f; if(m == nil) c <-= sys->sprint("%r"); else c <-= "loaded"; }
init(nil: ref Draw->Context, nil: list of string)
{
	sys = load Sys Sys->PATH; kr = load Keyring Keyring->PATH; b64 = load Encoding Encoding->BASE64PATH;
	sk := kr->genSK("mldsa87", "test1", 0); bad := kr->genSK("mldsa87", "test1", 0); other := kr->genSK("mldsa87", "test2", 0);
	u := rd(D + "v1.dis"); u2 := rd(D + "v2.dis"); g := sign(sk, 0, u);
	rl := rd("/dis/relink.dis"); wr(D + "relink.dis", sign(sk, 0, rl));
	want("no keys set: an unsigned module loads, as today", u, 1);
	all := walk("/dis", nil); na := 0; for(l := all; l != nil; l = tl l) na++;
	sg := array[na] of array of byte; nm := array[na] of string; i := 0;
	t := sys->millisec(); for(l = all; l != nil; l = tl l){ nm[i] = hd l; sg[i] = sign(sk, 0, rd(hd l)); i++; }
	sys->print("signed %d modules in %d ms\n", na, sys->millisec()-t);
	for(i = 0; i < na; i++){ mk(D+"sdis"+nm[i][4:]); wr(D+"sdis"+nm[i][4:], sg[i]); }
	if(sys->bind(D+"sdis", "/dis", Sys->MREPL) < 0){ sys->print("bind %r\n"); return; }
	a, b, c: V;
	wr(D+"a.dis", g); wr(D+"b.dis", sign(sk, 0, u)); wr(D+"c.dis", sign(sk, 0, u));
	fd := sys->open("#Σ/signerkey", Sys->OWRITE);
	if(fd == nil){ sys->print("no sign device: %r\n"); return; }
	pk := array of byte kr->pktostr(kr->sktopk(sk));
	if(sys->write(fd, pk, len pk) != len pk){ sys->print("key: %r\n"); return; }
	want("keys set: a signed module loads", g, 1);
	want("unsigned module", u, 0);
	want("signed by another key with the same name", sign(bad, 0, u), 0);
	want("signed by a key not installed", sign(other, 0, u), 0);
	want("expired signature", sign(sk, 1000000000, u), 0);
	want("signature not yet expired", sign(sk, 2000000000, u), 1);
	want("factotum's expiry, 1", sign(sk, 1, u), 1);
	raw = 1; want("the key's signature on another kind of text", sign(sk, 0, u), 0); raw = 0;
	want("another module's signature", (array[len g] of byte)[0:0], 0);
	x := cp(sign(sk, 0, u2)); x = join(x[0:len x-(len u2-4)], u[4:]); want("one module's signature put on another", x, 0);
	want("old SHA-1/RSA algorithm number", set(g, 8, 2), 0);
	n := 0; for(i = 0; i < len g; i++){ (r, nil) := loads(set(g, i, int g[i] ^ 1)); n += r; }
	check(sys->sprint("each of %d bytes changed in turn: %d loaded", len g, n), n == 0, "");
	n = 0; for(i = 0; i < len g; i += 7){ (r, nil) := loads(g[0:i]); n += r; } check(sys->sprint("cut short at every 7th byte: %d loaded", n), n == 0, "");
	want("bytes added at the end", join(g, array[1] of {* => byte 0}), 0);
	# the disk changed after start
	wr(D+"late.dis", g); m := load Any D+"late.dis"; check("loaded, before the file is altered", m != nil, ""); m = nil;
	wr(D+"late.dis", set(g, len g-3, int g[len g-3]^1)); m = load Any D+"late.dis"; check("same file altered on disk, loaded again", m == nil, sys->sprint("%r"));
	ch := chan of string; wr(D+"un.dis", u); spawn child(D+"un.dis", ch); e := <-ch; check("a spawned process is held to it too: unsigned", e != "loaded", e);
	# a file server that says its file is one of the kernel's own (#/), which need no signature
	(fe, fn0) := forged(u); check("unsigned, from a server that says it is the kernel's", fe != "loaded", fe); check("  and the server was asked", fn0 > 0, "");
	(fe, fn0) = forged(g); check("signed, from that server", fe == "loaded", fe);
	# live replacement
	a = load V D+"a.dis"; b = load V D+"b.dis"; c = load V D+"c.dis";
	if(a == nil || b == nil || c == nil){ sys->print("cannot load victims %r\n"); return; }
	g2 := sign(sk, 0, u2);
	wr(D+"old.dis", g); wr(D+"oldb.dis", rd(D+"b.dis")); wr(D+"oldc.dis", rd(D+"c.dis"));
	wr(D+"a.dis", g2); wr(D+"b.dis", set(g2, len g2-3, int g2[len g2-3]^1)); wr(D+"c.dis", u2);
	wr(D+"in", array of byte (D+"a.dis "+D+"old.dis\n"+D+"b.dis "+D+"oldb.dis\n"+D+"c.dis "+D+"oldc.dis\n"));
	sys->print("before: %s %s %s\n", a->ver(), b->ver(), c->ver());
	r := load Cmd D+"relink.dis"; if(r == nil){ sys->print("relink: %r\n"); return; }
	done := chan of int; spawn runrelink(r, done); <-done;
	check("live swap to a signed module", (s := a->ver()) == "v2", s);
	check("live swap to a tampered module", (s = b->ver()) == "v1", "still "+s);
	check("live swap to an unsigned module", (s = c->ver()) == "v1", "still "+s);
	# a whole release
	n = 0; t = sys->millisec(); for(i = 0; i < na; i++){ (r1, e1) := loads(sg[i]); if(!r1){ n++; if(n < 5) sys->print("  %s: %s\n", nm[i], e1); } }
	check(sys->sprint("every module of the release, signed: %d of %d load (%d ms)", na-n, na, sys->millisec()-t), n == 0, "");
	n = 0; for(i = 0; i < na; i++){ q := sg[i]; (r1, nil) := loads(set(q, len q-1, int q[len q-1]^1)); n += r1; } check(sys->sprint("every module of the release, one byte changed: %d load", n), n == 0, "");
	# developers the owner trusts: allowed before the lock, by SHA-384, added after it
	dev := kr->genSK("mldsa87", "dev", 0); dk := array of byte kr->pktostr(kr->sktopk(dev)); nb := array of byte kr->pktostr(kr->sktopk(other));
	imp := kr->genSK("mldsa87", bad.owner, 0); ik := array of byte kr->pktostr(kr->sktopk(imp));
	check("keys to come are allowed", ctl("allow "+hex(dk)) > 0 && ctl("allow "+hex(ik)) > 0, sys->sprint("%r")); check("  by nothing but a hash", ctl("allow "+hex(dk)[1:]+"g") < 0 && ctl("allow") < 0 && ctl("keep") < 0, sys->sprint("%r"));
	# who can add a key
	cf := sys->open("#Σ/signerctl", Sys->OWRITE); lk := -1; if(cf != nil) lk = sys->write(cf, array of byte "lock", 4); check("the keys are locked, as the boot would", lk == 4, sys->sprint("%r"));
	ok := kr->pktostr(kr->sktopk(other)); fd = sys->open("#Σ/signerkey", Sys->OWRITE); k := -1; if(fd != nil) k = sys->write(fd, array of byte ok, len array of byte ok);
	check("a later program adds its own key", k < 0, sys->sprint("write gave %d", k));
	same := array of byte kr->pktostr(kr->sktopk(bad)); fd = sys->open("#Σ/signerkey", Sys->OWRITE); k = -1; if(fd != nil) k = sys->write(fd, same, len same); check("a later program replaces the key of the same name", k < 0, sys->sprint("%r"));
	want("  so what that key signed", sign(bad, 0, u), 0); want("  and a signed module still loads", g, 1);
	check("once locked, no other is allowed", ctl("allow "+hex(nb)) < 0 && addk(nb) < 0, sys->sprint("%r")); want("a developer's module, before their key", sign(dev, 0, u), 0);
	check("one allowed, of the name of a release's key", addk(ik) < 0, sys->sprint("%r")); want("  so what that one signed", sign(imp, 0, u), 0);
	check("one allowed is added", addk(dk) > 0, sys->sprint("%r")); want("  their module loads", sign(dev, 0, u), 1); want("  and one of theirs altered", set(sign(dev, 0, u), 4700, 255), 0); want("  and the release's still do", g, 1);
	check("  it is not replaced", addk(dk) < 0, sys->sprint("%r"));
	nc := chan of (int, string, int); wr(D+"late2.dis", g); k2 := array of byte kr->pktostr(kr->sktopk(other)); spawn nodev(k2, nc); (w, e2, ld) := <-nc;
	check("the same, once devices are given up (pctl nodevs)", w < 0, e2); check("  and it still loads signed modules", ld, "");
	sys->print("RESULT pass %d fail %d\n", pass, fail);
}
ctl(t: string): int { fd := sys->open("#Σ/signerctl", Sys->OWRITE); if(fd == nil) return -1; b := array of byte t; return sys->write(fd, b, len b); }
addk(b: array of byte): int { fd := sys->open("#Σ/signerkey", Sys->OWRITE); if(fd == nil) return -1; return sys->write(fd, b, len b); }
hex(b: array of byte): string { d := array[Keyring->SHA384dlen] of byte; kr->sha384(b, len b, d, nil); r := ""; for(i := 0; i < len d; i++) r += sys->sprint("%.2x", int d[i]); return r; }
mk(f: string) { for(i := len D; i < len f; i++) if(f[i] == '/') sys->create(f[0:i], Sys->OREAD, Sys->DMDIR|8r755); }
nodev(k: array of byte, c: chan of (int, string, int)) { sys->pctl(Sys->NODEVS, nil); fd := sys->open("#Σ/signerkey", Sys->OWRITE); n := -1; if(fd != nil) n = sys->write(fd, k, len k); e := sys->sprint("%r"); m := load Any D+"late2.dis"; c <-= (n, e, m != nil); }
runrelink(r: Cmd, done: chan of int) { sys->pctl(Sys->FORKFD, nil); fd := sys->open(D+"in", Sys->OREAD); sys->dup(fd.fd, 0); { r->init(nil, "relink" :: nil); } exception ex { "*" => sys->print("relink: %s\n", ex); } done <-= 1; }
set(b: array of byte, i, v: int): array of byte { c := cp(b); c[i] = byte v; return c; }
join(a, b: array of byte): array of byte { r := array[len a+len b] of byte; r[0:] = a; r[len a:] = b; return r; }
# one file, x.dis, and nothing else, by hand: styxservers(2) would not lie
forged(b: array of byte): (string, int)
{
	styx = load Styx Styx->PATH; if(styx == nil) return (sys->sprint("no styx: %r"), 0);
	styx->init();
	p := array[2] of ref Sys->FD; sys->pipe(p); n := array[1] of {* => 0};
	spawn lie(p[0], b, n); p[0] = nil;
	sys->create(D+"srv", Sys->OREAD, Sys->DMDIR|8r755);
	if(sys->mount(p[1], nil, D+"srv", Sys->MREPL, nil) < 0) return (sys->sprint("mount: %r"), 0);
	m := load Any D+"srv/x.dis"; e := "loaded"; if(m == nil) e = sys->sprint("%r");
	sys->unmount(nil, D+"srv");
	return (e, n[0]);
}
lie(fd: ref Sys->FD, b: array of byte, n: array of int)
{
	root := Sys->Qid(big 0, 0, Sys->QTDIR); file := Sys->Qid(big 1, 0, Sys->QTFILE); isx := array[4096] of {* => 0};
	while((t := Tmsg.read(fd, 65536)) != nil){
		r: ref Rmsg;
		pick m := t {
		Version => r = ref Rmsg.Version(m.tag, 8192, "9P2000");
		Attach => isx[m.fid % 4096] = 0; r = ref Rmsg.Attach(m.tag, root);
		Walk =>
			q := array[len m.names] of Sys->Qid; x := isx[m.fid % 4096];
			if(len q > 0){ q[0] = file; x = 1; }
			isx[m.newfid % 4096] = x; r = ref Rmsg.Walk(m.tag, q);
		Open => q := root; if(isx[m.fid % 4096]) q = file; r = ref Rmsg.Open(m.tag, q, 0);
		Stat =>
			d := sys->zerodir; d.name = "x.dis"; d.uid = d.gid = d.muid = "inferno"; d.qid = file; d.mode = 8r555; d.length = big len b;
			if(!isx[m.fid % 4096]){ d.name = "/"; d.qid = root; d.mode = Sys->DMDIR|8r555; d.length = big 0; }
			d.dtype = '/'; d.dev = 0; n[0]++;
			r = ref Rmsg.Stat(m.tag, d);
		Read =>
			o := int m.offset; c := m.count; if(o > len b) o = len b; if(c > len b - o) c = len b - o;
			r = ref Rmsg.Read(m.tag, b[o:o+c]);
		Clunk => r = ref Rmsg.Clunk(m.tag);
		Flush => r = ref Rmsg.Flush(m.tag);
		* => r = ref Rmsg.Error(t.tag, "no");
		}
		a := r.pack(); sys->write(fd, a, len a);
	}
}
