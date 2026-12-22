#
# The legacy pieces, for a program that is an exception to the core.
#
# A protocol loads its pieces from a directory under /dis/lib/crypt
# (tls(2): group, sig, suite; proto: the foreign protocols), and as
# built those directories hold CNSA 2.0's pieces alone: the core, which
# every name space has with nothing bound.  The others, the legacy
# pieces, are built into a tree of their own, /dis/legacy/crypt.  A
# program that must speak to peers that have not moved (a web browser's
# webfs, mail, 9front) is an exception: it calls bind first thing, in
# the process its protocols run in.  The exceptions are listed in
# /lib/sh/core, and tests/host/crypto_state_test.sh holds every process
# with the legacy pieces to that list.
#
Legacy: module
{
	PATH:	con "/dis/lib/legacy.dis";

	# The core's directories, and the tree whose directories of the
	# same names hold the legacy pieces
	DIR:	con "/dis/lib/crypt";
	DIRS:	con "group sig suite proto";
	TREE:	con "/dis/legacy/crypt";

	# In a name space of this process's own (FORKNS), each of TREE's
	# directories bound after the core's of its name, so the core's
	# pieces come first and the legacy ones are there too.  nil, or
	# why not: where TREE is not in the name space (a confined one
	# that was not given it) it says so, and nothing is bound.
	bind:	fn(): string;
};
