implement Limbobatch;

#
# limbobatch dir: compile each dir/*.b with /dis/limbo.dis, for
# tools/limbofuzz -H.  For x.b, the module is x.dis and what limbo
# said x.out; a line for each on standard output: its name, then ok,
# error, "time", or the exception that ended it.
#

include "sys.m";
	sys: Sys;
include "draw.m";
include "readdir.m";

Limbobatch: module
{
	init:	fn(ctxt: ref Draw->Context, argv: list of string);
};

Command: module
{
	init:	fn(ctxt: ref Draw->Context, argv: list of string);
};

Limit: con 20000;	# ms

init(nil: ref Draw->Context, argv: list of string)
{
	sys = load Sys Sys->PATH;
	readdir := load Readdir Readdir->PATH;
	dir := hd tl argv;
	(d, nil) := readdir->init(dir, Readdir->NAME);
	for(i := 0; i < len d; i++){
		n := d[i].name;
		if(len n < 3 || n[len n-2:] != ".b")
			continue;
		pidc := chan of int;
		done := chan[1] of string;
		tick := chan[1] of int;
		spawn compile(dir + "/" + n[0:len n-2], pidc, done);
		pid := <-pidc;
		spawn timer(tick, pidc);
		tpid := <-pidc;
		r: string;
		alt{
		r = <-done =>
			kill(tpid, "kill");
		<-tick =>
			kill(pid, "killgrp");
			r = "time";
		}
		sys->print("@ %s %s\n", n, r);
	}
	sys->print("@ end\n");
}

timer(tick: chan of int, pidc: chan of int)
{
	pidc <-= sys->pctl(0, nil);
	sys->sleep(Limit);
	tick <-= 1;
}

kill(pid: int, how: string)
{
	fd := sys->open("#p/" + string pid + "/ctl", Sys->OWRITE);
	if(fd != nil)
		sys->fprint(fd, "%s", how);
}

compile(f: string, pidc: chan of int, done: chan of string)
{
	pid := sys->pctl(Sys->NEWPGRP|Sys->FORKFD, nil);
	fd := sys->create(f + ".out", Sys->OWRITE, 8r666);
	sys->dup(fd.fd, 1);
	sys->dup(fd.fd, 2);
	fd = nil;
	pidc <-= pid;
	limbo := load Command "/dis/limbo.dis";
	r := "ok";
	{
		limbo->init(nil, "limbo" :: "-I/module" :: "-o" :: f + ".dis" :: f + ".b" :: nil);
	} exception e {
	"fail:*" =>
		r = "error";
	"*" =>
		r = "exception " + e;
	}
	done <-= r;
}
