implement Charon;
# experiment: wm/charon started restricted from outside (prog(3)), all of it
include "sys.m";
	sys: Sys;
include "draw.m";
Charon: module
{
	init: fn(ctxt: ref Draw->Context, argv: list of string);
};
init(ctxt: ref Draw->Context, argv: list of string)
{
	sys = load Sys Sys->PATH;
	fd := sys->open("/prog/"+string sys->pctl(0, nil)+"/ctl", Sys->OWRITE);
	if(fd == nil || sys->fprint(fd, "restricted") < 0)
		sys->fprint(sys->fildes(2), "charonlaunch: %r\n");
	fd = nil;
	done := chan of int;
	spawn go(ctxt, argv, done);
	<-done;
}
go(ctxt: ref Draw->Context, argv: list of string, done: chan of int)
{
	c := load Charon "/dis/wm/charonr.dis";
	if(c == nil)
		sys->fprint(sys->fildes(2), "charonlaunch: %r\n");
	done <-= 1;
	c->init(ctxt, argv);
}
