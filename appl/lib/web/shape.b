implement Shape;

# Basic shapes: see shape.m.

include "sys.m";
include "draw.m";
	draw: Draw;
	Path: import draw;
include "math.m";
	math: Math;
include "web/dom.m";
include "web/css.m";
include "web/style.m";
	style: Style;
	Len, Bshape, Shcmd: import style;
include "web/shape.m";

K: con 0.5522847498;	# cubic approximation of a quarter circle

init(st: Style)
{
	if(draw == nil) {
		draw = load Draw Draw->PATH;
		math = load Math Math->PATH;
	}
	style = st;
}

Outline.new(): ref Outline
{
	return ref Outline(array[16] of byte, 0, array[64] of real, 0);
}

add(o: ref Outline, op, nv: int)
{
	if(o.n >= len o.op) {
		b := array[2 * len o.op] of byte;
		b[0:] = o.op;
		o.op = b;
	}
	if(o.nv + nv > len o.v) {
		v := array[2 * len o.v] of real;
		v[0:] = o.v;
		o.v = v;
	}
	o.op[o.n++] = byte op;
	o.nv += nv;
}

Outline.move(o: self ref Outline, x, y: real)
{
	k := o.nv;
	add(o, 'm', 2);
	o.v[k] = x;
	o.v[k+1] = y;
}

Outline.line(o: self ref Outline, x, y: real)
{
	k := o.nv;
	add(o, 'l', 2);
	o.v[k] = x;
	o.v[k+1] = y;
}

Outline.curve(o: self ref Outline, x1, y1, x2, y2, x, y: real)
{
	k := o.nv;
	add(o, 'c', 6);
	o.v[k:] = array[] of {x1, y1, x2, y2, x, y};
}

Outline.quad(o: self ref Outline, x1, y1, x, y: real)
{
	(x0, y0) := o.at();
	o.curve(x0 + (x1 - x0)*2.0/3.0, y0 + (y1 - y0)*2.0/3.0, x + (x1 - x)*2.0/3.0, y + (y1 - y)*2.0/3.0, x, y);
}

Outline.close(o: self ref Outline)
{
	if(o.n > 0 && int o.op[o.n-1] != 'z')
		add(o, 'z', 0);
}

# the last point given (after a close, the caller knows where it is)
Outline.at(o: self ref Outline): (real, real)
{
	if(o.nv < 2)
		return (0.0, 0.0);
	return (o.v[o.nv-2], o.v[o.nv-1]);
}

Outline.ellipse(o: self ref Outline, cx, cy, rx, ry: real)
{
	o.move(cx + rx, cy);
	o.curve(cx + rx, cy + ry*K, cx + rx*K, cy + ry, cx, cy + ry);
	o.curve(cx - rx*K, cy + ry, cx - rx, cy + ry*K, cx - rx, cy);
	o.curve(cx - rx, cy - ry*K, cx - rx*K, cy - ry, cx, cy - ry);
	o.curve(cx + rx*K, cy - ry, cx + rx, cy - ry*K, cx + rx, cy);
	o.close();
}

fmin(a, b: real): real
{
	if(a < b)
		return a;
	return b;
}

fmax(a, b: real): real
{
	if(a > b)
		return a;
	return b;
}

Outline.rrect(o: self ref Outline, x0, y0, x1, y1: real, r: array of real)
{
	(w, h) := (x1 - x0, y1 - y0);
	q := array[8] of {* => 0.0};
	if(r != nil) {
		f := 1.0;
		for(i := 0; i < 8; i++)
			q[i] = fmax(0.0, r[i]);
		for(i = 0; i < 4; i++) {	# a corner of one radius 0 is square
			if(q[i] == 0.0 || q[i+4] == 0.0)
				q[i] = q[i+4] = 0.0;
		}
		if(q[0] + q[1] > w)
			f = fmin(f, w / (q[0] + q[1]));
		if(q[3] + q[2] > w)
			f = fmin(f, w / (q[3] + q[2]));
		if(q[4] + q[7] > h)
			f = fmin(f, h / (q[4] + q[7]));
		if(q[5] + q[6] > h)
			f = fmin(f, h / (q[5] + q[6]));
		for(i = 0; i < 8; i++)
			q[i] *= f;
	}
	o.move(x0 + q[0], y0);
	o.line(x1 - q[1], y0);
	if(q[1] > 0.0)
		o.curve(x1 - q[1] + q[1]*K, y0, x1, y0 + q[5] - q[5]*K, x1, y0 + q[5]);
	o.line(x1, y1 - q[6]);
	if(q[2] > 0.0)
		o.curve(x1, y1 - q[6] + q[6]*K, x1 - q[2] + q[2]*K, y1, x1 - q[2], y1);
	o.line(x0 + q[3], y1);
	if(q[3] > 0.0)
		o.curve(x0 + q[3] - q[3]*K, y1, x0, y1 - q[7] + q[7]*K, x0, y1 - q[7]);
	o.line(x0, y0 + q[4]);
	if(q[0] > 0.0)
		o.curve(x0, y0 + q[4] - q[4]*K, x0 + q[0] - q[0]*K, y0, x0 + q[0], y0);
	o.close();
}

