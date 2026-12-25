implement NsModelTest;

#
# The name space against a model of it.  A small tree of directories is
# bound and unbound at random (before, after, instead of, with and
# without leave to create), unions bound onto unions and onto themselves
# among them; after each step every path must reach what the model says:
# the same directories in the same order, each name found in the first
# that has it, and a file made in the first that may be made in.
#
# What a program is confined to is made of nothing but these.
#
# nsmodel_test [-v] [-n steps] [-s seed]
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "rand.m";
	rand: Rand;

include "testing.m";
	testing: Testing;
	T: import testing;

NsModelTest: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/nsmodel_test.b";
Ndir: con 5;
Maxunion: con 12;	# a union is not made longer than this

passed := 0;
failed := 0;
skipped := 0;
steps := 300;
seed := 1;
D: string;
asker: chan of (string, chan of string);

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

# A directory as it is on the file server, and what is mounted on it
Node: adt
{
	id:	int;
	path:	string;		# on the server
	names:	list of string;	# its files
	kids:	cyclic list of (string, ref Node);
	mnt:	cyclic list of ref Mnt;	# nil if nothing is mounted here
};

Mnt: adt
{
	n:	cyclic ref Node;
	create:	int;
};

nodes: array of ref Node;
root: ref Node;

mknode(path: string, id: int): ref Node
{
	return ref Node(id, path, nil, nil, nil);
}

# the directories a path's last element stands for, in order
across(n: ref Node): list of ref Mnt
{
	if(n.mnt != nil)
		return n.mnt;
	return ref Mnt(n, 1) :: nil;
}

child(n: ref Node, name: string): ref Node
{
	for(l := n.kids; l != nil; l = tl l)
		if((hd l).t0 == name)
			return (hd l).t1;
	return nil;
}

# the directory at path, what is mounted on it not looked at
resolve(path: string): ref Node
{
	(nil, f) := sys->tokenize(path, "/");
	n := root;
	for(; f != nil; f = tl f){
		c: ref Node;
		for(l := across(n); l != nil && c == nil; l = tl l)
			c = child((hd l).n, hd f);
		if(c == nil)
			return nil;
		n = c;
	}
	return n;
}

rev(l: list of ref Mnt): list of ref Mnt
{
	r: list of ref Mnt;
	for(; l != nil; l = tl l)
		r = hd l :: r;
	return r;
}

join(a, b: list of ref Mnt): list of ref Mnt
{
	for(a = rev(a); a != nil; a = tl a)
		b = hd a :: b;
	return b;
}

# returns whether it is allowed
mbind(src, tgt: string, flag: int): int
{
	s := resolve(src);
	d := resolve(tgt);
	if(s == nil || d == nil)
		return 0;
	create := (flag & Sys->MCREATE) != 0;
	# leave to create is not given through a union, or where it was not
	if(create && s.mnt != nil && (tl s.mnt != nil || !(hd s.mnt).create))
		return 0;
	new: list of ref Mnt;
	for(l := across(s); l != nil; l = tl l)
		new = ref Mnt((hd l).n, 0) :: new;
	new = rev(new);
	(hd new).create = create;
	case flag & (Sys->MBEFORE|Sys->MAFTER) {
	Sys->MREPL =>
		d.mnt = new;
	Sys->MBEFORE =>
		d.mnt = join(new, old(d));
	Sys->MAFTER =>
		d.mnt = join(old(d), new);
	}
	return 1;
}

# a directory not mounted on is itself in its union, not to create in
old(d: ref Node): list of ref Mnt
{
	if(d.mnt != nil)
		return d.mnt;
	return ref Mnt(d, 0) :: nil;
}

munmount(src, tgt: string): int
{
	d := resolve(tgt);
	if(d == nil || d.mnt == nil)
		return 0;
	if(src == nil){
		d.mnt = nil;
		return 1;
	}
	s := resolve(src);
	if(s == nil)
		return 0;
	what := (hd across(s)).n;
	r: list of ref Mnt;
	found := 0;
	for(l := d.mnt; l != nil; l = tl l)
		if(!found && (hd l).n == what)
			found = 1;
		else
			r = hd l :: r;
	d.mnt = rev(r);
	return found;
}

# what a listing of the path is: every directory's names, each
# directory's sorted, as they are read from the server in any order
mlist(n: ref Node): string
{
	s := "";
	for(l := across(n); l != nil; l = tl l){
		names := (hd l).n.names;
		for(k := (hd l).n.kids; k != nil; k = tl k)
			names = (hd k).t0 :: names;
		s += "[" + sorted(names) + "]";
	}
	return s;
}

