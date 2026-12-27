implement VacHostileTest;

#
# vac(2) on archives whose blocks are not what their places call for.  An
# archive read by its score is what its maker wrote, and the maker may be
# anyone: each damaged one here is a true archive, every block the block
# its score names, with sizes, depths, offsets and counts that are wrong.
# Reading one gives an error or the wrong bytes, never an exception:
# raised in vacfs(4) that left a mount that answered nobody.
#
#   Whole     the archive before damage lists and reads as it was made
#   Named     the fields that raised, one at a time
#   Damaged   random damage (-n archives, -s seed)
#   TooLong   a block longer than was asked for: refused by venti(2)
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "keyring.m";
	kr: Keyring;

include "venti.m";
	venti: Venti;
	Vmsg, Score, Session, Root, Entry: import venti;

include "vac.m";
	vac: Vac;
	Direntry, File, Sink, MSink, Vacdir, Vacfile: import vac;

include "daytime.m";

include "rand.m";
	rand: Rand;

include "testing.m";
	testing: Testing;
	T: import testing;

VacHostileTest: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/vac_hostile_test.b";

Bsize: con 1024;

passed := 0;
failed := 0;
skipped := 0;
rounds := 100;
seed := 0;

Block: adt {
	d:	array of byte;
	score:	Score;
};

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
		t.error("raised " + e);
	}
	if(testing->done(t))
		passed++;
	else if(t.skipped)
		skipped++;
	else
		failed++;
}

scoreof(d: array of byte): Score
{
	digest := array[Keyring->SHA384dlen] of byte;
	kr->sha384(d, len d, digest, nil);
	return Score(digest);
}

# A store of the blocks; what is written is sent on wc, and nil at a sync
store(fd: ref Sys->FD, blocks: list of ref Block, wc: chan of array of byte)
{
	b := array[1] of byte;
	while(sys->read(fd, b, 1) == 1 && b[0] != byte '\n')
		;
	v := array of byte "venti-384-test\n";
	sys->write(fd, v, len v);
	for(;;) {
		(m, err) := Vmsg.read(fd);
		if(m == nil || err != nil)
			break;
		r: ref Vmsg;
		pick t := m {
		Thello =>
			r = ref Vmsg.Rhello(0, t.tid, "test", 0, 0);
		Tread =>
			r = ref Vmsg.Rerror(0, t.tid, "no such block");
			if(t.score.eq(Score.zero()))
				r = ref Vmsg.Rread(0, t.tid, array[0] of byte);
			for(l := blocks; l != nil; l = tl l)
				if((hd l).score.eq(t.score))
					r = ref Vmsg.Rread(0, t.tid, (hd l).d);
		Twrite =>
			d := array[len t.data] of byte;
			d[0:] = t.data;
			if(wc != nil)
				wc <-= d;
			r = ref Vmsg.Rwrite(0, t.tid, scoreof(d));
		* =>
			r = ref Vmsg.Rsync(0, m.tid);
			if(wc != nil)
				wc <-= nil;	# all written
		}
		p := r.pack();
		if(p == nil || sys->write(fd, p, len p) != len p)
			break;
	}
}

session(blocks: list of ref Block, wc: chan of array of byte): ref Session
{
	p := array[2] of ref Sys->FD;
	if(sys->pipe(p) < 0)
		raise "fail:pipe";
	spawn store(p[1], blocks, wc);
	p[1] = nil;
	s := Session.new(p[0]);
	if(s == nil)
		raise "fail:session";
	return s;
}

collect(wc: chan of array of byte, done: chan of list of ref Block)
{
	l: list of ref Block;
	while((d := <-wc) != nil)
		l = ref Block(d, scoreof(d)) :: l;
	done <-= l;
}

content(n: int): array of byte
{
	d := array[n] of byte;
	for(i := 0; i < n; i++)
		d[i] = byte (i*7 + i/251 + 1);
	return d;
}

