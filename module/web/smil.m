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
};
