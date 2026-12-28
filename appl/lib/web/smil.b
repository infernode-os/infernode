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
	d.overlay(motioned(d, vals));
}

MOTION: con "\u0000motion";

# where elements are moved along paths: before their own transforms
motioned(d: ref Doc, vals: list of (int, string, string)): list of (int, string, string)
{
	r: list of (int, string, string);
	for(l := vals; l != nil; l = tl l) {
		(n, k, v) := hd l;
		if(k == MOTION) {
			own := d.own(n, "transform").t1;
			for(m := vals; m != nil; m = tl m)
				if((hd m).t0 == n && (hd m).t1 == "transform")
					own = (hd m).t2;
			r = (n, "transform", v + " " + own) :: r;
		} else {
			if(k == "transform") {
				for(m := vals; m != nil; m = tl m)
					if((hd m).t0 == n && (hd m).t1 == MOTION)
						break;
				if(m != nil)
					continue;
			}
			r = hd l :: r;
		}
	}
	return r;
}

valueat(d: ref Doc, n: int, attr: string, now: real): (int, string)
{
	on: list of ref Anim;
	for(i := 1; i < d.n; i++) {
		nd := d.nodes[i];
		if(nd == nil || nd.kind != Dom->Element || nd.ns != Dom->SVG || !animates(nd.name))
			continue;
		if((a := active(d, i, now, 0)) != nil && a.target == n && a.attr == attr)
			on = insert(a, on);
	}
	(got, cur) := (0, d.own(n, attr).t1);
	for(; on != nil; on = tl on) {
		(ok, v) := value(d, hd on, cur);
		if(ok)
			(got, cur) = (1, v);
	}
	return (got, cur);
}

