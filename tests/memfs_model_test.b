implement MemfsModelTest;

#
# memfs(4) through a mount, against a model of what a file store is:
# random creates, writes at any offset, truncations, lengths set, renames
# and removals, in a store small enough to fill.  After each, what a file
# holds, its length, its version and the room left are the model's.
#
# memfs_model_test [-v] [-n steps] [-s seed]
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "rand.m";
	rand: Rand;

include "testing.m";
	testing: Testing;
	T: import testing;

MemfsModelTest: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

Memfs: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/memfs_model_test.b";
MNT: con "/tmp/memfsmodel";
Blk: con 512;
Nblks: con 150;		# the store
Maxlen: con 40000;	# the longest file asked for

passed := 0;
failed := 0;
skipped := 0;
steps := 1500;
seed := 1;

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

File: adt
{
	name:	string;		# within MNT
	isdir:	int;
	append:	int;
	data:	array of byte;
	vers:	int;
};

files: list of ref File;

blocks(f: ref File): int
{
	n := (len f.data + Blk - 1) / Blk;
	if(n < 1)
		n = 1;
	return n;
}

room(): int
{
	n := Nblks;
	for(l := files; l != nil; l = tl l)
		n -= blocks(hd l);
	return n;
}

pick1(dirs: int): ref File
{
	n := 0;
	r: ref File;
	for(l := files; l != nil; l = tl l)
		if((hd l).isdir == dirs && rand->rand(++n) == 0)
			r = hd l;
	return r;
}

find(name: string): ref File
{
	for(l := files; l != nil; l = tl l)
		if((hd l).name == name)
			return hd l;
	return nil;
}

within(name, dir: string): int
{
	return len name > len dir && name[0:len dir] == dir && name[len dir] == '/';
}

kids(dir: string): int
{
	n := 0;
	for(l := files; l != nil; l = tl l)
		if(within((hd l).name, dir))
			n++;
	return n;
}

newname(): string
{
	n := "f" + string rand->rand(12);
	if(rand->rand(2) && (d := pick1(1)) != nil)
		n = d.name + "/" + n;
	return n;
}

# lengths and offsets near the ends of blocks more often than not
length(max: int): int
{
	n: int;
	if(rand->rand(2))
		n = rand->rand(max/Blk + 1)*Blk + rand->rand(3) - 1;
	else
		n = rand->rand(max);
	if(n < 0)
		n = 0;
	if(n > max)
		n = max;
	return n;
}

