# Basic shapes (CSS Shapes 1 §3, 2 §3; SVG 2 §9 path data): an outline as
# lines and curves, to be filled (clip-path) or asked how far it reaches
# at each row (shape-outside).  Needs web/css.m and web/style.m first.

Shape: module
{
	PATH:	con "/dis/lib/web/shape.dis";

	# An outline: subpaths one after another.  op is m, l, c (a cubic)
	# or z; v holds the points each takes (1, 1, 3, 0), x and y in turn.
	Outline: adt {
		op:	array of byte;
		n:	int;
		v:	array of real;
		nv:	int;

		new:	fn(): ref Outline;
		move:	fn(o: self ref Outline, x, y: real);
		line:	fn(o: self ref Outline, x, y: real);
		curve:	fn(o: self ref Outline, x1, y1, x2, y2, x, y: real);
		quad:	fn(o: self ref Outline, x1, y1, x, y: real);
		arc:	fn(o: self ref Outline, rx, ry, angle: real, large, sweep: int, x, y: real);
		close:	fn(o: self ref Outline);
		ellipse:	fn(o: self ref Outline, cx, cy, rx, ry: real);
		# radii: horizontal then vertical, top left, top right,
		# bottom right, bottom left; scaled down where they overlap
		rrect:	fn(o: self ref Outline, x0, y0, x1, y1: real, r: array of real);
		at:	fn(o: self ref Outline): (real, real);	# the current point
		# x' = m[0]x + m[2]y + m[4], y' = m[1]x + m[3]y + m[5]
		map:	fn(o: self ref Outline, m: array of real): ref Outline;
		path:	fn(o: self ref Outline, dx, dy: real): ref Draw->Path;
		flat:	fn(o: self ref Outline): list of array of real;	# each subpath as a closed polygon
	};

	init:	fn(style: Style);
	# path data; not all of it well formed: what came before, and 0
	pathdata:	fn(d: string): (ref Outline, int);
	# where dist along o is, and which way it goes there, in radians: round
	# again if it is closed
	along:	fn(o: ref Outline, dist: Style->Len): (real, real, real);
	inside:	fn(polys: list of array of real, x, y: real, wind: int): int;	# wind: as fillpath's
	# a shape in a reference box of w by h whose top left is 0, 0; nil
	# for one that is no outline (an image)
	outline:	fn(sh: ref Style->Bshape, w, h: real): ref Outline;
	# the same moved out by by, its radii with it, as an outline goes
	# round it; nil for a shape with no radii of its own
	spread:	fn(sh: ref Style->Bshape, w, h, by: real): ref Outline;
	# How far right (side 1) or left (side 0) polygons reach in each of
	# the n rows from y0, a pixel each: None where they do not
	extents:	fn(polys: list of array of real, y0, n, side: int): array of real;
	# such extents once every point is a disc of radius m about it
	grow:	fn(e: array of real, m: real, side: int): array of real;
	None:	con 1e30;

	# matrices of 16, by columns (Transforms 2)
	unit:	fn(): array of real;
	mul:	fn(a, b: array of real): array of real;	# a after b
	det:	fn(m: array of real): real;
	# transform functions on a box of w by h, about x, y, z
	transform:	fn(l: array of ref Style->Tf, w, h, x, y, z: real): array of real;
	# perspective from d away, seen from x, y
	perspective:	fn(d, x, y: real): array of real;
};
