implement RImagefile, Svgfiltered, Svgdrawn, Svgimage;

#
# SVG image rasterizer for Inferno
#
# Renders SVG (Scalable Vector Graphics) to raster Rawimage format.
# Supports the subset of SVG commonly used by Wikipedia:
#   - Basic shapes: rect, circle, ellipse, line, polyline, polygon
#   - Path element with M, L, H, V, C, S, Q, T, A, Z commands
#   - Groups (g) with transform attributes
#   - Transforms: translate, scale, rotate, matrix
#   - Fill and stroke (solid colors)
#   - Opacity and fill-opacity
#   - viewBox and viewport sizing
#   - Text elements (basic positioning)
#   - Linear and radial gradients: href'd stops, units, gradientTransform,
#     focal points, spreadMethod, stop-opacity
#   - use (an element or a symbol, by href or xlink:href), defs
#   - clip-path and mask (by url(#id), in user space: clipPathUnits and
#     maskContentUnits objectBoundingBox are not done), the element
#     drawn into a layer and through their coverage; what they name
#     may come after what names it
#   - Style attributes (inline)
#
# Uses Inferno's XML parser for SVG parsing.  Shapes are drawn as
# anti-aliased paths by the draw device (Image.fillpath and
# Image.strokepath in draw-image(2)) into an off-screen image, whose
# pixels are then returned: the decoder needs /dev/draw in its
# namespace.
#

include "sys.m";
	sys: Sys;

include "draw.m";
	draw: Draw;
	Display, Image, Path, Point, Rect: import draw;

include "math.m";
	math: Math;

include "bufio.m";
	bufio: Bufio;
	Iobuf: import bufio;

include "imagefile.m";

include "imgload.m";

include "xml.m";
	xml: Xml;
	Item, Attribute, Attributes, Parser: import xml;

include "svgfilter.m";
	svgfilter: Svgfilter;
	Pix, Prim: import svgfilter;

include "outlinefont.m";
	ofont: OutlineFont;
	Face: import ofont;

# Default canvas size when viewBox is not specified
DEFAULT_WIDTH:	con 300;
DEFAULT_HEIGHT:	con 150;

# Color values
Color: adt {
	r:	int;
	g:	int;
	b:	int;
	a:	int;	# 0-255
};

# 2D affine transform matrix [a b c; d e f; 0 0 1]
Matrix: adt {
	a:	real;
	b:	real;
	c:	real;	# translate x
	d:	real;
	e:	real;
	f:	real;	# translate y
};

# Path segment types
SEG_MOVETO:	con 0;
SEG_LINETO:	con 1;
SEG_CUBICTO:	con 2;
SEG_QUADTO:	con 3;
SEG_CLOSE:	con 4;
SEG_PART:	con 5;	# a SEG_CUBICTO, more of the same command's to come: no vertex for a marker

# Path segment
Segment: adt {
	stype:	int;
	x1:	real;
	y1:	real;
	x2:	real;
	y2:	real;
	x3:	real;
	y3:	real;
};

# Rendering style
Style: adt {
	fill:		ref Color;
	stroke:		ref Color;
	stroke_width:	real;
	opacity:	real;	# the element's, times its groups': multiplies down
	fill_opacity:	real;	# inherited, not multiplied
	stroke_opacity:	real;
	font_size:	real;
	fill_rule:	int;	# as fillpath's: ~0 non-zero, 1 even-odd
	cap:		int;	# Draw->Capbutt ...
	join:		int;	# Draw->Joinmiter ...
	color:		ref Color;	# the color property: what currentColor is (inherited)
	fillurl:	string;	# fill: url(#id): the paint server's id
	strokeurl:	string;
	family:	int;	# text: Fsans, Fserif, Fmono (inherited)
	bold:	int;
	anchor:	int;	# text-anchor: 0 start, 1 middle, 2 end
	hidden:	int;	# visibility: not visible (inherited)
	nonscale:	real;	# vector-effect: non-scaling-stroke: the canvas's pixels to a user unit of the stroke's, else 0
	dash:	array of real;	# stroke-dasharray, an even count; nil for a solid line (inherited)
	dashoff:	real;
	markers:	array of string;	# the ids of marker-start, marker-mid and marker-end's; nil for none (inherited)
	order:	string;	# paint-order: "fsm", the fill, the stroke and the markers (inherited)
	fctx, sctx:	ref Context;	# its fill or stroke is that of the element whose marker this is in
	miter:	real;	# stroke-miterlimit (inherited)
};

# the element a marker is drawn for: what context-fill and
# context-stroke are, and where its gradients are measured
Context: adt {
	style:	ref Style;
	box:	array of real;
	xform:	ref Matrix;
};

Fsans, Fserif, Fmono: con iota;

# Gradient stop
GradStop: adt {
	offset:	real;
	color:	ref Color;
	opacity:	real;
};

# Gradient definition
Gradient: adt {
	id:		string;
	linear:		int;	# 1=linear, 0=radial
	x1, y1:	real;
	x2, y2:	real;
	cx, cy, r:	real;
	fx, fy:	real;
	stops:		list of ref GradStop;
	transform:	ref Matrix;
	href:		string;	# the gradient it takes what it does not say from
	fr:	real;	# the circle it starts from (gconic: the angle, in radians)
	kind:	int;	# 0, or Gcone, Gconic
	user:		int;	# gradientUnits="userSpaceOnUse"
	spread:		int;	# Spad, Sreflect, Srepeat
	set:		int;	# the G* bits of the attributes it gives
	pct:		int;	# and of those, the percentages
	linearrgb:	int;	# color-interpolation
};

Spad, Sreflect, Srepeat: con iota;
Gcone, Gconic: con iota + 1;	# a canvas's (Svgdrawn)
Gx1, Gy1, Gx2, Gy2, Gcx, Gcy, Gr, Gfx, Gfy, Gunits, Gtransform, Gspread: con 1<<iota;

# SVG rendering context
Canvas: adt {
	width:		int;
	height:		int;
	img:		ref Image;	# drawn into by the draw device
	viewbox_x:	real;
	viewbox_y:	real;
	viewbox_w:	real;
	viewbox_h:	real;
	blank:	int;	# its viewBox has no area
	defs:		list of ref Gradient;
	transform:	ref Matrix;
	ids:		list of ref Idref;	# every element with an id, where it is
};

# An element with an id: what clip-path, mask and use name, wherever in
# the document it is, found before drawing begins (they are often
# after what uses them); drawn again from its mark
Idref: adt {
	id:	string;
	name:	string;
	attrs:	Attributes;
	mark:	ref Xml->Mark;
	up:	cyclic ref Idref;	# the element it is in
};

# drawing a clip path's or a mask's content, or a use's target: how
# deep, so that one naming itself ends
refdepth := 0;
MAXREFDEPTH: con 8;
clipping := 0;		# drawing a clip path: geometry alone, filled white
noblendnext := 0;	# the next element is drawn into a layer to be blended
nofilternext := 0;	# the next element is drawn into a layer to be filtered
noclipnext := 0;	# the next element is drawn into a layer its clip or mask is applied to: not again

curparser: ref Parser;	# the document being drawn: where a pattern's content is

display: ref Display;

init(iomod: Bufio)
{
	if(sys == nil)
		sys = load Sys Sys->PATH;
	draw = load Draw Draw->PATH;
	bufio = iomod;
	xml = load Xml Xml->PATH;
	if(xml != nil)
		xml->init();
	math = load Math Math->PATH;
}

read(fd: ref Iobuf): (ref Rawimage, string)
{
	(a, err) := readarray(fd);
	if(a != nil)
		return (a[0], err);
	return (nil, err);
}

readmulti(fd: ref Iobuf): (array of ref Rawimage, string)
{
	(a, err) := readarray(fd);
	if(a == nil)
		return (nil, err);
	return (a, err);
}

readarray(fd: ref Iobuf): (array of ref Rawimage, string)
{
	# a fault in the drawing is the image's, not its caller's (a page
	# painting one as a background was left blank)
	{
		return readarray1(fd);
	} exception e {
	"*" =>
		return (nil, "SVG: " + e);
	}
}

readarray1(fd: ref Iobuf): (array of ref Rawimage, string)
{
	if(display == nil)
		display = Display.allocate(nil);
	if(display == nil)
		return (nil, sys->sprint("SVG: cannot open the draw device: %r"));
	(canvas, err) := drawn(fd);
	if(canvas == nil)
		return (nil, err);

	# Convert canvas to Rawimage
	raw := canvas_to_rawimage(canvas);
	a := array[1] of { raw };
	return (a, "");
}

image(fd: ref Iobuf, d: ref Display): (ref Image, string)
{
	display = d;
	{
		(canvas, err) := drawn(fd);
		if(canvas == nil)
			return (nil, err);
		return (canvas.img, nil);
	} exception e {
	"*" =>
		return (nil, "SVG: " + e);
	}
}

drawn(fd: ref Iobuf): (ref Canvas, string)
{
	if(xml == nil)
		return (nil, "SVG: cannot load XML parser");

	# Parse SVG XML
	(parser, perr) := xml->fopen(fd, "svg", nil, nil);
	if(parser == nil)
		return (nil, "SVG: XML parse error: " + perr);

	# Find the <svg> root element
	(canvas, svgerr) := parse_svg(parser);
	if(svgerr != nil)
		return (nil, svgerr);
	if(canvas.img == nil)
		return (nil, sys->sprint("SVG: cannot make a %dx%d image: %r", canvas.width, canvas.height));
	return (canvas, nil);
}

# Parse the SVG document
parse_svg(parser: ref Parser): (ref Canvas, string)
{
	canvas: ref Canvas;

	# Find SVG root element
	for(;;) {
		item := parser.next();
		if(item == nil)
			break;

		pick t := item {
		Tag =>
			if(t.name == "svg") {
				canvas = new_canvas(t.attrs);
				if(canvas.img == nil)
					return (canvas, "");	# no memory for it: drawn says so
				if(canvas.blank)
					return (canvas, "");
				curparser = parser;
				rules = nil;
				nrules = 0;
				m0 := parser.mark();
				parser.down();
				scanids(parser, canvas, ref Idref(nil, "svg", t.attrs, m0, nil));
				parser.up();
				if(rules != nil)
					rootback(canvas, sheetattrs("svg", t.attrs));	# (what its <style> gives it: svg-img-with-external-stylesheet)
				pregradients(parser, canvas);
				parser.goto(m0);
				parser.down();
				# the root's own fill, stroke, color and style pass down
				# like any element's (an icon's <svg fill="none"
				# stroke="currentColor">)
				if(filterprop(t.attrs) != nil) {
					# a filter on the root: all of it as one
					parser.goto(m0);
					render_element(parser, canvas, "g", without(t.attrs, "transform"), canvas.transform, default_style());
					return (canvas, "");
				}
				render_children(parser, canvas, canvas.transform, parse_style(sheetattrs("svg", t.attrs), default_style()));
				parser.up();
				return (canvas, "");
			}
		}
	}

	return (nil, "SVG: no <svg> element found");
}

# ---- a canvas's drawing (Svgdrawn) ----

onto: ref Image;	# what drawon draws on, while it does
ontopics: list of (string, ref Image);

drawon(doc: array of byte, img: ref Image, pics: list of (string, ref Image)): string
{
	if(xml == nil)
		return "SVG: cannot load XML parser";
	odisplay := display;
	display = img.display;
	(onto, ontopics) = (img, pics);
	err: string;
	{
		(parser, perr) := xml->fopen(bufio->aopen(doc), "svg", nil, nil);
		if(parser == nil)
			err = "SVG: XML parse error: " + perr;
		else
			(nil, err) = parse_svg(parser);
	} exception e {
	"*" =>
		err = "SVG: " + e;
	}
	(onto, ontopics) = (nil, nil);
	curparser = nil;
	display = odisplay;
	return err;
}

# a <g> of it: its children drawn apart, and what that makes, and its
# shadow first, composited over all the canvas within the clip
canvasgroup(parser: ref Parser, canvas: ref Canvas, attrs: Attributes, xform: ref Matrix, style: ref Style)
{
	dst := canvas.img;
	op := attrs.get("data-op");
	if(op == nil)
		op = "source-over";
	sh := parse_numbers(attrs.get("data-shadow"));
	if(len sh < 7)
		sh = nil;
	(cr, cov) := cliparea(dst.clipr, attrs.get("data-clip"));
	parser.down();
	if(cr.dx() <= 0 || cr.dy() <= 0) {
		skip_element(parser);
		parser.up();
		return;
	}
	if(op == "source-over" && cov == nil && sh == nil) {
		oclip := dst.clipr;
		dst.clipr = cr;
		render_children(parser, canvas, xform, style);
		dst.clipr = oclip;
		parser.up();
		return;
	}
	lr := cr;
	so := Point(0, 0);
	if(sh != nil) {
		# (what is off the canvas may have its shadow on it)
		so = Point(int sh[0], int sh[1]);
		lr = lr.combine(cr.subpt(so).inset(-int (3.0 * sh[2]) - 2));
	}
	if(lr.dx() > 3*MAXLAYER)
		lr.max.x = lr.min.x + 3*MAXLAYER;
	if(lr.dy() > 3*MAXLAYER)
		lr.max.y = lr.min.y + 3*MAXLAYER;
	layer := display.newimage(lr, Draw->RGBA32, 0, Draw->Transparent);
	if(layer == nil) {
		skip_element(parser);
		parser.up();
		return;
	}
	canvas.img = layer;
	{
		render_children(parser, canvas, xform, style);
	} exception {
	"*" =>
		;
	}
	canvas.img = dst;
	parser.up();
	if(sh != nil && sh[6] > 0.0 && (s := castshadow(layer, sh)) != nil)
		composite(dst, s, cr, op, cov);
	composite(dst, layer, cr, op, cov);
}

# layer's shape in the shadow's colour, blurred and moved
castshadow(layer: ref Image, sh: array of real): ref Image
{
	r := layer.r;
	n := 4 * r.dx() * r.dy();
	a := array[n] of byte;
	if(layer.readpixels(r, a) != n)
		return nil;
	if(sh[2] > 0.0) {
		if(!loadfilters())
			return nil;
		for(i := 0; i < n; i += 4)
			a[i+1] = a[i+2] = a[i+3] = byte 0;
		svgfilter->blur(a, r.dx(), r.dy(), sh[2], sh[2], Svgfilter->Enone);
	}
	t := array[256] of {* => array[4] of byte};
	for(i := 0; i < 256; i++) {
		k := real i * sh[6] / 255.0;
		t[i] = array[] of {byte (k * 255.0 / 1.0), byte (k * sh[5]), byte (k * sh[4]), byte (k * sh[3])};
	}
	for(i = 0; i < n; i += 4)
		a[i:] = t[int a[i]];
	s := display.newimage(r.addpt(Point(int sh[0], int sh[1])), Draw->RGBA32, 0, Draw->Transparent);
	if(s != nil)
		s.writepixels(s.r, a);
	return s;
}

# src over dst in cr by op, as much as cov covers (nil: all)
composite(dst, src: ref Image, cr: Rect, op: string, cov: ref Image)
{
	dop := -1;
	case op {
	"source-over" =>	dop = Draw->SoverD;
	"source-in" =>	dop = Draw->SinD;
	"source-out" =>	dop = Draw->SoutD;
	"source-atop" =>	dop = Draw->SatopD;
	"destination-over" =>	dop = Draw->DoverS;
	"destination-in" =>	dop = Draw->DinS;
	"destination-out" =>	dop = Draw->DoutS;
	"destination-atop" =>	dop = Draw->DatopS;
	"copy" =>	dop = Draw->S;
	"xor" =>	dop = Draw->SxorD;
	}
	if(dop == Draw->SoverD) {
		dst.gendraw(cr, src, cr.min, cov, cr.min);
		return;
	}
	n := 4 * cr.dx() * cr.dy();
	# all of cr is composited with, src or no
	res := display.newimage(cr, Draw->RGBA32, 0, Draw->Transparent);
	if(res == nil)
		return;
	if(dop >= 0) {
		from := display.newimage(cr, Draw->RGBA32, 0, Draw->Transparent);
		if(from == nil)
			return;
		from.drawop(cr, src, nil, cr.min, Draw->S);
		res.drawop(cr, dst, nil, cr.min, Draw->S);
		res.drawop(cr, from, nil, cr.min, dop);
	} else {
		if(!loadfilters())
			return;
		if(op == "lighter")
			op = "plus-lighter";
		(a, b) := (array[n] of byte, array[n] of byte);
		res.drawop(cr, src, nil, cr.min, Draw->S);
		if(res.readpixels(cr, a) != n)
			return;
		res.drawop(cr, dst, nil, cr.min, Draw->S);
		if(res.readpixels(cr, b) != n)
			return;
		res.writepixels(cr, svgfilter->blend(a, b, op));
	}
	if(cov != nil) {
		(a, b) := (array[n] of byte, array[n] of byte);
		c := array[n/4] of byte;
		was := display.newimage(cr, Draw->RGBA32, 0, Draw->Transparent);
		if(was == nil || res.readpixels(cr, a) != n || cov.readpixels(cr, c) != n/4)
			return;
		was.drawop(cr, dst, nil, cr.min, Draw->S);
		if(was.readpixels(cr, b) != n)
			return;
		for(i := 0; i < n; i++) {
			k := int c[i>>2];
			a[i] = byte ((int a[i] * k + int b[i] * (255 - k) + 127) / 255);
		}
		res.writepixels(cr, a);
	}
	dst.drawop(cr, res, nil, cr.min, Draw->S);
}

# where all the paths of a data-clip are, within r: a rectangle, and how
# much of each of its pixels where that is not all of them (GREY8, over it)
cliparea(r: Rect, clip: string): (Rect, ref Image)
{
	cov: ref Image;
	id := ref Matrix(1.0, 0.0, 0.0, 0.0, 1.0, 0.0);
	paths: list of (int, list of ref Segment);
	for(i := 0; i < len clip; ) {
		for(j := i; j < len clip && clip[j] != '|'; j++)
			;
		path := parse_path_data(clip[i+1:j]);
		(ok, pr) := wholerect(path);
		if(ok) {
			(r, ok) = r.clip(pr);
			if(!ok)
				return (Rect((0, 0), (0, 0)), nil);
		} else {
			rule := ~0;
			if(clip[i] == 'e')
				rule = 1;
			paths = (rule, path) :: paths;
		}
		i = j + 1;
	}
	for(; paths != nil; paths = tl paths) {
		(rule, path) := hd paths;
		m := display.newimage(r, Draw->GREY8, 0, Draw->Black);
		if(m == nil)
			return (Rect((0, 0), (0, 0)), nil);
		if(path != nil)
			m.fillpath(topath(path, id), rule, display.white, (0, 0));
		if(cov != nil) {
			both := display.newimage(r, Draw->GREY8, 0, Draw->Black);
			if(both == nil)
				return (Rect((0, 0), (0, 0)), nil);
			both.draw(r, cov, m, r.min);
			m = both;
		}
		cov = m;
	}
	return (r, cov);
}

# whether a path is one rectangle whose sides are between pixels
wholerect(path: list of ref Segment): (int, Rect)
{
	none := Rect((0, 0), (0, 0));
	p := array[4] of Point;
	n := 0;
	for(; path != nil; path = tl path) {
		g := hd path;
		if(g.stype == SEG_CLOSE) {
			if(tl path != nil)
				return (0, none);
			break;
		}
		if(g.stype != SEG_LINETO && (g.stype != SEG_MOVETO || n != 0) || !whole(g.x1) || !whole(g.y1))
			return (0, none);
		q := Point(int g.x1, int g.y1);
		if(n == 4) {
			if(!q.eq(p[0]))
				return (0, none);
			continue;
		}
		p[n++] = q;
	}
	if(n != 4)
		return (0, none);
	if(p[0].x == p[1].x && p[1].y == p[2].y && p[2].x == p[3].x && p[3].y == p[0].y ||
	   p[0].y == p[1].y && p[1].x == p[2].x && p[2].y == p[3].y && p[3].x == p[0].x)
		return (1, Rect(p[0], p[2]).canon());
	return (0, none);
}

without(a: Attributes, name: string): Attributes
{
	r: list of Xml->Attribute;
	for(l := a.attrs; l != nil; l = tl l)
		if((hd l).name != name)
			r = hd l :: r;
	return Attributes(r);
}

# Create a new canvas from SVG attributes
rootback(c: ref Canvas, attrs: Attributes)
{
	if((rs := attrs.get("style")) != nil) {
		bg := extract_style_prop(rs, "background-color");
		if(bg == nil)
			bg = extract_style_prop(rs, "background");
		if(bg != nil && (bc := parse_color(bg)) != nil && (bsrc := paint(bc, 1.0)) != nil && c.img != nil)
			c.img.draw(c.img.r, bsrc, nil, (0, 0));
	}
}

new_canvas(attrs: Attributes): ref Canvas
{
	# a percentage is of a viewport this image has not got: the default
	width := rootlen(attrs.get("width"), real DEFAULT_WIDTH);
	height := rootlen(attrs.get("height"), real DEFAULT_HEIGHT);

	c := ref Canvas;
	c.blank = 0;
	# Limbo's conversion rounds: adding 0.5 first made an 8 by 8 SVG 9 by 9
	c.width = int width;
	c.height = int height;
	if(c.width <= 0) c.width = DEFAULT_WIDTH;
	if(c.height <= 0) c.height = DEFAULT_HEIGHT;
	# Clamp to reasonable size
	if(c.width > 4096) c.width = 4096;
	if(c.height > 4096) c.height = 4096;

	if(onto != nil) {
		c.img = onto;
		(c.width, c.height) = (onto.r.dx(), onto.r.dy());
		(c.viewbox_x, c.viewbox_y, c.viewbox_w, c.viewbox_h) = (0.0, 0.0, real c.width, real c.height);
		(vbw, vbh) = (c.viewbox_w, c.viewbox_h);
		c.transform = ref Matrix(1.0, 0.0, 0.0, 0.0, 1.0, 0.0);
		return c;
	}

	# transparent where nothing is drawn: a viewer shows it on its own
	# background, a web page on the page's
	c.img = display.newimage(Rect((0, 0), (c.width, c.height)), Draw->RGBA32, 0, Draw->Transparent);
	# the root element's CSS background covers the whole canvas
	# (aspect-ratio/replaced-element-004)
	rootback(c, attrs);

	c.viewbox_x = 0.0;
	c.viewbox_y = 0.0;
	c.viewbox_w = real c.width;
	c.viewbox_h = real c.height;

	# Parse viewBox
	vb := attrs.get("viewBox");
	if(vb == nil)
		vb = attrs.get("viewbox");
	if(vb != nil) {
		parts := split_whitespace_comma(vb);
		if(len parts >= 4 && (real parts[2] < 0.0 || real parts[3] < 0.0))
			;	# (an error: as if there were none)
		else if(len parts >= 4 && (real parts[2] == 0.0 || real parts[3] == 0.0))
			c.blank = 1;	# (SVG 2 §8.6: nothing is drawn)
		else if(len parts >= 4) {
			c.viewbox_x = real parts[0];
			c.viewbox_y = real parts[1];
			c.viewbox_w = real parts[2];
			c.viewbox_h = real parts[3];
		}
	}

	vbw = c.viewbox_w;
	vbh = c.viewbox_h;
	if(len (dv := split_whitespace_comma(attrs.get("data-view"))) == 2)	# (page.b's, for a drawing with its edges moved out)
		(vbw, vbh) = (real dv[0], real dv[1]);

	# Compute transform from viewBox to viewport, as preserveAspectRatio
	# says (SVG 2 §8.7): none stretches; else one scale, meet (within)
	# or slice (covering), aligned by xMin/xMid/xMax and YMin/YMid/YMax
	sx := real c.width / c.viewbox_w;
	sy := real c.height / c.viewbox_h;
	align := "xMidYMid";
	slice := 0;
	par := attrs.get("preserveAspectRatio");
	if(par != nil) {
		parts := split_whitespace_comma(par);
		for(i := 0; i < len parts; i++) {
			case parts[i] {
			"none" =>	align = "none";
			"slice" =>	slice = 1;
			"meet" =>	slice = 0;
			* =>
				if(len parts[i] >= 8 && parts[i][0] == 'x')
					align = parts[i];
			}
		}
	}
	if(align == "none")
		c.transform = ref Matrix(sx, 0.0, -c.viewbox_x * sx, 0.0, sy, -c.viewbox_y * sy);
	else {
		scale := sx;
		if(slice && sy > scale || !slice && sy < scale)
			scale = sy;
		ax := 0.5;
		ay := 0.5;
		case align[1:4] {
		"Min" =>	ax = 0.0;
		"Max" =>	ax = 1.0;
		}
		case align[5:8] {
		"Min" =>	ay = 0.0;
		"Max" =>	ay = 1.0;
		}
		tx := (real c.width - c.viewbox_w * scale) * ax - c.viewbox_x * scale;
		ty := (real c.height - c.viewbox_h * scale) * ay - c.viewbox_y * scale;
		c.transform = ref Matrix(scale, 0.0, tx, 0.0, scale, ty);
	}
	c.defs = nil;

	return c;
}

# every gradient with an id, wherever it is: a fill names one in <defs>
# at the end as often as before it (MediaWiki's logo, its flower's 16)
pregradients(parser: ref Parser, canvas: ref Canvas)
{
	for(l := canvas.ids; l != nil; l = tl l) {
		r := hd l;
		g: ref Gradient;
		parser.goto(r.mark);
		case r.name {
		"linearGradient" =>
			g = parse_linear_gradient(parser, r.attrs, parse_style(r.attrs, outer(r)));
		"radialGradient" or "conicGradient" =>
			g = parse_radial_gradient(parser, r.attrs, parse_style(r.attrs, outer(r)));
			if(r.name == "conicGradient")
				(g.kind, g.fr) = (Gconic, real r.attrs.get("fr"));
			else if(r.attrs.get("fr") != nil && onto != nil)
				g.kind = Gcone;
		}
		if(g != nil)
			canvas.defs = g :: canvas.defs;
	}
}

# every element with an id, where it is
scanids(parser: ref Parser, canvas: ref Canvas, up: ref Idref)
{
	for(;;) {
		item := parser.next();
		if(item == nil)
			break;
		pick t := item {
		Tag =>
			me := ref Idref(t.attrs.get("id"), t.name, t.attrs, parser.mark(), up);
			if(me.id != nil)
				canvas.ids = me :: canvas.ids;
			parser.down();
			if(t.name == "style") {
				for(u := up; u != nil && u.attrs.get("data-own") == nil; u = u.up)
					if(u.up == nil)
						paged = u.attrs.get("data-page") != nil;
				sheetrules(stylecss(parser));
				paged = 0;
			} else
				scanids(parser, canvas, me);
			parser.up();
		}
	}
}

# ---- style sheets: <style> (SVG 2 §6.3) ----
#
# What drawing programs write: Illustrator's .cls-1{fill:#c8e8eb}, a
# rule a class, on every shape (Kubernetes' icons were black).  Rules
# of type, class and id selectors, compounds of them and lists, are
# taken; one with a combinator, a pseudo-class or an attribute is not.
# A rule's declarations come after the element's presentation
# attributes and before its style attribute, by specificity then
# order (Cascade 4).

Rule: adt {
	tag:	string;	# nil for any
	id:	string;
	classes:	list of string;
	spec:	int;	# id << 16 | classes << 8 | type
	order:	int;
	decls:	string;
};
rules: list of ref Rule;
nrules := 0;

stylecss(parser: ref Parser): string
{
	t := "";
	for(;;) {
		item := parser.next();
		if(item == nil)
			break;
		pick x := item {
		Text =>
			t += x.ch;
		}
	}
	return t;
}

paged := 0;	# page.b wrote the drawing: what it computes of a style sheet's is in its elements

unstyled(body: string): string
{
	r := "";
	for(l := split_semicolons(body); l != nil; l = tl l) {
		(name, value) := split_colon(hd l);
		case nm := lower(trim(name)) {
		"color" or "fill" or "stroke" or "opacity" or "visibility" or "display" or "filter" or "clip-path" or "mask" or "mix-blend-mode" or
		"isolation" or "transform" or "transform-origin" or "transform-box" or "stop-color" or "stop-opacity" or "flood-color" or "flood-opacity" or
		"lighting-color" or "paint-order" or "vector-effect" or "mask-type" or "x" or "y" or "width" or "height" or "cx" or "cy" or "r" or "rx" or "ry" or "d" or
		"fill-opacity" or "fill-rule" or "clip-rule" or "stroke-width" or "stroke-linecap" or "stroke-linejoin" or "stroke-miterlimit" or
		"stroke-dasharray" or "stroke-dashoffset" or "stroke-opacity" or "text-anchor" =>
			;
		* =>
			if(nm != nil)
				r += name + ":" + value + ";";
		}
	}
	return r;
}