# SVG 2 §B.2.4: from the endpoints to the centre, then a cubic for each
# quarter turn or less
Outline.arc(o: self ref Outline, rx, ry, angle: real, large, sweep: int, x, y: real)
{
	(x0, y0) := o.at();
	rx = math->fabs(rx);
	ry = math->fabs(ry);
	if(x0 == x && y0 == y)
		return;
	if(rx == 0.0 || ry == 0.0) {
		o.line(x, y);
		return;
	}
	phi := angle * Math->Pi / 180.0;
	(c, s) := (math->cos(phi), math->sin(phi));
	(dx, dy) := ((x0 - x)/2.0, (y0 - y)/2.0);
	(px, py) := (c*dx + s*dy, c*dy - s*dx);
	lam := px*px/(rx*rx) + py*py/(ry*ry);
	if(lam > 1.0) {
		q := math->sqrt(lam);
		rx *= q;
		ry *= q;
	}
	num := rx*rx*ry*ry - rx*rx*py*py - ry*ry*px*px;
	f := 0.0;
	if(num > 0.0)
		f = math->sqrt(num / (rx*rx*py*py + ry*ry*px*px));
	if(large == sweep)
		f = -f;
	(ux, uy) := (f*rx*py/ry, -f*ry*px/rx);
	cx := c*ux - s*uy + (x0 + x)/2.0;
	cy := s*ux + c*uy + (y0 + y)/2.0;
	t0 := math->atan2((py - uy)/ry, (px - ux)/rx);
	t1 := math->atan2((-py - uy)/ry, (-px - ux)/rx);
	d := t1 - t0;
	if(sweep && d < 0.0)
		d += 2.0*Math->Pi;
	else if(!sweep && d > 0.0)
		d -= 2.0*Math->Pi;
	n := int math->ceil(math->fabs(d)/(Math->Pi/2.0) - 1e-9);
	if(n < 1)
		n = 1;
	d /= real n;
	k := 4.0/3.0*math->tan(d/4.0);
	for(i := 0; i < n; i++) {
		(a, b) := (t0 + real i*d, t0 + real (i+1)*d);
		(ca, sa, cb, sb) := (math->cos(a), math->sin(a), math->cos(b), math->sin(b));
		p := array[] of {ca - k*sa, sa + k*ca, cb + k*sb, sb - k*cb, cb, sb};
		for(j := 0; j < 6; j += 2) {
			(ex, ey) := (rx*p[j], ry*p[j+1]);
			p[j] = c*ex - s*ey + cx;
			p[j+1] = s*ex + c*ey + cy;
		}
		if(i == n-1)
			(p[4], p[5]) = (x, y);
		o.curve(p[0], p[1], p[2], p[3], p[4], p[5]);
	}
}

Outline.map(o: self ref Outline, m: array of real): ref Outline
{
	v := array[o.nv] of real;
	for(i := 0; i < o.nv; i += 2) {
		(x, y) := (o.v[i], o.v[i+1]);
		v[i] = m[0]*x + m[2]*y + m[4];
		v[i+1] = m[1]*x + m[3]*y + m[5];
	}
	return ref Outline(o.op[0:o.n], o.n, v, o.nv);
}

# what the draw device's fixed point holds, with room to spare
bound(x: real): real
{
	if(x > 1e6)
		return 1e6;
	if(!(x > -1e6))	# a NaN too (calc(0px/0))
		return -1e6;
	return x;
}

Outline.path(o: self ref Outline, dx, dy: real): ref Draw->Path
{
	p := Path.new();
	q := array[6] of real;
	k := 0;
	for(i := 0; i < o.n; i++) {
		n := points(int o.op[i]);
		for(j := 0; j < n; j += 2) {
			q[j] = bound(o.v[k+j] + dx);
			q[j+1] = bound(o.v[k+j+1] + dy);
		}
		k += n;
		case int o.op[i] {
		'm' =>	p.moveto(q[0], q[1]);
		'l' =>	p.lineto(q[0], q[1]);
		'c' =>	p.curveto(q[0], q[1], q[2], q[3], q[4], q[5]);
		'z' =>	p.close();
		}
	}
	return p;
}

points(op: int): int
{
	case op {
	'm' or 'l' =>	return 2;
	'c' =>	return 6;
	}
	return 0;
}

Curvesteps: con 64;

Outline.flat(o: self ref Outline): list of array of real
{
	r: list of array of real;
	cur := array[2 * (o.n * Curvesteps + 1)] of real;
	n := 0;
	k := 0;
	(sx, sy) := (0.0, 0.0);
	for(i := 0; i < o.n; i++) {
		op := int o.op[i];
		if(op == 'm' || op == 'z') {
			if(n > 2)
				r = copy(cur, n) :: r;
			n = 0;
			if(op == 'm')
				(sx, sy) = (o.v[k], o.v[k+1]);
			cur[n++] = sx;
			cur[n++] = sy;
			k += points(op);
			continue;
		}
		if(n == 0) {
			cur[n++] = sx;
			cur[n++] = sy;
		}
		if(op == 'l') {
			cur[n++] = o.v[k];
			cur[n++] = o.v[k+1];
		} else {
			(x0, y0) := (cur[n-2], cur[n-1]);
			for(j := 1; j <= Curvesteps; j++) {
				t := real j / real Curvesteps;
				u := 1.0 - t;
				(a, b, c, d) := (u*u*u, 3.0*u*u*t, 3.0*u*t*t, t*t*t);
				cur[n++] = a*x0 + b*o.v[k] + c*o.v[k+2] + d*o.v[k+4];
				cur[n++] = a*y0 + b*o.v[k+1] + c*o.v[k+3] + d*o.v[k+5];
			}
		}
		k += points(op);
	}
	if(n > 2)
		r = copy(cur, n) :: r;
	return r;
}

copy(a: array of real, n: int): array of real
{
	b := array[n] of real;
	b[0:] = a[0:n];
	return b;
}

along(o: ref Outline, dist: Len): (real, real, real)
{
	n := 0;
	for(i := 0; i < o.n; i++)
		case int o.op[i] {
		'l' or 'z' =>	n++;
		'c' =>	n += Curvesteps;
		}
	seg := array[n] of array of real;	# x0 y0 x1 y1, the way at each end, its length
	n = 0;
	k := 0;
	total := 0.0;
	(x, y, sx, sy) := (0.0, 0.0, 0.0, 0.0);
	if(o.nv >= 2)
		(x, y) = (o.v[0], o.v[1]);
	(fx, fy) := (x, y);
	for(i = 0; i < o.n; i++) {
		op := int o.op[i];
		case op {
		'm' =>
			(x, y) = (sx, sy) = (o.v[k], o.v[k+1]);
		'l' or 'z' =>
			(ex, ey) := (sx, sy);
			if(op == 'l')
				(ex, ey) = (o.v[k], o.v[k+1]);
			d := math->hypot(ex - x, ey - y);
			if(d > 0.0) {
				a := math->atan2(ey - y, ex - x);
				seg[n++] = array[] of {x, y, ex, ey, a, a, d};
				total += d;
			}
			(x, y) = (ex, ey);
		'c' =>
			c := array[8] of real;
			c[0:] = array[] of {x, y};
			c[2:] = o.v[k:k+6];
			a0 := slope(c, 0.0);
			for(j := 1; j <= Curvesteps; j++) {
				t := real j / real Curvesteps;
				u := 1.0 - t;
				(p, q, r, w) := (u*u*u, 3.0*u*u*t, 3.0*u*t*t, t*t*t);
				ex := p*c[0] + q*c[2] + r*c[4] + w*c[6];
				ey := p*c[1] + q*c[3] + r*c[5] + w*c[7];
				a1 := slope(c, t);
				d := math->hypot(ex - x, ey - y);
				if(d > 0.0) {
					seg[n++] = array[] of {x, y, ex, ey, a0, a1, d};
					total += d;
				}
				(x, y, a0) = (ex, ey, a1);
			}
		}
		k += points(op);
	}
	if(n == 0)
		return (fx, fy, 0.0);
	d := dist.resolve(total);
	if(int o.op[o.n-1] == 'z') {
		d = math->fmod(d, total);
		if(d < 0.0)
			d += total;
	}
	d = fmax(0.0, fmin(d, total));
	for(i = 0; i < n - 1 && d > seg[i][6]; i++)
		d -= seg[i][6];
	g := seg[i];
	t := fmin(1.0, d / g[6]);
	turn := g[5] - g[4];
	if(turn > Math->Pi)
		turn -= 2.0*Math->Pi;
	else if(turn < -Math->Pi)
		turn += 2.0*Math->Pi;
	return (g[0] + t*(g[2] - g[0]), g[1] + t*(g[3] - g[1]), g[4] + t*turn);
}

