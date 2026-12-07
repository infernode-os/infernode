implement RootunionTest;

#
# rootunion(2), what boot grows the root with (the emulator's emuinit,
# the native kernel's osinit): a tree unioned after another, level by
# level, and an image's bridges (bridge(6)) unioned over its dis.
# Each test builds its trees under /tmp and binds in a name space of
# its own.
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "rootunion.m";
	ru: Rootunion;

include "testing.m";
	testing: Testing;
	T: import testing;

RootunionTest: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/rootunion_test.b";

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

made: list of string;	# what a test made, the deepest last

mkdir(t: ref T, path: string)
{
	if(sys->create(path, Sys->OREAD, Sys->DMDIR | 8r755) == nil)
		t.fatal(sys->sprint("mkdir %s: %r", path));
	made = path :: made;
}

mkfile(t: ref T, path, text: string)
{
	fd := sys->create(path, Sys->OWRITE, 8r644);
	if(fd == nil)
		t.fatal(sys->sprint("create %s: %r", path));
	sys->fprint(fd, "%s", text);
	made = path :: made;
}

cleanup()
{
	for(; made != nil; made = tl made)
		sys->remove(hd made);
}

contents(path: string): string
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return sys->sprint("cannot open %s: %r", path);
	buf := array[256] of byte;
	n := sys->read(fd, buf, len buf);
	if(n < 0)
		n = 0;
	return string buf[0:n];
}

# a directory's names, sorted, with blanks between
names(path: string): string
{
	a: list of string;
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return sys->sprint("cannot open %s: %r", path);
	for(;;) {
		(n, d) := sys->dirread(fd);
		if(n <= 0)
			break;
		for(i := 0; i < n; i++)
			a = d[i].name :: a;
	}
	v := array[len a] of string;
	for(i := 0; a != nil; a = tl a)
		v[i++] = hd a;
	for(i = 1; i < len v; i++) {
		x := v[i];
		for(j := i; j > 0 && v[j-1] > x; j--)
			v[j] = v[j-1];
		v[j] = x;
	}
	s := "";
	for(i = 0; i < len v; i++) {
		if(i > 0)
			s += " ";
		s += v[i];
	}
	return s;
}

# f in a name space of its own; what it raised, raised here
forked(t: ref T, f: ref fn(t: ref T, base: string), base: string)
{
	c := chan of string;
	spawn forked0(t, f, base, c);
	e := <-c;
	cleanup();
	if(e != nil)
		raise e;
}

forked0(t: ref T, f: ref fn(t: ref T, base: string), base: string, c: chan of string)
{
	e: string;
	{
		if(sys->pctl(Sys->FORKNS, nil) < 0)
			t.fatal(sys->sprint("pctl FORKNS: %r"));
		f(t, base);
	} exception x {
	"*" =>
		e = x;
	}
	c <-= e;
}

base(what: string): string
{
	return sys->sprint("/tmp/rootunion.%s.%d", what, sys->pctl(0, nil));
}

# A tree unioned after another: both seen at every level both have,
# the first's file where both have a name, a directory only the
# source has reached through the top
testUnion(t: ref T)
{
	forked(t, union, base("union"));
}

union(t: ref T, b: string)
{
	mkdir(t, b);
	dst := b + "/dst";
	src := b + "/src";
	mkdir(t, dst);
	mkfile(t, dst + "/a", "dst's a");
	mkdir(t, dst + "/lib");
	mkfile(t, dst + "/lib/x", "x");
	mkdir(t, dst + "/lib/deep");
	mkfile(t, dst + "/lib/deep/p", "p");
	mkdir(t, dst + "/onlydst");
	mkdir(t, src);
	mkfile(t, src + "/a", "src's a");
	mkfile(t, src + "/b", "src's b");
	mkdir(t, src + "/lib");
	mkfile(t, src + "/lib/y", "y");
	mkdir(t, src + "/lib/deep");
	mkfile(t, src + "/lib/deep/q", "q");
	mkdir(t, src + "/lib/sub");
	mkfile(t, src + "/lib/sub/z", "z");
	mkdir(t, src + "/onlysrc");
	mkfile(t, src + "/onlysrc/w", "w");

	# one level alone leaves the source's lib out of reach, and the
	# first tree closed to new files: the reasons for the rest
	mkdir(t, b + "/d1");
	mkdir(t, b + "/d1/lib");
	mkfile(t, b + "/d1/lib/x", "x");
	mkdir(t, b + "/s1");
	mkdir(t, b + "/s1/lib");
	mkfile(t, b + "/s1/lib/y", "y");
	if(sys->bind(b + "/s1", b + "/d1", Sys->MAFTER) < 0)
		t.fatal(sys->sprint("bind: %r"));
	t.assertseq(names(b + "/d1/lib"), "x", "a bind of the top alone: lib is still the first tree's");
	t.assert(sys->create(b + "/d1/new", Sys->OWRITE, 8r644) == nil, "and nothing can be made in it");
	# such a directory is left as it is found: union does not open it
	(ok1, err1) := ru->union(b + "/s1", b + "/d1");
	t.assert(ok1 == 1 && err1 == nil, "union after it: " + err1);
	t.assertseq(names(b + "/d1/lib"), "x y", "lib has both now");
	t.assert(sys->create(b + "/d1/new", Sys->OWRITE, 8r644) == nil, "and the top, which forbade creation, still does");

