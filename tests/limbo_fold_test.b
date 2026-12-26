implement LimboFoldTest;

#
# limbo_fold_test - constants the compiler folds, and calls it inlines,
# come out as the VM computes them. disfuzz (tools/disfuzz) found each:
#
#	big ** 0 was folded to an int 1, and a big operation using it took
#	an immediate source operand, which compiled code read as an address
#	(dereference of nil); f() ** 0 did not call f.
#	3 ** (-2147483647-1) hung limbo: the exponent negated as an int.
#	The most negative big over -1, or mod -1, folded by C's division:
#	limbo died of SIGFPE.
#	A function returning nil was inlined as an untyped nil: len, tl and
#	an index of the call were fatal compiler errors, or a fault.
#	4.9e-324 as a literal hung limbo (strtod; see realconv_test).
#
# That this file compiles at all is half the test; the build compiles it.
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "testing.m";
	testing: Testing;
	T: import testing;

LimboFoldTest: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/limbo_fold_test.b";

passed := 0;
failed := 0;
skipped := 0;

gb: big;
ncalls := 0;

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

counted(): big
{
	ncalls++;
	return big 7;
}

testExpZero(t: ref T)
{
	gb = big 2;
	x := big 88129 % ((gb ** 0) | big 1);
	y := (gb ** 0) | big 16r100000000;
	z := gb ** 0;
	t.assert(x == big 0, "88129 % (big ** 0 | 1)");
	t.assert(y == big 16r100000001, "big ** 0 | 2^32");
	t.assert(z == big 1, "big ** 0");
	ncalls = 0;
	w := counted() ** 0;
	t.assert(w == big 1, "f() ** 0");
	t.asserteq(ncalls, 1, "f() ** 0 calls f");
}

testFolds(t: ref T)
{
	a := 3 ** (-2147483647-1);
	t.asserteq(a, 0, "3 ** most negative int");
	r := 2.0 ** (-2147483647-1);
	t.assert(r == 0.0, "2.0 ** most negative int");
	q := (-16r7fffffffffffffff-big 1) / big -1;
	m := (-16r7fffffffffffffff-big 1) % big -1;
	t.assert(q == -16r7fffffffffffffff-big 1, "most negative big / -1 wraps");
	t.assert(m == big 0, "most negative big % -1");
	t.asserteq(7 / -1, -7, "7 / -1");
	t.asserteq(len "\u0000along", 6, "len of a string constant with a zero rune in it");
	t.asserteq(len "é\u0000", 2, "and one that ends in it");
	t.assert(4.9e-324 > 0.0, "4.9e-324 is the least denormal, not 0");
}

# the same real on both sides of an operator: x - x, x == x, x != x,
# x <= x and x >= x folded to constants, as for an int; for an infinity
# or a NaN each is wrong (Math.pow(1, Infinity) came out 0 in the JS
# engine's port of V8's pow, whose y - y is its NaN)
selfsub(y: real): real { return y - y; }
selfeq(y: real): int { return y == y; }
selfne(y: real): int { return y != y; }
selfle(y: real): int { return y <= y; }
selfge(y: real): int { return y >= y; }
selflt(y: real): int { return y < y; }
selfnotlt(y: real): int { if(!(y < 1.0)) return 1; return 0; }

testRealSelf(t: ref T)
{
	huge := 1e300;
	inf := huge * huge;
	nan := inf - inf;
	t.assert(selfsub(inf) != 0.0, "inf - inf is not 0");
	t.assert(selfsub(nan) != 0.0, "nan - nan is not 0");
	t.asserteq(selfsub(2.5) == 0.0, 1, "2.5 - 2.5 is 0");
	t.asserteq(selfeq(nan), 0, "nan == nan");
	t.asserteq(selfne(nan), 1, "nan != nan");
	t.asserteq(selfle(nan), 0, "nan <= nan");
	t.asserteq(selfge(nan), 0, "nan >= nan");
	t.asserteq(selflt(nan), 0, "nan < nan");
	t.asserteq(selfeq(2.5) + selfle(2.5) + selfge(2.5), 3, "2.5 equals itself");
	t.asserteq(selfnotlt(nan), 1, "!(nan < 1.0)");
	t.asserteq(selfnotlt(0.5), 0, "!(0.5 < 1.0)");
}

# a constant argument an inlined function uses more than once: each use
# folds on its own.  The compiler in Limbo kept one cell for them all, and
# byte v, folded first, cut the others: the bytes were f5 0 0 0
le32(v: int): array of byte
{
	return array[] of {byte v, byte (v>>8), byte (v>>16), byte (v>>24)};
}
twice(v: big): (int, big) { return (int v, v); }
halves(r: real): (int, real) { return (int r, r); }

testInlinedConst(t: ref T)
{
	a := le32(16r7ffffff5);
	t.assertseq(sys->sprint("%d %d %d %d", int a[0], int a[1], int a[2], int a[3]), "245 255 255 127", "le32 of a constant");
	(i, b) := twice(16r123456789a);
	t.assert(i == 16r3456789a && b == 16r123456789a, "a big constant used as an int and as itself");
	(j, r) := halves(2.25);
	t.assert(j == 2 && r == 2.25, "a real constant used as an int and as itself");
}