# which way the cubic c goes at t
slope(c: array of real, t: real): real
{
	for(i := 0; i < 2; i++) {
		u := 1.0 - t;
		(a, b, d) := (3.0*u*u, 6.0*u*t, 3.0*t*t);
		dx := a*(c[2] - c[0]) + b*(c[4] - c[2]) + d*(c[6] - c[4]);
		dy := a*(c[3] - c[1]) + b*(c[5] - c[3]) + d*(c[7] - c[5]);
		if(math->hypot(dx, dy) > 1e-9)
			return math->atan2(dy, dx);
		# a control point on its end: just inside it
		if(t < .5)
			t += 1e-3;
		else
			t -= 1e-3;
	}
	return math->atan2(c[7] - c[1], c[6] - c[0]);
}

# ---- path data (SVG 2 §9.3) ----

Rd: adt {
	s:	string;
	i:	int;
	ok:	int;

	ws:	fn(r: self ref Rd);
	more:	fn(r: self ref Rd): int;
	num:	fn(r: self ref Rd): real;
	flag:	fn(r: self ref Rd): int;
};

Rd.ws(r: self ref Rd)
{
	comma := 0;
	for(; r.i < len r.s; r.i++)
		case r.s[r.i] {
		' ' or '\t' or '\n' or '\r' or '\f' =>
			;
		',' =>
			if(comma++)
				return;
		* =>
			return;
		}
}

# another set of the command's numbers follows
Rd.more(r: self ref Rd): int
{
	if(!r.ok)
		return 0;
	r.ws();
	if(r.i >= len r.s)
		return 0;
	c := r.s[r.i];
	return c >= '0' && c <= '9' || c == '.' || c == '-' || c == '+';
}

Rd.num(r: self ref Rd): real
{
	r.ws();
	(s, n, i) := (r.s, len r.s, r.i);
	b := i;
	if(i < n && (s[i] == '-' || s[i] == '+'))
		i++;
	d := i;
	while(i < n && s[i] >= '0' && s[i] <= '9')
		i++;
	digits := i - d;
	if(i + 1 < n && s[i] == '.' && s[i+1] >= '0' && s[i+1] <= '9') {
		for(i++; i < n && s[i] >= '0' && s[i] <= '9'; i++)
			digits++;
	} else if(i < n && s[i] == '.')
		digits = 0;	# "23." is an error
	if(digits == 0) {
		r.ok = 0;
		return 0.0;
	}
	if(i < n && (s[i] == 'e' || s[i] == 'E')) {
		j := i + 1;
		if(j < n && (s[j] == '-' || s[j] == '+'))
			j++;
		if(j < n && s[j] >= '0' && s[j] <= '9') {
			while(j < n && s[j] >= '0' && s[j] <= '9')
				j++;
			i = j;
		}
	}
	r.i = i;
	if(s[b] == '+')
		b++;
	return real s[b:i];
}

Rd.flag(r: self ref Rd): int
{
	r.ws();
	if(r.i < len r.s && (r.s[r.i] == '0' || r.s[r.i] == '1'))
		return r.s[r.i++] - '0';
	r.ok = 0;
	return 0;
}

pathdata(d: string): (ref Outline, int)
{
	o := Outline.new();
	r := ref Rd(d, 0, 1);
	(x, y, mx, my) := (0.0, 0.0, 0.0, 0.0);
	(lx, ly) := (0.0, 0.0);	# the last control point
	last := 0;	# the command before, lower-case
	for(;;) {
		r.ws();
		if(r.i >= len d)
			return (o, last != 0);
		cmd := d[r.i++];
		rel := cmd >= 'a';
		op := cmd | 16r20;
		if(last == 0 && op != 'm')
			return (o, 0);
		if(op == 'z') {
			o.close();
			(x, y) = (mx, my);
			last = 'z';
			continue;
		}
		if(last == 'z' && op != 'm')
			o.move(x, y);
		first := 1;
		while(first || r.more()) {
			(bx, by) := (0.0, 0.0);
			if(rel)
				(bx, by) = (x, y);
			case op {
			'm' or 'l' or 't' =>
				nx := bx + r.num();
				ny := by + r.num();
				if(!r.ok)
					return (o, 0);
				if(op == 'm' && first) {
					o.move(nx, ny);
					(mx, my) = (nx, ny);
				} else if(op == 't') {
					if(last != 'q' && last != 't')
						(lx, ly) = (x, y);
					(lx, ly) = (2.0*x - lx, 2.0*y - ly);
					o.quad(lx, ly, nx, ny);
				} else
					o.line(nx, ny);
				(x, y) = (nx, ny);
			'h' or 'v' =>
				a := r.num();
				if(!r.ok)
					return (o, 0);
				if(op == 'h')
					x = bx + a;
				else
					y = by + a;
				o.line(x, y);
			'c' or 's' or 'q' =>
				n := 6;
				if(op != 'c')
					n = 4;
				a := array[6] of real;
				for(i := 0; i < n; i += 2) {
					a[i] = bx + r.num();
					a[i+1] = by + r.num();
				}
				if(!r.ok)
					return (o, 0);
				case op {
				'c' =>
					o.curve(a[0], a[1], a[2], a[3], a[4], a[5]);
				's' =>
					if(last != 'c' && last != 's')
						(lx, ly) = (x, y);
					o.curve(2.0*x - lx, 2.0*y - ly, a[0], a[1], a[2], a[3]);
				'q' =>
					o.quad(a[0], a[1], a[2], a[3]);
				}
				(lx, ly, x, y) = (a[n-4], a[n-3], a[n-2], a[n-1]);
			'a' =>
				rx := r.num();
				ry := r.num();
				an := r.num();
				large := r.flag();
				sweep := r.flag();
				nx := bx + r.num();
				ny := by + r.num();
				if(!r.ok)
					return (o, 0);
				o.arc(rx, ry, an, large, sweep, nx, ny);
				(x, y) = (nx, ny);
			* =>
				return (o, 0);
			}
			last = op;
			first = 0;
		}
		if(!r.ok)
			return (o, 0);
	}
}