addfile(s: ref Session, name: string, n: int, sink: ref Sink, ms: ref MSink)
{
	f := File.new(s, Venti->Datatype, Bsize);
	d := content(n);
	for(o := 0; o < n; o += Bsize) {
		e := o+Bsize;
		if(e > n)
			e = n;
		f.write(d[o:e]);
	}
	de := Direntry.new();
	de.elem = name;
	de.uid = de.gid = de.mid = "u";
	de.mode = 8r644;
	de.entry = sink.add(f.finish());
	ms.add(de);
}

# files a and big (three levels of blocks), directory dir of many
sizes := array[] of {("a", 10), ("big", 40000), ("edge", 2*Bsize)};
Nmany: con 30;

make(): (Score, list of ref Block)
{
	wc := chan of array of byte;
	done := chan of list of ref Block;
	spawn collect(wc, done);
	s := session(nil, wc);
	sink := Sink.new(s, Bsize);
	ms := MSink.new(s, Bsize);
	for(i := 0; i < len sizes; i++) {
		(name, n) := sizes[i];
		addfile(s, name, n, sink, ms);
	}
	ds := Sink.new(s, Bsize);
	dms := MSink.new(s, Bsize);
	for(i = 0; i < Nmany; i++)
		addfile(s, sys->sprint("f%2.2d", i), i+1, ds, dms);
	de := Direntry.new();
	de.elem = "dir";
	de.uid = de.gid = de.mid = "u";
	de.mode = Vac->Modedir|8r755;
	de.entry = sink.add(ds.finish());
	de.mentry = sink.add(dms.finish());
	ms.add(de);

	e0 := sink.finish();
	e1 := ms.finish();
	top := Direntry.new();
	top.elem = "/";
	top.uid = top.gid = top.mid = "u";
	top.mode = Vac->Modedir|8r755;
	tms := MSink.new(s, Bsize);
	tms.add(top);
	e2 := tms.finish();
	td := array[3*Venti->Entrysize] of byte;
	td[0:] = e0.pack();
	td[Venti->Entrysize:] = e1.pack();
	td[2*Venti->Entrysize:] = e2.pack();
	(nil, tscore) := s.write(Venti->Dirtype, td);
	(nil, rscore) := s.write(Venti->Roottype, (ref Root(Venti->Rootversion, "/", "vac", tscore, Bsize, nil)).pack());
	s.sync();
	return (rscore, <-done);
}

find(d: array of byte, s: array of byte): int
{
Search:
	for(i := 0; i+len s <= len d; i++) {
		for(j := 0; j < len s; j++)
			if(d[i+j] != s[j])
				continue Search;
		return i;
	}
	return -1;
}

# blocks with the one whose score is old holding d instead, and every
# block that names it, and those that name them, naming the new
relink(blocks: list of ref Block, root, old: Score, d: array of byte): (Score, list of ref Block)
{
	new := scoreof(d);
	if(new.eq(old))
		return (root, blocks);
	r: list of ref Block;
	for(l := blocks; l != nil; l = tl l)
		if((hd l).score.eq(old))
			r = ref Block(d, new) :: r;
		else
			r = hd l :: r;
	if(root.eq(old))
		root = new;
	for(l = blocks; l != nil; l = tl l) {
		b := hd l;
		if(b.score.eq(old) || find(b.d, old.a) < 0)
			continue;
		nd := array[len b.d] of byte;
		nd[0:] = b.d;
		while((i := find(nd, old.a)) >= 0)
			nd[i:] = new.a;
		(root, r) = relink(r, root, b.score, nd);
	}
	return (root, r);
}

# All of an archive, as vacfs would be asked for it: "" or what was wrong
readall(root: Score, blocks: list of ref Block): string
{
	s := session(blocks, nil);
	{
		(vd, de, err) := vac->vdroot(s, root);
		if(err != nil)
			return err;
		if(de == nil)
			return "no direntry";
		return readdir(s, vd, 0);
	} exception e {
	"*" =>
		return "RAISED "+e;
	}
}

