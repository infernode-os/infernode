implement JitRealTest;

#
# Arithmetic, comparison, conversion, negation and moves of reals give
# from compiled code what the interpreter (xec.c) gives.
#
# The amd64 JIT sent every real operation but movf and negf to the
# interpreter, and did those two through the x87 with an FNINIT each;
# they are compiled to SSE2 now.  These are the cases that differ if a
# JIT gets them wrong: the operand order of - and / (F(d) = F(m) op
# F(s)); a NaN, which no comparison but != is true of; the signed zeros;
# the conversions' rounding (half away from zero, exactly, and an int's
# low 32 bits: f + .5 truncated gave an odd integer from 2^52 to 2^53
# one too high and 0.49999999999999994 1, so the VM adds the double
# just below .5); the sign negation flips
# on a NaN and a zero; and a signalling NaN's payload, which a move
# through the x87 quietened.
#
# Every operand is read from an array at run time, so the compiler
# cannot fold it.  Run under -c1 to test a JIT; under -c0 it pins the
# interpreter's behaviour the JIT must match.  tests/host/jit_real_test.sh
# runs both.
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "math.m";
	math: Math;

include "testing.m";
	testing: Testing;
	T: import testing;

JitRealTest: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/jit_real_test.b";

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

# the operands, read at run time
v: array of real;
ONE, TWO, THREE, HALF, PZERO, NZERO, NAN, INF, TENTH, FIFTH, SIX: con iota;

bits(x: real): big
{
	return math->realbits64(x);
}

# x's bits are want's
sameb(t: ref T, x: real, want: big, what: string)
{
	if(bits(x) != want)
		t.error(sys->sprint("%s: bits %bux, want %bux", what, bits(x), want));
}

testArith(t: ref T)
{
	sameb(t, v[TENTH] + v[FIFTH], big 16r3FD3333333333334, "0.1 + 0.2");
	sameb(t, v[ONE] - v[THREE], math->realbits64(-2.0), "1 - 3 (the operands in order)");
	sameb(t, v[SIX] / v[THREE], math->realbits64(2.0), "6 / 3 (the operands in order)");
	sameb(t, v[THREE] * v[HALF], math->realbits64(1.5), "3 * 0.5");
	sameb(t, v[ONE] / v[PZERO], big 16r7FF0000000000000, "1 / +0");
	sameb(t, v[ONE] / v[NZERO], big 16rFFF0000000000000, "1 / -0");
	sameb(t, v[NZERO] + v[PZERO], big 0, "-0 + +0");
	sameb(t, v[NZERO] * v[NZERO], big 0, "-0 * -0");
	t.assert(isnan(v[INF] - v[INF]), "Inf - Inf is a NaN");
	t.assert(isnan(v[PZERO] / v[PZERO]), "0 / 0 is a NaN");
	# a result kept in an operand: d = d op s
	y := v[ONE];
	for(i := 0; i < 3; i++)
		y = y + v[HALF];
	sameb(t, y, math->realbits64(2.5), "1 + .5 + .5 + .5, accumulated");
}

# by its bits (limbo folded x != x to 0, until it left reals alone)
isnan(x: real): int
{
	b := bits(x);
	return (b & big 16r7FF0000000000000) == big 16r7FF0000000000000 && (b & big 16rFFFFFFFFFFFFF) != big 0;
}

# What each comparison of a and b gives, as the interpreter has it.
# limbo compiled if(a < b) as a branch on the inverse (bgef) past the
# then part, so with a NaN, which no ordered comparison is true of, the
# then part ran (".....!"); it branches on the comparison itself over a
# jump now, so a NaN is unordered: only != is true.  The interpreter and
# a JIT give the same (each bxxf false for a NaN, as C's is).
cmp(a, b: real): string
{
	s := "";
	if(a < b) s += "<"; else s += ".";
	if(a <= b) s += "l"; else s += ".";
	if(a > b) s += ">"; else s += ".";
	if(a >= b) s += "g"; else s += ".";
	if(a == b) s += "="; else s += ".";
	if(a != b) s += "!"; else s += ".";
	return s;
}

