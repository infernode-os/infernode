#
# unorm.m - Unicode normalization forms (UAX #15).
#
# The data is lib/js/normalize (tools/unicode/mknorm.py), read the
# first time a character needs it.
#
Unorm: module
{
	PATH:	con "/dis/lib/unorm.dis";
	DATA:	con "/lib/js/normalize";

	NFC, NFD, NFKC, NFKD: con iota;

	init:	fn();

	# the characters s in a form, or an error (the data cannot be read)
	normalize:	fn(s: array of int, form: int): (array of int, string);

	# c's canonical combining class
	ccc:	fn(c: int): int;
};
