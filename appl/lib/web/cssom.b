implement Cssom;

#
# Computed values in CSS's own syntax, for getComputedStyle.  Each
# property is written from the field of the style it is kept in; what
# only layout knows (a used width, an inset, a margin) is the
# caller's, browser.b's.  A property the engine does not have is nil,
# so that a script asking whether it is supported is told no:
# animations and transitions among them.
#

include "sys.m";
	sys: Sys;
include "draw.m";
include "math.m";
	math: Math;
include "web/dom.m";
include "web/css.m";
	css: Css;
include "web/style.m";
	style: Style;
	St, Len, Bg: import style;
include "web/shape.m";
	shape: Shape;
include "web/cssom.m";

dpr := 1.0;

init(s: Style, c: Css, r: real)
{
	if(sys == nil) {
		sys = load Sys Sys->PATH;
		math = load Math Math->PATH;
		shape = load Shape Shape->PATH;
	}
	style = s;
	css = c;
	shape->init(s);
	dpr = r;
}

# a number as CSS writes one: six figures, no exponent
num(r: real): string
{
	if(r == math->floor(r) && r < 1e9 && r > -1e9)
		return string int r;
	s := sys->sprint("%.6g", r);
	for(i := 0; i < len s; i++)
		if(s[i] == 'e') {
			s = sys->sprint("%.6f", r);
			while(s[len s - 1] == '0')
				s = s[0:len s - 1];
			if(s[len s - 1] == '.')
				s = s[0:len s - 1];
			break;
		}
	if(s == "-0")
		s = "0";
	return s;
}

length(r: real): string
{
	return num(r / dpr) + "px";
}

mathfns := array[] of {"sin", "cos", "tan", "asin", "acos", "atan", "atan2", "pow", "sqrt", "hypot", "log", "exp"};	# as style.b's

expr(e: ref Style->Expr): string
{
	if(e == nil)
		return "0px";
	case e.op {
	'n' =>
		if(e.pct == 0.0)
			return length(e.px);
		if(e.px == 0.0)
			return num(e.pct) + "%";
		return "(" + num(e.pct) + "% + " + length(e.px) + ")";
	'+' or '-' or '*' or '/' =>
		s := "(";
		for(i := 0; i < len e.kids; i++) {
			if(i > 0)
				s += sys->sprint(" %c ", e.op);
			s += expr(e.kids[i]);
		}
		return s + ")";
	}
	fnm := "";
	case e.op {
	'm' =>	fnm = "min";
	'M' =>	fnm = "max";
	'c' =>	fnm = "clamp";
	'o' =>	fnm = "mod";
	'e' =>	fnm = "rem";
	'a' =>	fnm = "abs";
	's' =>	fnm = "sign";
	'k' =>	return num(e.px);
	'A' or 'Z' =>
		f := "anchor(";
		sides := array[] of {"", "left", "right", "top", "bottom", "start", "end", "self-start", "self-end", "inside", "outside"};
		if(e.op == 'Z') {
			f = "anchor-size(";
			sides = array[] of {"", "width", "height", "block", "inline", "self-block", "self-inline"};
		}
		if(e.s != nil)
			f += untreed(e.s);
		w := "";
		if(e.pct >= 500.0)
			w = num(e.pct - 1000.0) + "%";
		else
			w = pick1(sides, int e.pct);
		if(w != "" && e.s != nil)
			f += " ";
		f += w;
		if(e.kids != nil)
			f += ", " + expr(e.kids[0]);
		return f + ")";
	'R' =>	fnm = "random";
	'f' =>	fnm = mathfns[int e.px];
	'g' =>	return num(e.px * 180.0 / 3.14159265358979323846) + "deg";
	't' =>	return num(e.px) + "s";
	* =>	fnm = "round";
	}
	s := fnm + "(";
	if(e.op == 'R')
		s += "fixed " + num(e.px) + ", ";
	for(i := 0; i < len e.kids; i++) {
		if(i > 0)
			s += ", ";
		k := expr(e.kids[i]);
		if(len k > 1 && k[0] == '(')
			k = k[1:len k - 1];
		s += k;
	}
	return s + ")";
}

autolen(auto: int, s: string): string
{
	if(auto)
		return "auto " + s;
	return s;
}

lenstr(l: Len): string
{
	if(l.e != nil && l.e.op == 'z') {
		# calc-size(): size by so much and so much more
		x: string;
		if(l.e.kids != nil)
			x = expr(l.e.kids[0]);
		else {
			one := num(l.e.pct) == "1";
			if(one)
				x = "size";
			else
				x = num(l.e.pct) + " * size";
			if(l.e.px != 0.0) {
				if(!one)
					x = "(" + x + ")";
				x = length(l.e.px) + " + " + x;
			}
			if(l.e.s != nil)
				x = num(real l.e.s) + "% + " + x;
		}
		return "calc-size(" + lenstr(Len(l.kind, 0.0, 0.0, nil)) + ", " + x + ")";
	}
	case l.kind {
	Style->Lpx =>
		if(l.pct == 0.0)
			return length(l.px);
		if(l.px == 0.0)
			return num(l.pct) + "%";
		if(l.px < 0.0)
			return "calc(" + num(l.pct) + "% - " + length(-l.px) + ")";
		return "calc(" + num(l.pct) + "% + " + length(l.px) + ")";
	Style->Lauto =>	return "auto";
	Style->Lnone =>	return "none";
	Style->Lnormal =>	return "normal";
	Style->Lnum =>	return num(l.px);
	Style->Lmin =>	return "min-content";
	Style->Lmax =>	return "max-content";
	Style->Lfit =>	return "fit-content";
	Style->Lstretch =>	return "stretch";
	Style->Lcontent =>	return "content";
	Style->Lcalc =>
		if(l.e.op == 'n' && l.e.px == 0.0 && l.e.pct == 0.0)
			return "0%";	# (style's zeropct)
		if(l.e.op == 'n' && l.e.pct == 0.0) {	# (a percentage is still in it)
			if(l.e.px < 0.0)
				return "calc(0% - " + length(-l.e.px) + ")";
			return "calc(0% + " + length(l.e.px) + ")";
		}
		s := expr(l.e);
		if(len s > 0 && s[0] == '(')
			return "calc" + s;
		return s;
	}
	return "auto";
}

# the colour property nm, c by its pixel
colourof(st: ref St, nm: string, c: int): string
{
	if(st.exact != nil) {
		p := style->exactof(st, nm);
		if(p == nil && c == Style->Ccurrent)
			p = style->exactof(st, "color");
		if(p != nil && (s := style->exacttext(p)) != nil)
			return s;
	}
	return colour(st, c);
}

colour(st: ref St, c: int): string
{
	if(c == Style->Ccurrent)
		c = st.color;
	(r, g, b, a) := (c >> 24 & 255, c >> 16 & 255, c >> 8 & 255, c & 255);
	if(a == 255)
		return sys->sprint("rgb(%d, %d, %d)", r, g, b);
	return sys->sprint("rgba(%d, %d, %d, %s)", r, g, b, alpha(a));
}

# the shortest decimal that rounds back to this alpha
alpha(a: int): string
{
	for(p := 1; p <= 3; p++) {
		t := sys->sprint("%.*f", p, real a / 255.0);
		if(int (real t * 255.0) == a)
			return num(real t);
	}
	return num(real a / 255.0);
}

pick1(names: array of string, i: int): string
{
	if(i < 0 || i >= len names)
		return names[0];
	return names[i];
}

# a border-shape's shape, a circle's or an ellipse's middle said only
# where it was
bshapestr(st: ref St, sh: ref Style->Bshape, def: int): string
{
	s := shapestr(st, sh, def);
	if(sh == nil || sh.kind != Style->SHellipse || sh.d == "at")
		return s;
	e := " at 50% 50%)";
	for(i := 0; i + len e <= len s; i++)
		if(s[i:i+len e] == e)
			return s[0:i] + s[i+len e-1:];
		else if(s[i] == '(' && i + len e <= len s && s[i+1:i+len e] == e[1:])
			return s[0:i+1] + s[i+len e-1:];
	return s;
}

displays := array[] of {
	"none", "contents", "block", "inline", "inline-block", "flow-root", "list-item",
	"flex", "inline-flex", "grid", "inline-grid", "table", "inline-table",
	"table-row-group", "table-header-group", "table-footer-group", "table-row",
	"table-cell", "table-column-group", "table-column", "table-caption",
	"grid-lanes", "inline-grid-lanes", "block math", "math",
};
positions := array[] of {"static", "relative", "absolute", "fixed", "sticky"};
floats := array[] of {"none", "left", "right"};
clears := array[] of {"none", "left", "right", "both"};
borders := array[] of {"none", "hidden", "solid", "dashed", "dotted", "double", "groove", "ridge", "inset", "outset", "auto"};
overflows := array[] of {"visible", "hidden", "clip", "scroll", "auto"};
visibilities := array[] of {"visible", "hidden", "collapse"};
aligns := array[] of {"start", "end", "left", "right", "center", "justify", "auto"};
valigns := array[] of {"baseline", "top", "middle", "bottom", "text-top", "text-bottom", "sub", "super"};
bidis := array[] of {"normal", "embed", "isolate", "bidi-override", "isolate-override", "plaintext"};
fontstyles := array[] of {"normal", "italic", "oblique"};
fits := array[] of {"fill", "contain", "cover", "none", "scale-down"};
modes := array[] of {"horizontal-tb", "vertical-rl", "vertical-lr", "sideways-rl", "sideways-lr"};
repeats := array[] of {"repeat", "no-repeat", "space", "round"};
bgboxes := array[] of {"border-box", "padding-box", "content-box", "text", "border-area", "border-area text", "no-clip"};
bistyles := array[] of {"stretch", "repeat", "round", "space"};
flexdirs := array[] of {"row", "row-reverse", "column", "column-reverse"};
flexwraps := array[] of {"nowrap", "wrap", "wrap-reverse"};
blends := array[] of {
	"normal", "multiply", "screen", "overlay", "darken", "lighten", "color-dodge", "color-burn",
	"hard-light", "soft-light", "difference", "exclusion", "hue", "saturation", "color", "luminosity", "plus-lighter",
};
alignments := array[] of {
	"normal", "stretch", "flex-start", "flex-end", "center", "baseline", "space-between",
	"space-around", "space-evenly", "left", "right", "auto", "flow-start", "flow-end", "last baseline",
};

# an alignment; bit: its place in St.safe
# font settings, given last first, in the order of their tags, the last
# said of each (Fonts 4 6.12, 8.2)
bytag(l: list of (string, real)): list of (string, real)
{
	r: list of (string, real);
	for(; l != nil; l = tl l) {
		(t, v) := hd l;
		a, b: list of (string, real);
		for(b = r; b != nil && (hd b).t0 < t; b = tl b)
			a = hd b :: a;
		if(b != nil && (hd b).t0 == t)
			continue;
		b = (t, v) :: b;
		for(; a != nil; a = tl a)
			b = hd a :: b;
		r = b;
	}
	return r;
}

alignment(st: ref St, a, bit: int): string
{
	s := pick1(alignments, a);
	if(a == Style->ALstart || a == Style->ALend) {
		side := "start";
		if(a == Style->ALend)
			side = "end";
		if(st.safe & bit << 8)
			s = "self-" + side;
		else if(st.safe & bit << 4)
			s = side;
		else
			s = "flow-" + side;
	}
	if(st.safe & bit)
		s = "safe " + s;
	else if(st.unsafe & bit)
		s = "unsafe " + s;
	return s;
}

toks(v: array of ref Css->Tok, none: string): string
{
	if(len v == 0)
		return none;
	v = csspx(v);
	s := "";
	for(i := 0; i < len v; i++)
		if(v[i].kind != Css->Kws)
			s += " " + tight(css->tostring(v[i:i+1]));	# (a name and its number apart, whether the blank was kept or not)
	return s[1:];
}

# what style's lentoks has made pixels of the screen, as the page's
csspx(v: array of ref Css->Tok): array of ref Css->Tok
{
	if(dpr == 1.0)
		return v;
	r := array[len v] of ref Css->Tok;
	for(i := 0; i < len v; i++) {
		t := v[i];
		if(t.kind == Css->Kdimension && t.s == "px")
			t = ref Css->Tok(t.kind, t.s, t.n / dpr, t.flag, nil, nil);
		else if(t.kids != nil)
			t = ref Css->Tok(t.kind, t.s, t.n, t.flag, csspx(t.kids), t.raw);
		r[i] = t;
	}
	return r;
}

# with no blank before a comma, unless there are strings in it
tight(s: string): string
{
	r := "";
	for(i := 0; i < len s; i++) {
		if(s[i] == '"')
			return s;
		if(s[i] != ' ' || i+1 >= len s || s[i+1] != ',')
			r[len r] = s[i];
	}
	return r;
}

small(s: string): string
{
	for(i := 0; i < len s; i++)
		if(s[i] >= 'A' && s[i] <= 'Z')
			s[i] += 'a' - 'A';
	return s;
}

