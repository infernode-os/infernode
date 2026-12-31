#
# cssom.m - computed values as a page's scripts read them
# (getComputedStyle; CSSOM 1 §6.7, §9).
#
Cssom: module
{
	PATH:	con "/dis/lib/web/cssom.dis";

	# dpr: device pixels to the CSS pixel, by which a style's lengths
	# are multiplied and these are not
	init:	fn(style: Style, css: Css, dpr: real);
	# prop's value in st, in CSS's syntax, or nil for a property that
	# is not kept in a style; pseudo: st is a pseudo-element's.  w and h
	# are the element's border box in device pixels (0 for none), which
	# a transform's percentages are of.
	value:	fn(st: ref Style->St, prop: string, w, h, pseudo: int): string;
	lenstr:	fn(l: Style->Len): string;	# a length as CSS writes it
	# the longhands value() answers, in alphabetical order
	names:	fn(): array of string;
	colour:	fn(st: ref Style->St, c: int): string;	# a pixel's, st's own for currentcolor
	num:	fn(v: real): string;
	physical:	fn(st: ref Style->St, p: string): string;	# a flow-relative property's physical one, or its own name
	length:	fn(px: real): string;	# device pixels as "npx"
};