sheetrules(css: string)
{
	# comments out, then selector { declarations } until the end;
	# an at-rule's block is passed over
	c := "";
	for(i := 0; i < len css; i++) {
		if(i + 1 < len css && css[i] == '/' && css[i+1] == '*') {
			for(i += 2; i + 1 < len css && !(css[i] == '*' && css[i+1] == '/'); i++)
				;
			i++;
			continue;
		}
		c[len c] = css[i];
	}
	for(i = 0; i < len c; ) {
		j := i;
		while(j < len c && c[j] != '{')
			j++;
		if(j >= len c)
			break;
		sel := trim(c[i:j]);
		k := j + 1;
		depth := 1;
		while(k < len c && depth > 0) {
			if(c[k] == '{')
				depth++;
			else if(c[k] == '}')
				depth--;
			k++;
		}
		body := c[j+1:k-1];
		i = k;
		if(len sel > 0 && sel[0] == '@') {
			if(len sel > 6 && sel[0:6] == "@media" && lightmedia(sel[6:]))
				sheetrules(body);
			continue;
		}
		(nil, sl) := sys->tokenize(sel, ",");
		for(; sl != nil; sl = tl sl)
			if((r := compound(trim(hd sl))) != nil) {
				r.decls = body;
				if(paged)
					r.decls = unstyled(body);
				r.order = nrules++;
				rules = r :: rules;
			}
	}
}

# whether the media query q is a light screen's, as pictures are drawn
# here: a type alone, or prefers-color-scheme's; no other is looked at
lightmedia(q: string): int
{
	w := "";
	for(i := 0; i < len q; i++)
		if(q[i] != ' ' && q[i] != '\n' && q[i] != '\t' && q[i] != '\r')
			w[len w] = q[i];
	case w {
	"all" or "screen" or "(prefers-color-scheme:light)" or "screenand(prefers-color-scheme:light)" =>
		return 1;
	}
	return 0;
}

# a compound selector: type, .class, #id; nil for anything else
compound(sel: string): ref Rule
{
	if(sel == nil)
		return nil;
	r := ref Rule(nil, nil, nil, 0, 0, nil);
	i := 0;
	if(len sel >= 5 && sel[0:5] == ":root") {
		(r.tag, r.spec) = ("svg", 1 << 8);	# (a nested svg too: rare)
		if((i = 5) < len sel && sel[i] != '.' && sel[i] != '#')
			return nil;
	}
	while(i < len sel) {
		c := sel[i];
		j := i + 1;
		while(j < len sel && sel[j] != '.' && sel[j] != '#' && identc(sel[j]))
			j++;
		case c {
		'.' =>
			if(j == i + 1)
				return nil;
			r.classes = sel[i+1:j] :: r.classes;
			r.spec += 1 << 8;
		'#' =>
			if(j == i + 1 || r.id != nil)
				return nil;
			r.id = sel[i+1:j];
			r.spec += 1 << 16;
		'*' =>
			if(i != 0)
				return nil;
		* =>
			if(i != 0 || !identc(c))
				return nil;
			r.tag = sel[i:j];
			r.spec += 1;
		}
		if(j < len sel && !(sel[j] == '.' || sel[j] == '#'))
			return nil;	# a combinator, a pseudo-class, an attribute
		i = j;
	}
	return r;
}

identc(c: int): int
{
	return c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' || c == '-' || c == '_' || c >= 16r80;
}

# the element's attributes with the rules that match it put before its
# style attribute
sheetattrs(name: string, attrs: Attributes): Attributes
{
	if(rules == nil)
		return attrs;
	id := attrs.get("id");
	(nil, cl) := sys->tokenize(attrs.get("class"), " \t\n\r");
	m: list of ref Rule;
	for(l := rules; l != nil; l = tl l) {
		r := hd l;
		if(r.tag != nil && r.tag != name || r.id != nil && r.id != id)
			continue;
		ok := 1;
		for(rc := r.classes; ok && rc != nil; rc = tl rc)
			ok = member(hd rc, cl);
		if(ok)
			m = r :: m;
	}
	if(m == nil)
		return attrs;
	# by specificity, then order: the later wins
	a := array[len m] of ref Rule;
	for(i := 0; m != nil; m = tl m)
		a[i++] = hd m;
	for(i = 1; i < len a; i++)
		for(j := i; j > 0 && (a[j].spec < a[j-1].spec || a[j].spec == a[j-1].spec && a[j].order < a[j-1].order); j--)
			(a[j], a[j-1]) = (a[j-1], a[j]);
	st := "";
	for(i = 0; i < len a; i++)
		st += a[i].decls + ";";
	r: list of Xml->Attribute;
	for(al := attrs.attrs; al != nil; al = tl al)
		if((hd al).name == "style")
			st += (hd al).value;
		else
			r = hd al :: r;
	r = Xml->Attribute("style", st) :: r;
	return Attributes(r);
}

member(s: string, l: list of string): int
{
	for(; l != nil; l = tl l)
		if(hd l == s)
			return 1;
	return 0;
}

findid(canvas: ref Canvas, id: string): ref Idref
{
	for(l := canvas.ids; l != nil; l = tl l)
		if((hd l).id == id)
			return hd l;
	for(i := 0; i < len id && id[i] != '%'; i++)
		;
	if(i < len id && (u := unpct(id)) != id)
		return findid(canvas, u);
	return nil;
}

# a fragment's %20s
unpct(s: string): string
{
	b := array of byte s;
	o := 0;
	for(i := 0; i < len b; i++) {
		if(b[i] == byte '%' && i + 2 < len b && (h := hexdigit(int b[i+1])) >= 0 && (l := hexdigit(int b[i+2])) >= 0) {
			b[o++] = byte (h*16 + l);
			i += 2;
		} else
			b[o++] = b[i];
	}
	return string b[0:o];
}

# what el inherits where it is, for its contents drawn elsewhere (a
# marker's, a pattern's, a clip path's): not its groups' opacity
outer(r: ref Idref): ref Style
{
	l: list of ref Idref;
	for(u := r.up; u != nil && u.attrs.get("data-own") == nil; u = u.up)
		l = u :: l;
	s := default_style();
	for(; l != nil; l = tl l)
		s = parse_style(sheetattrs((hd l).name, (hd l).attrs), s);
	(s.opacity, s.nonscale) = (1.0, 0.0);
	return s;
}

# the id in a url(#id), or nil
urlref(v: string): string
{
	v = trim(v);
	if(len v < 6 || lower(v[0:4]) != "url(")
		return nil;
	v = trim(v[4:len v - 1]);
	if(len v > 1 && (v[0] == '"' || v[0] == '\'') && v[len v - 1] == v[0])
		v = trim(v[1:len v - 1]);
	if(len v < 2 || v[0] != '#')
		return nil;
	return v[1:];
}

# a property an element's own style attribute or attribute gives it
ownprop(attrs: Attributes, name: string): string
{
	if((so := attrs.get("style")) != nil && (v := extract_style_prop(so, name)) != nil)
		return trim(v);
	return trim(attrs.get(name));
}

# an element's clip-path or mask, from its attribute or its style attribute
clipprop(attrs: Attributes, name: string): string
{
	v := attrs.get(name);
	if((st := attrs.get("style")) != nil && (sv := extract_style_prop(st, name)) != nil)
		v = sv;
	return urlref(v);
}

# a property of an element's, from its style attribute or its own
style_of(r: ref Idref, name: string): string
{
	if((st := r.attrs.get("style")) != nil && (v := extract_style_prop(st, name)) != nil)
		return trim(v);
	return r.attrs.get(name);
}

# <image> whose href is data: (an image loads nothing: what makes the
# markup puts the file there), fitted as preserveAspectRatio says: each
# pixel the picture's nearest, or where it is drawn smaller the mean of
# those it covers
render_image(canvas: ref Canvas, attrs: Attributes, xform: ref Matrix, style: ref Style)
{
	h := attrs.get("href");
	if(h == nil)
		h = attrs.get("xlink:href");
	h = trim(h);
	img: ref Image;
	for(pl := ontopics; pl != nil && img == nil; pl = tl pl)
		if((hd pl).t0 == h)
			img = (hd pl).t1;
	if(img == nil)
	if(len h < 5 || lower(h[0:5]) != "data:" || refdepth >= MAXREFDEPTH || style.opacity <= 0.0 || style.hidden)
		return;
	if(img == nil && (doc := svgdata(h)) != nil) {
		drawdocument(canvas, doc, attrs, xform, style);
		return;
	}
	if(img == nil)
		img = dataimage(h);
	else {
		if(style.hidden || style.opacity <= 0.0)
			return;
		if(len (cp := parse_numbers(attrs.get("data-crop"))) == 4) {
			pr := Rect((int cp[0], int cp[1]), (int cp[2], int cp[3]));
			part := display.newimage(pr, Draw->RGBA32, 0, Draw->Transparent);
			if(part == nil)
				return;
			part.draw(pr, img, nil, pr.min);
			img = part;
		}
	}
	if(img == nil || img.r.dx() <= 0 || img.r.dy() <= 0)
		return;
	(iw, ih) := (img.r.dx(), img.r.dy());
	x := px(attrs.get("x"), 0.0);
	y := py(attrs.get("y"), 0.0);
	w := px(attrs.get("width"), -1.0);
	ht := py(attrs.get("height"), -1.0);
	if(w < 0.0 && ht < 0.0)
		(w, ht) = (real iw, real ih);
	else if(w < 0.0)
		w = ht * real iw / real ih;
	else if(ht < 0.0)
		ht = w * real ih / real iw;
	if(w <= 0.0 || ht <= 0.0)
		return;
	path := ref Segment(SEG_MOVETO, x, y, 0.0, 0.0, 0.0, 0.0) :: ref Segment(SEG_LINETO, x + w, y, 0.0, 0.0, 0.0, 0.0) ::
		ref Segment(SEG_LINETO, x + w, y + ht, 0.0, 0.0, 0.0, 0.0) :: ref Segment(SEG_LINETO, x, y + ht, 0.0, 0.0, 0.0, 0.0) ::
		ref Segment(SEG_CLOSE, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0) :: nil;
	par := trim(attrs.get("preserveAspectRatio"));
	(kx, ky) := (w / real iw, ht / real ih);
	if(par != "none") {
		slice := len par > 5 && par[len par - 5:] == "slice";
		if((ky < kx) != slice)
			kx = ky;
		else
			ky = kx;
		(ax, ay) := (0.5, 0.5);
		if(len par >= 8) {
			case par[0:4] {
			"xMin" => ax = 0.0;
			"xMax" => ax = 1.0;
			}
			case par[4:8] {
			"YMin" => ay = 0.0;
			"YMax" => ay = 1.0;
			}
		}
		x += (w - kx * real iw) * ax;
		y += (ht - ky * real ih) * ay;
	}
	(nil, r, ok) := bounds(canvas, path, xform, 0.0);
	if(!ok)
		return;
	m := matrix_multiply(xform, ref Matrix(kx, 0.0, x, 0.0, ky, y));
	det := m.a*m.e - m.b*m.d;
	if(det > -1e-12 && det < 1e-12)
		return;
	src := display.newimage(Rect((0, 0), (iw, ih)), Draw->RGBA32, 0, Draw->Transparent);
	if(src == nil)
		return;
	src.draw(src.r, img, nil, img.r.min);
	sd := array[iw*ih*4] of byte;
	if(src.readpixels(src.r, sd) < 0)
		return;
	inv := ref Matrix(m.e/det, -m.b/det, (m.b*m.f - m.c*m.e)/det, -m.d/det, m.a/det, (m.c*m.d - m.a*m.f)/det);
	# how much of the picture a pixel covers, each way
	nx := int (sqrt(inv.a*inv.a + inv.b*inv.b) + 0.25);
	ny := int (sqrt(inv.d*inv.d + inv.e*inv.e) + 0.25);
	if(nx < 1) nx = 1;
	if(ny < 1) ny = 1;
	(dw, dh) := (r.dx(), r.dy());
	buf := array[dw*dh*4] of {* => byte 0};
	o := 0;
	if(attrs.get("data-smooth") != nil && nx == 1 && ny == 1 && !(m.b == 0.0 && m.d == 0.0 && m.a == 1.0 && m.e == 1.0 && whole(m.c) && whole(m.f)))
		bilinear(buf, dw, dh, r.min, inv, sd, iw, ih);
	else
	for(j := 0; j < dh; j++) {
		Y := real (r.min.y + j) + 0.5;
		for(i := 0; i < dw; i++) {
			X := real (r.min.x + i) + 0.5;
			cx := int floor(inv.a*X + inv.b*Y + inv.c + 1e-6 - real (nx - 1) / 2.0);
			cy := int floor(inv.d*X + inv.e*Y + inv.f + 1e-6 - real (ny - 1) / 2.0);
			if(nx == 1 && ny == 1) {
				if(cx >= 0 && cx < iw && cy >= 0 && cy < ih) {
					q := (cy*iw + cx)*4;
					buf[o:] = sd[q:q+4];
				}
			} else {
				t := array[4] of {* => 0};
				n := 0;
				for(v := cy; v < cy + ny; v++)
					for(u := cx; u < cx + nx; u++)
						if(u >= 0 && u < iw && v >= 0 && v < ih) {
							q := (v*iw + u)*4;
							for(k := 0; k < 4; k++)
								t[k] += int sd[q+k];
							n++;
						}
				if(n > 0)
					for(k := 0; k < 4; k++)
						buf[o+k] = byte ((t[k] + n/2) / n);
			}
			o += 4;
		}
	}
	gimg := display.newimage(r, Draw->RGBA32, 0, Draw->Transparent);
	mask := display.newimage(r, Draw->GREY8, 0, Draw->Black);
	if(gimg == nil || mask == nil)
		return;
	gimg.writepixels(r, buf);
	op := style.opacity;
	if(op > 1.0)
		op = 1.0;
	g := int (op * 255.0);
	grey := display.newimage(Rect((0, 0), (1, 1)), Draw->GREY8, 1, g << 24 | g << 16 | g << 8 | 16rFF);
	if(grey == nil)
		return;
	mask.fillpath(topath(path, xform), ~0, grey, (0, 0));
	canvas.img.gendraw(r, gimg, r.min, mask, r.min);
}

# the iw by ih picture sd between its pixels, by the four about each
# point, its edges going on
bilinear(buf: array of byte, dw, dh: int, at: Point, inv: ref Matrix, sd: array of byte, iw, ih: int)
{
	o := 0;
	for(j := 0; j < dh; j++) {
		Y := real (at.y + j) + 0.5;
		for(i := 0; i < dw; i++) {
			X := real (at.x + i) + 0.5;
			u := inv.a*X + inv.b*Y + inv.c - 0.5;
			v := inv.d*X + inv.e*Y + inv.f - 0.5;
			(fu, fv) := (floor(u), floor(v));
			(x0, y0) := (int fu, int fv);
			(wx, wy) := (int ((u - fu) * 256.0), int ((v - fv) * 256.0));
			(x1, y1) := (x0 + 1, y0 + 1);
			if(x0 < -1 || y0 < -1 || x0 >= iw || y0 >= ih) {
				o += 4;
				continue;
			}
			if(x0 < 0) x0 = 0;
			if(y0 < 0) y0 = 0;
			if(x1 >= iw) x1 = iw - 1;
			if(y1 >= ih) y1 = ih - 1;
			(a, b, c, d) := ((y0*iw + x0)*4, (y0*iw + x1)*4, (y1*iw + x0)*4, (y1*iw + x1)*4);
			(wa, wb, wc, wd) := ((256-wx)*(256-wy), wx*(256-wy), (256-wx)*wy, wx*wy);
			for(k := 0; k < 4; k++)
				buf[o+k] = byte ((int sd[a+k]*wa + int sd[b+k]*wb + int sd[c+k]*wc + int sd[d+k]*wd + 32768) >> 16);
			o += 4;
		}
	}
}

# the svg document in a data: URL; nil for another kind
svgdata(u: string): array of byte
{
	for(i := 5; i < len u && u[i] != ','; i++)
		;
	if(i == len u || len u > MAXDATAIMAGE || !contains(lower(u[5:i]), "svg"))
		return nil;
	return dataof(u, i, contains(lower(u[5:i]), ";base64"));
}

# the size an svg document says it has: 300 by 150 for what it does not,
# but for its viewBox's ratio
docsize(doc: array of byte): (real, real)
{
	(w, h) := (300.0, 150.0);
	(parser, nil) := xml->fopen(bufio->aopen(doc), "svg", nil, nil);
	if(parser == nil)
		return (w, h);
	for(;;) {
		item := parser.next();
		if(item == nil)
			break;
		pick t := item {
		Tag =>
			if(t.name != "svg")
				continue;
			(iw, ih) := (rootlen(t.attrs.get("width"), 0.0), rootlen(t.attrs.get("height"), 0.0));
			ratio := 0.0;
			if(len (v := split_whitespace_comma(t.attrs.get("viewBox"))) >= 4 && real v[2] > 0.0 && real v[3] > 0.0)
				ratio = real v[2] / real v[3];
			if(iw > 0.0 && ih > 0.0)
				return (iw, ih);
			if(iw > 0.0)
				(w, h) = (iw, h);
			else if(ih > 0.0)
				h = ih;
			if(ratio > 0.0)
				if(ih > 0.0)
					w = h * ratio;
				else
					h = w / ratio;
			return (w, h);
		}
	}
	return (w, h);
}

# an <image> that is an svg: its document in the box it gives, nothing of
# it outside
drawdocument(canvas: ref Canvas, doc: array of byte, attrs: Attributes, xform: ref Matrix, style: ref Style)
{
	(x, y, w, h) := (px(attrs.get("x"), 0.0), py(attrs.get("y"), 0.0), px(attrs.get("width"), -1.0), py(attrs.get("height"), -1.0));
	if(w < 0.0 || h < 0.0) {
		(dw, dh) := docsize(doc);
		if(w < 0.0 && h < 0.0)
			(w, h) = (dw, dh);
		else if(w < 0.0)
			w = h * dw / dh;
		else
			h = w * dh / dw;
	}
	if(w <= 0.0 || h <= 0.0)
		return;
	box := ref Segment(SEG_MOVETO, x, y, 0.0, 0.0, 0.0, 0.0) :: ref Segment(SEG_LINETO, x + w, y, 0.0, 0.0, 0.0, 0.0) ::
		ref Segment(SEG_LINETO, x + w, y + h, 0.0, 0.0, 0.0, 0.0) :: ref Segment(SEG_LINETO, x, y + h, 0.0, 0.0, 0.0, 0.0) ::
		ref Segment(SEG_CLOSE, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0) :: nil;
	(nil, r, ok) := bounds(canvas, box, xform, 0.0);
	if(!ok)
		return;
	layer := display.newimage(r, Draw->RGBA32, 0, Draw->Transparent);
	mask := display.newimage(r, Draw->GREY8, 0, Draw->Black);
	if(layer == nil || mask == nil)
		return;
	saved := canvas.img;
	canvas.img = layer;
	oc := context;
	context = nil;
	render_document(canvas, doc, attrsof(array[] of {("x", sys->sprint("%g", x)), ("y", sys->sprint("%g", y)),
		("width", sys->sprint("%g", w)), ("height", sys->sprint("%g", h)), ("preserveAspectRatio", attrs.get("preserveAspectRatio"))}), xform);
	context = oc;
	canvas.img = saved;
	op := style.opacity;
	if(op > 1.0)
		op = 1.0;
	g := int (op * 255.0);
	if((grey := display.newimage(Rect((0, 0), (1, 1)), Draw->GREY8, 1, g << 24 | g << 16 | g << 8 | 16rFF)) == nil)
		return;
	mask.fillpath(topath(box, xform), ~0, grey, (0, 0));
	saved.gendraw(r, layer, r.min, mask, r.min);
}

# Another document drawn in feImage's x, y, width and height: its
# viewport the size it says, or else all of that
render_document(canvas: ref Canvas, doc: array of byte, attrs: Attributes, xform: ref Matrix)
{
	(x, y, w, h) := (px(attrs.get("x"), 0.0), py(attrs.get("y"), 0.0), px(attrs.get("width"), 0.0), py(attrs.get("height"), 0.0));
	(parser, nil) := xml->fopen(bufio->aopen(doc), "svg", nil, nil);
	if(parser == nil || w <= 0.0 || h <= 0.0)
		return;
	(orules, onrules, oparser, ow, oh) := (rules, nrules, curparser, vbw, vbh);
	(oids, odefs) := (canvas.ids, canvas.defs);
	(rules, nrules, canvas.ids, canvas.defs) = (nil, 0, nil, nil);
	curparser = parser;
	refdepth++;
	{
		for(;;) {
			item := parser.next();
			if(item == nil)
				break;
			root: Attributes;
			pick t := item {
			Tag =>
				if(t.name != "svg")
					continue;
				root = t.attrs;
			* =>
				continue;
			}
			m0 := parser.mark();
			parser.down();
			scanids(parser, canvas, ref Idref(nil, "svg", root, m0, nil));
			parser.up();
			pregradients(parser, canvas);
			parser.goto(m0);
			(iw, ih) := (rootlen(root.get("width"), 0.0), rootlen(root.get("height"), 0.0));
			if(iw <= 0.0 && ih <= 0.0 && len (rv := split_whitespace_comma(root.get("viewBox"))) >= 4 && real rv[2] > 0.0 && real rv[3] > 0.0) {
				# a ratio alone: as large as fits
				iw = w;
				if(h * real rv[2] / real rv[3] < w)
					iw = h * real rv[2] / real rv[3];
				ih = iw * real rv[3] / real rv[2];
			}
			if(iw <= 0.0)
				iw = w;
			if(ih <= 0.0)
				ih = h;
			# its viewport into the space given, then its own
			# units into that
			m := matrix_multiply(xform, nested_viewport(attrsof(array[] of {("x", sys->sprint("%g", x)), ("y", sys->sprint("%g", y)),
				("width", sys->sprint("%g", w)), ("height", sys->sprint("%g", h)), ("viewBox", sys->sprint("0 0 %g %g", iw, ih)),
				("preserveAspectRatio", attrs.get("preserveAspectRatio"))})));
			(vbw, vbh) = (iw, ih);
			m = matrix_multiply(m, nested_viewport(attrsof(array[] of {("width", sys->sprint("%g", iw)), ("height", sys->sprint("%g", ih)),
				("viewBox", root.get("viewBox")), ("preserveAspectRatio", root.get("preserveAspectRatio"))})));
			if((vb := root.get("viewBox")) != nil && len (vp := split_whitespace_comma(vb)) >= 4)
				(vbw, vbh) = (real vp[2], real vp[3]);
			parser.down();
			render_children(parser, canvas, m, parse_style(root, default_style()));
			parser.up();
			break;
		}
	} exception {
	"*" =>
		;
	}
	refdepth--;
	(rules, nrules, curparser, vbw, vbh) = (orules, onrules, oparser, ow, oh);
	(canvas.ids, canvas.defs) = (oids, odefs);
}

# the bytes of a data: URL, its comma at i
dataof(u: string, i, b64: int): array of byte
{
	data: array of byte;
	if(b64) {
		data = array[(len u - i) * 3 / 4 + 3] of byte;
		(n, acc, bits) := (0, 0, 0);
		for(i++; i < len u; i++) {
			c := u[i];
			v := 0;
			if(c >= 'A' && c <= 'Z')
				v = c - 'A';
			else if(c >= 'a' && c <= 'z')
				v = c - 'a' + 26;
			else if(c >= '0' && c <= '9')
				v = c - '0' + 52;
			else if(c == '+' || c == '-')
				v = 62;
			else if(c == '/' || c == '_')
				v = 63;
			else
				continue;
			acc = (acc << 6 | v) & 16rFFFFFF;
			bits += 6;
			if(bits >= 8) {
				bits -= 8;
				data[n++] = byte (acc >> bits);
			}
		}
		data = data[0:n];
	} else {
		t := array of byte u[i+1:];
		n := 0;
		for(i = 0; i < len t; i++)
			if(int t[i] == '%' && i + 2 < len t) {
				t[n++] = byte (hexdigit(int t[i+1]) << 4 | hexdigit(int t[i+2]));
				i += 2;
			} else
				t[n++] = t[i];
		data = t[0:n];
	}
	return data;
}

MAXDATAIMAGE: con 32*1024*1024;

# the picture in a data: URL; an svg's is drawn by another of this module
dataimage(u: string): ref Image
{
	for(i := 5; i < len u && u[i] != ','; i++)
		;
	if(i == len u || len u > MAXDATAIMAGE)
		return nil;
	kind := lower(u[5:i]);
	data := dataof(u, i, contains(kind, ";base64"));
	if(imgload == nil) {
		imgload = load Imgload Imgload->PATH;
		if(imgload == nil)
			return nil;
		imgload->init(display);
	}
	hint := "";
	if(contains(kind, "svg"))
		return nil;	# (not a document in a document)
	if(len data > 60 && data[0] == byte ' ' && data[11] == byte ' ' && data[23] == byte ' ')
		hint = "x.bit";	# image(6), whose bytes do not say so
	(img, nil) := imgload->readimagedata(data, hint);
	if(img != nil && (o := imgload->orientation(data)) > 1 && (t := imgload->orient(img, o)) != nil)
		img = t;
	return img;
}

imgload: Imgload;

# a mask's length in units of a box
boxlen(v: string, dflt: real): real
{
	if(v == nil)
		return dflt;
	if(v[len v - 1] == '%')
		return real v / 100.0;
	return real v;
}

# an element's bounding box: as page.b says (data-bbox), else a
# rectangle's or an ellipse's own
# an element with nothing to it is not rendered, its filter neither
# (SVG 2 �7.5; svg-empty-element-with-filter-001)
empty(name: string, attrs: Attributes): int
{
	b: array of real;
	case name {
	"path" =>
		d := trim(attrs.get("d"));
		return d == nil || d == "none";
	"polygon" or "polyline" =>
		return trim(attrs.get("points")) == nil;
	"rect" or "image" =>
		if(name == "image" && (attrs.get("width") == nil || attrs.get("height") == nil))
			return attrs.get("width") != nil && px(attrs.get("width"), 0.0) <= 0.0 || attrs.get("height") != nil && py(attrs.get("height"), 0.0) <= 0.0;
		return px(attrs.get("width"), 0.0) <= 0.0 || py(attrs.get("height"), 0.0) <= 0.0;
	"circle" =>
		return pd(attrs.get("r"), 0.0) <= 0.0;
	"ellipse" =>
		(rx, ry) := (attrs.get("rx"), attrs.get("ry"));
		return (rx == nil || rx == "auto") && (ry == nil || ry == "auto") ||
			rx != nil && rx != "auto" && px(rx, 0.0) <= 0.0 || ry != nil && ry != "auto" && py(ry, 0.0) <= 0.0;
	}
	return 0;
}

elbox(name: string, attrs: Attributes): array of real
{
	if((v := attrs.get("data-bbox")) != nil) {
		(n, l) := sys->tokenize(v, " ");
		if(n == 4)
			return array[] of {real hd l, real hd tl l, real hd tl tl l, real hd tl tl tl l};
	}
	case name {
	"rect" or "image" =>
		x := px(attrs.get("x"), 0.0);
		y := py(attrs.get("y"), 0.0);
		return array[] of {x, y, x + px(attrs.get("width"), 0.0), y + py(attrs.get("height"), 0.0)};
	"circle" or "ellipse" =>
		cx := px(attrs.get("cx"), 0.0);
		cy := py(attrs.get("cy"), 0.0);
		(rx, ry) := radii(attrs);
		if(name == "circle")
			rx = ry = pd(attrs.get("r"), 0.0);
		return array[] of {cx - rx, cy - ry, cx + rx, cy + ry};
	}
	return nil;
}

# The coverage a clip path or a mask gives, as a GREY8 image the size of
# the canvas: a clip path's shapes filled (clip-rule as fill-rule, their
# paint ignored), a mask's content drawn and taken as luminance times
# alpha (mask-type: luminance).  Both in the user space of the element
# they apply to, or in units of its bounding box bb (nil when it has
# none that is known: nil then too, as for an id that is no clip path or
# mask).  The parser is left where it was.
# layer's luminance times its alpha (its pixels are premultiplied) into
# the coverage cov, where m lets it (Masking 1 §7.10.1's weights, which
# are not those of a picture made grey)
luminance(cov, layer, m: ref Image): int
{
	r := cov.r;
	(w, h) := (r.dx(), r.dy());
	Rows: con 64;
	pix := array[4*w*Rows] of byte;
	g := array[w*Rows] of byte;
	for(y := 0; y < h; y += Rows) {
		n := h - y;
		if(n > Rows)
			n = Rows;
		b := Rect((r.min.x, r.min.y + y), (r.max.x, r.min.y + y + n));
		if(layer.readpixels(b, pix) < 0)
			return 0;
		k := 0;
		for(i := 0; i < w*n; i++) {
			g[i] = byte ((int pix[k+3]*2126 + int pix[k+2]*7152 + int pix[k+1]*722 + 5000) / 10000);
			k += 4;
		}
		t := display.newimage(b, Draw->GREY8, 0, Draw->Black);
		if(t == nil)
			return 0;
		t.writepixels(b, g[0:w*n]);
		cov.draw(b, t, m, b.min);
	}
	return 1;
}

cliprule := "";	# the clip path's own clip-rule, which its shapes inherit
maskmode := "";	# mask-mode of what is masked, over the mask's own mask-type