	(ok, err) := ru->union(src, dst);
	t.assert(ok == 1 && err == nil, "union says it is bound: " + err);
	t.assertseq(names(dst), "a a b lib lib onlydst onlysrc", "the top lists both trees");
	t.assertseq(contents(dst + "/a"), "dst's a", "the first tree's file where both have the name");
	t.assertseq(contents(dst + "/b"), "src's b", "the source's where it alone has it");
	t.assertseq(names(dst + "/lib"), "deep deep sub x y", "lib, which both have, lists both");
	t.assertseq(names(dst + "/lib/deep"), "p q", "and a directory two levels down");
	t.assertseq(contents(dst + "/lib/sub/z"), "z", "a directory of lib only the source has is reached");
	t.assertseq(contents(dst + "/onlysrc/w"), "w", "as is one of the top");
	t.assertseq(names(dst + "/onlysrc"), "w", "listed once: it is not unioned with itself");

	(ok, err) = ru->union(b + "/absent", dst);
	t.assert(ok == 0 && err == nil, "a source that is not there is not bound, and no error: " + err);
	(ok, err) = ru->union(src, b + "/absent");
	t.assert(ok == 0 && err != nil, "a destination that is not there is an error: " + err);
}

# An image's bridges: each bridge/NAME/dis over dis, in the order of
# their names, and a directory with no dis passed over
testBridges(t: ref T)
{
	forked(t, bridges, base("bridges"));
}

bridges(t: ref T, b: string)
{
	mkdir(t, b);
	mkdir(t, b + "/dis");
	mkfile(t, b + "/dis/core", "core");
	mkdir(t, b + "/dis/lib");
	mkfile(t, b + "/dis/lib/m", "the core's m");
	mkdir(t, b + "/bridge");
	for(l := "web" :: "cnsa1" :: nil; l != nil; l = tl l) {
		d := b + "/bridge/" + hd l;
		mkdir(t, d);
		mkdir(t, d + "/dis");
		mkdir(t, d + "/dis/lib");
		mkfile(t, d + "/dis/lib/" + hd l, hd l);
		mkfile(t, d + "/dis/lib/m", hd l + "'s m");
	}
	mkdir(t, b + "/bridge/empty");
	mkfile(t, b + "/bridge/notadir", "a file");

	r := ru->bridges(b, b + "/dis");
	t.asserteq(len r, 2, "two bridges bound");
	if(len r == 2) {
		(s0, e0) := hd r;
		(s1, e1) := hd tl r;
		t.assertseq(s0, b + "/bridge/cnsa1/dis", "the first by name");
		t.assertseq(s1, b + "/bridge/web/dis", "then the second");
		t.assert(e0 == nil && e1 == nil, "neither with an error: " + e0 + e1);
	}
	t.assertseq(names(b + "/dis/lib"), "cnsa1 m m m web", "dis/lib lists the core's and both bridges'");
	t.assertseq(contents(b + "/dis/lib/m"), "the core's m", "the core's file where a bridge has the name too");
	t.assertseq(contents(b + "/dis/lib/web"), "web", "a bridge's file under dis");
	t.assertseq(names(b + "/dis"), "core lib lib lib", "and the top");
}

# No bridge: nothing done
testNoBridge(t: ref T)
{
	forked(t, nobridge, base("none"));
}

nobridge(t: ref T, b: string)
{
	mkdir(t, b);
	mkdir(t, b + "/dis");
	mkfile(t, b + "/dis/core", "core");
	t.assert(ru->bridges(b, b + "/dis") == nil, "a base with no bridge directory gives nil");
	mkdir(t, b + "/bridge");
	t.assert(ru->bridges(b, b + "/dis") == nil, "as does one whose bridge directory is empty");
	t.assertseq(names(b + "/dis"), "core", "and dis is as it was");
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	testing = load Testing Testing->PATH;
	if(testing == nil) {
		sys->fprint(sys->fildes(2), "cannot load testing module: %r\n");
		raise "fail:cannot load testing";
	}
	testing->init();
	for(a := args; a != nil; a = tl a)
		if(hd a == "-v")
			testing->verbose(1);
	ru = load Rootunion Rootunion->PATH;
	if(ru == nil) {
		sys->fprint(sys->fildes(2), "cannot load %s: %r\n", Rootunion->PATH);
		raise "fail:cannot load rootunion";
	}

	run("Union", testUnion);
	run("Bridges", testBridges);
	run("NoBridge", testNoBridge);

	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