# ---- shapes ----

grown := 0.0;	# spread's by

spread(sh: ref Bshape, w, h, by: real): ref Outline
{
	case sh.kind {
	Style->SHinset or Style->SHrect or Style->SHxywh or Style->SHellipse =>
		grown = by;
		o := outline(sh, w, h);
		grown = 0.0;
		return o;
	}
	return nil;
}

outline(sh: ref Bshape, w, h: real): ref Outline
{
	o := Outline.new();
	case sh.kind {
	Style->SHinset or Style->SHrect or Style->SHxywh =>
		(x0, y0, x1, y1) := (0.0, 0.0, w, h);
		l := sh.l;
		case sh.kind {
		Style->SHinset =>
			(t, r, b, a) := (l[0].resolve(h), l[1].resolve(w), l[2].resolve(h), l[3].resolve(w));
			# insets that pass each other: in proportion, none left
			# between them (Shapes 1 §3.1)
			if(a + r > w && a + r > 0.0)
				(a, r) = (a*w/(a + r), r*w/(a + r));
			if(t + b > h && t + b > 0.0)
				(t, b) = (t*h/(t + b), b*h/(t + b));
			(x0, y0, x1, y1) = (a, t, w - r, h - b);
		Style->SHrect =>
			if(l[0].kind != Style->Lauto)
				y0 = l[0].resolve(h);
			if(l[1].kind != Style->Lauto)
				x1 = l[1].resolve(w);
			if(l[2].kind != Style->Lauto)
				y1 = l[2].resolve(h);
			if(l[3].kind != Style->Lauto)
				x0 = l[3].resolve(w);
			x1 = fmax(x0, x1);
			y1 = fmax(y0, y1);
		Style->SHxywh =>
			x0 = l[0].resolve(w);
			y0 = l[1].resolve(h);
			x1 = x0 + fmax(0.0, l[2].resolve(w));
			y1 = y0 + fmax(0.0, l[3].resolve(h));
		}
		r: array of real;
		if(sh.round != nil) {
			r = array[8] of real;
			for(i := 0; i < 4; i++) {
				r[i] = sh.round[i].resolve(w);
				r[i+4] = sh.round[i+4].resolve(h);
			}
		}
		if(grown != 0.0) {
			f := 1.0;	# (the radii as they fit it)
			for(i := 0; i < 2 && r != nil; i++) {
				f = fmin(f, (x1 - x0)/fmax(1.0, r[2*i] + r[2*i+1]));
				f = fmin(f, (y1 - y0)/fmax(1.0, r[4+i] + r[7-i]));
			}
			for(i = 0; i < len r; i++)
				if(r[i] > 0.0)
					r[i] = r[i]*f + grown;
			(x0, y0, x1, y1) = (x0 - grown, y0 - grown, x1 + grown, y1 + grown);
		}
		o.rrect(x0, y0, x1, y1, r);
	Style->SHellipse =>
		cx := sh.l[2].resolve(w);
		cy := sh.l[3].resolve(h);
		(l, r, t, b) := (math->fabs(cx), math->fabs(w - cx), math->fabs(cy), math->fabs(h - cy));
		rx, ry: real;
		if(len sh.rk == 1) {
			case sh.rk[0] {
			Style->SRlen =>
				rx = sh.l[0].resolve(math->sqrt((w*w + h*h)/2.0));
			Style->SRclosest =>
				rx = fmin(fmin(l, r), fmin(t, b));
			Style->SRfarthest =>
				rx = fmax(fmax(l, r), fmax(t, b));
			Style->SRclosestcorner =>
				rx = math->hypot(fmin(l, r), fmin(t, b));
			Style->SRfarthestcorner =>
				rx = math->hypot(fmax(l, r), fmax(t, b));
			}
			ry = rx;
		} else {
			rx = side(sh.rk[0], sh.l[0], w, l, r);
			ry = side(sh.rk[1], sh.l[1], h, t, b);
			# a corner's distance (Shapes 1 §2.1.1 as Borders 4's tests have it)
			case sh.rk[0] {
			Style->SRclosestcorner =>	rx = math->hypot(fmin(l, r), fmin(t, b));
			Style->SRfarthestcorner =>	rx = math->hypot(fmax(l, r), fmax(t, b));
			}
			case sh.rk[1] {
			Style->SRclosestcorner =>	ry = math->hypot(fmin(l, r), fmin(t, b));
			Style->SRfarthestcorner =>	ry = math->hypot(fmax(l, r), fmax(t, b));
			}
		}
		rx = fmax(0.0, rx);
		ry = fmax(0.0, ry);
		if(rx == 0.0 || ry == 0.0)
			rx = ry = 0.0;
		else
			(rx, ry) = (rx + grown, ry + grown);
		o.ellipse(cx, cy, rx, ry);
	Style->SHpolygon =>
		if(sh.round != nil && len sh.l > 4) {
			roundpoly(o, sh.l, w, h, sh.round[0].resolve(w));
			break;
		}
		for(i := 0; i + 1 < len sh.l; i += 2) {
			x := sh.l[i].resolve(w);
			y := sh.l[i+1].resolve(h);
			if(i == 0)
				o.move(x, y);
			else
				o.line(x, y);
		}
		o.close();
	Style->SHpath =>
		(o, nil) = pathdata(sh.d);
		if(sh.scale != 1.0 && o != nil)
			o = o.map(array[] of {sh.scale, 0.0, 0.0, sh.scale, 0.0, 0.0});
	Style->SHcmds =>
		cmds(o, sh.cmds, w, h);
	* =>
		return nil;
	}
	return o;
}

