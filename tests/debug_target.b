implement DebugTarget;

# The program tests/debug_test.b debugs. Its lines are found by the
# markers in their comments, so moving them is safe; keep the markers.

include "sys.m";
	sys: Sys;
include "draw.m";

DebugTarget: module
{
	init:	fn(nil: ref Draw->Context, args: list of string);
};

Pt: adt
{
	x, y:	int;
	name:	string;
};

count := 7;
label: string;	# set at run time: a string with a constant initialiser has no symbols (sbl.c isvis)

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	label = "glo" + string len "ba";
	n := 42;
	s := "hello";
	l := 1 :: 2 :: 3 :: nil;
	p := ref Pt(3, -4, "pt");
	b := big 1 << 40;
	r := 2.5;
	t := sum(n, len args);	# MARK:call
	count += t;	# MARK:after
	if(args != nil && tl args != nil && hd tl args == "spawn"){
		c := chan of int;
		spawn worker(c, 5);
		count += <-c;	# MARK:recv
	}
	if(args != nil && tl args != nil && hd tl args == "die")
		p = nil;
	sys->print("%d %s %d %d %bd %g %d %s\n", n, s, len l, p.x, b, r, count, label);	# MARK:die
}

worker(c: chan of int, n: int)
{
	v := n * 2;	# MARK:worker
	c <-= v;
}

sum(a, b: int): int
{
	c := a + b;	# MARK:sum
	return c;
}
