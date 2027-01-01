implement Svgfilter;

#
# SVG's filter primitives on pixels (Filter Effects 1 §9): see
# module/svgfilter.m.  Each result is kept in the colour space it was
# made in and converted when a primitive reads it in another, so that
# a flood or an offset loses nothing.
#

include "sys.m";
	sys: Sys;

include "draw.m";
	draw: Draw;
	Rect, Point: import draw;

include "math.m";
	math: Math;

include "svgfilter.m";

# a primitive's result over the filter region
Res: adt {
	d:	array of byte;
	lin:	int;	# in linearRGB
	sub:	array of real;	# its subregion, user space
	taint:	int;
	std:	int;	# SourceGraphic and its like
};

s2l, l2s: array of byte;	# sRGB to linear and back, a byte of each

MAXSIGMA: con 1000.0;
MAXPIX: con 32*1024*1024;

init()
{
	if(s2l != nil)
		return;
	sys = load Sys Sys->PATH;
	draw = load Draw Draw->PATH;
	math = load Math Math->PATH;
	a := array[256] of byte;
	b := array[256] of byte;
	for(i := 0; i < 256; i++) {
		a[i] = byte int (255.0 * tolinear(real i / 255.0));
		b[i] = byte int (255.0 * tosrgb(real i / 255.0));
	}
	l2s = b;
	s2l = a;
}

tolinear(v: real): real
{
	if(v <= 0.04045)
		return v / 12.92;
	return math->pow((v + 0.055) / 1.055, 2.4);
}

tosrgb(v: real): real
{
	if(v <= 0.0031308)
		return v * 12.92;
	return 1.055 * math->pow(v, 1.0/2.4) - 0.055;
}

Prim.get(p: self ref Prim, name: string): string
{
	for(l := p.attrs; l != nil; l = tl l)
		if((hd l).t0 == name)
			return (hd l).t1;
	return nil;
}

# ---- lengths ----

# s as a sum of products of numbers, percentages of basis and lengths
number(s: string, basis, em, dflt: real): real
{
	(v, i, ok) := expr(s, skip(s, 0), basis, em);
	if(!ok || skip(s, i) != len s)
		return dflt;
	return v;
}

skip(s: string, i: int): int
{
	while(i < len s && (s[i] == ' ' || s[i] == '\t' || s[i] == '\n' || s[i] == '\r'))
		i++;
	return i;
}

expr(s: string, i: int, basis, em: real): (real, int, int)
{
	(v, j, ok) := term(s, i, basis, em);
	while(ok && (k := skip(s, j)) < len s && (s[k] == '+' || s[k] == '-')) {
		w: real;
		(w, j, ok) = term(s, skip(s, k + 1), basis, em);
		if(s[k] == '-')
			w = -w;
		v += w;
	}
	return (v, j, ok);
}

term(s: string, i: int, basis, em: real): (real, int, int)
{
	(v, j, ok) := factor(s, i, basis, em);
	while(ok && (k := skip(s, j)) < len s && (s[k] == '*' || s[k] == '/')) {
		w: real;
		(w, j, ok) = factor(s, skip(s, k + 1), basis, em);
		if(s[k] == '*')
			v *= w;
		else if(w != 0.0)
			v /= w;
		else
			ok = 0;
	}
	return (v, j, ok);
}

factor(s: string, i: int, basis, em: real): (real, int, int)
{
	if(i + 5 < len s && s[i:i+5] == "calc(")
		i += 4;
	if(i < len s && s[i] == '(') {
		(v, j, ok) := expr(s, skip(s, i + 1), basis, em);
		j = skip(s, j);
		if(!ok || j >= len s || s[j] != ')')
			return (0.0, j, 0);
		return (v, j + 1, 1);
	}
	j := i;
	if(j < len s && (s[j] == '+' || s[j] == '-'))
		j++;
	digits := 0;
	while(j < len s && (s[j] >= '0' && s[j] <= '9' || s[j] == '.')) {
		j++;
		digits++;
	}
	if(!digits)
		return (0.0, i, 0);
	if(j < len s && (s[j] == 'e' || s[j] == 'E')) {
		k := j + 1;
		if(k < len s && (s[k] == '+' || s[k] == '-'))
			k++;
		if(k < len s && s[k] >= '0' && s[k] <= '9') {
			while(k < len s && s[k] >= '0' && s[k] <= '9')
				k++;
			j = k;
		}
	}
	v := real s[i:j];
	if(j < len s && s[j] == '%')
		return (v * basis / 100.0, j + 1, 1);
	u := j;
	while(j < len s && s[j] >= 'a' && s[j] <= 'z')
		j++;
	case s[u:j] {
	"" or "px" =>	;
	"em" =>	v *= em;
	"ex" or "ch" =>	v *= em / 2.0;
	"rem" =>	v *= 16.0;
	"pt" =>	v *= 4.0/3.0;
	"pc" =>	v *= 16.0;
	"in" =>	v *= 96.0;
	"cm" =>	v *= 96.0/2.54;
	"mm" =>	v *= 96.0/25.4;
	"q" =>	v *= 96.0/101.6;
	* =>	return (0.0, j, 0);
	}
	return (v, j, 1);
}

# the numbers in a list, blanks or commas between; ok is 0 for one that is none
numbers(s: string): (array of real, int)
{
	(n, l) := sys->tokenize(s, " ,\t\r\n");
	a := array[n] of real;
	for(i := 0; l != nil; l = tl l) {
		(v, j, ok) := factor(hd l, 0, 0.0, 0.0);
		if(!ok || j != len hd l)
			return (nil, 0);
		a[i++] = v;
	}
	return (a, 1);
}

num(p: ref Prim, name: string, dflt: real): real
{
	if((s := p.get(name)) == nil)
		return dflt;
	(a, ok) := numbers(s);
	if(!ok || len a != 1)
		return dflt;
	return a[0];
}

# one number for both ways, or one for each
pair(p: ref Prim, name: string, dflt: real): (real, real)
{
	if((s := p.get(name)) == nil)
		return (dflt, dflt);
	(a, ok) := numbers(s);
	if(!ok || len a < 1 || len a > 2)
		return (dflt, dflt);
	return (a[0], a[len a - 1]);
}

# ---- regions ----

obb(s: string): int
{
	return s == "objectBoundingBox";
}

emof(p: ref Prim): real
{
	return number(p.get("font-size"), 16.0, 16.0, 16.0);
}

# x, y, width and height as an element gives them, over what it has by default
region(p: ref Prim, units: int, d: array of real, e: ref Env): array of real
{
	names := array[] of {"x", "y", "width", "height"};
	v := array[] of {d[0], d[1], d[2] - d[0], d[3] - d[1]};
	for(i := 0; i < 4; i++) {
		s := p.get(names[i]);
		if(s == nil)
			continue;
		o := i & 1;
		if(units) {
			side := e.box[2+o] - e.box[o];
			x := number(s, 1.0, emof(p), -1e30);
			if(x == -1e30)
				continue;
			v[i] = x * side;
			if(i < 2)
				v[i] += e.box[o];
		} else {
			basis := e.vw;
			if(o)
				basis = e.vh;
			x := number(s, basis, emof(p), -1e30);
			if(x != -1e30)
				v[i] = x;
		}
	}
	if(v[2] < 0.0)
		v[2] = 0.0;
	if(v[3] < 0.0)
		v[3] = 0.0;
	return array[] of {v[0], v[1], v[0] + v[2], v[1] + v[3]};
}