# len of a string constant with a NUL in it, folded: it was the
# characters before the NUL
testLenNul(t: ref T)
{
	s := "ab\u0000\u00e9\u0000";
	t.asserteq(len "ab\u0000\u00e9\u0000", len s, "len of a constant with NULs in it");
	t.asserteq(len "ab\u0000\u00e9\u0000", 5, "is all its characters");
	t.asserteq(len "\u0000", 1, "a NUL alone is one");
	t.asserteq(slen("\u0000\u0001"), 2, "and through a call that is inlined");
	t.asserteq(len "\u20ac\u00e9a", 3, "characters, not bytes");
}

slen(s: string): int
{
	return len s;
}

nl(): list of int { return nil; }
nai(): array of int { return nil; }

testInlinedNil(t: ref T)
{
	t.asserteq(len nl(), 0, "len of an inlined nil list");
	t.asserteq(len nai(), 0, "len of an inlined nil array");
	got := "";
	{
		l := tl nl();
		got = sys->sprint("%d", len l);
	} exception e {
	"*" =>
		got = e;
	}
	t.assertseq(got, "dereference of nil", "tl of an inlined nil");
	got = "";
	{
		got = sys->sprint("%d", (nai())[5]);
	} exception e {
	"*" =>
		got = e;
	}
	t.assertseq(got, "array bounds error", "an index of an inlined nil array");
	t.asserteq(hd (1 :: nl()), 1, "hd of a cons onto an inlined nil");
}

# Not folds, but the same operators at run time: zero to a negative
# power is "zero divide" (the compiler refuses it of constants; the VM
# computed 1/0 in C), a power that wraps to nothing and is then inverted
# is 0, and a fixed-point divide by zero is "zero divide" too (it was the
# host's own trap, or none).
Fa: type fixed(0.01, 100.0);
Fb: type fixed(2.0**-8, 1000.0);
Fc: type fixed(0.003, 50.0);

ev := array[] of {0, -1, 2, -40, -64, 1, 3};
e(i: int): int { return ev[i]; }

raised(i: int): string
{
	{
		case i {
		0 =>
			return string (e(0) ** e(1));
		1 =>
			return string (big e(0) ** e(1));
		2 =>
			return string (e(2) ** e(3));
		3 =>
			return string (big e(2) ** e(4));
		4 =>
			return string (e(5) ** e(1));
		5 =>
			return string (e(1) ** e(1));
		6 =>
			return string (e(6) ** e(1));
		7 =>
			return string int (Fa 1.0 / Fa real e(0));
		8 =>
			return string int (Fb 1.0 / Fb real e(0));
		9 =>
			return string int (Fc 1.0 / Fc real e(0));
		10 =>
			return string int (Fa 6.0 / Fa real e(2));
		}
	} exception ex {
	"*" =>
		return "raised: " + ex;
	}
	return "?";
}

testZeroPowerAndFixedDivide(t: ref T)
{
	t.assertseq(raised(0), "raised: zero divide", "0 ** -1");
	t.assertseq(raised(1), "raised: zero divide", "big 0 ** -1");
	t.assertseq(raised(2), "0", "2 ** -40");
	t.assertseq(raised(3), "0", "big 2 ** -64");
	t.assertseq(raised(4), "1", "1 ** -1");
	t.assertseq(raised(5), "-1", "-1 ** -1");
	t.assertseq(raised(6), "0", "3 ** -1");
	t.assertseq(raised(7), "raised: zero divide", "a fixed(0.01) divide by zero");
	t.assertseq(raised(8), "raised: zero divide", "a fixed(2**-8) divide by zero");
	t.assertseq(raised(9), "raised: zero divide", "a fixed(0.003) divide by zero");
	t.assertseq(raised(10), "3", "a fixed divide still divides");
}

# a string constant made a number as the VM makes a string one:
# the native compiler refused "12x", and what does not fit wrapped
testStringNumber(t: ref T)
{
	s := array[] of {"", "a", "12x", "-7 ", " 9", "+4", "0x10", "300",
		"99999999999", "9999999999999999999", "-2147483649"};
	i := array[] of {int "", int "a", int "12x", int "-7 ", int " 9", int "+4", int "0x10", int "300",
		int "99999999999", int "9999999999999999999", int "-2147483649"};
	b := array[] of {byte "", byte "a", byte "12x", byte "-7 ", byte " 9", byte "+4", byte "0x10", byte "300",
		byte "99999999999", byte "9999999999999999999", byte "-2147483649"};
	l := array[] of {big "", big "a", big "12x", big "-7 ", big " 9", big "+4", big "0x10", big "300",
		big "99999999999", big "9999999999999999999", big "-2147483649"};
	for(k := 0; k < len s; k++){
		t.asserteq(i[k], int s[k], "int \"" + s[k] + "\"");
		t.asserteq(int b[k], int byte s[k], "byte \"" + s[k] + "\"");
		t.assert(l[k] == big s[k], "big \"" + s[k] + "\"");
	}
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

	run("ExpZero", testExpZero);
	run("Folds", testFolds);
	run("RealSelf", testRealSelf);
	run("InlinedConst", testInlinedConst);
	run("InlinedNil", testInlinedNil);
	run("LenNul", testLenNul);
	run("ZeroPowerAndFixedDivide", testZeroPowerAndFixedDivide);
	run("StringNumber", testStringNumber);

	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