sorted(l: list of string): string
{
	a := array[len l] of string;
	for(i := 0; l != nil; l = tl l){
		for(j := i++; j > 0 && a[j-1] > hd l; j--)
			a[j] = a[j-1];
		a[j] = hd l;
	}
	s := "";
	for(i = 0; i < len a; i++){
		if(i > 0)
			s += " ";
		s += a[i];
	}
	return s;
}

# the listing of path as the kernel has it, its names taken in the
# groups the model expects
klist(path: string, n: ref Node): string
{
	fd := sys->open(D + path, Sys->OREAD);
	if(fd == nil)
		return sys->sprint("cannot open: %r");
	got: list of string;
	for(;;){
		(nd, d) := sys->dirread(fd);
		if(nd < 0)
			return sys->sprint("cannot read: %r");
		if(nd == 0)
			break;
		for(i := 0; i < nd; i++)
			got = d[i].name :: got;
	}
	r: list of string;
	for(; got != nil; got = tl got)
		r = hd got :: r;
	s := "";
	for(l := across(n); l != nil; l = tl l){
		c := len (hd l).n.names + len (hd l).n.kids;
		g: list of string;
		for(; c > 0 && r != nil; c--){
			g = hd r :: g;
			r = tl r;
		}
		s += "[" + sorted(g) + "]";
	}
	if(r != nil)
		s += " and " + sorted(r);
	return s;
}

readfile(f: string): string
{
	fd := sys->open(f, Sys->OREAD);
	if(fd == nil)
		return nil;
	buf := array[128] of byte;
	n := sys->read(fd, buf, len buf);
	if(n <= 0)
		return nil;
	return string buf[0:n];
}

mkfile(f, s: string): int
{
	fd := sys->create(f, Sys->OWRITE, 8r666);
	if(fd == nil)
		return -1;
	return sys->fprint(fd, "%s", s);
}

# every path there is, to three deep
paths(): list of string
{
	r: list of string;
	for(l := within("", 3); l != nil; l = tl l)
		r = hd l :: r;
	return r;
}

within(path: string, deep: int): list of string
{
	r := path :: nil;
	if(deep == 0)
		return r;
	n := resolve(path);
	seen: list of string;
	for(l := across(n); l != nil; l = tl l)
		for(k := (hd l).n.kids; k != nil; k = tl k){
			name := (hd k).t0;
			for(sl := seen; sl != nil; sl = tl sl)
				if(hd sl == name)
					break;
			if(sl != nil)
				continue;
			seen = name :: seen;
			for(w := within(path + "/" + name, deep-1); w != nil; w = tl w)
				r = hd w :: r;
		}
	return r;
}

some(l: list of string): string
{
	for(i := rand->rand(len l); i > 0; i--)
		l = tl l;
	return hd l;
}

check(t: ref T, what: string)
{
	for(l := paths(); l != nil; l = tl l){
		p := hd l;
		n := resolve(p);
		m := mlist(n);
		k := klist(p, n);
		if(m != k)
			t.fatal(sys->sprint("%s: %s is %s, not %s", what, p, k, m));
		# a name is that of the first directory that has it: each
		# has a file "id" saying which it is
		who := (hd across(n)).n;
		if((s := readfile(D + p + "/id")) != who.path)
			t.fatal(sys->sprint("%s: %s/id is %s's, not %s's", what, p, s, who.path));
	}
}

# asks a process that has the name space as it was at the start
plain(c: chan of (string, chan of string), pidc: chan of int)
{
	pidc <-= sys->pctl(Sys->FORKNS, nil);
	while(((f, r) := <-c).t1 != nil){
		s := readfile(f);
		sys->remove(f);
		r <-= s;
	}
}