regions(f: ref Filter, e: ref Env): array of real
{
	units := 0;
	fr: array of real;
	if(f.el == nil)
		fr = user(e.clip, e);
	else {
		units = obb(f.el.get("primitiveUnits"));
		fu := f.el.get("filterUnits") != "userSpaceOnUse";
		(w, h) := (e.box[2] - e.box[0], e.box[3] - e.box[1]);
		d := array[] of {e.box[0] - w/10.0, e.box[1] - h/10.0, e.box[2] + w/10.0, e.box[3] + h/10.0};
		if(!fu)
			d = array[] of {-e.vw/10.0, -e.vh/10.0, e.vw*1.1, e.vh*1.1};
		fr = region(f.el, fu, d, e);
		if(fr[2] <= fr[0] || fr[3] <= fr[1])
			return nil;
	}
	names := array[len f.prims] of string;
	for(i := 0; i < len f.prims; i++) {
		p := f.prims[i];
		names[i] = p.get("result");
		# by default what its inputs take, the region if one is the
		# element itself or there are none
		d: array of real;
		whole := p.op == "feFlood" || p.op == "feTile" || p.op == "feImage" || p.op == "feTurbulence";
		for(l := inputs(p); !whole && l != nil; l = tl l) {
			j := source(hd l, names, i);
			if(j < 0)
				whole = 1;
			else {
				s := f.prims[j].sub;
				if(d == nil)
					d = array[] of {s[0], s[1], s[2], s[3]};
				else
					d = array[] of {min(d[0], s[0]), min(d[1], s[1]), max(d[2], s[2]), max(d[3], s[3])};
			}
		}
		if(whole || d == nil)
			d = fr;
		p.sub = region(p, units, d, e);
	}
	return fr;
}

min(a, b: real): real
{
	if(a < b)
		return a;
	return b;
}

max(a, b: real): real
{
	if(a > b)
		return a;
	return b;
}

# what a primitive reads
inputs(p: ref Prim): list of string
{
	case p.op {
	"feFlood" or "feImage" or "feTurbulence" =>
		return nil;
	"feMerge" =>
		r: list of string;
		for(l := p.kids; l != nil; l = tl l)
			if((hd l).op == "feMergeNode")
				r = (hd l).get("in") :: r;
		o: list of string;
		for(; r != nil; r = tl r)
			o = hd r :: o;
		return o;
	"feBlend" or "feComposite" or "feDisplacementMap" =>
		return p.get("in") :: p.get("in2") :: nil;
	}
	return p.get("in") :: nil;
}

# which result primitive i's input names: the last of that name before
# it, or for a name of nothing the one before it; -1 for the element
# itself, -2 for its alpha
source(name: string, names: array of string, i: int): int
{
	case name {
	"SourceGraphic" =>	return -1;
	"SourceAlpha" =>	return -2;
	}
	if(name != nil)
		for(j := i - 1; j >= 0; j--)
			if(names[j] == name)
				return j;
	return i - 1;	# (-1 for the first)
}

user(r: Rect, e: ref Env): array of real
{
	m := e.m;
	det := m[0]*m[3] - m[1]*m[2];
	if(det == 0.0)
		return array[4] of {* => 0.0};
	b: array of real;
	for(i := 0; i < 4; i++) {
		x := real r.min.x;
		y := real r.min.y;
		if(i & 1)
			x = real r.max.x;
		if(i & 2)
			y = real r.max.y;
		x -= m[4];
		y -= m[5];
		(u, v) := ((m[3]*x - m[2]*y) / det, (m[0]*y - m[1]*x) / det);
		if(b == nil)
			b = array[] of {u, v, u, v};
		else
			b = array[] of {min(b[0], u), min(b[1], v), max(b[2], u), max(b[3], v)};
	}
	return b;
}

near(v: real): int
{
	if(v > 1e6)
		return 1000000;
	if(v < -1e6)
		return -1000000;
	return int math->floor(v + 0.5 + 1e-9);
}

pixels(b: array of real, e: ref Env): Rect
{
	m := e.m;
	q: array of real;
	for(i := 0; i < 4; i++) {
		(x, y) := (b[(i & 1) * 2], b[(i >> 1) * 2 + 1]);
		(u, v) := (m[0]*x + m[2]*y + m[4], m[1]*x + m[3]*y + m[5]);
		if(q == nil)
			q = array[] of {u, v, u, v};
		else
			q = array[] of {min(q[0], u), min(q[1], v), max(q[2], u), max(q[3], v)};
	}
	return Rect((near(q[0]), near(q[1])), (near(q[2]), near(q[3])));
}

# ---- the filter ----

apply(src: ref Pix, f: ref Filter, e: ref Env): ref Pix
{
	none := ref Pix(Rect((0, 0), (0, 0)), nil);
	fr := regions(f, e);
	if(fr == nil || len f.prims == 0)
		return none;
	(r, ok) := pixels(fr, e).clip(e.clip);
	if(!ok || r.dx() <= 0 || r.dy() <= 0 || r.dx() > MAXPIX / 4 / r.dy())
		return none;
	(w, h) := (r.dx(), r.dy());
	sg := ref Res(crop(src, r), 0, fr, e.taint, 1);
	sa: ref Res;
	res := array[len f.prims] of ref Res;
	settled := 0;	# the last primitive gave what it was given
	names := array[len f.prims] of string;
	for(i := 0; i < len f.prims; i++) {
		p := f.prims[i];
		names[i] = p.get("result");
		in: list of ref Res;
		for(l := inputs(p); l != nil; l = tl l) {
			j := source(hd l, names, i);
			x := sg;
			if(j >= 0)
				x = res[j];
			else if(j == -2) {
				if(sa == nil)
					sa = alphaof(sg);
				x = sa;
			}
			in = x :: in;
		}
		b := array[len in] of ref Res;
		for(k := len in - 1; in != nil; in = tl in)
			b[k--] = hd in;
		if(settled && i > 0 && b[0] == res[i-1] && again(p, f.prims[i-1])) {
			# a dilation or erosion that changed nothing, again
			res[i] = res[i-1];
			if(names[i-1] == nil)
				res[i-1] = nil;
			continue;
		}
		res[i] = primitive(p, b, f, e, r);
		if(p.taint)
			res[i].taint = 1;
		res[i].sub = p.sub;
		for(k = 0; k < len b; k++)
			res[i].taint |= b[k].taint;
		(sr, sok) := pixels(p.sub, e).clip(r);
		if(!sok)
			sr = Rect(r.min, r.min);
		clear(res[i], sr, r);
		settled = p.op == "feMorphology" && res[i].lin == b[0].lin && same(res[i].d, b[0].d);
		if(i > 0 && names[i-1] == nil)
			res[i-1] = nil;	# nothing after this can name it
	}
	e.taint = res[len res - 1].taint;
	return ref Pix(Rect(r.min, (r.min.x + w, r.min.y + h)), in(res[len res - 1], 0));
}

# whether p does what q, the primitive before it, did
again(p, q: ref Prim): int
{
	if(p.op != q.op || p.get("radius") != q.get("radius") || p.get("operator") != q.get("operator") ||
	   p.linear != q.linear || p.taint != q.taint || p.sub == nil || q.sub == nil)
		return 0;
	for(i := 0; i < 4; i++)
		if(p.sub[i] != q.sub[i])
			return 0;
	return 1;
}

same(a, b: array of byte): int
{
	if(a == nil || b == nil || len a != len b)
		return 0;
	for(i := 0; i < len a; i++)
		if(a[i] != b[i])
			return 0;
	return 1;
}

# p's pixels over r
crop(p: ref Pix, r: Rect): array of byte
{
	w := r.dx();
	d := array[4*w*r.dy()] of {* => byte 0};
	(c, ok) := p.r.clip(r);
	if(!ok || p.d == nil)
		return d;
	pw := p.r.dx();
	n := 4 * c.dx();
	for(y := c.min.y; y < c.max.y; y++) {
		s := 4 * ((y - p.r.min.y) * pw + c.min.x - p.r.min.x);
		d[4 * ((y - r.min.y) * w + c.min.x - r.min.x):] = p.d[s:s+n];
	}
	return d;
}

