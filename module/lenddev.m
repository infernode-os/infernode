#
# The devices a session on another machine is lent by default (cpu(1),
# rcmd(1)): the console, and a display nothing else is using.
#
Lenddev: module
{
	PATH:	con "/dis/lib/lenddev.dis";

	# A directory whose dev holds them, in a name space the caller must
	# have forked for the session, and no error; or why there is none.
	mkroot:	fn(): (string, string);
};
