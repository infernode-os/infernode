#
# counter.m - counter styles (CSS Counter Styles 3): how a counter's
# value is written, by the styles the specification predefines, by those
# a page defines with @counter-style, and by symbols().
#
# A name is as list-style-type or counter() gives it.  symbols() is a
# name too: "symbols(" and its type and symbols, each symbol quoted, as
# symbols makes it from the function's arguments.
#
# A name of a shadow tree's own is followed by the scope it is used in:
# "foo\u0001a\u0001b" is the foo of scope a, else of b, the tree a's
# host is in, else the document's.  define takes such a name: the
# style's own scope is the first.
#
# Include css.m first.
#
Counter: module
{
	PATH:	con "/dis/lib/web/counter.dis";

	init:	fn(c: Css);

	# forget what pages defined
	reset:	fn();

	# an @counter-style's name and block; 0 if it is not one
	define:	fn(prelude, blk: array of ref Css->Tok): int;

	# a style's canonical name, its case put right if it is
	# predefined; one not defined is written as decimal is
	canon:	fn(name: string): string;

	# whether a page defined it, over any predefined
	defined:	fn(name: string): int;

	# whether it is, or extends, a disclosure triangle
	disclosure:	fn(name: string): int;

	# symbols()'s name, nil if its arguments are not right
	symbols:	fn(args: array of ref Css->Tok): string;

	# v in the style: the number alone, and as a marker, with the
	# style's prefix and suffix
	represent:	fn(name: string, v: int): string;
	marker:	fn(name: string, v: int): string;
};
