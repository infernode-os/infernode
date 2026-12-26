implement Smil;

#
# smil - see module/web/smil.m
#
# Each animation element's value at the moment is worked out from its
# timing (begin, dur, repeatCount, repeatDur, end, fill) and its values,
# and put over those begun before it (SMIL 3 §3.5, the sandwich model).
# The document keeps the attribute as the page has it (Doc.under), which
# is what its scripts read and write.
#
# An animation begins at the offsets its begin gives, with another's
# begin or end, or when a script says (beginElement, which leaves the
# time in the attribute \0begun); an svg whose script set its clock has
# that in \0svgtime.
#

include "sys.m";
	sys: Sys;
include "draw.m";
include "math.m";
	math: Math;
include "web/dom.m";
	dom: Dom;
	Doc: import dom;
include "web/css.m";
	css: Css;
include "web/style.m";
	style: Style;
include "web/shape.m";
	shape: Shape;
	Outline: import shape;
include "web/smil.m";

FOREVER: con 1.0e15;
MAXDEEP: con 8;		# syncbases of syncbases

Anim: adt {
	n:	int;		# the element
	target:	int;
	attr:	string;
	begun:	real;
	f:	real;		# how far through its simple duration
	loops:	int;		# times it has been through before
};

init(c: Css, st: Style, sh: Shape)
{
	sys = load Sys Sys->PATH;
	math = load Math Math->PATH;
	dom = load Dom Dom->PATH;
	(css, style, shape) = (c, st, sh);
}

animates(nm: string): int
{
	case nm {
	"set" or "animate" or "animateTransform" or "animateMotion" or "animateColor" =>
		return 1;
	}
	return 0;
}

apply(d: ref Doc, now: real, settled: int)
{
	on: list of ref Anim;
	for(n := 1; n < d.n; n++) {
		nd := d.nodes[n];
		if(nd == nil || nd.kind != Dom->Element || nd.ns != Dom->SVG || !animates(nd.name))
			continue;
		if((a := active(d, n, now, settled)) != nil)
			on = insert(a, on);
	}
	if(on == nil && d.under == nil)
		return;
	# each attribute's value, those begun first underneath
	vals: list of (int, string, string);
	for(; on != nil; on = tl on) {
		a := hd on;
		cur := d.own(a.target, a.attr);
		rest: list of (int, string, string);
		for(l := vals; l != nil; l = tl l) {
			(t, nm, v) := hd l;
			if(t == a.target && nm == a.attr)
				cur = (1, v);
			else
				rest = hd l :: rest;
		}
		(ok, v) := value(d, a, cur.t1);
		if(ok)
			vals = (a.target, a.attr, v) :: rest;
	}
	d.overlay(vals);
}

# in the order they began, and of the document
insert(a: ref Anim, l: list of ref Anim): list of ref Anim
{
	if(l == nil || (hd l).begun > a.begun)
		return a :: l;
	return hd l :: insert(a, tl l);
}

trim(s: string): string
{
	i := 0;
	while(i < len s && (s[i] == ' ' || s[i] == '\t' || s[i] == '\n' || s[i] == '\r'))
		i++;
	j := len s;
	while(j > i && (s[j-1] == ' ' || s[j-1] == '\t' || s[j-1] == '\n' || s[j-1] == '\r'))
		j--;
	return s[i:j];
}

split(s: string, c: int): list of string
{
	r: list of string;
	j := len s;
	for(i := len s - 1; i >= 0; i--)
		if(s[i] == c) {
			r = trim(s[i+1:j]) :: r;
			j = i;
		}
	return trim(s[0:j]) :: r;
}

array_(l: list of string): array of string
{
	a := array[len l] of string;
	for(i := 0; l != nil; l = tl l)
		a[i++] = hd l;
	return a;
}

number(s: string): (int, real)
{
	if(s == "")
		return (0, 0.0);
	for(i := 0; i < len s; i++)
		if((s[i] < '0' || s[i] > '9') && s[i] != '.' && s[i] != '-' && s[i] != '+' && s[i] != 'e' && s[i] != 'E')
			return (0, 0.0);
	return (1, real s);
}

