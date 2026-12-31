#
# smil - an SVG's animation elements (SVG 2 §19, SMIL): <set>,
# <animate>, <animateTransform>, <animateMotion> at one moment of the
# document's time, written into the attributes they animate
#
Smil: module
{
	PATH:	con "/dis/lib/web/smil.dis";

	init:	fn(css: Css, style: Style, shape: Shape);

	# d's animated attributes as they are at now, in seconds; settled:
	# no moment is meant but long after, and what repeats for ever is
	# left as it is without it
	apply:	fn(d: ref Dom->Doc, now: real, settled: int);
	pathabs:	fn(s: string): string;	# a path's data, all from the origin
	# n's attribute attr as they have it at now; whether any does
	valueat:	fn(d: ref Dom->Doc, n: int, attr: string, now: real): (int, string);
};