coverage(parser: ref Parser, canvas: ref Canvas, ref_: ref Idref, xform: ref Matrix, here: ref Xml->Mark, bb: array of real): ref Image
{
	ismask := ref_.name == "mask";
	if(!ismask && ref_.name != "clipPath")
		return nil;
	user_ := xform;
	if(!ismask && (t := ref_.attrs.get("transform")) != nil)
		xform = matrix_multiply(xform, parse_transform(t));	# in user units, whatever its content's are (clip-path-with-transform-and-zoom)
	cuser := xform;
	units := ref_.attrs.get("clipPathUnits");
	if(ismask)
		units = ref_.attrs.get("maskContentUnits");
	if(units == "objectBoundingBox") {
		if(bb == nil)
			return nil;
		xform = matrix_multiply(xform, ref Matrix(bb[2] - bb[0], 0.0, bb[0], 0.0, bb[3] - bb[1], bb[1]));
	}
	r := canvas.img.r;
	layer := display.newimage(r, Draw->RGBA32, 0, Draw->Transparent);
	cov := display.newimage(r, Draw->GREY8, 0, Draw->Black);
	if(layer == nil || cov == nil)
		return nil;
	xf := xform;
	saved := canvas.img;
	(oclip, orule) := (clipping, cliprule);
	canvas.img = layer;
	clipping = !ismask;
	cliprule = ownprop(ref_.attrs, "clip-rule");
	refdepth++;
	{
		parser.goto(ref_.mark);
		parser.down();
		render_children(parser, canvas, xf, parse_style(ref_.attrs, outer(ref_)));
		parser.up();
	} exception {
	"*" =>
		;
	}
	refdepth--;
	(clipping, cliprule) = (oclip, orule);
	canvas.img = saved;
	parser.goto(here);
	if(ismask) {
		# where the mask reaches (Masking 1 §7.3: a tenth past the box, by default)
		m := display.white;
		user := ref_.attrs.get("maskUnits") == "userSpaceOnUse";
		if(user || bb != nil) {
			g := array[4] of real;
			if(user) {
				g[0] = px(ref_.attrs.get("x"), -0.1*vbw);
				g[1] = py(ref_.attrs.get("y"), -0.1*vbh);
				g[2] = px(ref_.attrs.get("width"), 1.2*vbw);
				g[3] = py(ref_.attrs.get("height"), 1.2*vbh);
			} else {
				(bw, bh) := (bb[2] - bb[0], bb[3] - bb[1]);
				g[0] = bb[0] + bw*boxlen(ref_.attrs.get("x"), -0.1);
				g[1] = bb[1] + bh*boxlen(ref_.attrs.get("y"), -0.1);
				g[2] = bw*boxlen(ref_.attrs.get("width"), 1.2);
				g[3] = bh*boxlen(ref_.attrs.get("height"), 1.2);
			}
			m = display.newimage(r, Draw->GREY8, 0, Draw->Black);
			if(m == nil)
				return nil;
			if(g[2] > 0.0 && g[3] > 0.0) {
				(ax, ay) := transform_point(user_, g[0], g[1]);
				(cx, cy) := transform_point(user_, g[0]+g[2], g[1]);
				(dx, dy) := transform_point(user_, g[0]+g[2], g[1]+g[3]);
				(ex, ey) := transform_point(user_, g[0], g[1]+g[3]);
				p := Path.new();
				p.moveto(ax, ay);
				p.lineto(cx, cy);
				p.lineto(dx, dy);
				p.lineto(ex, ey);
				p.close();
				m.fillpath(p, 1, display.white, (0, 0));
			}
		}
		if(maskmode == "alpha" || maskmode == "" && style_of(ref_, "mask-type") == "alpha")
			cov.draw(r, m, layer, r.min);
		else if(!luminance(cov, layer, m))
			cov.draw(r, layer, m, r.min);	# premultiplied, over black, made grey: luminance times alpha
	} else
		cov.draw(r, display.white, layer, r.min);	# the shapes' coverage
	# a clip path clipped itself (Masking 1 §7.1; clip-path-nested-clippath-zoom)
	if(!ismask && refdepth < MAXREFDEPTH && (id := clipprop(ref_.attrs, "clip-path")) != nil && (rf := findid(canvas, id)) != nil) {
		refdepth++;
		c := coverage(parser, canvas, rf, cuser, here, bb);
		refdepth--;
		if(c != nil && (both := display.newimage(r, Draw->GREY8, 0, Draw->Black)) != nil) {
			both.draw(r, cov, c, r.min);
			cov = both;
		}
	}
	return cov;
}

# an element that is drawn, or holds what is
paints(name: string): int
{
	case name {
	"g" or "svg" or "a" or "switch" or "use" or "rect" or "circle" or "ellipse" or "line" or "polyline" or "polygon" or "path" or
	"text" or "image" or "foreignObject" =>
		return 1;
	}
	return 0;
}

# Render child elements
render_children(parser: ref Parser, canvas: ref Canvas, xform: ref Matrix, parent_style: ref Style)
{
	for(;;) {
		item := parser.next();
		if(item == nil)
			break;

		pick t := item {
		Tag =>
			# an element the draw device cannot draw (a path beyond
			# the 2^20 pixels its coordinates reach: nodejs.org's
			# background) is left out, and the rest drawn
			here := parser.mark();
			{
				render_element(parser, canvas, t.name, t.attrs, xform, parent_style);
			} exception e {
			"path coordinate*" =>
				parser.goto(here);
				parser.down();
				skip_element(parser);
				parser.up();
			}
		}
	}
}

# ---- filters (Filter Effects 1) ----

# what an element is filtered by: its filter property, nil for none
filterprop(attrs: Attributes): string
{
	v := attrs.get("filter");
	if((st := attrs.get("style")) != nil && (sv := extract_style_prop(st, "filter")) != nil)
		v = sv;
	v = trim(v);
	if(v == nil || lower(v) == "none")
		return nil;
	return v;
}

# the mix-blend-mode an element is drawn with, "normal" for a group of
# its own (isolation), nil for neither
blendprop(attrs: Attributes): string
{
	st := attrs.get("style");
	v := attrs.get("mix-blend-mode");
	i := attrs.get("isolation");
	if(st != nil) {
		if((sv := extract_style_prop(st, "mix-blend-mode")) != nil)
			v = sv;
		if((sv = extract_style_prop(st, "isolation")) != nil)
			i = sv;
	}
	v = lower(trim(v));
	case v {
	"multiply" or "screen" or "overlay" or "darken" or "lighten" or "color-dodge" or "color-burn" or
	"hard-light" or "soft-light" or "difference" or "exclusion" or
	"hue" or "saturation" or "color" or "luminosity" or "plus-lighter" =>
		return v;
	}
	if(lower(trim(i)) == "isolate")
		return "normal";
	return nil;
}

# the functions of a filter property, each its name and what is in its
# parentheses; nil if it is not a list of functions
functions(v: string): list of (string, string)
{
	r: list of (string, string);
	i := 0;
	for(;;) {
		while(i < len v && (v[i] == ' ' || v[i] == '\t' || v[i] == '\n' || v[i] == '\r'))
			i++;
		if(i >= len v)
			break;
		o := i;
		while(i < len v && v[i] != '(')
			i++;
		if(i >= len v)
			return nil;
		name := lower(trim(v[o:i]));
		o = ++i;
		q := 0;
		for(depth := 1; i < len v; i++) {
			c := v[i];
			if(q) {
				if(c == q)
					q = 0;
			} else if(c == '"' || c == '\'')
				q = c;
			else if(c == '(')
				depth++;
			else if(c == ')' && --depth == 0)
				break;
		}
		if(i >= len v)
			return nil;
		r = (name, trim(v[o:i])) :: r;
		i++;
	}
	o: list of (string, string);
	for(; r != nil; r = tl r)
		o = hd r :: o;
	return o;
}

# a function as the primitive it is short for (§13); nil if it is not right
shorthand(name, a: string, style: ref Style): ref Prim
{
	op := "feColorMatrix";
	at: list of (string, string);
	kids: list of ref Prim;
	n := 1.0;
	if(name != "blur" && name != "drop-shadow" && name != "hue-rotate" && a != nil)
		n = svgfilter->number(a, 1.0, style.font_size, -1.0);
	if(n < 0.0)
		return nil;
	taint := 0;
	case name {
	"blur" =>
		op = "feGaussianBlur";
		at = ("stdDeviation", sys->sprint("%g", svgfilter->number(a, 0.0, style.font_size, 0.0))) :: nil;
	"hue-rotate" =>
		at = ("type", "hueRotate") :: ("values", sys->sprint("%g", degrees(a))) :: nil;
	"saturate" =>
		at = ("type", "saturate") :: ("values", sys->sprint("%g", n)) :: nil;
	"grayscale" or "sepia" =>
		g := 1.0 - n;
		if(g < 0.0)
			g = 0.0;
		m := array[] of {
			0.2126 + 0.7874*g, 0.7152 - 0.7152*g, 0.0722 - 0.0722*g,
			0.2126 - 0.2126*g, 0.7152 + 0.2848*g, 0.0722 - 0.0722*g,
			0.2126 - 0.2126*g, 0.7152 - 0.7152*g, 0.0722 + 0.9278*g};
		if(name == "sepia")
			m = array[] of {
				0.393 + 0.607*g, 0.769 - 0.769*g, 0.189 - 0.189*g,
				0.349 - 0.349*g, 0.686 + 0.314*g, 0.168 - 0.168*g,
				0.272 - 0.272*g, 0.534 - 0.534*g, 0.131 + 0.869*g};
		v := "";
		for(i := 0; i < 9; i += 3)
			v += sys->sprint("%g %g %g 0 0 ", m[i], m[i+1], m[i+2]);
		at = ("values", v + "0 0 0 1 0") :: nil;
	"brightness" or "contrast" or "invert" or "opacity" =>
		op = "feComponentTransfer";
		(slope, icpt) := (n, 0.0);
		f := "feFuncR" :: "feFuncG" :: "feFuncB" :: nil;
		case name {
		"contrast" =>
			icpt = 0.5 - 0.5*n;
		"invert" =>
			if(n > 1.0)
				n = 1.0;
			(slope, icpt) = (1.0 - 2.0*n, n);
		"opacity" =>
			if(slope > 1.0)
				slope = 1.0;
			f = "feFuncA" :: nil;
		}
		for(; f != nil; f = tl f)
			kids = ref Prim(hd f, ("type", "linear") :: ("slope", sys->sprint("%g", slope)) :: ("intercept", sys->sprint("%g", icpt)) :: nil,
				nil, 0, 0, nil, nil) :: kids;
	"drop-shadow" =>
		op = "feDropShadow";
		# two or three lengths, and a colour before or after them
		len_ := array[3] of {* => 0.0};
		(nl, c) := (0, "");
		i := 0;
		while(i < len a) {
			o := i;
			depth := 0;
			while(i < len a && (depth > 0 || a[i] != ' ')) {
				if(a[i] == '(')
					depth++;
				else if(a[i] == ')')
					depth--;
				i++;
			}
			w := a[o:i];
			while(i < len a && a[i] == ' ')
				i++;
			if((v := svgfilter->number(w, 0.0, style.font_size, -1e30)) != -1e30) {
				if(nl == 3)
					return nil;
				len_[nl++] = v;
			} else if(c == "")
				c = w;
			else
				return nil;
		}
		if(nl < 2)
			return nil;
		if(c == "")
			c = "currentcolor";
		taint = contains(lower(c), "currentcolor");
		at = ("dx", sys->sprint("%g", len_[0])) :: ("dy", sys->sprint("%g", len_[1])) :: ("stdDeviation", sys->sprint("%g", len_[2])) ::
			("flood-color", colour4(paintof(style, c))) :: nil;
	* =>
		return nil;
	}
	return ref Prim(op, at, kids, 0, taint, nil, nil);
}

degrees(a: string): real
{
	n := len a;
	while(n > 0 && a[n-1] >= 'a' && a[n-1] <= 'z')
		n--;
	v := svgfilter->number(a[0:n], 0.0, 0.0, 0.0);
	case a[n:] {
	"rad" =>	v *= 180.0 / 3.14159265358979;
	"grad" =>	v *= 0.9;
	"turn" =>	v *= 360.0;
	}
	return v;
}

colour4(c: ref Color): string
{
	if(c == nil)
		return "0 0 0 0";
	return sys->sprint("%d %d %d %d", c.r, c.g, c.b, c.a);
}

# an element of a filter's: its attributes, what its style says before them
filterprim(parser: ref Parser, name: string, attrs: Attributes, ps: ref Style, linear, depth: int): ref Prim
{
	attrs = sheetattrs(name, attrs);
	style := parse_style(attrs, ps);
	css := attrs.get("style");
	at: list of (string, string);
	for(l := attrs.attrs; l != nil; l = tl l)
		at = ((hd l).name, (hd l).value) :: at;
	ci := attrs.get("color-interpolation-filters");
	taint := 0;
	names := array[] of {"flood-opacity", "color-interpolation-filters", "flood-color", "lighting-color"};
	for(i := 0; i < len names; i++) {
		v := attrs.get(names[i]);
		if(css != nil && (sv := extract_style_prop(css, names[i])) != nil)
			v = trim(sv);
		if(v == nil)
			continue;
		if(i == 1)
			ci = v;
		if(i >= 2) {
			if(contains(lower(v), "currentcolor") || attrs.get("data-taint") != nil)
				taint = 1;
			v = colour4(paintof(style, v));
		}
		at = (names[i], v) :: at;
	}
	if(ci != nil && lower(ci) != "inherit" && lower(ci) != "unset")
		linear = lower(ci) != "srgb";	# (auto: Chromium's is linearRGB)
	kids: list of ref Prim;
	if(depth < 3) {
		parser.down();
		for(;;) {
			item := parser.next();
			if(item == nil)
				break;
			pick t := item {
			Tag =>
				kids = filterprim(parser, t.name, t.attrs, style, linear, depth + 1) :: kids;
			}
		}
		parser.up();
	}
	r: list of ref Prim;
	for(; kids != nil; kids = tl kids)
		r = hd kids :: r;
	return ref Prim(name, at, r, linear, taint, nil, nil);
}

# the <filter> with an id; nil for none
filterof(parser: ref Parser, canvas: ref Canvas, id: string): ref Svgfilter->Filter
{
	rf := findid(canvas, id);
	if(rf == nil || rf.name != "filter")
		return nil;
	# (one that takes another's: SVG 1.1's href, as browsers still have it)
	h := rf.attrs.get("href");
	if(h == nil)
		h = rf.attrs.get("xlink:href");
	if(h != nil && len h > 1 && h[0] == '#' && h[1:] != id && refdepth < MAXREFDEPTH) {
		refdepth++;
		f := filterof(parser, canvas, h[1:]);
		refdepth--;
		if(f != nil)
			return f;
	}
	here := parser.mark();
	parser.goto(rf.mark);
	p := filterprim(parser, rf.name, rf.attrs, default_style(), rf.attrs.get("data-srgb") == nil, 0);
	parser.goto(here);
	n := 0;
	for(l := p.kids; l != nil; l = tl l)
		if(isprim((hd l).op))
			n++;
	a := array[n] of ref Prim;
	n = 0;
	for(l = p.kids; l != nil; l = tl l)
		if(isprim((hd l).op))
			a[n++] = hd l;
	return ref Svgfilter->Filter(p, a);
}

isprim(s: string): int
{
	case s {
	"feBlend" or "feColorMatrix" or "feComponentTransfer" or "feComposite" or "feConvolveMatrix" or "feDiffuseLighting" or
	"feDisplacementMap" or "feDropShadow" or "feFlood" or "feGaussianBlur" or "feImage" or "feMerge" or "feMorphology" or
	"feOffset" or "feSpecularLighting" or "feTile" or "feTurbulence" =>
		return 1;
	}
	return 0;
}

# feImage's pictures, each where it is drawn: another document's (as
# data:) fitted in its subregion, or an element of this one's drawn as
# if used at the subregion's corner (§9.14)
filterimages(parser: ref Parser, canvas: ref Canvas, f: ref Svgfilter->Filter, e: ref Svgfilter->Env, m: ref Matrix, r: Rect)
{
	for(i := 0; i < len f.prims; i++) {
		p := f.prims[i];
		if(p.op != "feImage" || p.sub == nil || refdepth >= MAXREFDEPTH)
			continue;
		h := p.get("href");
		if(h == nil)
			h = p.get("xlink:href");
		h = trim(h);
		if(len h < 2)
			continue;
		layer := display.newimage(r, Draw->RGBA32, 0, Draw->Transparent);
		if(layer == nil)
			return;
		saved := canvas.img;
		canvas.img = layer;
		here := parser.mark();
		(oc, on, ob) := (clipping, noclipnext, nofilternext);
		(clipping, noclipnext, nofilternext) = (0, 0, 0);
		refdepth++;
		s := p.sub;
		{
			if(h[0] == '#') {
				if((rf := findid(canvas, h[1:])) != nil && paints(rf.name)) {
					x := m;
					if(f.el != nil && f.el.get("primitiveUnits") == "objectBoundingBox")
						x = matrix_multiply(m, ref Matrix(e.box[2] - e.box[0], 0.0, s[0], 0.0, e.box[3] - e.box[1], s[1]));
					else if(p.get("x") != nil || p.get("y") != nil || !usersub(f))
						x = matrix_multiply(m, ref Matrix(1.0, 0.0, s[0], 0.0, 1.0, s[1]));
					parser.goto(rf.mark);
					render_element(parser, canvas, rf.name, rf.attrs, x, default_style());
				}
			} else
				render_image(canvas, attrsof(array[] of {("href", h), ("x", sys->sprint("%g", s[0])), ("y", sys->sprint("%g", s[1])),
					("width", sys->sprint("%g", s[2] - s[0])), ("height", sys->sprint("%g", s[3] - s[1])),
					("preserveAspectRatio", p.get("preserveAspectRatio")), ("data-svg", "1")}), m, default_style());
		} exception {
		"*" =>
			;
		}
		refdepth--;
		(clipping, noclipnext, nofilternext) = (oc, on, ob);
		parser.goto(here);
		canvas.img = saved;
		d := array[4 * r.dx() * r.dy()] of byte;
		if(layer.readpixels(r, d) == len d)
			p.pic = ref Pix(r, d);
	}
}

# whether a filter's region is in user space and starts at 0, 0
usersub(f: ref Svgfilter->Filter): int
{
	return f.el == nil;
}

loadfilters(): int
{
	if(svgfilter == nil) {
		svgfilter = load Svgfilter Svgfilter->PATH;
		if(svgfilter != nil)
			svgfilter->init();
	}
	return svgfilter != nil;
}

MAXLAYER: con 2048;	# how far past the picture an element is drawn for a filter to bring in

# An element with a filter: drawn into a layer, that filtered, and the
# result drawn.  0: it has none that is right, and is drawn as if it had not
render_filtered(parser: ref Parser, canvas: ref Canvas, name: string, attrs: Attributes, xform, parent_xform: ref Matrix, parent_style: ref Style): int
{
	fl := functions(filterprop(attrs));
	if(fl == nil || !loadfilters())
		return 0;
	if(empty(name, attrs))
		return 1;
	style := parse_style(attrs, parent_style);
	steps: list of ref Svgfilter->Filter;
	for(; fl != nil; fl = tl fl) {
		(fn_, a) := hd fl;
		f: ref Svgfilter->Filter;
		if(fn_ == "url") {
			f = filterof(parser, canvas, urlref("url(" + a + ")"));
			if(f == nil)
				return 0;
		} else {
			p := shorthand(fn_, a, style);
			if(p == nil)
				return 0;
			if(attrs.get("data-taint") != nil && fn_ == "drop-shadow")
				p.taint = 1;
			f = ref Svgfilter->Filter(nil, array[] of {p});
		}
		steps = f :: steps;
	}
	order: list of ref Svgfilter->Filter;
	for(; steps != nil; steps = tl steps)
		order = hd steps :: order;
	taint := 0;
	box := elbox(name, attrs);
	if(box == nil)
		box = array[4] of {* => 0.0};
	cr := canvas.img.r;
	margin := 0;
	for(ol := order; ol != nil; ol = tl ol)
		if((hd ol).el == nil)
			margin += reach(hd ol, xform);
		else
			margin += 512;
	if(margin > MAXLAYER)
		margin = MAXLAYER;
	r := cr.inset(-margin);
	if(name == "rect" || name == "circle" || name == "ellipse" || attrs.get("data-bbox") != nil) {
		# no more than it covers, its stroke and the filters' reach
		e := ref Svgfilter->Env(array[] of {xform.a, xform.d, xform.b, xform.e, xform.c, xform.f}, box, vbw, vbh, r, taint);
		sw := style.stroke_width;
		b := svgfilter->pixels(array[] of {box[0] - sw, box[1] - sw, box[2] + sw, box[3] + sw}, e).inset(-2);
		for(l := order; l != nil; l = tl l) {
			if((hd l).el == nil)
				b = b.inset(-reach(hd l, xform));
			else if((g := svgfilter->regions(hd l, e)) != nil)
				b = b.combine(svgfilter->pixels(g, e));
		}
		ok: int;
		(r, ok) = r.clip(b);
		if(!ok)
			return 1;
	}
	if(r.dx() <= 0 || r.dy() <= 0)
		return 1;
	layer := display.newimage(r, Draw->RGBA32, 0, Draw->Transparent);
	if(layer == nil)
		return 1;
	# its opacity, and its groups', are for the filtered picture
	inner := parse_style(Attributes(nil), parent_style);
	op := style.opacity;
	inner.opacity = 1.0;
	saved := canvas.img;
	canvas.img = layer;
	(on, oo) := (nofilternext, ownopacity);
	nofilternext = 1;
	noclipnext = 1;
	ownopacity = 1;
	{
		render_element(parser, canvas, name, attrs, parent_xform, inner);
	} exception {
	"*" =>
		;
	}
	nofilternext = on;
	noclipnext = 0;
	ownopacity = oo;
	canvas.img = saved;
	d := array[4 * r.dx() * r.dy()] of byte;
	if(layer.readpixels(r, d) != len d)
		return 1;
	layer = nil;
	p := ref Pix(r, d);
	for(; order != nil; order = tl order) {
		f := hd order;
		e := ref Svgfilter->Env(array[] of {xform.a, xform.d, xform.b, xform.e, xform.c, xform.f}, box, vbw, vbh, r, taint);
		if((g := svgfilter->regions(f, e)) != nil) {
			(gr, ok) := svgfilter->pixels(g, e).clip(r);
			if(ok)
				filterimages(parser, canvas, f, e, xform, gr);
		}
		p = svgfilter->apply(p, f, e);
		taint = e.taint;
	}
	if(p.r.dx() <= 0 || p.r.dy() <= 0)
		return 1;
	out := display.newimage(p.r, Draw->RGBA32, 0, Draw->Transparent);
	if(out == nil)
		return 1;
	out.writepixels(p.r, p.d);
	mask: ref Image;
	if(op < 1.0) {
		g := int (op * 255.0);
		mask = display.newimage(Rect((0, 0), (1, 1)), Draw->GREY8, 1, g << 24 | g << 16 | g << 8 | 16rFF);
	}
	canvas.img.gendraw(p.r, out, p.r.min, mask, (0, 0));
	return 1;
}

# how far a function's picture spreads
reach(f: ref Svgfilter->Filter, m: ref Matrix): int
{
	p := f.prims[0];
	k := sqrt(m.a*m.a + m.b*m.b + m.d*m.d + m.e*m.e);
	v := 3.0 * svgfilter->number(p.get("stdDeviation"), 0.0, 0.0, 0.0) + abs_real(svgfilter->number(p.get("dx"), 0.0, 0.0, 0.0)) +
		abs_real(svgfilter->number(p.get("dy"), 0.0, 0.0, 0.0));
	n := v * k;
	if(n > real MAXLAYER)
		return MAXLAYER;
	return int n + 1;
}

ownopacity := 0;	# the next style's own opacity is applied already

# Svgfiltered: an HTML element's pixels through a <filter>
filter(doc: array of byte, id: string, r: Rect, pix: array of byte, box: array of real,
	scale, vw, vh: real, taint: int, clip: Rect): (Rect, array of byte, string)
{
	{
		if(xml == nil || !loadfilters())
			return (r, nil, "SVG: cannot load modules");
		if(display == nil && (display = Display.allocate(nil)) == nil)
			return (r, nil, sys->sprint("SVG: cannot open the draw device: %r"));
		fd := bufio->aopen(doc);
		(parser, err) := xml->fopen(fd, "svg", nil, nil);
		if(parser == nil)
			return (r, nil, "SVG: " + err);
		for(;;) {
			item := parser.next();
			if(item == nil)
				return (r, nil, "SVG: no <svg> element found");
			pick t := item {
			Tag =>
				if(t.name != "svg")
					continue;
				canvas := new_canvas(t.attrs);
				(vbw, vbh) = (vw, vh);
				curparser = parser;
				rules = nil;
				nrules = 0;
				m0 := parser.mark();
				parser.down();
				scanids(parser, canvas, ref Idref(nil, "svg", t.attrs, m0, nil));
				parser.up();
				pregradients(parser, canvas);
				parser.goto(m0);
				f := filterof(parser, canvas, id);
				if(f == nil)
					return (r, nil, "SVG: no such filter");
				# user space starts at the box's corner
				m := ref Matrix(scale, 0.0, box[0], 0.0, scale, box[1]);
				b := array[] of {0.0, 0.0, (box[2] - box[0]) / scale, (box[3] - box[1]) / scale};
				e := ref Svgfilter->Env(array[] of {m.a, m.d, m.b, m.e, m.c, m.f}, b, vw, vh, clip, taint);
				if((g := svgfilter->regions(f, e)) != nil) {
					(gr, ok) := svgfilter->pixels(g, e).clip(clip);
					if(ok)
						filterimages(parser, canvas, f, e, m, gr);
				}
				p := svgfilter->apply(ref Pix(r, pix), f, e);
				return (p.r, p.d, nil);
			}
		}
	} exception e {
	"*" =>
		return (r, nil, "SVG: " + e);
	}
}