# a clock value: 2s, 50ms, 1.5min, 2h, 02:30, 1:00:00.5, 3
clock(s: string): (int, real)
{
	s = trim(s);
	sign := 1.0;
	if(s != "" && (s[0] == '-' || s[0] == '+')) {
		if(s[0] == '-')
			sign = -1.0;
		s = trim(s[1:]);
	}
	if((l := split(s, ':')) != nil && tl l != nil) {
		t := 0.0;
		for(; l != nil; l = tl l) {
			(ok, v) := number(hd l);
			if(!ok)
				return (0, 0.0);
			t = t * 60.0 + v;
		}
		return (1, sign * t);
	}
	units := array[] of {("ms", 0.001), ("min", 60.0), ("s", 1.0), ("h", 3600.0), ("", 1.0)};
	for(i := 0; i < len units; i++) {
		(u, k) := units[i];
		if(len s > len u && s[len s - len u:] == u) {
			(ok, v) := number(s[0:len s - len u]);
			return (ok, sign * v * k);
		}
	}
	return (0, 0.0);
}

byid(d: ref Doc, id: string): int
{
	for(n := 1; n < d.n; n++)
		if(d.nodes[n] != nil && d.nodes[n].kind == Dom->Element && d.attr(n, "id") == id)
			return n;
	return 0;
}

# the last of the times s, a begin or end attribute, names that is not
# after now, and the first after since; FOREVER for none
instants(d: ref Doc, n: int, s: string, now, since: real, deep: int): (real, real)
{
	(last, next) := (FOREVER, FOREVER);
	for(l := split(s, ';'); l != nil; l = tl l) {
		w := hd l;
		(ok, t) := clock(w);
		if(!ok) {
			# id.begin, id.end, with an offset
			for(i := 1; i < len w && w[i] != '.'; i++)
				;
			if(i >= len w || deep >= MAXDEEP)
				continue;
			(id, ev) := (w[0:i], w[i+1:]);
			off := 0.0;
			for(i = 0; i < len ev; i++)
				if(ev[i] == '+' || ev[i] == '-') {
					(ok, off) = clock(ev[i:]);
					ev = trim(ev[0:i]);
					break;
				}
			if(ev != "begin" && ev != "end" || (m := byid(d, id)) == 0)
				continue;
			(b, nil, e) := times(d, m, now, deep + 1);
			t = b;
			if(ev == "end")
				t = e;
			if(t >= FOREVER)
				continue;
			t += off;
		}
		if(t <= now && (last == FOREVER || t > last))
			last = t;
		if(t > since && t < next)
			next = t;
	}
	return (last, next);
}

# when n last began by now, its simple duration and when it ends
times(d: ref Doc, n: int, now: real, deep: int): (real, real, real)
{
	s := d.attr(n, "begin");
	if(!d.hasattr(n, "begin"))
		s = "0s";
	(begun, nil) := instants(d, n, s, now, -FOREVER, deep);
	for(l := split(d.attr(n, "\u0000begun"), ' '); l != nil; l = tl l)
		if(hd l != "") {
			t := real hd l;
			if(t > now)
				t = now;	# (whatever moment is drawn, it has begun)
			if(begun == FOREVER || t > begun)
				begun = t;
		}
	if(begun == FOREVER)
		return (FOREVER, FOREVER, FOREVER);
	dur := FOREVER;
	(ok, v) := clock(d.attr(n, "dur"));
	if(ok && v > 0.0)
		dur = v;
	length := dur;
	rc := trim(d.attr(n, "repeatCount"));
	rd := trim(d.attr(n, "repeatDur"));
	if(rc == "indefinite" || rd == "indefinite")
		length = FOREVER;
	if(rc != "" && rc != "indefinite" && dur < FOREVER) {
		(ok, v) = number(rc);
		if(ok && v > 0.0)
			length = dur * v;
	}
	if(rd != "" && rd != "indefinite") {
		(ok, v) = clock(rd);
		if(ok && v > 0.0 && (rc == "" || rc == "indefinite" || v < length))
			length = v;
	}
	end := FOREVER;
	if(length < FOREVER)
		end = begun + length;
	if(d.hasattr(n, "end")) {
		(nil, e) := instants(d, n, d.attr(n, "end"), now, begun, deep);
		if(e < end)
			end = e;
	}
	for(l = split(d.attr(n, "\u0000ended"), ' '); l != nil; l = tl l)
		if(hd l != "" && real hd l >= begun && real hd l < end)
			end = real hd l;
	return (begun, dur, end);
}

