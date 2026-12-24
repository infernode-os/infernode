implement ListenCaller;

#
# What a caller's command sees of the node that took its call, for
# tests/host/listen_caller_test.sh: run through cpu(1) as a user who is
# not the host owner, it says which processes are its user's and which
# are not, tries what prog(3) refuses such a user, and reports.
#
#	listen_caller tag		report, each line begun with tag
#	listen_caller tag kill		and write kill to every ctl of another user's it could open
#	listen_caller tag killgrp	and write killgrp to the ctl of each process of its own
#

include "sys.m";
	sys: Sys;
include "draw.m";

ListenCaller: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

tag: string;

Pr: adt {
	pid:	string;
	grp:	string;
	user:	string;
};

readfile(f: string): string
{
	fd := sys->open(f, Sys->OREAD);
	if(fd == nil)
		return nil;
	b := array[512] of byte;
	n := sys->read(fd, b, len b);
	if(n <= 0)
		return nil;
	return string b[0:n];
}

progs(): list of ref Pr
{
	fd := sys->open("/prog", Sys->OREAD);
	l: list of ref Pr;
	if(fd == nil)
		return nil;
	for(;;) {
		(n, d) := sys->dirread(fd);
		if(n <= 0)
			break;
		for(i := 0; i < n; i++) {
			(nf, f) := sys->tokenize(readfile("/prog/" + d[i].name + "/status"), " ");
			if(nf >= 3)
				l = ref Pr(d[i].name, hd tl f, hd tl tl f) :: l;
		}
	}
	return l;
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	if(len args < 2) {
		sys->fprint(sys->fildes(2), "usage: listen_caller tag [kill|killgrp]\n");
		raise "fail:usage";
	}
	tag = hd tl args + " ";
	what := "";
	if(len args > 2)
		what = hd tl tl args;

	# who this process is: /dev/user is the caller's own machine's
	# (cpu binds its /dev here), the status file is this node's
	ps := progs();
	pid := string sys->pctl(0, nil);
	me := "";
	for(l := ps; l != nil; l = tl l)
		if((hd l).pid == pid)
			me = (hd l).user;
	sys->print("%sCALLER-USER %s\n", tag, me);

	shared := 0;
	for(l = ps; l != nil; l = tl l) {
		p := hd l;
		if(p.user != me)
			continue;
		for(m := ps; m != nil; m = tl m)
			if((hd m).user != me && (hd m).grp == p.grp) {
				shared++;
				break;
			}
	}
	sys->print("%sCALLER-SHARES-GROUP %d\n", tag, shared);

	# open every Prog's files to others, if the kernel will
	d := sys->nulldir;
	d.mode = 8r666;
	widened := 0;
	for(l = ps; l != nil; l = tl l)
		if(sys->wstat("/prog/" + (hd l).pid + "/ctl", d) >= 0)
			widened++;
	sys->print("%sCALLER-WIDENED %d\n", tag, widened);

	opened := 0;
	for(l = ps; l != nil; l = tl l) {
		p := hd l;
		if(p.user == me)
			continue;
		fd := sys->open("/prog/" + p.pid + "/ctl", Sys->OWRITE);
		if(fd == nil)
			continue;
		opened++;
		if(what == "kill")
			sys->fprint(fd, "kill");
	}
	sys->print("%sCALLER-OPENED-OTHERS %d\n", tag, opened);

	if(what == "killgrp") {
		sys->print("%sCALLER-KILLGRP\n", tag);
		for(l = ps; l != nil; l = tl l)
			if((hd l).user == me) {
				fd := sys->open("/prog/" + (hd l).pid + "/ctl", Sys->OWRITE);
				if(fd != nil)
					sys->fprint(fd, "killgrp");
			}
	}
}