# nothing outside sr (x may be another's pixels: copied first)
clear(x: ref Res, sr, r: Rect)
{
	if(sr.eq(r))
		return;
	w := r.dx();
	d := array[len x.d] of {* => byte 0};
	n := 4 * sr.dx();
	if(n > 0)
		for(y := sr.min.y; y < sr.max.y; y++) {
			s := 4 * ((y - r.min.y) * w + sr.min.x - r.min.x);
			d[s:] = x.d[s:s+n];
		}
	x.d = d;
}

alphaof(x: ref Res): ref Res
{
	d := array[len x.d] of {* => byte 0};
	for(i := 0; i < len d; i += 4)
		d[i] = x.d[i];
	return ref Res(d, x.lin, x.sub, x.taint, 1);
}

# x's pixels in linearRGB or sRGB
in(x: ref Res, lin: int): array of byte
{
	if(x.lin == lin)
		return x.d;
	t := l2s;
	if(lin)
		t = s2l;
	s := x.d;
	d := array[len s] of byte;
	for(i := 0; i < len s; i += 4) {
		a := int s[i];
		d[i] = s[i];
		if(a == 255) {
			d[i+1] = t[int s[i+1]];
			d[i+2] = t[int s[i+2]];
			d[i+3] = t[int s[i+3]];
		} else if(a == 0) {
			d[i+1] = byte 0;
			d[i+2] = byte 0;
			d[i+3] = byte 0;
		} else
			for(k := 1; k < 4; k++)
				d[i+k] = byte ((int t[unmul(int s[i+k], a)] * a + 127) / 255);
	}
	return d;
}

unmul(c, a: int): int
{
	v := (c * 255 + a/2) / a;
	if(v > 255)
		v = 255;
	return v;
}

copy(d: array of byte): array of byte
{
	r := array[len d] of byte;
	r[0:] = d;
	return r;
}

# how much larger a pixel's space is than the user's, each way
scales(e: ref Env): (real, real)
{
	m := e.m;
	return (math->sqrt(m[0]*m[0] + m[1]*m[1]), math->sqrt(m[2]*m[2] + m[3]*m[3]));
}

# lengths each way in pixels, whatever the units
extent(x, y: real, f: ref Filter, e: ref Env): (real, real)
{
	if(f.el != nil && obb(f.el.get("primitiveUnits"))) {
		x *= e.box[2] - e.box[0];
		y *= e.box[3] - e.box[1];
	}
	(sx, sy) := scales(e);
	return (x * sx, y * sy);
}

# an offset in pixels
shift(x, y: real, f: ref Filter, e: ref Env): (real, real)
{
	if(f.el != nil && obb(f.el.get("primitiveUnits"))) {
		x *= e.box[2] - e.box[0];
		y *= e.box[3] - e.box[1];
	}
	m := e.m;
	return (m[0]*x + m[2]*y, m[1]*x + m[3]*y);
}

primitive(p: ref Prim, b: array of ref Res, f: ref Filter, e: ref Env, r: Rect): ref Res
{
	(w, h) := (r.dx(), r.dy());
	lin := p.linear;
	case p.op {
	"feFlood" =>
		(d, nil) := flooded(p, "flood-color", num2(p.get("flood-opacity"), 1.0), w, h);
		return ref Res(d, 0, nil, p.taint, 0);
	"feOffset" =>
		(dx, dy) := shift(num(p, "dx", 0.0), num(p, "dy", 0.0), f, e);
		return ref Res(moved(b[0].d, w, h, near(dx), near(dy)), b[0].lin, nil, 0, 0);
	"feMerge" =>
		d := array[4*w*h] of {* => byte 0};
		if(len b == 1)
			return ref Res(b[0].d, b[0].lin, nil, 0, 0);
		for(i := 0; i < len b; i++)
			over(d, in(b[i], lin));
		return ref Res(d, lin, nil, 0, 0);
	"feGaussianBlur" =>
		(sx, sy) := pair(p, "stdDeviation", 0.0);
		if(sx < 0.0)
			sx = 0.0;
		if(sy < 0.0)
			sy = 0.0;
		(sx, sy) = extent(sx, sy, f, e);
		if(sx == 0.0 && sy == 0.0)
			return ref Res(b[0].d, b[0].lin, nil, 0, 0);
		d := copy(in(b[0], lin));
		edge := Enone;
		case p.get("edgeMode") {
		"duplicate" =>	edge = Eduplicate;
		"wrap" =>	edge = Ewrap;
		"mirror" =>	edge = Emirror;	# (backdrop-filter's)
		}
		blur(d, w, h, sx, sy, edge);
		return ref Res(d, lin, nil, 0, 0);
	"feDropShadow" =>
		(sx, sy) := pair(p, "stdDeviation", 2.0);
		if(sx < 0.0)
			sx = 0.0;
		if(sy < 0.0)
			sy = 0.0;
		(sx, sy) = extent(sx, sy, f, e);
		(dx, dy) := shift(num(p, "dx", 2.0), num(p, "dy", 2.0), f, e);
		s := moved(in(b[0], lin), w, h, near(dx), near(dy));
		blur(s, w, h, sx, sy, Enone);
		(nil, c) := flooded(p, "flood-color", num2(p.get("flood-opacity"), 1.0), 0, 0);
		if(lin)
			c = in(ref Res(c, 0, nil, 0, 0), 1);
		for(i := 0; i < len s; i += 4) {
			a := int s[i];
			for(k := 0; k < 4; k++)
				s[i+k] = byte ((int c[k] * a + 127) / 255);
		}
		over(s, in(b[0], lin));
		return ref Res(s, lin, nil, p.taint, 0);
	"feColorMatrix" =>
		m := matrixof(p);
		if(m == nil)
			return ref Res(b[0].d, b[0].lin, nil, 0, 0);
		return ref Res(colours(in(b[0], lin), m), lin, nil, 0, 0);
	"feComponentTransfer" =>
		return ref Res(transfer(in(b[0], lin), p), lin, nil, 0, 0);
	"feComposite" =>
		k := array[] of {num(p, "k1", 0.0), num(p, "k2", 0.0), num(p, "k3", 0.0), num(p, "k4", 0.0)};
		return ref Res(composite(in(b[0], lin), in(b[1], lin), p.get("operator"), k), lin, nil, 0, 0);
	"feBlend" =>
		return ref Res(blend(in(b[0], lin), in(b[1], lin), p.get("mode")), lin, nil, 0, 0);
	"feMorphology" =>
		(rx, ry) := pair(p, "radius", 0.0);
		if(rx < 0.0 || ry < 0.0 || rx == 0.0 && ry == 0.0)
			return ref Res(b[0].d, b[0].lin, nil, 0, 0);
		(rx, ry) = extent(rx, ry, f, e);
		return ref Res(morphology(in(b[0], lin), w, h, near(rx), near(ry), p.get("operator") == "dilate"), lin, nil, 0, 0);
	"feDisplacementMap" =>
		if(b[1].taint)
			return ref Res(b[0].d, b[0].lin, nil, 0, 0);
		s := num(p, "scale", 0.0);
		(sx, sy) := extent(s, s, f, e);
		return ref Res(displace(b[0].d, in(b[1], lin), w, h, sx, sy, p.get("xChannelSelector"), p.get("yChannelSelector")), b[0].lin, nil, 0, 0);
	"feTile" =>
		return ref Res(tiled(b[0].d, pixels(b[0].sub, e), r), b[0].lin, nil, 0, 0);
	"feImage" =>
		if(p.pic == nil)
			return ref Res(array[4*w*h] of {* => byte 0}, 0, nil, 0, 0);
		return ref Res(crop(p.pic, r), 0, nil, 0, 0);
	"feTurbulence" =>
		return ref Res(turbulence(p, e, r), lin, nil, 0, 0);
	"feConvolveMatrix" =>
		d := convolve(in(b[0], lin), p, w, h);
		if(d == nil)
			return ref Res(b[0].d, b[0].lin, nil, 0, 0);
		return ref Res(d, lin, nil, 0, 0);
	"feDiffuseLighting" or "feSpecularLighting" =>
		(sr, ok) := pixels(p.sub, e).clip(r);
		if(!ok)
			sr = Rect(r.min, r.min);
		return ref Res(lighting(in(b[0], lin), p, f, e, r, sr), lin, nil, p.taint, 0);
	}
	# one that is not known
	if(len b > 0)
		return ref Res(b[0].d, b[0].lin, nil, 0, 0);
	return ref Res(array[4*w*h] of {* => byte 0}, 0, nil, 0, 0);
}