# whether what n is in is taken by the <switch>es round it
switched(d: ref Doc, n: int): int
{
	for(; n != 0; n = d.nodes[n].parent) {
		if(d.nodes[n].kind == Dom->Element && !spoken(d, n))
			return 0;	# (conditional-processing-01)
		p := d.nodes[n].parent;
		if(p == 0 || d.nodes[p].ns != Dom->SVG || d.nodes[p].name != "switch")
			continue;
		for(c := d.nodes[p].first; c != 0; c = d.nodes[c].next)
			if(d.nodes[c].kind == Dom->Element && spoken(d, c))
				break;
		# (the animations themselves are not what it chooses among)
		if(animates(d.nodes[n].name)) {
			if(!spoken(d, n))
				return 0;
		} else if(c != n)
			return 0;
	}
	return 1;
}

spoken(d: ref Doc, n: int): int
{
	if(!d.hasattr(n, "systemLanguage"))
		return 1;
	for(l := split(d.attr(n, "systemLanguage"), ','); l != nil; l = tl l)
		if(hd l == "en" || len hd l > 2 && (hd l)[0:3] == "en-")
			return 1;
	return 0;
}

active(d: ref Doc, n: int, now: real, settled: int): ref Anim
{
	nd := d.nodes[n];
	target := nd.parent;
	h := d.attr(n, "href");
	if(!d.hasattr(n, "href"))
		h = d.attr(n, "xlink:href");
	if(h != "") {
		if(h[0] != '#')
			return nil;
		target = byid(d, h[1:]);
	}
	if(target == 0 || d.nodes[target].kind != Dom->Element)
		return nil;
	attr := d.attr(n, "attributeName");
	if(nd.name == "animateMotion")
		attr = "transform";
	if(attr == "" || attr == "id" || nd.name == "animateTransform" && attr != "transform" && attr != "gradientTransform" && attr != "patternTransform")
		return nil;
	if(attr == "href" || attr == "xlink:href") {
		if(d.attr(n, "attributeType") == "CSS")
			return nil;
		attr = "href";
		if(!d.hasattr(target, "href") && d.hasattr(target, "xlink:href"))
			attr = "xlink:href";
	}
	for(p := n; p != 0; p = d.nodes[p].parent)
		if(d.nodes[p].ns == Dom->SVG && d.nodes[p].name == "svg" && (v := d.attr(p, "\u0000svgtime")) != "")
			(now, settled) = (real v, 0);
	if(!switched(d, n))
		return nil;
	(begun, dur, end) := times(d, n, now, 0);
	if(begun == FOREVER)
		return nil;
	if(settled && end == FOREVER && dur < FOREVER)
		return nil;
	t := now;
	if(t >= end) {
		if(trim(d.attr(n, "fill")) != "freeze")
			return nil;
		t = end;
	}
	a := ref Anim(n, target, attr, begun, 0.0, 0);
	if(dur < FOREVER) {
		q := (t - begun) / dur;
		k := math->floor(q + 1.0e-9);
		a.f = q - k;
		if(a.f < 0.0)
			a.f = 0.0;
		if(t == end && now >= end && a.f < 1.0e-6 && k > 0.0) {
			a.f = 1.0;	# (its last moment, not the first of another turn)
			k -= 1.0;
		}
		a.loops = int k;
	}
	return a;
}

