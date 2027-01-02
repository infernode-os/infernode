implement Declared;

#
# Declared values (declared.m).  A property's syntax is read from
# lib/web/properties when it is first wanted, into a tree of G; match()
# gives every place in the value a G can end, each with the canonical
# text of what it matched.  Terms joined by && and || are written in the
# order the syntax has them, whatever order they were given in, which is
# most of what canonical means; the rest is the marks properties(6)
# describes at its head and the types at the end of this file.
#

include "sys.m";
	sys: Sys;
include "draw.m";
include "math.m";
	math: Math;
include "bufio.m";
	bufio: Bufio;
	Iobuf: import bufio;
include "web/dom.m";
include "web/css.m";
	css: Css;
	Tok: import css;
	Kident, Kfunction, Khash, Kstring, Kurl, Kdelim, Knumber, Kpercent, Kdimension, Kws, Kcolon, Ksemicolon, Kcomma, Kblock: import Css;
include "web/style.m";
	style: Style;
	Pcol: import style;
include "web/declared.m";

TABLE: con "/lib/web/properties";

# ---- the table ----

Gkw, Gtype, Gfn, Gcomma, Gslash, Gblk, Gseq, Gand, Gor, Galt, Gmult: con iota;

G: adt {
	op:	int;
	s:	string;		# a keyword, a type's or function's name
	as:	string;		# the keyword it is written as
	k:	cyclic array of ref G;
	lo, hi:	int;		# Gmult; hi < 0: no limit
	comma:	int;		# Gmult: #
	boxed:	int;		# Gmult: =
	need:	int;		# something must match (!)
	min, max:	real;	# Gtype
	range:	int;
	hasd:	int;		# left out where it is d (always, d nil)
	d:	string;
	label:	string;		# the longhand it is the value of
};

Prop: adt {
	name:	string;
	init:	string;
	inh:	int;
	syn:	string;		# its syntax, until g is wanted
	g:	ref G;
	long:	list of string;	# a shorthand's
	how:	string;
	next:	cyclic ref Prop;
};

R: adt {	# what a G matched
	s:	string;
	drop:	int;		# it need not be written
	items:	array of string;	# a boxed Gmult's, all of them
	parts:	list of ref Part;	# last first
	lit:	int;		# a comma (1) or slash (2)
};

Part: adt {
	label, s:	string;
	i:	int;		# which layer
};

Way: adt {	# many()'s: some of its terms, and where they end
	e:	int;
	l:	list of ref R;
};

M: adt {
	e:	int;		# where it ends
	r:	ref R;
};

props: array of ref Prop;
types: array of ref Prop;
aliases: array of (string, string);
order: list of string;
lock: chan of int;

NHASH: con 256;

hash(s: string): int
{
	h := 0;
	for(i := 0; i < len s; i++)
		h = (h*31 + s[i]) & 16rFFFFFF;
	return h % NHASH;
}

find(t: array of ref Prop, s: string): ref Prop
{
	for(p := t[hash(s)]; p != nil; p = p.next)
		if(p.name == s)
			return p;
	return nil;
}

enter(t: array of ref Prop, p: ref Prop)
{
	h := hash(p.name);
	p.next = t[h];
	t[h] = p;
}

init(s: Style, c: Css): string
{
	if(props != nil)
		return nil;
	sys = load Sys Sys->PATH;
	math = load Math Math->PATH;
	bufio = load Bufio Bufio->PATH;
	if(bufio == nil)
		return sys->sprint("cannot load %s: %r", Bufio->PATH);
	(style, css) = (s, c);
	fd := bufio->open(TABLE, Bufio->OREAD);
	if(fd == nil)
		return sys->sprint("cannot open %s: %r", TABLE);
	ps := array[NHASH] of ref Prop;
	types = array[NHASH] of ref Prop;
	al: list of (string, string);
	while((l := fd.gets('\n')) != nil) {
		l = trim(l);
		if(l == nil || l[0] == '#')
			continue;
		if(l[0] == '<') {
			i := index(l, "> = ");
			enter(types, ref Prop(l[1:i], nil, 0, l[i+4:], nil, nil, nil, nil));
			continue;
		}
		if((i := index(l, " -> ")) > 0) {
			al = (l[0:i], trim(l[i+4:])) :: al;
			continue;
		}
		if((i = index(l, " := ")) > 0) {
			(nil, f) := sys->tokenize(cut(l[i+4:]).t0, " ");
			(how, syn) := cut(cut(l[i+4:]).t1);
			enter(ps, ref Prop(l[0:i], nil, 0, syn, nil, f, how, nil));
			order = l[0:i] :: order;
			continue;
		}
		(nm, rest) := cut(l);
		(v, syn) := cut(rest);
		inh := 0;
		if(len v > 2 && v[0:2] == "i ") {
			inh = 1;
			v = v[2:];
		}
		enter(ps, ref Prop(nm, v, inh, syn, nil, nil, nil, nil));
		order = nm :: order;
	}
	aliases = array[len al] of (string, string);
	for(i := len al - 1; i >= 0; i--) {
		aliases[i] = hd al;
		al = tl al;
	}
	lock = chan[1] of int;
	props = ps;
	return nil;
}

# s at its first " | "
cut(s: string): (string, string)
{
	i := index(s, " | ");
	if(i < 0)
		return (trim(s), nil);
	return (trim(s[0:i]), trim(s[i+3:]));
}

