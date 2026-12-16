implement Nsprobe;

#
# nsprobe - try things in the name space it is run in, and say what
# happened to each: a test's stand-in for a program confined there.
#
#	nsprobe verb arg ... verb arg ...
#
# One line of output for each verb, "verb arg: ok" (with what was read
# or listed, for read and ls) or "verb arg: no: " and the system's
# error.  It loads nothing but Sys, which is built in, so that it runs
# in a name space with nothing in it.
#
#	open f		open for reading
#	read f		the first line of f
#	write f		open for writing, without truncating; nothing written
#	trunc f		open for writing, truncating
#	create f	create a file (and leave it)
#	mkdir d		create a directory
#	remove f
#	wstat f		set f's mode to what it is
#	ls d		the names in d, sorted, on one line
#	stat f
#	cd d
#	bind src	bind src onto /tmp (an attach, if src is a #-name)
#	pctl flag	newns forkns nodevs newenv newfd (keeping 0 1 2)
#

include "sys.m";
	sys: Sys;
include "draw.m";

Nsprobe: module
{
	init: fn(nil: ref Draw->Context, argv: list of string);
};

init(nil: ref Draw->Context, argv: list of string)
{
	sys = load Sys Sys->PATH;
	if(argv != nil)
		argv = tl argv;
	for(; argv != nil && tl argv != nil; argv = tl tl argv)
		sys->print("%s %s: %s\n", hd argv, hd tl argv, probe(hd argv, hd tl argv));
}

no(): string
{
	return sys->sprint("no: %r");
}

probe(verb, arg: string): string
{
	case verb {
	"open" =>
		if(sys->open(arg, Sys->OREAD) == nil)
			return no();
	"read" =>
		fd := sys->open(arg, Sys->OREAD);
		if(fd == nil)
			return no();
		buf := array[256] of byte;
		n := sys->read(fd, buf, len buf);
		if(n < 0)
			return no();
		s := string buf[0:n];
		for(i := 0; i < len s; i++)
			if(s[i] == '\n'){
				s = s[0:i];
				break;
			}
		return "ok " + s;
	"write" =>
		if(sys->open(arg, Sys->OWRITE) == nil)
			return no();
	"trunc" =>
		if(sys->open(arg, Sys->OWRITE|Sys->OTRUNC) == nil)
			return no();
	"create" =>
		if(sys->create(arg, Sys->OWRITE, 8r644) == nil)
			return no();
	"mkdir" =>
		if(sys->create(arg, Sys->OREAD, Sys->DMDIR|8r755) == nil)
			return no();
	"remove" =>
		if(sys->remove(arg) < 0)
			return no();
	"wstat" =>
		(ok, d) := sys->stat(arg);
		if(ok < 0)
			return no();
		nd := sys->nulldir;
		nd.mode = d.mode;
		if(sys->wstat(arg, nd) < 0)
			return no();
	"stat" =>
		(ok, nil) := sys->stat(arg);
		if(ok < 0)
			return no();
	"ls" =>
		fd := sys->open(arg, Sys->OREAD);
		if(fd == nil)
			return no();
		names: list of string;
		for(;;){
			(n, d) := sys->dirread(fd);
			if(n < 0)
				return no();
			if(n == 0)
				break;
			for(i := 0; i < n; i++)
				names = insert(d[i].name, names);
		}
		s := "ok";
		for(; names != nil; names = tl names)
			s += " " + hd names;
		return s;
	"cd" =>
		if(sys->chdir(arg) < 0)
			return no();
	"bind" =>
		if(sys->bind(arg, "/tmp", Sys->MREPL) < 0)
			return no();
	"pctl" =>
		flag := 0;
		fds: list of int;
		case arg {
		"newns" =>	flag = Sys->NEWNS;
		"forkns" =>	flag = Sys->FORKNS;
		"nodevs" =>	flag = Sys->NODEVS;
		"newenv" =>	flag = Sys->NEWENV;
		"newfd" =>	flag = Sys->NEWFD; fds = 0 :: 1 :: 2 :: nil;
		* =>	return "no: unknown flag";
		}
		if(sys->pctl(flag, fds) < 0)
			return no();
	* =>
		return "no: unknown verb";
	}
	return "ok";
}

# into a list kept in order
insert(s: string, l: list of string): list of string
{
	if(l == nil || s <= hd l)
		return s :: l;
	return hd l :: insert(s, tl l);
}
