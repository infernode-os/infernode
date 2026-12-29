RImagefile: module 
{
	READGIFPATH:	con "/dis/lib/readgif.dis";
	READJPGPATH:	con "/dis/lib/readjpg.dis";
	READXBMPATH:	con "/dis/lib/readxbitmap.dis";
	READPICPATH:	con "/dis/lib/readpicfile.dis";
	READPNGPATH:	con "/dis/lib/readpng.dis";
	READWEBPPATH:	con "/dis/lib/readwebp.dis";
	READAVIFPATH:	con "/dis/lib/readavif.dis";
	READSVGPATH:	con "/dis/lib/readsvg.dis";

	Rawimage: adt
	{
		r:	Draw->Rect;
		cmap:    array of byte;
		transp:  int;	# transparency flag (only for nchans=1)
		trindex: byte;	# transparency index
		nchans:  int;
		chans:   array of array of byte;
		chandesc:int;

		fields:	int;    # defined by format
	};

	# chandesc
	CRGB:   con 0;  # three channels, no map
	CY:     con 1;  # one channel, luminance
	CRGB1:  con 2;  # one channel, map present
	CRGBA:  con 3;  # four channels: R, G, B, A

	init:	fn(bufio: Bufio);
	read:	fn(fd: ref Bufio->Iobuf): (ref Rawimage, string);
	readmulti:	fn(fd: ref Bufio->Iobuf): (array of ref Rawimage, string);
};

WImagefile: module 
{
	WRITEGIFPATH:	con "/dis/lib/writegif.dis";

	init:	fn(bufio: Bufio);
#	write:	fn(fd: ref Bufio->Iobuf, ref RImagefile->Rawimage): string;
	writeimage:	fn(fd: ref Bufio->Iobuf, image: ref Draw->Image): string;
};


Imageremap: module
{
	PATH:	con "/dis/lib/imageremap.dis";

	init:	fn(d: ref Draw->Display);
	remap:	fn(i: ref RImagefile->Rawimage, d: ref Draw->Display, errdiff: int): (ref Draw->Image, string);
};

Svgfiltered: module
{
	PATH:	con "/dis/lib/readsvg.dis";	# readsvg implements this too
	# What the <filter> named id in the SVG document doc makes of an
	# element's pixels: pix over r, as an RGBA32 image has them, its
	# box (x0 y0 x1 y1, in pixels too), scale pixels to a CSS px, the
	# viewport vw by vh, taint if currentcolor is in it, and clip, all that can show.  The pixels
	# after, and where; an error for no such filter.
	init:	fn(bufio: Bufio);
	filter:	fn(doc: array of byte, id: string, r: Draw->Rect, pix: array of byte, box: array of real,
			scale, vw, vh: real, taint: int, clip: Draw->Rect): (Draw->Rect, array of byte, string);
};

Svgimage: module
{
	PATH:	con "/dis/lib/readsvg.dis";	# readsvg implements this too
	# The SVG drawn on d, as the image it is drawn in (RGBA32,
	# premultiplied): what read gives, remapped, without taking the
	# picture to bytes and back.  Or nil and the reason.
	init:	fn(bufio: Bufio);
	image:	fn(fd: ref Bufio->Iobuf, d: ref Draw->Display): (ref Draw->Image, string);
};

Jpegscaled: module
{
	PATH:	con "/dis/lib/readjpg.dis";	# readjpg(2) implements this too
	# The image decoded at the smallest of 1, 1/2, 1/4 and 1/8 of its
	# size that is at least minw wide and minh high (libjpeg's
	# scale_num/scale_denom, by reduced inverse DCTs): (image, its own
	# width and height, nil), or nil and the reason.  0 by 0 is the
	# whole size.
	scaled:	fn(d: array of byte, minw, minh: int): (ref RImagefile->Rawimage, int, int, string);
};

Svgdrawn: module
{
	PATH:	con "/dis/lib/readsvg.dis";	# readsvg implements this too
	# The SVG document doc drawn over what img has, a unit a pixel; its
	# <image>s name pictures of pics (data-crop="x0 y0 x1 y1": that part
	# of it; data-smooth: enlarged between its pixels, not to them), or
	# are data: URLs.  A <g> in it may
	# be composited as a canvas's drawing is (HTML 4.12.5.1.24), over all
	# of img:
	#	data-op		a globalCompositeOperation
	#	data-clip	paths, "n" or "e" (the winding rule) before
	#			each, a "|" between two: their intersection
	#	data-shadow	"x y deviation red green blue alpha"
	# and a <conicGradient>, or a <radialGradient> from a circle (fx,
	# fy, fr) to another, be painted with
	init:	fn(bufio: Bufio);
	drawon:	fn(doc: array of byte, img: ref Draw->Image, pics: list of (string, ref Draw->Image)): string;
};