resize(a: array of byte, n: int): array of byte
{
	b := array[n] of {* => byte 0};
	if(len a < n)
		n = len a;
	b[0:] = a[0:n];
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

readall(name: string): array of byte
{
	fd := sys->open(name, Sys->OREAD);
	if(fd == nil)
		return nil;
	a := array[0] of byte;
	buf := array[8192] of byte;
	while((n := sys->read(fd, buf, 1 + rand->rand(len buf))) > 0){
		o := len a;
		a = resize(a, o+n);
		a[o:] = buf[0:n];
	}
	if(n < 0)
		return nil;
	return a;
}

# the file is the model's; changed says whether the step changed it
check(t: ref T, f: ref File, changed: int, what: string)
{
	(ok, d) := sys->stat(MNT + "/" + f.name);
	if(ok < 0){
		t.fatal(sys->sprint("%s: stat %s: %r", what, f.name));
		return;
	}
	if(d.length != big len f.data)
		t.fatal(sys->sprint("%s: %s is %bd bytes, not %d", what, f.name, d.length, len f.data));
	if(!same(readall(MNT + "/" + f.name), f.data))
		t.fatal(sys->sprint("%s: %s does not hold what was written", what, f.name));
	if(changed && d.qid.vers == f.vers)
		t.fatal(sys->sprint("%s: %s changed and its version did not (%d)", what, f.name, d.qid.vers));
	if(!changed && d.qid.vers != f.vers)
		t.fatal(sys->sprint("%s: %s did not change and its version did", what, f.name));
	f.vers = d.qid.vers;
}

vers(f: ref File)
{
	(ok, d) := sys->stat(MNT + "/" + f.name);
	if(ok >= 0)
		f.vers = d.qid.vers;
}

# every directory lists the files the model has in it, each once
checktree(t: ref T, what: string)
{
	n := listed(t, "", what);
	if(n != len files)
		t.fatal(sys->sprint("%s: %d files listed, not %d", what, n, len files));
}

listed(t: ref T, dir, what: string): int
{
	fd := sys->open(MNT + "/" + dir, Sys->OREAD);
	if(fd == nil){
		t.fatal(sys->sprint("%s: open directory %q: %r", what, dir));
		return 0;
	}
	n := 0;
	for(;;){
		(nd, d) := sys->dirread(fd);
		if(nd <= 0)
			break;
		for(i := 0; i < nd; i++){
			name := d[i].name;
			if(dir != nil)
				name = dir + "/" + name;
			f := find(name);
			if(f == nil || f.isdir != ((d[i].mode & Sys->DMDIR) != 0))
				t.fatal(sys->sprint("%s: %s listed, and is not there", what, name));
			n++;
			if(f.isdir)
				n += listed(t, name, what);
		}
	}
	return n;
}

step(t: ref T, k: int)
{
	what := "";
	case rand->rand(10) {
	0 or 1 =>	# create
		name := newname();
		if(find(name) != nil)
			return;
		perm := 8r666;
		f := ref File(name, 0, 0, array[0] of byte, 0);
		case rand->rand(6) {
		0 =>
			f.isdir = 1;
			perm = Sys->DMDIR|8r777;
		1 =>
			f.append = 1;
			perm |= Sys->DMAPPEND;
		}
		what = sys->sprint("step %d: create %s %uo", k, name, perm);
		mode := Sys->ORDWR;
		if(f.isdir)
			mode = Sys->OREAD;
		full := room() <= 0;
		fd := sys->create(MNT + "/" + name, mode, perm);
		if((fd == nil) != full){
			t.fatal(sys->sprint("%s: made %d with %d blocks left: %r", what, fd != nil, room()));
			return;
		}
		if(fd != nil){
			files = f :: files;
			vers(f);
		}
	2 or 3 or 4 =>	# write
		if((f := pick1(0)) == nil)
			return;
		n := length(8192);
		off := length(Maxlen - n);
		what = sys->sprint("step %d: write %d at %d of %s (%d bytes)", k, n, off, f.name, len f.data);
		buf := array[n] of byte;
		for(i := 0; i < n; i++)
			buf[i] = byte (1 + rand->rand(255));
		fd := sys->open(MNT + "/" + f.name, Sys->OWRITE);
		if(fd == nil){
			t.fatal(sys->sprint("%s: open: %r", what));
			return;
		}
		if(f.append)
			off = len f.data;
		g := ref *f;
		if(n > 0){
			if(off+n > len f.data)
				g.data = resize(f.data, off+n);
			else
				g.data = resize(f.data, len f.data);
			g.data[off:] = buf;
		}
		fits := blocks(g) - blocks(f) <= room();
		w := sys->pwrite(fd, buf, n, big off);
		if(!fits && w >= 0 || fits && w != n){
			t.fatal(sys->sprint("%s: wrote %d with %d blocks left: %r", what, w, room()));
			return;
		}
		if(fits)
			f.data = g.data;
		check(t, f, fits && n > 0, what);
	5 =>	# truncate by opening
		if((f := pick1(0)) == nil)
			return;
		what = sys->sprint("step %d: open %s to truncate (%d bytes)", k, f.name, len f.data);
		if(sys->open(MNT + "/" + f.name, Sys->ORDWR|Sys->OTRUNC) == nil)
			t.fatal(sys->sprint("%s: %r", what));
		if(!f.append)
			f.data = array[0] of byte;
		check(t, f, !f.append, what);
	6 =>	# a length set
		if((f := pick1(0)) == nil)
			return;
		n := length(Maxlen);
		what = sys->sprint("step %d: length of %s from %d to %d", k, f.name, len f.data, n);
		g := ref *f;
		g.data = resize(f.data, n);
		allowed := blocks(g) - blocks(f) <= room() && !(f.append && n < len f.data);
		d := sys->nulldir;
		d.length = big n;
		ok := sys->wstat(MNT + "/" + f.name, d) >= 0;
		if(ok != allowed){
			t.fatal(sys->sprint("%s: done %d with %d blocks left: %r", what, ok, room()));
			return;
		}
		was := len f.data;
		if(ok)
			f.data = g.data;
		check(t, f, ok && n != was, what);
	7 =>	# rename
		if((f := pick1(rand->rand(3) == 0)) == nil)
			return;
		dir := "";
		for(i := len f.name; i > 0; i--)
			if(f.name[i-1] == '/'){
				dir = f.name[0:i];
				break;
			}
		new := "f" + string rand->rand(12);
		what = sys->sprint("step %d: rename %s to %s", k, f.name, new);
		there := find(dir+new) != nil && dir+new != f.name;
		d := sys->nulldir;
		d.name = new;
		ok := sys->wstat(MNT + "/" + f.name, d) >= 0;
		if(ok == there){
			t.fatal(sys->sprint("%s: done %d: %r", what, ok));
			return;
		}
		if(ok){
			old := f.name;
			for(l := files; l != nil; l = tl l)
				if(within((hd l).name, old))
					(hd l).name = dir + new + (hd l).name[len old:];
			f.name = dir + new;
		}
		if(!f.isdir)
			check(t, f, 0, what);
	8 =>	# remove
		if((f := pick1(rand->rand(3) == 0)) == nil)
			return;
		what = sys->sprint("step %d: remove %s", k, f.name);
		busy := f.isdir && kids(f.name) > 0;
		ok := sys->remove(MNT + "/" + f.name) >= 0;
		if(ok == busy){
			t.fatal(sys->sprint("%s: done %d: %r", what, ok));
			return;
		}
		if(ok)
			drop(f);
	9 =>	# opened, removed by name, still read and written, then closed
		if((f := pick1(0)) == nil)
			return;
		what = sys->sprint("step %d: remove %s while open", k, f.name);
		fd := sys->open(MNT + "/" + f.name, Sys->ORDWR);
		if(fd == nil || sys->remove(MNT + "/" + f.name) < 0){
			t.fatal(sys->sprint("%s: %r", what));
			return;
		}
		buf := array[8192] of byte;
		n := sys->pread(fd, buf, len buf, big 0);
		m := len f.data;
		if(m > len buf)
			m = len buf;
		if(n != m || !same(buf[0:n], f.data[0:m]))
			t.fatal(sys->sprint("%s: read %d of %d bytes: %r", what, n, m));
		drop(f);
	}
	if(k % 50 == 0)
		checktree(t, what);
}

drop(f: ref File)
{
	nl: list of ref File;
	for(l := files; l != nil; l = tl l)
		if(hd l != f)
			nl = hd l :: nl;
	files = nl;
}

start(size: string): string
{
	m := load Memfs "/dis/memfs.dis";
	if(m == nil)
		return sys->sprint("cannot load memfs: %r");
	if(sys->stat(MNT).t0 < 0 && sys->create(MNT, Sys->OREAD, Sys->DMDIR|8r777) == nil)
		return sys->sprint("cannot make %s: %r", MNT);
	{
		m->init(nil, "memfs" :: "-m" :: size :: MNT :: nil);
	} exception e {
	"fail:*" =>
		return e;
	}
	return nil;
}

testModel(t: ref T)
{
	rand->init(seed);
	files = nil;
	if((e := start(string (Nblks*Blk))) != nil)
		t.fatal(e);
	for(k := 1; k <= steps; k++)
		step(t, k);
	checktree(t, "at the end");
	t.log(sys->sprint("seed %d: %d steps, %d files, %d blocks left", seed, steps, len files, room()));

	# everything removed, all the room is back, and is all there is
	while(files != nil){
		f := hd files;
		if(f.isdir && kids(f.name) > 0){
			files = append(tl files, f);
			continue;
		}
		if(sys->remove(MNT + "/" + f.name) < 0)
			t.fatal(sys->sprint("remove %s: %r", f.name));
		files = tl files;
	}
	fd := sys->create(MNT + "/all", Sys->ORDWR, 8r666);
	d := sys->nulldir;
	d.length = big (Nblks*Blk);
	if(fd == nil || sys->fwstat(fd, d) < 0)
		t.error(sys->sprint("a file of the store's size, the store empty: %r"));
	d.length++;
	if(sys->fwstat(fd, d) >= 0)
		t.error("a file longer than the store");
	fd = nil;
	sys->unmount(nil, MNT);
}

append(l: list of ref File, f: ref File): list of ref File
{
	if(l == nil)
		return f :: nil;
	return hd l :: append(tl l, f);
}

testExclusive(t: ref T)
{
	if((e := start("65536")) != nil)
		t.fatal(e);
	f := MNT + "/lock";
	fd := sys->create(f, Sys->ORDWR, Sys->DMEXCL|8r666);
	if(fd == nil)
		t.fatal(sys->sprint("create: %r"));
	(nil, d) := sys->fstat(fd);
	t.assert((d.qid.qtype & Sys->QTEXCL) != 0, "the qid says it is exclusive");
	t.assert(sys->open(f, Sys->OREAD) == nil, "not opened a second time");
	t.assert(sys->create(f, Sys->ORDWR, Sys->DMEXCL|8r666) == nil, "nor created over");
	fd = nil;
	fd = sys->open(f, Sys->ORDWR);
	t.assert(fd != nil, "opened once it is closed");
	fd = nil;
	sys->unmount(nil, MNT);
}

testModes(t: ref T)
{
	if((e := start("65536")) != nil)
		t.fatal(e);
	f := MNT + "/tmp";
	fd := sys->create(f, Sys->ORDWR, 8r666);
	sys->fprint(fd, "something");
	fd = nil;
	fd = sys->open(f, Sys->ORDWR|Sys->OTRUNC|Sys->ORCLOSE);
	if(fd == nil)
		t.fatal(sys->sprint("open to read and write, truncate and remove on close: %r"));
	(nil, d) := sys->fstat(fd);
	t.assert(d.length == big 0, "truncated");
	fd = nil;
	t.assert(sys->stat(f).t0 < 0, "removed when closed");
	sys->unmount(nil, MNT);
}

testDirVersion(t: ref T)
{
	if((e := start("65536")) != nil)
		t.fatal(e);
	v := dirvers();
	fd := sys->create(MNT + "/a", Sys->ORDWR, 8r666);
	t.assert((n := dirvers()) != v, "a create changes the directory's version");
	v = n;
	sys->fprint(fd, "x");
	fd = nil;
	t.assert(dirvers() == v, "a write to a file does not");
	d := sys->nulldir;
	d.name = "b";
	sys->wstat(MNT + "/a", d);
	t.assert((n = dirvers()) != v, "a rename does");
	v = n;
	sys->remove(MNT + "/b");
	t.assert(dirvers() != v, "a remove does");
	sys->unmount(nil, MNT);
}

dirvers(): int
{
	return sys->stat(MNT).t1.qid.vers;
}

testSize(t: ref T)
{
	bad := array[] of {"", "x", "10x", "-1", "0", "511", "2147483648", "99999999999999999999", " 1024"};
	for(i := 0; i < len bad; i++)
		if(start(bad[i]) == nil){
			t.error(sys->sprint("-m %q taken", bad[i]));
			sys->unmount(nil, MNT);
		}
	good := array[] of {"512", "2147483647"};
	for(i = 0; i < len good; i++)
		if((e := start(good[i])) != nil)
			t.error(sys->sprint("-m %q refused: %s", good[i], e));
		else
			sys->unmount(nil, MNT);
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
	sys->pctl(Sys->FORKNS, nil);

	for(a := args; a != nil; a = tl a)
		case hd a {
		"-v" =>
			testing->verbose(1);
		"-n" =>
			if(tl a != nil){
				a = tl a;
				steps = int hd a;
			}
		"-s" =>
			if(tl a != nil){
				a = tl a;
				seed = int hd a;
			}
		}

	run("Model", testModel);
	run("Exclusive", testExclusive);
	run("Modes", testModes);
	run("DirVersion", testDirVersion);
	run("Size", testSize);
	sys->remove(MNT);

	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
