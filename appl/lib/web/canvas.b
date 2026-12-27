implement Canvas;

#
# canvas - see module/web/canvas.m
#

include "sys.m";
	sys: Sys;
include "draw.m";
	draw: Draw;
	Display, Image, Rect, Point: import draw;
include "bufio.m";
	bufio: Bufio;
include "imagefile.m";
	svg: Svgdrawn;
include "filter.m";
	deflate: Filter;
include "math.m";
	math: Math;
include "web/canvas.m";

Maxside: con 16384;
Maxpixels: con 32*1024*1024;	# one's
Maxall: con 64*1024*1024;	# all a page has

display: ref Display;
bitmaps: list of ref Bitmap;
nids := 0;
npixels := 0;
crctab: array of int;

init(d: ref Display): string
{
	sys = load Sys Sys->PATH;
	draw = load Draw Draw->PATH;
	bufio = load Bufio Bufio->PATH;
	svg = load Svgdrawn Svgdrawn->PATH;
	if(bufio == nil || svg == nil)
		return sys->sprint("cannot load modules: %r");
	svg->init(bufio);
	deflate = load Filter Filter->DEFLATEPATH;
	if(deflate != nil)
		deflate->init();
	display = d;
	return nil;
}

# linear light, from an sRGB value of 0 to 255 and to one (of 0 to Nlin)
Nlin: con 16384;
tolin: array of real;
fromlin: array of byte;

convert(d: array of byte, sp, back: int)
{
	if(sp <= 0 || sp > (SPp3|SPlinear))
		return;
	if(tolin == nil) {
		if((math = load Math Math->PATH) == nil)
			return;
		t := array[256] of real;
		for(i := 0; i < 256; i++) {
			c := real i / 255.0;
			if(c <= 0.04045)
				t[i] = c / 12.92;
			else
				t[i] = math->pow((c + 0.055) / 1.055, 2.4);
		}
		f := array[Nlin+1] of byte;
		for(i = 0; i <= Nlin; i++) {
			c := real i / real Nlin;
			if(c <= 0.0031308)
				c *= 12.92;
			else
				c = 1.055 * math->pow(c, 1.0/2.4) - 0.055;
			f[i] = byte int (c * 255.0);
		}
		(fromlin, tolin) = (f, t);
	}
	linear := sp & SPlinear;
	(lr, lg, lb) := (-1, -1, -1);	# the last pixel's, as many are one colour
	(xr, xg, xb) := (byte 0, byte 0, byte 0);
	for(i := 0; i + 4 <= len d; i += 4) {
		(r, g, b) := (int d[i], int d[i+1], int d[i+2]);
		if(r != lr || g != lg || b != lb) {
			(lr, lg, lb) = (r, g, b);
			(x, y, z) := (tolin[r], tolin[g], tolin[b]);
			if(back && linear)
				(x, y, z) = (real r / 255.0, real g / 255.0, real b / 255.0);
			if(sp & SPp3)
				if(back)
					(x, y, z) = (1.2249401763*x - 0.2249401763*y,
						-0.0420569547*x + 1.0420569547*y,
						-0.0196375546*x - 0.0786360456*y + 1.0982736002*z);
				else
					(x, y, z) = (0.8224619687*x + 0.1775380313*y,
						0.0331941989*x + 0.9668058011*y,
						0.0170826307*x + 0.0723974407*y + 0.9105199286*z);
			(xr, xg, xb) = (channel(x, linear && !back), channel(y, linear && !back), channel(z, linear && !back));
		}
		(d[i], d[i+1], d[i+2]) = (xr, xg, xb);
	}
}

channel(x: real, linear: int): byte
{
	if(x <= 0.0)
		return byte 0;
	if(x >= 1.0)
		return byte 255;
	if(linear)
		return byte int (x * 255.0);
	return fromlin[int (x * real Nlin)];
}

sizeok(w, h: int): int
{
	return w > 0 && h > 0 && w <= Maxside && h <= Maxside && w <= Maxpixels / h && npixels + w * h <= Maxall;
}

blank(w, h, opaque: int): ref Image
{
	if(!sizeok(w, h))
		return nil;
	c := Draw->Transparent;
	if(opaque)
		c = Draw->Black;
	return display.newimage(Rect((0, 0), (w, h)), Draw->RGBA32, 0, c);
}

new(w, h, opaque: int): ref Bitmap
{
	img := blank(w, h, opaque);
	if(img == nil)
		return nil;
	npixels += w * h;
	b := ref Bitmap(++nids, img, opaque, 0);
	bitmaps = b :: bitmaps;
	return b;
}

find(id: int): ref Bitmap
{
	for(l := bitmaps; l != nil; l = tl l)
		if((hd l).id == id)
			return hd l;
	return nil;
}

free(b: ref Bitmap)
{
	r: list of ref Bitmap;
	for(l := bitmaps; l != nil; l = tl l)
		if(hd l == b)
			npixels -= b.img.r.dx() * b.img.r.dy();
		else
			r = hd l :: r;
	bitmaps = r;
}

render(b: ref Bitmap, doc: string, pics: list of (string, ref Image)): string
{
	e := svg->drawon(array of byte doc, b.img, pics);
	if(b.opaque)
		b.img.drawop(b.img.r, display.black, nil, (0, 0), Draw->DoverS);
	return e;
}

put(b: ref Bitmap, img: ref Image)
{
	b.img.drawop(b.img.r, img, nil, img.r.min, Draw->S);
}

