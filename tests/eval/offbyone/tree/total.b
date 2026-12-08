implement Total;

include "sys.m";
	sys: Sys;
include "draw.m";

Total: module
{
	init: fn(nil: ref Draw->Context, nil: list of string);
};

init(nil: ref Draw->Context, nil: list of string)
{
	sys = load Sys Sys->PATH;
	a := array[] of {1, 2, 3, 4, 5};
	t := 0;
	for(i := 0; i <= len a; i++)
		t += a[i];
	sys->print("%d\n", t);
}