readdir(s: ref Session, vd: ref Vacdir, depth: int): string
{
	bad := "";
	for(n := 0; n < 200; n++) {
		(ok, de) := vd.readdir();
		if(ok < 0)
			return sys->sprint("readdir: %r");
		if(ok == 0)
			break;
		w := vd.walk(de.elem);
		if(w == nil)
			bad = sys->sprint("walk: %r");
		(e, me) := vd.open(de);
		if(e == nil) {
			bad = sys->sprint("open: %r");
			continue;
		}
		if(de.mode & Vac->Modedir) {
			if(depth < 3 && (b := readdir(s, Vacdir.new(s, e, me), depth+1)) != "")
				bad = b;
			continue;
		}
		f := Vacfile.new(s, e);
		buf := array[8192] of byte;
		offs := array[] of {big 0, big 1000, e.size-big 1, e.size, e.size/big 2, big 1<<40};
		for(i := 0; i < len offs; i++)
			if(f.pread(buf, len buf, offs[i]) < 0)
				bad = sys->sprint("read: %r");
	}
	return bad;
}

count(l: list of ref Block): int
{
	return len l;
}

testWhole(t: ref T)
{
	(root, blocks) := make();
	t.log(sys->sprint("%d blocks", count(blocks)));
	t.assertseq(readall(root, blocks), "", "the archive reads");
	s := session(blocks, nil);
	(vd, nil, err) := vac->vdroot(s, root);
	t.assertseq(err, nil, "its root");
	for(i := 0; i < len sizes; i++) {
		(name, n) := sizes[i];
		de := vd.walk(name);
		if(de == nil)
			t.fatal(name + sys->sprint(": %r"));
		(e, nil) := vd.open(de);
		buf := array[n+100] of byte;
		m := Vacfile.new(s, e).pread(buf, len buf, big 0);
		t.asserteq(m, n, name+"'s length");
		t.asserteq(find(buf[0:m], content(n)), 0, name+"'s bytes");
		t.asserteq(Vacfile.new(s, e).pread(buf, len buf, big -9), -1, "a negative offset");
	}
	de := vd.walk("dir");
	(e, me) := vd.open(de);
	dv := Vacdir.new(s, e, me);
	n := 0;
	while(dv.readdir().t0 > 0)
		n++;
	t.asserteq(n, Nmany, "dir's entries");
}

# the archive with the bytes at o of the block that top (0 the root block, 1 the
# three entries) is replaced
damage(which, o: int, v: array of byte, cut: int): string
{
	(root, blocks) := make();
	rb: ref Block;
	for(l := blocks; l != nil; l = tl l)
		if((hd l).score.eq(root))
			rb = hd l;
	b := rb;
	if(which == 1)
		for(l = blocks; l != nil; l = tl l)
			if((hd l).score.eq(Root.unpack(rb.d).score))
				b = hd l;
	d := array[len b.d] of byte;
	d[0:] = b.d;
	if(v != nil)
		d[o:] = v;
	if(cut >= 0)
		d = d[0:cut];
	(nroot, nblocks) := relink(blocks, root, b.score, d);
	return readall(nroot, nblocks);
}

testNamed(t: ref T)
{
	E: con Venti->Entrysize;
	z := array[] of {byte 0};
	cases := array[] of {
		("the root directory not active", damage(1, 8, z, -1)),
		("its metadata not active", damage(1, E+8, z, -1)),
		("the root's own not active", damage(1, 2*E+8, z, -1)),
		("a data size of none", damage(1, 2*E+6, array[] of {byte 0, byte 0}, -1)),
		("one entry", damage(1, 0, nil, E)),
		("no entries", damage(1, 0, nil, 0)),
		("an entry cut short", damage(1, 0, nil, E+5)),
		("a size the depth does not hold", damage(1, 14, array[] of {byte 16r40, byte 0, byte 0, byte 0, byte 0, byte 0}, -1)),
		("a size with its top bit set", damage(1, E+14, array[6] of {* => byte 16rff}, -1)),
		("a root block cut short", damage(0, 0, nil, 100)),
	};
	for(i := 0; i < len cases; i++) {
		(name, r) := cases[i];
		t.log(name+": "+r);
		t.assert(len r < 6 || r[0:6] != "RAISED", name+": "+r);
	}
}

