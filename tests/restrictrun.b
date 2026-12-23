implement Restrictrun;
# experiment: restrictrun cmd [arg ...]: the command run restricted (prog(3)), all of it
include "sys.m";
	sys: Sys;
include "draw.m";
include "sh.m";
Restrictrun: module
{
	init: fn(ctxt: ref Draw->Context, argv: list of string);
};
init(ctxt: ref Draw->Context, argv: list of string)
{
	sys = load Sys Sys->PATH;
	fd := sys->open("/prog/"+string sys->pctl(0, nil)+"/ctl", Sys->OWRITE);
	if(fd == nil || sys->fprint(fd, "restricted") < 0){
		sys->fprint(sys->fildes(2), "restrictrun: %r\n");
		raise "fail:restrict";
	}
	fd = nil;
	done := chan of string;
	spawn go(ctxt, tl argv, done);
	if((e := <-done) != nil)
		raise "fail:"+e;
}
go(ctxt: ref Draw->Context, argv: list of string, done: chan of string)
{
	sh := load Sh Sh->PATH;
	done <-= sh->run(ctxt, argv);
}
