#
# idna.m - host names in any script as DNS has them (UTS #46, as the
# WHATWG's URLs use it: CheckBidi and CheckJoiners, nontransitional).
#
Idna: module
{
	PATH:	con "/dis/lib/idna.dis";
	PROPS:	con "/lib/js/unicode";

	init:	fn(): string;

	# host as DNS has it: a name of ASCII characters alone, those
	# labels that have others encoded (xn--...).  A name that is ASCII
	# already comes back in lower case, as it is.  Nil and why if there
	# is no such name.
	toascii:	fn(host: string): (string, string);
};