testCompare(t: ref T)
{
	t.assertseq(cmp(v[ONE], v[TWO]), "<l...!", "1 ? 2");
	t.assertseq(cmp(v[TWO], v[ONE]), "..>g.!", "2 ? 1");
	t.assertseq(cmp(v[ONE], v[ONE]), ".l.g=.", "1 ? 1");
	t.assertseq(cmp(v[NAN], v[ONE]), ".....!", "NaN ? 1 (unordered: only != )");
	t.assertseq(cmp(v[ONE], v[NAN]), ".....!", "1 ? NaN");
	t.assertseq(cmp(v[NAN], v[NAN]), ".....!", "NaN ? NaN");
	t.assertseq(cmp(v[NZERO], v[PZERO]), ".l.g=.", "-0 ? +0");
	t.assertseq(cmp(v[INF], v[ONE]), "..>g.!", "Inf ? 1");
	# a loop on a real compare: taken, not taken, and the count right
	n := 0;
	for(x := v[PZERO]; x < v[THREE]; x += v[HALF])
		n++;
	t.asserteq(n, 6, "0 to 3 by .5");
}

# A real compared with itself, or taken from itself, is not folded by
# the compiler: x != x is true and x == x false for a NaN, and x - x is
# a NaN for a NaN and an infinity (limbo folded each of them as for an
# int: x != x was false, so a NaN guard written so never fired).
testSelf(t: ref T)
{
	x := v[NAN];
	s := "";
	if(x < x) s += "<"; else s += ".";
	if(x <= x) s += "l"; else s += ".";
	if(x > x) s += ">"; else s += ".";
	if(x >= x) s += "g"; else s += ".";
	if(x == x) s += "="; else s += ".";
	if(x != x) s += "!"; else s += ".";
	t.assertseq(s, cmp(x, v[NAN]), "NaN ? itself as NaN ? another NaN");
	t.assert(x != x, "NaN != itself");
	t.assert(!(x == x), "NaN == itself is false");
	ne := x != x;
	t.asserteq(ne, 1, "NaN != itself as a value");
	eq := x == x;
	t.asserteq(eq, 0, "NaN == itself as a value");
	t.assert(isnan(x - x), "NaN - itself is a NaN");
	y := v[INF];
	t.assert(isnan(y - y), "Inf - itself is a NaN");
	t.assert(y == y, "Inf == itself");
	z := v[TWO];
	t.assert(z == z && !(z != z), "2 == itself");
	sameb(t, z - z, big 0, "2 - itself is +0");
	i := 7;
	t.assert(i == i && !(i != i), "an int == itself");
	t.asserteq(i - i, 0, "an int - itself");
}

testConvert(t: ref T)
{
	h := array[] of {0.5, -0.5, 1.5, 2.5, -2.5, 0.49999999999999994, -0.25, 2147483647.6, -7.75, 1e10};
	wi := array[] of {1, -1, 2, 3, -3, 0, 0, -2147483647-1, -8, 1410065408};
	wb := array[] of {big 1, big -1, big 2, big 3, big -3, big 0, big 0, big 2147483648, big -8, big 10000000000};
	for(i := 0; i < len h; i++) {
		t.asserteq(int h[i], wi[i], sys->sprint("int %g", h[i]));
		if(big h[i] != wb[i])
			t.error(sys->sprint("big %g: %bd, want %bd", h[i], big h[i], wb[i]));
	}
	t.asserteq(int v[NZERO], 0, "int -0");
	t.asserteq(int v[NAN], 0, "int NaN (0 on every host: C leaves it undefined, riscv64 gave -1)");
	ints := array[] of {-7, 0, 2147483647, -2147483647-1};
	for(i = 0; i < len ints; i++)
		sameb(t, real ints[i], math->realbits64(real ints[i]), sys->sprint("real %d", ints[i]));
	t.assert(real ints[0] == -7.0, "real -7");
	b := (big 1 << 53) + big 1;
	sameb(t, real b, big 16r4340000000000000, "real 2^53+1 (rounded to even)");
	t.assert(real (big -3) == -3.0, "real big -3");
}