num2(s: string, dflt: real): real
{
	if(s == nil)
		return dflt;
	return number(s, 1.0, 16.0, dflt);
}

# a colour attribute, "r g b a", as a pixel and w by h of it
flooded(p: ref Prim, name: string, op: real, w, h: int): (array of byte, array of byte)
{
	(c, ok) := numbers(p.get(name));
	if(!ok || len c != 4)
		c = array[] of {0.0, 0.0, 0.0, 255.0};
	op = max(0.0, min(1.0, op));
	a := c[3] / 255.0 * op;
	one := array[] of {byte int (a * 255.0), byte int (c[2] * a), byte int (c[1] * a), byte int (c[0] * a)};
	n := 4 * w * h;
	d := array[n] of byte;
	if(n > 0) {
		d[0:] = one;
		for(k := 4; k < n; k *= 2) {
			m := k;
			if(m > n - k)
				m = n - k;
			d[k:] = d[0:m];
		}
	}
	return (d, one);
}

moved(s: array of byte, w, h, dx, dy: int): array of byte
{
	d := array[len s] of {* => byte 0};
	x0 := 0;
	if(dx > 0)
		x0 = dx;
	x1 := w;
	if(dx < 0)
		x1 = w + dx;
	if(x1 <= x0)
		return d;
	for(y := 0; y < h; y++) {
		sy := y - dy;
		if(sy < 0 || sy >= h)
			continue;
		o := 4 * (sy * w + x0 - dx);
		d[4 * (y * w + x0):] = s[o:o + 4*(x1 - x0)];
	}
	return d;
}

# s drawn onto d
over(d, s: array of byte)
{
	for(i := 0; i < len d; i += 4) {
		a := 255 - int s[i];
		if(a == 0)
			d[i:] = s[i:i+4];
		else
			for(k := 0; k < 4; k++)
				d[i+k] = byte (int s[i+k] + (int d[i+k] * a + 127) / 255);
	}
}

byt(v: real): byte
{
	if(!(v > 0.0))
		return byte 0;
	if(v >= 255.0)
		return byte 255;
	return byte int v;
}

# ---- colours ----

# feColorMatrix's 5 by 4, rows red, green, blue, alpha; nil: nothing changes
matrixof(p: ref Prim): array of real
{
	(v, ok) := numbers(p.get("values"));
	if(!ok)
		return nil;
	case p.get("type") {
	"saturate" =>
		s := 1.0;
		if(len v == 1)
			s = v[0];
		else if(len v > 1)
			return nil;
		return array[] of {
			0.213 + 0.787*s, 0.715 - 0.715*s, 0.072 - 0.072*s, 0.0, 0.0,
			0.213 - 0.213*s, 0.715 + 0.285*s, 0.072 - 0.072*s, 0.0, 0.0,
			0.213 - 0.213*s, 0.715 - 0.715*s, 0.072 + 0.928*s, 0.0, 0.0,
			0.0, 0.0, 0.0, 1.0, 0.0};
	"hueRotate" =>
		a := 0.0;
		if(len v == 1)
			a = v[0] * Math->Pi / 180.0;
		else if(len v > 1)
			return nil;
		c := math->cos(a);
		s := math->sin(a);
		return array[] of {
			0.213 + c*0.787 - s*0.213, 0.715 - c*0.715 - s*0.715, 0.072 - c*0.072 + s*0.928, 0.0, 0.0,
			0.213 - c*0.213 + s*0.143, 0.715 + c*0.285 + s*0.140, 0.072 - c*0.072 - s*0.283, 0.0, 0.0,
			0.213 - c*0.213 - s*0.787, 0.715 - c*0.715 + s*0.715, 0.072 + c*0.928 + s*0.072, 0.0, 0.0,
			0.0, 0.0, 0.0, 1.0, 0.0};
	"luminanceToAlpha" =>
		return array[] of {
			0.0, 0.0, 0.0, 0.0, 0.0,
			0.0, 0.0, 0.0, 0.0, 0.0,
			0.0, 0.0, 0.0, 0.0, 0.0,
			0.2125, 0.7154, 0.0721, 0.0, 0.0};
	}
	if(len v != 20)
		return nil;
	return v;
}

colours(s: array of byte, m: array of real): array of byte
{
	d := array[len s] of byte;
	last := array[4] of {* => byte 0};
	out := array[4] of {* => byte 0};
	first := 1;
	for(i := 0; i < len s; i += 4) {
		if(!first && s[i] == last[0] && s[i+1] == last[1] && s[i+2] == last[2] && s[i+3] == last[3]) {
			d[i:] = out;	# (runs of one colour are most of a page)
			continue;
		}
		first = 0;
		last[0:] = s[i:i+4];
		a := real s[i] / 255.0;
		(cr, cg, cb) := (0.0, 0.0, 0.0);
		if(a > 0.0) {
			n := 1.0 / (a * 255.0);
			cr = real s[i+3] * n;
			cg = real s[i+2] * n;
			cb = real s[i+1] * n;
		}
		na := unit(m[15]*cr + m[16]*cg + m[17]*cb + m[18]*a + m[19]);
		k := na * 255.0;
		out[0] = byt(k);
		out[3] = byt(unit(m[0]*cr + m[1]*cg + m[2]*cb + m[3]*a + m[4]) * k);
		out[2] = byt(unit(m[5]*cr + m[6]*cg + m[7]*cb + m[8]*a + m[9]) * k);
		out[1] = byt(unit(m[10]*cr + m[11]*cg + m[12]*cb + m[13]*a + m[14]) * k);
		d[i:] = out;
	}
	return d;
}

unit(v: real): real
{
	if(!(v > 0.0))
		return 0.0;
	if(v > 1.0)
		return 1.0;
	return v;
}

# feComponentTransfer: a table of each channel's 256 values
transfer(s: array of byte, p: ref Prim): array of byte
{
	t := array[4] of array of byte;	# alpha, blue, green, red
	for(l := p.kids; l != nil; l = tl l) {
		k := hd l;
		c := -1;
		case k.op {
		"feFuncA" =>	c = 0;
		"feFuncB" =>	c = 1;
		"feFuncG" =>	c = 2;
		"feFuncR" =>	c = 3;
		}
		if(c >= 0)
			t[c] = functable(k);
	}
	d := array[len s] of byte;
	for(i := 0; i < len s; i += 4) {
		a := int s[i];
		na := a;
		if(t[0] != nil)
			na = int t[0][a];
		d[i] = byte na;
		for(k := 1; k < 4; k++) {
			c := 0;
			if(a == 255)
				c = int s[i+k];
			else if(a > 0)
				c = unmul(int s[i+k], a);
			if(t[k] != nil)
				c = int t[k][c];
			d[i+k] = byte ((c * na + 127) / 255);
		}
	}
	return d;
}