# Render a single SVG element
render_element(parser: ref Parser, canvas: ref Canvas, name: string, attrs: Attributes, parent_xform: ref Matrix, parent_style: ref Style)
{
	if(paints(name) && !spoken(attrs)) {
		parser.down();
		skip_element(parser);
		parser.up();
		return;
	}
	# Apply local transform
	xform := parent_xform;
	xf_str := attrs.get("transform");
	if(xf_str != nil) {
		local_xf := parse_transform(xf_str);
		xform = matrix_multiply(parent_xform, local_xf);
	}

	if(onto != nil && name == "g" && (attrs.get("data-op") != nil || attrs.get("data-clip") != nil || attrs.get("data-shadow") != nil)) {
		canvasgroup(parser, canvas, attrs, xform, parent_style);
		return;
	}

	# a blend mode, or a group its children blend within: drawn into a
	# layer of its own and mixed with what is there (Compositing 1 §3)
	if(noblendnext)
		noblendnext = 0;
	else if(!clipping && refdepth < MAXREFDEPTH && paints(name) && (bm := blendprop(sheetattrs(name, attrs))) != nil && loadfilters()) {
		r := canvas.img.r;
		layer := display.newimage(r, Draw->RGBA32, 0, Draw->Transparent);
		if(layer != nil) {
			saved := canvas.img;
			canvas.img = layer;
			noblendnext = 1;
			{
				render_element(parser, canvas, name, attrs, parent_xform, parent_style);
			} exception {
			"*" =>
				;
			}
			(noblendnext, noclipnext, nofilternext, ownopacity) = (0, 0, 0, 0);
			canvas.img = saved;
			if(bm == "normal")
				saved.draw(r, layer, nil, r.min);
			else {
				n := 4 * r.dx() * r.dy();
				(a, b) := (array[n] of byte, array[n] of byte);
				under := display.newimage(r, Draw->RGBA32, 0, Draw->Transparent);
				if(under == nil)
					return;
				under.draw(r, saved, nil, r.min);
				if(layer.readpixels(r, a) != n || under.readpixels(r, b) != n)
					return;
				under.writepixels(r, svgfilter->blend(a, b, bm));
				saved.drawop(r, under, nil, r.min, Draw->S);
			}
			return;
		}
	}

	# a clip path or a mask: the element drawn into a layer of its own,
	# then onto the canvas through the coverage they give (CSS Masking
	# 1 §5, §7).  Stripe's Sign in button is a rect with its label cut
	# out by a mask, and its icons' arrows clipped
	if(noclipnext)
		noclipnext = 0;
	else if(refdepth < MAXREFDEPTH && name != "clipPath" && name != "mask" && name != "defs") {
		cov: ref Image;
		here := parser.mark();
		omode := maskmode;
		maskmode = attrs.get("data-mask-mode");
		for(l := "clip-path" :: "mask" :: nil; l != nil; l = tl l)
			if((id := clipprop(attrs, hd l)) != nil && (rf := findid(canvas, id)) != nil &&
			   (c := coverage(parser, canvas, rf, xform, here, elbox(name, attrs))) != nil) {
				if(cov == nil)
					cov = c;
				else if((both := display.newimage(c.r, Draw->GREY8, 0, Draw->Black)) != nil) {
					both.draw(both.r, cov, c, both.r.min);	# both: the product
					cov = both;
				}
			}
		maskmode = omode;
		if(cov != nil) {
			r := canvas.img.r;
			layer := display.newimage(r, Draw->RGBA32, 0, Draw->Transparent);
			if(layer != nil) {
				saved := canvas.img;
				canvas.img = layer;
				noclipnext = 1;
				{
					render_element(parser, canvas, name, attrs, parent_xform, parent_style);
				} exception {
				"*" =>
					;
				}
				noclipnext = 0;
				canvas.img = saved;
				saved.draw(r, layer, cov, r.min);
				return;
			}
		}
	}

	attrs = sheetattrs(name, attrs);
	if(name == "rect" || name == "image")
		attrs = stylegeom(attrs);
	if(nofilternext)
		nofilternext = 0;
	else if(!clipping && refdepth < MAXREFDEPTH && filterprop(attrs) != nil && paints(name)) {
		here := parser.mark();
		if(render_filtered(parser, canvas, name, attrs, xform, parent_xform, parent_style)) {
			parser.goto(here);
			parser.down();
			skip_element(parser);
			parser.up();
			return;
		}
		parser.goto(here);
	}

	# Parse style
	style := parse_style(attrs, parent_style);
	if(ownopacity) {
		ownopacity = 0;
		style.opacity = 1.0;
	}
	if(clipping) {
		# a clip path's geometry: filled, whatever paint it is given
		style.fill = ref Color(255, 255, 255, 255);
		style.fillurl = nil;
		style.stroke = nil;
		style.strokeurl = nil;
		style.opacity = 1.0;
		style.fill_opacity = 1.0;
		cr := ownprop(attrs, "clip-rule");
		if(cr == nil)
			cr = cliprule;
		style.fill_rule = fillrule(cr);	# (whatever its fill-rule)
	}

	if(clipping)
		case name {
		"g" or "svg" or "a" or "switch" or "image" or "foreignObject" =>
			if(name == "g" && attrs.get("data-text") != nil)
				break;	# (a text, as page.b writes it)
			# no part of a clip path (Masking 1 §7.1)
			parser.down();
			skip_element(parser);
			parser.up();
			return;
		}

	case name {
	"g" =>
		parser.down();
		render_children(parser, canvas, xform, style);
		parser.up();
	"svg" =>
		viewport(parser, canvas, attrs, xform, style);
	"defs" =>
		parser.down();
		parse_defs(parser, canvas);
		parser.up();
	"linearGradient" =>
		# outside defs too: a paint server wherever it is
		if((grad := parse_linear_gradient(parser, attrs, style)) != nil)
			canvas.defs = grad :: canvas.defs;
	"radialGradient" =>
		if((grad := parse_radial_gradient(parser, attrs, style)) != nil)
			canvas.defs = grad :: canvas.defs;
	"rect" =>
		render_rect(canvas, attrs, xform, style);
	"circle" =>
		render_circle(canvas, attrs, xform, style);
	"ellipse" =>
		render_ellipse(canvas, attrs, xform, style);
	"line" =>
		render_line(canvas, attrs, xform, style);
	"polyline" =>
		render_polyline(canvas, attrs, xform, style, 0);
	"polygon" =>
		render_polyline(canvas, attrs, xform, style, 1);
	"path" =>
		render_path(canvas, attrs, xform, style);
	"text" =>
		render_text(parser, canvas, attrs, xform, style);
	"use" =>
		# the element href names, drawn here as if it were a g with its
		# x and y as a translation; a symbol as an svg, its viewBox
		# fitted into the use's width and height (SVG 2 §5.6)
		h := attrs.get("href");
		if(h == nil)
			h = attrs.get("xlink:href");
		h = trim(h);
		if(h != nil && len h > 1 && h[0] == '#' && refdepth < MAXREFDEPTH &&
		   (rf := findid(canvas, h[1:])) != nil && (rf.name == "symbol" || paints(rf.name))) {
			here := parser.mark();
			x := px(attrs.get("x"), 0.0);
			y := py(attrs.get("y"), 0.0);
			uxf := matrix_multiply(xform, ref Matrix(1.0, 0.0, x, 0.0, 1.0, y));
			octx := context;
			{	# (SVG 2 §13.2: context-fill is the use's, in what it uses)
				ub: array of real;
				if(len (bbp := split_whitespace_comma(attrs.get("data-bbox"))) == 4)
					ub = array[] of {real bbp[0], real bbp[1], real bbp[2], real bbp[3]};
				context = ref Context(style, ub, xform);
			}
			refdepth++;
			{
				parser.goto(rf.mark);
				if(ownprop(rf.attrs, "display") == "none")
					;	# not drawn, nor what uses it
				else if(rf.name == "symbol") {
					va := usesize(sheetattrs(rf.name, rf.attrs), attrs);
					viewport(parser, canvas, va, uxf, parse_style(va, style));
				} else if(rf.name == "svg")
					render_element(parser, canvas, rf.name, usesize(rf.attrs, attrs), uxf, style);
				else
					render_element(parser, canvas, rf.name, rf.attrs, uxf, style);
			} exception {
			"*" =>
				;
			}
			refdepth--;
			context = octx;
			parser.goto(here);
		}
		parser.down();
		skip_element(parser);
		parser.up();
	"image" =>
		render_image(canvas, attrs, xform, style);
		parser.down();
		skip_element(parser);
		parser.up();
	"switch" =>
		# the first of its children that is for us (SVG 2 §5.9)
		parser.down();
		for(;;) {
			item := parser.next();
			if(item == nil)
				break;
			pick t := item {
			Tag =>
				if(!paints(t.name) || !spoken(t.attrs))
					continue;
				render_element(parser, canvas, t.name, t.attrs, xform, style);
				skip_element(parser);
			}
		}
		parser.up();
	"clipPath" or "mask" or
	"symbol" or "marker" or "pattern" or "filter" or
	"title" or "desc" or "metadata" =>
		# Skip unsupported or non-visual elements
		parser.down();
		skip_element(parser);
		parser.up();
	* =>
		# Try to render children of unknown elements
		parser.down();
		render_children(parser, canvas, xform, style);
		parser.up();
	}
}

# whether an element's systemLanguage, if it has one, is ours
viewport(parser: ref Parser, canvas: ref Canvas, attrs: Attributes, xform: ref Matrix, style: ref Style)
{
	# an svg inside: a viewport of its own at x, y, its viewBox
	# fitted into it (SVG 2 §8.2, §8.7); sprite sheets are made of them
	if(len (vbp := split_whitespace_comma(attrs.get("viewBox"))) >= 4 && real vbp[2] >= 0.0 && real vbp[3] >= 0.0 && (real vbp[2] == 0.0 || real vbp[3] == 0.0)) {
		parser.down();
		skip_element(parser);
		parser.up();
		return;
	}
	ov := attrs.get("overflow");
	if((so := attrs.get("style")) != nil && (sv := extract_style_prop(so, "overflow")) != nil)
		ov = sv;
	saved := canvas.img;
	clipr := saved.clipr;
	layer: ref Image;
	cp: list of ref Segment;
	seen := 1;
	r := saved.r;
	if(trim(ov) != "visible" && trim(ov) != "auto") {
		# what is outside it is not seen (SVG 2 §8.8)
		(x0, y0) := (px(attrs.get("x"), 0.0), py(attrs.get("y"), 0.0));
		(x1, y1) := (x0 + px(attrs.get("width"), vbw), y0 + py(attrs.get("height"), vbh));
		cp = rectpath(x0, y0, x1, y1);
		(nil, r, seen) = bounds(canvas, cp, xform, 0.0);
		(ax, ay) := transform_point(xform, x0, y0);
		(bx, by) := transform_point(xform, x1, y1);
		if(xform.b == 0.0 && xform.d == 0.0 && whole(ax) && whole(ay) && whole(bx) && whole(by)) {
			cr := Rect((int ax, int ay), (int bx, int by)).canon();
			(cr, seen) = cr.clip(clipr);
			if(seen)
				saved.clipr = cr;
		} else if(seen && (layer = display.newimage(r, Draw->RGBA32, 0, Draw->Transparent)) != nil)
			canvas.img = layer;
	}
	parser.down();
	if(seen)
		{
		vm := matrix_multiply(xform, nested_viewport(attrs));
		(ow, oh) := (vbw, vbh);
		(vbw, vbh) = (px(attrs.get("width"), ow), py(attrs.get("height"), oh));
		if(len vbp >= 4 && real vbp[2] > 0.0 && real vbp[3] > 0.0)
			(vbw, vbh) = (real vbp[2], real vbp[3]);
		render_children(parser, canvas, vm, style);
		(vbw, vbh) = (ow, oh);
	}
	else
		skip_element(parser);
	parser.up();
	canvas.img = saved;
	saved.clipr = clipr;
	if(layer != nil && (mask := display.newimage(r, Draw->GREY8, 0, Draw->Black)) != nil) {
		mask.fillpath(topath(cp, xform), ~0, display.white, (0, 0));
		saved.draw(r, layer, mask, r.min);
	}
}

hasattr(attrs: Attributes, name: string): int
{
	for(l := attrs.attrs; l != nil; l = tl l)
		if((hd l).name == name)
			return 1;
	return 0;
}

spoken(attrs: Attributes): int
{
	if(hasattr(attrs, "requiredExtensions")) {
		(nil, xl) := sys->tokenize(attrs.get("requiredExtensions"), " \t\r\n");
		if(xl == nil)
			return 0;
		for(; xl != nil; xl = tl xl)
			case hd xl {
			"http://www.w3.org/1999/xhtml" or "http://www.w3.org/1998/Math/MathML" =>	;
			* =>	return 0;
			}
	}
	v := attrs.get("systemLanguage");
	if(v == nil)
		return !hasattr(attrs, "systemLanguage");
	(nil, l) := sys->tokenize(v, ", \t\r\n");
	for(; l != nil; l = tl l)
		if((w := lower(hd l)) == "en" || len w > 3 && w[0:3] == "en-")
			return 1;
	return 0;
}

# the transform into a nested svg's user space: to its x, y, then its
# viewBox into width by height as preserveAspectRatio says
nested_viewport(attrs: Attributes): ref Matrix
{
	x := px(attrs.get("x"), 0.0);
	y := py(attrs.get("y"), 0.0);
	w := px(attrs.get("width"), vbw);
	h := py(attrs.get("height"), vbh);
	vb := attrs.get("viewBox");
	if(vb == nil)
		vb = attrs.get("viewbox");
	if(vb == nil)
		return ref Matrix(1.0, 0.0, x, 0.0, 1.0, y);
	parts := split_whitespace_comma(vb);
	if(len parts < 4 || real parts[2] <= 0.0 || real parts[3] <= 0.0)
		return ref Matrix(1.0, 0.0, x, 0.0, 1.0, y);
	(vx, vy, vw, vh) := (real parts[0], real parts[1], real parts[2], real parts[3]);
	sx := w / vw;
	sy := h / vh;
	align := "xMidYMid";
	slice := 0;
	if((par := attrs.get("preserveAspectRatio")) != nil) {
		pp := split_whitespace_comma(par);
		for(i := 0; i < len pp; i++)
			case pp[i] {
			"none" =>	align = "none";
			"slice" =>	slice = 1;
			"meet" =>	slice = 0;
			* =>
				if(len pp[i] >= 8 && pp[i][0] == 'x')
					align = pp[i];
			}
	}
	if(align == "none")
		return ref Matrix(sx, 0.0, x - vx*sx, 0.0, sy, y - vy*sy);
	sc := sx;
	if(slice && sy > sc || !slice && sy < sc)
		sc = sy;
	ax := 0.5;
	ay := 0.5;
	case align[1:4] {
	"Min" =>	ax = 0.0;
	"Max" =>	ax = 1.0;
	}
	case align[5:8] {
	"Min" =>	ay = 0.0;
	"Max" =>	ay = 1.0;
	}
	return ref Matrix(sc, 0.0, x + (w - vw*sc)*ax - vx*sc, 0.0, sc, y + (h - vh*sc)*ay - vy*sc);
}

# a symbol's viewBox into the width and height a use gives it (100% of
# the viewport when it gives none), at 0, 0: the use's x and y are its
# translation already
# lengths a style gives and no attribute does
stylegeom(a: Attributes): Attributes
{
	st := a.get("style");
	if(st == nil)
		return a;
	l := a.attrs;
	for(k := 0; k < len geomprops; k++)
		if(contains(st, geomprops[k]) && !hasattr(a, geomprops[k]) && (v := extract_style_prop(st, geomprops[k])) != nil &&
		   v[0] != 'a' && v[0] != 'i' && v[0] != 'v' && v[0] != 'u')	# (auto, inherit, var())
			l = Xml->Attribute(geomprops[k], v) :: l;
	return Attributes(l);
}
geomprops := array[] of {"width", "height"};

usesize(a, use: Attributes): Attributes
{
	r: list of Xml->Attribute;
	(w, h) := (use.get("width"), use.get("height"));
	# (data-w and data-h: what page.b, which makes them lengths, was given)
	if(w == nil)
		w = a.get("data-w");
	if(h == nil)
		h = a.get("data-h");
	for(l := a.attrs; l != nil; l = tl l)
		if(!((hd l).name == "width" && w != nil || (hd l).name == "height" && h != nil))
			r = hd l :: r;
	if(w != nil)
		r = Xml->Attribute("width", w) :: r;
	if(h != nil)
		r = Xml->Attribute("height", h) :: r;
	return Attributes(r);
}

fillrule(v: string): int
{
	if(trim(v) == "evenodd")
		return 1;
	return ~0;
}

attrsof(a: array of (string, string)): Attributes
{
	l: list of Xml->Attribute;
	for(i := len a - 1; i >= 0; i--)
		if(a[i].t1 != nil)
			l = Xml->Attribute(a[i].t0, a[i].t1) :: l;
	return Attributes(l);
}

# Skip an element and its children
skip_element(parser: ref Parser)
{
	for(;;) {
		item := parser.next();
		if(item == nil)
			break;
	}
}

# Parse defs section
parse_defs(parser: ref Parser, canvas: ref Canvas)
{
	for(;;) {
		item := parser.next();
		if(item == nil)
			break;

		pick t := item {
		Tag =>
			case t.name {
			"linearGradient" =>
				grad := parse_linear_gradient(parser, t.attrs, parse_style(t.attrs, default_style()));
				if(grad != nil)
					canvas.defs = grad :: canvas.defs;
			"radialGradient" =>
				grad := parse_radial_gradient(parser, t.attrs, parse_style(t.attrs, default_style()));
				if(grad != nil)
					canvas.defs = grad :: canvas.defs;
			* =>
				parser.down();
				skip_element(parser);
				parser.up();
			}
		}
	}
}

# A gradient's attributes, those it gives marked in set (and pct)
gradattrs(grad: ref Gradient, attrs: Attributes)
{
	grad.id = attrs.get("id");
	if((h := attrs.get("href")) == nil)
		h = attrs.get("xlink:href");
	h = trim(h);
	if(h != nil && len h > 1 && h[0] == '#')
		grad.href = h[1:];
	grad.x2 = 1.0;
	grad.cx = grad.cy = grad.r = 0.5;
	grad.pct = 1<<2 | 1<<4 | 1<<5 | 1<<6;	# (percentages, those not given)
	names := array[] of {"x1", "y1", "x2", "y2", "cx", "cy", "r", "fx", "fy"};
	for(k := 0; k < len names; k++) {
		v := attrs.get(names[k]);
		if(v == nil)
			continue;
		v = trim(v);
		x := 0.0;
		if(len v > 0 && v[len v - 1] == '%') {
			x = real v[0:len v - 1] / 100.0;
			grad.pct |= 1 << k;
		} else {
			grad.pct &= ~(1 << k);
			x = parse_length(v, 0.0);
		}
		grad.set |= 1 << k;
		case k {
		0 => grad.x1 = x;
		1 => grad.y1 = x;
		2 => grad.x2 = x;
		3 => grad.y2 = x;
		4 => grad.cx = x;
		5 => grad.cy = x;
		6 => grad.r = x;
		7 => grad.fx = x;
		8 => grad.fy = x;
		}
	}
	if((u := attrs.get("gradientUnits")) != nil) {
		grad.set |= Gunits;
		grad.user = trim(u) == "userSpaceOnUse";
	}
	if((t := attrs.get("gradientTransform")) != nil && istransform(t)) {
		grad.set |= Gtransform;
		grad.transform = parse_transform(t);
	}
	if((sm := attrs.get("spreadMethod")) != nil) {
		grad.set |= Gspread;
		case trim(sm) {
		"reflect" =>	grad.spread = Sreflect;
		"repeat" =>	grad.spread = Srepeat;
		}
	}
	ci := attrs.get("color-interpolation");
	if((cst := attrs.get("style")) != nil && (cv := extract_style_prop(cst, "color-interpolation")) != nil)
		ci = cv;
	grad.linearrgb = lower(trim(ci)) == "linearrgb";
	if(!grad.linear && (fr := trim(attrs.get("fr"))) != nil) {
		grad.fr = parse_length(fr, 0.0);
		if(fr[len fr - 1] == '%')
			grad.fr /= 100.0;
		if(grad.fr > 0.0)
			grad.kind = Gcone;
	}
}

# Parse a linear gradient
parse_linear_gradient(parser: ref Parser, attrs: Attributes, st: ref Style): ref Gradient
{
	grad := ref Gradient;
	(grad.kind, grad.fr) = (0, 0.0);
	grad.linear = 1;
	gradattrs(grad, attrs);

	parser.down();
	grad.stops = parse_gradient_stops(parser, st);
	parser.up();

	return grad;
}

# Parse a radial gradient
parse_radial_gradient(parser: ref Parser, attrs: Attributes, st: ref Style): ref Gradient
{
	grad := ref Gradient;
	(grad.kind, grad.fr) = (0, 0.0);
	grad.linear = 0;
	gradattrs(grad, attrs);

	parser.down();
	grad.stops = parse_gradient_stops(parser, st);
	parser.up();

	return grad;
}

# Parse gradient stops
parse_gradient_stops(parser: ref Parser, gst: ref Style): list of ref GradStop
{
	stops: list of ref GradStop;
	for(;;) {
		item := parser.next();
		if(item == nil)
			break;
		pick t := item {
		Tag =>
			if(t.name == "stop") {
				stop := ref GradStop;
				off := t.attrs.get("offset");
				if(off != nil) {
					if(off[len off - 1] == '%')
						stop.offset = real off[0:len off - 1] / 100.0;
					else
						stop.offset = real off;
				}
				sc := t.attrs.get("stop-color");
				if(sc == nil) {
					# Try style attribute
					st := t.attrs.get("style");
					if(st != nil)
						sc = extract_style_prop(st, "stop-color");
				}
				if(sc != nil && lower(trim(sc)) == "currentcolor")
					stop.color = parse_style(t.attrs, gst).color;
				else if(sc != nil)
					stop.color = parse_color(sc);
				else
					stop.color = ref Color(0, 0, 0, 255);
				stop.opacity = 1.0;
				so := t.attrs.get("stop-opacity");
				if(so == nil && (st := t.attrs.get("style")) != nil)
					so = extract_style_prop(st, "stop-opacity");
				if(so != nil)
					stop.opacity = real trim(so);
				stops = stop :: stops;
			}
		}
	}
	# Reverse to maintain order
	result: list of ref GradStop;
	for(s := stops; s != nil; s = tl s)
		result = hd s :: result;
	return result;	# actually this double-reverses, so just return stops
}

# ==================== Shape Renderers ====================

render_rect(canvas: ref Canvas, attrs: Attributes, xform: ref Matrix, style: ref Style)
{
	x := px(attrs.get("x"), 0.0);
	y := py(attrs.get("y"), 0.0);
	w := px(attrs.get("width"), 0.0);
	h := py(attrs.get("height"), 0.0);
	rx := px(attrs.get("rx"), 0.0);
	ry := py(attrs.get("ry"), 0.0);

	if(w <= 0.0 || h <= 0.0)
		return;

	segs: list of ref Segment;
	if(rx > 0.0 || ry > 0.0) {
		# Rounded rect - approximate corners with cubic beziers
		if(rx <= 0.0) rx = ry;
		if(ry <= 0.0) ry = rx;
		if(rx > w/2.0) rx = w/2.0;
		if(ry > h/2.0) ry = h/2.0;
		k := 0.5522847498;	# magic constant for circular arcs
		kx := rx * k;
		ky := ry * k;

		segs = ref Segment(SEG_MOVETO, x+rx, y, 0.0, 0.0, 0.0, 0.0) :: segs;
		segs = ref Segment(SEG_LINETO, x+w-rx, y, 0.0, 0.0, 0.0, 0.0) :: segs;
		segs = ref Segment(SEG_CUBICTO, x+w-rx+kx, y, x+w, y+ry-ky, x+w, y+ry) :: segs;
		segs = ref Segment(SEG_LINETO, x+w, y+h-ry, 0.0, 0.0, 0.0, 0.0) :: segs;
		segs = ref Segment(SEG_CUBICTO, x+w, y+h-ry+ky, x+w-rx+kx, y+h, x+w-rx, y+h) :: segs;
		segs = ref Segment(SEG_LINETO, x+rx, y+h, 0.0, 0.0, 0.0, 0.0) :: segs;
		segs = ref Segment(SEG_CUBICTO, x+rx-kx, y+h, x, y+h-ry+ky, x, y+h-ry) :: segs;
		segs = ref Segment(SEG_LINETO, x, y+ry, 0.0, 0.0, 0.0, 0.0) :: segs;
		segs = ref Segment(SEG_CUBICTO, x, y+ry-ky, x+rx-kx, y, x+rx, y) :: segs;
		segs = ref Segment(SEG_CLOSE, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0) :: segs;
	} else {
		segs = ref Segment(SEG_MOVETO, x, y, 0.0, 0.0, 0.0, 0.0) :: segs;
		segs = ref Segment(SEG_LINETO, x+w, y, 0.0, 0.0, 0.0, 0.0) :: segs;
		segs = ref Segment(SEG_LINETO, x+w, y+h, 0.0, 0.0, 0.0, 0.0) :: segs;
		segs = ref Segment(SEG_LINETO, x, y+h, 0.0, 0.0, 0.0, 0.0) :: segs;
		segs = ref Segment(SEG_CLOSE, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0) :: segs;
	}

	path := reverse_segments(segs);
	draw_shape(canvas, path, xform, style, attrs, 0);
}

render_circle(canvas: ref Canvas, attrs: Attributes, xform: ref Matrix, style: ref Style)
{
	cx := px(attrs.get("cx"), 0.0);
	cy := py(attrs.get("cy"), 0.0);
	r := pd(attrs.get("r"), 0.0);
	if(r <= 0.0)
		return;

	path := make_ellipse_path(cx, cy, r, r);
	draw_shape(canvas, path, xform, style, attrs, 0);
}

render_ellipse(canvas: ref Canvas, attrs: Attributes, xform: ref Matrix, style: ref Style)
{
	cx := px(attrs.get("cx"), 0.0);
	cy := py(attrs.get("cy"), 0.0);
	(rx, ry) := radii(attrs);
	if(rx <= 0.0 || ry <= 0.0)
		return;

	path := make_ellipse_path(cx, cy, rx, ry);
	draw_shape(canvas, path, xform, style, attrs, 0);
}

# an ellipse's: one that is auto, or not given, is as the other (SVG 2 7.4)
radii(attrs: Attributes): (real, real)
{
	(x, y) := (attrs.get("rx"), attrs.get("ry"));
	rx := px(x, 0.0);
	ry := py(y, 0.0);
	# (one that is negative is an error, as if it were not there)
	if(x == nil || x == "auto" || rx < 0.0)
		rx = ry;
	else if(y == nil || y == "auto" || ry < 0.0)
		ry = rx;
	return (rx, ry);
}

make_ellipse_path(cx, cy, rx, ry: real): list of ref Segment
{
	# Approximate ellipse with 4 cubic bezier curves
	k := 0.5522847498;
	kx := rx * k;
	ky := ry * k;

	segs: list of ref Segment;
	segs = ref Segment(SEG_MOVETO, cx+rx, cy, 0.0, 0.0, 0.0, 0.0) :: segs;
	segs = ref Segment(SEG_CUBICTO, cx+rx, cy+ky, cx+kx, cy+ry, cx, cy+ry) :: segs;
	segs = ref Segment(SEG_CUBICTO, cx-kx, cy+ry, cx-rx, cy+ky, cx-rx, cy) :: segs;
	segs = ref Segment(SEG_CUBICTO, cx-rx, cy-ky, cx-kx, cy-ry, cx, cy-ry) :: segs;
	segs = ref Segment(SEG_CUBICTO, cx+kx, cy-ry, cx+rx, cy-ky, cx+rx, cy) :: segs;
	segs = ref Segment(SEG_CLOSE, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0) :: segs;
	return reverse_segments(segs);
}

render_line(canvas: ref Canvas, attrs: Attributes, xform: ref Matrix, style: ref Style)
{
	x1 := px(attrs.get("x1"), 0.0);
	y1 := py(attrs.get("y1"), 0.0);
	x2 := px(attrs.get("x2"), 0.0);
	y2 := py(attrs.get("y2"), 0.0);

	segs := ref Segment(SEG_MOVETO, x1, y1, 0.0, 0.0, 0.0, 0.0) ::
		ref Segment(SEG_LINETO, x2, y2, 0.0, 0.0, 0.0, 0.0) :: nil;
	draw_shape(canvas, segs, xform, style, attrs, 1);
}

render_polyline(canvas: ref Canvas, attrs: Attributes, xform: ref Matrix, style: ref Style, closed: int)
{
	points_str := attrs.get("points");
	if(points_str == nil)
		return;

	nums := parse_numbers(points_str);
	if(len nums < 4)
		return;

	segs: list of ref Segment;
	segs = ref Segment(SEG_MOVETO, nums[0], nums[1], 0.0, 0.0, 0.0, 0.0) :: segs;
	for(i := 2; i + 1 < len nums; i += 2)
		segs = ref Segment(SEG_LINETO, nums[i], nums[i+1], 0.0, 0.0, 0.0, 0.0) :: segs;
	if(closed)
		segs = ref Segment(SEG_CLOSE, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0) :: segs;

	path := reverse_segments(segs);
	draw_shape(canvas, path, xform, style, attrs, 1);
}

render_path(canvas: ref Canvas, attrs: Attributes, xform: ref Matrix, style: ref Style)
{
	d := attrs.get("d");
	if(d == nil)
		return;

	path := parse_path_data(d);
	if(path == nil)
		return;

	draw_shape(canvas, path, xform, style, attrs, 1);
}

render_text(parser: ref Parser, canvas: ref Canvas, attrs: Attributes, xform: ref Matrix, style: ref Style)
{
	preserve := attrs.get("xml:space") == "preserve";
	parser.down();
	textrun(parser, canvas, attrs, xform, style, (px(attrs.get("x"), 0.0), py(attrs.get("y"), 0.0)), preserve);
	parser.up();
}

# The text and tspans inside a text element, drawn from the pen
# position (x, y) in user space, which each tspan's x and y (and dx,
# dy) move; the pen after it.
textrun(parser: ref Parser, canvas: ref Canvas, attrs: Attributes, xform: ref Matrix, style: ref Style, pen: (real, real), preserve: int): (real, real)
{
	for(;;) {
		item := parser.next();
		if(item == nil)
			break;
		pick t := item {
		Text =>
			# the parser trims a text's ends and says so: a space there
			# separates it from a tspan beside it
			txt := t.ch;
			if(t.ws1)
				txt = " " + txt;
			if(t.ws2 && t.ch != nil)
				txt += " ";
			pen = drawtext(canvas, squashtext(txt, preserve), pen, xform, style);
		Tag =>
			if(t.name == "tspan" || t.name == "a") {
				(x, y) := pen;
				if((v := t.attrs.get("x")) != nil)
					x = px(firstnum(v), x);
				if((v = t.attrs.get("y")) != nil)
					y = py(firstnum(v), y);
				if((v = t.attrs.get("dx")) != nil)
					x += px(firstnum(v), 0.0);
				if((v = t.attrs.get("dy")) != nil)
					y += py(firstnum(v), 0.0);
				ts := parse_style(t.attrs, style);
				parser.down();
				pen = textrun(parser, canvas, t.attrs, xform, ts, (x, y), preserve);
				parser.up();
			}
		}
	}
	return pen;
}

# the first of a list of coordinates (one per glyph, of which we take the first)
firstnum(v: string): string
{
	p := split_whitespace_comma(v);
	if(len p == 0)
		return v;
	return p[0];
}

# xml:space default: newlines and tabs are spaces, runs one space,
# the ends kept (the next run may follow on the same line)
squashtext(s: string, preserve: int): string
{
	r := "";
	sp := 0;
	for(i := 0; i < len s; i++) {
		c := s[i];
		if(c == '\n' || c == '\r' || c == '\t')
			c = ' ';
		if(c == ' ' && !preserve) {
			if(sp)
				continue;
			sp = 1;
		} else
			sp = 0;
		r[len r] = c;
	}
	return r;
}

# the shipped faces: family*2 + bold
facefiles := array[] of {
	"DejaVuSans.ttf", "DejaVuSans-Bold.ttf",
	"DejaVuSerif.ttf", "DejaVuSerif-Bold.ttf",
	"DejaVuSansMono.ttf", "DejaVuSansMono-Bold.ttf",
};
faces: array of ref Face;