testDamaged(t: ref T)
{
	(root, blocks) := make();
	a := array[len blocks] of ref Block;
	i := 0;
	for(l := blocks; l != nil; l = tl l)
		a[i++] = hd l;
	errs := slowest := 0;
	for(r := 0; r < rounds; r++) {
		b := a[rand->rand(len a)];
		if(len b.d == 0)
			continue;
		d := array[len b.d] of byte;
		d[0:] = b.d;
		for(k := 1+rand->rand(3); k > 0; k--) {
			o := rand->rand(len d);
			if(rand->rand(2))
				o = rand->rand(len d) % 80;	# where the numbers are
			if(o >= len d)
				continue;
			case rand->rand(4) {
			0 =>	d[o] = byte 0;
			1 =>	d[o] = byte 16rff;
			2 =>	d[o] ^= byte (1<<rand->rand(8));
			3 =>	d[o] = byte rand->rand(256);
			}
		}
		if(rand->rand(8) == 0)
			d = d[0:rand->rand(len d)];
		if(scoreof(d).eq(b.score))
			continue;
		(nroot, nblocks) := relink(blocks, root, b.score, d);
		t0 := sys->millisec();
		e := readall(nroot, nblocks);
		if((dt := sys->millisec()-t0) > slowest)
			slowest = dt;
		if(e != "")
			errs++;
		if(len e > 6 && e[0:6] == "RAISED") {
			t.error(sys->sprint("archive %d of seed %d: %s", r, seed, e));
			return;
		}
	}
	t.log(sys->sprint("%d archives, %d with errors, the slowest %d ms, seed %d", rounds, errs, slowest, seed));
	# about 13 in 100: most of it falls in what the files hold, which
	# is any bytes.  Named has the damage that must be noticed.
	t.assert(errs > 0, "damage is noticed");
}

testTooLong(t: ref T)
{
	d := content(500);
	s := session(ref Block(d, scoreof(d)) :: nil, nil);
	t.assert(s.read(scoreof(d), Venti->Datatype, 500) != nil, "a block of the size asked for");
	t.assert(s.read(scoreof(d), Venti->Datatype, 499) == nil, "one longer is refused");
	t.log(sys->sprint("%r"));
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	kr = load Keyring Keyring->PATH;
	rand = load Rand Rand->PATH;
	testing = load Testing Testing->PATH;
	if(testing == nil) {
		sys->fprint(sys->fildes(2), "cannot load testing module: %r\n");
		raise "fail:cannot load testing";
	}
	testing->init();
	daytime := load Daytime Daytime->PATH;
	if(daytime != nil)
		seed = daytime->now();
	for(a := args; a != nil; a = tl a)
		case hd a {
		"-v" =>	testing->verbose(1);
		"-n" =>	if(tl a != nil) {a = tl a; rounds = int hd a;}
		"-s" =>	if(tl a != nil) {a = tl a; seed = int hd a;}
		}
	rand->init(seed);
	venti = load Venti Venti->PATH;
	vac = load Vac Vac->PATH;
	if(venti == nil || vac == nil) {
		sys->fprint(sys->fildes(2), "cannot load venti or vac: %r\n");
		raise "fail:cannot load vac";
	}
	venti->init();
	vac->init();

	run("Whole", testWhole);
	run("Named", testNamed);
	run("Damaged", testDamaged);
	run("TooLong", testTooLong);

	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