functable(p: ref Prim): array of byte
{
	t := array[256] of byte;
	(v, ok) := numbers(p.get("tableValues"));
	n := len v;
	if(!ok)
		n = 0;
	ty := p.get("type");
	(slope, icpt) := (num(p, "slope", 1.0), num(p, "intercept", 0.0));
	(amp, exp, off) := (num(p, "amplitude", 1.0), num(p, "exponent", 1.0), num(p, "offset", 0.0));
	for(i := 0; i < 256; i++) {
		c := real i / 255.0;
		case ty {
		"table" =>
			if(n == 1)
				c = v[0];
			else if(n > 1) {
				k := int math->floor(c * real (n - 1));
				if(k >= n - 1)
					c = v[n-1];
				else
					c = v[k] + (c * real (n - 1) - real k) * (v[k+1] - v[k]);
			}
		"discrete" =>
			if(n > 0) {
				k := int math->floor(c * real n);
				if(k > n - 1)
					k = n - 1;
				c = v[k];
			}
		"linear" =>
			c = slope * c + icpt;
		"gamma" =>
			c = amp * math->pow(c, exp) + off;
		* =>
			return nil;
		}
		t[i] = byt(255.0 * c);
	}
	return t;
}

# ---- two inputs ----

composite(a, b: array of byte, op: string, k: array of real): array of byte
{
	d := array[len a] of byte;
	if(op == "arithmetic") {
		k1 := k[0] / 255.0;
		k4 := k[3] * 255.0;
		for(i := 0; i < len a; i += 4) {
			for(c := 0; c < 4; c++) {
				(x, y) := (real a[i+c], real b[i+c]);
				d[i+c] = byt(k1*x*y + k[1]*x + k[2]*y + k4);
				if(c > 0 && d[i+c] > d[i])
					d[i+c] = d[i];	# premultiplied: no colour past its alpha
			}
		}
		return d;
	}
	for(i := 0; i < len a; i += 4) {
		(aa, ba) := (int a[i], int b[i]);
		(fa, fb) := (255, 255 - aa);
		case op {
		"in" =>	(fa, fb) = (ba, 0);
		"out" =>	(fa, fb) = (255 - ba, 0);
		"atop" =>	(fa, fb) = (ba, 255 - aa);
		"xor" =>	(fa, fb) = (255 - ba, 255 - aa);
		"lighter" =>	(fa, fb) = (255, 255);
		}
		for(c := 0; c < 4; c++) {
			v := (int a[i+c] * fa + int b[i+c] * fb + 127) / 255;
			if(v > 255)
				v = 255;
			d[i+c] = byte v;
		}
	}
	return d;
}

# feBlend: a over b, mixed by mode (Compositing 1 §9)
blend(a, b: array of byte, mode: string): array of byte
{
	d := copy(b);
	if(mode == nil || mode == "normal") {
		over(d, a);
		return d;
	}
	if(mode == "plus-lighter") {
		for(j := 0; j < len a; j++)
			d[j] = byte min(255.0, real a[j] + real b[j]);
		return d;
	}
	s := array[3] of real;
	t := array[3] of real;
	q := array[3] of real;
	for(i := 0; i < len a; i += 4) {
		(aa, ba) := (real a[i] / 255.0, real b[i] / 255.0);
		if(a[i] == byte 0)
			continue;
		for(c := 0; c < 3; c++) {
			s[c] = unit(real a[i+3-c] / 255.0 / aa);
			t[c] = 0.0;
			if(ba > 0.0)
				t[c] = unit(real b[i+3-c] / 255.0 / ba);
		}
		case mode {
		"hue" or "saturation" or "color" or "luminosity" =>
			nonsep(mode, s, t, q);
		* =>
			for(c = 0; c < 3; c++)
				q[c] = sep(mode, s[c], t[c]);
		}
		d[i] = byt(255.0 * (aa + ba - aa*ba));
		for(c = 0; c < 3; c++)
			d[i+3-c] = byt(255.0 * ((1.0 - ba)*aa*s[c] + aa*ba*q[c] + (1.0 - aa)*ba*t[c]));
	}
	return d;
}

# s the source, b the backdrop
sep(mode: string, s, b: real): real
{
	case mode {
	"multiply" =>	return s * b;
	"screen" =>	return s + b - s*b;
	"overlay" =>	return sep("hard-light", b, s);
	"darken" =>	return min(s, b);
	"lighten" =>	return max(s, b);
	"color-dodge" =>
		if(b == 0.0)
			return 0.0;
		if(s >= 1.0)
			return 1.0;
		return min(1.0, b / (1.0 - s));
	"color-burn" =>
		if(b >= 1.0)
			return 1.0;
		if(s <= 0.0)
			return 0.0;
		return 1.0 - min(1.0, (1.0 - b) / s);
	"hard-light" =>
		if(s <= 0.5)
			return 2.0 * s * b;
		s = 2.0*s - 1.0;
		return s + b - s*b;
	"soft-light" =>
		if(s <= 0.5)
			return b - (1.0 - 2.0*s) * b * (1.0 - b);
		g := math->sqrt(b);
		if(b <= 0.25)
			g = ((16.0*b - 12.0)*b + 4.0)*b;
		return b + (2.0*s - 1.0) * (g - b);
	"difference" =>	return max(s, b) - min(s, b);
	"exclusion" =>	return s + b - 2.0*s*b;
	}
	return s;
}

lum(c: array of real): real
{
	return 0.3*c[0] + 0.59*c[1] + 0.11*c[2];
}

sat(c: array of real): real
{
	return max(c[0], max(c[1], c[2])) - min(c[0], min(c[1], c[2]));
}

nonsep(mode: string, s, b, q: array of real)
{
	c := array[] of {b[0], b[1], b[2]};
	l := lum(b);
	case mode {
	"hue" =>
		c = setsat(s, sat(b));
	"saturation" =>
		c = setsat(b, sat(s));
	"color" =>
		c = array[] of {s[0], s[1], s[2]};
	"luminosity" =>
		l = lum(s);
	}
	dl := l - lum(c);
	for(i := 0; i < 3; i++)
		c[i] += dl;
	n := min(c[0], min(c[1], c[2]));
	x := max(c[0], max(c[1], c[2]));
	for(i = 0; i < 3; i++) {
		if(n < 0.0)
			c[i] = l + (c[i] - l) * l / (l - n);
		if(x > 1.0)
			c[i] = l + (c[i] - l) * (1.0 - l) / (x - l);
		q[i] = c[i];
	}
}

setsat(c: array of real, s: real): array of real
{
	n := min(c[0], min(c[1], c[2]));
	x := max(c[0], max(c[1], c[2]));
	r := array[3] of {* => 0.0};
	if(x > n)
		for(i := 0; i < 3; i++)
			r[i] = (c[i] - n) * s / (x - n);
	return r;
}

# ---- neighbours ----

# the largest or least of each channel within rx and ry: each way by
# itself, runs kept in a queue of what may yet be the answer
morphology(s: array of byte, w, h, rx, ry, dilate: int): array of byte
{
	d := s;
	if(rx > 0)
		d = extremes(d, w, h, 4, 4*w, rx, dilate);
	if(ry > 0)
		d = extremes(d, h, w, 4*w, 4, ry, dilate);
	return d;
}

