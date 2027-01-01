#
# Developers whose programs the owner of this machine trusts, besides
# those of InferNode's releases (sign(3), dist(8)).  Their public keys are in the
# owner's secstore, in the file Name, a line each, encrypted as the keys of
# factotum are; they go in the kernel when the owner logs in.
#
Developers: module
{
	PATH:	con "/dis/lib/developers.dis";
	Name:	con "developers";

	init:	fn();

	# a public key's text, as a file has it: (its line, whose, its SHA-384, or why not)
	parse:	fn(text: string): (string, string, string, string);

	# The key whose line add is, trusted from the next start (or the one named
	# remove no longer), if pass and pin are the account's.  dir is dist(8)'s
	# state directory; nil, or why not.
	change:	fn(dir, addr, user, pass, pin, add, remove: string): string;

	# those dir says there are: (whose, the key's SHA-384)
	names:	fn(dir: string): list of (string, string);

	# At a login, conn open and root what the account's files are under: the keys
	# put in the kernel, which was told at the start to take those
	# and no others.  Whose they are, and what went wrong.
	grant:	fn(dir: string, conn: ref Dial->Connection, root: array of byte): (list of string, string);
};