textface(st: ref Style): ref Face
{
	if(ofont == nil) {
		m := load OutlineFont OutlineFont->PATH;
		if(m == nil)
			return nil;
		m->init(display);
		faces = array[len facefiles] of ref Face;
		ofont = m;
	}
	i := st.family*2 + st.bold;
	if(faces[i] != nil)
		return faces[i];
	fd := sys->open("/fonts/ttf/dejavu/" + facefiles[i], Sys->OREAD);
	if(fd == nil)
		return nil;
	(ok, dir) := sys->fstat(fd);
	if(ok < 0)
		return nil;
	data := array[int dir.length] of byte;
	n := 0;
	while(n < len data && (k := sys->read(fd, data[n:], len data - n)) > 0)
		n += k;
	(f, nil) := ofont->open(data[0:n], "ttf");
	faces[i] = f;
	return f;
}

# The text in the outline face its style names, at its font size as
# the transform scales it, its baseline at the pen (moved for
# text-anchor); the pen after it.  Rotated and skewed text is drawn
# upright.
drawtext(canvas: ref Canvas, text: string, pen: (real, real), xform: ref Matrix, style: ref Style): (real, real)
{
	(x, y) := pen;
	if(text == nil)
		return pen;
	f := textface(style);
	fsize := style.font_size;
	if(fsize <= 0.0)
		fsize = 12.0;
	det := xform.a*xform.e - xform.b*xform.d;
	if(det < 0.0)
		det = -det;
	sc := sqrt(det);
	if(f == nil || sc <= 0.0)
		return (x + fsize * 0.6 * real len text, y);
	size := fsize * sc;
	gids := array[len text] of int;
	w := 0.0;	# in device pixels
	for(i := 0; i < len text; i++) {
		c := text[i];
		if(c == 16rA0)
			c = ' ';
		gids[i] = f.lookup(c);
		if(gids[i] < 0)
			gids[i] = 0;
		w += f.advance(gids[i], size);
	}
	case style.anchor {
	1 =>	x -= w / sc / 2.0;
	2 =>	x -= w / sc;
	}
	if((style.fill != nil || style.fillurl != nil) && !style.hidden) {
		src: ref Image;
		if(style.fill != nil)
			src = paint(current(style, style.fill), style.opacity*style.fill_opacity);
		if(src != nil) {
			(dx, dy) := transform_point(xform, x, y);
			gx := dx;
			for(i = 0; i < len text; i++) {
				if(text[i] != ' ')
					f.drawglyph(gids[i], size, canvas.img, Point(int gx, int dy), src);
				gx += f.advance(gids[i], size);
			}
		}
	}
	return (x + w / sc, y);
}

# ==================== SVG Path Parser ====================

parse_path_data(d: string): list of ref Segment
{
	segs: list of ref Segment;
	i := 0;
	n := len d;
	cx := 0.0;	# current point
	cy := 0.0;
	mx := 0.0;	# move-to point (for Z)
	my := 0.0;
	lx := 0.0;	# last control point (for S/T)
	ly := 0.0;

	last := 0;
	while(i < n) {
		# Skip whitespace and commas
		while(i < n && (d[i] == ' ' || d[i] == '\t' || d[i] == '\n' || d[i] == '\r' || d[i] == ','))
			i++;
		if(i >= n)
			break;

		cmd := d[i];
		if((cmd >= 'A' && cmd <= 'Z') || (cmd >= 'a' && cmd <= 'z'))
			i++;
		else
			break;	# an error, which ends it (SVG 2 9.5.4)
		if(segs == nil && cmd != 'm' && cmd != 'M')
			break;
		at := i;

		case cmd {
		'M' or 'm' =>
			# pairs after the first are implicit lines
			stype := SEG_MOVETO;
			for(;;) {
				(x, ni) := parse_path_number(d, i, n);
				if(ni == i) break;
				i = ni;
				(y, ni2) := parse_path_number(d, i, n); if(ni2 == i) return reverse_segments(segs); i = ni2;
				if(cmd == 'm') { x += cx; y += cy; }
				segs = ref Segment(stype, x, y, 0.0, 0.0, 0.0, 0.0) :: segs;
				cx = x; cy = y;
				if(stype == SEG_MOVETO) {
					mx = x; my = y;
				}
				stype = SEG_LINETO;
			}
		'L' or 'l' =>
			for(;;) {
				(x, ni) := parse_path_number(d, i, n);
				if(ni == i) break;
				i = ni;
				(y, ni2) := parse_path_number(d, i, n); if(ni2 == i) return reverse_segments(segs); i = ni2;
				if(cmd == 'l') { x += cx; y += cy; }
				segs = ref Segment(SEG_LINETO, x, y, 0.0, 0.0, 0.0, 0.0) :: segs;
				cx = x; cy = y;
			}
		'H' or 'h' =>
			for(;;) {
				(x, ni) := parse_path_number(d, i, n);
				if(ni == i) break;
				i = ni;
				if(cmd == 'h') x += cx;
				segs = ref Segment(SEG_LINETO, x, cy, 0.0, 0.0, 0.0, 0.0) :: segs;
				cx = x;
			}
		'V' or 'v' =>
			for(;;) {
				(y, ni) := parse_path_number(d, i, n);
				if(ni == i) break;
				i = ni;
				if(cmd == 'v') y += cy;
				segs = ref Segment(SEG_LINETO, cx, y, 0.0, 0.0, 0.0, 0.0) :: segs;
				cy = y;
			}
		'C' or 'c' =>
			for(;;) {
				(x1, ni) := parse_path_number(d, i, n);
				if(ni == i) break;
				i = ni;
				(y1, ni2) := parse_path_number(d, i, n); if(ni2 == i) return reverse_segments(segs); i = ni2;
				(x2, ni3) := parse_path_number(d, i, n); if(ni3 == i) return reverse_segments(segs); i = ni3;
				(y2, ni4) := parse_path_number(d, i, n); if(ni4 == i) return reverse_segments(segs); i = ni4;
				(x, ni5) := parse_path_number(d, i, n); if(ni5 == i) return reverse_segments(segs); i = ni5;
				(y, ni6) := parse_path_number(d, i, n); if(ni6 == i) return reverse_segments(segs); i = ni6;
				if(cmd == 'c') {
					x1 += cx; y1 += cy;
					x2 += cx; y2 += cy;
					x += cx; y += cy;
				}
				segs = ref Segment(SEG_CUBICTO, x1, y1, x2, y2, x, y) :: segs;
				lx = x2; ly = y2;
				cx = x; cy = y;
			}
		'S' or 's' =>
			if(last != 'c' && last != 's')
				(lx, ly) = (cx, cy);	# (nothing to reflect)
			for(;;) {
				(x2, ni) := parse_path_number(d, i, n);
				if(ni == i) break;
				i = ni;
				(y2, ni2) := parse_path_number(d, i, n); if(ni2 == i) return reverse_segments(segs); i = ni2;
				(x, ni3) := parse_path_number(d, i, n); if(ni3 == i) return reverse_segments(segs); i = ni3;
				(y, ni4) := parse_path_number(d, i, n); if(ni4 == i) return reverse_segments(segs); i = ni4;
				if(cmd == 's') {
					x2 += cx; y2 += cy;
					x += cx; y += cy;
				}
				# Reflected control point
				x1 := 2.0*cx - lx;
				y1 := 2.0*cy - ly;
				segs = ref Segment(SEG_CUBICTO, x1, y1, x2, y2, x, y) :: segs;
				lx = x2; ly = y2;
				cx = x; cy = y;
			}
		'Q' or 'q' =>
			for(;;) {
				(x1, ni) := parse_path_number(d, i, n);
				if(ni == i) break;
				i = ni;
				(y1, ni2) := parse_path_number(d, i, n); if(ni2 == i) return reverse_segments(segs); i = ni2;
				(x, ni3) := parse_path_number(d, i, n); if(ni3 == i) return reverse_segments(segs); i = ni3;
				(y, ni4) := parse_path_number(d, i, n); if(ni4 == i) return reverse_segments(segs); i = ni4;
				if(cmd == 'q') {
					x1 += cx; y1 += cy;
					x += cx; y += cy;
				}
				segs = ref Segment(SEG_QUADTO, x1, y1, x, y, 0.0, 0.0) :: segs;
				lx = x1; ly = y1;
				cx = x; cy = y;
			}
		'T' or 't' =>
			if(last != 'q' && last != 't')
				(lx, ly) = (cx, cy);
			for(;;) {
				(x, ni) := parse_path_number(d, i, n);
				if(ni == i) break;
				i = ni;
				(y, ni2) := parse_path_number(d, i, n); if(ni2 == i) return reverse_segments(segs); i = ni2;
				if(cmd == 't') { x += cx; y += cy; }
				x1 := 2.0*cx - lx;
				y1 := 2.0*cy - ly;
				segs = ref Segment(SEG_QUADTO, x1, y1, x, y, 0.0, 0.0) :: segs;
				lx = x1; ly = y1;
				cx = x; cy = y;
			}
		'A' or 'a' =>
			for(;;) {
				(arx, ni) := parse_path_number(d, i, n);
				if(ni == i) break;
				i = ni;
				(ary, ni2) := parse_path_number(d, i, n); if(ni2 == i) return reverse_segments(segs); i = ni2;
				(angle, ni3) := parse_path_number(d, i, n); if(ni3 == i) return reverse_segments(segs); i = ni3;
				(large_arc, ni4) := parse_path_flag(d, i, n); if(ni4 == i) return reverse_segments(segs); i = ni4;
				(sweep, ni5) := parse_path_flag(d, i, n); if(ni5 == i) return reverse_segments(segs); i = ni5;
				(x, ni6) := parse_path_number(d, i, n); if(ni6 == i) return reverse_segments(segs); i = ni6;
				(y, ni7) := parse_path_number(d, i, n); if(ni7 == i) return reverse_segments(segs); i = ni7;
				if(cmd == 'a') { x += cx; y += cy; }
				# Convert arc to cubic beziers
				arc_segs := arc_to_cubics(cx, cy, arx, ary, angle, int large_arc, int sweep, x, y);
				for(as := arc_segs; as != nil; as = tl as) {
					if(tl as != nil)
						(hd as).stype = SEG_PART;
					segs = hd as :: segs;
				}
				cx = x; cy = y;
			}
		'Z' or 'z' =>
			segs = ref Segment(SEG_CLOSE, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0) :: segs;
			cx = mx; cy = my;
		* =>
			return reverse_segments(segs);
		}
		if(i == at && cmd != 'z' && cmd != 'Z')
			break;
		last = cmd | 16r20;
	}

	return reverse_segments(segs);
}

# Parse a number from path data
# A number at i, and where it ends; where there is none, i itself, so
# the caller sees nothing was read (not the whitespace before a command).
parse_path_number(d: string, i, n: int): (real, int)
{
	orig := i;
	# Skip whitespace and commas
	while(i < n && (d[i] == ' ' || d[i] == '\t' || d[i] == '\n' || d[i] == '\r' || d[i] == ','))
		i++;
	if(i >= n)
		return (0.0, orig);

	start := i;
	if(i < n && (d[i] == '-' || d[i] == '+'))
		i++;
	while(i < n && d[i] >= '0' && d[i] <= '9')
		i++;
	if(i < n && d[i] == '.') {
		i++;
		if(i >= n || d[i] < '0' || d[i] > '9')
			return (0.0, orig);	# (a point has digits after it)
		while(i < n && d[i] >= '0' && d[i] <= '9')
			i++;
	}
	# Scientific notation
	if(i < n && (d[i] == 'e' || d[i] == 'E')) {
		i++;
		if(i < n && (d[i] == '-' || d[i] == '+'))
			i++;
		while(i < n && d[i] >= '0' && d[i] <= '9')
			i++;
	}

	if(i == start)
		return (0.0, orig);

	return (real d[start:i], i);
}

# An arc's flag: one character, 0 or 1, so that "a7 7 0 015.6 11.2"
# is flags 0 and 1, then 5.6 (SVG 2 path grammar, flag)
parse_path_flag(d: string, i, n: int): (real, int)
{
	orig := i;
	while(i < n && (d[i] == ' ' || d[i] == '\t' || d[i] == '\n' || d[i] == '\r' || d[i] == ','))
		i++;
	if(i < n && (d[i] == '0' || d[i] == '1'))
		return (real (d[i] - '0'), i + 1);
	return (0.0, orig);
}

# ==================== Rasterizer ====================

# The path, transformed, as a Draw path
topath(path: list of ref Segment, m: ref Matrix): ref Path
{
	if((q := clipfar(path, m)) != nil)
		return q;
	p := Path.new();
	for(; path != nil; path = tl path) {
		seg := hd path;
		case seg.stype {
		SEG_MOVETO =>
			(x, y) := transform_point(m, seg.x1, seg.y1);
			p.moveto(x, y);
		SEG_LINETO =>
			(x, y) := transform_point(m, seg.x1, seg.y1);
			p.lineto(x, y);
		SEG_CUBICTO or SEG_PART =>
			(x1, y1) := transform_point(m, seg.x1, seg.y1);
			(x2, y2) := transform_point(m, seg.x2, seg.y2);
			(x3, y3) := transform_point(m, seg.x3, seg.y3);
			p.curveto(x1, y1, x2, y2, x3, y3);
		SEG_QUADTO =>
			(x1, y1) := transform_point(m, seg.x1, seg.y1);
			(x2, y2) := transform_point(m, seg.x2, seg.y2);
			p.quadto(x1, y1, x2, y2);
		SEG_CLOSE =>
			p.close();
		}
	}
	return p;
}

# A path of lines with corners further out than the draw device's
# coordinates hold, cut to where they do (a mask's rect 100px wide in
# units of a box 100px wide: mask-mode-to-mask-type-svg); nil if it has
# none, or has curves.
FAR: con 8000.0;

clipfar(path: list of ref Segment, m: ref Matrix): ref Path
{
	far := 0;
	for(l := path; l != nil; l = tl l) {
		seg := hd l;
		if(seg.stype == SEG_CLOSE)
			continue;
		if(seg.stype != SEG_MOVETO && seg.stype != SEG_LINETO)
			return nil;
		(x, y) := transform_point(m, seg.x1, seg.y1);
		if(x < -FAR || x > FAR || y < -FAR || y > FAR)
			far = 1;
	}
	if(!far)
		return nil;
	p := Path.new();
	poly: list of (real, real);
	for(l = path; l != nil; l = tl l) {
		seg := hd l;
		if(seg.stype == SEG_MOVETO) {
			addclipped(p, poly);
			poly = nil;
		}
		if(seg.stype != SEG_CLOSE)
			poly = transform_point(m, seg.x1, seg.y1) :: poly;
	}
	addclipped(p, poly);
	return p;
}

addclipped(p: ref Path, poly: list of (real, real))
{
	for(side := 0; side < 4 && poly != nil; side++) {
		out: list of (real, real);
		for(l := poly; l != nil; l = tl l) {
			(ax, ay) := hd l;
			(bx, by) := hd poly;
			if(tl l != nil)
				(bx, by) = hd tl l;
			(da, db) := (within(side, ax, ay), within(side, bx, by));
			if(da >= 0.0)
				out = (ax, ay) :: out;
			if((da >= 0.0) != (db >= 0.0)) {
				t := da / (da - db);
				out = (ax + (bx - ax)*t, ay + (by - ay)*t) :: out;
			}
		}
		poly = out;
	}
	if(poly == nil)
		return;
	(x, y) := hd poly;
	p.moveto(x, y);
	for(poly = tl poly; poly != nil; poly = tl poly) {
		(x, y) = hd poly;
		p.lineto(x, y);
	}
	p.close();
}

within(side: int, x, y: real): real
{
	case side {
	0 =>	return x + FAR;
	1 =>	return FAR - x;
	2 =>	return y + FAR;
	}
	return FAR - y;
}

# A colour at an opacity as a source image: Draw's colours are premultiplied
paint(c: ref Color, opacity: real): ref Image
{
	if(opacity < 0.0)
		opacity = 0.0;
	if(opacity > 1.0)
		opacity = 1.0;
	a := int (real c.a * opacity);
	if(a <= 0)
		return nil;
	if(a > 255)
		a = 255;
	v := ((c.r*a + 127)/255) << 24 | ((c.g*a + 127)/255) << 16 | ((c.b*a + 127)/255) << 8 | a;
	return display.newimage(Rect((0, 0), (1, 1)), Draw->RGBA32, 1, v);
}

fill_path(canvas: ref Canvas, path: list of ref Segment, xform: ref Matrix, style: ref Style)
{
	if(style.hidden)
		return;
	if(style.fillurl != nil && (g := gradient(canvas, style.fillurl)) != nil) {
		gradfill(canvas, path, xform, g, style.opacity*style.fill_opacity, style, 0, 0.0);
		return;
	}
	if(style.fillurl != nil && (pt := pattern(canvas, style.fillurl)) != nil) {
		patfill(canvas, path, xform, pt, style.opacity*style.fill_opacity, style, 0, 0.0);
		return;
	}
	if(style.fill == nil)
		return;
	fill_path_color(canvas, path, xform, current(style, style.fill), style.opacity*style.fill_opacity, style.fill_rule);
}

fill_path_color(canvas: ref Canvas, path: list of ref Segment, xform: ref Matrix, color: ref Color, opacity: real, rule: int)
{
	if(path == nil || (src := paint(color, opacity)) == nil)
		return;
	canvas.img.fillpath(topath(path, xform), rule, src, (0, 0));
}

pathscale := 1.0;	# user units to one of the shape's pathLength
context: ref Context;	# what the marker being drawn is of

# a shape's fill, stroke and markers, in the order its paint-order gives
draw_shape(canvas: ref Canvas, path: list of ref Segment, xform: ref Matrix, style: ref Style, attrs: Attributes, marked: int)
{
	pathscale = 1.0;
	if(style.dash != nil && (zl := trim(attrs.get("pathLength"))) != nil && zl[0] >= '0' && zl[0] <= '9' && real zl == 0.0) {
		style = ref *style;
		style.dash = nil;	# (no length is any part of none)
	}
	if(style.dash != nil && (pl := parse_length(attrs.get("pathLength"), 0.0)) > 0.0 && (l := pathlength(path)) > 0.0)
		pathscale = l / pl;
	for(i := 0; i < 3; i++)
		case style.order[i] {
		'f' =>
			fill_path(canvas, path, xform, style);
		's' =>
			stroke_path(canvas, path, xform, style);
		'm' =>
			if(marked && style.markers != nil && !clipping && !style.hidden)
				markers(canvas, path, xform, style);
		}
	pathscale = 1.0;
}

moved(path: list of ref Segment, m: ref Matrix): list of ref Segment
{
	r: list of ref Segment;
	for(; path != nil; path = tl path) {
		g := ref *hd path;
		if(g.stype != SEG_CLOSE) {
			(g.x1, g.y1) = transform_point(m, g.x1, g.y1);
			(g.x2, g.y2) = transform_point(m, g.x2, g.y2);
			(g.x3, g.y3) = transform_point(m, g.x3, g.y3);
		}
		r = g :: r;
	}
	return reverse_segments(r);
}

# a path as lines: each subpath's points, and whether it is closed;
# scale is pixels to its unit
Sub: adt {
	p:	list of (real, real);	# last first
	closed:	int;
};

flatten(path: list of ref Segment, scale: real): list of ref Sub
{
	l: list of ref Sub;
	c: ref Sub;
	(x, y, sx, sy) := (0.0, 0.0, 0.0, 0.0);
	for(; path != nil; path = tl path) {
		g := hd path;
		if(g.stype == SEG_MOVETO) {
			(x, y, sx, sy) = (g.x1, g.y1, g.x1, g.y1);
			c = ref Sub((x, y) :: nil, 0);
			l = c :: l;
			continue;
		}
		if(c == nil) {
			c = ref Sub((x, y) :: nil, 0);
			l = c :: l;
		}
		case g.stype {
		SEG_LINETO =>
			(x, y) = (g.x1, g.y1);
			c.p = (x, y) :: c.p;
		SEG_CUBICTO or SEG_PART or SEG_QUADTO =>
			(ax, ay, bx, by, ex, ey) := (g.x1, g.y1, g.x2, g.y2, g.x3, g.y3);
			if(g.stype == SEG_QUADTO) {
				(ex, ey) = (g.x2, g.y2);
				(bx, by) = (ex + (ax - ex)*2.0/3.0, ey + (ay - ey)*2.0/3.0);
				(ax, ay) = (x + (ax - x)*2.0/3.0, y + (ay - y)*2.0/3.0);
			}
			n := int ((hyp(ax - x, ay - y) + hyp(bx - ax, by - ay) + hyp(ex - bx, ey - by)) * (scale + 1.0) / 2.0);
			if(n < 8)
				n = 8;
			if(n > 200)
				n = 200;
			for(i := 1; i <= n; i++) {
				t := real i / real n;
				u := 1.0 - t;
				(q0, q1, q2, q3) := (u*u*u, 3.0*u*u*t, 3.0*u*t*t, t*t*t);
				c.p = (q0*x + q1*ax + q2*bx + q3*ex, q0*y + q1*ay + q2*by + q3*ey) :: c.p;
			}
			(x, y) = (ex, ey);
		SEG_CLOSE =>
			if(x != sx || y != sy)
				c.p = (sx, sy) :: c.p;
			c.closed = 1;
			(x, y) = (sx, sy);
			c = nil;
		}
	}
	r: list of ref Sub;
	for(; l != nil; l = tl l)
		r = hd l :: r;
	return r;
}

hyp(x, y: real): real
{
	return sqrt(x*x + y*y);
}

pathlength(path: list of ref Segment): real
{
	t := 0.0;
	for(l := flatten(path, 4.0); l != nil; l = tl l)
		for(p := (hd l).p; tl p != nil; p = tl p)
			t += hyp((hd p).t0 - (hd tl p).t0, (hd p).t1 - (hd tl p).t1);
	return t;
}

MAXDASHES: con 20000;

# path cut into dash's dashes, each k times as long as it says
dashed(path: list of ref Segment, dash: array of real, off, k, scale: real): list of ref Segment
{
	sum := 0.0;
	for(i := 0; i < len dash; i++)
		sum += dash[i] * k;
	if(sum <= 0.0)
		return path;
	off *= k;
	off -= sum * floor(off / sum);
	first := 0;
	while(off >= dash[first]*k && first < len dash - 1) {
		off -= dash[first]*k;
		first++;
	}
	r: list of ref Segment;
	count := 0;
	for(l := flatten(path, scale); l != nil; l = tl l) {
		pts: list of (real, real);
		for(p := (hd l).p; p != nil; p = tl p)
			pts = hd p :: pts;
		(x, y) := hd pts;
		(d, left) := (first, dash[first]*k - off);
		cuts: list of list of (real, real);	# the dashes, each its points last first
		c: list of (real, real);
		if((d & 1) == 0)
			c = (x, y) :: nil;
		for(pts = tl pts; pts != nil; pts = tl pts) {
			(ex, ey) := hd pts;
			w := hyp(ex - x, ey - y);
			while(w > left) {
				if(count++ > MAXDASHES)
					return path;
				t := left / w;
				(x, y) = (x + (ex - x)*t, y + (ey - y)*t);
				w -= left;
				if((d & 1) == 0) {
					cuts = ((x, y) :: c) :: cuts;
					c = nil;
				} else
					c = (x, y) :: nil;
				d = (d + 1) % len dash;
				left = dash[d]*k;
			}
			left -= w;
			(x, y) = (ex, ey);
			if((d & 1) == 0)
				c = (x, y) :: c;
		}
		if(c != nil && tl c != nil)
			if((hd l).closed && (first & 1) == 0 && cuts != nil) {
				# round the join: the last runs into the first
				o: list of list of (real, real);
				for(; tl cuts != nil; cuts = tl cuts)
					o = hd cuts :: o;
				f: list of (real, real);
				for(q := hd cuts; q != nil; q = tl q)
					f = hd q :: f;
				for(f = tl f; f != nil; f = tl f)
					c = hd f :: c;
				cuts = c :: o;
			} else
				cuts = c :: cuts;
		for(; cuts != nil; cuts = tl cuts) {
			# (backwards: a dash is the same either way)
			q := hd cuts;
			r = ref Segment(SEG_MOVETO, (hd q).t0, (hd q).t1, 0.0, 0.0, 0.0, 0.0) :: r;
			for(q = tl q; q != nil; q = tl q)
				r = ref Segment(SEG_LINETO, (hd q).t0, (hd q).t1, 0.0, 0.0, 0.0, 0.0) :: r;
		}
	}
	return reverse_segments(r);
}

# ==================== Markers (SVG 2 §13.7) ====================

Vertex: adt {
	x, y:	real;
	in, out:	int;	# whether it has a way in and a way out, and what they are
	ix, iy, ox, oy:	real;
};

direction(pts: array of (real, real)): (int, real, real)
{
	(x, y) := pts[0];
	for(i := 1; i < len pts; i++) {
		(ex, ey) := pts[i];
		d := hyp(ex - x, ey - y);
		if(d > 1e-9)
			return (1, (ex - x)/d, (ey - y)/d);
	}
	return (0, 0.0, 0.0);
}

markers(canvas: ref Canvas, path: list of ref Segment, xform: ref Matrix, style: ref Style)
{
	if(refdepth >= MAXREFDEPTH || curparser == nil)
		return;
	vl: list of ref Vertex;
	v, start: ref Vertex;
	n := 0;
	(cx, cy, fresh) := (0.0, 0.0, 0);	# the pen, and whether v ended a subpath
	for(l := path; l != nil; l = tl l) {
		g := hd l;
		if(g.stype == SEG_MOVETO || v == nil) {
			v = ref Vertex(0.0, 0.0, 0, 0, 0.0, 0.0, 0.0, 0.0);
			if(g.stype != SEG_CLOSE)
				(v.x, v.y) = (g.x1, g.y1);
			(cx, cy, fresh) = (v.x, v.y, 0);
			start = v;
			vl = v :: vl;
			n++;
			if(g.stype == SEG_MOVETO)
				continue;
		}
		if(start == nil)
			start = v;
		w := ref Vertex(g.x1, g.y1, 0, 0, 0.0, 0.0, 0.0, 0.0);
		pts: array of (real, real);
		case g.stype {
		SEG_LINETO =>
			pts = array[] of {(cx, cy), (g.x1, g.y1)};
		SEG_QUADTO =>
			(w.x, w.y) = (g.x2, g.y2);
			pts = array[] of {(cx, cy), (g.x1, g.y1), (g.x2, g.y2)};
		SEG_CLOSE =>
			(w.x, w.y) = (start.x, start.y);
			pts = array[] of {(cx, cy), (w.x, w.y)};
		* =>
			(w.x, w.y) = (g.x3, g.y3);
			pts = array[] of {(cx, cy), (g.x1, g.y1), (g.x2, g.y2), (g.x3, g.y3)};
		}
		(ok, dx, dy) := direction(pts);
		if(ok && (!v.out || fresh))
			(v.out, v.ox, v.oy, fresh) = (1, dx, dy, 0);
		back := array[len pts] of (real, real);
		for(i := 0; i < len pts; i++)
			back[i] = pts[len pts - 1 - i];
		(ok, dx, dy) = direction(back);
		(w.in, w.ix, w.iy) = (ok, -dx, -dy);
		if(!ok && v.in)
			(w.in, w.ix, w.iy) = (1, v.ix, v.iy);
		if(g.stype == SEG_CLOSE && v != start && w.x == cx && w.y == cy) {
			# (closed where it already is: that vertex is the last)
			if(v.in)
				(start.in, start.ix, start.iy) = (1, v.ix, v.iy);
			(v.out, v.ox, v.oy) = (start.out, start.ox, start.oy);
			(start, fresh) = (nil, 1);
		} else if(g.stype == SEG_CLOSE) {
			if(w.in)
				(start.in, start.ix, start.iy) = (1, w.ix, w.iy);
			(w.out, w.ox, w.oy) = (start.out, start.ox, start.oy);
			vl = w :: vl;
			n++;
			(v, start, fresh) = (w, nil, 1);
		} else if(g.stype != SEG_PART) {	# (whose end is no vertex)
			vl = w :: vl;
			n++;
			(v, fresh) = (w, 0);
		}
		(cx, cy) = (w.x, w.y);
	}
	bx: array of real;
	(bx, nil, nil) = bounds(canvas, path, xform, 0.0);
	octx := context;
	context = ref Context(style, bx, xform);
	a := array[n] of ref Vertex;
	for(; vl != nil; vl = tl vl)
		a[--n] = hd vl;
	for(i := 0; i < len a; i++) {
		if(i == 0 && style.markers[0] != nil)
			marker(canvas, style.markers[0], a[i], 1, xform, style);
		if(i > 0 && i < len a - 1 && style.markers[1] != nil)
			marker(canvas, style.markers[1], a[i], 0, xform, style);
		if(i == len a - 1 && style.markers[2] != nil)
			marker(canvas, style.markers[2], a[i], 0, xform, style);
	}
	context = octx;
}