# n along by step, m lines by line
extremes(s: array of byte, n, m, step, line, r, dilate: int): array of byte
{
	d := array[len s] of byte;
	q := array[n + 1] of int;
	v := array[n + 1] of int;
	flip := 255;
	if(dilate)
		flip = 0;
	for(j := 0; j < m; j++)
		for(c := 0; c < 4; c++) {
			o := j * line + c;
			(a, b) := (0, 0);	# the queue: q[a:b], falling
			for(i := 0; i < n + r; i++) {
				# (nothing past the edges: what is out there is
				# transparent, which only an erosion sees)
				x := flip;
				if(i < n)
					x = int s[o + i*step] ^ flip;
				if(i < n || !dilate) {
					while(b > a && v[b-1] <= x)
						b--;
					if(b >= len q) {	# (moved down when full)
						for(k := a; k < b; k++) {
							q[k-a] = q[k];
							v[k-a] = v[k];
						}
						b -= a;
						a = 0;
						if(b >= len q)
							b = len q - 1;
					}
					q[b] = i;
					v[b++] = x;
				}
				at := i - r;
				if(at < 0)
					continue;
				while(a < b && q[a] < at - r)
					a++;
				x = 0;
				if(a < b)
					x = v[a];
				if(!dilate && at - r < 0)
					x = 255;
				d[o + at*step] = byte (x ^ flip);
			}
		}
	return d;
}

channel(s: string): int
{
	case s {
	"R" =>	return 3;
	"G" =>	return 2;
	"B" =>	return 1;
	}
	return 0;
}

displace(s, m: array of byte, w, h: int, sx, sy: real, xc, yc: string): array of byte
{
	d := array[len s] of {* => byte 0};
	(cx, cy) := (channel(xc), channel(yc));
	o := 0;
	for(y := 0; y < h; y++)
		for(x := 0; x < w; x++) {
			a := int m[o];
			(u, v) := (int m[o+cx], int m[o+cy]);
			if(a > 0 && a < 255) {
				if(cx)
					u = unmul(u, a);
				if(cy)
					v = unmul(v, a);
			}
			fx := x + near(sx * (real u / 255.0 - 0.5));
			fy := y + near(sy * (real v / 255.0 - 0.5));
			if(fx >= 0 && fx < w && fy >= 0 && fy < h) {
				q := 4 * (fy * w + fx);
				d[o:] = s[q:q+4];
			}
			o += 4;
		}
	return d;
}

# t, over the region r, again and again
tiled(s: array of byte, t, r: Rect): array of byte
{
	(w, h) := (r.dx(), r.dy());
	d := array[len s] of {* => byte 0};
	(tw, th) := (t.dx(), t.dy());
	if(tw <= 0 || th <= 0)
		return d;
	(ox, oy) := (t.min.x - r.min.x, t.min.y - r.min.y);
	xs := array[w] of int;
	for(x := 0; x < w; x++) {
		k := (x - ox) % tw;
		if(k < 0)
			k += tw;
		xs[x] = k + ox;
	}
	for(y := 0; y < h; y++) {
		k := (y - oy) % th;
		if(k < 0)
			k += th;
		k += oy;
		if(k < 0 || k >= h)
			continue;
		o := 4 * y * w;
		for(x = 0; x < w; x++) {
			if((fx := xs[x]) >= 0 && fx < w) {
				q := 4 * (k * w + fx);
				d[o:] = s[q:q+4];
			}
			o += 4;
		}
	}
	return d;
}

convolve(s: array of byte, p: ref Prim, w, h: int): array of byte
{
	(rox, roy) := pair(p, "order", 3.0);
	(ox, oy) := (int rox, int roy);
	if(real ox != rox || real oy != roy || ox < 1 || oy < 1 || ox > 64 || oy > 64)
		return nil;
	(k, ok) := numbers(p.get("kernelMatrix"));
	if(!ok || len k != ox * oy)
		return nil;
	sum := 0.0;
	for(i := 0; i < len k; i++)
		sum += k[i];
	if(sum == 0.0)
		sum = 1.0;
	div := num(p, "divisor", 0.0);
	if(div == 0.0)
		div = sum;
	bias := num(p, "bias", 0.0) * 255.0;
	tx := int num(p, "targetX", real (ox / 2));
	ty := int num(p, "targetY", real (oy / 2));
	if(tx < 0 || tx >= ox || ty < 0 || ty >= oy)
		return nil;
	keep := p.get("preserveAlpha") == "true";
	edge := Eduplicate;
	case p.get("edgeMode") {
	"wrap" =>	edge = Ewrap;
	"none" =>	edge = Enone;
	}
	src := s;
	if(keep) {
		# the colours without their alpha
		src = array[len s] of byte;
		for(i = 0; i < len s; i += 4) {
			a := int s[i];
			src[i] = s[i];
			for(c := 1; c < 4; c++)
				if(a > 0)
					src[i+c] = byte unmul(int s[i+c], a);
				else
					src[i+c] = byte 0;
		}
	}
	d := array[len s] of byte;
	o := 0;
	t := array[4] of real;
	for(y := 0; y < h; y++)
		for(x := 0; x < w; x++) {
			for(c := 0; c < 4; c++)
				t[c] = 0.0;
			for(j := 0; j < oy; j++) {
				sy := edgeat(y - ty + j, h, edge);
				if(sy < 0)
					continue;
				for(i = 0; i < ox; i++) {
					sx := edgeat(x - tx + i, w, edge);
					if(sx < 0)
						continue;
					f := k[(oy - 1 - j) * ox + ox - 1 - i];
					if(f == 0.0)
						continue;
					q := 4 * (sy * w + sx);
					t[0] += f * real src[q];
					t[1] += f * real src[q+1];
					t[2] += f * real src[q+2];
					t[3] += f * real src[q+3];
				}
			}
			if(keep) {
				d[o] = s[o];
				for(c = 1; c < 4; c++)
					d[o+c] = byte ((int byt(t[c] / div + bias) * int s[o] + 127) / 255);
			} else {
				d[o] = byt(t[0] / div + bias);
				ab := bias * real d[o] / 255.0;
				if(bias != 0.0)
					ab = bias;
				for(c = 1; c < 4; c++) {
					d[o+c] = byt(t[c] / div + ab);
					if(d[o+c] > d[o])
						d[o+c] = d[o];
				}
			}
			o += 4;
		}
	return d;
}

edgeat(i, n, edge: int): int
{
	if(i >= 0 && i < n)
		return i;
	case edge {
	Eduplicate =>
		if(i < 0)
			return 0;
		return n - 1;
	Ewrap =>
		i %= n;
		if(i < 0)
			i += n;
		return i;
	Emirror =>
		i %= 2 * n;
		if(i < 0)
			i += 2 * n;
		if(i >= n)
			i = 2*n - 1 - i;
		return i;
	}
	return -1;
}

# ---- blur ----

blur(d: array of byte, w, h: int, sx, sy: real, edge: int)
{
	if(w <= 0 || h <= 0)
		return;
	if(sx > 0.0)
		blurlines(d, w, h, 4, 4*w, sx, edge);
	if(sy > 0.0)
		blurlines(d, h, w, 4*w, 4, sy, edge);
}

