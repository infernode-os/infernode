implement Tidy;

include "sys.m";
	sys: Sys;
include "draw.m";

Tidy: module
{
	init: fn(nil: ref Draw->Context, nil: list of string);
};

cleanup()
{
	sys->print("clean\n");
}

init(nil: ref Draw->Context, nil: list of string)
{
	sys = load Sys Sys->PATH;
	sys->print("done\n");
}