# a polygon with its corners rounded by r, or by as much as half of the
# shorter side at each has room for (Shapes 1's polygon())
roundpoly(o: ref Outline, l: array of Len, w, h, r: real)
{
	n := len l / 2;
	xs := array[n] of real;
	ys := array[n] of real;
	for(i := 0; i < n; i++)
		(xs[i], ys[i]) = (l[2*i].resolve(w), l[2*i+1].resolve(h));
	for(i = 0; i < n; i++) {
		p := (i + n - 1) % n;
		q := (i + 1) % n;
		(ax, ay) := (xs[p] - xs[i], ys[p] - ys[i]);
		(bx, by) := (xs[q] - xs[i], ys[q] - ys[i]);
		(la, lb) := (math->hypot(ax, ay), math->hypot(bx, by));
		t := 0.0;
		half := 0.0;	# half the angle between the sides
		if(la > 0.0 && lb > 0.0) {
			half = math->atan2(math->fabs(ax*by - ay*bx), ax*bx + ay*by) / 2.0;
			tn := math->tan(half);
			if(tn > 1e-6 && half < Math->Pi/2.0 - 1e-6)
				t = fmin(r / tn, fmin(la, lb) / 2.0);
		}
		(x0, y0, x1, y1) := (xs[i], ys[i], xs[i], ys[i]);
		if(t > 0.0) {
			(x0, y0) = (xs[i] + ax*t/la, ys[i] + ay*t/la);
			(x1, y1) = (xs[i] + bx*t/lb, ys[i] + by*t/lb);
		}
		if(i == 0)
			o.move(x0, y0);
		else
			o.line(x0, y0);
		if(t > 0.0) {
			# an arc of pi less the angle, touching both sides: its
			# control points along them
			k := 4.0/3.0 * math->tan((Math->Pi - 2.0*half) / 4.0) * math->tan(half);
			o.curve(x0 + (xs[i] - x0)*k, y0 + (ys[i] - y0)*k, x1 + (xs[i] - x1)*k, y1 + (ys[i] - y1)*k, x1, y1);
		}
	}
	o.close();
}

side(kind: int, l: Len, basis, a, b: real): real
{
	case kind {
	Style->SRlen =>
		return l.resolve(basis);
	Style->SRclosest or Style->SRclosestcorner =>
		return fmin(a, b);
	}
	return fmax(a, b);
}

# shape()'s commands (Shapes 2 §3.4)
cmds(o: ref Outline, l: list of ref Shcmd, w, h: real)
{
	(x, y, mx, my) := (0.0, 0.0, 0.0, 0.0);
	(lx, ly) := (0.0, 0.0);
	last := 0;	# the last curve's points: 3 a cubic, 2 a quadratic
	closed := 0;
	for(; l != nil; l = tl l) {
		c := hd l;
		if(c.op == 'z') {
			o.close();
			(x, y) = (mx, my);
			last = 0;
			closed = 1;
			continue;
		}
		if(closed && c.op != 'm')
			o.move(x, y);
		closed = 0;
		(ex, ey) := (x, y);
		case c.op {
		'h' =>
			ex = c.l[0].resolve(w);
			if(c.by)
				ex += x;
		'v' =>
			ey = c.l[0].resolve(h);
			if(c.by)
				ey += y;
		* =>
			ex = c.l[0].resolve(w);
			ey = c.l[1].resolve(h);
			if(c.by) {
				ex += x;
				ey += y;
			}
		}
		p := array[4] of {* => 0.0};
		if(c.op == 'c' || c.op == 's')
			for(i := 0; i < c.n; i++) {
				p[2*i] = c.l[2 + 2*i].resolve(w);
				p[2*i+1] = c.l[3 + 2*i].resolve(h);
				from := c.from[i];
				if(from == 0 && c.by)
					from = 1;	# as its end is
				case from {
				1 =>
					p[2*i] += x;
					p[2*i+1] += y;
				2 =>
					p[2*i] += ex;
					p[2*i+1] += ey;
				}
			}
		now := 0;
		case c.op {
		'm' =>
			o.move(ex, ey);
			(mx, my) = (ex, ey);
		'c' =>
			if(c.n == 2) {
				o.curve(p[0], p[1], p[2], p[3], ex, ey);
				(lx, ly) = (p[2], p[3]);
				now = 3;
			} else {
				o.quad(p[0], p[1], ex, ey);
				(lx, ly) = (p[0], p[1]);
				now = 2;
			}
		's' =>
			if(c.n == 1) {
				if(last != 3)
					(lx, ly) = (x, y);
				o.curve(2.0*x - lx, 2.0*y - ly, p[0], p[1], ex, ey);
				(lx, ly) = (p[0], p[1]);
				now = 3;
			} else {
				if(last != 2)
					(lx, ly) = (x, y);
				(lx, ly) = (2.0*x - lx, 2.0*y - ly);
				o.quad(lx, ly, ex, ey);
				now = 2;
			}
		'a' =>
			dg := math->sqrt((w*w + h*h)/2.0);
			o.arc(c.l[2].resolve(dg), c.l[3].resolve(dg), c.angle, c.large, c.sweep, ex, ey);
		* =>
			o.line(ex, ey);
		}
		last = now;
		(x, y) = (ex, ey);
	}
	o.close();
}

# ---- how far a shape reaches ----

