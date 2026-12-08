implement JitMovmTest;

#
# Two things the amd64 JIT did slowly, checked for what they must still do.
#
# A copy of a small value with no pointers (movm of 8 to 64 bytes: an adt,
# a tuple) is compiled as loads and stores of words where it was REP MOVSB:
# each size, between locals, array elements and fields of a ref, an element
# onto itself, and the bytes either side left alone.
#
# A call through a function reference is an instruction the JIT leaves to
# the VM's C, which sets R.t; the next instruction left to C that looks at
# R.t afterwards (a string slice, a conversion, among others) took the stale
# value for its own and gave the processor back to the scheduler, each time
# round.  A Prog that does both in a loop keeps its time slice: a second
# Prog that counts gets no more turns than the first has slices.
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "testing.m";
	testing: Testing;
	T: import testing;

JitMovmTest: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/jit_movm_test.b";

passed := 0;
failed := 0;
skipped := 0;

A1: adt { a: int; };
A2: adt { a, b: int; };
A3: adt { t: int; x: int; n: real; };
A4: adt { a, b, c, d: int; };
A5: adt { a, b, c, d, e: int; };
A6: adt { a, b, c: big; r, s, t: real; };
A7: adt { a, b, c, d, e, f, g: int; };
A8: adt { a, b, c, d, e, f, g, h: int; };
A9: adt { a, b, c, d, e, f, g, h, i: int; };	# 72 bytes: the general copy
B3: adt { a: byte; b: int; c: byte; };

Box: adt { pre: int; v: A3; mid: int; w: A8; post: int; };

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

testSizes(t: ref T)
{
	a1 := A1(11);
	b1 := a1;
	t.asserteq(b1.a, 11, "8 bytes");

	a2 := A2(21, -22);
	b2 := a2;
	t.assert(b2.a == 21 && b2.b == -22, "16 bytes");

	a3 := A3(3, -33, 2.5);
	b3 := a3;
	t.assert(b3.t == 3 && b3.x == -33 && b3.n == 2.5, "24 bytes");

	a4 := A4(41, 42, 43, 44);
	b4 := a4;
	t.assert(b4.a == 41 && b4.b == 42 && b4.c == 43 && b4.d == 44, "32 bytes");

	a5 := A5(51, 52, 53, 54, 55);
	b5 := a5;
	t.assert(b5.a == 51 && b5.b == 52 && b5.c == 53 && b5.d == 54 && b5.e == 55, "40 bytes");

	a6 := A6(big 16r123456789abcdef0, big -1, big 63, 1.5, -2.5e300, 3.25);
	b6 := a6;
	t.assert(b6.a == big 16r123456789abcdef0 && b6.b == big -1 && b6.c == big 63
		&& b6.r == 1.5 && b6.s == -2.5e300 && b6.t == 3.25, "48 bytes");

	a7 := A7(71, 72, 73, 74, 75, 76, 77);
	b7 := a7;
	t.assert(b7.a == 71 && b7.d == 74 && b7.g == 77 && b7.b + b7.c + b7.e + b7.f == 72+73+75+76, "56 bytes");

	a8 := A8(81, 82, 83, 84, 85, 86, 87, 88);
	b8 := a8;
	t.assert(b8.a == 81 && b8.h == 88 && b8.b + b8.c + b8.d + b8.e + b8.f + b8.g == 82+83+84+85+86+87, "64 bytes");

	a9 := A9(91, 92, 93, 94, 95, 96, 97, 98, 99);
	b9 := a9;
	t.assert(b9.a == 91 && b9.i == 99 && b9.e == 95, "72 bytes");

	a := B3(byte 200, -7, byte 9);
	b := a;
	t.assert(b.a == byte 200 && b.b == -7 && b.c == byte 9, "bytes and a word");

	(x, y, z) := (1, 2.0, big 3);
	tup := (x, y, z);
	(p, q, r) := tup;
	t.assert(p == 1 && q == 2.0 && r == big 3, "a tuple");
}

