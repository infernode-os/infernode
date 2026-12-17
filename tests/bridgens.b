implement Bridgens;

#
# bridgens [name ...]: in the caller's name space, leave bound over
# /dis the bridges named (bridge(6)) and no others; with no names,
# the core alone, as on a machine whose image carries no bridge.
# It undoes, for each bridge not named, what boot did
# (rootunion(2)): its dis unmounted from /dis, and each directory
# under it from the directory of /dis it was unioned after.
#
# The one way a test makes a strict name space.  From sh, in an
# emulator of the test's own:
#	/dis/tests/bridgens.dis; tests/tlsclient tcp!127.0.0.1!4433
#	/dis/tests/bridgens.dis cnsa1; ...
# From Limbo, after pctl(FORKNS):
#	b := load Bridgens "/dis/tests/bridgens.dis";
#	b->init(nil, "bridgens" :: "cnsa1" :: nil);
# and then load TLS (or X509) afresh: each reads its pieces'
# directories when its init is called.
#
# A bridge named that the image does not carry is an error, since
# the test would otherwise pass for want of what it meant to try.
#

include "sys.m";
	sys: Sys;
include "draw.m";

Bridgens: module
{
	init:	fn(nil: ref Draw->Context, argv: list of string);
};

init(nil: ref Draw->Context, argv: list of string)
{
	sys = load Sys Sys->PATH;
	keep: list of string;
	if(argv != nil)
		keep = tl argv;
	for(l := keep; l != nil; l = tl l)
		if(sys->stat("/bridge/" + hd l + "/dis").t0 < 0){
			sys->fprint(sys->fildes(2), "bridgens: no bridge %s: %r\n", hd l);
			raise "fail:no bridge";
		}
	for(l = subdirs("/bridge"); l != nil; l = tl l)
		if(!member(keep, hd l))
			undo("/bridge/" + hd l + "/dis", "/dis");
}

# the deepest first: a directory's own union is found through its parent's
undo(src, dst: string)
{
	for(l := subdirs(src); l != nil; l = tl l)
		undo(src + "/" + hd l, dst + "/" + hd l);
	sys->unmount(src, dst);
}

subdirs(dir: string): list of string
{
	l: list of string;
	fd := sys->open(dir, Sys->OREAD);
	if(fd == nil)
		return nil;
	for(;;){
		(n, d) := sys->dirread(fd);
		if(n <= 0)
			break;
		for(i := 0; i < n; i++)
			if(d[i].mode & Sys->DMDIR)
				l = d[i].name :: l;
	}
	return l;
}

member(l: list of string, s: string): int
{
	for(; l != nil; l = tl l)
		if(hd l == s)
			return 1;
	return 0;
}
