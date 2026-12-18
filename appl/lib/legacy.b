implement Legacy;

#
# The core view off a process's own name space: see legacy(2).
#

include "sys.m";
	sys: Sys;

include "legacy.m";

bind(): string
{
	sys = load Sys Sys->PATH;
	if(sys->pctl(Sys->FORKNS, nil) < 0)
		return sys->sprint("legacy: pctl FORKNS: %r");
	(nil, dirs) := sys->tokenize(DIRS, " ");
	for(; dirs != nil; dirs = tl dirs)
		sys->unmount(CORE + "/" + hd dirs, DIR + "/" + hd dirs);	# none there: nothing to take off
	return nil;
}