testPlaces(t: ref T)
{
	# elements: each copy leaves its neighbours as they were
	v := array[9] of A3;
	for(i := 0; i < len v; i++)
		v[i] = A3(i, -i, real i + 0.5);
	v[4] = v[7];
	t.assert(v[4].t == 7 && v[4].x == -7 && v[4].n == 7.5, "element to element");
	t.assert(v[3].t == 3 && v[3].x == -3 && v[3].n == 3.5, "the element before");
	t.assert(v[5].t == 5 && v[5].x == -5 && v[5].n == 5.5, "the element after");
	v[2] = v[2];
	t.assert(v[2].t == 2 && v[2].x == -2 && v[2].n == 2.5, "an element onto itself");
	j := 6;
	k := 6;
	v[j] = v[k];
	t.assert(v[6].t == 6 && v[6].x == -6 && v[6].n == 6.5, "an element onto itself, by two indices");

	w := array[5] of A8;
	for(i = 0; i < len w; i++)
		w[i] = A8(i, i+1, i+2, i+3, i+4, i+5, i+6, i+7);
	w[1] = w[3];
	t.assert(w[1].a == 3 && w[1].h == 10 && w[0].h == 7 && w[2].a == 2, "64-byte elements");

	# fields of a ref: what is either side is not written
	b := ref Box(16r5a5a5a5a, A3(0, 0, 0.0), 16r3c3c3c3c, A8(0, 0, 0, 0, 0, 0, 0, 0), 16r7e7e7e7e);
	b.v = v[8];
	b.w = w[4];
	t.assert(b.v.t == 8 && b.v.x == -8 && b.v.n == 8.5, "into a field");
	t.assert(b.w.a == 4 && b.w.h == 11, "into a 64-byte field");
	t.assert(b.pre == 16r5a5a5a5a && b.mid == 16r3c3c3c3c && b.post == 16r7e7e7e7e, "the fields beside them");
	l := b.v;
	t.assert(l.t == 8 && l.n == 8.5, "from a field");

	# through a call and back
	r := swap3(v[1], v[8]);
	t.assert(r.t == 8 + 1 && r.x == -1 && r.n == 8.5, "arguments and a result");

	# many, against a sum made another way
	sum := 0;
	n := 0;
	for(i = 0; i < 20000; i++) {
		v[i % 9] = v[(i * 7 + 3) % 9];
		c := v[i % 9];
		sum += c.t;
		n += v[(i * 7 + 3) % 9].t;
	}
	t.asserteq(sum, n, "20000 copies");
}

swap3(a, b: A3): A3
{
	return A3(a.t + b.t, a.x, b.n);
}

ident(s: string): string
{
	return s;
}

count := 0;

counter()
{
	for(;;)
		count++;
}

testSlice(t: ref T)
{
	f := ident;
	s := "the quick brown fox jumps over the lazy dog";
	spawn counter();
	pid := lastpid();
	sys->sleep(10);		# it runs

	# each round: a call through a function reference, then a string slice
	Rounds: con 200000;
	c0 := count;
	n := 0;
	for(i := 0; i < Rounds; i++) {
		u := f(s);
		w := u[i % 20: 20 + i % 20];
		n += len w;
	}
	turns := count - c0;
	kill(pid);
	t.asserteq(n, Rounds * 20, "slices");
	# the loop ends a time slice every 2048 rounds or so, and the counter
	# counts some thousands in each of its own: at a slice a round it
	# would count more than a thousand times this
	t.log(sys->sprint("counter advanced %d in %d rounds", turns, Rounds));
	t.assert(turns < Rounds * 20, sys->sprint("the loop gave up the processor too often: counter advanced %d in %d rounds", turns, Rounds));
}

lastpid(): int
{
	# the newest Prog but this one
	me := sys->pctl(0, nil);
	fd := sys->open("/prog", Sys->OREAD);
	if(fd == nil)
		return -1;
	best := -1;
	for(;;) {
		(n, d) := sys->dirread(fd);
		if(n <= 0)
			break;
		for(i := 0; i < n; i++) {
			p := int d[i].name;
			if(p != me && p > best)
				best = p;
		}
	}
	return best;
}

kill(pid: int)
{
	if(pid < 0)
		return;
	fd := sys->open("/prog/" + string pid + "/ctl", Sys->OWRITE);
	if(fd != nil)
		sys->fprint(fd, "kill");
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

	for(a := args; a != nil; a = tl a) {
		if(hd a == "-v")
			testing->verbose(1);
	}

	run("Sizes", testSizes);
	run("Places", testPlaces);
	run("Slice", testSlice);

	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