marker(canvas: ref Canvas, id: string, v: ref Vertex, start: int, xform: ref Matrix, style: ref Style)
{
	rf := findid(canvas, id);
	if(rf == nil || rf.name != "marker")
		return;
	attrs := sheetattrs(rf.name, rf.attrs);
	(mw, mh) := (px(attrs.get("markerWidth"), 3.0), py(attrs.get("markerHeight"), 3.0));
	if(mw <= 0.0 || mh <= 0.0)
		return;
	ang := 0.0;
	case o := trim(attrs.get("orient")) {
	"auto" or "auto-start-reverse" =>
		(x, y) := (v.ox, v.oy);
		if(v.in && v.out) {
			# (between the two, and straight back square to it)
			(a0, a1) := (atan2(v.iy + 0.0, v.ix), atan2(v.oy + 0.0, v.ox));
			if(a0 - a1 > 3.1415926535 + 1e-6 || a1 - a0 > 3.1415926535 + 1e-6)
				a0 += 2.0*3.14159265358979;
			(x, y) = (cos((a0 + a1)/2.0), sin((a0 + a1)/2.0));
			if(hyp(v.ix + v.ox, v.iy + v.oy) < 1e-6)
				(x, y) = (v.iy, -v.ix);
		} else if(v.in)
			(x, y) = (v.ix, v.iy);
		if(x != 0.0 || y != 0.0)
			ang = atan2(y, x);
		if(start && o == "auto-start-reverse")
			ang += 3.14159265358979;
	* =>
		k := len o;
		while(k > 0 && (o[k-1] >= 'a' && o[k-1] <= 'z'))
			k--;
		ang = real o[0:k];
		case o[k:] {
		"rad" =>	;
		"grad" =>	ang *= 3.14159265358979 / 200.0;
		"turn" =>	ang *= 2.0 * 3.14159265358979;
		* =>	ang *= 3.14159265358979 / 180.0;
		}
	}
	k := style.stroke_width;
	if(style.nonscale > 0.0 && (md := xform.a*xform.e - xform.b*xform.d) != 0.0) {
		if(md < 0.0)
			md = -md;
		k *= style.nonscale / sqrt(md);
	}
	if(trim(attrs.get("markerUnits")) == "userSpaceOnUse")
		k = 1.0;
	if(k <= 0.0)
		return;
	(co, si) := (cos(ang), sin(ang));
	if(ang == 0.0)
		(co, si) = (1.0, 0.0);
	m := matrix_multiply(xform, ref Matrix(k*co, -k*si, v.x, k*si, k*co, v.y));
	(ow, oh) := (vbw, vbh);
	vp := nested_viewport(attrsof(array[] of {("width", sys->sprint("%g", mw)), ("height", sys->sprint("%g", mh)),
		("viewBox", attrs.get("viewBox")), ("preserveAspectRatio", attrs.get("preserveAspectRatio"))}));
	(x0, y0, w0, h0) := (0.0, 0.0, mw, mh);
	if(len (vb := split_whitespace_comma(attrs.get("viewBox"))) >= 4) {
		(x0, y0, w0, h0) = (real vb[0], real vb[1], real vb[2], real vb[3]);
		if(w0 <= 0.0 || h0 <= 0.0)
			return;
	}
	(vbw, vbh) = (w0, h0);
	(rx, ry) := transform_point(vp, refof(attrs.get("refX"), x0, w0, vbw), refof(attrs.get("refY"), y0, h0, vbh));
	m = matrix_multiply(m, ref Matrix(1.0, 0.0, -rx, 0.0, 1.0, -ry));
	mst := parse_style(attrs, outer(rf));
	mst.opacity = style.opacity;
	mst.markers = nil;
	ov := attrs.get("overflow");
	if((st := attrs.get("style")) != nil && (sv := extract_style_prop(st, "overflow")) != nil)
		ov = sv;
	saved := canvas.img;
	layer: ref Image;
	r := saved.r;
	clip := rectpath(0.0, 0.0, mw, mh);
	seen := 1;
	if(trim(ov) != "visible" && trim(ov) != "auto") {
		(nil, r, seen) = bounds(canvas, clip, m, 0.0);
		if(seen && (layer = display.newimage(r, Draw->RGBA32, 0, Draw->Transparent)) != nil)
			canvas.img = layer;
	}
	if(seen) {
		here := curparser.mark();
		refdepth++;
		{
			curparser.goto(rf.mark);
			curparser.down();
			render_children(curparser, canvas, matrix_multiply(m, vp), mst);
			curparser.up();
		} exception {
		"*" =>
			;
		}
		refdepth--;
		curparser.goto(here);
	}
	(canvas.img, vbw, vbh) = (saved, ow, oh);
	if(layer != nil && (mask := display.newimage(r, Draw->GREY8, 0, Draw->Black)) != nil) {
		mask.fillpath(topath(clip, m), ~0, display.white, (0, 0));
		saved.draw(r, layer, mask, r.min);
	}
}

rectpath(x0, y0, x1, y1: real): list of ref Segment
{
	return ref Segment(SEG_MOVETO, x0, y0, 0.0, 0.0, 0.0, 0.0) :: ref Segment(SEG_LINETO, x1, y0, 0.0, 0.0, 0.0, 0.0) ::
		ref Segment(SEG_LINETO, x1, y1, 0.0, 0.0, 0.0, 0.0) :: ref Segment(SEG_LINETO, x0, y1, 0.0, 0.0, 0.0, 0.0) ::
		ref Segment(SEG_CLOSE, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0) :: nil;
}

whole(v: real): int
{
	d := v - real int v;
	return d < 0.01 && d > -0.01;
}

# refX or refY: a length, or a side or the middle of the viewBox
refof(v: string, from, size, base: real): real
{
	case trim(v) {
	"left" or "top" =>	return from;
	"center" =>	return from + size/2.0;
	"right" or "bottom" =>	return from + size;
	}
	return plen(v, 0.0, base);
}

# Stroke a path, the width scaled as the transform scales area
stroke_path(canvas: ref Canvas, path: list of ref Segment, xform: ref Matrix, style: ref Style)
{
	if(style.stroke_width <= 0.0 || path == nil || style.hidden)
		return;
	det := xform.a*xform.e - xform.b*xform.d;
	if(det < 0.0)
		det = -det;
	sw := style.stroke_width * sqrt(det);
	if(style.nonscale > 0.0)
		sw = style.stroke_width * style.nonscale;
	if(sw <= 0.0)
		return;
	if(style.dash != nil) {
		k := pathscale;
		if(style.nonscale > 0.0 && style.strokeurl == nil) {
			# (measured where it is seen, as its width is)
			path = moved(path, xform);
			xform = ref Matrix(1.0, 0.0, 0.0, 0.0, 1.0, 0.0);
			k = style.nonscale;
		}
		path = dashed(path, style.dash, style.dashoff, k, sqrt(det));
		if(path == nil)
			return;
	}
	if(style.strokeurl != nil && (g := gradient(canvas, style.strokeurl)) != nil) {
		gradfill(canvas, path, xform, g, style.opacity*style.stroke_opacity, style, 1, sw);
		return;
	}
	if(style.strokeurl != nil && (pt := pattern(canvas, style.strokeurl)) != nil) {
		patfill(canvas, path, xform, pt, style.opacity*style.stroke_opacity, style, 1, sw);
		return;
	}
	if(style.stroke == nil)
		return;
	src := paint(current(style, style.stroke), style.opacity*style.stroke_opacity);
	if(src == nil)
		return;
	strokeon(canvas.img, path, xform, sw, style, src);
}

# Stroke path sw pixels wide.  The draw device's stroke is as wide every
# way: where the transform is not the same every way the stroke's outline
# is made here, in the path's own units, and filled.
strokeon(img: ref Image, path: list of ref Segment, m: ref Matrix, sw: real, style: ref Style, src: ref Image)
{
	w := style.stroke_width;
	span := hyp(m.a, m.d) + hyp(m.b, m.e);
	even := mag(m.a*m.b + m.d*m.e) < 1e-4*span*span && mag(m.a*m.a + m.d*m.d - m.b*m.b - m.e*m.e) < 1e-4*span*span;
	if(style.nonscale > 0.0) {
		if(!even)
			path = moved(path, m);
		if(!even)
			m = ref Matrix(1.0, 0.0, 0.0, 0.0, 1.0, 0.0);
		else
			w = sw / (span/2.0);
		if(!even)
			w = sw;
		even = 1;
	}
	if(span <= 0.0 || w <= 0.0 || even) {
		join := style.join;
		if(join == Draw->Joinmiter) {
			lim := style.miter;
			if(lim > 30000.0)
				lim = 30000.0;
			join |= int math->ceil(lim*256.0 - 0.01) << 8;	# (no less than asked: canvas's 1.416 mitres a right angle, 2d.line.miter.within)
		}
		img.strokepath(topath(path, m), sw, style.cap, join, src, (0, 0));
		return;
	}
	o := Outline.new(w/2.0, style.cap, style.join, style.miter, span/2.0);
	for(l := flatten(path, span/2.0); l != nil; l = tl l)
		o.sub(hd l);
	img.fillpath(topath(reverse_segments(o.segs), m), ~0, src, (0, 0));
}

# The outline of strokes hw either side of their paths: the left side of
# each out and then of it walked backwards, as libmemdraw's aastroke
# makes it.
Outline: adt {
	hw:	real;
	cap, join:	int;
	miter, scale:	real;
	segs:	list of ref Segment;	# last first
	begun:	int;

	new:	fn(hw: real, cap, join: int, miter, scale: real): ref Outline;
	line:	fn(o: self ref Outline, x, y: real);
	end:	fn(o: self ref Outline);
	sub:	fn(o: self ref Outline, s: ref Sub);
	turn:	fn(o: self ref Outline, v, u0, u1: (real, real), l0, l1: real);
	stop:	fn(o: self ref Outline, v, u: (real, real));
	round:	fn(o: self ref Outline, v, a, b: (real, real));
};

Outline.new(hw: real, cap, join: int, miter, scale: real): ref Outline
{
	return ref Outline(hw, cap, join, miter, scale, nil, 0);
}

Outline.line(o: self ref Outline, x, y: real)
{
	t := SEG_LINETO;
	if(!o.begun)
		t = SEG_MOVETO;
	o.begun = 1;
	o.segs = ref Segment(t, x, y, 0.0, 0.0, 0.0, 0.0) :: o.segs;
}

Outline.end(o: self ref Outline)
{
	if(o.begun)
		o.segs = ref Segment(SEG_CLOSE, 0.0, 0.0, 0.0, 0.0, 0.0, 0.0) :: o.segs;
	o.begun = 0;
}

Outline.sub(o: self ref Outline, s: ref Sub)
{
	n := len s.p;
	p := array[n] of (real, real);
	k := 0;
	r: list of (real, real);
	for(l := s.p; l != nil; l = tl l)
		r = hd l :: r;
	for(; r != nil; r = tl r)	# (one after itself is no line)
		if(k == 0 || (hd r).t0 != p[k-1].t0 || (hd r).t1 != p[k-1].t1)
			p[k++] = hd r;
	if(s.closed && k > 1 && p[0].t0 == p[k-1].t0 && p[0].t1 == p[k-1].t1)
		k--;
	if(k == 1) {	# a dot, where its caps have extent
		if(n > 1 || s.closed) {
			u := (1.0, 0.0);
			if(o.cap == Draw->Capbutt)
				return;
			o.stop(p[0], u);
			o.stop(p[0], (-1.0, 0.0));
			o.end();
		}
		return;
	}
	m := k - 1;
	if(s.closed)
		m = k;
	u := array[m] of (real, real);
	d := array[m] of real;
	for(i := 0; i < m; i++) {
		(x0, y0) := p[i];
		(x1, y1) := p[(i+1) % k];
		d[i] = hyp(x1 - x0, y1 - y0);
		u[i] = ((x1 - x0)/d[i], (y1 - y0)/d[i]);
	}
	if(s.closed) {
		for(i = 1; i <= k; i++)
			o.turn(p[i%k], u[i-1], u[i%k], d[i-1], d[i%k]);
		o.end();
		for(i = k; i > 0; i--)
			o.turn(p[i%k], opp(u[i%k]), opp(u[i-1]), d[i%k], d[i-1]);
		o.end();
		return;
	}
	for(i = 1; i < k-1; i++)
		o.turn(p[i], u[i-1], u[i], d[i-1], d[i]);
	o.stop(p[k-1], u[m-1]);
	for(i = k-2; i > 0; i--)
		o.turn(p[i], opp(u[i]), opp(u[i-1]), d[i], d[i-1]);
	o.stop(p[0], opp(u[0]));
	o.end();
}

opp(u: (real, real)): (real, real)
{
	return (-u.t0, -u.t1);
}

# the left side past v, where the line along u0 turns along u1
Outline.turn(o: self ref Outline, v, u0, u1: (real, real), l0, l1: real)
{
	(x, y) := v;
	(nx, ny) := (u0.t1, -u0.t0);
	(mx, my) := (u1.t1, -u1.t0);
	hw := o.hw;
	cross := u0.t0*u1.t1 - u0.t1*u1.t0;
	dot := u0.t0*u1.t0 + u0.t1*u1.t1;
	if(mag(cross) < 1e-9 && dot > 0.0) {
		o.line(x + hw*mx, y + hw*my);
		return;
	}
	near := l0;
	if(l1 < near)
		near = l1;
	if(cross < 0.0) {	# inside the turn
		if(dot > -1.0 && -hw*cross/(1.0 + dot) <= near) {
			k := hw/(1.0 + dot);
			o.line(x + k*(nx + mx), y + k*(ny + my));
			return;
		}
		o.line(x + hw*nx, y + hw*ny);
		o.line(x, y);
		o.line(x + hw*mx, y + hw*my);
		return;
	}
	o.line(x + hw*nx, y + hw*ny);
	case o.join {
	Draw->Joinround =>
		o.round(v, (nx, ny), (mx, my));
	Draw->Joinmiter =>
		if(dot > -1.0 && 2.0/(1.0 + dot) <= o.miter*o.miter) {
			k := hw/(1.0 + dot);
			o.line(x + k*(nx + mx), y + k*(ny + my));
		}
	}
	o.line(x + hw*mx, y + hw*my);
}

# the end at v, walking out along u: from the left side to the right
Outline.stop(o: self ref Outline, v, u: (real, real))
{
	(x, y) := v;
	(nx, ny) := (o.hw*u.t1, -o.hw*u.t0);
	(ex, ey) := (o.hw*u.t0, o.hw*u.t1);
	o.line(x + nx, y + ny);
	case o.cap {
	Draw->Capround =>
		o.round(v, (u.t1, -u.t0), u);
		o.line(x + ex, y + ey);
		o.round(v, u, (-u.t1, u.t0));
	Draw->Capsquare =>
		o.line(x + nx + ex, y + ny + ey);
		o.line(x - nx + ex, y - ny + ey);
	}
	o.line(x - nx, y - ny);
}

# the arc about v from its direction a to b, the short way, without its ends
Outline.round(o: self ref Outline, v, a, b: (real, real))
{
	t := math->atan2(a.t0*b.t1 - a.t1*b.t0, a.t0*b.t0 + a.t1*b.t1);
	n := int (mag(t) * sqrt(o.hw*o.scale) * 1.5) + 1;
	if(n > 64)
		n = 64;
	for(i := 1; i < n; i++) {
		(c, s) := (cos(t * real i / real n), sin(t * real i / real n));
		o.line(v.t0 + o.hw*(a.t0*c - a.t1*s), v.t1 + o.hw*(a.t0*s + a.t1*c));
	}
}

mag(x: real): real
{
	if(x < 0.0)
		return -x;
	return x;
}

# ==================== Gradients ====================

singular(m: ref Matrix): int
{
	det := m.a*m.e - m.b*m.d;
	return det > -1e-12 && det < 1e-12;
}

# whether t is a transform list at all (one that is not says nothing)
istransform(t: string): int
{
	t = trim(t);
	n := 0;
	while(t != nil) {
		for(i := 0; i < len t && t[i] != '('; i++)
			;
		for(e := i; e < len t && t[e] != ')'; e++)
			;
		if(e >= len t)
			return 0;
		case trim(t[0:i]) {
		"matrix" or "translate" or "scale" or "rotate" or "skewX" or "skewY" =>	;
		* =>	return 0;
		}
		n++;
		for(e++; e < len t && (t[e] == ' ' || t[e] == ',' || t[e] == '\n' || t[e] == '\t' || t[e] == '\r'); e++)
			;
		t = t[e:];
	}
	return n > 0;
}

# linearRGB: stops between the stops, at what the colours are there
linearstops(s: array of ref GradStop): array of ref GradStop
{
	if(len s < 2)
		return s;
	N: con 256;
	a := array[(len s - 1)*N + 1] of ref GradStop;
	for(i := 0; i + 1 < len s; i++) {
		(p, q) := (s[i], s[i+1]);
		c0 := array[] of {tolinear(p.color.r), tolinear(p.color.g), tolinear(p.color.b)};
		c1 := array[] of {tolinear(q.color.r), tolinear(q.color.g), tolinear(q.color.b)};
		for(k := 0; k < N; k++) {
			f := real k / real N;
			g := ref *p;
			g.offset = p.offset + (q.offset - p.offset)*f;
			g.opacity = p.opacity + (q.opacity - p.opacity)*f;
			g.color = ref Color(fromlinear(c0[0] + (c1[0] - c0[0])*f), fromlinear(c0[1] + (c1[1] - c0[1])*f),
				fromlinear(c0[2] + (c1[2] - c0[2])*f), p.color.a);
			a[i*N + k] = g;
		}
	}
	a[len a - 1] = s[len s - 1];
	return a;
}

tolinear(v: int): real
{
	x := real v / 255.0;
	if(x <= 0.04045)
		return x / 12.92;
	return math->pow((x + 0.055) / 1.055, 2.4);
}

fromlinear(x: real): int
{
	if(x <= 0.0031308)
		return channel(x * 12.92 * 255.0);
	return channel((1.055 * math->pow(x, 1.0/2.4) - 0.055) * 255.0);
}

# The gradient id names, with what it takes from those it refers to
# (xlink:href) filled in: their stops when it has none, and each
# attribute it does not give (SVG 2 §14.2.2).
gradient(canvas: ref Canvas, id: string): ref Gradient
{
	g := findgrad(canvas, id);
	if(g == nil)
		return nil;
	r := ref *g;
	for(n := 0; r.href != nil && n < 8; n++) {
		h := findgrad(canvas, r.href);
		if(h == nil)
			break;
		if(r.stops == nil)
			r.stops = h.stops;
		for(k := 0; k < 9; k++) {
			b := 1 << k;
			if(r.set & b || !(h.set & b))
				continue;
			r.set |= b;
			r.pct = r.pct & ~b | h.pct & b;
			case k {
			0 => r.x1 = h.x1;
			1 => r.y1 = h.y1;
			2 => r.x2 = h.x2;
			3 => r.y2 = h.y2;
			4 => r.cx = h.cx;
			5 => r.cy = h.cy;
			6 => r.r = h.r;
			7 => r.fx = h.fx;
			8 => r.fy = h.fy;
			}
		}
		if(!(r.set & Gunits) && h.set & Gunits) {
			r.user = h.user;
			r.set |= Gunits;
		}
		if(!(r.set & Gtransform) && h.set & Gtransform) {
			r.transform = h.transform;
			r.set |= Gtransform;
		}
		if(!(r.set & Gspread) && h.set & Gspread) {
			r.spread = h.spread;
			r.set |= Gspread;
		}
		r.href = h.href;
	}
	if(r.stops == nil || r.transform != nil && singular(r.transform))
		return nil;	# no stops: nothing is painted (none)
	if(!(r.set & Gfx))
		r.fx = r.cx;
	if(!(r.set & Gfy))
		r.fy = r.cy;
	return r;
}

findgrad(canvas: ref Canvas, id: string): ref Gradient
{
	for(l := canvas.defs; l != nil; l = tl l)
		if((hd l).id == id)
			return hd l;
	return nil;
}

# A path's bounding box in user space (x0, y0, x1, y1), and where it, or
# its stroke of width sw, lands on the canvas; 0 when it does not.
bounds(canvas: ref Canvas, path: list of ref Segment, xform: ref Matrix, sw: real): (array of real, Rect, int)
{
	r := canvas.img.r;
	# the shape's bounding box in user space, control points and all
	bx0 := 1e30;
	by0 := 1e30;
	bx1 := -1e30;
	by1 := -1e30;
	for(l := path; l != nil; l = tl l) {
		sg := hd l;
		n := 0;
		case sg.stype {
		SEG_MOVETO or SEG_LINETO => n = 1;
		SEG_QUADTO => n = 2;
		SEG_CUBICTO or SEG_PART => n = 3;
		}
		pts := array[] of {(sg.x1, sg.y1), (sg.x2, sg.y2), (sg.x3, sg.y3)};
		for(k := 0; k < n; k++) {
			(x, y) := pts[k];
			if(x < bx0) bx0 = x;
			if(x > bx1) bx1 = x;
			if(y < by0) by0 = y;
			if(y > by1) by1 = y;
		}
	}
	if(bx1 < bx0)
		return (nil, r, 0);
	# where it lands on the canvas
	dx0 := 1e30;
	dy0 := 1e30;
	dx1 := -1e30;
	dy1 := -1e30;
	corners := array[] of {(bx0, by0), (bx1, by0), (bx0, by1), (bx1, by1)};
	for(k := 0; k < 4; k++) {
		(cx, cy) := corners[k];
		(x, y) := transform_point(xform, cx, cy);
		if(x < dx0) dx0 = x;
		if(x > dx1) dx1 = x;
		if(y < dy0) dy0 = y;
		if(y > dy1) dy1 = y;
	}
	pad := 1.0 + sw;	# a stroke reaches beyond the outline, its miters further
	ok: int;
	(r, ok) = Rect((int floor(dx0 - pad), int floor(dy0 - pad)), (int floor(dx1 + pad) + 1, int floor(dy1 + pad) + 1)).clip(canvas.img.r);
	if(!ok || r.dx() <= 0 || r.dy() <= 0)
		return (nil, r, 0);
	return (array[] of {bx0, by0, bx1, by1}, r, 1);
}

# ==================== Patterns (SVG 2 §14.3) ====================

Pattern: adt {
	attrs:	list of Attributes;	# its own, then those of the patterns it refers to
	content:	ref Idref;	# the first of them that holds anything

	get:	fn(p: self ref Pattern, name: string): string;
};

pattern(canvas: ref Canvas, id: string): ref Pattern
{
	if(curparser == nil || refdepth >= MAXREFDEPTH)
		return nil;
	l: list of Attributes;
	content: ref Idref;
	here := curparser.mark();
	for(n := 0; id != nil && n < 8; n++) {
		rf := findid(canvas, id);
		if(rf == nil || rf.name != "pattern")
			break;
		l = rf.attrs :: l;
		if(content == nil) {
			curparser.goto(rf.mark);
			curparser.down();
			while((item := curparser.next()) != nil && content == nil)
				if(tagof item == tagof Item.Tag)
					content = rf;
			curparser.up();
		}
		h := rf.attrs.get("href");
		if(h == nil)
			h = rf.attrs.get("xlink:href");
		id = nil;
		h = trim(h);
		if(h != nil && len h > 1 && h[0] == '#')
			id = h[1:];
	}
	curparser.goto(here);
	if(l == nil || content == nil)
		return nil;
	p := ref Pattern(nil, content);
	for(; l != nil; l = tl l)
		p.attrs = hd l :: p.attrs;
	if((t := p.get("patternTransform")) != nil && singular(parse_transform(t)))
		return nil;
	if(len (vb := split_whitespace_comma(p.get("viewBox"))) >= 4 && (real vb[2] == 0.0 || real vb[3] == 0.0))
		return nil;
	return p;
}

Pattern.get(p: self ref Pattern, name: string): string
{
	for(l := p.attrs; l != nil; l = tl l)
		if((v := (hd l).get(name)) != nil && (name != "patternTransform" || istransform(v)))
			return v;
	return nil;
}

# a fraction of the box, or for userSpaceOnUse a length
patlen(v: string, user: int, view: real): real
{
	if(v == nil)
		return 0.0;
	v = trim(v);
	if(len v > 0 && v[len v - 1] == '%') {
		x := real v[0:len v - 1] / 100.0;
		if(user)
			x *= view;
		return x;
	}
	if(user)
		return parse_length(v, 0.0);
	return real v;
}

# The path filled, or stroked sw wide, with the pattern: one tile drawn
# at the size it has on the canvas, and each of the canvas's pixels in
# the shape taken from where in the tile it falls.
patfill(canvas: ref Canvas, path: list of ref Segment, xform: ref Matrix, p: ref Pattern, opacity: real, style: ref Style, stroke: int, sw: real)
{
	if(path == nil || opacity <= 0.0)
		return;
	(b, r, ok) := bounds(canvas, path, xform, sw);
	if(!ok)
		return;
	base := xform;
	fc := style.fctx;
	if(stroke)
		fc = style.sctx;
	if(fc != nil && fc.box != nil)
		(b, base) = (fc.box, fc.xform);
	(bw, bh) := (b[2] - b[0], b[3] - b[1]);
	user := (u := p.get("patternUnits")) != nil && trim(u) == "userSpaceOnUse";
	x := patlen(p.get("x"), user, vbw);
	y := patlen(p.get("y"), user, vbh);
	w := patlen(p.get("width"), user, vbw);
	h := patlen(p.get("height"), user, vbh);
	if(!user)
		(x, y, w, h) = (b[0] + x*bw, b[1] + y*bh, w*bw, h*bh);
	if(w <= 0.0 || h <= 0.0)
		return;		# a tile of no area: nothing is drawn
	m := base;
	if((t := p.get("patternTransform")) != nil)
		m = matrix_multiply(m, parse_transform(t));
	det := m.a*m.e - m.b*m.d;
	if(det > -1e-12 && det < 1e-12)
		return;
	tw := int (w * sqrt(m.a*m.a + m.d*m.d));
	th := int (h * sqrt(m.b*m.b + m.e*m.e));
	if(tw < 1) tw = 1;
	if(th < 1) th = 1;
	if(tw > 4096) tw = 4096;
	if(th > 4096) th = 4096;
	tr := Rect((0, 0), (tw, th));
	tile := display.newimage(tr, Draw->RGBA32, 0, Draw->Transparent);
	if(tile == nil)
		return;
	(kx, ky) := (real tw / w, real th / h);
	tm := ref Matrix(kx, 0.0, 0.0, 0.0, ky, 0.0);	# (from the tile's corner, as browsers have it)
	if((vb := p.get("viewBox")) != nil && len (parts := split_whitespace_comma(vb)) >= 4 && real parts[2] > 0.0 && real parts[3] > 0.0) {
		(vw, vh) := (real parts[2], real parts[3]);
		(sx, sy) := (real tw / vw, real th / vh);
		if((par := p.get("preserveAspectRatio")) == nil || trim(par) != "none") {
			if(sy < sx)
				sx = sy;
			else
				sy = sx;
		}
		tm = ref Matrix(sx, 0.0, (real tw - vw*sx)/2.0 - real parts[0]*sx, 0.0, sy, (real th - vh*sy)/2.0 - real parts[1]*sy);
	} else if((cu := p.get("patternContentUnits")) != nil && trim(cu) == "objectBoundingBox")
		tm = matrix_multiply(tm, ref Matrix(bw, 0.0, 0.0, 0.0, bh, 0.0));
	saved := canvas.img;
	(oclip, onoclip) := (clipping, noclipnext);
	here := curparser.mark();
	canvas.img = tile;
	(clipping, noclipnext) = (0, 0);
	refdepth++;
	{
		curparser.goto(p.content.mark);
		curparser.down();
		render_children(curparser, canvas, tm, parse_style(p.content.attrs, outer(p.content)));
		curparser.up();
	} exception {
	"*" =>
		;
	}
	refdepth--;
	(clipping, noclipnext) = (oclip, onoclip);
	canvas.img = saved;
	curparser.goto(here);
	td := array[tw*th*4] of byte;
	if(tile.readpixels(tr, td) < 0)
		return;
	inv := ref Matrix(m.e/det, -m.b/det, (m.b*m.f - m.c*m.e)/det, -m.d/det, m.a/det, (m.c*m.d - m.a*m.f)/det);
	(dw, dh) := (r.dx(), r.dy());
	buf := array[dw*dh*4] of byte;
	o := 0;
	for(py := 0; py < dh; py++) {
		Y := real (r.min.y + py) + 0.5;
		for(px := 0; px < dw; px++) {
			X := real (r.min.x + px) + 0.5;
			gx := (inv.a*X + inv.b*Y + inv.c - x) / w;
			gy := (inv.d*X + inv.e*Y + inv.f - y) / h;
			ix := int floor((gx - floor(gx)) * real tw + 1e-6);
			iy := int floor((gy - floor(gy)) * real th + 1e-6);
			if(ix >= tw)
				ix = 0;
			if(iy >= th)
				iy = 0;
			q := (iy*tw + ix)*4;
			buf[o:] = td[q:q+4];
			o += 4;
		}
	}
	gimg := display.newimage(r, Draw->RGBA32, 0, Draw->Transparent);
	mask := display.newimage(r, Draw->GREY8, 0, Draw->Black);
	if(gimg == nil || mask == nil)
		return;
	gimg.writepixels(r, buf);
	if(opacity > 1.0)
		opacity = 1.0;
	g := int (opacity * 255.0);
	src := display.newimage(Rect((0, 0), (1, 1)), Draw->GREY8, 1, g << 24 | g << 16 | g << 8 | 16rFF);
	if(stroke)
		strokeon(mask, path, xform, sw, style, src);
	else
		mask.fillpath(topath(path, xform), style.fill_rule, src, (0, 0));
	canvas.img.gendraw(r, gimg, r.min, mask, r.min);
}

