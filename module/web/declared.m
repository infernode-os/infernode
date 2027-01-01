#
# declared.m - declared values: what a property's declaration says, as
# CSSOM 1 (section 6.7.2) and each property's own specification write it.
#
# A value is matched against its property's syntax, which is text
# (lib/web/properties): one that does not match is no declaration, and
# one that does is written in its canonical form, a shorthand's as its
# longhands' too.  element.style, a rule's style, CSS.supports and the
# Typed OM are answered from it; the style engine reads tokens and does
# not use it.
#
Declared: module
{
	PATH:	con "/dis/lib/web/declared.dis";

	# nil, or why not
	init:	fn(style: Style, css: Css): string;
	# a property's own name in lower case (an alias's other), nil if
	# there is none of the name; --* is itself
	name:	fn(prop: string): string;
	# whether value is one of prop's, its canonical text, and what each
	# of prop's longhands is (prop itself alone, if it is none's
	# shorthand).  A value with a var() in it, of a shorthand, has
	# longhands of no text.
	declare:	fn(prop, value: string): (int, string, list of (string, string));
	# whether v is a value of prop, or prop no property known: for a
	# caller with an instance of this module to itself (it takes no lock)
	valid:	fn(prop: string, v: array of ref Css->Tok): int;
	# a shorthand's text from its longhands' (in longhands' order), nil
	# if it cannot say them
	assemble:	fn(prop: string, vals: array of string): string;
	longhands:	fn(prop: string): list of string;	# nil: prop is one
	shorthands:	fn(prop: string): list of string;	# those prop is a longhand of, of the most longhands first
	initial:	fn(prop: string): (string, int);	# and whether it is inherited
	names:	fn(): list of string;	# of every property and shorthand
	# a value of a <type> of lib/web/properties, and its canonical text
	typed:	fn(kind, value: string): (int, string);
};