get(b: ref Bitmap, r: Rect): array of byte
{
	(w, h) := (r.dx(), r.dy());
	if(w <= 0 || h <= 0 || w > Maxpixels / h)
		return nil;
	d := array[4 * w * h] of {* => byte 0};
	(c, ok) := r.clip(b.img.r);
	if(!ok)
		return d;
	row := array[4 * c.dx()] of byte;
	for(y := c.min.y; y < c.max.y; y++) {
		if(b.img.readpixels(Rect((c.min.x, y), (c.max.x, y + 1)), row) != len row)
			return nil;
		o := 4 * ((y - r.min.y) * w + c.min.x - r.min.x);
		for(i := 0; i < len row; i += 4) {
			a := int row[i];
			if(a == 255) {
				d[o] = row[i+3];
				d[o+1] = row[i+2];
				d[o+2] = row[i+1];
				d[o+3] = byte 255;
			} else if(a != 0) {
				for(k := 0; k < 3; k++) {
					v := (int row[i+3-k] * 255 + a/2) / a;
					if(v > 255)
						v = 255;
					d[o+k] = byte v;
				}
				d[o+3] = byte a;
			}
			o += 4;
		}
	}
	return d;
}

set(b: ref Bitmap, r: Rect, d: array of byte, part: Rect)
{
	(w, h) := (r.dx(), r.dy());
	if(w <= 0 || h <= 0 || w > Maxpixels / h || len d < 4 * w * h)
		return;
	(c, ok) := r.clip(b.img.r);
	if(ok)
		(c, ok) = c.clip(part);
	if(!ok)
		return;
	row := array[4 * c.dx()] of byte;
	for(y := c.min.y; y < c.max.y; y++) {
		o := 4 * ((y - r.min.y) * w + c.min.x - r.min.x);
		for(i := 0; i < len row; i += 4) {
			a := int d[o+3];
			if(b.opaque && a != 255) {
				# (over the black that is under it)
				for(k := 0; k < 3; k++)
					row[i+3-k] = byte ((int d[o+k] * a + 127) / 255);
				a = 255;
			} else if(a == 255) {
				row[i+1] = d[o+2];
				row[i+2] = d[o+1];
				row[i+3] = d[o];
			} else
				for(k := 0; k < 3; k++)
					row[i+3-k] = byte ((int d[o+k] * a + 127) / 255);
			row[i] = byte a;
			o += 4;
		}
		b.img.writepixels(Rect((c.min.x, y), (c.max.x, y + 1)), row);
	}
}

# ---- PNG (RGBA, 8 bits) ----

png(b: ref Bitmap): array of byte
{
	(w, h) := (b.img.r.dx(), b.img.r.dy());
	d := get(b, b.img.r);
	if(d == nil || deflate == nil)
		return nil;
	raw := array[(4 * w + 1) * h] of byte;
	for(y := 0; y < h; y++) {
		raw[y * (4*w + 1)] = byte 0;
		raw[y * (4*w + 1) + 1:] = d[y * 4*w:(y + 1) * 4*w];
	}
	z := squeeze(raw);
	if(z == nil)
		return nil;
	head := array[13] of byte;
	put4(head, 0, w);
	put4(head, 4, h);
	head[8:] = array[] of {byte 8, byte 6, byte 0, byte 0, byte 0};
	sig := array[] of {byte 137, byte 'P', byte 'N', byte 'G', byte 13, byte 10, byte 26, byte 10};
	parts := array[] of {sig, chunk("IHDR", head), chunk("IDAT", z), chunk("IEND", nil)};
	n := 0;
	for(i := 0; i < len parts; i++)
		n += len parts[i];
	r := array[n] of byte;
	n = 0;
	for(i = 0; i < len parts; i++) {
		r[n:] = parts[i];
		n += len parts[i];
	}
	return r;
}

squeeze(d: array of byte): array of byte
{
	rq := deflate->start("z");
	at := 0;
	out: list of array of byte;
	n := 0;
	for(;;) {
		pick m := <-rq {
		Fill =>
			k := len d - at;
			if(k > len m.buf)
				k = len m.buf;
			m.buf[0:] = d[at:at+k];
			at += k;
			m.reply <-= k;
		Result =>
			c := array[len m.buf] of byte;
			c[0:] = m.buf;
			out = c :: out;
			n += len c;
			m.reply <-= 0;
		Finished =>
			r := array[n] of byte;
			for(; out != nil; out = tl out) {
				n -= len hd out;
				r[n:] = hd out;
			}
			return r;
		Error =>
			return nil;
		}
	}
}

chunk(name: string, d: array of byte): array of byte
{
	r := array[12 + len d] of byte;
	put4(r, 0, len d);
	r[4:] = array of byte name;
	if(d != nil)
		r[8:] = d;
	if(crctab == nil) {
		crctab = array[256] of int;
		for(i := 0; i < 256; i++) {
			c := i;
			for(k := 0; k < 8; k++)
				if(c & 1)
					c = int 16rEDB88320 ^ (c >> 1 & 16r7FFFFFFF);
				else
					c = c >> 1 & 16r7FFFFFFF;
			crctab[i] = c;
		}
	}
	c := ~0;
	for(i := 4; i < len r - 4; i++)
		c = crctab[(c ^ int r[i]) & 255] ^ (c >> 8 & 16rFFFFFF);
	put4(r, len r - 4, ~c);
	return r;
}

put4(a: array of byte, o, v: int)
{
	a[o] = byte (v >> 24);
	a[o+1] = byte (v >> 16);
	a[o+2] = byte (v >> 8);
	a[o+3] = byte v;
}
