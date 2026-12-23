# SVG's filter primitives (Filter Effects 1 §9), on pixels: what a
# <filter> element, or CSS's filter functions made into primitives, do
# to a picture.  No drawing and no document: the caller (readsvg.b)
# resolves references, colours and feImage's pictures.

Svgfilter: module
{
	PATH:	con "/dis/lib/svgfilter.dis";

	# pixels over r, as an RGBA32 image has them: alpha, blue, green,
	# red, premultiplied; none (r empty) for nothing
	Pix: adt {
		r:	Draw->Rect;
		d:	array of byte;
	};

	# an element: a primitive, or what one holds (feFuncR, feMergeNode,
	# a light); its attributes with what its style sets put first, its
	# colours as "r g b a", each 0 to 255
	Prim: adt {
		op:	string;
		attrs:	list of (string, string);
		kids:	list of ref Prim;
		linear:	int;		# color-interpolation-filters: linearRGB
		taint:	int;		# its colour is currentcolor's (no displacement map may read it)
		pic:	ref Pix;	# feImage: its picture where it is drawn
		sub:	array of real;	# x0 y0 x1 y1, set by regions

		get:	fn(p: self ref Prim, name: string): string;
	};

	Filter: adt {
		el:	ref Prim;	# <filter>'s own attributes; nil: no region of its own
		prims:	array of ref Prim;
	};

	Env: adt {
		m:	array of real;	# user space to pixels: x' = m0 x + m2 y + m4, y' = m1 x + m3 y + m5
		box:	array of real;	# the element's bounding box, x0 y0 x1 y1
		vw, vh:	real;		# the viewport percentages are of
		clip:	Draw->Rect;	# no pixel outside this can show
		taint:	int;		# the element's picture is tainted already
	};

	init:	fn();
	# the filter region and each primitive's subregion, in user space
	# (feImage's callers need them); nil: the region is empty
	regions:	fn(f: ref Filter, e: ref Env): array of real;
	# x0 y0 x1 y1 in user space as pixels
	pixels:	fn(b: array of real, e: ref Env): Draw->Rect;
	apply:	fn(src: ref Pix, f: ref Filter, e: ref Env): ref Pix;
	# a over b, as many pixels each, mixed by a mix-blend-mode
	blend:	fn(a, b: array of byte, mode: string): array of byte;

	# a Gaussian blur in place of w by h such pixels; beyond the edges
	# is nothing, the edge's pixels, the other side's, or a mirror
	Enone, Eduplicate, Ewrap, Emirror: con iota;
	blur:	fn(d: array of byte, w, h: int, sx, sy: real, edge: int);
	# a length, a number or a percentage (of basis), calc() too
	number:	fn(s: string, basis, em, dflt: real): real;
};