extents(polys: list of array of real, y0, n, side: int): array of real
{
	e := array[n] of {* => None};
	for(; polys != nil; polys = tl polys) {
		p := hd polys;
		m := len p;
		for(i := 0; i < m; i += 2) {
			j := i + 2;
			if(j >= m)
				j = 0;
			(xa, ya, xb, yb) := (p[i], p[i+1] - real y0, p[j], p[j+1] - real y0);
			if(ya > yb)
				(xa, ya, xb, yb) = (xb, yb, xa, ya);
			if(yb < 0.0 || ya > real n)
				continue;
			r0 := int math->floor(fmax(ya, 0.0));
			r1 := int math->ceil(fmin(yb, real n)) - 1;
			if(ya == yb && math->floor(ya) == ya)
				continue;	# along the edge of a row: what meets it says how far it reaches
			for(r := r0; r <= r1 && r < n; r++) {
				(u, v) := (xa, xb);
				if(yb > ya) {
					s := (xb - xa)/(yb - ya);
					if(real r > ya)
						u = xa + (real r - ya)*s;
					if(real (r+1) < yb)
						v = xa + (real (r+1) - ya)*s;
				}
				if(side) {
					u = fmax(u, v);
					if(e[r] == None || u > e[r])
						e[r] = u;
				} else {
					u = fmin(u, v);
					if(e[r] == None || u < e[r])
						e[r] = u;
				}
			}
		}
	}
	return e;
}

grow(e: array of real, m: real, side: int): array of real
{
	if(m <= 0.0)
		return e;
	n := len e;
	k := int math->ceil(m);
	reach := array[k+1] of real;	# how much a row that far off adds: the nearest points of the two are a pixel less apart
	for(d := 0; d <= k; d++) {
		g := 0.0;
		if(d > 1)
			g = real (d - 1);
		reach[d] = math->sqrt(fmax(0.0, m*m - g*g));
	}
	r := array[n] of {* => None};
	for(y := 0; y < n; y++) {
		if(e[y] == None)
			continue;
		for(d = -k; d <= k; d++) {
			i := y + d;
			if(i < 0 || i >= n)
				continue;
			q := d;
			if(q < 0)
				q = -q;
			if(side) {
				x := e[y] + reach[q];
				if(r[i] == None || x > r[i])
					r[i] = x;
			} else {
				x := e[y] - reach[q];
				if(r[i] == None || x < r[i])
					r[i] = x;
			}
		}
	}
	return r;
}

inside(polys: list of array of real, x, y: real, wind: int): int
{
	w := 0;
	for(; polys != nil; polys = tl polys) {
		p := hd polys;
		m := len p;
		for(i := 0; i < m; i += 2) {
			j := (i + 2) % m;
			(xa, ya, xb, yb) := (p[i], p[i+1], p[j], p[j+1]);
			if((ya <= y) == (yb <= y))
				continue;
			if(xa + (y - ya)*(xb - xa)/(yb - ya) > x)
				if(yb > ya)
					w++;
				else
					w--;
		}
	}
	return (w & wind) != 0;
}

# ---- transforms ----

unit(): array of real
{
	return array[] of {
		1.0, 0.0, 0.0, 0.0,
		0.0, 1.0, 0.0, 0.0,
		0.0, 0.0, 1.0, 0.0,
		0.0, 0.0, 0.0, 1.0};
}

mul(a, b: array of real): array of real
{
	m := array[16] of real;
	for(c := 0; c < 16; c += 4)
		for(r := 0; r < 4; r++)
			m[c+r] = a[r]*b[c] + a[4+r]*b[c+1] + a[8+r]*b[c+2] + a[12+r]*b[c+3];
	return m;
}

det(m: array of real): real
{
	a := m[0]*m[5] - m[1]*m[4];
	b := m[0]*m[6] - m[2]*m[4];
	c := m[0]*m[7] - m[3]*m[4];
	d := m[1]*m[6] - m[2]*m[5];
	e := m[1]*m[7] - m[3]*m[5];
	f := m[2]*m[7] - m[3]*m[6];
	g := m[8]*m[13] - m[9]*m[12];
	h := m[8]*m[14] - m[10]*m[12];
	i := m[8]*m[15] - m[11]*m[12];
	j := m[9]*m[14] - m[10]*m[13];
	k := m[9]*m[15] - m[11]*m[13];
	l := m[10]*m[15] - m[11]*m[14];
	return a*l - b*k + c*j + d*i - e*h + f*g;
}

shift(x, y, z: real): array of real
{
	m := unit();
	(m[12], m[13], m[14]) = (x, y, z);
	return m;
}

perspective(d, x, y: real): array of real
{
	m := unit();
	if(d > 0.0)
		m[11] = -1.0/d;
	return mul(shift(x, y, 0.0), mul(m, shift(-x, -y, 0.0)));
}

transform(l: array of ref Style->Tf, w, h, x, y, z: real): array of real
{
	m := shift(x, y, z);
	for(i := 0; i < len l; i++) {
		t := l[i];
		f := unit();
		case t.kind {
		Style->TFtranslate =>
			f[12] = t.x.resolve(w);
			f[13] = t.y.resolve(h);
			if(t.v != nil)
				f[14] = t.v[0];
		Style->TFrotate =>
			(sn, cs) := turned(t.v[0]);
			(f[0], f[1], f[4], f[5]) = (cs, sn, -sn, cs);
		Style->TFscale =>
			(f[0], f[5]) = (t.v[0], t.v[1]);
			if(len t.v == 3)
				f[10] = t.v[2];
		Style->TFskew =>
			(f[1], f[4]) = (math->tan(t.v[1]), math->tan(t.v[0]));
		Style->TFmatrix =>
			(f[0], f[1], f[4], f[5], f[12], f[13]) = (t.v[0], t.v[1], t.v[2], t.v[3], t.v[4], t.v[5]);
		Style->TFmatrix3d =>
			f[0:] = t.v[0:16];
		Style->TFpersp =>
			if(t.v[0] > 0.0)
				f[11] = -1.0/t.v[0];
		Style->TFmix =>
			(fa, fb) := (transform(t.a, w, h, 0.0, 0.0, 0.0), transform(t.b, w, h, 0.0, 0.0, 0.0));
			if(len t.v == 2)
				f = piled(fa, fb);
			else
				f = between(fa, fb, t.v[0]);
		Style->TFrotate3d =>
			(a, b, c) := (t.v[0], t.v[1], t.v[2]);
			n := math->sqrt(a*a + b*b + c*c);
			if(n == 0.0)
				break;
			(a, b, c) = (a/n, b/n, c/n);
			(sn, cs) := turned(t.v[3]);
			k := 1.0 - cs;
			f[0] = a*a*k + cs;
			f[1] = b*a*k + c*sn;
			f[2] = c*a*k - b*sn;
			f[4] = a*b*k - c*sn;
			f[5] = b*b*k + cs;
			f[6] = c*b*k + a*sn;
			f[8] = a*c*k + b*sn;
			f[9] = b*c*k - a*sn;
			f[10] = c*c*k + cs;
		}
		m = mul(m, f);
	}
	return mul(m, shift(-x, -y, -z));
}

