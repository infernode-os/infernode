implement LimboImplementsTest, Other;

#
# A module of two interfaces that holds references to functions that are in
# neither.  The compilers put such a function in the list of each interface
# but gave it one frame between them, so the call through the reference was
# an "invalid mframe" (limbo/types.c and appl/cmd/limbo/types.b, addiface).
# And one that is in an interface was called by its place in that, where the
# list is of both: another function, or none (ofself).
#

include "sys.m";
	sys: Sys;
include "draw.m";
include "testing.m";
	testing: Testing;
	T: import testing;

LimboImplementsTest: module
{
	both:	fn(n: int): int;
	init:	fn(nil: ref Draw->Context, args: list of string);
};

Other: module
{
	both:	fn(n: int): int;
	three:	fn(n: int): int;
	none:	fn();
};

SRCFILE: con "/tests/limbo_implements_test.b";

h: ref fn(n: int): int;
tab: array of ref fn(n: int): int;

twice(n: int): int { return 2*n; }
plus(n: int): int { return n+1; }
three(n: int): int { return 3*n; }
both(n: int): int { return 4*n; }
none() { }
apply(f: ref fn(n: int): int, n: int): int { return f(n); }

testrefs(t: ref T)
{
	h = twice;
	tab = array[] of {twice, plus, three};
	t.asserteq(h(3), 6, "a function in neither, by a variable");
	t.asserteq(tab[1](4), 5, "in neither, by an array");
	t.asserteq(tab[2](5), 15, "in one, by an array");
	t.asserteq(apply(three, 6), 18, "in one, as an argument");
	h = both;
	t.asserteq(h(6), 24, "in both");
}

testother(t: ref T)
{
	o := load Other "$self";
	t.assert(o != nil, "the module by its other interface");
	if(o != nil)
		t.asserteq(o->three(7)+o->both(1), 25, "called by that");
}

passed, failed: int;

run(name: string, f: ref fn(t: ref T))
{
	t := testing->newTsrc(name, SRCFILE);
	{
		f(t);
	}exception{
	"*" =>
		t.failed = 1;
	}
	if(testing->done(t))
		passed++;
	else
		failed++;
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	testing = load Testing Testing->PATH;
	if(testing == nil)
		raise "fail:cannot load testing module";
	testing->init();
	for(a := args; a != nil; a = tl a)
		if(hd a == "-v")
			testing->verbose(1);
	run("References", testrefs);
	run("Other", testother);
	if(testing->summary(passed, failed, 0) > 0)
		raise "fail:tests failed";
}
