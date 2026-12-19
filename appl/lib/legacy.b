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
	# a directory the core has not made (a name space it never ran in,
	# a machine without that directory) has nothing to take off: no
	# unmount is asked for, and none goes through the kernel's error path
	for(; dirs != nil; dirs = tl dirs){
		if(sys->stat(CORE + "/" + hd dirs).t0 < 0)
			continue;
		sys->unmount(CORE + "/" + hd dirs, DIR + "/" + hd dirs);
	}
	return nil;
}