# The path filled (or stroked sw wide) with the gradient: its shape as
# a mask, the gradient drawn through it, pixel by pixel within the
# shape's bounds.
gradfill(canvas: ref Canvas, path: list of ref Segment, xform: ref Matrix, g: ref Gradient, opacity: real, style: ref Style, stroke: int, sw: real)
{
	if(path == nil || opacity <= 0.0)
		return;
	(b, r, ok) := bounds(canvas, path, xform, sw);
	if(!ok)
		return;
	x := style.fctx;
	if(stroke)
		x = style.sctx;
	base := xform;
	if(x != nil && x.box != nil)
		(b, base) = (x.box, x.xform);
	(bx0, by0, bx1, by1) := (b[0], b[1], b[2], b[3]);
	# device pixel -> gradient space: the inverse of
	# xform · (the bounding box, for objectBoundingBox) · gradientTransform
	m := base;
	if(!g.user) {
		bw := bx1 - bx0;
		bh := by1 - by0;
		if(bw <= 0.0 || bh <= 0.0)
			return;	# a box of no area: the gradient is not drawn (§14.2.2)
		m = matrix_multiply(m, ref Matrix(bw, 0.0, bx0, 0.0, bh, by0));
	}
	if(g.transform != nil)
		m = matrix_multiply(m, g.transform);
	det := m.a*m.e - m.b*m.d;
	if(det > -1e-12 && det < 1e-12)
		return;
	inv := ref Matrix(m.e/det, -m.b/det, (m.b*m.f - m.c*m.e)/det, -m.d/det, m.a/det, (m.c*m.d - m.a*m.f)/det);
	# coordinates: user-space percentages are of the viewport
	(x1, y1, x2, y2) := (gcoord(g, 0, g.x1), gcoord(g, 1, g.y1), gcoord(g, 2, g.x2), gcoord(g, 3, g.y2));
	(cx, cy, rr, fx, fy) := (gcoord(g, 4, g.cx), gcoord(g, 5, g.cy), gcoord(g, 6, g.r), gcoord(g, 7, g.fx), gcoord(g, 8, g.fy));
	stops := gradstops(g.stops);
	if(g.linearrgb)
		stops = linearstops(stops);
	w := r.dx();
	h := r.dy();
	buf := array[w*h*4] of byte;
	lx := x2 - x1;
	ly := y2 - y1;
	ll := lx*lx + ly*ly;
	ex := cx - fx;
	ey := cy - fy;
	qa := ex*ex + ey*ey - rr*rr;
	for(py := 0; py < h; py++) {
		Y := real (r.min.y + py) + 0.5;
		for(px := 0; px < w; px++) {
			X := real (r.min.x + px) + 0.5;
			gx := inv.a*X + inv.b*Y + inv.c;
			gy := inv.d*X + inv.e*Y + inv.f;
			t := 0.0;
			if(g.kind != 0) {
				none := 0;
				if(g.kind == Gconic) {
					t = (math->atan2(gy - cy, gx - cx) - g.fr) / (2.0 * Math->Pi);
					t -= floor(t);
				} else
					(none, t) = cone(gx - fx, gy - fy, ex, ey, g.fr, rr - g.fr);
				if(none && onto == nil && g.kind == Gcone)
					(none, t) = (0, 1.0);
				if(none) {
					o := (py*w + px)*4;
					buf[o] = buf[o+1] = buf[o+2] = buf[o+3] = byte 0;
					continue;
				}
			} else if(g.linear) {
				if(ll > 0.0)
					t = ((gx - x1)*lx + (gy - y1)*ly) / ll;
			} else if(rr > 0.0) {
				# on the circle about f + t(c - f) of radius t·r
				ddx := gx - fx;
				ddy := gy - fy;
				if(ex*ex + ey*ey < 1e-12)
					t = sqrt(ddx*ddx + ddy*ddy) / rr;
				else {
					qb := -2.0*(ddx*ex + ddy*ey);
					qc := ddx*ddx + ddy*ddy;
					if(qa > -1e-12 && qa < 1e-12)
						t = 1e9;
					else {
						disc := qb*qb - 4.0*qa*qc;
						if(disc < 0.0)
							disc = 0.0;
						t = (-qb - sqrt(disc)) / (2.0*qa);
						t2 := (-qb + sqrt(disc)) / (2.0*qa);
						if(t2 > t)
							t = t2;
					}
				}
			} else
				t = 1.0;
			case g.spread {
			Srepeat =>
				t -= floor(t);
			Sreflect =>
				t = t - 2.0*floor(t/2.0);
				if(t > 1.0)
					t = 2.0 - t;
			* =>
				if(t < 0.0) t = 0.0;
				if(t > 1.0) t = 1.0;
			}
			(cr, cg, cb, ca) := stopcolor(stops, t + 1e-9);	# (a colour half way between two goes one way, however the point was reached)
			a := int (ca * opacity * 255.0);	# (int rounds)
			if(a > 255) a = 255;
			if(a < 0) a = 0;
			o := (py*w + px)*4;
			buf[o] = byte a;
			buf[o+1] = byte ((cb * a + 127) / 255);
			buf[o+2] = byte ((cg * a + 127) / 255);
			buf[o+3] = byte ((cr * a + 127) / 255);
		}
	}
	gimg := display.newimage(r, Draw->RGBA32, 0, Draw->Transparent);
	mask := display.newimage(r, Draw->GREY8, 0, Draw->Black);
	if(gimg == nil || mask == nil)
		return;
	gimg.writepixels(r, buf);
	if(stroke)
		strokeon(mask, path, xform, sw, style, display.white);
	else
		mask.fillpath(topath(path, xform), style.fill_rule, display.white, (0, 0));
	canvas.img.gendraw(r, gimg, r.min, mask, r.min);
}

# where x, y is between the circle of radius r0 about 0, 0 and the one of
# r0 + dr about ex, ey: the greatest t whose circle is on it and has a
# radius (HTML §4.12.5.1.11); 1 where none does
cone(x, y, ex, ey, r0, dr: real): (int, real)
{
	a := ex*ex + ey*ey - dr*dr;
	b := x*ex + y*ey + r0*dr;
	c := x*x + y*y - r0*r0;
	if(a > -1e-9 && a < 1e-9) {
		if(b > -1e-12 && b < 1e-12)
			return (1, 0.0);
		t := c / (2.0 * b);
		return (r0 + t*dr < 0.0, t);
	}
	d := b*b - a*c;
	if(d < 0.0)
		return (1, 0.0);
	d = sqrt(d);
	(t1, t2) := ((b + d) / a, (b - d) / a);
	if(t2 > t1)
		(t1, t2) = (t2, t1);
	if(r0 + t1*dr >= 0.0)
		return (0, t1);
	return (r0 + t2*dr < 0.0, t2);
}

# a coordinate as given: a fraction of the box, or for userSpaceOnUse
# a length, a percentage being of the viewport's width, height or (r)
# its normalised diagonal
gcoord(g: ref Gradient, k: int, v: real): real
{
	if(!g.user || !(g.pct & (1 << k)))
		return v;
	case k {
	0 or 2 or 4 or 7 =>
		return v * vbw;
	1 or 3 or 5 or 8 =>
		return v * vbh;
	}
	return v * sqrt((vbw*vbw + vbh*vbh) / 2.0);
}

# the stops in order, each offset no less than the one before (§14.2.4)
gradstops(l: list of ref GradStop): array of ref GradStop
{
	a := array[len l] of ref GradStop;
	prev := 0.0;
	for(i := 0; l != nil; l = tl l) {
		s := ref *hd l;
		if(s.offset < 0.0) s.offset = 0.0;
		if(s.offset > 1.0) s.offset = 1.0;
		if(s.offset < prev) s.offset = prev;
		prev = s.offset;
		a[i++] = s;
	}
	return a;
}

# the colour at t: (r, g, b) 0-255 and alpha 0-1
stopcolor(s: array of ref GradStop, t: real): (int, int, int, real)
{
	if(len s == 0)
		return (0, 0, 0, 0.0);
	if(t <= s[0].offset)
		return stopc(s[0]);
	for(i := 1; i < len s; i++)
		if(t <= s[i].offset) {
			span := s[i].offset - s[i-1].offset;
			if(span <= 0.0)
				return stopc(s[i]);
			f := (t - s[i-1].offset) / span;
			(r0, g0, b0, a0) := stopc(s[i-1]);
			(r1, g1, b1, a1) := stopc(s[i]);
			return (int (real r0 + real (r1 - r0)*f), int (real g0 + real (g1 - g0)*f),
				int (real b0 + real (b1 - b0)*f), a0 + (a1 - a0)*f);	# (int rounds)
		}
	return stopc(s[len s - 1]);
}

stopc(s: ref GradStop): (int, int, int, real)
{
	c := s.color;
	if(c == nil)
		return (0, 0, 0, s.opacity);
	return (c.r, c.g, c.b, real c.a / 255.0 * s.opacity);
}

# ==================== Transform Functions ====================

transform_point(m: ref Matrix, x, y: real): (real, real)
{
	return (m.a * x + m.b * y + m.c, m.d * x + m.e * y + m.f);
}

matrix_multiply(a, b: ref Matrix): ref Matrix
{
	return ref Matrix(
		a.a*b.a + a.b*b.d,
		a.a*b.b + a.b*b.e,
		a.a*b.c + a.b*b.f + a.c,
		a.d*b.a + a.e*b.d,
		a.d*b.b + a.e*b.e,
		a.d*b.c + a.e*b.f + a.f
	);
}

parse_transform(s: string): ref Matrix
{
	m := ref Matrix(1.0, 0.0, 0.0, 0.0, 1.0, 0.0);
	i := 0;
	n := len s;

	while(i < n) {
		while(i < n && (s[i] == ' ' || s[i] == ','))
			i++;
		if(i >= n)
			break;

		# Find transform function name
		start := i;
		while(i < n && s[i] != '(')
			i++;
		if(i >= n) break;
		fname := s[start:i];
		# Trim whitespace from fname
		while(len fname > 0 && fname[len fname - 1] == ' ')
			fname = fname[0:len fname - 1];
		i++;	# skip '('

		# Parse arguments
		args: list of real;
		while(i < n && s[i] != ')') {
			(v, ni) := parse_path_number(s, i, n);
			if(ni == i) { i++; continue; }
			i = ni;
			args = v :: args;
		}
		if(i < n) i++;	# skip ')'

		# Reverse args
		rargs: list of real;
		for(a := args; a != nil; a = tl a)
			rargs = hd a :: rargs;
		argv := list_to_array(rargs);

		case fname {
		"translate" =>
			tx := 0.0;
			ty := 0.0;
			if(len argv >= 1) tx = argv[0];
			if(len argv >= 2) ty = argv[1];
			t := ref Matrix(1.0, 0.0, tx, 0.0, 1.0, ty);
			m = matrix_multiply(m, t);
		"scale" =>
			sx := 1.0;
			sy := 1.0;
			if(len argv >= 1) { sx = argv[0]; sy = sx; }
			if(len argv >= 2) sy = argv[1];
			t := ref Matrix(sx, 0.0, 0.0, 0.0, sy, 0.0);
			m = matrix_multiply(m, t);
		"rotate" =>
			if(len argv >= 1) {
				angle := argv[0] * 3.14159265358979 / 180.0;
				ca := cos(angle);
				sa := sin(angle);
				if(len argv >= 3) {
					# rotate(angle, cx, cy)
					rcx := argv[1];
					rcy := argv[2];
					t1 := ref Matrix(1.0, 0.0, rcx, 0.0, 1.0, rcy);
					tr := ref Matrix(ca, -sa, 0.0, sa, ca, 0.0);
					t2 := ref Matrix(1.0, 0.0, -rcx, 0.0, 1.0, -rcy);
					m = matrix_multiply(m, matrix_multiply(t1, matrix_multiply(tr, t2)));
				} else {
					t := ref Matrix(ca, -sa, 0.0, sa, ca, 0.0);
					m = matrix_multiply(m, t);
				}
			}
		"matrix" =>
			if(len argv >= 6) {
				t := ref Matrix(argv[0], argv[2], argv[4], argv[1], argv[3], argv[5]);
				m = matrix_multiply(m, t);
			}
		"skewX" =>
			if(len argv >= 1) {
				angle := argv[0] * 3.14159265358979 / 180.0;
				t := ref Matrix(1.0, tan(angle), 0.0, 0.0, 1.0, 0.0);
				m = matrix_multiply(m, t);
			}
		"skewY" =>
			if(len argv >= 1) {
				angle := argv[0] * 3.14159265358979 / 180.0;
				t := ref Matrix(1.0, 0.0, 0.0, tan(angle), 1.0, 0.0);
				m = matrix_multiply(m, t);
			}
		}
	}

	return m;
}

# ==================== Style Parsing ====================

default_style(): ref Style
{
	return ref Style(
		ref Color(0, 0, 0, 255),	# fill: black
		nil,				# stroke: none
		1.0,				# stroke_width
		1.0,				# opacity
		1.0,				# fill_opacity
		1.0,				# stroke_opacity
		12.0,				# font_size
		~0,				# fill_rule: nonzero
		Draw->Capbutt,			# stroke-linecap: butt
		Draw->Joinmiter,		# stroke-linejoin: miter
		ref Color(0, 0, 0, 255),	# color: black
		nil, nil,			# no paint servers
		Fsans, 0, 0,			# text: sans, normal, start
		0, 0.0,
		nil, 0.0, nil, "fsm",
		nil, nil, 4.0
	);
}

parse_style(attrs: Attributes, parent: ref Style): ref Style
{
	s := ref Style(
		parent.fill,
		parent.stroke,
		parent.stroke_width,
		parent.opacity,
		parent.fill_opacity,
		parent.stroke_opacity,
		parent.font_size,
		parent.fill_rule,
		parent.cap,
		parent.join,
		parent.color,
		parent.fillurl,
		parent.strokeurl,
		parent.family,
		parent.bold,
		parent.anchor,
		parent.hidden,
		0.0,
		parent.dash, parent.dashoff, parent.markers, parent.order,
		parent.fctx, parent.sctx, parent.miter
	);

	# the color property first: currentColor in a fill or stroke below,
	# on this element or in its style, is this element's
	if((col := attrs.get("color")) != nil && lower(trim(col)) != "currentcolor")
		s.color = parse_color(col);
	style_str := attrs.get("style");
	if(style_str != nil)
		css_color(s, style_str);
	vis := attrs.get("visibility");
	if(style_str != nil && (cvis := extract_style_prop(style_str, "visibility")) != nil)
		vis = cvis;
	case lower(trim(vis)) {
	"visible" =>
		s.hidden = 0;
	"hidden" or "collapse" =>
		s.hidden = 1;
	}

	# presentation attributes, then the style attribute, which wins
	# over them (SVG 2 §6.4)
	fill := attrs.get("fill");
	if(fill != nil && lower(trim(fill)) != "inherit")
		setpaint(s, 0, fill);

	stroke := attrs.get("stroke");
	if(stroke != nil && lower(trim(stroke)) != "inherit")
		setpaint(s, 1, stroke);

	sw := attrs.get("stroke-width");
	if(sw != nil)
		s.stroke_width = pd(sw, 1.0);

	# opacity is the element's, attribute or style, times its groups'
	op := attrs.get("opacity");
	if(style_str != nil && (cop := extract_style_prop(style_str, "opacity")) != nil)
		op = cop;
	if(op != nil)
		s.opacity *= real op;

	fop := attrs.get("fill-opacity");
	if(fop != nil)
		s.fill_opacity = real fop;

	sop := attrs.get("stroke-opacity");
	if(sop != nil)
		s.stroke_opacity = real sop;

	ve := attrs.get("vector-effect");
	if(style_str != nil && (cve := extract_style_prop(style_str, "vector-effect")) != nil)
		ve = cve;
	(nil, vl) := sys->tokenize(ve, " \t\r\n");
	if(vl != nil && hd vl == "non-scaling-stroke") {
		s.nonscale = 1.0;
		if(tl vl != nil)
			s.nonscale = real hd tl vl;	# (page.b's: the display's pixels to a CSS one)
	}

	fs := attrs.get("font-size");
	if(fs != nil)
		s.font_size = parse_length(fs, s.font_size);
	for(k := 0; k < len strokeprops; k++)
		if(strokeprops[k] != "marker" && (v := attrs.get(strokeprops[k])) != nil)	# (a shorthand is no attribute)
			setstrokeprop(s, strokeprops[k], v);

	# then the style attribute (and the style sheet's rules, before it),
	# which wins over them (SVG 2 §6.4)
	if(style_str != nil)
		apply_css_style(s, style_str);
	for(tk := 0; tk < len textprops; tk++) {
		if((tv := attrs.get(textprops[tk])) != nil)
			settextprop(s, textprops[tk], tv);
		if(style_str != nil && (sv := extract_style_prop(style_str, textprops[tk])) != nil)
			settextprop(s, textprops[tk], sv);
	}

	# the colours stay as given, shared with the parent's and siblings'
	# styles: opacity is applied when painting (paint)

	return s;
}

strokeprops := array[] of {"fill-rule", "stroke-linecap", "stroke-linejoin", "stroke-miterlimit", "stroke-dasharray", "stroke-dashoffset", "paint-order",
	"marker", "marker-start", "marker-mid", "marker-end"};
textprops := array[] of {"font-family", "font-weight", "text-anchor"};

settextprop(s: ref Style, name, value: string)
{
	value = lower(trim(value));
	case name {
	"font-family" =>
		s.family = Fsans;
		# the first generic family named, or a face's name that says
		if(contains(value, "mono") || contains(value, "courier") || contains(value, "consol"))
			s.family = Fmono;
		else if(contains(value, "sans") || contains(value, "arial") || contains(value, "helvetica") || contains(value, "verdana"))
			s.family = Fsans;
		else if(contains(value, "serif") || contains(value, "times") || contains(value, "georgia"))
			s.family = Fserif;
	"font-weight" =>
		s.bold = value == "bold" || value == "bolder" || len value > 0 && value[0] >= '6' && value[0] <= '9';
	"text-anchor" =>
		case value {
		"middle" =>	s.anchor = 1;
		"end" =>	s.anchor = 2;
		* =>	s.anchor = 0;
		}
	}
}

contains(s, t: string): int
{
	for(i := 0; i + len t <= len s; i++)
		if(s[i:i+len t] == t)
			return 1;
	return 0;
}

setstrokeprop(s: ref Style, name, value: string)
{
	case name {
	"fill-rule" =>
		case value {
		"evenodd" =>	s.fill_rule = 1;
		"nonzero" =>	s.fill_rule = ~0;
		}
	"stroke-linecap" =>
		case value {
		"butt" =>	s.cap = Draw->Capbutt;
		"round" =>	s.cap = Draw->Capround;
		"square" =>	s.cap = Draw->Capsquare;
		}
	"stroke-linejoin" =>
		case value {
		"miter" =>	s.join = Draw->Joinmiter;
		"round" =>	s.join = Draw->Joinround;
		"bevel" =>	s.join = Draw->Joinbevel;
		}
	"stroke-miterlimit" =>
		if((m := pd(value, 0.0)) >= 1.0)
			s.miter = m;
	"stroke-dasharray" =>
		s.dash = dashes(value);
	"stroke-dashoffset" =>
		s.dashoff = pd(value, 0.0);
	"paint-order" =>
		o := "";
		(nil, l) := sys->tokenize(value, " \t\r\n");
		for(; l != nil; l = tl l)
			case hd l {
			"fill" =>	o += "f";
			"stroke" =>	o += "s";
			"markers" =>	o += "m";
			}
		for(i := 0; i < 3; i++)
			if(!contains(o, "fsm"[i:i+1]))
				o += "fsm"[i:i+1];
		s.order = o;
	"marker" or "marker-start" or "marker-mid" or "marker-end" =>
		u := urlref(value);
		if(u == nil && lower(trim(value)) != "none")
			return;
		m := array[3] of string;
		if(s.markers != nil)
			m[0:] = s.markers;
		case name {
		"marker" =>	m[0] = m[1] = m[2] = u;
		"marker-start" =>	m[0] = u;
		"marker-mid" =>	m[1] = u;
		"marker-end" =>	m[2] = u;
		}
		s.markers = m;
	}
}

# stroke-dasharray: lengths, twice over if there is an odd number of
# them; nil for a solid line, as none, a negative one or all zeros are
dashes(v: string): array of real
{
	l: list of real;
	n := 0;
	sum := 0.0;
	for(i := 0; i < len v; ) {
		if(v[i] == ' ' || v[i] == ',' || v[i] == '\t' || v[i] == '\n' || v[i] == '\r') {
			i++;
			continue;
		}
		deep := 0;
		for(j := i; j < len v && (deep > 0 || v[j] != ' ' && v[j] != ',' && v[j] != '\t' && v[j] != '\n' && v[j] != '\r'); j++)
			if(v[j] == '(')
				deep++;
			else if(v[j] == ')')
				deep--;
		w := v[i:j];
		if(w[0] != 'c' && (w[0] < '0' || w[0] > '9') && w[0] != '.' && w[0] != '+' && w[0] != '-')
			return nil;
		x := pd(w, 0.0);
		if(x < 0.0)
			return nil;
		l = x :: l;
		sum += x;
		n++;
		i = j;
	}
	if(n == 0 || sum <= 0.0)
		return nil;
	a := array[n] of real;
	for(i = n - 1; i >= 0; i--) {
		a[i] = hd l;
		l = tl l;
	}
	if(n & 1) {
		b := array[2*n] of real;
		b[0:] = a;
		b[n:] = a;
		a = b;
	}
	return a;
}

apply_css_style(s: ref Style, css: string)
{
	# Parse semicolon-separated CSS properties
	parts := split_semicolons(css);
	for(p := parts; p != nil; p = tl p) {
		prop := hd p;
		(name, value) := split_colon(prop);
		name = trim(name);
		value = trim(value);
		if(name == nil || value == nil)
			continue;

		case name {
		"fill" =>
			setpaint(s, 0, value);
		"stroke" =>
			setpaint(s, 1, value);
		"stroke-width" =>
			s.stroke_width = pd(value, 1.0);
		"opacity" =>
			;	# (parse_style's: the attribute's or this, not both)
		"fill-opacity" =>
			s.fill_opacity = real value;
		"stroke-opacity" =>
			s.stroke_opacity = real value;
		"font-size" =>
			s.font_size = parse_length(value, s.font_size);
		* =>
			setstrokeprop(s, name, value);
		}
	}
}

# A fill or stroke: none, a colour, or url(#id) [fallback], a paint
# server (a gradient) that is drawn with when it is found; when it is
# not, the fallback colour, or nothing (SVG 2 §13.2).
setpaint(s: ref Style, stroke: int, v: string)
{
	v = trim(v);
	u: string;
	c: ref Color;
	x: ref Context;
	if((lower(v) == "context-fill" || lower(v) == "context-stroke") && context != nil) {
		o := context.style;
		if(lower(v) == "context-fill")
			(c, u, x) = (o.fill, o.fillurl, o.fctx);
		else
			(c, u, x) = (o.stroke, o.strokeurl, o.sctx);
		if(x == nil)
			x = context;
	} else if(lower(v) == "none" || lower(v) == "context-fill" || lower(v) == "context-stroke")
		c = nil;
	else if(len v > 4 && lower(v[0:4]) == "url(") {
		e := 4;
		while(e < len v && v[e] != ')')
			e++;
		u = trim(v[4:e]);
		if(len u >= 2 && (u[0] == '"' || u[0] == '\''))
			u = trim(u[1:len u - 1]);
		if(len u > 0 && u[0] == '#')
			u = u[1:];
		else
			u = nil;	# another document's: not here
		c = ref Color(0, 0, 0, 0);
		if(e + 1 < len v && (rest := trim(v[e+1:])) != nil && lower(rest) != "none")
			c = paintof(s, rest);
	} else
		c = paintof(s, v);
	if(stroke) {
		s.stroke = c;
		s.strokeurl = u;
		s.sctx = x;
	} else {
		s.fill = c;
		s.fillurl = u;
		s.fctx = x;
	}
}

# Parse a CSS color value
# a fill or stroke: currentColor is the color property's value
currentc: ref Color;	# (which passes down as itself: whose color it is, is the element's that uses it)

current(st: ref Style, c: ref Color): ref Color
{
	if(c != nil && c == currentc)
		return st.color;
	return c;
}

paintof(nil: ref Style, v: string): ref Color
{
	if(lower(trim(v)) == "currentcolor") {
		if(currentc == nil)
			currentc = ref Color(0, 0, 0, 255);
		return currentc;
	}
	return parse_color(v);
}

# the color property in a style attribute
css_color(s: ref Style, css: string)
{
	(nil, parts) := sys->tokenize(css, ";");
	for(p := parts; p != nil; p = tl p) {
		(name, value) := split_colon(hd p);
		if(trim(name) == "color" && value != nil && lower(trim(value)) != "currentcolor")
			s.color = parse_color(trim(value));
	}
}