value(d: ref Doc, a: ref Anim, cur: string): (int, string)
{
	nd := d.nodes[a.n];
	if(nd.name == "set")
		return (d.hasattr(a.n, "to"), d.attr(a.n, "to"));
	sum := d.attr(a.n, "additive") == "sum";
	vals: array of string;
	if(d.hasattr(a.n, "values")) {
		l := split(d.attr(a.n, "values"), ';');
		vals = array_(l);
		if(len vals > 1 && vals[len vals - 1] == "")
			vals = vals[0:len vals - 1];
	} else if(d.hasattr(a.n, "to")) {
		from := cur;
		if(d.hasattr(a.n, "from"))
			from = trim(d.attr(a.n, "from"));
		else if(nd.name == "animateTransform" || nd.name == "animateMotion")
			from = "0";
		vals = array[] of {from, trim(d.attr(a.n, "to"))};
	} else if(d.hasattr(a.n, "by")) {
		by := trim(d.attr(a.n, "by"));
		if(d.hasattr(a.n, "from"))
			vals = array[] of {trim(d.attr(a.n, "from")), added(trim(d.attr(a.n, "from")), by)};
		else if(nd.name == "animateTransform" || nd.name == "animateMotion") {
			vals = array[] of {"0", by};
			sum = 1;
		} else
			vals = array[] of {cur, added(cur, by)};
	} else if(nd.name != "animateMotion" || !d.hasattr(a.n, "from"))
		if(nd.name != "animateMotion")
			return (0, nil);
	mode := d.attr(a.n, "calcMode");
	if(mode == "" && nd.name == "animateMotion")
		mode = "paced";
	if(nd.name == "animateMotion")
		return motion(d, a, vals, mode, cur);
	if(len vals == 0)
		return (0, nil);
	(i, f) := place(d, a, len vals, mode);
	v := vals[i];
	if(i + 1 < len vals && f > 0.0)
		v = between(vals[i], vals[i+1], f);
	if(nd.name == "animateTransform") {
		ty := d.attr(a.n, "type");
		if(ty == "")
			ty = "translate";
		v = ty + "(" + v + ")";
		if(sum && cur != "")
			v = cur + " " + v;
	} else if(sum)
		v = added(cur, v);
	return (1, v);
}

# which of its n values the animation is at, and how far to the next
place(d: ref Doc, a: ref Anim, n: int, mode: string): (int, real)
{
	kt: array of real;
	if(mode != "paced" && d.hasattr(a.n, "keyTimes")) {
		l := split(d.attr(a.n, "keyTimes"), ';');
		if(len l > n && hd rev(l) == "")
			l = rev(tl rev(l));
		if(len l == n) {
			kt = array[n] of real;
			for(i := 0; l != nil; l = tl l)
				kt[i++] = real hd l;
		}
	}
	if(mode == "discrete") {
		if(kt == nil) {
			i := int math->floor(a.f * real n);
			if(i >= n)
				i = n - 1;
			return (i, 0.0);
		}
		for(i := n - 1; i > 0; i--)
			if(a.f >= kt[i])
				break;
		return (i, 0.0);
	}
	if(n == 1)
		return (0, 0.0);
	if(a.f >= 1.0)
		return (n - 1, 0.0);
	(i, f) := (0, 0.0);
	if(kt == nil) {
		q := a.f * real (n - 1);
		i = int math->floor(q);
		f = q - real i;
	} else {
		for(i = n - 2; i > 0; i--)
			if(a.f >= kt[i])
				break;
		if(kt[i+1] > kt[i])
			f = (a.f - kt[i]) / (kt[i+1] - kt[i]);
		if(f > 1.0)
			f = 1.0;
	}
	if(mode == "spline" && d.hasattr(a.n, "keySplines")) {
		l := split(d.attr(a.n, "keySplines"), ';');
		for(j := 0; j < i && l != nil; j++)
			l = tl l;
		if(l != nil && len (p := numbers(hd l)) == 4)
			f = spline(p, f);
	}
	return (i, f);
}

rev(l: list of string): list of string
{
	r: list of string;
	for(; l != nil; l = tl l)
		r = hd l :: r;
	return r;
}

# y of the timing curve from 0,0 to 1,1 with control points p, at x
spline(p: array of real, x: real): real
{
	(lo, hi) := (0.0, 1.0);
	for(i := 0; i < 40; i++) {
		t := (lo + hi) / 2.0;
		if(bez(p[0], p[2], t) < x)
			lo = t;
		else
			hi = t;
	}
	return bez(p[1], p[3], lo);
}

bez(a, b, t: real): real
{
	u := 1.0 - t;
	return 3.0*u*u*t*a + 3.0*u*t*t*b + t*t*t;
}

