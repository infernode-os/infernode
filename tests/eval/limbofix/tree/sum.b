implement Sum;

include "sys.m";
	sys: Sys;
include "draw.m";

Sum: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	total := 0
	for(args = tl args; args != nil; args = tl args)
		total += int hd args;
	sys->print("%d\n", total);
}