family(st: ref St): string
{
	s := "";
	l := st.family;
	if(st.famsaid != nil)
		l = st.famsaid;
	for(; l != nil; l = tl l) {
		f := hd l;
		if(s != "")
			s += ", ";
		q := f == "";
		if(len f > 1 && f[0] == '"')
			(f, q) = (f[1:], 1);	# (a generic family's name, quoted)
		case small(f) {
		"inherit" or "initial" or "unset" or "revert" or "revert-layer" or "default" =>
			q = 1;
		}
		for(i := 0; i < len f; i++)
			if(f[i] == ' ' && i > 0 && f[i-1] != ' ' && i+1 < len f && !(f[i+1] >= '0' && f[i+1] <= '9'))
				;	# (a name of several words)
			else if(!(f[i] >= 'a' && f[i] <= 'z' || f[i] >= 'A' && f[i] <= 'Z' || f[i] >= '0' && f[i] <= '9' && i > 0 || f[i] == '-' || f[i] == '_' || f[i] >= 16r80))
				q = 1;
		if(f == "\u0001")
			(f, q) = ("", 1);	# the empty name
		if(q)
			s += "\"" + f + "\"";
		else
			s += f;
	}
	return s;
}

# a URL, and what css.b's reqmods put after it, in the order they are said
urltext(s: string): string
{
	u, c, i, r: string;
	(u, s) = cutmod(s);
	while(s != nil) {
		m: string;
		(m, s) = cutmod(s[1:]);
		(k, v) := (m, "");
		for(j := 0; j < len m; j++)
			if(m[j] == '=') {
				(k, v) = (m[0:j], m[j+1:]);
				break;
			}
		case k {
		"cors" =>	c = " cross-origin(" + v + ")";
		"integrity" =>	i = " integrity(\"" + v + "\")";
		"referrer" =>	r = " referrer-policy(" + v + ")";
		}
	}
	return "url(\"" + u + "\"" + c + i + r + ")";
}

cutmod(s: string): (string, string)
{
	for(i := 0; i < len s; i++)
		if(s[i] == 1)
			return (s[0:i], s[i:]);
	return (s, nil);
}

# an image: its url, or its function with the colours in it computed
image(st: ref St, t: ref Css->Tok): string
{
	if(t.kind == Css->Kurl && len t.kids == 1 && t.kids[0].kind == Css->Kfunction && t.kids[0].s == "image-set") {
		# (style's imageset: an image, its resolution and its type or nil, each option)
		a := t.kids[0].kids;
		r := "image-set(";
		for(i := 0; i + 2 < len a; i += 3) {
			if(i > 0)
				r += ", ";
			r += image(st, a[i]) + " " + num(a[i+1].n) + "dppx";
			if(a[i+2].kind == Css->Kfunction)
				r += " " + css->tostring(a[i+2:i+3]);
		}
		return r + ")";
	}
	if(t.kind == Css->Kurl)
		return urltext(t.s);
	if(t.kind != Css->Kfunction)
		return css->tostring(array[] of {t});
	if(t.s == "linear-gradient" && t.n == 2.0) {	# (style's plainimage)
		for(i := 0; i < len t.kids && t.kids[i].kind != Css->Kcomma; i++)
			;
		(ok, c) := style->color(t.kids[0:i]);
		if(ok)
			return "image(" + colour(st, c) + ")";
	}
	s := "";
	for(i := 0; i < len t.kids; i++) {
		k := t.kids[i];
		case k.kind {
		Css->Kws =>
			if(i + 1 < len t.kids && t.kids[i+1].kind != Css->Kcomma && s != "" && s[len s - 1] != ' ')
				s += " ";
		Css->Kcomma =>
			s += ", ";
		Css->Kident or Css->Khash or Css->Kfunction =>
			(ok, c) := style->color(array[] of {k});
			x: string;
			if(ok && k.kind == Css->Kfunction && (p := style->exactcolour(k, st.color)) != nil && (x = style->exacttext(p)) != nil)
				s += x;
			else if(ok)
				s += colour(st, c);
			else
				s += image(st, k);
		Css->Kdimension =>
			case k.s {	# (an angle in degrees)
			"turn" =>	k = ref Css->Tok(k.kind, "deg", k.n * 360.0, 0, nil, nil);
			"grad" =>	k = ref Css->Tok(k.kind, "deg", k.n * 0.9, 0, nil, nil);
			"rad" =>	k = ref Css->Tok(k.kind, "deg", k.n * 180.0 / Math->Pi, 0, nil, nil);
			}
			if(k.s == "deg")
				s += num(k.n) + "deg";
			else if(k.s == "px")
				s += length(k.n);	# (of the screen's, as style made it)
			else
				s += css->tostring(array[] of {k});
		* =>
			s += css->tostring(array[] of {k});
		}
	}
	if(len t.s > 9 && t.s[len t.s - 9:] == "-gradient" && t.s[0] != '-')
		s = css->gradienttext(atplace(s));
	if(len s > 9 && s[0:9] == "from 0deg" && (s[9] == ' ' || s[9] == ','))
		for(s = s[10:]; s != "" && s[0] == ' '; )
			s = s[1:];
	return t.s + "(" + s + ")";
}

# a gradient's arguments with its centre, at <position>, two lengths
atplace(s: string): string
{
	(b, e, depth) := (-1, len s, 0);
	for(i := 0; i < e; i++)
		case s[i] {
		'(' =>	depth++;
		')' =>	depth--;
		',' =>
			if(depth == 0)
				e = i;
		* =>
			if(depth == 0 && b < 0 && i + 3 < e && s[i:i+3] == "at " && (i == 0 || s[i-1] == ' '))
				b = i + 3;
			else if(depth == 0 && b >= 0 && i > b && i + 3 < e && s[i:i+3] == "in " && s[i-1] == ' ')
				e = i - 1;
		}
	if(b < 0)
		return s;
	w := array[4] of string;
	n := 0;
	j := b;
	for(i = b; i <= e; i++) {
		if(i < e && (depth > 0 || s[i] != ' ')) {
			if(s[i] == '(')
				depth++;
			else if(s[i] == ')')
				depth--;
			continue;
		}
		if(i > j) {
			if(n == len w)
				return s;
			w[n++] = s[j:i];
		}
		j = i + 1;
	}
	(x, y) := ("50%", "50%");
	seen := 0;
	for(i = 0; i < n; i++) {
		off: string;
		if(n > 2 && i + 1 < n && iskey(w[i]) && !iskey(w[i+1]))
			off = w[i+1];
		case w[i] {
		"left" =>	x = atside(0, off);
		"right" =>	x = atside(1, off);
		"top" =>	y = atside(0, off);
		"bottom" =>	y = atside(1, off);
		"center" =>	;
		* =>
			if(seen == 0 && w[0] != "top" && w[0] != "bottom")
				x = w[i];
			else
				y = w[i];
		}
		if(off != nil)
			i++;
		seen++;
	}
	was := "";	# (a size is none under 0, a calculation's result too)
	for(i = 0; i < b - 3; ) {
		for(j = i; j < b - 3 && s[j] != ' '; j++)
			;
		if(s[i] == '-' && suffix(s[i:j], "px"))
			was += "0px ";
		else
			was += s[i:j] + " ";
		i = j + 1;
	}
	if(x == "50%" && y == "50%") {	# (the usual place is not said)
		if(was == "") {
			for(; e < len s && (s[e] == ',' || s[e] == ' '); e++)
				;
			return s[e:];
		}
		return was[0:len was - 1] + s[e:];
	}
	return was + "at " + x + " " + y + s[e:];
}

iskey(s: string): int
{
	return s == "left" || s == "right" || s == "top" || s == "bottom" || s == "center";
}

atside(far: int, off: string): string
{
	if(off == nil) {
		if(far)
			return "100%";
		return "0%";
	}
	if(!far)
		return off;
	if(off[len off - 1] == '%')
		return num(100.0 - real off[0:len off - 1]) + "%";
	if(off[0] == '-')
		return "calc(100% + " + off[1:] + ")";
	return "calc(100% - " + off + ")";
}

maskmodes := array[] of {"match-source", "alpha", "luminance"};
composites := array[] of {"add", "subtract", "intersect", "exclude"};

# a list of background layers' values, nil for a property that is none
atleast0(l: Len): string
{
	if(l.kind == Style->Lpx && l.pct == 0.0 && l.e == nil && l.px < 0.0)
		return "0px";
	return lenstr(l);
}

layers(st: ref St, bg: array of ref Bg, prop: string): string
{
	if(len bg == 0)
		bg = array[] of {ref Bg(nil, Style->Rrepeat, Style->Rrepeat, Len(Style->Lpx, 0.0, 0.0, nil), Len(Style->Lpx, 0.0, 0.0, nil),
			Len(Style->Lauto, 0.0, 0.0, nil), Len(Style->Lauto, 0.0, 0.0, nil), Style->BOXborder, Style->BOXpadding, 0, 0, 0, 0, 0, 0)};
	s := "";
	for(i := 0; i < len bg; i++) {
		b := bg[i];
		if(i > 0)
			s += ", ";
		case prop {
		"image" =>
			if(b.img == nil)
				s += "none";
			else
				s += image(st, b.img);
		"position" =>
			s += bgpos(b.posx) + " " + bgpos(b.posy);
		"position-x" =>
			s += bgpos(b.posx);
		"position-y" =>
			s += bgpos(b.posy);
		"size" =>
			if(b.sizex.kind == Style->Lcontent) {
				if(b.sizex.px == -2.0)
					s += "contain";
				else
					s += "cover";
			} else if(b.sizex.kind == Style->Lauto && b.sizey.kind == Style->Lauto)
				s += "auto";
			else {
				s += atleast0(b.sizex) + " " + atleast0(b.sizey);
			}
		"repeat" =>
			if(b.rx == b.ry)
				s += pick1(repeats, b.rx);
			else if(b.rx == Style->Rrepeat && b.ry == Style->Rnorepeat)
				s += "repeat-x";
			else if(b.rx == Style->Rnorepeat && b.ry == Style->Rrepeat)
				s += "repeat-y";
			else
				s += pick1(repeats, b.rx) + " " + pick1(repeats, b.ry);
		"attachment" =>
			if(b.attfixed)
				s += "fixed";
			else if(b.attlocal)
				s += "local";
			else
				s += "scroll";
		"origin" =>
			s += boxname(b.origin, b.boxsaid & 15);
		"clip" =>
			s += boxname(b.clip, b.boxsaid>>4);
		"blend-mode" =>
			s += pick1(blends, b.blend);
		"mode" =>
			s += pick1(maskmodes, b.mode);
		"composite" =>
			s += pick1(composites, b.comp);
		* =>
			return nil;
		}
	}
	return s;
}

boxname(box, said: int): string
{
	case said {
	1 =>	return "fill-box";
	2 =>	return "stroke-box";
	3 =>	return "view-box";
	}
	return pick1(bgboxes, box);
}

bgpos(l: Len): string
{
	if(l.kind == Style->Lpx && l.px == 0.0)
		return num(l.pct) + "%";
	return lenstr(l);
}

shadows(st: ref St, a: array of ref Style->Shadow, box: int): string
{
	if(len a == 0)
		return "none";
	s := "";
	for(i := 0; i < len a; i++) {
		if(i > 0)
			s += ", ";
		c := "";
		if(a[i].exact != nil)
			c = style->exacttext(a[i].exact);
		if(c == "")
			c = colour(st, a[i].color);
		s += c + " " + length(a[i].x) + " " + length(a[i].y) + " " + length(a[i].blur);
		if(box)
			s += " " + length(a[i].spread);
		if(a[i].inset)
			s += " inset";
	}
	return s;
}

# whether one of a transform's functions is of three dimensions
intospace(l: array of ref Style->Tf): int
{
	for(i := 0; i < len l; i++)
		case (t := l[i]).kind {
		Style->TFrotate3d or Style->TFmatrix3d or Style->TFpersp =>
			return 1;
		Style->TFtranslate =>
			if(t.v != nil)
				return 1;
		Style->TFscale =>
			if(len t.v == 3)
				return 1;
		Style->TFmix =>
			if(intospace(t.a) || intospace(t.b))
				return 1;
		}
	return 0;
}

matrix(st: ref St, w, h: int): string
{
	if(!(st.tform & Style->TBset))
		return "none";
	m := shape->transform(st.tfown, real w, real h, 0.0, 0.0, 0.0);
	deep := intospace(st.tfown);
	for(i := 12; i < 15; i++)
		m[i] /= dpr;
	for(i = 3; i < 12; i += 4)
		m[i] *= dpr;
	if(deep) {	# (one that says nothing of the third dimension is of two)
		flat := 1;
		for(l := list of {2, 3, 6, 7, 8, 9, 11, 14}; l != nil; l = tl l)
			if(m[hd l] > 1e-9 || m[hd l] < -1e-9)
				flat = 0;
		for(l = list of {10, 15}; l != nil; l = tl l)
			if(m[hd l] - 1.0 > 1e-9 || m[hd l] - 1.0 < -1e-9)
				flat = 0;
		if(flat)
			deep = 0;
	}
	ix := array[] of {0, 1, 4, 5, 12, 13};
	s := "matrix(";
	if(deep) {
		ix = array[] of {0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15};
		s = "matrix3d(";
	}
	for(i = 0; i < len ix; i++) {
		if(i > 0)
			s += ", ";
		s += num(m[ix[i]]);
	}
	return s + ")";
}