# s as its numbers and what is between them: a piece before each number
# and one after the last
pieces(s: string): (list of string, list of real)
{
	w: list of string;
	v: list of real;
	from := 0;
	for(i := 0; i < len s; ) {
		j := i;
		if(s[j] == '-' || s[j] == '+')
			j++;
		k := j;
		while(j < len s && s[j] >= '0' && s[j] <= '9')
			j++;
		if(j < len s && s[j] == '.')
			for(j++; j < len s && s[j] >= '0' && s[j] <= '9'; j++)
				;
		if(j == k || j == k + 1 && s[k] == '.') {
			i++;
			continue;
		}
		if(j + 1 < len s && (s[j] == 'e' || s[j] == 'E') && (s[j+1] >= '0' && s[j+1] <= '9' || s[j+1] == '-' && j + 2 < len s && s[j+2] >= '0' && s[j+2] <= '9'))
			for(j += 2; j < len s && s[j] >= '0' && s[j] <= '9'; j++)
				;
		w = between_(s[from:i]) :: w;
		v = real s[i:j] :: v;
		from = i = j;
	}
	w = between_(s[from:]) :: w;
	r: list of string;
	for(; w != nil; w = tl w)
		r = hd w :: r;
	q: list of real;
	for(; v != nil; v = tl v)
		q = hd v :: q;
	return (r, q);
}

# commas and blanks between numbers are all one
between_(s: string): string
{
	for(i := 0; i < len s; i++)
		if(s[i] != ' ' && s[i] != ',' && s[i] != '\n' && s[i] != '\t' && s[i] != '\r')
			return trim(s);
	if(s == "")
		return "";
	return " ";
}

numbers(s: string): array of real
{
	(nil, v) := pieces(s);
	a := array[len v] of real;
	for(i := 0; v != nil; v = tl v)
		a[i++] = hd v;
	return a;
}

colour(s: string): (int, int)
{
	for(i := 0; i < len s && (s[i] == ' ' || s[i] >= '0' && s[i] <= '9' || s[i] == '.' || s[i] == '-'); i++)
		;
	if(i == len s)
		return (0, 0);
	return style->colorin(css->tokenize(s), 16rFF);
}

rgba(r, g, b, al: real): string
{
	return sys->sprint("rgba(%d,%d,%d,%g)", int r, int g, int b, al / 255.0);
}

# a value f of the way from a to b: colours, or numbers with the same
# round them; else one or the other
between(a, b: string, f: real): string
{
	(ok, ca) := colour(a);
	(ok2, cb) := colour(b);
	if(ok && ok2) {
		v := array[4] of real;
		for(i := 0; i < 4; i++) {
			sh := 24 - 8*i;
			(x, y) := (real ((ca >> sh) & 16rFF), real ((cb >> sh) & 16rFF));
			v[i] = x + (y - x)*f;
		}
		return rgba(v[0], v[1], v[2], v[3]);
	}
	(ok, a) = mixed(a, b, 1.0 - f, f);
	if(ok)
		return a;
	if(f < 0.5)
		return a;
	return b;
}

added(a, b: string): string
{
	(ok, ca) := colour(a);
	(ok2, cb) := colour(b);
	if(ok && ok2) {
		v := array[4] of {* => 255.0};
		for(i := 0; i < 3; i++) {
			sh := 24 - 8*i;
			v[i] = real ((ca >> sh) & 16rFF) + real ((cb >> sh) & 16rFF);
			if(v[i] > 255.0)
				v[i] = 255.0;
		}
		return rgba(v[0], v[1], v[2], v[3]);
	}
	if(trim(a) == "")
		return b;
	(ok, a) = mixed(a, b, 1.0, 1.0);
	if(ok)
		return a;
	return b;
}

# ka of a's numbers with kb of b's; not ok, and a, if they are not alike
mixed(a, b: string, ka, kb: real): (int, string)
{
	(wa, va) := pieces(a);
	(wb, vb) := pieces(b);
	if(va == nil || len va != len vb)
		return (0, a);
	r := "";
	for(; wa != nil; (wa, wb) = (tl wa, tl wb)) {
		(x, y) := (hd wa, hd wb);
		if(x != y) {
			# a unit one has and the other, 0 or a bare number, has not
			if(x == "" || x == " ")
				x = y;
			else if(y != "" && y != " ")
				return (0, a);
		}
		r += x;
		if(va != nil) {
			if(r != "" && r[len r - 1] >= '0' && r[len r - 1] <= '9')
				r += " ";
			r += sys->sprint("%g", ka * hd va + kb * hd vb);
			(va, vb) = (tl va, tl vb);
		}
	}
	return (1, r);
}

