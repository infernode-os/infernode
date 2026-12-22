implement LimboArrayinitTest;

#
# An array whose elements read what it is assigned to:
#
#	a = array[] of {a[1], a[0]};
#
# The compiler stored the new array first and then its elements, so each
# read the new array's own: here two zeros.  Such an array is made in the
# frame now and moved when it is whole.  Run by
# tests/host/limbo_stale_test.sh too, under -c0 and -c1, from both compilers.
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "testing.m";
	testing: Testing;
	T: import testing;

LimboArrayinitTest: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/limbo_arrayinit_test.b";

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

R: adt
{
	n:	array of int;
	s:	array of string;
	c:	array of array of byte;
};

g: array of int;
gr: ref R;

first(a: array of int): int
{
	return a[0];
}

gfirst(): int
{
	return g[0];
}

bad(): int
{
	raise "bad";
}

same(t: ref T, got, want: array of int, what: string)
{
	t.asserteq(len got, len want, what + ": length");
	for(i := 0; i < len got && i < len want; i++)
		t.asserteq(got[i], want[i], sys->sprint("%s: element %d", what, i));
}

testLocal(t: ref T)
{
	a := array[] of {5, 6};
	a = array[] of {a[1], a[0]};
	same(t, a, array[] of {6, 5}, "swapped");
	a = array[] of {len a, a[0], 7};
	same(t, a, array[] of {2, 6, 7}, "its length");
	a = array[] of {8, 9};	# reads nothing: made in place
	same(t, a, array[] of {8, 9}, "constants");
	a = array[len a + 1] of {a[1], * => a[0]};
	same(t, a, array[] of {9, 8, 8}, "sized by itself");
	s := array[] of {"a", "b"};
	s = array[] of {s[1] + s[0], s[0]};
	t.assertseq(s[0] + s[1], "baa", "strings");
}

testGlobal(t: ref T)
{
	g = array[] of {5, 6};
	g = array[] of {g[1], g[0]};
	same(t, g, array[] of {6, 5}, "swapped");
	g = array[] of {1, gfirst()};
	same(t, g, array[] of {1, 6}, "read by a function");
	b := g;
	g = array[] of {b[1], b[0]};
	same(t, g, array[] of {6, 1}, "by another name");
}

testField(t: ref T)
{
	r := ref R(array[] of {5, 6}, array[] of {"a", "b"}, array[] of {array[3] of byte, array[4] of byte});
	r.n = array[] of {r.n[1], r.n[0]};
	same(t, r.n, array[] of {6, 5}, "ints");
	r.c = array[] of {r.c[1], r.c[0], r.c[0]};
	t.asserteq(len r.c[0], 4, "first array");
	t.asserteq(len r.c[1], 3, "second array");
	t.assert(r.c[1] == r.c[2], "one array twice");
	q := r;
	r.s = array[] of {q.s[1], q.s[0]};
	t.assertseq(r.s[0] + r.s[1], "ba", "by another reference");
	gr = r;
	gr.s = array[] of {gr.s[1], gr.s[0]};
	t.assertseq(r.s[0] + r.s[1], "ab", "a global's field");
}

testElement(t: ref T)
{
	a := array[] of {array[] of {1, 2}, array[] of {3, 4}};
	a[0] = array[] of {a[0][1], a[0][0], a[1][0]};
	same(t, a[0], array[] of {2, 1, 3}, "element");
	i := 1;
	a[i] = array[] of {a[1][1], a[i][0]};
	same(t, a[1], array[] of {4, 3}, "element by a variable");
}

testCall(t: ref T)
{
	a := array[] of {5, 6};
	a = array[] of {first(a), a[1]};
	same(t, a, array[] of {5, 6}, "passed to a function");
	same(t, array[] of {first(array[] of {a[1], a[0]}), a[0]}, array[] of {6, 5}, "in an argument");
}

testFill(t: ref T)
{
	r := ref R(array[] of {5, 6}, nil, nil);
	r.n = array[3] of {* => r.n[1]};
	same(t, r.n, array[] of {6, 6, 6}, "every element");
	r.n = array[4] of {1 to 2 => r.n[0], 0 => 9, * => len r.n};
	same(t, r.n, array[] of {9, 6, 6, 3}, "a range");
}

testNested(t: ref T)
{
	a := array[] of {array[] of {1, 2}};
	a = array[] of {array[] of {a[0][1]}, a[0]};
	same(t, a[0], array[] of {2}, "inner");
	same(t, a[1], array[] of {1, 2}, "outer");
}

# an element that raises leaves the array as it was
testRaised(t: ref T)
{
	g = array[] of {5, 6};
	{
		g = array[] of {1, bad(), 3};
	} exception {
	"bad" =>
		;
	}
	same(t, g, array[] of {5, 6}, "a global");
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

	run("Local", testLocal);
	run("Global", testGlobal);
	run("Field", testField);
	run("Element", testElement);
	run("Call", testCall);
	run("Fill", testFill);
	run("Nested", testNested);
	run("Raised", testRaised);

	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