# translate, rotate and scale, as given
translation(t: ref Style->Tf): string
{
	if(t == nil)
		return "none";
	s := lenstr(t.x);
	if(t.v != nil)
		return s + " " + lenstr(t.y) + " " + length(t.v[0]);
	if((y := lenstr(t.y)) != "0px")
		s += " " + y;
	return s;
}

turn(t: ref Style->Tf): string
{
	if(t == nil)
		return "none";
	d := num(t.v[len t.v - 1] * 180.0 / Math->Pi) + "deg";
	if(t.kind == Style->TFrotate)
		return d;
	(x, y, z) := (t.v[0], t.v[1], t.v[2]);
	if(y == 0.0 && z == 0.0 && x > 0.0)
		return "x " + d;
	if(x == 0.0 && z == 0.0 && y > 0.0)
		return "y " + d;
	m := num(-t.v[len t.v - 1] * 180.0 / Math->Pi) + "deg";
	if(y == 0.0 && z == 0.0 && x < 0.0)
		return "x " + m;
	if(x == 0.0 && z == 0.0 && y < 0.0)
		return "y " + m;
	return num(x) + " " + num(y) + " " + num(z) + " " + d;
}

scaling(t: ref Style->Tf): string
{
	if(t == nil)
		return "none";
	s := num(t.v[0]);
	if(len t.v == 3)
		return s + " " + num(t.v[1]) + " " + num(t.v[2]);
	if(t.v[1] != t.v[0])
		s += " " + num(t.v[1]);
	return s;
}

shapeboxes := array[] of {"", "border-box", "padding-box", "content-box", "margin-box", "fill-box", "stroke-box", "view-box", "half-border-box"};
radiuskinds := array[] of {"", "closest-side", "farthest-side", "closest-corner", "farthest-corner"};

# a basic shape as getComputedStyle gives it (Shapes 1 §3.2), its box
# left out where it is the property's own (def)
# shape() as its commands say it, with what goes without saying left out
shapecmds(sh: ref Style->Bshape): string
{
	s := "shape(";
	if(sh.wind == 1)
		s += "evenodd ";
	cl := sh.cmds;
	if(cl == nil)
		return nil;
	s += "from " + bgpos((hd cl).l[0]) + " " + bgpos((hd cl).l[1]);
	for(cl = tl cl; cl != nil; cl = tl cl) {
		c := hd cl;
		w := " to ";
		dflt := 3;	# (what a control point is from, unsaid)
		if(c.by) {
			w = " by ";
			dflt = 1;
		}
		s += ", ";
		case c.op {
		'z' =>
			s += "close";
			continue;
		'm' =>	s += "move";
		'l' =>	s += "line";
		'h' =>	s += "hline" + w + bgpos(c.l[0]); continue;
		'v' =>	s += "vline" + w + bgpos(c.l[0]); continue;
		'c' =>	s += "curve";
		's' =>	s += "smooth";
		'a' =>	s += "arc";
		}
		s += w + bgpos(c.l[0]) + " " + bgpos(c.l[1]);
		case c.op {
		'c' or 's' =>
			for(i := 0; i < c.n; i++) {
				if(i == 0)
					s += " with ";
				else
					s += " / ";
				s += bgpos(c.l[2 + 2*i]) + " " + bgpos(c.l[3 + 2*i]);
				if(c.from[i] != 0 && c.from[i] != dflt)
					case c.from[i] {
					1 =>	s += " from start";
					2 =>	s += " from end";
					3 =>	s += " from origin";
					}
			}
		'a' =>
			s += " of " + lenstr(c.l[2]);
			if(lenstr(c.l[2]) != lenstr(c.l[3]))
				s += " " + lenstr(c.l[3]);
			if(c.sweep)
				s += " cw";
			if(c.large)
				s += " large";
			if(c.angle != 0.0)
				s += " rotate " + num(c.angle) + "deg";
		}
	}
	return s + ")";
}

# what is left of the whole past a and b
fromend(a, b: Len): Len
{
	if(a.kind == Style->Lauto || a.e != nil || b.e != nil)
		return Len(Style->Lauto, 0.0, 0.0, nil);
	p := 100.0 - a.pct - b.pct;
	if(p == 0.0)
		p = 1e-30;	# (a calculation still)
	return Len(Style->Lpx, -a.px - b.px, p, nil);
}

shapestr(st: ref St, sh: ref Style->Bshape, def: int): string
{
	if(sh == nil)
		return "none";
	b := "";
	if(sh.box != def || sh.kind == Style->SHbox)
		b = shapeboxes[sh.box];
	s := "";
	l := sh.l;
	f := "";
	if(sh.wind == 1)
		f = "evenodd, ";
	case sh.kind {
	Style->SHbox =>
		return b;
	Style->SHinset or Style->SHrect or Style->SHxywh =>
		# (rect() and xywh() compute to the inset() they are: Shapes 1 §4.1)
		zero := Len(Style->Lpx, 0.0, 0.0, nil);
		case sh.kind {
		Style->SHrect =>	l = array[] of {l[0], fromend(l[1], zero), fromend(l[2], zero), l[3]};
		Style->SHxywh =>	l = array[] of {l[1], fromend(l[0], l[2]), fromend(l[1], l[3]), l[0]};
		}
		e := array[4] of string;
		for(i := 0; i < 4; i++)
			if(l[i].kind == Style->Lauto)
				e[i] = "0%";
			else
				e[i] = lenstr(l[i]);
		s = "inset(" + four(e[0], e[1], e[2], e[3]);
		r := sh.round;
		if(r != nil) {
			for(i = 0; i < len r; i++)
				if(r[i].kind != Style->Lpx || r[i].px != 0.0 || r[i].pct != 0.0 || r[i].e != nil)
					break;
			if(i == len r)
				r = nil;	# (square: not said)
		}
		if(r != nil) {
			h := four(lenstr(r[0]), lenstr(r[1]), lenstr(r[2]), lenstr(r[3]));
			v := four(lenstr(r[4]), lenstr(r[5]), lenstr(r[6]), lenstr(r[7]));
			s += " round " + h;
			if(v != h)
				s += " / " + v;
		}
		s += ")";
	Style->SHellipse =>
		s = "ellipse(";
		if(len sh.rk == 1)
			s = "circle(";
		dflt := 1;
		for(i := 0; i < len sh.rk; i++)
			if(sh.rk[i] != Style->SRclosest)
				dflt = 0;
		if(!dflt)
			for(i = 0; i < len sh.rk; i++)
				if(sh.rk[i] == Style->SRlen)
					s += lenstr(l[i]) + " ";
				else
					s += radiuskinds[sh.rk[i]] + " ";
		s += "at " + bgpos(l[2]) + " " + bgpos(l[3]) + ")";
	Style->SHpolygon =>
		s = "polygon(" + f;
		if(sh.round != nil) {
			if(f != "")
				s = s[0:len s - 2] + " ";
			s += "round " + lenstr(sh.round[0]) + ", ";
		}
		for(i := 0; i + 1 < len l; i += 2) {
			if(i > 0)
				s += ", ";
			s += lenstr(l[i]) + " " + lenstr(l[i+1]);
		}
		s += ")";
	Style->SHpath =>
		s = "path(" + f + "\"" + style->abspath(sh.d) + "\")";
	Style->SHimage or Style->SHurl =>
		if(sh.img.kind == Css->Kurl)
			s = "url(\"" + sh.img.s + "\")";
		else if(sh.kind == Style->SHimage && len sh.img.s > 9 && sh.img.s[len sh.img.s - 9:] == "-gradient")
			s = image(st, sh.img);
		else
			return nil;	# (an image written back: not kept)
	Style->SHcmds =>
		s = shapecmds(sh);
	* =>
		return nil;
	}
	if(b != "")
		s += " " + b;
	return s;
}

# overflow on one axis, o the other's: visible only beside visible or
# clip (Overflow 3 3.1)
overflowed(v, o: int): int
{
	if(v != Style->Ovisible || o == Style->Ovisible || o == Style->Oclip)
		return v;
	return Style->Oauto;
}

filters(st: ref St, fl: array of Style->Filt): string
{
	if(len fl == 0)
		return "none";
	fnames := array[] of {"blur", "brightness", "contrast", "grayscale", "hue-rotate", "invert", "opacity", "saturate", "sepia"};
	s := "";
	for(i := 0; i < len fl; i++) {
		f := fl[i];
		if(i > 0)
			s += " ";
		if(f.op == Style->Furl) {
			s += "url(\"" + f.u + "\")";
			continue;
		}
		if(f.op == Style->Fshadow) {
			s += "drop-shadow(" + colour(st, f.color) + " " + length(f.x) + " " + length(f.y) + " " + length(f.v) + ")";
			continue;
		}
		s += pick1(fnames, f.op) + "(";
		case f.op {
		Style->Fblur =>	s += length(f.v);
		Style->Fhuerotate =>	s += num(f.v * 180.0 / Math->Pi) + "deg";
		* =>	s += num(f.v);
		}
		s += ")";
	}
	return s;
}

gridline(g: Style->Gline): string
{
	s := "";
	if(g.span) {
		s = "span";
		if(g.span > 1 || g.name == nil)
			s += " " + string g.span;
	} else if(g.n != 0)
		s = string g.n;
	if(g.name != nil) {
		if(s != "")
			s += " ";
		s += css->tostring(array[] of {ref Css->Tok(Css->Kident, g.name, 0.0, 0, nil, nil)});
	}
	if(s == "")
		return "auto";
	return s;
}

decostyle(d: int): string
{
	case d {
	Style->Bnone =>	return "solid";
	Style->Bgroove =>	return "wavy";	# (as style.b keeps it)
	}
	return pick1(borders, d);
}

decoline(d: int): string
{
	s := "";
	if(d & Style->TDunder)
		s += " underline";
	if(d & Style->TDover)
		s += " overline";
	if(d & Style->TDthrough)
		s += " line-through";
	if(d & Style->TDblink)
		s += " blink";
	if(d & Style->TDspelling)
		s += " spelling-error";
	if(d & Style->TDgrammar)
		s += " grammar-error";
	if(s == "")
		return "none";
	return s[1:];
}

contains(c: int): string
{
	case c {
	Style->CTsize|Style->CTlayout|Style->CTstyle|Style->CTpaint =>	return "strict";
	Style->CTlayout|Style->CTstyle|Style->CTpaint =>	return "content";
	}
	s := "";
	if(c & Style->CTsize)
		s += " size";
	if(c & Style->CTinlinesize)
		s += " inline-size";
	if(c & Style->CTlayout)
		s += " layout";
	if(c & Style->CTstyle)
		s += " style";
	if(c & Style->CTpaint)
		s += " paint";
	if(s == "")
		return "none";
	return s[1:];
}

# the physical side (0 top, 1 right, 2 bottom, 3 left) of a logical
# one: block or inline, its start or end
side(st: ref St, block, end: int): int
{
	if(!block) {
		rtl := st.dirrtl;
		if(st.wmode == Style->WMhtb) {
			if(rtl ^ end)
				return 1;
			return 3;
		}
		if(st.wmode == Style->WMslr)
			rtl = !rtl;
		if(rtl ^ end)
			return 2;
		return 0;
	}
	case st.wmode {
	Style->WMhtb =>	return end * 2;
	Style->WMvlr or Style->WMslr =>
		if(end)
			return 1;
		return 3;
	}
	if(end)
		return 3;
	return 1;
}

sidenames := array[] of {"top", "right", "bottom", "left"};

prefix(s, p: string): int
{
	return len s >= len p && s[0:len p] == p;
}

suffix(s, p: string): int
{
	return len s >= len p && s[len s - len p:] == p;
}

# whether p may name a side by the writing mode (asked of every value
# read: nothing is made to find out)
flowname(p: string): int
{
	n := len p;
	for(i := 0; i + 5 <= n; i++) {
		c := p[i];
		if(c == 'b' && p[i+1] == 'l' && p[i+2] == 'o' && p[i+3] == 'c' ||
		   c == 'i' && p[i+1] == 'n' && p[i+2] == 'l' && p[i+3] == 'i')
			return 1;
	}
	return n > 7 && (p[0] == 'b' || p[0] == 'c') && p[6] == '-' && (p[7] == 's' || p[7] == 'e');
}

