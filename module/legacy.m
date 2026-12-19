#
# The legacy pieces, for a program that is an exception to the core.
#
# The common profile (/lib/sh/core) binds CNSA 2.0's pieces alone over
# each directory a protocol loads its pieces from; the others, the
# legacy pieces, stay beside them in /dis, out of that name space.  A
# program that must speak to peers that have not moved (a web browser's
# webfs, mail, 9front) is an exception: it calls bind first thing, in
# the process its protocols run in.  The exceptions are listed in
# /lib/sh/core, and tests/host/crypto_state_test.sh holds every process
# without the core to that list.
#
Legacy: module
{
	PATH:	con "/dis/lib/legacy.dis";

	# The directories the core view is bound over, each from the
	# directory of its name in CORE (a memfs the profile mounts)
	DIR:	con "/dis/lib/crypt";
	DIRS:	con "group sig suite proto";
	CORE:	con "/mnt/crypt";

	# In a name space of this process's own (FORKNS), the core view
	# taken off each of DIRS (that bind alone: what else is there, a
	# board's card, stays), so the legacy pieces beside the core are
	# there too.  nil, or why not.  Where there is no core view (a
	# name space the profile did not build) nothing changes.
	bind:	fn(): string;
};
