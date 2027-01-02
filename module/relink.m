#
# A module that has a variable only its start sets implements this too
#	implement Mymod, Relinked;
# if it is to be replaced in programs that began without it (relink(1)).
#
Relinked: module
{
	# sets what init would have, of the variables that are new.  It is
	# called in a copy of the module that nothing has set anything in.
	relinked:	fn();
};