# a flow-relative property's physical one, or the name itself
physical(st: ref St, p: string): string
{
	if(!flowname(p))
		return p;
	vert := st.wmode != Style->WMhtb;
	case p {
	"inline-size" or "block-size" or "min-inline-size" or "min-block-size" or "max-inline-size" or "max-block-size" or
	"contain-intrinsic-inline-size" or "contain-intrinsic-block-size" =>
		for(i := 0; i + 6 <= len p && p[i:i+6] != "inline" && p[i:i+5] != "block"; i++)
			;
		inl := p[i] == 'i';
		if(inl ^ vert)
			return p[0:i] + "width";
		return p[0:i] + "height";
	"overflow-inline" or "overflow-block" =>
		if((p == "overflow-inline") ^ vert)
			return "overflow-x";
		return "overflow-y";
	}
	for(k := 0; k < 4; k++) {
		w := array[] of {"block-start", "block-end", "inline-start", "inline-end"};
		for(i := 0; i + len w[k] <= len p; i++)
			if(p[i:i+len w[k]] == w[k]) {
				s := sidenames[side(st, k < 2, k & 1)];
				if(prefix(p, "inset-"))
					return s;
				return p[0:i] + s + p[i+len w[k]:];
			}
	}
	# border-start-end-radius: the block side, then the inline
	if(prefix(p, "border-") && suffix(p, "-radius") && (prefix(p, "border-start-") || prefix(p, "border-end-"))) {
		be := prefix(p, "border-end-");
		ie := suffix(p, "-end-radius");
		(a, b) := (side(st, 1, be), side(st, 0, ie));
		if(a & 1)
			(a, b) = (b, a);
		return "border-" + sidenames[a] + "-" + sidenames[b] + "-radius";
	}
	if(prefix(p, "corner-") && suffix(p, "-shape") && (prefix(p, "corner-start-") || prefix(p, "corner-end-"))) {
		(a, b) := (side(st, 1, prefix(p, "corner-end-")), side(st, 0, suffix(p, "-end-shape")));
		if(a & 1)
			(a, b) = (b, a);
		return "corner-" + sidenames[a] + "-" + sidenames[b] + "-shape";
	}
	return p;
}

four(a, b, c, d: string): string
{
	if(d != b)
		return a + " " + b + " " + c + " " + d;
	if(c != a)
		return a + " " + b + " " + c;
	if(b != a)
		return a + " " + b;
	return a;
}

sideof(p: string): int
{
	case p[len p - 3:] {
	"top" =>	return 0;
	"ght" =>	return 1;
	"tom" =>	return 2;
	}
	return 3;
}

# ---- the rules in gaps ----

rulebreaks := array[] of {"normal", "none", "intersection"};
rulevis := array[] of {"normal", "all", "around", "between"};

ruleof(st: ref St, i: int): ref Style->Grule
{
	if(i < len st.rules && st.rules[i] != nil)
		return st.rules[i];
	return ref Style->Grule(nil, nil, nil, 0, 0, nil);
}

ruleval(st: ref St, kind, v: int): string
{
	case kind {
	0 =>	return length(real v);
	1 =>	return pick1(borders, v);
	}
	return colour(st, v);
}

# the widths (0), styles (1) or colours (2) of an axis's rules
rulevals(st: ref St, i, kind: int): string
{
	r := ruleof(st, i);
	l := (array[] of {r.w, r.s, r.c})[kind];
	if(l == nil)
		return (array[] of {"3px", "none", colour(st, Style->Ccurrent)})[kind];
	s := "";
	for(j := 0; j < len l; j++) {
		if(j > 0)
			s += ", ";
		t := "";
		for(k := 0; k < len l[j].v; k++) {
			if(k > 0)
				t += ", ";
			if(kind == 2 && len l == 1 && len l[j].v == 1)
				t += colourof(st, (array[] of {"column-rule-color", "row-rule-color"})[i], l[j].v[k]);
			else
				t += ruleval(st, kind, l[j].v[k]);
		}
		if(l[j].n == 0)
			t = "repeat(auto, " + t + ")";
		else if(l[j].n > 1 || len l[j].v > 1)
			t = "repeat(" + string l[j].n + ", " + t + ")";
		s += t;
	}
	return s;
}

ruleinset(st: ref St, i, k: int): string
{
	r := ruleof(st, i);
	if(r.inset == nil)
		return "0px";
	if(r.inset[k].kind == Style->Lauto)
		return "overlap-join";
	return lenstr(r.inset[k]);
}

# the shorthand: "" where its three lists are not of one shape
ruletext(st: ref St, i: int): string
{
	r := ruleof(st, i);
	d := array[] of {ref Style->Rval(1, array[] of {0})};
	(w, s, c) := (r.w, r.s, r.c);
	(nw, ns, nc) := (w == nil, s == nil, c == nil);
	if(nw) w = d;
	if(ns) s = d;
	if(nc) c = d;
	if(len w != len s || len w != len c)
		return "";
	o := "";
	for(j := 0; j < len w; j++) {
		if(w[j].n != s[j].n || w[j].n != c[j].n || len w[j].v != len s[j].v || len w[j].v != len c[j].v)
			return "";
		t := "";
		for(k := 0; k < len w[j].v; k++) {
			if(k > 0)
				t += ", ";
			if(nw)
				t += "3px";
			else
				t += ruleval(st, 0, w[j].v[k]);
			if(!ns && ruleval(st, 1, s[j].v[k]) != "none")
				t += " " + ruleval(st, 1, s[j].v[k]);
			if(nc)
				t += " " + colour(st, Style->Ccurrent);
			else
				t += " " + ruleval(st, 2, c[j].v[k]);
		}
		if(w[j].n == 0)
			t = "repeat(auto, " + t + ")";
		else if(w[j].n > 1 || len w[j].v > 1)
			t = "repeat(" + string w[j].n + ", " + t + ")";
		if(j > 0)
			o += ", ";
		o += t;
	}
	return o;
}

insettext(st: ref St, i: int): string
{
	c := two(ruleinset(st, i, 0), ruleinset(st, i, 1));
	j := two(ruleinset(st, i, 2), ruleinset(st, i, 3));
	if(c == j && ruleinset(st, i, 0) == ruleinset(st, i, 1))
		return c;
	return ruleinset(st, i, 0) + " " + ruleinset(st, i, 1) + " / " + ruleinset(st, i, 2) + " " + ruleinset(st, i, 3);
}

# a ray() (Motion 1 2.1.1), its angle in degrees and its place computed
raytext(m: ref Style->Motion): string
{
	s := "ray(" + num(real sys->sprint("%.6g", m.angle * 180.0 / Math->Pi)) + "deg";
	case m.ray {
	Style->MRfarthest =>	s += " farthest-side";
	Style->MRclosestcorner =>	s += " closest-corner";
	Style->MRfarthestcorner =>	s += " farthest-corner";
	Style->MRsides =>	s += " sides";
	}
	if(m.contain)
		s += " contain";
	if(m.at)
		s += " at " + lenstr(m.atx) + " " + lenstr(m.aty);
	s += ")";
	for(i := len m.src - 1; i > 0 && m.src[i] != ' ' && m.src[i] != ')'; i--)
		;
	if(i > 0 && m.src[i] == ' ' && m.src[len m.src - 1] != ')')
		s += m.src[i:];	# (the box it is of)
	return s;
}

same(a, b: string): string
{
	if(a == b)
		return a;
	return "";
}

namelist(l: list of string): string
{
	if(l == nil)
		return "none";
	s := untreed(hd l);
	for(l = tl l; l != nil; l = tl l)
		s += ", " + untreed(hd l);
	return s;
}

# a name without the tree it is of (Style's anctree)
untreed(s: string): string
{
	for(i := 0; i < len s; i++)
		if(s[i] == '\u0001')
			return s[0:i];
	return s;
}

# a position-area's keywords, the one that says no more than the other left out
posarea(a: int): string
{
	if(a == 0)
		return "none";
	(x, y) := (areakw(a >> 8), areakw(a & 255));
	ax := a & 7;
	if(ax == Style->PAblock || ax == Style->PAinline || ax == Style->PAany)
		(x, y) = (y, x);	# block then inline; x then y are written x first
	if(x == y)
		return x;
	if(y == "span-all" && x != "center")
		return x;
	if(x == "span-all" && y != "center")
		return y;
	return two(shortarea(x), shortarea(y));
}

# a logical side without its axis, as the two are in order
shortarea(s: string): string
{
	for(i := 0; i < len s; i++) {
		if(i+6 < len s && s[i:i+6] == "block-")
			return s[0:i] + s[i+6:];
		if(i+7 < len s && s[i:i+7] == "inline-")
			return s[0:i] + s[i+7:];
	}
	return s;
}

areakw(a: int): string
{
	t := a & (Style->PAstart|Style->PAmid|Style->PAend);
	case t {
	Style->PAstart|Style->PAmid|Style->PAend =>	return "span-all";
	Style->PAmid =>	return "center";
	}
	sp := "";
	if(t & Style->PAmid)
		sp = "span-";
	side := "start";
	if(t & Style->PAend)
		side = "end";
	own := "";
	if((a & 24) == Style->PAself)
		own = "self-";
	case a & 7 {
	Style->PAx or Style->PAy =>
		c := "x-";
		if((a & 7) == Style->PAy)
			c = "y-";
		if((a & 24) != Style->PAphys)
			return sp + own + c + side;
		nm := array[] of {"left", "right", "top", "bottom"};
		k := 2 * int(c == "y-") + int(side == "end");
		return sp + nm[k];
	Style->PAblock =>	return sp + own + "block-" + side;
	Style->PAinline =>	return sp + own + "inline-" + side;
	}
	return sp + own + side;
}

two(a, b: string): string
{
	if(a == b)
		return a;
	return a + " " + b;
}

fourof(st: ref St, pre, post: string, w, h, ps: int): string
{
	return four(value(st, pre + "top" + post, w, h, ps), value(st, pre + "right" + post, w, h, ps),
		value(st, pre + "bottom" + post, w, h, ps), value(st, pre + "left" + post, w, h, ps));
}

# st's layers with as many of the longhand p as it was given: one, where nothing says more
bgsaid(st: ref St, p: string): array of ref Bg
{
	if(p == "background-image" || p == "background-position" && st.bgsaid == nil && len st.bg <= 1)
		return st.bg;
	if(p == "background-position") {	# as many as the longer of the two has
		(x, y) := (bgsaid(st, "background-position-x"), bgsaid(st, "background-position-y"));
		if(len x == 0 || len y == 0)
			return x;
		n := len x;
		if(len y > n)
			n = len y;
		r := array[n] of ref Bg;
		for(i := 0; i < n; i++) {
			r[i] = ref *x[i % len x];
			r[i].posy = y[i % len y].posy;
		}
		return r;
	}
	for(l := st.bgsaid; l != nil; l = tl l)
		if((hd l).t0 == p)
			return (hd l).t1;
	if(len st.bg > 1)
		return st.bg[0:1];
	return st.bg;
}