# m lines of n pixels blurred along: a small deviation by its own
# weights, a larger by three box averages (Filter Effects 1 §15.24)
blurlines(d: array of byte, n, m, step, line: int, sigma: real, edge: int)
{
	if(sigma > MAXSIGMA)
		sigma = MAXSIGMA;
	pad, bd: int;
	k: array of int;
	if(sigma < 2.0) {
		pad = int math->ceil(3.0 * sigma);
		g := array[pad + 1] of real;
		sum := 0.0;
		for(i := 0; i <= pad; i++) {
			g[i] = math->exp(-real (i*i) / (2.0*sigma*sigma));
			sum += g[i];
			if(i > 0)
				sum += g[i];
		}
		k = array[pad + 1] of int;
		t := 0;
		for(i = 1; i <= pad; i++) {
			k[i] = int (65536.0 * g[i] / sum);
			t += 2 * k[i];
		}
		k[0] = 65536 - t;
	} else {
		bd = int math->floor(sigma * 3.0 * math->sqrt(2.0 * Math->Pi) / 4.0 + 0.5);
		pad = 3 * bd / 2 + 2;
	}
	at := array[n + 2*pad] of int;	# where each of a padded line comes from
	for(i := 0; i < len at; i++)
		at[i] = edgeat(i - pad, n, edge);
	a := array[n + 2*pad] of int;
	b := array[n + 2*pad] of int;
	for(j := 0; j < m; j++)
		for(c := 0; c < 4; c++) {
			o := j * line + c;
			same := 1;	# (a line of one value everywhere, its surroundings too, stays)
			for(i = 0; i < len at; i++) {
				q := at[i];
				if(q >= 0)
					a[i] = int d[o + q*step];
				else
					a[i] = 0;
				if(a[i] != a[0])
					same = 0;
			}
			if(same)
				continue;
			if(k != nil) {
				for(i = 0; i < n; i++) {
					p := i + pad;
					t := a[p] * k[0] + 32768;
					for(x := 1; x <= pad; x++)
						t += (a[p-x] + a[p+x]) * k[x];
					d[o + i*step] = byte (t >> 16);
				}
				continue;
			}
			for(i = 0; i < len a; i++)
				a[i] <<= 8;
			if(bd & 1) {
				box(a, b, bd/2, bd/2);
				box(b, a, bd/2, bd/2);
				box(a, b, bd/2, bd/2);
			} else {
				box(a, b, bd/2, bd/2 - 1);
				box(b, a, bd/2 - 1, bd/2);
				box(a, b, bd/2, bd/2);
			}
			for(i = 0; i < n; i++)
				d[o + i*step] = byte ((b[i + pad] + 128) >> 8);
		}
}

# each of b the mean of a from l before it to r after
box(a, b: array of int, l, r: int)
{
	n := len a;
	w := l + r + 1;
	t := big 0;
	for(i := 0; i < r && i < n; i++)
		t += big a[i];
	hw := big (w / 2);
	bw := big w;
	for(i = 0; i < n; i++) {
		if(i + r < n)
			t += big a[i + r];
		b[i] = int ((t + hw) / bw);
		if(i - l >= 0)
			t -= big a[i - l];
	}
}

# ---- light ----

Light: adt {
	kind:	int;	# 0 distant, 1 point, 2 spot; -1 none
	x, y, z:	real;	# where it is, or the way to it
	sx, sy, sz:	real;	# the way a spot points
	exp:	real;
	cone:	real;	# the cosine of its limit; -2 none
};

light(p: ref Prim, f: ref Filter, e: ref Env): ref Light
{
	l := ref Light(-1, 0.0, 0.0, 1.0, 0.0, 0.0, -1.0, 1.0, -2.0);
	for(k := p.kids; k != nil; k = tl k) {
		q := hd k;
		case q.op {
		"feDistantLight" =>
			az := num(q, "azimuth", 0.0) * Math->Pi / 180.0;
			el := num(q, "elevation", 0.0) * Math->Pi / 180.0;
			l.kind = 0;
			(l.x, l.y, l.z) = (math->cos(az)*math->cos(el), math->sin(az)*math->cos(el), math->sin(el));
			return l;
		"fePointLight" or "feSpotLight" =>
			l.kind = 1;
			(l.x, l.y, l.z) = place(num(q, "x", 0.0), num(q, "y", 0.0), num(q, "z", 0.0), f, e);
			if(q.op == "feSpotLight") {
				l.kind = 2;
				(x, y, z) := place(num(q, "pointsAtX", 0.0), num(q, "pointsAtY", 0.0), num(q, "pointsAtZ", 0.0), f, e);
				(l.sx, l.sy, l.sz) = normal(x - l.x, y - l.y, z - l.z);
				l.exp = num(q, "specularExponent", 1.0);
				if((c := num(q, "limitingConeAngle", 1e30)) != 1e30)
					l.cone = math->cos(math->fabs(c) * Math->Pi / 180.0);
			}
			return l;
		}
	}
	return l;
}

place(x, y, z: real, f: ref Filter, e: ref Env): (real, real, real)
{
	(sx, sy) := scales(e);
	k := math->sqrt((sx*sx + sy*sy) / 2.0);
	if(f.el != nil && obb(f.el.get("primitiveUnits"))) {
		(bw, bh) := (e.box[2] - e.box[0], e.box[3] - e.box[1]);
		x = e.box[0] + x*bw;
		y = e.box[1] + y*bh;
		z *= math->sqrt((bw*bw + bh*bh) / 2.0);
	}
	m := e.m;
	return (m[0]*x + m[2]*y + m[4], m[1]*x + m[3]*y + m[5], z*k);
}

normal(x, y, z: real): (real, real, real)
{
	n := math->sqrt(x*x + y*y + z*z);
	if(n == 0.0)
		return (0.0, 0.0, 0.0);
	return (x/n, y/n, z/n);
}

# the alpha of s a surface lit (§9.16, §9.22), over sr of the region r
lighting(s: array of byte, p: ref Prim, f: ref Filter, e: ref Env, r, sr: Rect): array of byte
{
	d := array[len s] of {* => byte 0};
	spec := p.op == "feSpecularLighting";
	ss := num(p, "surfaceScale", 1.0) / 255.0;
	kd := num(p, "diffuseConstant", 1.0);
	ks := num(p, "specularConstant", 1.0);
	se := num(p, "specularExponent", 1.0);
	(nil, c) := flooded(p, "lighting-color", 1.0, 0, 0);
	if(p.get("lighting-color") == nil)
		c = array[] of {byte 255, byte 255, byte 255, byte 255};
	if(p.linear)
		c = in(ref Res(c, 0, nil, 0, 0), 1);
	(cb, cg, cr) := (real c[1], real c[2], real c[3]);
	l := light(p, f, e);
	if(l.kind < 0 || kd < 0.0 || ks < 0.0) {
		# no light: black, and opaque if it is diffused
		if(!spec)
			for(i := 0; i < len d; i += 4)
				d[i] = byte 255;
		return d;
	}
	w := r.dx();
	(x0, y0, x1, y1) := (sr.min.x - r.min.x, sr.min.y - r.min.y, sr.max.x - r.min.x, sr.max.y - r.min.y);
	for(y := y0; y < y1; y++) {
		yu := y - 1;
		if(yu < y0)
			yu = y0;
		yd := y + 1;
		if(yd >= y1)
			yd = y1 - 1;
		for(x := x0; x < x1; x++) {
			xl := x - 1;
			if(xl < x0)
				xl = x0;
			xr := x + 1;
			if(xr >= x1)
				xr = x1 - 1;
			q := 4 * (y * w + x);
			(nx, ny) := (0.0, 0.0);
			if(xr > xl) {
				t := 2 * (int s[4*(y*w + xr)] - int s[4*(y*w + xl)]);
				n := 2;
				if(yu < y) {
					t += int s[4*(yu*w + xr)] - int s[4*(yu*w + xl)];
					n++;
				}
				if(yd > y) {
					t += int s[4*(yd*w + xr)] - int s[4*(yd*w + xl)];
					n++;
				}
				nx = -ss * 2.0 * real t / real (n * (xr - xl));
			}
			if(yd > yu) {
				t := 2 * (int s[4*(yd*w + x)] - int s[4*(yu*w + x)]);
				n := 2;
				if(xl < x) {
					t += int s[4*(yd*w + xl)] - int s[4*(yu*w + xl)];
					n++;
				}
				if(xr > x) {
					t += int s[4*(yd*w + xr)] - int s[4*(yu*w + xr)];
					n++;
				}
				ny = -ss * 2.0 * real t / real (n * (yd - yu));
			}
			nz := 1.0;
			if(nx != 0.0 || ny != 0.0)
				(nx, ny, nz) = normal(nx, ny, 1.0);
			(lx, ly, lz) := (l.x, l.y, l.z);
			k := 1.0;
			if(l.kind > 0) {
				(lx, ly, lz) = normal(l.x - real (r.min.x + x) - 0.5, l.y - real (r.min.y + y) - 0.5, l.z - ss * real s[q]);
				if(l.kind == 2) {
					a := -(lx*l.sx + ly*l.sy + lz*l.sz);
					if(a <= 0.0 || a < l.cone)
						k = 0.0;
					else
						k = math->pow(a, l.exp);
				}
			}
			if(spec) {
				(hx, hy, hz) := normal(lx, ly, lz + 1.0);
				g := nx*hx + ny*hy + nz*hz;
				if(g <= 0.0)
					k = 0.0;
				else
					k *= ks * math->pow(g, se);
				(vr, vg, vb) := (min(255.0, k*cr), min(255.0, k*cg), min(255.0, k*cb));
				d[q] = byt(max(vr, max(vg, vb)));
				d[q+1] = byt(vb);
				d[q+2] = byt(vg);
				d[q+3] = byt(vr);
			} else {
				k *= kd * (nx*lx + ny*ly + nz*lz);
				d[q] = byte 255;
				d[q+1] = byt(k*cb);
				d[q+2] = byt(k*cg);
				d[q+3] = byt(k*cr);
			}
		}
	}
	return d;
}