testModel(t: ref T)
{
	rand->init(seed);
	# pids are alike in every emulator, and /tmp may be one for several
	D = sys->sprint("/tmp/nsmodel.%d.%bd", sys->pctl(Sys->FORKNS, nil), big readfile("/dev/time") % big 1000000000);
	nodes = array[1 + 3*Ndir] of ref Node;
	root = nodes[0] = mknode("/", 0);
	for(i := 0; i < Ndir; i++){
		name := sys->sprint("%c", 'a' + i);
		d := nodes[1 + 3*i] = mknode("/" + name, 1 + 3*i);
		root.kids = (name, d) :: root.kids;
		s := nodes[2 + 3*i] = mknode("/" + name + "/s", 2 + 3*i);
		u := nodes[3 + 3*i] = mknode("/" + name + "/" + name + name, 3 + 3*i);
		d.kids = ("s", s) :: (name + name, u) :: nil;
	}
	for(i = 0; i < len nodes; i++){
		n := nodes[i];
		if(sys->create(D + n.path, Sys->OREAD, Sys->DMDIR|8r777) == nil)
			t.fatal(sys->sprint("cannot make %s: %r", D + n.path));
		own := "f" + string i;
		if(mkfile(D + n.path + "/id", n.path) < 0 || mkfile(D + n.path + "/" + own, "x") < 0)
			t.fatal(sys->sprint("cannot write in %s: %r", D + n.path));
		n.names = "id" :: own :: nil;
	}
	asker = chan of (string, chan of string);
	pidc := chan of int;
	spawn plain(asker, pidc);
	<-pidc;

	check(t, "at the start");
	binds := refused := creates := 0;
	for(k := 1; k <= steps; k++){
		pl := paths();
		what: string;
		case rand->rand(8) {
		0 or 1 or 2 or 3 =>
			(src, tgt) := (some(pl), some(pl));
			if(tgt == "" && rand->rand(4) != 0)
				continue;	# the root seldom: it hides the rest
			flag := (array[] of {Sys->MREPL, Sys->MBEFORE, Sys->MAFTER})[rand->rand(3)];
			if(rand->rand(3) == 0)
				flag |= Sys->MCREATE;
			if(len across(resolve(src)) + len across(resolve(tgt)) > Maxunion)
				continue;
			what = sys->sprint("step %d: bind(%q, %q, %d)", k, src, tgt, flag);
			ok := sys->bind(D + src, D + tgt, flag) >= 0;
			e := sys->sprint("%r");
			if(ok != mbind(src, tgt, flag))
				t.fatal(sys->sprint("%s: done %d: %s", what, ok, e));
			if(ok)
				binds++;
			else
				refused++;
		4 or 5 =>
			tgt := some(pl);
			src := "";
			named := rand->rand(3) != 0;
			what = sys->sprint("step %d: unmount(nil, %q)", k, tgt);
			r: int;
			if(named){
				src = some(pl);
				what = sys->sprint("step %d: unmount(%q, %q)", k, src, tgt);
				r = sys->unmount(D + src, D + tgt);
			}else
				r = sys->unmount(nil, D + tgt);
			e := sys->sprint("%r");
			m: int;
			if(named){
				if(src == "")
					src = "/";
				m = munmount(src, tgt);
			}else
				m = munmount(nil, tgt);
			if((r >= 0) != m)
				t.fatal(sys->sprint("%s: done %d: %s", what, r >= 0, e));
		6 =>
			# a file made: in the first directory with leave
			p := some(pl);
			new := "new" + string k;
			where: ref Node;
			for(l := across(resolve(p)); l != nil && where == nil; l = tl l)
				if((hd l).create)
					where = (hd l).n;
			what = sys->sprint("step %d: create %s/%s", k, p, new);
			ok := mkfile(D + p + "/" + new, what) >= 0;
			e := sys->sprint("%r");
			if(ok != (where != nil))
				t.fatal(sys->sprint("%s: made %d: %s", what, ok, e));
			if(ok){
				creates++;
				rc := chan of string;
				asker <-= (D + where.path + "/" + new, rc);
				if(<-rc != what)
					t.fatal(sys->sprint("%s: not made in %s", what, where.path));
			}
		7 =>
			# all of it undone, now and then, or it is only one heap
			if(rand->rand(6) != 0)
				continue;
			what = sys->sprint("step %d: all unmounted", k);
			for(l := paths(); l != nil; l = tl l)
				if((n := resolve(hd l)) != nil && n.mnt != nil){
					if(sys->unmount(nil, D + hd l) < 0)
						t.fatal(sys->sprint("%s: %s: %r", what, hd l));
					n.mnt = nil;
				}
		}
		check(t, what);
	}
	t.log(sys->sprint("seed %d: %d binds, %d refused, %d files made", seed, binds, refused, creates));
}

clean(t: ref T)
{
	# from the name space the test began in
	for(i := len nodes - 1; i >= 0; i--){
		if(nodes[i] == nil)
			continue;
		p := D + nodes[i].path;
		sys->remove(p + "/id");
		sys->remove(p + "/f" + string i);
		if(sys->remove(p) < 0)
			t.error(sys->sprint("remove %s: %r", p));
	}
}

model(t: ref T, done: chan of int)
{
	{
		testModel(t);
	} exception {
	"*" =>
		t.failed = 1;
	}
	if(asker != nil)
		asker <-= (nil, nil);
	done <-= 1;
}

testNames(t: ref T)
{
	done := chan of int;
	spawn model(t, done);
	<-done;
	clean(t);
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
	testing->own();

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

	run("Model", testNames);

	testing->reap();
	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