value(st: ref St, prop: string, w, h, ps: int): string
{
	p := physical(st, prop);
	if(prefix(p, "background-") && p != "background-color")
		return layers(st, bgsaid(st, p), p[11:]);
	if(prefix(p, "mask-") && (v := layers(st, st.mask, p[5:])) != nil) {
		if(p == "mask-origin" && len st.mask == 0)
			return "border-box";
		return v;
	}
	case p {
	"zoom" =>	return num(st.zoomown);
	"display" =>
		if(st.ruby == Style->RBtext && st.display == Style->Dinline)
			return "ruby-text";
		if(st.ruby == Style->RBruby) {
			if(st.display == Style->Dinline)
				return "ruby";
			if(st.display == Style->Dblock)
				return "block ruby";
		}
		if(st.wbox & Style->WBbox) {
			if(st.display == Style->Dflex)
				return "-webkit-box";
			if(st.display == Style->Dinlineflex)
				return "-webkit-inline-box";
			if(st.wbox & Style->WBvert) {	# (laid out as a block container; clamped it is one)
				clamped := st.clamp != 0 || st.wbox & (Style->WBdiscard | Style->WBclampht);
				if(st.display == Style->Dblock) {
					if(clamped)
						return "flow-root";
					return "-webkit-box";
				}
				if(st.display == Style->Dinlineblock && !clamped)
					return "-webkit-inline-box";
			}
		}
		if(st.inlineli == 2)
			return "flow-root list-item";
		if(st.inlineli) {
			if(st.display == Style->Dinlineblock)
				return "inline flow-root list-item";
			return "inline list-item";
		}
		return pick1(displays, st.display);
	"position" =>	return pick1(positions, st.position);
	"float" =>
		if(st.flog & 16 && st.float != Style->Fnone) {
			if((st.float == Style->Fright) ^ (st.flog & 4) != 0)
				return "inline-end";
			return "inline-start";
		}
		return pick1(floats, st.float);
	"clear" =>
		if(st.flog & 32 && (st.clear == Style->Cleft || st.clear == Style->Cright)) {
			if((st.clear == Style->Cright) ^ (st.flog & 4) != 0)
				return "inline-end";
			return "inline-start";
		}
		return pick1(clears, st.clear);
	"box-sizing" =>
		if(st.borderbox)
			return "border-box";
		return "content-box";
	"width" =>	return lenstr(st.width);
	"height" =>	return lenstr(st.height);
	"min-width" =>	return lenstr(st.minwidth);
	"min-height" =>	return lenstr(st.minheight);
	"max-width" =>	return lenstr(st.maxwidth);
	"max-height" =>	return lenstr(st.maxheight);
	"color-scheme" or "forced-color-adjust" or "interactivity" or "dominant-baseline" or "hyphenate-limit-lines" or
	"alignment-baseline" or "baseline-source" or "scroll-axis-lock" =>	return style->keptof(st, prop);
	"aspect-ratio" =>
		if(st.aspecttext != nil)
			return st.aspecttext;
		return "auto";
	"margin-top" =>	return lenstr(st.mt);
	"margin-right" =>	return lenstr(st.mr);
	"margin-bottom" =>	return lenstr(st.mb);
	"margin-left" =>	return lenstr(st.ml);
	"padding-top" =>	return lenstr(st.pt);
	"padding-right" =>	return lenstr(st.pr);
	"padding-bottom" =>	return lenstr(st.pb);
	"padding-left" =>	return lenstr(st.pl);
	"border-top-width" =>	return length(real st.bt);
	"border-right-width" =>	return length(real st.br);
	"border-bottom-width" =>	return length(real st.bb);
	"border-left-width" =>	return length(real st.bl);
	"border-top-style" =>	return pick1(borders, st.bst);
	"border-right-style" =>	return pick1(borders, st.bsr);
	"border-bottom-style" =>	return pick1(borders, st.bsb);
	"border-left-style" =>	return pick1(borders, st.bsl);
	"border-top-color" =>	return colourof(st, "border-top-color", st.bct);
	"border-right-color" =>	return colourof(st, "border-right-color", st.bcr);
	"border-bottom-color" =>	return colourof(st, "border-bottom-color", st.bcb);
	"border-left-color" =>	return colourof(st, "border-left-color", st.bcl);
	"corner-top-left-shape" =>	return cornershape(st, 0);
	"corner-top-right-shape" =>	return cornershape(st, 1);
	"corner-bottom-right-shape" =>	return cornershape(st, 2);
	"corner-bottom-left-shape" =>	return cornershape(st, 3);
	"border-top-left-radius" =>	return cornerstr(st, 0);
	"border-top-right-radius" =>	return cornerstr(st, 1);
	"border-bottom-right-radius" =>	return cornerstr(st, 2);
	"border-bottom-left-radius" =>	return cornerstr(st, 3);
	"border-collapse" =>
		if(st.collapse)
			return "collapse";
		return "separate";
	"border-spacing" =>	return two(length(st.spacingx), length(st.spacingy));
	"border-image-source" =>
		if(st.bimage == nil || st.bimage.src == nil)
			return "none";
		return image(st, st.bimage.src);
	"border-image-slice" or "border-image-width" or "border-image-outset" =>
		if(st.bimage == nil) {
			case p {
			"border-image-slice" =>	return "100%";
			"border-image-width" =>	return "1";
			}
			return "0";
		}
		a := st.bimage.slice;
		if(p == "border-image-width")
			a = st.bimage.width;
		else if(p == "border-image-outset")
			a = st.bimage.outset;
		v := array[4] of string;
		for(i := 0; i < 4; i++) {
			v[i] = lenstr(a[i]);
			if(a[i].kind == Style->Lpx && a[i].pct == 0.0 && (p == "border-image-slice" || p == "border-image-outset" && a[i].px == 0.0))
				v[i] = num(a[i].px);
			else if(p == "border-image-slice" && a[i].pct > 0.0 && a[i].pct < 1.0e-9)
				v[i] = "0%";
		}
		s := four(v[0], v[1], v[2], v[3]);
		if(p == "border-image-slice" && st.bimage.fill)
			s += " fill";
		return s;
	"border-image-repeat" =>
		if(st.bimage == nil)
			return "stretch";
		return two(pick1(bistyles, st.bimage.repx), pick1(bistyles, st.bimage.repy));
	"top" =>	return lenstr(st.top);
	"right" =>	return lenstr(st.right);
	"bottom" =>	return lenstr(st.bottom);
	"left" =>	return lenstr(st.left);
	"z-index" =>
		if(st.zauto)
			return "auto";
		return string st.z;
	"overflow-x" =>	return pick1(overflows, overflowed(st.overflowx, st.overflowy));
	"overflow-y" =>	return pick1(overflows, overflowed(st.overflowy, st.overflowx));
	"overflow-clip-margin" =>
		if(st.clipbox == Style->CBpadding)
			return length(real st.clipmargin);
		s := "content-box";
		if(st.clipbox == Style->CBborder)
			s = "border-box";
		if(st.clipmargin == 0)
			return s;
		return s + " " + length(real st.clipmargin);
	"visibility" =>	return pick1(visibilities, st.visibility);
	"opacity" =>	return num(st.opacity);
	"color" =>	return colourof(st, "color", st.color);
	"background-color" =>	return colourof(st, "background-color", st.bgcolor);
	"box-shadow" =>	return shadows(st, st.shadows, 1);
	"text-shadow" =>	return shadows(st, st.textshadows, 0);
	"outline-width" =>	return length(real st.outlinew);
	"outline-style" =>	return pick1(borders, st.outlines);
	"outline-color" =>	return colourof(st, "outline-color", st.outlinec);
	"outline-offset" =>
		if(st.outlineoff == Style->Oinset)
			return "inset";
		return length(real st.outlineoff);
	"font-family" =>	return family(st);
	"font-size" =>	return length(st.fontsize);
	"font-weight" =>	return num(real st.weight + st.wfrac);
	"font-style" =>
		if(st.fontstyle == Style->FSoblique && st.slant == 0.0)
			return "normal";	# (Fonts 4 2.4)
		if(st.fontstyle == Style->FSoblique && st.slant != 14.0)
			return "oblique " + num(st.slant) + "deg";
		return pick1(fontstyles, st.fontstyle);
	"font-stretch" =>	return num(st.stretch) + "%";
	"font-kerning" =>
		if(st.nokern)
			return "none";
		return "auto";
	"font-optical-sizing" =>
		if(st.noopsz)
			return "none";
		return "auto";
	"font-palette" =>
		if(st.fontpalette == nil)
			return "normal";
		return st.fontpalette;
	"font-language-override" =>
		if(st.langover == nil)
			return "normal";
		s := st.langover;
		while(s != "" && s[len s - 1] == ' ')
			s = s[0:len s - 1];
		return "\"" + s + "\"";
	"font-variant-caps" =>
		if(st.fvcaps == nil && !st.smallcaps)
			return "normal";
		if(st.smallcaps && allsmall(st))
			return "all-small-caps";
		if(st.smallcaps)
			return "small-caps";
		return nil;
	"font-feature-settings" =>
		if(st.ffs == nil)
			return "normal";
		s := "";
		fl: list of (string, real);
		for(l := st.ffs; l != nil; l = tl l)
			fl = ((hd l).t0, real (hd l).t1) :: fl;
		for(fl = bytag(fl); fl != nil; fl = tl fl) {
			(t, v) := ((hd fl).t0, int (hd fl).t1);
			s += ", \"" + t + "\"";
			if(v != 1)
				s += " " + string v;
		}
		return s[2:];
	"font-variation-settings" =>
		if(st.fontvars == nil)
			return "normal";
		s := "";
		vl: list of (string, real);
		for(l := st.fontvars; l != nil; l = tl l)
			vl = hd l :: vl;
		for(vl = bytag(vl); vl != nil; vl = tl vl) {
			(t, v) := hd vl;
			s += ", \"" + t + "\" " + num(v);
		}
		return s[2:];
	"line-height" =>
		if(st.lineheight.kind == Style->Lnum)
			return length(st.lineheight.px * st.fontsize);
		return lenstr(st.lineheight);
	"text-align" =>	return pick1(aligns, st.align);
	"text-align-last" =>	return pick1(aligns, st.alignlast);
	"text-indent" =>
		s := lenstr(st.indent);
		if(st.indenteach & 2)
			s += " hanging";
		if(st.indenteach & 1)
			s += " each-line";
		return s;
	"text-transform" =>
		s := pick1(array[] of {"", "uppercase", "lowercase", "capitalize"}, st.transform & Style->TTcase);
		if(st.transform & Style->TTfull)
			s += " full-width";
		if(st.transform & Style->TTkana)
			s += " full-size-kana";
		if(st.transform & Style->TTmath)
			s = "math-auto";
		if(s == "")
			return "none";
		if(s[0] == ' ')
			s = s[1:];
		return s;
	"letter-spacing" =>
		if(st.lspct != 0.0)
			return lenstr(Len(Style->Lpx, st.lsabs, st.lspct * 100.0, nil));
		if(st.letterspacing == 0.0)
			return "normal";
		return length(st.letterspacing);
	"word-spacing" =>
		if(st.wspct != 0.0)
			return lenstr(Len(Style->Lpx, st.wsabs, st.wspct * 100.0, nil));
		return length(st.wordspacing);
	"white-space" =>
		if(st.wstrim) {
			s := pick1(array[] of {"", "preserve nowrap", "nowrap", "preserve", "preserve-breaks", "break-spaces"}, st.whitespace);
			if(s != "")
				s += " ";
			return s + wstrims(st.wstrim);
		}
		return pick1(array[] of {"normal", "pre", "nowrap", "pre-wrap", "pre-line", "break-spaces"}, st.whitespace);
	"white-space-trim" =>
		if(st.wstrim == 0)
			return "none";
		return wstrims(st.wstrim);
	"white-space-collapse" =>
		return pick1(array[] of {"collapse", "preserve", "collapse", "preserve", "preserve-breaks", "break-spaces"}, st.whitespace);
	"text-wrap-mode" =>
		if(st.whitespace == Style->Wpre || st.whitespace == Style->Wnowrap)
			return "nowrap";
		return "wrap";
	"text-wrap-style" =>	return pick1(array[] of {"auto", "balance", "stable", "pretty"}, st.textwrap);
	"word-break" =>
		if(st.breakall == 1)
			return "break-all";
		return pick1(array[] of {"normal", "keep-all", "manual", "auto-phrase", "break-word"}, st.keepall & 7);
	"overflow-wrap" =>	return pick1(array[] of {"normal", "break-word", "anywhere"}, st.keepall >> 3);
	"line-break" =>
		if(st.breakall == 2)
			return "anywhere";
		return pick1(array[] of {"auto", "loose", "strict", "normal"}, st.lbmode);
	"hyphens" =>	return pick1(array[] of {"none", "manual", "auto"}, st.hyphens);
	"hyphenate-character" =>
		if(st.hyphenchar == "\u2010")
			return "auto";
		return "\"" + st.hyphenchar + "\"";
	"text-overflow" =>
		if(st.ellipsis == 2)
			return "\"\"";
		if(st.ellipsistext != nil && st.ellipsistext != "\u2026")
			return "\"" + st.ellipsistext + "\"";
		if(st.ellipsis)
			return "ellipsis";
		return "clip";
	"text-decoration-line" =>	return decoline(st.decoration);
	"text-decoration-style" =>	return decostyle(st.decorationstyle);
	"text-decoration-color" =>	return colourof(st, "text-decoration-color", st.decorationcolor);
	"text-justify" =>	return pick1(array[] of {"auto", "none", "inter-word", "inter-character"}, st.textjustify);
	"text-combine-upright" =>	return pick1(array[] of {"none", "all"}, st.tcombine);
	"initial-letter" =>
		if(st.ilsize == 0.0)
			return "normal";
		r := num(st.ilsize);
		if(st.ilsink > 0)
			r += " " + string st.ilsink;
		else
			r += pick1(array[] of {"", " drop", " raise"}, -st.ilsink);
		return r;
	"text-box-trim" =>	return pick1(array[] of {"none", "trim-start", "trim-end", "trim-both"}, st.tbtrim);
	"text-box-edge" =>
		if(st.tbedge == 0)
			return "auto";
		if(st.tbedge == Style->TEtext)
			return "text";
		return pick1(array[] of {"", "text", "cap", "ex"}, st.tbedge & 3) + pick1(array[] of {" text", " alphabetic"}, st.tbedge >> 2);
	"text-box" =>
		(tr, ed) := (value(st, "text-box-trim", w, h, ps), value(st, "text-box-edge", w, h, ps));
		if(st.tbtrim == 0 && st.tbedge == 0)
			return "normal";
		if(st.tbedge == 0)
			return tr;
		if(st.tbtrim == 3)
			return ed;
		return tr + " " + ed;
	"ruby-position" =>	return pick1(array[] of {"over", "under"}, st.rubyp & Style->RPunder);
	"interest-delay-start" or "interest-delay-end" =>
		(t, e) := st.interest;
		if(p == "interest-delay-end")
			t = e;
		if(t < 0.0)
			return "normal";
		return num(t) + "s";
	"interpolate-size" =>
		if(st.kwsizes)
			return "allow-keywords";
		return "numeric-only";
	"ruby-align" =>	return pick1(array[] of {"space-around", "start", "center", "space-between"}, (st.rubyp & Style->RPalign) >> 4);
	"ruby-overhang" =>	return pick1(array[] of {"auto", "none", "spaces"}, (st.rubyp & (Style->RPnohang|Style->RPspaces)) >> 1);
	"text-decoration-thickness" =>
		if(st.td == nil)
			return "auto";
		return decolen(st.td.thick);
	"text-decoration-inset" =>
		if(st.td == nil || st.td.inset == nil)
			return "0px";
		(u, v) := (lenstr(st.td.inset[0]), lenstr(st.td.inset[1]));
		if(u != v)
			u += " " + v;
		return u;
	"text-underline-offset" =>
		if(st.tu == nil)
			return "auto";
		return decolen(st.tu.off);
	"text-underline-position" =>
		if(st.tu == nil || st.tu.pos == 0)
			return "auto";
		r := "";
		if(st.tu.pos & Style->UPfromfont)	r += " from-font";
		if(st.tu.pos & Style->UPunder)	r += " under";
		if(st.tu.pos & Style->UPleft)	r += " left";
		if(st.tu.pos & Style->UPright)	r += " right";
		return r[1:];
	"text-decoration-skip-ink" =>
		if(st.tu == nil)
			return "auto";
		return pick1(array[] of {"auto", "none", "all"}, st.tu.ink);
	"text-decoration-skip-spaces" =>
		if(st.tu == nil)
			return "start end";
		return pick1(array[] of {"none", "start", "end", "start end", "all"}, min4(st.tu.sp));
	"text-emphasis-style" =>
		if(st.tu == nil || st.tu.shape == 0 && st.tu.mark == "")
			return "none";
		if(st.tu.shape == 0)
			return "\"" + st.tu.mark + "\"";
		r := pick1(array[] of {"", "dot", "circle", "double-circle", "triangle", "sesame", "circle"}, st.tu.shape & ~Style->EMopen);
		if((st.tu.shape & ~Style->EMopen) == 6 && st.wmode != Style->WMhtb)
			r = "sesame";	# (its shape not said)
		if(st.tu.shape & Style->EMopen)
			r = "open " + r;
		return r;
	"text-emphasis-color" =>
		if(st.tu == nil)
			return colour(st, Style->Ccurrent);
		return colourof(st, "text-emphasis-color", st.tu.ecolor);
	"text-emphasis-position" =>
		n := Style->EPauto;
		if(st.tu != nil)
			n = st.tu.epos;
		if(n == Style->EPauto)
			return "auto";
		return pick1(array[] of {"over", "under", "over left", "under left"}, n);
	"text-orientation" =>	return pick1(array[] of {"mixed", "upright", "sideways"}, st.torient);
	"writing-mode" =>	return pick1(modes, st.wmode);
	"direction" =>
		if(st.dirrtl)
			return "rtl";
		return "ltr";
	"unicode-bidi" =>	return pick1(bidis, st.unicodebidi);
	"tab-size" =>
		if(math->copysign(1.0, st.tabsize) < 0.0)	# (a length, 0px too)
			return length(-st.tabsize);
		return num(st.tabsize);
	"vertical-align" =>
		if(st.valign == Style->VAlen)
			return lenstr(st.vasaid);
		if(st.valign == Style->VAbasemid)
			return "-webkit-baseline-middle";
		return pick1(valigns, st.valign);
	"list-style-type" =>
		for(i := 0; i < len st.liststyle; i++)
			if(st.liststyle[i] == 1)
				return st.liststyle[0:i];	# (less the scope it is used in)
		if(st.liststyle != nil && st.liststyle[0] == '"')
			return css->tostring(array[] of {ref Css->Tok(Css->Kstring, st.liststyle[1:], 0.0, 0, nil, nil)});
		return st.liststyle;
	"list-style-position" =>
		if(st.listinside)
			return "inside";
		return "outside";
	"list-style-image" =>
		if(st.listimage == nil)
			return "none";
		return image(st, st.listimage);
	"content" =>
		if(st.content == nil) {
			if(ps)
				return "none";
			return "normal";
		}
		s := "";
		for(i := 0; i < len st.content; i++) {
			k := st.content[i];
			if(k.kind == Css->Kurl || k.kind == Css->Kfunction && len k.s > 8 && k.s[len k.s-8:] == "gradient")
				s += image(st, k);
			else
				s += css->tostring(array[] of {k});
		}
		return s;
	"quotes" =>
		if(st.quotes == nil)
			return "auto";
		s := "";
		for(i := 0; i < len st.quotes; i++)
			s += " \"" + st.quotes[i] + "\"";
		if(s == "")
			return "none";
		return s[1:];
	"counter-reset" =>	return toks(st.counterreset, "none");
	"counter-increment" =>	return toks(st.counterincrement, "none");
	"counter-set" =>	return toks(st.counterset, "none");
	"flex-direction" =>	return pick1(flexdirs, st.flexdir);
	"flex-wrap" =>
		s := pick1(flexwraps, st.flexwrap);
		if(st.flexbalance) {
			if(s == "wrap")
				return "balance";
			return s + " balance";
		}
		return s;
	"flex-grow" =>	return num(st.grow);
	"flex-shrink" =>	return num(st.shrink);
	"flex-basis" =>	return lenstr(st.basis);
	"order" =>	return string st.order;
	"content-visibility" =>
		cvs := array[] of {"visible", "auto", "hidden"};
		return cvs[st.cvis % 3 + st.cvis / 3];
	"scroll-snap-type" =>
		axis := "none";
		case st.snaptype & ~Style->SNmandatory {
		Style->SNx =>	axis = "x";
		Style->SNy =>	axis = "y";
		Style->SNblock =>	axis = "block";
		Style->SNinline =>	axis = "inline";
		Style->SNboth =>	axis = "both";
		Style->SNboth | Style->SNpair =>	axis = "pair";
		}
		if(st.snaptype & Style->SNmandatory)
			axis += " mandatory";
		return axis;
	"anchor-name" =>	return namelist(st.ancname);
	"anchor-scope" =>
		if(st.ancscope != nil && untreed(hd st.ancscope) == "*")
			return "all";
		return namelist(st.ancscope);
	"position-anchor" =>
		if(st.posanchor == nil)
			return "normal";
		return untreed(st.posanchor);
	"position-area" =>	return posarea(st.posarea);
	"position-visibility" =>
		if(st.posvis == 0)
			return "anchor-visible";
		r := "";
		vn := array[] of {"anchor-valid", "anchor-visible", "no-overflow", "always"};
		for(i := 0; i < len vn; i++)
			if(st.posvis & 1<<i)
				r += " " + vn[i];
		return r[1:];
	"position-try-order" =>
		return pick1(array[] of {"normal", "most-width", "most-height", "most-block-size", "most-inline-size"}, st.tryord);
	"position-try-fallbacks" =>
		r := "";
		for(l := st.tryf; l != nil; l = tl l) {
			if(r != "")
				r += ",";
			for(i := 0; i < len hd l; i++) {
				if(r != "")
					r += " ";
				r += (hd l)[i].s;
			}
		}
		if(r == "")
			return "none";
		return r;
	"position-try" =>
		(o, f) := (value(st, "position-try-order", w, h, ps), value(st, "position-try-fallbacks", w, h, ps));
		if(st.tryord == 0)
			return f;
		return o + " " + f;
	"scroll-snap-stop" =>
		if(st.snapstop)
			return "always";
		return "normal";
	"scroll-initial-target" =>
		if(st.initarget)
			return "nearest";
		return "none";
	"scroll-snap-align" =>
		snaps := array[] of {"none", "start", "end", "center"};
		return two(snaps[st.snapalign & 3], snaps[st.snapalign >> 2 & 3]);
	"scroll-margin-top" or "scroll-margin-right" or "scroll-margin-bottom" or "scroll-margin-left" =>
		if(st.smargin == nil)
			return "0px";
		return length(real st.smargin[sideof(p)]);
	"scroll-padding-top" or "scroll-padding-right" or "scroll-padding-bottom" or "scroll-padding-left" =>
		if(st.spadding == nil)
			return "auto";
		return lenstr(st.spadding[sideof(p)]);
	"justify-content" =>	return alignment(st, st.justifycontent, 2);
	"align-content" =>	return alignment(st, st.aligncontent, 1);
	"align-items" =>	return alignment(st, st.alignitems, 4 << 16);
	"align-self" =>	return alignment(st, st.alignself, 4);
	"justify-items" =>
		s := alignment(st, st.justifyitems, 8 << 16);
		if(st.safe & 16r2000)
			s = "legacy " + s;
		return s;
	"justify-self" =>	return alignment(st, st.justifyself, 8);
	"row-gap" =>	return lenstr(st.rowgap);
	"column-gap" =>	return lenstr(st.colgap);
	"grid-template-columns" =>
		if(st.subcols)
			return "subgrid" + subnames(st.gridcols);
		return toks(st.gridcols, "none");
	"grid-template-rows" =>
		if(st.subrows)
			return "subgrid" + subnames(st.gridrows);
		return toks(st.gridrows, "none");
	"grid-template-areas" =>
		s := "";
		for(i := 0; i < len st.gridareas; i++)
			s += " \"" + st.gridareas[i] + "\"";
		if(s == "")
			return "none";
		return s[1:];
	"grid-auto-columns" =>	return toks(st.autocols, "auto");
	"grid-auto-rows" =>	return toks(st.autorows, "auto");
	"grid-lanes-direction" =>
		s := pick1(array[] of {"normal", "row", "column"}, st.lanesdir & 3);
		if(st.lanesdir & 4)
			s += " fill-reverse";
		if(st.lanesdir & 8)
			s += " track-reverse";
		return s;
	"grid-lanes-pack" =>	return pick1(array[] of {"normal", "dense"}, st.lanespack);
	"fit-tolerance" or "flow-tolerance" =>
		if(st.tolerance.kind == Style->Lnone)
			return "infinite";
		return lenstr(st.tolerance);
	"flex-line-count" =>
		if(st.flexlines < 1)
			return "1";
		return string st.flexlines;
	"text-group-align" =>
		if(st.tgalign == 0)
			return "none";
		case st.tgalign - 1 {
		Style->Astart =>	return "start";
		Style->Aend =>	return "end";
		Style->Aleft =>	return "left";
		Style->Aright =>	return "right";
		}
		return "center";
	"text-fit" =>
		if(st.fitmode == 0)
			return "none";
		s := pick1(array[] of {"grow", "shrink"}, st.fitmode - 1);
		if(st.fitmethod != 0)
			s += pick1(array[] of {"", " per-line", " per-line-all"}, st.fitmethod);
		if(st.fitlimit != 0.0)
			s += " " + num(100.0 * st.fitlimit) + "%";
		return s;
	"grid-auto-flow" =>	return pick1(array[] of {"row", "column", "dense", "column dense"}, st.autoflow);
	"grid-column-start" =>	return gridline(st.colstart);
	"grid-column-end" =>	return gridline(st.colend);
	"grid-row-start" =>	return gridline(st.rowstart);
	"grid-row-end" =>	return gridline(st.rowend);
	"table-layout" =>
		if(st.tablefixed)
			return "fixed";
		return "auto";
	"caption-side" =>
		if(st.captionbottom)
			return "bottom";
		return "top";
	"empty-cells" =>
		if(st.hideempty)
			return "hide";
		return "show";
	"column-count" =>
		if(st.colcount == 0)
			return "auto";
		return string st.colcount;
	"column-width" =>	return lenstr(st.colwidth);
	"column-height" =>	return lenstr(st.colheight);
	"column-wrap" =>
		case st.colwrap {
		1 =>	return "wrap";
		2 =>	return "nowrap";
		}
		return "auto";
	"column-span" =>
		if(st.colspan)
			return "all";
		return "none";
	"column-fill" =>
		if(st.colfill)
			return "auto";
		return "balance";
	"column-rule-width" =>	return rulevals(st, 0, 0);
	"column-rule-style" =>	return rulevals(st, 0, 1);
	"column-rule-color" =>	return rulevals(st, 0, 2);
	"row-rule-width" =>	return rulevals(st, 1, 0);
	"row-rule-style" =>	return rulevals(st, 1, 1);
	"row-rule-color" =>	return rulevals(st, 1, 2);
	"column-rule-break" =>	return pick1(rulebreaks, ruleof(st, 0).brk);
	"row-rule-break" =>	return pick1(rulebreaks, ruleof(st, 1).brk);
	"column-rule-visibility-items" =>	return pick1(rulevis, ruleof(st, 0).vis);
	"row-rule-visibility-items" =>	return pick1(rulevis, ruleof(st, 1).vis);
	"column-rule-inset-cap-start" =>	return ruleinset(st, 0, 0);
	"column-rule-inset-cap-end" =>	return ruleinset(st, 0, 1);
	"column-rule-inset-junction-start" =>	return ruleinset(st, 0, 2);
	"column-rule-inset-junction-end" =>	return ruleinset(st, 0, 3);
	"row-rule-inset-cap-start" =>	return ruleinset(st, 1, 0);
	"row-rule-inset-cap-end" =>	return ruleinset(st, 1, 1);
	"row-rule-inset-junction-start" =>	return ruleinset(st, 1, 2);
	"row-rule-inset-junction-end" =>	return ruleinset(st, 1, 3);
	"rule-overlap" =>
		if(st.ruleover)
			return "column-over-row";
		return "row-over-column";
	"break-before" =>
		if(st.brkcol & 1)
			return "column";
		if(st.brkcol & 4)
			return "avoid";
		return "auto";
	"break-after" =>
		if(st.brkcol & 2)
			return "column";
		if(st.brkcol & 8)
			return "avoid";
		return "auto";
	"box-decoration-break" =>
		if(st.wbox & Style->WBclone)
			return "clone";
		return "slice";
	"break-inside" =>
		if(st.brkavoid)
			return "avoid";
		return "auto";
	"object-view-box" =>
		if(st.viewbox == nil)
			return "none";
		return shapestr(st, st.viewbox, Style->SBborder);
	"object-fit" =>	return pick1(fits, st.objectfit);
	"object-position" =>	return bgpos(st.objx) + " " + bgpos(st.objy);
	"image-rendering" =>
		case st.imgrend {
		1 => return "pixelated";
		2 => return "crisp-edges";
		}
		return "auto";
	"image-orientation" =>
		if(st.imgorient)
			return "none";
		return "from-image";
	"cursor" =>
		if(st.cursor == nil)
			return "auto";
		return st.cursor;
	"user-select" =>
		us := array[] of {"auto", "text", "none", "contain", "all"};
		return us[st.usersel];
	"pointer-events" =>
		return (array[] of {"none", "auto", "visiblefill", "visiblestroke", "visible", "painted", "fill", "stroke", "all", "bounding-box", "visiblepainted"})[st.pointer];
	"appearance" =>
		if(st.base || st.appearance == 4)	# (4: a ::picker(select)'s, which styleof does not make over)
			return "base-select";
		if(st.appearance == 3)
			return "menulist-button";
		if(st.appearance)
			return "auto";
		return "none";
	"accent-color" =>
		if(st.accent == 0)
			return "auto";
		return colourof(st, "accent-color", st.accent);
	"caret-color" =>
		if(st.carett != nil && st.carett != " ")
			return colour(st, st.caret) + " " + colour(st, int st.carett);
		return colourof(st, "caret-color", st.caret);
	"scrollbar-width" =>
		case st.sbwidth {
		1 =>	return "thin";
		2 =>	return "none";
		}
		return "auto";
	"scrollbar-color" =>
		if(st.sbcolor == nil)
			return "auto";
		return colour(st, st.sbcolor[0]) + " " + colour(st, st.sbcolor[1]);
	"caret-shape" =>
		case st.caretshape {
		1 =>	return "bar";
		2 =>	return "block";
		3 =>	return "underscore";
		}
		return "auto";
	"transform" =>	return matrix(st, w, h);
	"transform-origin" =>
		o := length(st.tox.resolve(real w)) + " " + length(st.toy.resolve(real h));
		if(st.toz != 0.0)
			o += " " + length(st.toz);
		return o;
	"translate" =>	return translation(st.itrans);
	"rotate" =>	return turn(st.irot);
	"scale" =>	return scaling(st.iscale);
	"transform-box" =>
		if(st.tbox == Style->SBnone)
			return "view-box";
		return shapeboxes[st.tbox];
	"transform-style" =>
		if(st.tform & Style->TBpreserve)
			return "preserve-3d";
		return "flat";
	"backface-visibility" =>
		if(st.tform & Style->TBhidden)
			return "hidden";
		return "visible";
	"perspective" =>
		if(st.persp < 0.0)
			return "none";
		return length(st.persp);
	"perspective-origin" =>
		return length(st.perspx.resolve(real w)) + " " + length(st.perspy.resolve(real h));
	"filter" =>	return filters(st, st.filter);
	"backdrop-filter" =>	return filters(st, st.behind);
	"isolation" =>
		if(st.ctx & Style->SCisolate)
			return "isolate";
		return "auto";
	"mix-blend-mode" =>	return pick1(blends, st.blend);
	"clip" =>
		if(st.cliprect == nil)
			return "auto";
		return "rect(" + lenstr(st.cliprect[0]) + ", " + lenstr(st.cliprect[1]) + ", " + lenstr(st.cliprect[2]) + ", " + lenstr(st.cliprect[3]) + ")";
	"clip-path" =>
		return bshapestr(st, st.clip, Style->SBborder);
	"shape-outside" =>	return bshapestr(st, st.shapeout, Style->SBmargin);
	"shape-margin" =>	return lenstr(st.shapemargin);
	"offset-path" =>
		if(st.motion == nil)
			return "none";
		if(st.motion.path != nil)
			case st.motion.path.kind {
			Style->SHinset or Style->SHrect or Style->SHxywh or Style->SHcmds or Style->SHellipse or Style->SHpolygon or Style->SHpath =>
				return bshapestr(st, st.motion.path, Style->SBborder);
			}
		if(st.motion.ray != Style->MRnone && len st.motion.src > 4 && st.motion.src[0:4] == "ray(")
			return raytext(st.motion);
		return st.motion.src;
	"hyphenate-limit-chars" =>
		if(st.hyphlim == nil)
			return "auto";
		s := "";
		n := len st.hyphlim;
		if(n == 3 && st.hyphlim[2] == st.hyphlim[1])
			n = 2;
		if(n == 2 && st.hyphlim[1] == 0)
			n = 1;
		for(i := 0; i < n; i++) {
			if(i > 0)
				s += " ";
			if(st.hyphlim[i] == 0)
				s += "auto";
			else
				s += string st.hyphlim[i];
		}
		return s;
	"offset-distance" =>
		if(st.motion == nil)
			return "0px";
		return lenstr(st.motion.dist);
	"offset-rotate" =>
		if(st.motion == nil)
			return "auto";
		a := num(st.motion.turn * 180.0 / Math->Pi) + "deg";
		if(st.motion.along && st.motion.turn == 0.0)
			return "auto";
		if(st.motion.along)
			return "auto " + a;
		return a;
	"offset-anchor" =>
		if(st.motion == nil || !st.motion.anchor)
			return "auto";
		return lenstr(st.motion.ax) + " " + lenstr(st.motion.ay);
	"offset-position" =>
		if(st.motion == nil || st.motion.pos == Style->MPnormal)
			return "normal";
		if(st.motion.pos == Style->MPauto)
			return "auto";
		return lenstr(st.motion.px) + " " + lenstr(st.motion.py);
	"shape-image-threshold" =>	return num(st.shapethresh);
	"contain" =>	return contains(style->saidcontain(st));
	"contain-intrinsic-width" =>	return autolen(st.cisauto & 1, lenstr(st.cisw));
	"border-shape" =>
		if(st.bshape == nil)
			return "none";
		bs := bshapestr(st, st.bshape[0], Style->SBhalf);
		if(len st.bshape > 1) {
			(b0, b1) := (bshapestr(st, st.bshape[0], -1), bshapestr(st, st.bshape[1], -1));
			if(b0 == b1)	# (one is both; what is left of that is one's default)
				return bs;
			bs = bshapestr(st, st.bshape[0], Style->SBborder) + " " + bshapestr(st, st.bshape[1], Style->SBpadding);
		}
		return bs;
	"contain-intrinsic-height" =>	return autolen(st.cisauto & 2, lenstr(st.cish));
	"container-type" =>
		s := pick1(array[] of {"normal", "inline-size", "size"}, st.cqtype);
		if(st.cqkinds) {
			if(st.cqtype == 0)
				s = "";
			if(st.cqkinds & 2)
				s += " scroll-state";
			if(st.cqkinds & 4)
				s += " anchored";
			if(s[0] == ' ')
				s = s[1:];
		}
		return s;
	"container-name" =>
		s := "";
		for(l := st.cqnames; l != nil; l = tl l)
			s += " " + hd l;
		if(s == "")
			return "none";
		return s[1:];
	"fill" or "stroke" =>
		c := st.svgfill;
		if(p == "stroke")
			c = st.svgstroke;
		if(c == nil) {
			if(p == "stroke")
				return "none";
			return "rgb(0, 0, 0)";
		}
		if(c == "currentcolor")
			return colour(st, st.color);
		if(len c == 7 && c[0] == '#')
			return sys->sprint("rgb(%d, %d, %d)", hex(c[1:3]), hex(c[3:5]), hex(c[5:7]));
		if(len c > 5 && c[0:4] == "url(") {
			for(i := 4; i < len c && c[i] != ')'; i++)
				;
			if(i < len c) {
				after := c[i+1:];
				if(after == " currentcolor")
					after = " " + colour(st, st.color);
				else if(len after == 8 && after[1] == '#')
					after = sys->sprint(" rgb(%d, %d, %d)", hex(after[2:4]), hex(after[4:6]), hex(after[6:8]));
				return "url(\"" + c[4:i] + "\")" + after;
			}
		}
		return c;
	"math-depth" =>	return string st.mathdepth;
	"math-shift" =>
		if(st.mathcramped)
			return "compact";
		return "normal";
	"math-style" =>
		if(st.mathcompact)
			return "compact";
		return "normal";
	"-webkit-text-fill-color" =>	return colourof(st, "-webkit-text-fill-color", st.textfill);
	"-webkit-line-clamp" =>
		if(st.clamp == 0)
			return "none";
		return string st.clamp;
	}
	return shorthand(st, p, w, h, ps);
}