# ---- turbulence: the specification's own program (§9.23) ----

Bsize: con 16r100;
Bm: con 16rFF;
Perlin: con 16r1000;

lattice: array of int;
grads: array of array of real;	# by channel, x and y in turn
noiseseed := -1;

random(s: int): int
{
	r := 16807 * (s % 127773) - 2836 * (s / 127773);
	if(r <= 0)
		r += 2147483647;
	return r;
}

seednoise(seed: int)
{
	if(noiseseed == seed && lattice != nil)
		return;
	s := seed;
	if(s <= 0)
		s = -(s % 2147483646) + 1;
	if(s > 2147483646)
		s = 2147483646;
	n := Bsize + Bsize + 2;
	lattice = array[n] of int;
	grads = array[4] of array of real;
	for(k := 0; k < 4; k++) {
		g := array[2*n] of real;
		for(i := 0; i < Bsize; i++) {
			lattice[i] = i;
			for(j := 0; j < 2; j++) {
				s = random(s);
				g[2*i+j] = real ((s % (Bsize + Bsize)) - Bsize) / real Bsize;
			}
			q := math->sqrt(g[2*i]*g[2*i] + g[2*i+1]*g[2*i+1]);
			if(q > 0.0) {
				g[2*i] /= q;
				g[2*i+1] /= q;
			}
		}
		grads[k] = g;
	}
	for(i := Bsize - 1; i > 0; i--) {
		t := lattice[i];
		s = random(s);
		j := s % Bsize;
		lattice[i] = lattice[j];
		lattice[j] = t;
	}
	for(i = 0; i < Bsize + 2; i++) {
		lattice[Bsize+i] = lattice[i];
		for(k = 0; k < 4; k++) {
			grads[k][2*(Bsize+i)] = grads[k][2*i];
			grads[k][2*(Bsize+i)+1] = grads[k][2*i+1];
		}
	}
	noiseseed = seed;
}

# stitched: the lattice's width and height and where it wraps, 0 for none
noise2(g: array of real, vx, vy: real, sw, sh, wx, wy: int): real
{
	t := vx + real Perlin;
	fx := math->floor(t);
	bx0 := int fx;
	bx1 := bx0 + 1;
	rx0 := t - fx;
	rx1 := rx0 - 1.0;
	t = vy + real Perlin;
	fy := math->floor(t);
	by0 := int fy;
	by1 := by0 + 1;
	ry0 := t - fy;
	ry1 := ry0 - 1.0;
	if(sw > 0) {
		if(bx0 >= wx) bx0 -= sw;
		if(bx1 >= wx) bx1 -= sw;
		if(by0 >= wy) by0 -= sh;
		if(by1 >= wy) by1 -= sh;
	}
	bx0 &= Bm;
	bx1 &= Bm;
	by0 &= Bm;
	by1 &= Bm;
	i := lattice[bx0];
	j := lattice[bx1];
	b00 := 2 * lattice[i + by0];
	b10 := 2 * lattice[j + by0];
	b01 := 2 * lattice[i + by1];
	b11 := 2 * lattice[j + by1];
	x := rx0 * rx0 * (3.0 - 2.0 * rx0);
	y := ry0 * ry0 * (3.0 - 2.0 * ry0);
	u := rx0 * g[b00] + ry0 * g[b00+1];
	v := rx1 * g[b10] + ry0 * g[b10+1];
	a := u + x * (v - u);
	u = rx0 * g[b01] + ry1 * g[b01+1];
	v = rx1 * g[b11] + ry1 * g[b11+1];
	b := u + x * (v - u);
	return a + y * (b - a);
}

turbulence(p: ref Prim, e: ref Env, r: Rect): array of byte
{
	(w, h) := (r.dx(), r.dy());
	d := array[4*w*h] of byte;
	(fx, fy) := pair(p, "baseFrequency", 0.0);
	if(fx < 0.0 || fy < 0.0)
		(fx, fy) = (0.0, 0.0);
	oct := int num(p, "numOctaves", 1.0);
	if(oct > 9)
		oct = 9;	# (finer than a byte shows)
	fract := p.get("type") == "fractalNoise";
	seednoise(int math->floor(num(p, "seed", 0.0) + 0.5));
	s := p.sub;
	(sw0, sh0) := (0, 0);
	(tw, th) := (s[2] - s[0], s[3] - s[1]);
	stitch := p.get("stitchTiles") == "stitch" && tw > 0.0 && th > 0.0;
	if(stitch) {
		if(fx != 0.0)
			fx = whole(fx, tw);
		if(fy != 0.0)
			fy = whole(fy, th);
		sw0 = int (tw * fx);
		sh0 = int (th * fy);
	}
	m := e.m;
	det := m[0]*m[3] - m[1]*m[2];
	if(det == 0.0)
		det = 1.0;
	o := 0;
	for(y := 0; y < h; y++)
		for(x := 0; x < w; x++) {
			px := real (r.min.x + x) - m[4];
			py := real (r.min.y + y) - m[5];
			ux := (m[3]*px - m[2]*py) / det;
			uy := (m[0]*py - m[1]*px) / det;
			a := 0.0;
			for(c := 3; c >= 0; c--) {
				(vx, vy) := (ux * fx, uy * fy);
				if(stitch)
					(vx, vy) = ((ux - s[0]) * fx, (uy - s[1]) * fy);
				(sw, sh) := (sw0, sh0);
				sum := 0.0;
				ratio := 1.0;
				for(i := 0; i < oct; i++) {
					n := noise2(grads[c], vx, vy, sw, sh, sw + Perlin, sh + Perlin);
					if(!fract && n < 0.0)
						n = -n;
					sum += n / ratio;
					vx *= 2.0;
					vy *= 2.0;
					ratio *= 2.0;
					sw *= 2;
					sh *= 2;
				}
				if(fract)
					sum = (sum + 1.0) / 2.0;
				sum = unit(sum);
				if(c == 3) {
					a = sum;
					d[o] = byt(255.0 * a);
				} else
					d[o + 3 - c] = byt(255.0 * sum * a);
			}
			o += 4;
		}
	return d;
}

# the frequency nearest f that goes into a side a whole number of times
whole(f, side: real): real
{
	lo := math->floor(side * f) / side;
	hi := math->ceil(side * f) / side;
	if(lo > 0.0 && f / lo < hi / f)
		return lo;
	return hi;
}