# Matrices a and b, q of the way between: each taken apart into a
# perspective, translation, turn, skew and scale, those mixed (Transforms
# 2 §13.1); one that cannot be, changing half way
Parts: adt {
	t:	array of real;	# translation
	s:	array of real;	# scale
	k:	array of real;	# skews xy, xz, yz
	p:	array of real;	# perspective, 4
	q:	array of real;	# quaternion
};

between(a, b: array of real, q: real): array of real
{
	if(flat2(a) && flat2(b))
		return between2(a, b, q);
	(x, y) := (apart(a), apart(b));
	if(x == nil || y == nil) {
		if(q < 0.5)
			return a;
		return b;
	}
	return together(ref Parts(mixv(x.t, y.t, q), mixv(x.s, y.s, q), mixv(x.k, y.k, q), mixv(x.p, y.p, q), turnbetween(x.q, y.q, q)));
}

together(x: ref Parts): array of real
{
	(t, s, k, p, r) := (x.t, x.s, x.k, x.p, x.q);
	m := unit();
	for(i := 0; i < 4; i++)
		m[i*4+3] = p[i];
	m = mul(m, shift(t[0], t[1], t[2]));
	(qx, qy, qz, qw) := (r[0], r[1], r[2], r[3]);
	f := unit();
	f[0] = 1.0 - 2.0*(qy*qy + qz*qz);
	f[4] = 2.0*(qx*qy - qz*qw);
	f[8] = 2.0*(qx*qz + qy*qw);
	f[1] = 2.0*(qx*qy + qz*qw);
	f[5] = 1.0 - 2.0*(qx*qx + qz*qz);
	f[9] = 2.0*(qy*qz - qx*qw);
	f[2] = 2.0*(qx*qz - qy*qw);
	f[6] = 2.0*(qy*qz + qx*qw);
	f[10] = 1.0 - 2.0*(qx*qx + qy*qy);
	m = mul(m, f);
	f = unit();
	(f[4], f[8], f[9]) = (k[0], k[1], k[2]);
	m = mul(m, f);
	f = unit();
	(f[0], f[5], f[10]) = (s[0], s[1], s[2]);
	return mul(m, f);
}

mixv(a, b: array of real, q: real): array of real
{
	r := array[len a] of real;
	for(i := 0; i < len a; i++)
		r[i] = a[i] + (b[i] - a[i])*q;
	return r;
}

flat2(m: array of real): int
{
	return m[2] == 0.0 && m[3] == 0.0 && m[6] == 0.0 && m[7] == 0.0 && m[8] == 0.0 &&
		m[9] == 0.0 && m[10] == 1.0 && m[11] == 0.0 && m[14] == 0.0 && m[15] == 1.0;
}

apart(m: array of real): ref Parts
{
	if(m[15] == 0.0)
		return nil;
	n := array[16] of real;
	for(i := 0; i < 16; i++)
		n[i] = m[i]/m[15];
	pm := array[16] of real;
	pm[0:] = n;
	pm[3] = pm[7] = pm[11] = 0.0;
	pm[15] = 1.0;
	d := (n[0]*(n[5]*n[10] - n[6]*n[9]) - n[4]*(n[1]*n[10] - n[2]*n[9]) + n[8]*(n[1]*n[6] - n[2]*n[5]));
	if(math->fabs(d) < 1e-14)
		return nil;
	r := ref Parts(array[3] of real, array[3] of real, array[3] of real, array[] of {0.0, 0.0, 0.0, 1.0}, nil);
	if(n[3] != 0.0 || n[7] != 0.0 || n[11] != 0.0) {
		# the row p with p * pm = the last row
		(a, b, c) := (n[3], n[7], n[11]);
		x := (a*(n[5]*n[10] - n[6]*n[9]) - b*(n[1]*n[10] - n[2]*n[9]) + c*(n[1]*n[6] - n[2]*n[5]))/d;
		y := (-a*(n[4]*n[10] - n[6]*n[8]) + b*(n[0]*n[10] - n[2]*n[8]) - c*(n[0]*n[6] - n[2]*n[4]))/d;
		z := (a*(n[4]*n[9] - n[5]*n[8]) - b*(n[0]*n[9] - n[1]*n[8]) + c*(n[0]*n[5] - n[1]*n[4]))/d;
		r.p = array[] of {x, y, z, 1.0 - x*n[12] - y*n[13] - z*n[14]};
	}
	r.t = array[] of {n[12], n[13], n[14]};
	u := array[3] of array of real;
	for(i = 0; i < 3; i++)
		u[i] = array[] of {n[4*i], n[4*i+1], n[4*i+2]};
	r.s[0] = norm(u[0]);
	r.k[0] = dot(u[0], u[1]);
	less(u[1], u[0], r.k[0]);
	r.s[1] = norm(u[1]);
	r.k[0] /= r.s[1];
	r.k[1] = dot(u[0], u[2]);
	less(u[2], u[0], r.k[1]);
	r.k[2] = dot(u[1], u[2]);
	less(u[2], u[1], r.k[2]);
	r.s[2] = norm(u[2]);
	r.k[1] /= r.s[2];
	r.k[2] /= r.s[2];
	if(d < 0.0)
		for(i = 0; i < 3; i++) {
			r.s[i] = -r.s[i];
			for(j := 0; j < 3; j++)
				u[i][j] = -u[i][j];
		}
	(a, b, c) := (u[0][0], u[1][1], u[2][2]);
	r.q = array[] of {
		0.5*math->sqrt(math->fmax(1.0 + a - b - c, 0.0)),
		0.5*math->sqrt(math->fmax(1.0 - a + b - c, 0.0)),
		0.5*math->sqrt(math->fmax(1.0 - a - b + c, 0.0)),
		0.5*math->sqrt(math->fmax(1.0 + a + b + c, 0.0))};
	if(u[1][2] < u[2][1])
		r.q[0] = -r.q[0];
	if(u[2][0] < u[0][2])
		r.q[1] = -r.q[1];
	if(u[0][1] < u[1][0])
		r.q[2] = -r.q[2];
	if(r.q[3] < 1e-7) {
		# half a turn: the signs from the products
		(x, y, z) := (math->fabs(r.q[0]), math->fabs(r.q[1]), math->fabs(r.q[2]));
		if(x >= y && x >= z) {
			if(u[0][1] + u[1][0] < 0.0) y = -y;
			if(u[0][2] + u[2][0] < 0.0) z = -z;
		} else if(y >= z) {
			if(u[0][1] + u[1][0] < 0.0) x = -x;
			if(u[1][2] + u[2][1] < 0.0) z = -z;
		} else {
			if(u[0][2] + u[2][0] < 0.0) x = -x;
			if(u[1][2] + u[2][1] < 0.0) y = -y;
		}
		(r.q[0], r.q[1], r.q[2]) = (x, y, z);
	}
	return r;
}