hex(s: string): int
{
	v := 0;
	for(i := 0; i < len s; i++) {
		c := s[i];
		if(c >= 'a')
			c -= 'a' - 10;
		else if(c >= 'A')
			c -= 'A' - 10;
		else
			c -= '0';
		v = v*16 + c;
	}
	return v;
}

subnames(v: array of ref Css->Tok): string
{
	if(len v == 0)
		return "";
	return " " + css->tostring(v);
}

cornershape(st: ref St, i: int): string
{
	k := 1.0;
	if(st.corner != nil)
		k = st.corner[i];
	if(k >= Style->Square)
		return "superellipse(infinity)";
	if(k <= -Style->Square)
		return "superellipse(-infinity)";
	return "superellipse(" + num(k) + ")";
}

cornerstr(st: ref St, i: int): string
{
	x := lenstr((array[] of {st.rtl, st.rtr, st.rbr, st.rbl})[i]);
	if(st.ry == nil || (y := lenstr(st.ry[i])) == x)
		return x;
	return x + " " + y;
}

shorthand(st: ref St, p: string, w, h, ps: int): string
{
	case p {
	"margin" or "padding" or "inset" or "scroll-margin" or "scroll-padding" =>
		pre := p + "-";
		if(p == "inset")
			pre = "";
		return fourof(st, pre, "", w, h, ps);
	"border-width" =>	return fourof(st, "border-", "-width", w, h, ps);
	"border-style" =>	return fourof(st, "border-", "-style", w, h, ps);
	"border-color" =>	return fourof(st, "border-", "-color", w, h, ps);
	"corner-shape" =>
		return four(cornershape(st, 0), cornershape(st, 1), cornershape(st, 2), cornershape(st, 3));
	"border-radius" =>
		h := four(lenstr(st.rtl), lenstr(st.rtr), lenstr(st.rbr), lenstr(st.rbl));
		if(st.ry == nil)
			return h;
		v := four(lenstr(st.ry[0]), lenstr(st.ry[1]), lenstr(st.ry[2]), lenstr(st.ry[3]));
		if(v == h)
			return h;
		return h + " / " + v;
	"border-top" or "border-right" or "border-bottom" or "border-left" or "outline" =>
		(a, b, c) := (value(st, p + "-width", w, h, ps), value(st, p + "-style", w, h, ps), value(st, p + "-color", w, h, ps));
		if(p == "outline")
			return c + " " + b + " " + a;
		return a + " " + b + " " + c;
	"border" =>
		s := value(st, "border-top", w, h, ps);
		if(s != value(st, "border-right", w, h, ps) || s != value(st, "border-bottom", w, h, ps) || s != value(st, "border-left", w, h, ps))
			return "";
		return s;
	"overflow" =>	return two(value(st, "overflow-x", w, h, ps), value(st, "overflow-y", w, h, ps));
	"flex" =>	return value(st, "flex-grow", w, h, ps) + " " + value(st, "flex-shrink", w, h, ps) + " " + value(st, "flex-basis", w, h, ps);
	"flex-flow" =>	return value(st, "flex-direction", w, h, ps) + " " + value(st, "flex-wrap", w, h, ps);
	"column-rule" =>	return ruletext(st, 0);
	"row-rule" =>	return ruletext(st, 1);
	"rule" =>	return same(ruletext(st, 0), ruletext(st, 1));
	"column-rule-inset" =>	return insettext(st, 0);
	"row-rule-inset" =>	return insettext(st, 1);
	"rule-inset" =>	return same(insettext(st, 0), insettext(st, 1));
	"column-rule-inset-cap" or "row-rule-inset-cap" or "column-rule-inset-junction" or "row-rule-inset-junction" =>
		return two(value(st, p + "-start", w, h, ps), value(st, p + "-end", w, h, ps));
	"column-rule-inset-start" or "column-rule-inset-end" or "row-rule-inset-start" or "row-rule-inset-end" =>
		n := 3;
		if(p[len p - 1] == 't')
			n = 5;
		(q, e) := (p[0:len p - n], p[len p - n:]);
		return same(value(st, q + "cap-" + e, w, h, ps), value(st, q + "junction-" + e, w, h, ps));
	"rule-width" or "rule-style" or "rule-color" or "rule-break" or "rule-visibility-items" or
	"rule-inset-cap" or "rule-inset-junction" or "rule-inset-start" or "rule-inset-end" =>
		return same(value(st, "column-" + p, w, h, ps), value(st, "row-" + p, w, h, ps));
	"gap" =>	return two(value(st, "row-gap", w, h, ps), value(st, "column-gap", w, h, ps));
	"grid-column" or "grid-row" =>
		(a, b) := (value(st, p + "-start", w, h, ps), value(st, p + "-end", w, h, ps));
		g := st.colstart;
		if(p == "grid-row")
			g = st.rowstart;
		if(b == "auto" || a == b && g.name != nil && g.n == 0 && g.span == 0)
			return a;
		return a + " / " + b;
	"grid-area" =>
		return value(st, "grid-row-start", w, h, ps) + " / " + value(st, "grid-column-start", w, h, ps) + " / " +
			value(st, "grid-row-end", w, h, ps) + " / " + value(st, "grid-column-end", w, h, ps);
	"place-content" =>	return two(value(st, "align-content", w, h, ps), value(st, "justify-content", w, h, ps));
	"place-items" =>	return two(value(st, "align-items", w, h, ps), value(st, "justify-items", w, h, ps));
	"place-self" =>	return two(value(st, "align-self", w, h, ps), value(st, "justify-self", w, h, ps));
	"columns" =>	return value(st, "column-width", w, h, ps) + " " + value(st, "column-count", w, h, ps);
	"list-style" =>
		return value(st, "list-style-position", w, h, ps) + " " + value(st, "list-style-image", w, h, ps) + " " + value(st, "list-style-type", w, h, ps);
	"text-decoration" =>
		s := "";
		if((dl := decoline(st.decoration)) != "none")
			s = " " + dl;
		if(st.td != nil && st.td.thick.kind != Style->Lauto)
			s += " " + decolen(st.td.thick);
		if(st.decorationstyle != Style->Bsolid && st.decorationstyle != 0)
			s += " " + decostyle(st.decorationstyle);
		if(st.decorationcolor != Style->Ccurrent && st.decorationcolor != st.color)
			s += " " + colour(st, st.decorationcolor);
		if(s == "")
			return "none";
		return s[1:];
	"text-emphasis" =>
		return value(st, "text-emphasis-style", w, h, ps) + " " + value(st, "text-emphasis-color", w, h, ps);
	"text-wrap" =>
		if(st.textwrap == 0)
			return value(st, "text-wrap-mode", w, h, ps);
		if(value(st, "text-wrap-mode", w, h, ps) == "nowrap")
			return "nowrap " + value(st, "text-wrap-style", w, h, ps);
		return value(st, "text-wrap-style", w, h, ps);
	"font-variant" =>
		if(st.fvlig == nil && st.fvcaps == nil && st.fvnum == nil && st.fvea == nil && st.fvpos == nil && st.fvalt == nil && !st.smallcaps)
			return "normal";
		if(st.smallcaps && !allsmall(st))
			return "small-caps";
		return nil;
	"font" =>
		s := "";
		wd := "";
		if(st.stretch != 100.0) {
			ws := array[] of {50.0, 62.5, 75.0, 87.5, 112.5, 125.0, 150.0, 200.0};
			wn := array[] of {"ultra-condensed", "extra-condensed", "condensed", "semi-condensed", "semi-expanded", "expanded", "extra-expanded", "ultra-expanded"};
			for(i := 0; i < len ws; i++)
				if(st.stretch == ws[i])
					wd = wn[i] + " ";
			if(wd == "")
				return "";	# (the shorthand cannot say it)
		}
		if(st.fontstyle != 0)
			s += value(st, "font-style", w, h, ps) + " ";
		# what the shorthand resets and cannot say
		if(st.fvlig != nil || st.fvnum != nil || st.fvea != nil || st.fvpos != nil || st.fvalt != nil ||
		   st.ffs != nil || st.langover != nil || st.noopsz || st.nokern || st.fsadjkind >= 0 || st.fontvars != nil ||
		   st.fvcaps != nil && (tl st.fvcaps != nil || (hd st.fvcaps).t0 != "smcp"))
			return "";
		if(st.smallcaps)
			s += "small-caps ";
		if(st.weight != 400)
			s += string st.weight + " ";
		s += wd + length(st.fontsize);
		if(st.lineheight.kind != Style->Lnormal)
			s += " / " + value(st, "line-height", w, h, ps);
		return s + " " + family(st);
	"background" =>
		n := len st.bg;
		if(n == 0)
			n = 1;
		s := "";
		for(i := 0; i < n; i++) {
			b: array of ref Bg;
			if(i < len st.bg)
				b = st.bg[i:i+1];
			if(i > 0)
				s += ", ";
			c := "rgba(0, 0, 0, 0)";	# (as Chromium writes them: the last layer has the color)
			if(i == n - 1)
				c = colour(st, st.bgcolor);
			s += c + " " + layers(st, b, "image") + " " + layers(st, b, "repeat") + " " +
				layers(st, b, "attachment") + " " + layers(st, b, "position") + " / " + layers(st, b, "size") + " " +
				layers(st, b, "origin") + " " + layers(st, b, "clip");
		}
		return s;
	}
	return nil;
}

