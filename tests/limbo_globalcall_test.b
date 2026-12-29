implement LimboGlobalcallTest;

#
# A tuple or adt value built for a global, with a call for one of its
# members that assigns the global.  The compiler built the value in
# the global itself, one member at a time, so what the call stored
# replaced the members stored before it:
#
#	g = V(1, h(), "a");	# h assigns g: g.t was h's, not 1
#	g = mk(2.0 * h().n);	# mk inlined, the same
#	g = f();		# f does return V(1, h(), "a"): f's
#				# result goes where g is
#
# awk's interpreter keeps its return value in a global and evaluates
# the function's body, which assigns it, inside the expression that
# sets it: a user function's result came back as another's.  The
# value is built in the frame now and moved whole.  Each case checks
# the global holds the value assigned, under -c0 and -c1 (run by
# tests/host/limbo_stale_test.sh), with both compilers.
#
# And an array made from what it replaces: a = array[] of {a[1], a[0]}
# put the new array in a before its elements were computed, so they
# were read from it (zeros, nils), whatever a was: a local, a global,
# a member, an element, or set by an inlined call.
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "testing.m";
	testing: Testing;
	T: import testing;

LimboGlobalcallTest: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/limbo_globalcall_test.b";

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

V: adt {
	t:	int;
	n:	real;
	s:	string;
};

g: V;
tg: (int, string, real);

# assigns both globals and answers 6
clobber(): real
{
	g = V(-1, -1.0, "clobbered");
	tg = (-1, "clobbered", -1.0);
	return 6.0;
}

hv(): V
{
	clobber();
	return V(3, 3.0, "h");
}

# small enough to be inlined
mk(x: real): V
{
	return V(1, x, "mk");
}

mkif(c: int, x: real): V
{
	if(c)
		return V(1, x, "yes");
	return V(2, x, "no");
}

# not inlined (a loop): its result goes where the caller's global is
retv(): V
{
	for(i := 0; i < 2; i++)
		;
	return V(1, clobber(), "ret");
}

rett(): (int, string, real)
{
	for(i := 0; i < 2; i++)
		;
	return (1, "ret", clobber());
}

# a result that is the inlined constructor of a value with a call
retmk(): V
{
	for(i := 0; i < 2; i++)
		;
	return mk(clobber());
}

checkv(t: ref T, what: string, want: V)
{
	t.asserteq(g.t, want.t, what + ": t");
	t.assert(g.n == want.n, sys->sprint("%s: n %g, want %g", what, g.n, want.n));
	t.assertseq(g.s, want.s, what + ": s");
}

testAdt(t: ref T)
{
	g = V(0, 0.0, nil);
	g = V(1, clobber(), "a");
	checkv(t, "g = V(1, clobber(), \"a\")", V(1, 6.0, "a"));
	g = V(1, 2.0 * hv().n, "b");
	checkv(t, "g = V(1, 2.0*hv().n, \"b\")", V(1, 6.0, "b"));
}

testTuple(t: ref T)
{
	tg = (0, nil, 0.0);
	tg = (1, "a", clobber());
	t.asserteq(tg.t0, 1, "tg = (1, \"a\", clobber()): t0");
	t.assertseq(tg.t1, "a", "tg = (1, \"a\", clobber()): t1");
	t.assert(tg.t2 == 6.0, sys->sprint("tg.t2 %g", tg.t2));
}

testInlined(t: ref T)
{
	g = mk(2.0 * hv().n);
	checkv(t, "g = mk(2.0*hv().n)", V(1, 6.0, "mk"));
	g = mkif(1, clobber());
	checkv(t, "g = mkif(1, clobber())", V(1, 6.0, "yes"));
	g = mkif(0, clobber());
	checkv(t, "g = mkif(0, clobber())", V(2, 6.0, "no"));
}

testReturn(t: ref T)
{
	g = retv();
	checkv(t, "g = retv()", V(1, 6.0, "ret"));
	g = retmk();
	checkv(t, "g = retmk()", V(1, 6.0, "mk"));
	tg = rett();
	t.asserteq(tg.t0, 1, "tg = rett(): t0");
	t.assertseq(tg.t1, "ret", "tg = rett(): t1");
	t.assert(tg.t2 == 6.0, sys->sprint("tg = rett(): t2 %g", tg.t2));
}

# a value built with no call is still right, and a local is not moved
testPlain(t: ref T)
{
	x := 5;
	g = V(x, real x, "p");
	checkv(t, "g = V(x, real x, \"p\")", V(5, 5.0, "p"));
	l := V(1, clobber(), "l");
	t.asserteq(l.t, 1, "local l.t");
	t.assertseq(l.s, "l", "local l.s");
}

P: adt {
	v:	array of int;
};
ga: array of int;

swap(x: array of int): array of int
{
	return array[] of {x[1], x[0]};
}

seta(): int
{
	ga = array[] of {7, 7};
	return 5;
}

check2(t: ref T, what: string, a: array of int, x, y: int)
{
	t.asserteq(len a, 2, what + ": length");
	t.asserteq(a[0], x, what + ": [0]");
	t.asserteq(a[1], y, what + ": [1]");
}

testArray(t: ref T)
{
	x := array[] of {1, 2};
	x = array[] of {x[1], x[0]};
	check2(t, "x = {x[1], x[0]}", x, 2, 1);
	x = swap(x);
	check2(t, "x = swap(x)", x, 1, 2);
	x = array[2] of {* => len x + x[1]};
	check2(t, "x = {* => len x + x[1]}", x, 4, 4);
	p := ref P(array[] of {3, 4});
	p.v = array[] of {p.v[1], p.v[0]};
	check2(t, "p.v = {p.v[1], p.v[0]}", p.v, 4, 3);
	aa := array[] of {array[] of {1, 2}, nil};
	aa[0] = array[] of {aa[0][1], aa[0][0]};
	check2(t, "aa[0] = {aa[0][1], aa[0][0]}", aa[0], 2, 1);
	ga = array[] of {1, seta()};
	check2(t, "ga = {1, seta()}", ga, 1, 5);
	ga = array[] of {ga[1], ga[0]};
	check2(t, "ga = {ga[1], ga[0]}", ga, 5, 1);
	r := array[] of {1.0, 2.0, 3.0};
	for(i := 0; i < 3; i++)
		r = array[] of {r[1], r[2], r[0] * 2.0};
	t.assert(r[0] == 2.0 && r[1] == 4.0 && r[2] == 6.0, sys->sprint("reals turned round: %g %g %g", r[0], r[1], r[2]));
	s := array[] of {"a", "b"};
	s = array[] of {s[1] + s[0], s[0]};
	t.assertseq(s[0], "ba", "strings: [0]");
	t.assertseq(s[1], "a", "strings: [1]");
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

	run("Adt", testAdt);
	run("Tuple", testTuple);
	run("Inlined", testInlined);
	run("Return", testReturn);
	run("Plain", testPlain);
	run("Array", testArray);

	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
