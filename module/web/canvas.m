#
# canvas.m - the bitmaps a page's scripts draw on: a <canvas>'s, an
# OffscreenCanvas's, an ImageBitmap's.
#
# What is drawn comes as an SVG document (readsvg(2)'s Svgdrawn) that
# lib/js/canvas.js writes of the calls made since the last; it is drawn
# over what the bitmap has.  Whether it has pixels the page may not read
# (taint) is kept with it.  Each realm has an instance of its own, and
# one process that calls it.
#
Canvas: module
{
	PATH:	con "/dis/lib/web/canvas.dis";

	init:	fn(d: ref Draw->Display): string;

	Bitmap: adt {
		id:	int;
		img:	ref Draw->Image;	# RGBA32, premultiplied, from 0,0
		opaque:	int;	# made with alpha: false: black where nothing is drawn, and no more to see through
		taint:	int;
	};

	new:	fn(w, h, opaque: int): ref Bitmap;	# nil: too large, or no room
	find:	fn(id: int): ref Bitmap;
	free:	fn(b: ref Bitmap);
	render:	fn(b: ref Bitmap, doc: string, pics: list of (string, ref Draw->Image)): string;
	put:	fn(b: ref Bitmap, img: ref Draw->Image);	# its pixels img's, from its corner
	# pixels as ImageData has them: red, green, blue, alpha, not premultiplied
	get:	fn(b: ref Bitmap, r: Draw->Rect): array of byte;
	set:	fn(b: ref Bitmap, r: Draw->Rect, d: array of byte, part: Draw->Rect);	# those of them in part
	# those pixels, in place, from sRGB (what a bitmap has) to the colour
	# space sp, or back: SPsrgb, SPp3 (Display P3), and those with SPlinear
	SPsrgb, SPp3: con iota;
	SPlinear: con 2;
	convert:	fn(d: array of byte, sp, back: int);
	png:	fn(b: ref Bitmap): array of byte;
};