longhands := array[] of {
	"accent-color", "anchor-name", "anchor-scope", "position-anchor", "position-area", "position-try-fallbacks", "position-try-order", "position-visibility", "align-content", "align-items", "align-self", 		"appearance", "aspect-ratio", "background-attachment", "background-blend-mode",
	"background-clip", "background-color", "background-image", "background-origin", "background-position",
	"background-repeat", "background-size", "block-size", "border-block-end-color", "border-block-end-style",
	"border-block-end-width", "border-block-start-color", "border-block-start-style", "border-block-start-width",
	"border-bottom-color", "border-bottom-left-radius", "border-bottom-right-radius", "border-bottom-style",
	"border-bottom-width", "border-collapse", "border-end-end-radius", "border-end-start-radius", "border-image-outset",
	"border-image-repeat", "border-image-slice", "border-image-source", "border-image-width", "border-inline-end-color",
	"border-inline-end-style", "border-inline-end-width", "border-inline-start-color", "border-inline-start-style",
	"border-inline-start-width", "border-left-color", "border-left-style", "border-left-width", "border-right-color",
	"border-right-style", "border-right-width", "border-spacing", "border-start-end-radius", "border-start-start-radius",
	"border-top-color", "border-top-left-radius", "border-top-right-radius", "border-top-style", "border-top-width",
	"bottom", "box-decoration-break", "box-shadow", "box-sizing", "break-after", "break-before", "break-inside", "caption-side", "caret-color", "caret-shape",
	"clear", "clip", "clip-path", "color", "color-scheme", "column-count", "column-fill", "column-gap", "column-height",
	"content-visibility", "shape-image-threshold", "shape-margin", "shape-outside",
	"column-rule-break", "column-rule-color", "column-rule-inset-cap-end", "column-rule-inset-cap-start",
	"column-rule-inset-junction-end", "column-rule-inset-junction-start", "column-rule-style",
	"column-rule-visibility-items", "column-rule-width", "column-span", "column-width", "column-wrap", "contain",
	"contain-intrinsic-height", "contain-intrinsic-width", "container-name", "container-type", "content",
	"counter-increment", "counter-reset", "counter-set", "cursor", "direction", "display", "empty-cells", "fill",
	"backdrop-filter", "filter", "flex-basis", "flex-direction", "flex-grow", "flex-shrink", "flex-wrap", "float", "font-family",
	"font-feature-settings", "font-kerning", "font-language-override", "font-optical-sizing", "font-palette", "font-size",
	"font-stretch", "font-style", "font-variant", "font-variation-settings", "font-weight", "grid-auto-columns",
	"grid-lanes-direction", "grid-lanes-pack", "fit-tolerance", "flow-tolerance", "flex-line-count", "text-fit", "text-group-align", "grid-auto-flow", "grid-auto-rows", "grid-column-end", "grid-column-start", "grid-row-end", "grid-row-start",
	"grid-template-areas", "grid-template-columns", "grid-template-rows", "height", "hyphenate-character", "hyphens",
	"image-orientation", "image-rendering", "inline-size", "inset-block-end", "inset-block-start", "inset-inline-end", "inset-inline-start",
	"isolation", "justify-content", "justify-items", "justify-self", "left", "letter-spacing", "line-break",
	"line-height", "list-style-image", "list-style-position", "list-style-type", "margin-block-end", "margin-block-start",
	"margin-bottom", "margin-inline-end", "margin-inline-start", "margin-left", "margin-right", "margin-top", "mask-clip", "mask-composite",
	"mask-image", "mask-mode", "mask-origin", "mask-position", "mask-repeat", "mask-size", "math-depth", "math-shift", "math-style", "max-block-size",
	"max-height", "max-inline-size", "max-width", "min-block-size", "min-height", "min-inline-size", "min-width",
	"mix-blend-mode", "object-fit", "object-position", "object-view-box", "offset-anchor", "offset-distance", "offset-path", "offset-position", "offset-rotate", "opacity", "perspective", "perspective-origin", "rotate", "scale", "backface-visibility", "order", "outline-color", "outline-offset",
	"outline-style", "outline-width", "overflow-block", "overflow-clip-margin", "overflow-inline", "overflow-wrap",
	"interest-delay-end", "interest-delay-start", "overflow-x", "overflow-y", "padding-block-end", "padding-block-start", "padding-bottom", "padding-inline-end",
	"padding-inline-start", "padding-left", "padding-right", "padding-top", "pointer-events", "position", "quotes",
	"right", "row-gap", "row-rule-break", "row-rule-color", "row-rule-inset-cap-end", "row-rule-inset-cap-start",
	"row-rule-inset-junction-end", "row-rule-inset-junction-start", "row-rule-style",
	"row-rule-visibility-items", "row-rule-width", "rule-overlap", "scroll-margin-bottom", "scroll-margin-left", "scroll-margin-right", "scroll-margin-top",
	"scroll-padding-bottom", "scroll-padding-left", "scroll-padding-right", "scroll-padding-top", "scroll-snap-align",
	"scroll-snap-type", "scrollbar-color", "scrollbar-width", "stroke", "tab-size", "table-layout", "text-align", "text-align-last", "text-decoration",
	"text-decoration-color", "text-decoration-line", "text-decoration-style", "text-indent", "text-justify",
	"initial-letter", "ruby-align", "ruby-position", "text-box-edge", "text-box-trim", "text-decoration-skip-ink", "text-decoration-thickness", "text-emphasis-color", "text-emphasis-position", "text-emphasis-style", "text-underline-offset", "text-underline-position",
	"text-combine-upright", "text-orientation", "text-overflow", "text-shadow", "text-transform", "text-wrap-mode", "text-wrap-style", "top",
	"transform", "transform-box", "transform-origin", "transform-style", "translate", "unicode-bidi", "vertical-align", "visibility",
	"white-space-collapse", "width", "word-break", "word-spacing", "writing-mode", "z-index",
};

names(): array of string
{
	return longhands;
}

min4(n: int): int
{
	if(n > 4)
		return 4;
	return n;
}

# auto, from-font or a length
decolen(l: Style->Len): string
{
	case l.kind {
	Style->Lauto =>	return "auto";
	Style->Lnormal =>	return "from-font";
	}
	return lenstr(l);
}

wstrims(t: int): string
{
	s := "";
	if(t & Style->WTbefore)
		s += " discard-before";
	if(t & Style->WTafter)
		s += " discard-after";
	if(t & Style->WTinner)
		s += " discard-inner";
	return s[1:];
}

allsmall(st: ref St): int
{
	for(l := st.fvcaps; l != nil; l = tl l)
		if((hd l).t0 == "c2sc")
			return 1;
	return 0;
}