# a path's data: its style's d, or its attribute (SVG 2 Â§9.4)
pathof(d: ref Doc, n: int): string
{
	st := d.attr(n, "style");
	for(i := 0; i + 1 < len st; i++) {
		if(st[i] != 'd' || i > 0 && st[i-1] != ' ' && st[i-1] != ';' && st[i-1] != '\n' && st[i-1] != '\t')
			continue;
		for(j := i + 1; j < len st && st[j] != '(' && st[j] != ';'; j++)
			;
		(nil, l) := sys->tokenize(st[i+1:j], " \t\n");
		if(j >= len st || st[j] != '(' || l == nil || hd l != ":" && hd l != ":path")
			continue;
		for(j++; j < len st && st[j] != '"' && st[j] != '\''; j++)
			;
		for(k := j + 1; k < len st && st[k] != st[j]; k++)
			;
		if(k < len st)
			return st[j+1:k];
	}
	return d.attr(n, "d");
}

# animateMotion: a place along its path, or among its points, before
# the element's own transform
motion(d: ref Doc, a: ref Anim, vals: array of string, mode, cur: string): (int, string)
{
	data := d.attr(a.n, "path");
	for(c := d.nodes[a.n].first; c != 0; c = d.nodes[c].next)
		if(d.nodes[c].kind == Dom->Element && d.nodes[c].name == "mpath") {
			h := d.attr(c, "href");
			if(h == "")
				h = d.attr(c, "xlink:href");
			if(len h > 1 && h[0] == '#' && (t := byid(d, h[1:])) != 0)
				data = pathof(d, t);
		}
	pl: list of array of real;
	if(data != "") {
		(o, nil) := shape->pathdata(data);
		if(o != nil)
			pl = o.flat();
	} else if(len vals > 0) {
		p := array[2 * len vals] of real;
		for(i := 0; i < len vals; i++) {
			v := numbers(vals[i]);
			(p[2*i], p[2*i+1]) = (0.0, 0.0);
			if(len v > 0)
				p[2*i] = v[0];
			if(len v > 1)
				p[2*i+1] = v[1];
		}
		if(mode != "paced") {
			(i, f) := place(d, a, len vals, mode);
			if(i + 1 < len vals)
				return placed(p[2*i] + (p[2*i+2] - p[2*i])*f, p[2*i+1] + (p[2*i+3] - p[2*i+1])*f, 0.0, cur);
			return placed(p[2*i], p[2*i+1], 0.0, cur);
		}
		pl = p :: nil;
	}
	if(pl == nil)
		return (0, nil);
	f := a.f;
	if((kp := array_(split(d.attr(a.n, "keyPoints"), ';'))) != nil && len kp > 1) {
		(i, g) := place(d, a, len kp, "linear");
		f = real kp[i];
		if(i + 1 < len kp)
			f += (real kp[i+1] - f) * g;
	}
	total := 0.0;
	for(l := pl; l != nil; l = tl l)
		for(i := 2; i + 1 < len hd l; i += 2)
			total += math->hypot((hd l)[i] - (hd l)[i-2], (hd l)[i+1] - (hd l)[i-1]);
	s := total * f;
	(x, y, ang) := ((hd pl)[0], (hd pl)[1], 0.0);
walk:
	for(l = pl; l != nil; l = tl l) {
		p := hd l;
		for(i := 2; i + 1 < len p; i += 2) {
			(dx, dy) := (p[i] - p[i-2], p[i+1] - p[i-1]);
			w := math->hypot(dx, dy);
			if(w <= 0.0)
				continue;
			ang = math->atan2(dy, dx) * 180.0 / Math->Pi;
			if(s <= w) {
				(x, y) = (p[i-2] + dx*s/w, p[i-1] + dy*s/w);
				break walk;
			}
			(x, y) = (p[i], p[i+1]);
			s -= w;
		}
	}
	case r := trim(d.attr(a.n, "rotate")) {
	"auto" =>	;
	"auto-reverse" =>	ang += 180.0;
	* =>
		ang = 0.0;
		if(r != "")
			ang = real r;
	}
	return placed(x, y, ang, cur);
}

placed(x, y, ang: real, cur: string): (int, string)
{
	s := sys->sprint("translate(%g %g)", x, y);
	if(ang != 0.0)
		s += sys->sprint(" rotate(%g)", ang);
	if(cur != "")
		s += " " + cur;
	return (1, s);
}
