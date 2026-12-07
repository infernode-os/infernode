#
# Growing the root at boot (rootunion(2)): a tree unioned after
# another, level by level, and an image's bridges (bridge(6)) unioned
# over /dis.  The emulator's first module (emuinit) and the native
# kernel's (osinit) both load it, the kernel's from its built-in root:
# it needs Sys alone.
#

Rootunion: module
{
	PATH:	con "/dis/lib/rootunion.dis";

	# Bind src after dst, then the same for each subdirectory both
	# have: a union binds one level, and below it the name
	# dst/lib is still the first lib of the union, the one that was
	# there, with src's behind it out of reach.  (1, nil) if src is
	# bound; (0, nil) if there is no src, which is no error;
	# otherwise the first bind that failed, src's own or one below
	# it (the rest are still made).
	union:	fn(src, dst: string): (int, string);

	# For each directory base/bridge/NAME that has a dis, in the
	# order of their names, union(base/bridge/NAME/dis, dis): the
	# (source, error) of each, the error nil if it is bound.  nil
	# where base carries no bridge.
	bridges:	fn(base, dis: string): list of (string, string);
};