# Rounding is exact: integers from 2^52 to 2^53 (every real there is one)
# convert to themselves, a half rounds away from zero, and the real just
# below a half toward it; random cases against what the bits say, and the
# forms the compiler folds against the same at run time.
testRoundExact(t: ref T)
{
	p52 := big 1 << 52;
	k := array[] of {p52+big 1, p52+big 3, -(p52+big 1), (big 1<<53)-big 1, -((big 1<<53)-big 1), p52-big 1};
	for(i := 0; i < len k; i++) {
		r := real k[i];
		if(big r != k[i])
			t.error(sys->sprint("big %bd.0: %bd", k[i], big r));
	}
	# 2^52-0.5 is a half: away from zero
	h := real (p52-big 1) + 0.5;
	if(big h != p52)
		t.error(sys->sprint("big 2^52-0.5: %bd, want %bd", big h, p52));
	if(big -h != -p52)
		t.error(sys->sprint("big -(2^52-0.5): %bd, want %bd", big -h, -p52));
	x := array[] of {3.4999999999999996, -3.4999999999999996, 0.49999999999999994, -0.49999999999999994};
	w := array[] of {3, -3, 0, 0};
	for(i = 0; i < len x; i++) {
		t.asserteq(int x[i], w[i], sys->sprint("int %.17g", x[i]));
		if(big x[i] != big w[i])
			t.error(sys->sprint("big %.17g: %bd", x[i], big x[i]));
	}

	# folded by the compiler: the same answers
	if(big 4503599627370497.0 != p52+big 1)
		t.error("folded big 2^52+1: " + string big 4503599627370497.0);
	t.asserteq(int 0.49999999999999994, 0, "folded int 0.49999999999999994");
	t.asserteq(int -2.5, -3, "folded int -2.5");

	# random: n + .5 rounds to n+1 (away), the real below it to n
	seed := big 16r9E3779B97F4A7C15;
	bad := 0;
	for(i = 0; i < 20000 && bad < 5; i++) {
		seed = seed * big 6364136223846793005 + big 1442695040888963407;
		n := (seed >> 12) & ((big 1 << 51) - big 1);	# |n| < 2^51: n + .5 exact
		if(i & 1)
			n = -n;
		f := real n + 0.5;
		away := n + big 1;
		if(i & 1) {
			f = real n - 0.5;
			away = n - big 1;
		}
		below := math->bits64real(math->realbits64(f) - big 1);	# toward zero
		if(big f != away || big below != n) {
			t.error(sys->sprint("%.17g: %bd (want %bd); %.17g: %bd (want %bd)",
				f, big f, away, below, big below, n));
			bad++;
		}
	}
}

testNegate(t: ref T)
{
	sameb(t, -v[PZERO], big 16r8000000000000000, "-(+0)");
	sameb(t, -v[NZERO], big 0, "-(-0)");
	sameb(t, -v[HALF], math->realbits64(-0.5), "-(0.5)");
	n := v[NAN];
	sameb(t, -n, bits(n) ^ big 16r8000000000000000, "-NaN: the sign flipped");
}

testMove(t: ref T)
{
	snan := math->bits64real(big 16r7FF0000000000001);	# a signalling NaN
	a := array[2] of real;
	a[0] = snan;
	a[1] = a[0];
	x := a[1];
	sameb(t, x, big 16r7FF0000000000001, "a signalling NaN moved");
	sameb(t, a[1], big 16r7FF0000000000001, "a signalling NaN stored");
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	math = load Math Math->PATH;
	testing = load Testing Testing->PATH;
	if(testing == nil || math == nil) {
		sys->fprint(sys->fildes(2), "cannot load testing or math: %r\n");
		raise "fail:cannot load";
	}
	testing->init();
	for(a := args; a != nil; a = tl a)
		if(hd a == "-v")
			testing->verbose(1);

	v = array[] of {1.0, 2.0, 3.0, 0.5, 0.0, -0.0, Math->NaN, Math->Infinity, 0.1, 0.2, 6.0};
	if(math->realbits64(v[NZERO]) != big 16r8000000000000000)
		v[NZERO] = -v[PZERO];	# (in case the constant lost its sign)

	run("Arith", testArith);
	run("Compare", testCompare);
	run("Self", testSelf);
	run("Convert", testConvert);
	run("RoundExact", testRoundExact);
	run("Negate", testNegate);
	run("Move", testMove);

	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
