implement Faulttrace;

# faulttrace_test.sh's program: faults of its own caught by a "*" handler
# that says nothing, which only emu's -E shows; an exception raised with
# other text is not one.

include "sys.m";
	sys: Sys;
include "draw.m";

Faulttrace: module
{
	init:	fn(nil: ref Draw->Context, nil: list of string);
};

A: adt {
	x:	int;
};

field(a: ref A): int
{
	return a.x;
}

element(a: array of int, i: int): int
{
	return a[i];
}

init(nil: ref Draw->Context, nil: list of string)
{
	sys = load Sys Sys->PATH;
	n := 0;
	for(i := 0; i < 5; i++) {
		{
			n += field(nil);
		} exception {
		"*" =>
			n++;
		}
	}
	{
		n += element(array[3] of int, 7);
	} exception {
	"*" =>
		n++;
	}
	{
		raise "mine";
	} exception {
	"*" =>
		n++;
	}
	sys->print("caught %d\n", n);
}