index(s, t: string): int
{
	for(i := 0; i + len t <= len s; i++)
		if(s[i] == t[0] && s[i:i+len t] == t)
			return i;
	return -1;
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

prefix(s, p: string): int
{
	return len s >= len p && s[0:len p] == p;
}

suffix(s, p: string): int
{
	return len s >= len p && s[len s - len p:] == p;
}

lower(s: string): string
{
	for(i := 0; i < len s; i++)
		if(s[i] >= 'A' && s[i] <= 'Z')
			s[i] += 'a' - 'A';
	return s;
}

has(l: list of string, s: string): int
{
	for(; l != nil; l = tl l)
		if(hd l == s)
			return 1;
	return 0;
}

# ---- the syntax ----

Y: adt {
	s:	string;
	i:	int;
};

gsyntax(p: ref Prop): ref G
{
	if(p.g == nil)
		p.g = galt(ref Y(p.syn, 0));
	return p.g;
}

newg(op: int, s: string): ref G
{
	return ref G(op, s, nil, nil, 1, 1, 0, 0, 0, 0.0, 0.0, 0, 0, nil, nil);
}

blanks(y: ref Y)
{
	while(y.i < len y.s && (y.s[y.i] == ' ' || y.s[y.i] == '\t'))
		y.i++;
}

atbar(y: ref Y, s: string): int
{
	blanks(y);
	e := y.i + len s;
	if(e > len y.s || y.s[y.i:e] != s || e < len y.s && y.s[e] != ' ')
		return 0;
	y.i = e;
	return 1;
}

rev(l: list of ref G): array of ref G
{
	a := array[len l] of ref G;
	for(i := len a - 1; i >= 0; i--) {
		a[i] = hd l;
		l = tl l;
	}
	return a;
}

joined(op: int, l: list of ref G): ref G
{
	if(len l == 1)
		return hd l;
	g := newg(op, nil);
	g.k = rev(l);
	return g;
}

galt(y: ref Y): ref G
{
	l := gor(y) :: nil;
	while(atbar(y, "|"))
		l = gor(y) :: l;
	return joined(Galt, l);
}

gor(y: ref Y): ref G
{
	l := gand(y) :: nil;
	while(atbar(y, "||"))
		l = gand(y) :: l;
	return joined(Gor, l);
}

gand(y: ref Y): ref G
{
	l := gseq(y) :: nil;
	while(atbar(y, "&&"))
		l = gseq(y) :: l;
	return joined(Gand, l);
}

gseq(y: ref Y): ref G
{
	l: list of ref G;
	for(;;) {
		blanks(y);
		if(y.i >= len y.s || y.s[y.i] == ']' || y.s[y.i] == ')' || y.s[y.i] == '|' || y.s[y.i] == '&')
			break;
		l = gitem(y) :: l;
	}
	return joined(Gseq, l);
}

upto(y: ref Y, stop: string): string
{
	b := y.i;
	for(; y.i < len y.s && y.s[y.i] != ' '; y.i++)
		for(j := 0; j < len stop; j++)
			if(y.s[y.i] == stop[j])
				return y.s[b:y.i];
	return y.s[b:y.i];
}

spaced(s: string): string
{
	for(i := 0; i < len s; i++)
		if(s[i] == '~')
			s[i] = ' ';
	return s;
}

gitem(y: ref Y): ref G
{
	g: ref G;
	case c := y.s[y.i] {
	'[' =>
		y.i++;
		g = galt(y);
		blanks(y);
		y.i++;	# ]
		if(g.op != Gmult && g.label == nil && !g.hasd)
			;
		else {	# (marks after the bracket are the group's, not its one item's)
			k := g;
			g = newg(Gseq, nil);
			g.k = array[] of {k};
		}
		if(y.i < len y.s && y.s[y.i] == '!') {
			y.i++;
			k := g;
			g = newg(Gseq, nil);
			g.k = array[] of {k};
			g.need = 1;
		}
	'\'' =>	# '[' ... ']'
		y.i += 3;
		g = newg(Gblk, "[");
		g.k = array[] of {galtto(y)};
	'<' =>
		y.i++;
		b := y.i;
		while(y.s[y.i] != '>')
			y.i++;
		s := y.s[b:y.i++];
		g = newg(Gtype, s);
		if(s[0] == '\'') {
			e := index(s[1:], "'") + 1;
			nm := s[1:e];
			one := suffix(nm, ":1");
			if(one)
				nm = nm[0:len nm - 2];
			p := find(props, nm);
			k := gsyntax(p);
			if(one && k.op == Gmult && k.comma)
				k = k.k[0];
			g = newg(Gseq, nil);
			g.k = array[] of {k};
			g.label = nm;
		} else {
			if((i := index(s, ":")) > 0) {
				g.label = s[i+1:];
				s = s[0:i];
			}
			if((i = index(s, "[")) > 0) {
				g.range = 1;
				(nil, f) := sys->tokenize(s[i+1:len s - 1], ",");
				g.min = real hd f;
				if(tl f != nil) {
					g.range = 2;
					g.max = real hd tl f;
				}
				s = s[0:i];
			}
			g.s = s;
		}
	',' =>
		y.i++;
		return newg(Gcomma, nil);
	'/' =>
		y.i++;
		return newg(Gslash, nil);
	* =>
		b := y.i;
		while(y.i < len y.s && ((c = y.s[y.i]) >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' || c == '-'))
			y.i++;
		w := y.s[b:y.i];
		if(y.i < len y.s && y.s[y.i] == '(') {
			y.i++;
			g = newg(Gfn, lower(w));
			g.as = w;
			blanks(y);
			if(y.s[y.i] != ')')
				g.k = array[] of {galt(y)};
			blanks(y);
			y.i++;
		} else {
			g = newg(Gkw, lower(w));
			g.as = lower(w);
			if(y.i < len y.s && y.s[y.i] == '>') {
				y.i++;
				g.as = spaced(upto(y, ""));
			}
		}
	}
	for(;;) {
		if(y.i >= len y.s)
			break;
		case y.s[y.i] {
		':' =>
			y.i++;
			g = outer(g);
			g.label = upto(y, "~?*+#{");
			continue;
		'~' =>
			y.i++;
			g = outer(g);
			g.hasd = 1;
			g.d = spaced(upto(y, "?*+#{"));
			continue;
		'?' =>
			y.i++;
			g = mult(g, 0, 1);
			continue;
		'*' =>
			y.i++;
			g = mult(g, 0, -1);
			continue;
		'+' =>
			y.i++;
			g = mult(g, 1, -1);
			continue;
		'#' or '{' =>
			comma := 0;
			(lo, hi) := (1, -1);
			if(y.s[y.i] == '#') {
				comma = 1;
				y.i++;
			}
			if(y.i < len y.s && y.s[y.i] == '{') {
				e := y.i;
				while(y.s[e] != '}')
					e++;
				(nil, f) := sys->tokenize(y.s[y.i+1:e], ",");
				lo = hi = int hd f;
				if(tl f != nil)
					hi = int hd tl f;
				y.i = e+1;
			}
			g = mult(g, lo, hi);
			g.comma = comma;
			if(y.i < len y.s && y.s[y.i] == '=') {
				g.boxed = 1;
				y.i++;
			}
			continue;
		}
		break;
	}
	return g;
}

# (a mark on what has one, or on a type's own tree, is the outside's)
outer(g: ref G): ref G
{
	if(g.op != Gmult && !g.hasd)
		return g;
	o := newg(Gseq, nil);
	o.k = array[] of {g};
	return o;
}

mult(g: ref G, lo, hi: int): ref G
{
	m := newg(Gmult, nil);
	(m.k, m.lo, m.hi) = (array[] of {g}, lo, hi);
	return m;
}

galtto(y: ref Y): ref G
{
	blanks(y);
	g := gitem(y);
	blanks(y);
	y.i += 3;	# ']'
	return g;
}

# ---- matching ----

one(e: int, s: string): list of ref M
{
	return ref M(e, ref R(s, 0, nil, nil, 0)) :: nil;
}

# m with x's, but for one that ends where another does
add(m, x: list of ref M): list of ref M
{
	for(; x != nil; x = tl x) {
		for(l := m; l != nil; l = tl l)
			if((hd l).e == (hd x).e)
				break;
		if(l == nil)
			m = app(m, hd x);
	}
	return m;
}

app(m: list of ref M, x: ref M): list of ref M
{
	if(m == nil)
		return x :: nil;
	return hd m :: app(tl m, x);
}

match(g: ref G, v: array of ref Tok, i: int): list of ref M
{
	m: list of ref M;
	case g.op {
	Gkw =>
		if(i < len v && v[i].kind == Kident && lower(v[i].s) == g.s)
			m = one(i+1, g.as);
	Gcomma =>
		if(i+1 < len v && v[i].kind == Kcomma)
			m = ref M(i+1, ref R(",", 0, nil, nil, 1)) :: nil;
	Gslash =>
		if(i < len v && v[i].kind == Kdelim && v[i].s == "/")
			m = ref M(i+1, ref R("/", 0, nil, nil, 2)) :: nil;
	Gfn =>
		if(i < len v && v[i].kind == Kfunction && lower(v[i].s) == g.s) {
			k := nows(v[i].kids);
			if(g.k == nil) {
				if(len k == 0)
					m = one(i+1, g.as + "()");
			} else
				for(l := match(g.k[0], k, 0); l != nil; l = tl l)
					if((hd l).e == len k) {
						s := (hd l).r.s;
						if((hd l).r.drop)
							s = nil;
						if(suffix(g.s, "-gradient"))
							s = css->gradienttext(s);
						as := g.as;
						if(suffix(g.s, "image-set")) {
							as = "image-set";
							s = setoptions(s);
						}
						m = one(i+1, as + "(" + s + ")");
						(hd m).r.parts = (hd l).r.parts;
						break;
					}
		}
	Gblk =>
		if(i < len v && v[i].kind == Kblock && v[i].s == g.s) {
			k := nows(v[i].kids);
			for(l := match(g.k[0], k, 0); l != nil; l = tl l)
				if((hd l).e == len k) {
					s := (hd l).r.s;
					if(s != nil)
						s = "[" + s + "]";
					m = one(i+1, s);
					break;
				}
		}
	Gtype =>
		m = typ(g, v, i);
	Galt =>
		for(j := 0; j < len g.k; j++)
			m = add(m, match(g.k[j], v, i));
	Gseq =>
		m = seq(g, 0, v, i, nil);
	Gand or Gor =>
		m = anyorder(g, v, i, array[len g.k] of ref R, 0);
	Gmult =>
		m = many(g, v, i);
	}
	if(g.need) {
		x: list of ref M;
		for(; m != nil; m = tl m)
			if((hd m).e > i)
				x = app(x, hd m);
		m = x;
	}
	if(g.hasd || g.label != nil)
		for(l := m; l != nil; l = tl l) {
			r := (hd l).r;
			if((hd l).e == i && r.s == nil)
				continue;
			n := ref *r;
			if(g.label != nil)
				n.parts = ref Part(g.label, r.s, 0) :: r.parts;
			if(g.hasd && (g.d == nil || r.s == g.d))
				n.drop = 1;
			(hd l).r = n;
		}
	return m;
}

seq(g: ref G, j: int, v: array of ref Tok, i: int, got: list of ref R): list of ref M
{
	if(j == len g.k) {
		a := array[len got] of ref R;
		for(k := len a - 1; k >= 0; k--) {
			a[k] = hd got;
			got = tl got;
		}
		return ref M(i, together(a)) :: nil;
	}
	m: list of ref M;
	# a comma beside what was left out is too (Values 4 §2.1)
	if(g.k[j].op == Gcomma && (i == 0 || i == len v || v[i-1].kind == Kcomma))
		return seq(g, j+1, v, i, got);
	for(l := match(g.k[j], v, i); l != nil; l = tl l)
		m = add(m, seq(g, j+1, v, (hd l).e, (hd l).r :: got));
	return m;
}

# terms in any order: every one (&&), or some (||)
anyorder(g: ref G, v: array of ref Tok, i: int, got: array of ref R, n: int): list of ref M
{
	m: list of ref M;
	# (a transition's property is a name the rest are not: last)
	for(o := 0; o < 2*len g.k && i < len v; o++) {
		j := o % len g.k;
		if(got[j] != nil || (g.k[j].label == "transition-property") != (o >= len g.k))
			continue;
		for(l := match(g.k[j], v, i); l != nil; l = tl l) {
			if((hd l).e == i)
				continue;
			a := array[len got] of ref R;
			a[0:] = got;
			a[j] = (hd l).r;
			m = add(m, anyorder(g, v, (hd l).e, a, n+1));
			if(m != nil && longest(m) == len v)
				break;
		}
		if(m != nil && longest(m) == len v)
			break;
	}
	ok := n > 0;
	if(g.op == Gand) {
		ok = 1;
		a := array[len got] of ref R;
		a[0:] = got;
		for(j := 0; j < len g.k && ok; j++)
			if(a[j] == nil) {
				ok = 0;
				for(l := match(g.k[j], v, i); l != nil; l = tl l)
					if((hd l).e == i) {
						a[j] = (hd l).r;
						ok = 1;
					}
			}
		got = a;
	}
	if(ok)
		m = add(m, ref M(i, together(got)) :: nil);
	return m;
}

longest(m: list of ref M): int
{
	n := -1;
	for(; m != nil; m = tl m)
		if((hd m).e > n)
			n = (hd m).e;
	return n;
}

many(g: ref G, v: array of ref Tok, i: int): list of ref M
{
	m: list of ref M;
	if(g.lo == 0)
		m = ref M(i, ref R(nil, 0, nil, nil, 0)) :: nil;
	# (each round, the ways to have n of them)
	w := ref Way(i, nil) :: nil;
	for(n := 1; g.hi < 0 || n <= g.hi; n++) {
		x: list of ref Way;
		for(; w != nil; w = tl w) {
			(e, l) := ((hd w).e, (hd w).l);
			if(n > 1 && g.comma) {
				if(e >= len v || v[e].kind != Kcomma)
					continue;
				e++;
			}
			for(t := match(g.k[0], v, e); t != nil; t = tl t) {
				if((hd t).e == e)
					continue;
				for(z := x; z != nil; z = tl z)
					if((hd z).e == (hd t).e)
						break;
				if(z == nil)
					x = ref Way((hd t).e, (hd t).r :: l) :: x;
			}
		}
		if(x == nil)
			break;
		if(n >= g.lo)
			for(z := x; z != nil; z = tl z) {
				a := array[n] of ref R;
				l := (hd z).l;
				for(k := n-1; k >= 0; k--) {
					a[k] = hd l;
					l = tl l;
				}
				m = add(m, ref M((hd z).e, repeated(g, a)) :: nil);
			}
		w = x;
	}
	# the longest first
	s: list of ref M;
	for(; m != nil; m = tl m)
		s = insert(s, hd m);
	return s;
}

insert(l: list of ref M, x: ref M): list of ref M
{
	if(l == nil || (hd l).e < x.e)
		return x :: l;
	return hd l :: insert(tl l, x);
}

repeated(g: ref G, a: array of ref R): ref R
{
	if(g.hi == 1)
		return a[0];
	r := ref R(nil, 0, nil, nil, 0);
	t := array[len a] of string;
	for(i := 0; i < len a; i++) {
		t[i] = a[i].s;
		l: list of ref Part;
		for(p := a[i].parts; p != nil; p = tl p) {
			q := hd p;
			if(g.comma)
				q = ref Part(q.label, q.s, i);
			l = q :: l;
		}
		for(; l != nil; l = tl l)
			r.parts = hd l :: r.parts;
	}
	if(g.boxed) {
		r.items = t;
		r.s = boxtext(t);
		return r;
	}
	sep := " ";
	if(g.comma)
		sep = ", ";
	for(i = 0; i < len t; i++) {
		if(t[i] == nil)
			continue;
		if(r.s != nil)
			r.s += sep;
		r.s += t[i];
	}
	return r;
}

boxtext(t: array of string): string
{
	n := len t;
	if(n == 4 && t[3] == t[1])
		n = 3;
	if(n == 3 && t[2] == t[0])
		n = 2;
	if(n == 2 && t[1] == t[0])
		n = 1;
	s := t[0];
	for(i := 1; i < n; i++)
		s += " " + t[i];
	return s;
}

together(a: array of ref R): ref R
{
	r := ref R(nil, 0, nil, nil, 0);
	(some, kept, comma) := (0, 0, 0);
	first: string;
	for(i := 0; i < len a; i++) {
		if(a[i] == nil)
			continue;
		if(a[i].items != nil && len a == 1)
			r.items = a[i].items;
		l: list of ref Part;
		for(p := a[i].parts; p != nil; p = tl p)
			l = hd p :: l;
		for(; l != nil; l = tl l)
			r.parts = hd l :: r.parts;
		if(a[i].lit == 0 && a[i].s != nil) {
			some = 1;
			if(first == nil)
				first = a[i].s;
			if(!a[i].drop)
				kept = 1;
		}
	}
	if(some && !kept) {
		r.s = first;
		r.drop = 1;
		return r;
	}
	for(i = 0; i < len a; i++) {
		if(a[i] == nil || a[i].drop || a[i].s == nil)
			continue;
		if(a[i].lit == 1) {
			comma = 1;
			continue;
		}
		# (one that begins with its own comma: [ , <lp> ]?)
		own := len a[i].s > 1 && a[i].s[0] == ',';
		lead := comma && !own && r.s == nil && i > 1;	# (what was before it is not written)
		if((r.s != nil || comma && !own) && !(own && !comma) && !lead)
			r.s += cond(comma, ", ", " ");
		comma = 0;
		r.s += a[i].s;
	}
	if(comma && r.s != nil)	# ([ evenodd , ]? "...")
		r.s += ",";
	return r;
}

cond(c: int, a, b: string): string
{
	if(c)
		return a;
	return b;
}

nows(v: array of ref Tok): array of ref Tok
{
	n := 0;
	for(i := 0; i < len v; i++)
		if(v[i].kind != Kws)
			n++;
	if(n == len v)
		return v;
	r := array[n] of ref Tok;
	n = 0;
	for(i = 0; i < len v; i++)
		if(v[i].kind != Kws)
			r[n++] = v[i];
	return r;
}

whole(g: ref G, v: array of ref Tok): ref R
{
	for(l := match(g, v, 0); l != nil; l = tl l)
		if((hd l).e == len v)
			return (hd l).r;
	return nil;
}

# ---- what is asked ----

name(p: string): string
{
	if(prefix(p, "--") && len p > 2)
		return p;
	p = lower(p);
	if(find(props, p) != nil)
		return p;
	(lo, hi) := (0, len aliases);
	for(i := lo; i < hi; i++)
		if(aliases[i].t0 == p)
			return aliases[i].t1;
	return nil;
}

longhands(p: string): list of string
{
	if((q := find(props, p)) == nil)
		return nil;
	return q.long;
}

shorthands(p: string): list of string
{
	r: list of string;
	for(l := order; l != nil; l = tl l) {
		q := find(props, hd l);
		if(q.long != nil && q.how != "page-break" && has(q.long, p))
			r = bylength(r, q);
	}
	return r;
}

bylength(l: list of string, q: ref Prop): list of string
{
	if(l == nil || len q.long > len longhands(hd l))
		return q.name :: l;
	return hd l :: bylength(tl l, q);
}

initial(p: string): (string, int)
{
	if((q := find(props, p)) == nil)
		return (nil, 0);
	return (q.init, q.inh);
}

names(): list of string
{
	r: list of string;
	for(l := order; l != nil; l = tl l)
		r = hd l :: r;
	return r;
}

iswide(s: string): int
{
	case lower(s) {
	"initial" or "inherit" or "unset" or "revert" or "revert-layer" or "revert-rule" =>
		return 1;
	}
	return 0;
}

hasvar(v: array of ref Tok): int
{
	for(i := 0; i < len v; i++) {
		if(v[i].kind == Kfunction)
			case lower(v[i].s) {
			"var" or "env" or "if" or "attr" or "ident" or "inherit" or "random-item" =>
				return 1;
			* =>
				if(prefix(v[i].s, "--"))
					return 1;	# (a custom function)
			}
		if(v[i].kids != nil && hasvar(v[i].kids))
			return 1;
	}
	return 0;
}

# random-item( <declaration-value>, [ <declaration-value>? ]# )
# (Values 5 9.4): the first is there, and one in braces is that alone
randomitem(v: array of ref Tok): int
{
	(parts, words, braces) := (0, 0, 0);
	for(i := 0; i <= len v; i++) {
		if(i == len v || v[i].kind == Kcomma) {
			if(parts == 0 && words == 0 || braces && words > 1)
				return 0;
			parts++;
			(words, braces) = (0, 0);
			continue;
		}
		case v[i].kind {
		Css->Kws =>	continue;
		Css->Ksemicolon =>	return 0;
		Css->Kdelim =>
			if(v[i].s == "!")
				return 0;
		Css->Kblock =>
			if(v[i].s == "{")
				braces = 1;
		}
		words++;
	}
	return parts >= 2;
}

bad(v: array of ref Tok): int
{
	for(i := 0; i < len v; i++) {
		case v[i].kind {
		Css->Kbadstring or Css->Kbadurl or Css->Krparen or Css->Krbracket or Css->Krbrace =>
			return 1;
		Css->Kfunction =>
			if(lower(v[i].s) == "random-item" && !randomitem(v[i].kids))
				return 1;
		}
		if(v[i].kids != nil && bad(v[i].kids))
			return 1;
	}
	return 0;
}

declare(p, value: string): (int, string, list of (string, string))
{
	no: (int, string, list of (string, string));
	if(prefix(p, "--")) {
		v := css->tokenize(value);
		if(bad(v) || !css->validvars(v))
			return no;
		value = trim(value);
		if(iswide(value))
			value = lower(value);
		return (1, value, (p, value) :: nil);
	}
	q := find(props, p);
	if(q == nil)
		return no;
	raw := css->tokenize(value);
	v := css->rekey(q.name, nows(raw), 0);
	if(len v == 0 || bad(v))
		return no;
	for(i := 0; i < len v; i++)
		if(v[i].kind == Ksemicolon || v[i].kind == Kdelim && v[i].s == "!")
			return no;
	if(len v == 1 && v[0].kind == Kident && iswide(v[0].s)) {
		w := lower(v[0].s);
		return (1, w, each(q, w));
	}
	if(hasvar(v)) {
		if(!css->validvars(raw))
			return no;
		t := trim(value);
		if(q.long != nil)
			return (1, t, each(q, ""));
		return (1, t, (p, t) :: nil);
	}
	take();
	{
		ofprop = q.name;
		r := declare1(q, v);
		letgo();
		if(p == "font-style" && r.t0 && len v == 2 && v[1].kind == Kdimension && v[1].n == 0.0)
			return (1, "normal", (p, "normal") :: nil);	# (oblique by nothing)
		return r;
	} exception {
	"*" =>
		letgo();
		raise;
	}
}

# one at a time.  A process killed in it (a page's script, as its page
# goes) keeps the lock: nothing takes this long, so it is taken from it
take()
{
	for(n := 0;; n++) {
		alt {
		lock <-= 1 =>
			return;
		* =>
			;
		}
		if(n >= 3000) {
			letgo();
			n = 0;
		}
		sys->sleep(1);
	}
}

letgo()
{
	alt {
	<-lock =>
		;
	* =>
		;
	}
}

valid(p: string, v: array of ref Tok): int
{
	q := find(props, p);
	if(q == nil)
		return 1;
	v = css->rekey(q.name, nows(v), 0);
	if(len v == 0 || bad(v))
		return 0;
	for(i := 0; i < len v; i++)
		if(v[i].kind == Ksemicolon || v[i].kind == Kdelim && v[i].s == "!")
			return 0;
	if(len v == 1 && v[0].kind == Kident && iswide(v[0].s) || hasvar(v))
		return 1;
	ofprop = q.name;
	return declare1(q, v).t0;
}

# a gap rule shorthand (Gaps 1 §3.4) that is a list, repeats in it
rules(q: ref Prop, v: array of ref Tok): (int, string, list of (string, string))
{
	no: (int, string, list of (string, string));
	(ok, w) := rulelist(q, v, 1);
	if(!ok)
		return no;
	f: list of (string, string);
	for(l := q.long; l != nil; l = tl l) {
		k := 0;
		if(suffix(hd l, "-style"))
			k = 1;
		else if(suffix(hd l, "-color"))
			k = 2;
		f = (hd l, w[k]) :: f;
	}
	return (1, w[3], f);
}

# how many repeat(auto, ...)s a list has: one at most
autos(v: array of ref Tok): int
{
	n := 0;
	for(i := 0; i < len v; i++)
		if(v[i].kind == Kfunction && lower(v[i].s) == "repeat" && len (k := nows(v[i].kids)) > 0 && k[0].kind == Kident && lower(k[0].s) == "auto")
			n++;
	return n;
}

# the widths, styles and colours of such a list, and all of it
rulelist(q: ref Prop, v: array of ref Tok, top: int): (int, array of string)
{
	w := array[4] of string;
	if(top && autos(v) > 1)
		return (0, nil);
	pre := "column-rule-";
	if(q.name != "column-rule")
		pre = "row-rule-";
	for(l := args(v); l != nil; l = tl l) {
		a := nows(hd l);
		t := array[4] of string;
		if(top && len a == 1 && a[0].kind == Kfunction && lower(a[0].s) == "repeat") {
			k := nows(a[0].kids);
			if(len k < 3 || k[1].kind != Kcomma)
				return (0, nil);
			n := kwin(k[0], "auto" :: nil);
			if(n == nil) {
				g := newg(Gtype, "integer");
				(g.range, g.min) = (1, 1.0);
				if((n = numeric(k[0], NUM|WHOLE, g)) == nil)
					return (0, nil);
			}
			(ok, u) := rulelist(q, k[2:], 0);
			if(!ok)
				return (0, nil);
			for(i := 0; i < 4; i++)
				t[i] = "repeat(" + n + ", " + u[i] + ")";
		} else {
			r := whole(gsyntax(q), a);
			if(r == nil || len a == 1 && a[0].kind == Kfunction && lower(a[0].s) == "repeat")
				return (0, nil);
			d := array[] of {"medium", "none", "currentcolor"};
			for(i := 0; i < 3; i++)
				if((t[i] = part(r, pre + (array[] of {"width", "style", "color"})[i], 0)) == nil)
					t[i] = d[i];
			t[3] = r.s;
		}
		for(i := 0; i < 4; i++) {
			if(w[i] != nil)
				w[i] += ", ";
			w[i] += t[i];
		}
	}
	return (1, w);
}

spacedout(v: array of ref Tok): array of ref Tok
{
	r := array[2*len v] of ref Tok;
	for(i := 0; i < len v; i++) {
		r[2*i] = ref Tok(Kws, " ", 0.0, 0, nil, nil);
		r[2*i+1] = v[i];
	}
	return r[1:];
}

each(q: ref Prop, s: string): list of (string, string)
{
	if(q.long == nil)
		return (q.name, s) :: nil;
	return eachof(q.long, s);
}

eachof(l: list of string, s: string): list of (string, string)
{
	if(l == nil)
		return nil;
	return (hd l, s) :: eachof(tl l, s);
}

declare1(q: ref Prop, v: array of ref Tok): (int, string, list of (string, string))
{
	if(q.long != nil && suffix(q.name, "rule") && (len args(v) > 1 || len v == 1 && v[0].kind == Kfunction && lower(v[0].s) == "repeat"))
		return rules(q, v);
	r := whole(gsyntax(q), v);
	if(r == nil)
		return (0, nil, nil);
	if((suffix(q.name, "rule-width") || suffix(q.name, "rule-style") || suffix(q.name, "rule-color")) && autos(v) > 1)
		return (0, nil, nil);
	if(q.name == "flex" && len v == 3 && v[0].kind == Css->Knumber && v[0].n == 0.0 && v[1].kind == Css->Knumber && v[2].kind == Css->Knumber && v[2].n != 0.0)
		return (0, nil, nil);	# (a 0 no two factors are before is one: Flexbox 7.1.1)
	if(q.name == "font" && len v == 1 && v[0].kind == Kident)
		return (1, lower(v[0].s), each(q, ""));	# a system font: what its longhands are is not said (CSSOM: system-fonts-serialization)
	if((q.name == "offset-path" || q.name == "offset") && ruledpath(v))
		return (0, nil, nil);	# (a path to move along has no fill rule: Motion 1 2.1)
	if(q.name == "line-clamp" && len v == 1 && v[0].kind == Css->Kident && lower(v[0].s) == "-webkit-legacy")
		return (0, nil, nil);
	if(q.long == nil) {
		if(r.s == nil)
			return (0, nil, nil);
		case q.name {
		"hanging-punctuation" or "word-space-transform" =>	r.s = lower(css->tostring(spacedout(v)));	# (as given)
		}
		return (1, r.s, (q.name, r.s) :: nil);
	}
	(s, l) := expand(q, r, v);
	if(l == nil)
		return (0, nil, nil);
	if(s == nil && len v > 0)
		return (0, nil, nil);
	if(q.name == "offset")
		s = lessturn(s);
	if(q.name == "text-decoration" && (s == "auto" || s == "solid" || s == "currentcolor"))
		s = "none";
	if(q.name == "flex-flow" && s == "nowrap")
		s = "row";	# (both initial: the first said)
	return (1, s, l);
}

ruledpath(v: array of ref Tok): int
{
	for(i := 0; i < len v; i++)
		if(v[i].kind == Css->Kfunction && lower(v[i].s) == "path") {
			k := nows(v[i].kids);
			if(len k > 0 && k[0].kind == Css->Kident)
				return 1;
		}
	return 0;
}

# offset's text without a turn of nothing: auto 0deg is auto, its default
lessturn(s: string): string
{
	for(u := list of {" auto 0deg", " auto 0rad", " auto 0grad", " auto 0turn"}; u != nil; u = tl u)
		for(i := 0; i + len hd u <= len s; i++)
			if(s[i:i+len hd u] == hd u && (i + len hd u == len s || s[i+len hd u] == ' '))
				return s[0:i] + s[i+len hd u:];
	return s;
}

typed(kind, value: string): (int, string)
{
	v := nows(css->tokenize(value));
	if(len v == 0 || bad(v))
		return (0, nil);
	lock <-= 1;
	{
		r := whole(galt(ref Y("<" + kind + ">", 0)), v);
		<-lock;
		if(r == nil)
			return (0, nil);
		return (1, r.s);
	} exception {
	"*" =>
		<-lock;
		raise;
	}
}

# ---- shorthands ----

part(r: ref R, label: string, i: int): string
{
	for(l := r.parts; l != nil; l = tl l)
		if((hd l).label == label && (hd l).i == i)
			return (hd l).s;
	return nil;
}

init1(p: string): string
{
	if((q := find(props, p)) == nil)
		return nil;
	return q.init;
}

layers(r: ref R): int
{
	n := 0;
	for(l := r.parts; l != nil; l = tl l)
		if((hd l).i > n)
			n = (hd l).i;
	return n+1;
}

rest(l: list of string, f: list of (string, string)): list of (string, string)
{
	if(l == nil)
		return nil;
	for(x := f; x != nil; x = tl x)
		if((hd x).t0 == hd l)
			return (hd l, (hd x).t1) :: rest(tl l, f);
	return (hd l, init1(hd l)) :: rest(tl l, f);
}

expand(q: ref Prop, r: ref R, v: array of ref Tok): (string, list of (string, string))
{
	s := r.s;
	f: list of (string, string);	# the longhands that are not at their initial values
	case q.how {
	"box" or "twice" or "same" =>
		t := r.items;
		if(t == nil)
			t = array[] of {r.s};
		n := len t;
		a := array[4] of string;
		a[0] = t[0];
		a[1] = a[0];
		if(n > 1)
			a[1] = t[1];
		a[2] = a[0];
		if(n > 2)
			a[2] = t[2];
		a[3] = a[1];
		if(n > 3)
			a[3] = t[3];
		i := 0;
		for(l := q.long; l != nil; l = tl l) {
			if(q.how == "same")
				i = 0;
			else if(q.how == "twice")
				i &= 1;
			f = (hd l, a[i++]) :: f;
		}
	"insets" =>
		# cap start and end, then the junctions'; those as the caps where not said
		(p, k) := (splits(v), array[4] of string);
		for(i := 0; i < 2; i++) {
			w := p[0];
			if(i < len p)
				w = p[i];
			g := gsyntax(find(types, "rule-inset"));
			k[2*i] = whole(g, w[0:1]).s;
			k[2*i+1] = k[2*i];
			if(len w > 1)
				k[2*i+1] = whole(g, w[1:2]).s;
		}
		s = insets(k);
		i = 0;
		for(l := q.long; l != nil; l = tl l)
			f = (hd l, k[i++ & 3]) :: f;
	"each" =>
		for(l := q.long; l != nil; l = tl l)
			if((t := part(r, hd l, 0)) != nil)
				f = (hd l, t) :: f;
		if(q.name == "text-emphasis" || q.name == "container")
			;
	"border" =>
		side := "border-top-";
		if(q.name == "border-block")
			side = "border-block-start-";
		else if(q.name == "border-inline")
			side = "border-inline-start-";
		for(l := q.long; l != nil; l = tl l)
			for(k := list of {"width", "style", "color"}; k != nil; k = tl k)
				if(suffix(hd l, "-" + hd k) && !prefix(hd l, "border-image") && (t := part(r, side + hd k, 0)) != nil)
					f = (hd l, t) :: f;
	"rule" =>
		for(l := q.long; l != nil; l = tl l)
			for(k := list of {"width", "style", "color"}; k != nil; k = tl k)
				if(suffix(hd l, hd k) && (t := part(r, "row-rule-" + hd k, 0)) != nil)
					f = (hd l, t) :: f;
	"outline" =>
		for(l := q.long; l != nil; l = tl l)
			if((t := part(r, hd l, 0)) != nil)
				f = (hd l, t) :: f;
	"radius" =>
		for((i, l) := (0, q.long); l != nil; (i, l) = (i+1, tl l)) {
			t := r.items[i];
			if(r.items[i+4] != t)
				t += " " + r.items[i+4];
			f = (hd l, t) :: f;
		}
	"position" =>
		(x, y) := ("", "");
		for(i := 0; i < layers(r); i++) {
			if(i > 0) {
				x += ", ";
				y += ", ";
			}
			x += part(r, "background-position-x", i);
			y += part(r, "background-position-y", i);
		}
		f = ("background-position-x", x) :: ("background-position-y", y) :: nil;
	"border-image" =>
		vals := array[len q.long] of string;
		i := 0;
		for(l := q.long; l != nil; l = tl l) {
			if((vals[i] = part(r, hd l, 0)) != nil)
				f = (hd l, vals[i]) :: f;
			else
				vals[i] = init1(hd l);
			i++;
		}
		s = borderimage(vals);
	"gridline" =>
		a := splits(v);
		n := len q.long;
		t := array[4] of string;
		for(i := 0; i < len a; i++)
			t[i] = whole(gsyntax(find(types, "grid-line")), a[i]).s;
		if(n == 2) {
			if(t[1] == nil)
				t[1] = idline(t[0]);
			s = t[0];
			if(t[1] != idline(t[0]))
				s += " / " + t[1];
		} else {
			if(t[1] == nil)
				t[1] = idline(t[0]);
			if(t[2] == nil)
				t[2] = idline(t[0]);
			if(t[3] == nil)
				t[3] = idline(t[1]);
			m := 4;
			if(t[3] == idline(t[1])) {
				m = 3;
				if(t[2] == idline(t[0])) {
					m = 2;
					if(t[1] == idline(t[0]))
						m = 1;
				}
			}
			s = t[0];
			for(i = 1; i < m; i++)
				s += " / " + t[i];
		}
		i = 0;
		for(l := q.long; l != nil; l = tl l)
			f = (hd l, t[i++]) :: f;
	"flex" =>
		if(len v == 1 && v[0].kind == Kident && lower(v[0].s) == "none")
			f = ("flex-grow", "0") :: ("flex-shrink", "0") :: nil;
		else {
			(g, h, b) := (part(r, "flex-grow", 0), part(r, "flex-shrink", 0), part(r, "flex-basis", 0));
			if(g == nil)
				g = "1";
			if(h == nil)
				h = "1";
			if(b == nil)
				b = "0%";
			f = ("flex-grow", g) :: ("flex-shrink", h) :: ("flex-basis", b) :: nil;
		}
		s = value(f, "flex-grow") + " " + value(f, "flex-shrink") + " " + dflt(value(f, "flex-basis"), "auto");
	"place" =>
		(a, b) := (hd q.long, hd tl q.long);
		ga := gsyntax(find(props, a));
		gb := gsyntax(find(props, b));
		for(l := match(ga, v, 0); l != nil && f == nil; l = tl l) {
			t := (hd l).r.s;
			if((hd l).e == len v) {
				# one value is both's, but for what the second has not
				u := t;
				if(b == "justify-content" && suffix(t, "baseline"))
					u = "start";
				else if(whole(gb, v) == nil)
					continue;
				f = (a, t) :: (b, u) :: nil;
				s = t;
				if(u != t)
					s += " " + u;
			} else if((w := whole(gb, v[(hd l).e:])) != nil) {
				f = (a, t) :: (b, w.s) :: nil;
				s = t;
				if(w.s != t)
					s += " " + w.s;
			}
		}
		if(f == nil)
			return (nil, nil);
	"page-break" =>
		t := r.s;
		if(t == "always")
			t = "page";
		f = (hd q.long, t) :: nil;
	"white-space" =>
		case r.s {
		"normal" =>	;
		"pre" =>	f = ("white-space-collapse", "preserve") :: ("text-wrap-mode", "nowrap") :: nil;
		"pre-wrap" =>	f = ("white-space-collapse", "preserve") :: nil;
		"pre-line" =>	f = ("white-space-collapse", "preserve-breaks") :: nil;
		* =>
			(c, w) := (dflt(part(r, "white-space-collapse", 0), "collapse"), dflt(part(r, "text-wrap-mode", 0), "wrap"));
			t := dflt(part(r, "white-space-trim", 0), "none");
			f = ("white-space-collapse", c) :: ("text-wrap-mode", w) :: ("white-space-trim", t) :: nil;
			s = whitespace(c, w, t);
		}
	"text-box" =>
		(t, e) := (part(r, "text-box-trim", 0), part(r, "text-box-edge", 0));
		if(t == nil && e == nil)
			s = "normal";
		else {
			if(t == nil)
				t = "trim-both";
			if(e == nil)
				e = "auto";
			f = ("text-box-trim", t) :: ("text-box-edge", e) :: nil;
			if(t == "none" && e == "auto")
				s = "normal";
			else if(e == "auto")
				s = t;
			else if(t == "trim-both")
				s = e;
			else
				s = t + " " + e;
		}
	"spacing" =>
		case r.s {
		"none" =>	f = ("text-spacing-trim", "space-all") :: ("text-autospace", "no-autospace") :: nil;
		"auto" =>	f = ("text-spacing-trim", "auto") :: ("text-autospace", "auto") :: nil;
		* =>
			f = ("text-spacing-trim", dflt(part(r, "text-spacing-trim", 0), "normal")) ::
				("text-autospace", dflt(part(r, "text-autospace", 0), "normal")) :: nil;
		}
	"synthesis" =>
		(nil, w) := sys->tokenize(r.s, " ");
		(a, b, c, d) := ("none", "none", "none", "none");
		if(has(w, "weight"))
			a = "auto";
		if(has(w, "style"))
			b = "auto";
		if(has(w, "oblique-only"))
			b = "oblique-only";
		if(has(w, "small-caps"))
			c = "auto";
		if(has(w, "position"))
			d = "auto";
		f = ("font-synthesis-weight", a) :: ("font-synthesis-style", b) :: ("font-synthesis-small-caps", c) :: ("font-synthesis-position", d) :: nil;
	"variant" =>
		if(r.s == "none")
			f = ("font-variant-ligatures", "none") :: nil;
		else
			for(l := q.long; l != nil; l = tl l)
				if((t := part(r, hd l, 0)) != nil)
					f = (hd l, t) :: f;
	"list-style" =>
		# a none is the image's and the type's, whichever are not given
		n := 0;
		x := array[len v] of ref Tok;
		m := 0;
		for(i := 0; i < len v; i++)
			if(v[i].kind == Kident && lower(v[i].s) == "none")
				n++;
			else
				x[m++] = v[i];
		if(n == 0) {
			for(l := q.long; l != nil; l = tl l)
				if((t := part(r, hd l, 0)) != nil)
					f = (hd l, t) :: f;
		} else {
			(p, g, t) := (string nil, string nil, string nil);
			if(m > 0) {
				if((w := whole(gsyntax(q), x[0:m])) == nil)
					return (nil, nil);
				(p, g, t) = (part(w, "list-style-position", 0), part(w, "list-style-image", 0), part(w, "list-style-type", 0));
			}
			if(n > (g == nil) + (t == nil))
				return (nil, nil);
			if(t == nil)
				t = "none";
			f = ("list-style-position", dflt(p, "outside")) :: ("list-style-image", dflt(g, "none")) :: ("list-style-type", t) :: nil;
			s = nil;
			if(p != nil && p != "outside")
				s = p;
			if(g != nil)
				s = sp(s) + g;
			s = sp(s) + t;
		}
	"columns" =>
		for(l := q.long; l != nil; l = tl l)
			if((t := part(r, hd l, 0)) != nil)
				f = (hd l, t) :: f;
		if(prefix(s, "/"))
			s = "auto " + s;
	"offset" =>
		for(l := q.long; l != nil; l = tl l)
			if((t := part(r, hd l, 0)) != nil)
				f = (hd l, t) :: f;
	"marker" =>
		;
	"font" =>
		if(len v == 1 && v[0].kind == Kident)
			for(l := q.long; l != nil; l = tl l)
				f = (hd l, "") :: f;	# (a system font's: said by the whole alone)
		else
			for(l = q.long; l != nil; l = tl l)
				if((t := part(r, hd l, 0)) != nil)
					f = (hd l, t) :: f;
	"layers" or "transition" =>
		n := layers(r);
		for(l := q.long; l != nil; l = tl l) {
			if(prefix(hd l, "animation-range") || hd l == "animation-timeline")
				continue;	# (reset, one for all)
			s1 := "";
			for(i := 0; i < n; i++) {
				if((t := part(r, hd l, i)) == nil)
					t = init1(hd l);
				else if(t == "none" && hd l == "transition-property" && n > 1)
					return (nil, nil);
				if(i > 0)
					s1 += ", ";
				s1 += t;
			}
			f = (hd l, s1) :: f;
		}
		if(q.name == "animation" && s != nil) {
			# a duration of auto is said where there is a delay, that
			# would be read as the duration (scroll-animations-1)
			a := commas(s);
			s = "";
			for(i := 0; i < len a; i++) {
				if(i > 0)
					s += ", ";
				if(((t := part(r, "animation-duration", i)) == nil || t == "auto") && !prefix(a[i], "auto ") && (t = part(r, "animation-delay", i)) != nil && t != "0s")
					s += "auto ";
				nm := part(r, "animation-name", i);
				t = "";
				clash := 0;
				for(l = q.long; l != nil && nm != nil; l = tl l) {
					if(prefix(hd l, "animation-range") || hd l == "animation-timeline")
						continue;
					x := part(r, hd l, i);
					if(animclash(hd l, nm)) {
						clash = 1;
						x = dflt(x, init1(hd l));
					}
					if(x != nil && (x != init1(hd l) || animclash(hd l, nm)))
						t = sp(t) + x;
				}
				if(clash)
					s += t;	# (what its name would be taken for is said before it)
				else
					s += a[i];
			}
		}
	"range" =>
		return ranges(q, r);
	"corner" =>
		i := 0;
		for(l := q.long; l != nil; l = tl l)
			f = (hd l, r.items[i++]) :: f;
	"trigger" =>
		a := array[6] of {* => ""};
		nm := array[6] of string;
		i := 0;
		for(l := q.long; l != nil; l = tl l)
			nm[i++] = hd l;
		s = "";
		for(i = 0; i < layers(r); i++) {
			t := array[6] of string;
			for(j := 0; j < 6; j++)
				t[j] = part(r, nm[j], i);
			t[0] = dflt(t[0], "none");
			t[1] = dflt(t[1], "auto");
			t[2] = dflt(t[2], "normal");
			t[4] = dflt(t[4], "auto");
			(u, e) := rangepair(t[2], t[3], "normal");
			(w, z) := rangepair(t[4], t[5], "auto");
			(t[3], t[5]) = (e, z);
			if(i > 0)
				s += ", ";
			s += triggertext(t[0], t[1], u, w);
			for(j = 0; j < 6; j++) {
				if(i > 0)
					a[j] += ", ";
				a[j] += t[j];
			}
		}
		for(i = 0; i < 6; i++)
			f = (nm[i], a[i]) :: f;
	"background" =>
		return background(q, r);
	"mask" =>
		return maskof(q, r);
	"grid-template" or "grid" =>
		return grids(q, r, v);
	* =>
		return (nil, nil);
	}
	return (s, rest(q.long, f));
}

sp(s: string): string
{
	if(s == nil)
		return nil;
	return s + " ";
}

dflt(s, d: string): string
{
	if(s == nil)
		return d;
	return s;
}

value(f: list of (string, string), k: string): string
{
	for(; f != nil; f = tl f)
		if((hd f).t0 == k)
			return (hd f).t1;
	return nil;
}

# a grid line left out: the other's name, or auto
idline(s: string): string
{
	if(s == nil || s == "auto" || prefix(s, "span ") || s[0] >= '0' && s[0] <= '9' || s[0] == '-' && len s > 1 && s[1] >= '0' && s[1] <= '9' || prefix(s, "calc("))
		return "auto";
	return s;
}

splits(v: array of ref Tok): array of array of ref Tok
{
	n := 1;
	for(i := 0; i < len v; i++)
		if(v[i].kind == Kdelim && v[i].s == "/")
			n++;
	a := array[n] of array of ref Tok;
	(b, k) := (0, 0);
	for(i = 0; i <= len v; i++)
		if(i == len v || v[i].kind == Kdelim && v[i].s == "/") {
			a[k++] = v[b:i];
			b = i+1;
		}
	return a;
}

# start and end, layer by layer: an end not given is the start's own
# range, or its initial value
ranges(q: ref Prop, r: ref R): (string, list of (string, string))
{
	(a, b) := (hd q.long, hd tl q.long);
	i0 := init1(a);
	(s, x, y) := ("", "", "");
	for(i := 0; i < layers(r); i++) {
		(t, u) := (part(r, a, i), part(r, b, i));
		if(i > 0) {
			s += ", ";
			x += ", ";
			y += ", ";
		}
		(p, e) := rangepair(t, u, i0);
		if(u == "100%" && a == "animation-range-start") {	# (normal, where the start has no name)
			(nil, tw) := sys->tokenize(t, " ");
			if(!rangename(hd tw) && t != "normal")
				p = t;
		}
		x += t;
		y += e;
		s += p;
	}
	return (s, (a, x) :: (b, y) :: nil);
}

# would an animation's name be read as property p of it?
animclash(p, name: string): int
{
	case p {
	"animation-duration" =>
		return name == "auto";
	"animation-timing-function" =>
		case name {
		"ease" or "ease-in" or "ease-out" or "ease-in-out" or "linear" or "step-start" or "step-end" =>
			return 1;
		}
	"animation-iteration-count" =>
		return name == "infinite";
	"animation-direction" =>
		case name {
		"normal" or "reverse" or "alternate" or "alternate-reverse" =>
			return 1;
		}
	"animation-fill-mode" =>
		case name {
		"forwards" or "backwards" or "both" =>
			return 1;
		}
	"animation-play-state" =>
		return name == "running" || name == "paused";
	}
	return 0;
}

# the i'th name of an animation with these values
animname(vals: array of string, q: ref Prop, i: int): string
{
	k := 0;
	for(l := q.long; l != nil; l = tl l) {
		if(hd l == "animation-name" && i < len (a := commas(vals[k])))
			return a[i];
		k++;
	}
	return "none";
}

# a range from t to u (nil: not said), as written, and its end
rangepair(t, u, d: string): (string, string)
{
	(nil, w) := sys->tokenize(t, " ");
	if(rangename(hd w))
		d = hd w;
	if(u == nil)
		u = d;
	if(u != d)
		return (t + " " + u, u);
	return (t, u);
}

triggertext(name, src, when, active: string): string
{
	s := "";
	if(name != "none")
		s = name;
	else if(src == "auto")
		s = "none";
	if(src != "auto")
		s = sp(s) + src;
	if(when != "normal")
		s += " " + when;
	if(active != "auto")
		s += " / " + active;
	return s;
}

rangename(s: string): int
{
	case s {
	"cover" or "contain" or "entry" or "exit" or "entry-crossing" or "exit-crossing" or "scroll" =>
		return 1;
	}
	return 0;
}

background(q: ref Prop, r: ref R): (string, list of (string, string))
{
	n := layers(r);
	names := array[] of {"background-image", "background-position-x", "background-position-y", "background-size", "background-repeat", "background-attachment", "background-origin", "background-clip"};
	a := array[len names] of string;
	color := "transparent";
	s := "";
	for(i := 0; i < n; i++) {
		t := array[len names] of string;
		for(j := 0; j < len names; j++)
			t[j] = part(r, names[j], i);
		c := part(r, "background-color", i);
		if(c != nil && i < n-1)
			return (nil, nil);	# (the last layer's alone)
		if(c != nil)
			color = c;
		if(t[6] != nil && t[7] == nil && t[6] != "text")
			t[7] = t[6];
		else if(t[7] != nil && t[6] == nil) {
			case t[7] {
			"border-box" or "padding-box" or "content-box" =>
				t[6] = t[7];
			* =>
				if(prefix(t[7], "border-area"))
					t[6] = "border-box";
			}
		}
		l := "";
		if(t[0] != nil && t[0] != "none")
			l = t[0];
		if(t[1] != nil && (t[1] != "0%" || t[2] != "0%" || t[3] != nil && t[3] != "auto")) {
			l = sp(l) + bothedges(t[1], t[2]);
			if(t[3] != nil && t[3] != "auto")
				l += " / " + t[3];
		}
		if(t[4] != nil && t[4] != "repeat")
			l = sp(l) + t[4];
		if(t[5] != nil && t[5] != "scroll")
			l = sp(l) + t[5];
		if(t[6] != nil || t[7] != nil) {
			(o, k) := (dflt(t[6], "padding-box"), dflt(t[7], "border-box"));
			if(o != "padding-box" || k != "border-box") {
				if(k == "text" && o != "padding-box" || prefix(k, "border-area") && o != "border-box" || k != "text" && !prefix(k, "border-area"))
					l = sp(l) + o;
				if(k != o)
					l = sp(l) + k;
			}
		}
		if(c != nil && c != "transparent")
			l = sp(l) + c;
		if(l == "")
			l = "none";
		if(i > 0)
			s += ", ";
		s += l;
		for(j = 0; j < len names; j++) {
			if(i > 0)
				a[j] += ", ";
			if(t[j] == nil)
				t[j] = init1(names[j]);
			a[j] += t[j];
		}
	}
	f := ("background-color", color) :: nil;
	for(j := 0; j < len names; j++)
		f = (names[j], a[j]) :: f;
	return (s, rest(q.long, f));
}

# a position by its two axes: one an offset from an edge, the other is
# from its own
bothedges(x, y: string): string
{
	(nx, nil) := sys->tokenize(x, " ");
	(ny, nil) := sys->tokenize(y, " ");
	if(prefix(x, "calc(") || prefix(y, "calc("))
		return x + " " + y;
	if(nx == 2 && ny == 1 && !keyedge(y))
		y = "top " + y;
	else if(ny == 2 && nx == 1 && !keyedge(x))
		x = "left " + x;
	return x + " " + y;
}

keyedge(s: string): int
{
	return s[0] >= 'a' && s[0] <= 'z';
}

maskof(q: ref Prop, r: ref R): (string, list of (string, string))
{
	n := layers(r);
	names := array[] of {"mask-image", "mask-position", "mask-size", "mask-repeat", "mask-origin", "mask-clip", "mask-composite", "mask-mode"};
	a := array[len names] of string;
	s := "";
	for(i := 0; i < n; i++) {
		t := array[len names] of string;
		for(j := 0; j < len names; j++)
			t[j] = part(r, names[j], i);
		if(t[4] != nil && t[5] == nil)
			t[5] = t[4];
		l := "";
		if(t[0] != nil && t[0] != "none")
			l = t[0];
		if(t[1] != nil && (t[1] != "0% 0%" || t[2] != nil && t[2] != "auto")) {
			l = sp(l) + t[1];
			if(t[2] != nil && t[2] != "auto")
				l += " / " + t[2];
		}
		if(t[3] != nil && t[3] != "repeat")
			l = sp(l) + t[3];
		(o, k) := (dflt(t[4], "border-box"), dflt(t[5], "border-box"));
		if(o != "border-box" || k != "border-box" && k != "no-clip")
			l = sp(l) + o;
		if(k != o)
			l = sp(l) + k;
		if(t[6] != nil && t[6] != "add")
			l = sp(l) + t[6];
		if(t[7] != nil && t[7] != "match-source")
			l = sp(l) + t[7];
		if(l == "")
			l = "none";
		if(i > 0)
			s += ", ";
		s += l;
		for(j = 0; j < len names; j++) {
			if(i > 0)
				a[j] += ", ";
			if(t[j] == nil)
				t[j] = init1(names[j]);
			a[j] += t[j];
		}
	}
	f: list of (string, string);
	for(j := 0; j < len names; j++)
		f = (names[j], a[j]) :: f;
	return (s, rest(q.long, f));
}

# grid and grid-template
grids(q: ref Prop, r: ref R, v: array of ref Tok): (string, list of (string, string))
{
	f: list of (string, string);
	(rows, cols, areas) := ("none", "none", "none");
	s := r.s;
	flow := 0;
	for(i := 0; i < len v; i++)
		if(v[i].kind == Kident && lower(v[i].s) == "auto-flow")
			flow = 1;
	sides := splits(v);
	strs := 0;
	for(i = 0; i < len sides[0]; i++)
		if(sides[0][i].kind == Kstring)
			strs = 1;
	if(flow) {
		d := part(r, "df", 0);
		w := "auto-flow";
		if(d != nil)
			w += " dense";
		if((c := part(r, "grid-template-columns", 0)) != nil) {	# auto-flow ... / columns
			cols = c;
			f = ("grid-auto-flow", dflt(d, "row")) :: nil;
			if((a := part(r, "grid-auto-rows", 0)) != nil) {
				f = ("grid-auto-rows", a) :: f;
				if(a != "auto")
					w += " " + a;
			}
			if(w == "auto-flow")
				w = "none";	# (the shortest)
			s = w + " / " + cols;
		} else {
			rows = dflt(part(r, "grid-template-rows", 0), "none");
			fl := "column";
			if(d != nil)
				fl += " dense";
			f = ("grid-auto-flow", fl) :: nil;
			if((a := part(r, "grid-auto-columns", 0)) != nil) {
				f = ("grid-auto-columns", a) :: f;
				if(a != "auto")
					w += " " + a;
			}
			s = rows + " / " + w;
		}
	} else if(strs) {
		(ok, a, rw, t) := arearows(sides[0]);
		if(!ok)
			return (nil, nil);
		(areas, rows, s) = (a, rw, t);
		if((c := part(r, "grid-template-columns", 0)) != nil) {
			cols = c;
			s += " / " + cols;
		}
	} else if(len sides == 2) {
		(rows, cols) = (part(r, "grid-template-rows", 0), part(r, "grid-template-columns", 0));
		s = rows + " / " + cols;
		if(rows == "none" && cols == "none")
			s = "none";
	}
	f = ("grid-template-rows", rows) :: ("grid-template-columns", cols) :: ("grid-template-areas", areas) :: f;
	return (s, rest(q.long, f));
}

# [ <line-names>? <string> <track-size>? <line-names>? ]+
arearows(v: array of ref Tok): (int, string, string, string)
{
	(areas, rows, s) := ("", "", "");
	names := "";
	strs: list of string;
	g := gsyntax(find(types, "track-size"));
	i := 0;
	while(i < len v) {
		while(i < len v && v[i].kind == Kblock) {
			(names, i) = (sp(names) + linenames(v[i]), i+1);
			if(names == " ")
				names = "";
			names = trim(names);
		}
		if(i >= len v)
			break;
		if(v[i].kind != Kstring)
			return (0, nil, nil, nil);
		a := arearow(v[i].s);
		if(a == nil)
			return (0, nil, nil, nil);
		strs = a :: strs;
		if(names != "") {
			rows = sp(rows) + "[" + names + "]";
			s = sp(s) + "[" + names + "]";
			names = "";
		}
		areas = sp(areas) + quoted(a);
		s = sp(s) + quoted(a);
		i++;
		t := "auto";
		if(i < len v && v[i].kind != Kstring && v[i].kind != Kblock) {
			m := match(g, v, i);
			if(m == nil)
				return (0, nil, nil, nil);
			t = (hd m).r.s;
			i = (hd m).e;
		}
		rows = sp(rows) + t;
		if(t != "auto")
			s += " " + t;
	}
	if(names != "") {
		rows += " [" + names + "]";
		s += " [" + names + "]";
	}
	if(!rectangles(strs))
		return (0, nil, nil, nil);
	return (1, areas, rows, s);
}

linenames(t: ref Tok): string
{
	s := "";
	k := nows(t.kids);
	for(i := 0; i < len k; i++)
		s = sp(s) + identtext(k[i].s);
	return s;
}

arearow(s: string): string
{
	r := "";
	for(i := 0; i < len s;) {
		c := s[i];
		if(c == ' ' || c == '\t' || c == '\n' || c == '\r' || c == '\f') {
			i++;
			continue;
		}
		b := i;
		if(c == '.') {
			while(i < len s && s[i] == '.')
				i++;
			r = sp(r) + ".";
			continue;
		}
		while(i < len s && namechar(s[i]))
			i++;
		if(i == b)
			return nil;
		r = sp(r) + s[b:i];
	}
	return r;
}

namechar(c: int): int
{
	return c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' || c == '-' || c == '_' || c >= 16r80;
}

# rows of a grid's areas: as many cells in each, and each name's a rectangle
rectangles(l: list of string): int
{
	n := len l;
	a := array[n] of array of string;
	for(i := n-1; i >= 0; i--) {
		(k, f) := sys->tokenize(hd l, " ");
		a[i] = array[k] of string;
		for(j := 0; j < k; j++) {
			a[i][j] = hd f;
			f = tl f;
		}
		l = tl l;
	}
	for(i = 1; i < n; i++)
		if(len a[i] != len a[0])
			return 0;
	for(i = 0; i < n; i++)
		for(j := 0; j < len a[i]; j++) {
			s := a[i][j];
			if(s == nil || s == ".")
				continue;
			(w, h) := (1, 1);
			while(j+w < len a[i] && a[i][j+w] == s)
				w++;
			while(i+h < n && a[i+h][j] == s)
				h++;
			for(y := i; y < i+h; y++)
				for(x := j; x < j+w; x++) {
					if(a[y][x] != s)
						return 0;
					a[y][x] = nil;
				}
			for(y = i; y < n; y++)
				for(x = 0; x < len a[y]; x++)
					if(a[y][x] == s)
						return 0;
		}
	return 1;
}

# image-set()'s options, each with its resolution (1x where it gives none)
setoptions(s: string): string
{
	a := commas(s);
	r := "";
	for(i := 0; i < len a; i++) {
		o := a[i];
		(e, depth, q) := (0, 0, 0);	# the end of the image
		for(; e < len o; e++) {
			c := o[e];
			if(q) {
				if(c == '\\')
					e++;
				else if(c == q)
					q = 0;
			} else if(c == '"' || c == '\'')
				q = c;
			else if(c == '(')
				depth++;
			else if(c == ')')
				depth--;
			else if(c == ' ' && depth == 0)
				break;
		}
		if(e >= len o || e + 6 <= len o && o[e:e+6] == " type(")
			o = o[0:e] + " 1x" + o[e:];
		if(i > 0)
			r += ", ";
		r += o;
	}
	return r;
}

# ---- a shorthand from its longhands ----

commas(s: string): array of string
{
	l: list of string;
	(b, depth, q) := (0, 0, 0);
	for(i := 0; i < len s; i++) {
		c := s[i];
		if(q) {
			if(c == '\\')
				i++;
			else if(c == q)
				q = 0;
		} else case c {
		'"' or '\'' =>	q = c;
		'(' or '[' =>	depth++;
		')' or ']' =>	depth--;
		',' =>
			if(depth == 0) {
				l = trim(s[b:i]) :: l;
				b = i+1;
			}
		}
	}
	l = trim(s[b:]) :: l;
	a := array[len l] of string;
	for(i = len a - 1; i >= 0; i--) {
		a[i] = hd l;
		l = tl l;
	}
	return a;
}

# gap rules' widths, styles and colours as one list, nil where they are
# not lists of one shape
rulejoin(v: array of string): string
{
	(w, s, c) := (commas(v[0]), commas(v[1]), commas(v[2]));
	if(len w != len s || len w != len c)
		return nil;
	r := "";
	for(i := 0; i < len w; i++) {
		if(i > 0)
			r += ", ";
		k := prefix(w[i], "repeat(") + prefix(s[i], "repeat(") + prefix(c[i], "repeat(");
		if(k == 3) {
			t := array[] of {w[i], s[i], c[i]};
			n := "";
			for(j := 0; j < 3; j++) {
				for(e := 7; t[j][e] != ','; e++)
					;
				if(j > 0 && t[j][7:e] != n)
					return nil;
				n = t[j][7:e];
				t[j] = t[j][e+2:len t[j] - 1];
			}
			if((x := rulejoin(t)) == nil)
				return nil;
			r += "repeat(" + n + ", " + x + ")";
			continue;
		}
		if(k != 0)
			return nil;
		o := "";
		if(w[i] != "medium")
			o = w[i];
		if(s[i] != "none")
			o = sp(o) + s[i];
		if(c[i] != "currentcolor")
			o = sp(o) + c[i];
		if(o == "")
			o = "medium";
		r += o;
	}
	return r;
}

whitespace(c, w, t: string): string
{
	if(t == "none")
		case c + " " + w {
		"collapse wrap" =>	return "normal";
		"preserve nowrap" =>	return "pre";
		"preserve wrap" =>	return "pre-wrap";
		"preserve-breaks wrap" =>	return "pre-line";
		}
	s := "";
	if(c != "collapse")
		s = c;
	if(w != "wrap")
		s = sp(s) + w;
	if(t != "none")
		s = sp(s) + t;
	return s;
}

insets(k: array of string): string
{
	if(k[0] == k[1] && k[0] == k[2] && k[0] == k[3])
		return k[0];
	return k[0] + " " + k[1] + " / " + k[2] + " " + k[3];
}

# border-image's text, what is initial left out
borderimage(vals: array of string): string
{
	s := "";
	if(vals[0] != "none")
		s = vals[0];
	if(vals[1] != "100%" || vals[2] != "1" || vals[3] != "0") {
		s = sp(s) + vals[1];
		if(vals[2] != "1")
			s += " / " + vals[2];
		else if(vals[3] != "0")
			s += " /";
		if(vals[3] != "0")
			s += " / " + vals[3];
	}
	if(vals[4] != "stretch")
		s = sp(s) + vals[4];
	if(s == "")
		s = "none";
	return s;
}

assemble(p: string, vals: array of string): string
{
	q := find(props, p);
	if(q == nil || q.long == nil || len vals != len q.long)
		return nil;
	wide := 0;
	for(i := 0; i < len vals; i++) {
		if(vals[i] == nil)
			return nil;
		wide += iswide(vals[i]);
	}
	if(wide) {
		for(i = 1; i < len vals; i++)
			if(vals[i] != vals[0])
				return nil;
		return vals[0];
	}
	s := "";
	if(suffix(p, "rule") && (len vals == 3 || len vals == 6)) {
		islist := 0;
		for(i = 0; i < len vals; i++) {
			islist |= len commas(vals[i]) > 1 || prefix(vals[i], "repeat(");
			if(i >= 3 && vals[i] != vals[i-3])
				return nil;
		}
		if(islist)
			return rulejoin(vals[0:3]);
	}
	case q.how {
	"box" =>
		if(len vals == 1)
			return vals[0];
		if(prefix(p, "rule") || len vals == 2 && prefix(p, "rule")) {
			if(vals[0] != vals[1])
				return nil;
			return vals[0];
		}
		s = boxtext(vals);
	"insets" =>
		for(i = 4; i < len vals; i++)
			if(vals[i] != vals[i-4])
				return nil;
		s = insets(vals);
	"same" =>
		s = vals[0];
	"twice" =>
		s = boxtext(vals[0:2]);
	"radius" =>
		s = radiustext(vals);
	"corner" =>
		for(i = len vals / 2; i < len vals; i++)
			if(vals[i] == "superellipse(1)")
				vals[i] = "round";
		s = cornertext(vals);
	"trigger" =>
		a := array[len vals] of array of string;
		for(i = 0; i < len vals; i++)
			if(len (a[i] = commas(vals[i])) != len a[0])
				return nil;
		for(i = 0; i < len a[0]; i++) {
			if(i > 0)
				s += ", ";
			s += triggertext(a[0][i], a[1][i], rangepair(a[2][i], a[3][i], "normal").t0, rangepair(a[4][i], a[5][i], "auto").t0);
		}
	"border" =>
		n := 4;
		if(p != "border")
			n = 2;
		for(i = 0; i < 3; i++) {
			for(j := 1; j < n; j++)
				if(vals[i*n+j] != vals[i*n])
					return nil;
			if(vals[i*n] != (array[] of {"medium", "none", "currentcolor"})[i])
				s = sp(s) + vals[i*n];
		}
		if(s == "")
			s = "medium";
	"rule" =>
		for(i = 0; i < 3; i++) {
			if(vals[i] != vals[i+3])
				return nil;
			if(vals[i] != (array[] of {"medium", "none", "currentcolor"})[i])
				s = sp(s) + vals[i];
		}
		if(s == "")
			s = "medium";
	"position" =>
		x := commas(vals[0]);
		y := commas(vals[1]);
		if(len x != len y)
			return nil;
		for(i = 0; i < len x; i++) {
			if(i > 0)
				s += ", ";
			s += x[i] + " " + y[i];
		}
	"gridline" =>
		s = vals[0];
		for(i = 1; i < len vals; i++)
			s += " / " + vals[i];
	"flex" =>
		s = vals[0] + " " + vals[1] + " " + vals[2];
	"place" =>
		s = vals[0] + " " + vals[1];
	"page-break" =>
		s = vals[0];
		if(s == "page")
			s = "always";
	"white-space" =>
		s = whitespace(vals[0], vals[1], vals[2]);
	"text-box" =>
		s = vals[0] + " " + vals[1];
	"synthesis" =>
		w := array[] of {"weight", "style", "small-caps", "position"};
		for(i = 0; i < 4; i++)
			if(vals[i] == "auto")
				s = sp(s) + w[i];
			else if(vals[i] == "oblique-only")
				s = sp(s) + vals[i];
		if(s == "")
			s = "none";
	"variant" =>
		if(vals[0] == "none")
			s = "none";
		else {
			for(i = 0; i < len vals; i++)
				if(vals[i] != "normal")
					s = sp(s) + vals[i];
			if(s == "")
				s = "normal";
		}
	"font" =>
		n := value1(q, vals);
		if((c := value(n, "font-variant-caps")) != "normal" && c != "small-caps")
			return nil;
		for(l := list of {"font-style", "font-variant-caps", "font-weight", "font-stretch"}; l != nil; l = tl l)
			if((t := value(n, hd l)) != "normal") {
				if(hd l == "font-stretch" && len t > 0 && (t[len t - 1] == '%' || prefix(t, "calc("))) {
					# (the shorthand has the words alone)
					if((t = stretchword(t)) == nil)
						return nil;
					if(t == "normal")
						continue;
				}
				s = sp(s) + t;
			}
		s = sp(s) + value(n, "font-size");
		if((lh := value(n, "line-height")) != "normal")
			s += " / " + lh;
		s += " " + value(n, "font-family");
	"list-style" =>
		(s1, t1, u1) := (vals[0], vals[1], vals[2]);
		if(s1 != "outside")
			s = s1;
		if(t1 != "none")
			s = sp(s) + t1;
		if(u1 != "disc" || s == "")
			s = sp(s) + u1;
	"border-image" =>
		s = borderimage(vals);
	"offset" =>
		if(vals[0] != "normal")
			s = vals[0];
		if(vals[1] != "none" || vals[2] != "0px" || vals[3] != "auto" || s == "") {
			s = sp(s) + vals[1];
			if(vals[2] != "0px")
				s += " " + vals[2];
			if(vals[3] != "auto")
				s += " " + vals[3];
		}
		if(vals[4] != "auto")
			s += " / " + vals[4];
	"columns" =>
		if(vals[0] != "auto")
			s = vals[0];
		if(vals[1] != "auto")
			s = sp(s) + vals[1];
		if(s == "")
			s = "auto";
		if(vals[2] != "auto")
			s += " / " + vals[2];
	"grid-template" or "grid" =>
		n := value1(q, vals);
		(rows, cols, areas) := (value(n, "grid-template-rows"), value(n, "grid-template-columns"), value(n, "grid-template-areas"));
		if(p == "grid" && (value(n, "grid-auto-flow") != "row" || value(n, "grid-auto-rows") != "auto" || value(n, "grid-auto-columns") != "auto")) {
			if(areas != "none")
				return nil;
			fl := value(n, "grid-auto-flow");
			if(prefix(fl, "column"))
				s = rows + " / auto-flow" + fl[len "column":] + " " + value(n, "grid-auto-columns");
			else {
				s = "auto-flow ";
				if(fl == "dense")
					s += "dense ";
				s += value(n, "grid-auto-rows") + " / " + cols;
			}
		} else if(areas == "none")
			s = rows + " / " + cols;
		else {
			v := nows(css->tokenize(rows));
			a := nows(css->tokenize(areas));
			(i, j) := (0, 0);
			for(; i < len v; i++) {
				if(v[i].kind == Kblock) {
					s = sp(s) + "[" + linenames(v[i]) + "]";
					continue;
				}
				if(j >= len a || v[i].kind == Kfunction && v[i].s == "repeat")
					return nil;
				s = sp(s) + quoted(a[j++].s) + " " + css->tostring(v[i:i+1]);
			}
			if(j != len a)
				return nil;
			if(cols != "none")
				s += " / " + cols;
		}
	"background" or "mask" or "layers" or "transition" or "range" =>
		n := 0;
		a := array[len vals] of array of string;
		k := 0;
		for(l := q.long; l != nil; l = tl l) {
			a[k] = commas(vals[k]);
			if(prefix(hd l, "mask-border-")) {	# (reset, never said: Masking 1 7.8)
				if(vals[k] != init1(hd l))
					return nil;
			} else if(hd l != "background-color" && !(p == "animation" && (prefix(hd l, "animation-range") || hd l == "animation-timeline" && vals[k] == "auto"))) {
				if(n == 0)
					n = len a[k];
				else if(len a[k] != n)
					return nil;
			}
			k++;
		}
		for(i = 0; i < n; i++) {
			t := "";
			k = 0;
			pos := "";
			if(p == "background") {
				# all of it said: declare has the least that says the same
				bx := "";
				for(l = q.long; l != nil; l = tl l) {
					j := k++;
					case hd l {
					"background-color" =>
						if(i == n-1)
							t = sp(t) + vals[j];
					"background-position-x" =>
						bx = a[j][i];
					"background-position-y" =>
						pos = bothedges(bx, a[j][i]);
					"background-size" =>
						t = sp(t) + pos + " / " + a[j][i];
					"background-clip" =>
						;
					"background-origin" =>
						t = sp(t) + a[j][i];
						for((ck, cl) := (0, q.long); cl != nil; cl = tl cl) {
							if(hd cl == "background-clip")
								t += " " + a[ck][i];
							ck++;
						}
					* =>
						t = sp(t) + a[j][i];
					}
				}
				if(i > 0)
					s += ", ";
				s += t;
				continue;
			}
			for(l = q.long; l != nil; l = tl l) {
				j := k++;
				if(hd l == "background-color") {
					if(i == n-1 && vals[j] != "transparent")
						t = vals[j] + " " + t;
					continue;
				}
				if(p == "animation" && prefix(hd l, "animation-range")) {
					if(vals[j] != "normal")
						return nil;
					continue;
				}
				if(prefix(hd l, "mask-border-") || p == "animation" && hd l == "animation-timeline" && vals[j] == "auto")
					continue;
				x := a[j][i];
				case hd l {
				"background-position-x" =>
					pos = x;
				"background-position-y" =>
					pos += " " + x;
				"mask-position" =>
					pos = x;
				"background-size" or "mask-size" =>
					if(pos != "0% 0%" || x != "auto")
						t = sp(t) + pos;
					if(x != "auto")
						t += " / " + x;
				"animation-timeline" =>
					if(x != "auto")
						return nil;
				"mask-origin" =>	# (said before a clip that is not it)
					cb := "";
					for((ck, cl) := (0, q.long); cl != nil; cl = tl cl) {
						if(hd cl == "mask-clip")
							cb = a[ck][i];
						ck++;
					}
					if(x != "border-box" || cb != "border-box" && cb != "no-clip")
						t = sp(t) + x;
				* =>
					if(x != init1(hd l) || q.how == "range")
						t = sp(t) + x;
					else if(p == "animation" && animclash(hd l, animname(vals, q, i)))
						t = sp(t) + x;	# (said, or the name would be taken for it)
					else if(hd l == "animation-duration") {
						# (said where the delay is, or that would be read as it)
						dj := 0;
						for(dl := q.long; dl != nil && hd dl != "animation-delay"; dl = tl dl)
							dj++;
						if(dl != nil && a[dj][i] != "0s")
							t = sp(t) + x;
					}
				}
			}
			t = trim(t);
			if(t == "") {
				t = a[0][i];
				if(p == "background" || p == "mask" || p == "animation")
					t = "none";
			}
			if(i > 0)
				s += ", ";
			s += t;
		}
	* =>
		i = 0;
		for(l := q.long; l != nil; l = tl l) {
			if(vals[i] != init1(hd l)) {
				if(q.name == "container" && i == 1)
					s += " /";
				s = sp(s) + vals[i];
			} else if(q.name == "container" && i == 0)
				s = vals[0];
			i++;
		}
		if(s == "")
			s = vals[0];
	}
	# what it says must be what they are
	(ok, t, l) := declare(p, s);
	if(!ok)
		return nil;
	for(i = 0; l != nil; l = tl l) {
		(n, v) := hd l;
		if(v != vals[i] && (n != "font-stretch" || v != stretchword(vals[i])) && (p != "background" || unedged(n, v) != unedged(n, vals[i])))
			return nil;
		i++;
	}
	return t;
}

# layers' places v along n's axis, those from its own edge with no edge said
unedged(n, v: string): string
{
	e: string;
	case n {
	"background-position-x" =>	e = "left ";
	"background-position-y" =>	e = "top ";
	* =>	return v;
	}
	s := "";
	for(l := commas(v); len l > 0; l = l[1:]) {
		x := l[0];
		if(prefix(x, e) && !keyedge(x[len e:]))
			x = x[len e:];
		s += x + ",";
	}
	return s;
}

value1(q: ref Prop, vals: array of string): list of (string, string)
{
	f: list of (string, string);
	i := 0;
	for(l := q.long; l != nil; l = tl l)
		f = (hd l, vals[i++]) :: f;
	return f;
}

# ---- text ----

hexs(c: int): string
{
	return sys->sprint("\\%x ", c);
}

# an identifier, as CSSOM 1 (2.1) serializes one
identtext(s: string): string
{
	r := "";
	for(i := 0; i < len s; i++) {
		c := s[i];
		if(c == 0)
			r[len r] = 16rFFFD;
		else if(c < 16r20 || c == 16r7F || c >= '0' && c <= '9' && (i == 0 || i == 1 && s[0] == '-'))
			r += hexs(c);
		else if(c == '-' && len s == 1)
			r += "\\-";
		else if(namechar(c))
			r[len r] = c;
		else {
			r[len r] = '\\';
			r[len r] = c;
		}
	}
	return r;
}

quoted(s: string): string
{
	r := "\"";
	for(i := 0; i < len s; i++) {
		c := s[i];
		if(c == 0)
			r[len r] = 16rFFFD;
		else if(c < 16r20 || c == 16r7F)
			r += hexs(c);
		else {
			if(c == '"' || c == '\\')
				r[len r] = '\\';
			r[len r] = c;
		}
	}
	return r + "\"";
}

num(r: real): string
{
	if(r == 0.0)
		return "0";
	if(r == math->floor(r) && r < 1e15 && r > -1e15)	# (an integer keeps its digits)
		return string big r;
	return sys->sprint("%.6g", r);
}

# ---- numbers, dimensions and math functions (Values 4, 10) ----

# what a calculation comes to: powers of length, angle, time,
# resolution, flex and percent
NUM, LEN, ANG, TIME, RES, FLEX, PCT: con (1 << iota);

Xnum, Xsum, Xprod, Xinv, Xfn, Xword: con iota;

X: adt {
	op:	int;
	n:	real;
	u:	string;		# a unit in lower case; "%"; "" none
	k:	array of ref X;
	s:	string;		# Xfn: its name; Xword: its text
	t:	array of int;	# its type: powers of LEN .. PCT; nil: any
};

units := array[] of {
	("cm", LEN, 96.0/2.54, "px"), ("mm", LEN, 96.0/25.4, "px"), ("q", LEN, 96.0/101.6, "px"),
	("in", LEN, 96.0, "px"), ("pt", LEN, 96.0/72.0, "px"), ("pc", LEN, 16.0, "px"), ("px", LEN, 1.0, "px"),
	("deg", ANG, 1.0, "deg"), ("grad", ANG, 0.9, "deg"), ("rad", ANG, 57.29577951308232, "deg"), ("turn", ANG, 360.0, "deg"),
	("s", TIME, 1.0, "s"), ("ms", TIME, 0.001, "s"),
	("dppx", RES, 1.0, "dppx"), ("x", RES, 1.0, "dppx"), ("dpi", RES, 1.0/96.0, "dppx"), ("dpcm", RES, 2.54/96.0, "dppx"),
	("fr", FLEX, 1.0, "fr"),
};

relunits := array[] of {
	"em", "ex", "ch", "ic", "cap", "lh", "rem", "rex", "rch", "ric", "rcap", "rlh",
	"vw", "vh", "vi", "vb", "vmin", "vmax", "svw", "svh", "svi", "svb", "svmin", "svmax",
	"lvw", "lvh", "lvi", "lvb", "lvmin", "lvmax", "dvw", "dvh", "dvi", "dvb", "dvmin", "dvmax",
	"cqw", "cqh", "cqi", "cqb", "cqmin", "cqmax",
};

unit(u: string): (int, real, string)
{
	u = lower(u);
	for(i := 0; i < len units; i++)
		if(units[i].t0 == u)
			return (units[i].t1, units[i].t2, units[i].t3);
	for(i = 0; i < len relunits; i++)
		if(relunits[i] == u)
			return (LEN, 1.0, u);
	return (0, 0.0, nil);
}

power(b: int): array of int
{
	t := array[7] of {* => 0};
	for(i := 1; i < 7; i++)
		if(b == 1 << i)
			t[i] = 1;
	return t;
}

leaf(n: real, u: string): ref X
{
	b := NUM;
	if(u == "%") {
		if(pctof != 0) {
			# (a percentage of what the property's are of: in its arithmetic
			# the same as that)
			t := power(pctof);
			t[0] = 1;
			return ref X(Xnum, n, u, nil, nil, t);
		}
		b = PCT;
	} else if(u != "")
		(b, nil, nil) = unit(u);
	return ref X(Xnum, n, u, nil, nil, power(b));
}

pctof: int;	# LEN, ANG or TIME: what the percentages of the calculation being read are of; 0: themselves
chans: list of string;	# the channel names a calculation in a relative colour may use
sizeword: int;	# in calc-size()'s second argument: size

# whether two types can be added, and the type of the sum
sumtype(a, b: array of int): array of int
{
	if(a == nil)
		return b;
	if(b == nil)
		return a;
	same := 1;
	for(i := 1; i < 7; i++)
		if(a[i] != b[i])
			same = 0;
	if(same) {
		t := array[7] of int;
		t[0:] = a;
		t[0] |= b[0];
		return t;
	}
	# a percentage is of whatever it is added to
	a = array[7] of {* => 0};
	return nil;
}

addable(a, b: array of int): (int, array of int)
{
	if(a == nil || b == nil)
		return (1, sumtype(a, b));
	(x, y) := (array[7] of int, array[7] of int);
	x[0:] = a;
	y[0:] = b;
	for(i := 1; i < 6; i++) {
		# (percentages taken for the other's dimension)
		if(x[i] != y[i]) {
			if(x[6] != 0 && x[i] + x[6] == y[i]) {
				x[i] += x[6];
				x[6] = 0;
				x[0] = 1;
			} else if(y[6] != 0 && y[i] + y[6] == x[i]) {
				y[i] += y[6];
				y[6] = 0;
				y[0] = 1;
			}
		}
	}
	for(i = 1; i < 7; i++)
		if(x[i] != y[i])
			return (0, nil);
	x[0] |= y[0];	# (0: whether a percentage was)
	return (1, x);
}

Bad: con "declared: bad calculation";

# a calculation's arguments, up to e
sum(v: array of ref Tok, i: int): (ref X, int)
{
	(x, j) := product(v, i);
	k := x :: nil;
	for(;;) {
		# + and - have a blank either side
		if(j + 2 >= len v || v[j].kind != Kws)
			break;
		o := j+1;
		if(v[o].kind != Kdelim || v[o].s != "+" && v[o].s != "-" || v[o+1].kind != Kws)
			break;
		y: ref X;
		(y, j) = product(v, o+2);
		if(v[o].s == "-")
			y = times(leaf(-1.0, ""), y);
		k = y :: k;
	}
	if(len k == 1)
		return (x, j);
	a := array[len k] of ref X;
	for(n := len a - 1; n >= 0; n--) {
		a[n] = hd k;
		k = tl k;
	}
	return (addup(a), j);
}

skipws(v: array of ref Tok, i: int): int
{
	while(i < len v && v[i].kind == Kws)
		i++;
	return i;
}

product(v: array of ref Tok, i: int): (ref X, int)
{
	(x, j) := operand(v, skipws(v, i));
	for(;;) {
		o := skipws(v, j);
		if(o >= len v || v[o].kind != Kdelim || v[o].s != "*" && v[o].s != "/")
			return (x, j);
		y: ref X;
		(y, j) = operand(v, skipws(v, o+1));
		if(v[o].s == "/")
			y = invert(y);
		x = times(x, y);
	}
}

invert(x: ref X): ref X
{
	if(x.op == Xnum && x.u == "")
		return leaf(1.0 / x.n, "");
	if(x.op == Xinv)
		return x.k[0];
	t: array of int;
	if(x.t != nil) {
		t = array[7] of int;
		for(i := 0; i < 7; i++)
			t[i] = -x.t[i];
		t[0] = x.t[0];
	}
	return ref X(Xinv, 0.0, nil, array[] of {x}, nil, t);
}

operand(v: array of ref Tok, i: int): (ref X, int)
{
	if(i >= len v)
		raise Bad;
	t := v[i];
	case t.kind {
	Knumber =>
		return (leaf(t.n, ""), i+1);
	Kpercent =>
		return (leaf(t.n, "%"), i+1);
	Kdimension =>
		(b, f, u) := unit(t.s);
		if(b == 0)
			raise Bad;
		return (leaf(t.n * f, u), i+1);
	Kblock =>
		if(t.s != "(")
			raise Bad;
		(x, j) := sum(t.kids, 0);
		if(skipws(t.kids, j) != len t.kids)
			raise Bad;
		return (x, i+1);
	Kfunction =>
		return (mathfn(t), i+1);
	Kident =>
		case s := lower(t.s) {
		"pi" =>	return (leaf(Math->Pi, ""), i+1);
		"e" =>	return (leaf(2.718281828459045, ""), i+1);
		"infinity" =>	return (leaf(Math->Infinity, ""), i+1);
		"-infinity" =>	return (leaf(-Math->Infinity, ""), i+1);
		"nan" =>	return (leaf(Math->NaN, ""), i+1);
		* =>
			if(has(chans, s))
				return (ref X(Xword, 0.0, nil, nil, s, power(NUM)), i+1);
			if(sizeword && s == "size")
				return (ref X(Xword, 0.0, nil, nil, s, power(LEN)), i+1);
		}
	}
	raise Bad;
}

ismath(t: ref Tok): int
{
	if(t.kind != Kfunction)
		return 0;
	case lower(t.s) {
	"calc" or "-webkit-calc" or "min" or "max" or "clamp" or "round" or "mod" or "rem" or
	"sin" or "cos" or "tan" or "asin" or "acos" or "atan" or "atan2" or "pow" or "sqrt" or
	"hypot" or "log" or "exp" or "abs" or "sign" or "progress" or "random" or
	"sibling-index" or "sibling-count" =>
		return 1;
	}
	return 0;
}

# random()'s key as css->rekey writes it: a name, element-scoped, the
# property's identifier
randkey(w: array of ref Tok): int
{
	i := 0;
	if(i < len w && w[i].kind == Kident && prefix(w[i].s, "--"))
		i++;
	if(i < len w && w[i].kind == Kident && lower(w[i].s) == "element-scoped")
		i++;
	if(i < len w && w[i].kind == Kident && prefix(w[i].s, "ua-"))
		i++;
	return i == len w;
}

args(v: array of ref Tok): list of array of ref Tok
{
	l: list of array of ref Tok;
	b := 0;
	for(i := 0; i <= len v; i++)
		if(i == len v || v[i].kind == Kcomma) {
			l = v[b:i] :: l;
			b = i+1;
		}
	r: list of array of ref Tok;
	for(; l != nil; l = tl l)
		r = hd l :: r;
	return r;
}

arg(v: array of ref Tok): ref X
{
	(x, j) := sum(v, 0);
	if(skipws(v, j) != len v)
		raise Bad;
	return x;
}

known(a: array of ref X): int
{
	for(i := 0; i < len a; i++)
		if(a[i].op != Xnum || a[i].u != a[0].u || a[i].u == "%")
			return 0;
	return 1;
}

# whether each is of percentages alone (abs(5%), hypot(3%, 4%): progress-computed)
pctonly(a: array of ref X): int
{
	for(i := 0; i < len a; i++)
		if(a[i].op == Xnum) {
			if(a[i].u != "%")
				return 0;
		} else if(len a[i].k == 0 || !pctonly(a[i].k))
			return 0;
	return 1;
}

allpct(a: array of ref X): int
{
	for(i := 0; i < len a; i++)
		if(a[i].op != Xnum || a[i].u != "%")
			return 0;
	return 1;
}

infinite(n: real): int
{
	return n == Math->Infinity || n == -Math->Infinity;
}

# below 0, or the 0 that is
below(n: real): int
{
	return n < 0.0 || n == 0.0 && 1.0 / n < 0.0;
}

# (Values 4 §10.3)
rounded(v, b: real, how: string): real
{
	if(b == 0.0 || v != v || b != b || infinite(v) && infinite(b))
		return Math->NaN;
	if(infinite(v))
		return v;
	r := 0.0;
	if(infinite(b)) {
		if(how == "up" && v > 0.0)
			return Math->Infinity;
		if(how == "down" && v < 0.0)
			return -Math->Infinity;
	} else {
		b = math->fabs(b);
		q := v / b;
		case how {
		"up" =>	q = math->ceil(q);
		"down" =>	q = math->floor(q);
		"to-zero" =>
			if(q < 0.0)
				q = math->ceil(q);
			else
				q = math->floor(q);
		* =>
			if(q - math->floor(q) < 0.5)
				q = math->floor(q);
			else
				q = math->ceil(q);
		}
		r = q * b;
	}
	if(r == 0.0 && below(v))
		return -0.0;
	return r;
}

# the lesser of two numbers, or the greater: neither number if either is
# none, and -0 less than 0
lesser(a, b: real, more: int): real
{
	if(a != a || b != b)
		return Math->NaN;
	if(a == b) {
		if(below(a) == !more)
			return a;
		return b;
	}
	if((a < b) == !more)
		return a;
	return b;
}

mathfn(t: ref Tok): ref X
{
	f := lower(t.s);
	case f {
	"calc" or "-webkit-calc" =>
		return arg(t.kids);
	"anchor" or "anchor-size" =>
		s: string;
		if(f == "anchor")
			s = anchor(t);
		else
			s = anchorsize(t);
		if(s == nil)
			raise Bad;
		return ref X(Xword, 0.0, nil, nil, s, power(LEN));
	"sibling-index" or "sibling-count" =>
		if(len nows(t.kids) != 0)
			raise Bad;
		return ref X(Xword, 0.0, nil, nil, f + "()", power(NUM));
	"var" or "env" or "attr" =>
		return ref X(Xword, 0.0, nil, nil, css->tostring(array[] of {t}), nil);
	}
	if(!ismath(t))
		raise Bad;
	l := args(t.kids);
	how := "nearest";
	pre: string;
	if(f == "round" && l != nil) {
		w := nows(hd l);
		if(len w == 1 && w[0].kind == Kident)
			case lower(w[0].s) {
			"nearest" or "up" or "down" or "to-zero" =>
				how = lower(w[0].s);
				l = tl l;
			}
		if(how != "nearest")
			pre = how;
	}
	if(f == "progress" && l != nil && len (w := nows(hd l)) > 1 && w[0].kind == Kident && lower(w[0].s) == "no-clamp") {
		pre = "no-clamp";
		l = w[1:] :: tl l;
	}
	fx: ref X;	# random()'s fixed number
	if(f == "random" && l != nil) {
		w := nows(hd l);
		if(len w > 1 && w[0].kind == Kident && lower(w[0].s) == "fixed") {
			fx = arg(w[1:]);
			if(!isa(fx.t, NUM) || w[1].kind == Knumber && (w[1].n < 0.0 || w[1].n >= 1.0) || w[1].kind != Knumber && w[1].kind != Kfunction || len w > 2)
				raise Bad;
			pre = "fixed " + css->tostring(w[1:]);
			if(w[1].kind == Kfunction && fx.op == Xnum)
				pre = "fixed calc(" + css->tostring(array[] of {ref Tok(Knumber, nil, fx.n, 0, nil, nil)}) + ")";
			l = tl l;
		} else if(len w > 0 && w[0].kind == Kident && randkey(w)) {
			for(i := 0; i < len w; i++) {
				if(i > 0)
					pre += " ";
				pre += css->tostring(w[i:i+1]);
			}
			l = tl l;
		}
	}
	a := array[len l] of ref X;
	for(i := 0; l != nil; l = tl l) {
		w := nows(hd l);
		if(f == "clamp" && (i == 0 || i == 2) && len w == 1 && w[0].kind == Kident && lower(w[0].s) == "none")
			a[i++] = ref X(Xword, 0.0, nil, nil, "none", nil);
		else
			a[i++] = arg(hd l);
	}
	if(f == "random" && fx != nil && fx.op == Xnum && len a >= 2 && known(a) && (a[0].u == "" || a[0].u == "px" || a[0].u == "deg" || a[0].u == "s") && !(fx.n != fx.n)) {
		step := 0.0;
		if(len a > 2)
			step = a[2].n;
		b := lesser(lesser(fx.n, 0.0, 1), 0.999999, 0);
		(l0, h0) := (a[0].n, a[1].n);
		if(h0 <= l0)
			return leaf(l0, a[0].u);
		if(step <= 0.0)
			return leaf(l0 + b * (h0 - l0), a[0].u);
		return leaf(l0 + math->floor(b * (math->floor((h0 - l0) / step + 1e-6) + 1.0)) * step, a[0].u);
	}
	(lo, hi) := (1, 1);
	case f {
	"min" or "max" or "hypot" =>	hi = 1000;
	"clamp" or "progress" =>	(lo, hi) = (3, 3);
	"round" or "log" =>	(lo, hi) = (1, 2);
	"mod" or "rem" or "atan2" or "pow" =>	(lo, hi) = (2, 2);
	"random" =>	(lo, hi) = (2, 3);
	}
	if(len a < lo || len a > hi)
		raise Bad;
	# the arguments are of one type
	ty := a[0].t;
	for(i = 1; i < len a; i++) {
		(ok, ty1) := addable(ty, a[i].t);
		if(!ok)
			raise Bad;
		ty = ty1;
	}
	if(f == "progress" && pctof == 0 && !pctonly(a))	# (its result has no percentage to be of anything: progress-invalid)
		for(i = 0; i < len a; i++)
			if(a[i].op == Xnum && a[i].u == "%")
				raise Bad;
	case f {
	"sin" or "cos" or "tan" =>
		if(!isa(ty, NUM) && !isa(ty, ANG))
			raise Bad;
		ty = power(NUM);
	"asin" or "acos" or "atan" =>
		if(!isa(ty, NUM))
			raise Bad;
		ty = power(ANG);
	"atan2" =>
		ty = power(ANG);
	"pow" or "sqrt" or "log" or "exp" =>
		if(!isa(ty, NUM))
			raise Bad;
	"sign" or "progress" =>
		ty = power(NUM);
	"round" =>
		if(len a == 1 && !isa(ty, NUM))
			raise Bad;
	}
	if(f == "clamp") {
		lown := a[0].op == Xword && a[0].s == "none";
		hin := a[2].op == Xword && a[2].s == "none";
		if(lown && hin)
			return a[1];
		if(lown) {
			f = "min";
			a = array[] of {a[1], a[2]};
		} else if(hin) {
			f = "max";
			a = array[] of {a[0], a[1]};
		}
	}
	if(f == "min" || f == "max") {
		if(len a == 1)
			return a[0];
		# those of one unit are one
		n := 0;
		b := array[len a] of ref X;
		for(i = 0; i < len a; i++) {
			for(j := 0; j < n; j++)
				if(b[j].op == Xnum && a[i].op == Xnum && b[j].u == a[i].u && a[i].u != "%") {
					b[j] = leaf(lesser(b[j].n, a[i].n, f == "max"), a[i].u);
					break;
				}
			if(j == n)
				b[n++] = a[i];
		}
		if(n == 1)
			return b[0];
		a = b[0:n];
	} else if(f != "random" && (known(a) || f == "progress" && pctof == 0 && allpct(a))) {
		u := a[0].u;
		n := a[0].n;
		m := 0.0;
		if(len a > 1)
			m = a[1].n;
		rad := n;
		if(u == "deg")
			rad = n * Math->Pi / 180.0;
		sure := u == "" || u == "px" || u == "deg" || u == "s" || u == "dppx" || u == "fr";
		case f {
		"clamp" =>
			return leaf(lesser(n, lesser(m, a[2].n, 0), 1), u);
		"round" =>
			if(len a == 1)
				m = 1.0;
			if(sure)
				return leaf(rounded(n, m, how), u);
		"mod" =>
			if(sure && infinite(m)) {
				if(n != n || infinite(n) || below(n) != below(m))
					n = Math->NaN;
				return leaf(n, u);
			}
			if(sure)
				return leaf(n - m * math->floor(n/m), u);
		"rem" =>
			if(sure)
				return leaf(math->fmod(n, m), u);
		"sin" =>	return leaf(math->sin(rad), "");
		"cos" =>	return leaf(math->cos(rad), "");
		"tan" =>	return leaf(math->tan(rad), "");
		"asin" =>	return leaf(math->asin(n) * 180.0 / Math->Pi, "deg");
		"acos" =>	return leaf(math->acos(n) * 180.0 / Math->Pi, "deg");
		"atan" =>	return leaf(math->atan(n) * 180.0 / Math->Pi, "deg");
		"atan2" =>
			if(sure)
				return leaf(math->atan2(n, m) * 180.0 / Math->Pi, "deg");
		"pow" =>	return leaf(math->pow(n, m), "");
		"sqrt" =>	return leaf(math->sqrt(n), "");
		"exp" =>	return leaf(math->exp(n), "");
		"log" =>
			if(len a == 1)
				return leaf(math->log(n), "");
			if(m == 1.0)
				return leaf(Math->NaN, "");
			if(n == 1.0)
				return leaf(0.0, "");	# (never -0)
			return leaf(math->log(n) / math->log(m), "");
		"hypot" =>
			if(sure) {
				h := 0.0;
				for(i = 0; i < len a; i++)
					h += a[i].n * a[i].n;
				return leaf(math->sqrt(h), u);
			}
		"abs" =>
			if(sure)
				return leaf(math->fabs(n), u);
		"sign" =>
			if(sure) {
				if(n > 0.0)
					n = 1.0;
				else if(n < 0.0)
					n = -1.0;
				return leaf(n, "");
			}
		"progress" =>
			if(sure || u == "%" && pctof == 0) {
				n = (n - m) / (a[2].n - m);
				if(pre == nil)
					n = lesser(lesser(n, 0.0, 1), 1.0, 0);
				return leaf(n, "");
			}
		}
	}
	return ref X(Xfn, 0.0, pre, a, f, ty);
}

addup(a: array of ref X): ref X
{
	# sums within it are its own, and what is of one unit one
	l: list of ref X;
	for(i := 0; i < len a; i++)
		if(a[i].op == Xsum)
			for(j := 0; j < len a[i].k; j++)
				l = a[i].k[j] :: l;
		else
			l = a[i] :: l;
	b := array[len l] of ref X;
	n := 0;
	m := array[len l] of ref X;
	for(i = len m - 1; i >= 0; i--) {
		m[i] = hd l;
		l = tl l;
	}
	ty := m[0].t;
	for(i = 0; i < len m; i++) {
		(ok, t) := addable(ty, m[i].t);
		if(!ok)
			raise Bad;
		ty = t;
		for(j := 0; j < n; j++)
			if(m[i].op == Xnum && b[j].op == Xnum && b[j].u == m[i].u) {
				b[j] = leaf(b[j].n + m[i].n, m[i].u);
				break;
			}
		if(j == n)
			b[n++] = m[i];
	}
	if(n == 1)
		return b[0];
	# a number, a percentage, dimensions by their units, then the rest
	for(i = 1; i < n; i++)
		for(o := i; o > 0 && rank(b[o]) < rank(b[o-1]); o--)
			(b[o], b[o-1]) = (b[o-1], b[o]);
	return ref X(Xsum, 0.0, nil, b[0:n], nil, ty);
}

rank(x: ref X): string
{
	if(x.op != Xnum)
		return "~";
	if(x.u == "")
		return " ";
	if(x.u == "%")
		return "!";
	return x.u;
}

times(a, b: ref X): ref X
{
	if(a.op == Xnum && b.op == Xnum) {
		if(a.u == "")
			return leaf(a.n * b.n, b.u);
		if(b.u == "")
			return leaf(a.n * b.n, a.u);
	}
	if(b.op == Xnum && b.u == "")
		(a, b) = (b, a);
	if(a.op == Xnum && a.u == "" && b.op == Xsum) {
		for(i := 0; i < len b.k; i++)
			if(b.k[i].op != Xnum)
				break;
		if(i == len b.k) {
			k := array[len b.k] of ref X;
			for(i = 0; i < len k; i++)
				k[i] = leaf(a.n * b.k[i].n, b.k[i].u);
			return addup(k);
		}
	}
	l: list of ref X;
	for(m := a :: b :: nil; m != nil; m = tl m)
		if((hd m).op == Xprod)
			for(i := 0; i < len (hd m).k; i++)
				l = (hd m).k[i] :: l;
		else
			l = hd m :: l;
	k := array[len l] of ref X;
	n := 0;
	c := 1.0;
	nums := 0;
	ty := array[7] of {* => 0};
	r := array[len l] of ref X;
	for(i = len r - 1; i >= 0; i--) {
		r[i] = hd l;
		l = tl l;
	}
	for(i = 0; i < len r; i++) {
		x := r[i];
		if(x.t == nil)
			ty = nil;
		if(ty != nil) {
			for(j := 1; j < 7; j++)
				ty[j] += x.t[j];
			ty[0] |= x.t[0];
		}
		if(x.op == Xnum && x.u == "") {
			c *= x.n;
			nums = 1;
		} else
			k[n++] = x;
	}
	if(nums && c != 1.0) {
		# (a number goes into a dimension there is)
		for(i = 0; i < n; i++)
			if(k[i].op == Xnum) {
				k[i] = leaf(c * k[i].n, k[i].u);
				break;
			}
		if(i == n) {
			q := array[n+1] of ref X;
			q[0] = leaf(c, "");
			q[1:] = k[0:n];
			k = q;
			n++;
		}
	}
	# dimensions before the rest
	for(i = 1; i < n; i++)
		for(j := i; j > 0 && k[j].op == Xnum && k[j-1].op != Xnum; j--)
			(k[j], k[j-1]) = (k[j-1], k[j]);
	if(n == 1)
		return k[0];
	return ref X(Xprod, 0.0, nil, k[0:n], nil, ty);
}

nonfinite(n: real, u: string): string
{
	s := "infinity";
	if(n != n)
		s = "NaN";
	else if(n < 0.0)
		s = "-infinity";
	if(u != "")
		s += " * 1" + u;
	return s;
}

xtext(x: ref X, top: int): string
{
	s := "";
	case x.op {
	Xnum =>
		if(x.n != x.n || x.n == Math->Infinity || x.n == -Math->Infinity) {
			s = nonfinite(x.n, x.u);
			if(!top && x.u != "")
				s = "(" + s + ")";
			return s;
		}
		return num(x.n) + x.u;
	Xword =>
		return x.s;
	Xfn =>
		s = x.s + "(";
		if(x.u == "no-clamp")
			s += x.u + " ";
		else if(x.u != nil)
			s += x.u + ", ";
		for(i := 0; i < len x.k; i++) {
			if(i > 0)
				s += ", ";
			if(x.s == "sign" && x.k[i].op == Xnum && x.k[i].n == 0.0 && math->copysign(1.0, x.k[i].n) < 0.0)
				s += "-";	# (which it tells from 0)
			s += xtext(x.k[i], 1);
		}
		return s + ")";
	Xinv =>
		s = "1 / " + xtext(x.k[0], 0);
	Xprod =>
		for(i := 0; i < len x.k; i++)
			if(x.k[i].op == Xinv && i > 0)
				s += " / " + xtext(x.k[i].k[0], 0);
			else if(i > 0)
				s += " * " + xtext(x.k[i], 0);
			else
				s = xtext(x.k[i], 0);
	Xsum =>
		for(i := 0; i < len x.k; i++) {
			y := x.k[i];
			if(i == 0)
				s = xtext(y, 0);
			else if(y.op == Xnum && y.n < 0.0)
				s += " - " + xtext(leaf(-y.n, y.u), 0);
			else if(y.op == Xprod && y.k[0].op == Xnum && y.k[0].n < 0.0) {
				k := array[len y.k] of ref X;
				k[0:] = y.k;
				k[0] = leaf(-k[0].n, k[0].u);
				if(k[0].n == 1.0 && k[0].u == "" && len k == 2)
					s += " - " + xtext(k[1], 0);
				else
					s += " - " + xtext(ref X(Xprod, 0.0, nil, k, nil, y.t), 0);
			} else
				s += " + " + xtext(y, 0);
		}
	}
	if(top)
		return s;
	return "(" + s + ")";
}

isa(t: array of int, b: int): int
{
	if(t == nil)
		return 1;
	for(i := 1; i < 7; i++) {
		w := 0;
		if(b == 1 << i)
			w = 1;
		if(t[i] != w)
			return 0;
	}
	return 1;
}

# a math function's value, if it is of one of the kinds given
calc(t: ref Tok, kinds: int): ref X
{
	x: ref X;
	was := pctof;
	pctof = 0;
	if(kinds & PCT)
		pctof = kinds & (LEN|ANG|TIME);
	else if(haspct(t.kids))
		return nil;	# (nothing for it to be of, even inside sign(): percentage-without-context)
	{
		x = mathfn(t);
	} exception {
	Bad =>
		x = nil;
	}
	pctof = was;
	if(x == nil)
		return nil;
	if(x.t == nil)
		return x;
	mixed := x.t[0];
	for(b := NUM; b <= PCT; b <<= 1)
		if((kinds & b) && isa(x.t, b) && (!mixed || (kinds & PCT)))
			return x;
	return nil;
}

haspct(v: array of ref Tok): int
{
	for(i := 0; i < len v; i++)
		if(v[i].kind == Kpercent || v[i].kids != nil && !(v[i].kind == Kfunction && isanchor(v[i].s)) && haspct(v[i].kids))
			return 1;
	return 0;
}

isanchor(s: string): int
{
	case lower(s) {
	"anchor" or "anchor-size" or "var" or "env" or "attr" =>
		return 1;
	}
	return 0;
}

calctext(x: ref X): string
{
	if(x.op == Xfn)
		return xtext(x, 1);
	if(x.op == Xword && (prefix(x.s, "anchor") || prefix(x.s, "sibling")))
		return x.s;
	return "calc(" + xtext(x, 1) + ")";
}

# t as a number or dimension of one of the kinds: its text, nil if it is
# none; zero: 0 is a length or an angle too
Z0: con 1 << 8;	# 0 is 0px (or 0deg)
WHOLE: con 1 << 9;	# integers alone

numeric(t: ref Tok, kinds: int, g: ref G): string
{
	case t.kind {
	Knumber =>
		if(kinds & NUM) {
			if((kinds & WHOLE) && !(t.flag & 1) || !inrange(t.n, g))
				return nil;
			if((kinds & WHOLE) && t.n > 2147483647.0)
				return "2147483647";
			if((kinds & WHOLE) && t.n < -2147483648.0)
				return "-2147483648";
			return num(t.n);
		}
		if(t.n == 0.0 && (kinds & Z0)) {
			if(kinds & ANG)
				return "0deg";
			return "0px";
		}
	Kpercent =>
		if((kinds & PCT) && inrange(t.n, g))
			return num(t.n) + "%";
	Kdimension =>
		(b, nil, nil) := unit(t.s);
		if((kinds & b) && inrange(t.n, g))
			return num(t.n) + lower(t.s);
	Kfunction =>
		if(!ismath(t))
			return nil;
		if((x := calc(t, kinds)) != nil) {
			s := calctext(x);
			if(x.op == Xfn && x.s == "pow" && lower(t.s) == "calc")
				s = "calc(" + s + ")";	# (as it was given)
			return s;
		}
	}
	return nil;
}

inrange(n: real, g: ref G): int
{
	if(g == nil || !g.range)
		return 1;
	return n >= g.min && (g.range < 2 || n <= g.max);
}

# ---- colours ----

colour(t: ref Tok): string
{
	case t.kind {
	Kident =>
		s := lower(t.s);
		if(s == "currentcolor" || s == "transparent" || systemcolour(s))
			return s;
		(ok, nil) := style->color(array[] of {t});
		if(ok)
			return s;
	Khash =>
		(ok, c) := style->color(array[] of {t});
		if(ok)
			return rgbtext(c);
	Kfunction =>
		return colourfn(t);
	}
	return nil;
}

systemcolour(s: string): int
{
	case s {
	"canvas" or "canvastext" or "linktext" or "visitedtext" or "activetext" or "buttonface" or "buttontext" or "buttonborder" or
	"field" or "fieldtext" or "highlight" or "highlighttext" or "selecteditem" or "selecteditemtext" or "mark" or "marktext" or
	"graytext" or "accentcolor" or "accentcolortext" or
	"activeborder" or "activecaption" or "appworkspace" or "background" or "buttonhighlight" or "buttonshadow" or "captiontext" or
	"inactiveborder" or "inactivecaption" or "inactivecaptiontext" or "infobackground" or "infotext" or "menu" or "menutext" or
	"scrollbar" or "threeddarkshadow" or "threedface" or "threedhighlight" or "threedlightshadow" or "threedshadow" or
	"window" or "windowframe" or "windowtext" or
	"-webkit-link" or "-webkit-activelink" or "-webkit-focus-ring-color" or "-webkit-text" =>
		return 1;
	}
	return 0;
}

rgbtext(c: int): string
{
	(r, g, b, a) := (c >> 24 & 255, c >> 16 & 255, c >> 8 & 255, c & 255);
	if(a == 255)
		return sys->sprint("rgb(%d, %d, %d)", r, g, b);
	return sys->sprint("rgba(%d, %d, %d, %s)", r, g, b, alphatext(a));
}

alphatext(a: int): string
{
	for(p := 1; p <= 3; p++) {
		t := sys->sprint("%.*f", p, real a / 255.0);
		if(int (real t * 255.0) == a)
			return num(real t);
	}
	return num(real a / 255.0);
}

Ch: adt {	# a colour's channel
	s:	string;
	n:	real;
	kind:	int;	# 0 none; NUM, PCT, ANG; 1<<10: a calculation or a name, unresolved
	calc:	int;	# written as a calculation, which a colour of the newer kinds keeps
};
OPEN: con 1 << 10;

channel(t: ref Tok, kinds: int): ref Ch
{
	if(t.kind == Kident) {
		s := lower(t.s);
		if(s == "none")
			return ref Ch("none", 0.0, 0, 0);
		if(has(chans, s))
			return ref Ch(s, 0.0, OPEN, 0);
		return nil;
	}
	s := numeric(t, kinds, nil);
	if(s == nil)
		return nil;
	x: ref X;
	case t.kind {
	Knumber =>	return ref Ch(s, t.n, NUM, 0);
	Kpercent =>	return ref Ch(s, t.n, PCT, 0);
	Kdimension =>
		(nil, f, nil) := unit(t.s);
		return ref Ch(s, t.n * f, ANG, 0);
	* =>
		x = calc(t, kinds);
	}
	if(x.op != Xnum || chans != nil)
		return ref Ch(s, 0.0, OPEN, 0);
	c := ref Ch(s, x.n, NUM, 1);
	if(x.n != x.n)
		c.n = 0.0;
	if(x.u == "%")
		c.kind = PCT;
	else if(x.u == "deg")
		c.kind = ANG;
	return c;
}

colourfn(t: ref Tok): string
{
	f := lower(t.s);
	k := nows(t.kids);
	if(len k == 0)
		return nil;
	case f {
	"rgba" =>	f = "rgb";
	"hsla" =>	f = "hsl";
	"rgb" or "hsl" or "hwb" or "lab" or "lch" or "oklab" or "oklch" or "color" or "alpha" =>
		;
	"color-mix" =>
		return colourmix(t, 0);
	"light-dark" =>
		l := args(k);
		if(len l != 2 || len hd l != 1 || len hd tl l != 1)
			return nil;
		(a, b) := (colour((hd l)[0]), colour((hd tl l)[0]));
		if(a == nil || b == nil)
			return nil;
		return "light-dark(" + a + ", " + b + ")";
	"contrast-color" =>
		if(len k != 1 || (a := colour(k[0])) == nil)
			return nil;
		return "contrast-color(" + a + ")";
	"device-cmyk" =>
		return nil;
	* =>
		return nil;
	}
	out := f + "(";
	# an origin
	rel := 0;
	was := chans;
	if(k[0].kind == Kident && lower(k[0].s) == "from") {
		if(len k < 2)
			return nil;
		chans = nil;
		o := colour(k[1]);
		chans = was;
		if(o == nil)
			return nil;
		out += "from " + o;
		k = k[2:];
		rel = 1;
	}
	if(f == "alpha") {
		if(!rel)
			return nil;
		if(len k != 2 || k[0].kind != Kdelim || k[0].s != "/")
			return nil;
		chans = "alpha" :: nil;
		a := channel(k[1], NUM|PCT);
		chans = was;
		if(a == nil)
			return nil;
		return out + " / " + a.s + ")";
	}
	space: string;
	if(f == "color") {
		if(len k == 0 || k[0].kind != Kident)
			return nil;
		space = lower(k[0].s);
		if(space == "xyz")
			space = "xyz-d65";
		case space {
		"srgb" or "srgb-linear" or "display-p3" or "display-p3-linear" or "a98-rgb" or "prophoto-rgb" or "rec2020" or "xyz-d50" or "xyz-d65" =>
			;
		* =>
			return nil;
		}
		k = k[1:];
	}
	if(rel) {
		case f {
		"rgb" =>	chans = list of {"r", "g", "b", "alpha"};
		"hsl" =>	chans = list of {"h", "s", "l", "alpha"};
		"hwb" =>	chans = list of {"h", "w", "b", "alpha"};
		"lab" or "oklab" =>	chans = list of {"l", "a", "b", "alpha"};
		"lch" or "oklch" =>	chans = list of {"l", "c", "h", "alpha"};
		* =>
			chans = list of {"r", "g", "b", "alpha"};
			if(prefix(space, "xyz"))
				chans = list of {"x", "y", "z", "alpha"};
		}
	} else
		chans = nil;
	r := colourchans(f, space, out, k, rel, t);
	chans = was;
	return r;
}

colourchans(f, space, out: string, k: array of ref Tok, rel: int, t: ref Tok): string
{
	legacy := 0;
	for(i := 0; i < len k; i++)
		if(k[i].kind == Kcomma)
			legacy = 1;
	c := array[4] of ref Ch;
	if(legacy) {
		if(rel || f != "rgb" && f != "hsl" || len k != 5 && len k != 7)
			return nil;
		for(i = 1; i < len k; i += 2)
			if(k[i].kind != Kcomma)
				return nil;
		x := array[(len k + 1) / 2] of ref Tok;
		for(i = 0; i < len x; i++)
			x[i] = k[2*i];
		k = x;
	} else {
		if(len k == 5) {
			if(k[3].kind != Kdelim || k[3].s != "/")
				return nil;
			k = array[] of {k[0], k[1], k[2], k[4]};
		} else if(len k != 3)
			return nil;
	}
	hue := -1;
	case f {
	"hsl" or "hwb" =>	hue = 0;
	"lch" or "oklch" =>	hue = 2;
	}
	none := 0;
	open := 0;
	for(i = 0; i < len k; i++) {
		kinds := NUM|PCT;
		if(i == hue)
			kinds = NUM|ANG;
		if((c[i] = channel(k[i], kinds)) == nil)
			return nil;
		if(c[i].kind == 0)
			none = 1;
		if(c[i].kind == OPEN)
			open = 1;
	}
	if(legacy) {
		if(none)
			return nil;
		if(!open) {
			if(f == "rgb" && (c[0].kind != c[1].kind || c[1].kind != c[2].kind))
				return nil;
			if(f == "hsl" && (c[1].kind != PCT || c[2].kind != PCT))
				return nil;
		}
	}
	al := c[3];
	if(al != nil && al.kind != 0 && al.kind != OPEN) {
		n := al.n;
		if(al.kind == PCT)
			n /= 100.0;
		if(!rel && (!al.calc || f == "rgb" || f == "hsl" || f == "hwb")) {
			n = math->fmax(0.0, math->fmin(1.0, n));
			al = ref Ch(num(n), n, NUM, 0);
		}
	}
	if(rel || open) {
		if(space != nil)
			out = sp1(out) + space;
		for(i = 0; i < 3; i++) {
			s := c[i].s;
			if(!rel && !c[i].calc && c[i].kind != 0 && c[i].kind != OPEN)
				case f {	# (as numbers, in range)
				"lch" or "oklch" =>
					if(i == 2)
						s = num(c[i].n);
				"rgb" =>
					n := c[i].n;
					if(c[i].kind == PCT)
						n *= 2.55;
					s = num(math->fmax(0.0, math->fmin(255.0, n)));
				"hsl" or "hwb" =>
					s = num(c[i].n);
					if(i == 1 && c[i].n < 0.0)
						s = "0";
				}
			out = sp1(out) + s;
		}
		if(al != nil)
			out += " / " + al.s;
		return out + ")";
	}
	if(!none && (f == "rgb" || f == "hsl" || f == "hwb")) {
		p := array[7] of ref Tok;
		for(i = 0; i < 3; i++) {
			kind := Knumber;
			if(c[i].kind == PCT || f != "rgb" && i > 0)
				kind = Kpercent;
			p[i] = ref Tok(kind, nil, c[i].n, 0, nil, nil);
			if(f == "rgb" && kind == Knumber)
				p[i].n = math->fmax(0.0, math->fmin(255.0, p[i].n));
		}
		p[3] = ref Tok(Kdelim, "/", 0.0, 0, nil, nil);
		p[4] = ref Tok(Knumber, nil, 1.0, 0, nil, nil);
		if(al != nil)
			p[4].n = al.n;
		(ok, col) := style->color(array[] of {ref Tok(Kfunction, f, 0.0, 0, p[0:5], nil)});
		if(!ok)
			return nil;
		return rgbtext(col);
	}
	# the rest keep their space: percentages are numbers there
	full := array[] of {1.0, 1.0, 1.0};
	case f {
	"lab" =>	full = array[] of {100.0, 125.0, 125.0};
	"lch" =>	full = array[] of {100.0, 150.0, 1.0};
	"oklab" =>	full = array[] of {1.0, 0.4, 0.4};
	"oklch" =>	full = array[] of {1.0, 0.4, 1.0};
	"rgb" =>
		(f, space) = ("color", "srgb");
		for(i = 0; i < 3; i++)
			if(c[i].kind == NUM)
				c[i] = ref Ch(nil, math->fmax(0.0, math->fmin(1.0, c[i].n / 255.0)), NUM, 0);
	}
	out = f + "(" + space;
	for(i = 0; i < 3; i++) {
		s := "none";
		if(c[i].kind != 0) {
			n := c[i].n;
			if(c[i].kind == PCT && f != "hsl" && f != "hwb")
				n *= full[i] / 100.0;
			if(i == 0 && (prefix(f, "ok") || f == "lab" || f == "lch"))
				n = math->fmax(0.0, math->fmin(full[0], n));
			if(i == 1 && (f == "lch" || f == "oklch") && n < 0.0)
				n = 0.0;
			if(i == hue)
				n -= 360.0 * math->floor(n / 360.0);
			s = num(n);
			if(i > 0 && (f == "hsl" || f == "hwb"))
				s += "%";
			if(c[i].calc && c[i].s != nil)
				s = c[i].s;
		}
		out = sp1(out) + s;
	}
	if(al != nil && (al.kind == 0 || al.calc || al.n != 1.0))
		out += " / " + al.s;
	return out + ")";
}

sp1(s: string): string
{
	if(s[len s - 1] == '(')
		return s;
	return s + " ";
}

# color-mix(), or palette-mix() (Fonts 4 (9.3)), which is written alike
colourmix(t: ref Tok, pal: int): string
{
	l := args(nows(t.kids));
	out := "color-mix(";
	if(pal)
		out = "palette-mix(";
	v := hd l;
	if(len v > 0 && v[0].kind == Kident && lower(v[0].s) == "in") {
		g := gsyntax(find(types, "interpolation"));
		r := whole(g, v);
		if(r == nil)
			return nil;
		s := r.s;
		if(s == "in xyz")
			s = "in xyz-d65";
		if(s != "in oklab")
			out += s + ", ";
		l = tl l;
	}
	if(l == nil)
		return nil;
	n := len l;
	cs := array[n] of string;
	ps := array[n] of {* => -1.0};
	pt := array[n] of string;
	tot := 0.0;
	unset := 0;
	open := 0;
	for(i := 0; i < n; i++) {
		w := hd l;
		l = tl l;
		c: ref Tok;
		if(len w == 1)
			c = w[0];
		else if(len w == 2) {
			g := newg(Gtype, "percentage");
			(g.range, g.max) = (2, 100.0);
			p := w[1];
			c = w[0];
			if((pt[i] = numeric(p, PCT, g)) == nil) {
				(p, c) = (c, p);
				if((pt[i] = numeric(p, PCT, g)) == nil)
					return nil;
			}
			if(p.kind == Kpercent)
				ps[i] = p.n;
			else
				open = 1;
		} else
			return nil;
		if(pal) {
			if(c.kind == Kfunction && lower(c.s) == "palette-mix")
				cs[i] = colourmix(c, 1);
			else if((cs[i] = kwin(c, list of {"normal", "light", "dark"})) == nil && dashed(c))
				cs[i] = identtext(c.s);
		} else
			cs[i] = colour(c);
		if(cs[i] == nil)
			return nil;
		if(pt[i] == nil)
			unset++;
		else
			tot += ps[i];
	}
	if(n > 2 && unset > 0) {	# (what each has said, once one has)
		rest := math->fmax(0.0, 100.0 - tot) / real unset;
		for(i = 0; i < n && unset < n && !open; i++)
			if(pt[i] == nil)
				pt[i] = num(rest) + "%";
	}
	# percentages that go without saying
	if(!open && n == 2) {
		if(unset == 1) {
			if(ps[0] < 0.0)
				(ps[0], pt[0]) = (100.0 - ps[1], num(100.0 - ps[1]) + "%");
			ps[1] = 100.0 - ps[0];
			pt[1] = num(ps[1]) + "%";
		}
		if(ps[0] == 50.0 && ps[1] == 50.0)
			pt[0] = pt[1] = nil;
	}
	for(i = 0; i < n; i++) {
		if(i > 0)
			out += ", ";
		out += cs[i];
		if(pt[i] != nil)
			out += " " + pt[i];
	}
	return out + ")";
}

# ---- types ----

dashed(t: ref Tok): int
{
	return t.kind == Kident && prefix(t.s, "--");
}

anchor(t: ref Tok): string
{
	l := args(nows(t.kids));
	if(l == nil || len l > 2)
		return nil;
	v := hd l;
	(n, s) := (string nil, string nil);
	for(i := 0; i < len v; i++)
		if(n == nil && dashed(v[i]))
			n = identtext(v[i].s);
		else if(s != nil)
			return nil;
		else if(v[i].kind == Kident)
			case lower(v[i].s) {
			"inside" or "outside" or "top" or "left" or "right" or "bottom" or "start" or "end" or "self-start" or "self-end" or "center" =>
				s = lower(v[i].s);
			* =>
				return nil;
			}
		else if((s = numeric(v[i], PCT, nil)) == nil)
			return nil;
	if(s == nil)
		return nil;
	s = sp(n) + s;
	if(len l == 2) {
		v = hd tl l;
		if(len v != 1 || (f := lpor(v[0], "anchor")) == nil)
			return nil;
		s += ", " + f;
	}
	return "anchor(" + s + ")";
}

lpor(t: ref Tok, f: string): string
{
	if(t.kind == Kfunction && lower(t.s) == f) {
		if(f == "anchor")
			return anchor(t);
		return anchorsize(t);
	}
	return numeric(t, LEN|PCT|Z0, nil);
}

anchorsize(t: ref Tok): string
{
	v := nows(t.kids);
	if(len v == 0)
		return "anchor-size()";
	l := args(v);
	if(len l > 2)
		return nil;
	v = hd l;
	(n, s, f) := (string nil, string nil, string nil);
	if(len l == 1 && len v == 1 && (f = lpor(v[0], "anchor-size")) != nil)
		return "anchor-size(" + f + ")";
	for(i := 0; i < len v; i++)
		if(n == nil && dashed(v[i]))
			n = identtext(v[i].s);
		else if(s != nil || v[i].kind != Kident)
			return nil;
		else
			case lower(v[i].s) {
			"width" or "height" or "block" or "inline" or "self-block" or "self-inline" =>
				s = lower(v[i].s);
			* =>
				return nil;
			}
	if(n == nil && s == nil)
		return nil;
	r := n;
	if(s != nil)
		r = sp(r) + s;
	if(len l == 2) {
		v = hd tl l;
		if(len v != 1 || (f = lpor(v[0], "anchor-size")) == nil)
			return nil;
		r += ", " + f;
	}
	return "anchor-size(" + r + ")";
}

customident(t: ref Tok): int
{
	return t.kind == Kident && !iswide(t.s) && lower(t.s) != "default";
}

kwin(t: ref Tok, l: list of string): string
{
	if(t.kind == Kident && has(l, lower(t.s)))
		return lower(t.s);
	return nil;
}

typ(g: ref G, v: array of ref Tok, i: int): list of ref M
{
	if((p := find(types, g.s)) != nil)
		return match(gsyntax(p), v, i);
	if(i >= len v)
		return nil;
	t := v[i];
	s: string;
	case g.s {
	"length" =>	s = numeric(t, LEN|Z0, g);
	"length-percentage" =>	s = numeric(t, LEN|PCT|Z0, g);
	"percentage" =>	s = numeric(t, PCT, g);
	"number" =>	s = numeric(t, NUM, g);
	"integer" =>	s = numeric(t, NUM|WHOLE, g);
	"integer!0" =>
		if(t.kind != Knumber || t.n != 0.0)
			s = numeric(t, NUM|WHOLE, g);
	"angle" =>	s = numeric(t, ANG, g);
	"angle0" =>	s = numeric(t, ANG|Z0, g);
	"angle-percentage0" =>	s = numeric(t, ANG|PCT|Z0, g);
	"time" =>	s = numeric(t, TIME, g);
	"resolution" =>	s = numeric(t, RES, g);
	"flex" =>	s = numeric(t, FLEX, g);
	"npct" or "number-or-percentage" =>	s = numeric(t, NUM|PCT, g);
	"npct1" =>
		z := newg(Gtype, nil);
		z.range = 1;
		s = numeric(t, NUM|PCT, z);
		if(s != nil && t.kind == Knumber && t.n > 1.0)
			s = "1";
		else if(s != nil && t.kind == Kpercent && t.n > 100.0)
			s = "100%";
	"pnum" =>
		s = numeric(t, NUM|PCT, g);
		if(s != nil && t.kind == Kpercent)
			s = num(t.n / 100.0);
	"color" =>	s = colour(t);
	"string" =>
		if(t.kind == Kstring)
			s = quoted(t.s);
	"language-tag" =>	# one to four characters of ASCII, the blanks that fill it out dropped (Fonts 4 6.13)
		if(t.kind == Kstring && len t.s >= 1 && len t.s <= 4) {
			s = t.s;
			for(j := 0; j < len s; j++)
				if(s[j] < ' ' || s[j] > '~')
					return nil;
			while(len s > 0 && s[len s - 1] == ' ')
				s = s[0:len s - 1];
			if(s == "")
				return nil;
			s = quoted(s);
		}
	"string-url" =>	# (an address, written as a string)
		if(t.kind == Kstring)
			s = "url(" + quoted(t.s) + ")";
	"url" =>
		if(t.kind == Kurl)
			s = "url(" + quoted(t.s) + ")";
		else if(t.kind == Kfunction && (lower(t.s) == "url" || lower(t.s) == "src")) {
			k := nows(t.kids);
			if(len k < 1 || k[0].kind != Kstring)
				return nil;
			s = lower(t.s) + "(" + quoted(k[0].s);
			m := urlmods(k[1:]);
			if(len k > 1 && m == nil)
				return nil;
			s += m + ")";
		}
	"custom-ident" =>
		if(customident(t))
			s = identtext(t.s);
	"custom-ident-not-none" =>
		if(customident(t) && lower(t.s) != "none")
			s = identtext(t.s);
	"dashed-ident" =>
		if(dashed(t))
			s = identtext(t.s);
	"container-ident" =>
		if(customident(t) && !has(list of {"none", "and", "or", "not"}, lower(t.s)))
			s = identtext(t.s);
	"will-change-name" =>
		if(customident(t) && !has(list of {"none", "all", "auto", "will-change"}, lower(t.s))) {
			s = identtext(t.s);
		}
	"transition-name" =>
		if(t.kind == Kident && !iswide(t.s) && lower(t.s) != "none" && lower(t.s) != "default") {
			s = identtext(t.s);
			if(lower(s) == "all" || name(s) != nil && !prefix(s, "--"))
				s = lower(s);
		}
	"keyframes-name" =>
		if(customident(t) && lower(t.s) != "none")
			s = identtext(t.s);
		else if(t.kind == Kstring && t.s != nil) {
			s = quoted(t.s);
			if(!iswide(t.s) && lower(t.s) != "none" && lower(t.s) != "default")
				s = identtext(t.s);
		}
	"grid-ident" or "grid-name" =>
		if(customident(t) && lower(t.s) != "span" && lower(t.s) != "auto")
			s = identtext(t.s);
	"counter-style-name" =>
		if(customident(t) && lower(t.s) != "none") {
			s = identtext(t.s);
			if(style->counterstyle(t) == lower(t.s))	# (one that everybody has)
				s = lower(t.s);
		}
	"id-selector" =>
		if(t.kind == Khash)
			s = "#" + identtext(t.s);
	"tag" =>
		if(t.kind == Kstring && istag(t.s))
			s = quoted(t.s);
	"feature-tag" =>
		if(t.kind != Kstring || !istag(t.s))
			return nil;
		s = quoted(t.s);
		m := one(i+1, s);
		if(i+1 < len v) {
			if(kwin(v[i+1], "on" :: nil) != nil)
				m = one(i+2, s);
			else if(kwin(v[i+1], "off" :: nil) != nil)
				m = one(i+2, s + " 0");
			else {
				z := newg(Gtype, nil);
				z.range = 1;
				if((n := numeric(v[i+1], NUM|WHOLE, z)) != nil) {
					if(n != "1")
						s += " " + n;
					m = one(i+2, s);
				}
			}
		}
		return m;
	"family" =>	return family(v, i);
	"any" =>
		return one(len v, css->tostring(v[i:]));
	"anchor" =>
		if(t.kind == Kfunction && lower(t.s) == "anchor")
			s = anchor(t);
		else if(ismath(t))
			s = numeric(t, LEN|PCT, nil);
	"anchor-size" =>
		if(t.kind == Kfunction && lower(t.s) == "anchor-size")
			s = anchorsize(t);
	"calc-size()" =>	s = calcsize(t);
	"empty-names" =>
		if(t.kind == Kblock && t.s == "[" && len nows(t.kids) == 0)
			s = "[]";
	"position" =>	return position(v, i, 0);
	"bg-position" =>	return position(v, i, 1);
	"transform-origin" =>	return origin(v, i);
	"repeat2" =>
		l := list of {"repeat", "space", "round", "no-repeat"};
		if((s = kwin(t, l)) == nil)
			return nil;
		if(i+1 < len v && (u := kwin(v[i+1], l)) != nil) {
			i++;
			if(s == "repeat" && u == "no-repeat")
				s = "repeat-x";
			else if(s == "no-repeat" && u == "repeat")
				s = "repeat-y";
			else if(u != s)
				s += " " + u;
		}
	"bg-size2" =>
		if((s = kwin(t, "cover" :: "contain" :: nil)) != nil)
			return one(i+1, s);
		z := newg(Gtype, nil);
		z.range = 1;
		if((s = kwin(t, "auto" :: nil)) == nil && (s = numeric(t, LEN|PCT|Z0, z)) == nil)
			return nil;
		u: string;
		if(i+1 < len v && ((u = kwin(v[i+1], "auto" :: nil)) != nil || (u = numeric(v[i+1], LEN|PCT|Z0, z)) != nil))
			i++;
		else
			u = "auto";
		if(s != "auto" || u != "auto")
			s += " " + u;
	"display" =>	return displayof(v, i);
	"ratio" =>
		z := newg(Gtype, nil);
		z.range = 1;
		if((s = numeric(t, NUM, z)) == nil)
			return nil;
		if(i+2 < len v && v[i+1].kind == Kdelim && v[i+1].s == "/") {
			if((u := numeric(v[i+2], NUM, z)) == nil)
				return nil;
			return one(i+3, s + " / " + u);
		}
		s += " / 1";
	"radii" =>	return radii(v, i);
	"radii-pair" =>	return radiin(v, i, 2);
	"corner4" =>	return corner(v, i, 4);
	"corner2" =>	return corner(v, i, 2);
	"corner1" =>	return corner(v, i, 1);
	"palette-mix()" =>
		if(t.kind == Kfunction && lower(t.s) == "palette-mix")
			s = colourmix(t, 1);
	"radii2" =>
		(n, a) := (0, array[2] of string);
		z := newg(Gtype, nil);
		z.range = 1;
		while(n < 2 && i+n < len v) {
			x := v[i+n];
			if((a[n] = kwin(x, list of {"closest-side", "farthest-side", "closest-corner", "farthest-corner"})) == nil &&
			   (a[n] = numeric(x, LEN|PCT|Z0, z)) == nil)
				break;
			n++;
		}
		if(n < 2)
			return nil;	# (both or neither: ellipse-function-invalid)
		r := ref R(a[0] + " " + a[1], 0, nil, nil, 0);
		if(a[0] == a[1] && a[0] == "closest-side")
			r.drop = 1;
		else if(n == 1)
			r.s = a[0];
		return ref M(i+n, r) :: nil;
	"path-string" =>
		if(t.kind == Kstring && (s = pathtext(t.s)) != nil)
			s = quoted(s);
	"grid-areas" =>
		l: list of string;
		for(; i < len v && v[i].kind == Kstring; i++) {
			if((a := arearow(v[i].s)) == nil)
				return nil;
			l = a :: l;
			s = sp(s) + quoted(a);
		}
		if(l == nil || !rectangles(l))
			return nil;
		return one(i, s);
	"dasharray" =>
		z := newg(Gtype, nil);
		z.range = 1;
		while(i < len v) {
			if((u := numeric(v[i], NUM, z)) == nil && (u = numeric(v[i], LEN|PCT, z)) == nil)
				return nil;
			if(s != nil)
				s += ", ";
			s += u;
			i++;
			if(i < len v && v[i].kind == Kcomma)
				if(++i == len v)
					return nil;
		}
		return one(i, s);
	"paint-order" =>	return paintorder(v, i);
	"hyphenate-limit" =>
		a := array[3] of string;
		n := 0;
		for(; n < 3 && i+n < len v; n++)
			if((a[n] = kwin(v[i+n], "auto" :: nil)) == nil && (a[n] = numeric(v[i+n], NUM|WHOLE, nil)) == nil)
				return nil;
		e := i+n;
		if(n == 3 && a[2] == a[1])
			n = 2;
		if(n == 2 && a[1] == "auto")
			n = 1;
		for(j := 0; j < n; j++)
			s = sp(s) + a[j];
		return one(e, s);
	"counter-inc1" =>	return counters(v, i, "1", 0);
	"counter-res0" =>	return counters(v, i, "0", 1);
	"counter-set0" =>	return counters(v, i, "0", 0);
	"color-scheme" =>
		only := 0;
		for(; i < len v; i++) {
			if(!customident(v[i]) || lower(v[i].s) == "normal")
				return nil;
			if(lower(v[i].s) == "only") {
				if(only || i > 0 && i != len v - 1)
					return nil;
				only = 1;
				continue;
			}
			u := identtext(v[i].s);
			if(lower(u) == "light" || lower(u) == "dark")
				u = lower(u);
			s = sp(s) + u;
		}
		if(s == nil)
			return nil;
		if(only)
			s += " only";
		return one(i, s);
	"text-edge2" =>
		over := list of {"text", "ideographic", "ideographic-ink", "cap", "ex"};
		under := list of {"text", "ideographic", "ideographic-ink", "alphabetic"};
		a := kwin(t, over);
		if(a == nil) {
			if(kwin(t, under) == nil)
				return nil;
			return one(i+1, "alphabetic");
		}
		m: list of ref M;
		if(i+1 < len v && (b := kwin(v[i+1], under)) != nil) {
			u := a + " " + b;
			if(a == b || b == "text" && (a == "cap" || a == "ex"))
				u = a;
			else if(a == "text" && b == "alphabetic")
				u = b;
			m = one(i+2, u);
		}
		return add(m, one(i+1, a));
	"parea" =>	return area(v, i);
	"try-tactic" =>
		# (in the order they are given: they are done one after another)
		tl0: list of string;
		for(j := i; j < len v && v[j].kind == Kident; j++) {
			w := lower(v[j].s);
			if(!has(list of {"flip-block", "flip-inline", "flip-start", "flip-x", "flip-y"}, w) || has(tl0, w))
				break;
			tl0 = w :: tl0;
			if(s != nil)
				s += " ";
			s += w;
		}
		if(s == nil)
			return nil;
		return one(j, s);
	"translate3" =>
		if((s = numeric(t, LEN|PCT|Z0, nil)) == nil)
			return nil;
		(y, z) := (string nil, string nil);
		if(++i < len v) {
			if((y = numeric(v[i], LEN|PCT|Z0, nil)) == nil)
				return nil;
			if(++i < len v && (z = numeric(v[i++], LEN|Z0, nil)) == nil)
				return nil;
		}
		if(z == "0px")
			z = nil;
		if(z == nil && y == "0px")
			y = nil;
		if(y != nil)
			s += " " + y;
		if(z != nil)
			s += " " + z;
		return one(i, s);
	"scale3" =>
		a := array[3] of string;
		n := 0;
		for(; n < 3 && i+n < len v; n++) {
			if((a[n] = numeric(v[i+n], NUM|PCT, nil)) == nil)
				return nil;
			if(v[i+n].kind == Kpercent)
				a[n] = num(v[i+n].n / 100.0);
		}
		e := i+n;
		if(n == 3 && a[2] == "1")
			n = 2;
		if(n == 2 && a[1] == a[0])
			n = 1;
		for(j := 0; j < n; j++)
			s = sp(s) + a[j];
		return one(e, s);
	"rotate3" =>	return rotate(v, i);
	}
	if(s == nil)
		return nil;
	return one(i+1, s);
}

isname(s: string): int
{
	return s != nil && identtext(s) == s;
}

istag(s: string): int
{
	if(len s != 4)
		return 0;
	for(i := 0; i < 4; i++)
		if(s[i] < ' ' || s[i] > '~')
			return 0;
	return 1;
}

urlmods(k: array of ref Tok): string
{
	(c, g, r) := ("", "", "");
	for(i := 0; i < len k; i++) {
		if(k[i].kind != Kfunction)
			return nil;
		a := nows(k[i].kids);
		if(len a != 1)
			return nil;
		case lower(k[i].s) {
		"cross-origin" =>
			if(c != "" || (w := kwin(a[0], "anonymous" :: "use-credentials" :: nil)) == nil)
				return nil;
			c = " cross-origin(" + w + ")";
		"integrity" =>
			if(g != "" || a[0].kind != Kstring)
				return nil;
			g = " integrity(" + quoted(a[0].s) + ")";
		"referrer-policy" =>
			if(r != "" || a[0].kind != Kident)
				return nil;
			r = " referrer-policy(" + lower(a[0].s) + ")";
		* =>
			return nil;
		}
	}
	return c + g + r;
}

generic(s: string): int
{
	case lower(s) {
	"serif" or "sans-serif" or "cursive" or "fantasy" or "monospace" or "system-ui" or "ui-serif" or "ui-sans-serif" or "ui-monospace" or "ui-rounded" or
	"math" or "emoji" or "fangsong" or "-webkit-body" or "-webkit-standard" =>
		return 1;
	}
	return 0;
}

oldgeneric(s: string): int
{
	case lower(s) {
	"serif" or "sans-serif" or "cursive" or "fantasy" or "monospace" or "system-ui" or "math" or "-webkit-body" =>
		return 1;
	}
	return 0;
}

family(v: array of ref Tok, i: int): list of ref M
{
	if(v[i].kind == Kstring) {
		s := v[i].s;
		(n, w) := sys->tokenize(s, " ");
		plain := n > 0;
		j := "";
		for(; w != nil; w = tl w) {
			if(!isname(hd w))
				plain = 0;
			j = sp(j) + hd w;
		}
		if(plain && j == s && !(n == 1 && (generic(s) || iswide(s) || lower(s) == "default")))
			return one(i+1, s);
		return one(i+1, quoted(s));
	}
	s := "";
	e := i;
	if(i < len v && v[i].kind == Kfunction && lower(v[i].s) == "generic") {
		k := nows(v[i].kids);
		if(len k != 1 || k[0].kind != Kident)
			return nil;
		return one(i+1, "generic(" + lower(k[0].s) + ")");
	}
	while(e < len v && v[e].kind == Kident) {
		s = sp(s) + identtext(v[e].s);
		e++;
	}
	if(e > i+1 && oldgeneric(v[i].s))	# (a generic's name begins no other: font-family-invalid)
		return nil;
	if(e == i || e == i+1 && (iswide(v[i].s) || lower(v[i].s) == "default"))
		return nil;
	if(e == i+1 && generic(s))
		s = lower(s);
	return one(e, s);
}

ofprop: string;	# the property declared

absolute(u: string): int
{
	case lower(u) {
	"in" or "cm" or "mm" or "q" or "pt" or "pc" =>
		return 1;
	}
	return 0;
}

calcsize(t: ref Tok): string
{
	if(t.kind != Kfunction || lower(t.s) != "calc-size")
		return nil;
	l := args(t.kids);
	if(len l != 2)
		return nil;
	b := nows(hd l);
	if(len b != 1)
		return nil;
	s := kwin(b[0], list of {"any", "auto", "min-content", "max-content", "fit-content", "stretch", "content", "contain", "-webkit-fill-available"});
	# (what the property takes alone, and no other)
	if(s == "content" && ofprop != "flex-basis" && ofprop != "flex" && ofprop != "" ||
	   s == "auto" && prefix(ofprop, "max-"))
		return nil;
	if(s == nil && (s = calcsize(b[0])) == nil) {
		if((s = numeric(b[0], LEN|PCT, nil)) == nil)
			return nil;
		if(b[0].kind == Kdimension && absolute(b[0].s))
			s = xtext(arg(b), 1);
	}
	was := sizeword;
	sizeword = s != "any";
	x: ref X;
	{
		x = arg(hd tl l);
	} exception {
	Bad =>
		sizeword = was;
		return nil;
	}
	sizeword = was;
	if(!isa(x.t, LEN) && !isa(x.t, PCT))
		return nil;
	return "calc-size(" + s + ", " + xtext(x, 1) + ")";
}

XS := array[] of {"left", "right"};

axisof(s: string): int
{
	case s {
	"left" or "right" or "x-start" or "x-end" =>	return 1;
	"top" or "bottom" or "y-start" or "y-end" =>	return 2;
	"center" =>	return 3;
	}
	return 0;
}

placed(e: int, x, y: string): ref M
{
	return ref M(e, ref R(x + " " + y, 0, nil, ref Part("background-position-x", x, 0) :: ref Part("background-position-y", y, 0) :: nil, 0));
}

# <position>, and with bg the three-valued kind too
position(v: array of ref Tok, i: int, bg: int): list of ref M
{
	n := 0;
	a := array[4] of string;
	k := array[4] of int;	# axisof, or 0: a length
	for(; n < 4 && i+n < len v; n++) {
		t := v[i+n];
		if(t.kind == Kident) {
			a[n] = lower(t.s);
			if((k[n] = axisof(a[n])) == 0)
				break;
		} else if((a[n] = numeric(t, LEN|PCT|Z0, nil)) != nil)
			k[n] = 0;
		else
			break;
	}
	m: list of ref M;
	if(n >= 3 && k[0] != 0) {
		# side offset? side offset?
		(j, c) := (0, 0);
		p := array[2] of string;
		ax := array[2] of int;
		while(j < n && c < 2 && k[j] != 0) {
			p[c] = a[j];
			ax[c] = k[j];
			j++;
			if(j < n && k[j] == 0 && ax[c] != 3)
				p[c] += " " + a[j++];
			c++;
		}
		if(c == 2 && (j == 4 || j == 3 && bg) && !(ax[0] == ax[1] && ax[0] != 3)) {
			if(ax[0] == 2 || ax[0] == 3 && ax[1] == 1)
				(p[0], p[1]) = (p[1], p[0]);
			m = placed(i+j, p[0], p[1]) :: nil;
		}
	}
	if(n >= 2) {
		(x, y) := (a[0], a[1]);
		if(k[0] != 0 && k[1] != 0) {
			if(k[0] == 2 || k[1] == 1) {
				if(k[0] != 1 && k[1] != 2)
					m = app(m, placed(i+2, y, x));
			} else if(!(k[0] == 1 && k[1] == 1) && !(k[0] == 2 && k[1] == 2))
				m = app(m, placed(i+2, x, y));
		} else if(k[0] != 2 && k[1] != 1)
			m = app(m, placed(i+2, x, y));
	}
	if(n >= 1) {
		if(k[0] == 2)
			m = app(m, placed(i+1, "center", a[0]));
		else
			m = app(m, placed(i+1, a[0], "center"));
	}
	return m;
}

origin(v: array of ref Tok, i: int): list of ref M
{
	m := position(v, i, 0);
	r: list of ref M;
	for(; m != nil; m = tl m) {
		(e, s) := ((hd m).e, (hd m).r.s);
		if(e - i > 2)
			continue;
		if(e - i == 2 && e < len v && (z := numeric(v[e], LEN|Z0, nil)) != nil) {
			if(z != "0px")
				s += " " + z;
			return one(e+1, s);
		}
		r = app(r, hd m);
	}
	return r;
}

displayof(v: array of ref Tok, i: int): list of ref M
{
	(outside, inside, li, n) := ("", "", 0, 0);
	for(; i+n < len v; n++) {
		if(v[i+n].kind != Kident)
			return nil;
		s := lower(v[i+n].s);
		case s {
		"block" or "inline" or "run-in" =>
			if(outside != "")
				return nil;
			outside = s;
		"flow" or "flow-root" or "table" or "flex" or "grid" or "ruby" or "math" or "grid-lanes" =>
			if(inside != "")
				return nil;
			inside = s;
		"list-item" =>
			if(li)
				return nil;
			li = 1;
		"none" or "contents" or "inline-block" or "inline-table" or "inline-flex" or "inline-grid" or "inline-grid-lanes" or
		"table-row-group" or "table-header-group" or "table-footer-group" or "table-row" or "table-cell" or "table-column-group" or "table-column" or "table-caption" or
		"ruby-base" or "ruby-text" or "ruby-base-container" or "ruby-text-container" or "-webkit-box" or "-webkit-inline-box" or "-webkit-flex" or "-webkit-inline-flex" =>
			if(n > 0 || i+1 != len v)
				return nil;
			if(prefix(s, "-webkit-") && suffix(s, "flex"))
				s = s[len "-webkit-":];
			return one(i+1, s);
		* =>
			return nil;
		}
	}
	if(li) {
		if(inside != "" && inside != "flow" && inside != "flow-root")
			return nil;
		s := "list-item";
		if(inside == "flow-root")
			s = "flow-root list-item";
		if(outside != "" && outside != "block")
			s = outside + " " + s;
		return one(i+n, s);
	}
	if(outside == "")
		return one(i+n, disp1(inside));
	if(inside == "" || inside == "flow")
		return one(i+n, outside);
	if(outside == "block") {
		if(inside == "ruby" || inside == "math")
			return one(i+n, "block " + inside);
		return one(i+n, inside);
	}
	if(outside == "inline")
		case inside {
		"flow-root" =>	return one(i+n, "inline-block");
		"ruby" or "math" =>	return one(i+n, inside);
		* =>	return one(i+n, "inline-" + inside);
		}
	return one(i+n, outside + " " + inside);
}

disp1(s: string): string
{
	if(s == "flow")
		return "block";
	return s;
}

radii(v: array of ref Tok, i: int): list of ref M
{
	return radiin(v, i, 4);
}

# the corners' shapes and radii, either first: n corners'.  Its items
# are the radii and then the shapes
corner(v: array of ref Tok, i, n: int): list of ref M
{
	g := gsyntax(find(types, "corner-shape"));
	sh := array[4] of {* => "round"};
	rad := array[4] of {* => "0px"};
	(k, m) := (0, 0);
	for(turn := 0; turn < 3; turn++) {
		if(turn != 1 && k == 0) {
			while(k < n && i < len v && (w := whole(g, v[i:i+1])) != nil) {
				sh[k++] = w.s;
				i++;
			}
			if(k == 0)
				continue;
			sh[1] = pick1(sh, k, 1, 0);
			sh[2] = pick1(sh, k, 2, 0);
			sh[3] = pick1(sh, k, 3, int (k > 1));
		} else if(turn == 1 && i < len v && v[i].kind != Kident) {
			nr := n;
			if(n == 1)
				nr = 2;
			if((l := radiin(v, i, nr)) == nil)
				continue;
			t := (hd l).r.items;
			if(n == 1 && t[1] != t[0]) {
				if(t[5] != t[1] || t[4] != t[0])
					return nil;	# (its two radii, with no slash)
				t[4] = t[1];
			}
			for(j := 0; j < n; j++) {
				rad[j] = t[j];
				if(t[j+4] != t[j])
					rad[j] += " " + t[j+4];
			}
			m = 1;
			i = (hd l).e;
		}
	}
	if(k == 0 && m == 0)
		return nil;
	a := array[2*n] of string;
	a[0:] = rad[0:n];
	a[n:] = sh[0:n];
	return ref M(i, ref R(cornertext(a), 0, a, nil, 0)) :: nil;
}

cornertext(a: array of string): string
{
	n := len a / 2;
	(r, s) := ("", "");
	(plain, round) := (1, 1);
	for(i := 0; i < n; i++) {
		plain &= a[i] == "0px";
		round &= a[n+i] == "round";
	}
	if(!round)
		s = boxtext(a[n:]);
	if(!plain || round) {
		if(n == 1)
			r = a[0];
		else
			r = radiustext(a[0:n]);
	}
	if(r == "" || s == "")
		return s + r;
	return s + " " + r;
}

radiustext(a: array of string): string
{
	h := array[len a] of string;
	w := array[len a] of string;
	for(i := 0; i < len a; i++) {
		(n, f) := sys->tokenize(a[i], " ");
		h[i] = w[i] = a[i];
		if(n == 2)
			(h[i], w[i]) = (hd f, hd tl f);
	}
	s := boxtext(h);
	if(boxtext(w) != s)
		s += " / " + boxtext(w);
	return s;
}

# a slash between the horizontal and vertical ones, no more than most of either
radiin(v: array of ref Tok, i, most: int): list of ref M
{
	z := newg(Gtype, nil);
	z.range = 1;
	a := array[2] of {* => array[4] of string};
	n := array[2] of {* => 0};
	k := 0;
	while(i < len v) {
		if(v[i].kind == Kdelim && v[i].s == "/") {
			if(k == 1 || n[0] == 0)
				return nil;
			k = 1;
			i++;
			continue;
		}
		if((s := numeric(v[i], LEN|PCT|Z0, z)) == nil)
			break;
		if(n[k] == most)
			return nil;
		a[k][n[k]++] = s;
		i++;
	}
	if(n[k] == 0)
		return nil;
	if(k == 0)
		(a[1], n[1]) = (a[0], n[0]);
	t := array[2] of string;
	items := array[8] of string;
	for(j := 0; j < 2; j++) {
		t[j] = boxtext(a[j][0:n[j]]);
		b := a[j];
		items[j*4] = b[0];
		items[j*4+1] = pick1(b, n[j], 1, 0);
		items[j*4+2] = pick1(b, n[j], 2, 0);
		items[j*4+3] = pick1(b, n[j], 3, 1);
		if(n[j] == 1)
			items[j*4+3] = b[0];
	}
	s := t[0];
	if(t[1] != t[0])
		s += " / " + t[1];
	return ref M(i, ref R(s, 0, items, nil, 0)) :: nil;
}

pick1(b: array of string, n, i, d: int): string
{
	if(i < n)
		return b[i];
	return b[d];
}

paintorder(v: array of ref Tok, i: int): list of ref M
{
	if(kwin(v[i], "normal" :: nil) != nil)
		return one(i+1, "normal");
	all := list of {"fill", "stroke", "markers"};
	l: list of string;
	n := 0;
	for(; i < len v; i++) {
		if((s := kwin(v[i], all)) == nil || has(l, s))
			return nil;
		l = s :: l;
		n++;
	}
	if(n == 0)
		return nil;
	o := array[3] of string;
	for((j, r) := (n-1, l); r != nil; (j, r) = (j-1, tl r))
		o[j] = hd r;
	j = n;
	for(r = all; r != nil; r = tl r)
		if(!has(l, hd r))
			o[j++] = hd r;
	# what those not said would be anyway
	if(o[0] == "fill" && o[1] == "stroke")
		return one(i, "fill");
	s := o[0];
	d := "fill";
	if(o[0] == "fill")
		d = "stroke";
	if(o[1] != d)
		s += " " + o[1];
	return one(i, s);
}

counters(v: array of ref Tok, i: int, d: string, reset: int): list of ref M
{
	s := "";
	while(i < len v) {
		t := v[i];
		n: string;
		def := d;
		if(t.kind == Kident && customident(t) && lower(t.s) != "none")
			n = identtext(t.s);
		else if(reset && t.kind == Kfunction && lower(t.s) == "reversed") {
			k := nows(t.kids);
			if(len k != 1 || !customident(k[0]) || lower(k[0].s) == "none")
				return nil;
			n = "reversed(" + identtext(k[0].s) + ")";
			def = nil;
		} else
			return nil;
		i++;
		if(i < len v && (x := numeric(v[i], NUM|WHOLE, nil)) != nil) {
			def = x;
			i++;
		}
		s = sp(s) + n;
		if(def != nil)
			s += " " + def;
	}
	return one(i, s);
}

rotate(v: array of ref Tok, i: int): list of ref M
{
	a: string;
	n := array[3] of real;
	(c, ax, said) := (0, "", "");	# (said: the axis's numbers, where one is calculated)
	calcs := 0;
	for(j := i; j < len v; j++) {
		if((s := numeric(v[j], ANG, nil)) != nil) {
			if(a != nil || c > 0 && c < 3)
				return nil;
			a = s;
		} else if(v[j].kind == Knumber) {
			if(ax != "" || c == 3)
				return nil;
			n[c++] = v[j].n;
			said += num(v[j].n) + " ";
		} else if((s = numeric(v[j], NUM, nil)) != nil) {
			if(ax != "" || c == 3)
				return nil;
			c++;
			calcs = 1;
			said += s + " ";
		} else if((s = kwin(v[j], list of {"x", "y", "z"})) != nil) {
			if(ax != "" || c > 0)
				return nil;
			ax = s;
		} else
			return nil;
	}
	if(a == nil || c > 0 && c < 3)
		return nil;
	if(calcs)
		return one(j, said + a);
	if(c == 3) {
		(x, y, z) := (n[0], n[1], n[2]);
		if((x != 0.0) + (y != 0.0) + (z != 0.0) == 1) {
			ax = "z";
			if(x != 0.0)
				ax = "x";
			else if(y != 0.0)
				ax = "y";
			if(x + y + z < 0.0) {
				if(a[0] == '-')
					a = a[1:];
				else
					a = "-" + a;
			}
		} else
			return one(j, num(x) + " " + num(y) + " " + num(z) + " " + a);
	}
	if(ax != "" && ax != "z")
		a = ax + " " + a;
	return one(j, a);
}

# position-area (Anchor Positioning 1, 3.1.1): which axis a word is of:
# 1 x, 2 y, 3 block, 4 inline, 5 either (start, end), 6 any (center, span-all);
# +8: of the element's own writing mode
areaaxis(s: string): int
{
	case s {
	"center" or "span-all" =>	return 6;
	}
	if(prefix(s, "span-"))
		s = s[5:];
	own := 0;
	if(prefix(s, "self-")) {
		own = 8;
		s = s[5:];
	}
	case s {
	"left" or "right" or "top" or "bottom" =>
		if(own)
			return 0;
		return 1 + (s == "top" || s == "bottom");
	"x-start" or "x-end" =>	return 1 | own;
	"y-start" or "y-end" =>	return 2 | own;
	"block-start" or "block-end" =>	return 3 | own;
	"inline-start" or "inline-end" =>	return 4 | own;
	"start" or "end" =>	return 5 | own;
	}
	return 0;
}

area(v: array of ref Tok, i: int): list of ref M
{
	a := array[2] of string;
	k := array[2] of int;
	for(n := 0; n < 2 && i+n < len v && v[i+n].kind == Kident; n++) {
		a[n] = selfspan(lower(v[i+n].s));
		if((k[n] = areaaxis(a[n])) == 0)
			break;
	}
	if(n == 0)
		return nil;
	if(n == 1)
		return one(i+1, a[0]);
	(x, y) := (k[0] & 7, k[1] & 7);
	if(x == 6 && y == 6) {
		if(a[0] == a[1])
			return one(i+2, a[0]);
		return one(i+2, a[0] + " " + a[1]);
	}
	if(x != 6 && y != 6) {
		if(x <= 2) {
			if(y > 2 || x == y)
				return nil;
		} else {
			if((k[0] & 8) != (k[1] & 8) || y <= 2)
				return nil;
			if(x == 5 && y != 5 || y == 5 && x != 5 || x == y && x != 5)
				return nil;
		}
	}
	if(x == 5 && y == 5 && a[0] == a[1])
		return one(i+2, a[0]);
	# x before y, block before inline
	if(x == 2 && y != 2 && (y == 1 || y == 6) || x == 6 && y == 1 || x == 4 || x == 6 && y == 3) {
		(a[0], a[1]) = (a[1], a[0]);
		(x, y) = (y, x);
	}
	if(x != 5 && y != 5) {
		if(a[1] == "span-all")
			return one(i+2, a[0]);
		if(a[0] == "span-all")
			return one(i+2, a[1]);
	}
	return one(i+2, a[0] + " " + a[1]);
}

# (the words' other spellings: x-self-start, span-x-self-start)
selfspan(s: string): string
{
	p := "";
	if(prefix(s, "span-") && s != "span-all") {
		p = "span-";
		s = s[5:];
	}
	for(l := list of {"x", "y", "block", "inline"}; l != nil; l = tl l)
		if(prefix(s, hd l + "-self-"))
			s = "self-" + hd l + "-" + s[len hd l + len "-self-":];
	return p + s;
}

# an SVG path's data in CSS's form: absolute words and numbers apart,
# nil if it is none
pathtext(s: string): string
{
	(i, n, out) := (0, len s, "");
	cmd := 0;
	for(;;) {
		while(i < n && (s[i] == ' ' || s[i] == '\t' || s[i] == '\n' || s[i] == '\r' || s[i] == ','))
			i++;
		if(i >= n)
			break;
		c := s[i];
		if(c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z') {
			cmd = c;
			if(out == "" && c != 'M' && c != 'm')
				return nil;
			i++;
			if(c == 'z' || c == 'Z') {
				out = sp(out) + "Z";
				cmd = 'Z';
				continue;
			}
		} else {
			if(cmd == 0 || cmd == 'Z')
				return nil;
			if(cmd == 'M')
				cmd = 'L';
			else if(cmd == 'm')
				cmd = 'l';
		}
		k := 0;
		case cmd | 16r20 {
		'm' or 'l' or 't' =>	k = 2;
		'h' or 'v' =>	k = 1;
		's' or 'q' =>	k = 4;
		'c' =>	k = 6;
		'a' =>	k = 7;
		* =>	return nil;
		}
		out = sp(out);
		out[len out] = cmd;
		for(j := 0; j < k; j++) {
			while(i < n && (s[i] == ' ' || s[i] == '\t' || s[i] == '\n' || s[i] == '\r' || s[i] == ','))
				i++;
			b := i;
			if((cmd | 16r20) == 'a' && (j == 3 || j == 4)) {
				if(i >= n || s[i] != '0' && s[i] != '1')
					return nil;
				i++;
			} else {
				if(i < n && (s[i] == '+' || s[i] == '-'))
					i++;
				d := i;
				while(i < n && s[i] >= '0' && s[i] <= '9')
					i++;
				if(i < n && s[i] == '.') {
					i++;
					d++;
					if(i >= n || s[i] < '0' || s[i] > '9')
						return nil;	# (number-error-trailing-decimal)
					while(i < n && s[i] >= '0' && s[i] <= '9')
						i++;
				}
				if(i <= d)
					return nil;
				if(i+1 < n && (s[i] == 'e' || s[i] == 'E')) {
					e := i+1;
					if(s[e] == '+' || s[e] == '-')
						e++;
					if(e < n && s[e] >= '0' && s[e] <= '9') {
						while(e < n && s[e] >= '0' && s[e] <= '9')
							e++;
						i = e;
					}
				}
			}
			out += " " + num(real s[b:i]);
		}
	}
	if(out == "")
		return nil;
	return out;
}

stretchword(t: string): string
{
	if(prefix(t, "calc(") && len t > 6)
		t = t[5:len t - 1];
	case t {
	"50%" =>	return "ultra-condensed";
	"62.5%" =>	return "extra-condensed";
	"75%" =>	return "condensed";
	"87.5%" =>	return "semi-condensed";
	"100%" =>	return "normal";
	"112.5%" =>	return "semi-expanded";
	"125%" =>	return "expanded";
	"150%" =>	return "extra-expanded";
	"200%" =>	return "ultra-expanded";
	}
	return nil;
}