dot(a, b: array of real): real
{
	return a[0]*b[0] + a[1]*b[1] + a[2]*b[2];
}

norm(a: array of real): real
{
	n := math->sqrt(dot(a, a));
	for(i := 0; i < 3; i++)
		a[i] /= n;
	return n;
}

less(a, b: array of real, k: real)
{
	for(i := 0; i < 3; i++)
		a[i] -= b[i]*k;
}

turnbetween(a, b: array of real, q: real): array of real
{
	p := dot(a, b) + a[3]*b[3];
	g := 1.0;
	if(p < 0.0) {
		p = -p;
		g = -1.0;
	}
	(u, v) := (1.0 - q, q);
	if(p < 1.0 - 1e-9) {
		th := math->acos(p);
		u = math->sin(th*(1.0 - q))/math->sin(th);
		v = math->sin(th*q)/math->sin(th);
	}
	r := array[4] of real;
	for(i := 0; i < 4; i++)
		r[i] = a[i]*u + b[i]*g*v;
	return r;
}

# in the plane (Transforms 1 §12.1)
between2(a, b: array of real, q: real): array of real
{
	(ok, x) := apart2(a);
	(ok1, y) := apart2(b);
	if(!ok || !ok1) {
		if(q < 0.5)
			return a;
		return b;
	}
	# x: translation, scale, angle, the rest
	if(x[2] < 0.0 && y[3] < 0.0 || x[3] < 0.0 && y[2] < 0.0) {
		x[2] = -x[2];
		x[3] = -x[3];
		if(x[4] < 0.0)
			x[4] += 180.0;
		else
			x[4] -= 180.0;
	}
	if(x[4] == 0.0)
		x[4] = 360.0;
	if(y[4] == 0.0)
		y[4] = 360.0;
	if(math->fabs(x[4] - y[4]) > 180.0) {
		if(x[4] > y[4])
			x[4] -= 360.0;
		else
			y[4] -= 360.0;
	}
	return together2(mixv(x, y, q));
}

together2(z: array of real): array of real
{
	m := shift(z[0], z[1], 0.0);
	(sn, cs) := turned(z[4]*Math->Pi/180.0);
	f := unit();
	(f[0], f[1], f[4], f[5]) = (cs, sn, -sn, cs);
	m = mul(m, f);
	f = unit();
	f[4] = z[5];
	m = mul(m, f);
	f = unit();
	(f[0], f[5]) = (z[2], z[3]);
	return mul(m, f);
}

# a matrix of the plane as a translation, two scales, an angle and a skew
apart2(m: array of real): (int, array of real)
{
	(a, b, c, d) := (m[0], m[1], m[4], m[5]);
	sx := math->sqrt(a*a + b*b);
	e := a*d - b*c;
	if(sx == 0.0 || math->fabs(e) < 1e-14)
		return (0, nil);
	g := 1.0;
	if(e < 0.0)	# (one way is turned over)
		if(a < d)
			sx = -sx;
		else
			g = -1.0;
	(a, b) = (a/sx, b/sx);
	k := a*c + b*d;
	(c, d) = (c - k*a, d - k*b);
	sy := g * math->sqrt(c*c + d*d);
	return (1, array[] of {m[12], m[13], sx, sy, math->atan2(b, a)*180.0/Math->Pi, k/sy});
}

# b accumulated on a (Transforms 2 §13.4): their parts added, those that
# are 1 when nothing is done less that
piled(a, b: array of real): array of real
{
	if(flat2(a) && flat2(b)) {
		(ok, x) := apart2(a);
		(ok1, y) := apart2(b);
		if(!ok || !ok1)
			return b;
		for(i := 0; i < len x; i++)
			x[i] += y[i];
		x[2] -= 1.0;
		x[3] -= 1.0;
		return together2(x);
	}
	(x, y) := (apart(a), apart(b));
	if(x == nil || y == nil)
		return b;
	for(i := 0; i < 3; i++) {
		x.t[i] += y.t[i];
		x.s[i] += y.s[i] - 1.0;
		x.k[i] += y.k[i];
		x.p[i] += y.p[i];
	}
	x.p[3] += y.p[3] - 1.0;
	(u, v) := (x.q, y.q);
	x.q = array[] of {
		u[3]*v[0] + u[0]*v[3] + u[1]*v[2] - u[2]*v[1],
		u[3]*v[1] - u[0]*v[2] + u[1]*v[3] + u[2]*v[0],
		u[3]*v[2] + u[0]*v[1] - u[1]*v[0] + u[2]*v[3],
		u[3]*v[3] - u[0]*v[0] - u[1]*v[1] - u[2]*v[2]};
	return together(x);
}

# sine and cosine, exact at the quarter turns: a box turned by 90deg
# lands on whole pixels
turned(a: real): (real, real)
{
	q := a / (Math->Pi/2.0);
	r := math->rint(q);
	if(math->fabs(q - r) < 1e-9 && math->fabs(r) < 1e9) {
		case (int r % 4 + 4) % 4 {
		0 =>	return (0.0, 1.0);
		1 =>	return (1.0, 0.0);
		2 =>	return (0.0, -1.0);
		3 =>	return (-1.0, 0.0);
		}
	}
	return (math->sin(a), math->cos(a));
}
