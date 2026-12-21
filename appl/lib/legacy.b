implement Legacy;

#
# The legacy pieces bound after the core's, in a process's own name
# space: see legacy(2).
#

include "sys.m";
	sys: Sys;

include "legacy.m";

bind(): string
{
	sys = load Sys Sys->PATH;
	(nil, dirs) := sys->tokenize(DIRS, " ");
	# all or nothing: a name space without the tree keeps the core whole
	for(l := dirs; l != nil; l = tl l)
		if(sys->stat(TREE + "/" + hd l).t0 < 0)
			return sys->sprint("legacy: the legacy pieces are not in this name space: %s/%s: %r", TREE, hd l);
	if(sys->pctl(Sys->FORKNS, nil) < 0)
		return sys->sprint("legacy: pctl FORKNS: %r");
	for(; dirs != nil; dirs = tl dirs){
		leg := TREE + "/" + hd dirs;
		core := DIR + "/" + hd dirs;
		# the core's proto holds nothing, and a package that keeps no
		# empty directory (an APK's assets) leaves it out
		if(sys->stat(core).t0 < 0)
			sys->create(core, Sys->OREAD, Sys->DMDIR | 8r755);
		# once: a process started by an exception has them already, and
		# a directory bound twice lists its pieces twice
		sys->unmount(leg, core);
		if(sys->bind(leg, core, Sys->MAFTER) < 0)
			return sys->sprint("legacy: bind %s after %s: %r", leg, core);
	}
	return nil;
}