parse_color(s: string): ref Color
{
	if(len s > 11 && s[0:11] == "light-dark(") {
		# (drawn light: layout's darksvg changes the two about for a dark box)
		depth := 0;
		for(li := 11; li < len s && (s[li] != ',' || depth > 0); li++)
			if(s[li] == '(')
				depth++;
			else if(s[li] == ')')
				depth--;
		return parse_color(trim(s[11:li]));
	}
	if(s == nil || len s == 0)
		return ref Color(0, 0, 0, 255);

	s = trim(s);

	# Handle url(#id) for gradients
	if(len s > 4 && s[0:4] == "url(")
		return ref Color(128, 128, 128, 255);	# placeholder for gradients

	# Hex colors
	if(s[0] == '#') {
		if(len s == 4) {
			# #RGB
			r := hexdigit(s[1]) * 17;
			g := hexdigit(s[2]) * 17;
			b := hexdigit(s[3]) * 17;
			return ref Color(r, g, b, 255);
		}
		if(len s == 5)	# #RGBA
			return ref Color(hexdigit(s[1])*17, hexdigit(s[2])*17, hexdigit(s[3])*17, hexdigit(s[4])*17);
		if(len s == 9)	# #RRGGBBAA
			return ref Color(hexdigit(s[1])*16 + hexdigit(s[2]), hexdigit(s[3])*16 + hexdigit(s[4]),
				hexdigit(s[5])*16 + hexdigit(s[6]), hexdigit(s[7])*16 + hexdigit(s[8]));
		if(len s == 7) {
			# #RRGGBB
			r := hexdigit(s[1]) * 16 + hexdigit(s[2]);
			g := hexdigit(s[3]) * 16 + hexdigit(s[4]);
			b := hexdigit(s[5]) * 16 + hexdigit(s[6]);
			return ref Color(r, g, b, 255);
		}
	}

	for(i := 0; i < len s; i++)
		if(s[i] == '(')
		{
			if(lower(s[0:i]) == "color")
				return colorspace(s[i+1:]);
			return colorfunc(s[0:i], s[i+1:]);
		}

	# Named colors (common ones used in Wikipedia SVGs)
	case s {
	"black" =>		return ref Color(0, 0, 0, 255);
	"white" =>		return ref Color(255, 255, 255, 255);
	"red" =>		return ref Color(255, 0, 0, 255);
	"green" =>		return ref Color(0, 128, 0, 255);
	"blue" =>		return ref Color(0, 0, 255, 255);
	"yellow" =>		return ref Color(255, 255, 0, 255);
	"cyan" or "aqua" =>	return ref Color(0, 255, 255, 255);
	"magenta" or "fuchsia" => return ref Color(255, 0, 255, 255);
	"gray" or "grey" =>	return ref Color(128, 128, 128, 255);
	"silver" =>		return ref Color(192, 192, 192, 255);
	"maroon" =>		return ref Color(128, 0, 0, 255);
	"olive" =>		return ref Color(128, 128, 0, 255);
	"lime" =>		return ref Color(0, 255, 0, 255);
	"teal" =>		return ref Color(0, 128, 128, 255);
	"navy" =>		return ref Color(0, 0, 128, 255);
	"purple" =>		return ref Color(128, 0, 128, 255);
	"orange" =>		return ref Color(255, 165, 0, 255);
	"brown" =>		return ref Color(165, 42, 42, 255);
	"pink" =>		return ref Color(255, 192, 203, 255);
	"gold" =>		return ref Color(255, 215, 0, 255);
	"darkgray" or "darkgrey" => return ref Color(169, 169, 169, 255);
	"lightgray" or "lightgrey" => return ref Color(211, 211, 211, 255);
	"darkblue" =>		return ref Color(0, 0, 139, 255);
	"darkgreen" =>		return ref Color(0, 100, 0, 255);
	"darkred" =>		return ref Color(139, 0, 0, 255);
	"aliceblue" =>	return ref Color(240, 248, 255, 255);
	"antiquewhite" =>	return ref Color(250, 235, 215, 255);
	"aquamarine" =>	return ref Color(127, 255, 212, 255);
	"azure" =>	return ref Color(240, 255, 255, 255);
	"beige" =>	return ref Color(245, 245, 220, 255);
	"bisque" =>	return ref Color(255, 228, 196, 255);
	"blanchedalmond" =>	return ref Color(255, 235, 205, 255);
	"blueviolet" =>	return ref Color(138, 43, 226, 255);
	"burlywood" =>	return ref Color(222, 184, 135, 255);
	"cadetblue" =>	return ref Color(95, 158, 160, 255);
	"chartreuse" =>	return ref Color(127, 255, 0, 255);
	"chocolate" =>	return ref Color(210, 105, 30, 255);
	"coral" =>	return ref Color(255, 127, 80, 255);
	"cornflowerblue" =>	return ref Color(100, 149, 237, 255);
	"cornsilk" =>	return ref Color(255, 248, 220, 255);
	"crimson" =>	return ref Color(220, 20, 60, 255);
	"darkcyan" =>	return ref Color(0, 139, 139, 255);
	"darkgoldenrod" =>	return ref Color(184, 134, 11, 255);
	"darkkhaki" =>	return ref Color(189, 183, 107, 255);
	"darkmagenta" =>	return ref Color(139, 0, 139, 255);
	"darkolivegreen" =>	return ref Color(85, 107, 47, 255);
	"darkorange" =>	return ref Color(255, 140, 0, 255);
	"darkorchid" =>	return ref Color(153, 50, 204, 255);
	"darksalmon" =>	return ref Color(233, 150, 122, 255);
	"darkseagreen" =>	return ref Color(143, 188, 143, 255);
	"darkslateblue" =>	return ref Color(72, 61, 139, 255);
	"darkslategray" =>	return ref Color(47, 79, 79, 255);
	"darkslategrey" =>	return ref Color(47, 79, 79, 255);
	"darkturquoise" =>	return ref Color(0, 206, 209, 255);
	"darkviolet" =>	return ref Color(148, 0, 211, 255);
	"deeppink" =>	return ref Color(255, 20, 147, 255);
	"deepskyblue" =>	return ref Color(0, 191, 255, 255);
	"dimgray" =>	return ref Color(105, 105, 105, 255);
	"dimgrey" =>	return ref Color(105, 105, 105, 255);
	"dodgerblue" =>	return ref Color(30, 144, 255, 255);
	"firebrick" =>	return ref Color(178, 34, 34, 255);
	"floralwhite" =>	return ref Color(255, 250, 240, 255);
	"forestgreen" =>	return ref Color(34, 139, 34, 255);
	"gainsboro" =>	return ref Color(220, 220, 220, 255);
	"ghostwhite" =>	return ref Color(248, 248, 255, 255);
	"goldenrod" =>	return ref Color(218, 165, 32, 255);
	"greenyellow" =>	return ref Color(173, 255, 47, 255);
	"honeydew" =>	return ref Color(240, 255, 240, 255);
	"hotpink" =>	return ref Color(255, 105, 180, 255);
	"indianred" =>	return ref Color(205, 92, 92, 255);
	"indigo" =>	return ref Color(75, 0, 130, 255);
	"ivory" =>	return ref Color(255, 255, 240, 255);
	"khaki" =>	return ref Color(240, 230, 140, 255);
	"lavender" =>	return ref Color(230, 230, 250, 255);
	"lavenderblush" =>	return ref Color(255, 240, 245, 255);
	"lawngreen" =>	return ref Color(124, 252, 0, 255);
	"lemonchiffon" =>	return ref Color(255, 250, 205, 255);
	"lightcoral" =>	return ref Color(240, 128, 128, 255);
	"lightcyan" =>	return ref Color(224, 255, 255, 255);
	"lightgoldenrodyellow" =>	return ref Color(250, 250, 210, 255);
	"lightpink" =>	return ref Color(255, 182, 193, 255);
	"lightsalmon" =>	return ref Color(255, 160, 122, 255);
	"lightseagreen" =>	return ref Color(32, 178, 170, 255);
	"lightskyblue" =>	return ref Color(135, 206, 250, 255);
	"lightslategray" =>	return ref Color(119, 136, 153, 255);
	"lightslategrey" =>	return ref Color(119, 136, 153, 255);
	"lightsteelblue" =>	return ref Color(176, 196, 222, 255);
	"lightyellow" =>	return ref Color(255, 255, 224, 255);
	"limegreen" =>	return ref Color(50, 205, 50, 255);
	"linen" =>	return ref Color(250, 240, 230, 255);
	"mediumaquamarine" =>	return ref Color(102, 205, 170, 255);
	"mediumblue" =>	return ref Color(0, 0, 205, 255);
	"mediumorchid" =>	return ref Color(186, 85, 211, 255);
	"mediumpurple" =>	return ref Color(147, 112, 219, 255);
	"mediumseagreen" =>	return ref Color(60, 179, 113, 255);
	"mediumslateblue" =>	return ref Color(123, 104, 238, 255);
	"mediumspringgreen" =>	return ref Color(0, 250, 154, 255);
	"mediumturquoise" =>	return ref Color(72, 209, 204, 255);
	"mediumvioletred" =>	return ref Color(199, 21, 133, 255);
	"midnightblue" =>	return ref Color(25, 25, 112, 255);
	"mintcream" =>	return ref Color(245, 255, 250, 255);
	"mistyrose" =>	return ref Color(255, 228, 225, 255);
	"moccasin" =>	return ref Color(255, 228, 181, 255);
	"navajowhite" =>	return ref Color(255, 222, 173, 255);
	"oldlace" =>	return ref Color(253, 245, 230, 255);
	"olivedrab" =>	return ref Color(107, 142, 35, 255);
	"orangered" =>	return ref Color(255, 69, 0, 255);
	"orchid" =>	return ref Color(218, 112, 214, 255);
	"palegoldenrod" =>	return ref Color(238, 232, 170, 255);
	"palegreen" =>	return ref Color(152, 251, 152, 255);
	"paleturquoise" =>	return ref Color(175, 238, 238, 255);
	"palevioletred" =>	return ref Color(219, 112, 147, 255);
	"papayawhip" =>	return ref Color(255, 239, 213, 255);
	"peachpuff" =>	return ref Color(255, 218, 185, 255);
	"peru" =>	return ref Color(205, 133, 63, 255);
	"plum" =>	return ref Color(221, 160, 221, 255);
	"powderblue" =>	return ref Color(176, 224, 230, 255);
	"rebeccapurple" =>	return ref Color(102, 51, 153, 255);
	"rosybrown" =>	return ref Color(188, 143, 143, 255);
	"royalblue" =>	return ref Color(65, 105, 225, 255);
	"saddlebrown" =>	return ref Color(139, 69, 19, 255);
	"salmon" =>	return ref Color(250, 128, 114, 255);
	"sandybrown" =>	return ref Color(244, 164, 96, 255);
	"seagreen" =>	return ref Color(46, 139, 87, 255);
	"seashell" =>	return ref Color(255, 245, 238, 255);
	"sienna" =>	return ref Color(160, 82, 45, 255);
	"skyblue" =>	return ref Color(135, 206, 235, 255);
	"slateblue" =>	return ref Color(106, 90, 205, 255);
	"slategray" =>	return ref Color(112, 128, 144, 255);
	"slategrey" =>	return ref Color(112, 128, 144, 255);
	"snow" =>	return ref Color(255, 250, 250, 255);
	"springgreen" =>	return ref Color(0, 255, 127, 255);
	"steelblue" =>	return ref Color(70, 130, 180, 255);
	"tan" =>	return ref Color(210, 180, 140, 255);
	"thistle" =>	return ref Color(216, 191, 216, 255);
	"tomato" =>	return ref Color(255, 99, 71, 255);
	"turquoise" =>	return ref Color(64, 224, 208, 255);
	"violet" =>	return ref Color(238, 130, 238, 255);
	"wheat" =>	return ref Color(245, 222, 179, 255);
	"whitesmoke" =>	return ref Color(245, 245, 245, 255);
	"yellowgreen" =>	return ref Color(154, 205, 50, 255);
	"lightblue" =>		return ref Color(173, 216, 230, 255);
	"lightgreen" =>		return ref Color(144, 238, 144, 255);
	"none" or "transparent" => return ref Color(0, 0, 0, 0);
	}

	return ref Color(0, 0, 0, 255);
}

# ==================== Arc Conversion ====================

# Convert SVG arc to cubic bezier segments
arc_to_cubics(x0, y0, rx, ry, angle_deg: real, large_arc, sweep: int, x1, y1: real): list of ref Segment
{
	if(rx <= 0.0 || ry <= 0.0)
		return ref Segment(SEG_LINETO, x1, y1, 0.0, 0.0, 0.0, 0.0) :: nil;

	# Convert to center parameterization (SVG spec F.6.5)
	pi := 3.14159265358979;
	angle := angle_deg * pi / 180.0;
	ca := cos(angle);
	sa := sin(angle);

	dx2 := (x0 - x1) / 2.0;
	dy2 := (y0 - y1) / 2.0;
	x1p := ca * dx2 + sa * dy2;
	y1p := -sa * dx2 + ca * dy2;

	# Correct radii
	x1psq := x1p * x1p;
	y1psq := y1p * y1p;
	rxsq := rx * rx;
	rysq := ry * ry;

	lambda := x1psq / rxsq + y1psq / rysq;
	if(lambda > 1.0) {
		sq := sqrt(lambda);
		rx *= sq;
		ry *= sq;
		rxsq = rx * rx;
		rysq = ry * ry;
	}

	# Center point
	num := rxsq * rysq - rxsq * y1psq - rysq * x1psq;
	den := rxsq * y1psq + rysq * x1psq;
	if(den <= 0.0)
		return ref Segment(SEG_LINETO, x1, y1, 0.0, 0.0, 0.0, 0.0) :: nil;

	sq := sqrt(num / den);
	if(large_arc == sweep)
		sq = -sq;

	cxp := sq * rx * y1p / ry;
	cyp := -sq * ry * x1p / rx;

	cx := ca * cxp - sa * cyp + (x0 + x1) / 2.0;
	cy := sa * cxp + ca * cyp + (y0 + y1) / 2.0;

	# Start and sweep angles
	theta1 := atan2((y1p - cyp) / ry, (x1p - cxp) / rx);
	dtheta := atan2((-y1p - cyp) / ry, (-x1p - cxp) / rx) - theta1;

	if(sweep == 0 && dtheta > 0.0)
		dtheta -= 2.0 * pi;
	else if(sweep != 0 && dtheta < 0.0)
		dtheta += 2.0 * pi;

	# Split into 90-degree segments
	nseg := int (abs_real(dtheta) / (pi / 2.0)) + 1;
	step := dtheta / real nseg;

	segs: list of ref Segment;
	for(i := 0; i < nseg; i++) {
		t1 := theta1 + real i * step;
		t2 := t1 + step;

		# Approximate arc segment with cubic bezier
		alpha := sin(step) * (sqrt(4.0 + 3.0 * tan(step/2.0) * tan(step/2.0)) - 1.0) / 3.0;

		sx := cos(t1);
		sy := sin(t1);
		ex := cos(t2);
		ey := sin(t2);

		bx1 := sx - alpha * sy;
		by1 := sy + alpha * sx;
		bx2 := ex + alpha * ey;
		by2 := ey - alpha * ex;

		# Transform back
		p1x := ca * rx * bx1 - sa * ry * by1 + cx;
		p1y := sa * rx * bx1 + ca * ry * by1 + cy;
		p2x := ca * rx * bx2 - sa * ry * by2 + cx;
		p2y := sa * rx * bx2 + ca * ry * by2 + cy;
		px := ca * rx * ex - sa * ry * ey + cx;
		py := sa * rx * ex + ca * ry * ey + cy;

		segs = ref Segment(SEG_CUBICTO, p1x, p1y, p2x, p2y, px, py) :: segs;
	}

	return reverse_segments(segs);
}

# ==================== Canvas to Rawimage ====================

canvas_to_rawimage(canvas: ref Canvas): ref Rawimage
{
	raw := ref Rawimage;
	raw.r.min = Point(0, 0);
	raw.r.max = Point(canvas.width, canvas.height);
	raw.transp = 0;

	# RGBA32 is stored a, b, g, r, premultiplied; a Rawimage's alpha is not
	npix := canvas.width * canvas.height;
	buf := array[4*npix] of byte;
	canvas.img.readpixels(canvas.img.r, buf);
	raw.nchans = 4;
	raw.chandesc = RImagefile->CRGBA;
	raw.chans = array[4] of array of byte;
	for(k := 0; k < 4; k++)
		raw.chans[k] = array[npix] of byte;
	for(i := 0; i < npix; i++) {
		a := int buf[4*i];
		raw.chans[3][i] = byte a;
		if(a == 0)
			continue;	# r, g, b stay 0
		raw.chans[0][i] = byte unpremul(int buf[4*i+3], a);
		raw.chans[1][i] = byte unpremul(int buf[4*i+2], a);
		raw.chans[2][i] = byte unpremul(int buf[4*i+1], a);
	}
	return raw;
}

unpremul(c, a: int): int
{
	v := (c * 255 + a/2) / a;
	if(v > 255)
		v = 255;
	return v;
}

# ==================== Utility Functions ====================

# the viewport's size in user units: what percentages are of
vbw := real DEFAULT_WIDTH;
vbh := real DEFAULT_HEIGHT;

rootlen(s: string, dflt: real): real
{
	if(s != nil && len s > 0 && s[len s - 1] == '%')
		return dflt;
	return parse_length(s, dflt);
}

# a length in user units: a percentage is of the reference length
# (SVG 2 §8.9: the viewport's width, its height, or their normalised diagonal)
plen(s: string, dflt, base: real): real
{
	if(s == nil || len s == 0)
		return dflt;
	if(len s > 5 && s[0:5] == "calc(")
		return calcsum(s, 5, base).t0;
	if(s[len s - 1] == '%')
		return real s[0:len s - 1] * base / 100.0;
	return parse_length(s, dflt);
}

# a calc()'s sum from i, and where it ends
calcsum(s: string, i: int, base: real): (real, int)
{
	(v, j) := calcproduct(s, i, base);
	for(;;) {
		while(j < len s && s[j] == ' ')
			j++;
		if(j >= len s || s[j] != '+' && s[j] != '-')
			return (v, j);
		(w, e) := calcproduct(s, j + 1, base);
		if(s[j] == '+')
			v += w;
		else
			v -= w;
		j = e;
	}
}

calcproduct(s: string, i: int, base: real): (real, int)
{
	(v, j) := calcvalue(s, i, base);
	for(;;) {
		while(j < len s && s[j] == ' ')
			j++;
		if(j >= len s || s[j] != '*' && s[j] != '/')
			return (v, j);
		(w, e) := calcvalue(s, j + 1, base);
		if(s[j] == '*')
			v *= w;
		else if(w != 0.0)
			v /= w;
		j = e;
	}
}

calcvalue(s: string, i: int, base: real): (real, int)
{
	while(i < len s && s[i] == ' ')
		i++;
	if(i + 5 <= len s && s[i:i+5] == "calc(")
		i += 4;
	if(i < len s && s[i] == '(') {
		(v, e) := calcsum(s, i + 1, base);
		return (v, e + 1);
	}
	for(j := i; j < len s && (j == i && (s[j] == '-' || s[j] == '+') || s[j] >= '0' && s[j] <= '9' || s[j] == '.' || s[j] >= 'a' && s[j] <= 'z' || s[j] == '%'); j++)
		;
	if(j == i)
		return (0.0, len s);	# (what it cannot read ends it)
	return (plen(s[i:j], 0.0, base), j);
}

px(s: string, dflt: real): real
{
	return plen(s, dflt, vbw);
}

py(s: string, dflt: real): real
{
	return plen(s, dflt, vbh);
}

pd(s: string, dflt: real): real
{
	return plen(s, dflt, sqrt((vbw*vbw + vbh*vbh)/2.0));
}

parse_length(s: string, dflt: real): real
{
	if(s == nil || len s == 0)
		return dflt;
	# Strip units
	n := len s;
	while(n > 0 && ((s[n-1] >= 'a' && s[n-1] <= 'z') || s[n-1] == '%'))
		n--;
	if(n == 0)
		return dflt;
	v := real s[0:n];
	case s[n:] {
	"pt" =>	v *= 4.0/3.0;
	"pc" =>	v *= 16.0;
	"in" =>	v *= 96.0;
	"cm" =>	v *= 96.0/2.54;
	"mm" =>	v *= 96.0/25.4;
	"q" =>	v *= 96.0/101.6;
	"vw" =>	v *= vbw/100.0;
	"vh" =>	v *= vbh/100.0;
	}
	return v;
}

hexdigit(c: int): int
{
	if(c >= '0' && c <= '9')
		return c - '0';
	if(c >= 'a' && c <= 'f')
		return c - 'a' + 10;
	if(c >= 'A' && c <= 'F')
		return c - 'A' + 10;
	return 0;
}

# rgb(), rgba(), hsl() and hsla(), either way they are written
# (CSS Color 4 §5.1, §7); black for any other
colorfunc(name, s: string): ref Color
{
	(name, s) = (lower(name), lower(s));	# (keywords in any case)
	black := ref Color(0, 0, 0, 255);
	v := array[4] of {* => 0.0};
	pc := array[4] of {* => 0};
	n := 0;
	for(i := 0; i < len s && s[i] != ')' && n < 4; ) {
		if(s[i] == ' ' || s[i] == '\t' || s[i] == '\n' || s[i] == ',' || s[i] == '/') {
			i++;
			continue;
		}
		if(len s - i >= 4 && s[i:i+4] == "none") {
			n++;
			i += 4;
			continue;
		}
		(x, ni) := parse_path_number(s, i, len s);
		if(ni == i)
			return black;
		(i, v[n]) = (ni, x);
		if(i < len s && s[i] == '%')
			pc[n] = 1;
		unit := i;
		while(i < len s && (s[i] >= 'a' && s[i] <= 'z' || s[i] == '%'))
			i++;
		case s[unit:i] {
		"turn" =>	v[n] *= 360.0;
		"rad" =>	v[n] *= 57.29577951308232;
		"grad" =>	v[n] *= 0.9;
		}
		n++;
	}
	if(n < 3)
		return black;
	a := 255;
	if(n > 3) {
		if(pc[3])
			v[3] /= 100.0;
		a = channel(v[3]*255.0);
	}
	case name {
	"rgb" or "rgba" =>
		for(i = 0; i < 3; i++)
			if(pc[i])
				v[i] = v[i] * 255.0 / 100.0;
		return ref Color(channel(v[0]), channel(v[1]), channel(v[2]), a);
	"hsl" or "hsla" =>
		(h, sat, l) := ((v[0] - 360.0*floor(v[0]/360.0))/30.0, v[1]/100.0, v[2]/100.0);
		if(sat < 0.0)
			sat = 0.0;
		m := l;
		if(1.0 - l < m)
			m = 1.0 - l;
		m *= sat;
		o := array[3] of int;
		off := array[] of {0.0, 8.0, 4.0};
		for(i = 0; i < 3; i++) {
			k := off[i] + h;
			while(k < 0.0)
				k += 12.0;
			while(k >= 12.0)
				k -= 12.0;
			t := k - 3.0;
			if(9.0 - k < t)
				t = 9.0 - k;
			if(t > 1.0)
				t = 1.0;
			if(t < -1.0)
				t = -1.0;
			o[i] = channel((l - m*t)*255.0);
		}
		return ref Color(o[0], o[1], o[2], a);
	"lab" or "oklab" or "lch" or "oklch" =>
		ok := name[0] == 'o';
		if(ok && pc[0] || !ok && !pc[0])
			v[0] /= 100.0;	# (0 to 1 both)
		if(name[len name - 1] == 'h') {
			if(pc[1])
				if(ok)
					v[1] *= 0.004;
				else
					v[1] *= 1.5;
			h := v[2] * Math->Pi / 180.0;
			(v[1], v[2]) = (v[1] * math->cos(h), v[1] * math->sin(h));
		} else
			for(i = 1; i < 3; i++)
				if(pc[i])
					if(ok)
						v[i] *= 0.004;
					else
						v[i] *= 1.25;
		c: (real, real, real);
		if(ok) {
			l := cube(v[0] + 0.3963377774*v[1] + 0.2158037573*v[2]);
			m := cube(v[0] - 0.1055613458*v[1] - 0.0638541728*v[2]);
			q := cube(v[0] - 0.0894841775*v[1] - 1.2914855480*v[2]);
			c = (4.0767416621*l - 3.3077115913*m + 0.2309699292*q,
				-1.2684380046*l + 2.6097574011*m - 0.3413193965*q,
				-0.0041960863*l - 0.7034186147*m + 1.7076147010*q);
		} else {
			fy := (v[0]*100.0 + 16.0) / 116.0;
			c = fromxyz50(0.9642956764*unlab(fy + v[1]/500.0), unlab(fy), 0.8251046025*unlab(fy - v[2]/200.0));
		}
		return encoded(c, a);
	}
	return black;
}

cube(x: real): real
{
	return x*x*x;
}

unlab(t: real): real
{
	if(t > 6.0/29.0)
		return t*t*t;
	return (116.0*t - 16.0) / (24389.0/27.0);
}

fromxyz50(x, y, z: real): (real, real, real)
{
	return (3.1341358529*x - 1.6173863321*y - 0.4906619460*z,
		-0.9787954765*x + 1.9162543773*y + 0.0334427312*z,
		0.0719553988*x - 0.2289767598*y + 1.4053860351*z);
}

fromxyz65(x, y, z: real): (real, real, real)
{
	return (3.2409699419*x - 1.5373831776*y - 0.4986107603*z,
		-0.9692436363*x + 1.8759675015*y + 0.0415550574*z,
		0.0556300797*x - 0.2039769589*y + 1.0569715142*z);
}

# linear-light sRGB as a colour
encoded(c: (real, real, real), a: int): ref Color
{
	return ref Color(channel(gammaed(c.t0)*255.0 + 0.5), channel(gammaed(c.t1)*255.0 + 0.5), channel(gammaed(c.t2)*255.0 + 0.5), a);
}

gammaed(x: real): real
{
	if(x <= 0.0031308)
		return 12.92*x;
	return 1.055*math->pow(x, 1.0/2.4) - 0.055;
}

linear(x: real): real
{
	if(x < 0.0)
		return -linear(-x);
	if(x <= 0.04045)
		return x/12.92;
	return math->pow((x + 0.055)/1.055, 2.4);
}

# color(space a b c / alpha) (CSS Color 4 10)
colorspace(s: string): ref Color
{
	black := ref Color(0, 0, 0, 255);
	s = lower(s);
	for(i := 0; i < len s && (s[i] == ' ' || s[i] == '\t' || s[i] == '\n'); i++)
		;
	from := i;
	while(i < len s && s[i] != ' ' && s[i] != '\t' && s[i] != '\n' && s[i] != ')')
		i++;
	space := s[from:i];
	# (its numbers as an lab()'s are: percentages of 1)
	v := array[4] of {* => 0.0};
	v[3] = 1.0;
	n := 0;
	while(i < len s && s[i] != ')' && n < 4) {
		if(s[i] == ' ' || s[i] == '\t' || s[i] == '\n' || s[i] == '/') {
			i++;
			continue;
		}
		if(len s - i >= 4 && s[i:i+4] == "none") {
			v[n++] = 0.0;
			i += 4;
			continue;
		}
		(x, ni) := parse_path_number(s, i, len s);
		if(ni == i)
			return black;
		(i, v[n]) = (ni, x);
		if(i < len s && s[i] == '%') {
			v[n] /= 100.0;
			i++;
		}
		n++;
	}
	if(n < 3)
		return black;
	a := channel(v[3]*255.0);
	(r, g, b) := (v[0], v[1], v[2]);
	case space {
	"srgb" =>
		return ref Color(channel(r*255.0 + 0.5), channel(g*255.0 + 0.5), channel(b*255.0 + 0.5), a);
	"srgb-linear" =>
		return encoded((r, g, b), a);
	"display-p3" or "display-p3-linear" =>
		if(space == "display-p3")
			(r, g, b) = (linear(r), linear(g), linear(b));
		return encoded((1.2249401763*r - 0.2249401763*g, -0.0420569547*r + 1.0420569547*g,
			-0.0196375546*r - 0.0786360456*g + 1.0982736001*b), a);
	"xyz" or "xyz-d65" =>
		return encoded(fromxyz65(r, g, b), a);
	"xyz-d50" =>
		return encoded(fromxyz50(r, g, b), a);
	"a98-rgb" =>
		(r, g, b) = (signed(r, 563.0/256.0), signed(g, 563.0/256.0), signed(b, 563.0/256.0));
		return encoded(fromxyz65(0.5766690429*r + 0.1855582379*g + 0.1882286462*b,
			0.2973449753*r + 0.6273635663*g + 0.0752914585*b,
			0.0270313614*r + 0.0706888525*g + 0.9913375368*b), a);
	"prophoto-rgb" =>
		(r, g, b) = (signed(r, 1.8), signed(g, 1.8), signed(b, 1.8));
		return encoded(fromxyz50(0.7977604896*r + 0.1351791733*g + 0.0313493495*b,
			0.2880711282*r + 0.7118432178*g + 0.0000856540*b, 0.8251046026*b), a);
	}
	return black;
}

signed(x, p: real): real
{
	if(x < 0.0)
		return -math->pow(-x, p);
	return math->pow(x, p);
}

channel(v: real): int
{
	if(v <= 0.0)
		return 0;
	if(v >= 255.0)
		return 255;
	return int v;
}

parse_numbers(s: string): array of real
{
	nums: list of real;
	i := 0;
	n := len s;
	while(i < n) {
		(v, ni) := parse_path_number(s, i, n);
		if(ni == i) { i++; continue; }
		i = ni;
		nums = v :: nums;
	}

	# Reverse and convert to array
	count := 0;
	for(l := nums; l != nil; l = tl l) count++;
	result := array[count] of real;
	i = count - 1;
	for(l = nums; l != nil; l = tl l)
		result[i--] = hd l;
	return result;
}

split_whitespace_comma(s: string): array of string
{
	parts: list of string;
	i := 0;
	n := len s;
	while(i < n) {
		while(i < n && (s[i] == ' ' || s[i] == '\t' || s[i] == ',' || s[i] == '\n'))
			i++;
		start := i;
		while(i < n && s[i] != ' ' && s[i] != '\t' && s[i] != ',' && s[i] != '\n')
			i++;
		if(i > start)
			parts = s[start:i] :: parts;
	}
	count := 0;
	for(l := parts; l != nil; l = tl l) count++;
	result := array[count] of string;
	i = count - 1;
	for(l = parts; l != nil; l = tl l)
		result[i--] = hd l;
	return result;
}

# in the order written, so that the last of a property is the one taken
split_semicolons(s: string): list of string
{
	parts: list of string;
	start := 0;
	for(i := 0; i <= len s; i++) {
		if(i == len s || s[i] == ';') {
			if(i > start)
				parts = s[start:i] :: parts;
			start = i + 1;
		}
	}
	r: list of string;
	for(; parts != nil; parts = tl parts)
		r = hd parts :: r;
	return r;
}

lower(s: string): string
{
	for(i := 0; i < len s; i++)
		if(s[i] >= 'A' && s[i] <= 'Z')
			s[i] += 'a' - 'A';
	return s;
}

split_colon(s: string): (string, string)
{
	for(i := 0; i < len s; i++) {
		if(s[i] == ':')
			return (s[0:i], s[i+1:]);
	}
	return (s, nil);
}

trim(s: string): string
{
	if(s == nil) return nil;
	i := 0;
	while(i < len s && (s[i] == ' ' || s[i] == '\t'))
		i++;
	j := len s;
	while(j > i && (s[j-1] == ' ' || s[j-1] == '\t'))
		j--;
	return s[i:j];
}

extract_style_prop(style, prop: string): string
{
	# the last declaration wins, as in CSS
	v: string;
	parts := split_semicolons(style);
	for(p := parts; p != nil; p = tl p) {
		(name, value) := split_colon(hd p);
		if(trim(name) == prop)
			v = trim(value);
	}
	return v;
}

reverse_segments(segs: list of ref Segment): list of ref Segment
{
	result: list of ref Segment;
	for(s := segs; s != nil; s = tl s)
		result = hd s :: result;
	return result;
}

list_to_array(l: list of real): array of real
{
	n := 0;
	for(p := l; p != nil; p = tl p) n++;
	a := array[n] of real;
	i := 0;
	for(p = l; p != nil; p = tl p)
		a[i++] = hd p;
	return a;
}

abs_real(v: real): real
{
	if(v < 0.0) return -v;
	return v;
}

# Math functions
floor(x: real): real
{
	return math->floor(x);
}

sqrt(x: real): real
{
	if(x <= 0.0)
		return 0.0;
	return math->sqrt(x);
}

sin(x: real): real
{
	# (an angle past 1e9 radians has no phase left in a real, and
	# rotate(1e308) is infinite: none)
	if(!(x > -1e9 && x < 1e9))
		return 0.0;
	return math->sin(x);
}

cos(x: real): real
{
	return math->cos(x);
}

tan(x: real): real
{
	return math->tan(x);
}

atan2(y, x: real): real
{
	if(math->isnan(x) || math->isnan(y))
		return 0.0;	# an arc of NaN radii has no angle
	return math->atan2(y, x);
}
