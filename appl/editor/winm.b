implement Winm;

# win, returning at once: the window goes on without its caller

include "sys.m";
	sys: Sys;
include "draw.m";
include "sh.m";
include "editor.m";

Winm: module
{
	init: fn(ctxt: ref Draw->Context, argl: list of string);
};

init(ctxt: ref Draw->Context, argl: list of string)
{
	sys = load Sys Sys->PATH;
	win := load Command "/"+EDITOR+"/dis/win.dis";
	if(win == nil){
		sys->fprint(sys->fildes(2), "winm: cannot load win: %r\n");
		raise "fail:load";
	}
	spawn win->init(ctxt, argl);
}