# now by the clock of the svg n is in, which its script may have set
# (to the time \0svgtime gives) or set and left to run (T@when)
clockof(d: ref Doc, n: int, now: real, settled: int): (real, int)
{
	for(p := n; p != 0; p = d.nodes[p].parent)
		if(d.nodes[p].ns == Dom->SVG && d.nodes[p].name == "svg" && (v := d.attr(p, "\u0000svgtime")) != "") {
			at := -1.0;
			for(i := 0; i < len v; i++)
				if(v[i] == '@') {
					at = real v[i+1:];
					v = v[0:i];
				}
			(t, was) := (real v, settled);
			if(at >= 0.0 && !was && now > at)
				t += now - at;
			(now, settled) = (t, 0);
		}
	return (now, settled);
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
		# [hours:]minutes:seconds[.fraction], two digits each but the hours
		t := 0.0;
		if(len l > 3)
			return (0, 0.0);
		for(first := len l == 3; l != nil; (l, first) = (tl l, 0)) {
			p := hd l;
			n := len p;
			for(i := 0; i < len p; i++)
				if(p[i] == '.' && tl l == nil && i + 1 < len p && n == len p)
					n = i;
				else if(p[i] < '0' || p[i] > '9')
					return (0, 0.0);
			(ok, v) := number(p);
			if(!ok || n == 0 || !first && (n != 2 || v >= 60.0))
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
		attr = MOTION;
	if(attr == "" || attr == "id" || nd.name == "animateTransform" && attr != "transform" && attr != "gradientTransform" && attr != "patternTransform")
		return nil;
	if(attr == "href" || attr == "xlink:href") {
		if(d.attr(n, "attributeType") == "CSS")
			return nil;
		attr = "href";
		if(!d.hasattr(target, "href") && d.hasattr(target, "xlink:href"))
			attr = "xlink:href";
	}
	(now, settled) = clockof(d, n, now, settled);
	if(!switched(d, n))
		return nil;
	(begun, dur, end) := times(d, n, now, 0);
	if((iv := d.attr(n, "\u0000iv")) != "") {	# (as its script engine has it: lib/js/smil.js)
		(nil, w) := sys->tokenize(iv, " ");
		if(len w != 2 || real hd w > now + 1.0e-6)
			return nil;
		(begun, end) = (real hd w, real hd tl w);
	}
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

# a list of times or of key points, or nil and not ok
reals(s: string): (int, array of real)
{
	l := split(s, ';');
	if((r := rev(l)) != nil && hd r == "" && tl r != nil)
		l = rev(tl r);
	a := array[len l] of real;
	for(i := 0; l != nil; l = tl l) {
		(ok, v) := number(hd l);
		if(!ok || v < 0.0 || v > 1.0)
			return (0, nil);
		a[i++] = v;
	}
	return (1, a);
}

# whether what a says of the pace of its n values, or key points, fits
# them (SVG 2 �19.2.10); an animation it does not is none
fits(d: ref Doc, a: ref Anim, n: int, mode: string): int
{
	points := d.nodes[a.n].name == "animateMotion" && d.hasattr(a.n, "keyPoints");
	if(mode == "paced" && !points)
		return 1;
	if(points) {
		(ok, kp) := reals(d.attr(a.n, "keyPoints"));
		if(!ok || !d.hasattr(a.n, "keyTimes"))
			return 0;
		n = len kp;
	}
	if(d.hasattr(a.n, "keyTimes")) {
		(ok, kt) := reals(d.attr(a.n, "keyTimes"));
		if(!ok || len kt != n || kt[0] != 0.0 || mode != "discrete" && n > 1 && kt[n-1] != 1.0)
			return 0;
		for(i := 1; i < n; i++)
			if(kt[i] < kt[i-1])
				return 0;
	}
	if(mode == "spline") {
		l := split(d.attr(a.n, "keySplines"), ';');
		if((r := rev(l)) != nil && hd r == "" && tl r != nil)
			l = tl r;
		if(len l != n - 1)
			return 0;
		for(; l != nil; l = tl l) {
			v := numbers(hd l);
			if(len v != 4)
				return 0;
			for(i := 0; i < 4; i++)
				if(v[i] < 0.0 || v[i] > 1.0)
					return 0;
		}
	}
	return 1;
}

# whether v is a value attr takes: those whose animation Charon would
# else show of something that is none
# whether v is numbers, with units or without them
measures(v: string, units: int): int
{
	if(len (v = trim(v)) > 5 && v[0:5] == "calc(")
		return units;
	(nil, l) := sys->tokenize(v, " ,\t\r\n");
	for(; l != nil; l = tl l) {
		s := hd l;
		k := len s;
		while(k > 0 && (s[k-1] >= 'a' && s[k-1] <= 'z' || s[k-1] >= 'A' && s[k-1] <= 'Z' || s[k-1] == '%'))
			k--;
		if(k == 0 || k < len s && !units)
			return 0;
		for(k--; k >= 0; k--)
			if(!(s[k] >= '0' && s[k] <= '9' || s[k] == '.' || s[k] == '-' || s[k] == '+' || s[k] == 'e' || s[k] == 'E'))
				return 0;
	}
	return 1;
}

taken(attr, v: string): int
{
	case attr {
	"fill" or "stroke" or "color" or "stop-color" or "flood-color" or "lighting-color" or
	"opacity" or "fill-opacity" or "stroke-opacity" or "stop-opacity" or "flood-opacity" or
	"visibility" or "display" or "fill-rule" or "clip-rule" =>
		return v == "" || style->holds(attr + ": " + v);
	"width" or "height" or "cx" or "cy" or "r" or "rx" or "ry" or "x1" or "y1" or "x2" or "y2" =>
		# a number and its unit, or calc()
		v = trim(v);
		if(v == "" || len v > 5 && v[0:5] == "calc(")
			return 1;
		(w, n) := pieces(v);
		if(len n != 1 || hd w != "")
			return 0;
		for(i := 0; i < len v; i++)
			if(v[i] == ' ' || v[i] == '\t' || v[i] == '\n')
				return 0;
		case hd tl w {
		"" or "px" or "cm" or "mm" or "in" or "pt" or "pc" or "em" or "ex" or "%" or "rem" or "vw" or "vh" or "ch" or "q" or "Q" or "vmin" or "vmax" =>
			return 1;
		}
		return 0;
	"d" =>
		return trim(v) == "" || trim(v) == "none" || trim(v) == "inherit" || pathsegs(v).t0;
	"points" or "rotate" or "order" or "stdDeviation" or "baseFrequency" or "radius" or "kernelMatrix" or "tableValues" or
	"k1" or "k2" or "k3" or "k4" or "scale" or "seed" or "bias" or "divisor" or "numOctaves" or "azimuth" or "elevation" or
	"pathLength" or "surfaceScale" or "specularConstant" or "specularExponent" or "diffuseConstant" =>
		return measures(v, 0);
	"x" or "y" or "dx" or "dy" =>
		return measures(v, 1);
	}
	return 1;
}

value(d: ref Doc, a: ref Anim, cur: string): (int, string)
{
	nd := d.nodes[a.n];
	if(nd.name == "set")
		return (d.hasattr(a.n, "to") && taken(a.attr, d.attr(a.n, "to")), d.attr(a.n, "to"));
	sum := d.attr(a.n, "additive") == "sum";
	ty := "";
	if(nd.name == "animateTransform") {
		ty = trim(d.attr(a.n, "type"));
		if(ty == "")
			ty = "translate";
	}
	if(a.attr == "orient" && cur == "")
		cur = "0";
	vals: array of string;
	toed := 0;
	if(d.hasattr(a.n, "values")) {
		vals = array_(split(d.attr(a.n, "values"), ';'));
		if(len vals > 1 && vals[len vals - 1] == "")
			vals = vals[0:len vals - 1];
	} else if(d.hasattr(a.n, "to")) {
		from := cur;
		if(d.hasattr(a.n, "from"))
			from = trim(d.attr(a.n, "from"));
		else if(ty != "" || nd.name == "animateMotion")
			from = "0";
		else
			toed = 1;
		vals = array[] of {from, trim(d.attr(a.n, "to"))};
		if(toed) {
			sum = 0;
			if(a.attr == "d" && trim(from) == "")
				return (a.f > 0.5 && taken("d", vals[1]), vals[1]);
		}
	} else if(d.hasattr(a.n, "by")) {
		b := trim(d.attr(a.n, "by"));
		if(d.hasattr(a.n, "from")) {
			from := trim(d.attr(a.n, "from"));
			if(a.attr == "d" && (from == "" || b == ""))
				return (0, nil);
			(ok, v) := adds(d, a, from, b);
			if(!ok)
				return (0, nil);
			vals = array[] of {from, v};
		} else {
			if(b == "" || ty == "" && nd.name != "animateMotion" && (!adds(d, a, cur, b).t0 || !blend(d, a, b, b, 1.0, 1.0, 0.0).t0))
				return (0, nil);
			vals = array[] of {zero(b), b};
			if(nd.name == "animateMotion")
				vals[0] = "0";
			sum = 1;
		}
	} else if(nd.name != "animateMotion")
		return (0, nil);
	mode := trim(d.attr(a.n, "calcMode"));
	case mode {
	"discrete" or "paced" or "spline" or "linear" =>	;
	* =>
		mode = "linear";
		if(nd.name == "animateMotion")
			mode = "paced";
	}
	if(nd.name == "animateMotion")
		return motion(d, a, vals, mode, sum, cur);
	if(len vals == 0 || !fits(d, a, len vals, mode))
		return (0, nil);
	for(i := 0; i < len vals; i++)
		if(!taken(a.attr, vals[i]) || ty != "" && !measures(vals[i], 0))
			return (0, nil);
	for(i = 0; i < len vals; i++)
		if(cmp("inherit", vals[i]))
			vals[i] = inherited(d, a);
	last := vals[len vals - 1];
	if(ty != "") {
		for(i = 0; i < len vals; i++)
			vals[i] = padded(ty, vals[i]);
		last = vals[len vals - 1];
	}
	# what goes from no value to another in steps does so at each its turn
	if(mode != "discrete")
		for(i = 0; i + 1 < len vals; i++)
			if(!blend(d, a, vals[i], vals[i+1], 1.0, 0.0, 0.0).t0) {
				if(toed && a.attr != "display" && a.attr != "visibility")
					return (1, last);
				if(len vals == 2) {
					if(a.f > 0.5 || a.f == 0.5 && len numbers(last) > 0)
						return (1, last);
					return (1, vals[0]);
				}
				mode = "discrete";
				break;
			}
	(j, f) := place(d, a, vals, mode);
	v := vals[j];
	if(j + 1 < len vals && f > 0.0)
		(nil, v) = blend(d, a, vals[j], vals[j+1], 1.0 - f, f, f);
	if(a.loops > 0 && !toed && trim(d.attr(a.n, "accumulate")) == "sum") {
		(ok, w) := blend(d, a, v, last, 1.0, real a.loops, 0.0);
		if(ok)
			v = w;
	}
	if(ty != "") {
		v = ty + "(" + v + ")";
		if(sum && cur != "")
			v = cur + " " + v;
	} else if(sum && trim(cur) != "") {
		(ok, w) := adds(d, a, cur, v);
		if(ok)
			v = w;
		else if(a.attr == "d")
			return (0, nil);
	}
	case a.attr {
	"targetX" or "targetY" or "numOctaves" or "order" =>
		w := numbers(v);
		v = "";
		for(i = 0; i < len w; i++)
			v += sys->sprint(" %d", int w[i]);
		v = trim(v);
	}
	return (1, v);
}

# what a's target would have from what it is in
inherited(d: ref Doc, a: ref Anim): string
{
	for(n := d.nodes[a.target].parent; n != 0; n = d.nodes[n].parent) {
		if(d.nodes[n].kind != Dom->Element)
			continue;
		if(a.attr == "d")
			return pathof(d, n);	# (not inherited: its parent's)
		v := prop(d.attr(n, "style"), a.attr);
		if(v == "")
			v = d.own(n, a.attr).t1;
		if(v != "" && !cmp("inherit", v))
			return v;
	}
	return "";
}

# a transform's numbers, all of them
padded(ty, s: string): string
{
	v := numbers(s);
	n := len v;
	if(n == 0)
		return s;
	case ty {
	"translate" =>
		if(n == 1)
			return sys->sprint("%g 0", v[0]);
	"scale" =>
		if(n == 1)
			return sys->sprint("%g %g", v[0], v[0]);
	"rotate" =>
		if(n == 1)
			return sys->sprint("%g 0 0", v[0]);
	}
	return s;
}

# which of its n values the animation is at, and how far to the next
place(d: ref Doc, a: ref Anim, vals: array of string, mode: string): (int, real)
{
	n := len vals;
	kt: array of real;
	if(mode != "paced" && d.hasattr(a.n, "keyTimes")) {
		(nil, kt) = reals(d.attr(a.n, "keyTimes"));
		if(len kt != n)
			kt = nil;
	}
	if(mode == "paced" && n > 2)
		kt = paces(d, a, vals);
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

# when a goes from each of its values to the next at one speed; nil if
# there is no distance between them
paces(d: ref Doc, a: ref Anim, vals: array of string): array of real
{
	n := len vals;
	t := array[n] of { * => 0.0};
	for(i := 1; i < n; i++) {
		(x, y) := (numbers(vals[i-1]), numbers(vals[i]));
		(ok, p) := colour(d, a.target, vals[i-1]);
		(ok2, q) := colour(d, a.target, vals[i]);
		w := 0.0;
		if(ok && ok2) {
			for(k := 0; k < 3; k++)
				w += (q[k] - p[k]) * (q[k] - p[k]);
		} else if(len x == len y)
			for(k := 0; k < len x; k++)
				w += (y[k] - x[k]) * (y[k] - x[k]);
		t[i] = t[i-1] + math->sqrt(w);
	}
	if(t[n-1] <= 0.0)
		return nil;
	for(i = 1; i < n; i++)
		t[i] /= t[n-1];
	return t;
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

# s as a colour of n's: red, green, blue and alpha
colour(d: ref Doc, n: int, s: string): (int, array of real)
{
	for(i := 0; i < len s && (s[i] == ' ' || s[i] >= '0' && s[i] <= '9' || s[i] == '.' || s[i] == '-'); i++)
		;
	if(i == len s)
		return (0, nil);
	if(len s > 5 && s[0:5] == "rgba(" && len (w := numbers(s)) == 4)
		return (1, array[] of {w[0], w[1], w[2], w[3] * 255.0});
	(ok, c) := style->colorin(css->tokenize(s), 16rFF);
	if(!ok)
		return (0, nil);
	if(cmp("currentcolor", unescaped(s)))
		c = colourof(d, n);
	v := array[4] of real;
	for(i = 0; i < 4; i++)
		v[i] = real ((c >> (24 - 8*i)) & 16rFF);
	return (1, v);
}

cmp(a, b: string): int
{
	b = trim(b);
	if(len a != len b)
		return 0;
	for(i := 0; i < len a; i++) {
		c := b[i];
		if(c >= 'A' && c <= 'Z')
			c += 'a' - 'A';
		if(c != a[i])
			return 0;
	}
	return 1;
}

unescaped(s: string): string
{
	r := "";
	for(i := 0; i < len s; i++)
		if(s[i] != '\\')
			r[len r] = s[i];
	return r;
}

# n's color, as its attribute or style, or those of what it is in, say
colourof(d: ref Doc, n: int): int
{
	for(; n != 0; n = d.nodes[n].parent) {
		if(d.nodes[n].kind != Dom->Element)
			continue;
		v := prop(d.attr(n, "style"), "color");
		if(v == "")
			v = d.own(n, "color").t1;
		if(v != "" && !cmp("currentcolor", v) && !cmp("inherit", v)) {
			(ok, c) := style->colorin(css->tokenize(v), 16rFF);
			if(ok)
				return c;
		}
	}
	return 16rFF;
}

# what a style attribute gives a property
prop(st, name: string): string
{
	r := "";
	for(l := split(st, ';'); l != nil; l = tl l) {
		w := hd l;
		for(i := 0; i < len w && w[i] != ':'; i++)
			;
		if(i < len w && trim(w[0:i]) == name)
			r = trim(w[i+1:]);
	}
	return r;
}

rgba(v: array of real): string
{
	for(i := 0; i < 4; i++)
		if(v[i] > 255.0)
			v[i] = 255.0;
		else if(v[i] < 0.0)
			v[i] = 0.0;
	return sys->sprint("rgba(%.6g,%.6g,%.6g,%.6g)", v[0], v[1], v[2], v[3] / 255.0);
}

# nothing of what v is some of: what a by animation begins from
zero(v: string): string
{
	(ok, segs) := pathsegs(v);
	if(ok && segs != nil) {
		for(l := segs; l != nil; l = tl l)
			for(i := 0; i < len (hd l).t1; i++)
				(hd l).t1[i] = 0.0;
		return pathtext(segs);
	}
	(ok2, w) := mixed(nil, nil, v, v, 0.0, 0.0, 0.0);
	if(ok2)
		return w;
	return "rgba(0,0,0,0)";
}

adds(d: ref Doc, a: ref Anim, x, y: string): (int, string)
{
	if(trim(x) == "")
		return (a.attr != "d", y);
	return blend(d, a, x, y, 1.0, 1.0, 0.0);
}

# kx of x with ky of y, f of the way from one to the other: colours,
# paths of the same commands, or numbers with the same round them; not
# ok if they are not alike
blend(d: ref Doc, a: ref Anim, x, y: string, kx, ky, f: real): (int, string)
{
	(ok, cx) := colour(d, a.target, x);
	(ok2, cy) := colour(d, a.target, y);
	if(ok && ok2) {
		v := array[4] of real;
		for(i := 0; i < 4; i++)
			v[i] = kx*cx[i] + ky*cy[i];
		return (1, rgba(v));
	}
	if(ok || ok2)
		return (0, x);
	if(a.attr == "d") {
		(px, sx) := pathsegs(x);
		(py, sy) := pathsegs(y);
		if(!px || !py || sx == nil || len sx != len sy)
			return (0, x);
		return pathmix(sx, sy, kx, ky, f);
	}
	case a.attr {
	"stdDeviation" or "radius" or "baseFrequency" or "order" or "kernelUnitLength" =>
		(vx, vy) := (numbers(x), numbers(y));
		if(len vx == 1 && len vy == 2)
			x = sys->sprint("%g %g", vx[0], vx[0]);
		else if(len vx == 2 && len vy == 1)
			y = sys->sprint("%g %g", vy[0], vy[0]);
	}
	return mixed(d, a, x, y, kx, ky, f);
}

# how many pixels, or degrees, one of a unit is; 0 for what is no unit
per(d: ref Doc, a: ref Anim, u: string): real
{
	case u {
	"" or " " or "px" or "deg" =>	return 1.0;
	"cm" =>	return 96.0 / 2.54;
	"mm" =>	return 96.0 / 25.4;
	"in" =>	return 96.0;
	"pt" =>	return 4.0 / 3.0;
	"pc" =>	return 16.0;
	"rad" =>	return 180.0 / Math->Pi;
	"grad" =>	return 0.9;
	"turn" =>	return 360.0;
	}
	if(d == nil || a == nil)
		return 0.0;
	case u {
	"em" =>	return fontsize(d, a.target);
	"ex" =>	return fontsize(d, a.target) / 2.0;
	"%" =>
		(w, h) := port(d, a.target);
		case a.attr {
		"x" or "cx" or "rx" or "fx" or "width" or "x1" or "x2" or "dx" or "startOffset" or "textLength" or "markerWidth" or "refX" =>
			return w / 100.0;
		"y" or "cy" or "ry" or "fy" or "height" or "y1" or "y2" or "dy" or "markerHeight" or "refY" =>
			return h / 100.0;
		}
		return math->sqrt((w*w + h*h) / 2.0) / 100.0;
	}
	return 0.0;
}

fontsize(d: ref Doc, n: int): real
{
	for(; n != 0; n = d.nodes[n].parent)
		if(d.nodes[n].kind == Dom->Element) {
			v := prop(d.attr(n, "style"), "font-size");
			if(v == "")
				v = d.attr(n, "font-size");
			if(len (w := numbers(v)) == 1 && w[0] > 0.0 && (len v < 2 || v[len v - 1] != '%' && v[len v - 1] != 'm'))
				return w[0];
		}
	return 16.0;
}

# the size of what a percentage of n's is of
port(d: ref Doc, n: int): (real, real)
{
	for(n = d.nodes[n].parent; n != 0; n = d.nodes[n].parent)
		if(d.nodes[n].ns == Dom->SVG && d.nodes[n].name == "svg") {
			v := numbers(d.attr(n, "viewBox"));
			if(len v == 4 && v[2] > 0.0 && v[3] > 0.0)
				return (v[2], v[3]);
			(w, h) := (300.0, 150.0);
			(x, y) := (d.attr(n, "width"), d.attr(n, "height"));
			if(len (v = numbers(x)) == 1 && x[len x - 1] != '%')
				w = v[0];
			if(len (v = numbers(y)) == 1 && y[len y - 1] != '%')
				h = v[0];
			return (w, h);
		}
	return (300.0, 150.0);
}

# calc() of a sum of lengths, in pixels
summed(d: ref Doc, a: ref Anim, s: string): string
{
	s = trim(s);
	if(len s < 7 || s[0:5] != "calc(" || s[len s - 1] != ')')
		return s;
	(w, v) := pieces(s[5:len s - 1]);
	t := 0.0;
	k := 1.0;
	if(w != nil)
		w = tl w;
	for(; v != nil; (v, w) = (tl v, tl w)) {
		u := hd w;
		nk := 1.0;
		if(len u > 1 && (u[len u - 1] == '+' || u[len u - 1] == '-')) {
			if(u[len u - 1] == '-')
				nk = -1.0;
			u = trim(u[0:len u - 1]);
		}
		if((p := per(d, a, u)) == 0.0)
			return s;
		t += k * hd v * p;
		k = nk;
	}
	return sys->sprint("%g", t);
}

# ka of a's numbers with kb of b's; not ok, and a, if they are not alike
mixed(d: ref Doc, an: ref Anim, a, b: string, ka, kb, f: real): (int, string)
{
	(a, b) = (summed(d, an, a), summed(d, an, b));
	(wa, va) := pieces(a);
	(wb, vb) := pieces(b);
	if(va == nil || len va != len vb)
		return (0, a);
	(x, y) := (hd wa, hd wb);
	if(x != y)
		return (0, a);
	r := x;
	for((wa, wb) = (tl wa, tl wb); wa != nil; (wa, wb, va, vb) = (tl wa, tl wb, tl va, tl vb)) {
		(x, y) = (hd wa, hd wb);
		(p, q) := (hd va, hd vb);
		u := x;
		if(x != y) {
			# in one unit or the other
			(px, py) := (per(d, an, trim(x)), per(d, an, trim(y)));
			if(px == 0.0 || py == 0.0)
				return (0, a);
			if(f < 0.5)
				q *= py / px;
			else {
				p *= px / py;
				u = y;
				if(trim(y) == "" && x != "" && x[len x - 1] == ' ')
					u = y + " ";
			}
		}
		if(r != "" && r[len r - 1] >= '0' && r[len r - 1] <= '9')
			r += " ";
		r += sys->sprint("%.9g", ka * p + kb * q) + u;
		if(u != "" && u[len u - 1] != ' ' && tl wa != nil && u[len u - 1] != '(')
			r += " ";
	}
	return (1, r);
}

Seg: type (int, array of real);

# how many numbers a path's command takes
takes(c: int): int
{
	case c {
	'M' or 'm' or 'L' or 'l' or 'T' or 't' =>	return 2;
	'H' or 'h' or 'V' or 'v' =>	return 1;
	'C' or 'c' =>	return 6;
	'S' or 's' or 'Q' or 'q' =>	return 4;
	'A' or 'a' =>	return 7;
	'Z' or 'z' =>	return 0;
	}
	return -1;
}

# a path's data as its commands, each with its own numbers; not ok if it
# is not all a path's
turnround(r: list of Seg): list of Seg
{
	l: list of Seg;
	for(; r != nil; r = tl r)
		l = hd r :: l;
	return l;
}

# (one cut short by an error: 0, and what comes before it)
pathsegs(s: string): (int, list of Seg)
{
	r: list of Seg;
	i := 0;
	c := 0;
	first := 1;
	for(;;) {
		while(i < len s && (s[i] == ' ' || s[i] == '\t' || s[i] == '\n' || s[i] == '\r' || s[i] == ',' && !first))
			i++;
		if(i >= len s)
			break;
		if(takes(s[i]) >= 0)
			c = s[i++];
		else if(c == 0 || takes(c) == 0)
			return (0, turnround(r));
		else if(c == 'M')
			c = 'L';
		else if(c == 'm')
			c = 'l';
		if(first && c != 'M' && c != 'm')
			return (0, turnround(r));
		first = 0;
		v := array[takes(c)] of real;
		for(k := 0; k < len v; k++) {
			while(i < len s && (s[i] == ' ' || s[i] == '\t' || s[i] == '\n' || s[i] == '\r' || s[i] == ','))
				i++;
			j := i;
			if((c == 'A' || c == 'a') && (k == 3 || k == 4)) {	# a flag: one figure
				if(i >= len s || s[i] != '0' && s[i] != '1')
					return (0, turnround(r));
				v[k] = real (s[i++] - '0');
				continue;
			}
			if(j < len s && (s[j] == '-' || s[j] == '+'))
				j++;
			m := j;
			dot := 0;
			while(j < len s && (s[j] >= '0' && s[j] <= '9' || s[j] == '.' && !dot))
				if(s[j++] == '.')
					dot = 1;
			if(j - m - dot < 1 || s[j-1] == '.')
				return (0, turnround(r));
			if(j + 1 < len s && (s[j] == 'e' || s[j] == 'E') && (s[j+1] >= '0' && s[j+1] <= '9' || j + 2 < len s && (s[j+1] == '-' || s[j+1] == '+') && s[j+2] >= '0' && s[j+2] <= '9'))
				for(j += 2; j < len s && s[j] >= '0' && s[j] <= '9'; j++)
					;
			v[k] = real s[i:j];
			i = j;
		}
		r = (c, v) :: r;
	}
	l: list of Seg;
	for(; r != nil; r = tl r)
		l = hd r :: l;
	return (1, l);
}

pathtext(l: list of Seg): string
{
	r := "";
	for(; l != nil; l = tl l) {
		(c, v) := hd l;
		if(r != "")
			r += " ";
		r[len r] = c;
		for(i := 0; i < len v; i++)
			r += sys->sprint(" %.9g", v[i]);
	}
	return r;
}

upper(c: int): int
{
	if(c >= 'a' && c <= 'z')
		return c + 'A' - 'a';
	return c;
}

# seg from (x, y), with what it is from and the path from (sx, sy): from
# where it is, or from the origin
turned(c: int, v: array of real, x, y: real, rel: int): array of real
{
	w := array[len v] of real;
	w[0:] = v;
	k := 1.0;
	if(rel)
		k = -1.0;
	case upper(c) {
	'H' =>	w[0] += k*x;
	'V' =>	w[0] += k*y;
	'A' =>	(w[5], w[6]) = (w[5] + k*x, w[6] + k*y);
	* =>
		for(i := 0; i + 1 < len w; i += 2)
			(w[i], w[i+1]) = (w[i] + k*x, w[i+1] + k*y);
	}
	return w;
}

# where seg leaves off, begun at (x, y) in a subpath begun at (sx, sy)
after(c: int, v: array of real, x, y, sx, sy: real): (real, real, real, real)
{
	if(c >= 'a' && c <= 'z')
		v = turned(c, v, x, y, 0);
	n := len v;
	case upper(c) {
	'Z' =>	return (sx, sy, sx, sy);
	'H' =>	return (v[0], y, sx, sy);
	'V' =>	return (x, v[0], sx, sy);
	'M' =>	return (v[0], v[1], v[0], v[1]);
	}
	return (v[n-2], v[n-1], sx, sy);
}

pathabs(s: string): string
{
	(nil, l) := pathsegs(s);
	r: list of Seg;
	(x, y, sx, sy) := (0.0, 0.0, 0.0, 0.0);
	for(; l != nil; l = tl l) {
		(c, v) := hd l;
		if(c >= 'a') {
			w := v;
			if(len v > 0)
				w = turned(c, v, x, y, 0);
			r = (upper(c), w) :: r;
		} else
			r = hd l :: r;
		(x, y, sx, sy) = after(c, v, x, y, sx, sy);
	}
	for(; r != nil; r = tl r)
		l = hd r :: l;
	return pathtext(l);
}

pathmix(a, b: list of Seg, ka, kb, f: real): (int, string)
{
	r: list of Seg;
	(ax, ay, asx, asy) := (0.0, 0.0, 0.0, 0.0);
	(bx, by, bsx, bsy) := (0.0, 0.0, 0.0, 0.0);
	for(; a != nil && b != nil; (a, b) = (tl a, tl b)) {
		(ca, va) := hd a;
		(cb, vb) := hd b;
		if(upper(ca) != upper(cb))
			return (0, nil);
		c := ca;
		(ta, tb) := (va, vb);
		if(ca != cb && len va > 0) {
			# one from where it is, the other from the origin
			rel := cb >= 'a';
			c = cb;
			ta = turned(ca, va, ax, ay, rel);
		}
		v := array[len va] of real;
		for(i := 0; i < len v; i++)
			if(upper(c) == 'A' && (i == 3 || i == 4)) {
				v[i] = ta[i];
				if(f >= 0.5)
					v[i] = tb[i];
			} else
				v[i] = ka*ta[i] + kb*tb[i];
		r = (c, v) :: r;
		(ax, ay, asx, asy) = after(ca, va, ax, ay, asx, asy);
		(bx, by, bsx, bsy) = after(cb, vb, bx, by, bsx, bsy);
	}
	l: list of Seg;
	for(; r != nil; r = tl r)
		l = hd r :: l;
	return (1, pathtext(l));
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

# a point: two numbers and no more
point(s: string): (int, real, real)
{
	(w, v) := pieces(s);
	for(; w != nil; w = tl w)
		if(trim(hd w) != "")
			return (0, 0.0, 0.0);
	if(v == nil || len v > 2)
		return (0, 0.0, 0.0);
	if(tl v == nil)
		return (1, hd v, 0.0);
	return (1, hd v, hd tl v);
}

# animateMotion: a place along its path, or among its points
motion(d: ref Doc, a: ref Anim, vals: array of string, mode: string, sum: int, cur: string): (int, string)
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
	if(!sum)
		cur = "";
	pl: list of array of real;
	at: array of real;	# where each of its steps is
	if(data != "") {
		(ok, segs) := pathsegs(data);
		if(!ok || segs == nil)
			return (0, nil);
		at = array[2 * len segs] of real;
		(x, y, sx, sy) := (0.0, 0.0, 0.0, 0.0);
		for(i := 0; segs != nil; segs = tl segs) {
			(g, v) := hd segs;
			(x, y, sx, sy) = after(g, v, x, y, sx, sy);
			(at[i++], at[i++]) = (x, y);
		}
		(o, nil) := shape->pathdata(data);
		if(o != nil)
			pl = o.flat();
	} else if(len vals > 0) {
		at = array[2 * len vals] of real;
		for(i := 0; i < len vals; i++) {
			(ok, x, y) := point(vals[i]);
			if(!ok)
				return (0, nil);
			(at[2*i], at[2*i+1]) = (x, y);
		}
		pl = at :: nil;
	}
	n := len at / 2;
	if(n == 0)
		return (0, nil);
	(ex, ey) := (0.0, 0.0);
	if(trim(d.attr(a.n, "accumulate")) == "sum")
		(ex, ey) = (real a.loops * at[2*n-2], real a.loops * at[2*n-1]);
	points := d.hasattr(a.n, "keyPoints");
	if(points && mode == "paced")
		mode = "linear";
	if((data == "" || points || mode == "discrete") && !fits(d, a, n, mode))
		return (0, nil);
	f := a.f;
	if(points) {
		(nil, kp) := reals(d.attr(a.n, "keyPoints"));
		(i, g) := place(d, a, array[len kp] of string, mode);
		f = kp[i];
		if(i + 1 < len kp)
			f += (kp[i+1] - f) * g;
	} else if(mode == "discrete" || data == "" && mode != "paced") {
		(i, g) := place(d, a, array[n] of string, mode);
		(x, y) := (at[2*i], at[2*i+1]);
		if(i + 1 < n) {
			(dx, dy) := (at[2*i+2] - x, at[2*i+3] - y);
			return placed(d, a, x + dx*g + ex, y + dy*g + ey, math->atan2(dy, dx) * 180.0 / Math->Pi, cur);
		}
		ang := 0.0;
		if(n > 1)
			ang = math->atan2(y - at[2*i-1], x - at[2*i-2]) * 180.0 / Math->Pi;
		return placed(d, a, x + ex, y + ey, ang, cur);
	} else if(mode == "spline" && fits(d, a, 2, mode)) {
		(i, g) := place(d, a, array[2] of string, mode);
		f = real i + g;
	}
	total := 0.0;
	for(l := pl; l != nil; l = tl l)
		for(i := 2; i + 1 < len hd l; i += 2)
			total += math->hypot((hd l)[i] - (hd l)[i-2], (hd l)[i+1] - (hd l)[i-1]);
	s := total * f;
	(x, y, ang) := (at[0], at[1], 0.0);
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
	return placed(d, a, x + ex, y + ey, ang, cur);
}

# moved there, and turned as it says; ang is the way it goes
placed(d: ref Doc, a: ref Anim, x, y, ang: real, cur: string): (int, string)
{
	case r := trim(d.attr(a.n, "rotate")) {
	"auto" =>	;
	"auto-reverse" =>	ang += 180.0;
	* =>
		ang = 0.0;
		if(r != "")
			ang = real r;
	}
	s := sys->sprint("translate(%.9g %.9g)", x, y);
	if(ang != 0.0)
		s += sys->sprint(" rotate(%.9g)", ang);
	if(cur != "")
		s = cur + " " + s;
	return (1, s);
}
