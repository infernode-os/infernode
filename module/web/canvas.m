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
		wide:	ref Draw->Image;	# the same drawn in Display P3, for a canvas or a picture that is; or nil
		follow:	int;	# to have one as soon as something that has is drawn on it
	};

	new:	fn(w, h, opaque: int): ref Bitmap;	# nil: too large, or no room
	find:	fn(id: int): ref Bitmap;
	free:	fn(b: ref Bitmap);
	widen:	fn(b: ref Bitmap, img: ref Draw->Image);	# given its wide: img, or (nil) what it has as it is
	render:	fn(b: ref Bitmap, doc: string, pics: list of (string, ref Bitmap)): string;
	put:	fn(b: ref Bitmap, img: ref Draw->Image);	# its pixels img's, from its corner
	# pixels as ImageData has them: red, green, blue, alpha, not
	# premultiplied, in the colour space sp: SPsrgb, SPp3 (Display P3),
	# and those with SPlinear
	get:	fn(b: ref Bitmap, r: Draw->Rect, sp: int): array of byte;
	set:	fn(b: ref Bitmap, r: Draw->Rect, d: array of byte, part: Draw->Rect, sp: int);	# those of them in part
	SPsrgb, SPp3: con iota;
	SPlinear: con 2;
	png:	fn(b: ref Bitmap): array of byte;
	# (over black, as a JPEG has no alpha; quality 1 to 100)
	jpeg:	fn(b: ref Bitmap, quality: int): array of byte;
};
