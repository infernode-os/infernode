implement Style;

#
# The cascade.  See module/web/style.m.
#
# Per element: gather candidate rules from the index (by id, class and
# tag of the rightmost compound selector), match them right to left,
# sort the declarations of those that match into cascade order (CSS
# Cascade 5 §6: origin and importance, layer, specificity, order), then
# apply them in that order to a style that starts as the parent's
# inherited values over initial values; the last one applied wins.
# Custom properties are settled first, so that var() can be substituted
# before each declaration is parsed, and font-size before everything
# else, so that em units can be computed.
#

include "sys.m";
	sys: Sys;
include "bufio.m";
	bufio: Bufio;
	Iobuf: import bufio;
include "math.m";
	math: Math;
include "web/dom.m";
	dom: Dom;
include "web/csp.m";
	csp: Csp;
	Doc, Node: import dom;
include "web/css.m";
	css: Css;
	Tok, Decl, Rule, Sel, Simple, Sheet: import css;
	Kident, Kfunction, Katkeyword, Khash, Kstring, Kurl, Kdelim, Knumber,
	Kpercent, Kdimension, Kws, Kcolon, Ksemicolon, Kcomma, Kblock: import Css;
include "web/counter.m";
	cstyles: Counter;
include "web/style.m";
include "web/cssom.m";
include "web/declared.m";
	declmod: Declared;

uasheet: ref Sheet;

init(): string
{
	if(ilock == nil) {
		ilock = chan[1] of int;
		stlk = chan[1] of int;
		itab = array[4093] of list of (string, int);
	}
	sys = load Sys Sys->PATH;
	(sck, nil) := sys->stat("/env/stylecheck");
	stylecheck = sck >= 0;
	if((af := sys->open("/env/animtime", Sys->OREAD)) != nil) {
		buf := array[32] of byte;
		if((n := sys->read(af, buf, len buf)) > 0)
			(animnow, animgiven) = (real string buf[0:n], 1);
	}
	bufio = load Bufio Bufio->PATH;
	math = load Math Math->PATH;
	dom = load Dom Dom->PATH;
	csp = load Csp Csp->PATH;
	if(dom != nil && csp != nil)
		csp->init(dom);
	css = load Css Css->PATH;
	cstyles = load Counter Counter->PATH;
	# (what moves is told in cssom's words.  Not when first wanted: that
	# is in a page's name space, which has no /dis)
	cssom = load Cssom Cssom->PATH;
	if(cssom != nil)
		cssom->init(load Style "$self", css, 1.0);
	if(dom == nil || css == nil || math == nil || cstyles == nil)
		return sys->sprint("cannot load modules: %r");
	css->init();
	declmod = load Declared Declared->PATH;
	if(declmod == nil)
		return sys->sprint("cannot load %s: %r", Declared->PATH);
	if((de := declmod->init(load Style "$self", css)) != nil)
		return de;
	cstyles->init(css);
	f := bufio->open(UACSS, Bufio->OREAD);
	if(f == nil)
		return sys->sprint("cannot open %s: %r", UACSS);
	s := "";
	while((l := f.gets('\n')) != nil)
		s += l;
	uasheet = css->parse(s);
	trust(uasheet.rules);
	initial = St.new();
	return nil;
}

# ---- lengths ----

Len.resolve(l: self Len, basis: real): real
{
	case l.kind {
	Lpx =>
		return l.px + l.pct*basis/100.0;
	Lnum =>
		return l.px;
	Lcalc =>
		return evalexpr(l.e, basis);
	}
	return 0.0;
}

Len.isauto(l: self Len): int
{
	return l.kind == Lauto;
}

px(v: real): Len
{
	return Len(Lpx, v, 0.0, nil);
}

kw(k: int): Len
{
	return Len(k, 0.0, 0.0, nil);
}

# the largest a calculation's value is: infinity, a division by zero
CALCMAX: con 33554400.0;

calcclamp(v: real): real
{
	if(v > CALCMAX)
		return CALCMAX;
	if(v < -CALCMAX)
		return -CALCMAX;
	return v;
}

evalexpr(e: ref Expr, basis: real): real
{
	v := evalpart(e, basis);
	if(v != v)
		return 0.0;	# NaN
	return v;
}

evalpart(e: ref Expr, basis: real): real
{
	if(e.op == 'k')
		return e.px;	# (a number of a value's is as large as it is; infinity is CALCMAX)
	if(e.op == 'R')
		return evalexpr1(e, basis);
	return calcclamp(evalexpr1(e, basis));
}

evalexpr1(e: ref Expr, basis: real): real
{
	case e.op {
	'n' =>
		if(e.pct == 0.0)
			return e.px;	# (a zero keeps its sign)
		return e.px + e.pct*basis/100.0;
	'R' =>
		step := 0.0;
		if(len e.kids > 2)
			step = evalpart(e.kids[2], basis);
		return randomvalue(e.px, evalpart(e.kids[0], basis), evalpart(e.kids[1], basis), step);
	'A' or 'Z' =>
		# (no anchor)
		if(e.kids != nil)
			return evalpart(e.kids[0], basis);
		return 0.0;
	'k' =>
		return e.px;
	'+' =>
		return evalpart(e.kids[0], basis) + evalpart(e.kids[1], basis);
	'-' =>
		return evalpart(e.kids[0], basis) - evalpart(e.kids[1], basis);
	'*' =>
		return evalpart(e.kids[0], basis) * evalpart(e.kids[1], basis);
	'/' =>
		d := evalpart(e.kids[1], basis);
		n := evalpart(e.kids[0], basis);
		if(d == 0.0) {
			if(n == 0.0 || n != n)
				return Math->NaN;
			if((n < 0.0) != (math->copysign(1.0, d) < 0.0))
				return -CALCMAX;	# a division by zero is infinite
			return CALCMAX;
		}
		return n / d;
	'm' or 'M' =>
		v := evalpart(e.kids[0], basis);
		for(i := 1; i < len e.kids; i++) {
			w := evalpart(e.kids[i], basis);
			if(w != w)
				return w;
			if((e.op == 'm' && w < v) || (e.op == 'M' && w > v))
				v = w;
		}
		return v;
	'c' =>
		lo := evalpart(e.kids[0], basis);
		v := evalpart(e.kids[1], basis);
		hi := evalpart(e.kids[2], basis);
		if(lo != lo || hi != hi)
			return Math->NaN;
		if(v > hi)
			v = hi;
		if(v < lo)
			v = lo;
		return v;
	'r' or 'o' or 'e' =>
		a := evalpart(e.kids[0], basis);
		b := evalpart(e.kids[1], basis);
		if(b == 0.0)
			return 0.0;	# (NaN: nothing)
		q := a / b;
		case e.op {
		'o' =>
			return a - b * math->floor(q);
		'e' =>
			return a - b * trunc(q);
		}
		case int e.px {
		1 =>	q = math->ceil(q);
		2 =>	q = math->floor(q);
		3 =>	q = trunc(q);
		* =>	q = math->floor(q + 0.5);	# nearest, a half up
		}
		return q * b;
	'a' =>
		v := evalpart(e.kids[0], basis);
		if(v < 0.0)
			v = -v;
		return v;
	's' =>
		v := evalpart(e.kids[0], basis);
		if(v > 0.0)
			return 1.0;
		if(v < 0.0)
			return -1.0;
		return v;	# (a zero has its sign, and NaN is itself)
	'g' or 't' =>
		return e.px;
	'f' =>
		v := mathval(int e.px, e.kids, basis);
		if(v != v)
			return 0.0;	# (NaN)
		return v;
	}
	return 0.0;
}

# the functions of numbers (Values 4 §10.7, §10.8): an Expr's px, their
# place here
mathfns := array[] of {"sin", "cos", "tan", "asin", "acos", "atan", "atan2", "pow", "sqrt", "hypot", "log", "exp"};
Msin, Mcos, Mtan, Masin, Macos, Matan, Matan2, Mpow, Msqrt, Mhypot, Mlog, Mexp: con iota;

mathval(f: int, k: array of ref Expr, basis: real): real
{
	a := evalexpr(k[0], basis);
	case f {
	Msin =>	return tidy(math->sin(a));
	Mcos =>	return tidy(math->cos(a));
	Mtan =>
		if(tidy(math->cos(a)) == 0.0) {	# at a right angle: infinite
			if(math->sin(a) < 0.0)
				return -CALCMAX;
			return CALCMAX;
		}
		return tidy(math->tan(a));
	Masin =>
		if(a < -1.0 || a > 1.0)
			return 0.0;
		return math->asin(a);
	Macos =>
		if(a < -1.0 || a > 1.0)
			return 0.0;
		return math->acos(a);
	Matan =>	return math->atan(a);
	Matan2 =>	return math->atan2(a, evalexpr(k[1], basis));
	Mpow =>
		b := evalexpr(k[1], basis);
		if(a != a || b != b)
			return math->NaN;	# (of any power: hypot-pow-sqrt-computed)
		if(a == 0.0 && b < 0.0)
			return CALCMAX;
		if(a < 0.0 && b != math->floor(b))
			return 0.0;
		return math->pow(a, b);
	Msqrt =>
		if(a < 0.0)
			return 0.0;
		return math->sqrt(a);
	Mhypot =>
		if(len k == 1)
			return math->fabs(a);
		s := a*a;
		for(i := 1; i < len k; i++) {
			b := evalexpr(k[i], basis);
			s += b*b;
		}
		return math->sqrt(s);
	Mlog =>
		if(a == 0.0)
			return -CALCMAX;
		if(a < 0.0)
			return 0.0;
		if(len k == 1)
			return math->log(a);
		b := evalexpr(k[1], basis);
		if(b <= 0.0 || b == 1.0)
			return 0.0;
		if(a == 1.0)
			return 0.0;	# (never -0)
		return math->log(a) / math->log(b);
	Mexp =>
		if(a > 700.0)
			return CALCMAX;
		return math->exp(a);
	}
	return 0.0;
}

# sin(180deg) is 0, sin(30deg) a half
tidy(v: real): real
{
	if(v > -1000.0 && v < 1000.0)
		return math->rint(v * 1e12) / 1e12;
	return v;
}

# whether a function's name is a calculation's
ismath(s: string): int
{
	case s {
	"anchor" or "anchor-size" =>
		return 1;	# (what they come to is a length's)
	"calc" or "-webkit-calc" or "min" or "max" or "clamp" or "round" or "mod" or "rem" or "abs" or "sign" or "progress" or "random" =>
		return 1;
	}
	for(i := 0; i < len mathfns; i++)
		if(mathfns[i] == s)
			return 1;
	return 0;
}

anymath(v: array of ref Tok): int
{
	for(i := 0; i < len v; i++)
		if(v[i].kind == Kfunction && (ismath(v[i].s) || anymath(v[i].kids)))
			return 1;
	return 0;
}

# v, each calculation of a number, an angle or a time in it worked out,
# those of lengths and percentages left; a number from one is marked
# (s "calc"): it is rounded where an integer is wanted, and 0 is no length
worked(v: array of ref Tok, ctx: ref Ctx): array of ref Tok
{
	r := array[len v] of ref Tok;
	for(i := 0; i < len v; i++) {
		t := v[i];
		r[i] = t;
		if(t.kind != Kfunction || t.kids == nil)
			continue;
		if(!ismath(t.s)) {
			if(anymath(t.kids))
				r[i] = ref Tok(t.kind, t.s, t.n, t.flag, worked(t.kids, ctx), t.raw);
			continue;
		}
		if((e := calcexpr1(t, ctx)) == nil)
			continue;
		case exprtype(e) {
		1 =>	r[i] = ref Tok(Knumber, "calc", evalexpr(e, 0.0), 1, nil, nil);
		2 =>
			a := evalexpr(e, 0.0) * 180.0 / Math->Pi;
			if(math->fabs(a) >= CALCMAX/2.0)
				a = 0.0;	# (an endless angle is none, Values 4 §10.9.1)
			r[i] = ref Tok(Kdimension, "deg", a, 0, nil, nil);
		3 =>	r[i] = ref Tok(Kdimension, "s", evalexpr(e, 0.0), 0, nil, nil);
		}
	}
	return r;
}

trunc(v: real): real
{
	if(v < 0.0)
		return math->ceil(v);
	return math->floor(v);
}

# ---- custom properties ----

Nvars: con 32;

Vars.get(v: self ref Vars, name: string): array of ref Tok
{
	if(v == nil)
		return nil;
	for(l := v.tab[strhash(name, Nvars)]; l != nil; l = tl l)
		if((hd l).t0 == name)
			return (hd l).t1;
	return nil;
}

# v with one of its properties set, v as it was
varset(v: ref Vars, name: string, val: array of ref Tok): ref Vars
{
	n := ref Vars(array[Nvars] of list of (string, array of ref Tok));
	if(v != nil)
		n.tab[0:] = v.tab;
	h := strhash(name, Nvars);
	n.tab[h] = (name, val) :: n.tab[h];
	return n;
}

# ---- sheets and the rule index ----

Styles.new(): ref Styles
{
	return ref Styles(nil, nil, 0);
}

Styles.add(s: self ref Styles, sh: ref Sheet, origin: int, base: string, owner: int)
{
	s.sheets = (sh, origin, base, owner) :: s.sheets;
	s.idx = nil;
}

imported: list of (string, ref Sheet);	# @import URL -> its sheet, for this module instance

Styles.imports(s: self ref Styles, env: ref Env): list of string
{
	urls: list of string;
	for(l := s.sheets; l != nil; l = tl l) {
		(sh, nil, base, nil) := hd l;
		urls = importsof(sh.rules, base, env, urls, 0);
	}
	return urls;
}

importsof(rs: array of ref Rule, base: string, env: ref Env, acc: list of string, depth: int): list of string
{
	if(depth > 8)
		return acc;	# (sheets that import each other)
	for(i := 0; i < len rs; i++)
		pick r := rs[i] {
		Import =>
			u := resolveurl(base, r.url);
			if(!mediamatch(r.cond, env) || !importsup(r.sup))
				continue;
			if((sh := lookimport(u)) == nil)
				acc = u :: acc;
			else
				acc = importsof(sh.rules, u, env, acc, depth + 1);
		}
	return acc;
}

importof(rule: ref Rule, base: string, env: ref Env): (ref Sheet, string)
{
	pick r := rule {
	Import =>
		u := resolveurl(base, r.url);
		if(mediamatch(r.cond, env) && importsup(r.sup))
			return (lookimport(u), u);
	}
	return (nil, nil);
}

inchain(u: string, l: list of string): int
{
	for(; l != nil; l = tl l)
		if(hd l == u)
			return 1;
	return 0;
}

lookimport(u: string): ref Sheet
{
	for(l := imported; l != nil; l = tl l)
		if((hd l).t0 == u)
			return (hd l).t1;
	return nil;
}

# Supply the sheet fetched for an @import URL.
addimport(u: string, sh: ref Sheet)
{
	imported = (u, sh) :: imported;
}

Nbucket: con 8191;	# (a bucket holds every key that hashes there: candidates take only their own key's, by Entry.key)

Ix: adt {
	idx:	ref Index;
	order:	int;
	layerpos:	list of (string, int);
	nlayers:	int;
	env:	ref Env;
	# the sheets an @import is being followed through, by URL: one
	# already among them is a cycle and is skipped, as browsers do (a
	# sheet importing itself recursed in findlayers until the heap ran
	# out, and indexrules took 2^16 copies of one importing itself twice)
	chain:	list of string;
	# the tier of each of idx's keyframes, tryrules, counters and props:
	# the first is the one that counts
	tiers:	array of list of int;
};
Ikeyframes, Itry, Icounter, Iprop, Iface, Nix: con iota;

# where a rule in layer goes among those of its kind, which are in the
# order they count: before those of its own layer, after those of a later
inrank(ix: ref Ix, kind, origin: int, layer: string): int
{
	t := ix.nlayers;	# unlayered
	if(origin != Author)
		t = -1;
	else if(layer != nil)
		t = layerpos(ix, layer);
	above: list of int;
	l := ix.tiers[kind];
	for(k := 0; l != nil && hd l > t; k++) {
		above = hd l :: above;
		l = tl l;
	}
	for(l = t :: l; above != nil; above = tl above)
		l = hd above :: l;
	ix.tiers[kind] = l;
	return k;
}

# (an index made for it: the sheets may still be coming, and s's is not
# made again for those that do. None of them in a layer, the rules count
# in the order they come in, which the caller has)
Styles.faces(s: self ref Styles, env: ref Env): (int, list of (array of ref Decl, string))
{
	for(l := s.sheets; l != nil; l = tl l)
		if(haslayers((hd l).t0.rules))
			return (1, buildindex(s, env).faces);
	return (0, nil);
}

buildindex(s: ref Styles, env: ref Env): ref Index
{
	nsuris = nil;
	ix := ref Ix(ref Index(array[Nbucket] of list of ref Entry, array[Nbucket] of list of ref Entry,
		array[Nbucket] of list of ref Entry, array[Nbucket] of list of ref Entry, nil, 0, nil, nil, 0, nil, 0, 0, nil, nil, nil, nil, nil, nil, nil, nil, nil, nil, nil), 0, nil, 0, env, nil, array[Nix] of list of int);
	# layer names first, in order of first appearance, so tiers are known
	sheets: list of (ref Sheet, int, string, int);
	for(l := s.sheets; l != nil; l = tl l)
		sheets = hd l :: sheets;
	sheets = (uasheet, UA, "", 0) :: sheets;
	# each sheet's anonymous layers are its own, a second copy of a
	# sheet's too (layer-stylesheet-sharing)
	j := 0;
	for(sl := sheets; sl != nil; sl = tl sl) {
		anonocc = sys->sprint("%d_", j++);
		if((hd sl).t1 == Author) {
			ix.chain = (hd sl).t2 :: nil;
			findlayers(ix, (hd sl).t0.rules, (hd sl).t2, "");
		}
	}
	orderlayers(ix);
	j = 0;
	for(sl = sheets; sl != nil; sl = tl sl) {
		(sh, origin, base, owner) := hd sl;
		anonocc = sys->sprint("%d_", j++);
		if(againlater(tl sl, sh, origin, base) && !haslayers(sh.rules))
			continue;	# (a copy's anonymous layers are its own: indexed, as an important one in the first wins, layer-stylesheet-sharing-important)
		(curowner, curscope) = (owner, nil);
		ix.chain = base :: nil;
		indexrules(ix, sh.rules, origin, nil, base, 0);
	}
	anonocc = "";
	ix.idx.n = ix.order;
	for(ll := ix.layerpos; ll != nil; ll = tl ll)
		ix.idx.layers = (hd ll).t0 :: ix.idx.layers;
	return ix.idx;
}

# Whether a sheet is used again later in the cascade: the same parsed
# sheet, origin and base.  Each of its rules there comes later than here
# with the same specificity and declarations, so its rules here never
# win: they are not indexed.  (GitHub links some sheets two and three
# times; every element was matched against each copy.)  Layers keep
# their order, which findlayers has taken from every copy.
againlater(l: list of (ref Sheet, int, string, int), sh: ref Sheet, origin: int, base: string): int
{
	for(; l != nil; l = tl l) {
		(s2, o2, b2, nil) := hd l;
		if(s2 == sh && o2 == origin && b2 == base)
			return 1;
	}
	return 0;
}

# a sheet with @layer rules, or imports into layers, in it, or @scope
# ones, whose root may be its own element's parent
haslayers(rs: array of ref Rule): int
{
	for(i := 0; i < len rs; i++)
		pick r := rs[i] {
		Layer =>
			return 1;
		Scope =>
			return 1;
		Starting =>
			if(haslayers(r.rules))
				return 1;
		Import =>
			if(r.layer != nil)
				return 1;
		Media =>
			if(haslayers(r.rules))
				return 1;
		Supports =>
			if(haslayers(r.rules))
				return 1;
		}
	return 0;
}

anonocc := "";	# the sheet whose layers are being named, in the cascade's list

findlayers(ix: ref Ix, rs: array of ref Rule, base, pfx: string)
{
	for(i := 0; i < len rs; i++)
		pick r := rs[i] {
		Layer =>
			for(n := r.names; n != nil; n = tl n) {
				nm := hd n;
				if(nm == "")
					nm = sys->sprint("#anon%s%d", anonocc, i);
				nm = pfx + nm;
				addlayer(ix, nm);
				if(r.rules != nil)
					findlayers(ix, r.rules, base, nm + ".");
			}
		Media =>
			# (one that does not apply says nothing of the order: Cascade 5 6.4.3)
			if(mediamatch(r.cond, ix.env))
				layersin(ix, r.rules, base, pfx, i);
		Supports =>
			if(supports(r.cond))
				layersin(ix, r.rules, base, pfx, i);
		Container =>
			layersin(ix, r.rules, base, pfx, i);
		Scope =>
			layersin(ix, r.rules, base, pfx, i);
		Starting =>
			layersin(ix, r.rules, base, pfx, i);
		Import =>
			if(!mediamatch(r.cond, ix.env) || !importsup(r.sup))
				continue;
			ipfx := pfx;
			if(r.layer != nil) {
				nm := pfx + r.layer;
				if(r.layer == "")
					nm = pfx + sys->sprint("#import%s%d", anonocc, i);
				addlayer(ix, nm);
				ipfx = nm + ".";
			}
			u := resolveurl(base, r.url);
			if((sh := lookimport(u)) != nil && !inchain(u, ix.chain)) {
				was := ix.chain;
				ix.chain = u :: was;
				layersin(ix, sh.rules, u, ipfx, i);
				ix.chain = was;
			}
		}
}

# those of the rules in the i'th of a list: their unnamed layers are not
# those of another's (indexrules names them the same way)
layersin(ix: ref Ix, rs: array of ref Rule, base, pfx: string, i: int)
{
	was := anonocc;
	anonocc += string i + "_";
	findlayers(ix, rs, base, pfx);
	anonocc = was;
}

# a layer's place by its name, with those it is in, which it names too
addlayer(ix: ref Ix, nm: string)
{
	if(layerpos(ix, nm) >= 0)
		return;
	depth := 0;
	for(i := 1; i < len nm && depth < 64; i++)
		if(nm[i] == '.') {
			depth++;
			if(layerpos(ix, nm[0:i]) < 0)
				ix.layerpos = (nm[0:i], ix.nlayers++) :: ix.layerpos;
		}
	ix.layerpos = (nm, ix.nlayers++) :: ix.layerpos;
}

# The layers in the cascade's order: as they first appeared, but each
# after those in it, as its own rules are above theirs (Cascade 5
# 6.4.3: the layer's unlayered rules are its last layer)
orderlayers(ix: ref Ix)
{
	n := ix.nlayers;
	name := array[n] of string;
	for(l := ix.layerpos; l != nil; l = tl l)
		name[(hd l).t1] = (hd l).t0;
	kids := array[n+1] of list of int;	# the last first; [n]: in no other
	for(i := 0; i < n; i++) {
		p := -1;
		for(k := len name[i] - 1; k > 0 && p < 0; k--)
			if(name[i][k] == '.')
				p = layerpos(ix, name[i][0:k]);
		if(p < 0)
			p = n;
		kids[p] = i :: kids[p];
	}
	# from the last down: a layer, then the last of those in it
	ix.layerpos = nil;
	pos := n;
	o := array[n] of int;
	for(st := kids[n]; st != nil;) {
		i = hd st;
		st = tl st;
		o[--pos] = i;
		r: list of int;
		for(kl := kids[i]; kl != nil; kl = tl kl)
			r = hd kl :: r;
		for(; r != nil; r = tl r)
			st = hd r :: st;
	}
	for(i = 0; i < n; i++)
		ix.layerpos = (name[o[i]], i) :: ix.layerpos;
}

layerpos(ix: ref Ix, nm: string): int
{
	for(l := ix.layerpos; l != nil; l = tl l)
		if((hd l).t0 == nm)
			return (hd l).t1;
	return -1;
}

# Cascade tiers, before importance is folded in (see tierof).
Tua: con 0;
Thints: con 99;		# presentational hints: below every author style
Tauthor: con 100;	# + layer position; unlayered is highest
Tglide: con 950;	# what a transition moves: over all, !important too (Cascade 5 6.1)

# the rules in the i'th of a list, their unnamed layers named as layersin does
indexin(ix: ref Ix, rs: array of ref Rule, origin: int, layer, base: string, depth, i: int)
{
	was := anonocc;
	anonocc += string i + "_";
	indexrules(ix, rs, origin, layer, base, depth);
	anonocc = was;
}

indexrules(ix: ref Ix, rs: array of ref Rule, origin: int, layer, base: string, depth: int)
{
	if(depth > 256)
		return;
	for(i := 0; i < len rs; i++)
		pick r := rs[i] {
		Style =>
			tier := Tua;
			if(origin == Author) {
				lp := ix.nlayers;	# unlayered
				if(layer != nil)
					lp = layerpos(ix, layer);
				tier = Tauthor + lp;
			}
			decls := absurls(r.decls, base);
			for(k := 0; k < len decls; k++)
				if(hassibfn(decls[k].val)) {
					sibfns = 1;
					ix.idx.sibs |= Sibbefore|Sibafter;	# (how many there are is every one's)
				}
			for(k = 0; k < len decls && !attrall; k++)
				if(hasattrfn(decls[k].val))
					attrfns = 1;
			for(k = 0; k < len r.sels; k++)
				addentry(ix.idx, ref Entry(r.sels[k], decls, tier, ix.order, ancbits(r.sels[k]), 0, nil, curcq, curscope, 0, curstart));
			ix.order++;
		Media =>
			if(mediamatch(r.cond, ix.env))
				indexin(ix, r.rules, origin, layer, base, depth+1, i);
		Supports =>
			if(supports(r.cond))
				indexin(ix, r.rules, origin, layer, base, depth+1, i);
		Container =>
			# its rules hold where the condition does: asked when an
			# element matches (cqmatch), of its container's size
			ocq := curcq;
			curcq = cqprelude(r.cond) :: curcq;
			indexin(ix, r.rules, origin, layer, base, depth+1, i);
			curcq = ocq;
		Scope =>
			osc := curscope;
			curscope = ref Scope(r.roots, r.limits, curowner, osc);
			scopeuses(ix.idx, r.roots);
			scopeuses(ix.idx, r.limits);
			indexin(ix, r.rules, origin, layer, base, depth+1, i);
			curscope = osc;
		Starting =>
			ost := curstart;
			curstart = anystart = 1;
			indexin(ix, r.rules, origin, layer, base, depth+1, i);
			curstart = ost;
		Layer =>
			if(r.rules == nil)
				continue;
			nm := hd r.names;
			if(nm == "")
				nm = sys->sprint("#anon%s%d", anonocc, i);
			if(layer != nil)
				nm = layer + "." + nm;
			indexrules(ix, r.rules, origin, nm, base, depth+1);
		Import =>
			u := resolveurl(base, r.url);
			if(!mediamatch(r.cond, ix.env) || !importsup(r.sup))
				continue;
			if((sh := lookimport(u)) == nil || inchain(u, ix.chain))
				continue;
			l := layer;
			if(r.layer != nil) {
				l = r.layer;
				if(l == "")
					l = sys->sprint("#import%s%d", anonocc, i);
				if(layer != nil)
					l = layer + "." + l;
			}
			was := ix.chain;
			ix.chain = u :: was;
			indexin(ix, sh.rules, origin, l, u, depth+1, i);
			ix.chain = was;
		Fontface =>
			if(origin == Author) {
				above: list of (array of ref Decl, string);
				l := ix.idx.faces;
				for(k := inrank(ix, Iface, origin, layer); k > 0; k--) {
					above = hd l :: above;
					l = tl l;
				}
				for(l = (r.decls, base) :: l; above != nil; above = tl above)
					l = hd above :: l;
				ix.idx.faces = l;
			}
		Other =>
			if(r.name == "keyframes" || r.name == "-webkit-keyframes")
				if((kf := keyframes(r.prelude, r.block)).t0 != nil) {
					if((k := inrank(ix, Ikeyframes, origin, layer)) == 0)
						ix.idx.keyframes = kf :: ix.idx.keyframes;
					else {
						above: list of (string, list of (real, array of ref Decl));
						l := ix.idx.keyframes;
						for(; k > 0; k--) {
							above = hd l :: above;
							l = tl l;
						}
						for(l = kf :: l; above != nil; above = tl above)
							l = hd above :: l;
						ix.idx.keyframes = l;
					}
				}
			if(r.name == "page" && origin == Author) {
				lp := ix.nlayers;
				if(layer != nil)
					lp = layerpos(ix, layer);
				pagerule(ix, r.prelude, r.block, Tauthor + lp, base);
			}
			if(r.name == "position-try")
				if((pt := postry(r.prelude, r.block)).t0 != nil) {
					above: list of (string, array of ref Decl);
					l := ix.idx.tryrules;
					for(k := inrank(ix, Itry, origin, layer); k > 0; k--) {
						above = hd l :: above;
						l = tl l;
					}
					for(l = pt :: l; above != nil; above = tl above)
						l = hd above :: l;
					ix.idx.tryrules = l;
				}
			if(r.name == "counter-style") {
				if(ix.idx.counters == nil)
					ix.idx.counters = ref Counters(nil);
				above: list of (array of ref Tok, array of ref Tok);
				l := ix.idx.counters.l;	# the last first
				for(k := inrank(ix, Icounter, origin, layer); k > 0; k--) {
					above = hd l :: above;
					l = tl l;
				}
				for(l = (r.prelude, r.block) :: l; above != nil; above = tl above)
					l = hd above :: l;
				ix.idx.counters.l = l;
			}
			if(r.name == "property" && origin == Author && (pr := property(r.prelude, r.block, ix.env)) != nil) {
				if(index(pr.syntax, "<url>", 0) >= 0 || index(pr.syntax, "<image>", 0) >= 0)
					pr.init = fromurl(pr.init, base);
				above: list of ref Prop;
				l := ix.idx.props;
				for(k := inrank(ix, Iprop, origin, layer); k > 0; k--) {
					above = hd l :: above;
					l = tl l;
				}
				for(l = pr :: l; above != nil; above = tl above)
					l = hd above :: l;
				ix.idx.props = l;
			}
			if(r.name == "function" && (f := customfn(fromurl(r.prelude, base), fromurl(r.block, base), ix.env)) != nil) {
				f.tier = 1 << 20;	# (one in no layer over all that are: Mixins 1 2.1)
				if(layer != nil)
					f.tier = layerpos(ix, layer);
				ix.idx.fns = withfn(f, ix.idx.fns);
				# (what it gives may be each element's own: sharekey)
				sibfns |= hassibfn(r.prelude) || hassibfn(r.block);
				attrall |= hasattrfn(r.prelude) || hasattrfn(r.block);
			}
			if(r.name == "namespace")
				atns(r.prelude);
		}
}

# @page name:first, ... { declarations, @top-left { ... } ... }
pagerule(ix: ref Ix, prelude, blk: array of ref Tok, tier: int, base: string)
{
	boxes: list of (string, array of ref Decl);
	for(i := 0; i < len blk; i++)
		if(blk[i].kind == Css->Katkeyword) {
			nm := lower(blk[i].s);
			for(i++; i < len blk && blk[i].kind != Css->Ksemicolon && !(blk[i].kind == Kblock && blk[i].s == "{"); i++)
				;
			if(i < len blk && blk[i].kind == Kblock)
				boxes = (nm, absurls(css->parsedecls(css->tostring(blk[i].kids)), base)) :: boxes;
		}
	bl: list of (string, array of ref Decl);
	for(; boxes != nil; boxes = tl boxes)
		bl = hd boxes :: bl;
	decls := absurls(css->parsedecls(css->tostring(blk)), base);
	r: list of ref Pagerule;
	sl := commas(trim(prelude));
	if(sl == nil)
		sl = array[0] of ref Tok :: nil;
	for(; sl != nil; sl = tl sl) {
		v := trim(hd sl);
		pr := ref Pagerule(nil, 0, tier, 0, ix.order, decls, bl);
		i = 0;
		if(i < len v && v[i].kind == Kident) {
			pr.name = v[i++].s;
			pr.spec = 10000;
		}
		while(i < len v) {
			if(v[i].kind != Kcolon || i + 1 >= len v || v[i+1].kind != Kident)
				return;	# (not a selector: the rule is none)
			case lower(v[i+1].s) {
			"first" =>	pr.pseudo |= PGfirst; pr.spec += 100;
			"blank" =>	pr.pseudo |= PGblank; pr.spec += 100;
			"left" =>	pr.pseudo |= PGleft; pr.spec++;
			"right" =>	pr.pseudo |= PGright; pr.spec++;
			* =>	return;
			}
			i += 2;
		}
		r = pr :: r;
	}
	for(; r != nil; r = tl r)
		ix.idx.pages = hd r :: ix.idx.pages;
	ix.order++;
}

paper(s: ref Styles, env: ref Env, root: ref St, name: string, pseudo: int, ua: string): ref Paper
{
	idx := s.idx;
	if(idx == nil || !sameenv(idx.env, env))
		idx = buildindex(s, env);
	mds: list of ref Md;
	n := 0;
	ud := css->parsedecls(ua);
	for(i := 0; i < len ud; i++) {
		ud[i].ok = 1;
		mds = ref Md(Tua, 0, i, ud[i], Noscope) :: mds;
		n++;
	}
	unl := Tauthor + len idx.layers;
	bn: list of string;
	for(l := idx.pages; l != nil; l = tl l) {
		r := hd l;
		if(r.name != nil && r.name != name || (r.pseudo & pseudo) != r.pseudo)
			continue;
		for(i = 0; i < len r.decls; i++) {
			mds = pagemd(r, r.decls[i], i, unl) :: mds;
			n++;
		}
		for(bl := r.boxes; bl != nil; bl = tl bl) {
			for(q := bn; q != nil && hd q != (hd bl).t0; q = tl q)
				;
			if(q == nil)
				bn = (hd bl).t0 :: bn;
		}
	}
	odpr := dpr;
	dpr = env.dpr;
	rfs := 16.0*dpr;
	fs := rfs;
	if(root != nil)
		rfs = fs = root.fontsize;
	ctx := ref Ctx(fs, rfs, 1.2*fs, env, 0, nil, 400, 0, 1.0, 0, nil);
	a := sortmd(mds, n);
	# (size here is the paper's, a descriptor: not the shorthand of width and height)
	own: list of ref Md;
	m := 0;
	for(i = 0; i < n; i++)
		if(a[i].decl.name != "size") {
			own = a[i] :: own;
			m++;
		}
	as := array[m] of ref Md;
	for(; own != nil; own = tl own)
		as[--m] = hd own;
	p := ref Paper(cascade(as, root, ctx), 0.0, 0.0, 0, 0, array[n] of ref Decl, nil);
	trimborders(p.st);
	for(i = 0; i < n; i++) {
		p.decls[i] = a[i].decl;
		case a[i].decl.name {
		"size" =>
			pagesize(p, a[i].decl.val, ctx);
		"page-orientation" =>
			v := nows(a[i].decl.val);
			if(len v == 1 && v[0].kind == Kident)
				case lower(v[0].s) {
				"upright" =>	p.orient = 0;
				"rotate-right" =>	p.orient = 1;
				"rotate-left" =>	p.orient = -1;
				}
		}
	}
	for(; bn != nil; bn = tl bn) {
		mds = nil;
		n = 0;
		for(l = idx.pages; l != nil; l = tl l) {
			r := hd l;
			if(r.name != nil && r.name != name || (r.pseudo & pseudo) != r.pseudo)
				continue;
			for(bl := r.boxes; bl != nil; bl = tl bl)
				if((hd bl).t0 == hd bn)
					for(i = 0; i < len (hd bl).t1; i++) {
						mds = pagemd(r, (hd bl).t1[i], i, unl) :: mds;
						n++;
					}
		}
		a = sortmd(mds, n);
		d := array[n] of ref Decl;
		for(i = 0; i < n; i++)
			d[i] = a[i].decl;
		bst := cascade(a, p.st, ctx);
		trimborders(bst);
		p.boxes = (hd bn, d, bst) :: p.boxes;
	}
	dpr = odpr;
	return p;
}

# (as fixup has them for an element)
trimborders(st: ref St)
{
	if(st.bst == Bnone || st.bst == Bhidden)
		st.bt = 0;
	if(st.bsr == Bnone || st.bsr == Bhidden)
		st.br = 0;
	if(st.bsb == Bnone || st.bsb == Bhidden)
		st.bb = 0;
	if(st.bsl == Bnone || st.bsl == Bhidden)
		st.bl = 0;
}

pagemd(r: ref Pagerule, d: ref Decl, i, unlayered: int): ref Md
{
	return ref Md(tierof(r.tier, d.important, unlayered), r.spec, r.order<<10 | (i & 1023), d, Noscope);
}

# what a media query's width and height are: the window's, or the
# paper's less the margins it has by default, whatever the page's own
mediaw(env: ref Env): int
{
	if(env.print)
		return env.print >> 16;
	return env.width;
}

mediah(env: ref Env): int
{
	if(env.print)
		return env.print & 16rFFFF;
	return env.height;
}

# size: auto | <length>{1,2} | [<page-size> || [portrait | landscape]]
pagesize(p: ref Paper, v: array of ref Tok, ctx: ref Ctx)
{
	v = nows(v);
	(w, h, turn) := (0.0, 0.0, 0);
	nl := 0;
	for(i := 0; i < len v; i++) {
		if(v[i].kind != Kident) {
			(ok, l) := length(v[i:i+1], ctx);
			if(!ok || l.kind != Lpx || l.pct != 0.0 || l.px < 0.0 || nl == 2)
				return;
			if(nl++ == 0)
				(w, h) = (l.px, l.px);
			else
				h = l.px;
			continue;
		}
		if(nl > 0)
			return;
		(mw, mh) := (0.0, 0.0);
		case lower(v[i].s) {
		"auto" =>
			if(len v != 1)
				return;
		"portrait" =>	turn = 1;
		"landscape" =>	turn = 2;
		"a5" =>	(mw, mh) = (148.0, 210.0);
		"a4" =>	(mw, mh) = (210.0, 297.0);
		"a3" =>	(mw, mh) = (297.0, 420.0);
		"b5" =>	(mw, mh) = (176.0, 250.0);
		"b4" =>	(mw, mh) = (250.0, 353.0);
		"jis-b5" =>	(mw, mh) = (182.0, 257.0);
		"jis-b4" =>	(mw, mh) = (257.0, 364.0);
		"letter" =>	(mw, mh) = (8.5 * 25.4, 11.0 * 25.4);
		"legal" =>	(mw, mh) = (8.5 * 25.4, 14.0 * 25.4);
		"ledger" =>	(mw, mh) = (11.0 * 25.4, 17.0 * 25.4);
		* =>	return;
		}
		if(mw > 0.0) {
			if(w > 0.0)
				return;
			k := 96.0 / 25.4 * dpr;
			(w, h) = (mw * k, mh * k);
		}
	}
	if(w <= 0.0 || h <= 0.0)
		w = h = 0.0;	# (no page: the paper's own size, zero-size-003-print)
	if(w > 0.0 && turn == 2 && nl == 0)
		(w, h) = (h, w);
	(p.w, p.h, p.turn) = (w, h, turn);
}

# @property --name { syntax: "..."; inherits: ...; initial-value: ... }
# (Properties and Values 1 §2): nil if it is not a valid one
# v with its addresses taken from base
fromurl(v: array of ref Tok, base: string): array of ref Tok
{
	r := array[len v] of ref Tok;
	for(i := 0; i < len v; i++) {
		r[i] = v[i];
		if(v[i].kind == Kurl && v[i].s != nil && v[i].s[0] != '#')
			r[i] = ref Tok(Kfunction, "url", 0.0, 0, array[] of {ref Tok(Kstring, resolveurl(base, v[i].s), 0.0, 0, nil, nil)}, nil);
		else if(v[i].kind == Kfunction && v[i].s == "url" && len v[i].kids == 1 && (v[i].kids[0].s == nil || v[i].kids[0].s[0] != '#'))
			r[i] = ref Tok(Kfunction, "url", 0.0, 0, array[] of {ref Tok(Kstring, resolveurl(base, v[i].kids[0].s), 0.0, 0, nil, nil)}, nil);
		else if(v[i].kids != nil)
			r[i] = ref Tok(v[i].kind, v[i].s, v[i].n, v[i].flag, fromurl(v[i].kids, base), v[i].raw);
	}
	return r;
}

# ---- custom functions (CSS Mixins 1) ----
#
# @function --name(--a <type>: default, ...) returns <type> { --local: ...;
# result: ... }: called in a value as --name(...), and substituted there
# as var() is.  Its body is of a scope of its own, in which its arguments
# and locals are custom properties, over the caller's and the element's.
# One of a shadow tree's sheets is for its tree and those in it.

curfns: list of ref Fn;

Fnscope: adt {
	func, orig:	ref Fn;	# with the declarations that hold for the element, and with all
	trees:	list of ref Index;	# where the functions it calls are looked for: its tree, and those around that
	key:	string;	# whose the random numbers settled in it are
	nth:	string;	# and which call it is of the element's
	call:	string;	# what those of the element alone are of, while one is settled
	args:	list of (string, int, array of ref Tok);	# settled: (name, valid, value)
	busy:	list of string;	# locals being settled
	outer:	cyclic ref Fnscope;
	cyc:	list of string;	# its locals that are of themselves
	bad:	int;	# it is itself what it asks for
	early:	int;	# its arguments are being settled: they see each other and no local
};
fnscope: ref Fnscope;
fnwho: (ref M, int);	# the element being styled, whose containers a function's @container asks
curcqs: list of (string, array of ref Tok);
fncqs: list of list of (string, array of ref Tok);
fncalls := 0;	# in the value being settled
fncalled := 0;

withfn(f: ref Fn, l: list of ref Fn): list of ref Fn
{
	if(l == nil || (hd l).tier <= f.tier)
		return f :: l;
	return hd l :: withfn(f, tl l);
}

# the tokens of a type after a name ("<number>+", "type(<a> | <b>)"), as a
# syntax string, and where they end; "" for none, (-1, nil) if it is none
fntype(v: array of ref Tok, i: int): (int, string)
{
	while(i < len v && v[i].kind == Kws)
		i++;
	if(i >= len v || v[i].kind == Kcolon)
		return (i, "");
	s: string;
	if(v[i].kind == Kdelim && v[i].s == "*")
		return (-1, nil);	# (type(*) alone)
	if(v[i].kind == Kfunction && lower(v[i].s) == "type") {
		s = trimstr(css->tostring(v[i].kids));
		i++;
	} else {
		s = "";
		for(; i < len v && v[i].kind != Kws && v[i].kind != Kcolon; i++)
			s += css->tostring(v[i:i+1]);
	}
	if(s != "*" && !syntaxof(s).t0)
		return (-1, nil);
	return (i, s);
}

# whether an important, or any other "!", is in v
fnbang(v: array of ref Tok): int
{
	for(i := 0; i < len v; i++)
		if(v[i].kind == Kdelim && v[i].s == "!")
			return 1;
	return 0;
}

fnprelude(v: array of ref Tok): string
{
	f := customfn(v, nil, nil);
	if(f == nil)
		return nil;
	s := f.name + "\u0001" + f.ret;
	for(l := f.params; l != nil; l = tl l) {
		s += "\u0001" + (hd l).name + "\u0001" + (hd l).syntax + "\u0001";
		if((hd l).hasdef)
			s += "d" + css->tostring((hd l).def);
	}
	return s;
}

customfn(prelude, blk: array of ref Tok, env: ref Env): ref Fn
{
	p := trim(prelude);
	if(len p == 0 || p[0].kind != Kfunction || !prefix(p[0].s, "--") || len p[0].s < 3)
		return nil;
	f := ref Fn(p[0].s, nil, "", nil, 0, nil);
	pars: list of ref Fnparam;
	if(len trim(p[0].kids) > 0)
		for(l := splitcommas(p[0].kids); l != nil; l = tl l) {
			v := trim(hd l);
			if(len v == 0 || v[0].kind != Kident || !prefix(v[0].s, "--"))
				return nil;
			for(q := pars; q != nil; q = tl q)
				if((hd q).name == v[0].s)
					return nil;
			(i, ty) := fntype(v, 1);
			if(i < 0)
				return nil;
			while(i < len v && v[i].kind == Kws)
				i++;
			r := ref Fnparam(v[0].s, ty, nil, 0);
			if(i < len v) {
				if(v[i].kind != Kcolon)
					return nil;
				r.def = trim(v[i+1:]);
				r.hasdef = 1;
				if(len r.def == 0 || fnbang(r.def) || !css->validvars(r.def))
					return nil;
				if(ty != "" && ty != "*" && !hasvar(r.def) && !ofsyntax(ty, css->rekey("x", r.def, 0)).t0 && iskeyword(r.def) == nil)
					return nil;
			}
			pars = r :: pars;
		}
	for(; pars != nil; pars = tl pars)
		f.params = hd pars :: f.params;
	rest := trim(p[1:]);
	if(len rest > 0) {
		if(rest[0].kind != Kident || lower(rest[0].s) != "returns")
			return nil;
		(i, ty) := fntype(rest, 1);
		if(i < len rest || ty == "")
			return nil;
		f.ret = ty;
	}
	(curcqs, fncqs) = (nil, nil);
	f.decls = fndecls(blk, env, nil, 0);
	for(ql := fncqs; ql != nil; ql = tl ql)
		if(hd ql != nil) {
			f.cqs = fncqs;
			break;
		}
	return f;
}

# its declarations, those of a @media and a @supports that hold too, the
# last first
fndecls(blk: array of ref Tok, env: ref Env, out: list of (string, array of ref Tok), depth: int): list of (string, array of ref Tok)
{
	if(depth > 16)
		return out;
	for(i := 0; i < len blk; ) {
		if(blk[i].kind == Kws) {
			i++;
			continue;
		}
		e := i;
		if(blk[i].kind == Css->Katkeyword) {
			while(e < len blk && blk[e].kind != Ksemicolon && !(blk[e].kind == Kblock && blk[e].s == "{"))
				e++;
			if(e < len blk && blk[e].kind == Kblock) {
				q := trim(blk[i+1:e]);
				case lower(blk[i].s) {
				"media" =>
					if(mediamatch(q, env))
						out = fndecls(blk[e].kids, env, out, depth+1);
				"supports" =>
					if(supports(q))
						out = fndecls(blk[e].kids, env, out, depth+1);
				"container" =>
					was := curcqs;
					curcqs = cqprelude(q) :: was;
					out = fndecls(blk[e].kids, env, out, depth+1);
					curcqs = was;
				}
			}
			i = e + 1;
			continue;
		}
		while(e < len blk && blk[e].kind != Ksemicolon)
			e++;
		k := i;
		while(k < e && blk[k].kind == Kws)
			k++;
		if(k < e && blk[k].kind == Kident) {
			nm := blk[k].s;
			if(!prefix(nm, "--"))
				nm = lower(nm);
			for(k++; k < e && blk[k].kind == Kws; k++)
				;
			if(k < e && blk[k].kind == Kcolon && (nm == "result" || prefix(nm, "--")) && !fnbang(blk[k+1:e])) {
				out = (nm, trim(blk[k+1:e])) :: out;
				fncqs = curcqs :: fncqs;
			}
		}
		i = e + 1;
	}
	return out;
}

# v as a value of the type of f's argument or result nm
fnvalue(sc: ref Fnscope, nm, ty: string, v: array of ref Tok): (int, array of ref Tok)
{
	if(ty == "" || ty == "*")
		return (1, v);
	o := fnscope;
	fnscope = sc;	# (whose element-scoped random numbers are its call's: randombase)
	sc.call = sc.key + " " + nm + sc.nth;
	(ok, r) := ofsyntax(ty, sibnumbers(css->rekey(sc.key + " " + nm, v, 0)));
	sc.call = nil;
	fnscope = o;
	return (ok, r);
}

callfn(t: ref Tok, raw: ref Raw, vars: ref Vars, busy: list of string): (int, array of ref Tok)
{
	f, orig: ref Fn;
	trees := animtrees;
	if(fnscope != nil)
		trees = fnscope.trees;
	l := curfns;
	do {
		if(trees != nil)
			l = (hd trees).fns;
		for(; l != nil && f == nil; l = tl l)
			if((hd l).name == t.s)
				f = hd l;
		if(f == nil && trees != nil)
			trees = tl trees;
	} while(f == nil && trees != nil);
	if(f == nil)
		return (0, nil);
	orig = f;
	if(f.cqs != nil && fnwho.t0 != nil) {	# those of a @container that holds
		f = ref *f;
		f.decls = nil;
		dr: list of (string, array of ref Tok);
		cl := f.cqs;
		for(ol := orig.decls; ol != nil; ol = tl ol) {
			if(hd cl == nil || cqmatch(fnwho.t0, fnwho.t1, hd cl, 0))
				dr = hd ol :: dr;
			cl = tl cl;
		}
		for(; dr != nil; dr = tl dr)
			f.decls = hd dr :: f.decls;
	}
	depth := 0;
	for(o := fnscope; o != nil; o = o.outer)
		if(o.orig == orig || ++depth > 32) {
			# one that calls itself: every one in the ring is invalid,
			# whatever fallback there is among them
			for(b := fnscope; b != nil; b = b.outer) {
				b.bad = 1;
				if(b == o)
					break;
			}
			return (0, nil);
		}
	fncalled = 1;
	prop := "";	# whose value it is in
	if(curdecl != nil)
		prop = curdecl.name;
	for(b := busy; b != nil; b = tl b)
		prop = hd b;
	sc := ref Fnscope(f, orig, trees, "fn " + f.name, " " + prop + string fncalls++, nil, nil, nil, fnscope, nil, 0, 1);
	was := fnscope;
	args: list of array of ref Tok;
	if(len trim(t.kids) > 0)
		args = splitcommas(t.kids);
	for(pl := f.params; pl != nil; pl = tl pl) {
		p := hd pl;
		(ok, v) := (0, array[0] of ref Tok);
		if(args != nil) {
			a := trim(hd args);
			args = tl args;
			if(len a == 1 && a[0].kind == Kblock && a[0].s == "{")
				a = trim(a[0].kids);
			(ok, v) = subvars(a, raw, vars, busy);
			if(ok && len trim(v) == 0 && p.syntax != "" && p.syntax != "*")
				ok = 0;
			if(ok)
				(ok, v) = fnvalue(sc, p.name, p.syntax, trim(v));
		} else if(!p.hasdef)
			return (0, nil);
		if(!ok && p.hasdef) {
			case iskeyword(p.def) {
			"" =>
				fnscope = sc;
				(ok, v) = subvars(p.def, raw, vars, busy);
				fnscope = was;
			"initial" =>
				;
			* =>	# as where the function is called
				(ok, v) = lookvar(p.name, raw, vars, busy);
			}
			if(ok)
				(ok, v) = fnvalue(sc, p.name, p.syntax, trim(v));
		}
		sc.args = (p.name, ok, v) :: sc.args;
	}
	if(args != nil)
		return (0, nil);
	for(dl := f.decls; dl != nil && (hd dl).t0 != "result"; dl = tl dl)
		;
	if(dl == nil)
		return (0, nil);
	sc.early = 0;
	fnscope = sc;
	(ok, v) := subvars((hd dl).t1, raw, vars, busy);
	for(dl = f.decls; dl != nil; dl = tl dl)
		if((hd dl).t0 != "result" && callsone((hd dl).t1, sc))
			fnlocal((hd dl).t0, raw, vars, busy);	# (one it does not use may still ask for it)
	fnscope = was;
	if(!ok || sc.bad)
		return (0, nil);
	return fnvalue(sc, "result", f.ret, trim(v));
}

# whether v calls one of the functions being called
callsone(v: array of ref Tok, sc: ref Fnscope): int
{
	for(i := 0; i < len v; i++) {
		if(v[i].kind == Kfunction && prefix(v[i].s, "--"))
			for(o := sc; o != nil; o = o.outer)
				if(o.func.name == v[i].s)
					return 1;
		if(len v[i].kids > 0 && callsone(v[i].kids, sc))
			return 1;
	}
	return 0;
}

# what nm is in the functions being called: whether it is theirs, whether
# it has a value, and the value
fnlocal(nm: string, raw: ref Raw, vars: ref Vars, busy: list of string): (int, int, array of ref Tok)
{
	for(sc := fnscope; sc != nil; sc = sc.outer) {
		dl: list of (string, array of ref Tok);
		if(!sc.early)
			for(dl = sc.func.decls; dl != nil; dl = tl dl)
				if((hd dl).t0 == nm)
					break;
		if(dl != nil) {
			if(inlist(nm, sc.busy)) {	# of itself
				for(c := sc.busy; c != nil; c = tl c) {
					sc.cyc = hd c :: sc.cyc;
					if(hd c == nm)
						break;
				}
				return (1, 0, nil);
			}
			v := (hd dl).t1;
			was := fnscope;
			ok := 1;
			if(iskeyword(v) == nil) {
				(fnscope, sc.busy) = (sc, nm :: sc.busy);
				(ok, v) = subvars(v, raw, vars, busy);
				(fnscope, sc.busy) = (was, tl sc.busy);
				if(ok)
					v = trim(v);
			}
			if(inlist(nm, sc.cyc))
				return (1, 0, nil);
			if(ok) case iskeyword(v) {
			"" =>
				;
			"initial" =>	# its argument, if it has one
				for(ia := sc.args; ia != nil; ia = tl ia)
					if((hd ia).t0 == nm)
						return (1, (hd ia).t1, (hd ia).t2);
				ok = 0;
			* =>	# what it is where the function is called
				fnscope = sc.outer;
				(ok, v) = lookvar(nm, raw, vars, busy);
				fnscope = was;
			}
			if(!ok)
				return (1, 0, nil);
			for(pl := sc.func.params; pl != nil; pl = tl pl)
				if((hd pl).name == nm)
					(ok, v) = fnvalue(sc, nm, (hd pl).syntax, trim(v));
			return (1, ok, v);
		}
		for(al := sc.args; al != nil; al = tl al)
			if((hd al).t0 == nm)
				return (1, (hd al).t1, (hd al).t2);
		if(sc.early)	# (itself, or one after it)
			for(pl := sc.func.params; pl != nil; pl = tl pl)
				if((hd pl).name == nm)
					return (1, 0, nil);
	}
	return (0, 0, nil);
}

property(prelude, blk: array of ref Tok, env: ref Env): ref Prop
{
	p := trim(prelude);
	if(len p != 1 || p[0].kind != Kident || !prefix(p[0].s, "--"))
		return nil;
	pr := ref Prop(p[0].s, nil, -1, nil);
	decls := css->parsedecls(css->tostring(blk));
	for(i := 0; i < len decls; i++) {
		v := trim(decls[i].val);
		case decls[i].name {
		"syntax" =>
			if(len v == 1 && v[0].kind == Kstring)
				pr.syntax = v[0].s;
		"inherits" =>
			if(len v == 1 && v[0].kind == Kident)
				case lower(v[0].s) {
				"true" =>	pr.inherits = 1;
				"false" =>	pr.inherits = 0;
				}
		"initial-value" =>
			pr.init = v;
		}
	}
	if(pr.syntax == nil || pr.inherits < 0)
		return nil;
	pr.syntax = trimstr(pr.syntax);
	if(pr.syntax != "*" && !syntaxof(pr.syntax).t0)
		return nil;
	if(pr.init != nil)
		if(hasvar(pr.init) || !css->validvars(pr.init) || len pr.init == 1 && pr.init[0].kind == Kident && isreserved(pr.init[0].s) && lower(pr.init[0].s) != "default" ||
		   pr.syntax != "*" && ofelement(pr.init))
			return nil;
	if(pr.syntax != "*") {
		if(pr.init == nil)
			return nil;
		ok: int;
		was := ctxnow;
		if(env != nil)	# (its vw are this document's, not those of the one styled last)
			ctxnow = ref Ctx(16.0*env.dpr, 16.0*env.dpr, 19.2*env.dpr, env, 0, nil, 400, 0, 1.0, 0, nil);
		(ok, pr.init) = regvalue(pr, pr.init);
		ctxnow = was;
		if(!ok)
			return nil;
	}
	return pr;
}

# the document's registered properties, while its styles are computed
curprops: list of ref Prop;

propof(nm: string): ref Prop
{
	for(l := curprops; l != nil; l = tl l)
		if((hd l).name == nm)
			return hd l;
	return nil;
}

# a value of a registered property as computed: whether it is of the
# property's syntax, and with its lengths in px, its calculations worked
# out and its colours as they are (Properties and Values 1 §2.4)
regvalue(p: ref Prop, v: array of ref Tok): (int, array of ref Tok)
{
	(ok, r) := ofsyntax(p.syntax, sibnumbers(v));
	return (ok, taintedby(r, v, nil));
}

# r, made of a and b, marked if either was made of an attribute
taintedby(r, a, b: array of ref Tok): array of ref Tok
{
	if(r == nil || r == a || r == b || !tainted(a) && !tainted(b))
		return r;
	return tainting(r);
}

sibnumbers(v: array of ref Tok): array of ref Tok
{
	# v with its sibling-index()s and sibling-count()s the numbers they
	# are for the element being styled
	r := v;
	for(i := 0; i < len v; i++) {
		t := v[i];
		if(len t.kids == 0 && !(t.kind == Kfunction && (t.s == "sibling-index" || t.s == "sibling-count")))
			continue;
		n := t;
		if(len t.kids == 0) {
			if(ctxnow != nil && (e := calcexpr(t, ctxnow)) != nil)
				n = ref Tok(Knumber, nil, e.px, 1, nil, nil);
		} else if((k := sibnumbers(t.kids)) != t.kids)
			n = ref Tok(t.kind, t.s, t.n, t.flag, k, t.raw);
		if(n != t) {
			if(r == v) {
				r = array[len v] of ref Tok;
				r[0:] = v;
			}
			r[i] = n;
		}
	}
	return r;
}

ofsyntax(syntax: string, v: array of ref Tok): (int, array of ref Tok)
{
	v = trim(v);
	if(syntax == "*")
		return (1, v);
	(ok, l) := syntaxof(syntax);
	if(!ok)
		return (0, nil);
	for(; l != nil; l = tl l) {
		(typ, mult) := hd l;
		if(mult == 0) {
			(iok, r) := ofitem(typ, v);
			if(iok)
				return (1, r);
			continue;
		}
		parts: list of array of ref Tok;
		if(mult == '#')
			parts = splitcommas(v);
		else {
			from := 0;
			for(i := 0; i <= len v; i++)
				if(i == len v || v[i].kind == Kws) {
					if(i > from)
						parts = v[from:i] :: parts;
					from = i + 1;
				}
			q: list of array of ref Tok;
			for(; parts != nil; parts = tl parts)
				q = hd parts :: q;
			parts = q;
		}
		if(len v == 0 || parts == nil)
			continue;
		out: array of ref Tok;
		for(; parts != nil; parts = tl parts) {
			(iok, r) := ofitem(typ, trim(hd parts));
			if(!iok)
				break;
			if(out != nil) {
				ws := array[] of {ref Tok(Kws, " ", 0.0, 0, nil, nil)};
				if(mult == '#')
					ws = catted(array[] of {ref Tok(Kcomma, ",", 0.0, 0, nil, nil)}, ws);
				out = catted(out, ws);
			}
			out = catted(out, r);
		}
		if(parts == nil)
			return (1, out);
	}
	return (0, nil);
}

# what a syntax string has either side of its |s: a type "<length>" or a
# word, and '+' or '#' after it; (0, nil) if it is not one
syntaxof(s: string): (int, list of (string, int))
{
	r: list of (string, int);
	from := 0;
	for(i := 0; i <= len s; i++) {
		if(i < len s && s[i] != '|')
			continue;
		c := trimstr(s[from:i]);
		from = i + 1;
		mult := 0;
		if(len c > 1 && (c[len c - 1] == '+' || c[len c - 1] == '#')) {
			mult = c[len c - 1];
			c = c[0:len c - 1];
		}
		case c {
		"<length>" or "<number>" or "<percentage>" or "<length-percentage>" or "<color>" or "<image>" or "<url>" or
		"<integer>" or "<angle>" or "<time>" or "<resolution>" or "<transform-function>" or "<custom-ident>" or "<string>" =>
			;
		"<transform-list>" =>
			if(mult)
				return (0, nil);
		* =>
			t := css->tokenize(c);
			if(len t != 1 || t[0].kind != Kident || isreserved(t[0].s))
				return (0, nil);
			c = t[0].s;
		}
		r = (c, mult) :: r;
	}
	q: list of (string, int);
	for(; r != nil; r = tl r)
		q = hd r :: q;
	return (1, q);
}

isreserved(w: string): int
{
	case lower(w) {
	"initial" or "inherit" or "unset" or "revert" or "revert-layer" or "revert-rule" or "default" =>
		return 1;
	}
	return 0;
}

dimension(n: real, u: string): array of ref Tok
{
	return array[] of {ref Tok(Kdimension, u, n, 0, nil, nil)};
}

ofitem(typ: string, v: array of ref Tok): (int, array of ref Tok)
{
	if(len v == 0)
		return (0, nil);
	t := v[0];
	one := len v == 1;
	ctx := ctxnow;
	if(ctx == nil)
		ctx = plainctx();
	case typ {
	"<length>" or "<length-percentage>" or "<percentage>" =>
		if(!one || t.kind == Kident || t.kind == Kfunction && !ismath(t.s) || t.kind == Kpercent && typ == "<length>" ||
		   t.kind != Kpercent && t.kind != Kfunction && typ == "<percentage>")
			return (0, nil);
		(ok, l) := length(v, ctx);
		if(!ok || l.isauto() || t.kind == Kfunction && typedvalue(v).t0 == Tnum)
			return (0, nil);
		if(l.kind == Lcalc) {
			if(typ != "<length-percentage>")
				return (0, nil);
			return (1, v);
		}
		if(l.kind != Lpx)
			return (0, nil);
		l.px = tidied(l.px / dpr);
		pct := haspct(v);
		if(typ == "<length>" && pct || typ == "<percentage>" && (l.px != 0.0 || !pct))
			return (0, nil);
		if(pct && l.px == 0.0)
			return (1, array[] of {ref Tok(Kpercent, nil, l.pct, 0, nil, nil)});
		if(!pct)
			return (1, dimension(l.px, "px"));
		sign := "+";
		if(l.px < 0.0)
			sign = "-";
		return (1, css->tokenize(sys->sprint("calc(%s%% %s %spx)", realtext(l.pct), sign, realtext(math->fabs(l.px)))));
	"<number>" or "<integer>" =>
		if(!one)
			return (0, nil);
		if(t.kind == Knumber)
			return (typ == "<number>" || t.flag & 1, v);
		if(t.kind != Kfunction)
			return (0, nil);
		(ty, n) := typedvalue(v);
		if(ty != Tnum)
			return (0, nil);
		if(typ == "<integer>")
			n = math->floor(n + 0.5);
		return (1, array[] of {ref Tok(Knumber, nil, n, 1, nil, nil)});
	"<angle>" or "<time>" or "<resolution>" =>
		if(!one || t.kind != Kdimension && t.kind != Kfunction)
			return (0, nil);
		(ty, n) := typedvalue(v);
		if(typ == "<angle>" && ty == Tangle) {
			if(t.kind == Kdimension && lower(t.s) == "deg")
				return (1, v);
			return (1, dimension(tidied(n), "deg"));
		}
		if(typ == "<time>" && ty == Ttime)
			return (1, dimension(n, "s"));
		if(typ == "<resolution>") {
			if(ty == 0 && t.kind == Kfunction && ismath(t.s))
				(ty, n) = dppxof(t);
			else if(ty != Tres)
				ty = 0;
			if(ty != 0 && n >= 0.0)
				return (1, dimension(n, "dppx"));
		}
		return (0, nil);
	"<color>" =>
		(ok, c) := color(v);
		if(!ok)
			return (0, nil);
		if(c == Ccurrent || hascurrent(v))
			return (1, v);	# (whose it is used on: customtext)
		if((x := exactcolour(t, c)) != nil && (e := exacttext(x)) != nil)
			return (1, css->tokenize(e));
		return (1, css->tokenize(rgbtext(c)));
	"<custom-ident>" =>
		return (one && t.kind == Kident && !isreserved(t.s), v);
	"<string>" =>
		return (one && t.kind == Kstring, v);
	"<url>" or "<image>" =>
		if(!one)
			return (0, nil);
		if(t.kind == Kurl || t.kind == Kfunction && lower(t.s) == "url" && len (uk := trim(t.kids)) == 1 && uk[0].kind == Kstring) {
			u := t.s;
			if(t.kind == Kfunction)
				u = uk[0].s;
			if(attrdoc != nil && u != nil && u[0] != '#')
				u = resolveurl(attrdoc.url, u);
			return (1, array[] of {ref Tok(Kfunction, "url", 0.0, 0, array[] of {ref Tok(Kstring, u, 0.0, 0, nil, nil)}, nil)});
		}
		if(typ == "<url>" || t.kind != Kfunction)
			return (0, nil);
		if(!supportsdecl(css->tokenize("background-image:" + css->tostring(v))))
			return (0, nil);
		return (1, absolute(v, ctx));
	"<transform-function>" or "<transform-list>" =>
		if(typ == "<transform-function>" && !one || t.kind != Kfunction ||
		   !supportsdecl(css->tokenize("transform:" + css->tostring(v))))
			return (0, nil);
		return (1, absolute(v, ctx));
	}
	return (one && t.kind == Kident && t.s == typ, v);
}

# transform's functions, not the matrix they make (Typed OM)
transformtext(st: ref St): string
{
	if(len st.tfown == 0)
		return "none";
	for(i := 0; i < len st.tftoks; i++)
		if(st.tftoks[i].s == "-x-mix")
			return "";
	return css->tostring(absolute(st.tftoks, nil));
}

# v with its lengths, angles and calculations worked out, where they
# can be, and the names of transforms as they are written
absolute(v: array of ref Tok, ctx: ref Ctx): array of ref Tok
{
	r := array[len v] of ref Tok;
	for(i := 0; i < len v; i++) {
		t := v[i];
		r[i] = t;
		if(t.kind == Kfunction && ismath(t.s) || t.kind == Kdimension) {
			for(l := list of {"<length>", "<angle>", "<number>", "<length-percentage>"}; l != nil; l = tl l) {
				(ok, x) := ofitem(hd l, v[i:i+1]);
				if(ok && len x == 1) {
					r[i] = x[0];
					break;
				}
			}
		} else if(t.kids != nil) {
			nm := t.s;
			case lower(nm) {
			"translatex" =>	nm = "translateX";
			"translatey" =>	nm = "translateY";
			"translatez" =>	nm = "translateZ";
			"scalex" =>	nm = "scaleX";
			"scaley" =>	nm = "scaleY";
			"scalez" =>	nm = "scaleZ";
			"rotatex" =>	nm = "rotateX";
			"rotatey" =>	nm = "rotateY";
			"rotatez" =>	nm = "rotateZ";
			"skewx" =>	nm = "skewX";
			"skewy" =>	nm = "skewY";
			}
			r[i] = ref Tok(t.kind, nm, t.n, t.flag, absolute(t.kids, ctx), nil);
		}
	}
	return r;
}

# whether v has a length that is not in pixels
viewlen(v: array of ref Tok): int
{
	for(i := 0; i < len v; i++) {
		if(v[i].kind == Kdimension)
			case lower(v[i].s) {
			"px" or "deg" or "rad" or "turn" or "grad" =>	;
			* =>	return 1;
			}
		if(viewlen(v[i].kids))
			return 1;
	}
	return 0;
}

rgbtext(c: int): string
{
	(r, g, b, a) := ((c>>24) & 255, (c>>16) & 255, (c>>8) & 255, c & 255);
	if(a == 255)
		return sys->sprint("rgb(%d, %d, %d)", r, g, b);
	al := math->floor(real a / 2.55 + 0.5) / 100.0;
	if(int (al * 255.0 + 0.5) != a)
		al = math->floor(real a / 0.255 + 0.5) / 1000.0;
	return sys->sprint("rgba(%d, %d, %d, %g)", r, g, b, al);
}

# whether v has a unit that is of the element it is used on, or a var():
# no initial value may
ofelement(v: array of ref Tok): int
{
	for(i := 0; i < len v; i++) {
		if(v[i].kind == Kdimension && fontunit(v[i].s))
			return 1;
		if(ofelement(v[i].kids))
			return 1;
	}
	return 0;
}

# 1 for a unit of the element's own font, 2 of its line height, 3 and 4 of
# the root's
fontunit(u: string): int
{
	case lower(u) {
	"em" or "ex" or "ch" or "ic" or "cap" =>
		return 1;
	"lh" =>
		return 2;
	"rem" or "rex" or "rch" or "ric" or "rcap" =>
		return 3;
	"rlh" =>
		return 4;
	"cqw" or "cqh" or "cqi" or "cqb" or "cqmin" or "cqmax" =>
		return 5;
	}
	return 0;
}

# an element's custom properties before its own are set: its parent's,
# but for registered ones, which begin as their initial values where
# they do not inherit, and all of them at the root
regvars(v: ref Vars, root: int): ref Vars
{
	for(l := curprops; l != nil; l = tl l) {
		p := hd l;
		if((root || !p.inherits) && propof(p.name) == p && v.get(p.name) != p.init)
			v = varset(v, p.name, p.init);
	}
	return v;
}

curowner := 0;	# the element of the sheet being indexed
curscope: ref Scope;	# the @scope its rules are in
curstart := 0;	# they are in an @starting-style,
anystart := 0;	# and some rule was
startmds: list of ref Md;	# those of what motioned has, for changes

# what an @scope's own selectors depend on, for restyle
scopeuses(idx: ref Index, l: array of ref Sel)
{
	for(i := 0; i < len l; i++) {
		idx.sibs |= selsibs(l[i]);
		hoverrules(idx, l[i]);
		if(selhas(l[i]))
			idx.hashas = 2;
	}
}

# the sheets' namespace prefixes (@namespace p "uri"), which attr(p|name)
# reads attributes by (attr-namespace-valid)
nsuris: list of (string, string);

atns(v: array of ref Tok)
{
	v = trim(v);
	if(len v < 2 || v[0].kind != Kident)
		return;
	i := 1;
	while(i < len v && v[i].kind == Kws)
		i++;
	if(i != len v - 1)
		return;
	t := v[i];
	case t.kind {
	Kstring or Kurl =>
		nsuris = (v[0].s, t.s) :: nsuris;
	Kfunction =>
		if(lower(t.s) == "url" && len (a := trim(t.kids)) == 1 && a[0].kind == Kstring)
			nsuris = (v[0].s, a[0].s) :: nsuris;
	}
}

# the value of the attribute local in the namespace prefix p names on
# attrnode, as an XML document has it: an attribute "q:local" whose q
# the element or an ancestor declares (xmlns:q) with that namespace; a
# prefix no sheet declares names none (attr-namespace-non-existing)
nsattr(p, local: string): (int, string)
{
	l: list of (string, string);
	for(l = nsuris; l != nil; l = tl l)
		if((hd l).t0 == p)
			break;
	if(l == nil)
		return (0, nil);
	uri := (hd l).t1;
	for(a := attrdoc.nodes[attrnode].attrs; a != nil; a = tl a) {
		(an, av) := hd a;
		for(i := 0; i < len an && an[i] != ':'; i++)
			;
		if(i >= len an || an[i+1:] != local || an[0:i] == "xmlns")
			continue;
		for(n := attrnode; n > 0; n = attrdoc.nodes[n].parent)
			if(attrdoc.hasattr(n, "xmlns:" + an[0:i])) {
				if(attrdoc.attr(n, "xmlns:" + an[0:i]) == uri)
					return (1, av);
				break;
			}
	}
	return (0, nil);
}

curcounters: ref Counters;

usecounters(c: ref Counters)
{
	if(c == curcounters)
		return;
	curcounters = c;
	csscope = "";
	cstyles->reset();
	if(c == nil)
		return;
	l: list of (array of ref Tok, array of ref Tok);
	for(r := c.l; r != nil; r = tl r)
		l = hd r :: l;
	for(; l != nil; l = tl l)
		cstyles->define((hd l).t0, wholecalcs((hd l).t1));
}

# an @counter-style's block with its calculations worked out: integers,
# none negative where that is not allowed (descriptor-calc,
# negative-calc-to-non-negative-integer)
wholecalcs(v: array of ref Tok): array of ref Tok
{
	r := v;
	nm := "";
	for(i := 0; i < len v; i++) {
		if(v[i].kind == Kident && i+1 < len v && v[i+1].kind == Kcolon)
			nm = lower(v[i].s);
		if(v[i].kind != Kfunction || lower(v[i].s) == "symbols")
			continue;
		(ok, n) := wholenum(v[i:i+1]);
		if(!ok)
			continue;
		if(n < 0 && (nm == "pad" || nm == "additive-symbols"))
			n = 0;
		if(r == v) {
			r = array[len v] of ref Tok;
			r[0:] = v;
		}
		t := ref *v[i];
		(t.kind, t.s, t.n, t.flag, t.kids, t.raw) = (Knumber, "", real n, 1, nil, nil);
		r[i] = t;
	}
	return r;
}

disclosure(name: string): int
{
	return cstyles->disclosure(name);
}

# the shadow trees round the element being styled that define counter
# styles, the innermost first, as counter(2)'s names have them
csscope: string;

usescope(f: ref Dom->Flat, scopes: list of (int, ref Index, array of list of (string, ref Shared)), n: int)
{
	csscope = "";
	# (none has any: not looked for, tree after tree, for each element)
	for(al := scopes; al != nil; al = tl al)
		if((hd al).t1.counters != nil)
			break;
	if(al == nil)
		return;
	r := -n;	# (or a shadow root itself)
	if(n > 0 && n < len f.scope)
		r = f.scope[n];
	while(r > 1) {
		for(sl := scopes; sl != nil; sl = tl sl)
			if((hd sl).t0 == r && (hd sl).t1.counters != nil)
				csscope += "\u0001" + string r;
		n = 0;
		for(rl := f.roots; rl != nil; rl = tl rl)
			if((hd rl).t1 == r)
				n = (hd rl).t0;
		if(n <= 0 || n >= len f.scope)
			break;
		r = f.scope[n];
	}
}

# the counter styles of the shadow trees beside the document's: the
# names of each tree's with the scopes it is in after them
scopecounters(f: ref Dom->Flat, s: ref Styles, scopes: list of (int, ref Index, array of list of (string, ref Shared)))
{
	l: list of (array of ref Tok, array of ref Tok);
	any := 0;
	if(s.idx.counters != nil) {
		rv: list of (array of ref Tok, array of ref Tok);
		for(cl := s.idx.counters.l; cl != nil; cl = tl cl)
			if((hd cl).t0 != nil && (hd cl).t0[0].kind == Kident && index((hd cl).t0[0].s, "\u0001", 0) >= 0)
				any = 1;	# (those of the last time)
			else
				rv = hd cl :: rv;
		for(; rv != nil; rv = tl rv)
			l = hd rv :: l;
	}
	for(sl := scopes; sl != nil; sl = tl sl) {
		(root, idx, nil) := hd sl;
		if(idx.counters == nil)
			continue;
		usescope(f, scopes, -root);
		rv: list of (array of ref Tok, array of ref Tok);
		for(cl := idx.counters.l; cl != nil; cl = tl cl)
			rv = hd cl :: rv;
		for(; rv != nil; rv = tl rv) {
			p := trim((hd rv).t0);
			if(len p != 1 || p[0].kind != Kident)
				continue;
			t := ref *p[0];
			t.s += csscope;
			l = (array[] of {t}, (hd rv).t1) :: l;
			any = 1;
		}
	}
	csscope = "";
	if(any) {
		s.idx.counters = ref Counters(l);
		usecounters(s.idx.counters);
	}
}

# a counter's value in a counter style, alone and as a list's marker
counterrep(name: string, v: int): string
{
	return cstyles->represent(name, v);
}

markertext(name: string, v: int): string
{
	if(len name > 0 && name[0] == '"')
		return name[1:];
	return cstyles->marker(name, v);
}

# what counter() or list-style-type names: a style or symbols(); nil
# for neither
counterstyle(t: ref Tok): string
{
	if(t.kind == Kident)
		return cstyles->canon(t.s + csscope);
	if(t.kind == Kfunction && lower(t.s) == "symbols")
		return cstyles->symbols(t.kids);
	return nil;
}

# ---- animations (CSS Animations 1, Web Animations 1 §4) ----
#
# Charon draws a document at one moment, so an animation is sampled
# there: the document's time is animnow, in seconds since it began.
# By default that is long after, every finite animation ended (as the
# page settles: an entrance animation shown done); /env/animtime names
# another (WPT's batch gives 0.1, the few frames after load a
# reftest's screenshot is taken at).  A paused animation is held at its
# start, and shows the frame its delay names.

animnow := 1.0e12;
animgiven := 0;	# animnow from /env/animtime

moment(): (real, int)
{
	return (animnow, !animgiven);
}

Anim: adt {
	name:	string;
	dur:	real;
	delay:	real;
	tf:	array of ref Tok;	# its keyframes' timing function, nil for ease
	count:	real;	# iterations, -1.0 for infinite
	dir:	int;	# 0 normal, 1 reverse, 2 alternate, 3 alternate-reverse
	fill:	int;	# 1 backwards, 2 forwards
	paused:	int;	# held at its start
	script:	int;	# a script's (its keyframes the element's own)
	decl:	ref Decl;	# what names it
	autodur:	int;	# animation-duration: auto
	back:	int;	# played backwards
	tline:	array of ref Tok;	# animation-timeline: nil for auto, the document's
	range:	array of ref Tok;	# animation-range, nil for normal
	trig:	string;	# animation-trigger, nil for none
};

# ---- scroll-driven animations (Scroll-driven Animations 1) ----
#
# Where a scroller is scrolled and how far it can be, only a layout
# knows: an animation that a scroll or view progress timeline drives is
# asked about (Tlask) as it is styled, with none of its effect until
# the layout has said where it is (Layout->timelines), and what it
# animates is styled and laid out again when that changes, as for
# container queries.

tltimes: list of ref Tltime;
tlasks: list of ref Tlask;

settimes(l: list of ref Tltime)
{
	tltimes = l;
}

timelinesasked(d: ref Doc): list of ref Tlask
{
	r, others: list of ref Tlask;
	for(; tlasks != nil; tlasks = tl tlasks)
		if((hd tlasks).d == d)
			r = hd tlasks :: r;
		else
			others = hd tlasks :: others;
	tlasks = others;
	return r;
}

tlaxis(s: string): int
{
	case s {
	"block" =>	return TLblock;
	"inline" =>	return TLinline;
	"x" =>	return TLx;
	"y" =>	return TLy;
	}
	return -1;
}

lenctx(st: ref St): ref Ctx
{
	env := lastenv;
	if(env == nil)
		env = ref Env(1024, 768, 1.0, 0, 0, 0, 0, 0, 0, 0, nil, 0, 0);
	k := dpr;
	if(st.zoom != 1.0) {
		env = ref *env;
		env.dpr *= st.zoom;
		k *= st.zoom;
	}
	return ref Ctx(st.fontsize, 16.0*k, lineheightpx(st), env, 0, st.family, st.weight, st.fontstyle != FSnormal, 1.0, uprightic(st), nil);
}

# view-timeline-inset, or view()'s: one or two of auto or a length
tlinset(x: array of ref Tok, ctx: ref Ctx): (int, (Len, Len))
{
	r := array[2] of {* => px(0.0)};
	if(len x == 0 || len x > 2)
		return (0, (r[0], r[1]));
	for(i := 0; i < len x; i++) {
		if(x[i].kind == Kident && lower(x[i].s) == "auto")
			r[i] = kw(Lauto);
		else {
			ok: int;
			(ok, r[i]) = length(x[i:i+1], ctx);
			if(!ok)
				return (0, (r[0], r[1]));
		}
	}
	if(len x == 1)
		r[1] = r[0];
	return (1, (r[0], r[1]));
}

# one side of animation-range (at: 0.0 its start, 100.0 its end) at x[i]:
# whether it is one, it, and what follows
tlrange(x: array of ref Tok, i: int, at: real, ctx: ref Ctx): (int, (string, Len), int)
{
	r := ("", Len(Lpx, 0.0, at, nil));
	if(i >= len x)
		return (0, r, i);
	nm := "";
	if(x[i].kind == Kident)
		case lower(x[i].s) {
		"normal" =>
			return (1, r, i+1);
		"cover" or "contain" or "entry" or "exit" or "entry-crossing" or "exit-crossing" or "scroll" =>
			nm = lower(x[i].s);
			i++;
		* =>
			return (0, r, i);
		}
	if(i < len x && x[i].kind != Kident) {
		(ok, l) := length(x[i:i+1], ctx);
		if(!ok)
			return (0, r, i);
		return (1, (nm, l), i+1);
	}
	return (1, (nm, r.t1), i);
}

# animation-range: its start and end
tlranges(v: array of ref Tok, ctx: ref Ctx): (int, (string, Len), (string, Len))
{
	x := nows(v);
	(ok, r0, i) := tlrange(x, 0, 0.0, ctx);
	r1 := ("", Len(Lpx, 0.0, 100.0, nil));
	if(!ok)
		return (0, r0, r1);
	if(i == len x) {
		r1.t0 = r0.t0;	# (a name alone, or with a start: to its end)
		return (1, r0, r1);
	}
	(ok, r1, i) = tlrange(x, i, 100.0, ctx);
	return (ok && i == len x, r0, r1);
}

# one of animation-timeline: what it asks of the layout, nil if it is
# none; keyword auto and none are the caller's
tlparse(v: array of ref Tok, ctx: ref Ctx): ref Tlask
{
	x := nows(v);
	if(len x != 1)
		return nil;
	z := px(0.0);
	a := ref Tlask(nil, 0, "", "", TLnamed, "", TLblock, TLnearest, 0, (kw(Lauto), kw(Lauto)), ("", z), ("", z), nil);
	if(x[0].kind == Kident) {
		if(!prefix(x[0].s, "--"))
			return nil;
		a.name = x[0].s;
		return a;
	}
	if(x[0].kind != Kfunction)
		return nil;
	k := nows(x[0].kids);
	axis := from := 0;
	case x[0].s {
	"scroll" =>
		a.kind = TLscroll;
		for(i := 0; i < len k; i++) {
			if(k[i].kind == Knumber && from++ == 0) {	# (a script's, dom.js)
				(a.from, a.el) = (TLnode, int k[i].n);
				continue;
			}
			if(k[i].kind != Kident)
				return nil;
			s := lower(k[i].s);
			if((ax := tlaxis(s)) >= 0 && axis++ == 0) {
				a.axis = ax;
				continue;
			}
			case s {
			"nearest" =>	a.from = TLnearest;
			"root" =>	a.from = TLroot;
			"self" =>	a.from = TLself;
			* =>	return nil;
			}
			if(from++ != 0)
				return nil;
		}
	"view" =>
		a.kind = TLview;
		ins: list of ref Tok;
		for(i := 0; i < len k; i++)
			if(k[i].kind == Knumber && k[i].n != 0.0 && from++ == 0)
				a.el = int k[i].n;
			else if(k[i].kind == Kident && (ax := tlaxis(lower(k[i].s))) >= 0) {
				if(axis++ != 0)
					return nil;
				a.axis = ax;
			} else
				ins = k[i] :: ins;
		if(ins != nil) {
			ok: int;
			(ok, a.inset) = tlinset(toarray(ins), ctx);
			if(!ok)
				return nil;
		}
	* =>
		return nil;
	}
	return a;
}

timelineask(d: ref Doc, n: int, st: ref St, what, range: string): ref Tlask
{
	if(st == nil)
		return nil;
	ask := tlparse(css->tokenize(what), lenctx(st));
	if(ask == nil)
		return nil;
	(ask.d, ask.n) = (d, n);
	ask.r1 = ("", Len(Lpx, 0.0, 100.0, nil));
	(ok, r0, r1) := tlranges(css->tokenize(range), lenctx(st));
	if(ok)
		(ask.r0, ask.r1) = (r0, r1);
	return ask;
}

# where animation a, that timeline a.tline drives, is: whether it has an
# effect, and its time
tlstart: int;	# tltime's last: at its timeline's start
tloffs: list of real;	# and where the keyframes that are at places of a range are

# A keyframe at a place of a timeline's range (entry 25%) has, until the
# layout has said where that is, an offset no other has: which range, a
# million below nothing each, and how far along it.
Rangeoff: con 1.0e6;
rangenames := array[] of {"", "cover", "contain", "entry", "exit", "entry-crossing", "exit-crossing", "scroll"};
rangeoff(nm: string, pct: real): (int, real)
{
	for(i := 1; i < len rangenames; i++)
		if(rangenames[i] == nm)
			return (pct > -1.0e7 && pct < 1.0e7, pct / 100.0 - real i * Rangeoff);
	return (0, 0.0);
}

rangeoffs(frames: list of (real, array of ref Decl)): list of (string, Len)
{
	r, o: list of (string, Len);
	for(; frames != nil; frames = tl frames)
		if((v := (hd frames).t0) < -Rangeoff / 2.0) {
			i := int (-v / Rangeoff);
			r = (rangenames[i], Len(Lpx, 0.0, (v + real i * Rangeoff) * 100.0, nil)) :: r;
		}
	for(; r != nil; r = tl r)
		o = hd r :: o;
	return o;
}

# the frames with those at places of a range where at has them, or, if
# they are nowhere, without them
placed(frames: list of (real, array of ref Decl), at: list of real): list of (real, array of ref Decl)
{
	for(l := frames; l != nil; l = tl l)
		if((hd l).t0 < -Rangeoff / 2.0)
			break;
	if(l == nil)
		return frames;
	r, o: list of (real, array of ref Decl);
	for(; frames != nil; frames = tl frames)
		if((hd frames).t0 >= -Rangeoff / 2.0)
			r = hd frames :: r;
		else if(at != nil) {
			r = (hd at, (hd frames).t1) :: r;
			at = tl at;
		}
	for(; r != nil; r = tl r)
		o = hd r :: o;
	return o;
}

tltime(a: ref Anim, frames: list of (real, array of ref Decl), st: ref St, d: ref Doc, n: int, pse: string): (int, real)
{
	tloffs = nil;
	if(d == nil || n <= 0)
		return (0, 0.0);
	ask := tlparse(a.tline, lenctx(st));
	if(ask == nil)
		return (0, 0.0);	# none
	(ask.d, ask.n, ask.pse) = (d, n, pse);
	ask.r1 = ("", Len(Lpx, 0.0, 100.0, nil));
	if(a.range != nil) {
		(ok, r0, r1) := tlranges(a.range, lenctx(st));
		if(ok)
			(ask.r0, ask.r1) = (r0, r1);
	}
	ask.key = sys->sprint("%d%s %s/%s", n, pse, css->tostring(a.tline), css->tostring(a.range));
	ask.offs = rangeoffs(frames);
	for(ol := ask.offs; ol != nil; ol = tl ol)
		ask.key += sys->sprint(" %s %g", (hd ol).t0, (hd ol).t1.pct);
	tlasks = ask :: tlasks;
	if(a.autodur)
		a.dur = 1.0;	# (any: all of the range)
	if(a.count < 0.0)
		a.dur = 0.0;
	total := a.dur;
	if(a.count > 0.0)
		total = a.dur * a.count;
	else
		total = 0.0;
	for(l := tltimes; l != nil; l = tl l)
		if((t := hd l).key == ask.key) {
			tloffs = t.offs;
			whole0 := a.delay + total;	# (0 to 1 is all of it, its delay too)
			if(whole0 <= 0.0) {
				if(t.p < 0.0)
					return (1, a.delay - 1.0);
				return (1, whole0 + t.p);
			}
			w := t.p * whole0;
			tlstart = t.atend & 2;
			if(t.p == 1.0 && t.atend & 1 && a.dur > 0.0)
				w -= 1.0e-9 * whole0;	# (at the end of its timeline: active still)
			return (1, w);
		}
	return (0, 0.0);
}

# @keyframes name { selector { declarations } ... }
keyframes(prelude, blk: array of ref Tok): (string, list of (real, array of ref Decl))
{
	p := trim(prelude);
	if(len p != 1 || p[0].kind != Kident && p[0].kind != Kstring)
		return (nil, nil);	# (none in it is still keyframes of the name)
	nm := p[0].s;
	if(nm == "")
		return (nil, nil);	# (keyframes-name-invalid)
	if(p[0].kind == Kident) {
		case lower(nm) {
		"none" or "initial" or "inherit" or "unset" or "default" or "revert" or "revert-layer" =>
			return (nil, nil);
		}
	}
	frames: list of (real, array of ref Decl);
	st := 0;
	for(i := 0; i < len blk; i++) {
		if(blk[i].kind != Kblock || blk[i].s != "{")
			continue;
		sel := trim(blk[st:i]);
		st = i+1;
		decls := css->parsedecls(css->tostring(blk[i].kids));
		# !important in a keyframe is ignored (CSS Animations 1 §3)
		n := 0;
		for(k := 0; k < len decls; k++)
			if(!decls[k].important)
				n++;
		kd := array[n] of ref Decl;
		n = 0;
		for(k = 0; k < len decls; k++)
			if(!decls[k].important)
				kd[n++] = decls[k];
		offs: list of real;
		ok := 1;
		for(cl := commas(sel); cl != nil; cl = tl cl) {
			c := nows(hd cl);
			if(len c == 2 && c[0].kind == Kident && c[1].kind == Kpercent) {
				(is, o) := rangeoff(lower(c[0].s), c[1].n);
				if(!is) {
					ok = 0;
					break;
				}
				offs = o :: offs;
				continue;
			}
			if(len c != 1) {
				ok = 0;
				break;
			}
			case c[0].kind {
			Kident =>
				case lower(c[0].s) {
				"from" =>	offs = 0.0 :: offs;
				"to" =>	offs = 1.0 :: offs;
				* =>	ok = 0;
				}
			Kpercent =>
				if(c[0].n < 0.0 || c[0].n > 100.0)
					ok = 0;
				else
					offs = c[0].n / 100.0 :: offs;
			Kfunction =>	# a calc() of percentages (one of an element's own is not known here)
				(is, l) := (0, px(0.0));
				{
					(is, l) = length(c, nil);
				} exception {
				"*" =>	;
				}
				if(!is || l.kind != Lpx || l.px != 0.0 || l.pct < 0.0 || l.pct > 100.0)
					ok = 0;
				else
					offs = l.pct / 100.0 :: offs;
			* =>
				ok = 0;
			}
		}
		if(!ok)
			continue;	# an invalid keyframe selector drops the keyframe
		for(; offs != nil; offs = tl offs)
			frames = (hd offs, kd) :: frames;
	}
	# in source order
	r: list of (real, array of ref Decl);
	for(; frames != nil; frames = tl frames)
		r = hd frames :: r;
	return (nm, r);
}

# The declarations an element's animations give it now, each a Md
# above the normal declarations.
animcurrent := 0;	# SC bits that animdecls' last element has for those of its animations that are current with no effect

animdecls(mds: array of ref Md, st: ref St, idx: ref Index, d: ref Doc, n: int, pse: string): list of ref Md
{
	anims := animations(mds, st);
	if(anims == nil)
		return nil;
	out: list of ref Md;
	order := 0;
	for(; anims != nil; anims = tl anims) {
		a := hd anims;
		frames: list of (real, array of ref Decl);
		kfthere = 0;
		frames = keyframesof(a, idx);
		if(kfthere)	# (with no frames in them too: it is an animation)
			playingseen = 1;
		if(frames == nil)
			continue;
		now := animnow;
		if(a.paused)
			now = 0.0;	# paused from the start: its current time stays 0
		if(a.tline != nil) {
			held := a.paused;
			ok: int;
			(ok, now) = tltime(a, frames, st, d, n, pse);
			if(!ok)
				continue;
			if(held)
				now = 0.0;
			frames = placed(frames, tloffs);
		} else
			frames = placed(frames, nil);
		(on, p, before) := animsample(a, now);
		if(!on) {
			# current all the same (Web Animations 1 4.5.6): yet to
			# come, it makes the stacking context will-change would
			if((now < a.delay) != a.back)
				for(fl0 := frames; fl0 != nil; fl0 = tl fl0)
					for(k0 := 0; k0 < len (hd fl0).t1; k0++)
						case (hd fl0).t1[k0].name {
						"opacity" or "filter" or "backdrop-filter" or "mix-blend-mode" or "clip-path" =>
							animcurrent |= SCwillchange|SCroot;
						"transform" or "translate" or "rotate" or "scale" =>
							animcurrent |= SCwillchange;
						}
			continue;
		}
		# each property the keyframes name, as longhands, in order
		props: list of string;
		for(fl := frames; fl != nil; fl = tl fl) {
			kd := (hd fl).t1;
			for(k := 0; k < len kd; k++) {
				if(kd[k].name == "contain" || kd[k].name == "interpolate-size" || kd[k].name == "container" || kd[k].name == "container-type" || kd[k].name == "container-name")
					continue;	# not animatable (contain-animation-001)
				if(kd[k].name == "animation-timing-function" || kd[k].name == "animation-composition" || prefix(kd[k].name, "animation"))
					continue;
				for(ll := longhands(kd[k].name, kfval(kd[k].val, st)); ll != nil; ll = tl ll)
					if(!strmember((hd ll).t0, props))
						props = (hd ll).t0 :: props;
			}
		}
		# its variables first: what its keyframes' var()s, and the
		# animations' after it, are of is what they have been moved to
		# (Variables 1 3: variable-animation-substitute-within-keyframe)
		nv := 0;
		for(vl := props; vl != nil; vl = tl vl)
			if(prefix(hd vl, "--"))
				nv++;
		if(nv > 0)
			st = ref *st;
		for(k1 := 0; k1 < nv && k1 < 4; k1++)	# (one may be of another)
			for(vl = props; vl != nil; vl = tl vl)
				if(prefix(hd vl, "--") && (vv := animvalue(a, frames, hd vl, p, before, mds, st)) != nil)
					st.vars = varset(st.vars, hd vl, vv);
		for(; props != nil; props = tl props) {
			pn := hd props;
			v := animvalue(a, frames, pn, p, before, mds, st);
			if(v != nil)
				out = ref Md(399, 0, order++, ref Decl(pn, v, 0, 1), 0) :: out;
		}
	}
	return out;
}

# ---- transitions (CSS Transitions 1) ----
#
# Only where the document's time is given (/env/animtime): otherwise
# Charon draws one moment long after, when every transition is done.
# The after-change values of the properties an element transitions are
# kept from one styling to the next; a change starts a transition from
# the value before, sampled a frame (1/60 s) after it began, as a
# screenshot taken at the next frame shows it.

Trans: adt {
	n:	int;
	prop:	string;
	last:	string;	# its after-change value, as text
	src, dst:	array of ref Tok;	# a running transition's ends, nil if none
	dur, delay:	real;
	tf:	array of ref Tok;
};
trdoc: ref Doc;
trtab: array of list of ref Trans;

transdecls(mds: array of ref Md, st: ref St, d: ref Doc, n: int): list of ref Md
{
	if(d != trdoc || trtab == nil) {
		trdoc = d;
		trtab = array[251] of list of ref Trans;
	}
	if(alone != 0)
		n = (aloneuse * 100003 + n) & 16r7fffffff;	# (a copy's go their own way)
	h := n % len trtab;
	mine: list of ref Trans;
	for(tl0 := trtab[h]; tl0 != nil; tl0 = tl tl0)
		if((hd tl0).n == n && (hd tl0).prop[0] != 0)
			mine = hd tl0 :: mine;
	(props, durs, tfs, delays) := transitions(mds, st);
	if(props == nil && mine == nil)
		return nil;
	# the longhands it might transition: those declared, those named,
	# and those it kept
	cands: list of string;
	for(i := 0; i < len mds && props != nil; i++) {
		nm := mds[i].decl.name;
		if(prefix(nm, "--") || prefix(nm, "transition") || prefix(nm, "animation"))
			continue;
		for(ll := longhands(nm, kfval(mds[i].decl.val, st)); ll != nil; ll = tl ll)
			if(!strmember((hd ll).t0, cands) && transof(props, (hd ll).t0) >= 0)
				cands = (hd ll).t0 :: cands;
	}
	for(pl := props; pl != nil; pl = tl pl)
		if((pn := ident(hd pl)) != nil && pn != "all" && pn != "none" && !strmember(pn, cands)) {
			ll := longhands(pn, css->tokenize("initial"));
			if(ll != nil && tl ll == nil && (hd ll).t0 == pn)
				cands = pn :: cands;
		}
	for(ml := mine; ml != nil; ml = tl ml)
		if(!strmember((hd ml).prop, cands))
			cands = (hd ml).prop :: cands;
	out: list of ref Md;
	order := 0;
	for(; cands != nil; cands = tl cands) {
		pn := hd cands;
		j := transof(props, pn);
		cur := underlying(mds, pn, st);
		curs := css->tostring(cur);
		t: ref Trans;
		for(ml = mine; ml != nil; ml = tl ml)
			if((hd ml).prop == pn)
				t = hd ml;
		if(t == nil) {
			if(j >= 0)
				trtab[h] = ref Trans(n, pn, curs, nil, nil, 0.0, 0.0, nil) :: trtab[h];
			continue;
		}
		if(t.last != curs) {
			(t.src, t.dst) = (nil, nil);
			if(j >= 0) {
				t.dur = seconds(trim(nth1(durs, j)));
				t.delay = seconds(trim(nth1(delays, j)));
				t.tf = trim(nth1(tfs, j));
				if(t.dur > 0.0 && t.dur + t.delay > 0.0)
					(t.src, t.dst) = (css->tokenize(t.last), cur);
			}
			t.last = curs;
		}
		if(t.dst == nil)
			continue;
		a := ref Anim("", t.dur, t.delay, t.tf, 1.0, 0, 3, 0, 0, nil, 0, 0, nil, nil, nil);
		elapsed := 1.0/60.0;
		if(elapsed >= t.delay + t.dur) {
			(t.src, t.dst) = (nil, nil);	# done
			continue;
		}
		(nil, p, before) := animsample(a, elapsed);
		if((v := interprop(t.prop, t.src, t.dst, easing(t.tf, p, before))) != nil)
			out = ref Md(399, 0, order++, ref Decl(pn, v, 0, 1), 0) :: out;
	}
	return out;
}

# ---- timed: a page whose scripts run (lib/js/animate.js) ----
#
# There an animation has a time of its own, which the page's scripts
# keep and may change; what is told here of each element that has one,
# in "\0fx" (and "\0fx::before" ...) of its attributes, is what is in
# effect on it, in composite order, a record (\x1e) of fields (\x1f)
# for each: 
#	A name progress before composite easing	keyframes, so far through them
#	L name timeline from to held rate dur delay count dir fill composite easing	the same, by where a scroller is
#	T property from to progress	a transition, its ends as computed
#	W root	one current and not in effect, for the stacking context it makes
# A script's keyframes are in "\0kf".  Told in turn (moved): the
# animations an element's style names, when they are not those it had,
# and the properties a transition is given for whose values changed.

timed := 0;
wasstyled: ref Computed;	# the styles before the ones being made: what changes begin from
# where wasstyled's own arrays are changed into the new styles
# (nextstyles), what each node had in them before
Olds: adt {
	st, before, after, marker:	ref St;
};
olds: array of ref Olds;
oldset: list of int;	# the nodes olds has
oldkept := 0;	# they are being changed so
moves: list of (ref Doc, string);
ownstyle := 0;	# (what is styled now moves by its rules: shared with none)
playingseen := 0;	# animdecls had an animation with keyframes
anymotion := 0;	# 1: a style here has an animation or a transition; 2: a rule asks whether a control is valid
allnames: list of string;	# the properties transition-property: all is
selfstyle: Style;	# this module, for cssom
Seenst: adt {
	key:	string;
	st, made:	ref St;	# as changes had it, and what was made of that
	parent:	ref St;	# and what it was made of
	mds:	array of ref Md;
};
chparent: ref St;	# of the element changes looks at
seenafter: array of list of ref Seenst;	# this document's: by element and its pseudo-element, its style last without its transitions
seenanims: array of list of (string, string);	# this document's: by element and its pseudo-element, the animations last told of
Glide: adt {	# a transition's value where it is shown, and what it goes to
	key, pn, shown, dst: string;
};
Glides: adt {
	n:	int;
	l:	array of list of ref Glide;	# those of each element, by it
	got:	list of ref Glide;	# what an element was last given by one round it
	dirty:	list of string;	# custom properties that a transition took to or from what an attribute says: element and name
};
glides: ref Glides;	# this document's
seendocs: list of (ref Doc, array of list of (string, string), array of list of ref Seenst, ref Glides);
timeddoc: ref Doc;
wasasked: list of (int, ref St);	# elements' styles made since wasstyled, the last first
cssom: Cssom;
movparent: ref St;
movctx: ref Ctx;
movmds: array of ref Md;
movn: int;
norun: list of string;	# those changes began that the scripts refused, the last first
begunat: list of (string, list of string);	# the transitions begun that the scripts have not been told of
movacc: list of ref Md;	# what motioned last gave: the values that move

forgetolds()
{
	for(; oldset != nil; oldset = tl oldset)
		olds[hd oldset] = nil;
	oldkept = 0;
}

# n's styles in c about to be changed
keepold(c: ref Computed, n: int)
{
	if(oldkept && olds[n] == nil) {
		olds[n] = ref Olds(c.st[n], c.before[n], c.after[n], c.marker[n]);
		oldset = n :: oldset;
	}
}

# n's style, or its pseudo-element's, before the ones being made
wasof(n: int, pse: string): ref St
{
	if(wasstyled == nil || n >= len wasstyled.st)
		return nil;
	if(oldkept && olds[n] != nil) {
		o := olds[n];
		case pse {
		"::before" =>	return o.before;
		"::after" =>	return o.after;
		"::marker" =>	return o.marker;
		}
		return o.st;
	}
	case pse {
	"::before" =>	return wasstyled.before[n];
	"::after" =>	return wasstyled.after[n];
	"::marker" =>	return wasstyled.marker[n];
	}
	return wasstyled.st[n];
}

settimed(d: ref Doc, prev: ref Computed, asked: list of (int, ref St))
{
	forgetolds();
	wasasked = asked;
	timed = d != nil;
	timeddoc = d;
	wasstyled = prev;
	if(!timed)
		return;
	for(l := seendocs; l != nil; l = tl l)
		if((hd l).t0 == d) {
			(nil, seenanims, seenafter, glides) = hd l;
			return;
		}
	seenanims = array[251] of list of (string, string);
	seenafter = array[251] of list of ref Seenst;
	glides = ref Glides(0, array[251] of list of ref Glide, nil, nil);
	seendocs = (d, seenanims, seenafter, glides) :: seendocs;
}

moved(d: ref Doc): list of string
{
	r: list of string;
	left: list of (ref Doc, string);
	begunat = nil;
	for(; moves != nil; moves = tl moves)
		if((hd moves).t0 == d)
			r = (hd moves).t1 :: r;
		else
			left = hd moves :: left;
	moves = left;
	return r;
}

refused(d: ref Doc, n: int, what: string)
{
	if(what != "" && what[0] == '\u001e') {	# its animations, told of again when it is next styled
		for(sd := seendocs; sd != nil; sd = tl sd)
			if((hd sd).t0 == d) {
				h := n % len (hd sd).t1;
				kl: list of (string, string);
				for(al := (hd sd).t1[h]; al != nil; al = tl al)
					if((hd al).t0 != string n + what[1:])
						kl = hd al :: kl;
				(hd sd).t1[h] = kl;
			}
		return;
	}
	k := string n + what;
	l: list of string;
	i := 0;
	for(o := norun; o != nil && i++ < 50; o = tl o)
		if(hd o != k)
			l = hd o :: l;
	norun = k :: l;
	d.gen++;	# (what has been asked of it is asked again)
	dom->restyle(d, n);
}

# a document shown no more
unmoved(d: ref Doc)
{
	moved(d);
	l: list of (ref Doc, array of list of (string, string), array of list of ref Seenst, ref Glides);
	for(; seendocs != nil; seendocs = tl seendocs)
		if((hd seendocs).t0 != d)
			l = hd seendocs :: l;
	seendocs = l;
	ul: list of (ref Doc, string, ref St);
	for(; unders != nil; unders = tl unders)
		if((hd unders).t0 != d)
			ul = hd unders :: ul;
	unders = ul;
	(timeddoc, wasstyled, seenanims, seenafter, glides, timed) = (nil, nil, nil, nil, nil, 0);
	(movmds, movparent, movctx) = (nil, nil, nil);
}

motion(): int
{
	return anymotion;
}

starting(): int
{
	return anystart;
}

playing(): int
{
	p := playingseen;
	playingseen = 0;
	return p;
}

told(s: string)
{
	for(l := moves; l != nil; l = tl l)
		if((hd l).t0 == timeddoc && (hd l).t1 == s)
			return;
	moves = (timeddoc, s) :: moves;
}

sep(s, c: string): list of string
{
	l: list of string;
	from := 0;
	r: list of string;
	for(i := 0; i < len s; i++)
		if(s[i] == c[0]) {
			l = s[from:i] :: l;
			from = i + 1;
		}
	l = s[from:] :: l;
	for(; l != nil; l = tl l)
		r = hd l :: r;
	return r;
}

nthof(l: list of string, j: int): string
{
	for(; l != nil && j > 0; j--)
		l = tl l;
	if(l == nil)
		return "";
	return hd l;
}

# the styles animated elements have beneath their animations, the last styled first
unders: list of (ref Doc, string, ref St);

keepunder(d: ref Doc, key: string, st: ref St)
{
	l: list of (ref Doc, string, ref St);
	i := 0;
	for(o := unders; o != nil && i++ < 200; o = tl o)
		if((hd o).t0 != d || (hd o).t1 != key)
			l = hd o :: l;
	unders = nil;
	for(; l != nil; l = tl l)
		unders = hd l :: unders;
	unders = (d, key, ref *st) :: unders;
}

# n's value of pn beneath its animations; "" when that is not known
beneath(d: ref Doc, n: int, pse, pn: string): string
{
	for(l := unders; l != nil; l = tl l)
		if((hd l).t0 == d && (hd l).t1 == string n + pse)
			return textof((hd l).t2, pn);
	return "";
}

# the style of n (its pse), which is st without what moves it: with it,
# and what changed told
motioned(mds: array of ref Md, st: ref St, parent: ref St, ctx: ref Ctx, idx: ref Index, d: ref Doc, n: int, pse: string): ref St
{
	hasa := hast := 0;
	for(i := 0; i < len mds; i++) {
		nm := mds[i].decl.name;
		if(len nm < 9)
			continue;
		c := nm[0];
		if(c == '-' && prefix(nm, "-webkit-"))
			c = nm[8];
		if(c == 'a' && (prefix(nm, "animation") || prefix(nm, "-webkit-animation")))
			hasa = 1;
		else if(c == 't' && (prefix(nm, "transition") || prefix(nm, "-webkit-transition")))
			hast = 1;
	}
	fx := d.attr(n, "\u0000fx" + pse);
	if(hasa | hast)
		anymotion |= 1;
	if(hasa || hast && (wasstyled != nil || wasasked != nil || startmds != nil))	# (nothing goes gradually from no style)
		ownstyle = 1;
	# (a <use>'s copy moves as its element does, from its own values, and
	# is told of nowhere)
	key := string n + pse;
	ub: list of list of string;
	if(alone != 0) {
		for(bl := begunat; bl != nil; bl = tl bl)
			if((hd bl).t0 == key)
				ub = (hd bl).t1 :: ub;
		if(fx == nil && ub == nil)
			return st;
	}
	h := n % len seenanims;
	was := "";
	for(l := seenanims[h]; l != nil; l = tl l)
		if((hd l).t0 == key) {
			was = (hd l).t1;
			break;
		}
	if(!hasa && !hast && fx == nil && was == "")
		return st;
	if(cssom == nil)
		return st;
	(movmds, movparent, movctx, movn) = (mds, parent, ctx, n);
	movacc = nil;
	if(alone == 0 && hasa)
		keepunder(d, key, st);
	anims: list of ref Anim;
	if(hasa)
		anims = animations(mds, st);
	if(alone == 0 && (hasa || was != "")) {
		now := animtold(anims, mds, idx);
		if(now != was) {
			told("A" + key + "\u001e" + now);
			nl: list of (string, string);
			for(l = seenanims[h]; l != nil; l = tl l)
				if((hd l).t0 != key)
					nl = hd l :: nl;
			if(now != "")
				nl = (key, now) :: nl;
			seenanims[h] = nl;
		}
	}
	trs := ub;	# the transitions under way
	acc: list of ref Md;
	if(fx != nil) {
		kfs: list of (string, list of (real, array of ref Decl));
		if((kt := d.attr(n, "\u0000kf" + pse)) != nil) {
			sh := css->parse(kt);
			for(i = 0; sh != nil && i < len sh.rules; i++)
				pick r := sh.rules[i] {
				Other =>
					if(r.name == "keyframes" && (kf := keyframes(r.prelude, r.block)).t0 != nil)
						kfs = kf :: kfs;
				}
		}
		order := 0;
		for(rl := sep(fx, "\u001e"); rl != nil; rl = tl rl) {
			f := sep(hd rl, "\u001f");
			if(hd f == "T") {
				trs = tl f :: trs;
				continue;
			}
			if(hd f == "W") {
				animcurrent |= SCwillchange;
				if(nthof(f, 1) == "1")
					animcurrent |= SCroot;
				continue;
			}
			a: ref Anim;
			name := nthof(f, 1);
			for(al := anims; al != nil; al = tl al)
				if((hd al).name == name)
					a = ref *hd al;
			frames: list of (real, array of ref Decl);
			for(kl := kfs; kl != nil; kl = tl kl)
				if((hd kl).t0 == name)
					frames = (hd kl).t1;
			if(frames == nil && a != nil)
				frames = keyframesof(a, idx);
			if(a == nil)
				a = ref Anim(name, 0.0, 0.0, nil, 1.0, 0, 0, 0, 1, nil, 0, 0, nil, nil, nil);
			if(frames == nil)
				continue;
			p := 0.0;
			before := 0;
			comp, ease: string;
			if(hd f == "A") {
				frames = placed(frames, nil);
				p = real nthof(f, 2);
				before = nthof(f, 3) == "1";
				comp = nthof(f, 4);
				ease = nthof(f, 5);
			} else {
				a.script = 1;
				a.tline = css->tokenize(nthof(f, 2));
				a.range = css->tokenize(nthof(f, 3) + " " + nthof(f, 4));
				a.autodur = nthof(f, 7) == "auto";
				(a.dur, a.delay) = (real nthof(f, 7), real nthof(f, 8));
				if((c := nthof(f, 9)) == "infinite")
					a.count = -1.0;
				else
					a.count = real c;
				a.dir = animdir(nthof(f, 10));
				a.fill = animfill(nthof(f, 11));
				comp = nthof(f, 12);
				ease = nthof(f, 13);
				(ok, now) := tltime(a, frames, st, d, n, pse);
				frames = placed(frames, tloffs);
				if((hl := nthof(f, 5)) != "") {
					total := a.dur;
					if(a.count > 0.0)
						total *= a.count;
					(ok, now) = (1, real hl / 100.0 * (a.delay + total));
				}
				if(!ok)
					continue;
				if(real nthof(f, 6) < 0.0) {	# played backwards: ends that were left out are in, and the other way
					end := a.delay + a.dur*a.count;
					now = end - now - 1.0e-9*end;
					if(tlstart)
						now += 2.0e-9*end;
				}
				on: int;
				(on, p, before) = animsample(a, now);
				if(!on)
					continue;
			}
			if(ease != "")
				a.tf = css->tokenize(ease);
			else
				a.tf = css->tokenize("linear");
			props: list of string;
			for(fl := frames; fl != nil; fl = tl fl) {
				kd := (hd fl).t1;
				for(k := 0; k < len kd; k++) {
					case kd[k].name {
					"contain" or "interpolate-size" or "container" or "container-type" or "container-name" =>
						continue;	# not animatable (contain-animation-001)
					}
					if(prefix(kd[k].name, "animation") || prefix(kd[k].name, "transition"))
						continue;
					for(ll := longhands(kd[k].name, kfval(kd[k].val, st)); ll != nil; ll = tl ll)
						if(!strmember((hd ll).t0, props))
							props = (hd ll).t0 :: props;
				}
			}
			# (its variables first, as in animdecls)
			mst := st;
			nv := 0;
			for(vl := props; vl != nil; vl = tl vl)
				if(prefix(hd vl, "--"))
					nv++;
			if(nv > 0 && tl props != nil)
				mst = ref *st;
			else
				nv = 0;
			for(k1 := 0; k1 < nv && k1 < 4; k1++)
				for(vl = props; vl != nil; vl = tl vl)
					if(prefix(hd vl, "--") && (vv := movedvalue(a, frames, hd vl, p, before, comp, acc, mst)) != nil)
						mst.vars = varset(mst.vars, hd vl, vv);
			for(; props != nil; props = tl props) {
				v := movedvalue(a, frames, hd props, p, before, comp, acc, mst);
				if(v != nil)
					acc = ref Md(399, 0, order++, ref Decl(hd props, attrkept(key, hd props, v), 0, 1), 0) :: acc;
			}
		}
	}
	after := st;
	movacc = acc;
	if(acc != nil)
		after = recascade(acc);
	if(alone == 0 && (hast || trs != nil))
		chparent = parent;
		for(bg := changes(mds, after, st, d, n, pse, trs); bg != nil; bg = tl bg) {
			ot: list of list of string;
			for(; trs != nil; trs = tl trs)
				if(hd hd trs != hd hd bg)
					ot = hd trs :: ot;
			trs = hd bg :: ot;
			begunat = (key, hd bg) :: begunat;
		}
	if(alone == 0 && glides != nil && glides.n > 0)
		unglide(n, key);
	if(trs == nil)
		return after;
	tl0 := trs;
	# those a transition moves, but where an animation does
	all := acc;
	order := 0;
	for(; trs != nil; trs = tl trs) {
		f := hd trs;
		pn := nthof(f, 0);
		for(ml := acc; ml != nil; ml = tl ml)
			if((hd ml).decl.name == pn)
				break;
		if(ml != nil)
			continue;
		from := nthof(f, 1);
		if(alone != 0 && parent != nil && wasstyled != nil && (q := parentel(d, n)) > 0 && (qs := wasof(q, "")) != nil && textof(qs, pn) == from)
			from = textof(parent, pn);	# (what it inherited, there)
		v := mixed(pn, from, nthof(f, 2), real nthof(f, 3));
		if(v != nil)
			all = ref Md(Tglide, 0, order++, ref Decl(pn, attrkept(key, pn, v), 0, 1), 0) :: all;
	}
	movacc = all;
	r := recascade(all);
	if(alone == 0 && glides != nil && r != nil)
		for(; tl0 != nil; tl0 = tl tl0) {
			pn := nthof(hd tl0, 0);
			glides.l[n % len glides.l] = ref Glide(key, pn, textof(r, pn), nthof(hd tl0, 2)) :: glides.l[n % len glides.l];
			glides.n++;
		}
	return r;
}

unglide(n: int, key: string)
{
	h := n % len glides.l;
	l: list of ref Glide;
	for(o := glides.l[h]; o != nil; o = tl o)
		if((hd o).key == key)
			glides.n--;
		else
			l = hd o :: l;
	glides.l[h] = l;
}

# where v, what n's pn is by a transition of an element round it, goes
# to: its value in the after-change style (Transitions 1 §3); nil if by none
glidesto(d: ref Doc, n: int, pse, pn, v: string): string
{
	q := n;
	if(pse == "")
		q = parentel(d, n);
	for(; q > 0; q = parentel(d, q)) {
		key := string q;
		for(l := glides.l[q % len glides.l]; l != nil; l = tl l)
			if((hd l).key == key && (hd l).pn == pn) {
				if((hd l).shown == v)
					return (hd l).dst;
				return nil;
			}
	}
	return nil;
}

# the element's style with more declarations above the normal ones
recascade(more: list of ref Md): ref St
{
	n := len movmds + len more;
	a := array[n] of ref Md;
	a[0:] = movmds;
	j := len movmds;
	ctxs := 0;
	for(; more != nil; more = tl more) {
		case (hd more).decl.name {
		"opacity" or "filter" or "backdrop-filter" or "mix-blend-mode" or "clip-path" =>
			ctxs |= SCwillchange|SCroot;	# (in effect, as will-change says: Web Animations 1 §5.7)
		"transform" or "translate" or "rotate" or "scale" =>
			ctxs |= SCwillchange;
		}
		a[j++] = hd more;
	}
	l: list of ref Md;
	for(j = n - 1; j >= 0; j--)
		l = a[j] :: l;
	st := cascade(sortmd(l, n), movparent, movctx);
	st.ctx |= ctxs;
	return st;
}

# what a style names as animations, a record each (animate.js's setanims)
# a timing function said to the script that runs it: its numbers whole,
# where tostring gives six digits (0.233333 of a curve is 8.99999 of 9)
easetext(v: array of ref Tok): string
{
	x := nows(v);
	if(len x != 1 || x[0].kind != Kfunction || lower(x[0].s) != "cubic-bezier")
		return css->tostring(v);
	s := "";
	k := nows(x[0].kids);
	for(i := 0; i < len k; i++)
		case k[i].kind {
		Knumber =>	s += sys->sprint("%.15g", k[i].n);
		Kcomma =>	s += ", ";
		* =>	return css->tostring(v);
		}
	return "cubic-bezier(" + s + ")";
}

animtold(anims: list of ref Anim, mds: array of ref Md, idx: ref Index): string
{
	s := "";
	comps: list of array of ref Tok;
	for(i := 0; i < len mds; i++)
		if(mds[i].decl.name == "animation-composition")
			comps = commas(mds[i].decl.val);
		else if(mds[i].decl.name == "animation")
			comps = nil;
	j := 0;
	for(; anims != nil; anims = tl anims) {
		a := hd anims;
		(r0, r1) := ("normal", "normal");
		if(a.range != nil) {
			(b, e) := cutrange(a.range);
			(r0, r1) = (css->tostring(b), css->tostring(e));
		}
		tl0 := "auto";
		if(a.tline != nil)
			tl0 = css->tostring(a.tline);
		tf := "ease";
		if(a.tf != nil)
			tf = easetext(a.tf);
		dur := sys->sprint("%.17g", a.dur);
		if(a.autodur)
			dur = "auto";
		count := "infinite";
		if(a.count >= 0.0)
			count = sys->sprint("%.17g", a.count);
		comp := "";
		if(comps != nil)
			comp = lower(css->tostring(trim(nth1(comps, j))));
		if(s != "")
			s += "\u001e";
		s += a.name + "\u001f" + string keyframed(a, idx) + "\u001f" + dur + "\u001f" + sys->sprint("%.17g", a.delay) + "\u001f" + tf + "\u001f" +
			count + "\u001f" + (array[] of {"normal", "reverse", "alternate", "alternate-reverse"})[a.dir] + "\u001f" +
			(array[] of {"none", "backwards", "forwards", "both"})[a.fill] + "\u001f" + string a.paused + "\u001f" + tl0 + "\u001f" + r0 + "\u001f" + r1 + "\u001f" + comp + "\u001f" + a.trig;
		j++;
	}
	return s;
}

# a property's value as computed, in text that parses back to it: a
# transform as its functions, not their matrix
# what follows the string that begins before s[i], and its bracket
tailof(s: string, i: int): string
{
	while(i < len s && s[i] != '"')
		i++;
	if(i + 2 >= len s)
		return "";
	return s[i+2:];
}

textof(st: ref St, pn: string): string
{
	if(prefix(pn, "--"))
		{
			v := st.vars.get(pn);
			if(v == nil && (pr := propof(pn)) != nil)
				v = pr.init;	# (styled before it was registered)
			return css->tostring(trim(v));
		}
	if(pn == "transform")
		return tftext(st);
	if(pn == "appearance" && cssom->value(st, pn, 0, 0, 0) == "auto")
		return "none";	# (its initial value; a control's own is its element's)
	if(suffix(pn, "-width") && prefix(pn, "border-"))
		case textof(st, pn[0:len pn - 5] + "style") {
		"none" or "hidden" =>	return "0px";	# (its used value may not have been made of it yet)
		}
	if(st.sizesaid != nil && issize(pn)) {
		p := physsize(pn, st.wmode != WMhtb);
		for(sl := st.sizesaid; sl != nil; sl = tl sl)
			if((hd sl).t0 == p)
				return (hd sl).t1;
	}
	if(pn == "line-height" && st.lineheight.kind == Lnum)
		return sys->sprint("%.17g", st.lineheight.px);
	k := dpr * st.zoom;
	if(pn == "transform-origin")	# (its percentages, which the computed value has not)
		return tflen(st.tox, k) + " " + tflen(st.toy, k) + sys->sprint(" %.17gpx", st.toz / k);
	if(pn == "perspective-origin")
		return tflen(st.perspx, k) + " " + tflen(st.perspy, k);
	case pn {
	"color-scheme" or "forced-color-adjust" or "interactivity" or "dominant-baseline" or "hyphenate-limit-lines" or
	"alignment-baseline" or "baseline-source" or "scroll-axis-lock" or
	"mask-border-source" or "mask-border-slice" or "mask-border-width" or "mask-border-outset" or "mask-border-repeat" =>	return keptof(st, pn);
	"font-variant-ligatures" =>	return fvtext(FVlig, st.fvlig);
	"font-variant-numeric" =>	return fvtext(FVnum, st.fvnum);
	"zoom" =>	return sys->sprint("%.17g", st.zoomown);
	"font-variant-east-asian" =>	return fvtext(FVea, st.fvea);
	"font-variant-position" =>	return fvtext(FVpos, st.fvpos);
	"font-variant-alternates" =>
		va := "";
		for(al := st.fvalt; al != nil; al = tl al) {
			if(va != "")
				va += " ";
			va += (hd al).t0;
			if((hd al).t1 != "")
				va += "(" + (hd al).t1 + ")";
		}
		if(va == "")
			return "normal";
		return va;
	"font-synthesis-weight" or "font-synthesis-style" or "font-synthesis-small-caps" or "font-synthesis-position" =>
		bit := 1;
		case pn {
		"font-synthesis-style" =>	bit = 2;
		"font-synthesis-small-caps" =>	bit = 4;
		"font-synthesis-position" =>	bit = 8;
		}
		if(st.synth & bit)
			return "auto";
		return "none";
	"contain-intrinsic-size" =>
		return textof(st, "contain-intrinsic-width") + " " + textof(st, "contain-intrinsic-height");
	"widows" =>	return string st.widows;
	"orphans" =>	return string st.orphans;
	"caret-color" =>
		if(st.caret == Ccurrent && st.carett == nil)
			return "auto";
	"font-size-adjust" =>
		if(st.fsadjkind < 0)
			return "none";
		s := (array[] of {"", "cap-height ", "ch-width ", "ic-width ", "ic-height "})[st.fsadjkind];
		if(st.fsadj < 0.0)
			return s + "from-font";
		return s + sys->sprint("%.17g", st.fsadj);
	}
	if(selfstyle == nil)
		selfstyle = load Style "$self";
	cssom->init(selfstyle, css, dpr * st.zoom);
	t := cssom->value(st, pn, 0, 0, 0);
	sh := st.clip;
	if(pn == "offset-path") {
		sh = nil;
		if(st.motion != nil)
			sh = st.motion.path;
	} else if(pn == "shape-outside")
		sh = st.shapeout;
	if((pn == "clip-path" || pn == "offset-path" || pn == "shape-outside") && sh != nil && sh.kind == SHpath)
		# (its commands as said: one by an amount goes with one by an
		# amount, clip-path-shape-interpolation-003)
		for(i := 0; i < len t; i++)
			if(t[i] == '"')
				return t[0:i+1] + sh.d + "\")" + tailof(t, i+1);
	if(t == "") {
		# (what only an svg's drawing reads)
		for(l := st.svgp; l != nil; l = tl l)
			if((hd l).t0 == pn) {
				pv := (hd l).t1;
				case pn {
				"cx" or "cy" or "r" or "rx" or "ry" or "x" or "y" or "stroke-width" or "stroke-dashoffset" =>
					if(numend(pv, 0) == len pv)
						pv += "px";
				}
				return pv;
			}
		case pn {
		"clip-rule" or "fill-rule" =>	return "nonzero";
		"color-interpolation" =>	return "srgb";
		"color-interpolation-filters" =>	return "linearrgb";
		"shape-rendering" or "text-rendering" or "color-rendering" or "dominant-baseline" =>	return "auto";
		"text-anchor" =>	return "start";
		"stroke-linecap" =>	return "butt";
		"stroke-linejoin" =>	return "miter";
		"vector-effect" =>	return "none";
		}
	}
	return t;
}

tflen(l: Len, k: real): string
{
	if(l.kind != Lpx)
		return "0px";
	if(l.pct == 0.0)
		return sys->sprint("%.17gpx", l.px / k);
	return sys->sprint("calc(%.17g%% + %.17gpx)", l.pct, l.px / k);
}

tftext(st: ref St): string
{
	a := st.tfown;
	if(len a == 0)
		return "none";
	k := dpr * st.zoom;
	s := "";
	for(i := 0; i < len a; i++) {
		t := a[i];
		if(i > 0)
			s += " ";
		case t.kind {
		TFtranslate =>
			z := 0.0;
			if(len t.v > 0)
				z = t.v[0];
			if(z == 0.0)
				s += "translate(" + tflen(t.x, k) + ", " + tflen(t.y, k) + ")";
			else
				s += "translate3d(" + tflen(t.x, k) + ", " + tflen(t.y, k) + sys->sprint(", %.17gpx)", z / k);
		TFrotate =>
			s += sys->sprint("rotate(%.17grad)", t.v[0]);
		TFscale =>
			if(len t.v > 2)
				s += sys->sprint("scale3d(%.17g, %.17g, %.17g)", t.v[0], t.v[1], t.v[2]);
			else
				s += sys->sprint("scale(%.17g, %.17g)", t.v[0], t.v[1]);
		TFskew =>
			if(len t.v == 3 && t.v[2] != 0.0)
				s += sys->sprint("skewy(%.17grad)", t.v[1]);
			else if(len t.v == 3)
				s += sys->sprint("skewx(%.17grad)", t.v[0]);
			else
				s += sys->sprint("skew(%.17grad, %.17grad)", t.v[0], t.v[1]);
		TFrotate3d =>
			s += sys->sprint("rotate3d(%.17g, %.17g, %.17g, %.17grad)", t.v[0], t.v[1], t.v[2], t.v[3]);
		TFmatrix =>
			s += sys->sprint("matrix(%.17g, %.17g, %.17g, %.17g, %.17g, %.17g)", t.v[0], t.v[1], t.v[2], t.v[3], t.v[4] / k, t.v[5] / k);
		TFpersp =>
			if(t.v[0] == 0.0)
				s += "perspective(none)";
			else
				s += sys->sprint("perspective(%.17gpx)", t.v[0] / k);
		* =>
			cssom->init(load Style "$self", css, k);
			return cssom->value(st, "transform", 0, 0, 0);
		}
	}
	return s;
}

# v, a value of pn, as computed on the element: a wide keyword or a
# word for a length says what it is
settled(pn: string, v: array of ref Tok, acc: list of ref Md): array of ref Tok
{
	t := textof(recascade(ref Md(399, 0, 16r3fffffff, ref Decl(pn, v, 0, 1), 0) :: acc), pn);
	if(t == "")
		return v;
	r := css->tokenize(t);
	if((b := ident(r)) != nil && ident(v) != b && iswide(v) == nil &&
	   t == textof(recascade(ref Md(399, 0, 16r3fffffff, ref Decl(pn, css->tokenize("initial"), 0, 1), 0) :: acc), pn))
		return v;	# (a property the engine does nothing with has its initial value whatever is said)
	return r;
}

# whether v holds words: what it comes to is not for interpolation to say
worded(v: array of ref Tok): int
{
	for(i := 0; i < len v; i++)
		if(v[i].kind == Kident)
			return 1;
		else if(v[i].kind == Kdimension && lower(v[i].s) != "px" && lower(v[i].s) != "deg")
			return 1;
		else if(v[i].kind == Kfunction && v[i].s != "var" && v[i].s != "url" && !iscolorv(v[i:i+1]) && worded(v[i].kids))
			return 1;
	return 0;
}

# a value between two, each computed
mixed(pn, a, b: string, q: real): array of ref Tok
{
	(x, y) := (css->tokenize(a), css->tokenize(b));
	if(x == nil)
		x = array[0] of ref Tok;
	if(y == nil)
		y = array[0] of ref Tok;
	return interprop(pn, x, y, q);
}

# whether pn going from x to y is at either end what it is between them,
# and not as that end was written: none as the nothing it is, a length to
# a percentage as the sum of both
asmixed(pn: string, x, y: array of ref Tok): int
{
	case pn {
	"background-size" or "background-position" or "background-position-x" or "background-position-y" =>
		if(len splitcommas(x) != len splitcommas(y))
			return 1;	# (as many as both repeated give, at the ends too)
		if(pn != "background-size")
			return css->tostring(x) != css->tostring(y);	# (keywords and edges as the sums they are)
	}
	if(css->tostring(x) == css->tostring(y))
		return 0;
	case pn {
	"aspect-ratio" =>
		(a0, r0) := ratioof(nows(x));
		(a1, r1) := ratioof(nows(y));
		return a0 == a1 && r0 > 0.0 && r1 > 0.0;
	"column-rule-width" or "row-rule-width" or "column-rule-color" or "row-rule-color" or "text-decoration-inset" or "vertical-align" or
	"transform" or "rotate" or "scale" or "translate" or "box-shadow" or "text-shadow" or "filter" or "backdrop-filter" =>
		return 1;
	}
	if(issize(pn))
		return iscalcsize(x) || iscalcsize(y);
	if(pn == "grid-template-columns" || pn == "grid-template-rows")
		return mixtracks(nows(x), nows(y), 0.25, 0) != nil && hasmix(nows(x), nows(y));
	(a, b) := (nows(x), nows(y));
	if(len a == 1 && len b == 1 && iscolorv(a) && iscolorv(b) && (!legacycolor(a) || !legacycolor(b)) && ident(a) != "currentcolor" && ident(b) != "currentcolor")
		return 1;	# (in oklab, at its ends too)
	if(pn == "stroke-dasharray" || pn == "border-shape")
		return len a != len b && ident(a) == nil && ident(b) == nil;
	if(len a != len b)
		return 0;
	if(pn == "clip-path" || pn == "shape-outside" || pn == "offset-path") {
		if(!lenradii(a) || !lenradii(b) || iscolorv(a))
			return 0;
		(s, t) := (nestmix(a), nestmix(b));
		return s != t && interprop(pn, x, y, 0.25) != nil && css->tostring(trim(interprop(pn, x, y, 0.25))) != css->tostring(trim(x));
	}
	for(i := 0; i < len a; i++)
		if(lengthish(a[i]) && lengthish(b[i]) && a[i].kind != b[i].kind && a[i].kind != Kfunction && b[i].kind != Kfunction)
			return 1;
	return 0;
}

# whether tracks x and y have a length at one place and a percentage at the other
hasmix(x, y: array of ref Tok): int
{
	for(i := 0; i < len x && i < len y; i++)
		if(lengthish(x[i]) && lengthish(y[i]) && x[i].kind != y[i].kind)
			return 1;
	return 0;
}

# Grid 2 §7.2.6: track lists as long as each other mix track by track,
# the names of lines from the nearer; nil for two that do not
Tracksum: con -1e30;	# b's tracks each added to a's, in place of mixed

mixtracks(a, b: array of ref Tok, q: real, inside: int): array of ref Tok
{
	near := a;
	if(q >= 0.5 || q == Tracksum)
		near = b;
	(ta, tb) := (tracks(a), tracks(b));
	if(len ta != len tb || len ta == 0)
		return nil;
	r: list of ref Tok;
	n := 0;
	for(i := 0; i < len near; i++) {
		t := near[i];
		if(t.kind != Kblock && !(inside && t.kind == Kcomma)) {
			t = mixtrack(ta[n], tb[n], q);
			n++;
			if(t == nil)
				return nil;
		}
		r = t :: r;
	}
	v := array[len near] of ref Tok;
	for(i = len v - 1; i >= 0; i--) {
		v[i] = hd r;
		r = tl r;
	}
	return spaced(v);
}

tracks(v: array of ref Tok): array of ref Tok
{
	n := 0;
	r := array[len v] of ref Tok;
	for(i := 0; i < len v; i++)
		if(v[i].kind != Kblock && v[i].kind != Kcomma)
			r[n++] = v[i];
	return r[0:n];
}

mixtrack(x, y: ref Tok, q: real): ref Tok
{
	near := x;
	if(q >= 0.5 || q == Tracksum)
		near = y;
	if(q == Tracksum && x.kind != Kfunction) {
		fr := int (x.kind == Kdimension && lower(x.s) == "fr") + int (y.kind == Kdimension && lower(y.s) == "fr");
		if(fr == 2 || fr == 0 && lengthish(x) && lengthish(y))
			if((s := add1(x, y)) != nil)
				return s;
		return y;
	}
	if(x.kind == Kdimension && y.kind == Kdimension && lower(x.s) == "fr" && lower(y.s) == "fr" || lengthish(x) && lengthish(y)) {
		t := interp1(x, y, q);
		if(t != nil && (t.kind == Kdimension || t.kind == Kpercent) && t.n < 0.0)
			t = ref Tok(t.kind, t.s, 0.0, 0, nil, nil);
		return t;
	}
	if(x.kind == Kident && (x.s == "none" || x.s == "subgrid") || y.kind == Kident && (y.s == "none" || y.s == "subgrid"))
		return nil;
	if(x.kind == Kfunction && y.kind == Kfunction && x.s == y.s)
		case x.s {
		"fit-content" or "minmax" =>
			k := mixtracks(nows(x.kids), nows(y.kids), q, 1);
			if(k == nil)
				return nil;
			return ref Tok(Kfunction, x.s, 0.0, 0, k, nil);
		"repeat" =>
			(k, l) := (nows(x.kids), nows(y.kids));
			if(len k < 3 || len l < 3 || k[0].kind == Kident || k[0].kind != l[0].kind || k[0].s != l[0].s || k[0].n != l[0].n)
				return nil;
			m := mixtracks(k[2:], l[2:], q, 0);
			if(m == nil)
				return nil;
			o := array[len m + 3] of ref Tok;
			o[0:] = k[0:2];
			o[2] = ref Tok(Kws, " ", 0.0, 0, nil, nil);
			o[3:] = m;
			return ref Tok(Kfunction, x.s, 0.0, 0, o, nil);
		}
	else if(x.kind == Kfunction && x.s == "repeat" || y.kind == Kfunction && y.s == "repeat")
		return nil;
	return near;
}

# size pn as width, height or their bounds; v: in a vertical block
# a longhand by the flow, as the one it is in st's writing mode
inflow(pn: string, st: ref St): string
{
	if(!flowrelative(pn) || shorthand(pn) != nil)
		return pn;
	(wm, rtl) := (aliaswm, aliasrtl);
	(aliaswm, aliasrtl) = (st.wmode, st.dirrtl);
	pn = alias(pn);
	(aliaswm, aliasrtl) = (wm, rtl);
	return pn;
}

physsize(pn: string, v: int): string
{
	p := "";
	b := pn;
	if(prefix(pn, "min-") || prefix(pn, "max-"))
		(p, b) = (pn[0:4], pn[4:]);
	case b {
	"inline-size" =>
		if(v)
			return p + "height";
		return p + "width";
	"block-size" =>
		if(v)
			return p + "width";
		return p + "height";
	}
	return pn;
}

issize(pn: string): int
{
	case pn {
	"width" or "height" or "min-width" or "min-height" or "max-width" or "max-height" or "flex-basis" or
	"inline-size" or "block-size" or "min-inline-size" or "min-block-size" or "max-inline-size" or "max-block-size" =>
		return 1;
	}
	return 0;
}

# a size s that is a keyword, going to or from o, as a calc-size() of it
# (interpolate-size: allow-keywords, Values 5 §8.5)
kwcalc(s, o: string): string
{
	case s {
	"auto" or "min-content" or "max-content" or "fit-content" or "stretch" =>
		v := trim(css->tokenize(o));
		if(len v == 1 && (lengthish(v[0]) || iscalcsize(v)))
			return "calc-size(" + s + ", size)";
	}
	return s;
}

iscalcsize(v: array of ref Tok): int
{
	v = trim(v);
	return len v == 1 && v[0].kind == Kfunction && lower(v[0].s) == "calc-size";
}

# sizes, one of them calc-size() (Values 5 §8.4): of the basis both have,
# or the one that has one, the calculations by their parts
mixsizes(a, b: array of ref Tok, q: real): array of ref Tok
{
	(ba, ea) := sizeparts(a, b);
	(bb, eb) := sizeparts(b, a);
	if(ea == nil || eb == nil)
		return nil;
	if(ba == "any")
		ba = bb;
	else if(bb != "any" && bb != ba)
		return nil;
	return trim(css->tokenize(sys->sprint("calc-size(%s, (%s) * %.17g + (%s) * %.17g)", ba, ea, 1.0 - q, eb, q)));
}

# how many times calc-size() v has its innermost basis, each put in place
# of the size of the one round it
sizeuses(v: array of ref Tok): real
{
	n := 1.0;
	for(v = trim(v); iscalcsize(v); v = trim(hd splitcommas(v[0].kids))) {
		l := splitcommas(v[0].kids);
		if(len l != 2)
			break;
		n *= real sizewords(hd tl l);
	}
	return n;
}

sizewords(v: array of ref Tok): int
{
	n := 0;
	for(i := 0; i < len v; i++)
		if(v[i].kind == Kident && lower(v[i].s) == "size")
			n++;
		else if(v[i].kids != nil)
			n += sizewords(v[i].kids);
	return n;
}

sizeparts(v, other: array of ref Tok): (string, string)
{
	v = trim(v);
	if(iscalcsize(v)) {
		l := splitcommas(v[0].kids);
		if(len l != 2)
			return (nil, nil);
		b := trim(hd l);
		e := trim(hd tl l);
		if(sizeuses(v) > 65536.0)
			return (nil, nil);	# (too much of it to put in place of size: calc-size-interpolation-expansion)
		if(len b == 1 && b[0].kind != Kident) {
			(s, x) := sizeparts(b, b);
			if(x == nil)
				return (nil, nil);
			if(s == "any" && haspct(b))
				s = "0%";	# (not any: nothing between it and a keyword's)
			e = sizeby(e, css->tokenize(x));
			if(s != "any" && s != "0%")
				e = linsize(e, movctx);
			else if(movctx != nil) {
				(ok, y) := length(array[] of {ref Tok(Kfunction, "calc", 0.0, 0, e, nil)}, movctx);
				if(ok && y.kind == Lpx && y.pct == 0.0 && s == "any")
					return (s, sys->sprint("%.17gpx", y.px));
				if(ok && y.kind == Lpx)
					return (s, sys->sprint("%.17gpx + %.17g%%", y.px, y.pct));
			}
			r := css->tostring(e);
			if(len r > 4096)
				return (nil, nil);	# (each level inside another can double it)
			return (s, r);
		}
		return (css->tostring(b), css->tostring(e));
	}
	if(len v != 1)
		return (nil, nil);
	if(lengthish(v[0]))
		return ("any", css->tostring(v));
	if(v[0].kind == Kident && iscalcsize(other))
		return (lower(v[0].s), "size");
	return (nil, nil);
}

# whether two values of pn have others between them: 1, or 0; -1 for a
# property that does not change by degrees or at all
mixes(pn, a, b: string): int
{
	if(prefix(pn, "--") && a == "" && b == "")	# (whether it is inherited)
		return (ip := propof(pn)) == nil || ip.inherits;
	if(prefix(pn, "animation") || prefix(pn, "transition") || pn == "contain" || pn == "interpolate-size" || prefix(pn, "container"))
		return -1;
	if(issize(pn) && (iscalcsize(css->tokenize(a)) || iscalcsize(css->tokenize(b))))
		return mixed(pn, a, b, 0.25) != nil && mixsizes(css->tokenize(a), css->tokenize(b), 0.25) != nil;
	if(prefix(pn, "--") && ((pr := propof(pn)) == nil || pr.syntax == "*" || !samecount(pr.syntax, css->tokenize(a), css->tokenize(b))))
		return 0;
	x := mixed(pn, a, b, 0.25);
	y := mixed(pn, a, b, 0.75);
	if(x == nil || y == nil)
		return 0;
	(s, t) := (css->tostring(trim(x)), css->tostring(trim(y)));
	(sa, sb) := (css->tostring(trim(css->tokenize(a))), css->tostring(trim(css->tokenize(b))));
	if((pn == "grid-template-columns" || pn == "grid-template-rows") && mixtracks(nows(css->tokenize(a)), nows(css->tokenize(b)), 0.25, 0) != nil)
		return 1;	# (track by track, those that do not mix from one to the other half way)
	if(s == sa && t == sb || s == sb && t == sb || s == sa && t == sa)
		return pn == "visibility" && (sa == "visible" || sb == "visible");
	return 1;
}

# The value of pn at progress p of a's keyframes (animvalue, with
# each end as computed, and what is under it what acc makes it)
movedvalue(a: ref Anim, frames: list of (real, array of ref Decl), pn: string, p: real, before: int, comp: string, acc: list of ref Md, st: ref St): array of ref Tok
{
	n := 0;
	for(fl := frames; fl != nil; fl = tl fl)
		n++;
	offs := array[n+2] of real;
	vals := array[n+2] of array of ref Tok;
	tfs := array[n+2] of array of ref Tok;
	under: array of ref Tok;
	added := 0;
	n = 0;
	# by offset, in source order among equal ones (a style sheet's
	# later wins; a script's are each its own)
	for(fl = frames; fl != nil; fl = tl fl) {
		(o, kd) := hd fl;
		v := kfprop(kd, pn, st);
		if(v == nil)
			continue;
		case iswide(v) {
		"revert" =>	# (past the author's, attributes' widths too)
			v = underneath(pn, ref Md(399, 0, 16r3fffffff, ref Decl(pn, v, 0, 1), 0) :: acc, st);
		"revert-layer" =>
			v = underneath(pn, acc, st);
		}
		ac := comp;
		for(k := 0; k < len kd; k++)
			if(kd[k].name == "animation-composition")
				ac = lower(css->tostring(trim(kd[k].val)));
		if(ac != "" && ac != "replace") {
			added = 1;
			if(under == nil)
				under = underneath(pn, acc, st);
			if(worded(v))
				v = settled(pn, v, acc);
			if(st.kwsizes && issize(pn)) {
				(su, sv) := (css->tostring(trim(under)), css->tostring(trim(v)));
				v = combined(pn, css->tokenize(kwcalc(su, sv)), css->tokenize(kwcalc(sv, su)), ac);
			} else
				v = taintedby(combined(pn, under, v, ac), under, v);
		}
		j := n;
		while(j > 0 && offs[j-1] > o) {
			(offs[j], vals[j], tfs[j]) = (offs[j-1], vals[j-1], tfs[j-1]);
			j--;
		}
		if(j > 0 && offs[j-1] == o && !a.script) {
			vals[j-1] = v;
			if((t := kftf(kd)) != nil)
				tfs[j-1] = t;
			for(m := j; m < n; m++)
				(offs[m], vals[m], tfs[m]) = (offs[m+1], vals[m+1], tfs[m+1]);
			continue;
		}
		(offs[j], vals[j], tfs[j]) = (o, v, kftf(kd));
		n++;
	}
	if(n == 0)
		return nil;
	if(offs[0] > 0.0) {
		for(j := n; j > 0; j--)
			(offs[j], vals[j], tfs[j]) = (offs[j-1], vals[j-1], tfs[j-1]);
		(offs[0], vals[0], tfs[0]) = (0.0, underneath(pn, acc, st), nil);
		n++;
	}
	if(offs[n-1] < 1.0) {
		(offs[n], vals[n], tfs[n]) = (1.0, underneath(pn, acc, st), nil);
		n++;
	}
	if(n == 1)
		return summed(pn, vals[0], added);
	# (before the first, the first of those at 0; past the last, the last of those at 1)
	i := 0;
	if(p < 0.0 && offs[1] == 0.0)
		return summed(pn, vals[0], added);
	while(i < n-2 && p >= offs[i+1])
		i++;
	if(p >= 1.0 && offs[n-1] == 1.0) {
		if(offs[n-2] == 1.0)
			return summed(pn, vals[n-1], added);
		i = n-2;
	}
	(o0, o1) := (offs[i], offs[i+1]);
	q := 0.0;
	if(o1 > o0)
		q = (p - o0) / (o1 - o0);
	tf := tfs[i];
	if(tf == nil)
		tf = a.tf;
	q = easing(tf, q, before);
	(x, y) := (vals[i], vals[i+1]);
	if(x == nil || y == nil)
		return nil;
	if(pn == "d" && (ident(x) == "none") != (ident(y) == "none") && iswide(x) == nil && iswide(y) == nil) {
		if(q < 0.5)	# (no path is part way to none: d-interpolation-discrete)
			return summed(pn, x, added);
		return summed(pn, y, added);
	}
	# (where one is a calc-size() the ends are of the basis the two share:
	# calc-size-height-interpolation)
	ends := (q == 0.0 || q == 1.0) && !(issize(pn) && (st.kwsizes || iscalcsize(x) != iscalcsize(y)));
	if(ends && iswide(x) == nil && iswide(y) == nil && !asmixed(pn, x, y)) {
		if(pn == "d" && (dl := interplist(x, y, q)) != nil)
			return dl;	# (as what is mixed is said, from the origin)
		if(q == 0.0)
			return summed(pn, x, added);
		return summed(pn, y, added);
	}
	if(q != 0.0 && q != 1.0 && (namesinf(x) || namesinf(y)) && (fv := infmix(x, y, q)) != nil)
		return fv;
	(x0, y0) := (x, y);
	if(worded(x) || worded(y) || iswide(x) != nil || iswide(y) != nil) {
		if((pn != "transform" || iswide(x) != nil) && !(issize(pn) && iscalcsize(x)))
			x = settled(pn, x, acc);
		if((pn != "transform" || iswide(y) != nil) && !(issize(pn) && iscalcsize(y)))
			y = settled(pn, y, acc);
	}
	if(ends && !asmixed(pn, x, y)) {
		if(q == 0.0)
			return summed(pn, x0, added);
		return summed(pn, y0, added);
	}
	if(st.kwsizes && issize(pn)) {
		(s, t) := (css->tostring(trim(x)), css->tostring(trim(y)));
		(u, v) := (css->tokenize(kwcalc(s, t)), css->tokenize(kwcalc(t, s)));
		if(iscalcsize(u) || iscalcsize(v))
			if((r := mixsizes(u, v, q)) != nil)
				return r;
	}
	return interprop(pn, x, y, q);
}

summed(pn: string, v: array of ref Tok, added: int): array of ref Tok
{
	if(added && v != nil && iswide(v) == nil)
		return inrange(pn, v);
	return v;
}

# whether pn, a custom property, has in st what came of an attribute
attrmade(st: ref St, pn: string): int
{
	return prefix(pn, "--") && st.vars != nil && tainted(st.vars.get(pn));
}

# v, what element key's custom property pn moves through, marked as an
# attribute's where either end was made of one: a transition's ends are
# kept as text, which says nothing of it (Values 5 7.7.1)
attrkept(key, pn: string, v: array of ref Tok): array of ref Tok
{
	if(prefix(pn, "--") && glides != nil && strmember(key + " " + pn, glides.dirty))
		return tainting(v);
	return v;
}

# what pn is without this animation: the ones below it, or the cascade
underneath(pn: string, acc: list of ref Md, st: ref St): array of ref Tok
{
	for(l := acc; l != nil; l = tl l)
		if((hd l).decl.name == pn)
			return (hd l).decl.val;
	t := textof(st, pn);
	if(t == "" && pn == "font-width")
		t = textof(st, "font-stretch");
	if(t == "" && movmds != nil)
		return underlying(movmds, pn, st);	# (one kept nowhere)
	u := css->tokenize(t);
	if(attrmade(st, pn))
		return tainting(u);	# (of an attribute still: no address is made of it)
	return u;
}

# v added to or accumulated on u
combined(pn: string, u, v: array of ref Tok, how: string): array of ref Tok
{
	if(how == "accumulate") {
		# where the two are of one kind, their sum (Web Animations 1 §5.8.2)
		case pn {
		"transform" or "filter" or "backdrop-filter" =>
			if(u == nil || iswide(u) != nil || iswide(v) != nil || ident(u) == "none" || ident(v) == "none")
				break;
			if(pn == "transform")
				return piledtransforms(nows(u), nows(v));
			return piledfilters(nows(u), nows(v));
		"box-shadow" or "text-shadow" =>
			if((r := piledshadows(pn, u, v)) != nil)
				return r;
		"scale" =>
			if(iswide(u) != nil || iswide(v) != nil || ident(u) == "none" || ident(v) == "none")
				break;
			one := num1(1.0);
			(x, y) := (filled(numbers(nows(u)), 3, one), filled(numbers(nows(v)), 3, one));
			s := "";
			for(i := 0; i < 3; i++) {
				if(x[i].kind != Knumber || y[i].kind != Knumber)
					return v;
				s += sys->sprint(" %.17g", x[i].n + y[i].n - 1.0);
			}
			return trim(css->tokenize(s));
		}
	}
	if(prefix(pn, "--") && (pr := propof(pn)) != nil && pr.syntax == "<transform-list>")
		pn = "transform";
	return addto(pn, u, v);
}

# shadows accumulated: each on the one in its place, nil where one of
# them is inset and the other not
piledshadows(pn: string, a, b: array of ref Tok): array of ref Tok
{
	(x, y) := (commas(a), commas(b));
	if(a == nil || iswide(a) != nil || iswide(b) != nil || ident(a) == "none" || ident(b) == "none")
		return nil;
	r: array of ref Tok;
	for(; x != nil || y != nil; ) {
		one: array of ref Tok;
		if(x != nil && y != nil) {
			(ok0, i0, c0, l0) := shadowparts(hd x);
			(ok1, i1, c1, l1) := shadowparts(hd y);
			if(!ok0 || !ok1 || i0 != i1)
				return nil;
			c := add1(c0, c1);
			if(c == nil)
				c = c1;
			n := 4;
			if(pn == "text-shadow")
				n = 3;
			w := array[n+1] of ref Tok;
			w[0] = c;
			for(i := 0; i < n; i++)
				if((w[i+1] = add1(l0[i], l1[i])) == nil)
					return nil;
			one = spaced(w);
			if(i0)
				one = join2(one, css->tokenize(" inset"));
			(x, y) = (tl x, tl y);
		} else if(x != nil) {
			one = trim(hd x);
			x = tl x;
		} else {
			one = trim(hd y);
			y = tl y;
		}
		if(r != nil)
			one = join2(css->tokenize(", "), one);
		r = join2(r, one);
	}
	return r;
}

# whether a and b, of a syntax that is a list, are of as many items: of
# others there is nothing between them
samecount(syntax: string, a, b: array of ref Tok): int
{
	for(i := 0; i < len syntax; i++)
		case syntax[i] {
		'#' =>
			if(len splitcommas(a) != len splitcommas(b))
				return 0;
		'+' =>
			if(nitems(a) != nitems(b))
				return 0;
		}
	return 1;
}

nitems(v: array of ref Tok): int
{
	v = trim(v);
	n := 1;
	for(i := 0; i < len v; i++)
		if(v[i].kind == Kws)
			n++;
	return n;
}

# the properties whose values changed and that a transition is given
# for, told; and the transitions no longer given
changes(mds: array of ref Md, after, st: ref St, d: ref Doc, n: int, pse: string, trs: list of list of string): list of list of string
{
	begun: list of list of string;	# those that begin now: property, from, to, how far
	(props, durs, tfs, delays) := transitions(mds, st);
	key := string n + pse;
	for(l := trs; l != nil; l = tl l)
		if(transof(props, hd hd l) < 0)
			told("C" + key + "\u001e" + hd hd l);
	some := 0;
	for(j := 0; j < len props && !some; j++)
		some = seconds(trim(nth1(durs, j))) > 0.0 || seconds(trim(nth1(delays, j))) > 0.0;
	if(!some && trs == nil || wasstyled == nil && wasasked == nil && startmds == nil)
		return begun;
	was: ref St;
	case pse {
	"::before" or "::after" or "::marker" =>
		if(wasstyled == nil && startmds == nil)
			return begun;
	"" =>	;
	* =>	return begun;
	}
	was = wasof(n, pse);
	if(pse == "")
		for(ql := wasasked; ql != nil; ql = tl ql)
			if((hd ql).t0 == n) {
				was = (hd ql).t1;
				break;
			}
	if(startmds != nil && some && after.display != Dnone && (was == nil || was.display == Dnone)) {
		# shown for the first time: it goes from the style it has with
		# its @starting-style rules (Transitions 2 3.3)
		sl := startmds;
		startmds = nil;
		nm := len sl;
		for(j = 0; j < len mds; j++) {
			sl = mds[j] :: sl;
			nm++;
		}
		saved := *movctx;
		was = cascade(sortmd(sl, nm), chparent, movctx);
		*movctx = saved;
		curmds = mds;
		if(after.display == Dblock && d != nil && n > 0 && d.nodes[n].tag == Dom->Tlegend && d.nodes[n].ns == Dom->HTML)
			was = blockified(was);	# (a legend is one whatever its rules say: starting-style-adjustment)
	}
	if(was == nil || was == after || was.display == Dnone && after.display != Dnone)
		return begun;
	props1 := props;
	h := n % len seenafter;
	last, lastst: ref St;	# as it was here, and what was made of that
	al: list of ref Seenst;
	for(sl := seenafter[h]; sl != nil; sl = tl sl)
		if((hd sl).key == key) {
			last = (hd sl).st;
			if((hd sl).parent == chparent && samedecls((hd sl).mds, mds))
				lastst = (hd sl).made;
		} else
			al = hd sl :: al;
	seenafter[h] = ref Seenst(key, ref *after, after, chparent, mds) :: al;	# (as it is here: it is changed after, as one out of the flow is made a block)
	cands: list of string;
	all := 0;
	if(!differ(was, after) && !unseen(was) && !unseen(after) || (trs != nil || lastst != nil && was == lastst) && last != nil && !differ(last, after) && samevars(last.vars, after.vars))
		props1 = nil;	# (nothing has changed, but where one under way may have got to)
	for(pl := props1; pl != nil; pl = tl pl) {
		pn := ident(hd pl);
		if(pn == nil || pn == "none")
			continue;
		if(pn == "all") {
			if(cssom == nil)
				return begun;
			if(allnames == nil) {
				nm := cssom->names();
				allnames = "text-decoration-inset" :: "-webkit-text-fill-color" :: "-webkit-text-stroke-color" :: "-webkit-text-stroke-width" :: "baseline-shift" ::
					"fill-opacity" :: "stroke-opacity" :: "stroke-width" :: "stroke-linecap" :: "stroke-linejoin" :: "stroke-miterlimit" :: "stroke-dasharray" ::
					"stroke-dashoffset" :: "stop-color" :: "stop-opacity" :: "flood-color" :: "flood-opacity" :: "lighting-color" :: "paint-order" :: "text-anchor" ::
					"vector-effect" :: "cx" :: "cy" :: "r" :: "rx" :: "ry" :: "x" :: "y" :: "d" ::
					"color-scheme" :: "forced-color-adjust" :: "interactivity" :: "dominant-baseline" :: "hyphenate-limit-lines" ::
					"mask-border-source" :: "mask-border-slice" :: "mask-border-width" :: "mask-border-outset" :: "mask-border-repeat" ::
					"alignment-baseline" :: "baseline-source" :: "scroll-axis-lock" :: "zoom" :: "font-variant-caps" :: "corner-top-left-shape" :: "corner-top-right-shape" :: "corner-bottom-right-shape" :: "corner-bottom-left-shape" :: "font-variant-ligatures" :: "font-variant-numeric" :: "font-variant-east-asian" :: "font-variant-position" :: "font-variant-alternates" :: "font-synthesis-weight" ::
					"font-synthesis-style" :: "font-synthesis-small-caps" :: "font-synthesis-position" :: "widows" :: "orphans" :: "font-size-adjust" :: "border-shape" :: "hyphenate-limit-chars" :: "clip-rule" :: "fill-rule" :: "color-interpolation" :: "color-interpolation-filters" :: nil;
				for(i := 0; i < len nm; i++)
					if(nm[i] != "font-variant" && nm[i] != "text-decoration" && !prefix(nm[i], "background-position") && !prefix(nm[i], "border-start-") && !prefix(nm[i], "border-end-") && !prefix(nm[i], "animation") && !prefix(nm[i], "transition") && !flowrelative(nm[i]) && !strmember(nm[i], allnames))
						allnames = nm[i] :: allnames;
			}
			cands = "background-position-x" :: "background-position-y" :: allnames;	# (a shorthand, though it is kept as one)
			all = 1;
			break;
		}
		if(prefix(pn, "--")) {
			if(!strmember(pn, cands))
				cands = pn :: cands;
			continue;
		}
		for(ll := longhands(pn, css->tokenize("initial")); ll != nil; ll = tl ll)
			if(!strmember((hd ll).t0, cands))
				cands = (hd ll).t0 :: cands;
	}
	for(l = trs; l != nil; l = tl l)
		if(!strmember(hd hd l, cands))
			cands = hd hd l :: cands;
	if(after.kwsizes || after.sizesaid != nil || was.sizesaid != nil || len cands < 20) {
		# (a size by the flow is the physical one it is here)
		tv := after.wmode != WMhtb;
		cr: list of string;
		for(; cands != nil; cands = tl cands)
			if((c := physsize(hd cands, tv)) == hd cands && all || !strmember(c, cr))	# (all has each once)
				cr = c :: cr;
		cands = cr;
	}
	if(!all && strmember("background-position", cands)) {
		cr: list of string;
		for(; cands != nil; cands = tl cands)
			if(hd cands != "background-position" && !strmember(hd cands, cr))
				cr = hd cands :: cr;
		cands = "background-position-x" :: "background-position-y" :: nil;
		for(; cr != nil; cr = tl cr)
			if(!prefix(hd cr, "background-position-"))
				cands = hd cr :: cands;
	}
	behav: list of array of ref Tok;
	for(i := 0; i < len mds; i++)
		case mds[i].decl.name {
		"transition-behavior" =>
			behav = commas(mds[i].decl.val);
		"transition" =>
			behav = nil;
			for(cl := commas(mds[i].decl.val); cl != nil; cl = tl cl) {
				b := css->tokenize("normal");
				for(k := 0; k < len hd cl; k++)
					if((hd cl)[k].kind == Kident && lower((hd cl)[k].s) == "allow-discrete")
						b = css->tokenize("allow-discrete");
				behav = b :: behav;
			}
			behav = revt(behav);
		}
	if(after.display == Dnone) {	# (not shown: only display itself can go there, and what goes with it)
		for(bl := behav; bl != nil; bl = tl bl)
			if(lower(css->tostring(trim(hd bl))) == "allow-discrete")
				break;
		if(bl == nil)
			return begun;
	}
	for(; cands != nil; cands = tl cands) {
		pn := hd cands;
		j = transof(props, pn);
		if(j < 0)
			continue;
		dst := textof(after, pn);
		shown := textof(was, pn);
		if(prefix(pn, "--") && glides != nil && (attrmade(was, pn) || attrmade(after, pn)) && !strmember(key + " " + pn, glides.dirty))
			glides.dirty = key + " " + pn :: glides.dirty;
		from := shown;
		for(l = trs; l != nil; l = tl l)
			if(hd hd l == pn)
				from = nthof(hd l, 2);	# (what it was going to)
		if(after.kwsizes && issize(pn))
			(shown, from, dst) = (kwcalc(shown, dst), kwcalc(from, dst), kwcalc(dst, from));
		if(glides != nil && (glides.n > 0 || glides.got != nil)) {
			g: string;
			if(glides.n > 0)
				g = glidesto(d, n, pse, pn, dst);
			if(g != nil)
				dst = g;
			gl: list of ref Glide;
			had := 0;
			for(gg := glides.got; gg != nil; gg = tl gg)
				if((hd gg).key != key || (hd gg).pn != pn)
					gl = hd gg :: gl;
				else if((hd gg).dst == dst)
					had = 1;
			if(g != nil)
				gl = ref Glide(key, pn, nil, dst) :: gl;
			glides.got = gl;
			if(had && from == shown)
				continue;	# (it goes there with what is round it)
		}
		if(from == dst)
			continue;
		if(suffix(pn, "-color") && was.color != after.color && ofcolor(was, pn) && ofcolor(after, pn))
			continue;	# (currentcolor still: it is color that goes)
		(du, de) := (seconds(trim(nth1(durs, j))), seconds(trim(nth1(delays, j))));
		tf := "ease";
		if((t := trim(nth1(tfs, j))) != nil)
			tf = easetext(t);
		b := "normal";
		if(behav != nil)
			b = lower(css->tostring(trim(nth1(behav, j))));
		told("T" + key + "\u001e" + pn + "\u001f" + shown + "\u001f" + dst + "\u001f" +
			sys->sprint("%.17g", du) + "\u001f" + sys->sprint("%.17g", de) + "\u001f" + tf + "\u001f" + b);
		# (shown from where it was until the page's scripts have begun
		# it: a picture taken before they had was of its end)
		if(du >= 0.0 && du + de > 0.0 && !strmember(key + "\u001f" + pn + "\u001f" + dst, norun) && ((mx := mixes(pn, shown, dst)) > 0 || mx == 0 && b == "allow-discrete")) {
			p := 0.0;
			if(de <= 0.0 && du > 0.0)
				p = easing(css->tokenize(tf), -de / du, 0);
			begun = (pn :: shown :: dst :: sys->sprint("%.17g", p) :: nil) :: begun;
		}
	}
	return begun;
}

# whether n is in the top layer (St.toplayer) a frame after that last
# changed to cur: as before, while overlay is in transition (Position 4
# §3.2; overlay-transition-out-rendering)
overlaytrans(mds: array of ref Md, st: ref St, d: ref Doc, n, cur: int): int
{
	if(d.nodes[n].tag != Dom->Tdialog && !d.hasattr(n, "popover"))
		return cur;
	(props, durs, nil, nil) := transitions(mds, st);
	runs := props != nil && (j := transof(props, "overlay")) >= 0 && seconds(trim(nth1(durs, j))) > 0.0;
	discrete := 0;
	for(i := 0; i < len mds; i++)
		if(prefix(mds[i].decl.name, "transition"))
			for(k := 0; k < len mds[i].decl.val; k++)
				if((t := mds[i].decl.val[k]).kind == Kident && lower(t.s) == "allow-discrete")
					discrete = 1;
	if(d != trdoc || trtab == nil) {
		trdoc = d;
		trtab = array[251] of list of ref Trans;
	}
	h := n % len trtab;
	for(l := trtab[h]; l != nil; l = tl l)
		if((o := hd l).n == n && o.prop == "\u0000overlay") {
			if(o.last != string cur) {
				o.delay = real cur;
				if(runs && discrete)
					o.delay = real int o.last;	# what it was
				o.last = string cur;
			}
			return int o.delay;
		}
	trtab[h] = ref Trans(n, "\u0000overlay", string cur, nil, nil, 0.0, real cur, nil) :: trtab[h];
	return cur;
}

# the index of the transition naming longhand pn (the last), or -1
transof(props: list of array of ref Tok, pn: string): int
{
	r := -1;
	j := 0;
	for(; props != nil; props = tl props) {
		nm := ident(hd props);
		if(nm == "all" || nm == pn || nm != nil && (prefix(pn, nm+"-") || within(nm, pn)))
			r = j;
		j++;
	}
	return r;
}

# The element's transitions: properties, durations, timing functions
# and delays, from the shorthand and longhands in cascade order.
# whether st has what differ does not look into, only whether it is there
samevars(a, b: ref Vars): int
{
	if(a == b)
		return 1;
	if(a == nil || b == nil || len a.tab != len b.tab)
		return 0;
	for(i := 0; i < len a.tab; i++) {
		if(len a.tab[i] != len b.tab[i])
			return 0;
		for(l := a.tab[i]; l != nil; l = tl l)
			if((v := b.get((hd l).t0)) != (hd l).t1 && css->tostring(v) != css->tostring((hd l).t1))
				return 0;
	}
	return 1;
}

# whether two cascades are of the same declarations, none of them one
# that asks where the element is or what its attributes are
samedecls(a, b: array of ref Md): int
{
	if(len a != len b)
		return 0;
	for(i := 0; i < len a; i++)
		if(a[i].decl != b[i].decl || a[i].tier != b[i].tier || ofplace(a[i].decl.val))
			return 0;
	return 1;
}
ofplace(v: array of ref Tok): int
{
	for(i := 0; i < len v; i++) {
		if(v[i].kind == Kfunction)
			case lower(v[i].s) {
			"attr" or "sibling-index" or "sibling-count" or "random" or "random-item" or "if" =>
				return 1;
			}
		if(v[i].kids != nil && ofplace(v[i].kids))
			return 1;
	}
	return 0;
}

unseen(st: ref St): int
{
	return st.clip != nil || st.shapeout != nil || st.viewbox != nil || st.bshape != nil || st.motion != nil ||
		len st.shadows != 0 || len st.textshadows != 0 || len st.bg != 0 || len st.mask != 0 || st.bimage != nil ||
		len st.filter != 0 || len st.behind != 0 || len st.tfs != 0 || len st.tfown != 0 || st.hyphlim != nil ||
		st.fvlig != nil || st.fvnum != nil || st.fvea != nil || st.fvpos != nil || st.fvalt != nil || st.fontvars != nil || st.ffs != nil || st.corner != nil || st.ry != nil || st.gridcols != nil || st.gridrows != nil ||
		st.td != nil || st.tu != nil || st.rules != nil || st.svgp != nil || st.vars != nil || st.cliprect != nil ||
		st.colexprs != nil || st.spadding != nil || st.quotes != nil || st.listimage != nil || st.bkeep != nil;
}

# whether shorthand sh sets pn
within(sh, pn: string): int
{
	for(l := shorthand(sh); l != nil; l = tl l)
		if(hd l == pn || alias(hd l) == pn || within(hd l, pn))
			return 1;
	return 0;
}

transitions(mds: array of ref Md, st: ref St): (list of array of ref Tok, list of array of ref Tok, list of array of ref Tok, list of array of ref Tok)
{
	props, durs, tfs, delays: list of array of ref Tok;
	for(i := 0; i < len mds; i++) {
		d := mds[i].decl;
		nm := d.name;
		if(prefix(nm, "-webkit-"))
			nm = nm[8:];
		if(!prefix(nm, "transition"))
			continue;
		v := kfval(d.val, st);
		if(v == nil)
			continue;
		case nm {
		"transition" =>
			(props, durs, tfs, delays) = (nil, nil, nil, nil);
			for(cl := commas(v); cl != nil; cl = tl cl) {
				it := nows(hd cl);
				pr, du, tf, de: array of ref Tok;
				for(k := 0; k < len it; k++) {
					t := it[k:k+1];
					case it[k].kind {
					Kdimension =>
						if(du == nil)
							du = t;
						else
							de = t;
					Kfunction =>
						case it[k].s {
						"cubic-bezier" or "steps" or "linear" =>
							tf = t;
						"calc" =>
							if(du == nil)
								du = t;
							else
								de = t;
						}
					Kident =>
						case lower(it[k].s) {
						"linear" or "ease" or "ease-in" or "ease-out" or "ease-in-out" or "step-start" or "step-end" =>
							tf = t;
						"normal" or "allow-discrete" =>
							;
						* =>
							pr = t;
						}
					}
				}
				if(pr == nil)
					pr = css->tokenize("all");
				props = pr :: props;
				durs = du :: durs;
				tfs = tf :: tfs;
				delays = de :: delays;
			}
			(props, durs, tfs, delays) = (revt(props), revt(durs), revt(tfs), revt(delays));
		"transition-property" =>	props = commas(v);
		"transition-duration" =>	durs = commas(v);
		"transition-timing-function" =>	tfs = commas(v);
		"transition-delay" =>	delays = commas(v);
		}
	}
	# (a longhand by the flow is the physical one it is here)
	some := 0;
	nm: string;
	for(l := props; l != nil && !some; l = tl l)
		some = (nm = ident(hd l)) != nil && inflow(nm, st) != nm;
	if(some) {
		pr: list of array of ref Tok;
		for(l = props; l != nil; l = tl l)
			if((nm = ident(hd l)) != nil)
				pr = css->tokenize(inflow(nm, st)) :: pr;
			else
				pr = hd l :: pr;
		props = revt(pr);
	}
	return (props, durs, tfs, delays);
}

kfval(v: array of ref Tok, st: ref St): array of ref Tok
{
	if(hasvar(v)) {
		(ok, sv) := subvars(v, nil, st.vars, nil);
		if(!ok)
			return nil;
		v = trim(sv);
	}
	return v;
}

# the value of longhand pn in keyframe declarations kd, or nil
kfprop(kd: array of ref Decl, pn: string, st: ref St): array of ref Tok
{
	r: array of ref Tok;
	for(k := 0; k < len kd; k++) {
		if(prefix(kd[k].name, "animation"))
			continue;
		for(ll := longhands(kd[k].name, kfval(kd[k].val, st)); ll != nil; ll = tl ll)
			if((hd ll).t0 == pn && (hd ll).t1 != nil && (len trim((hd ll).t1) > 0 || prefix(pn, "--")))
				r = (hd ll).t1;
	}
	return r;
}

# a keyframe's own timing function
kftf(kd: array of ref Decl): array of ref Tok
{
	r: array of ref Tok;
	for(k := 0; k < len kd; k++)
		if(kd[k].name == "animation-timing-function")
			r = trim(kd[k].val);
	return r;
}

# The value of property pn at progress p through the keyframes.
animvalue(a: ref Anim, frames: list of (real, array of ref Decl), pn: string, p: real, before: int, mds: array of ref Md, st: ref St): array of ref Tok
{
	n := 0;
	for(fl := frames; fl != nil; fl = tl fl)
		if(kfprop((hd fl).t1, pn, st) != nil)
			n++;
	if(n == 0)
		return nil;
	offs := array[n+2] of real;
	vals := array[n+2] of array of ref Tok;
	tfs := array[n+2] of array of ref Tok;
	n = 0;
	# by offset, in source order among equal ones (the later wins)
	for(fl = frames; fl != nil; fl = tl fl) {
		(o, kd) := hd fl;
		v := kfprop(kd, pn, st);
		if(v == nil)
			continue;
		if((ac := kfcomposite(kd, mds)) != "" && ac != "replace")
			v = taintedby(addto(pn, u := underlying(mds, pn, st), v), u, v);
		case iswide(v) {
		"revert" or "revert-layer" =>
			v = underlying(mds, pn, st);	# the cascade below the animations (revert-layer-010)
		}
		j := n;
		while(j > 0 && offs[j-1] > o) {
			(offs[j], vals[j], tfs[j]) = (offs[j-1], vals[j-1], tfs[j-1]);
			j--;
		}
		if(j > 0 && offs[j-1] == o) {	# the same offset: the later's value
			vals[j-1] = v;
			if((t := kftf(kd)) != nil)
				tfs[j-1] = t;
			for(m := j; m < n; m++)
				(offs[m], vals[m], tfs[m]) = (offs[m+1], vals[m+1], tfs[m+1]);
			continue;
		}
		(offs[j], vals[j], tfs[j]) = (o, v, kftf(kd));
		n++;
	}
	# a missing 0% or 100% is the value underneath (CSS Animations 1 §3)
	if(offs[0] > 0.0) {
		for(j := n; j > 0; j--)
			(offs[j], vals[j], tfs[j]) = (offs[j-1], vals[j-1], tfs[j-1]);
		(offs[0], vals[0], tfs[0]) = (0.0, underlying(mds, pn, st), nil);
		n++;
	}
	if(offs[n-1] < 1.0) {
		(offs[n], vals[n], tfs[n]) = (1.0, underlying(mds, pn, st), nil);
		n++;
	}
	if(n == 1)
		return vals[0];
	# the interval p is in: past either end, the first or last
	i := 0;
	while(i < n-2 && p >= offs[i+1])
		i++;
	if(p >= 1.0 && offs[n-1] == 1.0) {
		i = n-2;
		while(i > 0 && offs[i] == 1.0)
			i--;
	}
	o0 := offs[i];
	o1 := offs[i+1];
	q := 0.0;
	if(o1 > o0)
		q = (p - o0) / (o1 - o0);
	else if(p >= o1)
		q = 1.0;
	tf := tfs[i];
	if(tf == nil)
		tf = a.tf;
	q = easing(tf, q, before);
	if(vals[i] == nil || vals[i+1] == nil)
		return nil;
	return interprop(pn, vals[i], vals[i+1], q);
}

# how a keyframe's values go with those under them: its own
# animation-composition, or the element's (Animations 2 §4.7)
kfcomposite(kd: array of ref Decl, mds: array of ref Md): string
{
	r := "";
	for(i := 0; i < len mds; i++)
		if(mds[i].decl.name == "animation-composition")
			r = css->tostring(trim(mds[i].decl.val));
	for(i = 0; i < len kd; i++)
		if(kd[i].name == "animation-composition")
			r = css->tostring(trim(kd[i].val));
	return lower(r);
}

# v added to u, what is under it: transform lists one after the other,
# turns and scales combined, numbers and lengths summed; v alone where
# the property's values do not add (Web Animations 1 §5.8)
addto(pn: string, u, v: array of ref Tok): array of ref Tok
{
	if(u == nil || iswide(u) != nil || iswide(v) != nil)
		return v;
	(x, y) := (nows(u), nows(v));
	xnone := len x == 1 && x[0].kind == Kident && lower(x[0].s) == "none";
	ynone := len y == 1 && y[0].kind == Kident && lower(y[0].s) == "none";
	case pn {
	"stroke-dasharray" or "font-palette" or "overflow-clip-margin" or "counter-reset" or "counter-set" or "counter-increment" or
	"grid-row-start" or "grid-row-end" or "grid-column-start" or "grid-column-end" or "grid-auto-columns" or "grid-auto-rows" or "initial-letter" =>
		return v;	# (they do not add)
	"font-variation-settings" =>
		if((r := mixvars(u, v, 0.0, 1)) != nil)
			return r;
		return v;
	"aspect-ratio" =>
		(ax, rx) := ratioof(x);
		(ay, ry) := ratioof(y);
		if(ax != ay || rx <= 0.0 || ry <= 0.0)
			return v;
		return trim(css->tokenize(sys->sprint("%s%.17g / 1", autosaid(ax), rx * ry)));	# (as it is mixed: by its logarithm)
	"grid-template-columns" or "grid-template-rows" =>
		if((r := mixtracks(x, y, Tracksum, 0)) != nil)
			return r;
		return v;
	"column-rule-width" or "row-rule-width" or "column-rule-color" or "row-rule-color" =>
		if((r := mixrules(u, v, Tracksum)) != nil)
			return r;
		return v;
	"transform-origin" or "perspective-origin" =>
		if((r := addlist(origin3(pn, x), origin3(pn, y))) != nil)
			return r;
		return v;
	"clip-path" or "shape-outside" or "offset-path" =>
		if(len x != len y || !lenradii(x) || !lenradii(y))
			return v;
		(p, q) := (array[len x] of ref Tok, array[len x] of ref Tok);
		for(i := 0; i < len x; i++)
			(p[i], q[i]) = (asshape(x[i]), asshape(y[i]));	# (paths add as shapes do)
		if((r := addlist(p, q)) != nil)
			return r;
		return v;
	"clip" =>
		# side by side, one that is auto only with another (clip-composition)
		if(len x != 1 || len y != 1 || x[0].kind != Kfunction || y[0].kind != Kfunction)
			return v;
		(p, q) := (lesscommas(x[0].kids), lesscommas(y[0].kids));
		if(len p != 4 || len q != 4)
			return v;
		cs := "";
		for(i := 0; i < 4; i++) {
			if(i > 0)
				cs += ", ";
			if((p[i].kind == Kident) != (q[i].kind == Kident))
				return v;
			if(p[i].kind == Kident)
				cs += "auto";
			else
				cs += "calc(" + css->tostring(p[i:i+1]) + " + " + css->tostring(q[i:i+1]) + ")";
		}
		return css->tokenize("rect(" + cs + ")");
	"transform" or "rotate" or "scale" or "translate" or "filter" or "backdrop-filter" =>
		if(ynone)
			return u;
		if(xnone)
			return v;
	}
	(us, vs) := (css->tostring(trim(u)), css->tostring(trim(v)));
	if(issize(pn) && (iscalcsize(u) || iscalcsize(v))) {
		(ba, ea) := sizeparts(u, v);
		(bb, eb) := sizeparts(v, u);
		if(ea == nil || eb == nil || ba != "any" && bb != "any" && ba != bb)
			return v;
		if(ba == "any")
			ba = bb;
		return trim(css->tokenize("calc-size(" + ba + ", (" + ea + ") + (" + eb + "))"));
	}
	case pn {
	"transform" or "filter" or "backdrop-filter" =>
		return css->tokenize(us + " " + vs);
	"box-shadow" or "text-shadow" =>
		if(xnone)
			return v;
		if(ynone)
			return u;
		return css->tokenize(us + ", " + vs);
	"rotate" =>
		(ok, a) := rotatevalue(x);
		(ok1, b) := rotatevalue(y);
		if(!ok || !ok1)
			break;
		if(a[0]*b[0] + a[1]*b[1] + a[2]*b[2] > 1.0 - 1e-9)
			return css->tokenize(sys->sprint("%.17g %.17g %.17g %.17grad", a[0], a[1], a[2], a[3] + b[3]));
		# the product of their quaternions
		(sa, ca, sb, cb) := (math->sin(a[3]/2.0), math->cos(a[3]/2.0), math->sin(b[3]/2.0), math->cos(b[3]/2.0));
		(ax, ay, az, bx, by, bz) := (a[0]*sa, a[1]*sa, a[2]*sa, b[0]*sb, b[1]*sb, b[2]*sb);
		(qx, qy, qz) := (ca*bx + ax*cb + ay*bz - az*by, ca*by - ax*bz + ay*cb + az*bx, ca*bz + ax*by - ay*bx + az*cb);
		qw := ca*cb - ax*bx - ay*by - az*bz;
		n := math->sqrt(qx*qx + qy*qy + qz*qz);
		if(n < 1e-12)
			return css->tokenize("0deg");
		return css->tokenize(sys->sprint("%.17g %.17g %.17g %.17grad", qx/n, qy/n, qz/n, 2.0*math->atan2(n, qw)));
	"scale" =>
		one := num1(1.0);
		(x, y) = (filled(numbers(x), 3, one), filled(numbers(y), 3, one));
		r := "";
		for(i := 0; i < 3; i++) {
			if(x[i].kind != Knumber || y[i].kind != Knumber)
				return v;
			r += sys->sprint(" %.17g", x[i].n * y[i].n);
		}
		return trim(css->tokenize(r));
	"translate" =>
		zero := ref Tok(Kdimension, "px", 0.0, 0, nil, nil);
		(x, y) = (filled(x, 3, zero), filled(y, 3, zero));
		r := "";
		for(i := 0; i < 3; i++)
			r += " calc(" + css->tostring(x[i:i+1]) + " + " + css->tostring(y[i:i+1]) + ")";
		return trim(css->tokenize(r));
	* =>
		if(len x == 1 && len y == 1 && (x[0].kind == Knumber && y[0].kind == Knumber || lengthish(x[0]) && lengthish(y[0]))) {
			if(x[0].kind == Knumber && y[0].kind == Knumber)
				return array[] of {num1(x[0].n + y[0].n)};
			return trim(css->tokenize("calc(" + us + " + " + vs + ")"));
		}
		r: array of ref Tok;
		if(rounds(pn))
			r = mixround(pn, u, v, 0.0, 1);
		else
			r = addlist(full(pn, u), full(pn, v));
		if(r != nil)
			return r;
	}
	return v;
}

# what the cascade gives longhand pn without animations, or its
# initial value
underlying(mds: array of ref Md, pn: string, st: ref St): array of ref Tok
{
	r: array of ref Tok;
	for(i := 0; i < len mds; i++) {
		d := mds[i].decl;
		if(prefix(d.name, "--")) {
			if(d.name == pn)
				r = d.val;	# a custom property's own (revert-layer-011)
			continue;
		}
		for(ll := longhands(d.name, kfval(d.val, st)); ll != nil; ll = tl ll)
			if((hd ll).t0 == pn && (hd ll).t1 != nil && (len trim((hd ll).t1) > 0 || prefix(pn, "--")))
				r = (hd ll).t1;
	}
	if(r == nil) {
		case pn {
		"background-color" or "border-top-color" or "border-right-color" or "border-bottom-color" or
		"border-left-color" or "outline-color" or "text-decoration-color" or "text-emphasis-color" or "column-rule-color" or "row-rule-color" =>
			if(pn == "background-color")
				r = css->tokenize("transparent");
			else
				r = css->tokenize("currentcolor");
		"offset-path" or "transform" or "rotate" or "scale" or "translate" or "clip-path" or "shape-outside" or "filter" or "backdrop-filter" =>
			r = css->tokenize("none");
		"column-rule-width" or "row-rule-width" =>
			r = css->tokenize("medium");
		# (inherited: what it is)
		"color" =>
			r = css->tokenize(sys->sprint("#%.8ux", st.color));
		"font-size" =>
			r = css->tokenize(sys->sprint("%gpx", st.fontsize / dpr));
		"font-weight" =>
			r = css->tokenize(sys->sprint("%g", real st.weight + st.wfrac));
		* =>
			r = css->tokenize("initial");
			if(isinherited(pn))
				r = css->tokenize("inherit");
			if((v := initialvalue(pn)) != nil)
				r = css->tokenize(v);
			if(prefix(pn, "column-rule-inset") || prefix(pn, "row-rule-inset"))
				r = css->tokenize("0px");
		}
	}
	return r;
}

# the initial value of a property whose values are numbers or lengths,
# written as one, so that it goes with a keyframe's
initialvalue(pn: string): string
{
	case pn {
	"opacity" or "flex-shrink" or "fill-opacity" or "stroke-opacity" or "stop-opacity" or "flood-opacity" =>
		return "1";
	"flex-grow" =>
		return "0";
	"offset-distance" or "padding-top" or "padding-right" or "padding-bottom" or "padding-left" or
	"margin-top" or "margin-right" or "margin-bottom" or "margin-left" or
	"border-top-left-radius" or "border-top-right-radius" or "border-bottom-right-radius" or "border-bottom-left-radius" or
	"outline-offset" =>
		return "0px";
	"offset-rotate" =>
		return "auto";
	"transform-origin" or "perspective-origin" or "object-position" =>
		return "50% 50%";
	}
	return nil;
}

# The element's animations, from the longhands as the cascade has them
# (its shorthand and longhands in cascade order).
animations(mds: array of ref Md, st: ref St): list of ref Anim
{
	names, durs, tfs, delays, counts, dirs, fills, plays, tls, r0s, r1s, trigs: list of array of ref Tok;
	seen := 0;
	by: ref Decl;
	for(i := 0; i < len mds; i++) {
		d := mds[i].decl;
		if(!prefix(d.name, "animation") && !prefix(d.name, "-webkit-animation"))
			continue;
		nm := d.name;
		if(prefix(nm, "-webkit-"))
			nm = nm[8:];
		v := kfval(d.val, st);
		if(v == nil)
			continue;
		case nm {
		"animation" =>
			(tls, r0s, r1s, trigs) = (nil, nil, nil, nil);
			by = d;
			(names, durs, tfs, delays, counts, dirs, fills, plays) = animshort(v);
			seen = 1;
		"animation-name" =>
			if(!animnames(v))
				continue;
			(names, by, seen) = (commas(v), d, 1);
		"animation-timeline" =>	tls = commas(v);
		"animation-trigger" =>	trigs = commas(v);
		"animation-range" =>
			(r0s, r1s) = (nil, nil);
			if(ident(v) == "inherit")
				v = tldefof(st).arange;
			for(rl := commas(v); rl != nil; rl = tl rl) {
				(a0, a1) := cutrange(hd rl);
				(r0s, r1s) = (a0 :: r0s, a1 :: r1s);
			}
			(r0s, r1s) = (revt(r0s), revt(r1s));
		"animation-range-start" =>	r0s = commas(v);
		"animation-range-end" =>	r1s = commas(v);
		"animation-duration" =>	durs = commas(v);
		"animation-timing-function" =>	tfs = commas(v);
		"animation-delay" =>	delays = commas(v);
		"animation-iteration-count" =>	counts = commas(v);
		"animation-direction" =>	dirs = commas(v);
		"animation-fill-mode" =>	fills = commas(v);
		"animation-play-state" =>	plays = commas(v);
		}
	}
	if(!seen || names == nil)
		return nil;
	r := mkanims(names, durs, tfs, delays, counts, dirs, fills, plays);
	for(l := r; l != nil; l = tl l)
		(hd l).decl = by;
	timelined(r, names, tls, r0s, r1s);
	if(trigs != nil) {
		j := 0;
		for((l, names) = (r, names); l != nil && names != nil; names = tl names) {
			nv := trim(hd names);
			if(len nv == 1 && nv[0].s == (hd l).name) {
				if((t := css->tostring(trim(nth1(trigs, j)))) != "none")
					(hd l).trig = t;
				l = tl l;
			}
			j++;
		}
	}
	return r;
}

# the timelines and ranges of animations al, made of names
timelined(al: list of ref Anim, names, tls, r0s, r1s: list of array of ref Tok)
{
	if(tls == nil)
		return;
	j := 0;
	for(; al != nil && names != nil; names = tl names) {
		nv := trim(hd names);
		if(len nv == 1 && nv[0].s == (hd al).name) {
			t := trim(nth1(tls, j));
			if(len t != 1 || t[0].kind != Kident || lower(t[0].s) != "auto")
				(hd al).tline = t;
			else if(r0s != nil && ident(nth1(r0s, j)) == "back")
				(hd al).back = 1;	# (dom.js's word for it)
			if((hd al).tline != nil && (r0s != nil || r1s != nil)) {
				(b, e) := (trim(nth1(r0s, j)), trim(nth1(r1s, j)));
				if(len b == 0)
					b = css->tokenize("normal");
				if(len e == 0)
					e = css->tokenize("normal");
				(hd al).range = cat3(b, e);
			}
			al = tl al;
		}
		j++;
	}
}

cat3(a, b: array of ref Tok): array of ref Tok
{
	r := array[len a + 1 + len b] of ref Tok;
	r[0:] = a;
	r[len a] = ref Tok(Kws, " ", 0.0, 0, nil, nil);
	r[len a + 1:] = b;
	return r;
}

# animation-range's value as its start's and end's
cutrange(v: array of ref Tok): (array of ref Tok, array of ref Tok)
{
	x := nows(v);
	i := 1;
	if(len x > 1 && x[0].kind == Kident && lower(x[0].s) != "normal" && x[1].kind != Kident)
		i = 2;
	if(i > len x)
		i = len x;
	if(i < len x)
		return (spaced(x[0:i]), spaced(x[i:]));
	if(len x > 0 && x[0].kind == Kident && lower(x[0].s) != "normal")
		return (x, x[0:1]);	# (to that range's end)
	return (x, css->tokenize("normal"));
}

# whether v is animation names: none of them empty, or a keyword that
# names nothing
animnames(v: array of ref Tok): int
{
	for(l := commas(v); l != nil; l = tl l) {
		t := trim(hd l);
		if(len t != 1 || t[0].s == "" || t[0].kind != Kident && t[0].kind != Kstring || t[0].kind == Kident && lower(t[0].s) == "default")
			return 0;
	}
	return len trim(v) != 0;
}

# The @keyframes a style sheet's animation names: in the tree its
# declaration is in, or the nearest around that (CSS Scoping 1 §3.5)
keyframesof(a: ref Anim, idx: ref Index): list of (real, array of ref Decl)
{
	trees := animtrees;
	if(trees == nil)
		trees = idx :: nil;
	trees = partstree(a.decl, trees);	# a ::part() rule's is an outer one's
	for(; trees != nil; trees = tl trees)
		for(kl := (hd trees).keyframes; kl != nil; kl = tl kl)
			if((hd kl).t0 == a.name) {
				kfthere = 1;
				return (hd kl).t1;
			}
	return nil;
}
kfthere := 0;

# whether there are keyframes of a's name, if none in them
keyframed(a: ref Anim, idx: ref Index): int
{
	kfthere = 0;
	keyframesof(a, idx);
	return kfthere;
}

animtrees: list of ref Index;	# the rules of the tree the element being styled is in, and of those around it; nil for the document's alone

treesof(f: ref Dom->Flat, scopes: list of (int, ref Index, array of list of (string, ref Shared)), didx: ref Index, n: int): list of ref Index
{
	if(f == nil || f.scope[n] == 1)
		return nil;
	r: list of ref Index;
	t := f.scope[n];
	for(i := 0; i < 64 && t != 1 && t != 0; i++) {
		if((x := scopeidx(scopes, didx, t)) != nil)
			r = x :: r;
		h := hostof(f, t);
		if(h == 0)
			break;
		t = f.scope[h];
	}
	r = didx :: r;
	o: list of ref Index;
	for(; r != nil; r = tl r)
		o = hd r :: o;
	return o;
}

mkanims(names, durs, tfs, delays, counts, dirs, fills, plays: list of array of ref Tok): list of ref Anim
{
	r: list of ref Anim;
	j := 0;
	for(nl := names; nl != nil; nl = tl nl) {
		nv := trim(hd nl);
		if(len nv != 1 || nv[0].kind != Kident && nv[0].kind != Kstring || nv[0].kind == Kident && lower(nv[0].s) == "none") {
			j++;
			continue;
		}
		a := ref Anim(nv[0].s, 0.0, 0.0, nil, 1.0, 0, 0, 0, 0, nil, 0, 0, nil, nil, nil);
		if((t := trim(nth1(durs, j))) != nil)
			a.dur = seconds(t);
		a.autodur = len t == 0 || t[0].kind == Kident;
		if((t = trim(nth1(delays, j))) != nil)
			a.delay = seconds(t);
		if((t = trim(nth1(tfs, j))) != nil)
			a.tf = t;
		if((t = trim(nth1(counts, j))) != nil && len t == 1) {
			if(t[0].kind == Knumber && t[0].n >= 0.0)
				a.count = t[0].n;
			else if(t[0].kind == Kident && lower(t[0].s) == "infinite")
				a.count = -1.0;
		}
		if((t = trim(nth1(dirs, j))) != nil && len t == 1 && t[0].kind == Kident)
			a.dir = animdir(lower(t[0].s));
		if((t = trim(nth1(fills, j))) != nil && len t == 1 && t[0].kind == Kident)
			a.fill = animfill(lower(t[0].s));
		if((t = trim(nth1(plays, j))) != nil && len t == 1 && t[0].kind == Kident)
			a.paused = lower(t[0].s) == "paused";
		if(a.dur < 0.0)
			a.dur = 0.0;
		r = a :: r;
		j++;
	}
	o: list of ref Anim;	# in order: the later overrides
	for(; r != nil; r = tl r)
		o = hd r :: o;
	return o;
}

# the jth of a comma list, repeated as it is short (CSS Animations 1 §4.2)
nth1(l: list of array of ref Tok, j: int): array of ref Tok
{
	n := len l;
	if(n == 0)
		return nil;
	j %= n;
	for(; j > 0; j--)
		l = tl l;
	return hd l;
}

seconds(t: array of ref Tok): real
{
	if(len t != 1)
		return 0.0;
	if(t[0].kind == Kdimension) {
		case lower(t[0].s) {
		"s" =>	return t[0].n;
		"ms" =>	return t[0].n / 1000.0;
		}
	}
	(nil, v) := calctyped(t[0], 3, nil);
	return v;
}

animdir(s: string): int
{
	case s {
	"reverse" =>	return 1;
	"alternate" =>	return 2;
	"alternate-reverse" =>	return 3;
	}
	return 0;
}

animfill(s: string): int
{
	case s {
	"backwards" =>	return 1;
	"forwards" =>	return 2;
	"both" =>	return 3;
	}
	return 0;
}

# the animation shorthand, item by item, as lists of its longhands
animshort(v: array of ref Tok): (list of array of ref Tok, list of array of ref Tok, list of array of ref Tok, list of array of ref Tok, list of array of ref Tok, list of array of ref Tok, list of array of ref Tok, list of array of ref Tok)
{
	names, durs, tfs, delays, counts, dirs, fills, plays: list of array of ref Tok;
	for(cl := commas(v); cl != nil; cl = tl cl) {
		it := nows(hd cl);
		nm, du, tf, de, co, di, fi, pl: array of ref Tok;
		for(k := 0; k < len it; k++) {
			t := it[k:k+1];
			case it[k].kind {
			Kdimension =>
				if(du == nil)
					du = t;
				else
					de = t;
			Knumber =>
				co = t;
			Kfunction =>
				case it[k].s {
				"cubic-bezier" or "steps" or "linear" =>
					tf = t;
				"calc" =>
					if(du == nil)
						du = t;
					else
						de = t;
				}
			Kstring =>
				nm = t;
			Kident =>
				s := lower(it[k].s);
				case s {
				"linear" or "ease" or "ease-in" or "ease-out" or "ease-in-out" or "step-start" or "step-end" =>
					if(tf == nil)
						tf = t;
					else
						nm = t;
				"infinite" =>
					co = t;
				"normal" or "reverse" or "alternate" or "alternate-reverse" =>
					if(di == nil)
						di = t;
					else
						nm = t;
				"none" or "forwards" or "backwards" or "both" =>
					if(fi == nil)
						fi = t;
					else
						nm = t;
				"running" or "paused" =>
					pl = t;
				"auto" =>
					if(du == nil)
						du = t;	# (no name: CSS Animations 2 4.1)
					else
						nm = t;
				* =>
					nm = t;
				}
			}
		}
		if(nm == nil)
			nm = css->tokenize("none");
		names = nm :: names;
		durs = du :: durs;
		tfs = tf :: tfs;
		delays = de :: delays;
		counts = co :: counts;
		dirs = di :: dirs;
		fills = fi :: fills;
		plays = pl :: plays;
	}
	return (revt(names), revt(durs), revt(tfs), revt(delays), revt(counts), revt(dirs), revt(fills), revt(plays));
}

revt(l: list of array of ref Tok): list of array of ref Tok
{
	r: list of array of ref Tok;
	for(; l != nil; l = tl l)
		r = hd l :: r;
	return r;
}

# Where the animation is at document time t: whether it has an effect,
# its directed progress, and the before flag for steps (Web Animations
# 1 §4.8, §4.9).
animsample(a: ref Anim, t: real): (int, real, int)
{
	iters := a.count;
	inf := iters < 0.0;
	adur := 0.0;
	if(!inf)
		adur = a.dur * iters;
	else if(a.dur > 0.0)
		adur = 1.0e30;
	lt := t;
	phase := 0;	# 0 before, 1 active, 2 after
	if(lt < a.delay)
		phase = 0;
	else if(lt >= a.delay + adur)
		phase = 2;
	else
		phase = 1;
	overall := 0.0;
	case phase {
	0 =>
		if(!(a.fill & 1))
			return (0, 0.0, 0);
		overall = 0.0;
	2 =>
		if(!(a.fill & 2))
			return (0, 0.0, 0);
		if(inf)
			overall = 1.0e9;
		else
			overall = iters;
	1 =>
		if(a.dur == 0.0)
			overall = iters;
		else
			overall = (lt - a.delay) / a.dur;
	}
	simple := overall - math->floor(overall);
	if(simple == 0.0 && overall > 0.0 && (phase == 2 || phase == 1 && lt - a.delay >= adur))
		simple = 1.0;
	cur := int math->floor(overall);
	if(simple == 1.0)
		cur--;
	fwd := 1;
	case a.dir {
	1 =>	fwd = 0;
	2 =>	fwd = cur % 2 == 0;
	3 =>	fwd = cur % 2 != 0;
	}
	p := simple;
	if(!fwd)
		p = 1.0 - simple;
	before := phase == 0 && fwd || phase == 2 && !fwd;
	return (1, p, before);
}

# a timing function (Easing 1) at input progress x
easing(tf: array of ref Tok, x: real, before: int): real
{
	if(tf == nil)
		return bezier(0.25, 0.1, 0.25, 1.0, x);
	tf = trim(tf);
	if(len tf != 1)
		return x;
	t := tf[0];
	case t.kind {
	Kident =>
		case lower(t.s) {
		"linear" =>	return x;
		"ease" =>	return bezier(0.25, 0.1, 0.25, 1.0, x);
		"ease-in" =>	return bezier(0.42, 0.0, 1.0, 1.0, x);
		"ease-out" =>	return bezier(0.0, 0.0, 0.58, 1.0, x);
		"ease-in-out" =>	return bezier(0.42, 0.0, 0.58, 1.0, x);
		"step-start" =>	return steps(1, "start", x, before);
		"step-end" =>	return steps(1, "end", x, before);
		}
	Kfunction =>
		args := commas(t.kids);
		case t.s {
		"cubic-bezier" =>
			if(len args != 4)
				return x;
			c := array[4] of real;
			i := 0;
			for(; args != nil; args = tl args) {
				v := trim(hd args);
				if(len v != 1 || v[0].kind != Knumber)
					return x;
				c[i++] = v[0].n;
			}
			if(c[0] < 0.0 || c[0] > 1.0 || c[2] < 0.0 || c[2] > 1.0)
				return x;
			return bezier(c[0], c[1], c[2], c[3], x);
		"steps" =>
			if(args == nil)
				return x;
			v := trim(hd args);
			if(len v != 1 || v[0].kind != Knumber || v[0].n < 1.0)
				return x;
			pos := "end";
			if(tl args != nil && len (w := trim(hd tl args)) == 1 && w[0].kind == Kident)
				pos = lower(w[0].s);
			return steps(int v[0].n, pos, x, before);
		"linear" =>
			return linearfn(args, x);
		}
	}
	return x;
}

# steps(n, position) (Easing 1 §3.3)
steps(n: int, pos: string, x: real, before: int): real
{
	jumps := n;
	case pos {
	"jump-none" =>	jumps = n - 1;
	"jump-both" =>	jumps = n + 1;
	}
	if(jumps <= 0)
		return x;
	cur := int math->floor(x * real n);
	if(pos == "start" || pos == "jump-start" || pos == "jump-both")
		cur++;
	if(before && x * real n - math->floor(x * real n) == 0.0)
		cur--;
	if(x >= 0.0 && cur < 0)
		cur = 0;
	if(x <= 1.0 && cur > jumps)
		cur = jumps;
	return real cur / real jumps;
}

# cubic-bezier(x1, y1, x2, y2) at x: t found by bisection
bezier(x1, y1, x2, y2, x: real): real
{
	if(x <= 0.0) {
		# extended past its ends along the tangent (Easing 1 §3.2)
		# (towards the next of its points that is not where it begins)
		if(x1 > 0.0)
			return y1 / x1 * x;
		if(y1 == 0.0 && x2 > 0.0)
			return y2 / x2 * x;
		if(y1 == 0.0 && y2 == 0.0)
			return x;
		return 0.0;
	}
	if(x >= 1.0) {
		if(x2 < 1.0)
			return 1.0 + (y2 - 1.0) / (x2 - 1.0) * (x - 1.0);
		if(y2 == 1.0 && x1 < 1.0)
			return 1.0 + (y1 - 1.0) / (x1 - 1.0) * (x - 1.0);
		if(y2 == 1.0 && y1 == 1.0)
			return x;
		return 1.0;
	}
	lo := 0.0;
	hi := 1.0;
	t := x;
	for(i := 0; i < 60; i++) {
		t = (lo + hi) / 2.0;
		bx := bez1(x1, x2, t);
		if(bx < x)
			lo = t;
		else
			hi = t;
	}
	return bez1(y1, y2, t);
}

bez1(a, b, t: real): real
{
	u := 1.0 - t;
	return 3.0*u*u*t*a + 3.0*u*t*t*b + t*t*t;
}

# linear(...) (Easing 2 §2): points with optional percentages
linearfn(args: list of array of ref Tok, x: real): real
{
	ys, xs: list of real;
	n := 0;
	for(; args != nil; args = tl args) {
		v := nows(hd args);
		if(len v < 1 || v[0].kind != Knumber)
			return x;
		if(len v == 1) {
			ys = v[0].n :: ys;
			xs = -1.0 :: xs;
			n++;
		} else
			for(k := 1; k < len v; k++) {
				if(v[k].kind != Kpercent)
					return x;
				ys = v[0].n :: ys;
				xs = v[k].n / 100.0 :: xs;
				n++;
			}
	}
	if(n < 2)
		return x;
	py := array[n] of real;
	px := array[n] of real;
	for(i := n-1; i >= 0; i--) {
		py[i] = hd ys;
		px[i] = hd xs;
		ys = tl ys;
		xs = tl xs;
	}
	if(px[0] < 0.0)
		px[0] = 0.0;
	if(px[n-1] < 0.0)
		px[n-1] = 1.0;
	for(i = 1; i < n; i++)
		if(px[i] >= 0.0 && px[i] < px[i-1])
			px[i] = px[i-1];
	for(i = 1; i < n-1; i++)
		if(px[i] < 0.0) {
			j := i;
			while(px[j] < 0.0)
				j++;
			for(k := i; k < j; k++)
				px[k] = px[i-1] + (px[j] - px[i-1]) * real (k - i + 1) / real (j - i + 1);
		}
	i = 0;
	while(i < n-2 && x >= px[i+1])
		i++;
	if(px[i+1] == px[i])
		return py[i+1];
	return py[i] + (py[i+1] - py[i]) * (x - px[i]) / (px[i+1] - px[i]);
}

# Values a and b at q between them (CSS Values 4 §3; Color 4 §12):
# numbers and like dimensions as numbers, lengths of different units
# by calc(), colours by color-mix(), functions of a name argument by
# argument; anything else changes at the half-way point.
interpolate(a, b: array of ref Tok, q: real): array of ref Tok
{
	a = trim(a);
	b = trim(b);
	if(css->tostring(a) == css->tostring(b))
		return a;
	if(iscolorv(a) && iscolorv(b))
		return colormixv(a, b, q);
	if((r := interplist(a, b, q)) != nil)
		return r;
	if(q < 0.5)
		return a;
	return b;
}

# the kinds of v's lengths, for whether two shapes' mix is as neither
# of them is written even at its ends (a pixel to a percentage, a path
# to a shape); a path's is its data, which is written with every
# command's numbers from the origin
nestmix(v: array of ref Tok): string
{
	s := "";
	for(i := 0; i < len v; i++)
		case v[i].kind {
		Kpercent =>	s += "%";
		Kdimension or Knumber =>	s += "p";
		Kstring =>	s += v[i].s;
		Kfunction =>
			(ok, nil, nil, h) := linear1(v[i]);
			if(!ok)
				s += v[i].s + "(" + nestmix(v[i].kids) + ")";
			else if(h)
				s += "c";
			else
				s += "p";
		}
	return s;
}

ispath(t: ref Tok): int
{
	return t.kind == Kfunction && lower(t.s) == "path";
}

# a length as so much per cent and so many pixels, and whether it is
# said with a percentage at all; ok 0 for what is not of these alone
linear1(t: ref Tok): (int, real, real, int)
{
	case t.kind {
	Kpercent =>	return (1, t.n, 0.0, 1);
	Kdimension =>
		if(lower(t.s) == "px")
			return (1, 0.0, t.n, 0);
	Knumber =>
		if(t.n == 0.0)
			return (1, 0.0, 0.0, 0);
	Kfunction =>
		if(t.s == "calc" || t.s == "") {
			(ok, p, l, n, h) := linsum(nows(t.kids));
			if(ok && n == 0.0)
				return (1, p, l, h);
		}
	}
	return (0, 0.0, 0.0, 0);
}

# a sum of products: per cent, pixels, plain number, any percentage
linsum(v: array of ref Tok): (int, real, real, real, int)
{
	bad := (0, 0.0, 0.0, 0.0, 0);
	(p, l, n, h) := (0.0, 0.0, 0.0, 0);
	i := 0;
	sign := 1.0;
	for(;;) {
		if(i >= len v)
			return bad;
		(ok, tp, tx, tn, th) := linterm(v[i++]);
		if(!ok)
			return bad;
		while(i < len v && v[i].kind == Kdelim && (v[i].s == "*" || v[i].s == "/")) {
			op := v[i++].s;
			if(i >= len v)
				return bad;
			(ok1, fp, fl, fn1, fh) := linterm(v[i++]);
			if(!ok1)
				return bad;
			if(op == "/") {
				if(fp != 0.0 || fl != 0.0 || fh || fn1 == 0.0)
					return bad;
				(tp, tx, tn) = (tp / fn1, tx / fn1, tn / fn1);
			} else if(fp == 0.0 && fl == 0.0 && !fh)
				(tp, tx, tn) = (tp * fn1, tx * fn1, tn * fn1);
			else if(tp == 0.0 && tx == 0.0 && !th)
				(tp, tx, tn, th) = (fp * tn, fl * tn, fn1 * tn, fh);
			else
				return bad;
		}
		(p, l, n, h) = (p + sign * tp, l + sign * tx, n + sign * tn, h | th);
		if(i == len v)
			return (1, p, l, n, h);
		if(v[i].kind != Kdelim || v[i].s != "+" && v[i].s != "-")
			return bad;
		sign = 1.0;
		if(v[i++].s == "-")
			sign = -1.0;
	}
}

linterm(t: ref Tok): (int, real, real, real, int)
{
	if(t.kind == Knumber)
		return (1, 0.0, 0.0, t.n, 0);
	if(t.kind == Kblock || t.kind == Kfunction && (t.s == "calc" || t.s == ""))
		return linsum(nows(t.kids));
	(ok, p, l, h) := linear1(t);
	return (ok, p, l, 0.0, h);
}

# two path()s of the same fill rule and the same commands
mixpath(x, y: ref Tok, q: real): ref Tok
{
	(r0, d0) := pathof(x);
	(r1, d1) := pathof(y);
	if(d0 == nil || d1 == nil || r0 != r1)
		return nil;
	(a, b) := (pathabs(d0), pathabs(d1));
	if(len a != len b || len a == 0)
		return nil;
	s := "";
	for(i := 0; i < len a; i++) {
		(op, u) := a[i];
		(op1, v) := b[i];
		if(op != op1)
			return nil;
		if(i > 0)
			s += " ";
		s[len s] = op;
		for(k := 0; k < len u; k++) {
			n := u[k] + (v[k] - u[k]) * q;
			if(op == 'A' && (k == 3 || k == 4))
				if(q <= 0.0)
					n = u[k];
				else if(q >= 1.0)
					n = v[k];
				else
					n = real (u[k] != 0.0 || v[k] != 0.0);
			if(n < 1e-9 && n > -1e-9)
				n = 0.0;
			s += sys->sprint(" %.9g", n);
		}
	}
	if(r0 != "nonzero")
		s = "path(" + r0 + ", \"" + s + "\")";
	else
		s = "path(\"" + s + "\")";
	return trim(css->tokenize(s))[0];
}

pathof(t: ref Tok): (string, string)
{
	rule := "nonzero";
	l := commas(t.kids);
	if(l != nil && tl l != nil) {
		if(len (v := nows(hd l)) != 1)
			return (nil, nil);
		rule = lower(v[0].s);
		l = tl l;
	}
	if(l == nil || len (v := nows(hd l)) != 1 || v[0].kind != Kstring || !pathok(v[0].s))
		return (nil, nil);
	return (rule, v[0].s);
}

abspath(d: string): string
{
	a := pathabs(d);
	s := "";
	for(i := 0; i < len a; i++) {
		(op, u) := a[i];
		if(i > 0)
			s += " ";
		s[len s] = op;
		for(k := 0; k < len u; k++)
			s += sys->sprint(" %.9g", u[k]);
	}
	return s;
}

# path data as its commands, one to each set of numbers, all from the
# origin
pathabs(d: string): array of (int, array of real)
{
	r := array[8] of (int, array of real);
	m := 0;
	cmd := 0;
	(x, y, sx, sy) := (0.0, 0.0, 0.0, 0.0);
	v: array of real;
	n := 0;
	for(i := 0; i < len d; ) {
		c := d[i];
		if(c == ' ' || c == '\t' || c == '\n' || c == '\r' || c == '\f' || c == ',') {
			i++;
			continue;
		}
		if(c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z') {
			cmd = c;
			n = 0;
			i++;
			if((c | 16r20) != 'z')
				continue;
			(x, y) = (sx, sy);
		} else {
			j := pathnum(d, i, (cmd | 16r20) == 'a' && (n == 3 || n == 4));
			if(j <= i)
				break;	# (as far as it can be read)
			want := 2;
			case cmd | 16r20 {
			'h' or 'v' =>	want = 1;
			's' or 'q' =>	want = 4;
			'c' =>	want = 6;
			'a' =>	want = 7;
			}
			if(n == 0)
				v = array[want] of real;
			v[n++] = real d[i:j];
			i = j;
			if(n < want)
				continue;
			n = 0;
		}
		op := cmd & ~16r20;
		if(op == 'Z')
			v = nil;
		if(cmd >= 'a')
			case op {
			'H' =>	v[0] += x;
			'V' =>	v[0] += y;
			'A' =>	(v[5], v[6]) = (v[5] + x, v[6] + y);
			* =>
				for(k := 0; k+1 < len v; k += 2)
					(v[k], v[k+1]) = (v[k] + x, v[k+1] + y);
			}
		case op {
		'Z' =>	;
		'H' =>	x = v[0];
		'V' =>	y = v[0];
		* =>	(x, y) = (v[len v - 2], v[len v - 1]);
		}
		if(m == len r) {
			w := array[2*m] of (int, array of real);
			w[0:] = r;
			r = w;
		}
		r[m++] = (op, v);
		if(op == 'M') {
			(sx, sy) = (x, y);
			cmd += 'l' - 'm';	# (more pairs are lines)
		}
	}
	return r[0:m];
}

# past the number at i, a digit alone if it is an arc's flag
pathnum(d: string, i, flag: int): int
{
	if(flag)
		return i+1;
	if(d[i] == '-' || d[i] == '+')
		i++;
	while(i < len d && d[i] >= '0' && d[i] <= '9')
		i++;
	if(i < len d && d[i] == '.') {
		if(i+1 >= len d || d[i+1] < '0' || d[i+1] > '9')
			return -1;
		for(i++; i < len d && d[i] >= '0' && d[i] <= '9'; i++)
			;
	}
	if(i < len d && (d[i] == 'e' || d[i] == 'E')) {
		i++;
		if(i < len d && (d[i] == '-' || d[i] == '+'))
			i++;
		while(i < len d && d[i] >= '0' && d[i] <= '9')
			i++;
	}
	return i;
}

# an origin's two or three values, its words as the percentages they are
origin3(pn: string, x: array of ref Tok): array of ref Tok
{
	mid := ref Tok(Kpercent, nil, 50.0, 0, nil, nil);
	r := array[] of {mid, mid, ref Tok(Kdimension, "px", 0.0, 0, nil, nil)};
	(n, v) := (0, 0);
	for(i := 0; i < len x; i++) {
		if(x[i].kind != Kident) {
			if(n >= 3)
				return x;
			r[n++] = x[i];
			continue;
		}
		case lower(x[i].s) {
		"left" =>	r[0] = ref Tok(Kpercent, nil, 0.0, 0, nil, nil);
		"right" =>	r[0] = ref Tok(Kpercent, nil, 100.0, 0, nil, nil);
		"top" =>	r[1] = ref Tok(Kpercent, nil, 0.0, 0, nil, nil); v = 1;
		"bottom" =>	r[1] = ref Tok(Kpercent, nil, 100.0, 0, nil, nil); v = 1;
		"center" =>	;
		* =>	return x;
		}
		n++;
		if(n == 1 && v && i+1 < len x && x[i+1].kind != Kident)
			return x;
	}
	if(pn == "perspective-origin")
		return r[0:2];
	return r;
}

# whether pn takes no negative number: what goes past its ends stops at 0
nonneg(pn: string): int
{
	case pn {
	"background-size" or "mask-size" or "border-image-slice" or "border-image-width" or "border-image-outset" or
	"mask-border-slice" or "mask-border-width" or "mask-border-outset" or
	"column-width" or "column-count" or "column-height" or "outline-width" or "column-rule-width" or "row-rule-width" or "gap" or "row-gap" or "column-gap" or
	"flex-grow" or "flex-shrink" or "font-size" or "line-height" or "tab-size" or "perspective" or "stroke-width" or
	"border-spacing" or "shape-margin" or "-webkit-text-stroke-width" or "font-size-adjust" or "font-stretch" or "font-width" or "stroke-miterlimit" or "contain-intrinsic-size" or "contain-intrinsic-width" or "contain-intrinsic-height" or
	"interest-delay-start" or "interest-delay-end" =>
		return 1;
	}
	return issize(pn) || prefix(pn, "padding") || prefix(pn, "scroll-padding") || prefix(pn, "border-") && (suffix(pn, "-width") || suffix(pn, "-radius"));
}

lesscommas(v: array of ref Tok): array of ref Tok
{
	v = nows(v);
	r := array[len v] of ref Tok;
	n := 0;
	for(i := 0; i < len v; i++)
		if(v[i].kind != Kcomma)
			r[n++] = v[i];
	return r[0:n];
}

atleast0(v: array of ref Tok): array of ref Tok
{
	r := array[len v] of ref Tok;
	for(i := 0; i < len v; i++) {
		r[i] = v[i];
		if((v[i].kind == Knumber || v[i].kind == Kpercent || v[i].kind == Kdimension) && v[i].n < 0.0)
			r[i] = ref Tok(v[i].kind, v[i].s, 0.0, 0, nil, nil);
	}
	return r;
}

# v with what it leaves unsaid said, for each of its numbers to have its
# like: four sides, two radii, a size's height
full(pn: string, v: array of ref Tok): array of ref Tok
{
	x := nows(v);
	case pn {
	"border-image-slice" or "border-image-width" or "border-image-outset" or
	"mask-border-slice" or "mask-border-width" or "mask-border-outset" =>
		n := 0;
		last: ref Tok;
		w := array[5] of ref Tok;
		for(i := 0; i < len x; i++)
			if(x[i].kind == Kident && lower(x[i].s) == "fill")
				last = x[i];
			else if(n < 4)
				w[n++] = x[i];
			else
				return v;
		if(n == 0)
			return v;
		if(n < 2)
			w[1] = w[0];
		if(n < 3)
			w[2] = w[0];
		if(n < 4)
			w[3] = w[1];
		if(last == nil)
			return spaced(w[0:4]);
		w[4] = last;
		return spaced(w);
	"border-top-left-radius" or "border-top-right-radius" or "border-bottom-left-radius" or "border-bottom-right-radius" =>
		if(len x == 1)
			return spaced(array[] of {x[0], x[0]});
	"border-spacing" or "contain-intrinsic-size" =>
		if(len x == 1 && lengthish(x[0]))
			return spaced(array[] of {x[0], x[0]});
	"background-size" or "mask-size" =>
		if(len x == 1 && (x[0].kind != Kident || lower(x[0].s) == "auto"))
			return spaced(array[] of {x[0], ref Tok(Kident, "auto", 0.0, 0, nil, nil)});
	}
	return v;
}

# properties that are lists which go round until the two are as long
# (Backgrounds 3 §2.3, "repeatable list")
uncommaed(v: array of ref Tok): array of ref Tok
{
	r := array[len v] of ref Tok;
	n := 0;
	for(i := 0; i < len v; i++)
		if(v[i].kind != Kcomma && v[i].kind != Kws)
			r[n++] = v[i];
	return r[0:n];
}

rounds(pn: string): int
{
	case pn {
	"background-size" or "mask-size" or "background-position" or "background-position-x" or "background-position-y" or
	"mask-position" or "-webkit-mask-position-x" or "-webkit-mask-position-y" or "mask-position-x" or "mask-position-y" =>
		return 1;
	}
	return 0;
}

eachof(pn: string, v: array of ref Tok): array of array of ref Tok
{
	l := commas(v);
	r := array[len l] of array of ref Tok;
	for(i := 0; l != nil; l = tl l)
		r[i++] = full(pn, trim(hd l));
	return r;
}

joined(l: array of array of ref Tok): array of ref Tok
{
	s := "";
	for(i := 0; i < len l; i++) {
		if(i > 0)
			s += ", ";
		s += css->tostring(l[i]);
	}
	return trim(css->tokenize(s));
}

# two repeatable lists mixed, or with sum the second added to the first;
# nil if any of their pairs does not
mixround(pn: string, a, b: array of ref Tok, q: real, sum: int): array of ref Tok
{
	(x, y) := (eachof(pn, a), eachof(pn, b));
	if(len x == 0 || len y == 0)
		return nil;
	n := len x;
	while(n % len y != 0 && n < 1000)
		n += len x;
	r := array[n] of array of ref Tok;
	for(i := 0; i < n; i++) {
		(u, v) := (x[i % len x], y[i % len y]);
		if(css->tostring(u) == css->tostring(v) && !sum)
			r[i] = u;
		else if(sum)
			r[i] = addlist(u, v);
		else
			r[i] = interplist(u, v, q);
		if(r[i] == nil)
			return nil;
		if(nonneg(pn))
			r[i] = atleast0(r[i]);
	}
	return joined(r);
}

# v's numbers added to u's, place by place; nil if the two are not alike
addlist(u, v: array of ref Tok): array of ref Tok
{
	(x, y) := (nows(u), nows(v));
	if(len x != len y || len x == 0)
		return nil;
	r := array[len x] of ref Tok;
	for(i := 0; i < len x; i++)
		if((r[i] = add1(x[i], y[i])) == nil)
			return nil;
	return spaced(r);
}

add1(x, y: ref Tok): ref Tok
{
	if(x.kind == Knumber && y.kind == Knumber)
		return num1(x.n + y.n);
	if(x.kind == y.kind && (x.kind == Kpercent || x.kind == Kdimension) && lower(x.s) == lower(y.s))
		return ref Tok(x.kind, x.s, x.n + y.n, 0, nil, nil);
	(ok0, p0, l0, h0) := linear1(x);
	(ok1, p1, l1, h1) := linear1(y);
	if(ok0 && ok1) {
		if(h0 || h1)
			return sumlen(p0 + p1, l0 + l1);
		return ref Tok(Kdimension, "px", l0 + l1, 0, nil, nil);
	}
	if(lengthish(x) && lengthish(y))
		return trim(css->tokenize("calc(" + css->tostring(array[] of {x}) + " + " + css->tostring(array[] of {y}) + ")"))[0];
	(xa, ya) := (array[] of {x}, array[] of {y});
	if(iscolorv(xa) && iscolorv(ya)) {
		(ok0, c0) := color(xa);
		(ok1, c1) := color(ya);
		if(!ok0 || !ok1 || c0 == Ccurrent || c1 == Ccurrent)
			return nil;
		(a0, a1) := (real (c0 & 255) / 255.0, real (c1 & 255) / 255.0);
		al := fmin(1.0, a0 + a1);
		w := array[3] of int;
		for(i := 0; i < 3; i++) {
			w[i] = 0;
			if(al > 0.0)
				w[i] = int ((real (c0 >> (24 - 8*i) & 255) * a0 + real (c1 >> (24 - 8*i) & 255) * a1) / al + 1e-6);
		}
		# (its parts may be past 255, for what is mixed of it: Sumcolour says so)
		sc := trim(css->tokenize(sys->sprint("rgba(%d, %d, %d, %.6g)", w[0], w[1], w[2], al)))[0];
		return ref Tok(sc.kind, sc.s, Sumcolour, 0, sc.kids, nil);
	}
	if(x.kind == y.kind && (x.kind == Kident || x.kind == Kcomma || x.kind == Kdelim) && lower(x.s) == lower(y.s))
		return x;
	if(x.kind == Kfunction && y.kind == Kfunction && x.s == y.s && x.s != "var" && x.s != "url") {
		k := addlist(x.kids, y.kids);
		if(k != nil)
			return ref Tok(Kfunction, x.s, 0.0, 0, k, nil);
	}
	return nil;
}

# a shadow's parts: whether inset, its colour, and four lengths (three
# for a text's) as tokens; ok 0 for what is none
shadowparts(v: array of ref Tok): (int, int, ref Tok, array of ref Tok)
{
	x := nows(v);
	zero := ref Tok(Kdimension, "px", 0.0, 0, nil, nil);
	l := array[4] of {* => zero};
	c := ref Tok(Kident, "currentcolor", 0.0, 0, nil, nil);
	(n, inset) := (0, 0);
	for(i := 0; i < len x; i++)
		if(x[i].kind == Kident && lower(x[i].s) == "inset")
			inset = 1;
		else if(lengthish(x[i]) && !iscolorv(x[i:i+1])) {
			if(n >= 4)
				return (0, 0, nil, nil);
			l[n++] = x[i];
		} else if(iscolorv(x[i:i+1]))
			c = x[i];
		else
			return (0, 0, nil, nil);
	return (n >= 2, inset, c, l);
}

# two lists of shadows (Backgrounds 3 §4.6), the shorter going on with
# ones that are nothing; nil if one is inset where the other is not
mixshadows(pn: string, a, b: array of ref Tok, q: real): array of ref Tok
{
	(x, y) := (commas(a), commas(b));
	if(ident(a) == "none")
		x = nil;
	if(ident(b) == "none")
		y = nil;
	nothing := css->tokenize("transparent 0px 0px 0px 0px");
	s := "";
	while(x != nil || y != nil) {
		(u, v) := (nothing, nothing);
		if(x != nil)
			u = hd x;
		if(y != nil)
			v = hd y;
		(ok0, i0, c0, l0) := shadowparts(u);
		(ok1, i1, c1, l1) := shadowparts(v);
		if(!ok0 || !ok1 || i0 != i1 && x != nil && y != nil)
			return nil;
		if(s != "")
			s += ", ";
		c := c0;
		if(css->tostring(array[] of {c0}) != css->tostring(array[] of {c1}))
			c = interp1(c0, c1, q);
		if(c == nil)
			return nil;
		s += css->tostring(array[] of {c});
		for(i := 0; i < 4; i++) {
			if(i == 3 && pn == "text-shadow")
				break;
			t := interp1(l0[i], l1[i], q);
			if(t == nil)
				return nil;
			if(i == 2 && t.n < 0.0)
				t = ref Tok(t.kind, t.s, 0.0, 0, nil, nil);
			s += " " + css->tostring(array[] of {t});
		}
		if(i0 || i1)
			s += " inset";
		if(x != nil)
			x = tl x;
		if(y != nil)
			y = tl y;
	}
	return trim(css->tokenize(s));
}

# interpolate for property pn: transforms and shapes have ways of their own
# whether v says infinity
namesinf(v: array of ref Tok): int
{
	for(i := 0; i < len v; i++)
		if(v[i].kids != nil && namesinf(v[i].kids) ||
		   v[i].kind == Kident && (lower(v[i].s) == "infinity" || lower(v[i].s) == "-infinity"))
			return 1;
	return 0;
}

# between two lengths of which one is said to be infinite: a part of it is
# as far (calc-interpolation; what a transition is between has been computed,
# and is a number). nil for what are not lengths
infmix(a, b: array of ref Tok, q: real): array of ref Tok
{
	(a, b) = (nows(a), nows(b));
	if(len a != 1 || len b != 1 || !lengthish(a[0]) || !lengthish(b[0]))
		return nil;
	(oa, x) := length(a, movctx);
	(ob, y) := length(b, movctx);
	if(!oa || !ob || x.kind != Lpx || y.kind != Lpx)
		return nil;
	s := 0.0;
	if(math->fabs(x.px) >= CALCMAX)
		s += x.px * (1.0 - q);
	if(math->fabs(y.px) >= CALCMAX)
		s += y.px * q;
	if(s > 0.0)
		return css->tokenize("calc(infinity * 1px)");
	if(s < 0.0)
		return css->tokenize("calc(-infinity * 1px)");
	return nil;
}

interprop(pn: string, a, b: array of ref Tok, q: real): array of ref Tok
{
	case pn {
	"overflow-clip-margin" or "counter-reset" or "counter-set" or "counter-increment" or
	"grid-row-start" or "grid-row-end" or "grid-column-start" or "grid-column-end" or "grid-auto-columns" or "grid-auto-rows" or "initial-letter" =>
		if(q < 0.5)	# (discrete)
			return a;
		return b;
	}
	if(prefix(pn, "--") && ((pr := propof(pn)) == nil || pr.syntax == "*")) {	# (of no type: discrete, Variables 2 2)
		if(q < 0.5)
			return a;
		return b;
	}
	if(q != 0.0 && q != 1.0 && (namesinf(a) || namesinf(b)) && (i := infmix(a, b, q)) != nil)
		return i;
	r := interpropn(pn, a, b, q);
	if(r == nil)
		return nil;
	if(prefix(pn, "--"))
		r = taintedby(r, a, b);
	return inrange(pn, r);
}

# r, a value worked out, as pn takes it: whole numbers, none past an end
inrange(pn: string, r: array of ref Tok): array of ref Tok
{
	if((least := wholefrom(pn)) != Notwhole) {
		w := array[len r] of ref Tok;
		for(i := 0; i < len r; i++) {
			w[i] = r[i];
			if(r[i].kind == Knumber)
				w[i] = ref Tok(Knumber, nil, fmax(real least, math->floor(r[i].n + 0.5 + 1e-4)), 1, nil, nil);
		}
		return w;
	}
	if(pn == "font-weight" && len r == 1 && r[0].kind == Knumber && (r[0].n < 1.0 || r[0].n > 1000.0))
		return array[] of {num1(fmax(1.0, fmin(1000.0, r[0].n)))};
	if(pn == "zoom" && len r == 1 && r[0].kind == Knumber && r[0].n <= 1e-6)
		return array[] of {num1(1.0)};
	if(nonneg(pn))
		return atleast0(r);
	if(suffix(pn, "opacity") && len r == 1 && r[0].kind == Knumber && (r[0].n < 0.0 || r[0].n > 1.0))
		return array[] of {num1(fmax(0.0, fmin(1.0, r[0].n)))};
	if((pn == "filter" || pn == "backdrop-filter") && ident(r) == nil) {
		w := array[len r] of ref Tok;
		for(i := 0; i < len r; i++) {
			w[i] = r[i];
			if(r[i].kind == Kfunction && lower(r[i].s) != "hue-rotate" && len (k := nows(r[i].kids)) == 1 && k[0].kind == Knumber && k[0].n < 0.0)
				w[i] = ref Tok(Kfunction, r[i].s, 0.0, 0, array[] of {num1(0.0)}, nil);
		}
		return w;
	}
	return r;
}

# the least whole number a property of whole numbers takes; Notwhole
# for one that is not
Notwhole: con -16r7fffffff;
wholefrom(pn: string): int
{
	if(prefix(pn, "--")) {
		if((pr := propof(pn)) != nil && index(pr.syntax, "<integer>", 0) >= 0)
			return -16r3fffffff;
		return Notwhole;
	}
	case pn {
	"z-index" or "order" or "reading-order" or "math-depth" =>	return Notwhole + 1;
	"column-count" or "orphans" or "widows" or "-webkit-line-clamp" or "line-clamp" =>	return 1;
	"hyphenate-limit-chars" or "hyphenate-limit-lines" =>	return 0;
	}
	return Notwhole;
}

# a width to a height, as one number: whether it says auto too, and 0
# where there is no ratio (auto alone, or one of nothing)
ratioof(v: array of ref Tok): (int, real)
{
	(auto, n) := (0, 0);
	r := array[2] of {* => 1.0};
	for(i := 0; i < len v; i++)
		if(v[i].kind == Kident && lower(v[i].s) == "auto")
			auto = 1;
		else if(v[i].kind == Knumber && n < 2)
			r[n++] = v[i].n;
		else if(v[i].kind != Kdelim)
			return (auto, 0.0);
	if(n == 0 || r[0] <= 0.0 || r[1] <= 0.0)
		return (auto, 0.0);
	return (auto, r[0] / r[1]);
}

palettesaid(v: array of ref Tok): string
{
	if((s := ident(v)) == "initial" || s == "unset")
		return "normal";
	return css->tostring(trim(v));
}

# two font-variation-settings of the same axes mixed, or b's added to a's;
# nil where their axes are not the same
mixvars(a, b: array of ref Tok, q: real, sum: int): array of ref Tok
{
	(x, y) := (axesof(a), axesof(b));
	if(x == nil || len x != len y)
		return nil;
	s := "";
	for(; x != nil; x = tl x) {
		(tag, v) := hd x;
		for(l := y; l != nil && (hd l).t0 != tag; l = tl l)
			;
		if(l == nil)
			return nil;
		w := (hd l).t1;
		if(sum)
			v += w;
		else
			v += (w - v) * q;
		if(s != "")
			s += ", ";
		s += sys->sprint("\"%s\" %.17g", tag, math->rint(fmax(-3.40282e38, fmin(3.40282e38, v)) * 1.0e3) / 1.0e3);	# (a timing function said to six places is no nearer)
	}
	return css->tokenize(s);
}

# the axes set, each once with the last value given it
axesof(v: array of ref Tok): list of (string, real)
{
	x := nows(v);
	r, o: list of (string, real);
	for(i := 0; i + 1 < len x; i += 3) {
		if(x[i].kind != Kstring || x[i+1].kind != Knumber)
			return nil;
		o = nil;
		for(; r != nil; r = tl r)
			if((hd r).t0 != x[i].s)
				o = hd r :: o;
		for(; o != nil; o = tl o)
			r = hd o :: r;
		r = (x[i].s, x[i+1].n) :: r;
	}
	for(; r != nil; r = tl r)
		o = hd r :: o;
	return o;
}

# a font-style's slope in degrees; 0 of the two for italic
slantof(v: array of ref Tok): (int, real)
{
	v = nows(v);
	if(len v == 1 && ident(v) == "normal")
		return (1, 0.0);
	if(len v == 0 || v[0].kind != Kident || lower(v[0].s) != "oblique")
		return (0, 0.0);
	if(len v == 1)
		return (1, 14.0);
	(ok, a) := angle(v[1:], nil);
	return (ok, a * 180.0 / Math->Pi);
}

autosaid(auto: int): string
{
	if(auto)
		return "auto ";
	return "";
}

# whether a circle's or an ellipse's radii are lengths, which mix;
# closest-side and its like do not
lenradii(v: array of ref Tok): int
{
	for(i := 0; i < len v; i++) {
		if(v[i].kind != Kfunction || (nm := lower(v[i].s)) != "circle" && nm != "ellipse")
			continue;
		k := nows(v[i].kids);
		if(len k == 0 || k[0].kind == Kident)
			return 0;
		if(nm == "ellipse" && len k > 1 && k[1].kind == Kident)
			return 0;
	}
	return 1;
}

isinset(t: ref Tok): int
{
	return t.kind == Kfunction && ((s := lower(t.s)) == "inset" || s == "rect" || s == "xywh");
}

ispoly(t: ref Tok): int
{
	return t.kind == Kfunction && lower(t.s) == "polygon";
}

# two polygons, where one alone has its corners rounded or says its
# rule: both said to be, by 0px
aspolys(x, y: ref Tok): (ref Tok, ref Tok)
{
	(fx, rx, px) := polyhead(x);
	(fy, ry, py) := polyhead(y);
	if(fx != fy || rx == nil && ry == nil)
		return (x, y);
	zero := ref Tok(Kdimension, "px", 0.0, 0, nil, nil);
	if(rx == nil)
		rx = zero;
	if(ry == nil)
		ry = zero;
	return (polyof(fx, rx, px), polyof(fx, ry, py));
}

polyhead(t: ref Tok): (string, ref Tok, array of ref Tok)
{
	rule := "nonzero";
	k := t.kids;
	for(i := 0; i < len k && k[i].kind != Kcomma; i++)
		;
	h := nows(k[0:i]);
	if(len h == 0 || h[0].kind != Kident)
		return (rule, nil, k);
	r: ref Tok;
	for(j := 0; j < len h; j++)
		case lower(h[j].s) {
		"evenodd" =>	rule = "evenodd";
		"round" =>
			if(j + 1 < len h)
				r = h[++j];
		}
	if(i < len k)
		i++;
	return (rule, r, k[i:]);
}

polyof(rule: string, r: ref Tok, pts: array of ref Tok): ref Tok
{
	h := css->tokenize(rule + " round 0px, ");
	for(i := 0; i < len h; i++)
		if(h[i].kind == Kdimension)
			h[i] = r;
	return ref Tok(Kfunction, "polygon", 0.0, 0, join2(h, trim(pts)), nil);
}

# two of inset(), rect() and xywh() as the insets they are, with as many
# arguments as one another (Shapes 1 4.1, 5)
asinsets(x, y: ref Tok): (ref Tok, ref Tok)
{
	(a, r) := insetargs(x);
	(b, s) := insetargs(y);
	if(a == nil || b == nil)
		return (x, y);
	if(lower(x.s) == "inset" && lower(y.s) == "inset" && len nows(x.kids) == len nows(y.kids) && (r == nil) == (s == nil))
		return (x, y);
	if(r == nil && s != nil)
		r = array[8] of {* => ref Tok(Kdimension, "px", 0.0, 0, nil, nil)};
	if(s == nil && r != nil)
		s = array[8] of {* => ref Tok(Kdimension, "px", 0.0, 0, nil, nil)};
	return (insetfn(a, r), insetfn(b, s));
}

insetfn(a, r: array of ref Tok): ref Tok
{
	v := spaced(a);
	if(r != nil) {
		v = join2(v, css->tokenize(" round "));
		v = join2(v, join2(spaced(r[0:4]), join2(css->tokenize(" / "), spaced(r[4:]))));
	}
	return ref Tok(Kfunction, "inset", 0.0, 0, v, nil);
}

insetargs(t: ref Tok): (array of ref Tok, array of ref Tok)
{
	k := nows(t.kids);
	for(n := 0; n < len k && k[n].kind != Kident || n < len k && lower(k[n].s) == "auto"; n++)
		;
	r: array of ref Tok;
	if(n + 1 < len k) {
		r = array[8] of ref Tok;
		w := k[n+1:];
		for(m := 0; m < len w && !(w[m].kind == Kdelim && w[m].s == "/"); m++)
			;
		h := fourtoks(w[0:m]);
		v := h;
		if(m < len w)
			v = fourtoks(w[m+1:]);
		if(h == nil || v == nil)
			return (nil, nil);
		r[0:] = h;
		r[4:] = v;
	}
	k = k[0:n];
	nm := lower(t.s);
	if(nm == "inset")
		return (fourtoks(k), r);
	if(n != 4)
		return (nil, nil);
	if(nm == "rect") {
		zero := trim(css->tokenize("0%"))[0];
		a := array[] of {k[0], k[1], k[2], k[3]};
		for(i := 0; i < 4; i++)
			if(a[i].kind == Kident)
				a[i] = zero;
			else if(i == 1 || i == 2)
				a[i] = pastend(a[i], nil);
		return (a, r);
	}
	return (array[] of {k[1], pastend(k[0], k[2]), pastend(k[1], k[3]), k[0]}, r);
}

pastend(a, b: ref Tok): ref Tok
{
	s := "calc(100% - " + css->tostring(array[] of {a});
	if(b != nil)
		s += " - " + css->tostring(array[] of {b});
	return trim(css->tokenize(s + ")"))[0];
}

fourtoks(a: array of ref Tok): array of ref Tok
{
	case len a {
	1 =>	return array[] of {a[0], a[0], a[0], a[0]};
	2 =>	return array[] of {a[0], a[1], a[0], a[1]};
	3 =>	return array[] of {a[0], a[1], a[2], a[1]};
	4 =>	return a;
	}
	return nil;
}

# a circle, an ellipse or an inset with no negative radius
radii0(v: array of ref Tok): array of ref Tok
{
	r := array[len v] of ref Tok;
	for(i := 0; i < len v; i++) {
		r[i] = v[i];
		if(v[i].kind != Kfunction)
			continue;
		k := v[i].kids;
		n := 0;
		case lower(v[i].s) {
		"circle" or "ellipse" =>
			while(n < len k && k[n].kind != Kident)
				n++;
			r[i] = ref Tok(Kfunction, v[i].s, 0.0, 0, join2(atleast0(k[0:n]), k[n:]), nil);
		"inset" =>
			while(n < len k && k[n].kind != Kident)
				n++;
			r[i] = ref Tok(Kfunction, v[i].s, 0.0, 0, join2(k[0:n], atleast0(k[n:])), nil);
		}
	}
	return r;
}

join2(a, b: array of ref Tok): array of ref Tok
{
	r := array[len a + len b] of ref Tok;
	r[0:] = a;
	r[len a:] = b;
	return r;
}

interpropn(pn: string, a, b: array of ref Tok, q: real): array of ref Tok
{
	if(a == nil || b == nil)
		return nil;
	if(iswide(a) != nil || iswide(b) != nil || css->tostring(a) == css->tostring(b))
		return interpolate(a, b, q);
	(x, y) := (nows(a), nows(b));
	r: array of ref Tok;
	case pn {
	"display" =>	# shown all the while it is going to or from none (Display 4 §2.9)
		if(q > 0.0 && q < 1.0 && ident(a) == "none")
			return b;
		if(q < 1.0 && ident(b) == "none")
			return a;
		if(q <= 0.0)
			return a;
	"filter" or "backdrop-filter" =>
		r = mixfilters(x, y, q);
	"box-shadow" or "text-shadow" =>
		r = mixshadows(pn, a, b, q);
	"visibility" =>	# shown all the way to and from it (Display 4 (4))
		if(q < 1.0 && ident(a) == "visible")
			return a;
		if(q > 0.0 && ident(b) == "visible")
			return b;
	"content-visibility" =>
		if(q > 0.0 && ident(a) == "hidden")
			return b;
		if(q < 1.0 && ident(b) == "hidden")
			return a;
	"border-shape" =>
		# (one shape is the outer and the inner)
		if(ident(a) == "none" || ident(b) == "none")
			break;
		if(len x == 1 && len y > 1)
			a = css->tokenize(css->tostring(x) + " half-border-box " + css->tostring(x) + " half-border-box");
		else if(len y == 1 && len x > 1)
			b = css->tokenize(css->tostring(y) + " half-border-box " + css->tostring(y) + " half-border-box");
	"border-image-slice" or "border-image-width" or "border-image-outset" or "border-spacing" or "contain-intrinsic-size" or
	"mask-border-slice" or "mask-border-width" or "mask-border-outset" or
	"border-top-left-radius" or "border-top-right-radius" or "border-bottom-left-radius" or "border-bottom-right-radius" =>
		r = interplist(full(pn, a), full(pn, b), q);
		if(r != nil && prefix(pn, "mask-border-"))
			r = evened(r, nil);
	"background-image" or "border-image-source" or "mask-image" or "list-style-image" or "mask-border-source" =>
		# (images do not mix: one, then the other, as in Chromium)
		if(q < 0.5)
			return a;
		return b;
	"transform" =>
		r = mixtransforms(x, y, q);
	"rotate" =>
		r = mixrotates(x, y, q);
	"corner-top-left-shape" or "corner-top-right-shape" or "corner-bottom-right-shape" or "corner-bottom-left-shape" =>
		r = mixcorner(x, y, q);
	"column-rule-width" or "row-rule-width" or "column-rule-color" or "row-rule-color" =>
		r = mixrules(a, b, q);
	"interest-delay-start" or "interest-delay-end" =>
		if(len x == 1 && len y == 1 && x[0].kind == Kdimension && y[0].kind == Kdimension) {
			(s, t) := (x[0].n, y[0].n);
			if(lower(x[0].s) == "ms")
				s /= 1000.0;
			if(lower(y[0].s) == "ms")
				t /= 1000.0;
			return array[] of {ref Tok(Kdimension, "s", s + (t - s) * q, 0, nil, nil)};
		}
	"zoom" =>	# a percentage is a number of it
		(a, b) = (zoomnum(a), zoomnum(b));
	"letter-spacing" or "word-spacing" or "vertical-align" =>
		# normal and baseline are a length of none
		zero := array[] of {ref Tok(Kdimension, "px", 0.0, 0, nil, nil)};
		if((w := ident(a)) == "normal" || w == "baseline")
			a = zero;
		if((w = ident(b)) == "normal" || w == "baseline")
			b = zero;
	"font-palette" =>
		# (Fonts 4 §9.2.1: a mix of the two)
		(s, t) := (palettesaid(a), palettesaid(b));
		if(q <= 0.0 || s == t)
			return css->tokenize(s);
		if(q >= 1.0)
			return css->tokenize(t);
		q = real (big (q * 1000000.0)) / 10000.0;	# (a percentage, by the ten thousandth)
		if(q == 50.0)
			return css->tokenize("palette-mix(" + s + ", " + t + ")");
		return css->tokenize(sys->sprint("palette-mix(%s %.6g%%, %s %.6g%%)", s, 100.0 - q, t, q));
	"font-variation-settings" =>
		if((r = mixvars(a, b, q, 0)) == nil) {
			if(q < 0.5)
				return a;
			return b;
		}
		return r;
	"font-style" =>
		# normal is oblique 0deg (Fonts 4 §2.4)
		(ok, s) := slantof(a);
		(ok1, t) := slantof(b);
		if(!ok || !ok1) {
			if(q < 0.5)
				return a;
			return b;
		}
		s = fmax(-90.0, fmin(90.0, s + (t - s) * q));
		if(s == 0.0)
			return css->tokenize("normal");
		return css->tokenize(sys->sprint("oblique %.17gdeg", s));
	"aspect-ratio" =>
		# by the logarithm of its ratio (Values 4 §5.10)
		(a0, r0) := ratioof(x);
		(a1, r1) := ratioof(y);
		if(a0 == a1 && r0 > 0.0 && r1 > 0.0) {
			s := sys->sprint("%.17g / 1", math->exp(math->log(r0) + (math->log(r1) - math->log(r0)) * q));
			if(a0)
				s = "auto " + s;
			return css->tokenize(s);
		}
		if(q < 0.5)
			return a;
		return b;
	"transform-origin" or "perspective-origin" =>
		(x, y) = (origin3(pn, x), origin3(pn, y));
		r = interplist(spaced(x), spaced(y), q);
	"translate" or "scale" =>
		zero := ref Tok(Kdimension, "px", 0.0, 0, nil, nil);
		if(pn == "scale") {
			zero = ref Tok(Knumber, nil, 1.0, 0, nil, nil);
			(x, y) = (numbers(x), numbers(y));
		}
		n := len x;
		if(len y > n)
			n = len y;
		r = interplist(spaced(filled(x, n, zero)), spaced(filled(y, n, zero)), q);
	"clip-path" or "shape-outside" or "offset-path" =>
		if(len x != len y)
			break;
		m := array[len x] of ref Tok;
		if(!lenradii(x) || !lenradii(y)) {
			if(q < 0.5)
				return a;
			return b;
		}
		(u, v) := (m, array[len y] of ref Tok);
		for(i := 0; i < len x; i++) {
			(u[i], v[i]) = (x[i], y[i]);
			if(isinset(x[i]) && isinset(y[i]))
				(u[i], v[i]) = asinsets(x[i], y[i]);
			else if(ispoly(x[i]) && ispoly(y[i]))
				(u[i], v[i]) = aspolys(x[i], y[i]);
			else if(!ispath(x[i]) || !ispath(y[i]))
				(u[i], v[i]) = (asshape(x[i]), asshape(y[i]));
		}
		r = interplist(u, v, q);
		if(r != nil)
			r = radii0(r);
	"text-decoration-inset" =>
		# auto goes as the length it is, half the line's thickness, which
		# is no pixel at a text's ordinary sizes
		if(ident(a) == "auto")
			x = a = array[] of {ref Tok(Kdimension, "px", 0.0, 0, nil, nil)};
		if(ident(b) == "auto")
			y = b = array[] of {ref Tok(Kdimension, "px", 0.0, 0, nil, nil)};
		if(len x == 1 && len y == 2)
			a = spaced(array[] of {x[0], x[0]});
		if(len y == 1 && len x == 2)
			b = spaced(array[] of {y[0], y[0]});
	"width" or "height" or "min-width" or "min-height" or "max-width" or "max-height" or "flex-basis" or
	"inline-size" or "block-size" or "min-inline-size" or "min-block-size" or "max-inline-size" or "max-block-size" =>
		if(iscalcsize(a) || iscalcsize(b))
			r = mixsizes(a, b, q);
	"grid-template-columns" or "grid-template-rows" =>
		if((r = mixtracks(x, y, q, 0)) == nil) {
			if(q < 0.5)
				return a;
			return b;
		}
	"stroke-dasharray" =>
		# each as often as makes them as long as one another (SVG 2 §13.5.6)
		(x, y) = (uncommaed(x), uncommaed(y));
		if(len x == 0 || len y == 0 || x[0].kind == Kident || y[0].kind == Kident)
			break;
		n := len x;
		while(n % len y != 0 && n < 1000)
			n += len x;
		s := "";
		for(i := 0; i < n; i++) {
			if((t := interp1(x[i % len x], y[i % len y], q)) == nil)
				return nil;
			if(i > 0)
				s += ", ";
			s += css->tostring(atleast0(array[] of {t}));
		}
		return trim(css->tokenize(s));
	"offset-rotate" =>
		# auto and an angle, or an angle alone (Motion Path 1 §2.4)
		(k0, d0) := turnedby(x);
		(k1, d1) := turnedby(y);
		if(k0 < 0 || k0 != k1)
			break;
		s := sys->sprint("%.17gdeg", d0 + (d1 - d0) * q);
		if(k0)
			s = "auto " + s;
		r = css->tokenize(s);
	}
	if(r != nil)
		return r;
	if(rounds(pn)) {
		if((r = mixround(pn, a, b, q, 0)) != nil)
			return r;
		if(q < 0.5)
			return a;
		return b;
	}
	return interpolate(a, b, q);
}

# offset-rotate's value: whether it turns with the path, -1 if it is
# none, and by how many degrees
turnedby(x: array of ref Tok): (int, real)
{
	(auto, d) := (0, 0.0);
	for(i := 0; i < len x; i++) {
		if(x[i].kind == Kident) {
			auto = 1;
			case lower(x[i].s) {
			"auto" =>	;
			"reverse" =>	d += 180.0;
			* =>	return (-1, 0.0);
			}
			continue;
		}
		(ok, a) := angle(x[i:i+1], nil);
		if(!ok)
			return (-1, 0.0);
		d += a * 180.0 / Math->Pi;
	}
	return (auto, d);
}

# v with each calculation of a number that number
# (scale-animation-with-var-001)
numbers(v: array of ref Tok): array of ref Tok
{
	r := array[len v] of ref Tok;
	for(i := 0; i < len v; i++) {
		r[i] = v[i];
		if(v[i].kind == Kfunction || v[i].kind == Kpercent) {
			(ok, n) := number(v[i:i+1], nil);
			if(v[i].kind == Kpercent)
				(ok, n) = (1, v[i].n / 100.0);
			if(ok)
				r[i] = num1(n);
		}
	}
	return r;
}

# translate's and scale's values made n of them: none is zero of each,
# one scale is x's and y's
filled(v: array of ref Tok, n: int, zero: ref Tok): array of ref Tok
{
	r := array[n] of {* => zero};
	if(len v == 1 && v[0].kind == Kident)
		return r;
	r[0:] = v;
	if(len v == 1 && n > 1 && zero.kind == Knumber)
		r[1] = v[0];
	return r;
}

spaced(v: array of ref Tok): array of ref Tok
{
	if(len v < 2)
		return v;
	r := array[2*len v - 1] of ref Tok;
	for(i := 0; i < len r; i++)
		if(i & 1)
			r[i] = ref Tok(Kws, " ", 0.0, 0, nil, nil);
		else
			r[i] = v[i/2];
	return r;
}

# Two transforms (Transforms 1 §12, 2 §13): function by function while
# they are of one kind, a list that ends early going on with functions
# that do nothing; from the first pair that is not, the rest of each as
# one matrix
listor0(l: array of ref Tok): array of ref Tok
{
	if(len l == 0)
		return css->tokenize("none");
	return spaced(l);
}

# whether t is a matrix with nothing across (a determinant of 0)
flatmat(t: ref Tok): int
{
	nm := lower(t.s);
	if(nm != "matrix" && nm != "matrix3d")
		return 0;
	m := array[16] of {* => 0.0};
	n := 0;
	for(l := commas(t.kids); l != nil; l = tl l) {
		v := trim(hd l);
		if(len v != 1 || v[0].kind != Knumber || n == 16)
			return 0;
		m[n++] = v[0].n;
	}
	d := m[0]*m[3] - m[1]*m[2];
	if(nm == "matrix3d")
		d = m[15] * (m[0]*(m[5]*m[10] - m[6]*m[9]) - m[4]*(m[1]*m[10] - m[2]*m[9]) + m[8]*(m[1]*m[6] - m[2]*m[5]));
	return math->fabs(d) < 1e-14;
}

# transform b accumulated on a: function by function where they are of a
# kind, as matrices from the first two that are not
piledtransforms(a, b: array of ref Tok): array of ref Tok
{
	s := "";
	n := len a;
	if(len b > n)
		n = len b;
	for(i := 0; i < n; i++) {
		if(i >= len a) {
			s += " " + css->tostring(spaced(b[i:]));
			break;
		}
		if(i >= len b) {
			s += " " + css->tostring(spaced(a[i:]));
			break;
		}
		t := piledfn(a[i], b[i]);
		if(t == nil) {
			s += " -x-mix(" + css->tostring(spaced(a[i:])) + ", " + css->tostring(spaced(b[i:])) + ", pile)";
			break;
		}
		s += " " + css->tostring(array[] of {t});
	}
	return trim(css->tokenize(s));
}

piledfn(x, y: ref Tok): ref Tok
{
	(f, g) := (lower(x.s), lower(y.s));
	if(f == "skew" && (g == "skewx" || g == "skewy")) {	# (a style's skewX is said as skew(x, 0): tftext)
		k := nows(axes(x, "0deg"));
		if(g == "skewx" && k[2].n == 0.0 && k[2].kind == Kdimension)
			x = ref Tok(Kfunction, g, 0.0, 0, k[0:1], nil);
		else if(g == "skewy" && k[0].n == 0.0 && k[0].kind == Kdimension)
			x = ref Tok(Kfunction, g, 0.0, 0, k[2:3], nil);
		f = lower(x.s);
	}
	if(prefix(f, "translate") && prefix(g, "translate")) {
		if((k := addlist(axes(x, "0px"), axes(y, "0px"))) != nil)
			return ref Tok(Kfunction, "translate3d", 0.0, 0, k, nil);
	} else if(prefix(f, "scale") && prefix(g, "scale")) {
		(u, v) := (nows(axes(x, "1")), nows(axes(y, "1")));
		s := "scale3d(";
		for(i := 0; i < 5; i += 2) {
			if(u[i].kind != Knumber || v[i].kind != Knumber)
				return nil;
			if(i > 0)
				s += ", ";
			s += sys->sprint("%.17g", u[i].n + v[i].n - 1.0);
		}
		return css->tokenize(s + ")")[0];
	} else if(prefix(f, "skew") && f == g || f == g && prefix(f, "rotate") && f != "rotate3d") {
		(u, v) := (commas(x.kids), commas(y.kids));
		s := f + "(";
		for(; u != nil || v != nil; ) {
			if(u != nil && v != nil)
				s += "calc(" + css->tostring(hd u) + " + " + css->tostring(hd v) + ")";
			else if(u != nil)
				s += css->tostring(hd u);
			else
				s += css->tostring(hd v);
			if(u != nil)
				u = tl u;
			if(v != nil)
				v = tl v;
			if(u != nil || v != nil)
				s += ", ";
		}
		return css->tokenize(s + ")")[0];
	} else if(prefix(f, "rotate") && prefix(g, "rotate")) {
		(ok, u) := axisangle(x);
		(ok1, v) := axisangle(y);
		if(ok && ok1 && u[0] == v[0] && u[1] == v[1] && u[2] == v[2])
			return css->tokenize(sys->sprint("rotate3d(%.17g, %.17g, %.17g, %.17grad)", u[0], u[1], u[2], u[3] + v[3]))[0];
	} else if(f == "perspective" && f == g) {
		(ok, u) := perspinv(x);
		(ok1, v) := perspinv(y);
		if(ok && ok1 && u + v > 0.0)
			return css->tokenize(sys->sprint("perspective(%.17gpx)", 1.0 / (u + v)))[0];
	}
	return nil;
}

# filter b accumulated on a: function by function, if one begins as the
# other does; b alone if not (Filter Effects 1 §11)
piledfilters(a, b: array of ref Tok): array of ref Tok
{
	s := "";
	for(i := 0; i < len a || i < len b; i++) {
		if(i >= len a)
			return css->tokenize(s + " " + css->tostring(spaced(b[i:])));
		if(i >= len b)
			return css->tokenize(s + " " + css->tostring(spaced(a[i:])));
		(x, y) := (a[i], b[i]);
		if(x.kind != Kfunction || y.kind != Kfunction || lower(x.s) != lower(y.s) || x.s == "url")
			return spaced(b);
		(u, v) := (nows(x.kids), nows(y.kids));
		less := 0;
		case lower(x.s) {
		"brightness" or "contrast" or "saturate" or "opacity" =>
			less = 1;
		"drop-shadow" =>
			(ok0, nil, c0, l0) := shadowparts(u);
			(ok1, nil, c1, l1) := shadowparts(v);
			if(!ok0 || !ok1)
				return spaced(b);
			c := add1(c0, c1);
			if(c == nil)
				c = c1;
			t := css->tostring(array[] of {c});
			for(k := 0; k < 3; k++)
				t += " calc(" + css->tostring(array[] of {l0[k]}) + " + " + css->tostring(array[] of {l1[k]}) + ")";
			s += " drop-shadow(" + t + ")";
			continue;
		}
		if(len u != 1 || len v != 1)
			return spaced(b);
		if(u[0].kind == Kpercent)
			u = array[] of {num1(u[0].n / 100.0)};
		if(v[0].kind == Kpercent)
			v = array[] of {num1(v[0].n / 100.0)};
		if(u[0].kind == Knumber && v[0].kind == Knumber) {
			case lower(x.s) {
			"grayscale" or "sepia" or "invert" or "opacity" =>
				(u, v) = (array[] of {num1(fmin(u[0].n, 1.0))}, array[] of {num1(fmin(v[0].n, 1.0))});
			}
			s += sys->sprint(" %s(%.17g)", lower(x.s), u[0].n + v[0].n - real less);
			continue;
		}
		t := "calc(" + css->tostring(u) + " + " + css->tostring(v);
		if(less)
			t += " - 1";
		s += " " + lower(x.s) + "(" + t + "))";
	}
	return trim(css->tokenize(s));
}

mixtransforms(a, b: array of ref Tok, q: real): array of ref Tok
{
	if(len a == 1 && a[0].kind == Kident)
		a = nil;
	if(len b == 1 && b[0].kind == Kident)
		b = nil;
	n := len a;
	if(len b > n)
		n = len b;
	s := "";
	for(i := 0; i < n; i++) {
		x, y: ref Tok;
		if(i < len a)
			x = a[i];
		if(i < len b)
			y = b[i];
		if(x != nil && x.kind != Kfunction || y != nil && y.kind != Kfunction)
			return nil;
		if(x == nil)
			x = nothing(y);
		if(y == nil)
			y = nothing(x);
		t := mixfn(x, y, q);
		if(t == nil && (flatmat(x) || flatmat(y))) {
			# (a matrix that cannot be undone does not mix)
			if(q < 0.5)
				return listor0(a);
			return listor0(b);
		}
		if(t == nil && prefix(lower(x.s), "matrix") && lower(x.s) == lower(y.s)) {
			# two matrices: as one, those after them apart
			# (Transforms 2 §10.1; transform-interpolation-matrix)
			s += sys->sprint(" -x-mix(%s, %s, %.17g)", css->tostring(array[] of {x}), css->tostring(array[] of {y}), q);
			continue;
		}
		if(t == nil) {
			(ra, rb) := (array[0] of ref Tok, array[0] of ref Tok);
			if(i < len a)
				ra = a[i:];
			if(i < len b)
				rb = b[i:];
			s += sys->sprint(" -x-mix(%s, %s, %.17g)", css->tostring(ra), css->tostring(rb), q);
			break;
		}
		s += " " + css->tostring(array[] of {t});
	}
	return trim(css->tokenize(s));
}

# Two filter lists (Filter Effects 1 �12.1): function by function while
# they are of one kind, the shorter going on with ones that do nothing;
# nil if they differ: one, then the other
mixfilters(a, b: array of ref Tok, q: real): array of ref Tok
{
	if(len a == 1 && a[0].kind == Kident)
		a = nil;
	if(len b == 1 && b[0].kind == Kident)
		b = nil;
	n := len a;
	if(len b > n)
		n = len b;
	r := array[n] of ref Tok;
	for(i := 0; i < n; i++) {
		x, y: ref Tok;
		if(i < len a)
			x = a[i];
		if(i < len b)
			y = b[i];
		if(x != nil && (x.kind != Kfunction || x.s == "url") || y != nil && (y.kind != Kfunction || y.s == "url") ||
		   x != nil && y != nil && x.s != y.s)
			return nil;
		nm := "";
		if(x != nil)
			nm = x.s;
		else
			nm = y.s;
		k := interpolate(filterargs(x, nm), filterargs(y, nm), q);
		if(k == nil)
			return nil;
		for(j := 0; j < len k; j++)
			if(k[j].kind == Knumber && (nm == "grayscale" || nm == "sepia" || nm == "invert" || nm == "opacity") && k[j].n > 1.0)
				k[j] = num1(1.0);
			else if(k[j].kind == Knumber && k[j].n < 0.0)
				k[j] = num1(0.0);
			else if(nm == "blur" && k[j].kind == Kdimension && k[j].n < 0.0)
				k[j] = ref Tok(Kdimension, k[j].s, 0.0, 0, nil, nil);
		if(nm == "drop-shadow")
			for((m, h) := (0, 0); h < len k; h++)
				if(k[h].kind == Kdimension && ++m == 3 && k[h].n < 0.0)	# (its blur)
					k[h] = ref Tok(Kdimension, k[h].s, 0.0, 0, nil, nil);
		r[i] = ref Tok(Kfunction, nm, 0.0, 0, k, nil);
	}
	return r;
}

num1(v: real): ref Tok
{
	return ref Tok(Knumber, nil, v, 0, nil, nil);
}

# a filter function's arguments, each there and in one form; for no
# function, those that do nothing
filterargs(t: ref Tok, nm: string): array of ref Tok
{
	k: array of ref Tok;
	if(t != nil)
		k = nows(t.kids);
	case nm {
	"blur" or "hue-rotate" =>
		if(len k > 0)
			return k;
		u := "px";
		if(nm == "hue-rotate")
			u = "deg";
		return array[] of {ref Tok(Kdimension, u, 0.0, 0, nil, nil)};
	"drop-shadow" =>
		zero := ref Tok(Kdimension, "px", 0.0, 0, nil, nil);
		c := ref Tok(Kident, "currentcolor", 0.0, 0, nil, nil);
		if(t == nil)
			c = ref Tok(Kident, "transparent", 0.0, 0, nil, nil);
		l := array[3] of {* => zero};
		n := 0;
		for(i := 0; i < len k; i++)
			if(k[i].kind == Kdimension || k[i].kind == Knumber || k[i].kind == Kfunction && ismathfn(k[i].s)) {
				if(n < 3)
					l[n++] = k[i];
			} else
				c = k[i];
		return spaced(array[] of {l[0], l[1], l[2], c});
	}
	if(len k > 0) {
		if(k[0].kind == Kpercent)
			return array[] of {num1(k[0].n / 100.0)};
		return k;
	}
	if(t != nil || nm == "brightness" || nm == "contrast" || nm == "saturate" || nm == "opacity")
		return array[] of {num1(1.0)};
	return array[] of {num1(0.0)};
}

ismathfn(s: string): int
{
	case s {
	"calc" or "min" or "max" or "clamp" =>
		return 1;
	}
	return 0;
}

# the function of t's kind that does nothing
nothing(t: ref Tok): ref Tok
{
	s := "translate(0px)";
	case lower(t.s) {
	"rotate" or "rotatex" or "rotatey" or "rotatez" or "skewx" or "skewy" or "skew" =>
		s = lower(t.s) + "(0deg)";
	"rotate3d" =>
		s = "rotate3d(0, 0, 1, 0deg)";
	"scale" or "scalex" or "scaley" or "scalez" =>
		s = lower(t.s) + "(1)";
	"scale3d" =>
		s = "scale3d(1, 1, 1)";
	"matrix" =>
		s = "matrix(1, 0, 0, 1, 0, 0)";
	"matrix3d" =>
		s = "matrix3d(1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1)";
	"perspective" =>
		s = "perspective(none)";
	}
	return trim(css->tokenize(s))[0];
}

# v with its angles in degrees
degrees(v: array of ref Tok): array of ref Tok
{
	r := array[len v] of ref Tok;
	for(i := 0; i < len v; i++) {
		r[i] = v[i];
		if(v[i].kind != Kdimension && v[i].kind != Kfunction)
			continue;
		(ok, a) := angle(v[i:i+1], nil);
		if(ok)
			r[i] = ref Tok(Kdimension, "deg", math->rint(a * 180.0 / Math->Pi * 1e10) / 1e10, 0, nil, nil);
	}
	return r;
}

# whether a transform of that name stays in the plane
inplane(f: string): int
{
	return f[len f - 1] != 'd' && f[len f - 1] != 'z';
}

# of x , y , z: x , y
firsttwo(k: array of ref Tok): array of ref Tok
{
	n := 0;
	for(i := 0; i < len k; i++)
		if(k[i].kind == Kcomma && ++n == 2)
			return k[0:i];
	return k;
}

# nm of k, x , y , z: of its own axis alone if both were of that one,
# else what is needed of x , y
ofaxes(f, g, nm: string, k: array of ref Tok): ref Tok
{
	if(f == g)
		case f[len f - 1] {
		'x' =>	return ref Tok(Kfunction, f, 0.0, 0, nows(k)[0:1], nil);
		'y' =>	return ref Tok(Kfunction, f, 0.0, 0, nows(k)[2:3], nil);
		'z' =>	return ref Tok(Kfunction, f, 0.0, 0, nows(k)[4:5], nil);
		}
	if(!inplane(f) || !inplane(g))
		return ref Tok(Kfunction, nm + "3d", 0.0, 0, k, nil);
	k = firsttwo(k);
	w := nows(k);
	if(len w == 3 && (nm == "translate" && (w[2].kind == Kdimension || w[2].kind == Kpercent) && w[2].n == 0.0 ||
	   nm == "scale" && w[0].kind == Knumber && w[2].kind == Knumber && w[0].n == w[2].n))
		k = w[0:1];
	return ref Tok(Kfunction, nm, 0.0, 0, k, nil);
}

mixfn(x, y: ref Tok, q: real): ref Tok
{
	(f, g) := (lower(x.s), lower(y.s));
	k: array of ref Tok;
	if(prefix(f, "translate") && prefix(g, "translate")) {
		k = interplist(axes(x, "0px"), axes(y, "0px"), q);
		if(k != nil)
			return ofaxes(f, g, "translate", k);
	} else if(prefix(f, "scale") && prefix(g, "scale")) {
		k = interplist(axes(x, "1"), axes(y, "1"), q);
		if(k != nil)
			return ofaxes(f, g, "scale", k);
	} else if(prefix(f, "rotate") && prefix(g, "rotate")) {
		(ok, u) := axisangle(x);
		(ok1, v) := axisangle(y);
		if(ok && ok1) {
			r := slerp(u, v, q);
			if(f == "rotate" && g == "rotate") {
				if(r[2] < 0.0)
					r[3] = -r[3];
				return trim(css->tokenize(sys->sprint("rotate(%.17grad)", r[3])))[0];
			}
			for(i := 0; i < 3; i++)
				if(math->fabs(r[i]) < 1e-9)
					r[i] = 0.0;
			if(f == g && f != "rotate3d") {
				if(r[0] + r[1] + r[2] < 0.0)
					r[3] = -r[3];
				return trim(css->tokenize(sys->sprint("%s(%.17grad)", f, r[3])))[0];
			}
			return trim(css->tokenize(sys->sprint("rotate3d(%.17g, %.17g, %.17g, %.17grad)", r[0], r[1], r[2], r[3])))[0];
		}
	} else if(prefix(f, "skew") && f == g) {
		k = interplist(degrees(axes(x, "0deg")), degrees(axes(y, "0deg")), q);
		if(k == nil)
			return nil;
		k = nows(k);	# x , y , z
		if(f == "skewx")
			k = k[0:1];
		else if(f == "skewy")
			k = k[2:3];
		else
			k = k[0:3];
		return ref Tok(Kfunction, f, 0.0, 0, k, nil);
	} else if(f == "perspective" && g == f) {
		# as their matrices go: by 1/d, none 0 and no d under 1px
		# (Transforms 2 §12.1)
		(ok, u) := perspinv(x);
		(ok1, v) := perspinv(y);
		if(ok && ok1) {
			w := u + (v - u) * q;
			if(w <= 0.0)
				return trim(css->tokenize("perspective(none)"))[0];
			if(w > 1.0)
				w = 1.0;
			return trim(css->tokenize(sys->sprint("perspective(%.17gpx)", 1.0 / w)))[0];
		}
	}
	return nil;
}

# 1/d of a perspective() of a length in px, or of none
perspinv(t: ref Tok): (int, real)
{
	w := nows(t.kids);
	if(len w != 1)
		return (0, 0.0);
	if(w[0].kind == Kident && lower(w[0].s) == "none")
		return (1, 0.0);
	if(w[0].kind == Knumber && w[0].n == 0.0)
		return (1, 1.0);
	if(w[0].kind != Kdimension || lower(w[0].s) != "px" || w[0].n < 0.0)
		return (0, 0.0);
	if(w[0].n < 1.0)
		return (1, 1.0);
	return (1, 1.0 / w[0].n);
}

# a function's arguments as x, y and z, those it does not give d
axes(t: ref Tok, d: string): array of ref Tok
{
	dt := trim(css->tokenize(d))[0];
	r := array[5] of {* => dt};
	r[1] = r[3] = ref Tok(Kcomma, ",", 0.0, 0, nil, nil);
	nm := lower(t.s);
	k := 0;
	case nm[len nm - 1] {
	'y' =>	k = 2;
	'z' =>	k = 4;
	}
	n := 0;
	for(l := commas(t.kids); l != nil && k < 5; l = tl l) {
		v := trim(hd l);
		if(len v == 1)
			r[k] = v[0];
		k += 2;
		n++;
	}
	if(nm == "scale" && n == 1)
		r[2] = r[0];
	return r;
}

# a rotate function's axis, a unit vector, and its angle
axisangle(t: ref Tok): (int, array of real)
{
	r := array[] of {0.0, 0.0, 1.0, 0.0};
	l := commas(t.kids);
	case lower(t.s) {
	"rotatex" =>	(r[0], r[2]) = (1.0, 0.0);
	"rotatey" =>	(r[1], r[2]) = (1.0, 0.0);
	"rotate3d" =>
		for(k := 0; k < 3; k++) {
			if(l == nil || len (v := trim(hd l)) != 1 || v[0].kind != Knumber)
				return (0, nil);
			r[k] = v[0].n;
			l = tl l;
		}
	}
	if(l == nil)
		return (0, nil);
	(ok, a) := angle(trim(hd l), nil);
	r[3] = a;
	return (ok, unitaxis(r));
}

unitaxis(r: array of real): array of real
{
	n := math->sqrt(r[0]*r[0] + r[1]*r[1] + r[2]*r[2]);
	if(n == 0.0)
		return array[] of {0.0, 0.0, 1.0, 0.0};
	return array[] of {r[0]/n, r[1]/n, r[2]/n, r[3]};
}

# Two turns: about one axis, the angle; about two, as quaternions
# (Transforms 2 §13)
slerp(a, b: array of real, q: real): array of real
{
	if(a[3] == 0.0)
		a = array[] of {b[0], b[1], b[2], 0.0};
	if(b[3] == 0.0)
		b = array[] of {a[0], a[1], a[2], 0.0};
	d := a[0]*b[0] + a[1]*b[1] + a[2]*b[2];
	if(d > 1.0 - 1e-6)
		return array[] of {a[0], a[1], a[2], a[3] + (b[3] - a[3])*q};
	x := array[4] of real;
	y := array[4] of real;
	for(k := 0; k < 3; k++) {
		x[k] = a[k]*math->sin(a[3]/2.0);
		y[k] = b[k]*math->sin(b[3]/2.0);
	}
	x[3] = math->cos(a[3]/2.0);
	y[3] = math->cos(b[3]/2.0);
	p := x[0]*y[0] + x[1]*y[1] + x[2]*y[2] + x[3]*y[3];
	(u, v) := (1.0 - q, q);
	if(p < 0.0) {
		p = -p;
		v = -v;
	}
	if(p < 1.0 - 1e-9) {
		th := math->acos(p);
		u = math->sin(th*(1.0 - q)) / math->sin(th);
		w := math->sin(th*q) / math->sin(th);
		if(v < 0.0 && q > 0.0)
			w = -w;
		v = w;
	}
	for(k = 0; k < 4; k++)
		x[k] = x[k]*u + y[k]*v;
	s := math->sqrt(x[0]*x[0] + x[1]*x[1] + x[2]*x[2]);
	return unitaxis(array[] of {x[0], x[1], x[2], 2.0*math->atan2(s, x[3])});
}

mixrotates(a, b: array of ref Tok, q: real): array of ref Tok
{
	(ok, u) := rotatevalue(a);
	(ok1, v) := rotatevalue(b);
	if(!ok || !ok1)
		return nil;
	# whole turns about another axis are none
	back := 0;
	if(u[3] != 0.0 && v[3] != 0.0 && u[0]*v[0] + u[1]*v[1] + u[2]*v[2] < 1.0 - 1e-6) {
		if(math->fabs(math->sin(u[3] / 2.0)) < 1e-9)
			(back, u[3]) = (1, 0.0);
		if(math->fabs(math->sin(v[3] / 2.0)) < 1e-9)
			(back, v[3]) = (1, 0.0);
	}
	r := slerp(u, v, q);
	if(back && math->fabs(math->sin(r[3] / 2.0)) < 1e-9)
		return css->tokenize("0deg");
	return trim(css->tokenize(sys->sprint("%.17g %.17g %.17g %.17grad", r[0], r[1], r[2], r[3])));
}

# the rotate property's value: none, or an angle and maybe an axis
rotatevalue(x: array of ref Tok): (int, array of real)
{
	r := array[] of {0.0, 0.0, 1.0, 0.0};
	n := 0;
	for(i := 0; i < len x; i++)
		case x[i].kind {
		Kident =>
			case lower(x[i].s) {
			"none" or "z" =>	;
			"x" =>	(r[0], r[2]) = (1.0, 0.0);
			"y" =>	(r[1], r[2]) = (1.0, 0.0);
			* =>	return (0, nil);
			}
		Knumber =>
			if(n > 2)
				return (0, nil);
			r[n++] = x[i].n;
		* =>
			(ok, a) := angle(x[i:i+1], nil);
			if(!ok)
				return (0, nil);
			r[3] = a;
		}
	return (1, unitaxis(r));
}

# path() as the shape() that draws it, and shape() with its fill rule
# written: two such mix argument by argument (Shapes 2 §3.4)
# one of shape()'s commands with what it may leave out: an arc's two
# radii, its way, size and turn, in that order; what each control point
# is from
allsaid(c: array of ref Tok): array of ref Tok
{
	x := nows(c);
	if(len x < 2 || x[0].kind != Kident)
		return c;
	op := lower(x[0].s);
	if(op != "arc" && op != "curve" && op != "smooth")
		return c;
	s := "";
	if(op == "arc") {
		for(n := 0; n < len x && !isword(x[n], "of"); n++)
			;
		if(n+1 >= len x)
			return c;
		s = css->tostring(spaced(x[0:n+2]));
		n += 2;
		if(n < len x && x[n].kind != Kident)
			s += " " + css->tostring(x[n:n+1]);
		else
			s += " " + css->tostring(x[n-1:n]);
		(way, size, turn) := ("ccw", "small", "0deg");
		for(; n < len x; n++)
			case lower(x[n].s) {
			"cw" =>	way = "cw";
			"large" =>	size = "large";
			"rotate" =>
				if(n+1 < len x)
					turn = css->tostring(x[n+1:n+2]);
			}
		return css->tokenize(s + " " + way + " " + size + " rotate " + turn);
	}
	dflt := " from origin";
	if(isword(x[1], "by"))
		dflt = " from start";
	from := 1;	# (nothing to say it of yet)
	for(n := 0; n < len x; n++) {
		if(isword(x[n], "from"))
			from = 1;
		if(x[n].kind == Kdelim && x[n].s == "/" && !from)
			s += dflt;
		if(isword(x[n], "with") || x[n].kind == Kdelim && x[n].s == "/")
			from = 0;
		s += " " + css->tostring(x[n:n+1]);
	}
	if(!from)
		s += dflt;
	return css->tokenize(s);
}

# up to four values as the four sides or corners they stand for
sidesof(v: array of ref Tok): array of ref Tok
{
	if(len v == 0 || len v > 4)
		v = array[] of {ref Tok(Kdimension, "px", 0.0, 0, nil, nil)};
	f := array[] of {v[0], v[0], v[0], v[0]};
	if(len v > 1)
		f[1] = f[3] = v[1];
	if(len v > 2)
		f[2] = v[2];
	if(len v > 3)
		f[3] = v[3];
	return f;
}

asshape(t: ref Tok): ref Tok
{
	if(t.kind != Kfunction)
		return t;
	rule := "nonzero";
	case lower(t.s) {
	"ray" =>
		k := nows(t.kids);
		for(i := 0; i < len k; i++)
			if(k[i].kind == Kident && (suffix(lower(k[i].s), "-side") || suffix(lower(k[i].s), "-corner") || lower(k[i].s) == "sides"))
				return t;
		if(len k == 0 || k[0].kind == Kident)
			return t;
		return trim(css->tokenize("ray(" + css->tostring(k[0:1]) + " closest-side " + css->tostring(spaced(k[1:])) + ")"))[0];
	"path" =>
		l := commas(t.kids);
		if(l != nil && tl l != nil) {
			if(len (v := nows(hd l)) != 1)
				return t;
			rule = lower(v[0].s);
			l = tl l;
		}
		if(l == nil || len (v := nows(hd l)) != 1 || v[0].kind != Kstring || !pathok(v[0].s))
			return t;
		return asshape(trim(css->tokenize("shape(" + rule + " " + pathcmds(v[0].s) + ")"))[0]);
	"inset" =>
		# its four sides said
		k := trim(t.kids);
		n := 0;
		while(n < len k && !(k[n].kind == Kident && lower(k[n].s) == "round"))
			n++;
		v := nows(k[0:n]);
		if(len v == 0 || len v > 4)
			return t;
		f := array[] of {v[0], v[0], v[0], v[0]};
		if(len v > 1)
			f[1] = f[3] = v[1];
		if(len v > 2)
			f[2] = v[2];
		if(len v > 3)
			f[3] = v[3];
		s := "inset(" + css->tostring(spaced(f));
		# and its eight radii
		(h, w) := (array[0] of ref Tok, array[0] of ref Tok);
		if(n < len k) {
			for(m := n+1; m < len k; m++)
				if(k[m].kind == Kdelim && k[m].s == "/")
					break;
			h = nows(k[n+1:m]);
			w = h;
			if(m < len k)
				w = nows(k[m+1:]);
		}
		s += " round " + css->tostring(spaced(sidesof(h))) + " / " + css->tostring(spaced(sidesof(w)));
		return trim(css->tokenize(s + ")"))[0];
	"shape" =>
		k := nows(t.kids);
		s := "";
		if(len k > 0 && k[0].kind == Kident && lower(k[0].s) == "from")
			s = "nonzero ";
		for(l := commas(t.kids); l != nil; l = tl l) {
			s += css->tostring(trim(allsaid(hd l)));
			if(tl l != nil)
				s += ", ";
		}
		return trim(css->tokenize("shape(" + s + ")"))[0];
	}
	return t;
}

# path data, well formed, as shape()'s commands
pathcmds(d: string): string
{
	s := "";
	cmd := 0;
	v := array[7] of real;
	n := 0;
	for(i := 0; i < len d; ) {
		c := d[i];
		if(c == ' ' || c == '\t' || c == '\n' || c == '\r' || c == '\f' || c == ',') {
			i++;
			continue;
		}
		if(c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z') {
			cmd = c;
			n = 0;
			i++;
			if(c == 'z' || c == 'Z')
				s += ", close";
			continue;
		}
		op := cmd | 16r20;
		j := i;
		if(op == 'a' && (n == 3 || n == 4))
			j++;
		else {
			if(d[j] == '-' || d[j] == '+')
				j++;
			while(j < len d && d[j] >= '0' && d[j] <= '9')
				j++;
			if(j < len d && d[j] == '.')
				for(j++; j < len d && d[j] >= '0' && d[j] <= '9'; j++)
					;
			if(j < len d && (d[j] == 'e' || d[j] == 'E')) {
				j++;
				if(j < len d && (d[j] == '-' || d[j] == '+'))
					j++;
				while(j < len d && d[j] >= '0' && d[j] <= '9')
					j++;
			}
		}
		v[n++] = real d[i:j];
		i = j;
		want := 2;
		case op {
		'h' or 'v' =>	want = 1;
		's' or 'q' =>	want = 4;
		'c' =>	want = 6;
		'a' =>	want = 7;
		}
		if(n < want)
			continue;
		n = 0;
		how := " to ";
		if(cmd >= 'a')
			how = " by ";
		case op {
		'm' =>
			if(s == "")
				s = "from " + point(v, 0);
			else
				s += ", move" + how + point(v, 0);
			cmd += 'l' - 'm';	# more pairs are lines
		'l' =>	s += ", line" + how + point(v, 0);
		'h' =>	s += ", hline" + how + sys->sprint("%.17gpx", v[0]);
		'v' =>	s += ", vline" + how + sys->sprint("%.17gpx", v[0]);
		't' =>	s += ", smooth" + how + point(v, 0);
		's' =>	s += ", smooth" + how + point(v, 2) + " with " + point(v, 0);
		'q' =>	s += ", curve" + how + point(v, 2) + " with " + point(v, 0);
		'c' =>	s += ", curve" + how + point(v, 4) + " with " + point(v, 0) + " / " + point(v, 2);
		'a' =>
			(size, dir) := ("small", "ccw");
			if(v[3] != 0.0)
				size = "large";
			if(v[4] != 0.0)
				dir = "cw";
			s += ", arc" + how + point(v, 5) + " of " + point(v, 0) + sys->sprint(" %s %s rotate %.17gdeg", dir, size, v[2]);
		}
	}
	return s;
}

point(v: array of real, i: int): string
{
	return sys->sprint("%.17gpx %.17gpx", v[i], v[i+1]);
}

# a and b token by token, their whitespace a's
interplist(a, b: array of ref Tok, q: real): array of ref Tok
{
	na := nows(a);
	nb := nows(b);
	if(len na != len nb || len na == 0)
		return nil;
	r := array[len a] of ref Tok;
	j := 0;
	for(i := 0; i < len a; i++) {
		if(a[i].kind == Kws) {
			r[i] = a[i];
			continue;
		}
		t := interp1(na[j], nb[j], q);
		if(t == nil)
			return nil;
		r[i] = t;
		j++;
	}
	return r;
}

interp1(x, y: ref Tok, q: real): ref Tok
{
	if(x.kind == y.kind && x.kind != Kfunction && x.kind != Kblock && x.s == y.s && x.n == y.n)
		return x;
	xa := array[1] of {x};
	ya := array[1] of {y};
	if(iscolorv(xa) && iscolorv(ya))
		return colormixv(xa, ya, q)[0];
	case x.kind {
	Knumber =>
		if(y.kind == Knumber)
			return ref Tok(Knumber, nil, x.n + (y.n - x.n) * q, 0, nil, nil);
	Kpercent =>
		if(y.kind == Kpercent)
			return ref Tok(Kpercent, nil, x.n + (y.n - x.n) * q, 0, nil, nil);
	Kdimension =>
		if(y.kind == Kdimension && lower(x.s) == lower(y.s))
			return ref Tok(Kdimension, x.s, x.n + (y.n - x.n) * q, 0, nil, nil);
	Kfunction =>
		if(ispath(x) && ispath(y))
			return mixpath(x, y, q);
		(ok0, p0, l0, h0) := linear1(x);
		(ok1, p1, l1, h1) := linear1(y);
		if(ok0 && ok1) {
			(p, l) := (p0 + (p1 - p0) * q, l0 + (l1 - l0) * q);
			if(h0 || h1)
				return sumlen(p, l);
			return ref Tok(Kdimension, "px", l, 0, nil, nil);
		}
		if(y.kind == Kfunction && x.s == y.s && x.s != "var" && x.s != "url") {
			k := interplist(x.kids, y.kids, q);
			if(k == nil)
				break;
			return ref Tok(Kfunction, x.s, 0.0, 0, k, nil);
		}
	Kident =>
		# an arc's flags (Shapes 2 §3.4)
		if(y.kind == Kident)
			case lower(x.s) + lower(y.s) {
			"largesmall" or "smalllarge" or "cwccw" or "ccwcw" =>
				if(q <= 0.0)
					return x;
				if(q >= 1.0)
					return y;
				if(lower(x.s) == "large" || lower(x.s) == "small")
					return ref Tok(Kident, "large", 0.0, 0, nil, nil);
				return ref Tok(Kident, "cw", 0.0, 0, nil, nil);
			}
	Kcomma or Kdelim =>
		;
	}
	if(lengthish(x) && lengthish(y)) {
		if(x.kind == Knumber)
			x = ref Tok(y.kind, y.s, 0.0, 0, y.kids, nil);
		if(y.kind == Knumber)
			y = ref Tok(x.kind, x.s, 0.0, 0, x.kids, nil);
		(ok0, p0, l0, h0) := linear1(x);
		(ok1, p1, l1, h1) := linear1(y);
		if(ok0 && ok1 && (h0 || h1))
			return sumlen(p0 + (p1 - p0) * q, l0 + (l1 - l0) * q);
		if(x.kind == Kpercent && y.kind == Kdimension && lower(y.s) == "px")
			return sumlen(x.n * (1.0 - q), y.n * q);
		if(y.kind == Kpercent && x.kind == Kdimension && lower(x.s) == "px")
			return sumlen(y.n * q, x.n * (1.0 - q));
		if(x.kind == y.kind && x.kind != Kfunction && x.s == y.s)
			return ref Tok(x.kind, x.s, x.n + (y.n - x.n) * q, 0, nil, nil);
		v := css->tokenize(sys->sprint("calc(%s * %g + %s * %g)", css->tostring(xa), 1.0 - q, css->tostring(ya), q));
		v = trim(v);
		if(len v == 1)
			return v[0];
	}
	return nil;
}

sumlen(pct, px: real): ref Tok
{
	if(pct == 0.0 && px == 0.0)
		return ref Tok(Kpercent, nil, 0.0, 0, nil, nil);
	op := "+";
	if(px < 0.0)
		(op, px) = ("-", -px);
	return trim(css->tokenize(sys->sprint("calc(%.17g%% %s %.17gpx)", pct, op, px)))[0];
}

lengthish(t: ref Tok): int
{
	case t.kind {
	Kpercent =>
		return 1;
	Kdimension =>
		case lower(t.s) {
		"s" or "ms" or "deg" or "rad" or "grad" or "turn" or "hz" or "khz" or "dpi" or "dpcm" or "dppx" or "x" or "fr" =>
			return 0;
		}
		return 1;
	Knumber =>
		return t.n == 0.0;
	Kfunction =>
		return t.s == "calc" || t.s == "min" || t.s == "max" || t.s == "clamp" || t.s == "anchor" || t.s == "anchor-size";
	}
	return 0;
}

iscolorv(v: array of ref Tok): int
{
	v = trim(v);
	if(len v != 1)
		return 0;
	if(v[0].kind == Kident) {
		case lower(v[0].s) {
		"initial" or "inherit" or "unset" or "revert" or "revert-layer" or "none" or "auto" =>
			return 0;
		}
	}
	(ok, nil) := color(v);
	return ok;
}

# colours by color-mix(), in sRGB for colours of the legacy syntax and
# Oklab for others (Color 4 §12.1)
Sumcolour: con 1.0;	# a function token's n: a colour that is a sum

# such a sum's parts and alpha, or another colour's
sumparts(v: array of ref Tok, c: int): array of real
{
	v = trim(v);
	r := array[4] of real;
	if(len v == 1 && v[0].kind == Kfunction && v[0].n == Sumcolour) {
		k := 0;
		for(i := 0; i < len v[0].kids && k < 4; i++)
			if(v[0].kids[i].kind == Knumber)
				r[k++] = v[0].kids[i].n;
		r[3] *= 255.0;
		return r;
	}
	for(i := 0; i < 4; i++)
		r[i] = real (c >> (24 - 8*i) & 255);
	return r;
}

colormixv(a, b: array of ref Tok, q: real): array of ref Tok
{
	sp := "srgb";
	if(!legacycolor(a) || !legacycolor(b))
		sp = "oklab";
	else {
		# (of that syntax itself, as Chromium writes them)
		(ok0, c0) := color(a);
		(ok1, c1) := color(b);
		if(ok0 && ok1 && c0 != Ccurrent && c1 != Ccurrent) {
			(p0, p1) := (sumparts(a, c0), sumparts(b, c1));
			(a0, a1) := (p0[3], p1[3]);
			al := a0 + (a1 - a0) * q;
			if(al < 0.0)
				al = 0.0;
			if(al > 255.0)
				al = 255.0;
			r := array[3] of real;
			for(i := 0; i < 3; i++) {
				(x, y) := (p0[i] * a0, p1[i] * a1);
				if(al > 0.0)
					r[i] = math->fmax(0.0, math->fmin(255.0, (x + (y - x) * q) / al));
			}
			return trim(css->tokenize(sys->sprint("rgba(%d, %d, %d, %.4g)",
				int math->floor(r[0] + 0.501), int math->floor(r[1] + 0.501), int math->floor(r[2] + 0.501), math->fmin(1.0, al / 255.0))));
		}
	}
	return trim(css->tokenize(sys->sprint("color-mix(in %s, %s %g%%, %s %g%%)", sp,
		css->tostring(trim(a)), (1.0 - q) * 100.0, css->tostring(trim(b)), q * 100.0)));
}

legacycolor(v: array of ref Tok): int
{
	v = trim(v);
	if(len v != 1)
		return 1;
	if(v[0].kind != Kfunction)
		return 1;
	case v[0].s {
	"rgb" or "rgba" or "hsl" or "hsla" or "hwb" or "contrast-color" =>
		return 1;
	}
	return 0;
}

# ---- state only a layout knows (Overflow 5 §3) ----
# Which scroll target is current, so its scroll marker and the links to
# it match :target-current, and which ways a scroller's buttons can
# scroll it (:enabled, :disabled), are where its targets are and how far
# it is scrolled: styles computed with the last layout's (none at
# first), the page is styled and laid out again while one was asked
# and changed, as for container queries.

pstate: array of int;	# by node, the last layout's
pstateasked := 0;
psdoc: ref Doc;
pseidx: ref Index;	# and the rules those are of (its tree's)
psst: ref Psest;	# what of them has the pointer and the focus
psnode := 0;	# being computed: the element whose pseudo-elements these are

setstate(a: array of int)
{
	pstate = a;
}

stateasked(): int
{
	a := pstateasked;
	pstateasked = 0;
	return a;
}

stateof(n: int): int
{
	pstateasked |= 1;
	if(n <= 0 || n >= len pstate / 2)
		return 0;
	return pstate[n];
}

# what @container asks of n's box (CSstuck ...)
boxstate(n: int): int
{
	pstateasked |= 2;
	if(n <= 0 || n >= len pstate / 2)
		return 0;
	return pstate[len pstate / 2 + n];
}

# t names one of the pseudo-elements name or every and states each of
# which it is in: scroll-marker|target-current, scroll-button(up)|enabled
pecur := 0;	# the column marker being styled is the current one

# n is its fieldset parent's first legend child
renderedlegend(d: ref Doc, n: int): int
{
	if(n <= 0 || n >= len d.nodes || d.nodes[n].tag != Dom->Tlegend || d.nodes[n].ns != Dom->HTML)
		return 0;
	p := d.nodes[n].parent;
	if(p <= 0 || d.nodes[p].tag != Dom->Tfieldset || d.nodes[p].ns != Dom->HTML)
		return 0;
	for(k := d.nodes[p].first; k != 0 && k != n; k = d.nodes[k].next)
		if(d.nodes[k].tag == Dom->Tlegend && d.nodes[k].ns == Dom->HTML)
			return 0;
	return 1;
}

blockified(st: ref St): ref St
{
	if(st == nil || st.display != Dinline && st.display != Dinlineblock)
		return st;
	st = ref *st;
	st.display = Dblock;
	return st;
}

pestatesmatch(t, name, every: string): int
{
	i := len name;
	if(len t <= i || t[i] != '|' || t[0:i] != name) {
		i = len every;
		if(len t <= i || t[i] != '|' || t[0:i] != every)
			return 0;
	}
	st := stateof(psnode);
	bit := 0;
	if(prefix(name, "scroll-button("))
		case name {
		"scroll-button(block-start)" =>	bit = Stbs;
		"scroll-button(inline-start)" =>	bit = Stis;
		"scroll-button(inline-end)" =>	bit = Stie;
		"scroll-button(block-end)" =>	bit = Stbe;
		}
	while(i < len t) {
		for(j := i+1; j < len t && t[j] != '|'; j++)
			;
		if(!pestatein(t[i+1:j], name, st, bit))
			return 0;
		i = j;
	}
	return 1;
}

# one state, or is(), where() or not() of several
pestatein(t, name: string, st, bit: int): int
{
	if(t != nil && t[len t - 1] == ')') {
		for(k := 0; t[k] != '('; k++)
			;
		some := 0;
		for((nil, l) := sys->tokenize(t[k+1:len t - 1], ","); l != nil; l = tl l)
			some |= pestatein(hd l, name, st, bit);
		if(t[0:k] == "not")
			return !some;
		return some;
	}
	case t {
	"target-current" =>
		if(name == "column::scroll-marker") {
			pstateasked |= 1;	# which column is current a layout knows (Layout->scrollstate)
			if(!pecur)
				return 0;
		} else if(name != "scroll-marker" || !(st & Stcurrent))
			return 0;
	"target-before" =>
		if(name != "scroll-marker" || !(st & Stbefore))
			return 0;
	"target-after" =>
		if(name != "scroll-marker" || !(st & Stafter))
			return 0;
	"hover" =>
		ownstyle = 1;
		if(psst == nil || (psst.hovern != psnode || psst.hover != name) && (name != "scroll-marker-group" || psst.group != psnode))
			return 0;
	"focus" or "focus-visible" or "focus-within" =>
		ownstyle = 1;
		if(psst == nil || t == "focus-visible" && !psst.ring)
			return 0;
		if(name == "scroll-marker-group") {
			if(t != "focus-within" || psst.owner != psnode || psst.focus != "scroll-marker")
				return 0;
		} else if(psst.focusn != psnode || psst.focus != name)
			return 0;
	"enabled" =>
		if(bit == 0 || !(st & bit))
			return 0;
	"disabled" =>
		if(bit == 0 || st & bit)
			return 0;
	* =>
		return 0;
	}
	return 1;
}

# ---- container queries (Conditional 5 §5) ----

curcq: list of (string, array of ref Tok);	# while indexing: the @container blocks a rule is in
cqsizes: array of (int, int);	# by node: a container's content box, the last layout's
cqcomp: ref Computed;	# being computed: its containers' styles
cqasked := 0;

setcontainers(sizes: array of (int, int))
{
	cqsizes = sizes;
}

setcqasked()
{
	cqasked = 1;
}

containersasked(): int
{
	a := cqasked;
	cqasked = 0;
	return a;
}

strmember(s: string, l: list of string): int
{
	for(; l != nil; l = tl l)
		if(hd l == s)
			return 1;
	return 0;
}

# @container [name] query: its name (nil for any container) and query
cqprelude(v: array of ref Tok): (string, array of ref Tok)
{
	v = nows(v);
	if(len v > 0 && v[0].kind == Kident) {
		case lower(v[0].s) {
		"not" or "and" or "or" =>
			;
		* =>
			return (v[0].s, nows(v[1:]));
		}
	}
	return (nil, v);
}

# whether pseudo-element nm of n is inside n's box, so that n may be its
# container: a scroller's markers and buttons are beside it, but the
# page's are in the root (Overflow 5 §3)
pseudoin(d: ref Doc, n: int, nm: string): int
{
	if((prefix(nm, "scroll-marker-group") || prefix(nm, "scroll-button")) && parentel(d, n) != 0)
		return 2;	# (of its size: its style and how it is scrolled are asked all the same)
	return 1;
}

# whether n's containers meet every condition the entry is under
# (its own too, for a pseudo-element of it: own)
cqmatch(m: ref M, n: int, cq: list of (string, array of ref Tok), own: int): int
{
	cqself = own;
	for(; cq != nil; cq = tl cq) {
		(name, q) := hd cq;
		l := splitcommas(q);	# (any of several: Conditional 5 §4)
		ok := cqone(m, n, name, q);
		if(l != nil && tl l != nil) {
			ok = cqone(m, n, name, hd l);
			for(l = tl l; l != nil && !ok; l = tl l) {
				(nm, q1) := cqprelude(hd l);
				ok = cqone(m, n, nm, q1);
			}
		}
		if(!ok) {
			cqself = 0;
			return 0;
		}
	}
	cqself = 0;
	return 1;
}

cqone(m: ref M, n: int, name: string, q: array of ref Tok): int
{
	nr := norandom;
	norandom = 1;
	r := cqone1(m, n, name, q);
	norandom = nr;
	return r;
}

# the element n is in as it is shown (a slot's, a host's shadow tree's)
cqparent(d: ref Doc, n: int): int
{
	if(d.shadows != nil) {
		f := dom->flat(d);
		if(f != nil && n < len f.parent) {
			for(p := f.parent[n]; p != 0 && d.nodes[p].kind != Dom->Element; p = f.parent[p])
				;
			return p;
		}
	}
	return parentel(d, n);
}

# what condition v asks of a container (Conditional 5 §4.1): 1 its width,
# 2 its height, 4 its inline size, 8 its block size, 16 how it is
# scrolled, 32 its anchor's fallback; -1, what none has
cqneeds(v: array of ref Tok): int
{
	v = nows(v);
	r := 0;
	for(i := 0; i < len v; i++) {
		t := v[i];
		if(t.kind == Kfunction) {
			case t.s {
			"scroll-state" =>	r |= 16;
			"anchored" =>	r |= 32;
			"style" =>	;	# (of any)
			* =>	return -1;
			}
			continue;
		}
		if(t.kind != Kblock)
			continue;
		k := nows(t.kids);
		x := 0;
		if(len k == 0)
			return -1;
		if(k[0].kind == Kblock || k[0].kind == Kfunction && (k[0].s == "scroll-state" || k[0].s == "anchored" || k[0].s == "style") || k[0].kind == Kident && lower(k[0].s) == "not")
			x = cqneeds(k);
		else {
			nm := "";
			for(j := 0; j < len k && nm == ""; j++)
				if(k[j].kind == Kident)
					nm = lower(k[j].s);
			if(k[0].kind == Kident && len k > 1 && k[1].kind == Kcolon && (prefix(nm, "min-") || prefix(nm, "max-")))
				nm = nm[4:];
			case nm {
			"width" =>	x = 1;
			"height" =>	x = 2;
			"inline-size" =>	x = 4;
			"block-size" =>	x = 8;
			"aspect-ratio" or "orientation" =>	x = 3;
			"stuck" or "snapped" or "scrollable" or "scrolled" =>	x = 16;	# (scroll-state() left out: scroll-state-query-with-var)
			* =>
				return -1;
			}
		}
		if(x < 0)
			return -1;
		r |= x;
	}
	return r;
}

# whether a query container styled st has the sizes asked for
cqhas(st: ref St, needs: int): int
{
	if(needs & 16 && !(st.cqkinds & 2) || needs & 32 && !(st.cqkinds & 4))
		return 0;
	needs &= 15;
	if(needs == 0 || st.cqtype == 2)
		return 1;
	if(st.cqtype == 0)
		return 0;
	if(st.wmode == WMhtb)
		return (needs & (2|8)) == 0;
	return (needs & (1|8)) == 0;
}

# whether size containment is for such a box at all (Contain 3 §3.1)
cqbox(d: ref Doc, n: int, st: ref St): int
{
	case st.display {
	Dnone or Dcontents or Dinline or Dtable or Dinlinetable or Dtablerowgroup or Dtableheadergroup or Dtablefootergroup or
	Dtablerow or Dtablecell or Dtablecolumngroup or Dtablecolumn =>
		return 0;
	}
	nd := d.nodes[n];
	return nd.ns != Dom->SVG || nd.name == "svg";
}

# q with what it asks of a container's size made what nobody knows
unsized(q: array of ref Tok): array of ref Tok
{
	r := array[len q] of ref Tok;
	for(i := 0; i < len q; i++) {
		r[i] = t := q[i];
		if(t.kind != Kblock)
			continue;
		k := nows(t.kids);
		if(len k > 0 && (k[0].kind == Kblock || k[0].kind == Kfunction || k[0].kind == Kident && lower(k[0].s) == "not"))
			r[i] = ref Tok(t.kind, t.s, t.n, t.flag, unsized(t.kids), t.raw);
		else
			r[i] = ref Tok(t.kind, t.s, t.n, t.flag, array[] of {ref Tok(Kident, "-charon-unknown", 0.0, 0, nil, nil)}, nil);
	}
	return r;
}

cqone1(m: ref M, n: int, name: string, q: array of ref Tok): int
{
	d := m.d;
	first := n;
	if(!cqself)
		first = cqparent(d, n);
	needs := 0;
	styled := hasstylefn(q);
	if(styled)
		needs = cqneeds(q);
	if(styled && needs <= 0) {
		# style(): any element is a container for it (Conditional 5 §4.2)
		for(a := first; a != 0; a = cqparent(d, a)) {
			if(cqcomp == nil || a >= len cqcomp.st || (st := cqcomp.st[a]) == nil)
				return 0;
			if(name == nil || strmember(name, st.cqnames)) {
				(od, on, os) := (attrdoc, attrnode, sibnode);
				(attrdoc, attrnode, sibnode) = (d, a, a);	# (attr() is the container's)
				r := stylequery(q, st, cqup(d, a));
				(attrdoc, attrnode, sibnode) = (od, on, os);
				return r;
			}
		}
		return 0;
	}
	if(!styled)
		needs = cqneeds(q);
	if(needs < 0)
		return 0;
	if(needs & 15)
		cqasked = 1;
	# the nearest ancestor that is a query container of that name, with
	# what is asked for
	c := 0;
	st, top: ref St;
	for(a := first; a != 0; a = cqparent(d, a)) {
		if(cqcomp == nil || a >= len cqcomp.st || (st = cqcomp.st[a]) == nil)
			continue;
		if(!cqhas(st, needs) || name != nil && !strmember(name, st.cqnames) || a == n && cqself == 2 && needs & 15)
			continue;
		c = a;
		break;
	}
	if(c == 0)
		return 0;	# no such container: the condition is unknown, so false
	if(needs == 0)
		return 1;
	if(needs & 15 && !cqbox(d, c, st)) {
		if(!styled)
			return 0;
		q = unsized(q);	# (what is asked of its size is not known, and the rest is)
	}
	for(hid := c; hid != 0; hid = cqparent(d, hid))
		if(hid < len cqcomp.st && (hs := cqcomp.st[hid]) != nil) {
			if(hs.display == Dnone)
				return 0;	# nor has one that is not shown a size
			top = hs;
		}
	env := ref *m.env;
	w := -1;
	h := -1;
	if(cqsizes != nil && c < len cqsizes)
		(w, h) = cqsizes[c];
	env.dpr *= st.zoom;	# (its size is asked in its own px)
	# its lengths are the container's: its fonts, its variables, its containers
	ocf := cqfeat;
	cqfeat = 1 + (st.wmode != WMhtb);
	octx := cqctx;
	cenv := ref *m.env;
	cenv.dpr = env.dpr;
	cqctx = ref Ctx(st.fontsize, top.fontsize / top.zoom * st.zoom, lineheightpx(st), cenv, 0, st.family, st.weight, st.fontstyle != FSnormal, 1.0, uprightic(st), top);
	if(w >= 0)
		env.width = w;
	if(h >= 0)
		env.height = h;
	(od, os, ocs) := (docsib, sibnode, cqself);
	(docsib, sibnode, cqself) = (d, c, 0);
	(ocn, ocs1) := (cqnode, cqst);
	(cqnode, cqst) = (c, st);
	ok := 1;
	if(hasvar(q))
		(ok, q) = subvars(q, nil, st.vars, nil);
	olk := looking;
	if(styled) {	# (style() among them, of the same container)
		inh: ref Vars;
		if((up := cqup(d, c)) != nil)
			inh = up.vars;
		looking = ref Look(nil, st.vars, inh, nil);
	}
	r := ok && condition(q, env, 1) == 1;
	looking = olk;
	(docsib, sibnode, cqself) = (od, os, ocs);
	(cqnode, cqst) = (ocn, ocs1);
	(cqfeat, cqctx) = (ocf, octx);
	return r;
}
cqnode := 0;	# the container being asked, and its style
cqst: ref St;

# scroll-state()'s features (Conditional 5 4.3) and anchored()'s
# (Anchor Position 2 5.1), of the container asked: name, true of any
# value but none, or name: value.  Cbad for what is neither.
statefeature(v: array of ref Tok, media: int): int
{
	v = nows(v);
	if(cqnode == 0 || len v == 0 || v[0].kind != Kident || len v == 2 || len v > 1 && v[1].kind != Kcolon)
		return Cbad;
	bits := boxstate(cqnode);
	nm := lower(v[0].s);
	if(media == Manchored) {
		if(nm != "fallback")
			return Cbad;
		used: array of ref Tok;
		l := cqst.tryf;
		for(k := bits >> CSfallback; k > 1 && l != nil; k--)
			l = tl l;
		if(k == 1 && l != nil)
			used = hd l;
		if(len v == 1)
			return used != nil;
		return fallbackis(v[2:], used);
	}
	if(len v > 3 || len v == 3 && v[2].kind != Kident)
		return Cbad;
	at := 0;
	case nm {
	"stuck" =>	at = CSstuck;
	"scrollable" =>	at = CSscrollable;
	"scrolled" =>	at = CSscrolled;
	"snapped" =>	at = CSsnapped;
	* =>	return Cbad;
	}
	b := bits >> at & 15;
	if(len v == 1)
		return b != 0;
	w := lower(v[2].s);
	if(w == "none")
		return b == 0;
	# the container's block axis across, and the sides its axes start at
	across := cqst.wmode != WMhtb;
	(bs, is) := (1, 8);
	if(across) {
		(bs, is) = (8, 1);
		if(cqst.wmode == WMvrl || cqst.wmode == WMsrl)
			bs = 2;
	}
	if((cqst.wmode == WMslr) != (cqst.dirrtl != 0))
		is = opposite(is);
	if(at == CSsnapped) {
		case w {
		"both" =>	return b == 3;
		"block" =>
			w = "y";
			if(across)
				w = "x";
		"inline" =>
			w = "x";
			if(across)
				w = "y";
		}
		case w {
		"x" =>	return b & 1;
		"y" =>	return b >> 1 & 1;
		}
		return Cbad;
	}
	m := 0;
	case w {
	"top" =>	m = 1;
	"right" =>	m = 2;
	"bottom" =>	m = 4;
	"left" =>	m = 8;
	"block-start" =>	m = bs;
	"block-end" =>	m = opposite(bs);
	"inline-start" =>	m = is;
	"inline-end" =>	m = opposite(is);
	"block" or "inline" or "x" or "y" =>
		if(at == CSstuck)
			return Cbad;
		m = 5;
		if(w == "x" || w == "block" && across || w == "inline" && !across)
			m = 10;
	* =>	return Cbad;
	}
	return (b & m) != 0;
}

opposite(s: int): int
{
	if(s < 4)
		return s << 2;
	return s >> 2;
}

# whether the fallback in use (nil: none) is the one v describes, a
# position-try-fallbacks item in which a position-area may have any
fallbackis(v, used: array of ref Tok): int
{
	for(i := 0; i < len v; i++)
		if(v[i].kind != Kident)
			return Cbad;
	w := lower(v[0].s);
	if(w == "none" && len v == 1)
		return used == nil;
	any := -1;
	x := v;
	if(len v <= 2)
		for(i = 0; i < len v; i++)
			if(lower(v[i].s) == "any") {
				if(any < 0) {
					any = i;
					x = array[len v] of ref Tok;
					x[0:] = v;
				} else
					any = 2;
				t := ref *v[i];
				t.s = "span-all";
				x[i] = t;
			}
	if(!tryok(x))
		return Cbad;
	area := !prefix(x[0].s, "--") && !prefix(lower(x[0].s), "flip-");
	if(used == nil || area != (!prefix(used[0].s, "--") && !prefix(lower(used[0].s), "flip-")))
		return 0;
	if(!area) {
		if(len x != len used)
			return 0;
		(na, nb) := ("", "");
		(ta, tb) := ("", "");
		for(i = 0; i < len x; i++) {
			if(prefix(x[i].s, "--"))
				na = x[i].s;
			else
				ta += lower(x[i].s) + " ";
			if(prefix(used[i].s, "--"))
				nb = used[i].s;
			else
				tb += lower(used[i].s) + " ";
		}
		return na == nb && ta == tb;
	}
	(a, b) := areasides(positionarea(x));
	(ua, ub) := areasides(positionarea(used));
	if(any == 2 || any == 0 && len v == 1)
		return 1;
	# (what is not said is any)
	(anya, anyb) := (0, 0);
	if(any >= 0 || len v == 1 && (areaword(lower(x[0].s)) & 7) != PAany) {
		o := 0;
		if(any == 0)
			o = 1;
		ax := areaword(lower(x[o].s)) & 7;
		case ax {
		PAany =>	# (block, then inline)
			(anya, anyb) = (any == 0, any == 1);
			if(cqst.wmode != WMhtb)
				(anya, anyb) = (anyb, anya);
		* =>
			(isx, nil) := areaside(ax | PAphys | PAstart);
			(anya, anyb) = (isx, !isx);
		}
	}
	return (anya || a == ua) && (anyb || b == ub);
}

# a position-area's tracks down and across, from the top and the left
areasides(pa: int): (int, int)
{
	(ax, a) := areaside(pa & 255);
	(nil, b) := areaside(pa >> 8);
	if(ax)
		return (b, a);
	return (a, b);
}

# one axis of it: across or not, and its tracks from the left or top
areaside(a: int): (int, int)
{
	st := cqst;
	if((a & 24) != PAself)	# (its containing block's)
		for(p := cqparent(docsib, cqnode); p != 0; p = cqparent(docsib, p)) {
			if(p >= len cqcomp.st || cqcomp.st[p] == nil)
				break;
			st = cqcomp.st[p];
			if(st.position != Pstatic)
				break;
		}
	v := st.wmode != WMhtb;
	(across, over) := (0, 0);
	case a & 7 {
	PAx =>	across = 1;
	PAy =>	across = 0;
	PAinline =>	across = !v;
	* =>	across = v;
	}
	if((a & 24) != PAphys)
		if(across == v)	# (the block axis)
			over = st.wmode == WMvrl || st.wmode == WMsrl;
		else
			over = (st.wmode == WMslr) != (st.dirrtl != 0);
	t := a & (PAstart|PAmid|PAend);
	if(over)
		t = t & PAmid | (t & PAstart) * 4 | (t & PAend) / 4;
	return (across, t);
}
cqctx: ref Ctx;

# the style of a's parent, for what a style() query says is inherited
cqup(d: ref Doc, a: int): ref St
{
	if((a = cqparent(d, a)) == 0 || a >= len cqcomp.st)
		return nil;
	return cqcomp.st[a];
}

# (docsib and sibnode: the element being cascaded)

# what 100 of a container length unit are: the size of the nearest
# container on that axis, else the viewport's (Conditional 5 §6)
cqself := 0;
cqused := 0;	# a container's length has been, in the style being computed
cqunit(u: string, ctx: ref Ctx): real
{
	(w, h) := (real ctx.env.width, real ctx.env.height);
	cqused = 1;
	if(docsib != nil && sibnode > 0) {
		cqasked = 1;
		(gw, gh) := (0, 0);
		a := sibnode;
		if(!cqself)	# (a highlight's are its element: container-units-selection-pseudo)
			a = cqparent(docsib, sibnode);
		for(; a != 0 && !(gw && gh); a = cqparent(docsib, a)) {
			if(cqcomp == nil || a >= len cqcomp.st || (st := cqcomp.st[a]) == nil || st.cqtype == 0 || !cqbox(docsib, a, st))
				continue;
			(cw, ch) := (-1, -1);
			if(cqsizes != nil && a < len cqsizes)
				(cw, ch) = cqsizes[a];
			inh := st.wmode == WMhtb;	# its inline axis is the horizontal
			if(!gw && (st.cqtype == 2 || inh)) {
				gw = 1;
				if(cw >= 0)
					w = real cw;
			}
			if(!gh && (st.cqtype == 2 || !inh)) {
				gh = 1;
				if(ch >= 0)
					h = real ch;
			}
		}
	}
	case u {
	"cqw" =>	return w;
	"cqh" =>	return h;
	"cqmin" =>	return fmin(w, h);
	"cqmax" =>	return fmax(w, h);
	}
	# (in a query, the axes of the container it is of)
	across := (ctx.pct & 2) == 0;
	if(cqfeat)
		across = cqfeat == 1;
	if((u == "cqi") == across)
		return w;
	return h;
}

hasstylefn(v: array of ref Tok): int
{
	for(i := 0; i < len v; i++)
		if(v[i].kind == Kfunction && v[i].s == "style" || v[i].kids != nil && hasstylefn(v[i].kids))
			return 1;
	return 0;
}

# a condition of style() queries, of a container's style; one with a
# size feature among them is not known
stylequery(v: array of ref Tok, st, up: ref St): int
{
	inh: ref Vars;
	if(up != nil)
		inh = up.vars;
	o := looking;
	looking = ref Look(nil, st.vars, inh, nil);
	r := condition(v, nil, Mstyle);
	looking = o;
	return r == 1;
}

# where a style() query finds custom properties: those being settled
# (raw, busy), or an element's as they are; and its parent's
Look: adt {
	raw:	ref Raw;
	vars, inh:	ref Vars;
	busy:	list of string;
};
looking: ref Look;
instyle := 0;	# a style()'s condition is being asked
asktaint := 0;	# and what it was asked of came of an attribute

# custom property nm, as computed
lookedup(nm: string): array of ref Tok
{
	k := looking;
	(ok, v) := lookvar(nm, k.raw, k.vars, k.busy);
	if(k.raw != nil && (pr := propof(nm)) != nil) {
		if(ok)
			(ok, v) = regvalue(pr, v);
		if(!ok && pr.inherits)
			v = k.vars.get(nm);
		else if(!ok)
			v = pr.init;
	} else if(!ok)
		v = nil;
	if(tainted(v))
		asktaint = 1;
	return v;
}

# --name, --name: value, or a range: "a < b", "a < b <= c"
# (Conditional 5 §4.2): 1, 0, or Cbad for what is none of these
stylefeature(v: array of ref Tok): int
{
	v = trim(v);
	if(len v > 3 && v[len v-1].kind == Kident && lower(v[len v-1].s) == "important" && v[len v-2].kind == Kdelim && v[len v-2].s == "!")
		v = trim(v[0:len v-2]);	# (which says nothing here)
	for(i := 0; i < len v; i++)
		if(v[i].kind == Kdelim && v[i].s == "!" || v[i].kind == Ksemicolon)
			return Cbad;
	for(i = 0; i < len v; i++) {
		if(v[i].kind == Kdelim && (v[i].s == "<" || v[i].s == ">" || v[i].s == "="))
			return stylerange(v);
	}
	if(len v == 0 || v[0].kind != Kident || !prefix(v[0].s, "--"))
		return Cbad;	# (a property that is no custom one too: Chrome asks of none)
	nm := v[0].s;
	have := lookedup(nm);
	pr := propof(nm);
	for((sc, its) := (fnscope, 0); sc != nil && !its; sc = sc.outer) {
		# (a function's local is of no type, but one that is an
		# argument is of the argument's)
		for(pl := sc.func.params; pl != nil; pl = tl pl)
			if((hd pl).name == nm) {
				(its, pr) = (1, nil);
				if((hd pl).syntax != "" && (hd pl).syntax != "*")
					pr = ref Prop(nm, (hd pl).syntax, 0, nil);
			}
		for(dl := sc.func.decls; dl != nil && !its; dl = tl dl)
			if((hd dl).t0 == nm)
				(its, pr) = (1, nil);
	}
	if(len v == 1) {
		if(pr != nil)
			return have != nil && css->tostring(have) != css->tostring(pr.init);
		return have != nil;
	}
	for(i = 1; i < len v && v[i].kind == Kws; i++)
		;
	if(v[i].kind != Kcolon)
		return Cbad;
	k := looking;
	(ok, want) := subvars(v[i+1:], k.raw, k.vars, k.busy);
	if(!ok)
		return 0;
	if(tainted(want))
		asktaint = 1;
	want = trim(want);
	if(len want == 1 && want[0].kind == Kident)
		case w := lower(want[0].s) {
		"initial" or "inherit" or "unset" =>
			want = nil;
			if(w == "inherit" || w == "unset" && (pr == nil || pr.inherits))
				want = k.inh.get(nm);
			else if(pr != nil)
				want = pr.init;
			if(have == nil || want == nil)
				return have == nil && want == nil;
		"revert" or "revert-layer" or "revert-rule" =>
			return 0;
		}
	if(have == nil)
		return 0;
	if(fontphase && inphase(want))
		unsettled = 1;	# asked again once the element's font is known (its em was that of the one styled before it: if-conditionals 75)
	if(pr != nil && pr.syntax != "*") {
		(ok, want) = regvalue(pr, want);
		if(!ok)
			return 0;
		if(pr.syntax == "<color>") {
			(ok1, c1) := color(have);
			(ok2, c2) := color(want);
			return ok1 && ok2 && c1 == c2;
		}
		(ta, a) := typedvalue(have);
		(tb, b) := typedvalue(want);
		if(ta != 0 && ta == tb)
			return a == b;
	}
	return css->aswritten(trim(have)) == css->aswritten(trim(want));	# (as they were written, and no other number or blank: Conditional 5 4.2)
}

stylerange(v: array of ref Tok): int
{
	res := 1;
	pop := "";
	(pt, pv) := (0, 0.0);
	from := 0;
	n := 0;
	for(i := 0; i <= len v; i++) {
		op := "";
		e := i;
		if(i < len v) {
			if(v[i].kind != Kdelim)
				continue;
			op = v[i].s;
			if(op != "<" && op != ">" && op != "=")
				continue;
			if(op != "=" && i+1 < len v && v[i+1].kind == Kdelim && v[i+1].s == "=") {
				op += "=";
				i++;
			}
		}
		k := looking;
		x := trim(v[from:e]);
		if(len x == 0)
			return Cbad;
		if(len x == 1 && x[0].kind == Kident && prefix(x[0].s, "--"))
			x = lookedup(x[0].s);
		else {
			ok: int;
			(ok, x) = subvars(x, k.raw, k.vars, k.busy);
			if(!ok)
				return 0;
			x = sibnumbers(x);
			if(tainted(x))
				asktaint = 1;
			if(fontphase && inphase(x))
				unsettled = 1;
		}
		(t, r) := typedvalue(x);
		if(t == 0)
			res = 0;
		if(n++ > 0) {
			if(n > 3 || n == 3 && pop[0] != firstop[0])
				return Cbad;
			if(n == 2)
				firstop = pop;
			# (0 is a length too)
			if(t != pt && !(t == Tlen && pt == Tnum && pv == 0.0 || t == Tnum && pt == Tlen && r == 0.0))
				res = 0;
			case pop {
			"<" =>	res &= pv < r;
			"<=" =>	res &= pv <= r;
			">" =>	res &= pv > r;
			">=" =>	res &= pv >= r;
			"=" =>	res &= pv == r;
			}
		}
		(pt, pv, pop) = (t, r, op);
		from = i + 1;
	}
	return res;
}
firstop: string;

Tnum, Tlen, Tangle, Ttime, Tpct, Tres: con iota+1;

# one number, length, angle, time, percentage or resolution, in the
# unit all of its type are compared in; 0 if it is not one
typedvalue(v: array of ref Tok): (int, real)
{
	v = trim(v);
	if(len v != 1)
		return (0, 0.0);
	ctx := ctxnow;
	if(ctx == nil)
		ctx = plainctx();
	t := v[0];
	case t.kind {
	Knumber =>
		return (Tnum, t.n);
	Kpercent =>
		return (Tpct, t.n);
	Kdimension =>
		case lower(t.s) {
		"deg" or "rad" or "grad" or "turn" =>
			(ok, a) := angle(v, ctx);
			return (Tangle * ok, a * 180.0 / Math->Pi);
		"s" =>
			return (Ttime, t.n);
		"ms" =>
			return (Ttime, t.n / 1000.0);
		"dppx" or "x" or "dpi" or "dpcm" =>
			(ok, r) := dppxof(t);
			return (Tres * ok, r);
		}
		(ok, l) := length(v, ctx);
		return (Tlen * ok, l.px);
	Kfunction =>
		if(!ismath(t.s) || (e := calcexpr1(t, ctx)) == nil)
			return (0, 0.0);
		r := evalexpr(e, 0.0);
		case exprtype(e) {
		0 =>	return (Tlen, r);
		1 =>	return (Tnum, r);
		2 =>	return (Tangle, r * 180.0 / Math->Pi);
		3 =>	return (Ttime, r);
		}
	}
	return (0, 0.0);
}

# if()'s value (Values 5 §8.1): that of the first of its conditions that
# holds.  (0, nil) if none does, or it is no if()
ifvalue(v: array of ref Tok, raw: ref Raw, vars: ref Vars, busy: list of string): (int, array of ref Tok)
{
	ctx := ctxnow;
	if(ctx == nil)
		ctx = plainctx();
	for(i := 0; i < len v; i++)
		if(v[i].kind == Kdelim && v[i].s == "!")
			return (0, nil);
	(ok, val) := (0, array[0] of ref Tok);
	(was, dirty) := (asktaint, 0);
	for(i = 0; i < len v; ) {
		for(e := i; e < len v && v[e].kind != Ksemicolon; e++)
			;
		c := v[i:e];
		i = e + 1;
		if(len trim(c) == 0) {
			if(i >= len v)
				break;	# (after the last)
			return (0, nil);
		}
		for(k := 0; k < len c && c[k].kind != Kcolon; k++)
			;
		if(k == len c)
			return (0, nil);
		if(ok)
			continue;	# (looked at for its form alone)
		q := trim(c[0:k]);
		for(j := 0; j < len q; j++)
			if(q[j].kind == Kfunction && (q[j].s == "var" || q[j].s == "env" || q[j].s == "attr")) {
				(sok, sq) := subvars(q, raw, vars, busy);
				if(!sok)
					sq = nil;
				dirty |= tainted(sq);
				q = trim(sq);
				break;
			}
		o := looking;
		looking = ref Look(raw, vars, inhvars, busy);
		asktaint = 0;
		if(len q == 1 && q[0].kind == Kident && lower(q[0].s) == "else")
			ok = 1;
		else
			ok = condition(q, ctx.env, Mif) == 1;
		looking = o;
		dirty |= asktaint;
		if(ok) {
			for(k++; k < len c && c[k].kind == Kws; k++)
				;
			val = c[k:];
		}
	}
	asktaint = was;
	if(!ok)
		return (0, nil);
	(ok, val) = subvars(val, raw, vars, busy);
	if(ok && dirty)	# (which of them it is says what the attribute is)
		val = tainting(val);
	return (ok, val);
}

# Make url() values in declarations absolute against the sheet's address.
absurl(v: array of ref Tok, base: string): array of ref Tok
{
	if(base == nil || !hasurl(v))
		return v;
	return fixurls(v, base);
}

absurls(d: array of ref Decl, base: string): array of ref Decl
{
	if(base == nil)
		return d;
	for(i := 0; i < len d; i++)
		if(hasurl(d[i].val)) {
			nd := array[len d] of ref Decl;
			nd[0:] = d;
			for(; i < len d; i++)
				if(hasurl(d[i].val))
					nd[i] = ref Decl(d[i].name, fixurls(d[i].val, base), d[i].important, d[i].ok);
			return nd;
		}
	return d;
}

hasurl(v: array of ref Tok): int
{
	for(i := 0; i < len v; i++) {
		if(v[i].kind == Kurl || (v[i].kind == Kfunction && v[i].s == "url"))
			return 1;
		if(v[i].kids != nil && (hasurl(v[i].kids) || v[i].kind == Kfunction && isimageset(v[i].s)))
			return 1;
	}
	return 0;
}

isimageset(s: string): int
{
	s = lower(s);
	return s == "image-set" || s == "-webkit-image-set";
}

fixurls(v: array of ref Tok, base: string): array of ref Tok
{
	r := array[len v] of ref Tok;
	for(i := 0; i < len v; i++) {
		t := v[i];
		if(t.kind == Kurl) {
			if(t.s == nil || t.s[0] != '#')
				t = ref Tok(Kurl, resolveurl(base, t.s), 0.0, 0, nil, nil);
		}
		else if(t.kind == Kfunction && t.s == "url" && len (uk := nows(t.kids)) > 0 && uk[0].kind == Kstring) {
			u := uk[0].s;
			if(u == nil || u[0] != '#')	# (a fragment alone is the document's, whatever the base: Values 4 §4.5.1)
				u = resolveurl(base, u);
			if((m := css->reqmods(uk[1:])) != "")
				u += m + "\u0001base=" + base;	# (the referrer: the sheet's URL)
			t = ref Tok(Kurl, u, 0.0, 0, nil, nil);
		}
		else if(t.kids != nil) {
			k := fixurls(t.kids, base);
			if(t.kind == Kfunction && isimageset(t.s))
				for(j := 0; j < len k; j++)	# its strings are URLs
					if(k[j].kind == Kstring)
						k[j] = ref Tok(Kurl, resolveurl(base, k[j].s), 0.0, 0, nil, nil);
			t = ref Tok(t.kind, t.s, t.n, t.flag, k, t.raw);
		}
		r[i] = t;
	}
	return r;
}

# whether a selector uses :has(), anywhere in it
# a progress bar with no value, a checkbox its page says is neither, a
# radio button of a group with none chosen (HTML 4.16.3)
isindeterminate(d: ref Doc, n: int): int
{
	nd := d.nodes[n];
	if(nd.ns != Dom->HTML)
		return 0;
	if(nd.name == "progress")
		return !d.hasattr(n, "value");
	if(nd.tag != Dom->Tinput)
		return 0;
	case lower(d.attr(n, "type")) {
	"checkbox" =>
		return d.hasattr(n, "\u0000indeterminate") && !d.hasattr(n, "switch");
	"radio" =>
		if(d.hasattr(n, "checked"))
			return 0;
		nm := d.attr(n, "name");
		if(nm == "")
			return 1;
		(f, top) := formof(d, n);
		for(k := d.nodes[top].first; k != 0; k = nextinside(d, k, top))
			if(d.nodes[k].tag == Dom->Tinput && d.hasattr(k, "checked") && d.attr(k, "name") == nm && lower(d.attr(k, "type")) == "radio" && formof(d, k).t0 == f)
				return 0;
		return 1;
	}
	return 0;
}

# the form n is in or names, 0 for none, and the top of its tree
formof(d: ref Doc, n: int): (int, int)
{
	f := 0;
	top := n;
	for(p := d.nodes[n].parent; p != 0; p = d.nodes[p].parent) {
		if(f == 0 && d.nodes[p].tag == Dom->Tform)
			f = p;
		top = p;
	}
	if(!d.hasattr(n, "form")) {
		k := int d.attr(n, "\u0000form");	# (html.b's mark)
		if(k > 0 && k < d.n && d.nodes[k].tag == Dom->Tform) {
			for(p = k; d.nodes[p].parent != 0; p = d.nodes[p].parent)
				;
			if(p == top)
				f = k;
		}
	} else {
		f = 0;
		if((id := d.attr(n, "form")) != "")
			for(k := d.nodes[top].first; k != 0; k = nextinside(d, k, top))
				if(d.attr(k, "id") == id) {
					if(d.nodes[k].tag == Dom->Tform)
						f = k;
					break;
				}
	}
	return (f, top);
}

# what was chosen as the page was sent, and a form's first button that sends it
isdefault(d: ref Doc, n: int): int
{
	nd := d.nodes[n];
	if(nd.ns != Dom->HTML)
		return 0;
	case nd.tag {
	Dom->Toption =>
		return sent(d, n, "selected");
	Dom->Tinput =>
		case lower(d.attr(n, "type")) {
		"checkbox" or "radio" =>
			return sent(d, n, "checked");
		}
	}
	if(!submits(d, n) || pickbutton(d, n))
		return 0;
	(f, top) := formof(d, n);
	if(f == 0)
		return 0;
	for(k := d.nodes[top].first; k != 0 && k != n; k = nextinside(d, k, top))
		if(submits(d, k) && !pickbutton(d, k) && formof(d, k).t0 == f)
			return 0;
	return 1;
}

submits(d: ref Doc, n: int): int
{
	case d.nodes[n].tag {
	Dom->Tbutton =>
		t := lower(d.attr(n, "type"));
		return t != "button" && t != "reset";
	Dom->Tinput =>
		t := lower(d.attr(n, "type"));
		return t == "submit" || t == "image";
	}
	return 0;
}

# an attribute as the page has it, whatever the control's state is now (dom.js's wasmark)
sent(d: ref Doc, n: int, a: string): int
{
	if(d.hasattr(n, "\u0000was-" + a))
		return d.attr(n, "\u0000was-" + a) != "";
	return d.hasattr(n, a);
}

selvalid(s: ref Sel): int
{
	for(k := 0; k < len s.parts; k++)
		for(i := 0; i < len s.parts[k]; i++) {
			x := s.parts[k][i];
			if(x.kind == Css->Spseudo && len x.name >= 5)
				case x.name {
				"valid" or "invalid" or "user-valid" or "user-invalid" or "in-range" or "out-of-range" =>
					return 1;
				}
			for(j := 0; j < len x.sub; j++)
				if(selvalid(x.sub[j]))
					return 1;
		}
	return 0;
}

# what a control is by its constraints: as scripts found it (lib/js/forms.js
# validmarks), or, with none, by what is empty and must not be
validity(d: ref Doc, n: int, nm: string): int
{
	nd := d.nodes[n];
	if(nd.ns != Dom->HTML)
		return 0;
	c := 0;
	case nm {
	"valid" =>	c = 'v';
	"invalid" =>	c = 'i';
	"user-valid" =>	c = 'V';
	"user-invalid" =>	c = 'I';
	"in-range" =>	c = 'r';
	"out-of-range" =>	c = 'o';
	}
	if(d.hasattr(n, "\u0000valid")) {
		v := d.attr(n, "\u0000valid");
		for(i := 0; i < len v; i++)
			if(v[i] == c)
				return 1;
		return 0;
	}
	if(c != 'v' && c != 'i')
		return 0;
	bad := 0;
	case nd.tag {
	Dom->Tform or Dom->Tfieldset =>
		for(k := nd.first; k != 0 && !bad; k = nextinside(d, k, n))
			bad = isempty(d, k);
	Dom->Tinput or Dom->Tselect or Dom->Ttextarea or Dom->Tbutton =>
		if(d.hasattr(n, "disabled") || d.hasattr(n, "readonly"))
			return 0;
		bad = isempty(d, n);
	* =>
		return 0;
	}
	return bad == (c == 'i');
}

isempty(d: ref Doc, n: int): int
{
	t := d.nodes[n].tag;
	if(t != Dom->Tinput && t != Dom->Ttextarea || !d.hasattr(n, "required") || d.hasattr(n, "disabled") || d.hasattr(n, "readonly") || !canrequire(d, n))
		return 0;
	if(t == Dom->Ttextarea)
		return d.attr(n, "value") == "" && d.nodes[n].first == 0;
	ty := lower(d.attr(n, "type"));
	if(ty == "checkbox")
		return !d.hasattr(n, "checked");
	return ty != "radio" && d.attr(n, "value") == "";
}

selhas(s: ref Sel): int
{
	for(k := 0; k < len s.parts; k++)
		for(i := 0; i < len s.parts[k]; i++) {
			x := s.parts[k][i];
			if(x.kind == Css->Spseudo && x.name == "has")
				return 1;
			for(j := 0; j < len x.sub; j++)
				if(selhas(x.sub[j]))
					return 1;
		}
	return 0;
}

# whether x is :has() or holds one (in :not(), :is(), ...)
simplehas(x: ref Simple): int
{
	if(x.kind != Css->Spseudo)
		return 0;
	if(x.name == "has")
		return 1;
	for(j := 0; j < len x.sub; j++)
		if(selhas(x.sub[j]))
			return 1;
	return 0;
}

# a :has() in x is on the element x is matched against: in :not(),
# :is() and the like, only in the subject of each selector in it
hasonsubject(x: ref Simple): int
{
	if(x.name == "has")
		return 1;
	for(j := 0; j < len x.sub; j++) {
		b := x.sub[j];
		for(k := 0; k < len b.parts; k++)
			for(i := 0; i < len b.parts[k]; i++) {
				y := b.parts[k][i];
				if(simplehas(y) && (k != len b.parts - 1 || !hasonsubject(y)))
					return 0;
			}
	}
	return 1;
}

# Where a rule's :hover is: the compounds with one, less what asks it.
# An element entered or left that matches none of them has the styles it
# had, and so has everything else (hovered).  And its :focus and
# :focus-within (refocused).
hoverrules(idx: ref Index, s: ref Sel)
{
	idx.hovers = staterules(idx.hovers, s, "hover", "active");
	idx.focuses = staterules(idx.focuses, s, "focus", "focus-visible");
	idx.withins = staterules(idx.withins, s, "focus-within", "focus-within");
}

staterules(r: list of array of ref Simple, s: ref Sel, a, b: string): list of array of ref Simple
{
	for(k := 0; k < len s.parts; k++) {
		c := s.parts[k];
		rest: list of ref Simple;
		found := 0;
		for(i := 0; i < len c; i++) {
			x := c[i];
			if(!simplestate(x, a, b)) {
				rest = x :: rest;
				continue;
			}
			# inside a :has(), or on an ancestor in an :is(): of other
			# elements than the compound's
			for(j := 0; j < len x.sub; j++)
				if(x.name == "has" || len x.sub[j].parts > 1)
					r = staterules(r, x.sub[j], a, b);
			if(x.name != "has")
				found = 1;
		}
		if(found)
			r = listsimple(rest) :: r;
	}
	return r;
}

simplestate(x: ref Simple, a, b: string): int
{
	if(x.kind != Css->Spseudo)
		return 0;
	if(x.name == a || x.name == b)
		return 1;
	for(j := 0; j < len x.sub; j++)
		for(k := 0; k < len x.sub[j].parts; k++) {
			c := x.sub[j].parts[k];
			for(i := 0; i < len c; i++)
				if(simplestate(c[i], a, b))
					return 1;
		}
	return 0;
}

hovered(d: ref Doc, s: ref Styles, env: ref Env, old, new: int): list of int
{
	if(old == new || s == nil || s.idx == nil)
		return nil;
	m := matcher(d, env);
	idxs := (d.root(), s.idx, m) :: nil;
	if(d.shadows != nil) {
		m.flat = dom->flat(d);
		if(m.flat != nil)
			for(l := scopeindexes(d, m.flat, s, env); l != nil; l = tl l) {
				(n, idx, nil) := hd l;
				if(idx != nil)
					idxs = (n, idx, nil) :: idxs;
			}
	}
	any := 0;
	for(t := idxs; t != nil; t = tl t)
		any |= (hd t).t1.hovers != nil;
	if(!any)
		return nil;
	r: list of int;
	for(k := 0; k < 2; k++) {
		(from, other) := (new, old);
		if(k)
			(from, other) = (old, new);
		for(n := from; n != 0; n = composedparent(d, n)) {
			if(n >= d.n || d.nodes[n].kind != Dom->Element)
				continue;
			if(other != 0 && statecontains(d, n, other))
				break;	# (it and its ancestors are over both)
			for(t = idxs; t != nil; t = tl t)
				if(hoveranchor(d, m, hd t, n)) {
					r = n :: r;
					break;
				}
		}
	}
	return r;
}

refocused(d: ref Doc, s: ref Styles, env: ref Env, old, new: int): (int, list of int)
{
	if(d.shadows != nil || s == nil || s.idx == nil || old >= d.n || new >= d.n)
		return (1, nil);
	r: list of int;	# (the two themselves, whatever the rules: a control with the focus is drawn otherwise)
	for(k := 0; k < 2; k++) {
		(from, other) := (new, old);
		if(k)
			(from, other) = (old, new);
		if(from == 0)
			continue;
		r = from :: r;
		if(s.idx.withins == nil)
			continue;
		for(top := from; d.nodes[top].parent != 0; top = d.nodes[top].parent)
			;
		if(top != 1)	# (what has the focus was taken out: of what, there is no telling)
			return (1, nil);
		m := matcher(d, env);
		for(n := d.nodes[from].parent; n != 0; n = d.nodes[n].parent) {
			if(d.nodes[n].kind != Dom->Element)
				continue;
			if(other != 0 && statecontains(d, n, other))
				break;
			for(l := s.idx.withins; l != nil; l = tl l)
				if(len hd l == 0 || compound(m, hd l, n)) {
					r = n :: r;
					break;
				}
		}
		mdone(m);
	}
	return (0, r);
}

# n's parent; a shadow root's, its host
composedparent(d: ref Doc, n: int): int
{
	p := d.nodes[n].parent;
	if(p == 0)
		for(l := d.shadows; l != nil; l = tl l)
			if((hd l).t1 == n)
				return (hd l).t0;
	return p;
}

# whether n can be the element of one of an index's :hover; one of a
# shadow tree's own is taken to be if its scope has any
hoveranchor(nil: ref Doc, m: ref M, x: (int, ref Index, ref M), n: int): int
{
	(nil, idx, own) := x;
	if(own == nil)
		return idx.hovers != nil;
	for(l := idx.hovers; l != nil; l = tl l)
		if(len hd l == 0 || compound(m, hd l, n))
			return 1;
	return 0;
}

# Where a rule's :has() is: the compounds with one, less it, kept as the
# elements whose :has() a change can turn (restyle); a :has() elsewhere
# (deeper in another selector), or a compound of nothing else, makes
# everything restyle.
hasanchors(idx: ref Index, s: ref Sel)
{
	for(k := 0; k < len s.parts; k++) {
		c := s.parts[k];
		rest: list of ref Simple;
		found := 0;
		for(i := 0; i < len c; i++)
			if(simplehas(c[i])) {
				if(!hasonsubject(c[i])) {
					# a :has() in a branch of an :is() (or the like), but
					# not on the branch's subject: the branch's own
					# anchors, as a selector of its own, whose elements
					# come before the subject as the compound's would
					if(c[i].name == "has") {
						idx.hashas = 2;
						return;
					}
					for(j := 0; j < len c[i].sub; j++)
						if(selhas(c[i].sub[j])) {
							hasanchors(idx, c[i].sub[j]);
							if(idx.hashas == 2)
								return;
						}
					continue;
				}
				found = 1;
			} else
				rest = c[i] :: rest;
		if(!found)
			continue;
		if(rest == nil) {
			# a compound of :is() or :where() alone: its selectors'
			# subjects are the elements (a :has() alone, any element)
			for(i = 0; i < len c; i++) {
				x := c[i];
				if(!simplehas(x))
					continue;
				if(x.name == "has" && k == len s.parts - 1 && looksdown(x)) {
					# the subject: an ancestor of what changed, whose
					# style restyle finds again (Index.hasup)
					idx.hasup = 1;
					continue;
				}
				if(x.name != "is" && x.name != "where") {
					idx.hashas = 2;
					return;
				}
				for(j := 0; j < len x.sub; j++) {
					b := x.sub[j];
					bl := b.parts[len b.parts - 1];
					br: list of ref Simple;
					for(k2 := 0; k2 < len bl; k2++)
						if(!simplehas(bl[k2]))
							br = bl[k2] :: br;
					if(br == nil) {
						idx.hashas = 2;
						return;
					}
					idx.hasanchors = listsimple(br) :: idx.hasanchors;
				}
			}
			continue;
		}
		idx.hasanchors = listsimple(rest) :: idx.hasanchors;
	}
}

# whether every relative selector of a :has() is of descendants or
# children (:has(.a), :has(> .a)), not of later siblings
looksdown(x: ref Simple): int
{
	for(j := 0; j < len x.sub; j++) {
		b := x.sub[j];
		if(len b.combs > 0 && b.combs[0] != ' ' && b.combs[0] != '>' && b.combs[0] != 0)
			return 0;
	}
	return 1;
}

listsimple(l: list of ref Simple): array of ref Simple
{
	n := 0;
	for(t := l; t != nil; t = tl t)
		n++;
	a := array[n] of ref Simple;
	for(n = 0; l != nil; l = tl l)
		a[n++] = hd l;
	return a;
}

# How a rule depends on an element's siblings, for restyle to know which
# children of a parent to restyle when it gains or loses one (Doc.kids):
# those after (+, ~, :nth-child, :first-child, first and nth of a type),
# the neighbours (:last-child, :only-child), those before (:nth-last-
# child, last and only of a type).
Sibafter, Sibnext, Sibbefore, Sibattr: con 1<<iota;	# Sibattr: on what they are, not only on where

selsibs(s: ref Sel): int
{
	r := 0;
	for(k := 1; k < len s.combs; k++)
		if(s.combs[k] == '+' || s.combs[k] == '~') {
			r |= Sibafter;
			# (what an element's name says of it does not change)
			for(i := 0; i < len s.parts[k-1]; i++)
				if((y := s.parts[k-1][i]).kind != Css->Stype && y.kind != Css->Suniversal && y.name != "-ns")
					r |= Sibattr;
		}
	if(len s.combs > 0 && (s.combs[0] == '+' || s.combs[0] == '~'))
		r |= Sibafter|Sibattr;
	for(k = 0; k < len s.parts; k++)
		for(i := 0; i < len s.parts[k]; i++) {
			x := s.parts[k][i];
			if(x.kind == Css->Spseudo)
				case x.name {
				"first-child" or "nth-child" or "first-of-type" or "nth-of-type" =>
					r |= Sibafter;
				"last-child" or "only-child" =>
					r |= Sibnext;
				"nth-last-child" or "last-of-type" or "only-of-type" or "nth-last-of-type" =>
					r |= Sibbefore;
				}
			for(j := 0; j < len x.sub; j++)
				r |= selsibs(x.sub[j]);
			if(x.kind == Css->Spseudo && len x.sub != 0 && prefix(x.name, "nth-"))
				r |= Sibattr;	# (:nth-child(... of S))
		}
	return r;
}

addentry(idx: ref Index, e: ref Entry)
{
	idx.sibs |= selsibs(e.sel);
	hoverrules(idx, e.sel);
	if(idx.hashas != 2 && selhas(e.sel)) {
		idx.hashas = 1;
		hasanchors(idx, e.sel);
	}
	if((anymotion & 2) == 0 && selvalid(e.sel))
		anymotion |= 2;
	parts := e.sel.parts;
	if(e.sel.combs[len parts - 1] == 'P') {
		idx.parts = e :: idx.parts;
		return;
	}
	last := parts[len parts - 1];
	# a compound that is only :is()/:where() whose every branch names a
	# tag, class or id goes in each of those buckets
	if(len last == 1 && last[0].kind == Css->Spseudo && (last[0].name == "is" || last[0].name == "where")) {
		keys: list of (int, string);
		for(i := 0; i < len last[0].sub; i++) {
			b := last[0].sub[i];
			(k, v) := keyof(b.parts[len b.parts - 1]);
			if(k < 0 || b.pseudo != nil) {
				keys = nil;
				break;
			}
			keys = (k, v) :: keys;
		}
		if(keys != nil) {
			for(; keys != nil; keys = tl keys) {
				(k, v) := hd keys;
				h := strhash(v, Nbucket);
				case k {
				Css->Sid => idx.id[h] = e :: idx.id[h];
				Css->Sclass => idx.class[h] = e :: idx.class[h];
				Css->Stype => idx.tag[h] = e :: idx.tag[h];
				}
			}
			return;
		}
	}
	tag: string;
	for(i := 0; i < len last; i++) {
		x := last[i];
		case x.kind {
		Css->Sid =>
			h := strhash(x.name, Nbucket);
			e.key = x.name;
			idx.id[h] = e :: idx.id[h];
			return;
		Css->Stype =>
			tag = x.name;
		}
	}
	for(i = 0; i < len last; i++)
		if(last[i].kind == Css->Sclass) {
			h := strhash(last[i].name, Nbucket);
			e.key = last[i].name;
			idx.class[h] = e :: idx.class[h];
			return;
		}
	if(tag != nil) {
		h := strhash(tag, Nbucket);
		e.key = tag;
		idx.tag[h] = e :: idx.tag[h];
		return;
	}
	# a :where() or :is() of one selector: its subject's key is ours
	for(i = 0; i < len last; i++) {
		x := last[i];
		if(x.kind == Css->Spseudo && (x.name == "is" || x.name == "where") && len x.sub == 1 && x.sub[0].pseudo == nil) {
			b := x.sub[0];
			(k, v) := keyof(b.parts[len b.parts - 1]);
			h := strhash(v, Nbucket);
			case k {
			Css->Sid =>
				e.key = v;
				idx.id[h] = e :: idx.id[h];
				return;
			Css->Sclass =>
				e.key = v;
				idx.class[h] = e :: idx.class[h];
				return;
			Css->Stype =>
				e.key = v;
				idx.tag[h] = e :: idx.tag[h];
				return;
			}
		}
	}
	# an attribute it must have, or the root it must be
	for(i = 0; i < len last; i++) {
		x := last[i];
		k: string;
		if(x.kind == Css->Sattr && x.a != 0)
			;	# (its name here has a prefix)
		else if(x.kind == Css->Sattr)
			k = lower(x.name);
		else if(x.kind == Css->Spseudo && x.name == "root")
			k = ":root";
		if(k != nil) {
			h := strhash(k, Nbucket);
			e.key = k;
			idx.attr[h] = e :: idx.attr[h];
			return;
		}
	}
	idx.other = e :: idx.other;
}

# The most selective key of a compound: (Sid, id), (Sclass, class),
# (Stype, tag), or (-1, nil).
keyof(c: array of ref Simple): (int, string)
{
	k := -1;
	v: string;
	for(i := 0; i < len c; i++)
		case c[i].kind {
		Css->Sid =>
			return (Css->Sid, c[i].name);
		Css->Sclass =>
			if(k != Css->Sclass) {
				k = Css->Sclass;
				v = c[i].name;
			}
		Css->Stype =>
			if(k < 0) {
				k = Css->Stype;
				v = c[i].name;
			}
		}
	return (k, v);
}

# ---- the ancestor filter ----
#
# Each element gets a small Bloom filter of the tags, ids and classes of
# its ancestors.  A selector's compounds that must match ancestors (those
# joined to the subject by descendant and child combinators) contribute
# the bits they require; if the element's filter lacks any, the selector
# cannot match and is skipped without walking the tree.

Nbloom: con 2048;	# bits (with 256, GitHub's deep pages styled in 516 ms, not 432)

ancbits(s: ref Sel): array of int
{
	bits: list of int;
	for(k := len s.parts - 1; k > 0; k--) {
		c := s.combs[k];
		if(c != ' ' && c != '>')
			break;
		cp := s.parts[k-1];
		for(i := 0; i < len cp; i++)
			case cp[i].kind {
			Css->Stype =>
				bits = bloomhash("t" + cp[i].name) :: bits;
			Css->Sid =>
				bits = bloomhash("#" + cp[i].name) :: bits;
			Css->Sclass =>
				bits = bloomhash("." + cp[i].name) :: bits;
			}
	}
	if(bits == nil)
		return nil;
	a := array[len bits] of int;
	for(i := 0; bits != nil; bits = tl bits)
		a[i++] = hd bits;
	return a;
}

bloomhash(s: string): int
{
	return strhash(s, Nbloom);
}

# the filter for n's children: n's own filter plus n's features
childfilter(m: ref M, n: int, f: array of int): array of int
{
	c := array[Nbloom/32] of {* => 0};
	if(f != nil)
		c[0:] = f;
	nd := m.d.nodes[n];
	nm := nd.name;
	if(nd.ns != Dom->HTML)
		nm = lower(nm);
	bloomset(c, "t" + nm);
	if((id := m.d.attr(n, "id")) != nil)
		bloomset(c, "#" + id);
	for(cl := classesof(m, n); cl != nil; cl = tl cl)
		if(hd cl != "")
			bloomset(c, "." + hd cl);
	return c;
}

bloomset(f: array of int, s: string)
{
	b := bloomhash(s);
	f[b>>5] |= 1 << (b & 31);
}

bloomok(f, bits: array of int): int
{
	if(f == nil)
		return 0;
	for(i := 0; i < len bits; i++) {
		b := bits[i];
		if((f[b>>5] & (1 << (b & 31))) == 0)
			return 0;
	}
	return 1;
}

# ---- selector matching ----

M: adt {
	d:	ref Doc;
	env:	ref Env;
	classes:	array of list of string;	# per node, lazily
	cls:	array of array of int;	# per node, lazily: its classes interned
	sig:	array of big;	# per node, lazily: its own tag, id and classes as bits (bit 0: computed)
	cuetop:	int;		# the caption whose text ::cue(B) is matched in, 0 none
	index:	array of int;	# per node: 1-based index among element siblings, lazily
	count:	array of int;	# per node: number of element children, lazily (+1)
	scope:	int;	# what :scope matches; 0, the root
	host:	int;	# matching a shadow tree's rules: its host (featureless but for :host), and
	sroot:	int;	# its root
	flat:	ref Dom->Flat;	# the flat tree, if there are shadow roots (for ::slotted)
	langs:	array of string;	# per node, lazily: its language for :lang(), lower case (Nolang none)
	later:	list of (ref Sel, int, int, array of byte);	# :has(~ x): per selector, host and scope, per node: 1 no, 2 yes
	filt:	array of array of int;	# per node: the filter for its children, as a pass comes to them
	used:	list of int;	# the nodes any of these is of (mdone)
};

Nolang: con "\u0000";

matcher(d: ref Doc, env: ref Env): ref M
{
	m := mfree;
	mfree = nil;
	if(m != nil && len m.index >= d.n) {
		(m.d, m.env) = (d, env);
		return m;
	}
	n := room(d.n);
	return ref M(d, env, array[n] of list of string, array[n] of array of int, array[n] of big, 0, array[n] of {* => 0}, array[n] of {* => 0}, 0, 0, 0, nil, nil, nil, array[n] of array of int, nil);
}

# A pass over a few elements is asked for at each change a page's script
# asks about, and each made anew what has a place for every node there
# ever was (sixteen arrays, for one element's style: most of an editing
# page's time).  What it used is emptied and kept for the next.
mfree: ref M;
spare: ref Computed;	# elementin's

mdone(m: ref M)
{
	for(l := m.used; l != nil; l = tl l) {
		n := hd l;
		(m.classes[n], m.cls[n], m.filt[n]) = (nil, nil, nil);
		m.sig[n] = big 0;
		(m.index[n], m.count[n]) = (0, 0);
	}
	m.used = nil;
	(m.cuetop, m.scope, m.host, m.sroot) = (0, 0, 0, 0);
	(m.flat, m.langs, m.later) = (nil, nil, nil);
	(m.d, m.env) = (nil, nil);
	mfree = m;
}

# as many places as n nodes want, with some for those to come
room(n: int): int
{
	return n + n/8 + 32;
}

# prev, to be changed into the styles d has now: a copy, if what moves
# is to begin from prev or it has not the room
nextstyles(d: ref Doc, prev: ref Computed, counters: ref Counters): ref Computed
{
	if((!timed && wasstyled == nil || wasstyled == prev) && len prev.st >= d.n && len prev.before >= d.n && len prev.after >= d.n && len prev.marker >= d.n &&
	   len prev.firstletter >= d.n && len prev.firstline >= d.n && len prev.placeholder >= d.n && len prev.scrollmarker >= d.n &&
	   len prev.smgroup >= d.n && len prev.dcontent >= d.n && len prev.dbefore >= d.n && len prev.dafter >= d.n && len prev.sbutton >= d.n &&
	   len prev.dfline >= d.n && len prev.dfletter >= d.n && len prev.colmarker >= d.n) {
		c := ref *prev;
		c.counters = counters;
		if(wasstyled != nil) {
			forgetolds();
			if(len olds < d.n)
				olds = array[room(d.n)] of ref Olds;
			oldkept = 1;
		}
		return c;
	}
	n := room(d.n);
	return ref Computed(grow(prev.st, n), grow(prev.before, n), grow(prev.after, n), grow(prev.marker, n),
		grow(prev.firstletter, n), grow(prev.firstline, n), grow(prev.placeholder, n),
		grow(prev.scrollmarker, n), grow(prev.smgroup, n), grow(prev.dcontent, n), grow(prev.dbefore, n), grow(prev.dafter, n),
		growsb(prev.sbutton, n), grow(prev.dfline, n), grow(prev.dfletter, n), growsb(prev.colmarker, n), counters, prev.said);
}

wipestyles(c: ref Computed, n: int)
{
	(c.st[n], c.before[n], c.after[n], c.marker[n], c.firstletter[n], c.firstline[n]) = (nil, nil, nil, nil, nil, nil);
	(c.placeholder[n], c.scrollmarker[n], c.smgroup[n], c.dcontent[n], c.dbefore[n], c.dafter[n]) = (nil, nil, nil, nil, nil, nil);
	(c.dfline[n], c.dfletter[n]) = (nil, nil);
	(c.sbutton[n], c.colmarker[n]) = (nil, nil);
}

# n's language: its lang (or xml:lang) or its parent's, else the
# document's; Nolang if none.  Kept for each node, as :lang() rules
# are asked of every element (Apple's home page: a fifth of styling
# was walking up for lang)
xmllang(d: ref Doc, n: int): string
{
	if(!d.xml && d.nodes[n].ns == Dom->HTML)
		return d.attr(n, "\u0000xmllang");	# (dom.js's setAttributeNS)
	return d.attr(n, "xml:lang");
}

elang(m: ref M, n: int): string
{
	if(m.langs == nil || n >= len m.langs) {
		a := array[m.d.n] of string;
		if(m.langs != nil)
			a[0:] = m.langs;
		m.langs = a;
	}
	if((l := m.langs[n]) != nil)
		return l;
	d := m.d;
	l = xmllang(d, n);	# XHTML's, before lang (HTML §3.2.6.2; lang-pseudo-class-in-has-xhtml)
	ns := d.nodes[n].ns;
	nolang := l == nil && (d.xml || ns != Dom->HTML) && d.hasattr(n, "xml:lang");	# (in HTML as it is read it is an attribute of that name and no more: lang-xmllang-01)
	if(l == nil && (ns == Dom->HTML || ns == Dom->SVG)) {	# (an element of no such language's own "lang" is its own affair)
		l = d.attr(n, "lang");
		nolang |= l == nil && d.hasattr(n, "lang");
	}
	if(l != nil)
		l = lower(l);
	else if(nolang)
		l = Nolang;	# (lang="": not known, whatever it is in)
	else if((p := langparent(m, n)) != 0)
		l = elang(m, p);
	else if(d.lang != nil)
		l = lower(d.lang);	# the document's, from <meta http-equiv> (lang-selector-006)
	else
		l = Nolang;
	m.langs[n] = l;
	return l;
}

# the element n takes its language from: its parent element, or at the
# top of a shadow tree its host (Selectors 4 §7.2: the language is
# inherited through the flat tree's hosts)
langparent(m: ref M, n: int): int
{
	d := m.d;
	if((p := parentel(d, n)) != 0 || d.shadows == nil)
		return p;
	r := d.nodes[n].parent;
	for(rl := d.shadows; rl != nil; rl = tl rl)
		if(r != 0 && (hd rl).t1 == r)
			return (hd rl).t0;
	return 0;
}

# n's parent element for a selector of a shadow tree: past the tree's
# top, its host, and nothing past that
parentelm(m: ref M, n: int): int
{
	if(n == m.host && m.host != 0 || n == m.cuetop)
		return 0;
	d := m.d;
	p := d.nodes[n].parent;
	if(p != 0 && d.nodes[p].kind != Dom->Element)
		p = 0;
	if(p == 0 && m.host != 0 && m.d.nodes[n].parent == m.sroot)
		return m.host;
	return p;
}

# a compound at the shadow host, seen from its tree: only :host and
# :host(<compound>) can match it (CSS Scoping §3.1.1)
hostcompound(m: ref M, c: array of ref Simple, n: int): int
{
	return hostcomp3(m, c, n) == 1;
}

# the element above n in the flat tree, else its parent or shadow host
flatup(m: ref M, n: int): int
{
	p := 0;
	if(m.flat != nil && n < len m.flat.parent)
		p = m.flat.parent[n];
	if(p == 0)
		p = composedparent(m.d, n);
	while(p != 0 && m.d.nodes[p].kind != Dom->Element) {
		if(m.d.nodes[p].kind == Dom->Document && p == 1)
			return 0;
		p = composedparent(m.d, p);
	}
	return p;
}

# the element n has its directionality from: its parent, a shadow tree's
# the host (HTML §3.2.6.4)
dirparent(d: ref Doc, n: int): int
{
	for(p := composedparent(d, n); p != 0; p = composedparent(d, p))
		if(d.nodes[p].kind == Dom->Element)
			return p;
	return 0;
}

# whether a compound names the shadow host, in an :is() of it too
nameshost(c: array of ref Simple): int
{
	for(i := 0; i < len c; i++)
		if(c[i].kind == Css->Spseudo)
			case c[i].name {
			"host" or "host-context" =>
				return 1;
			"is" or "where" or "not" or "matches" or "any" =>
				for(k := 0; k < len c[i].sub; k++)
					if(len c[i].sub[k].parts == 1 && nameshost(c[i].sub[k].parts[0]))
						return 1;
			}
	return 0;
}

namesscope(c: array of ref Simple): int
{
	for(i := 0; i < len c; i++)
		if(c[i].kind == Css->Spseudo)
			case c[i].name {
			"scope" =>
				return 1;
			"is" or "where" =>
				for(k := 0; k < len c[i].sub; k++)
					if(len c[i].sub[k].parts == 1 && namesscope(c[i].sub[k].parts[0]))
						return 1;
			}
	return 0;
}

# 1 the compound matches the featureless host, 0 it does not, -1 it
# cannot (it asks what a featureless element has none of): :host, and
# :is, :where and :not of compounds that can, alone (Selectors 4 §4,
# featureless-004: :not(:not(:host)) matches, :not(aside) does not)
hostcomp3(m: ref M, c: array of ref Simple, n: int): int
{
	if(len c == 0)
		return -1;
	res := 1;
	for(i := 0; i < len c; i++) {
		x := c[i];
		r := -1;
		if(x.kind == Css->Spseudo)
		case x.name {
		"host" =>
			r = 1;
			if(x.sub != nil) {
				# matched in the host's own tree
				(h, sr) := (m.host, m.sroot);
				(m.host, m.sroot) = (0, 0);
				ok := 0;
				for(k := 0; k < len x.sub && !ok; k++)
					ok = matchsel(m, x.sub[k], n);
				(m.host, m.sroot) = (h, sr);
				r = ok;
			}
		"host-context" =>
			# the host or something above it (CSS Scoping §3.1.2)
			(h, sr) := (m.host, m.sroot);
			(m.host, m.sroot) = (0, 0);
			r = 0;
			for(a := n; a != 0 && !r; a = flatup(m, a))
				for(k := 0; k < len x.sub && !r; k++)
					r = matchsel(m, x.sub[k], a);
			(m.host, m.sroot) = (h, sr);
		"-ns" =>
			# the default namespace: a compound of :host alone is not
			# held to it, and * matches nothing that is featureless
			# (featureless-007)
			r = 1;
			for(j := 0; j < len c; j++)
				if(c[j].kind != Css->Spseudo || c[j].name != "host" && c[j].name != "host-context" && c[j].name != "-ns" && c[j].name != "has")
					r = 0;
		"is" or "where" or "not" or "matches" or "any" =>
			r = -1;
			for(k := 0; k < len x.sub; k++) {
				q := x.sub[k];
				if(len q.parts != 1 || q.pseudo != nil)
					continue;
				v := hostcomp3(m, q.parts[0], n);
				if(v > r)
					r = v;
			}
			if(x.name == "not" && r >= 0)
				r = !r;
		"scope" =>
			if(m.scope > 0)
				r = n == m.scope;	# an @scope's root (scope-implicit)
		"has" =>
			# beside :host, of the shadow tree's elements (featureless-005)
			for(j := 0; j < len c; j++)
				if(c[j].kind == Css->Spseudo && c[j].name == "host")
					r = 0;
			if(r == 0 && m.sroot != 0)
				for(k := 0; k < len x.sub && !r; k++)
					if(x.sub[k].combs[0] != '+' && x.sub[k].combs[0] != '~')
						r = hassub(m, x.sub[k], m.sroot, 0, n);
		}
		if(r < 0)
			return -1;
		if(r == 0)
			res = 0;
	}
	return res;
}

# n's position among its element siblings, from the previous sibling's
# when that is known, so a walk over siblings costs O(1) each.
elindex(m: ref M, n: int): int
{
	if(n < len m.index && m.index[n] != 0)
		return m.index[n];
	i := 1;
	p := prevel(m.d, n);
	if(p != 0)
		i = elindex(m, p) + 1;
	if(n < len m.index) {
		m.index[n] = i;
		m.used = n :: m.used;
	}
	return i;
}

elcount(m: ref M, parent: int): int
{
	if(parent <= 0)
		return 1;	# itself: one a script took out, or has not put in (page-fuzz 2500306: nodes[0] is nil)
	if(parent < len m.count && m.count[parent] != 0)
		return m.count[parent] - 1;
	k := 0;
	for(c := m.d.nodes[parent].first; c != 0; c = m.d.nodes[c].next)
		if(m.d.nodes[c].kind == Dom->Element)
			k++;
	if(parent < len m.count) {
		m.count[parent] = k + 1;
		m.used = parent :: m.used;
	}
	return k;
}

# The matcher match() last made, and the document's gen then: a page's
# querySelectorAll asks of every element in turn, and a matcher's caches
# are as long as the document, so one made per element made a query's
# time the square of the document's size (GitHub's home page: 711
# queries, 18.7 s).  Any change to the document bumps its gen.
lastm: ref M;
lastgen := -1;
defenv: ref Env;

# A document shown no more.  The matcher kept for a page's scripts
# (querySelector, matches) holds its document, and nothing replaced it
# but another page's scripts asking: a page left for one with no
# scripts stayed whole, every node of it.
forgetdoc(d: ref Doc)
{
	unmoved(d);
	if(d == nil)
		return;
	# what the last pass was made with, which each begins without: its
	# context asks the page's boxes, and kept the last page closed whole
	ctxnow = nil;
	movctx = nil;
	movparent = nil;
	movmds = nil;
	movacc = nil;
	wasasked = nil;
	animtrees = nil;
	askpar = nil;
	if(timeddoc == d) {
		timeddoc = nil;
		wasstyled = nil;
	}
	tlks: list of ref Tlask;
	for(; tlasks != nil; tlasks = tl tlasks)
		if((hd tlasks).d != d)
			tlks = hd tlasks :: tlks;
	tlasks = tlks;
	if((m := lastm) != nil && m.d == d) {
		lastm = nil;
		lastgen = -1;
	}
	if(trdoc == d) {
		trdoc = nil;
		trtab = nil;
	}
	if(attrdoc == d)
		attrdoc = nil;
	if(docsib == d)
		docsib = nil;
}

match(d: ref Doc, n: int, sel: ref Sel, env: ref Env, scope: int): int
{
	if(sys == nil)
		init();
	if(env == nil) {
		if(defenv == nil)
			defenv = ref Env(1024, 768, 1.0, 0, 0, 0, 0, 0, 0, 0, nil, 0, 0);
		env = defenv;
	}
	m := lastm;
	if(m == nil || m.d != d || m.env != env || lastgen != d.gen || len m.index < d.n) {
		if(m != nil)
			mdone(m);
		m = matcher(d, env);
		lastm = m;
		lastgen = d.gen;
	}
	m.scope = scope;
	m.host = m.sroot = 0;
	m.flat = nil;
	return matchsel(m, sel, n);
}

classesof(m: ref M, n: int): list of string
{
	if(n >= len m.classes) {
		a := array[m.d.n] of list of string;
		a[0:] = m.classes;
		m.classes = a;
	}
	c := m.classes[n];
	if(c == nil) {
		v := m.d.attr(n, "class");
		if(v == nil)
			c = "" :: nil;
		else {
			(nil, c) = sys->tokenize(v, " \t\n\r\f");
			if(c == nil)
				c = "" :: nil;
		}
		m.classes[n] = c;
		m.used = n :: m.used;
	}
	return c;
}

# Class names as numbers: a selector's class is compared with an
# element's as an integer, not a string (the commonest test in matching;
# a class selector keeps its number in its a, which classes do not use).
# The table is the module's, so locked: two pages may be styled at once.
itab: array of list of (string, int);
nitab := 0;
ilock: chan of int;
ilockpid := 0;	# who holds it: a page's realm, killed as its page goes, may (lockitab)
stlk: chan of int;

intern(s: string): int
{
	h := 0;
	for(i := 0; i < len s; i++)
		h = h * 31 + s[i];
	h = (h & 16r7FFFFFFF) % len itab;
	# looked for with no lock: a bucket is a list replaced whole
	for(l := itab[h]; l != nil; l = tl l)
		if((hd l).t0 == s)
			return (hd l).t1;
	lockitab();
	for(l = itab[h]; l != nil; l = tl l)
		if((hd l).t0 == s) {
			unlockitab();
			return (hd l).t1;
		}
	id := nitab + 1;
	{
		itab[h] = (s, id) :: itab[h];
	} exception e {
	"*" =>
		unlockitab();	# (no memory for the cell: the table is every page's)
		raise e;
	}
	nitab = id;
	unlockitab();
	return id;
}

lockitab()
{
	# the pid had first: taken and then asked for (a call), a process
	# killed between them held the lock with none recorded, for good
	me := sys->pctl(0, nil);
	for(;;) {
		alt {
		ilock <-= 1 =>
			ilockpid = me;
			return;
		* =>
			;
		}
		h := ilockpid;
		if(h > 0 && !alive(h)) {
			stlk <-= 1;
			if(ilockpid == h && !alive(h)) {
				alt {
				<-ilock =>
					ilockpid = 0;
				* =>
					;
				}
			}
			<-stlk;
		}
		sys->sleep(1);
	}
}

unlockitab()
{
	ilockpid = 0;
	<-ilock;
}

# whether process pid is still there; one in a name space with no
# devices (a page's realm) cannot see, and takes it that it is
alive(pid: int): int
{
	if(progstatus(pid))
		return 1;
	return !progstatus(sys->pctl(0, nil));
}

# by name first: a browser that has given up devices (charon.b's
# nodevices) still has /prog, and cannot attach #p
progstatus(pid: int): int
{
	fd := sys->open(sys->sprint("/prog/%d/status", pid), Sys->OREAD);
	if(fd == nil)
		fd = sys->open(sys->sprint("#p/%d/status", pid), Sys->OREAD);
	if(fd == nil)
		return 0;
	# one that broke is kept, and lets go of nothing
	buf := array[256] of byte;
	n := sys->read(fd, buf, len buf);
	if(n <= 0)
		return 1;
	(nil, f) := sys->tokenize(string buf[0:n], " \t");
	for(i := 0; i < 4 && f != nil; i++)
		f = tl f;
	return f == nil || hd f != "broken";
}

clsof(m: ref M, n: int): array of int
{
	if(n >= len m.cls) {
		a := array[m.d.n] of array of int;
		a[0:] = m.cls;
		m.cls = a;
	}
	c := m.cls[n];
	if(c == nil) {
		k := 0;
		for(l := classesof(m, n); l != nil; l = tl l)
			k++;
		c = array[k] of int;
		k = 0;
		for(l = classesof(m, n); l != nil; l = tl l)
			c[k++] = intern(hd l);
		m.cls[n] = c;	# (used: classesof has said)
	}
	return c;
}

hasclassx(m: ref M, n: int, x: ref Simple): int
{
	id := x.a;
	if(id == 0) {
		id = intern(x.name);
		x.a = id;
	}
	c := clsof(m, n);
	for(i := 0; i < len c; i++)
		if(c[i] == id)
			return 1;
	return 0;
}

parentel(d: ref Doc, n: int): int
{
	p := d.nodes[n].parent;
	if(p != 0 && d.nodes[p].kind == Dom->Element)
		return p;
	return 0;
}

# the document's element: its parent is the document, where one at the
# top of a shadow tree (Pharos's <slot name="top">) has none either
isroot(d: ref Doc, n: int): int
{
	return d.nodes[n].parent == 1;
}

# the root of a document, the page's or another a script has; a fragment
# is a document's node with no name
docroot(d: ref Doc, n: int): int
{
	p := d.nodes[n].parent;
	return p == 1 || p > 1 && d.nodes[p].kind == Dom->Document && d.nodes[p].name == "#document";
}

# the element its document's address has for a fragment
targetof(m: ref M, n: int): int
{
	d := m.d;
	for(p := n; d.nodes[p].parent != 0; p = d.nodes[p].parent)
		;
	if(p > 1 && d.nodes[p].attrs != nil && d.hasattr(p, "\0target"))	# (a frame's: dom.js's marktarget)
		return int d.attr(p, "\0target");
	return m.env.target;
}

# the element a copy of which is being styled, with nothing beside it (instance)
alone := 0;
aloneuse := 0;	# the <use> it is of
usehover := 0;	# whether the pointer is on the <use> it is of

prevel(d: ref Doc, n: int): int
{
	if(n == alone && n != 0)
		return 0;
	for(n = d.nodes[n].prev; n != 0; n = d.nodes[n].prev)
		if(d.nodes[n].kind == Dom->Element)
			return n;
	return 0;
}

nextel(d: ref Doc, n: int): int
{
	if(n == alone && n != 0)
		return 0;
	for(n = d.nodes[n].next; n != 0; n = d.nodes[n].next)
		if(d.nodes[n].kind == Dom->Element)
			return n;
	return 0;
}

matchsel(m: ref M, s: ref Sel, n: int): int
{
	return matchfrom(m, s, len s.parts - 1, n, 0);
}

# Does compound k (and everything to its left) match at n?  anchor is
# the :has() anchor for relative selectors, else 0.
# A compound's tag, id and classes, and a node's own, as bits of a
# word: a node whose bits lack one of a compound's cannot match it, which
# is found before the compound is tried.  A descendant combinator tries
# its compound at each ancestor in turn (GitHub's pages: 2.9 million a
# styling, nearly all failing).
featbit(s: string): big
{
	return big 1 << (strhash(s, 63) + 1);
}

selmasks(s: ref Sel): array of big
{
	a := array[len s.parts] of big;
	for(k := 0; k < len s.parts; k++) {
		mk := big 0;
		c := s.parts[k];
		for(i := 0; i < len c; i++)
			case c[i].kind {
			Css->Stype =>
				mk |= featbit("t" + c[i].name);
			Css->Sid =>
				mk |= featbit("#" + c[i].name);
			Css->Sclass =>
				mk |= featbit("." + c[i].name);
			}
		a[k] = mk;
	}
	s.masks = a;
	return a;
}

nodesig(m: ref M, n: int): big
{
	if(n >= len m.sig) {
		a := array[m.d.n] of big;
		a[0:] = m.sig;
		m.sig = a;
	}
	if((sg := m.sig[n]) != big 0)
		return sg;
	d := m.d;
	nd := d.nodes[n];
	nm := nd.name;
	if(nd.ns != Dom->HTML)
		nm = lower(nm);	# as compound compares it
	if(nd.ns < 0 || nd.ns >= Dom->OtherNS)
		nm = localpart(nm);
	sg = big 1 | featbit("t" + nm);
	if((id := d.attr(n, "id")) != nil)
		sg |= featbit("#" + id);
	for(cl := classesof(m, n); cl != nil; cl = tl cl)
		sg |= featbit("." + hd cl);
	m.sig[n] = sg;	# (so here)
	return sg;
}

matchfrom(m: ref M, s: ref Sel, k, n, anchor: int): int
{
	masks := s.masks;
	if(masks == nil)
		masks = selmasks(s);
	if((mk := masks[k]) != big 0 && (nodesig(m, n) & mk) != mk)
		return 0;
	if(!compound(m, s.parts[k], n))
		return 0;
	d := m.d;
	c := s.combs[k];
	if(k == 0) {
		if(anchor == 0 || c == 0)
			return 1;
		# relative selector: relate n to the anchor
		case c {
		' ' =>
			# (to the host from its shadow tree, featureless-005)
			for(p := parentelm(m, n); p != 0; p = parentelm(m, p))
				if(p == anchor)
					return 1;
		'>' =>
			return parentelm(m, n) == anchor;
		'+' =>
			return prevel(d, n) == anchor;
		'~' =>
			for(p := prevel(d, n); p != 0; p = prevel(d, p))
				if(p == anchor)
					return 1;
		}
		return 0;
	}
	case c {
	' ' =>
		# with only descendant combinators further left, the nearest
		# ancestor part k-1 matches is the one to go on from: what
		# matches above a farther one is above it too.  (Trying each
		# ancestor in turn was most of GitHub's styling: .a .b .c
		# against every ancestor of every ancestor.)
		desc := anchor == 0 || s.combs[0] == ' ';
		for(j := 1; j < k && desc; j++)
			desc = s.combs[j] == ' ';
		mk := masks[k-1];
		for(p := parentelm(m, n); p != 0; p = parentelm(m, p)) {
			if(mk != big 0 && (nodesig(m, p) & mk) != mk)
				continue;
			if(!desc) {
				if(matchfrom(m, s, k-1, p, anchor))
					return 1;
			} else if(compound(m, s.parts[k-1], p))
				return matchfrom(m, s, k-1, p, anchor);
		}
	'>' =>
		if((p := parentelm(m, n)) != 0)
			return matchfrom(m, s, k-1, p, anchor);
	'S' =>
		# ::slotted: from a light node to the slot of this shadow tree it is in
		if(m.flat == nil || m.sroot == 0 || m.flat.parent[n] == d.nodes[n].parent)
			return 0;	# (a light child of the host: not a slot's fallback content)
		p := m.flat.parent[n];
		while(p != 0 && d.nodes[p].kind == Dom->Element && d.nodes[p].name == "slot") {
			if(m.flat.scope[p] == m.sroot)
				return matchfrom(m, s, k-1, p, anchor);
			if(m.flat.parent[p] == d.nodes[p].parent)
				break;
			p = m.flat.parent[p];	# (a slot that is itself in a slot)
		}
	'P' =>
		# ::part(): from an element to its tree's host (partrules)
		if(parthost != 0)
			return matchfrom(m, s, k-1, parthost, anchor);
	'+' =>
		if((p := prevel(d, n)) != 0)
			return matchfrom(m, s, k-1, p, anchor);
	'~' =>
		for(p := prevel(d, n); p != 0; p = prevel(d, p))
			if(matchfrom(m, s, k-1, p, anchor))
				return 1;
	}
	return 0;
}

compound(m: ref M, c: array of ref Simple, n: int): int
{
	if(m.host != 0 && n == m.host)
		return hostcompound(m, c, n);
	d := m.d;
	nd := d.nodes[n];
	for(i := 0; i < len c; i++) {
		x := c[i];
		case x.kind {
		Css->Stype =>
			if(d.xml || nd.ns < 0 || nd.ns >= Dom->OtherNS) {	# (these an XML document a script parsed has)
				nm := nd.name;
				if(nd.ns < 0 || nd.ns >= Dom->OtherNS)	# (with its prefix, as written)
					nm = localpart(nm);
				if(x.val != nil && nm != x.val || x.val == nil && nm != x.name)
					return 0;
			} else if(nd.ns == Dom->HTML) {
				if(nd.name != x.name)
					return 0;
			} else if(lower(nd.name) != x.name)
				return 0;
		Css->Suniversal =>
			;
		Css->Sid =>
			if(d.attr(n, "id") != x.name)
				return 0;
		Css->Sclass =>
			if(!hasclassx(m, n, x))
				return 0;
		Css->Sattr =>
			if(x.a != 0) {
				if(!matchnsattr(d, n, x))
					return 0;
				break;
			}
			# not d.attr() != nil: an empty value is nil in Limbo
			an := x.name;
			if(x.asis != nil && (d.xml || d.nodes[n].ns != Dom->HTML))
				an = x.asis;	# ([viewBox]: HTML 4.16.2)
			if(!d.hasattr(n, an) || !matchattr(d.attr(n, an), x, !d.xml && d.nodes[n].ns == Dom->HTML && htmlcaseless(x.name)))
				return 0;
		Css->Spseudo =>
			if(!pseudo(m, x, n))
				return 0;
		}
	}
	return 1;
}

localpart(nm: string): string
{
	for(i := 0; i < len nm; i++)
		if(nm[i] == ':')
			return nm[i+1:];
	return nm;
}

# [ns|name] and [*|name]: an attribute with a prefix is in the namespace
# that n, or an ancestor, declares it for
matchnsattr(d: ref Doc, n: int, x: ref Simple): int
{
	nm := x.name;
	if(x.asis != nil && (d.xml || d.nodes[n].ns != Dom->HTML))
		nm = x.asis;
	if(x.a == 1 && d.hasattr(n, nm) && matchattr(d.attr(n, nm), x, !d.xml && d.nodes[n].ns == Dom->HTML && htmlcaseless(x.name)))
		return 1;
	for(a := d.nodes[n].attrs; a != nil; a = tl a) {
		(an, av) := hd a;
		k := len an - len nm - 1;
		if(k > 4 && an[0] == 0 && an[k] == ' ' && an[k+1:] == nm && an[0:4] == "\0ns ") {	# (as setAttributeNS keeps one: dom.js's keyparts)
			if((x.a == 1 || css->nsof(an[4:k]) == x.a - Css->Attrns) && matchattr(av, x, 0))
				return 1;
			continue;
		}
		if(k <= 0 || an[k] != ':' || an[k+1:] != nm || an[0:k] == "xmlns")
			continue;
		if((x.a == 1 || css->nsof(prefixns(d, n, an[0:k])) == x.a - Css->Attrns) && matchattr(av, x, 0))
			return 1;
	}
	return 0;
}

prefixns(d: ref Doc, n: int, p: string): string
{
	for(; n > 0; n = d.nodes[n].parent)
		if(d.hasattr(n, "xmlns:" + p))
			return d.attr(n, "xmlns:" + p);
	case p {
	"xml" =>	return "http://www.w3.org/XML/1998/namespace";
	"xlink" =>	return "http://www.w3.org/1999/xlink";
	}
	return nil;
}

# HTML attributes whose values are compared case-insensitively in
# HTML documents (Selectors 4 §6.3, the list from HTML §4.17)
htmlcaseless(nm: string): int
{
	case nm {
	"accept" or "accept-charset" or "align" or "alink" or "axis" or "bgcolor" or "charset" or
	"checked" or "clear" or "codetype" or "color" or "compact" or "declare" or "defer" or "dir" or
	"direction" or "disabled" or "enctype" or "face" or "frame" or "hreflang" or "http-equiv" or
	"lang" or "language" or "link" or "media" or "method" or "multiple" or "nohref" or "noresize" or
	"noshade" or "nowrap" or "readonly" or "rel" or "rev" or "rules" or "scope" or "scrolling" or
	"selected" or "shape" or "target" or "text" or "type" or "valign" or "valuetype" or "vlink" =>
		return 1;
	}
	return 0;
}

matchattr(v: string, x: ref Simple, caseless: int): int
{
	want := x.val;
	if(x.icase == 1 || caseless && x.icase != 2) {
		v = lower(v);
		want = lower(want);
	}
	case x.op {
	Css->Aexists =>
		return 1;
	Css->Aequals =>
		return v == want;
	Css->Aword =>
		if(want == "")
			return 0;
		(nil, l) := sys->tokenize(v, " \t\n\r\f");
		for(; l != nil; l = tl l)
			if(hd l == want)
				return 1;
		return 0;
	Css->Adash =>
		return v == want || prefix(v, want + "-");
	Css->Aprefix =>
		return want != "" && prefix(v, want);
	Css->Asuffix =>
		return want != "" && len v >= len want && v[len v - len want:] == want;
	Css->Asubstr =>
		return want != "" && index(v, want, 0) >= 0;
	}
	return 0;
}

pseudo(m: ref M, x: ref Simple, n: int): int
{
	d := m.d;
	nd := d.nodes[n];
	case x.name {
	"scope" =>
		if(m.scope > 0)
			return n == m.scope;
		return isroot(d, n);
	"root" =>
		if(m.cuetop != 0)
			return n == m.cuetop && alone == 0;	# (the top of a <use>'s copy is no root)
		return docroot(d, n);
	"-ns" =>
		return nd.ns == x.a;	# a namespace (css.b's nssimple)
	"-part" =>
		for(pl := partnames; pl != nil; pl = tl pl)
			if(hd pl == x.val)
				return 1;
		return 0;
	"is" or "where" =>
		# a pseudo-element among them, as a nested rule's '&' under
		# ::before has, and they match nothing (contextually-invalid-selectors)
		for(i := 0; i < len x.sub; i++)
			if(x.sub[i].pseudo != nil)
				return 0;
		for(i = 0; i < len x.sub; i++)
			if(matchsel(m, x.sub[i], n))
				return 1;
		return 0;
	"not" =>
		for(i := 0; i < len x.sub; i++)
			if(matchsel(m, x.sub[i], n))
				return 0;
		return 1;
	"has" =>
		vm := visitmode;
		visitmode = 0;	# :has() does not see which links are visited (has-visited)
		r := has(m, x.sub, n);
		visitmode = vm;
		return r;
	"empty" =>
		for(c := nd.first; c != 0; c = d.nodes[c].next) {
			k := d.nodes[c].kind;
			if(k == Dom->Element || (k == Dom->Text && d.nodes[c].text != ""))
				return 0;
		}
		return 1;
	"first-child" =>
		return elindex(m, n) == 1;
	"last-child" =>
		return nextel(d, n) == 0;
	"only-child" =>
		return prevel(d, n) == 0 && nextel(d, n) == 0;
	"first-of-type" =>
		for(p := prevel(d, n); p != 0; p = prevel(d, p))
			if(sametag(d, p, n))
				return 0;
		return 1;
	"last-of-type" =>
		for(p := nextel(d, n); p != 0; p = nextel(d, p))
			if(sametag(d, p, n))
				return 0;
		return 1;
	"only-of-type" =>
		for(p := prevel(d, n); p != 0; p = prevel(d, p))
			if(sametag(d, p, n))
				return 0;
		for(p = nextel(d, n); p != 0; p = nextel(d, p))
			if(sametag(d, p, n))
				return 0;
		return 1;
	"nth-child" or "nth-last-child" or "nth-of-type" or "nth-last-of-type" =>
		if(x.sub != nil && !anymatch(m, x.sub, n))
			return 0;
		idx := 1;
		back := x.name == "nth-last-child" || x.name == "nth-last-of-type";
		oftype := x.name == "nth-of-type" || x.name == "nth-last-of-type";
		if(!oftype && x.sub == nil) {
			idx = elindex(m, n);
			if(back)
				idx = elcount(m, nd.parent) - idx + 1;
			return nth(x.a, x.b, idx);
		}
		p: int;
		if(back)
			p = nextel(d, n);
		else
			p = prevel(d, n);
		while(p != 0) {
			if(oftype) {
				if(sametag(d, p, n))
					idx++;
			} else if(x.sub == nil || anymatch(m, x.sub, p))
				idx++;
			if(back)
				p = nextel(d, p);
			else
				p = prevel(d, p);
		}
		return nth(x.a, x.b, idx);
	"link" =>
		return islink(nd) && !(visitmode && selflink(d, n) && seenlink(d, n));
	"-charon-quirks" =>	# the browser's own sheet's
		return d.quirks == 1;
	"any-link" =>
		return islink(nd);
	"visited" =>
		return visitmode && islink(nd) && selflink(d, n) && seenlink(d, n);
	"hover" =>
		if(alone != 0)	# (a pointer over a <use> is over what it draws)
			return n == alone && usehover;
		return statecontains(d, n, m.env.hover);
	"active" =>
		return d.hasattr(n, "\u0000active") || statecontains(d, n, m.env.active);	# (the mark: lib/js/keys.js)
	"focus" =>
		if(n != m.env.focus && d.shadows != nil && m.env.focus != 0)	# (a host's is what has it in its shadow tree)
			for(l := d.shadows; l != nil; l = tl l)
				if((hd l).t0 == n)
					return composedcontains(d, (hd l).t1, m.env.focus);
		return n == m.env.focus;
	"focus-visible" =>
		return n == m.env.focus && !d.hasattr(n, "\u0000noring");	# (dom.js's mark: the pointer focused it)
	"focus-within" =>
		if(m.flat != nil && m.env.focus > 0 && m.env.focus < len m.flat.parent) {
			# the flat tree: through the slot it is assigned to (focus-within-shadow-006)
			for(t := m.env.focus; t > 0 && t < len m.flat.parent; t = m.flat.parent[t])
				if(t == n)
					return 1;
				else if(ontop(d, t))
					break;
		}
		if(m.env.pse != nil && m.env.pse.focusn != 0 && composedcontains(d, n, m.env.pse.owner))
			return 1;	# (a scroll marker or button of it, or of a scroller in it)
		return statecontains(d, n, m.env.focus);
	"target" =>
		return n == targetof(m, n);
	"target-within" =>
		return contains(d, n, targetof(m, n));
	"target-current" =>
		return stateof(n) & Stcurrent;
	"target-before" =>
		return stateof(n) & Stbefore;
	"target-after" =>
		return stateof(n) & Stafter;
	"checked" =>
		case nd.tag {
		Dom->Tinput =>
			t := lower(d.attr(n, "type"));
			return (t == "checkbox" || t == "radio") && d.hasattr(n, "checked");
		Dom->Toption =>
			return d.hasattr(n, "selected") || shownoption(d, n);
		}
		return 0;
	"disabled" =>
		return (formcontrol(nd) || iscontrol(d, n)) && (d.hasattr(n, "disabled") || groupdisabled(d, n));
	"enabled" =>
		return (formcontrol(nd) || iscontrol(d, n)) && !d.hasattr(n, "disabled") && !groupdisabled(d, n);
	"required" =>
		return canrequire(d, n) && d.hasattr(n, "required");
	"optional" =>
		return canrequire(d, n) && !d.hasattr(n, "required");
	"read-only" =>
		return !editable(d, n);
	"read-write" =>
		return editable(d, n);
	"placeholder-shown" =>
		return (nd.tag == Dom->Tinput && inputhas(d, n, "placeholder") || nd.tag == Dom->Ttextarea) &&
			d.hasattr(n, "placeholder") && (nd.tag == Dom->Ttextarea && d.textof(n) == "" || nd.tag == Dom->Tinput && d.attr(n, "value") == "");
	"-cuein" =>
		# ::cue(B): what B matches in a caption, whose own box is
		# the root of what B sees (WebVTT 1 8.2.1)
		for(t := n; t != 0; t = d.nodes[t].parent)
			if(d.attr(t, "part") == "\u0001cue \u0001cuenode")
				break;
		if(t == 0)
			return 0;
		was := m.cuetop;
		m.cuetop = t;
		yes := 0;
		for(i := 0; i < len x.sub && !yes; i++)
			yes = x.sub[i].pseudo == nil && matchsel(m, x.sub[i], n);
		m.cuetop = was;
		return yes;
	"interest-source" or "interest-target" =>	# (lib/js/interest.js)
		return d.hasattr(n, "\u0000" + x.name);
	"past" or "future" =>	# of a video's captions (lib/js/media.js)
		return d.hasattr(n, "\u0000" + x.name);
	"popover-open" =>
		# opened by its invoker (browser.b): a mark markup cannot make
		return d.hasattr(n, "popover") && d.hasattr(n, Dom->POPOPEN);
	"playing" or "paused" or "seeking" or "muted" =>
		# a media element's, as its script's side of it says (media.js)
		if(nd.ns != Dom->HTML || nd.name != "video" && nd.name != "audio")
			return 0;
		m := d.attr(n, "\u0000media");
		case x.name {
		"playing" =>
			return index(m, "p", 0) >= 0;
		"paused" =>
			return index(m, "p", 0) < 0;
		"seeking" =>
			return index(m, "s", 0) >= 0;
		}
		return index(m, "m", 0) >= 0 || index(m, "u", 0) < 0 && d.hasattr(n, "muted");
	"modal" =>
		return ismodal(d, n) || d.hasattr(n, Dom->FULLSCREEN);
	"fullscreen" =>
		return d.hasattr(n, Dom->FULLSCREEN);
	"open" =>
		return d.hasattr(n, "open") || d.hasattr(n, Dom->SELOPEN);
	"closed" =>
		return !d.hasattr(n, "open") && !d.hasattr(n, Dom->SELOPEN);
	"-charon-base" =>
		return inbase(d, n);
	"defined" =>
		# a custom element once its class is there (dom.js); with no
		# scripts, none waits for one
		if(!d.scripted || nd.ns != Dom->HTML || (nd.tag != Dom->Tnone || !customname(nd.name)) && !d.hasattr(n, "is") && !d.hasattr(n, "\u0000is"))
			return 1;	# (one of HTML's own waits for one if it was made with an is)
		return d.hasattr(n, "\u0000defined");
	"indeterminate" =>
		return isindeterminate(d, n);
	"default" =>
		return isdefault(d, n);
	"valid" or "invalid" or "in-range" or "out-of-range" or "user-valid" or "user-invalid" =>
		return validity(d, n, x.name);
	"lang" =>
		if((l := elang(m, n)) == Nolang)
			return 0;
		return langmatch(l, x.val);
	"dir" =>
		# the directionality the dir attributes give (HTML §3.2.6.4):
		# the nearest valid one, auto by the first strong character
		# of the text, else ltr (dir-style-01a)
		rtl := isrtl(d, n);
		case lower(x.val) {
		"ltr" =>	return !rtl;
		"rtl" =>	return rtl;
		}
		return 0;
	"state" =>	# what a component says it is (lib/js/internals.js)
		said := d.attr(n, "\u0000states");
		want := " " + x.val + " ";
		for(k := 0; k + len want <= len said; k++)
			if(said[k:k + len want] == want)
				return 1;
		return 0;
	"host" or "host-context" =>
		return 0;
	}
	return 0;
}

# is n an option of a disabled <optgroup> (HTML §4.10.10)?
customname(s: string): int
{
	if(s == nil || s[0] < 'a' || s[0] > 'z')
		return 0;
	dash := 0;
	for(i := 1; i < len s; i++)
		case s[i] {
		'-' =>	dash = 1;
		'A' to 'Z' =>	return 0;
		}
	case s {
	"annotation-xml" or "color-profile" or "font-face" or "font-face-src" or "font-face-uri" or "font-face-format" or "font-face-name" or "missing-glyph" =>
		return 0;
	}
	return dash;
}

# whether option n is in an optgroup that is disabled
optgroupoff(d: ref Doc, n: int): int
{
	for(p := d.nodes[n].parent; p != 0; p = d.nodes[p].parent)
		case d.nodes[p].tag {
		Dom->Toptgroup =>	return d.hasattr(p, "disabled");
		Dom->Tselect or Dom->Toption or Dom->Tdatalist or Dom->Thr =>	return 0;
		}
	return 0;
}

groupdisabled(d: ref Doc, n: int): int
{
	tag := d.nodes[n].tag;
	if(iscontrol(d, n))
		tag = Dom->Tinput;
	case tag {
	Dom->Tinput or Dom->Tbutton or Dom->Tselect or Dom->Ttextarea or Dom->Tfieldset =>
		# in a fieldset that is, and not in its first legend (HTML 4.10.19.5)
		c := n;
		for(p := d.nodes[n].parent; p != 0; p = d.nodes[p].parent) {
			if(d.nodes[p].tag == Dom->Tfieldset && d.nodes[p].ns == Dom->HTML && d.hasattr(p, "disabled")) {
				for(k := d.nodes[p].first; k != 0; k = d.nodes[k].next)
					if(d.nodes[k].tag == Dom->Tlegend && d.nodes[k].ns == Dom->HTML)
						break;
				if(k != c)
					return 1;
			}
			c = p;
		}
		return 0;
	Dom->Toption or Dom->Toptgroup =>
		;
	* =>
		return 0;
	}
	# by its group and its select, but not from inside another option,
	# a group in a group, an hr or a datalist (HTML 4.10.10)
	groups := d.nodes[n].tag == Dom->Toptgroup;
	for(p := d.nodes[n].parent; p != 0; p = d.nodes[p].parent)
		case d.nodes[p].tag {
		Dom->Toptgroup =>
			if(groups++)
				return 0;
			if(d.hasattr(p, "disabled"))
				return 1;
		Dom->Toption or Dom->Thr or Dom->Tdatalist =>
			return 0;
		Dom->Tselect =>
			return d.hasattr(p, "disabled") || groupdisabled(d, p);
		}
	return 0;
}

# an element's directionality (HTML §3.2.6.4): 1 if it is rtl
isrtl(d: ref Doc, n: int): int
{
	for(e := n; e != 0; e = dirparent(d, e))
		case dirstate(d, e) {
		DIRltr =>	return 0;
		DIRrtl =>	return 1;
		DIRauto =>	return autortl(d, e) > 0;
		* =>
			# a telephone number runs its own way (HTML 3.2.6.4)
			if(e == n && d.nodes[e].tag == Dom->Tinput && d.nodes[e].ns == Dom->HTML && lower(d.attr(e, "type")) == "tel")
				return 0;
		}
	return 0;
}

# a select shown as a list box, not one that drops down
listsel(d: ref Doc, n: int): int
{
	# (one row to choose several in drops down: Layout->listrows)
	size := int d.attr(n, "size");
	return size > 1 || size != 1 && d.hasattr(n, "multiple");
}

# whether select n, or what is in one, has the look appearance:
# base-select gives (HTML �15.5.17): the select by its own appearance,
# what its list holds by its ::picker(select)'s, or the list box's own.
# Only the UA sheet's rules ask (:-charon-base)
inbase(d: ref Doc, n: int): int
{
	k := 1;
	for(m := n; m != 0; m = d.nodes[m].parent)
		if(d.nodes[m].tag == Dom->Tselect && d.nodes[m].ns == Dom->HTML) {
			if(m != n && !listsel(d, m) && !(d.nodes[n].tag == Dom->Tbutton && d.nodes[n].parent == m))
				k = 2;
			return (int d.attr(m, Dom->SELBASE) & k) != 0;
		}
	return 0;
}

# whether option n is chosen for want of one that is: the first that is
# not disabled of a select that drops down (HTML �4.10.7)
shownoption(d: ref Doc, n: int): int
{
	for(s := d.nodes[n].parent; s != 0 && d.nodes[s].tag != Dom->Tselect; s = d.nodes[s].parent)
		;
	if(s == 0 || listsel(d, s) || d.hasattr(s, "multiple"))
		return 0;
	r := 0;
	for(o := d.nodes[s].first; o != 0; o = nextinside(d, o, s))
		if(d.nodes[o].tag == Dom->Toption) {
			if(d.hasattr(o, "selected"))
				return 0;
			if(r == 0 && !d.hasattr(o, "disabled") && !optgroupoff(d, o)) {
				r = o;
				if(r != n)
					return 0;
			}
		}
	return r == n;
}

nextinside(d: ref Doc, n, top: int): int
{
	if(d.nodes[n].first != 0)
		return d.nodes[n].first;
	return nextskip(d, n, top);
}

# is n the button a select shows, which does nothing itself?
pickbutton(d: ref Doc, n: int): int
{
	p := d.nodes[n].parent;
	return p != 0 && d.nodes[n].tag == Dom->Tbutton && d.nodes[p].tag == Dom->Tselect && d.nodes[p].ns == Dom->HTML && !inpicklist(d, n);
}

# is n a child of a select's in its list, not the button it shows?
inpicklist(d: ref Doc, n: int): int
{
	s := d.nodes[n].parent;
	if(s == 0 || d.nodes[s].tag != Dom->Tselect || d.nodes[s].ns != Dom->HTML)
		return 0;
	if(d.nodes[n].tag != Dom->Tbutton)
		return 1;
	for(c := d.nodes[n].prev; c != 0; c = d.nodes[c].prev)
		if(d.nodes[c].kind == Dom->Element)
			return 1;
	return 0;
}

# note what is found of select n, where its rules and its options' look:
# not a change of the page's
setbase(d: ref Doc, n, v: int)
{
	nd := d.nodes[n];
	if(int d.attr(n, Dom->SELBASE) == v)
		return;
	r: list of (string, string);
	for(l := nd.attrs; l != nil; l = tl l)
		if((hd l).t0 != Dom->SELBASE)
			r = hd l :: r;
	if(v != 0)
		r = (Dom->SELBASE, string v) :: r;
	for(nd.attrs = nil; r != nil; r = tl r)
		nd.attrs = hd r :: nd.attrs;
}

DIRnone, DIRltr, DIRrtl, DIRauto: con iota;

# what an element says of its own direction: its dir if that is a
# valid one, and a <bdi> with none is auto (bdi-element-invalid-dir)
dirstate(d: ref Doc, n: int): int
{
	if(d.hasattr(n, "dir"))
		case lower(d.attr(n, "dir")) {
		"ltr" =>	return DIRltr;
		"rtl" =>	return DIRrtl;
		"auto" =>	return DIRauto;
		}
	if(d.nodes[n].tag == Dom->Tbdi)
		return DIRauto;
	return DIRnone;
}

strongdir(t: string): int
{
	for(i := 0; i < len t; i++) {
		r := t[i];
		if(r >= 16r660 && r <= 16r66C && r != 16r66D || r >= 16r6F0 && r <= 16r6F9 || r >= 16r600 && r <= 16r605)
			continue;	# (Arabic's digits have no direction of their own)
		if(r == 16r200F || r == 16r61C)
			return 1;
		if(r == 16r200E)
			return -1;
		if(r >= 16r590 && r <= 16r8FF || r >= 16rFB1D && r <= 16rFDFF || r >= 16rFE70 && r <= 16rFEFF)
			return 1;
		if(r >= 'A' && r <= 'Z' || r >= 'a' && r <= 'z' || r >= 16rC0 && r < 16r2B9 && r != 16rD7 && r != 16rF7 || r >= 16r370 && r < 16r590)
			return -1;
	}
	return 0;
}

# the direction an element of dir=auto takes from its text: 1 rtl, -1
# ltr, 0 none.  A field's is its value's, a slot's that of what is
# assigned to it
autortl(d: ref Doc, n: int): int
{
	nd := d.nodes[n];
	if(nd.tag == Dom->Tinput)
		case lower(d.attr(n, "type")) {
		"checkbox" or "radio" or "range" or "color" or "file" or "image" or "number" or
		"date" or "month" or "week" or "time" or "datetime-local" =>
			return 0;
		* =>
			return strongdir(d.attr(n, "value"));
		}
	if(nd.name == "slot" && d.shadows != nil && (f := dom->flat(d)) != nil && n < len f.first && f.scope[n] != 1) {
		for(c := f.first[n]; c != 0; c = f.next[c]) {
			if(d.nodes[c].parent == n)
				return textrtl(d, n);	# (its own children: none is assigned)
			v := 0;
			if(d.nodes[c].kind == Dom->Text)
				v = strongdir(d.nodes[c].text);
			else if(d.nodes[c].kind == Dom->Element && !dirskips(d, c))
				v = textrtl(d, c);
			if(v != 0)
				return v;
		}
		return 0;
	}
	return textrtl(d, n);
}

# whose text does not count towards the direction of what holds it
dirskips(d: ref Doc, c: int): int
{
	case d.nodes[c].tag {
	Dom->Tscript or Dom->Tstyle or Dom->Ttextarea or Dom->Tbdi =>
		return 1;
	}
	return dirstate(d, c) != DIRnone;
}

textrtl(d: ref Doc, n: int): int
{
	for(c := d.nodes[n].first; c != 0; c = d.nodes[c].next) {
		nd := d.nodes[c];
		v := 0;
		if(nd.kind == Dom->Text)
			v = strongdir(nd.text);
		else if(nd.kind == Dom->Element && !dirskips(d, c)) {
			if(nd.name == "slot" && d.shadows != nil && (h := slothost(d, c)) != 0) {
				# a slot stands for its host's direction (dir-shadow-30)
				if(isrtl(d, h))
					return 1;
				return -1;
			}
			v = textrtl(d, c);
		}
		if(v != 0)
			return v;
	}
	return 0;
}

# the host of the shadow tree n is in; 0 if it is in none
slothost(d: ref Doc, n: int): int
{
	while(d.nodes[n].parent != 0)
		n = d.nodes[n].parent;
	for(l := d.shadows; l != nil; l = tl l)
		if((hd l).t1 == n)
			return (hd l).t0;
	return 0;
}

# :lang(<ranges>): the tag against each comma-separated language range,
# quoted or not, by extended filtering (Selectors 4 §14.1, RFC 4647
# §3.3.2): the primary subtags agree (or the range's is *), and the
# range's remaining subtags appear in order in the tag, skipping tag
# subtags that are not singletons.
# langmatch's answers, by tag and ranges: a page's :lang() rules are
# asked of every element, and the few tags and ranges a page has are
# parsed once
Lmatch: adt {
	tag, ranges:	string;
	r:	int;
};
lmcache: array of list of ref Lmatch;
nlmcache := 0;

# style attributes parsed, by text and document: a page's scripts set
# them, and every computation of its styles read each again (Apple's
# home page: 200 ms a time, from 9 for the same document as it came)
Sattr: adt {
	text, base:	string;
	decls:	array of ref Decl;
	quirks:	int;
};
sacache: array of list of ref Sattr;
nsacache := 0;

styleattr(text, base: string, quirks: int): array of ref Decl
{
	if(sacache == nil || nsacache > 8192) {
		sacache = array[1021] of list of ref Sattr;
		nsacache = 0;
	}
	h := len text;
	for(i := 0; i < len text; i++)
		h = h * 31 + text[i];
	h = (h & 16r7FFFFFFF) % len sacache;
	for(l := sacache[h]; l != nil; l = tl l)
		if((hd l).text == text && (hd l).base == base && (hd l).quirks == quirks)
			return (hd l).decls;
	decls := absurls(css->parsedecls(text), base);	# relative to the document
	if(quirks)
		css->quirkdecls(decls);
	sacache[h] = ref Sattr(text, base, decls, quirks) :: sacache[h];
	nsacache++;
	return decls;
}

langmatch(tag, ranges: string): int
{
	if(lmcache == nil || nlmcache > 4096) {
		lmcache = array[257] of list of ref Lmatch;
		nlmcache = 0;
	}
	h := len tag * 31 + len ranges;
	for(i := 0; i < len ranges; i++)
		h = h * 7 + ranges[i];
	for(i = 0; i < len tag; i++)
		h = h * 7 + tag[i];
	h = (h & 16r7FFFFFFF) % len lmcache;
	for(l := lmcache[h]; l != nil; l = tl l)
		if((hd l).tag == tag && (hd l).ranges == ranges)
			return (hd l).r;
	r := langmatch1(tag, ranges);
	lmcache[h] = ref Lmatch(tag, ranges, r) :: lmcache[h];
	nlmcache++;
	return r;
}

langmatch1(tag, ranges: string): int
{
	for(rl := splitlist(ranges); rl != nil; rl = tl rl) {
		r := lower(trim1(hd rl));
		if(len r >= 2 && (r[0] == '"' || r[0] == '\''))
			r = r[1:len r - 1];
		for(i := 0; i < len r; i++)
			if(r[i] == '\\')	# (as it is written: css.b's tostring)
				r = r[0:i] + r[i+1:];
		if(r == "")
			continue;
		if(r[0] != '*' && !(r[0] >= 'a' && r[0] <= 'z'))
			return 0;	# not a language range (BCP 47 starts with a letter): the selector is invalid
		if(tag == "")
			continue;	# lang="": no language, matched by nothing
		rs := subtags(r);
		ts := subtags(tag);
		if(rs == nil || ts == nil)
			continue;
		if(hd rs != "*" && hd rs != hd ts)
			continue;
		rs = tl rs;
		ts = tl ts;
		ok := 1;
		while(rs != nil) {
			if(hd rs == "*") {
				rs = tl rs;
				continue;
			}
			if(ts == nil) {
				ok = 0;
				break;
			}
			if(hd rs == hd ts) {
				rs = tl rs;
				ts = tl ts;
				continue;
			}
			if(len hd ts == 1) {
				ok = 0;	# a singleton: an extension starts here
				break;
			}
			ts = tl ts;
		}
		if(ok)
			return 1;
	}
	return 0;
}

subtags(s: string): list of string
{
	r: list of string;
	st := 0;
	for(i := 0; i <= len s; i++)
		if(i == len s || s[i] == '-') {
			r = s[st:i] :: r;
			st = i + 1;
		}
	o: list of string;
	for(; r != nil; r = tl r)
		o = hd r :: o;
	return o;
}

splitlist(s: string): list of string
{
	r: list of string;
	st := 0;
	for(i := 0; i <= len s; i++)
		if(i == len s || s[i] == ',') {
			r = s[st:i] :: r;
			st = i + 1;
		}
	o: list of string;
	for(; r != nil; r = tl r)
		o = hd r :: o;
	return o;
}

trim1(s: string): string
{
	a := 0;
	b := len s;
	while(a < b && (s[a] == ' ' || s[a] == '\t' || s[a] == '\n'))
		a++;
	while(b > a && (s[b-1] == ' ' || s[b-1] == '\t' || s[b-1] == '\n'))
		b--;
	return s[a:b];
}

anymatch(m: ref M, l: array of ref Sel, n: int): int
{
	for(i := 0; i < len l; i++)
		if(matchsel(m, l[i], n))
			return 1;
	return 0;
}

nth(a, b, idx: int): int
{
	if(a == 0)
		return idx == b;
	k := idx - b;
	return k % a == 0 && k / a >= 0;
}

# is n an inclusive ancestor of t?
contains(d: ref Doc, n, t: int): int
{
	for(; t != 0; t = d.nodes[t].parent)
		if(t == n)
			return 1;
	return 0;
}

# n is t or an ancestor of it, across shadow roots to their hosts
# (Selectors 4 :focus-within, in the flat tree's terms: focus-within-shadow-*)
composedcontains(d: ref Doc, n, t: int): int
{
	while(t != 0) {
		if(t == n)
			return 1;
		p := d.nodes[t].parent;
		if(p == 0)
			for(l := d.shadows; l != nil; l = tl l)
				if((hd l).t1 == t) {
					p = (hd l).t0;
					break;
				}
		t = p;
	}
	return 0;
}

# whether n is hovered, active or has the focus in it with t: up from t
# as far as what is in the top layer (an open popover, a modal dialog, a
# select's list), which is over what it is in (user-action-pseudo-top-layer)
statecontains(d: ref Doc, n, t: int): int
{
	for(; t != 0; t = composedparent(d, t)) {
		if(t == n)
			return 1;
		if(ontop(d, t))
			return 0;
	}
	return 0;
}

ontop(d: ref Doc, t: int): int
{
	if(d.nodes[t].kind != Dom->Element || d.nodes[t].ns != Dom->HTML)
		return 0;
	if(toplayer(d, t) != 0)
		return 1;
	p := d.nodes[t].parent;
	return p != 0 && d.nodes[p].tag == Dom->Tselect && inpicklist(d, t) && int d.attr(p, Dom->SELBASE) & 2 && !listsel(d, p);
}

# matching the visited state's rules: :visited matches a visited link
# and :link does not.  The only link known to be visited is one to the
# page itself (href="", as the web-platform-tests have theirs): a page
# learns nothing from it of where its reader has been
visitmode := 0;
visnode := 0;	# the element whose visited state it is

# whether the link n's state may be seen: only that of the nearest link
# to visnode, itself or an ancestor, is; one further out is taken as
# not visited (Selectors 4 �8.2; scope-visited)
seenlink(d: ref Doc, n: int): int
{
	for(p := visnode; p != 0 && p < d.n; p = d.nodes[p].parent) {
		if(p == n)
			return 1;
		if(d.nodes[p].kind == Dom->Element && islink(d.nodes[p]))
			return 0;
	}
	return 1;
}

selflink(d: ref Doc, n: int): int
{
	h := d.attr(n, "href");	# (nil is "": its callers know it has one)
	if(!d.hasattr(n, "href"))
		h = d.attr(n, "xlink:href");
	i := 0;
	while(i < len h && (h[i] == ' ' || h[i] == '\t' || h[i] == '\n' || h[i] == '\r' || h[i] == 16r0C))
		i++;
	j := len h;
	while(j > i && (h[j-1] == ' ' || h[j-1] == '\t' || h[j-1] == '\n' || h[j-1] == '\r' || h[j-1] == 16r0C))
		j--;
	h = h[i:j];
	return h == "" || h == d.url;
}

islink(nd: ref Node): int
{
	svg := nd.ns == Dom->SVG && nd.name == "a";
	if(!svg && (nd.ns != Dom->HTML || (nd.tag != Dom->Ta && nd.tag != Dom->Tarea)))
		return 0;
	for(l := nd.attrs; l != nil; l = tl l)
		if((hd l).t0 == "href" || svg && (hd l).t0 == "xlink:href")
			return 1;
	return 0;
}

# a page's own element that is a form's (formAssociated)
iscontrol(d: ref Doc, n: int): int
{
	return d.attr(n, "\u0000defined") == "face";
}

formcontrol(nd: ref Node): int
{
	case nd.tag {
	Dom->Tinput or Dom->Tbutton or Dom->Tselect or Dom->Ttextarea or
	Dom->Toption or Dom->Toptgroup or Dom->Tfieldset =>
		return nd.ns == Dom->HTML;
	}
	return 0;
}

# the element is one the required attribute applies to (HTML §4.10.5)
canrequire(d: ref Doc, n: int): int
{
	nd := d.nodes[n];
	if(nd.ns != Dom->HTML)
		return 0;
	case nd.tag {
	Dom->Tselect or Dom->Ttextarea =>
		return 1;
	Dom->Tinput =>
		return inputhas(d, n, "required");
	}
	return 0;
}

# an input of its type has the attribute (HTML §4.10.5's table): those
# of required, readonly and placeholder (selector-required-type-change-001)
inputhas(d: ref Doc, n: int, attr: string): int
{
	# (one string each: style.b's data is near Limbo's 64K)
	t := " " + lower(d.attr(n, "type")) + " ";
	if(t == "  " || index(" text search url tel email password number ", t, 0) >= 0)
		return 1;
	if(index(" date month week time datetime-local ", t, 0) >= 0)
		return attr != "placeholder";
	if(index(" checkbox radio file ", t, 0) >= 0)
		return attr == "required";
	if(index(" hidden range color submit image reset button ", t, 0) >= 0)
		return 0;
	return 1;	# (an unknown type is text)
}

editable(d: ref Doc, n: int): int
{
	nd := d.nodes[n];
	if(nd.tag == Dom->Ttextarea || nd.tag == Dom->Tinput && inputhas(d, n, "readonly"))
		return !d.hasattr(n, "readonly") && !d.hasattr(n, "disabled") && !groupdisabled(d, n);
	if(nd.tag == Dom->Tinput)
		return 0;
	# an editing host or what is in one (HTML 4.16.3)
	for(t := n; t > 0; t = d.nodes[t].parent)
		if(d.hasattr(t, "contenteditable"))
			case lower(d.attr(t, "contenteditable")) {
			"" or "true" or "plaintext-only" =>
				return 1;
			"false" =>
				return 0;
			}
	return 0;
}

# :has(): some element relative to n matches one of the selectors.
# The subject is in a sibling's or child's subtree only if a descendant
# or child combinator follows the first part: otherwise it is one of
# the later siblings (+ ~) or children (>), and with one part it is the
# first, whose relation to n is known.  After + with no sibling
# combinator later, it is the next sibling or in its subtree; :has(~ x)
# is kept for each node, as it is x at the next sibling or the same
# answer there.  Each later sibling's whole subtree was searched, the
# relation walked back for each, for each element the cascade asked
# about: a fuzzed document of a few thousand siblings never finished
# styling (page-fuzz 825012)
has(m: ref M, l: array of ref Sel, n: int): int
{
	d := m.d;
	for(i := 0; i < len l; i++) {
		s := l[i];
		c := s.combs[0];
		last := len s.parts - 1;
		deep := 0;
		sibs := 0;
		for(j := 1; j <= last; j++)
			case s.combs[j] {
			' ' or '>' =>
				deep = 1;
			'+' or '~' =>
				sibs = 1;
			}
		anchor := n;
		if(last == 0)
			anchor = 0;	# a candidate is related to n already
		case c {
		'~' =>
			if(last == 0) {
				if(laterhas(m, s, n))
					return 1;
				continue;
			}
			for(sib := nextel(d, n); sib != 0; sib = nextel(d, sib))
				if(deep) {
					if(hassub(m, s, sib, sib, n))
						return 1;
				} else if(matchfrom(m, s, last, sib, anchor))
					return 1;
		'+' =>
			for(sib := nextel(d, n); sib != 0; sib = nextel(d, sib)) {
				if(deep) {
					if(hassub(m, s, sib, sib, n))
						return 1;
				} else if(matchfrom(m, s, last, sib, anchor))
					return 1;
				if(!sibs)
					break;
			}
		'>' =>
			if(deep) {
				if(hassub(m, s, n, 0, n))
					return 1;
			} else
				for(k := d.nodes[n].first; k != 0; k = d.nodes[k].next)
					if(d.nodes[k].kind == Dom->Element && matchfrom(m, s, last, k, anchor))
						return 1;
		* =>
			if(hassub(m, s, n, 0, n))
				return 1;
		}
	}
	return 0;
}

# Does a later element sibling of n match s, a selector of one compound?
laterhas(m: ref M, s: ref Sel, n: int): int
{
	d := m.d;
	memo: array of byte;
	for(l := m.later; l != nil; l = tl l) {
		(ls, h, sc, a) := hd l;
		if(ls == s && h == m.host && sc == m.scope) {
			memo = a;
			break;
		}
	}
	if(memo == nil || len memo < d.n) {
		memo = array[d.n] of {* => byte 0};
		m.later = (s, m.host, m.scope, memo) :: m.later;
	}
	if(memo[n] != byte 0)
		return memo[n] == byte 2;
	# the siblings after n whose answers are not known, nearest first
	chain: list of int;
	for(x := n; x != 0 && memo[x] == byte 0; x = nextel(d, x))
		chain = x :: chain;
	# from the furthest: x's answer is s at its next sibling, or that one's
	for(; chain != nil; chain = tl chain) {
		x = hd chain;
		r := byte 1;
		if((nx := nextel(d, x)) != 0 && (matchfrom(m, s, 0, nx, 0) || memo[nx] == byte 2))
			r = byte 2;
		memo[x] = r;
	}
	return memo[n] == byte 2;
}

hassub(m: ref M, s: ref Sel, top, incl, anchor: int): int
{
	d := m.d;
	if(incl != 0 && matchfrom(m, s, len s.parts - 1, incl, anchor))
		return 1;
	for(c := d.nodes[top].first; c != 0; c = next(d, c, top))
		if(d.nodes[c].kind == Dom->Element && matchfrom(m, s, len s.parts - 1, c, anchor))
			return 1;
	return 0;
}

next(d: ref Doc, n, top: int): int
{
	if(d.nodes[n].first != 0)
		return d.nodes[n].first;
	while(n != top && n != 0) {
		if(d.nodes[n].next != 0)
			return d.nodes[n].next;
		n = d.nodes[n].parent;
	}
	return 0;
}

# ---- media queries (Media Queries 4) ----

norandom := 0;	# in a media or container query, which takes no random()

mediamatch(q: array of ref Tok, env: ref Env): int
{
	nr := norandom;
	norandom = 1;
	r := mediamatch1(q, env);
	norandom = nr;
	return r;
}

mediacond(q: array of ref Tok, env: ref Env): int
{
	if(stray(q))
		return 0;
	nr := norandom;
	norandom = 1;
	r := condition(trim(q), env, 1);
	norandom = nr;
	return r == 1;
}

# a closing bracket that closes nothing
stray(v: array of ref Tok): int
{
	for(i := 0; i < len v; i++)
		if(v[i].kind == Css->Krbracket || v[i].kind == Css->Krbrace || v[i].kind == Css->Krparen || v[i].kids != nil && stray(v[i].kids))
			return 1;
	return 0;
}

sourcesize(t: ref Tok, env: ref Env): (int, real)
{
	nr := norandom;
	norandom = 1;
	(ok, l) := length(array[] of {t}, ref Ctx(16.0*env.dpr, 16.0*env.dpr, 19.2*env.dpr, env, 0, nil, 400, 0, 1.0, 0, nil));
	norandom = nr;
	if(!ok || l.kind != Lpx || l.pct != 0.0 || l.px < 0.0)
		return (0, 0.0);
	if(!(l.px > 0.0))	# (0, and what is no number)
		return (1, 0.0);
	if(l.px > 1e6)
		return (1, 1e6);
	return (1, l.px);
}

mediamatch1(q: array of ref Tok, env: ref Env): int
{
	if(len q == 0)
		return 1;
	if(env == nil)
		return 1;
	for(l := splitcommas(q); l != nil; l = tl l)
		if(onequery(trim(hd l), env))
			return 1;
	return 0;
}

# what a condition comes to: 0 false, 1 true, or not known (a feature
# there is none of: neither it nor its negation holds, Media Queries 4
# §3.1), or not a condition at all
Cunk, Cbad: con iota+2;

onequery(v: array of ref Tok, env: ref Env): int
{
	i := 0;
	v = nows(v);
	if(len v == 0)
		return 0;
	neg := 0;
	if(v[0].kind == Kident) {
		w := lower(v[0].s);
		if((w == "not" || w == "only") && len v > 1 && v[1].kind == Kident) {
			neg = w == "not";
			i++;
		} else if(w == "not")
			return condition(v, env, 1) == 1;
	}
	if(v[i].kind != Kident)
		return condition(v[i:], env, 1) == 1;
	ok := 0;
	case lower(v[i].s) {
	"all" =>
		ok = 1;
	"screen" =>
		ok = !env.print;
	"print" =>
		ok = env.print != 0;
	"and" or "or" or "not" or "only" or "layer" =>
		return 0;	# (no media type: not a query)
	}
	i++;
	if(i < len v) {
		if(v[i].kind != Kident || lower(v[i].s) != "and" || ++i == len v)
			return 0;
		for(k := i; k < len v; k++)
			if(v[k].kind == Kident && lower(v[k].s) == "or")
				return 0;	# (an or with a media type)
		case condition(v[i:], env, 1) {
		0 =>	ok = 0;
		1 =>	;
		* =>	return 0;
		}
	}
	if(neg)
		return !ok;
	return ok;
}

# <media-condition>, <supports-condition>: features joined by and or by
# or, not both, or one with not before it
# media: 1 for media features, 0 for @supports conditions, Mstyle for
# what is in style(), Mif for if()'s, of all three
# Mscroll and Manchored for what is in scroll-state() and anchored()
Mstyle, Mif, Mscroll, Manchored: con iota+2;

condition(v: array of ref Tok, env: ref Env, media: int): int
{
	v = nows(v);
	if(len v == 0)
		return Cbad;
	if(v[0].kind == Kident && lower(v[0].s) == "not") {
		if(len v != 2)
			return Cbad;
		r := term(v[1], env, media);
		if(r > 1)
			return r;
		return !r;
	}
	res := term(v[0], env, media);
	op := "";
	for(i := 1; res != Cbad && i < len v; i += 2) {
		if(v[i].kind != Kident || i + 1 == len v)
			return Cbad;
		w := lower(v[i].s);
		if(w != "and" && w != "or" || op != "" && w != op)
			return Cbad;
		op = w;
		r := term(v[i+1], env, media);
		if(r == Cbad)
			return Cbad;
		# (false and what is not known is false, true or it true)
		if(op == "or") {
			if(res == 1 || r == 1)
				res = 1;
			else if(res == Cunk || r == Cunk)
				res = Cunk;
		} else if(res == 0 || r == 0)
			res = 0;
		else if(res == Cunk || r == Cunk)
			res = Cunk;
	}
	return res;
}

term(t: ref Tok, env: ref Env, media: int): int
{
	if(t.kind == Kblock && t.s == "(")
		return inparens(t.kids, env, media);
	if(t.kind != Kfunction)
		return Cbad;
	if(t.s == "style" && (media == Mif || media == 1 && cqnode != 0 && looking != nil || media == Mstyle && looking.raw == nil && looking.busy == nil)) {
		if(instyle && media == Mstyle)
			return Cbad;	# (one in another)
		was := instyle;
		instyle = 1;
		r := inparens(t.kids, env, Mstyle);
		instyle = was;
		return r;
	}
	if(media == Mif)
		case t.s {
		"media" =>
			r := inparens(t.kids, env, 1);
			if(r > 1)
				r = mediamatch(t.kids, env);
			return r;
		"supports" =>
			return inparens(t.kids, env, 0);
		}
	if(media >= Mstyle)
		return Cbad;
	if(media && cqnode != 0) {
		m := 0;
		if(t.s == "scroll-state")
			m = Mscroll;
		else if(t.s == "anchored")
			m = Manchored;
		if(m) {
			r := inparens(t.kids, env, m);
			if(r > 1)
				return Cunk;
			return r;
		}
	}
	if(media)
		return Cunk;
	x := nows(t.kids);
	one := "";
	if(len x == 1 && x[0].kind == Kident)
		one = lower(x[0].s);
	case t.s {
	"selector" =>
		return selsupported(t.kids);
	"at-rule" =>
		if(len x == 1 && x[0].kind == Css->Katkeyword)
			case lower(x[0].s) {
			"media" or "supports" or "import" or "layer" or "scope" or "container" or "font-face" or
			"keyframes" or "-webkit-keyframes" or "namespace" or "property" or "counter-style" or
			"position-try" or "page" or "font-palette-values" or "font-feature-values" or "starting-style" or
			"swash" or "annotation" or "ornaments" or "stylistic" or "styleset" or "character-variant" or "view-transition" =>
				return 1;
			}
	"named-feature" =>
		return one == "anchor-position-follows-transforms" || one == "single-axis-scroll-container";
	"font-format" =>
		case one {
		"opentype" or "truetype" or "woff" or "woff2" =>
			return 1;
		}
	"font-tech" =>
		return fonttech(one);
	}
	return 0;	# (what is not known here is not supported)
}

fonttech(s: string): int
{
	case s {
	"features-opentype" or "color-colrv0" or "variations" or "palettes" =>
		return 1;
	}
	return 0;
}

inparens(v0: array of ref Tok, env: ref Env, media: int): int
{
	v := nows(v0);
	r := 0;
	if(media)
		r = Cunk;
	if(len v == 0)
		return r;
	# a nested condition?
	if(media >= Mstyle) {
		if(media == Mif || v[0].kind == Kblock || v[0].kind == Kfunction && v[0].s == "style" ||
		   v[0].kind == Kident && lower(v[0].s) == "not")
			return condition(v, env, media);
		if(media >= Mscroll)
			return statefeature(v, media);
		return stylefeature(v0);
	}
	if(v[0].kind == Kblock || v[0].kind == Kident && lower(v[0].s) == "not" && (len v < 2 || v[1].kind != Kcolon) ||
	   (!media || cqnode != 0 && (v[0].s == "scroll-state" || v[0].s == "anchored" || v[0].s == "style")) && v[0].kind == Kfunction) {
		c := condition(v, env, media);
		if(c != Cbad)
			return c;
		if(v[0].kind != Kfunction)
			return r;
	}
	if(!media)
		return supportsdecl(v);
	if(media == 1 && cqnode != 0 && v[0].kind == Kident)
		case lower(v[0].s) {
		"stuck" or "snapped" or "scrollable" or "scrolled" =>
			r = statefeature(v, Mscroll);
			if(r == Cbad)
				return Cunk;
			return r;
		}
	for(i := 0; i + 2 < len v0; i++)	# ("< =" is no operator)
		if(v0[i].kind == Kdelim && (v0[i].s == "<" || v0[i].s == ">") && v0[i+1].kind == Kws && v0[i+2].kind == Kdelim)
			return Cunk;
	return feature(v, env);
}

# one complex selector, each part of which is understood: in a list
# that forgives what is not (:is()) too
selsupported(v: array of ref Tok): int
{
	l := css->parsesels(css->tostring(v));
	return l != nil && len l == 1 && strictsel(v, 0, 0);
}

# :has()'s argument without the combinator it may begin with
uncombined(v: array of ref Tok): array of ref Tok
{
	for(i := 0; i < len v && v[i].kind == Kws; i++)
		;
	if(i < len v && v[i].kind == Kdelim && (v[i].s == ">" || v[i].s == "+" || v[i].s == "~"))
		i++;
	return v[i:];
}

strictsel(v: array of ref Tok, depth, inhas: int): int
{
	for(i := 0; i < len v; i++) {
		t := v[i];
		if(t.kind == Kfunction && i > 0 && v[i-1].kind == Kcolon)
			case t.s {
			"is" or "where" or "not" or "has" or "-webkit-any" =>
				if(t.s == "has" && inhas)
					return 0;
				for(l := splitcommas(t.kids); l != nil; l = tl l) {
					x := hd l;
					if(t.s == "has")
						x = uncombined(x);
					if(css->parsesels(css->tostring(x)) == nil || !strictsel(x, 1, inhas || t.s == "has"))
						return 0;
				}
			}
		if(depth && t.kind == Kident && i > 0 && v[i-1].kind == Kcolon && (i > 1 && v[i-2].kind == Kcolon ||
		   (one := lower(t.s)) == "before" || one == "after" || one == "first-line" || one == "first-letter"))
			return 0;	# (no pseudo-element in :is() and the like)
		if(t.kind == Kident && i > 1 && v[i-1].kind == Kcolon && v[i-2].kind == Kcolon && prefix(lower(t.s), "-webkit-"))
			case lower(t.s) {
			"-webkit-scrollbar" or "-webkit-scrollbar-button" or "-webkit-scrollbar-thumb" or
			"-webkit-scrollbar-track" or "-webkit-scrollbar-track-piece" or "-webkit-scrollbar-corner" or
			"-webkit-resizer" or "-webkit-slider-thumb" or "-webkit-slider-runnable-track" or
			"-webkit-slider-container" or "-webkit-input-placeholder" or "-webkit-file-upload-button" or
			"-webkit-search-cancel-button" or "-webkit-search-decoration" or "-webkit-details-marker" or
			"-webkit-inner-spin-button" or "-webkit-outer-spin-button" or "-webkit-meter-bar" or
			"-webkit-meter-optimum-value" or "-webkit-meter-suboptimum-value" or
			"-webkit-meter-even-less-good-value" or "-webkit-meter-inner-element" or
			"-webkit-progress-bar" or "-webkit-progress-value" or "-webkit-progress-inner-element" or
			"-webkit-calendar-picker-indicator" or "-webkit-datetime-edit" or "-webkit-date-and-time-value" or
			"-webkit-color-swatch" or "-webkit-color-swatch-wrapper" or "-webkit-media-controls" =>
				;
			* =>
				return 0;
			}
	}
	return 1;
}

cqfeat := 0;	# in a size container's query: 1, its inline axis across; 2, down

# a container's size feature by its name in a media query, nil for none
# (Conditional 5 §4.1)
cqname(nm: string): string
{
	case nm {
	"width" or "height" or "aspect-ratio" or "orientation" =>
		return nm;
	"inline-size" =>
		if(cqfeat == 2)
			return "height";
		return "width";
	"block-size" =>
		if(cqfeat == 2)
			return "width";
		return "height";
	}
	return nil;
}

feature(v: array of ref Tok, env: ref Env): int
{
	# name, name: value, or a range: name op value, value op name, value op name op value
	if(len v == 1 && v[0].kind == Kident)
		return boolfeature(lower(v[0].s), env);
	if(len v >= 3 && v[0].kind == Kident && v[1].kind == Kcolon) {
		nm := lower(v[0].s);
		val := v[2:];
		if(prefix(nm, "min-"))
			return cmpfeature(nm[4:], ">=", val, env);
		if(prefix(nm, "max-"))
			return cmpfeature(nm[4:], "<=", val, env);
		return cmpfeature(nm, ":", val, env);
	}
	# range syntax
	ops: list of (int, string);
	for(i := 0; i < len v; i++)
		if(v[i].kind == Kdelim && (v[i].s == "<" || v[i].s == ">" || v[i].s == "=")) {
			o := v[i].s;
			if(i+1 < len v && v[i+1].kind == Kdelim && v[i+1].s == "=") {
				o += "=";
				i++;
			}
			ops = (i, o) :: ops;
		}
	if(len ops == 1) {
		(at, o) := hd ops;
		st := at - len o + 1;
		if(v[0].kind == Kident && st == 1)
			return cmpfeature(lower(v[0].s), o, v[at+1:], env);
		if(v[len v-1].kind == Kident)
			return cmpfeature(lower(v[len v-1].s), flip(o), v[0:st], env);
		return Cunk;
	}
	if(len ops == 2) {
		(at2, o2) := hd ops;
		(at1, o1) := hd tl ops;
		st1 := at1 - len o1 + 1;
		st2 := at2 - len o2 + 1;
		if(st2 - (at1+1) != 1 || v[at1+1].kind != Kident || o1[0] != o2[0] || o1[0] == '=')
			return Cunk;
		nm := lower(v[at1+1].s);
		(a, b) := (cmpfeature(nm, flip(o1), v[0:st1], env), cmpfeature(nm, o2, v[at2+1:], env));
		if(a == Cunk || b == Cunk)
			return Cunk;
		return a && b;
	}
	return Cunk;
}

flip(o: string): string
{
	case o {
	"<" => return ">";
	">" => return "<";
	"<=" => return ">=";
	">=" => return "<=";
	}
	return o;
}

# a feature whose values are words: those there are, and which of them
# is so here (Media Queries 5); nil if it is none
discrete(nm: string, env: ref Env): (list of string, list of string)
{
	case nm {
	"orientation" =>
		if(mediah(env) >= mediaw(env))
			return ("portrait" :: "landscape" :: nil, "portrait" :: nil);
		return ("portrait" :: "landscape" :: nil, "landscape" :: nil);
	"prefers-color-scheme" =>
		if(env.dark)
			return ("light" :: "dark" :: nil, "dark" :: nil);
		return ("light" :: "dark" :: nil, "light" :: nil);
	"prefers-reduced-motion" or "prefers-reduced-transparency" or "prefers-reduced-data" =>
		return ("no-preference" :: "reduce" :: nil, "no-preference" :: nil);
	"prefers-contrast" =>
		return ("no-preference" :: "more" :: "less" :: "custom" :: nil, "no-preference" :: nil);
	"forced-colors" =>
		return ("none" :: "active" :: nil, "none" :: nil);
	"inverted-colors" =>
		return ("none" :: "inverted" :: nil, "none" :: nil);
	"hover" or "any-hover" =>
		return ("none" :: "hover" :: nil, "hover" :: nil);
	"pointer" or "any-pointer" =>
		return ("none" :: "coarse" :: "fine" :: nil, "fine" :: nil);
	"color-gamut" =>
		return ("srgb" :: "p3" :: "rec2020" :: nil, "srgb" :: nil);
	"dynamic-range" or "video-dynamic-range" =>
		return ("standard" :: "high" :: nil, "standard" :: nil);
	"display-mode" =>
		return ("fullscreen" :: "standalone" :: "minimal-ui" :: "browser" :: "picture-in-picture" ::
			"window-controls-overlay" :: "unframed" :: nil, "browser" :: nil);
	"scripting" =>
		if(env.scripting)
			return ("none" :: "initial-only" :: "enabled" :: nil, "enabled" :: nil);
		return ("none" :: "initial-only" :: "enabled" :: nil, "none" :: nil);
	"update" =>
		return ("none" :: "slow" :: "fast" :: nil, "fast" :: nil);
	"overflow-block" =>
		return ("none" :: "scroll" :: "paged" :: nil, "scroll" :: nil);
	"overflow-inline" =>
		return ("none" :: "scroll" :: nil, "scroll" :: nil);
	"scan" =>
		return ("progressive" :: "interlace" :: nil, nil);	# (neither: no television)
	}
	return (nil, nil);
}

boolfeature(nm: string, env: ref Env): int
{
	if(cqfeat && (nm = cqname(nm)) == nil)
		return Cunk;
	if(cqfeat && (nm == "width" && env.width == 0 || nm == "height" && env.height == 0))
		return 0;
	case nm {
	"width" =>
		return mediaw(env) != 0;
	"height" =>
		return mediah(env) != 0;
	"device-width" =>
		return devicew(env) != 0;
	"device-height" =>
		return deviceh(env) != 0;
	"aspect-ratio" =>
		return mediaw(env) != 0;
	"color" or "hover" or "pointer" or "any-hover" or "any-pointer" or "grid" =>
		return nm != "grid";
	"monochrome" or "inverted-colors" or "forced-colors" or "prefers-reduced-motion" or
	"prefers-reduced-transparency" or "prefers-reduced-data" or "prefers-contrast" or "color-index" =>
		return 0;
	"device-aspect-ratio" or "orientation" or "resolution" or
	"prefers-color-scheme" or "color-gamut" or "dynamic-range" or "video-dynamic-range" or "display-mode" or "update" or "scan" or "overflow-block" or "overflow-inline" =>
		return nm != "scan";
	"scripting" =>
		return env.scripting;
	}
	return Cunk;
}

cmpfeature(nm, op: string, val: array of ref Tok, env: ref Env): int
{
	if(cqfeat && (nm = cqname(nm)) == nil || op == "==")
		return Cunk;
	val = nows(val);
	if(len val == 0)
		return Cunk;
	ranged := op != ":";	# as a comparison, not as "name: value"
	if(!ranged)
		op = "=";
	mctx := cqctx;
	if(!cqfeat)
		mctx = ref Ctx(16.0*env.dpr, 16.0*env.dpr, 19.2*env.dpr, env, 0, nil, 400, 0, 1.0, 0, nil);
	if(op != "=")
		case nm {
		"width" or "height" or "device-width" or "device-height" or "aspect-ratio" or "device-aspect-ratio" or
		"resolution" or "-webkit-device-pixel-ratio" or "color" or "color-index" or "monochrome" =>
			;
		* =>
			return Cunk;	# not a range
		}
	(words, now) := discrete(nm, env);
	if(words != nil) {
		if(ranged || len val != 1 || val[0].kind != Kident || !inlist(lower(val[0].s), words))
			return Cunk;
		w := lower(val[0].s);
		return inlist(w, now);
	}
	v0 := val[0];
	case nm {
	"width" or "height" or "device-width" or "device-height" =>
		have := real mediaw(env);
		case nm {
		"height" =>
			have = real mediah(env);
		"device-width" =>
			have = real devicew(env);
		"device-height" =>
			have = real deviceh(env);
		}
		(ok, l) := length(val, mctx);
		if(!ok || l.kind != Lpx || l.pct != 0.0)
			return Cunk;
		return cmp(have, op, l.px);
	"aspect-ratio" or "device-aspect-ratio" =>
		(ok, r) := number(val[0:1], mctx);
		d := 1.0;
		if(ok && len val == 3 && val[1].kind == Kdelim && val[1].s == "/")
			(ok, d) = number(val[2:3], mctx);
		else if(len val != 1)
			ok = 0;
		if(!ok || r < 0.0 || d < 0.0)
			return Cunk;
		if(d == 0.0) {	# infinite; 0/0 no ratio that any is less or more than, as Chromium has it
			if(r == 0.0)
				return op == "<=" || op == "<";
			return op == "<" || op == "<=";
		}
		r /= d;
		if(nm != "aspect-ratio")
			return cmp(real devicew(env) / real deviceh(env), op, r);
		return cmp(real mediaw(env) / real mediah(env), op, r);
	"resolution" or "min-resolution" or "max-resolution" =>
		(ok, dppx) := dppxof(val[0]);
		if(!ok || len val != 1 || v0.kind == Kdimension && v0.n < 0.0)
			return Cunk;
		return cmp(env.dpr, op, dppx);
	"-webkit-device-pixel-ratio" or "-webkit-min-device-pixel-ratio" or "-webkit-max-device-pixel-ratio" =>
		if(v0.kind != Knumber)
			return Cunk;
		return cmp(env.dpr, op, v0.n);
	"color" or "color-index" or "monochrome" or "grid" =>
		(ok, n) := number(val, mctx);
		if(!ok || ranged && nm == "grid" || v0.kind == Knumber && (v0.flag & 1) == 0 || nm == "grid" && n != 0.0 && n != 1.0)
			return Cunk;
		have := 0.0;
		if(nm == "color")
			have = 8.0;
		return cmp(have, op, n);
	}
	return Cunk;
}

devicew(env: ref Env): int
{
	if(env.devw > 0 && !env.print)
		return env.devw;
	return mediaw(env);
}

deviceh(env: ref Env): int
{
	if(env.devh > 0 && !env.print)
		return env.devh;
	return mediah(env);
}

# a resolution in dots to the px, a calculation of them too
dppxof(t: ref Tok): (int, real)
{
	case t.kind {
	Kdimension =>
		case lower(t.s) {
		"dppx" or "x" =>	return (1, t.n);
		"dpi" =>	return (1, t.n / 96.0);
		"dpcm" =>	return (1, t.n * 2.54 / 96.0);
		}
	Kfunction or Kblock =>
		if(t.kind == Kfunction && t.s == "sign") {
			# of a length: em and rem are the initial 16px
			e := lastenv;
			if(e == nil)
				e = ref Env(1024, 768, 1.0, 0, 0, 0, 0, 0, 0, 0, nil, 0, 0);
			(ok, l) := length(array[] of {ref Tok(Kfunction, "calc", 0.0, 0, t.kids, nil)}, ref Ctx(16.0, 16.0, 19.2, e, 0, nil, 400, 0, 1.0, 0, nil));
			if(!ok || l.kind != Lpx || l.pct != 0.0)
				return (0, 0.0);	# (a percentage is of nothing here)
			if(l.px > 0.0)
				return (1, 1.0);
			if(l.px < 0.0)
				return (1, -1.0);
			return (1, l.px);	# (0 as signed)
		}
		if(t.kind == Kfunction && t.s != "calc")
			return (0, 0.0);
		v := nows(t.kids);
		if(len v == 0 || len v % 2 == 0)
			return (0, 0.0);
		(ok, r) := dppxof(v[0]);
		if(!ok && v[0].kind == Knumber)
			(ok, r) = (1, v[0].n);
		for(i := 1; ok && i < len v; i += 2) {
			b: real;
			(ok, b) = dppxof(v[i+1]);
			if(!ok && v[i+1].kind == Knumber)
				(ok, b) = (1, v[i+1].n);
			case v[i].s {
			"+" =>	r += b;
			"-" =>	r -= b;
			"*" =>	r *= b;
			"/" =>
				if(b == 0.0)
					return (0, 0.0);
				r /= b;
			* =>	ok = 0;
			}
		}
		return (ok, r);
	}
	return (0, 0.0);
}

cmp(have: real, op: string, want: real): int
{
	case op {
	"=" => return have == want;
	"<" => return have < want;
	">" => return have > want;
	"<=" => return have <= want;
	">=" => return have >= want;
	}
	return 0;
}

# ---- @supports ----

# an @import's supports(): a declaration or a condition (Cascade 5 §2.1)
importsup(v: array of ref Tok): int
{
	if(v == nil)
		return 1;
	v = trim(v);
	if(len v >= 2 && v[0].kind == Kident && trim(v[1:])[0].kind == Kcolon)
		return supportsdecl(nows1(v));
	return supports(v);
}

# with the blanks before a declaration's colon taken out
nows1(v: array of ref Tok): array of ref Tok
{
	for(i := 1; i < len v && v[i].kind == Kws; i++)
		;
	if(i == 1)
		return v;
	r := array[len v - (i - 1)] of ref Tok;
	r[0] = v[0];
	r[1:] = v[i:];
	return r;
}

supports(cond: array of ref Tok): int
{
	return condition(cond, nil, 0) == 1;
}

anyvar(v: array of ref Tok): int
{
	for(i := 0; i < len v; i++)
		if(v[i].kind == Kfunction && v[i].s == "var" || v[i].kids != nil && anyvar(v[i].kids))
			return 1;
	return 0;
}

# (property: value): supported if the property is known and the value
# parses for it.
holds(cond: string): int
{
	v := css->tokenize(cond);
	if(condition(v, nil, 0) == 1)
		return 1;
	return supportsdecl(trim(v));	# (CSS.supports takes one without its parentheses)
}

# properties taken that change nothing drawn here (nor are they in St)
idle(nm: string, v: array of ref Tok): int
{
	words: list of string;
	case nm {
	"scroll-behavior" =>	words = "auto" :: "smooth" :: nil;
	"scrollbar-gutter" =>	words = "auto" :: "stable" :: nil;
	"resize" =>	words = "none" :: "both" :: "horizontal" :: "vertical" :: "block" :: "inline" :: nil;
	"touch-action" =>	words = "auto" :: "none" :: "manipulation" :: "pan-x" :: "pan-y" :: "pinch-zoom" :: nil;
	* =>	return 0;
	}
	v = nows(v);
	if(len v != 1 || v[0].kind != Kident)
		return nm == "scrollbar-gutter" && len v == 2 && v[0].kind == Kident && v[1].kind == Kident &&
			lower(v[0].s) == "stable" && lower(v[1].s) == "both-edges";
	for(; words != nil; words = tl words)
		if(lower(v[0].s) == hd words)
			return 1;
	return 0;
}

supportsdecl(v: array of ref Tok): int
{
	if(len v < 2 || v[0].kind != Kident || v[1].kind != Kcolon)
		return 0;
	nm := lower(v[0].s);
	val := trim(v[2:]);
	if(nm == "unicode-range" || nm == "src")
		return 0;	# (a descriptor of @font-face, no property)
	# one !important may end it; no other '!' or ';' at its top level
	n := len val;
	if(n >= 2 && val[n-1].kind == Kident && lower(val[n-1].s) == "important") {
		j := n-2;
		while(j >= 0 && val[j].kind == Kws)
			j--;
		if(j >= 0 && val[j].kind == Kdelim && val[j].s == "!")
			val = trim(val[0:j]);
	}
	for(k := 0; k < len val; k++)
		if(val[k].kind == Ksemicolon || val[k].kind == Kdelim && val[k].s == "!")
			return 0;
	if(prefix(nm, "--"))
		return nm != "--" && css->validvars(val);	# an empty value too (variable-supports-41, -56, -58)
	if(len val == 0)
		return 0;
	if(anyvar(val))
		return css->validvars(val);	# a var() anywhere in it makes any value valid at parse time, unless it is malformed itself (Variables 1; variable-supports-09, -13)
	if(isrevrule(val))
		val = unsettok();
	if(!declmod->valid(nm, val))
		return 0;
	if(idle(nm, val))
		return 1;
	s := St.new();
	ctx := ref Ctx(16.0, 16.0, 19.2, ref Env(1024, 768, 1.0, 0, 0, 0, 0, 0, 0, 0, nil, 0, 0), 0, nil, 400, 0, 1.0, 0, nil);
	lh := longhands(nm, val);
	if(lh == nil)
		return 0;
	for(; lh != nil; lh = tl lh) {
		(ln, lv) := hd lh;
		if(!apply(s, ln, lv, St.new(), ctx))
			return 0;
	}
	return 1;
}

# ---- URLs (RFC 3986 §5.2) ----

resolveurl(base, rel: string): string
{
	rel = urltrim(rel);
	if(rel == nil || base == nil)
		return rel;
	# absolute already?  Its path's dot segments go all the same (a
	# server may refuse a/../b: nasa.gov's fonts came back 406)
	for(i := 0; i < len rel; i++) {
		c := rel[i];
		if(c == ':') {
			sch := lower(rel[0:i]);
			if((sch == "http" || sch == "https" || sch == "file") && index(rel, "/.", 0) >= 0) {
				(rs, ra, rp, rq) := spliturl(rel);
				rf := "";
				if((e := index(rel, "#", 0)) >= 0)
					rf = rel[e:];	# (spliturl leaves the fragment off)
				if(rp != "")
					return rs + ":" + ra + dotsegs(rp) + rq + rf;
			}
			return rel;
		}
		if(!(isalnum(c) || c == '+' || c == '-' || c == '.'))
			break;
	}
	(scheme, auth, path, query) := spliturl(base);
	if(prefix(rel, "//"))
		return scheme + ":" + rel;
	if(rel == "")
		return base;
	if(rel[0] == '#') {
		e := index(base, "#", 0);
		if(e >= 0)
			base = base[0:e];
		return base + rel;
	}
	if(rel[0] == '?')
		return scheme + ":" + auth + path + rel;
	if(rel[0] == '/')
		return scheme + ":" + auth + dotsegs(rel);
	query = nil;
	d := path;
	for(i = len d - 1; i >= 0; i--)
		if(d[i] == '/')
			break;
	d = d[0:i+1];
	if(d == "" && auth != "")
		d = "/";
	return scheme + ":" + auth + dotsegs(d + rel);
}

# (scheme, "//authority" or "", path, "?query")
# A URL as a page writes it, as the URL Standard parses it: C0
# controls and blanks at either end left out, and every tab, LF and
# CR within (href=" http://x/" is http://x/, not a path of this site)
urltrim(s: string): string
{
	i := 0;
	while(i < len s && s[i] <= 16r20)
		i++;
	e := len s;
	while(e > i && s[e-1] <= 16r20)
		e--;
	if(i > 0 || e < len s)
		s = s[i:e];
	for(i = 0; i < len s; i++)
		if(s[i] == '\t' || s[i] == '\n' || s[i] == '\r')
			break;
	if(i == len s)
		return s;
	t := s[0:i];
	for(; i < len s; i++)
		if(s[i] != '\t' && s[i] != '\n' && s[i] != '\r')
			t[len t] = s[i];
	return t;
}

spliturl(u: string): (string, string, string, string)
{
	e := index(u, "#", 0);
	if(e >= 0)
		u = u[0:e];
	c := index(u, ":", 0);
	scheme := "";
	if(c > 0) {
		scheme = u[0:c];
		u = u[c+1:];
	}
	auth := "";
	if(prefix(u, "//")) {
		k := 2;
		while(k < len u && u[k] != '/' && u[k] != '?')
			k++;
		auth = u[0:k];
		u = u[k:];
	}
	q := index(u, "?", 0);
	query := "";
	if(q >= 0) {
		query = u[q:];
		u = u[0:q];
	}
	return (scheme, auth, u, query);
}

dotsegs(p: string): string
{
	q := "";
	e := index(p, "?", 0);
	if(e < 0)
		e = index(p, "#", 0);
	if(e >= 0) {
		q = p[e:];
		p = p[0:e];
	}
	# RFC 3986 §5.2.4; an empty segment is a segment (a//b stays)
	if(p == "" || p[0] != '/')
		p = "/" + p;
	out: list of string;
	s := 1;
	for(i := 1; i <= len p; i++) {
		if(i < len p && p[i] != '/')
			continue;
		seg := p[s:i];
		last := i == len p;
		s = i + 1;
		case seg {
		"." =>
			if(last)
				out = "" :: out;
		".." =>
			if(out != nil)
				out = tl out;
			if(last)
				out = "" :: out;
		* =>
			out = seg :: out;
		}
	}
	r := "";
	for(; out != nil; out = tl out)
		r = "/" + hd out + r;
	if(r == "")
		r = "/";
	return r + q;
}

suffix(s, t: string): int
{
	return len s >= len t && s[len s - len t:] == t;
}

# ---- small things ----

strhash(s: string, m: int): int
{
	h := 0;
	for(i := 0; i < len s; i++)
		h = h*31 + s[i];
	return (h & 16r7FFFFFFF) % m;
}

lower(s: string): string
{
	for(i := 0; i < len s; i++)
		if(s[i] >= 'A' && s[i] <= 'Z')
			break;
	if(i == len s)
		return s;
	r := s;
	for(; i < len r; i++)
		if(r[i] >= 'A' && r[i] <= 'Z')
			r[i] += 'a' - 'A';
	return r;
}

prefix(s, p: string): int
{
	return len s >= len p && s[0:len p] == p;
}

index(s, t: string, from: int): int
{
	n := len t;
	for(i := from; i+n <= len s; i++)
		if(s[i] == t[0] && s[i:i+n] == t)
			return i;
	return -1;
}

isalnum(c: int): int
{
	return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9');
}

trim(v: array of ref Tok): array of ref Tok
{
	i := 0;
	while(i < len v && v[i].kind == Kws)
		i++;
	e := len v;
	while(e > i && v[e-1].kind == Kws)
		e--;
	return v[i:e];
}

# v split at its commas
commas(v: array of ref Tok): list of array of ref Tok
{
	r: list of array of ref Tok;
	st := 0;
	for(i := 0; i <= len v; i++)
		if(i == len v || v[i].kind == Kcomma) {
			r = v[st:i] :: r;
			st = i+1;
		}
	o: list of array of ref Tok;
	for(; r != nil; r = tl r)
		o = hd r :: o;
	return o;
}

# v without whitespace tokens
nows(v: array of ref Tok): array of ref Tok
{
	n := 0;
	for(i := 0; i < len v; i++)
		if(v[i].kind != Kws)
			n++;
	if(n == 0)
		return nil;	# (not an array of none: "rgb( )" passed a test for nil, and its first was asked for)
	if(n == len v)
		return v;
	r := array[n] of ref Tok;
	n = 0;
	for(i = 0; i < len v; i++)
		if(v[i].kind != Kws)
			r[n++] = v[i];
	return r;
}

splitcommas(v: array of ref Tok): list of array of ref Tok
{
	r: list of array of ref Tok;
	st := 0;
	for(i := 0; i <= len v; i++)
		if(i == len v || v[i].kind == Kcomma) {
			r = v[st:i] :: r;
			st = i+1;
		}
	o: list of array of ref Tok;
	for(; r != nil; r = tl r)
		o = hd r :: o;
	return o;
}
# named colours (CSS Color 4 §6.1) and system colours, the deprecated ones
# as the colours they are defined to equal (Appendix A), sorted for binary search
colornames := array[] of {
	("-webkit-focus-ring-color", int 16r101010FF),
	("accentcolor", int 16r2266CCFF),
	("accentcolortext", int 16rFFFFFFFF),
	("activeborder", int 16r767676FF),
	("activecaption", int 16rFFFFFFFF),
	("activetext", int 16rFF0000FF),
	("aliceblue", int 16rF0F8FFFF),
	("antiquewhite", int 16rFAEBD7FF),
	("appworkspace", int 16rFFFFFFFF),
	("aqua", int 16r00FFFFFF),
	("aquamarine", int 16r7FFFD4FF),
	("azure", int 16rF0FFFFFF),
	("background", int 16rFFFFFFFF),
	("beige", int 16rF5F5DCFF),
	("bisque", int 16rFFE4C4FF),
	("black", int 16r000000FF),
	("blanchedalmond", int 16rFFEBCDFF),
	("blue", int 16r0000FFFF),
	("blueviolet", int 16r8A2BE2FF),
	("brown", int 16rA52A2AFF),
	("burlywood", int 16rDEB887FF),
	("buttonborder", int 16r767676FF),
	("buttonface", int 16rEFEFEFFF),
	("buttonhighlight", int 16rEFEFEFFF),
	("buttonshadow", int 16rEFEFEFFF),
	("buttontext", int 16r000000FF),
	("cadetblue", int 16r5F9EA0FF),
	("canvas", int 16rFFFFFFFF),
	("canvastext", int 16r000000FF),
	("captiontext", int 16r000000FF),
	("chartreuse", int 16r7FFF00FF),
	("chocolate", int 16rD2691EFF),
	("coral", int 16rFF7F50FF),
	("cornflowerblue", int 16r6495EDFF),
	("cornsilk", int 16rFFF8DCFF),
	("crimson", int 16rDC143CFF),
	("cyan", int 16r00FFFFFF),
	("darkblue", int 16r00008BFF),
	("darkcyan", int 16r008B8BFF),
	("darkgoldenrod", int 16rB8860BFF),
	("darkgray", int 16rA9A9A9FF),
	("darkgreen", int 16r006400FF),
	("darkgrey", int 16rA9A9A9FF),
	("darkkhaki", int 16rBDB76BFF),
	("darkmagenta", int 16r8B008BFF),
	("darkolivegreen", int 16r556B2FFF),
	("darkorange", int 16rFF8C00FF),
	("darkorchid", int 16r9932CCFF),
	("darkred", int 16r8B0000FF),
	("darksalmon", int 16rE9967AFF),
	("darkseagreen", int 16r8FBC8FFF),
	("darkslateblue", int 16r483D8BFF),
	("darkslategray", int 16r2F4F4FFF),
	("darkslategrey", int 16r2F4F4FFF),
	("darkturquoise", int 16r00CED1FF),
	("darkviolet", int 16r9400D3FF),
	("deeppink", int 16rFF1493FF),
	("deepskyblue", int 16r00BFFFFF),
	("dimgray", int 16r696969FF),
	("dimgrey", int 16r696969FF),
	("dodgerblue", int 16r1E90FFFF),
	("field", int 16rFFFFFFFF),
	("fieldtext", int 16r000000FF),
	("firebrick", int 16rB22222FF),
	("floralwhite", int 16rFFFAF0FF),
	("forestgreen", int 16r228B22FF),
	("fuchsia", int 16rFF00FFFF),
	("gainsboro", int 16rDCDCDCFF),
	("ghostwhite", int 16rF8F8FFFF),
	("gold", int 16rFFD700FF),
	("goldenrod", int 16rDAA520FF),
	("gray", int 16r808080FF),
	("graytext", int 16r808080FF),
	("green", int 16r008000FF),
	("greenyellow", int 16rADFF2FFF),
	("grey", int 16r808080FF),
	("highlight", int 16r3390FFFF),
	("highlighttext", int 16rFFFFFFFF),
	("honeydew", int 16rF0FFF0FF),
	("hotpink", int 16rFF69B4FF),
	("inactiveborder", int 16r767676FF),
	("inactivecaption", int 16rFFFFFFFF),
	("inactivecaptiontext", int 16r808080FF),
	("indianred", int 16rCD5C5CFF),
	("indigo", int 16r4B0082FF),
	("infobackground", int 16rFFFFFFFF),
	("infotext", int 16r000000FF),
	("ivory", int 16rFFFFF0FF),
	("khaki", int 16rF0E68CFF),
	("lavender", int 16rE6E6FAFF),
	("lavenderblush", int 16rFFF0F5FF),
	("lawngreen", int 16r7CFC00FF),
	("lemonchiffon", int 16rFFFACDFF),
	("lightblue", int 16rADD8E6FF),
	("lightcoral", int 16rF08080FF),
	("lightcyan", int 16rE0FFFFFF),
	("lightgoldenrodyellow", int 16rFAFAD2FF),
	("lightgray", int 16rD3D3D3FF),
	("lightgreen", int 16r90EE90FF),
	("lightgrey", int 16rD3D3D3FF),
	("lightpink", int 16rFFB6C1FF),
	("lightsalmon", int 16rFFA07AFF),
	("lightseagreen", int 16r20B2AAFF),
	("lightskyblue", int 16r87CEFAFF),
	("lightslategray", int 16r778899FF),
	("lightslategrey", int 16r778899FF),
	("lightsteelblue", int 16rB0C4DEFF),
	("lightyellow", int 16rFFFFE0FF),
	("lime", int 16r00FF00FF),
	("limegreen", int 16r32CD32FF),
	("linen", int 16rFAF0E6FF),
	("linktext", int 16r0000EEFF),
	("magenta", int 16rFF00FFFF),
	("mark", int 16rFFFF00FF),
	("marktext", int 16r000000FF),
	("maroon", int 16r800000FF),
	("mediumaquamarine", int 16r66CDAAFF),
	("mediumblue", int 16r0000CDFF),
	("mediumorchid", int 16rBA55D3FF),
	("mediumpurple", int 16r9370DBFF),
	("mediumseagreen", int 16r3CB371FF),
	("mediumslateblue", int 16r7B68EEFF),
	("mediumspringgreen", int 16r00FA9AFF),
	("mediumturquoise", int 16r48D1CCFF),
	("mediumvioletred", int 16rC71585FF),
	("menu", int 16rFFFFFFFF),
	("menutext", int 16r000000FF),
	("midnightblue", int 16r191970FF),
	("mintcream", int 16rF5FFFAFF),
	("mistyrose", int 16rFFE4E1FF),
	("moccasin", int 16rFFE4B5FF),
	("navajowhite", int 16rFFDEADFF),
	("navy", int 16r000080FF),
	("oldlace", int 16rFDF5E6FF),
	("olive", int 16r808000FF),
	("olivedrab", int 16r6B8E23FF),
	("orange", int 16rFFA500FF),
	("orangered", int 16rFF4500FF),
	("orchid", int 16rDA70D6FF),
	("palegoldenrod", int 16rEEE8AAFF),
	("palegreen", int 16r98FB98FF),
	("paleturquoise", int 16rAFEEEEFF),
	("palevioletred", int 16rDB7093FF),
	("papayawhip", int 16rFFEFD5FF),
	("peachpuff", int 16rFFDAB9FF),
	("peru", int 16rCD853FFF),
	("pink", int 16rFFC0CBFF),
	("plum", int 16rDDA0DDFF),
	("powderblue", int 16rB0E0E6FF),
	("purple", int 16r800080FF),
	("rebeccapurple", int 16r663399FF),
	("red", int 16rFF0000FF),
	("rosybrown", int 16rBC8F8FFF),
	("royalblue", int 16r4169E1FF),
	("saddlebrown", int 16r8B4513FF),
	("salmon", int 16rFA8072FF),
	("sandybrown", int 16rF4A460FF),
	("scrollbar", int 16rFFFFFFFF),
	("seagreen", int 16r2E8B57FF),
	("seashell", int 16rFFF5EEFF),
	("selecteditem", int 16r3390FFFF),
	("selecteditemtext", int 16rFFFFFFFF),
	("sienna", int 16rA0522DFF),
	("silver", int 16rC0C0C0FF),
	("skyblue", int 16r87CEEBFF),
	("slateblue", int 16r6A5ACDFF),
	("slategray", int 16r708090FF),
	("slategrey", int 16r708090FF),
	("snow", int 16rFFFAFAFF),
	("springgreen", int 16r00FF7FFF),
	("steelblue", int 16r4682B4FF),
	("tan", int 16rD2B48CFF),
	("teal", int 16r008080FF),
	("thistle", int 16rD8BFD8FF),
	("threeddarkshadow", int 16r767676FF),
	("threedface", int 16rEFEFEFFF),
	("threedhighlight", int 16r767676FF),
	("threedlightshadow", int 16r767676FF),
	("threedshadow", int 16r767676FF),
	("tomato", int 16rFF6347FF),
	("turquoise", int 16r40E0D0FF),
	("violet", int 16rEE82EEFF),
	("visitedtext", int 16r551A8BFF),
	("wheat", int 16rF5DEB3FF),
	("white", int 16rFFFFFFFF),
	("whitesmoke", int 16rF5F5F5FF),
	("window", int 16rFFFFFFFF),
	("windowframe", int 16r767676FF),
	("windowtext", int 16r000000FF),
	("yellow", int 16rFFFF00FF),
	("yellowgreen", int 16r9ACD32FF),
};

# ---- initial values ----

initial: ref St;

# Device pixels to the CSS px of the environment styled (Env.dpr):
# every length is computed in device pixels, so a page styled for a
# screen of two pixels to the px is laid out and drawn twice the
# size, as sharp; what scripts see is in CSS px again (the session's).
# The initial values in px (font-size medium, border widths medium)
# are made for it.
dpr := 1.0;

setdpr(env: ref Env)
{
	r := 1.0;
	if(env != nil && env.dpr > 0.0)
		r = env.dpr;
	if(r != dpr || initial == nil) {
		dpr = r;
		initial = St.new();
	}
}

# n CSS px, in device pixels
dpx(n: int): int
{
	return int (real n * dpr);
}

St.new(): ref St
{
	z := px(0.0);
	a := kw(Lauto);
	nogrid := Gline(0, 0, nil);
	s := ref St(
		Dinline, Pstatic, Fnone, Cnone, 0,
		a, a, a, a, kw(Lnone), kw(Lnone), 0.0,
		z, z, z, z,
		z, z, z, z,
		3, 3, 3, 3,
		Bnone, Bnone, Bnone, Bnone,
		Ccurrent, Ccurrent, Ccurrent, Ccurrent,
		z, z, z, z,
		a, a, a, a,
		0, 1,
		Ovisible, Ovisible,
		Vvisible,
		1.0,
		int 16r000000FF,
		Ctransparent,
		nil, nil,
		3, Bnone, Ccurrent, 0,
		"serif" :: nil, 16.0, 400, FSnormal, 0,
		kw(Lnormal),
		Astart, Aauto,
		z,
		TTnone,
		0.0, 0.0, 0.0, 0.0, 0.0, 0.0,
		Wnormal, 0, 0, 0, 0,
		0, Ccurrent, 0,
		VAbaseline, z,
		nil,
		0,
		8.0,
		"disc", 0, 0, nil,
		nil, nil, nil, nil, nil,
		0, 0,
		ALnormal, ALnormal, ALauto, ALnormal, ALnormal, ALauto,
		0.0, 1.0,
		a,
		0,
		kw(Lnormal), kw(Lnormal),
		nil, nil, nil, nil, nil, 0,
		nogrid, nogrid, nogrid, nogrid, nil,
		0, 0, 0.0, 0.0, 0, 0,	# border-spacing: 0 (the UA sheet gives <table> 2px)
		0, 0, a, nil, 0,
		0, "auto", 1, 1, 0, Ccurrent,
		nil, 0, 0, UBnormal, 0,
		0, z, z, nil, Len(Lpx, 0.0, 50.0, nil), Len(Lpx, 0.0, 50.0, nil), 0,
		0, 0, kw(Lnormal), 0, 0, 0, 0, 0, kw(Lnone), kw(Lnone), 0, nil, 0, 1, "\u2010", 0, 0, 1, 0, nil, nil, nil, nil, 0, nil, 100.0, 0.0, 15, nil, 0,
		Len(Lpx, 0.0, 50.0, nil), Len(Lpx, 0.0, 50.0, nil), 0, Ccurrent, 0, 0, nil,
		nil, nil, nil, nil, nil, nil, nil, nil, 0, 0, 0, nil, 0, CBpadding, 1.0, 0, nil, 1, 0, 0, 0, "\u2026", 0, 0, nil, -1, 0.0, 0, 0, WMhtb, 0, 0, 0, 0, 0, 0, 0.0, nil, nil, 0, nil, 0, 0, nil, 0,
		0, nil, nil, 0, 0, 0, 0, nil, 0, 0, nil, nil, 0, 0,
		0, nil, nil, nil, nil, 0, SBnone, 0.0, -1.0, Len(Lpx, 0.0, 50.0, nil), Len(Lpx, 0.0, 50.0, nil), nil, nil, nil, z, 0.0,
		nil, nil, nil, 2, 2, kw(Lauto), 0, 0, 0, nil, 0, 0, 0.0, 0, 0, 0, nil, 0, 0, 0, nil, nil, nil, 0, 1.0, 1.0,
		0, 0, 0, nil, nil, nil, 0, 0, 0, nil, nil, 0, nil, 0, nil, nil, 0, nil, nil, nil, nil, 0, 0, nil, nil, z,
		0, nil, nil, nil, 0, nil, nil, 0, (-1.0, -1.0), nil, nil, 0.0, nil, 0, 0, 0, nil);
	s.fontsize = 16.0 * dpr;
	s.bt = s.br = s.bb = s.bl = s.outlinew = dpx(3);
	return s;
}

nextsid := 1;

# medium's size in a family: monospace alone is 13px, as browsers
# have it (HTML §15.3.1's rendering of code, pre and tt)
mediumsize(fam: list of string): real
{
	if(fam != nil && tl fam == nil && hd fam == "monospace")
		return 13.0 * dpr;
	return 16.0 * dpr;
}

# A new style inheriting the inherited properties of p.
# the properties St.kept is for: (name, initial value, whether it is inherited)
keeps := array[] of {
	("color-scheme", "normal", 1),
	("forced-color-adjust", "auto", 1),
	("interactivity", "auto", 1),
	("dominant-baseline", "auto", 1),
	("hyphenate-limit-lines", "no-limit", 1),
	("alignment-baseline", "baseline", 0),
	("baseline-source", "auto", 0),
	("scroll-axis-lock", "auto", 0),
	("mask-border-source", "none", 0),
	("mask-border-slice", "0", 0),
	("mask-border-width", "auto", 0),
	("mask-border-outset", "0", 0),
	("mask-border-repeat", "stretch", 0),
};

# what mask-border, or mask, which resets it, gives its longhand nm
# (Masking 1 7.8), as border-image has them; nil for the initial value
maskborder(nm: string, v: array of ref Tok): array of ref Tok
{
	x := nows(v);
	r := array[len x] of ref Tok;
	n := 0;
	for(i := 0; i < len x; i++)
		if(x[i].kind != Kident || (s := lower(x[i].s)) != "alpha" && s != "luminance")
			r[n++] = x[i];
	(slice, width) := (0, 0);	# (said)
	for(i = 0; i < n; i++)
		if(r[i].kind == Knumber || r[i].kind == Kpercent)
			slice = 1;
		else if(slice && r[i].kind == Kdelim && r[i].s == "/") {
			width = i+1 < n && !(r[i+1].kind == Kdelim && r[i+1].s == "/");
			break;
		}
	for(l := borderimage(r[0:n]); l != nil; l = tl l)
		if((hd l).t0 == nm[len "mask-":])
			case nm {
			"mask-border-slice" =>
				if(slice)
					return (hd l).t1;
			"mask-border-width" =>
				if(width)
					return (hd l).t1;
			* =>
				return (hd l).t1;
			}
	return nil;
}

keptby(l: list of (string, string)): list of (string, string)
{
	r: list of (string, string);
	for(; l != nil; l = tl l)
		for(k := 0; k < len keeps; k++)
			if(keeps[k].t0 == (hd l).t0 && keeps[k].t2)
				r = hd l :: r;
	return r;
}

sawcisauto := 0;
remseen := 0;	# an element has had a remembered size

# a box with no contain-intrinsic-size: auto is laid out: its last
# remembered size goes, at once (Sizing 4 5.2).  Nothing else of it
# changes: the attribute is ours, and read here alone
forgetrem(d: ref Doc, n: int)
{
	nd := d.nodes[n];
	r: list of (string, string);
	some := 0;
	for(l := nd.attrs; l != nil; l = tl l)
		if((hd l).t0 == "\0rem")
			some = 1;
		else
			r = hd l :: r;
	if(!some)
		return;
	for(nd.attrs = nil; r != nil; r = tl r)
		nd.attrs = hd r :: nd.attrs;
}

cisautos(): int
{
	return (sawcisauto != 0) | sawcvauto << 1 | sawcvhidden << 2;
}
sawcvauto := 0;	# content-visibility: auto
sawcvhidden := 0;	# and hidden

keptof(st: ref St, pn: string): string
{
	for(l := st.kept; l != nil; l = tl l)
		if((hd l).t0 == pn)
			return (hd l).t1;
	for(k := 0; k < len keeps; k++)
		if(keeps[k].t0 == pn)
			return keeps[k].t1;
	return "";
}

samekept(a, b: list of (string, string)): int
{
	for(k := 0; k < len keeps; k++) {
		x := y := "";
		for(l := a; l != nil; l = tl l)
			if((hd l).t0 == keeps[k].t0)
				x = (hd l).t1;
		for(l = b; l != nil; l = tl l)
			if((hd l).t0 == keeps[k].t0)
				y = (hd l).t1;
		if(x != y)
			return 0;
	}
	return 1;
}

# v's numbers and lengths as computed: none a millionth off, a calc() of
# one kind that kind
evened(v: array of ref Tok, ctx: ref Ctx): array of ref Tok
{
	r := array[len v] of ref Tok;
	for(i := 0; i < len v; i++) {
		t := v[i];
		if(t.kind == Kfunction && ismath(t.s)) {
			(ok, l) := (0, px(0.0));
			{
				(ok, l) = length(array[] of {t}, ctx);
			} exception {
			"*" =>	;	# (of a font's size, which is not known here)
			}
			if(!ok && len (k := nows(t.kids)) == 3 && k[1].kind == Kdelim && k[1].s == "+") {
				if(k[0].kind == Kpercent && k[2].kind == Kdimension && math->fabs(k[2].n) < 1.0e-4)
					t = k[0];
				else if(k[2].kind == Kpercent && k[0].kind == Kdimension && math->fabs(k[0].n) < 1.0e-4)
					t = k[2];
			}
			if(ok && l.kind == Lpx && math->fabs(l.px) < 1.0e-4)
				t = ref Tok(Kpercent, "", l.pct, 0, nil, nil);
			else if(ok && l.kind == Lpx && l.pct == 0.0)
				t = ref Tok(Kdimension, "px", l.px, 0, nil, nil);
		}
		if((t.kind == Knumber || t.kind == Kpercent || t.kind == Kdimension) && (n := math->rint(t.n * 1.0e4) / 1.0e4) != t.n)
			t = ref Tok(t.kind, t.s, n, 0, nil, nil);
		r[i] = t;
	}
	return r;
}

# st.kept as mds have it (answer, asked of each)
keep(mds: array of ref Md, st, parent: ref St, ctx: ref Ctx)
{
	(f, i, w, v) := (askfor, askinh, askwas, askval);
	r: list of (string, string);
	for(k := 0; k < len keeps; k++) {
		(nm, init, inh) := keeps[k];
		mb := prefix(nm, "mask-border-");
		names := nm :: nil;
		if(mb)
			names = nm :: "mask-border" :: "mask" :: nil;
		(askfor, askinh, askwas, askval) = (names, inh, (nil, nil), (nil, nil));
		if(parent != nil)
			for(l := parent.kept; l != nil; l = tl l)
				if((hd l).t0 == nm)
					askwas = (nm, css->tokenize((hd l).t1));
		answer(mds, st, ctx);
		if(mb && askval.t0 != nil && askval.t0 != nm)
			if(askval.t0 == "mask-border")
				askval.t1 = maskborder(nm, askval.t1);
			else
				askval.t1 = nil;
		if(mb)
			askval.t1 = evened(askval.t1, ctx);
		s := css->tostring(trim(askval.t1));
		if(s != "" && s != init)
			r = (nm, s) :: r;
	}
	st.kept = r;
	(askfor, askinh, askwas, askval) = (f, i, w, v);
}

inherit(p: ref St): ref St
{
	s := ref *initial;
	s.sid = nextsid++;
	if(p == nil)
		return s;
	s.color = p.color;
	s.dark = p.dark;
	if(p.kept != nil)
		s.kept = keptby(p.kept);
	s.family = p.family;
	s.famsaid = p.famsaid;
	s.fontsize = p.fontsize;
	s.fskw = p.fskw;
	s.weight = p.weight;
	s.wfrac = p.wfrac;
	s.fontstyle = p.fontstyle;
	s.stretch = p.stretch;
	s.fsadjkind = p.fsadjkind;
	s.fsadj = p.fsadj;
	s.slant = p.slant;
	s.synth = p.synth;
	s.bellipsis = p.bellipsis;
	s.selst = p.selst;
	s.hls = p.hls;
	s.mathdepth = p.mathdepth;
	s.mathcompact = p.mathcompact;
	s.mathcramped = p.mathcramped;
	s.imgorient = p.imgorient;
	s.imgrend = p.imgrend;
	s.zoom = p.zoom;
	s.smallcaps = p.smallcaps;
	s.lineheight = p.lineheight;
	s.align = p.align;
	s.kidalign = p.kidalign;
	s.alignlast = p.alignlast;
	s.indent = p.indent;
	s.indenteach = p.indenteach;
	s.transform = p.transform;
	s.letterspacing = p.letterspacing;
	s.lsabs = p.lsabs;
	s.lspct = p.lspct;
	s.nokern = p.nokern;
	s.noopsz = p.noopsz;
	s.fvlig = p.fvlig;
	s.fvcaps = p.fvcaps;
	s.fvnum = p.fvnum;
	s.fvea = p.fvea;
	s.fvpos = p.fvpos;
	s.fvalt = p.fvalt;
	s.ffs = p.ffs;
	s.langover = p.langover;
	s.fontpalette = p.fontpalette;
	s.fontvars = p.fontvars;
	s.wordspacing = p.wordspacing;
	s.wsabs = p.wsabs;
	s.wspct = p.wspct;
	s.whitespace = p.whitespace;
	s.breakall = p.breakall;
	s.keepall = p.keepall;
	s.anywhere = p.anywhere;
	s.lbmode = p.lbmode;
	s.wst = p.wst;
	s.hyphens = p.hyphens;
	s.hyphenchar = p.hyphenchar;
	s.hyphlim = p.hyphlim;
	s.textjustify = p.textjustify;
	s.hangpunct = p.hangpunct;
	s.textautospace = p.textautospace;
	s.trimspace = p.trimspace;
	s.textwrap = p.textwrap;
	s.textshadows = p.textshadows;
	s.dirrtl = p.dirrtl;
	s.wmode = p.wmode;
	s.torient = p.torient;
	s.tcombine = p.tcombine;
	s.tu = p.tu;
	s.rubyp = p.rubyp;
	s.tbedge = p.tbedge;
	s.tabsize = p.tabsize;
	s.orphans = p.orphans;
	s.widows = p.widows;
	s.visibility = p.visibility;
	s.liststyle = p.liststyle;
	s.listinside = p.listinside;
	s.listglyph = p.listglyph;
	s.listimage = p.listimage;
	s.quotes = p.quotes;
	s.cursor = p.cursor;
	s.pointer = p.pointer;
	if(p.usersel != 3)
		s.usersel = p.usersel;	# (what auto is: Basic UI 4 6.1)
	s.collapse = p.collapse;
	s.spacingx = p.spacingx;
	s.spacingy = p.spacingy;
	s.captionbottom = p.captionbottom;
	s.hideempty = p.hideempty;
	for(xl := p.exact; xl != nil; xl = tl xl)
		case (hd xl).t0 {
		"color" or "accent-color" or "caret-color" or "text-emphasis-color" or "-webkit-text-fill-color" =>
			s.exact = hd xl :: s.exact;
		}
	s.accent = p.accent;
	s.caret = p.caret;
	s.caretshape = p.caretshape;
	s.carett = p.carett;
	s.kwsizes = p.kwsizes;
	s.sbcolor = p.sbcolor;
	s.textfill = p.textfill;
	s.svgfill = p.svgfill;
	s.svgstroke = p.svgstroke;
	s.vars = p.vars;
	return s;
}

# The style of an anonymous box: inherited values, initial otherwise.
# what n inherits from: its parent p's style, or, for what a details
# element holds besides its summary, its ::details-content's
# (slotted-details-content)
kidparent(d: ref Doc, c: ref Computed, p, n: int): ref St
{
	if(d.nodes[p].tag != Dom->Tdetails || d.nodes[p].ns != Dom->HTML || c.st[p] == nil || c.dcontent[p] == nil)
		return c.st[p];
	if(d.nodes[n].tag == Dom->Tsummary)
		for(k := d.nodes[p].first; k != 0; k = d.nodes[k].next)
			if(d.nodes[k].tag == Dom->Tsummary) {
				if(k == n)
					return c.st[p];
				break;
			}
	return c.dcontent[p];
}

anon(parent: ref St, display: int): ref St
{
	s := inherit(parent);
	s.display = display;
	# initial border and outline widths are medium, but their styles are
	# none: used widths 0, as fixup makes them for an element
	s.bt = s.br = s.bb = s.bl = 0;
	s.outlinew = 0;
	return s;
}

isinherited(nm: string): int
{
	case nm {
	"color" or "font-family" or "font-size" or "font-weight" or "font-style" or "font-stretch" or "font-width" or "font-synthesis" or "font-synthesis-weight" or "font-synthesis-style" or "font-synthesis-small-caps" or "font-synthesis-position" or
	"font-variant" or "font-variant-caps" or "font-variant-ligatures" or "font-variant-numeric" or
	"font-variant-east-asian" or "font-variant-position" or "font-variant-alternates" or "line-height" or "text-align" or
	"text-align-last" or "text-indent" or "text-transform" or "letter-spacing" or
	"word-spacing" or "white-space" or "white-space-collapse" or "text-wrap" or
	"text-wrap-mode" or "word-break" or "line-break" or "overflow-wrap" or "word-wrap" or "word-space-transform" or
	"hyphens" or "hyphenate-character" or "hyphenate-limit-chars" or "text-justify" or "hanging-punctuation" or "text-autospace" or "text-spacing-trim" or "text-wrap-style" or
	"text-shadow" or "direction" or "writing-mode" or "text-orientation" or "text-combine-upright" or "-webkit-text-combine" or "text-underline-offset" or "text-underline-position" or "text-decoration-skip-ink" or "text-decoration-skip-spaces" or
	"interpolate-size" or "ruby-position" or "-webkit-ruby-position" or "ruby-align" or "ruby-overhang" or "text-box-edge" or
	"text-emphasis-style" or "text-emphasis-color" or "text-emphasis-position" or "tab-size" or "visibility" or "orphans" or "widows" or
	"list-style-type" or "list-style-position" or "list-style-image" or "quotes" or
	"cursor" or "pointer-events" or "border-collapse" or "border-spacing" or
	"caption-side" or "empty-cells" or "accent-color" or "caret-color" or "caret-shape" or "scrollbar-color" or "-webkit-text-fill-color" or "fill" or "stroke" or
	"font-kerning" or "font-optical-sizing" or "font-feature-settings" or "font-variation-settings" or "font-language-override" or "font-palette" or "image-orientation" or "image-rendering" or "block-ellipsis" or
	"font-size-adjust" or "math-depth" or "math-style" or "math-shift" =>
		return 1;
	}
	return 0;
}

# ---- the cascade ----

Ctx: adt {
	fs:	real;		# font size for em units
	rootfs:	real;	# for rem units
	lh:	real;		# line height for lh units
	env:	ref Env;
	pct:	int;		# percentages allowed (unused)
	fam:	list of string;	# the font, for ex and ch units
	weight, italic:	int;
	mscale:	real;	# what font-size-adjust scales the font by, for ex and ch units
	upright:	int;	# 1: vertical with text-orientation upright: ch is the vertical advance, an em (Values 4 §6.1.1); 2: vertical, ideographs alone upright (ic)
	root:	ref St;	# the root's, for rex, rch, ric and rcap
};

# (x-height, width of "0") in px for a font, from whoever lays the text
# out; without it, CSS's fallbacks of 0.5em
fontmetrics: ref fn(family: list of string, weight, italic: int, size: real): (real, real);

setmetrics(f: ref fn(family: list of string, weight, italic: int, size: real): (real, real))
{
	fontmetrics = f;
}

# line-height: normal in px for a font, from whoever lays the text out
# (its lh unit is the line the text is set in: line-clamp-intrinsic-size-003)
fontnormal: ref fn(family: list of string, weight, italic: int, size: real): real;

# the advance of U+6C34 in px for a font, for the ic unit, from whoever
# lays the text out; without it, an em
fontic: ref fn(family: list of string, weight, italic: int, size: real): real;

# the vertical advance of "0" in px for a font, for the ch unit in
# upright text (Values 4 §6.1.1), -1.0 where the font has no vertical
# metrics, from whoever lays the text out
fontvch: ref fn(family: list of string, weight, italic: int, size: real, c: int): real;

setvch(f: ref fn(family: list of string, weight, italic: int, size: real, c: int): real)
{
	fontvch = f;
}

setic(f: ref fn(family: list of string, weight, italic: int, size: real): real)
{
	fontic = f;
}

setnormal(f: ref fn(family: list of string, weight, italic: int, size: real): real)
{
	fontnormal = f;
}

# a matched declaration with its cascade key
Md: adt {
	tier:	int;
	spec:	int;
	order:	int;
	decl:	ref Decl;
	prox:	int;	# how far up its @scope's root is; Noscope for a rule in none
};

lastenv: ref Env;
mixcur: int;	# what currentcolor is in a color-mix() being applied: the colour so far (the inherited one for 'color')

sameenv(a, b: ref Env): int
{
	return a != nil && b != nil && a.width == b.width && a.height == b.height &&
		a.dark == b.dark && a.print == b.print;
}

Scopes: type list of (int, ref Index, array of list of (string, ref Shared));

# with shadow roots: the rules of n's tree, and what other trees have for it;
# idx and sh are the document's
treerules(m: ref M, f: ref Dom->Flat, scopes: Scopes, idx: ref Index, sh: array of list of (string, ref Shared), n: int): (ref Index, array of list of (string, ref Shared), list of ref Entry)
{
	doc := idx;
	(m.host, m.sroot) = (0, 0);
	if(f.scope[n] != 1) {
		for(sl := scopes; sl != nil; sl = tl sl)
			if((hd sl).t0 == f.scope[n]) {
				(nil, idx, sh) = hd sl;
				break;
			}
		m.sroot = f.scope[n];
		for(rl := f.roots; rl != nil; rl = tl rl)
			if((hd rl).t1 == m.sroot)
				m.host = (hd rl).t0;
	}
	extra := hostrules(m, f, scopes, n);
	for(l := slottedrules(m, f, scopes, n); l != nil; l = tl l)
		extra = hd l :: extra;
	for(l = partrules(m, f, scopes, doc, n); l != nil; l = tl l)
		extra = hd l :: extra;
	animtrees = treesof(f, scopes, doc, n);
	return (idx, sh, extra);
}

compute(d: ref Doc, s: ref Styles, env: ref Env): ref Computed
{
	if(sys == nil)
		init();
	if(env == nil)
		env = ref Env(1024, 768, 1.0, 0, 0, 0, 0, 0, 0, 0, nil, 0, 0);
	askedof.t0 = nil;
	s.dark = metadark = metascheme(d, env);
	# the index reflects the media queries of one environment: this
	# document's, not the last one computed (two pages at two widths)
	if(s.idx == nil || !sameenv(s.idx.env, env)) {
		s.idx = buildindex(s, env);
		s.idx.env = ref *env;
	}
	lastenv = ref *env;	# for light-dark() in colours parsed without a context
	setdpr(env);
	c := ref Computed(array[d.n] of ref St, array[d.n] of ref St, array[d.n] of ref St, array[d.n] of ref St, array[d.n] of ref St, array[d.n] of ref St, array[d.n] of ref St, array[d.n] of ref St, array[d.n] of ref St, array[d.n] of ref St, array[d.n] of ref St, array[d.n] of ref St, array[d.n] of array of ref St, array[d.n] of ref St, array[d.n] of ref St, array[d.n] of array of ref St, s.idx.counters, nil);
	cqcomp = c;
	(curprops, curfns) = (s.idx.props, s.idx.fns);
	usecounters(s.idx.counters);
	m := matcher(d, env);
	root := d.root();
	if(root == 0)
		return c;
	ctx := ref Ctx(16.0*dpr, 16.0*dpr, 19.2*dpr, env, 0, nil, 400, 0, 1.0, 0, nil);
	share := array[Nshare] of list of (string, ref Shared);
	filters := array[d.n] of array of int;	# filter for each element's children
	# with shadow roots, the flat tree: a node inherits from its parent
	# there, selectors match in its own tree, and the rules are its tree's
	f := dom->flat(d);
	m.flat = f;
	scopes: Scopes;
	if(f != nil)
		scopes = scopeindexes(d, f, s, env);
	c.counters = s.idx.counters;	# (with the shadow trees')
	n := root;
	while(n != 0) {
		nd := d.nodes[n];
		skip := 0;
		if(nd.kind == Dom->Element) {
			p := parentel(d, n);
			pp := p;
			idx := s.idx;
			sh := share;
			animtrees = nil;
			extra: list of ref Entry;
			if(f != nil) {
				pp = f.parent[n];
				if(pp != 0 && d.nodes[pp].kind != Dom->Element)
					pp = 0;
				(idx, sh, extra) = treerules(m, f, scopes, idx, sh, n);
			}
			ps: ref St;
			if(pp != 0)
				ps = kidparent(d, c, pp, n);
			if(pp != 0 && ps == nil)
				skip = 1;	# inside display: none
			else {
				pf: array of int;
				if(p != 0)
					pf = filters[p];
				(docsib, sibnode) = (d, n);
				if(extra != nil)
					sh = array[Nshare] of list of (string, ref Shared);	# (not shared: it has its own)
				st := styleof(m, idx, n, ps, ctx, c, sh, pf, extra);
				if(nd.first != 0)
					filters[n] = childfilter(m, n, pf);
				c.st[n] = st;
				if(n == root) {
					ctx.rootfs = st.fontsize;
					ctx.root = st;
				}
				if(st.display == Dnone)
					skip = 1;
			}
		}
		if(f != nil) {
			if(skip || nd.kind != Dom->Element)
				n = flatnextskip(f, n, root);
			else
				n = flatnext(f, n, root);
		} else if(skip || nd.kind != Dom->Element)
			n = nextskip(d, n, root);
		else
			n = next(d, n, root);
	}
	mdone(m);
	(docsib, sibnode) = (nil, 0);
	schemedark = -1;
	d.changed = nil;
	d.kids = nil;
	d.nchanged = 0;
	return c;
}

# A document's styles again after scripts changed it: prev, with the
# subtrees it says changed (Doc.changed) styled again, rather than the
# whole document (Apple's home page restyled 33 times as it loaded, 260
# ms each).  The whole, where that cannot be known so: no earlier
# styles, too much changed, a rule with :has(), another environment, or
# the root among the changed.  With shadow trees, restyleflat.
restyle(d: ref Doc, s: ref Styles, env: ref Env, prev: ref Computed): ref Computed
{
	if(sys == nil)
		init();
	if(env == nil)
		env = ref Env(1024, 768, 1.0, 0, 0, 0, 0, 0, 0, 0, nil, 0, 0);
	askedof.t0 = nil;
	metadark = metascheme(d, env);
	root := d.root();
	if(prev == nil || metadark != s.dark || d.nchanged < 0 || root == 0 || s.idx == nil || !sameenv(s.idx.env, env) ||
	   s.idx.hashas == 2 || root >= len prev.st || prev.st[root] == nil)
		return whole(d, s, env, sys->sprint("changed %d, :has %d, shadows %d", d.nchanged, s.idx != nil && s.idx.hashas == 2, d.shadows != nil));
	m := matcher(d, env);
	changes := d.changed;
	# parents that gained or lost a child: their other children, as far
	# as the rules depend on siblings; and they are where the :has()
	# walks start, as the changes are
	parents: list of int;
	lasts: list of int;	# (a :has() on a sibling after the change, of one further on that the change has turned)
	for(kl := d.kids; kl != nil; kl = tl kl) {
		(p, at) := hd kl;
		if(at < 0) {
			# (an attribute or a state of -at's: Dom's changedfrom)
			if(s.idx.sibs & Sibattr)
				changes = sibattr(d, s.idx.sibs, -at, changes);
			if(s.idx.hashas && s.idx.sibs != 0)
				lasts = d.nodes[p].last :: lasts;
			continue;
		}
		if(s.idx.hashas && s.idx.sibs != 0)
			lasts = d.nodes[p].last :: lasts;
		parents = p :: parents;
		if(d.nodes[p].kind == Dom->Element)
			changes = sibchanges(d, s.idx.sibs, p, at, changes);
		else if(isshadowroot(d, p))
			changes = p :: changes;	# its host's (restyleflat)
		if(ishostel(d, p))
			changes = p :: changes;	# a slot of its may now show its fallback, or no longer (shadow-fallback-dynamic-001)
	}
	d.kids = nil;
	touched := d.changed;
	for(pl := parents; pl != nil; pl = tl pl)
		touched = hd pl :: touched;
	# an element of dir=auto takes its direction from its text: a change
	# in it restyles it, with the :dir() of what it holds
	# (dir-selector-change-004)
	looked := array[d.n] of {* => byte 0};
	for(tl0 := touched; tl0 != nil; tl0 = tl tl0)
		for(a := hd tl0; a != 0 && a < d.n && d.nodes[a].kind != Dom->Document && looked[a] == byte 0; a = d.nodes[a].parent) {
			looked[a] = byte 1;
			if(d.nodes[a].kind == Dom->Element && (ds := dirstate(d, a)) != DIRnone) {
				if(ds == DIRauto) {
					if(a == root)
						return whole(d, s, env, "the root changed");
					changes = a :: changes;
					if(s.idx.sibs != 0)	# and what follows it (dir-selector-auto-direction-change-001)
						for(k := d.nodes[a].next; k != 0; k = d.nodes[k].next)
							if(d.nodes[k].kind == Dom->Element)
								changes = k :: changes;
				}
				break;	# (a dir set here decides what is under it)
			}
		}
	if(s.idx.hashas) {
		# a :has() a change could turn is on one of its ancestors or
		# their earlier siblings: those that can be one's element are
		# restyled too, with what follows them
		# (one looked at has had those before it and above it looked at)
		asked := array[d.n] of {* => byte 0};
		for(l := touched; l != nil || lasts != nil; l = tl l) {
			if(l == nil)
				(l, lasts) = (lasts, nil);
			for(a := hd l; a != 0 && asked[a] == byte 0; a = d.nodes[a].parent) {
				if(d.nodes[a].kind == Dom->Document)
					break;
				for(b := a; b != 0 && asked[b] == byte 0; b = d.nodes[b].prev) {
					asked[b] = byte 1;
					if(d.nodes[b].kind == Dom->Element && hasanchor(m, s.idx, b)) {
						if(b == root || d.nodes[b].parent == 0 || d.nodes[d.nodes[b].parent].kind == Dom->Document)
							return whole(d, s, env, ":has() at the root");
						changes = d.nodes[b].parent :: changes;
					}
				}
			}
		}
	}
	if(s.idx.hasup) {
		# a :has() alone on a rule's subject may now be on any ancestor
		# of a change, or no longer be: those whose own styles come out
		# different are restyled, with what is under them
		f: ref Dom->Flat;
		scopes: list of (int, ref Index, array of list of (string, ref Shared));
		if(d.shadows != nil) {
			f = dom->flat(d);
			m.flat = f;
			if(f != nil)
				scopes = scopeindexes(d, f, s, env);
		}
		scratch := ref Computed(grow(prev.st, d.n), array[d.n] of ref St, array[d.n] of ref St, array[d.n] of ref St,
			array[d.n] of ref St, array[d.n] of ref St, array[d.n] of ref St, array[d.n] of ref St, array[d.n] of ref St, array[d.n] of ref St, array[d.n] of ref St, array[d.n] of ref St, array[d.n] of array of ref St, array[d.n] of ref St, array[d.n] of ref St, array[d.n] of array of ref St, nil, nil);
		ctx := ref Ctx(16.0*dpr, prev.st[root].fontsize, 19.2*dpr, env, 0, nil, 400, 0, 1.0, 0, prev.st[root]);
		seen := array[d.n] of {* => byte 0};
		starts: list of int;
		for(l := d.changed; l != nil; l = tl l)
			starts = parentel(d, hd l) :: starts;
		for(pl = parents; pl != nil; pl = tl pl)
			if(d.nodes[hd pl].kind == Dom->Element)
				starts = hd pl :: starts;
		for(l = starts; l != nil; l = tl l)
			for(a := hd l; a != 0 && a != root && seen[a] == byte 0; a = parentel(d, a)) {	# (its ancestors were with it)
				seen[a] = byte 1;
				if(a >= len prev.st || prev.st[a] == nil)
					continue;
				if(styleagain(d, s, f, scopes, m, a, scratch, ctx, prev))
					changes = a :: changes;
			}
	}
	if(d.shadows != nil)
		return restyleflat(d, s, env, prev, m, changes, root);
	# the changed subtrees, less those inside another
	roots, outs: list of int;
	ischanged := array[d.n] of {* => byte 0};	# 1, and 2 once among the roots
	for(l := changes; l != nil; l = tl l)
		if(d.nodes[hd l].kind == Dom->Element)
			ischanged[hd l] = byte 1;
	for(l = changes; l != nil; l = tl l) {
		r := hd l;
		if(r == root || d.nodes[r].kind == Dom->Document)
			return whole(d, s, env, "the root changed");
		if(d.nodes[r].kind != Dom->Element)
			continue;
		if(!inthetree(d, r)) {
			if(r < len prev.st)
				outs = r :: outs;	# taken out: no styles, as compute gives it
			continue;
		}
		inside := 0;
		if(ischanged[r] == byte 2)
			continue;	# (it is there already)
		for(o := d.nodes[r].parent; o != 0 && !inside; o = d.nodes[o].parent)
			inside = ischanged[o] != byte 0;
		if(!inside) {
			roots = r :: roots;
			ischanged[r] = byte 2;
		}
	}
	d.changed = nil;
	d.kids = nil;
	d.nchanged = 0;
	lastenv = ref *env;
	setdpr(env);
	c := nextstyles(d, prev, s.idx.counters);
	cqcomp = c;
	(curprops, curfns) = (s.idx.props, s.idx.fns);
	usecounters(s.idx.counters);
	ctx := ref Ctx(16.0*dpr, c.st[root].fontsize, 19.2*dpr, env, 0, nil, 400, 0, 1.0, 0, c.st[root]);
	share := array[Nshare] of list of (string, ref Shared);
	filters := m.filt;
	for(; outs != nil; outs = tl outs)
		unstyle(d, c, hd outs, hd outs);
	for(; roots != nil; roots = tl roots) {
		r := hd roots;
		p := parentel(d, r);
		if(p == 0)
			continue;
		# the ancestors' filter, root down
		chain: list of int;
		for(a := p; a != 0; a = parentel(d, a))
			chain = a :: chain;
		f: array of int;
		for(; chain != nil; chain = tl chain)
			f = childfilter(m, hd chain, f);
		filters[p] = f;
		m.used = p :: m.used;
		if(c.st[p] == nil || c.st[p].display == Dnone) {
			unstyle(d, c, r, r);	# inside display: none
			continue;
		}
		n := r;
		while(n != 0) {
			nd := d.nodes[n];
			skip := 0;
			if(nd.kind == Dom->Element) {
				pp := parentel(d, n);
				ps := kidparent(d, c, pp, n);
				keepold(c, n);
				(c.before[n], c.after[n], c.marker[n], c.firstletter[n], c.firstline[n], c.placeholder[n], c.scrollmarker[n], c.smgroup[n]) = (nil, nil, nil, nil, nil, nil, nil, nil);
				c.sbutton[n] = nil;
				c.colmarker[n] = nil;
				if(ps == nil) {
					unstyle(d, c, n, n);
					skip = 1;
				} else {
					(docsib, sibnode) = (d, n);
					st := styleof(m, s.idx, n, ps, ctx, c, share, filters[pp], nil);
					if(nd.first != 0) {
						filters[n] = childfilter(m, n, filters[pp]);
						m.used = n :: m.used;
					}
					c.st[n] = st;
					if(st.display == Dnone) {
						for(k := nd.first; k != 0; k = d.nodes[k].next)
							unstyle(d, c, k, k);
						skip = 1;
					}
				}
			}
			if(skip || nd.kind != Dom->Element)
				n = nextskip(d, n, r);
			else
				n = next(d, n, r);
		}
	}
	(docsib, sibnode) = (nil, 0);
	schemedark = -1;
	mdone(m);
	return c;
}

# the children of p that may match otherwise for its having gained a
# child at at, or lost one before at (0: at the end), by how the rules
# depend on siblings (Index.sibs), added to changes; p itself when that
# is most of them
# the siblings of n that rules may match by what n is, added to changes
sibattr(d: ref Doc, sibs, n: int, changes: list of int): list of int
{
	add: list of int;
	k := 0;
	for(s := d.nodes[n].next; s != 0; s = d.nodes[s].next)
		if(d.nodes[s].kind == Dom->Element) {
			add = s :: add;
			k++;
		}
	if(sibs & Sibbefore)
		for(s = d.nodes[n].prev; s != 0; s = d.nodes[s].prev)
			if(d.nodes[s].kind == Dom->Element) {
				add = s :: add;
				k++;
			}
	if(k > 64)
		return d.nodes[n].parent :: changes;
	for(; add != nil; add = tl add)
		changes = hd add :: changes;
	return changes;
}

sibchanges(d: ref Doc, sibs: int, p, at: int, changes: list of int): list of int
{
	if(sibs == 0)
		return changes;
	if(at != 0 && d.nodes[at].parent != p)
		return p :: changes;	# moved since: all of them
	add: list of int;
	n := 0;
	if(sibs & Sibafter)
		for(k := at; k != 0; k = d.nodes[k].next)
			if(d.nodes[k].kind == Dom->Element) {
				add = k :: add;
				n++;
			}
	before := d.nodes[p].last;
	if(at != 0)
		before = d.nodes[at].prev;
	if(sibs & Sibbefore) {
		for(k := before; k != 0; k = d.nodes[k].prev)
			if(d.nodes[k].kind == Dom->Element) {
				add = k :: add;
				n++;
			}
	} else if(sibs & Sibnext) {
		# the element neighbours: one now last, or now or no longer only
		for(k := before; k != 0 && d.nodes[k].kind != Dom->Element; k = d.nodes[k].prev)
			;
		if(k != 0)
			add = k :: add;
		for(k = at; k != 0 && d.nodes[k].kind != Dom->Element; k = d.nodes[k].next)
			;
		if(k != 0) {
			add = k :: add;
			for(k = d.nodes[k].next; k != 0 && d.nodes[k].kind != Dom->Element; k = d.nodes[k].next)
				;
			if(k != 0)
				add = k :: add;
		}
	}
	if(n > 64)
		return p :: changes;
	for(; add != nil; add = tl add)
		changes = hd add :: changes;
	return changes;
}

ishostel(d: ref Doc, n: int): int
{
	for(l := d.shadows; l != nil; l = tl l)
		if((hd l).t0 == n)
			return 1;
	return 0;
}

isshadowroot(d: ref Doc, n: int): int
{
	for(l := d.shadows; l != nil; l = tl l)
		if((hd l).t1 == n)
			return 1;
	return 0;
}

# restyle with shadow trees: as compute does it, by the flat tree (a
# node inherits from its parent there, matches selectors in its own
# tree, by its tree's rules, :host and ::slotted), each changed subtree
# of it styled again.  A change to a host's children or to a <slot> may
# change what is assigned where, so it is taken as the host's (GitHub:
# a restyle of 2,900 elements in its shadow-hosting custom elements,
# 300 ms, at each of its twenty).
restyleflat(d: ref Doc, s: ref Styles, env: ref Env, prev: ref Computed, m: ref M, changes: list of int, root: int): ref Computed
{
	f := dom->flat(d);
	if(f == nil)
		return whole(d, s, env, "no flat tree");
	m.flat = f;
	scopes := scopeindexes(d, f, s, env);
	# the host whose assignments a change to n may change, else n
	roots, outs: list of int;
	for(l := changes; l != nil; l = tl l) {
		r := hd l;
		if(r == root || d.nodes[r].kind == Dom->Document && hostof(f, r) == 0)	# (a shadow root: its host, below)
			return whole(d, s, env, "the root changed");
		if(d.nodes[r].kind != Dom->Element) {
			if((h := hostof(f, r)) == 0)
				continue;
			r = h;	# a shadow root's children: its host's
		} else if(f.scope[r] != 1) {
			# a tree whose rules have a :has(): any of it, or its host
			# (:host:has(.a)), may be turned by the change
			for(sl0 := scopes; sl0 != nil; sl0 = tl sl0) {
				(sc, si, nil) := hd sl0;
				if(sc == f.scope[r]) {
					if(si != nil && si.hashas && (h := hostof(f, sc)) != 0)
						r = h;
					break;
				}
			}
		}
		for(;;) {
			h := 0;
			if(d.nodes[r].name == "slot")
				h = hostof(f, f.scope[r]);
			else if((p := d.nodes[r].parent) != 0 && ishost(f, p))
				h = p;
			if(h == 0 || h == r)
				break;
			r = h;
		}
		if(r == root)
			return whole(d, s, env, "the root changed");
		if(!flatin(f, r, root)) {
			if(r < len prev.st)
				outs = r :: outs;	# not shown: no styles, as compute gives it
			continue;
		}
		roots = r :: roots;
	}
	# less those inside another
	tops: list of int;
	isroot := array[d.n] of {* => byte 0};	# 1, and 2 once among the tops
	for(l = roots; l != nil; l = tl l)
		isroot[hd l] = byte 1;
	for(l = roots; l != nil; l = tl l) {
		r := hd l;
		if(isroot[r] == byte 2)
			continue;
		inside := 0;
		for(o := f.parent[r]; o != 0 && !inside; o = f.parent[o])
			inside = isroot[o] != byte 0;
		if(!inside) {
			tops = r :: tops;
			isroot[r] = byte 2;
		}
	}
	d.changed = nil;
	d.kids = nil;
	d.nchanged = 0;
	lastenv = ref *env;
	setdpr(env);
	c := nextstyles(d, prev, s.idx.counters);
	cqcomp = c;
	(curprops, curfns) = (s.idx.props, s.idx.fns);
	usecounters(s.idx.counters);
	ctx := ref Ctx(16.0*dpr, c.st[root].fontsize, 19.2*dpr, env, 0, nil, 400, 0, 1.0, 0, c.st[root]);
	share := array[Nshare] of list of (string, ref Shared);
	filters := m.filt;
	for(; outs != nil; outs = tl outs)
		clearall(d, f, c, hd outs);
	for(; tops != nil; tops = tl tops) {
		r := hd tops;
		fp := f.parent[r];
		if(fp != 0 && d.nodes[fp].kind != Dom->Element)
			fp = 0;
		# none of it styled, as compute leaves what it does not reach
		# (what is no longer assigned to a slot, a slot's fallback once
		# something is; a new host's children, by the document's tree)
		unstyle(d, c, r, r);
		clearall(d, f, c, r);
		if(fp == 0 || c.st[fp] == nil || c.st[fp].display == Dnone)
			continue;	# inside display: none
		n := r;
		while(n != 0) {
			nd := d.nodes[n];
			skip := 0;
			if(nd.kind == Dom->Element) {
				p := parentel(d, n);
				pp := f.parent[n];
				if(pp != 0 && d.nodes[pp].kind != Dom->Element)
					pp = 0;
				idx := s.idx;
				sh := share;
				(m.host, m.sroot) = (0, 0);
				if(f.scope[n] != 1) {
					for(sl := scopes; sl != nil; sl = tl sl)
						if((hd sl).t0 == f.scope[n]) {
							(nil, idx, sh) = hd sl;
							break;
						}
					m.sroot = f.scope[n];
					for(rl := f.roots; rl != nil; rl = tl rl)
						if((hd rl).t1 == m.sroot)
							m.host = (hd rl).t0;
				}
				extra := hostrules(m, f, scopes, n);
				for(sl2 := slottedrules(m, f, scopes, n); sl2 != nil; sl2 = tl sl2)
					extra = hd sl2 :: extra;
				for(sl2 = partrules(m, f, scopes, s.idx, n); sl2 != nil; sl2 = tl sl2)
					extra = hd sl2 :: extra;
				animtrees = treesof(f, scopes, s.idx, n);
				keepold(c, n);
				(c.before[n], c.after[n], c.marker[n], c.firstletter[n], c.firstline[n], c.placeholder[n], c.scrollmarker[n], c.smgroup[n]) = (nil, nil, nil, nil, nil, nil, nil, nil);
				c.sbutton[n] = nil;
				c.colmarker[n] = nil;
				ps: ref St;
				if(pp != 0)
					ps = kidparent(d, c, pp, n);
				if(pp != 0 && ps == nil)
					skip = 1;	# inside display: none
				else {
					pf: array of int;
					if(p != 0) {
						if(filters[p] == nil) {
							filters[p] = filterchain(m, d, p);
							m.used = p :: m.used;
						}
						pf = filters[p];
					}
					(docsib, sibnode) = (d, n);
					if(extra != nil)
						sh = array[Nshare] of list of (string, ref Shared);	# (not shared: it has its own)
					st := styleof(m, idx, n, ps, ctx, c, sh, pf, extra);
					if(nd.first != 0) {
						filters[n] = childfilter(m, n, pf);
						m.used = n :: m.used;
					}
					c.st[n] = st;
					if(st.display == Dnone)
						skip = 1;
				}
			}
			if(skip || nd.kind != Dom->Element)
				n = flatnextskip(f, n, r);
			else
				n = flatnext(f, n, r);
		}
	}
	(docsib, sibnode) = (nil, 0);
	schemedark = -1;
	mdone(m);
	return c;
}

# whether element a's styles (its own and its pseudo-elements') come out
# other than prev has them, its ancestors' as prev has them
styleagain(d: ref Doc, s: ref Styles, f: ref Dom->Flat, scopes: list of (int, ref Index, array of list of (string, ref Shared)),
	m: ref M, a: int, c: ref Computed, ctx: ref Ctx, prev: ref Computed): int
{
	p := parentel(d, a);
	pp := p;
	idx := s.idx;
	extra: list of ref Entry;
	animtrees = nil;
	if(f != nil) {
		pp = f.parent[a];
		if(pp != 0 && d.nodes[pp].kind != Dom->Element)
			pp = 0;
		(m.host, m.sroot) = (0, 0);
		if(f.scope[a] != 1) {
			for(sl := scopes; sl != nil; sl = tl sl)
				if((hd sl).t0 == f.scope[a]) {
					(nil, idx, nil) = hd sl;
					break;
				}
			m.sroot = f.scope[a];
			m.host = hostof(f, m.sroot);
		}
		extra = hostrules(m, f, scopes, a);
		for(sl2 := slottedrules(m, f, scopes, a); sl2 != nil; sl2 = tl sl2)
			extra = hd sl2 :: extra;
		for(sl2 = partrules(m, f, scopes, s.idx, a); sl2 != nil; sl2 = tl sl2)
			extra = hd sl2 :: extra;
		animtrees = treesof(f, scopes, s.idx, a);
	}
	ps: ref St;
	if(pp != 0) {
		ps = prev.st[pp];
		if(ps == nil)
			return 0;	# inside display: none
	}
	pf: array of int;
	if(p != 0)
		pf = filterchain(m, d, p);
	(docsib, sibnode) = (d, a);
	st := styleof(m, idx, a, ps, ctx, c, array[Nshare] of list of (string, ref Shared), pf, extra);
	(docsib, sibnode) = (nil, 0);
	return differ(st, prev.st[a]) || differ(c.before[a], prev.before[a]) || differ(c.after[a], prev.after[a]) ||
		differ(c.marker[a], prev.marker[a]) || differ(c.scrollmarker[a], prev.scrollmarker[a]) || differ(c.smgroup[a], prev.smgroup[a]) || differsb(c.sbutton[a], prev.sbutton[a]) || differsb(c.colmarker[a], prev.colmarker[a]) ||
		differ(c.dcontent[a], prev.dcontent[a]) || differ(c.dbefore[a], prev.dbefore[a]) || differ(c.dafter[a], prev.dafter[a]) ||
		differ(c.dfline[a], prev.dfline[a]) || differ(c.dfletter[a], prev.dfletter[a]);
}

# whether st's colour pn is by its color
ofcolor(st: ref St, pn: string): int
{
	k := -1;	# (these have it resolved, and what they were beside it)
	case pn {
	"border-top-color" =>	k = 4;
	"border-right-color" =>	k = 5;
	"border-bottom-color" =>	k = 6;
	"border-left-color" =>	k = 7;
	"outline-color" =>	k = 8;
	"text-decoration-color" =>	k = 9;
	}
	if(k >= 0 && st.bkeep != nil && st.bkeep[k] == Ccurrent)
		return 1;
	o := ref *st;
	o.color = st.color ^ int 16r01010100;
	o.exact = nil;
	i := ref *o;
	i.color = st.color;
	return textof(o, pn) != textof(i, pn);
}

# whether nm is another name for a property by the writing mode's sides
flowrelative(nm: string): int
{
	for(i := 0; i < len nm; i++)
		if((i == 0 || nm[i-1] == '-') && (prefix(nm[i:], "block") || prefix(nm[i:], "inline")))
			return 1;
	return 0;
}

otherexact(a, b: list of (string, ref Pcol)): int
{
	if(a == b)
		return 0;
	if(len a != len b)
		return 1;
	for(; a != nil; a = tl a) {
		(nm, p) := hd a;
		for(l := b; l != nil && (hd l).t0 != nm; l = tl l)
			;
		if(l == nil || exacttext((hd l).t1) != exacttext(p))
			return 1;
	}
	return 0;
}

differ(a, b: ref St): int
{
	if(a == b)
		return 0;
	if(a == nil || b == nil)
		return 1;
	return othernums(a, b) || a.base != b.base || a.kwsizes != b.kwsizes || a.noanchor != b.noanchor || otherlen(a.vasaid, b.vasaid) || otherexact(a.exact, b.exact) || a.picker != b.picker && differ(a.picker, b.picker) || a.pickshut != b.pickshut && differ(a.pickshut, b.pickshut) ||
		a.pickicon != b.pickicon && differ(a.pickicon, b.pickicon) || a.pickpse != b.pickpse && differsb(a.pickpse, b.pickpse) || dump(a) != dump(b);
}

# whether a and b differ in a number or a name that dump does not show
othernums(a, b: ref St): int
{
	if((a.kept != nil || b.kept != nil) && !samekept(a.kept, b.kept))
		return 1;
	return a.clear != b.clear || a.borderbox != b.borderbox || a.aspect != b.aspect || a.bst != b.bst || a.bsr != b.bsr ||
		a.bsb != b.bsb || a.bsl != b.bsl || a.bct != b.bct || a.bcr != b.bcr || a.bcb != b.bcb ||
		a.bcl != b.bcl || a.z != b.z || a.zauto != b.zauto || a.overflowx != b.overflowx || a.overflowy != b.overflowy ||
		a.outlinew != b.outlinew || a.outlines != b.outlines || a.outlinec != b.outlinec || a.outlineoff != b.outlineoff || a.smallcaps != b.smallcaps ||
		a.alignlast != b.alignlast || a.transform != b.transform || a.letterspacing != b.letterspacing || a.lsabs != b.lsabs || a.lspct != b.lspct ||
		a.wordspacing != b.wordspacing || a.wsabs != b.wsabs || a.wspct != b.wspct || a.breakall != b.breakall || a.keepall != b.keepall ||
		a.anywhere != b.anywhere || a.ellipsis != b.ellipsis || a.decoration != b.decoration || a.decorationcolor != b.decorationcolor || a.decorationstyle != b.decorationstyle ||
		a.valign != b.valign || a.dirrtl != b.dirrtl || a.tabsize != b.tabsize || a.liststyle != b.liststyle || a.listinside != b.listinside ||
		a.listglyph != b.listglyph || a.flexwrap != b.flexwrap || a.justifycontent != b.justifycontent || a.alignitems != b.alignitems || a.alignself != b.alignself ||
		a.aligncontent != b.aligncontent || a.justifyitems != b.justifyitems || a.justifyself != b.justifyself || a.order != b.order || a.autoflow != b.autoflow ||
		a.gridarea != b.gridarea || a.tablefixed != b.tablefixed || a.collapse != b.collapse || a.spacingx != b.spacingx || a.spacingy != b.spacingy ||
		a.captionbottom != b.captionbottom || a.hideempty != b.hideempty || a.colcount != b.colcount || a.colspan != b.colspan || a.ruleover != b.ruleover ||
		a.objectfit != b.objectfit || a.cursor != b.cursor || a.pointer != b.pointer || a.usersel != b.usersel || a.appearance != b.appearance || a.accent != b.accent ||
		a.caret != b.caret || a.nokern != b.nokern || a.unicodebidi != b.unicodebidi || a.safe != b.safe || a.wasinline != b.wasinline ||
		a.lanesdir != b.lanesdir || a.lanespack != b.lanespack || a.subcols != b.subcols || a.subrows != b.subrows || a.contain != b.contain ||
		a.aspectauto != b.aspectauto || a.lbmode != b.lbmode || a.wst != b.wst || a.margintrim != b.margintrim || a.hyphens != b.hyphens ||
		a.hyphenchar != b.hyphenchar || a.textjustify != b.textjustify || a.hangpunct != b.hangpunct || a.textautospace != b.textautospace || a.trimspace != b.trimspace || a.textwrap != b.textwrap ||
		a.svgfill != b.svgfill || a.svgstroke != b.svgstroke || a.dark != b.dark || a.stretch != b.stretch || a.slant != b.slant ||
		a.synth != b.synth || a.ctx != b.ctx || a.imgorient != b.imgorient || a.cqtype != b.cqtype || a.langover != b.langover ||
		a.uamargin != b.uamargin || a.clamp != b.clamp || a.wbox != b.wbox || a.ellipsistext != b.ellipsistext || a.clipmargin != b.clipmargin ||
		a.clipbox != b.clipbox || a.fskw != b.fskw || a.wstrim != b.wstrim || a.flexlines != b.flexlines || a.flexbalance != b.flexbalance ||
		a.runin != b.runin || a.inlineli != b.inlineli || a.bellipsis != b.bellipsis || a.wrapavoid != b.wrapavoid || a.indenteach != b.indenteach ||
		a.fsadjkind != b.fsadjkind || a.fsadj != b.fsadj || a.framesizing != b.framesizing || a.smgroup != b.smgroup || a.smtabs != b.smtabs || a.wmode != b.wmode ||
		a.torient != b.torient || a.xposed != b.xposed || a.colfill != b.colfill || a.stgroup != b.stgroup || a.fitmode != b.fitmode ||
		a.fitmethod != b.fitmethod || a.fitlimit != b.fitlimit || a.noopsz != b.noopsz || a.brkavoid != b.brkavoid || a.brkcol != b.brkcol ||
		a.tgalign != b.tgalign || a.toplayer != b.toplayer || a.mathdepth != b.mathdepth || a.mathcompact != b.mathcompact || a.mathcramped != b.mathcramped || a.blend != b.blend ||
		a.fontpalette != b.fontpalette || a.snaptype != b.snaptype || a.snapalign != b.snapalign || a.snapstop != b.snapstop || a.initarget != b.initarget || a.cvis != b.cvis || a.colsnap != b.colsnap ||
		a.authored != b.authored || a.tform != b.tform || a.tbox != b.tbox || a.toz != b.toz || a.persp != b.persp ||
		a.shapethresh != b.shapethresh || a.orphans != b.orphans || a.widows != b.widows || a.colwrap != b.colwrap || a.fixedin != b.fixedin ||
		a.tcombine != b.tcombine || a.ruby != b.ruby || a.rubyp != b.rubyp || a.ilsize != b.ilsize || a.ilsink != b.ilsink ||
		a.tbtrim != b.tbtrim || a.tbedge != b.tbedge || a.hlpair != b.hlpair || a.cset != b.cset || a.caretshape != b.caretshape || a.carett != b.carett ||
		a.imgrend != b.imgrend || a.zoom != b.zoom || a.zoomown != b.zoomown || a.flog != b.flog || a.unsafe != b.unsafe ||
		a.posanchor != b.posanchor || a.posarea != b.posarea || a.posvis != b.posvis || a.tryord != b.tryord || a.cqkinds != b.cqkinds ||
		a.sbwidth != b.sbwidth ||
		otherlen(a.minwidth, b.minwidth) || otherlen(a.minheight, b.minheight) || otherlen(a.maxwidth, b.maxwidth) || otherlen(a.maxheight, b.maxheight) || otherlen(a.rtl, b.rtl) ||
		otherlen(a.rtr, b.rtr) || otherlen(a.rbr, b.rbr) || otherlen(a.rbl, b.rbl) || otherlen(a.top, b.top) || otherlen(a.right, b.right) ||
		otherlen(a.bottom, b.bottom) || otherlen(a.left, b.left) || otherlen(a.indent, b.indent) || otherlen(a.valignlen, b.valignlen) || otherlen(a.rowgap, b.rowgap) ||
		otherlen(a.colgap, b.colgap) || otherlen(a.colwidth, b.colwidth) || otherlen(a.tox, b.tox) || otherlen(a.toy, b.toy) || otherlen(a.tolerance, b.tolerance) ||
		a.cisauto != b.cisauto || otherlen(a.cisw, b.cisw) || otherlen(a.cish, b.cish) || otherlen(a.objx, b.objx) || otherlen(a.objy, b.objy) || otherlen(a.perspx, b.perspx) ||
		otherlen(a.perspy, b.perspy) || otherlen(a.shapemargin, b.shapemargin) || otherlen(a.colheight, b.colheight) ||
		a.motion != b.motion || a.page != b.page || !samenums(a.sbcolor, b.sbcolor) || !samenums(a.smargin, b.smargin) || len a.shadows != len b.shadows || len a.bg != len b.bg ||
		len a.filter != len b.filter || len a.tfs != len b.tfs || (a.clip == nil) != (b.clip == nil);
}

otherlen(a, b: Len): int
{
	return a.kind != b.kind || a.px != b.px || a.pct != b.pct;
}

samenums(a, b: array of int): int
{
	if(len a != len b)
		return 0;
	for(i := 0; i < len a; i++)
		if(a[i] != b[i])
			return 0;
	return 1;
}

# the filter of p's children: its ancestors' in its own tree, root down
filterchain(m: ref M, d: ref Doc, p: int): array of int
{
	chain: list of int;
	for(a := p; a != 0; a = parentel(d, a))
		chain = a :: chain;
	f: array of int;
	for(; chain != nil; chain = tl chain)
		f = childfilter(m, hd chain, f);
	return f;
}

ishost(f: ref Dom->Flat, n: int): int
{
	for(l := f.roots; l != nil; l = tl l)
		if((hd l).t0 == n)
			return 1;
	return 0;
}

hostof(f: ref Dom->Flat, sroot: int): int
{
	for(l := f.roots; l != nil; l = tl l)
		if((hd l).t1 == sroot)
			return (hd l).t0;
	return 0;
}

# whether n is in the flat tree under top
flatin(f: ref Dom->Flat, n, top: int): int
{
	for(; n != 0; n = f.parent[n])
		if(n == top)
			return 1;
	return 0;
}

# whether a is n's ancestor in the flat tree
flatancestor(f: ref Dom->Flat, a, n: int): int
{
	for(n = f.parent[n]; n != 0; n = f.parent[n])
		if(n == a)
			return 1;
	return 0;
}

# r and everything under it unstyled: its light tree, and the shadow
# trees of the hosts in it
clearall(d: ref Doc, f: ref Dom->Flat, c: ref Computed, r: int)
{
	for(k := r; k != 0; k = next(d, k, r)) {
		if(k < len c.st)
			keepold(c, k);
		if(k < len c.st)
			(c.st[k], c.before[k], c.after[k], c.marker[k], c.firstletter[k], c.firstline[k], c.placeholder[k], c.scrollmarker[k], c.smgroup[k]) = (nil, nil, nil, nil, nil, nil, nil, nil, nil);
			c.sbutton[k] = nil;
			c.colmarker[k] = nil;
		for(l := f.roots; l != nil; l = tl l)
			if((hd l).t0 == k && (hd l).t1 != r)
				clearall(d, f, c, (hd l).t1);
	}
}

# restyle's answer when it cannot restyle less: all, and (for a test,
# /env/stylecheck) why
stylecheck := 0;	# /env/stylecheck, read at init (a page's realm, which restyles, has no /env)

whole(d: ref Doc, s: ref Styles, env: ref Env, why: string): ref Computed
{
	if(stylecheck)
		sys->fprint(sys->fildes(2), "style: restyled all: %s\n", why);
	return compute(d, s, env);
}

# whether n can be the element of one of idx's :has()
hasanchor(m: ref M, idx: ref Index, n: int): int
{
	for(l := idx.hasanchors; l != nil; l = tl l)
		if(compound(m, hd l, n))
			return 1;
	return 0;
}

grow(a: array of ref St, n: int): array of ref St
{
	b := array[n] of ref St;
	if(len a > n)
		b[0:] = a[0:n];
	else
		b[0:] = a;
	return b;
}

# n is in the document's tree, not a node taken out of it
inthetree(d: ref Doc, n: int): int
{
	for(; n != 0; n = d.nodes[n].parent)
		if(d.nodes[n].kind == Dom->Document)
			return n == 1;
	return 0;
}

isancestor(d: ref Doc, a, n: int): int
{
	for(n = d.nodes[n].parent; n != 0; n = d.nodes[n].parent)
		if(n == a)
			return 1;
	return 0;
}

# n and what is under it have no styles (as in display: none)
unstyle(d: ref Doc, c: ref Computed, n, top: int)
{
	while(n != 0) {
		if(n < len c.st)
			keepold(c, n);
		if(n < len c.st)
			(c.st[n], c.before[n], c.after[n], c.marker[n], c.firstletter[n], c.firstline[n], c.placeholder[n], c.scrollmarker[n], c.smgroup[n]) = (nil, nil, nil, nil, nil, nil, nil, nil, nil);
			c.sbutton[n] = nil;
			c.colmarker[n] = nil;
		n = next(d, n, top);
	}
}

# One element's computed style, as compute would give it, from its
# ancestors' alone: a script asking for one after changing the document
# (getComputedStyle) need not wait for the whole document's (Apple's
# home page: 155 asked, 55 ms each).  nil inside display: none.  With
# shadow trees (rules and inheritance by the flat tree), the whole.
Maxinstance: con 64;

samefamily(a, b: list of string): int
{
	for(; a != nil && b != nil && hd a == hd b; (a, b) = (tl a, tl b))
		;
	return a == nil && b == nil;
}

instance(d: ref Doc, s: ref Styles, env: ref Env, c0: ref Computed, t: int, up: ref St, use: int): ref Computed
{
	if(env == nil || s.idx == nil || !sameenv(s.idx.env, env) || up == nil || d.shadows != nil || c0 == nil)
		return nil;
	l := t :: nil;
	k := 0;
	for(n := next(d, t, t); n != 0; n = next(d, n, t))
		if(d.nodes[n].kind == Dom->Element) {
			l = n :: l;
			if(++k > Maxinstance)
				return nil;
		}
	usehover = env != nil && env.hover == use;
	aloneuse = use;
	(m0, m) := (matcher(d, env), matcher(d, env));
	m.cuetop = t;
	any := array[Nbloom/32] of {* => ~0};	# (no ancestor ruled out by it)
	same := 1;
	for(x := l; x != nil && same; x = tl x) {
		a := matchedof(m0, s.idx, hd x, any);
		alone = t;
		b := matchedof(m, s.idx, hd x, any);
		alone = 0;
		for(; a != nil && b != nil && hd a == hd b; (a, b) = (tl a, tl b))
			;
		same = a == nil && b == nil;
	}
	# (its letters are drawn at the size it has here, inherited or part
	# of the way through an animation: use-element-animations)
	if(same && (q := parentel(d, t)) != 0 && q < len c0.st && (ps := c0.st[q]) != nil &&
	   (ps.fontsize != up.fontsize || ps.weight != up.weight || ps.fontstyle != up.fontstyle || !samefamily(ps.family, up.family)))
		for(x = l; x != nil && same; x = tl x)
			same = d.nodes[hd x].name != "text";
	if(same)
		return nil;
	lastenv = ref *env;
	setdpr(env);
	c := ref Computed(grow(c0.st, d.n), array[d.n] of ref St, array[d.n] of ref St, array[d.n] of ref St, array[d.n] of ref St, array[d.n] of ref St, array[d.n] of ref St, array[d.n] of ref St, array[d.n] of ref St, array[d.n] of ref St, array[d.n] of ref St, array[d.n] of ref St, array[d.n] of array of ref St, array[d.n] of ref St, array[d.n] of ref St, array[d.n] of array of ref St, c0.counters, nil);
	cqcomp = c;
	(curprops, curfns) = (s.idx.props, s.idx.fns);
	usecounters(s.idx.counters);
	root := c0.st[d.root()];
	ctx := ref Ctx(16.0*dpr, root.fontsize, 19.2*dpr, env, 0, nil, 400, 0, 1.0, 0, root);
	share := array[Nshare] of list of (string, ref Shared);
	alone = t;
	{
		for(n = t; n != 0; ) {
			skip := 0;
			if(d.nodes[n].kind == Dom->Element) {
				ps := up;
				if(n != t)
					ps = c.st[parentel(d, n)];
				(docsib, sibnode) = (d, n);
				c.st[n] = styleof(m, s.idx, n, ps, ctx, c, share, any, nil);
				if(c.st[n].display == Dnone) {
					for(k = d.nodes[n].first; k != 0; k = d.nodes[k].next)
						unstyle(d, c, k, k);
					skip = 1;
				}
			}
			if(skip)
				n = nextskip(d, n, t);
			else
				n = next(d, n, t);
		}
	} exception {
	"*" =>
		c = nil;
	}
	alone = 0;
	(docsib, sibnode) = (nil, 0);
	schemedark = -1;
	return c;
}

element(d: ref Doc, s: ref Styles, env: ref Env, n: int): ref St
{
	return elementin(d, s, env, n, 0);
}

# the same whether or not it is in something not shown (getComputedStyle)
unshown(d: ref Doc, s: ref Styles, env: ref Env, n: int): ref St
{
	return elementin(d, s, env, n, 1);
}

elementin(d: ref Doc, s: ref Styles, env: ref Env, n: int, any: int): ref St
{
	if(sys == nil)
		init();
	if(env == nil)
		env = ref Env(1024, 768, 1.0, 0, 0, 0, 0, 0, 0, 0, nil, 0, 0);
	if(n <= 0 || n >= d.n || d.nodes[n].kind != Dom->Element)
		return nil;
	if(!any && dom->flat(d) != nil) {
		# (what changed is the page's restyle's to take, not this one's)
		(ch, kids, nch) := (d.changed, d.kids, d.nchanged);
		st := compute(d, s, env).st[n];
		(d.changed, d.kids, d.nchanged) = (ch, kids, nch);
		return st;
	}
	if(s.idx == nil || !sameenv(s.idx.env, env)) {
		s.idx = buildindex(s, env);
		s.idx.env = ref *env;
	}
	lastenv = ref *env;
	setdpr(env);
	metadark = metascheme(d, env);	# (a <meta> put in since the page was last styled)
	root := d.root();
	f := dom->flat(d);
	chain: list of int;
	for(p := n; p != 0; ) {
		chain = p :: chain;
		q := parentel(d, p);
		if(f != nil && f.parent[p] != 0)
			q = f.parent[p];	# (its slot, or its shadow tree's host)
		else if(f != nil && p != root)
			return nil;	# in no slot, or a slot's own with something in it: no part of what is shown
		p = q;
		if(p != 0 && d.nodes[p].kind != Dom->Element)
			p = 0;
	}
	if(chain == nil || hd chain != root)
		return nil;	# not in the document's tree
	c := spare;
	spare = nil;
	if(c == nil || len c.st < d.n) {
		k := room(d.n);
		c = ref Computed(array[k] of ref St, array[k] of ref St, array[k] of ref St, array[k] of ref St, array[k] of ref St, array[k] of ref St, array[k] of ref St, array[k] of ref St, array[k] of ref St, array[k] of ref St, array[k] of ref St, array[k] of ref St, array[k] of array of ref St, array[k] of ref St, array[k] of ref St, array[k] of array of ref St, nil, nil);
	}
	c.counters = s.idx.counters;
	cqcomp = c;
	(curprops, curfns) = (s.idx.props, s.idx.fns);
	usecounters(s.idx.counters);
	m := matcher(d, env);
	ctx := ref Ctx(16.0*dpr, 16.0*dpr, 19.2*dpr, env, 0, nil, 400, 0, 1.0, 0, nil);
	share := array[Nshare] of list of (string, ref Shared);
	m.flat = f;
	path := chain;
	scopes: Scopes;
	if(f != nil)
		scopes = scopeindexes(d, f, s, env);
	animtrees = nil;
	ps: ref St;
	pf: array of int;
	st: ref St;
	for(; chain != nil; chain = tl chain) {
		k := hd chain;
		(idx, sh) := (s.idx, share);
		extra: list of ref Entry;
		if(f != nil) {
			(idx, sh, extra) = treerules(m, f, scopes, idx, sh, k);
			if(extra != nil)
				sh = array[Nshare] of list of (string, ref Shared);
			pf = filterchain(m, d, parentel(d, k));	# (its ancestors' in its own tree)
		}
		(docsib, sibnode) = (d, k);
		(askpar, askwas) = (ps, askval);
		st = styleof(m, idx, k, ps, ctx, c, sh, pf, extra);
		c.st[k] = st;
		if(k == root) {
			ctx.rootfs = st.fontsize;
			ctx.root = st;
		}
		if(st.display == Dnone && k != n && !any) {
			st = nil;
			break;
		}
		if(f == nil)
			pf = childfilter(m, k, pf);
		ps = st;
		if(tl chain != nil)
			ps = kidparent(d, c, k, hd tl chain);	# (details-pseudo-elements-006)
	}
	for(; path != nil; path = tl path)
		wipestyles(c, hd path);
	c.counters = nil;
	spare = c;
	mdone(m);
	(docsib, sibnode) = (nil, 0);
	schemedark = -1;
	return st;
}

# the next node in the flat tree after n, inside top (or skipping what is
# under n)
flatnext(f: ref Dom->Flat, n, top: int): int
{
	if(f.first[n] != 0)
		return f.first[n];
	return flatnextskip(f, n, top);
}

flatnextskip(f: ref Dom->Flat, n, top: int): int
{
	while(n != top && n != 0) {
		if(f.next[n] != 0)
			return f.next[n];
		n = f.parent[n];
	}
	return 0;
}

# the rules of n's shadow tree, if it is a host, that are about it (:host,
# :host(...)): below the document's author rules whatever their
# specificity, as an inner tree's are (CSS Cascade 5 §6.1, context)
Thost: con Thints - 1;

# its layers kept in order below Thost, for revert-layer (revert-layer-013)
hosttier(t: int): int
{
	t = Thost - 40 + (t - Tauthor);
	if(t > Thost)
		t = Thost;
	return t;
}

hostrules(m: ref M, f: ref Dom->Flat, scopes: list of (int, ref Index, array of list of (string, ref Shared)), n: int): list of ref Entry
{
	usescope(f, scopes, n);
	trydecls = nil;
	root := 0;
	for(rl := f.roots; rl != nil; rl = tl rl)
		if((hd rl).t0 == n)
			root = (hd rl).t1;
	if(root == 0)
		return nil;
	idx: ref Index;
	for(sl := scopes; sl != nil; sl = tl sl)
		if((hd sl).t0 == root)
			idx = (hd sl).t1;
	if(idx == nil)
		return nil;
	(h, r) := (m.host, m.sroot);
	(m.host, m.sroot) = (n, root);
	l: list of ref Entry;
	for(el := idx.other; el != nil; el = tl el) {
		e := hd el;
		last := e.sel.parts[len e.sel.parts - 1];
		if((nameshost(last) || e.scope != nil && namesscope(last)) && (ne := applies(m, e, n, n)) != nil) {	# (the host may be an @scope's root)
			ne = ref *ne;
			if(ne.tier >= Tauthor)
				ne.tier = hosttier(ne.tier);
			tryfrom(ne, idx);
			l = ne :: l;
		}
	}
	(m.host, m.sroot) = (h, r);
	return l;
}

# the position-try-fallbacks that :host and ::slotted() rules give the
# element, each with the rules of the tree it is from: whose
# @position-try it names
trydecls: list of (ref Decl, ref Index);
tryfrom(e: ref Entry, idx: ref Index)
{
	for(k := 0; k < len e.decls; k++)
		if(prefix(e.decls[k].name, "position-try"))
			trydecls = (e.decls[k], idx) :: trydecls;
}

# @position-try nm as st's position-try-fallbacks means it: of the tree
# its declaration is in, or the nearest around that (CSS Scoping 1 �3.5)
tryrule(nm: string, mds: list of ref Md, nmd: int, idx: ref Index): (int, array of ref Decl)
{
	trees := animtrees;
	if(trees == nil)
		trees = idx :: nil;
	by: ref Decl;
	if(trydecls != nil || tl trees != nil) {
		smd := sortmd(mds, nmd);
		for(k := len smd - 1; k >= 0 && by == nil; k--)
			if(smd[k].decl.name == "position-try-fallbacks" || smd[k].decl.name == "position-try")
				by = smd[k].decl;
	}
	if(by != nil) {
		for(tl0 := trydecls; tl0 != nil; tl0 = tl tl0)
			if((hd tl0).t0 == by) {
				trees = (hd tl0).t1 :: trees;
				break;
			}
		if(tl0 == nil)
			trees = partstree(by, trees);
	}
	for(; trees != nil; trees = tl trees)
		for(l := (hd trees).tryrules; l != nil; l = tl l)
			if((hd l).t0 == nm)
				return (1, (hd l).t1);
	return (0, nil);
}

# trees from the one whose ::part() rule has by, all of them if none has
partstree(by: ref Decl, trees: list of ref Index): list of ref Index
{
	for(l := trees; l != nil; l = tl l)
		for(el := (hd l).parts; el != nil; el = tl el)
			for(k := 0; k < len (hd el).decls; k++)
				if((hd el).decls[k] == by)
					return l;
	return trees;
}

# the ::slotted rules of the shadow tree whose host n is a light child of,
# about n: as :host rules, below the document's
slottedrules(m: ref M, f: ref Dom->Flat, scopes: list of (int, ref Index, array of list of (string, ref Shared)), n: int): list of ref Entry
{
	l: list of ref Entry;
	for(q := n; q != 0 && f.parent[q] != 0 && f.parent[q] != m.d.nodes[q].parent; q = f.parent[q]) {
		if(q != n && m.d.nodes[q].name != "slot")
			break;
		l = slottedrules1(m, f, scopes, n, q, l);
	}
	return l;
}

slottedrules1(m: ref M, f: ref Dom->Flat, scopes: list of (int, ref Index, array of list of (string, ref Shared)), n, q: int, l: list of ref Entry): list of ref Entry
{
	host := m.d.nodes[q].parent;
	if(host == 0)
		return l;
	root := 0;
	for(rl := f.roots; rl != nil; rl = tl rl)
		if((hd rl).t0 == host)
			root = (hd rl).t1;
	if(root == 0)
		return l;	# (not a shadow host, or n is in no slot)
	idx: ref Index;
	for(sl := scopes; sl != nil; sl = tl sl)
		if((hd sl).t0 == root)
			idx = (hd sl).t1;
	if(idx == nil)
		return l;
	(h, r) := (m.host, m.sroot);
	(m.host, m.sroot) = (host, root);
	for(cl := candidates(m, idx, n); cl != nil; cl = tl cl) {
		e := hd cl;
		k := len e.sel.combs - 1;
		if(k < 1 || e.sel.combs[k] != 'S')
			continue;
		if((ne := applies(m, e, n, f.parent[n])) != nil) {
			ne = ref *ne;
			if(ne.tier >= Tauthor)
				ne.tier = hosttier(ne.tier);
			tryfrom(ne, idx);
			l = ne :: l;
		}
	}
	(m.host, m.sroot) = (h, r);
	return l;
}

# the ::part() rules about n, an element of a shadow tree with a part
# attribute (CSS Shadow Parts): those of the tree its host is in, and,
# for the names each host passes on (exportparts), of the trees outside
# that.  An outer tree's win over an inner one's and over n's own style
# attribute, its !important ones losing to theirs (Cascade 5 �6.1).
# a control the page gives no background or border of its own is drawn
# as the browser draws one, whatever an animation or transition of them
# is at (UI 4 �7.2: those are of no author's; appearance-animation-002)
nativeback(st, ua: ref St, d: ref Doc, n: int)
{
	if(st.authored || !st.appearance || !formcontrol(d.nodes[n]))
		return;
	st.bgcolor = ua.bgcolor;
	(st.bct, st.bcr, st.bcb, st.bcl) = (ua.bct, ua.bcr, ua.bcb, ua.bcl);
}

Tpart: con 300;	# (+ 30 for each tree further out)
parthost := 0;	# while partrules matches: the host the names are at
partnames: list of string;
tlmark: string;	# what a timeline's name is marked with: \u0002 where a shadow tree's own rule has it of its host or what is slotted, \u0003 where a ::part() rule has it
partscopes: array of string;	# csscope as the trees partrules went out to have it, the nearest first

partrules(m: ref M, f: ref Dom->Flat, scopes: list of (int, ref Index, array of list of (string, ref Shared)), didx: ref Index, n: int): list of ref Entry
{
	partscopes = nil;
	if(f.scope[n] == 1)
		return nil;
	names := parttokens(m.d.attr(n, "part"));
	if(names == nil)
		return nil;
	(h, r) := (m.host, m.sroot);
	l: list of ref Entry;
	root := f.scope[n];
	host := hostof(f, root);
	# :host::part() in the tree's own sheet
	(m.host, m.sroot) = (host, root);
	l = partsof(m, scopeidx(scopes, didx, root), n, host, names, -1, l);
	(cs, ps) := (csscope, array[16] of {* => ""});
	for(level := 0; host != 0 && names != nil && level < 16; level++) {
		tree := f.scope[host];
		if(cs != "") {
			usescope(f, scopes, host);
			ps[level] = csscope;
		}
		(m.host, m.sroot) = (0, 0);
		if(tree != 1)
			(m.host, m.sroot) = (hostof(f, tree), tree);
		l = partsof(m, scopeidx(scopes, didx, tree), n, host, names, level, l);
		if(tree == 1)
			break;
		names = exported(names, m.d.attr(host, "exportparts"));
		host = hostof(f, tree);
	}
	(m.host, m.sroot) = (h, r);
	if(cs != "")
		partscopes = ps;
	csscope = cs;
	return l;
}

scopeidx(scopes: list of (int, ref Index, array of list of (string, ref Shared)), didx: ref Index, root: int): ref Index
{
	if(root == 1)
		return didx;
	for(; scopes != nil; scopes = tl scopes)
		if((hd scopes).t0 == root)
			return (hd scopes).t1;
	return nil;
}

partsof(m: ref M, idx: ref Index, n, host: int, names: list of string, level: int, l: list of ref Entry): list of ref Entry
{
	if(idx == nil || idx.parts == nil)
		return l;
	(oh, on) := (parthost, partnames);
	(parthost, partnames) = (host, names);
	for(el := idx.parts; el != nil; el = tl el) {
		if((ne := applies(m, hd el, n, host)) == nil)
			continue;
		if(level >= 0 && ne.tier >= Tauthor) {
			ne = ref *ne;
			t := ne.tier - Tauthor;
			if(t > 29)
				t = 29;
			ne.tier = Tpart + 30*level + t;
			if(ne.tier > 398)
				ne.tier = 398;
		}
		l = ne :: l;
	}
	(parthost, partnames) = (oh, on);
	return l;
}

parttokens(s: string): list of string
{
	if(s == nil)
		return nil;
	(nil, l) := sys->tokenize(s, " \t\n\r\f");
	return l;
}

# the names a host's exportparts gives those of its tree: "a, b: c"
exported(names: list of string, s: string): list of string
{
	r: list of string;
	(nil, l) := sys->tokenize(s, ",");
	for(; l != nil; l = tl l) {
		(k, w) := sys->tokenize(hd l, ": \t\n\r\f");
		if(k < 1 || k > 2)
			continue;
		as := hd w;
		if(k == 2)
			as = hd tl w;
		for(nl := names; nl != nil; nl = tl nl)
			if(hd nl == hd w) {
				r = as :: r;
				break;
			}
	}
	return r;
}

# e, if its rule is one of n's, else nil; one under @scope a copy that
# says how near the scope's root is.  start is the element whose place
# decides which scopes n is in: n, or the element its pseudo-element
# (::slotted(), ::part()) hangs on.
applies(m: ref M, e: ref Entry, n, start: int): ref Entry
{
	if(e.scope == nil) {
		if(matchsel(m, e.sel, n))
			return e;
		return nil;
	}
	os := m.scope;
	hops := 0;
	rootsknown = nil;
	for(r := start; r != 0; r = parentelm(m, r)) {
		if(scoperoot(m, e.scope, r) && !scopelimit(m, e.scope, r, start)) {
			m.scope = r;
			if(matchsel(m, e.sel, n)) {
				m.scope = os;
				e = ref *e;
				e.prox = hops;
				return e;
			}
		}
		hops++;
	}
	m.scope = os;
	return nil;
}

# whether r is a root of the @scope sc.  For one in two others it is kept
# while one element is asked about: each place its outer's root may be was
# tried for each its own may (ninety deep: for ever)
rootsknown: array of list of (ref Scope, int, int);

scoperoot(m: ref M, sc: ref Scope, r: int): int
{
	if(sc.outer == nil || sc.outer.outer == nil)
		return scoperoot1(m, sc, r);
	if(rootsknown == nil)
		rootsknown = array[256] of list of (ref Scope, int, int);
	h := r & 16rff;
	for(l := rootsknown[h]; l != nil; l = tl l)
		if((hd l).t1 == r && (hd l).t0 == sc)
			return (hd l).t2;
	ok := scoperoot1(m, sc, r);
	if(rootsknown == nil)
		rootsknown = array[256] of list of (ref Scope, int, int);
	rootsknown[h] = (sc, r, ok) :: rootsknown[h];
	return ok;
}

scoperoot1(m: ref M, sc: ref Scope, r: int): int
{
	if(sc.outer == nil) {
		m.scope = 0;
		return isscoperoot(m, sc, r);
	}
	for(o := r; o != 0; o = parentelm(m, o))
		if(scoperoot(m, sc.outer, o) && !scopelimit(m, sc.outer, o, r)) {
			m.scope = o;
			if(isscoperoot(m, sc, r))
				return 1;
		}
	return 0;
}

isscoperoot(m: ref M, sc: ref Scope, r: int): int
{
	if(sc.roots == nil) {
		p := 0;
		if(sc.owner != 0)
			p = m.d.nodes[sc.owner].parent;
		if(p != 0 && m.d.nodes[p].kind == Dom->Element)
			return r == p;
		if(m.sroot != 0)
			return r == m.host;
		return isroot(m.d, r);
	}
	for(i := 0; i < len sc.roots; i++)
		if(sc.roots[i].pseudo == nil && matchsel(m, sc.roots[i], r))
			return 1;
	return 0;
}

# whether n is at or under one of sc's limits below its root r
scopelimit(m: ref M, sc: ref Scope, r, n: int): int
{
	if(sc.limits == nil)
		return 0;
	m.scope = r;
	for(x := n; x != 0; x = parentelm(m, x)) {
		for(i := 0; i < len sc.limits; i++)
			if(sc.limits[i].pseudo == nil && matchsel(m, sc.limits[i], x))
				return 1;
		if(x == r)
			break;
	}
	return 0;
}

# a shadow tree's rules: the user agent's and the user's, and the tree's
# own style sheets (its <style> elements); kept while the sheets' text is
# the same
Scoped: adt {
	root:	int;
	text:	string;
	idx:	ref Index;
	doc:	ref Doc;
};
scoped: list of ref Scoped;

# the sheet of a shadow tree's <style> or <link> c, one linked as an
# @import of it; nil if it is neither, or does not apply
treesheet(d: ref Doc, c: int, env: ref Env): string
{
	nd := d.nodes[c];
	if(nd.kind != Dom->Element || nd.name != "style" && nd.name != "link" || d.hasattr(c, "\u0000off") || nd.name == "link" && d.hasattr(c, "disabled"))
		return nil;
	if((m := d.attr(c, "media")) != nil && !mediamatch(css->tokenize(m), env))
		return nil;
	if(nd.name == "style") {
		t := d.textof(c);
		if(d.policies != nil && !csp->inline(d, "style-src-elem", c, t))
			return nil;
		if(d.hasattr(c, "\u0000css"))	# (as a script has made it: cssrules.js)
			return d.attr(c, "\u0000css");
		return t;
	}
	rel := " " + lower(d.attr(c, "rel")) + " ";
	href := trimstr(d.attr(c, "href"));
	if(href == "" || index(rel, " stylesheet ", 0) < 0 || index(rel, " alternate ", 0) >= 0)
		return nil;
	if((t := d.attr(c, "\u0000css")) != nil)	# (as a script has made it: cssrules.js)
		return t;
	q := "";
	for(i := 0; i < len href; i++) {
		if(href[i] == '"' || href[i] == '\\')
			q[len q] = '\\';
		q[len q] = href[i];
	}
	return "@import \"" + q + "\";";
}

# whether n's style attribute counts: a script's way with
# element.style, which policies say nothing of, is marked by it
styleok(d: ref Doc, n: int, text: string): int
{
	if(d.hasattr(n, "\u0000cssom") && d.attr(n, "\u0000cssom") == text)
		return 1;
	return csp->inline(d, "style-src-attr", n, text);
}

shadowimports(d: ref Doc, env: ref Env): list of string
{
	urls: list of string;
	for(l := d.shadows; l != nil; l = tl l) {
		root := (hd l).t1;
		if(root <= 0 || root >= d.n)
			continue;
		for(c := d.nodes[root].first; c != 0; c = dom->within(d, c, root))
			if((t := treesheet(d, c, env)) != nil && index(lower(t), "@import", 0) >= 0)
				urls = importsof(css->parse(t).rules, d.url, env, urls, 0);
	}
	return urls;
}

scopeindexes(d: ref Doc, f: ref Dom->Flat, s: ref Styles, env: ref Env): list of (int, ref Index, array of list of (string, ref Shared))
{
	r: list of (int, ref Index, array of list of (string, ref Shared));
	keep: list of ref Scoped;
	for(l := f.roots; l != nil; l = tl l) {
		(nil, root) := hd l;
		if(root <= 0 || root >= d.n)
			continue;
		texts: list of (string, int);
		text := "";
		for(c := d.nodes[root].first; c != 0; c = dom->within(d, c, root))
			if((t := treesheet(d, c, env)) != nil) {
				texts = (t, c) :: texts;
				text += t + "\n\u0000";
				if(index(t, "@scope", 0) >= 0)
					text += string c;	# (its root may be this element's parent: not another tree's)
			}
		# then its adopted sheets (CSSOM §6.1.1: after the tree's own)
		ad := d.adoptedof(root);
		for(i := 0; i < len ad; i++) {
			texts = (ad[i], 0) :: texts;
			text += ad[i] + "\n\u0001";
		}
		sc: ref Scoped;
		for(k := keep; k != nil && sc == nil; k = tl k)	# (another of this page's with the same sheets)
			if((hd k).text == text)
				sc = hd k;
		for(k = scoped; k != nil && sc == nil; k = tl k)
			if((hd k).doc == d && (hd k).text == text && sameenv((hd k).idx.env, env))
				sc = hd k;
		if(sc == nil) {
			ss := Styles.new();
			# s.sheets is reversed: added back in order
			base: list of (ref Css->Sheet, int, string, int);
			for(sl := s.sheets; sl != nil; sl = tl sl)
				if((hd sl).t1 != Author)
					base = hd sl :: base;
			for(; base != nil; base = tl base)
				ss.add((hd base).t0, (hd base).t1, (hd base).t2, (hd base).t3);
			rt: list of (string, int);
			for(; texts != nil; texts = tl texts)
				rt = hd texts :: rt;
			for(; rt != nil; rt = tl rt)
				ss.add(css->parse((hd rt).t0), Author, d.url, (hd rt).t1);
			idx := buildindex(ss, env);
			idx.env = ref *env;
			sc = ref Scoped(root, text, idx, d);
		}
		kept := 0;
		for(k = keep; k != nil && !kept; k = tl k)
			kept = hd k == sc;
		if(!kept)
			keep = sc :: keep;
		r = (root, sc.idx, array[Nshare] of list of (string, ref Shared)) :: r;
	}
	scoped = keep;
	if(s.idx != nil)
		scopecounters(f, s, r);
	return r;
}

nextskip(d: ref Doc, n, top: int): int
{
	while(n != top && n != 0) {
		if(d.nodes[n].next != 0)
			return d.nodes[n].next;
		n = d.nodes[n].parent;
	}
	return 0;
}

Tstyleattr: con 1<<30;

Nshare: con 1024;

Shared: adt {
	st, before, after, marker:	ref St;
	firstletter:	ref St;
	firstline:	ref St;
	placeholder:	ref St;
	scrollmarker, smgroup:	ref St;
	dcontent:	ref St;
	dbefore, dafter:	ref St;
	sbutton:	array of ref St;
	dfline, dfletter:	ref St;
	colmarker:	array of ref St;
};

# Elements whose style is computed from the same inputs -- parent style,
# matched rules, style attribute, presentational attributes -- share
# one St: siblings in a list or a table row cascade once between them.
styleof(m: ref M, idx: ref Index, n: int, parent: ref St, ctx: ref Ctx, c: ref Computed, share: array of list of (string, ref Shared), filter: array of int, extra: list of ref Entry): ref St
{
	d := m.d;
	fnwho = (m, n);
	ctxnow = ctx;
	mds: list of ref Md;
	pse: list of (string, ref Md);
	nmd := 0;
	if(parent != nil && parent.picker != nil && inpicklist(d, n))
		parent = parent.picker;	# what a select's list holds is in, and inherits from, its ::picker(select)
	else if(parent != nil && parent.pickshut != nil && inpicklist(d, n))
		parent = parent.pickshut;
	unlayered := Tauthor + idxlayers(idx);
	curunlayered = unlayered;
	ownstyle = 0;
	matched := matchedof(m, idx, n, filter);
	xtra := extra;
	for(; extra != nil; extra = tl extra)
		matched = hd extra :: matched;
	starts: list of ref Entry;	# @starting-style's: no part of its style
	if(anystart) {
		ml: list of ref Entry;
		for(; matched != nil; matched = tl matched)
			if((hd matched).start)
				starts = hd matched :: starts;
			else
				ml = hd matched :: ml;
		for(; ml != nil; ml = tl ml)
			matched = hd ml :: matched;
	}
	vislink := islink(d.nodes[n]) && selflink(d, n);
	key: string;
	asks0 := tlasks;
	if(!vislink && starts == nil)
		key = sharekey(d, n, parent, matched);
	slot := 0;
	if(key != nil) {
		slot = strhash(key, Nshare);
		for(l := share[slot]; l != nil; l = tl l)
			if((hd l).t0 == key) {
				x := (hd l).t1;
				c.before[n] = x.before;
				c.after[n] = x.after;
				c.marker[n] = x.marker;
				c.firstletter[n] = x.firstletter;
				c.firstline[n] = x.firstline;
				c.placeholder[n] = x.placeholder;
				c.scrollmarker[n] = x.scrollmarker;
				c.smgroup[n] = x.smgroup;
				c.sbutton[n] = x.sbutton;
				c.colmarker[n] = x.colmarker;
				c.dcontent[n] = x.dcontent;
				(c.dbefore[n], c.dafter[n]) = (x.dbefore, x.dafter);
				(c.dfline[n], c.dfletter[n]) = (x.dfline, x.dfletter);
				if(d.nodes[n].tag == Dom->Tselect && d.nodes[n].ns == Dom->HTML)
					setbase(d, n, x.st.base);
				return x.st;
			}
	}
	late: list of ref Entry;
	starting: list of ref Md;
	for(; starts != nil; starts = tl starts) {
		e := hd starts;
		for(k := 0; k < len e.decls; k++) {
			if(!sane(e.decls[k]))
				continue;
			md := ref Md(tierof(e.tier, e.decls[k].important, unlayered), e.sel.spec, e.order<<10 | (k & 1023), e.decls[k], proxof(e));
			if(e.sel.pseudo != nil)
				pse = (Startpse + e.sel.pseudo, md) :: pse;
			else
				starting = md :: starting;
		}
	}
	cqused = 0;
	for(cl := matched; cl != nil; cl = tl cl) {
		e := hd cl;
		if(e.cq != nil && e.sel.pseudo != nil) {
			late = e :: late;	# its container may be the element, whose style is to come
			continue;
		}
		for(k := 0; k < len e.decls; k++) {
			if(!sane(e.decls[k]))
				continue;
			md := ref Md(tierof(e.tier, e.decls[k].important, unlayered), e.sel.spec, e.order<<10 | (k & 1023), e.decls[k], proxof(e));
			if(e.sel.pseudo != nil)
				pse = (e.sel.pseudo, md) :: pse;
			else {
				mds = md :: mds;
				nmd++;
			}
		}
	}
	ho := 0;
	for(h := hints(d, n); h != nil; h = tl h) {
		mds = ref Md(Thints, 0, ho++, hd h, 0) :: mds;	# (a later one wins, as in any block)
		nmd++;
	}
	if((sa := d.attr(n, "style")) != nil && (d.policies == nil || styleok(d, n, sa))) {
		decls := styleattr(sa, d.url, d.quirks == 1);
		for(k := 0; k < len decls; k++) {
			# a layer of its own above the unlayered rules, so that
			# revert-layer there falls back to them (revert-layer-009)
			t := unlayered + 1;
			if(decls[k].important)
				t = 500 + (unlayered - Tauthor) + 1;	# above every author !important
			if(!sane(decls[k]))
				continue;
			mds = ref Md(t, Tstyleattr, k, decls[k], 0) :: mds;
			nmd++;
		}
	}
	(oad, oan) := (attrdoc, attrnode);
	(attrdoc, attrnode) = (d, n);
	smd := sortmd(mds, nmd);
	st := cascade(smd, parent, ctx);
	if(timed) {
		ua := st;
		movacc = nil;
		startmds = starting;
		st = motioned(smd, st, parent, ctx, idx, d, n, "");
		startmds = nil;
		for(; movacc != nil; movacc = tl movacc) {
			mds = hd movacc :: mds;
			nmd++;
		}
		if(st != ua)
			nativeback(st, ua, d, n);
	} else if((idx.keyframes != nil || animtrees != nil) && (am := animdecls(smd, st, idx, d, n, "")) != nil) {
		# animations: their values above every normal declaration
		# and below the important ones (Cascade 5 §6.1)
		ctxs := 0;
		for(; am != nil; am = tl am) {
			case (hd am).decl.name {
			"opacity" or "filter" or "backdrop-filter" or "mix-blend-mode" or "clip-path" =>
				ctxs = SCwillchange|SCroot;	# (in effect, as will-change says: Web Animations 1 �5.7)
			}
			mds = hd am :: mds;
			nmd++;
		}
		ua := st;
		st = cascade(sortmd(mds, nmd), parent, ctx);
		st.ctx |= ctxs;
		nativeback(st, ua, d, n);
	}
	if(animcurrent) {
		st.ctx |= animcurrent;
		animcurrent = 0;
	}
	if(animgiven && !timed && (tr := transdecls(smd, st, d, n)) != nil) {
		for(; tr != nil; tr = tl tr) {
			mds = hd tr :: mds;
			nmd++;
		}
		ua := st;
		st = cascade(sortmd(mds, nmd), parent, ctx);
		nativeback(st, ua, d, n);
	}
	if(late != nil) {
		if(c != nil && n < len c.st)
			c.st[n] = st;
		for(; late != nil; late = tl late) {
			e := hd late;
			if(cqmatch(m, n, e.cq, pseudoin(d, n, e.sel.pseudo)))
				for(k := 0; k < len e.decls; k++)
					if(sane(e.decls[k])) pse = (e.sel.pseudo, ref Md(tierof(e.tier, e.decls[k].important, unlayered), e.sel.spec, e.order<<10 | (k & 1023), e.decls[k], proxof(e))) :: pse;
		}
	}
	# the box it is in: past display: contents ancestors, whose boxes
	# are their children's (BBC's grid items under two of them)
	bp := parent;
	for(p := parentel(d, n); p != 0 && bp != nil && bp.display == Dcontents; ) {	# (a select's picker is no such box)
		p = parentel(d, p);
		bp = nil;
		if(p != 0)
			bp = c.st[p];
	}
	if(st.flog != 0) {
		# by the containing block's direction, not an inline parent's
		# (logical-values-float-clear-reftest)
		cb := bp;
		for(p := parentel(d, n); p != 0 && (s := c.st[p]) != nil && (s.display == Dcontents || s.display == Dinline); )
			if((p = parentel(d, p)) != 0 && c.st[p] != nil)
				cb = c.st[p];
		if(cb != nil && cb.dirrtl) {
			if(st.flog & 1)
				st.float = Fleft + Fright - st.float;
			if(st.flog & 2)
				st.clear = Cleft + Cright - st.clear;
			st.flog |= 4;
		}
		st.flog = st.flog & 4 | (st.flog & 3) << 4;	# (settled: what cssom says of it)
	}
	if(st.appearance == 4 || d.nodes[n].tag == Dom->Tselect)
		if(d.nodes[n].tag == Dom->Tselect && d.nodes[n].ns == Dom->HTML) {
			# the UA sheet's rules for it are others then
			if((st.appearance == 4) != (int d.attr(n, Dom->SELBASE) & 1)) {
				setbase(d, n, st.appearance == 4);
				(attrdoc, attrnode) = (oad, oan);
				return styleof(m, idx, n, parent, ctx, c, share, filter, xtra);
			}
			if(st.appearance == 4) {
				st.base = 1;
				st.appearance = 0;
			}
		} else
			st.appearance = 1;
	fixup(st, parent, bp, d, n);
	anchored(st, mds, nmd, idx, parent, bp, ctx, d, n);
	anchidx = idx;
	vpse: list of (string, ref Md);	# its highlights' rules, visited
	if(vislink || parent != nil && parent.vis != nil) {
		# its visited state: its rules matched again with the link
		# visited, cascaded from the parent's visited state; it has
		# that state's colours, and nothing else of it
		(visitmode, visnode) = (1, n);
		vm := matchedof(m, idx, n, filter);
		visitmode = 0;
		for(; xtra != nil; xtra = tl xtra)
			vm = hd xtra :: vm;
		vpar := parent;
		if(parent != nil && parent.vis != nil)
			vpar = parent.vis;
		vmds: list of ref Md;
		nv := 0;
		for(vl := vm; vl != nil; vl = tl vl) {
			e := hd vl;
			if(e.start)
				continue;
			nm := e.sel.pseudo;
			if(nm != nil && e.cq != nil && !cqmatch(m, n, e.cq, pseudoin(d, n, nm)))
				continue;
			if(ishighlight(nm))
				for(vk := 0; vk < len e.decls; vk++)
					if(sane(e.decls[vk])) vpse = (nm, ref Md(tierof(e.tier, e.decls[vk].important, unlayered), e.sel.spec, e.order<<10 | (vk & 1023), e.decls[vk], proxof(e))) :: vpse;
			if(e.sel.pseudo == nil)
				for(k := 0; k < len e.decls; k++) {
					if(!sane(e.decls[k]))
						continue;
					vmds = ref Md(tierof(e.tier, e.decls[k].important, unlayered), e.sel.spec, e.order<<10 | (k & 1023), e.decls[k], proxof(e)) :: vmds;
					nv++;
				}
		}
		for(ml := mds; ml != nil; ml = tl ml)
			if((hd ml).tier == Thints || (hd ml).tier == 399 || (hd ml).tier == 398 || (hd ml).tier == Tglide || (hd ml).spec == Tstyleattr) {	# (398, 399, Tglide: what moves)
				vmds = hd ml :: vmds;
				nv++;
			}
		vst := cascade(sortmd(vmds, nv), vpar, ctx);
		fixup(vst, vpar, bp, d, n);
		st.vis = vst;
		st.unvis = ref *st;
		viscolours(st, vst);
	}
	if(d.nodes[n].ns == Dom->HTML)
		case d.nodes[n].tag {
		Dom->Tselect =>
			# one drawn as browsers draw it has its own line's height
			# (select-1-line-height)
			if(st.appearance)
				st.lineheight = initial.lineheight;
		Dom->Tinput or Dom->Ttextarea =>
			# a control's text is in no columns (textarea-multicol)
			st.colcount = 0;
			st.colwidth = initial.colwidth;
		}
	if(d.quirks == 1 && d.nodes[n].tag == Dom->Ttable && d.nodes[n].ns == Dom->HTML && !setscolor(mds)) {
		# quirks mode: a table's colour is the body's, not its parent's
		# (Quirks §3.10); with no body, the initial colour
		# (tables-inherit-color-from-body-quirk-004)
		# (a body not in the tree, made by the parser in a root
		# a script removed, has no style: none either; -006)
		if((b := bodyel(d)) != 0 && c.st[b] != nil)
			st.color = c.st[b].color;
		else if(st.dark)
			st.color = int 16rFFFFFFFF;	# CanvasText
		else
			st.color = initial.color;
	}
	if(d.nodes[n].kind == Dom->Element && d.nodes[n].ns == Dom->HTML) {
		st.toplayer = toplayer(d, n);
		if(animgiven && smd != nil)
			st.toplayer = overlaytrans(smd, st, d, n, st.toplayer);
	}
	if(wantpse == nil && askfor == nil)
		pse = worthit(pse, st);
	if(pse != nil) {
		(psnode, pseidx, psdoc, psst) = (n, idx, d, ctx.env.pse);
		if(c != nil && n < len c.st)
			c.st[n] = st;	# (their container may be the element)
		st.selst = highlight(pse, "selection", st, st.selst, ctx);
		st.hls = highlights(pse, st, ctx);
	}
	if(st.vis != nil) {
		# and as a visited link's
		(psnode, pseidx, psdoc, psst) = (n, idx, d, ctx.env.pse);
		v := st.vis;
		if(vpse != nil) {
			v.selst = highlight(vpse, "selection", v, v.selst, ctx);
			v.hls = highlights(vpse, v, ctx);
		}
		v.selst = vishighlight(st.selst, v.selst);
		vh: list of (string, ref St);
		for(hl := v.hls; hl != nil; hl = tl hl) {
			u: ref St;
			for(ul := st.hls; ul != nil; ul = tl ul)
				if((hd ul).t0 == (hd hl).t0) {
					u = (hd ul).t1;
					break;
				}
			vh = ((hd hl).t0, vishighlight(u, (hd hl).t1)) :: vh;
		}
		for(v.hls = nil; vh != nil; vh = tl vh)
			v.hls = hd vh :: v.hls;
	}
	if(st.toplayer != 0 && st.display != Dnone) {
		if(st.position != Pfixed)
			st.position = Pabsolute;	# (Position 4 §3.1)
		(psnode, pseidx, psdoc, psst) = (n, idx, d, ctx.env.pse);
		if((bd := pseudostyle(pse, "backdrop", st, ctx)) != nil) {
			if(bd.position != Pfixed)
				bd.position = Pabsolute;	# (backdrop-in-flow)
			if(bd.display != Dnone && bd.display != Dblock) {
				bd.display = Dblock;
				bd.float = Fnone;
			}
			st.backdrop = bd;
		}
	}
	if(pse != nil) {
		(psnode, pseidx, psdoc, psst) = (n, idx, d, ctx.env.pse);
		if(st.base) {
			st.pickicon = pseudostyle(pse, "picker-icon", st, ctx);
			if((pk := pseudostyle(pse, "picker(select)", st, ctx)) != nil && pk.appearance == 4 && !listsel(d, n)) {
				st.base |= 2;
				pk = ref *pk;
				pk.base = 1;
				pk.appearance = 0;
				if(pk.display == Dnone)
					st.pickshut = pk;
				else {
					st.picker = pk;
					pk.pickicon = nil;
					ns := array[] of {"before", "after", "first-letter", "first-line"};
					for(k := 0; k < len ns; k++)
						if((ks := pseudostyle(pse, "picker(select)::" + ns[k], pk, ctx)) != nil) {
							if(pk.pickpse == nil)
								pk.pickpse = array[len ns] of ref St;
							pk.pickpse[k] = ks;
						}
					if(d.hasattr(n, Dom->SELOPEN) && pk.position == Pfixed) {
						pk.toplayer = 1 + int d.attr(n, Dom->SELOPEN);
						pk.backdrop = pseudostyle(pse, "picker(select)::backdrop", pk, ctx);
					}
				}
			}
			setbase(d, n, st.base);
		} else if(d.nodes[n].tag == Dom->Toption && inbase(d, n))
			st.pickicon = pseudostyle(pse, "checkmark", st, ctx);
		c.before[n] = pseudostyle(pse, "before", st, ctx);
		c.after[n] = pseudostyle(pse, "after", st, ctx);
		# ::before::marker, ::after::marker: their own list item's
		# marker (CSS Pseudo 4 §4.2; nested-marker-styling)
		if(c.before[n] != nil && c.before[n].display == Dlistitem && (bm := pseudostyle(pse, "before::marker", c.before[n], ctx)) != nil) {
			c.before[n] = ref *c.before[n];
			c.before[n].pmarker = bm;
		}
		if(c.after[n] != nil && c.after[n].display == Dlistitem && (am := pseudostyle(pse, "after::marker", c.after[n], ctx)) != nil) {
			c.after[n] = ref *c.after[n];
			c.after[n].pmarker = am;
		}
		c.marker[n] = markerimage(pseudostyle(pse, "marker", st, ctx));
		# the first letter of generated content before the element is
		# that content's: the pseudo-element inherits from ::before then
		fparent := st;
		if((bs := c.before[n]) != nil && len bs.content > 0 && bs.content[0].kind == Kstring)
			fparent = bs;
		if(d.nodes[n].ns != Dom->HTML || (tag := d.nodes[n].tag) != Dom->Tinput && tag != Dom->Ttextarea) {	# (a control's text has none)
			c.firstletter[n] = pseudostyle(pse, "first-letter", fparent, ctx);
			c.firstline[n] = pseudostyle(pse, "first-line", st, ctx);
		}
		if(d.nodes[n].tag == Dom->Tinput && lower(d.attr(n, "type")) == "file")
			c.placeholder[n] = pseudostyle(pse, "file-selector-button", st, ctx);	# (it has no placeholder)
		else
			c.placeholder[n] = pseudostyle(pse, "placeholder", st, ctx);
		c.scrollmarker[n] = pseudostyle(pse, "scroll-marker", st, ctx);
		if(st.smgroup && (g := pseudostyle(pse, "scroll-marker-group", st, ctx)) != nil) {
			# size and layout containment it always has: the UA's
			# !important (scroll-marker-007, -008); size not when
			# out of flow (scroll-marker-group-016, csswg-drafts#11166;
			# root-scroll-marker's fixed group as wide as its markers)
			g = ref *g;
			g.contain |= CTlayout;
			if(g.position != Pabsolute && g.position != Pfixed)
				g.contain |= CTsize;
			c.smgroup[n] = g;
		} else
			c.smgroup[n] = nil;
		if((cs := pseudostyle(pse, "column", st, ctx)) != nil)
			st.colsnap = cs.snapalign;
		c.colmarker[n] = nil;
		if(st.smgroup && (cm := pseudostyle(pse, "column::scroll-marker", st, ctx)) != nil) {
			# ::column::scroll-marker (Multicol 2 §5): a marker in the
			# group for each column, the first column's current
			pecur = 1;
			cc := pseudostyle(pse, "column::scroll-marker", st, ctx);
			pecur = 0;
			if((g := c.smgroup[n]) != nil && (g.display == Dflex || g.display == Dinlineflex || g.display == Dgrid || g.display == Dinlinegrid)) {
				# the group's items: blockified as its children are (scroll-marker-002)
				cm = blockified(cm);
				cc = blockified(cc);
			}
			c.colmarker[n] = array[] of {cm, cc};
		}
		if(wantpse != nil && n == wantpsn && gotpse == nil && (ws := pseudostyle(pse, wantpse, st, ctx)) != nil)
			gotpse = ws;	# (asked for: one with no rule here, or that nothing draws)
		if(askfor != nil && askpse != nil && !askgot && n == asknode && ishighlight(askpse))
			pseudostyle(pse, askpse, st, ctx);	# (what is declared of a highlight, which highlight() does not say)
		c.sbutton[n] = scrollbuttons(pse, st, bp, ctx);	# siblings of its box: blockified by its parent's (scroll-buttons-layout-parent)
	}
	# a details element's content is in a box of its own, styled by
	# ::details-content (HTML §15.3.12; details-pseudo-elements-001)
	(c.dcontent[n], c.dbefore[n], c.dafter[n]) = (nil, nil, nil);
	(c.dfline[n], c.dfletter[n]) = (nil, nil);
	if(d.nodes[n].tag == Dom->Tdetails && d.nodes[n].ns == Dom->HTML) {
		if(pse != nil)
			c.dcontent[n] = pseudostyle(pse, "details-content", st, ctx);
		if(c.dcontent[n] == nil)
			c.dcontent[n] = anon(st, Dblock);
		if(pse != nil) {
			c.dbefore[n] = pseudostyle(pse, "details-content::before", c.dcontent[n], ctx);
			c.dafter[n] = pseudostyle(pse, "details-content::after", c.dcontent[n], ctx);
			# its first line and letter, in the content's box
			# (details-pseudo-elements-005)
			c.dfline[n] = pseudostyle(pse, "details-content::first-line", c.dcontent[n], ctx);
			c.dfletter[n] = pseudostyle(pse, "details-content::first-letter", c.dcontent[n], ctx);
		}
	}
	(attrdoc, attrnode) = (oad, oan);
	if(key != nil && !cqused && !ownstyle && tlasks == asks0)	# (a container's length is that container's: container-units-sharing-via-rule-node)
		share[slot] = (key, ref Shared(st, c.before[n], c.after[n], c.marker[n], c.firstletter[n], c.firstline[n], c.placeholder[n], c.scrollmarker[n], c.smgroup[n], c.dcontent[n], c.dbefore[n], c.dafter[n], c.sbutton[n], c.dfline[n], c.dfletter[n], c.colmarker[n])) :: share[slot];
	return st;
}

# pse less what can come to nothing for an element of style st: the UA
# sheet has rules for every element's scroll buttons and markers, none of
# which it gives content, and each pseudo-element asked for looked
# through them all (a third of styling)
worthit(pse: list of (string, ref Md), st: ref St): list of (string, ref Md)
{
	(sb, sm, ba) := (0, 0, 0);
	for(l := pse; l != nil; l = tl l) {
		(nm, md) := hd l;
		if(nm == "" || nm[0] == 'm')
			continue;
		if(nm[0] == 'b' || nm[0] == 'a')
			ba |= !suffix(nm, "::marker");
		else if((nm[0] == 's' || nm[0] == 'c') && md.decl.name == "content") {
			sb |= prefix(nm, "scroll-button(");
			sm |= prefix(nm, "scroll-marker") || prefix(nm, "column::");
		}
	}
	li := st.display == Dlistitem || st.inlineli;
	r: list of (string, ref Md);
	for(; pse != nil; pse = tl pse) {
		nm := (hd pse).t0;
		if(nm != "")
			case nm[0] {
			's' =>
				if(prefix(nm, "scroll-marker-group") && !st.smgroup || !sb && prefix(nm, "scroll-button(") ||
				   !sm && prefix(nm, "scroll-marker") && !prefix(nm, "scroll-marker-group"))
					continue;
			'c' =>
				if(!sm && prefix(nm, "column::scroll-marker"))
					continue;
			'm' =>
				if(!li && prefix(nm, "marker"))
					continue;
			'a' or 'b' =>
				if(!ba && suffix(nm, "::marker"))
					continue;
			}
		r = hd pse :: r;
	}
	for(; r != nil; r = tl r)
		pse = hd r :: pse;
	return pse;
}

# whether any declaration sets color
setscolor(mds: list of ref Md): int
{
	for(; mds != nil; mds = tl mds)
		case (hd mds).decl.name {
		"color" or "all" =>
			return 1;
		}
	return 0;
}

# the document's body element (Quirks §2.2): the first body child of an
# html root; 0 for none
bodyel(d: ref Doc): int
{
	r := d.root();
	if(r == 0 || d.nodes[r].tag != Dom->Thtml || d.nodes[r].ns != Dom->HTML)
		return 0;
	for(k := d.nodes[r].first; k != 0; k = d.nodes[k].next)
		if(d.nodes[k].tag == Dom->Tbody && d.nodes[k].ns == Dom->HTML)
			return k;
	return 0;
}

# The inputs to an element's style, as a string; nil if it must not be
# shared (the root, whose style also sets rem units).
# a sheet uses sibling-index() or sibling-count(): siblings' styles
# may differ though their rules do not, so none are shared
sibfns := 0;

hassibfn(v: array of ref Tok): int
{
	for(i := 0; i < len v; i++)
		if(v[i].kind == Kfunction && (v[i].s == "sibling-index" || v[i].s == "sibling-count" || v[i].s == "random") || v[i].kids != nil && hassibfn(v[i].kids))
			return 1;
	return 0;
}

# whether n moves, or did as last styled: its style is its own
ownmotion(d: ref Doc, n: int): int
{
	for(l := d.nodes[n].attrs; l != nil; l = tl l)
		if(prefix((hd l).t0, "\u0000fx"))
			return 1;
	if(seenanims != nil)
		for(pl := "" :: "::before" :: "::after" :: "::marker" :: nil; pl != nil; pl = tl pl)
			for(m := seenanims[n % len seenanims]; m != nil; m = tl m)
				if((hd m).t0 == string n + hd pl)
					return 1;
	return 0;
}

# whether an svg element's attribute nm says nothing of its style
svgplain(nm: string): int
{
	case nm {
	"id" or "class" or "d" or "points" or "x" or "y" or "cx" or "cy" or "r" or "rx" or "ry" or "x1" or "y1" or "x2" or "y2" or
	"dx" or "dy" or "rotate" or "href" or "xlink:href" or "viewBox" or "preserveAspectRatio" or "offset" or "pathLength" =>
		return 1;
	}
	return 0;
}

sharekey(d: ref Doc, n: int, parent: ref St, matched: list of ref Entry): string
{
	if(parent == nil || sibfns || timed && ownmotion(d, n))
		return nil;
	k := string parent.sid;
	if(n > 0 && n < len pstate && pstate[n] != 0)
		k += "!" + string pstate[n];	# its scroll states, which its pseudo-elements' rules may ask
	for(; matched != nil; matched = tl matched)
		k += " " + string (hd matched).order + "." + string (hd matched).sel.spec + (hd matched).sel.pseudo + "@" + string (hd matched).prox;
	nd := d.nodes[n];
	if(nd.tag == Dom->Ttd || nd.tag == Dom->Tth) {
		# cellpadding, border and rules come from its table (hints): the
		# table's are in the key.  With no key at all, as it was, every
		# cell was a style of its own, and so was everything in it.
		k += "|T";
		for(t := nd.parent; t != 0; t = d.nodes[t].parent)
			if(d.nodes[t].tag == Dom->Ttable) {
				if(d.hasattr(t, "cellpadding"))
					k += "p" + d.attr(t, "cellpadding");
				if(d.hasattr(t, "border"))
					k += "b" + d.attr(t, "border");
				if(d.nodes[t].ns == Dom->HTML)
					k += "r" + rulesof(d, t);
				break;
			}
	}
	if(rowish(nd.tag) && tablerules(d, n) != nil)
		return nil;	# so do its rules
	if(nd.tag == Dom->Timg && nd.parent != 0 && d.nodes[nd.parent].tag == Dom->Tpicture)
		return nil;	# its size may be its <source>'s
	if(nd.attrs != nil && (d.policies != nil && d.hasattr(n, "style") || hasattrstyle(d.attr(n, "style"))))
		return nil;	# its own style names attributes no sheet does
	if(nd.attrs != nil && attrall) {
		k += "|" + nd.name;
		for(l := nd.attrs; l != nil; l = tl l)
			k += "|" + (hd l).t0 + "=" + (hd l).t1;
	} else if(nd.attrs != nil) {
		k += "|" + nd.name;
		for(l := nd.attrs; l != nil; l = tl l)
			if(prefix((hd l).t0, "\u0000animation::"))
				return nil;
			else case (hd l).t0 {
			"\u0000animat" or "\u0000animation" or "\u0000keyframes" =>
				return nil;	# (its script's animations are its own)
			"font-size" or "letter-spacing" or "font-family" or "font-weight" or "font-style" or "font-variant" or "font-stretch" or "text-decoration" or "text-overflow" or "visibility" or "display" or "pointer-events" or	# (svgfontattrs)
			"writing-mode" or "direction" or "unicode-bidi" or
			"mathcolor" or "mathbackground" or "mathsize" or "dir" or "mathvariant" or "displaystyle" or "scriptlevel" or	# (mathhints)
			"style" or "width" or "height" or "bgcolor" or "align" or "valign" or "border" or
			"color" or "face" or "size" or "type" or "background" or "text" or "cellspacing" or
			"cellpadding" or "clear" or "bordercolor" or "frame" or "frameborder" or "hspace" or "vspace" or "nowrap" or "noshade" or "cols" or "rows" or "rules" or
			"start" or "reversed" or "transform" or "transform-origin" or "clip-path" or "filter" =>
				k += "|" + (hd l).t0 + "=" + (hd l).t1;
			* =>
				if(attrfns && attrnamed((hd l).t0) || nd.ns == Dom->SVG && !svgplain((hd l).t0))
					k += "|" + (hd l).t0 + "=" + (hd l).t1;
			}
	}
	return k;
}

# the rules attribute of the table n is in, lower-cased, if it is one
# of the values that mean something (HTML §15.3.11)
tablerules(d: ref Doc, n: int): string
{
	for(t := d.nodes[n].parent; t != 0; t = d.nodes[t].parent)
		if(d.nodes[t].tag == Dom->Ttable && d.nodes[t].ns == Dom->HTML)
			return rulesof(d, t);
	return nil;
}

rulesof(d: ref Doc, t: int): string
{
	case r := lower(d.attr(t, "rules")) {
	"none" or "groups" or "rows" or "cols" or "all" =>
		return r;
	}
	return nil;
}

rowish(tag: int): int
{
	case tag {
	Dom->Ttr or Dom->Tthead or Dom->Ttbody or Dom->Ttfoot or Dom->Tcolgroup or Dom->Tcol =>
		return 1;
	}
	return 0;
}

idxlayers(idx: ref Index): int
{
	return len idx.layers;
}

# Fold importance into the tier: important declarations reverse the
# order of origins and of layers (Cascade 5 §6.2, §6.4).
tierof(tier, important, unlayered: int): int
{
	if(!important)
		return tier;
	if(tier == Tua)
		return 900;
	if(tier >= Tpart && tier < 399)
		return 499 - (tier - Tpart);	# an outer tree's ::part(): below the inner's
	if(tier >= Tauthor)
		return 500 + (unlayered - tier);	# unlayered lowest
	if(tier >= Thost - 40 && tier <= Thost)
		return 800 + (Thost - tier);	# a shadow tree's: above the document's (layer-slotted-rule)
	return 400;
}

# ::scroll-button()s (Overflow 5 §3.3), in their order, if any has
# content: each takes its own rules and those for every button
scrollbuttons(pse: list of (string, ref Md), st, bp: ref St, ctx: ref Ctx): array of ref St
{
	# none without content of its own: the UA sheet's rules for every
	# element's ask nothing of the page (:disabled is a layout's to
	# say, and asking costs another)
	for(l := pse; l != nil; l = tl l)
		if((hd l).t1.decl.name == "content" && prefix((hd l).t0, "scroll-button("))
			break;
	if(l == nil)
		return nil;
	r: array of ref St;
	dirs := array[] of {"block-start", "inline-start", "inline-end", "block-end"};
	for(i := 0; i < len dirs; i++)
		if((bs := pseudostylein(pse, "scroll-button(" + dirs[i] + ")", st, bp, ctx)) != nil) {
			if(r == nil)
				r = array[len dirs] of ref St;
			if(bs.appearance)
				bs.appearance = 2;	# drawn as a button is (layout's nativelook)
			r[i] = bs;
		}
	return r;
}

growsb(a: array of array of ref St, n: int): array of array of ref St
{
	b := array[n] of array of ref St;
	if(len a > n)
		b[0:] = a[0:n];
	else
		b[0:] = a;
	return b;
}

differsb(a, b: array of ref St): int
{
	if(a == nil || b == nil)
		return a != b;
	for(i := 0; i < len a; i++)
		if(differ(a[i], b[i]))
			return 1;
	return 0;
}

ismodal(d: ref Doc, n: int): int
{
	return d.nodes[n].tag == Dom->Tdialog && d.hasattr(n, "open") && d.hasattr(n, Dom->MODAL);
}

# St.toplayer for node n
toplayer(d: ref Doc, n: int): int
{
	if(ismodal(d, n))
		return 1 + int d.attr(n, Dom->MODAL);
	if(d.hasattr(n, Dom->FULLSCREEN) && !isroot(d, n))
		return 1 + int d.attr(n, Dom->FULLSCREEN);
	if(d.hasattr(n, "popover") && d.hasattr(n, Dom->POPOPEN))
		return 1 + int d.attr(n, Dom->POPOPEN);
	return 0;
}

# the style of a highlight pseudo-element of the element whose style is
# st: what is not given is its parent's highlight's, whatever the
# property (Pseudo 4 §3.6); at the root the colour is that of what is
# under it, and there is no background
ishighlight(nm: string): int
{
	case nm {
	"selection" or "target-text" or "spelling-error" or "grammar-error" or "search-text" =>
		return 1;
	}
	return prefix(nm, "highlight(");
}

# whether a highlight takes the property nm (Pseudo-Elements 4 3.2; the
# rest, its font's size and line height among them, are its element's)
hltakes(nm: string): int
{
	case nm {
	"color" or "background-color" or "background" or "text-shadow" or "opacity" or "fill" or "stroke" or "stroke-width" or "all" =>
		return 1;
	}
	return prefix(nm, "--") || prefix(nm, "text-decoration") || prefix(nm, "text-underline-") || prefix(nm, "-webkit-text-") ||
		prefix(nm, "fill-") || prefix(nm, "stroke-") || prefix(nm, "animation") || prefix(nm, "transition") ||
		prefix(nm, "-webkit-animation") || prefix(nm, "-webkit-transition");
}

highlight(pse: list of (string, ref Md), name: string, st, hp: ref St, ctx: ref Ctx): ref St
{
	mds: list of ref Md;
	n := 0;
	for(; pse != nil; pse = tl pse)
		if(!hltakes((hd pse).t1.decl.name))
			continue;
		else if((hd pse).t0 == name) {
			mds = (hd pse).t1 :: mds;
			n++;
		} else if((hd pse).t0 == "highlight(*)" && prefix(name, "highlight(")) {
			m := ref *(hd pse).t1;
			m.spec--;	# (a rule that names it comes after)
			mds = m :: mds;
			n++;
		}
	if(n == 0)
		return hp;
	par := ref *st;
	(par.color, par.textshadows) = (Ccurrent, nil);
	if(hp != nil)
		(par.color, par.textshadows) = (hp.color, hp.textshadows);
	smd := sortmd(mds, n);
	for(j := n - 1; j >= 0; j--)
		if(smd[j].decl.name == "color") {
			# currentcolor is what the text is without it, not its
			# parent's highlight's colour (highlight-currentcolor-computed)
			if(len (cv := trim(smd[j].decl.val)) == 1 && cv[0].kind == Css->Kident && lower(cv[0].s) == "currentcolor")
				par.color = Ccurrent;
			break;
		}
	cqself = 1;
	s := cascade(smd, par, ctx);
	cqself = 0;
	if(hp != nil)
		s.hlpair = hp.hlpair;
	given := array[len hlprops] of {* => 0};
	(pc, pb) := (0, 0);	# whether the author's color and background-color are set
	a := sortmd(mds, n);
	for(k := 0; k < n; k++) {
		w := iswide(a[k].decl.val);
		for(ll := longhands(a[k].decl.name, a[k].decl.val); ll != nil; ll = tl ll) {
			(nm, v) := hd ll;
			for(i := 0; i < len hlprops; i++)
				if(nm == hlprops[i])
					given[i] = 1;
			if(nm != "color" && nm != "background-color" || a[k].tier == Tua)
				continue;
			set := w != "revert" && w != "revert-layer";
			if(w == nil && !hasvar(v) && !apply(ref *s, nm, v, par, ctx))
				continue;	# not valid: not there
			if(nm == "color")
				pc = set;
			else
				pb = set;
		}
	}
	if(pc || pb)
		s.hlpair = 1;
	if(hp != nil)
		for(i := 0; i < len hlprops; i++)
			if(!given[i])
				copyprop(s, hp, hlprops[i]);
	return s;
}

# a visited link's highlight v, u the unvisited one's: u with v's
# colours, each with its own alpha (as viscolours)
vishighlight(u, v: ref St): ref St
{
	if(v == nil || v == u)
		return v;
	s := ref *v;
	(c, bg, dc) := (Ccurrent, 0, Ccurrent);
	if(u != nil) {
		s = ref *u;
		(c, bg, dc) = (u.color, u.bgcolor, u.decorationcolor);
	} else
		(s.decoration, s.textshadows) = (0, nil);
	s.color = visalpha(v.color, c);
	s.bgcolor = visalpha(v.bgcolor, bg);
	s.decorationcolor = visalpha(v.decorationcolor, dc);
	s.hlpair |= v.hlpair;
	return s;
}

hlprops := array[] of {
	"background-color", "text-decoration-line", "text-decoration-color", "text-decoration-style", "text-decoration-thickness",
};

named(pse: list of (string, ref Md), nm: string): int
{
	for(; pse != nil; pse = tl pse)
		if((hd pse).t0 == nm)
			return 1;
	return 0;
}

strin(s: string, l: list of string): int
{
	for(; l != nil; l = tl l)
		if(hd l == s)
			return 1;
	return 0;
}

highlights(pse: list of (string, ref Md), st: ref St, ctx: ref Ctx): list of (string, ref St)
{
	r := st.hls;
	done: list of string;
	for(l := pse; l != nil; l = tl l) {
		nm := (hd l).t0;
		if(nm == "selection" || !ishighlight(nm))
			continue;
		for(dl := done; dl != nil; dl = tl dl)
			if(hd dl == nm)
				break;
		if(dl != nil)
			continue;
		done = nm :: done;
		if(nm == "highlight(*)")
			for(u := st.hls; u != nil; u = tl u)	# (it is for those named above too)
				if((hd u).t0 != nm && prefix((hd u).t0, "highlight(") && !named(pse, (hd u).t0) && !strin((hd u).t0, done)) {
					done = (hd u).t0 :: done;
					r = ((hd u).t0, highlight(pse, (hd u).t0, st, (hd u).t1, ctx)) :: r;
				}
		hp: ref St;
		for(h := st.hls; h != nil; h = tl h)
			if((hd h).t0 == nm) {
				hp = (hd h).t1;
				break;
			} else if((hd h).t0 == "highlight(*)" && prefix(nm, "highlight("))
				hp = (hd h).t1;
		r = (nm, highlight(pse, nm, st, hp, ctx)) :: r;	# (before the parent's of its name)
	}
	return r;
}

pseudostyle(pse: list of (string, ref Md), name: string, parent: ref St, ctx: ref Ctx): ref St
{
	bp := parent;
	if(name == "scroll-marker" || name == "column::scroll-marker")
		bp = nil;	# its box is in the scroll-marker-group's, which blockifies it if it must (scroll-marker-012)
	return pseudostylein(pse, name, parent, bp, ctx);
}

# a ::marker whose content is one image is an image marker of it
markerimage(m: ref St): ref St
{
	if(m == nil || len m.content != 1 || m.content[0].kind != Kurl)
		return m;
	m = ref *m;
	m.listimage = m.content[0];
	m.content = nil;
	m.cset |= 4;
	return m;
}

wantpse: string;	# (pseudoof: the pseudo-element asked for,
wantpsn := 0;	# the node it is of,
gotpse: ref St;	# and its style, where it has no box)

pseudoof(d: ref Doc, s: ref Styles, env: ref Env, n: int, which: string): ref St
{
	if(prefix(which, "picker(select)") && listsel(d, n))
		return nil;	# (a list box has none)
	(wantpse, wantpsn, gotpse) = (which, n, nil);
	{
		elementin(d, s, env, n, 1);
	} exception e {
	"*" =>
		wantpse = nil;
		raise e;
	}
	st := gotpse;
	(wantpse, gotpse) = (nil, nil);
	return st;
}

# whether a first line or letter takes the property nm (Pseudo-Elements 4
# §2.1.3, §2.2.2; those of the box and what moves it are what it does not)
takenby(name, nm: string): int
{
	case nm {
	"position" or "transform" or "translate" or "rotate" or "scale" or "word-break" or
	"transition" or "transition-property" or "transition-duration" or "transition-delay" or "transition-timing-function" or "transition-behavior" =>
		return 0;
	}
	if(name == "first-line")
		return !prefix(nm, "border") && !prefix(nm, "margin") && !prefix(nm, "padding");
	return 1;
}

Startpse: con "\u0001";	# before the pseudo-element's name: its @starting-style's

pseudostylein(pse: list of (string, ref Md), name: string, parent, bp: ref St, ctx: ref Ctx): ref St
{
	mds, starting: list of ref Md;
	n := 0;
	content := 0;
	every := "";
	hl := ishighlight(name);
	if(prefix(name, "scroll-button("))
		every = "scroll-button(*)";
	for(; pse != nil; pse = tl pse)
		if((hd pse).t0 == name || every != nil && (hd pse).t0 == every || pestatesmatch((hd pse).t0, name, every)) {
			if((name == "first-line" || name == "first-letter") && !takenby(name, (hd pse).t1.decl.name) || hl && !hltakes((hd pse).t1.decl.name))
				continue;
			mds = (hd pse).t1 :: mds;
			n++;
			if((hd pse).t1.decl.name == "content")
				content = 1;
		} else if(anystart && (hd pse).t0 == Startpse + name)
			starting = (hd pse).t1 :: starting;
	if(n == 0 || !content && wantpse != name && (name == "scroll-marker" || name == "column::scroll-marker" || every != nil))
		return nil;	# (the UA sheet's rule for every element generates nothing alone)
	cqself = 1;
	smd := sortmd(mds, n);
	asking := askfor != nil && askpse != nil && askpse == name && asknode == sibnode;
	was := askpar;
	if(asking) {
		if(!askgot)
			askwas = askval;	# (the element's)
		(askpar, askgot) = (parent, 1);
	}
	st := cascade(smd, parent, ctx);
	# its animations, as an element's: the style sheets' and those a
	# script gave it (Element.animate's pseudoElement)
	if(psnode > 0 && pseidx != nil && psdoc != nil && psnode < psdoc.n) {
		if(timed) {
			startmds = starting;
			st = motioned(smd, st, parent, ctx, pseidx, psdoc, psnode, "::" + name);
			startmds = nil;
		}
		else if(pseidx.keyframes != nil && (am := animdecls(smd, st, pseidx, psdoc, psnode, "::" + name)) != nil) {
			for(; am != nil; am = tl am) {
				mds = hd am :: mds;
				n++;
			}
			st = cascade(sortmd(mds, n), parent, ctx);
		}
	}
	if(asking)
		askpar = was;
	st.ctx |= animcurrent;
	animcurrent = 0;
	cqself = 0;
	case name {	# (what does not apply to one, moved or not: Pseudo-Elements 4 §2.1.3, §4.1)
	"first-line" or "first-letter" =>
		(st.translated, st.tfs, st.tfown, st.tftoks) = (0, nil, nil, nil);
		if(name == "first-line")
			st.bimage = nil;
	"marker" or "before::marker" or "after::marker" =>
		st.opacity = 1.0;
		(st.display, st.position, st.float) = (Dinline, Pstatic, Fnone);
		if(parent != nil)
			(st.liststyle, st.listinside, st.listglyph, st.listimage) = (parent.liststyle, parent.listinside, parent.listglyph, parent.listimage);
	}
	if(name == "marker" || name == "before::marker" || name == "after::marker")
		st.ancname = nil;	# not a property of its (anchor-position-multicol-011)
	if(name != "marker" && name != "before::marker" && name != "after::marker" && name != "first-letter" && name != "first-line" && name != "details-content::first-line" && name != "details-content::first-letter" && name != "placeholder" && name != "file-selector-button" && name != "scroll-marker-group" && name != "column" && name != "details-content" && name != "backdrop" && name != "selection" && name != "picker(select)" && name != "picker(select)::backdrop" && name != "picker(select)::first-letter" && name != "picker(select)::first-line" && st.content == nil) {
		if(wantpse == name && sibnode == wantpsn) {
			fixup(st, parent, bp, nil, 0);
			gotpse = st;
		}
		return nil;	# content: normal/none generates no box
	}
	if(st.display == Dnone && name != "picker(select)" && name != "marker" && name != "before::marker" && name != "after::marker" && name != "details-content") {
		if(wantpse == name && sibnode == wantpsn)
			gotpse = st;
		return nil;	# not generated: its counters do not count either
	}
	fixup(st, parent, bp, nil, 0);
	if(anchidx != nil)
		anchored(st, mds, n, anchidx, parent, bp, ctx, nil, 0);
	return st;
}

candgen := 0;

candidates(m: ref M, idx: ref Index, n: int): list of ref Entry
{
	d := m.d;
	candgen++;
	r := idx.other;
	nd := d.nodes[n];
	nm := nd.name;
	if(nd.ns != Dom->HTML)
		nm = lower(nm);
	r = appendmatching(idx.tag[strhash(nm, Nbucket)], r, nm);
	if((id := d.attr(n, "id")) != nil)
		r = appendmatching(idx.id[strhash(id, Nbucket)], r, id);
	for(cl := classesof(m, n); cl != nil; cl = tl cl)
		if(hd cl != "")
			r = appendmatching(idx.class[strhash(hd cl, Nbucket)], r, hd cl);
	for(al := nd.attrs; al != nil; al = tl al) {
		an := lower((hd al).t0);
		r = appendmatching(idx.attr[strhash(an, Nbucket)], r, an);
	}
	if(parentel(d, n) == 0)
		r = appendmatching(idx.attr[strhash(":root", Nbucket)], r, ":root");
	return r;
}

# The rules that match n, straight from its buckets (as candidates gives
# them, but with no list made of those that do not match: hundreds an
# element, on some pages)
matchedof(m: ref M, idx: ref Index, n: int, filter: array of int): list of ref Entry
{
	d := m.d;
	candgen++;
	r := trybucket(m, idx.other, nil, n, filter, nil);
	nd := d.nodes[n];
	nm := nd.name;
	if(nd.ns != Dom->HTML)
		nm = lower(nm);
	if(nd.ns < 0 || nd.ns >= Dom->OtherNS)
		nm = localpart(nm);
	r = trybucket(m, idx.tag[strhash(nm, Nbucket)], nm, n, filter, r);
	if((id := d.attr(n, "id")) != nil)
		r = trybucket(m, idx.id[strhash(id, Nbucket)], id, n, filter, r);
	for(cl := classesof(m, n); cl != nil; cl = tl cl)
		if(hd cl != "")
			r = trybucket(m, idx.class[strhash(hd cl, Nbucket)], hd cl, n, filter, r);
	for(al := nd.attrs; al != nil; al = tl al) {
		an := lower((hd al).t0);
		r = trybucket(m, idx.attr[strhash(an, Nbucket)], an, n, filter, r);
	}
	if(parentel(d, n) == 0)
		r = trybucket(m, idx.attr[strhash(":root", Nbucket)], ":root", n, filter, r);
	return r;
}

trybucket(m: ref M, l: list of ref Entry, key: string, n: int, filter: array of int, r: list of ref Entry): list of ref Entry
{
	for(; l != nil; l = tl l) {
		e := hd l;
		if(key != nil && e.key != nil && e.key != key || e.mark == candgen)
			continue;
		e.mark = candgen;
		if(e.anc != nil && !bloomok(filter, e.anc))
			continue;
		if(e.scope != nil) {
			if((ne := applies(m, e, n, n)) != nil && (e.cq == nil || e.sel.pseudo != nil || cqmatch(m, n, e.cq, 0)))
				r = ne :: r;
		} else if(matchsel(m, e.sel, n) && (e.cq == nil || e.sel.pseudo != nil || cqmatch(m, n, e.cq, 0)))
			r = e :: r;
	}
	return r;
}

# the entries of bucket l indexed by key (or by several keys), not yet in r
appendmatching(l, r: list of ref Entry, key: string): list of ref Entry
{
	for(; l != nil; l = tl l) {
		e := hd l;
		if(e.key != nil && e.key != key)
			continue;
		if(e.mark != candgen) {
			e.mark = candgen;
			r = e :: r;
		}
	}
	return r;
}

sortmd(l: list of ref Md, n: int): array of ref Md
{
	a := array[n] of ref Md;
	for(i := 0; l != nil; l = tl l)
		a[i++] = hd l;
	msort(a, array[n] of ref Md);
	for(i = 0; i < n; i++)
		if(isrevrule(a[i].decl.val))
			return unruled(a);
	return a;
}

isrevrule(v: array of ref Tok): int
{
	return len v == 1 && v[0].kind == Kident && len v[0].s == 11 && lower(v[0].s) == "revert-rule";
}

# a's declarations of revert-rule each with the value the cascade has
# without its rule (Cascade 5 7.3.3), unset if there is none or what is
# reverted to reverts to it.  A shorthand's is its longhands', as they
# may come of several rules
unruled(a: array of ref Md): array of ref Md
{
	r: list of ref Md;
	for(i := 0; i < len a; i++) {
		m := a[i];
		if(!isrevrule(m.decl.val)) {
			r = m :: r;
			continue;
		}
		nms := longhands(m.decl.name, unsettok());
		if(len nms <= 1)
			nms = (m.decl.name, nil) :: nil;
		for(; nms != nil; nms = tl nms) {
			nm := (hd nms).t0;
			r = ref Md(m.tier, m.spec, m.order, ref Decl(nm, unruledval(a, i, nm), m.decl.important, 1), m.prox) :: r;
		}
	}
	b := array[len r] of ref Md;
	for(i = len b; r != nil; r = tl r)
		b[--i] = hd r;
	return b;
}

unsettok(): array of ref Tok
{
	return array[] of {ref Tok(Kident, "unset", 0.0, 0, nil, nil)};
}

unruledval(a: array of ref Md, i: int, nm: string): array of ref Tok
{
	lim := 1000;	# what is left is of the layers under it
	seen := i :: nil;	# those reverted, whose rules are not there
	for(;;) {
		v := valuein(a[i].decl, nm);
		k := i - 1;
		rule := 0;
		case iskeyword(v) {
		"revert-rule" =>
			rule = 1;
		"revert-layer" =>
			lim = layerof(a[i].tier);
			k = len a - 1;
		"revert" =>
			lim = Thost - 40;
			k = len a - 1;
		* =>
			return v;
		}
		for(; k >= 0; k--)
			if(layerof(a[k].tier) < lim && !(rule && samerule(a, k, seen)) && valuein(a[k].decl, nm) != nil)
				break;
		if(k < 0 || inints(k, seen))
			return unsettok();
		seen = k :: seen;
		i = k;
	}
}

inints(n: int, l: list of int): int
{
	for(; l != nil; l = tl l)
		if(hd l == n)
			return 1;
	return 0;
}

samerule(a: array of ref Md, k: int, l: list of int): int
{
	for(; l != nil; l = tl l) {
		m := a[hd l];
		if((m.order ^ a[k].order) >> 10 == 0 && layerof(m.tier) == layerof(a[k].tier) &&
		   (m.spec == Tstyleattr) == (a[k].spec == Tstyleattr))
			return 1;
	}
	return 0;
}

# the tier a declaration would have were it not !important
layerof(t: int): int
{
	if(t >= 800 && t <= 840)
		return Thost - (t - 800);
	if(t >= 500 && t < 800)
		return implayer(t);
	if(t > 400 && t < 500)
		return Tpart + 499 - t;
	if(t == 900)
		return Tua;
	return t;
}

# what the declaration gives the longhand (or custom property) nm, nil
# if nothing
valuein(d: ref Decl, nm: string): array of ref Tok
{
	if(d.name == nm)
		return d.val;
	if(d.name == "all") {
		if(prefix(nm, "--") || nm == "direction" || nm == "unicode-bidi")
			return nil;
		return d.val;
	}
	if(prefix(d.name, "--") || prefix(nm, "--") || shorthand(d.name) == nil && alias(d.name) == d.name)
		return nil;
	v := d.val;
	if(isrevrule(v))
		v = unsettok();
	for(l := longhands(d.name, v); l != nil; l = tl l)
		if((hd l).t0 == nm) {
			if(isrevrule(d.val))
				return d.val;
			return (hd l).t1;
		}
	return nil;
}

mdless(x, y: ref Md): int
{
	if(x.tier != y.tier)
		return x.tier < y.tier;
	if(x.spec != y.spec)
		return x.spec < y.spec;
	if(x.prox != y.prox)
		return x.prox > y.prox;	# the nearer scope's wins (Cascade 6 �2.5.2)
	return x.order < y.order;
}

Noscope: con 16r7FFFFFFF;

proxof(e: ref Entry): int
{
	if(e.scope == nil)
		return Noscope;
	return e.prox;
}

msort(a, t: array of ref Md)
{
	n := len a;
	if(n < 2)
		return;
	if(n < 12) {
		for(i := 1; i < n; i++)
			for(j := i; j > 0 && mdless(a[j], a[j-1]); j--)
				(a[j], a[j-1]) = (a[j-1], a[j]);
		return;
	}
	h := n/2;
	msort(a[0:h], t[0:h]);
	msort(a[h:], t[h:]);
	i := 0;
	j := h;
	k := 0;
	while(i < h && j < n)
		if(mdless(a[j], a[i]))
			t[k++] = a[j++];
		else
			t[k++] = a[i++];
	while(i < h)
		t[k++] = a[i++];
	while(j < n)
		t[k++] = a[j++];
	a[0:] = t[0:n];
}

attrlength(v: string, st, root: ref St, env: ref Env): (int, real)
{
	(ok, l, pct) := attrcalc(v, st, root, env);
	if(!ok || pct != 0.0)
		return (0, 0.0);
	return (1, l);
}

# the same, of what may have a percentage in it: pixels, and that
cqfor(d: ref Doc, n: int, c: ref Computed)
{
	(docsib, sibnode) = (d, n);
	if(c != nil)
		cqcomp = c;
}

attrcalc(v: string, st, root: ref St, env: ref Env): (int, real, real)
{
	t := nows(css->tokenize(v));
	if(len t != 1 || t[0].kind == Kpercent)
		return (0, 0.0, 0.0);
	if(t[0].kind == Knumber)
		return (1, t[0].n, 0.0);
	setdpr(env);
	e := ref *env;
	e.dpr *= st.zoom;
	rfs := 16.0 * dpr;
	if(root != nil)
		rfs = root.fontsize / root.zoom;
	ctx := ref Ctx(st.fontsize, rfs * st.zoom, lineheightpx(st), e, 0, st.family, st.weight, st.fontstyle != FSnormal, 1.0, uprightic(st), root);
	if(root != nil && root.zoom != st.zoom)
		ctx.root = rezoom(root, st.zoom / root.zoom);
	(ok, l) := length(t, ctx);
	if(!ok || l.kind != Lpx)
		return (0, 0.0, 0.0);
	u := lower(t[0].s);
	if(t[0].kind == Css->Kdimension && len u > 1 && (u[0] == 'v' || len u > 2 && u[1] == 'v'))
		return (1, l.px / dpr, l.pct);	# (the viewport's, which no zoom makes larger: css-viewport/zoom/svg)
	return (1, l.px / e.dpr, l.pct);
}

# zoom (Viewport 1 §3): the element is styled as on a screen of that
# many more device pixels to the px, on a parent whose lengths, those it
# inherits, are as much longer
cascade(mds: array of ref Md, parent: ref St, ctx: ref Ctx): ref St
{
	st := cascade0(mds, parent, ctx);
	if(askfor != nil && parent == askpar) {
		if(askseen != nil)
			for(i := 0; i < len mds; i++) {
				nm := mds[i].decl.name;
				seenname(askseen, nm);
				if(prefix(nm, "-webkit-"))
					seenname(askseen, nm[8:]);
			}
		answer(mds, st, ctx);
	}
	return st;
}

# What a declaration of a property St has no place for comes to: the
# properties the engine does nothing with are kept nowhere, and worked
# out for the one element when asked (declared, for getComputedStyle)
askfor: list of string;	# the property and what sets it
askseen: array of list of string;	# the names any rule on it or what it is in sets, as they are come to
# those names of the last element asked of, while nothing has changed: a
# page that asks for all of a style asks for hundreds that none sets
askedof: (ref Doc, int, int, int, string, ref Styles, ref Env, array of int, array of list of string);

seenname(h: array of list of string, nm: string)
{
	k := strhash(nm, len h);
	if(!hasname(h[k], nm))
		h[k] = nm :: h[k];
}
askinh: int;
askpse: string;	# the pseudo-element asked of, if one is,
asknode, askgot: int;	# what it is of, and whether it has been styled
askpar: ref St;		# the style of the parent of the one now styled
askwas, askval: (string, array of ref Tok);	# the parent's, and its own

declared(d: ref Doc, s: ref Styles, env: ref Env, n: int, pse: string, names: list of string, inh: int): (string, string)
{
	(askfor, askinh, askpse, asknode, askgot) = (names, inh, pse, n, 0);
	askwas = askval = (nil, nil);
	askseen = nil;
	{	# (what moves is put on the document, or begun, by what counts in gen or changed)
		(od, og, oc, on, op, os, oe, ost, h) := askedof;
		if(h != nil && od == d && og == d.gen && oc == d.nchanged && on == n && op == pse && os == s && oe == env && ost == pstate) {
			# (nor what all sets: a keyword, for one none names the same nothing)
			for(l := names; l != nil; l = tl l)
				if(hasname(h[strhash(hd l, len h)], hd l) || isdrawn(hd l) && insvg(d, n))	# (an SVG's attributes are read for what is asked: svghint)
					break;
			if(l == nil) {
				askfor = nil;
				return (nil, nil);
			}
		} else
			askseen = array[61] of list of string;
	}
	{
		elementin(d, s, env, n, 1);
	} exception {
	"*" =>
		(askfor, askseen) = (nil, nil);
		raise;
	}
	if(pse != nil && !askgot && !inh)
		askval = (nil, nil);	# (no rule of its own)
	(nm, v) := askval;
	(askfor, askpar) = (nil, nil);
	askwas = askval = (nil, nil);
	if(askseen != nil)
		askedof = (d, d.gen, d.nchanged, n, pse, s, env, pstate, askseen);
	askseen = nil;
	return (nm, css->tostring(v));
}

answer(mds: array of ref Md, st: ref St, ctx: ref Ctx)
{
	askval = (nil, nil);
	if(askinh)
		askval = askwas;
	(below, only) := (16r7fffffff, 0);	# (revert and revert-layer: those of a tier under below, the normal ones)
	for(i := len mds - 1; i >= 0; i--) {
		dl := mds[i].decl;
		nm := dl.name;
		if(only && (mds[i].tier >= below || mds[i].tier >= 500))
			continue;
		if(prefix(nm, "-webkit-") && !hasname(askfor, nm))
			nm = nm[8:];
		if(nm != "all" && !hasname(askfor, nm))
			continue;
		v := dl.val;
		if(hasvar(v)) {
			ok: int;
			(ok, v) = subvars(v, nil, st.vars, nil);
			if(!ok)
				return;	# (as if unset)
		}
		v = trim(v);
		case w := iswide(v) {
		"" =>
			if(nm == "all")
				continue;
			w1 := worked(sibnumbers(v), ctx);
			if(neverneg(nm))
				w1 = clamped(nm, v, w1, ctx);
			askval = (nm, plainlens(wholesof(nm, w1), ctx));
		"inherit" =>
			askval = askwas;
		"initial" =>
			askval = (nil, nil);
		"revert" =>
			(below, only) = (Thost - 40, 1);
			continue;
		"revert-layer" =>
			below = mds[i].tier;
			if(below >= 800 && below < 900)
				below = Thost - (below - 800);
			else if(below >= 500 && below < 800)
				below = implayer(below);
			only = 1;
			continue;
		}
		return;
	}
}

hasname(l: list of string, s: string): int
{
	for(; l != nil; l = tl l)
		if(hd l == s)
			return 1;
	return 0;
}

# v with its lengths in the page's px, its times in s
plainlens(v: array of ref Tok, ctx: ref Ctx): array of ref Tok
{
	r := array[len v] of ref Tok;
	for(i := 0; i < len v; i++) {
		t := v[i];
		if(t.kind == Kdimension && t.s != "px" && lenunit(lower(t.s)) || t.kind == Kfunction && ismath(t.s)) {
			(ok, l) := length(array[] of {t}, ctx);
			if(ok && l.kind == Lpx && l.pct == 0.0)
				t = ref Tok(Kdimension, "px", l.px / dpr, 0, nil, nil);
		} else if(t.kind == Kdimension && lower(t.s) == "ms")
			t = ref Tok(Kdimension, "s", t.n / 1000.0, 0, nil, nil);
		else if(t.kids != nil)
			t = ref Tok(t.kind, t.s, t.n, t.flag, plainlens(t.kids, ctx), t.raw);
		r[i] = t;
	}
	return r;
}

cascade0(mds: array of ref Md, parent: ref St, ctx: ref Ctx): ref St
{
	pz := 1.0;
	if(parent != nil)
		pz = parent.zoom;
	(z, own) := (pz, 1.0);
	for(i := 0; i < len mds; i++) {
		nm := mds[i].decl.name;
		if(nm[0] == 'z' && nm == "zoom") {
			v := nows(mds[i].decl.val);
			if(len v == 1 && v[0].kind == Kident && lower(v[0].s) == "inherit") {
				own = 1.0;
				if(parent != nil)
					own = parent.zoomown;
			} else {
				(ok, n) := zoomvalue(v, ctx);
				if(!ok)
					continue;
				own = n;
			}
			z = pz * own;
		}
	}
	if(z == 1.0 && pz == 1.0)
		return cascade1(mds, parent, ctx);
	(oenv, odpr, oinit, orfs, oroot) := (ctx.env, dpr, initial, ctx.rootfs, ctx.root);
	ctx.env = ref *oenv;
	ctx.env.dpr = oenv.dpr * z;
	dpr = odpr * z;
	if(zoominit == nil || zoominitz != dpr) {
		zoominit = St.new();
		zoominitz = dpr;
	}
	initial = zoominit;
	rz := 1.0;
	if(oroot != nil)
		rz = oroot.zoom;
	ctx.rootfs = orfs * z / rz;
	if(oroot != nil && z != rz)
		ctx.root = rezoom(oroot, z / rz);
	if(parent != nil && z != pz) {
		zoomlh = lineheightpx(parent) * z / pz;
		parent = rezoom(parent, z / pz);
	}
	st: ref St;
	{
		st = cascade1(mds, parent, ctx);
	} exception {
	"*" =>
		(ctx.env, dpr, initial, ctx.rootfs, ctx.root) = (oenv, odpr, oinit, orfs, oroot);
		raise;
	}
	(ctx.env, dpr, initial, ctx.rootfs, ctx.root) = (oenv, odpr, oinit, orfs, oroot);
	st.zoom = z;
	st.zoomown = own;
	return st;
}
zoomlh := 0.0;	# the parent's line's height, for the next cascade1: at its own size, a normal one is not so many times as tall at a zoom
zoominit: ref St;	# the initial values at a zoom, that of the last styled
zoominitz: real;

zoomnum(v: array of ref Tok): array of ref Tok
{
	x := nows(v);
	if(ident(v) == "normal")
		return array[] of {num1(1.0)};
	if(len x == 1 && x[0].kind == Kpercent)
		return array[] of {num1(x[0].n / 100.0)};
	return v;
}

zoomvalue(v: array of ref Tok, ctx: ref Ctx): (int, real)
{
	if(len v != 1)
		return (0, 1.0);
	if(v[0].kind == Kident)
		case lower(v[0].s) {
		"normal" or "initial" or "unset" or "revert" or "revert-layer" or "reset" =>
			return (1, 1.0);
		}
	(ok, n) := number(v, ctx);
	if(!ok) {
		l: Len;
		(ok, l) = length(v, ctx);
		if(!ok || l.kind != Lpx || l.px != 0.0)
			return (0, 1.0);
		n = l.pct / 100.0;
	}
	if(n < 0.0)
		return (0, 1.0);
	if(n == 0.0)
		n = 1.0;
	return (1, n);
}

# st with its lengths k times as long
rezoom(st: ref St, k: real): ref St
{
	s := ref *st;
	s.width = zl(s.width, k); s.height = zl(s.height, k);
	s.minwidth = zl(s.minwidth, k); s.minheight = zl(s.minheight, k);
	s.maxwidth = zl(s.maxwidth, k); s.maxheight = zl(s.maxheight, k);
	s.mt = zl(s.mt, k); s.mr = zl(s.mr, k); s.mb = zl(s.mb, k); s.ml = zl(s.ml, k);
	s.pt = zl(s.pt, k); s.pr = zl(s.pr, k); s.pb = zl(s.pb, k); s.pl = zl(s.pl, k);
	(s.bt, s.br, s.bb, s.bl) = (zi(s.bt, k), zi(s.br, k), zi(s.bb, k), zi(s.bl, k));
	if(s.bkeep != nil) {
		b := array[len s.bkeep] of int;
		b[0:] = s.bkeep;
		for(i := 0; i < 4; i++)
			b[i] = zi(b[i], k);
		s.bkeep = b;
	}
	s.rtl = zl(s.rtl, k); s.rtr = zl(s.rtr, k); s.rbr = zl(s.rbr, k); s.rbl = zl(s.rbl, k);
	s.ry = zla(s.ry, k);
	s.top = zl(s.top, k); s.right = zl(s.right, k); s.bottom = zl(s.bottom, k); s.left = zl(s.left, k);
	s.shadows = zshadows(s.shadows, k);
	s.textshadows = zshadows(s.textshadows, k);
	(s.outlinew, s.outlineoff) = (zi(s.outlinew, k), zi(s.outlineoff, k));
	s.fontsize *= k;
	s.lineheight = zl(s.lineheight, k);
	s.indent = zl(s.indent, k);
	s.letterspacing *= k; s.lsabs *= k;
	s.wordspacing *= k; s.wsabs *= k;
	s.valignlen = zl(s.valignlen, k);
	s.vasaid = zl(s.vasaid, k);
	if(s.tabsize < 0.0)
		s.tabsize *= k;	# (a length)
	if(s.tline != nil && s.tline.vinset != nil) {
		il: list of (Len, Len);
		for(l := s.tline.vinset; l != nil; l = tl l)
			il = (zl((hd l).t0, k), zl((hd l).t1, k)) :: il;
		s.tline = ref *s.tline;
		s.tline.vinset = nil;
		for(; il != nil; il = tl il)
			s.tline.vinset = hd il :: s.tline.vinset;
	}
	s.basis = zl(s.basis, k);
	s.rowgap = zl(s.rowgap, k); s.colgap = zl(s.colgap, k);
	s.spacingx *= k; s.spacingy *= k;
	s.colwidth = zl(s.colwidth, k); s.colheight = zl(s.colheight, k);
	s.tx = zl(s.tx, k); s.ty = zl(s.ty, k);
	s.tox = zl(s.tox, k); s.toy = zl(s.toy, k); s.toz *= k;
	if(s.persp > 0.0)
		s.persp *= k;
	s.perspx = zl(s.perspx, k); s.perspy = zl(s.perspy, k);
	s.cisw = zl(s.cisw, k); s.cish = zl(s.cish, k);
	s.objx = zl(s.objx, k); s.objy = zl(s.objy, k);
	s.shapemargin = zl(s.shapemargin, k);
	s.clipmargin = zi(s.clipmargin, k);
	if(s.smargin != nil) {
		b := array[len s.smargin] of int;
		for(i := 0; i < len b; i++)
			b[i] = zi(s.smargin[i], k);
		s.smargin = b;
	}
	s.spadding = zla(s.spadding, k);
	s.cliprect = zla(s.cliprect, k);
	if(s.bimage != nil) {
		s.bimage = ref *s.bimage;
		s.bimage.width = zla(s.bimage.width, k);
		s.bimage.outset = zla(s.bimage.outset, k);
		if(s.bimage.src != nil)
			s.bimage.src = ztoks(array[] of {s.bimage.src}, k)[0];
	}
	if(s.td != nil) {
		s.td = ref *s.td;
		s.td.thick = zl(s.td.thick, k);
		s.td.inset = zla(s.td.inset, k);
	}
	if(s.tu != nil) {
		s.tu = ref *s.tu;
		s.tu.off = zl(s.tu.off, k);
	}
	if(s.rules != nil) {
		r := array[len s.rules] of ref Grule;
		for(i := 0; i < len r; i++)
			if(s.rules[i] != nil) {
				r[i] = ref *s.rules[i];
				if(r[i].w != nil) {
					w := array[len r[i].w] of ref Rval;
					for(j := 0; j < len w; j++)
						if(r[i].w[j] != nil) {
							w[j] = ref *r[i].w[j];
							w[j].v = array[len r[i].w[j].v] of int;
							for(q := 0; q < len w[j].v; q++)
								w[j].v[q] = zi(r[i].w[j].v[q], k);
						}
					r[i].w = w;
				}
				r[i].inset = zla(r[i].inset, k);
			}
		s.rules = r;
	}
	s.bg = zbg(s.bg, k);
	s.mask = zbg(s.mask, k);
	s.clip = zshape(s.clip, k);
	s.tolerance = zl(s.tolerance, k);
	if(s.bshape != nil) {
		sh := array[len s.bshape] of ref Bshape;
		for(i := 0; i < len sh; i++)
			sh[i] = zshape(s.bshape[i], k);
		s.bshape = sh;
	}
	s.motion = zmotion(s.motion, k);
	s.shapeout = zshape(s.shapeout, k);
	s.viewbox = zshape(s.viewbox, k);
	s.filter = zfilt(s.filter, k);
	s.behind = zfilt(s.behind, k);
	s.gridcols = ztoks(s.gridcols, k);
	s.gridrows = ztoks(s.gridrows, k);
	s.autocols = ztoks(s.autocols, k);
	s.autorows = ztoks(s.autorows, k);
	s.content = ztoks(s.content, k);
	if(s.listimage != nil)
		s.listimage = ztoks(array[] of {s.listimage}, k)[0];
	s.tfs = ztfs(s.tfs, k);
	s.tfown = ztfs(s.tfown, k);
	if(s.itrans != nil)
		s.itrans = ztf(s.itrans, k);
	return s;
}

zbg(a: array of ref Bg, k: real): array of ref Bg
{
	if(a == nil)
		return nil;
	r := array[len a] of ref Bg;
	for(i := 0; i < len a; i++) {
		b := ref *a[i];
		b.posx = zl(b.posx, k); b.posy = zl(b.posy, k);
		b.sizex = zl(b.sizex, k); b.sizey = zl(b.sizey, k);
		if(b.img != nil && b.img.kind == Kfunction)
			b.img = ref Tok(b.img.kind, b.img.s, b.img.n, b.img.flag, ztoks(b.img.kids, k), b.img.raw);
		r[i] = b;
	}
	return r;
}

# the px among tokens that lentoks has made px of
ztoks(a: array of ref Tok, k: real): array of ref Tok
{
	if(a == nil)
		return nil;
	r := array[len a] of ref Tok;
	for(i := 0; i < len a; i++) {
		t := a[i];
		if(t.kind == Kdimension && t.s == "px")
			t = ref Tok(t.kind, t.s, t.n * k, t.flag, nil, nil);
		else if(t.kids != nil)
			t = ref Tok(t.kind, t.s, t.n, t.flag, ztoks(t.kids, k), t.raw);
		r[i] = t;
	}
	return r;
}

zmotion(m: ref Motion, k: real): ref Motion
{
	if(m == nil)
		return nil;
	m = ref *m;
	m.path = zshape(m.path, k);
	m.atx = zl(m.atx, k); m.aty = zl(m.aty, k);
	m.dist = zl(m.dist, k);
	m.ax = zl(m.ax, k); m.ay = zl(m.ay, k);
	m.px = zl(m.px, k); m.py = zl(m.py, k);
	return m;
}

zshape(b: ref Bshape, k: real): ref Bshape
{
	if(b == nil)
		return nil;
	b = ref *b;
	b.l = zla(b.l, k);
	b.round = zla(b.round, k);
	b.scale *= k;
	r: list of ref Shcmd;
	for(l := b.cmds; l != nil; l = tl l) {
		c := ref *hd l;
		c.l = zla(c.l, k);
		r = c :: r;
	}
	for(b.cmds = nil; r != nil; r = tl r)
		b.cmds = hd r :: b.cmds;
	return b;
}

zfilt(a: array of Filt, k: real): array of Filt
{
	if(a == nil)
		return nil;
	r := array[len a] of Filt;
	r[0:] = a;
	for(i := 0; i < len r; i++)
		if(r[i].op == Fblur || r[i].op == Fshadow) {
			r[i].v *= k;
			r[i].x *= k;
			r[i].y *= k;
		}
	return r;
}

ztfs(a: array of ref Tf, k: real): array of ref Tf
{
	if(a == nil)
		return nil;
	r := array[len a] of ref Tf;
	for(i := 0; i < len a; i++)
		r[i] = ztf(a[i], k);
	return r;
}

ztf(t: ref Tf, k: real): ref Tf
{
	t = ref *t;
	v := array[len t.v] of real;
	v[0:] = t.v;
	case t.kind {
	TFtranslate or TFpersp =>
		t.x = zl(t.x, k);
		t.y = zl(t.y, k);
		for(i := 0; i < len v; i++)
			v[i] *= k;
	TFmatrix =>
		for(i := 4; i < len v; i++)
			v[i] *= k;
	TFmatrix3d =>
		for(i := 0; i < 3 && len v == 16; i++) {
			v[12+i] *= k;
			v[4*i+3] /= k;
		}
	TFmix =>
		t.a = ztfs(t.a, k);
		t.b = ztfs(t.b, k);
	}
	if(t.v != nil)
		t.v = v;
	return t;
}

zl(l: Len, k: real): Len
{
	case l.kind {
	Lpx =>
		l.px *= k;
	Lcalc =>
		l.e = zexpr(l.e, k);
	}
	return l;
}

# a calculation, the lengths in it k times as long, its percentages and
# numbers as they were
zexpr(e: ref Expr, k: real): ref Expr
{
	if(e == nil || e.op == 'k')
		return e;
	n := ref *e;
	if(e.op == 'n')
		n.px *= k;
	if(e.kids != nil) {
		n.kids = array[len e.kids] of ref Expr;
		for(i := 0; i < len e.kids; i++)
			n.kids[i] = zexpr(e.kids[i], k);
	}
	return n;
}

zla(a: array of Len, k: real): array of Len
{
	if(a == nil)
		return nil;
	r := array[len a] of Len;
	for(i := 0; i < len a; i++)
		r[i] = zl(a[i], k);
	return r;
}

# a width in whole pixels: none lost to nothing
zi(n: int, k: real): int
{
	if(n == 0)
		return 0;
	r := int math->floor(real n * k);
	if(r == 0 && n > 0)
		r = 1;
	return r;
}

zshadows(a: array of ref Shadow, k: real): array of ref Shadow
{
	if(a == nil)
		return nil;
	r := array[len a] of ref Shadow;
	for(i := 0; i < len a; i++)
		r[i] = ref Shadow(a[i].x * k, a[i].y * k, a[i].blur * k, a[i].spread * k, a[i].color, a[i].inset, a[i].exact);
	return r;
}

cascade1(mds: array of ref Md, parent: ref St, ctx: ref Ctx): ref St
{
	curmds = mds;
	accentpar = parent;
	st := inherit(parent);
	pfs := 16.0 * dpr;
	if(parent != nil)
		pfs = parent.fontsize;
	# color-scheme, before any colour, a registered custom property's too: light-dark() is resolved with the
	# element's own (Color Adjust 1 §2.1), not the page's
	if(parent == nil)
		st.dark = metadark;
	for(i := 0; i < len mds; i++)
		if(mds[i].decl.name == "color-scheme")
			st.dark = schemeof(mds[i].decl.val, parent, ctx.env);
	schemedark = st.dark;
	if(parent == nil && st.dark)
		st.color = int 16rFFFFFFFF;	# CanvasText, the initial colour
	# custom properties
	custom: list of (string, array of ref Tok);
	varsunder = nil;
	for(i = 0; i < len mds; i++) {
		nm := mds[i].decl.name;
		if(prefix(nm, "--")) {
			custom = (nm, revertedvar(mds, i)) :: custom;
			# where var() may leave the word alone, what it would be
			dv := trim(mds[i].decl.val);
			while(len dv > 0 && dv[len dv-1].kind == Kfunction && dv[len dv-1].s == "var" && len dv[len dv-1].kids > 1)
				dv = trim(dv[len dv-1].kids);	# (its fallback)
			if(len dv > 1 && dv[len dv-1].kind == Kident && ((rw := lower(dv[len dv-1].s)) == "revert-layer" || rw == "revert")) {
				was := mds[i];
				mds[i] = ref Md(was.tier, was.spec, was.order, ref Decl(nm, dv[len dv-1:], 0, 1), was.prox);
				fb := revertedvar(mds, i);
				mds[i] = was;
				if(iswide(fb) == nil)
					varsunder = (nm, fb) :: varsunder;
			}
		}
	}
	pvars := st.vars;
	if(curprops != nil)
		st.vars = regvars(st.vars, parent == nil);
	bvars := st.vars;
	ctxnow = ctx;
	unsettled = 0;
	fontcyc = nil;
	if(custom != nil) {
		if(curprops != nil) {
			fontphase = 2r11;
			if(parent == nil)
				fontphase = 2r1111;
		}
		st.vars = setvars(bvars, custom, pvars);
		fontphase = 0;
	}
	# the writing mode and direction first: they say which sides the
	# logical properties are
	for(i = 0; i < len mds; i++)
		if(mds[i].decl.name == "writing-mode" || mds[i].decl.name == "direction" || mds[i].decl.name == "text-orientation")
			applydecl(st, mds[i].decl, parent, ctx);
	ctx.upright = uprightic(st);
	if(ctx.upright && st.torient == 1)
		ctx.upright = 1;
	# vi and vb are the element's own axes (viewport-units-writing-mode-font-size)
	if(st.wmode != WMhtb)
		ctx.pct |= 2;
	else
		ctx.pct &= ~2;
	# the font first, for em, ex and ch units; a font-size in those
	# units is the parent's
	ctx.fs = pfs;
	pst := parent;
	if(pst == nil)
		pst = initial;
	ctx.fam = pst.family;
	ctx.weight = pst.weight;
	ctx.italic = pst.fontstyle != FSnormal;
	plh := lineheightpx(pst);	# and in lh the parent's line's (it was the last element cascaded's)
	if(zoomlh > 0.0)
		plh = zoomlh;
	zoomlh = 0.0;
	ctx.lh = plh;
	if(parent == nil)	# the root: rem and rlh in its font-size are of the initial values, and after it of its own (Values 4 6.1.2)
		(ctx.rootfs, ctx.root) = (initial.fontsize, nil);
	for(i = 0; i < len mds; i++)
		if(mds[i].decl.name == "math-depth")	# (font-size: math goes by it)
			applydecl(st, mds[i].decl, parent, ctx);
	for(i = 0; i < len mds; i++) {
		nm := mds[i].decl.name;
		if(nm == "font-size" || nm == "font" || nm == "all" ||
		   nm == "font-family" || nm == "font-weight" || nm == "font-style" || parentfont(nm))
			applydecl(st, mds[i].decl, parent, ctx);
	}
	if(st.fskw > 0.0)
		st.fontsize = st.fskw * mediumsize(st.family);
	if(st.lspct != 0.0)
		st.letterspacing = st.lsabs + st.lspct * st.fontsize;
	if(st.wspct != 0.0)
		st.wordspacing = st.wsabs + st.wspct * st.fontsize;	# (a percentage inherits as one: word-spacing-percent-001)
	ctx.fs = st.fontsize;
	if(parent == nil)
		ctx.rootfs = st.fontsize;
	ctx.fam = st.family;
	ctx.weight = st.weight;
	ctx.italic = st.fontstyle != FSnormal;
	if(unsettled) {
		unsettled = 0;
		for(fl := fontcyc; fl != nil; fl = tl fl)
			fontcycle(hd fl, custom, st.vars);
		fontphase = 2r10;
		if(parent == nil)
			fontphase = 2r1010;
		st.vars = setvars(bvars, custom, pvars);
		fontphase = 0;
	}
	# ex and ch are the adjusted font's (font-size-adjust-units-001)
	ctx.mscale = 1.0;
	if(st.fsadjkind >= 0 && st.fsadj >= 0.0 && fontmetrics != nil && st.fontsize > 0.0) {
		(xh, zw) := fontmetrics(st.family, st.weight, st.fontstyle != FSnormal, st.fontsize);
		a := 0.0;
		case st.fsadjkind {
		FAex => a = xh;
		FAch =>
			a = zw;
			if(a < 0.0)
				a = 0.5 * st.fontsize;
		}
		if(a > 0.0)
			ctx.mscale = st.fsadj * st.fontsize / a;
	}
	# then the line height, for lh units (its own lh is the parent's)
	ctx.lh = plh;
	fcyc := fontcyc;
	badlh := 0;
	for(i = 0; i < len mds; i++)
		if(mds[i].decl.name == "line-height") {
			applydecl(st, mds[i].decl, parent, ctx);
			badlh = fontcyc != fcyc;
		}
	ctx.lh = lineheightpx(st);
	if(parent == nil)
		ctx.root = st;
	if(unsettled || fontcyc != nil) {
		unsettled = 0;
		for(fl := fontcyc; fl != nil; fl = tl fl)
			fontcycle(hd fl, custom, st.vars);
		st.vars = setvars(bvars, custom, pvars);
		fontcyc = nil;
	}
	anyall := 0;
	for(i = 0; i < len mds; i++)
		if(mds[i].decl.name == "all")
			anyall = 1;
	for(i = 0; i < len mds; i++) {
		nm := mds[i].decl.name;
		if((nm == "writing-mode" || nm == "direction") && !anyall)
			continue;	# (settled above: one that loses must not turn the logical properties before the one that wins)
		if(nm == "font")	# its line-height's em is this element's font size
			applyonly(st, mds[i].decl, parent, ctx, "line-height");
		else if(nm == "line-height") {	# in cascade order with font's, its lh the parent's
			if(badlh)
				continue;
			ctx.lh = plh;
			if(parent == nil)
				ctx.root = nil;
			applydecl(st, mds[i].decl, parent, ctx);
			ctx.lh = lineheightpx(st);
			if(parent == nil)
				ctx.root = st;
		} else if(nm == "all") {
			# the font is settled, by what came after it too
			# (textarea { all: unset; font-size: 3em })
			(fz, fk, ff) := (st.fontsize, st.fskw, st.family);
			fsaid := st.famsaid;
			(fw, fi) := (st.weight, st.fontstyle);
			applydecl(st, mds[i].decl, parent, ctx);
			(st.fontsize, st.fskw, st.family) = (fz, fk, ff);
			st.famsaid = fsaid;
			(st.weight, st.fontstyle) = (fw, fi);
		} else if(nm != "font-size" && nm != "font-family" && nm != "font-weight" &&
		   nm != "font-style" && (anyall || !parentfont(nm)) && !prefix(nm, "--")) {
			# (a ::part() rule's counter styles are its own tree's:
			# shadow-dom-part)
			(cs, t) := (csscope, mds[i].tier);
			if(t >= 400 && t < 500)
				t = Tpart + 499 - t;
			if(t >= Tpart && t < 399 && partscopes != nil)
				csscope = partscopes[(t - Tpart)/30];
			t = mds[i].tier;
			tlmark = "";
			if(t >= Thost - 40 && t <= Thost || t >= 800 && t <= 840)
				tlmark = "\u0002";
			else if(t >= Tpart && t < 398 || t > 400 && t < 500)
				tlmark = "\u0003";
			applydecl(st, mds[i].decl, parent, ctx);
			tlmark = "";
			csscope = cs;
		}
	}
	# whose the margins are: the last of each wins
	st.uamargin = 0;
	st.authored = 0;
	keeping := 0;
	for(i = 0; i < len mds; i++) {
		bits := 0;
		if(mds[i].decl.name == "all")
			st.authored = 0;
		else if(mds[i].tier != Tua && mds[i].tier != 399 && mds[i].tier != 398 && mds[i].tier != Tglide && (prefix(nm := mds[i].decl.name, "background") || prefix(nm, "border")) &&
		   nm != "border-collapse" && nm != "border-spacing" && nm != "border-shape" && nm != "background-blend-mode" && nm != "background-repeat")
			st.authored = !(len mds[i].decl.val == 1 && mds[i].decl.val[0].s == "revert");
		case mds[i].decl.name {
		"color-scheme" or "forced-color-adjust" or "interactivity" or "dominant-baseline" or "hyphenate-limit-lines" or
		"alignment-baseline" or "baseline-source" or "scroll-axis-lock" or "mask-border" or
		"mask-border-source" or "mask-border-slice" or "mask-border-width" or "mask-border-outset" or "mask-border-repeat" =>	keeping = 1;
		"margin" or "margin-block" or "all" =>	bits = 3;
		"margin-top" or "margin-block-start" =>	bits = 1;
		"margin-bottom" or "margin-block-end" =>	bits = 2;
		}
		if(bits == 0)
			continue;
		if(mds[i].tier == Tua)
			st.uamargin |= bits;
		else
			st.uamargin &= ~bits;
	}
	if(keeping || st.kept != nil)
		keep(mds, st, parent, ctx);
	return st;
}

# Settle this element's custom properties: winners in order, then var()
# among them resolved, with cycles making the property invalid.
# An element's custom properties: one table made from its parent's, not
# one per property (a page's root declares hundreds), and the element's
# own looked up by hash, as each may refer to the others
Raw: adt {
	tab:	array of list of (string, array of ref Tok);
};

# the others of the font's properties whose lengths are of the parent's font
parentfont(nm: string): int
{
	case nm {
	"font-size-adjust" or "font-stretch" or "font-width" or "font-feature-settings" or "font-variation-settings" =>
		return 1;
	}
	return 0;
}

# A registered property's lengths are settled as the custom properties
# are, and the font size, which em is of, is settled after them, by
# them: until it is, those in em and the like (bits of fontphase, by
# fontunit) are left marked, and a font size that asks for one has none
# (Properties and Values 1 §2.4.1).  They are settled again after it.
fontphase := 0;
unsettled := 0;
fontcyc: list of string;	# those the font was asked by, which are so in a cycle with it
Unsettled: con "\u0000font";

marked(v: array of ref Tok): int
{
	return len v == 1 && v[0].kind == Kdelim && v[0].s == Unsettled;
}

inphase(v: array of ref Tok): int
{
	for(i := 0; i < len v; i++)
		if(v[i].kind == Kdimension && (u := fontunit(v[i].s)) >= 1 && u <= 4 && fontphase & 1<<(u-1) || inphase(v[i].kids))
			return 1;
	return 0;
}

revertedvar(mds: array of ref Md, i: int): array of ref Tok
{
	# a custom property's value, revert's and revert-layer's that of the
	# last declaration under it (the word itself if there is none: unset)
	v := mds[i].decl.val;
	nm := mds[i].decl.name;
	for(k := i;;) {
		below := mds[k].tier;
		case iswide(v) {
		"revert" =>
			below = Thost - 40;
		"revert-layer" =>
			if(below >= 800 && below < 900)
				below = Thost - (below - 800);
			else if(below >= 500 && below < 800)
				below = implayer(below);
		* =>
			return v;
		}
		for(k--; k >= 0; k--)
			if(mds[k].tier < below && mds[k].tier < 500 && mds[k].decl.name == nm)
				break;
		if(k < 0)
			return v;
		v = mds[k].decl.val;
	}
}

setvars(parent: ref Vars, custom: list of (string, array of ref Tok), inh: ref Vars): ref Vars
{
	# custom is in reverse cascade order: the first of each name wins
	raw := ref Raw(array[Nvars] of list of (string, array of ref Tok));
	names: list of (string, array of ref Tok);
	for(l := custom; l != nil; l = tl l) {
		h := strhash((hd l).t0, Nvars);
		seen := 0;
		for(r := raw.tab[h]; r != nil; r = tl r)
			if((hd r).t0 == (hd l).t0) {
				seen = 1;
				break;
			}
		if(!seen) {
			raw.tab[h] = hd l :: raw.tab[h];
			names = hd l :: names;
		}
	}
	v := ref Vars(array[Nvars] of list of (string, array of ref Tok));
	if(parent != nil)
		v.tab[0:] = parent.tab;
	cycvars = nil;
	inhvars = inh;
	for(r := names; r != nil; r = tl r) {
		(nm, val) := hd r;
		sv := val;
		set := 0;
		if(len val == 1 && val[0].kind == Kident) {
			case lower(val[0].s) {
			"initial" =>
				sv = nil;
				set = 1;
			"inherit" =>
				sv = inh.get(nm);
				set = 1;
			"unset" or "revert" or "revert-layer" =>
				sv = parent.get(nm);
				set = 1;
			}
		}
		if(!set) {
			ok: int;
			fncalls = 0;
			(ok, sv) = subvars(css->rekey(nm, val, 1), raw, parent, nm :: nil);
			if(!ok || inlist(nm, cycvars) || inlist(nm, fontcyc))
				sv = nil;
			# a CSS-wide keyword that var() gave is that keyword
			# (Variables 1 §3; wide-keyword-fallback-002)
			tv := trim(sv);
			if(len tv == 1 && tv[0].kind == Kident)
				case lower(tv[0].s) {
				"initial" =>
					sv = nil;
				"revert" or "revert-layer" =>
					sv = parent.get(nm);
					for(ul := varsunder; ul != nil; ul = tl ul)
						if((hd ul).t0 == nm) {
							(nil, sv) = subvars(css->rekey(nm, (hd ul).t1, 1), raw, parent, nm :: nil);
							break;
						}
				"inherit" or "unset" =>
					sv = parent.get(nm);
				}
		}
		if(curprops != nil && (pr := propof(nm)) != nil) {
			if(set && sv == nil)
				sv = pr.init;
			else if(!set && fontphase && pr.syntax != "*" && (inphase(sv) || marked(sv))) {
				sv = array[] of {ref Tok(Kdelim, Unsettled, 0.0, 0, nil, nil)};
				unsettled = 1;
			} else if(!set) {
				# not of its syntax: as unset (Properties and Values 1 §2.4)
				ok := sv != nil;
				if(ok)
					(ok, sv) = regvalue(pr, css->rekey(nm, sv, 0));
				if(!ok) {
					sv = parent.get(nm);
					if(pr.syntax == "*")
						sv = nil;
				}
			}
		}
		h := strhash(nm, Nvars);
		v.tab[h] = (nm, sv) :: v.tab[h];
	}
	return v;
}

# the custom properties in a cycle, found while an element's are settled
cycvars: list of string;
varsunder: list of (string, array of ref Tok);	# those a var() may leave as revert-layer: what is under them
inhvars: ref Vars;	# and what that element inherits

inlist(s: string, l: list of string): int
{
	for(; l != nil; l = tl l)
		if(hd l == s)
			return 1;
	return 0;
}

lookvar(nm: string, raw: ref Raw, parent: ref Vars, busy: list of string): (int, array of ref Tok)
{
	if(fnscope != nil) {
		(its, lok, lv) := fnlocal(nm, raw, parent, busy);
		if(its)
			return (lok, lv);
	}
	for(b := busy; b != nil; b = tl b)
		if(hd b == nm) {
			# a cycle: every property in it is invalid, whatever
			# fallback a var() among them has (Variables 1 §2.3)
			for(c := busy; c != nil; c = tl c) {
				if(!inlist(hd c, cycvars))
					cycvars = hd c :: cycvars;
				if(hd c == nm)
					break;
			}
			return (0, nil);
		}
	pr: ref Prop;
	if(raw != nil && curprops != nil && (pr = propof(nm)) != nil && pr.syntax == "*")
		pr = nil;
	if(raw != nil && inlist(nm, cycvars)) {
		if(pr != nil && !incycle(busy))
			return (1, parent.get(nm));	# (registered: what it is when unset)
		return (0, nil);
	}
	if(pr != nil)
		return typedvar(pr, raw, parent, busy);
	if(raw != nil && inlist(nm, fontcyc))
		return (0, nil);
	if(raw != nil)
		for(r := raw.tab[strhash(nm, Nvars)]; r != nil; r = tl r)
			if((hd r).t0 == nm) {
				rv := (hd r).t1;
				if(len rv == 1 && rv[0].kind == Kident)
					case lower(rv[0].s) {
					"initial" =>
						return (0, nil);
					"inherit" or "unset" or "revert" or "revert-layer" =>
						# a CSS-wide keyword is the parent's
						# value, not the word (variable-declaration-47)
						break;
					* =>
						return varof(nm, rv, raw, parent, busy);
					}
				else
					return varof(nm, rv, raw, parent, busy);
				break;
			}
	v := parent.get(nm);
	return (v != nil, v);
}

# custom property nm's value rv as var() has it: a CSS-wide keyword that
# comes of it (a function's result, a fallback) is that keyword
varof(nm: string, rv: array of ref Tok, raw: ref Raw, parent: ref Vars, busy: list of string): (int, array of ref Tok)
{
	(ok, v) := subvars(rv, raw, parent, nm :: busy);
	if(!ok)
		return (0, nil);
	w := iskeyword(trim(v));
	if(w == nil)
		return (1, v);
	if(w == "initial")
		return (0, nil);
	if(prefix(w, "revert-"))
		for(ul := varsunder; ul != nil; ul = tl ul)
			if((hd ul).t0 == nm)
				return subvars((hd ul).t1, raw, parent, nm :: busy);
	v = parent.get(nm);
	return (v != nil, v);
}

incycle(busy: list of string): int
{
	for(; busy != nil; busy = tl busy)
		if(inlist(hd busy, cycvars))
			return 1;
	return 0;
}

# a registered property's value where var() names it among this
# element's: as computed, and never invalid but in a cycle
typedvar(pr: ref Prop, raw: ref Raw, parent: ref Vars, busy: list of string): (int, array of ref Tok)
{
	v := parent.get(pr.name);
	if(inlist(pr.name, fontcyc))
		return (1, v);
	for(r := raw.tab[strhash(pr.name, Nvars)]; r != nil; r = tl r)
		if((hd r).t0 == pr.name)
			break;
	if(r == nil)
		return (v != nil, v);
	rv := (hd r).t1;
	(ok, sv) := (1, rv);
	if(iswide(rv) == nil)
		(ok, sv) = subvars(css->rekey(pr.name, rv, 1), raw, parent, pr.name :: busy);
	if(inlist(pr.name, cycvars)) {
		if(incycle(busy))
			return (0, nil);
		return (1, v);
	}
	if(!ok)
		return (1, v);
	case iswide(trim(sv)) {	# (a var()'s fallback keeps the blank before it)
	"initial" =>
		return (1, pr.init);
	"inherit" =>
		return (1, inhvars.get(pr.name));
	"revert" or "revert-layer" =>
		for(ul := varsunder; ul != nil; ul = tl ul)
			if((hd ul).t0 == pr.name && iswide((hd ul).t1) == nil) {
				(ok, sv) = subvars(css->rekey(pr.name, (hd ul).t1, 1), raw, parent, pr.name :: busy);
				if(ok)
					(ok, sv) = regvalue(pr, css->rekey(pr.name, sv, 0));
				if(ok)
					return (1, sv);
				break;
			}
		return (1, v);
	"unset" or "revert-rule" =>
		return (1, v);
	}
	if(fontphase && (inphase(sv) || marked(sv))) {
		unsettled = 1;
		return (1, array[] of {ref Tok(Kdelim, Unsettled, 0.0, 0, nil, nil)});
	}
	(ok, sv) = regvalue(pr, css->rekey(pr.name, sv, 0));
	if(!ok)
		return (1, v);
	return (1, sv);
}

# the marked ones that nm, which the font asked by, names itself are in
# that cycle too
fontcycle(nm: string, custom: list of (string, array of ref Tok), v: ref Vars)
{
	for(; custom != nil; custom = tl custom)
		if((hd custom).t0 == nm) {
			fontcycle1((hd custom).t1, custom, v);
			return;
		}
}

fontcycle1(val: array of ref Tok, custom: list of (string, array of ref Tok), v: ref Vars)
{
	for(i := 0; i < len val; i++) {
		a: array of ref Tok;
		if(val[i].kind == Kfunction && val[i].s == "var" && (a = trim(val[i].kids)) != nil && a[0].kind == Kident &&
		   marked(v.get(a[0].s)) && !inlist(a[0].s, fontcyc)) {
			fontcyc = a[0].s :: fontcyc;
			fontcycle(a[0].s, custom, v);
		}
		if(val[i].kids != nil)
			fontcycle1(val[i].kids, custom, v);
	}
}

# look up what v's var()s name, for the cycles they make; not their
# fallbacks, which a value already invalid does not come to
askedvars(v: array of ref Tok, raw: ref Raw, vars: ref Vars, busy: list of string)
{
	for(i := 0; i < len v; i++) {
		if(v[i].kind != Kfunction)
			continue;
		if(v[i].s != "var")
			askedvars(v[i].kids, raw, vars, busy);
		else if((a := trim(v[i].kids)) != nil && a[0].kind == Kident && a[0].s != "--")
			lookvar(a[0].s, raw, vars, busy);
	}
}

# Substitute var() in v.  raw are this element's unresolved custom
# properties (nil after cascade), parent the inherited ones.
subvars(v: array of ref Tok, raw: ref Raw, vars: ref Vars, busy: list of string): (int, array of ref Tok)
{
	if(!hasvar(v))
		return (1, v);
	out: list of ref Tok;
	for(i := 0; i < len v; i++) {
		t := v[i];
		if(t.kind == Kfunction && t.s == "var") {
			args := trim(t.kids);
			dirty := 0;
			if(len args > 0 && args[0].kind == Kfunction && hasvar(args[0:1])) {
				(aok, a0) := subvars(args[0:1], raw, vars, busy);
				if(!aok || len (a0 = trim(a0)) != 1)
					return (0, nil);
				args = catted(a0, args[1:]);
				dirty = tainted(a0);
			}
			if(len args == 0 || args[0].kind != Kident)
				return (0, nil);
			# "--" is no custom property's name (variable-declaration-29)
			(ok, val) := (0, array[0] of ref Tok);
			if(args[0].s != "--")
				(ok, val) = lookvar(args[0].s, raw, vars, busy);
			if(ok && dirty && namesurl(val))
				return (0, nil);
			if(ok && curprops != nil && marked(val)) {
				if(raw == nil) {
					fontcyc = args[0].s :: fontcyc;
					return (0, nil);
				}
				return (1, val);
			}
			if(!ok) {
				# fallback after the first comma
				k := 1;
				while(k < len args && args[k].kind != Kcomma)
					k++;
				if(k >= len args) {
					if(raw != nil && i+1 < len v)
						askedvars(v[i+1:], raw, vars, busy);	# (what follows may still make a cycle)
					return (0, nil);
				}
				(ok, val) = subvars(trim(args[k+1:]), raw, vars, busy);
				if(!ok)
					return (0, nil);
			}
			for(k := 0; k < len val; k++)
				out = val[k] :: out;
			continue;
		}
		if(t.kind == Kfunction && t.s == "attr" && attrdoc != nil) {
			(ok, val) := attrsubst(t, raw, vars, busy);
			if(!ok)
				return (0, nil);
			val = tainting(val);
			for(k := 0; k < len val; k++)
				out = val[k] :: out;
			continue;
		}
		if(t.kind == Kfunction && t.s == "inherit") {
			# what a custom property is for the parent, or where
			# the function being settled is called (Values 5 7.6)
			args := trim(t.kids);
			if(len args == 0 || args[0].kind != Kident || !prefix(args[0].s, "--"))
				return (0, nil);
			for(k := 1; k < len args && args[k].kind != Kcomma; k++)
				;
			(ok, val) := (0, array[0] of ref Tok);
			if((sc := fnscope) != nil) {
				fnscope = sc.outer;
				(ok, val) = lookvar(args[0].s, raw, vars, busy);
				fnscope = sc;
			} else if(inhvars != nil) {
				val = inhvars.get(args[0].s);
				ok = val != nil;
			}
			if(!ok && k < len args)
				(ok, val) = subvars(trim(args[k+1:]), raw, vars, busy);
			if(!ok)
				return (0, nil);
			for(k = 0; k < len val; k++)
				out = val[k] :: out;
			continue;
		}
		if(t.kind == Kfunction && prefix(t.s, "--")) {
			(ok, val) := callfn(t, raw, vars, busy);
			if(!ok)
				return (0, nil);
			for(k := 0; k < len val; k++)
				out = val[k] :: out;
			continue;
		}
		if(t.kind == Kfunction && t.s == "if") {
			(ok, val) := ifvalue(t.kids, raw, vars, busy);
			if(!ok)
				return (0, nil);
			for(k := 0; k < len val; k++)
				out = val[k] :: out;
			continue;
		}
		if(t.kind == Kfunction && t.s == "ident") {
			(ok, args) := subvars(t.kids, raw, vars, busy);
			nm := "";
			if(ok)
				(ok, nm) = identof(args);
			if(!ok)
				return (0, nil);
			idt := array[] of {ref Tok(Kident, nm, 0.0, 0, nil, nil)};
			if(tainted(args))
				idt = tainting(idt);
			out = idt[0] :: out;
			continue;
		}
		if(t.kind == Kfunction && t.s == "env") {
			# environment variables (Environment Variables 1): the
			# safe-area, titlebar and keyboard insets are none on a
			# window with nothing over it; any other name takes its
			# fallback, or makes the value invalid
			args := trim(t.kids);
			if(len args == 0 || args[0].kind != Kident)
				return (0, nil);
			val: array of ref Tok;
			nm := lower(args[0].s);
			if(prefix(nm, "safe-area-") || prefix(nm, "titlebar-area-") || prefix(nm, "keyboard-inset-"))
				val = array[] of {ref Tok(Kdimension, "px", 0.0, 0, nil, nil)};
			else {
				k := 1;
				while(k < len args && args[k].kind != Kcomma)
					k++;
				if(k >= len args)
					return (0, nil);
				ok: int;
				(ok, val) = subvars(trim(args[k+1:]), raw, vars, busy);
				if(!ok)
					return (0, nil);
			}
			for(k := 0; k < len val; k++)
				out = val[k] :: out;
			continue;
		}
		if(t.kids != nil && hasvar(t.kids)) {
			(ok, kids) := subvars(t.kids, raw, vars, busy);
			if(!ok)
				return (0, nil);
			t = ref Tok(t.kind, t.s, t.n, t.flag, kids, t.raw);
		}
		out = t :: out;
	}
	a := array[len out] of ref Tok;
	for(i = len a - 1; i >= 0; i--) {
		a[i] = hd out;
		out = tl out;
	}
	# (a custom property may hold one: only what would fetch it may not)
	if(raw == nil && taintedurl(a))
		return (0, nil);
	return (1, a);
}

catted(a, b: array of ref Tok): array of ref Tok
{
	r := array[len a + len b] of ref Tok;
	r[0:] = a;
	r[len a:] = b;
	return r;
}

# What comes of an attribute is marked, so that a name made of it
# cannot choose which url() is asked for (Values 5 (7.7.3))
Taint: con 1 << 8;

tainting(v: array of ref Tok): array of ref Tok
{
	r := array[len v] of ref Tok;
	for(i := 0; i < len v; i++) {
		r[i] = ref *v[i];
		r[i].flag |= Taint;
	}
	return r;
}

tainted(v: array of ref Tok): int
{
	for(i := 0; i < len v; i++)
		if(v[i].flag & Taint || tainted(v[i].kids))
			return 1;
	return 0;
}

# whether an attribute's words are in what says which picture to fetch
taintedurl(v: array of ref Tok): int
{
	for(i := 0; i < len v; i++) {
		if(v[i].kind == Kurl && v[i].flag & Taint)
			return 1;
		if(v[i].kind == Kfunction)
			case lower(v[i].s) {
			"url" or "src" or "image" or "image-set" or "-webkit-image-set" =>
				if(v[i].flag & Taint || tainted(v[i].kids))
					return 1;
			}
		if(taintedurl(v[i].kids))
			return 1;
	}
	return 0;
}

namesurl(v: array of ref Tok): int
{
	for(i := 0; i < len v; i++) {
		if(v[i].kind == Kurl)
			return 1;
		if(v[i].kind == Kfunction)
			case lower(v[i].s) {
			"url" or "src" or "image" or "image-set" or "-webkit-image-set" =>
				return 1;
			}
		if(namesurl(v[i].kids))
			return 1;
	}
	return 0;
}

# the identifier ident()'s arguments make: strings, identifiers and
# integers, one after another (Values 5 (3.2))
identof(v: array of ref Tok): (int, string)
{
	v = nows(v);
	s := "";
	for(i := 0; i < len v; i++)
		case v[i].kind {
		Kident or Kstring =>
			s += v[i].s;
		Knumber or Kfunction =>
			(ok, x) := number(v[i:i+1], ctxnow);
			if(!ok || v[i].kind == Knumber && x != real int x)
				return (0, nil);
			s += string int x;	# (to the nearest)
		* =>
			return (0, nil);
		}
	return (s != "", s);
}

ctxnow: ref Ctx;	# the element's whose style is being made

# the element whose attributes attr() reads, while its style is made
attrdoc: ref Doc;
attrnode := 0;
# a sheet uses attr(): elements' styles may differ by their attributes
attrfns := 0;
# The attributes the sheets' attr() functions name, lower case: an
# element's style depends on those of its attributes and no others, so
# only they are in the key its style is shared by (sharekey).  With
# every attribute in it, as it was, a sheet with one attr() anywhere
# (Wikipedia's: content: attr(href) for print) made each element with
# an id, an href or a title its own style and, through the parent's
# style in the key, each of its descendants: 114 styles shared of an
# article's first 5000, and 41,000 styles of 2832 bytes for the page.
# attrall: an attr() whose name could not be read, and every attribute
# counts.
attrnames: list of string;
attrall := 0;

hasattrfn(v: array of ref Tok): int
{
	has := 0;
	for(i := 0; i < len v; i++) {
		if(v[i].kind == Kfunction && v[i].s == "attr") {
			has = 1;
			noteattr(v[i].kids);
		}
		if(v[i].kids != nil && hasattrfn(v[i].kids))
			has = 1;
	}
	return has;
}

# attr(name ...), attr(|name ...), attr(ns|name ...): as attrsubst reads it
noteattr(a: array of ref Tok)
{
	a = trim(a);
	if(len a > 1 && a[0].kind == Kdelim && a[0].s == "|")
		a = a[1:];
	if(len a == 0 || a[0].kind != Kident) {
		# no attribute's, as attrsubst has it; but a var() there could
		# become one
		if(len a > 0)
			attrall = 1;
		return;
	}
	nm := a[0].s;
	if(len a > 2 && a[1].kind == Kdelim && a[1].s == "|" && a[2].kind == Kident)
		nm = a[2].s;
	nm = lower(nm);
	for(l := attrnames; l != nil; l = tl l)
		if(hd l == nm)
			return;
	attrnames = nm :: attrnames;
}

# a style attribute that uses attr()
hasattrstyle(sa: string): int
{
	for(i := 0; i + 5 <= len sa; i++)
		if(sa[i] == '(' && i >= 4 && lower(sa[i-4:i]) == "attr")
			return 1;
	return 0;
}

attrnamed(nm: string): int
{
	nm = lower(nm);
	for(l := attrnames; l != nil; l = tl l)
		if(hd l == nm)
			return 1;
	return 0;
}

# attr(name [type(<syntax>) | number | unit | raw-string]? [, fallback]?)
# (Values 5 §7.7): the attribute's value as a string, or parsed as the
# type asks; else the fallback, else the declaration is invalid
cycattrs: list of string;	# attributes found in a cycle

attrsubst(t: ref Tok, raw: ref Raw, vars: ref Vars, busy: list of string): (int, array of ref Tok)
{
	args := trim(t.kids);
	if(len args > 1 && args[0].kind == Kdelim && args[0].s == "|")
		args = args[1:];	# |name: no namespace, as a plain name
	if(len args == 0 || args[0].kind != Kident)
		return (0, nil);	# (*|name is no attribute's: attr-namespace-wildcard)
	nm := args[0].s;
	# attr(ns|name): a namespace prefix, or none for no namespace
	nsp: string;
	k := 1;
	if(len args > 2 && args[1].kind == Kdelim && args[1].s == "|" && args[2].kind == Kident)
		(nsp, nm, k) = (nm, args[2].s, 3);
	# (an HTML element's names are lower case; an SVG one's keep the
	# case a script gave them: svg-attr-case-sensitivity)
	if(!attrdoc.xml && attrdoc.nodes[attrnode].ns == Dom->HTML)
		nm = lower(nm);
	while(k < len args && args[k].kind == Kws)
		k++;
	typ: ref Tok;
	if(k < len args && args[k].kind != Kcomma) {
		typ = args[k];
		k++;
		while(k < len args && args[k].kind == Kws)
			k++;
		if(k < len args && args[k].kind != Kcomma)
			return (0, nil);
	}
	if(nsp != nil) {
		(has, v) := nsattr(nsp, nm);
		if(has) {
			(ok, val) := attrtyped(v, typ);
			if(ok)
				return (1, val);
		}
	} else if(attrdoc.hasattr(attrnode, nm)) {
		# what is in it may name custom properties, and attributes,
		# but not come round to itself (Values 5 §7.7)
		key := "\u0000" + nm;
		av := attrdoc.attr(attrnode, nm);
		if(inlist(key, busy)) {
			# every attribute in the cycle has no value, nor a fallback
			for(c := busy; c != nil; c = tl c) {
				if((hd c)[0] == 0)
					cycattrs = hd c :: cycattrs;
				if(hd c == key)
					break;
			}
			return (0, nil);
		}
		if(typ != nil && typ.kind == Kfunction) {
			d := css->parsedecls("x:" + av);
			if(len d == 1 && hasvar(d[0].val)) {
				for(b := busy; b != nil && (hd b)[0] != 0; b = tl b)
					;
				if(b == nil)
					cycattrs = nil;	# (the outermost)
				(sok, sv) := subvars(trim(d[0].val), raw, vars, key :: busy);
				if(inlist(key, cycattrs)) {
					if(b != nil)
						return (0, nil);
					sok = 0;	# (the outermost's fallback is its own)
				}
				av = ";";	# (no value)
				if(sok)
					av = css->tostring(sv);
			}
		}
		(ok, val) := attrtyped(av, typ);
		if(ok)
			return (1, val);
	}
	if(k >= len args) {
		if(typ == nil)
			return (1, array[] of {ref Tok(Kstring, "", 0.0, 0, nil, nil)});
		return (0, nil);
	}
	return subvars(trim(args[k+1:]), raw, vars, busy);
}

attrtyped(v: string, typ: ref Tok): (int, array of ref Tok)
{
	if(typ == nil)
		return (1, array[] of {ref Tok(Kstring, v, 0.0, 0, nil, nil)});
	if(typ.kind == Kident && lower(typ.s) == "raw-string")
		return (1, array[] of {ref Tok(Kstring, v, 0.0, 0, nil, nil)});
	for(i := 0; i < len v; i++)
		if(v[i] == ';' || v[i] == '{' || v[i] == '}' || v[i] == '!')
			return (0, nil);
	d := css->parsedecls("x:" + v);
	if(len d != 1)
		return (0, nil);
	val := trim(d[0].val);
	if(len val == 0 || hasvar(val) || hasattrfn(val))
		return (0, nil);
	if(typ.kind == Kident || typ.kind == Kdelim && typ.s == "%") {
		# a unit: a number in the attribute, a dimension of it
		u := lower(typ.s);
		if(len val != 1 || val[0].kind != Knumber)
			return (0, nil);
		if(u == "number")
			return (1, val);	# the keyword: a number as it is (attr-number-invalidation)
		if(u == "%")
			return (1, array[] of {ref Tok(Kpercent, nil, val[0].n, 0, nil, nil)});
		return (1, array[] of {ref Tok(Kdimension, u, val[0].n, 0, nil, nil)});
	}
	if(typ.kind != Kfunction || lower(typ.s) != "type")
		return (0, nil);
	syn := trim(typ.kids);
	if(len syn == 1 && syn[0].kind == Kdelim && syn[0].s == "*")
		return (1, val);
	kind := css->tostring(syn);
	if(index(kind, "<url>", 0) >= 0 || index(kind, "<image>", 0) >= 0)
		return (0, nil);	# (an attribute names no address: Values 5 §7.7)
	(okk, nil) := ofsyntax(kind, val);
	return (okk, val);
}

lenunit(u: string): int
{
	case u {
	"px" or "em" or "rem" or "ex" or "rex" or "ch" or "rch" or "ic" or "ric" or "lh" or "rlh" or "cap" or "rcap" or
	"cm" or "mm" or "q" or "in" or "pt" or "pc" or
	"vw" or "vh" or "vi" or "vb" or "vmin" or "vmax" or
	"svw" or "svh" or "svi" or "svb" or "svmin" or "svmax" or
	"lvw" or "lvh" or "lvi" or "lvb" or "lvmin" or "lvmax" or
	"dvw" or "dvh" or "dvi" or "dvb" or "dvmin" or "dvmax" or
	"cqw" or "cqh" or "cqi" or "cqb" or "cqmin" or "cqmax" =>
		return 1;
	}
	return 0;
}

hasvar(v: array of ref Tok): int
{
	for(i := 0; i < len v; i++) {
		if(v[i].kind == Kfunction && (v[i].s == "var" || v[i].s == "env" || v[i].s == "if" || v[i].s == "ident" || v[i].s == "attr" && attrdoc != nil || v[i].s == "inherit" || prefix(v[i].s, "--")))
			return 1;
		if(v[i].kids != nil && hasvar(v[i].kids))
			return 1;
	}
	return 0;
}

# whether d says a value of its property: if not it is dropped (Syntax 3
# 9), and what it is over stays
sane(d: ref Decl): int
{
	if(d.ok == 0)
		d.ok = 2 - declmod->valid(d.name, d.val);
	return d.ok == 1;
}

# the browser's own sheet has values that are no page's (-internal-center)
trust(rs: array of ref Css->Rule)
{
	for(i := 0; i < len rs; i++)
		pick r := rs[i] {
		Style =>
			for(j := 0; j < len r.decls; j++)
				r.decls[j].ok = 1;
		Media =>
			trust(r.rules);
		Supports =>
			trust(r.rules);
		}
}

applydecl(st: ref St, d: ref Decl, parent: ref St, ctx: ref Ctx)
{
	if(!sane(d))
		return;
	curdecl = d;
	aliasrtl = st.dirrtl;
	aliaswm = st.wmode;
	val := css->rekey(d.name, d.val, 1);
	if(hasvar(val)) {
		ok: int;
		(fncalls, fncalled) = (0, 0);
		if(parent != nil)
			inhvars = parent.vars;
		(ok, val) = subvars(val, nil, st.vars, nil);
		if(ok && fncalled)
			val = css->rekey(d.name, val, 0);	# (what a function left unsettled)
		if(!ok) {
			# invalid at computed-value time: as if unset
			for(l := longhands(d.name, nil); l != nil; l = tl l)
				wide(st, (hd l).t0, "unset", parent, ctx);
			return;
		}
		val = trim(val);
		# what var() made must parse for the property, else the
		# declaration is invalid at computed-value time: unset
		# (Variables 1 §3.1; variable-declaration-14)
		lh := longhands(d.name, val);
		bad := lh == nil;
		for(l := lh; l != nil; l = tl l) {
			(nm, v) := hd l;
			if(!apply(st, nm, v, parent, ctx))
				bad = 1;
		}
		if(bad)
			for(l = longhands(d.name, nil); l != nil; l = tl l)
				wide(st, (hd l).t0, "unset", parent, ctx);
		return;
	}
	for(l := longhands(d.name, val); l != nil; l = tl l) {
		(nm, v) := hd l;
		apply(st, nm, v, parent, ctx);
	}
}

# One longhand of a shorthand declaration.
applyonly(st: ref St, d: ref Decl, parent: ref St, ctx: ref Ctx, only: string)
{
	curdecl = d;
	aliasrtl = st.dirrtl;
	aliaswm = st.wmode;
	val := d.val;
	if(hasvar(val)) {
		ok: int;
		(ok, val) = subvars(val, nil, st.vars, nil);
		if(!ok)
			return;	# applydecl has made it unset already
		val = trim(val);
	}
	for(l := longhands(d.name, val); l != nil; l = tl l)
		if((hd l).t0 == only)
			apply(st, only, (hd l).t1, parent, ctx);
}

# CSS-wide keywords.
wide(st: ref St, nm, k: string, parent: ref St, ctx: ref Ctx)
{
	src: ref St;
	case k {
	"inherit" =>
		src = parent;
	"initial" =>
		src = initial;
	"revert" =>
		# the value the UA sheet (not a hint: they are the author's in this) gave, if any
		# (Cascade 5 §7.3.1), else as unset
		if(keptwhole(nm)) {
			revertwhole(st, nm, Thost - 40, -1, parent, ctx);
			return;
		}
		for(i := len curmds - 1; i >= 0; i--) {
			md := curmds[i];
			if(md.tier < Thost - 40 && md.decl.name != "all" && setslonghand(md.decl, nm)) {
				applyonly(st, md.decl, parent, ctx, nm);
				return;
			}
		}
		if(isinherited(nm))
			src = parent;
		else
			src = initial;
	"revert-layer" =>
		# the value of the cascade's layers below this declaration's
		# (Cascade 5 §7.3.2), else as unset
		# (a declaration may be shared by several rules: within a
		# revert the tier is the one reverted to, not looked up)
		me := curdecl;
		tier := revtier;
		if(tier < 0)
			for(j := len curmds - 1; j >= 0; j--)
				if(curmds[j].decl == me) {
					tier = curmds[j].tier;
					break;
				}
		# an important revert-layer goes back to the layers before
		# its own, normal and important, as they were (revert-layer-005,
		# revert-layer-012)
		itier := -1;
		if(tier >= 800 && tier < 900)
			tier = Thost - (tier - 800);
		else if(tier >= 500 && tier < 800) {
			itier = tier;
			tier = implayer(tier);
		}
		if(tier >= 0 && keptwhole(nm)) {
			revertwhole(st, nm, tier, itier, parent, ctx);
			curdecl = me;
			return;
		}
		if(tier >= 0)
			for(i := len curmds - 1; i >= 0; i--) {
				md := curmds[i];
				ok := md.tier < tier;
				if(!ok && itier >= 0 && md.tier >= 500 && md.tier < itier)
					ok = implayer(md.tier) < tier;
				if(ok && md.decl.name != "all" && setslonghand(md.decl, nm)) {
					old := revtier;
					revtier = md.tier;
					applyonly(st, md.decl, parent, ctx, nm);
					revtier = old;
					curdecl = me;
					return;
				}
			}
		if(isinherited(nm))
			src = parent;
		else
			src = initial;
	"unset" =>
		if(isinherited(nm))
			src = parent;
		else
			src = initial;
	}
	if(src == nil)
		src = initial;
	copyprop(st, src, nm);
}

# the declarations of the element being cascaded, for revert, and the
# one being applied, for revert-layer
curmds: array of ref Md;
curdecl: ref Decl;
revtier := -1;
curunlayered := Tauthor;

# the layer of an author !important tier
implayer(t: int): int
{
	t = curunlayered - (t - 500);
	if(t < Tauthor)
		t = curunlayered + 1;	# the style attribute
	return t;
}

# a property kept as one here though its parts may be declared apart
keptwhole(nm: string): int
{
	return nm == "white-space" || nm == "font-variant" || nm == "background-position";
}

# what is under tier gives nm, one of those, all of its parts' in order
revertwhole(st: ref St, nm: string, tier, itier: int, parent: ref St, ctx: ref Ctx)
{
	if(isinherited(nm) && parent != nil)
		copyprop(st, parent, nm);
	else
		copyprop(st, initial, nm);
	old := revtier;
	for(i := 0; i < len curmds; i++) {
		md := curmds[i];
		ok := md.tier < tier;
		if(!ok && itier >= 0 && md.tier >= 500 && md.tier < itier)
			ok = implayer(md.tier) < tier;
		if(!ok || (dn := md.decl.name) == "all")
			continue;
		revtier = md.tier;
		if(setslonghand(md.decl, nm))
			applyonly(st, md.decl, parent, ctx, nm);
		else if(prefix(dn, nm + "-") || nm == "white-space" && dn == "text-wrap-mode")
			applyonly(st, md.decl, parent, ctx, dn);
		else if(nm == "white-space" && dn == "text-wrap" && setslonghand(md.decl, "text-wrap-mode"))
			applyonly(st, md.decl, parent, ctx, "text-wrap-mode");
	}
	revtier = old;
}

# does the declaration set the longhand nm?
setslonghand(d: ref Decl, nm: string): int
{
	if(d.name == nm)
		return 1;
	for(l := longhands(d.name, d.val); l != nil; l = tl l)
		if((hd l).t0 == nm)
			return 1;
	return 0;
}

iswide(v: array of ref Tok): string
{
	if(len v == 1 && v[0].kind == Kident)
		case lower(v[0].s) {
		"inherit" or "initial" or "unset" or "revert" or "revert-layer" =>
			return lower(v[0].s);
		}
	return nil;
}

# the same, revert-rule too, which a cascade settles before it asks iswide
iskeyword(v: array of ref Tok): string
{
	if(len v == 1 && v[0].kind == Kident && lower(v[0].s) == "revert-rule")
		return "revert-rule";
	return iswide(v);
}

# Is currentcolor inside a function of v?
hascurrent(v: array of ref Tok): int
{
	for(i := 0; i < len v; i++) {
		t := v[i];
		if(t.kind == Kident && lower(t.s) == "currentcolor")
			return 1;
		if(t.kids != nil && hascurrent(t.kids))
			return 1;
	}
	return 0;
}

saidcontain(st: ref St): int
{
	if(st.contain & CTsaid)
		return st.contain >> 17 & 31;
	return st.contain;
}

# Values settled once everything has been applied.
# boxparent is the style of the element whose box st's box goes in:
# parent, unless parent is display: contents.
fixup(st, parent, boxparent: ref St, d: ref Doc, n: int)
{
	if((lg := st.flog & 3) != 0)
		st.flog = lg << 4 | lg;
	if(lg != 0 && boxparent != nil && boxparent.dirrtl) {
		st.flog |= 4;	# (told round: cssom's float, clear)
		if(st.flog & 1)
			st.float = Fleft + Fright - st.float;
		if(st.flog & 2)
			st.clear = Cleft + Cright - st.clear;
	}
	if(parent != nil && parent.safe & JIlegacy && !(st.safe & JIsaid)) {
		st.justifyitems = parent.justifyitems;	# (justify-items: legacy, its initial value: Align 3 7.1)
		st.safe |= JIlegacy;
	}
	settransform(st);
	for(cl := st.colexprs; cl != nil; cl = tl cl) {
		mixcur = st.color;
		curexact = exactof(st, "color");
		(ok, c) := color((hd cl).t1);
		if(ok) {
			setcolour(st, (hd cl).t0, c);
			setexact(st, (hd cl).t0, (hd cl).t1);
		}
		curexact = nil;
	}
	if(st.bgexpr != nil) {
		mixcur = st.color;
		curexact = exactof(st, "color");
		(ok, c) := color(st.bgexpr);
		if(ok) {
			st.bgcolor = c;
			setexact(st, "background-color", st.bgexpr);
		}
		curexact = nil;
	}
	# what inherit takes: the widths before style none zeroes them
	# (Backgrounds 3: the used width is 0, not the computed;
	# border-width-011) and currentcolor as itself (border-color-011)
	st.bkeep = nil;
	oc := st.outlines != Bnone && st.outlinec == Ccurrent;
	if(oc || st.decorationcolor == Ccurrent || st.bct == Ccurrent || st.bcr == Ccurrent || st.bcb == Ccurrent || st.bcl == Ccurrent ||
	   st.bt != 0 && (st.bst == Bnone || st.bst == Bhidden) || st.br != 0 && (st.bsr == Bnone || st.bsr == Bhidden) ||
	   st.bb != 0 && (st.bsb == Bnone || st.bsb == Bhidden) || st.bl != 0 && (st.bsl == Bnone || st.bsl == Bhidden))
		st.bkeep = array[] of {st.bt, st.br, st.bb, st.bl, st.bct, st.bcr, st.bcb, st.bcl, st.outlinec, st.decorationcolor};
	if(st.bct == Ccurrent) st.bct = st.color;
	if(st.bcr == Ccurrent) st.bcr = st.color;
	if(st.bcb == Ccurrent) st.bcb = st.color;
	if(st.bcl == Ccurrent) st.bcl = st.color;
	if(oc) {
		# (with no style it stays the keyword, for a child to inherit;
		# an auto outline is the accent colour's: UI 4 §3.3)
		st.outlinec = st.color;
		if(st.outlines == Bauto && st.accent != 0 && st.accent != Ccurrent)	# (currentcolor is that already)
			st.outlinec = st.accent;
	}
	if(st.decorationcolor == Ccurrent) st.decorationcolor = st.color;
	if(st.bst == Bnone || st.bst == Bhidden) st.bt = 0;
	if(st.bsr == Bnone || st.bsr == Bhidden) st.br = 0;
	if(st.bsb == Bnone || st.bsb == Bhidden) st.bb = 0;
	if(st.bsl == Bnone || st.bsl == Bhidden) st.bl = 0;
	# an outline's width stays as given with no style, for a child
	# to inherit (outline-width-096); none is drawn
	# (a shadow's currentcolor stays the keyword, inherited as one, and is
	# the box's colour when painted: box-shadow-currentcolor)
	# blockification (CSS Display 3 §2.7)
	if(st.display >= Dmath && !(d != nil && n > 0 && d.nodes[n].kind == Dom->Element && d.nodes[n].ns == Dom->MathML)) {
		if(st.display == Dmath)
			st.display = Dblock;
		else
			st.display = Dinline;
	}
	blockify := 0;
	if(st.position == Pabsolute || st.position == Pfixed) {
		st.float = Fnone;
		blockify = 1;
	}
	if(st.float != Fnone)
		blockify = 1;
	if(boxparent != nil)
		case boxparent.display {
		Dflex or Dinlineflex or Dgrid or Dinlinegrid or Dgridlanes or Dinlinegridlanes =>
			blockify = 1;
		Dmath or Dinlinemath =>
			# (a token's elements too, as Chromium has it: first-line-first-letter-pseudo-elements-004)
			if(d != nil && n > 0 && (d.nodes[n].ns == Dom->MathML || mathtoken(d, parentel(d, n))))
				blockify = 1;
		}
	if(d != nil && isroot(d, n))
		blockify = 1;
	if(d != nil && n > 0 && d.nodes[n].kind == Dom->Element && d.nodes[n].ns == Dom->HTML && toplayer(d, n) != 0) {
		if(st.display == Dcontents)
			st.display = Dblock;	# (modal-dialog-display-contents)
		blockify = 1;
	}
	if(d != nil && renderedlegend(d, n))
		blockify = 1;	# a fieldset's rendered legend (HTML §15.3.13; legend-display-rendering)
	if(blockify) {
		case st.display {
		Dinline or Dinlineblock or Dinlineflex or Dinlinegrid or Dinlinegridlanes =>
			st.wasinline = 1;
		}
		case st.display {
		Dinline or Dinlineblock or Dtablerowgroup or Dtableheadergroup or
		Dtablefootergroup or Dtablerow or Dtablecell or Dtablecolumngroup or
		Dtablecolumn or Dtablecaption =>
			st.display = Dblock;
		Dinlineflex =>
			st.display = Dflex;
		Dinlinegrid =>
			st.display = Dgrid;
		Dinlinegridlanes =>
			st.display = Dgridlanes;
		Dinlinetable =>
			st.display = Dtable;
		Dinlinemath =>
			st.display = Dmath;
		}
	}
	ct0 := st.contain;
	if(st.cvis != 0 && (st.display == Dtable || st.display == Dinlinetable))
		st.contain |= CTlayout|CTstyle|CTpaint;	# (its contents are not skipped: content-visibility-094, -095)
	if(st.cvis != 0 && !(st.display == Dinline && !hasreplaced(d, n) || st.display == Dcontents || st.display == Dnone ||
	   st.display == Dtable || st.display == Dinlinetable ||	# (content-visibility-094)
	   st.display >= Dtablerowgroup && st.display <= Dtablecaption && st.display != Dtablecaption)) {
		# content-visibility (Contain 2 §4): auto contains its layout,
		# style and paint, and is always taken as near the view;
		# hidden skips its contents and is sized without them
		st.contain |= CTlayout|CTstyle|CTpaint;
		if(st.cvis == 1)
			st.cisauto = sawcisauto = 3;	# (said of it: Contain 2 4)
		if(st.cvis == 1 && d.hasattr(n, "\0cvs"))	# (far from the view, as dom.js's cvauto has it: of the size skipped contents leave it, though they are still there to be read, found and painted)
			st.cvis = 3;
		if(st.cvis >= 2 && st.cisauto && (rem := d.attr(n, "\0rem")) != nil) {
			remseen = 1;
			# its last remembered size, inline and block (Sizing 4 5.2; dom.js's remember)
			(nil, sl) := sys->tokenize(rem, " ");
			if(len sl == 2) {
				(rw, rh) := (px(real hd sl * dpr), px(real hd tl sl * dpr));
				if(st.wmode != WMhtb)
					(rw, rh) = (rh, rw);
				if(st.cisauto & 1 && rw.px >= 0.0)
					st.cisw = rw;
				if(st.cisauto & 2 && rh.px >= 0.0)
					st.cish = rh;
			}
		}
		if(st.cvis >= 2)
			st.contain |= CTsize;
	} else
		st.cvis = 0;
	if(remseen && d != nil && n > 0 && !st.cisauto && st.display != Dnone && boxparent != nil && boxparent.display != Dnone && d.nodes[n].kind == Dom->Element)
		forgetrem(d, n);
	if(st.contain != ct0)
		st.contain |= CTsaid | ct0 << 17;
	if(d != nil && isroot(d, n) && st.display == Dcontents)
		st.display = Dblock;
	if(d != nil && st.display == Dcontents && n > 0 && d.nodes[n].kind == Dom->Element && d.nodes[n].ns == Dom->MathML)
		st.display = Dnone;	# (MathML Core 4.1)
	if(boxparent != nil && boxparent.wbox & WBbox && !(boxparent.wbox & WBvert) && boxparent.display == Dflex)
		st.alignself = ALauto;	# (legacy ones know nothing of it: flexbox-safe-overflow-position-006)
	# a -webkit-box not oriented vertically is the legacy flexible box,
	# laid out as a row (line-clamp-029); a vertical one is a block
	# container, for -webkit-line-clamp
	if(st.wbox & WBbox && !(st.wbox & WBvert) && st.display == Dblock) {
		st.display = Dflex;
		# which never wraps (webkit-box-no-balance)
		st.flexwrap = 0;
		st.flexbalance = 0;
		# aligned by its own properties, if it has them
		case st.wbox >> WBalign & 7 {
		1 =>	st.alignitems = ALstart;
		2 =>	st.alignitems = ALend;
		3 =>	st.alignitems = ALcenter;
		4 =>	st.alignitems = ALbaseline;
		5 =>	st.alignitems = ALstretch;
		}
		case st.wbox >> WBpack & 7 {
		1 =>	st.justifycontent = ALstart;
		2 =>	st.justifycontent = ALend;
		3 =>	st.justifycontent = ALcenter;
		4 =>	st.justifycontent = ALbetween;
		}
	}
	else if((st.wbox & (WBbox|WBvert)) == (WBbox|WBvert)) {
		case st.display {
		Dinlineflex =>
			st.display = Dinlineblock;	# -webkit-inline-box (webkit-line-clamp-024)
		Dflex =>
			st.display = Dblock;
		Dblock =>
			if(st.clamp == 0 && ruledrows(st)) {
				# not clamped it is a column, whose gaps have rules
				# (css-gaps webkit-box)
				st.display = Dflex;
				st.flexwrap = 0;
				st.flexdir = 2;
			}
		}
	}
	# aspect-ratio does not apply to the boxes inside a table (Sizing 4
	# §5.1; aspect-ratio/table-element-001)
	case st.display {
	Dtablerowgroup or Dtableheadergroup or Dtablefootergroup or Dtablerow or
	Dtablecell or Dtablecolumngroup or Dtablecolumn =>
		st.aspect = 0.0;
	}
	# a table takes none of the -webkit- alignments, which go back to
	# start (as Blink's style adjuster has it): <center> places its
	# table, but not the table's text (Hacker News's titles, centred)
	if((st.display == Dtable || st.display == Dinlinetable) && st.kidalign != 0) {
		st.align = Astart;
		st.kidalign = 0;
	}
}

# ---- value parsing ----

# What is drawn of translate, rotate, scale and transform, in that order
# (Transforms 2 §2): translations alone kept as one offset, the general
# case as the list, functions that change nothing left out (Tailwind's
# translate(...) rotate(0) skewX(0) skewY(0) scaleX(1) scaleY(1) is a
# translation, drawn as one and not warped).
settransform(st: ref St)
{
	st.translated = 0;
	st.tform &= ~TB3d;
	st.tx = st.ty = px(0.0);
	st.tfs = nil;
	moving := st.motion != nil && (st.motion.path != nil || st.motion.ray);
	if(!(st.tform & TBset) && st.itrans == nil && st.irot == nil && st.iscale == nil && !moving)
		return;
	st.translated = 1;
	l: list of ref Tf;
	for(k := len st.tfown - 1; k >= 0; k--)
		l = st.tfown[k] :: l;
	if(moving)
		l = ref Tf(TFmotion, nil, px(0.0), px(0.0), nil, nil) :: l;
	if(st.iscale != nil)
		l = st.iscale :: l;
	if(st.irot != nil)
		l = st.irot :: l;
	if(st.itrans != nil)
		l = st.itrans :: l;
	r: list of ref Tf;
	pure := 1;
	n := 0;
	for(; l != nil; l = tl l) {
		t := hd l;
		case t.kind {
		TFtranslate =>
			if(t.v != nil) {
				pure = 0;
				st.tform |= TB3d;
			} else if(t.x.kind != Lpx || t.y.kind != Lpx)
				pure = 0;
			else {
				st.tx = Len(Lpx, st.tx.px + t.x.px, st.tx.pct + t.x.pct, nil);
				st.ty = Len(Lpx, st.ty.px + t.y.px, st.ty.pct + t.y.pct, nil);
			}
		TFrotate or TFskew =>
			if(t.v[0] == 0.0 && (len t.v < 2 || t.v[1] == 0.0))
				continue;
			pure = 0;
		TFscale =>
			if(len t.v == 3)
				st.tform |= TB3d;
			else if(t.v[0] == 1.0 && t.v[1] == 1.0)
				continue;
			pure = 0;
		TFpersp =>
			pure = 0;
			st.tform |= TB3d;
		TFrotate3d or TFmatrix3d =>
			pure = 0;
			st.tform |= TB3d;
		TFmix =>
			pure = 0;
			if(inspace(t.a) || inspace(t.b))
				st.tform |= TB3d;
		* =>
			pure = 0;
		}
		r = t :: r;
		n++;
	}
	if(pure)
		return;
	st.tfs = array[n] of ref Tf;
	for(k = n - 1; r != nil; r = tl r)
		st.tfs[k--] = hd r;
}

# whether functions have any part out of the plane
inspace(l: array of ref Tf): int
{
	for(i := 0; i < len l; i++)
		case l[i].kind {
		TFtranslate =>
			if(l[i].v != nil)
				return 1;
		TFscale =>
			if(len l[i].v == 3)
				return 1;
		TFpersp or TFrotate3d or TFmatrix3d =>
			return 1;
		TFmix =>
			if(inspace(l[i].a) || inspace(l[i].b))
				return 1;
		}
	return 0;
}

# a turn by a about an axis; one about z is a plain rotate
rotation(x, y, z, a: real): ref Tf
{
	if(x == 0.0 && y == 0.0) {
		if(z == 0.0)
			a = 0.0;	# no axis: no turn
		if(z < 0.0)
			a = -a;
		return ref Tf(TFrotate, array[] of {a}, px(0.0), px(0.0), nil, nil);
	}
	return ref Tf(TFrotate3d, array[] of {x, y, z, a}, px(0.0), px(0.0), nil, nil);
}

# a scale's factor: a number or a percentage
factor(v: array of ref Tok, ctx: ref Ctx): (int, real)
{
	v = trim(v);
	if(len v == 1 && v[0].kind == Kpercent)
		return (1, v[0].n / 100.0);
	if(len v == 1 && v[0].kind == Kfunction && ismath(v[0].s)) {
		c := ctx;
		if(c == nil)
			c = plainctx();
		if((e := calcexpr(v[0], c)) != nil && hasperc(e) && evalexpr(e, 0.0) == 0.0)
			return (1, evalexpr(e, 1.0));	# (of percentages)
	}
	return number(v, ctx);
}

# transform's functions; nil if one is not
transforms(x: array of ref Tok, ctx: ref Ctx): array of ref Tf
{
	if(len x == 0)
		return nil;
	r := array[len x] of ref Tf;
	z := px(0.0);
	for(i := 0; i < len x; i++) {
		t := x[i];
		if(t.kind != Kfunction)
			return nil;
		args := commas(t.kids);
		n := len args;
		a := array[n] of array of ref Tok;
		for(k := 0; k < n; k++) {
			a[k] = hd args;
			args = tl args;
		}
		nm := lower(t.s);
		case nm {
		"translate" or "translatex" or "translatey" or "translatez" or "translate3d" =>
			want := 1;
			case nm {
			"translate" =>	want = 2;
			"translate3d" =>	want = 3;
			}
			if(n < 1 || n > want || want == 3 && n != 3)
				return nil;
			l := array[3] of {* => z};
			for(k = 0; k < n; k++) {
				ax := k;
				case nm {
				"translatey" =>	ax = 1;
				"translatez" =>	ax = 2;
				}
				ok: int;
				(ok, l[ax]) = length(a[k], ctx);
				if(!ok || ax == 2 && (l[ax].kind != Lpx || l[ax].pct != 0.0))
					return nil;
			}
			r[i] = ref Tf(TFtranslate, nil, l[0], l[1], nil, nil);
			if(l[2].px != 0.0)
				r[i].v = array[] of {l[2].px};
		"rotate" or "rotatex" or "rotatey" or "rotatez" =>
			if(n != 1)
				return nil;
			(ok, d) := angle(a[0], ctx);
			if(!ok)
				return nil;
			case nm {
			"rotatex" =>	r[i] = rotation(1.0, 0.0, 0.0, d);
			"rotatey" =>	r[i] = rotation(0.0, 1.0, 0.0, d);
			* =>	r[i] = rotation(0.0, 0.0, 1.0, d);
			}
		"rotate3d" =>
			if(n != 4)
				return nil;
			f := array[3] of real;
			ok: int;
			for(k = 0; k < 3; k++) {
				(ok, f[k]) = number(a[k], ctx);
				if(!ok)
					return nil;
			}
			d: real;
			(ok, d) = angle(a[3], ctx);
			if(!ok)
				return nil;
			r[i] = rotation(f[0], f[1], f[2], d);
		"scale" or "scalex" or "scaley" or "scalez" or "scale3d" =>
			want := 1;
			case nm {
			"scale" =>	want = 2;
			"scale3d" =>	want = 3;
			}
			if(n < 1 || n > want || want == 3 && n != 3)
				return nil;
			f := array[3] of {* => 1.0};
			for(k = 0; k < n; k++) {
				ax := k;
				case nm {
				"scaley" =>	ax = 1;
				"scalez" =>	ax = 2;
				}
				ok: int;
				(ok, f[ax]) = factor(a[k], ctx);
				if(!ok)
					return nil;
			}
			if(nm == "scale" && n == 1)
				f[1] = f[0];
			if(f[2] == 1.0)
				f = f[0:2];
			r[i] = ref Tf(TFscale, f, z, z, nil, nil);
		"skew" or "skewx" or "skewy" =>
			if(n < 1 || n > 2 || n == 2 && nm != "skew")
				return nil;
			f := array[2] of {* => 0.0};
			for(k = 0; k < n; k++) {
				ax := k;
				if(nm == "skewy")
					ax = 1;
				ok: int;
				(ok, f[ax]) = angle(a[k], ctx);
				if(!ok)
					return nil;
			}
			if(nm == "skewy")
				f = array[] of {f[0], f[1], 1.0};	# (which it was: one of each does not mix)
			else if(nm == "skewx")
				f = array[] of {f[0], f[1], 0.0};
			r[i] = ref Tf(TFskew, f, z, z, nil, nil);
		"matrix" or "matrix3d" =>
			want := 6;
			if(nm == "matrix3d")
				want = 16;
			if(n != want)
				return nil;
			m := array[want] of real;
			for(k = 0; k < want; k++) {
				ok: int;
				(ok, m[k]) = number(a[k], ctx);
				if(!ok)
					return nil;
			}
			if(want == 6) {
				m[4] *= dpr;
				m[5] *= dpr;
				if(m[0] == 1.0 && m[1] == 0.0 && m[2] == 0.0 && m[3] == 1.0)
					r[i] = ref Tf(TFtranslate, nil, px(m[4]), px(m[5]), nil, nil);	# a translation: what computed styles write for one
				else
					r[i] = ref Tf(TFmatrix, m, z, z, nil, nil);
			} else {
				# lengths, and one over them, in device pixels
				for(k = 12; k < 15; k++)
					m[k] *= dpr;
				for(k = 3; k < 12; k += 4)
					m[k] /= dpr;
				r[i] = ref Tf(TFmatrix3d, m, z, z, nil, nil);
			}
		"-x-mix" =>
			# between two lists, one a matrix (mixtransforms)
			if(n != 3 || len (w := trim(a[2])) != 1 || w[0].kind != Knumber && ident(w) != "pile")
				return nil;
			mv := array[] of {w[0].n};
			if(w[0].kind == Kident)
				mv = array[] of {1.0, 1.0};
			r[i] = ref Tf(TFmix, mv, z, z, array[0] of ref Tf, array[0] of ref Tf);
			if(len nows(a[0]) > 0 && (r[i].a = transforms(nows(a[0]), ctx)) == nil)
				return nil;
			if(len nows(a[1]) > 0 && (r[i].b = transforms(nows(a[1]), ctx)) == nil)
				return nil;
		"perspective" =>
			if(n != 1)
				return nil;
			w := trim(a[0]);
			if(len w == 1 && w[0].kind == Kident && lower(w[0].s) == "none")
				r[i] = ref Tf(TFpersp, array[] of {0.0}, z, z, nil, nil);
			else {
				(ok, l) := length(w, ctx);
				if(!ok || l.kind != Lpx || l.pct != 0.0 || l.px < 0.0)
					return nil;
				if(l.px < dpr)
					l.px = dpr;	# (Transforms 2 §12.1)
				r[i] = ref Tf(TFpersp, array[] of {l.px}, z, z, nil, nil);
			}
		* =>
			return nil;
		}
	}
	return r;
}

# An svg element's transform attribute (SVG 1.1 §7.6) as CSS: numbers
# without units, commas or blanks between, rotate about a point; nil if
# it is not one, and the element is then not transformed at all.
svgtransform(v: string): string
{
	r := "";
	i := 0;
	n := len v;
	comma := 0;
	for(;;) {
		while(i < n && isws(v[i]))
			i++;
		if(i >= n)
			break;
		if(v[i] == ',') {
			if(r == "" || comma++)
				return nil;
			i++;
			continue;
		}
		b := i;
		while(i < n && (v[i] >= 'a' && v[i] <= 'z' || v[i] >= 'A' && v[i] <= 'Z'))
			i++;
		nm := v[b:i];
		while(i < n && isws(v[i]))
			i++;
		if(i >= n || v[i++] != '(')
			return nil;
		a := array[6] of string;
		k := 0;
		sep := 0;
		for(;;) {
			while(i < n && isws(v[i]))
				i++;
			if(i >= n)
				return nil;
			if(v[i] == ')') {
				if(sep)
					return nil;
				i++;
				break;
			}
			if(v[i] == ',') {
				if(k == 0 || sep++)
					return nil;
				i++;
				continue;
			}
			e := numend(v, i);
			if(e == i || k == 6)
				return nil;
			a[k++] = v[i:e];
			i = e;
			sep = 0;
		}
		comma = 0;
		case nm {
		"translate" =>
			if(k == 1)
				r += " translate(" + a[0] + "px)";
			else if(k == 2)
				r += " translate(" + a[0] + "px," + a[1] + "px)";
			else
				return nil;
		"scale" =>
			if(k == 1)
				r += " scale(" + a[0] + ")";
			else if(k == 2)
				r += " scale(" + a[0] + "," + a[1] + ")";
			else
				return nil;
		"rotate" =>
			if(k == 1)
				r += " rotate(" + a[0] + "deg)";
			else if(k == 3)
				r += " translate(" + a[1] + "px," + a[2] + "px) rotate(" + a[0] + "deg) translate(calc(-1*" + a[1] + "px),calc(-1*" + a[2] + "px))";
			else
				return nil;
		"skewX" or "skewY" =>
			if(k != 1)
				return nil;
			r += " " + nm + "(" + a[0] + "deg)";
		"matrix" =>
			if(k != 6)
				return nil;
			r += " matrix(" + a[0];
			for(k = 1; k < 6; k++)
				r += "," + a[k];
			r += ")";
		* =>
			return nil;
		}
	}
	if(comma || r == "")
		return nil;
	return r[1:];
}

isws(c: int): int
{
	return c == ' ' || c == '\t' || c == '\n' || c == '\r' || c == '\f';
}

# where the number at i ends; i itself for none
numend(v: string, i: int): int
{
	n := len v;
	b := i;
	if(i < n && (v[i] == '+' || v[i] == '-'))
		i++;
	d := 0;
	for(; i < n && v[i] >= '0' && v[i] <= '9'; i++)
		d++;
	if(i + 1 < n && v[i] == '.' && v[i+1] >= '0' && v[i+1] <= '9')
		for(i++; i < n && v[i] >= '0' && v[i] <= '9'; i++)
			d++;
	if(d == 0)
		return b;
	if(i < n && (v[i] == 'e' || v[i] == 'E')) {
		j := i + 1;
		if(j < n && (v[j] == '+' || v[j] == '-'))
			j++;
		if(j < n && v[j] >= '0' && v[j] <= '9') {
			while(j < n && v[j] >= '0' && v[j] <= '9')
				j++;
			i = j;
		}
	}
	return i;
}

# SVG's presentation attributes for fonts (SVG 2 §6.6); a number is px
svgfontattrs := array[] of {"font-size", "letter-spacing", "font-family", "font-weight", "font-style", "font-variant", "font-stretch", "text-decoration", "text-overflow", "visibility", "display", "writing-mode", "direction", "unicode-bidi", "pointer-events", "dominant-baseline", "alignment-baseline", "color", "cursor", "overflow", "image-rendering", "white-space", "word-spacing", "font-size-adjust"};

# a baseline's name that CSS Inline 3 has
baselinename(v: string): int
{
	case lower(trim1(v)) {
	"use-script" or "no-change" or "reset-size" =>	return 0;
	}
	return 1;
}

semicolon(t: array of ref Tok): int
{
	for(i := 0; i < len t; i++)
		if(t[i].kind == Css->Ksemicolon)
			return 1;
	return 0;
}

# the numbers in a presentation attribute's functions as the lengths in
# px they are (SVG 2 §4.2; clip-path-viewBox-1d)
unitless(t: array of ref Tok): array of ref Tok
{
	r := array[len t] of ref Tok;
	for(i := 0; i < len t; i++) {
		r[i] = t[i];
		if(t[i].kind != Kfunction)
			continue;
		case lower(t[i].s) {
		"inset" or "circle" or "ellipse" or "polygon" or "rect" or "xywh" =>
			f := ref *t[i];
			f.kids = array[len t[i].kids] of ref Tok;
			for(k := 0; k < len f.kids; k++) {
				f.kids[k] = t[i].kids[k];
				if(f.kids[k].kind == Knumber)
					f.kids[k] = ref Tok(Kdimension, "px", f.kids[k].n, 0, nil, nil);
			}
			r[i] = f;
		}
	}
	return r;
}

# an svg element's transform and transform-origin attributes as CSS
svghints(d: ref Doc, n: int): string
{
	s := "";
	p := d.nodes[n].parent;
	if(p != 0 && d.nodes[p].ns == Dom->SVG && d.nodes[p].name != "foreignObject")
		s = "transform-origin:0 0;";	# SVG's own sheet (Transforms 1 §4)
	tn := "transform";
	case d.nodes[n].name {
	"pattern" =>	tn = "patternTransform";
	"linearGradient" or "radialGradient" =>	tn = "gradientTransform";
	}
	if((v := d.attr(n, tn)) != nil && (t := svgtransform(v)) != nil)
		s += "transform:" + t + ";";
	for(i := 0; i < len svgfontattrs; i++)
		if((v = d.attr(n, svgfontattrs[i])) != nil && index(v, ";", 0) < 0) {
			if((svgfontattrs[i] == "dominant-baseline" || svgfontattrs[i] == "alignment-baseline") && !baselinename(v))
				continue;	# (what SVG 1.1 had is no value now)
			if(numend(v, 0) == len v && v[0] != ' ' && (i == 0 || i == 1 || svgfontattrs[i] == "word-spacing"))
				v += "px";
			s += svgfontattrs[i] + ":" + v + ";";
		}
	if((v = d.attr(n, "clip-path")) != nil && !semicolon(ct := css->tokenize(v)))
		s += "clip-path:" + css->tostring(fixurls(unitless(ct), d.url)) + ";";
	if((v = d.attr(n, "filter")) != nil) {
		ft := css->tokenize(v);
		for(i := 0; i < len ft; i++)
			if(ft[i].kind == Css->Ksemicolon)
				break;
		if(i == len ft)
			s += "filter:" + css->tostring(fixurls(ft, d.url)) + ";";
	}
	if((v = d.attr(n, "transform-origin")) != nil) {
		(nil, l) := sys->tokenize(v, " \t\r\n");
		o := "";
		for(; l != nil; l = tl l) {
			o += " " + hd l;
			if(numend(hd l, 0) == len hd l)
				o += "px";
		}
		s += "transform-origin:" + o + ";";
	}
	# the rest say nothing to layout, and are the drawing's to read
	# (page.b's svgprop): here only what is asked for
	for(al := askfor; al != nil; al = tl al)
		if(isdrawn(hd al) && (v = d.attr(n, hd al)) != nil && !semicolon(css->tokenize(v))) {
			if(hd al == "fill")
				case d.nodes[n].name {
				"set" or "animate" or "animateTransform" or "animateMotion" =>
					continue;	# (what becomes of the animation at its end)
				}
			case hd al {
			"stroke-width" or "stroke-dashoffset" or "baseline-shift" =>
				if(numend(v, 0) == len v)
					v += "px";
			}
			s += hd al + ":" + v + ";";
		}
	return s;
}

# whether element n, or one its style comes down from, is SVG's
insvg(d: ref Doc, n: int): int
{
	f := dom->flat(d);
	while(n > 0) {
		if(d.nodes[n].ns == Dom->SVG)
			return 1;
		q := parentel(d, n);
		if(f != nil && f.parent[n] != 0)
			q = f.parent[n];
		n = q;
	}
	return 0;
}

isdrawn(s: string): int
{
	for(i := 0; i < len svgdrawn; i++)
		if(svgdrawn[i] == s)
			return 1;
	return 0;
}

svgdrawn := array[] of {"fill", "fill-opacity", "fill-rule", "stroke", "stroke-width", "stroke-opacity", "stroke-linecap", "stroke-linejoin",
	"stroke-miterlimit", "stroke-dasharray", "stroke-dashoffset", "clip-rule", "color-interpolation", "color-interpolation-filters", "stop-color",
	"stop-opacity", "flood-color", "flood-opacity", "lighting-color", "marker-start", "marker-mid", "marker-end", "mask-type", "text-anchor",
	"dominant-baseline", "alignment-baseline", "baseline-shift", "shape-rendering", "text-rendering", "vector-effect", "paint-order", "opacity", "mask"};

# st's motion, to be changed
motionof(st: ref St): ref Motion
{
	if(st.motion != nil)
		return ref *st.motion;
	z := px(0.0);
	return ref Motion(nil, MRnone, 0.0, 0, 0, z, z, SBnone, z, 1, 0.0, 0, z, z, MPnormal, z, z, "none", 0);
}

# offset-path's value into mo: a shape, a url or a ray, and a box
motionpath(mo: ref Motion, x: array of ref Tok, ctx: ref Ctx): int
{
	for(k := 0; k < len x; k++)
		if(x[k].kind == Kfunction && lower(x[k].s) == "ray")
			break;
	mo.own = 0;
	if(len x == 1 && x[0].kind == Kfunction && x[0].s == "-x-path") {
		x = array[] of {ref *x[0]};
		x[0].s = "shape";
		mo.own = 1;
	}
	if(k == len x) {
		sh := shapeof(x, ctx, 0);
		if(sh == nil || sh.box == SBmargin)
			return 0;
		mo.path = sh;
		mo.box = sh.box;
		mo.at = 1;
		for(k = 0; k < len x; k++)
			if(x[k].kind == Kfunction && ((w := lower(x[k].s)) == "circle" || w == "ellipse")) {
				mo.at = 0;
				for(i := 0; i < len x[k].kids; i++)
					if(ident(x[k].kids[i:i+1]) == "at")
						mo.at = 1;
			}
		return 1;
	}
	if(len x == 2) {
		b := shapeof(x[1-k:2-k], ctx, 0);
		if(b == nil || b.kind != SHbox || b.box == SBmargin)
			return 0;
		mo.box = b.box;
	} else if(len x != 1)
		return 0;
	a := nows(x[k].kids);
	turned := 0;
	for(i := 0; i < len a; i++) {
		if(a[i].kind != Kident) {
			(ok, q) := angle(a[i:i+1], ctx);
			if(!ok || turned++)
				return 0;
			mo.angle = q;
			continue;
		}
		size := MRnone;
		case lower(a[i].s) {
		"closest-side" =>	size = MRclosest;
		"farthest-side" =>	size = MRfarthest;
		"closest-corner" =>	size = MRclosestcorner;
		"farthest-corner" =>	size = MRfarthestcorner;
		"sides" =>	size = MRsides;
		"contain" =>
			if(mo.contain++)
				return 0;
			continue;
		"at" =>
			for(j := i + 1; j < len a && !(a[j].kind == Kident && a[j].s == "contain"); j++)
				;
			# (the position is up to a word or an angle of the ray's own)
			for(n := j; n > i + 1; n--) {
				(ok, u, v) := shapeposition(a[i+1:n], ctx);
				if(ok) {
					(mo.at, mo.atx, mo.aty) = (1, u, v);
					break;
				}
			}
			if(n <= i + 1)
				return 0;
			i = n - 1;
			continue;
		* =>
			return 0;
		}
		if(mo.ray != MRnone)
			return 0;
		mo.ray = size;
	}
	if(!turned)
		return 0;
	if(mo.ray == MRnone)
		mo.ray = MRclosest;
	return 1;
}

# clip-path's or shape-outside's value (Masking 1 §3.5, Shapes 1 §4): a
# basic shape and a box in either order, or one alone; an image for
# shape-outside, url() of a clipPath for clip-path; nil for none of these
shapeof(x: array of ref Tok, ctx: ref Ctx, out: int): ref Bshape
{
	sh: ref Bshape;
	box := SBnone;
	for(k := 0; k < len x; k++) {
		t := x[k];
		b := SBnone;
		if(t.kind == Kident) {
			case lower(t.s) {
			"border-box" =>	b = SBborder;
			"padding-box" =>	b = SBpadding;
			"content-box" =>	b = SBcontent;
			"margin-box" =>	b = SBmargin;
			"fill-box" =>	b = SBfill;
			"stroke-box" =>	b = SBstroke;
			"view-box" =>	b = SBview;
			"half-border-box" =>	b = SBhalf;
			}
			if(b == SBnone || box != SBnone || out == 1 && b >= SBfill || out != 2 && b == SBhalf)
				return nil;
			box = b;
			continue;
		}
		if(sh != nil)
			return nil;
		if(t.kind == Kurl || t.kind == Kfunction && t.s == "url" || t.kind == Kfunction && out == 1 && imagetok(t)) {
			if(len x != 1 && out)
				return nil;
			if(t.kind == Kfunction && suffix(lower(t.s), "gradient"))
				t = lentoks(array[] of {t}, ctx)[0];
			sh = ref Bshape(SHurl, SBnone, nil, nil, nil, ~0, nil, nil, t, 1.0);
			if(out)
				sh.kind = SHimage;
			else if(t.kind == Kurl)
				sh.d = t.s;
			else if(len (uk := nows(t.kids)) > 0)
				sh.d = uk[0].s;
			continue;
		}
		if(t.kind != Kfunction)
			return nil;
		sh = basicshape(lower(t.s), t.kids, ctx);
		if(sh == nil)
			return nil;
	}
	if(sh == nil) {
		if(box == SBnone)
			return nil;
		sh = ref Bshape(SHbox, SBnone, nil, nil, nil, ~0, nil, nil, nil, 1.0);
	}
	sh.box = box;
	return sh;
}

basicshape(name: string, kids: array of ref Tok, ctx: ref Ctx): ref Bshape
{
	a := nows(kids);
	sh := ref Bshape(SHinset, SBnone, nil, nil, nil, ~0, nil, nil, nil, 1.0);
	case name {
	"inset" or "rect" or "xywh" =>
		n := 0;
		l := array[4] of Len;
		for(k := 0; k < len a && !(a[k].kind == Kident && lower(a[k].s) == "round"); k++) {
			if(n == 4)
				return nil;
			if(name == "rect" && a[k].kind == Kident && lower(a[k].s) == "auto") {
				l[n++] = kw(Lauto);
				continue;
			}
			(ok, v) := length(a[k:k+1], ctx);
			v = zeropct(a[k:k+1], v);
			if(!ok || name == "xywh" && n >= 2 && v.kind == Lpx && (v.px < 0.0 || v.pct < 0.0))
				return nil;
			l[n++] = v;
		}
		if(k < len a) {
			(sh.round, n) = (cornerradii(a[k+1:], ctx), n);
			if(sh.round == nil)
				return nil;
		}
		case name {
		"rect" =>
			sh.kind = SHrect;
			if(n != 4)
				return nil;
		"xywh" =>
			sh.kind = SHxywh;
			if(n != 4)
				return nil;
		* =>
			# as margin's one to four values
			case n {
			0 => return nil;
			1 => l[1] = l[2] = l[3] = l[0];
			2 => (l[2], l[3]) = (l[0], l[1]);
			3 => l[3] = l[1];
			}
		}
		sh.l = l;
	"circle" or "ellipse" =>
		sh.kind = SHellipse;
		mid := Len(Lpx, 0.0, 50.0, nil);
		sh.l = array[] of {px(0.0), px(0.0), mid, mid};
		n := 0;
		rk := array[2] of {* => SRclosest};
		for(k := 0; k < len a; k++) {
			if(a[k].kind == Kident && lower(a[k].s) == "at") {
				(ok, x, y) := shapeposition(a[k+1:], ctx);
				if(!ok)
					return nil;
				sh.l[2] = x;
				sh.l[3] = y;
				sh.d = "at";
				break;
			}
			if(n == 2 || n == 1 && name == "circle")
				return nil;
			if(a[k].kind == Kident)
				case lower(a[k].s) {
				"closest-side" =>	rk[n] = SRclosest;
				"farthest-side" =>	rk[n] = SRfarthest;
				"closest-corner" =>	rk[n] = SRclosestcorner;
				"farthest-corner" =>	rk[n] = SRfarthestcorner;
				* =>	return nil;
				}
			else {
				(ok, v) := length(a[k:k+1], ctx);
				if(ok && v.kind == Lpx && v.pct == 0.0 && v.px < 0.0 && a[k].kind == Kfunction)
					v.px = 0.0;	# (a calculation's is held to its range)
				if(!ok || v.kind == Lpx && (v.px < 0.0 || v.pct < 0.0) && a[k].kind != Kfunction)
					return nil;
				rk[n] = SRlen;
				sh.l[n] = v;
			}
			n++;
		}
		if(name == "circle")
			sh.rk = rk[0:1];
		else {
			if(n == 1) {	# one keyword for both
				if(rk[0] == SRlen)
					return nil;
				rk[1] = rk[0];
			}
			sh.rk = rk;
		}
	"polygon" =>
		(pts, wind, ok, rnd) := polygon(kids, ctx);
		if(!ok)
			return nil;
		sh.kind = SHpolygon;
		if(rnd.px != 0.0 || rnd.e != nil)
			sh.round = array[] of {rnd};
		sh.l = pts;
		sh.wind = wind;
	"path" =>
		args := commas(kids);
		if(args != nil && tl args != nil) {
			f := nows(hd args);
			if(len f != 1 || f[0].kind != Kident)
				return nil;
			case lower(f[0].s) {
			"evenodd" =>	sh.wind = 1;
			"nonzero" =>	;
			* =>	return nil;
			}
			args = tl args;
		}
		if(args == nil || tl args != nil)
			return nil;
		f := nows(hd args);
		if(len f != 1 || f[0].kind != Kstring || !pathok(f[0].s))
			return nil;
		sh.kind = SHpath;
		sh.d = f[0].s;
		sh.scale = ctx.env.dpr;
	"shape" =>
		return shapefn(kids, ctx, sh);
	* =>
		return nil;
	}
	return sh;
}

# whether path data is well formed (Shapes 1 §3.1: the function is
# invalid if not, or if it is empty)
pathok(d: string): int
{
	n := 0;
	want := -1;	# numbers the command takes
	got := 0;
	cmd := 0;
	for(i := 0; i < len d; ) {
		c := d[i];
		case c {
		' ' or '\t' or '\n' or '\r' or '\f' or ',' =>
			i++;
			continue;
		}
		if(c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z') {
			if(want > 0 && (got == 0 || got % want != 0))
				return 0;
			cmd = c | 16r20;
			case cmd {
			'm' or 'l' or 't' =>	want = 2;
			'h' or 'v' =>	want = 1;
			'c' =>	want = 6;
			's' or 'q' =>	want = 4;
			'a' =>	want = 7;
			'z' =>	want = 0;
			* =>	return 0;
			}
			if(n++ == 0 && cmd != 'm')
				return 0;
			got = 0;
			i++;
			continue;
		}
		if(want <= 0)
			return 0;
		if(cmd == 'a' && (got % 7 == 3 || got % 7 == 4)) {
			if(c != '0' && c != '1')
				return 0;
			got++;
			i++;
			continue;
		}
		if(c == '-' || c == '+')
			i++;
		digits := 0;
		for(; i < len d && d[i] >= '0' && d[i] <= '9'; i++)
			digits++;
		if(i < len d && d[i] == '.') {
			digits = 0;	# (a point has digits after it)
			for(i++; i < len d && d[i] >= '0' && d[i] <= '9'; i++)
				digits++;
		}
		if(digits == 0)
			return 0;
		if(i + 1 < len d && (d[i] == 'e' || d[i] == 'E')) {
			j := i + 1;
			if(d[j] == '-' || d[j] == '+')
				j++;
			if(j < len d && d[j] >= '0' && d[j] <= '9')
				for(i = j; i < len d && d[i] >= '0' && d[i] <= '9'; i++)
					;
		}
		got++;
	}
	return n > 0 && !(want > 0 && (got == 0 || got % want != 0));
}

# border-radius's value: eight lengths, horizontal then vertical
cornerradii(x: array of ref Tok, ctx: ref Ctx): array of Len
{
	r := array[8] of Len;
	side := 0;
	n := 0;
	for(k := 0; k <= len x; k++) {
		if(k == len x || x[k].kind == Kdelim && x[k].s == "/") {
			o := 4*side;
			case n {
			0 => return nil;
			1 => r[o+1] = r[o+2] = r[o+3] = r[o];
			2 => (r[o+2], r[o+3]) = (r[o], r[o+1]);
			3 => r[o+3] = r[o+1];
			}
			if(k == len x)
				break;
			if(side++)
				return nil;
			n = 0;
			continue;
		}
		(ok, l) := length(x[k:k+1], ctx);
		if(!ok || n == 4 || l.kind == Lpx && (l.px < 0.0 || l.pct < 0.0) && x[k].kind != Kfunction)
			return nil;
		if(l.kind == Lpx && l.px <= 0.0 && l.pct <= 0.0)
			l.px = l.pct = 0.0;	# (a calculation's, held to its range)
		r[4*side + n++] = l;
	}
	if(side == 0)
		r[4:] = r[0:4];
	return r;
}

# a <position>: one, two or four values (not background-position's three)
shapeposition(x: array of ref Tok, ctx: ref Ctx): (int, Len, Len)
{
	if(len x == 0 || len x == 3 || len x > 4)
		return (0, px(0.0), px(0.0));
	if(len x == 2) {
		# a length first is x: "50% left" and "top 50%" are neither
		(a, b) := (poskw(x[0]), poskw(x[1]));
		if(a == 'y' && b == 0 || a == 0 && b == 'x' || a == 'x' && b == 'x' || a == 'y' && b == 'y')
			return (0, px(0.0), px(0.0));
	}
	return position(x, ctx);
}

# (ox, oy), which x says, with the percentages of 0 its words and itself
# have kept as such: left is 0% (and left 8px is 8px, as Chromium has it)
sidepcts(x: array of ref Tok, ox, oy: Len): (Len, Len)
{
	(h, v) := (0, 0);
	if(len x < 3) {
		if(len x == 2 && (poskw(x[0]) == 'y' || poskw(x[1]) == 'x'))
			x = array[] of {x[1], x[0]};
		h = x[0].kind == Kident || x[0].kind == Kpercent;
		v = len x < 2 || x[1].kind == Kident || x[1].kind == Kpercent;
	}
	if(h && ox.kind == Lpx && ox.pct == 0.0)
		ox = Len(Lcalc, 0.0, 0.0, ref Expr('n', ox.px, 0.0, nil, nil));
	if(v && oy.kind == Lpx && oy.pct == 0.0)
		oy = Len(Lcalc, 0.0, 0.0, ref Expr('n', oy.px, 0.0, nil, nil));
	return (ox, oy);
}

poskw(t: ref Tok): int
{
	if(t.kind != Kident)
		return 0;
	case lower(t.s) {
	"left" or "right" =>	return 'x';
	"top" or "bottom" =>	return 'y';
	}
	return 'c';
}

# shape() (Shapes 2 §3.4)
shapefn(kids: array of ref Tok, ctx: ref Ctx, sh: ref Bshape): ref Bshape
{
	args := commas(kids);
	if(args == nil)
		return nil;
	a := nows(hd args);
	args = tl args;
	if(len a > 0 && a[0].kind == Kident)
		case lower(a[0].s) {
		"evenodd" =>
			sh.wind = 1;
			a = a[1:];
		"nonzero" =>
			a = a[1:];
		}
	if(len a < 2 || !isword(a[0], "from"))
		return nil;
	(ok, x, y) := shapeposition(a[1:], ctx);
	if(!ok || args == nil)
		return nil;
	cl := ref Shcmd('m', 0, array[] of {x, y}, nil, 0, 0, 0, 0.0) :: nil;
	for(; args != nil; args = tl args) {
		c := shapecmd(nows(hd args), ctx);
		if(c == nil)
			return nil;
		cl = c :: cl;
	}
	for(; cl != nil; cl = tl cl)
		sh.cmds = hd cl :: sh.cmds;
	sh.kind = SHcmds;
	return sh;
}

isword(t: ref Tok, s: string): int
{
	return t.kind == Kident && lower(t.s) == s;
}

shapecmd(a: array of ref Tok, ctx: ref Ctx): ref Shcmd
{
	if(len a == 0 || a[0].kind != Kident)
		return nil;
	c := ref Shcmd(0, 0, nil, nil, 0, 0, 0, 0.0);
	op := lower(a[0].s);
	if(op == "close") {
		c.op = 'z';
		if(len a != 1)
			return nil;
		return c;
	}
	if(len a < 3)
		return nil;
	if(isword(a[1], "by"))
		c.by = 1;
	else if(!isword(a[1], "to"))
		return nil;
	a = a[2:];
	if(op == "hline" || op == "vline") {
		c.op = op[0];
		if(len a != 1)
			return nil;
		(ok, l) := shapelen(a[0], ctx, c.by, op[0]);
		if(!ok)
			return nil;
		c.l = array[] of {l};
		return c;
	}
	(n, x, y) := shapepoint(a, ctx, c.by);
	if(n == 0)
		return nil;
	a = a[n:];
	case op {
	"move" or "line" =>
		c.op = op[0];
		c.l = array[] of {x, y};
		if(len a != 0)
			return nil;
	"curve" or "smooth" =>
		c.op = op[0];
		c.l = array[6] of {* => px(0.0)};
		c.from = array[2] of {* => 0};
		c.l[0] = x;
		c.l[1] = y;
		if(len a == 0) {
			if(op == "curve")
				return nil;
			return c;
		}
		if(!isword(a[0], "with"))
			return nil;
		a = a[1:];
		for(;;) {
			if(c.n == 2 || c.n == 1 && op == "smooth")
				return nil;
			(n, x, y) = shapepoint(a, ctx, c.by);
			if(n == 0)
				return nil;
			c.l[2 + 2*c.n] = x;
			c.l[3 + 2*c.n] = y;
			a = a[n:];
			if(len a >= 2 && isword(a[0], "from")) {
				case lower(a[1].s) {
				"start" =>	c.from[c.n] = 1;
				"end" =>	c.from[c.n] = 2;
				"origin" =>	c.from[c.n] = 3;
				* =>	return nil;
				}
				a = a[2:];
			}
			c.n++;
			if(len a == 0)
				return c;
			if(a[0].kind != Kdelim || a[0].s != "/")
				return nil;
			a = a[1:];
		}
	"arc" =>
		c.op = 'a';
		c.l = array[4] of {* => px(0.0)};
		c.l[0] = x;
		c.l[1] = y;
		of1 := 0;
		while(len a > 0) {
			if(a[0].kind != Kident)
				return nil;
			case lower(a[0].s) {
			"of" =>
				if(len a < 2 || of1++)
					return nil;
				(ok, l) := length(a[1:2], ctx);
				if(!ok)
					return nil;
				c.l[2] = c.l[3] = l;
				a = a[2:];
				if(len a > 0 && a[0].kind != Kident) {
					(ok, l) = length(a[0:1], ctx);
					if(!ok)
						return nil;
					c.l[3] = l;
					a = a[1:];
				}
			"cw" =>	c.sweep = 1; a = a[1:];
			"ccw" =>	c.sweep = 0; a = a[1:];
			"large" =>	c.large = 1; a = a[1:];
			"small" =>	c.large = 0; a = a[1:];
			"rotate" =>
				if(len a < 2)
					return nil;
				(ok, d) := angle(a[1:2], ctx);
				if(!ok)
					return nil;
				c.angle = d * 180.0 / Math->Pi;
				a = a[2:];
			* =>
				return nil;
			}
		}
		if(!of1)
			return nil;
	* =>
		return nil;
	}
	return c;
}

# a point: lengths, or, where it is of the box, a position's words
shapepoint(a: array of ref Tok, ctx: ref Ctx, by: int): (int, Len, Len)
{
	if(len a < 2)
		return (0, px(0.0), px(0.0));
	if(poskw(a[0]) == 'y' || poskw(a[1]) == 'x')	# keywords in either order
		a = array[] of {a[1], a[0]};
	(okx, x) := shapelen(a[0], ctx, by, 'h');
	(oky, y) := shapelen(a[1], ctx, by, 'v');
	if(!okx || !oky)
		return (0, px(0.0), px(0.0));
	return (2, x, y);
}

shapelen(t: ref Tok, ctx: ref Ctx, by, axis: int): (int, Len)
{
	if(t.kind != Kident) {
		(ok, l) := length(array[] of {t}, ctx);
		return (ok, nopx(t, l));
	}
	if(by)
		return (0, px(0.0));
	p := -1.0;
	case lower(t.s) {
	"center" =>	p = 50.0;
	"left" or "x-start" =>	if(axis == 'h') p = 0.0;
	"right" or "x-end" =>	if(axis == 'h') p = 100.0;
	"top" or "y-start" =>	if(axis == 'v') p = 0.0;
	"bottom" or "y-end" =>	if(axis == 'v') p = 100.0;
	}
	if(p < 0.0)
		return (0, px(0.0));
	return (1, Len(Lpx, 0.0, p, nil));
}

# A <length-percentage>, or a calc() family function.
# polygon()'s arguments: its points, x and y alternately, and its fill rule
polygon(v: array of ref Tok, ctx: ref Ctx): (array of Len, int, int, Len)
{
	none: (array of Len, int, int, Len);
	none.t1 = none.t2 = 0;
	none.t3 = px(0.0);
	rnd := px(0.0);
	args := commas(v);
	wind := ~0;
	if(args != nil) {
		a := nows(hd args);
		k := 0;
		if(len a > 0 && a[0].kind == Kident)
			case lower(a[0].s) {
			"evenodd" => (wind, k) = (1, 1);
			"nonzero" => k = 1;
			"round" => ;
			* => return none;
			}
		if(k + 1 < len a && a[k].kind == Kident && lower(a[k].s) == "round") {
			(ok, r) := length(a[k+1:k+2], ctx);
			if(!ok || r.pct != 0.0 || r.kind != Lpx || r.px < 0.0 && a[k+1].kind != Kfunction)
				return none;
			if(r.px < 0.0)
				r.px = 0.0;
			rnd = r;
			k += 2;
		}
		if(k > 0) {
			if(k != len a)
				return none;
			args = tl args;
		}
	}
	pts: list of Len;
	n := 0;
	for(; args != nil; args = tl args) {
		a := nows(hd args);
		if(len a != 2)
			return none;
		(okx, lx) := length(a[0:1], ctx);
		(oky, ly) := length(a[1:2], ctx);
		if(!okx || !oky)
			return none;
		pts = ly :: lx :: pts;
		n += 2;
	}
	if(n < 2)
		return none;
	r := array[n] of Len;
	for(k := n - 1; pts != nil; pts = tl pts)
		r[k--] = hd pts;
	return (r, wind, 1, rnd);
}

length(v: array of ref Tok, ctx: ref Ctx): (int, Len)
{
	v = trim(v);
	if(len v != 1)
		return (0, kw(Lauto));
	t := v[0];
	case t.kind {
	Kdimension =>
		(ok, p) := unit(t.n, t.s, ctx);
		return (ok, px(p));
	Knumber =>
		if(t.n == 0.0 && t.s != "calc")
			return (1, px(0.0));
	Kpercent =>
		return (1, Len(Lpx, 0.0, t.n, nil));
	Kfunction =>
		if(ismath(t.s)) {
			e := calcexpr(t, ctx);
			if(e == nil)
				return (0, kw(Lauto));
			(lin, p, pc) := fold(e);
			if(lin && (pc != 0.0 || !tokpct(t.kids)))
				return (1, Len(Lpx, p, pc, nil));
			if(lin && sumonly(e))
				e = ref Expr('n', p, 0.0, nil, nil);
			return (1, Len(Lcalc, 0.0, 0.0, e));	# (a percentage that cancels still needs its basis: calc-height-block-1)
		}
	}
	return (0, kw(Lauto));
}

# whether a calculation is lengths and percentages added up
sumonly(e: ref Expr): int
{
	if(e.op != 'n' && e.op != '+' && e.op != '-')
		return 0;
	for(i := 0; i < len e.kids; i++)
		if(!sumonly(e.kids[i]))
			return 0;
	return 1;
}

# whether a function's tokens have a percentage in them (0% too:
# intrinsic-percent-non-replaced-002)
tokpct(v: array of ref Tok): int
{
	for(i := 0; i < len v; i++)
		if(v[i].kind == Kpercent || v[i].kids != nil && tokpct(v[i].kids))
			return 1;
	return 0;
}

# 2 where 水 stands upright in st's lines, which ic then measures down them
uprightic(st: ref St): int
{
	if((st.wmode == WMvrl || st.wmode == WMvlr) && st.torient != 2)
		return 2;
	return 0;
}

unit(n: real, u: string, ctx: ref Ctx): (int, real)
{
	case u {
	"px" => return (1, n*ctx.env.dpr);
	"em" => return (1, n*ctx.fs);
	"rem" => return (1, n*ctx.rootfs);
	"ex" or "cap" or "ch" =>
		if(fontmetrics != nil) {
			(xh, zw) := fontmetrics(ctx.fam, ctx.weight, ctx.italic, ctx.fs);
			if(u == "ch" && zw < 0.0) {
				# no "0" in the fonts named: half an em, an em
				# upright (Values 4 §6.1.1; ch-unit-019)
				if(ctx.upright == 1)
					return (1, n*ctx.fs*ctx.mscale);
				return (1, n*ctx.fs*0.5*ctx.mscale);
			}
			if(u == "ch" && ctx.upright == 1 && fontvch != nil &&
			   (va := fontvch(ctx.fam, ctx.weight, ctx.italic, ctx.fs, '0')) >= 0.0)
				return (1, n*va*ctx.mscale);	# its vertical advance (ch-unit-017)
			if(u == "ch")
				return (1, n*zw*ctx.mscale);
			return (1, n*xh*ctx.mscale);
		}
		return (1, n*ctx.fs*0.5);
	"rex" or "rcap" or "rch" =>
		r := ctx.root;
		if(fontmetrics != nil && r != nil) {
			(xh, zw) := fontmetrics(r.family, r.weight, r.fontstyle != FSnormal, r.fontsize);
			if(u != "rch")
				return (1, n*xh);
			if(zw < 0.0)
				zw = 0.5 * r.fontsize;
			return (1, n*zw);
		}
		return (1, n*ctx.rootfs*0.5);
	"ric" =>
		r := ctx.root;
		if(r != nil && uprightic(r) && fontvch != nil &&
		   (va := fontvch(r.family, r.weight, r.fontstyle != FSnormal, r.fontsize, 16r6C34)) >= 0.0)
			return (1, n*va);
		if(fontic != nil && r != nil)
			return (1, n*fontic(r.family, r.weight, r.fontstyle != FSnormal, r.fontsize));
		return (1, n*ctx.rootfs);
	"ic" =>
		if(ctx.upright && fontvch != nil &&
		   (va := fontvch(ctx.fam, ctx.weight, ctx.italic, ctx.fs, 16r6C34)) >= 0.0)
			return (1, n*va);	# (ic-unit-009)
		if(fontic != nil)
			return (1, n*fontic(ctx.fam, ctx.weight, ctx.italic, ctx.fs));	# (ic-unit-013 to -015)
		return (1, n*ctx.fs);
	"lh" => return (1, n*ctx.lh);
	"rlh" =>
		if(ctx.root != nil)
			return (1, n*lineheightpx(ctx.root));
		if(initial == nil)
			return (1, n*ctx.rootfs*1.2);
		return (1, n*lineheightpx(initial));
	"vi" or "svi" or "lvi" or "dvi" or "vb" or "svb" or "lvb" or "dvb" =>
		# the inline axis or the block axis, vertical or not
		if((u[len u - 1] == 'i') == ((ctx.pct & 2) == 0))
			return (1, n*real ctx.env.width/100.0);
		return (1, n*real ctx.env.height/100.0);
	"cqw" or "cqh" or "cqi" or "cqb" or "cqmin" or "cqmax" =>
		return (1, n*cqunit(u, ctx)/100.0);
	"vw" or "svw" or "lvw" or "dvw" => return (1, n*real ctx.env.width/100.0);
	"vh" or "svh" or "lvh" or "dvh" => return (1, n*real ctx.env.height/100.0);
	"vmin" or "svmin" or "lvmin" or "dvmin" =>
		m := ctx.env.width;
		if(ctx.env.height < m)
			m = ctx.env.height;
		return (1, n*real m/100.0);
	"vmax" or "svmax" or "lvmax" or "dvmax" =>
		m := ctx.env.width;
		if(ctx.env.height > m)
			m = ctx.env.height;
		return (1, n*real m/100.0);
	"pt" => return (1, n*96.0/72.0 * ctx.env.dpr);
	"pc" => return (1, n*16.0 * ctx.env.dpr);
	"in" => return (1, n*96.0 * ctx.env.dpr);
	"cm" => return (1, n*96.0/2.54 * ctx.env.dpr);
	"mm" => return (1, n*96.0/25.4 * ctx.env.dpr);
	"q" => return (1, n*96.0/101.6 * ctx.env.dpr);
	}
	return (0, 0.0);
}

# calc() and friends (CSS Values 4 §10) as an expression tree.
# the element being styled, for sibling-index() and sibling-count()
docsib: ref Doc;	# (limbo lays the module's data out by name, literals among it: named so it stays within an indirect operand's 64K)
sibnode := 0;

calcexpr(t: ref Tok, ctx: ref Ctx): ref Expr
{
	e := calcexpr1(t, ctx);
	if(e != nil && ((ty := exprtype(e)) > 1 || ty < 0 && hasangle(e)))
		return nil;	# (an angle or a time; an angle and a percentage in a conic gradient, its own)
	if(e != nil && nanexpr(e)) {
		# not a number, whatever a percentage in it comes to: 0
		# (Values 4 10.9.1; calc-infinity-nan-computed)
		if(exprtype(e) == 1)
			return ref Expr('k', 0.0, 0.0, nil, nil);
		return ref Expr('n', 0.0, 0.0, nil, nil);
	}
	return e;
}

nanexpr(e: ref Expr): int
{
	if(e.op == 'A' || e.op == 'Z' || e.op == 'R')
		return 0;	# (an anchor's is what it falls back on)
	if((e.op == 'k' || e.op == 'n') && (e.px != e.px || e.pct != e.pct))
		return 1;
	for(i := 0; i < len e.kids; i++)
		if(nanexpr(e.kids[i]))
			return 1;
	if(e.op == '+' || e.op == '-') {
		(ok, p, pc) := fold(e);
		return ok && (p >= CALCMAX && pc <= -CALCMAX || p <= -CALCMAX && pc >= CALCMAX);
	}
	return 0;
}

hasangle(e: ref Expr): int
{
	if(e.op == 'g' || e.op == 't')
		return 1;
	for(i := 0; i < len e.kids; i++)
		if(hasangle(e.kids[i]))
			return 1;
	return 0;
}

# a calculation whose value is an angle (2), in radians, or a time (3),
# in seconds
calctyped(t: ref Tok, ty: int, ctx: ref Ctx): (int, real)
{
	if(t.kind != Kfunction || !ismath(t.s))
		return (0, 0.0);
	if(ctx == nil)
		ctx = plainctx();
	e := calcexpr1(t, ctx);
	if(e == nil || exprtype(e) != ty)
		return (0, 0.0);
	n := evalexpr(e, 0.0);
	if(ty == 2 && math->fabs(n) >= CALCMAX/2.0)
		n = 0.0;	# (an endless angle is none, Values 4 §10.9.1)
	return (1, n);
}

plainctx(): ref Ctx
{
	return ref Ctx(16.0, 16.0, 19.2, ref Env(1024, 768, 1.0, 0, 0, 0, 0, 0, 0, 0, nil, 0, 0), 0, nil, 400, 0, 1.0, 0, nil);
}

# random() (Values 5 §9): how far between its first and second, base, is
# drawn from what its key says it is shared by (css->rekey has said it
# in full); a constant, but where they are percentages of what is not
# known yet
hasperc(e: ref Expr): int
{
	if(e.op == 'n' && e.pct != 0.0)
		return 1;
	for(i := 0; i < len e.kids; i++)
		if(hasperc(e.kids[i]))
			return 1;
	return 0;
}

randomfn(args: list of array of ref Tok, ctx: ref Ctx): ref Expr
{
	if(norandom)
		return nil;
	base := -1.0;
	key := "";
	el := 0;
	if(args != nil && len (k := nows(hd args)) > 0 && k[0].kind == Kident) {
		if(lower(k[0].s) == "fixed") {
			if(len k != 2)
				return nil;
			b := calcexpr1(ref Tok(Kfunction, "calc", 0.0, 0, k[1:], nil), ctx);
			if(b == nil || !isnum(b))
				return nil;
			base = evalexpr(b, 0.0);
			args = tl args;
		} else if(lower(k[0].s) == "element-scoped" || prefix(k[0].s, "--") || prefix(k[0].s, "ua-")) {
			for(i := 0; i < len k; i++)
				if(lower(k[i].s) == "element-scoped")
					el = 1;
				else
					key += k[i].s + " ";
			args = tl args;
		}
	}
	n := len args;
	if(n != 2 && n != 3)
		return nil;
	kids := array[n] of ref Expr;
	pct := 0;
	for(i := 0; i < n; i++) {
		w := nows(hd args);
		if(len w == 1 && w[0].kind == Kident && lower(w[0].s) == "nan")
			kids[i] = ref Expr('k', Math->NaN, 0.0, nil, nil);
		else
			kids[i] = sum(w, ctx);
		if(kids[i] == nil)
			return nil;
		pct |= hasperc(kids[i]);
		args = tl args;
	}
	if(!sametype(kids))
		return nil;
	if(base < 0.0 && base != -1.0)
		base = 0.0;
	else if(base < 0.0)
		base = randombase(key, el);
	if(base >= 1.0)
		base = 0.999999;
	e := ref Expr('R', base, 0.0, kids, nil);
	if(pct)
		return e;
	v := evalpart(e, 0.0);
	case exprtype(e) {
	0 =>	return ref Expr('n', v, 0.0, nil, nil);
	1 =>	return ref Expr('k', v, 0.0, nil, nil);
	2 =>	return ref Expr('g', v, 0.0, nil, nil);
	3 =>	return ref Expr('t', v, 0.0, nil, nil);
	}
	return nil;
}

# from 0 up to 1, the same each time for a key in a document, and an
# element of it where it is the element's own
randombase(key: string, el: int): real
{
	h := big 16r1000193;
	if(docsib != nil)
		h ^= big docsib.seed << 20;
	if(el)
		key += string sibnode;
	if(el && fnscope != nil && fnscope.call != nil)
		key += fnscope.call;
	for(i := 0; i < len key; i++)
		h = (h ^ big key[i]) * big 1099511628211;
	for(i = 0; i < 2; i++) {
		h ^= h >> 32 & big 16rffffffff;
		h *= big 16r2545F4914F6CDD1D;
	}
	return real (h >> 12 & big 16rFFFFFFFFFFFFF) / 4503599627370496.0;
}

randomvalue(base, lo, hi, step: real): real
{
	if(lo != lo || hi != hi || step != step)
		return Math->NaN;
	# (CALCMAX itself is infinity; a number past it is a number)
	if(lo == CALCMAX)
		return lo;
	if(hi == CALCMAX || lo == -CALCMAX)
		return Math->NaN;
	if(hi <= lo || step == CALCMAX)
		return lo;
	if(step <= 0.0)
		return lo + base * (hi - lo);
	n := math->floor((hi - lo) / step + 1e-6) + 1.0;
	return lo + math->floor(base * n) * step;
}

calcexpr1(t: ref Tok, ctx: ref Ctx): ref Expr
{
	args := splitcommas(t.kids);
	case t.s {
	"anchor" or "anchor-size" =>
		return anchorfn(t, args, ctx);
	"sibling-index" or "sibling-count" =>
		# where the element is among its parent's elements, from 1; how
		# many they are (Values 5 §8.1)
		if(len t.kids != 0 || docsib == nil || sibnode == 0)
			return nil;
		(idx, cnt) := (1, 0);
		p := docsib.nodes[sibnode].parent;	# (a shadow root, of those at the top of its tree)
		if(p <= 1 || tlmark == "\u0003")	# (an outer tree's ::part() is told nothing of this one)
			return ref Expr('k', 1.0, 0.0, nil, nil);
		for(c := docsib.nodes[p].first; c != 0; c = docsib.nodes[c].next)
			if(docsib.nodes[c].kind == Dom->Element) {
				cnt++;
				if(c == sibnode)
					idx = cnt;
			}
		if(t.s == "sibling-count")
			idx = cnt;
		return ref Expr('k', real idx, 0.0, nil, nil);
	"calc" or "-webkit-calc" =>
		if(len args != 1)
			return nil;
		return sum(nows(hd args), ctx);
	"random" =>
		return randomfn(args, ctx);
	"min" or "max" =>
		kids := array[len args] of ref Expr;
		i := 0;
		for(; args != nil; args = tl args)
			if((kids[i++] = sum(nows(hd args), ctx)) == nil)
				return nil;
		op := 'm';
		if(t.s == "max")
			op = 'M';
		if(!sametype(kids))
			return nil;	# a number beside a length (max-unitless-zero-invalid: min(0, 100%))
		return ref Expr(op, 0.0, 0.0, kids, nil);
	"clamp" =>
		if(len args != 3)
			return nil;
		kids := array[3] of ref Expr;
		for(i := 0; i < 3; i++) {
			if((kids[i] = sum(nows(hd args), ctx)) == nil)
				return nil;
			args = tl args;
		}
		if(!sametype(kids))
			return nil;
		return ref Expr('c', 0.0, 0.0, kids, nil);
	"round" =>
		# round([nearest | up | down | to-zero]?, A, B?) (Values 4 §10.6)
		strat := 0.0;
		if(args != nil && len (a0 := nows(hd args)) == 1 && a0[0].kind == Kident) {
			case lower(a0[0].s) {
			"nearest" =>	strat = 0.0;
			"up" =>	strat = 1.0;
			"down" =>	strat = 2.0;
			"to-zero" =>	strat = 3.0;
			* =>	strat = -1.0;
			}
			if(strat >= 0.0)
				args = tl args;
			else
				strat = 0.0;
		}
		if(args == nil || len args > 2)
			return nil;
		a := sum(nows(hd args), ctx);
		b := ref Expr('k', 1.0, 0.0, nil, nil);
		if(tl args != nil)
			b = sum(nows(hd tl args), ctx);
		if(a == nil || b == nil || !sametype(array[] of {a, b}))
			return nil;
		return ref Expr('r', strat, 0.0, array[] of {a, b}, nil);
	"mod" or "rem" =>
		if(len args != 2)
			return nil;
		a := sum(nows(hd args), ctx);
		b := sum(nows(hd tl args), ctx);
		if(a == nil || b == nil || !sametype(array[] of {a, b}))
			return nil;
		op := 'o';
		if(t.s == "rem")
			op = 'e';
		return ref Expr(op, 0.0, 0.0, array[] of {a, b}, nil);
	"progress" =>
		# how far the first is from the second to the third (Values 5 §9.1)
		if(len args != 3)
			return nil;
		(pv, p0, p1) := (css->tostring(hd args), css->tostring(hd tl args), css->tostring(hd tl tl args));
		(p, q) := ("clamp(0, ", ", 1)");
		if(prefix(pv, "no-clamp ")) {
			(p, q) = ("calc(", ")");
			pv = pv[9:];
		}
		if((den := sum(nows(css->tokenize("(" + p1 + ") - (" + p0 + ")")), ctx)) != nil) {
			(lin, dp, dpc) := fold(den);
			if(lin && dp == 0.0 && dpc == 0.0)
				return ref Expr('k', 0.0, 0.0, nil, nil);	# (no distance: none of it)
		}
		w := trim(css->tokenize(p + "(" + pv + " - (" + p0 + ")) / (" + p1 + " - (" + p0 + "))" + q));
		return calcexpr1(w[0], ctx);
	"abs" or "sign" =>
		if(len args != 1 || (a := sum(nows(hd args), ctx)) == nil)
			return nil;
		op := 'a';
		if(t.s == "sign")
			op = 's';
		return ref Expr(op, 0.0, 0.0, array[] of {a}, nil);
	}
	for(f := 0; f < len mathfns; f++)
		if(mathfns[f] == t.s)
			break;
	n := len args;
	if(f == len mathfns || n == 0)
		return nil;
	case f {
	Matan2 or Mpow =>
		if(n != 2)
			return nil;
	Mlog =>
		if(n > 2)
			return nil;
	Mhypot =>
		;
	* =>
		if(n != 1)
			return nil;
	}
	kids := array[n] of ref Expr;
	for(i := 0; i < n; i++) {
		if((kids[i] = sum(nows(hd args), ctx)) == nil)
			return nil;
		args = tl args;
		ty := exprtype(kids[i]);
		case f {
		Msin or Mcos or Mtan =>
			if(ty != 1 && ty != 2)
				return nil;
		Matan2 or Mhypot =>
			if(ty < 0 || ty != exprtype(kids[0]))
				return nil;
		* =>
			if(ty != 1)
				return nil;
		}
	}
	return ref Expr('f', real f, 0.0, kids, nil);
}

# ---- anchor positioning (Anchor Position 1) ----

anchidx: ref Index;	# the rules of the element being styled, for its pseudo-elements
anchorok := 0;	# the declaration being read may use anchor-size() (1), and anchor() too (2)

# anchor(<name>? && <side>, <fallback>?) and anchor-size([<name> ||
# <size>]?, <fallback>?)
anchorfn(t: ref Tok, args: list of array of ref Tok, ctx: ref Ctx): ref Expr
{
	size := t.s == "anchor-size";
	if(anchorok == 0 || !size && anchorok != 2 || len args > 2)
		return nil;
	(name, side) := ("", -1);
	x: array of ref Tok;
	if(args != nil)
		x = nows(hd args);
	for(i := 0; i < len x; i++) {
		if(x[i].kind == Kident && prefix(x[i].s, "--")) {
			if(name != "")
				return nil;
			name = x[i].s;
			continue;
		}
		if(side >= 0)
			return nil;
		if(size)
			side = sizeword(x[i]);
		else
			side = sideword(x[i], ctx);
		if(side < 0)
			return nil;
	}
	if(side < 0) {
		if(!size || len args > 1 && len x == 0)
			if(!size)
				return nil;
		side = AZauto;
	}
	kids: array of ref Expr;
	if(len args == 2) {
		f := sum(nows(hd tl args), ctx);
		if(f == nil || (ty := exprtype(f)) == 1 && !(f.op == 'k' && f.px == 0.0) || ty > 1)
			return nil;
		kids = array[] of {f};
	} else if(size && len x == 0 && args != nil && len hd args > 0)
		return nil;
	op := 'A';
	if(size)
		op = 'Z';
	e := ref Expr(op, 0.0, real side, kids, nil);
	if((e.s = name) != nil)
		e.s += anctree();
	return e;
}

sideword(t: ref Tok, ctx: ref Ctx): int
{
	case t.kind {
	Kpercent =>
		return 1000 + int t.n;
	Kfunction =>
		e := calcexpr1(t, ctx);
		if(e == nil)
			return -1;
		(ok, p, pc) := fold(e);
		if(!ok || p != 0.0)
			return -1;
		return 1000 + int pc;
	Kident =>
		case lower(t.s) {
		"left" => return ASleft;
		"right" => return ASright;
		"top" => return AStop;
		"bottom" => return ASbottom;
		"start" => return ASstart;
		"end" => return ASend;
		"self-start" => return ASsstart;
		"self-end" => return ASsend;
		"inside" => return ASinside;
		"outside" => return ASoutside;
		"center" => return 1050;
		}
	}
	return -1;
}

sizeword(t: ref Tok): int
{
	if(t.kind == Kident)
		case lower(t.s) {
		"width" => return AZwidth;
		"height" => return AZheight;
		"block" => return AZblock;
		"inline" => return AZinline;
		"self-block" => return AZsblock;
		"self-inline" => return AZsinline;
		}
	return -1;
}

hasanchorfn(e: ref Expr): int
{
	if(e == nil)
		return 0;
	if(e.op == 'A' || e.op == 'Z')
		return 1;
	for(i := 0; i < len e.kids; i++)
		if(hasanchorfn(e.kids[i]))
			return 1;
	return 0;
}

flipside(e: ref Expr, how: int): ref Expr
{
	if(!hasanchorfn(e))
		return e;
	kids: array of ref Expr;
	if(e.kids != nil) {
		kids = array[len e.kids] of ref Expr;
		for(i := 0; i < len kids; i++)
			kids[i] = flipside(e.kids[i], how);
	}
	pc := e.pct;
	if(e.op == 'A' && how == 1) {
		case int pc {
		ASleft => pc = real ASright;
		ASright => pc = real ASleft;
		AStop => pc = real ASbottom;
		ASbottom => pc = real AStop;
		ASstart => pc = real ASend;
		ASend => pc = real ASstart;
		ASsstart => pc = real ASsend;
		ASsend => pc = real ASsstart;
		* =>
			if(pc >= 500.0)
				pc = 2100.0 - pc;
		}
	} else if(e.op == 'A')
		case int pc {
		ASleft => pc = real AStop;
		ASright => pc = real ASbottom;
		AStop => pc = real ASleft;
		ASbottom => pc = real ASright;
		}
	else if(e.op == 'Z' && how == 2)
		case int pc {
		AZwidth => pc = real AZheight;
		AZheight => pc = real AZwidth;
		AZblock => pc = real AZinline;
		AZinline => pc = real AZblock;
		AZsblock => pc = real AZsinline;
		AZsinline => pc = real AZsblock;
		}
	n := ref *e;
	(n.pct, n.kids) = (pc, kids);
	return n;
}

flipl(l: Len, how: int): Len
{
	if(l.e != nil)
		l.e = flipside(l.e, how);
	return l;
}

flipal(a: int): int
{
	case a {
	ALstart => return ALend;
	ALend => return ALstart;
	ALleft => return ALright;
	ALright => return ALleft;
	ALflowstart => return ALflowend;
	ALflowend => return ALflowstart;
	}
	return a;
}

fliptracks(a: int): int
{
	t := a & ~(PAstart|PAend);
	if(a & PAstart)
		t |= PAend;
	if(a & PAend)
		t |= PAstart;
	return t;
}

isxaxis(a, v: int): int
{
	case a & 7 {
	PAx => return 1;
	PAinline => return !v;
	PAblock => return v;
	}
	return 0;
}

# a <try-tactic> done to a style
flipstyle(s: ref St, tac: string)
{
	v := s.wmode != WMhtb;
	case tac {
	"flip-block" =>
		if(v)
			tac = "flip-x";
		else
			tac = "flip-y";
	"flip-inline" =>
		if(v)
			tac = "flip-y";
		else
			tac = "flip-x";
	}
	(a, b) := (s.posarea & 255, s.posarea >> 8);
	case tac {
	"flip-y" =>
		(s.top, s.bottom) = (flipl(s.bottom, 1), flipl(s.top, 1));
		(s.mt, s.mb) = (s.mb, s.mt);
		if(v)
			s.justifyself = flipal(s.justifyself);
		else
			s.alignself = flipal(s.alignself);
		if(s.posarea)
			if(isxaxis(a, v))
				b = fliptracks(b);
			else
				a = fliptracks(a);
	"flip-x" =>
		(s.left, s.right) = (flipl(s.right, 1), flipl(s.left, 1));
		(s.ml, s.mr) = (s.mr, s.ml);
		if(v)
			s.alignself = flipal(s.alignself);
		else
			s.justifyself = flipal(s.justifyself);
		if(s.posarea)
			if(isxaxis(a, v))
				a = fliptracks(a);
			else
				b = fliptracks(b);
	"flip-start" =>
		# the block and inline axes exchanged, start for start
		(nt, nr, nb, nl) := (s.left, s.bottom, s.right, s.top);
		(mt, mr, mb, ml) := (s.ml, s.mb, s.mr, s.mt);
		if((s.wmode == WMvrl || s.wmode == WMsrl) != s.dirrtl) {
			(nt, nr, nb, nl) = (s.right, s.top, s.left, s.bottom);
			(mt, mr, mb, ml) = (s.mr, s.mt, s.ml, s.mb);
			(nt, nr, nb, nl) = (flipl(nt, 1), flipl(nr, 1), flipl(nb, 1), flipl(nl, 1));
			(a, b) = (diagtracks(a), diagtracks(b));
		}
		(s.top, s.right, s.bottom, s.left) = (flipl(nt, 2), flipl(nr, 2), flipl(nb, 2), flipl(nl, 2));
		(s.mt, s.mr, s.mb, s.ml) = (mt, mr, mb, ml);
		(s.width, s.height) = (flipl(s.height, 2), flipl(s.width, 2));
		(s.minwidth, s.minheight) = (flipl(s.minheight, 2), flipl(s.minwidth, 2));
		(s.maxwidth, s.maxheight) = (flipl(s.maxheight, 2), flipl(s.maxwidth, 2));
		(s.alignself, s.justifyself) = (s.justifyself, s.alignself);
		sf := s.safe;
		s.safe = sf & ~(16r4 | 16r8 | 16r40 | 16r80 | 16r400 | 16r800);
		s.safe |= (sf & 16r444) << 1 | (sf & 16r888) >> 1;
		(a, b) = (swapaxis(b), swapaxis(a));
		if((a & 7) == PAx || (a & 7) == PAinline || (b & 7) == PAy || (b & 7) == PAblock)
			(a, b) = (b, a);
	}
	if(s.posarea)
		s.posarea = a | b << 8;
}

# a physical axis' tracks under a flip across the other diagonal
diagtracks(a: int): int
{
	if((a & 7) == PAx || (a & 7) == PAy)
		if((a & 24) == PAphys)
			return fliptracks(a);
	return a;
}

swapaxis(a: int): int
{
	ax := a & 7;
	case ax {
	PAx => ax = PAy;
	PAy => ax = PAx;
	PAblock => ax = PAinline;
	PAinline => ax = PAblock;
	}
	return a & ~7 | ax;
}

# a <position-area> keyword's bits, -1 if it is none
areaword(s: string): int
{
	r := 0;
	if(prefix(s, "span-")) {
		if(s == "span-all")
			return PAany | PAstart|PAmid|PAend;
		r = PAmid;
		s = s[5:];
	}
	if(s == "center" && r == 0)
		return PAany | PAmid;
	if(prefix(s, "self-")) {
		r |= PAself;
		s = s[5:];
	}
	ax := PAany;
	if(len s > 2 && s[1] == '-' && (s[0] == 'x' || s[0] == 'y')) {
		ax = PAx;
		if(s[0] == 'y')
			ax = PAy;
		s = s[2:];
	} else if(prefix(s, "block-")) {
		ax = PAblock;
		s = s[6:];
	} else if(prefix(s, "inline-")) {
		ax = PAinline;
		s = s[7:];
	}
	case s {
	"start" =>	r |= ax | PAstart;
	"end" =>	r |= ax | PAend;
	* =>
		if(ax != PAany || r & PAself)
			return -1;
		case s {
		"left" =>	r |= PAx | PAstart;
		"right" =>	r |= PAx | PAend;
		"top" =>	r |= PAy | PAstart;
		"bottom" =>	r |= PAy | PAend;
		* =>	return -1;
		}
		return r;
	}
	if(!(r & PAself))
		r |= PAcb;
	return r;
}

positionarea(v: array of ref Tok): int
{
	x := nows(v);
	if(len x < 1 || len x > 2)
		return -1;
	for(i := 0; i < len x; i++)
		if(x[i].kind != Kident)
			return -1;
	a := areaword(lower(x[0].s));
	if(len x == 1 && lower(x[0].s) == "none")
		return 0;
	if(a < 0)
		return -1;
	b := a;
	amb := (a & 7) == PAany;
	if(len x == 2) {
		b = areaword(lower(x[1].s));
		if(b < 0)
			return -1;
	} else if(!amb)
		b = PAany | PAstart|PAmid|PAend;	# the other axis: all of it
	(aa, ba) := (a & 7, b & 7);
	neither := PAstart|PAmid|PAend;	# (center and span-all go with any axis; start and end with each other)
	anya := aa == PAany && ((a & 224) == PAmid || (a & 224) == neither);
	anyb := ba == PAany && ((b & 224) == PAmid || (b & 224) == neither);
	if(aa == PAany && ba != PAany && !anya || ba == PAany && aa != PAany && !anyb)
		return -1;
	if(aa != PAany && ba != PAany && (aa == ba || (aa <= PAy) != (ba <= PAy)))
		return -1;
	if(aa == PAx || aa == PAinline || ba == PAy || ba == PAblock)
		(a, b, aa, ba) = (b, a, ba, aa);
	if(aa == PAany && ba == PAany)
		(a, b) = (a | PAblock, b | PAinline);
	else if(aa == PAany)
		a |= PAy + (ba - PAx) / 2;
	else if(ba == PAany)
		b |= PAx + 3 * (aa - PAy);
	return a | b << 8;
}

# the styles of st's position-try-fallbacks
trystyles(st: ref St, mds: list of ref Md, nmd: int, idx: ref Index, parent, bp: ref St, ctx: ref Ctx, d: ref Doc, n: int): array of ref St
{
	r: list of ref St;
	st.trysig = string st.tryord;
	for(l := st.tryf; l != nil; l = tl l) {
		x := hd l;
		st.trysig += "," + css->tostring(x);
		(ml, nm) := (mds, nmd);
		tacs: list of string;
		missing := 0;
		area := 0;
		for(i := 0; i < len x; i++) {
			w := x[i].s;
			if(prefix(w, "--")) {
				(there, dl) := tryrule(w, mds, nmd, idx);
				if(!there) {
					missing = 1;
					break;
				}
				for(k := 0; k < len dl; k++)
					if(!dl[k].important) {
						st.trysig += ";" + dl[k].name + ":" + css->tostring(dl[k].val);
						ml = ref Md(398, 0, k, dl[k], 0) :: ml;
						nm++;
					}
			} else if(prefix(lower(w), "flip-"))
				tacs = lower(w) :: tacs;
			else
				area = 1;
		}
		if(missing)
			continue;
		if(area) {
			ml = ref Md(398, 0, 0, ref Decl("position-area", x, 0, 1), 0) :: ml;
			nm++;
		}
		t := cascade(sortmd(ml, nm), parent, ctx);
		fixup(t, parent, bp, d, n);
		ord: list of string;
		for(; tacs != nil; tacs = tl tacs)
			ord = hd tacs :: ord;
		for(; ord != nil; ord = tl ord)
			flipstyle(t, hd ord);
		t.tries = nil;
		anchbits(t);
		r = t :: r;
	}
	a := array[len r] of ref St;
	for(i := len a - 1; i >= 0; i--) {
		a[i] = hd r;
		r = tl r;
	}
	return a;
}

# what of anchor positioning a style asks for; for a box that is not
# positioned, which has none of it, what is left without it
anchbits(st: ref St)
{
	st.anch = 0;
	abs := st.position == Pabsolute || st.position == Pfixed;
	if(!abs) {
		if(st.alignself == ALanchor)
			st.alignself = ALcenter;	# (anchor-center in every other layout: center)
		if(st.justifyself == ALanchor)
			st.justifyself = ALcenter;
	}
	fns := 0;
	a := array[] of {st.top, st.right, st.bottom, st.left, st.width, st.height, st.minwidth, st.minheight,
		st.maxwidth, st.maxheight, st.mt, st.mr, st.mb, st.ml};
	for(i := 0; i < len a; i++)
		if(a[i].kind == Lcalc && hasanchorfn(a[i].e)) {
			fns = 1;
			if(!abs) {
				e := noanchor(a[i].e);
				if(e != nil)
					a[i].e = e;
				else if(i < 8)
					a[i] = kw(Lauto);
				else if(i < 10)
					a[i] = initial.maxwidth;
				else
					a[i] = px(0.0);
			}
		}
	if(!abs) {
		if(fns) {
			(st.top, st.right, st.bottom, st.left) = (a[0], a[1], a[2], a[3]);
			(st.width, st.height, st.minwidth, st.minheight) = (a[4], a[5], a[6], a[7]);
			(st.maxwidth, st.maxheight) = (a[8], a[9]);
			(st.mt, st.mr, st.mb, st.ml) = (a[10], a[11], a[12], a[13]);
		}
		return;
	}
	if(fns)
		st.anch |= ANfn;
	if(st.posarea)
		st.anch |= ANarea;
	if(st.alignself == ALanchor || st.justifyself == ALanchor)
		st.anch |= ANcenter;
	if(st.tries != nil)
		st.anch |= ANtry;
	if(st.posvis || st.posanchor != nil)
		st.anch |= ANvis;
}

# e as it is with no anchor there is: the fallbacks; nil if one has none
noanchor(e: ref Expr): ref Expr
{
	if(e.op == 'A' || e.op == 'Z') {
		if(e.kids == nil)
			return nil;
		return noanchor(e.kids[0]);
	}
	if(!hasanchorfn(e))
		return e;
	n := ref *e;
	n.kids = array[len e.kids] of ref Expr;
	for(i := 0; i < len e.kids; i++)
		if((n.kids[i] = noanchor(e.kids[i])) == nil)
			return nil;
	return n;
}

# the anchor positioning of an element's or a pseudo-element's style,
# once it has its fallbacks
anchored(st: ref St, mds: list of ref Md, nmd: int, idx: ref Index, parent, bp: ref St, ctx: ref Ctx, d: ref Doc, n: int)
{
	if(st.tryf != nil && (st.position == Pabsolute || st.position == Pfixed))
		st.tries = trystyles(st, mds, nmd, idx, parent, bp, ctx, d, n);
	anchbits(st);
}

# @position-try --name { ... }: what it may set (Anchor Position 1 §6.3)
postry(prelude, blk: array of ref Tok): (string, array of ref Decl)
{
	p := trim(prelude);
	if(len p != 1 || p[0].kind != Kident || !prefix(p[0].s, "--"))
		return (nil, nil);
	l := css->parsedecls(css->tostring(blk));
	r := array[len l] of ref Decl;
	n := 0;
	for(i := 0; i < len l; i++) {
		nm := l[i].name;
		case nm {
		"top" or "right" or "bottom" or "left" or "width" or "height" or "min-width" or "min-height" or
		"max-width" or "max-height" or "block-size" or "inline-size" or "min-block-size" or
		"min-inline-size" or "max-block-size" or "max-inline-size" or "align-self" or "justify-self" or
		"place-self" or "position-anchor" or "position-area" =>
			;
		* =>
			if(!prefix(nm, "inset") && !prefix(nm, "margin") && !prefix(nm, "--"))
				continue;
		}
		if(!l[i].important)
			r[n++] = l[i];
	}
	return (p[0].s, r[0:n]);
}

# a comma list of dashed identifiers, or none (nil), or all ("*");
# ok is 0 for anything else
# the tree the declaration being applied is in, as the names of anchors
# in it end: nothing for the document's own, as a name is another's in
# another tree (Scoping 1 3.5; anchor-name-in-shadow)
anctree(): string
{
	d := docsib;
	if(d == nil || d.shadows == nil || sibnode <= 0)
		return "";
	t := shadowin(d, sibnode);
	if(tlmark == "\u0003" && t != 0) {	# a ::part() rule's: the tree of its host
		for(l := d.shadows; l != nil; l = tl l)
			if((hd l).t1 == t) {
				t = shadowin(d, (hd l).t0);
				break;
			}
	} else if(tlmark == "\u0002") {
		u := 0;
		for(l := d.shadows; l != nil; l = tl l)
			if((hd l).t0 == sibnode)
				u = (hd l).t1;	# :host's
		for(l = d.shadows; u == 0 && l != nil; l = tl l)
			if((hd l).t0 == d.nodes[sibnode].parent)
				u = (hd l).t1;	# ::slotted()'s
		if(u != 0)
			t = u;
	}
	if(t == 0)
		return "";
	return "\u0001" + string t;
}

# the root of the shadow tree n is in, 0 in the document's own
shadowin(d: ref Doc, n: int): int
{
	while(d.nodes[n].parent != 0)
		n = d.nodes[n].parent;
	if(n == 1)
		return 0;
	return n;
}

dashedlist(v: array of ref Tok, all: int): (int, list of string)
{
	r: list of string;
	for(l := splitcommas(v); l != nil; l = tl l) {
		x := nows(hd l);
		if(len x != 1 || x[0].kind != Kident)
			return (0, nil);
		if(prefix(x[0].s, "--")) {
			r = x[0].s + anctree() :: r;
			continue;
		}
		if(tl l != nil || r != nil)
			return (0, nil);
		w := lower(x[0].s);
		if(w == "none")
			return (1, nil);
		if(w == "all" && all)
			return (1, "*" + anctree() :: nil);
		return (0, nil);
	}
	o: list of string;	# (as they were given)
	for(; r != nil; r = tl r)
		o = hd r :: o;
	return (o != nil, o);
}

# whether x is one of position-try-fallbacks'
tryok(x: array of ref Tok): int
{
	if(len x == 0)
		return 0;
	(names, tacs, seen) := (0, 0, "");
	for(i := 0; i < len x; i++) {
		if(x[i].kind != Kident)
			return 0;
		w := x[i].s;
		if(prefix(w, "--"))
			names++;
		else case lower(w) {
		"flip-block" or "flip-inline" or "flip-start" or "flip-x" or "flip-y" =>
			tacs++;
		}
	}
	if(names > 1 || names + tacs != 0 && names + tacs != len x)
		return 0;
	if(names + tacs == 0)
		return positionarea(x) > 0;
	return 1;
}
# whether an expression is a number (1), a length or percentage (0), an
# angle (2), a time (3), or cannot be told (-1)
exprtype(e: ref Expr): int
{
	case e.op {
	'k' => return 1;
	'n' or 'A' or 'Z' => return 0;
	'+' or '-' or 'm' or 'M' or 'c' =>
		if(len e.kids == 0)
			return -1;
		t := exprtype(e.kids[0]);
		for(i := 1; i < len e.kids; i++)
			if(exprtype(e.kids[i]) != t)
				return -1;
		return t;
	'*' =>
		if(len e.kids != 2)
			return -1;
		(a, b) := (exprtype(e.kids[0]), exprtype(e.kids[1]));
		if(a == 1)
			return b;
		if(b == 1)
			return a;
		return -1;
	'/' =>
		if(len e.kids != 2)
			return -1;
		(a, b) := (exprtype(e.kids[0]), exprtype(e.kids[1]));
		if(a < 0 && b >= 0 && (p := e.kids[0]).op == '*' && len p.kids == 2) {
			# (1em * 1deg / 1px: one of two is divided away)
			(c, k) := (exprtype(p.kids[0]), exprtype(p.kids[1]));
			if(k == b)
				return c;
			if(c == b)
				return k;
		}
		if(a < 0 || b < 0)
			return -1;
		if(b == 1)
			return a;
		if(a == b)
			return 1;	# a length over a length is a number (Values 4 §10.9)
		return -1;
	'r' or 'o' or 'e' or 'a' or 'R' =>
		return exprtype(e.kids[0]);
	's' =>
		return 1;
	'g' =>
		return 2;
	't' =>
		return 3;
	'f' =>
		case int e.px {
		Masin or Macos or Matan or Matan2 =>
			return 2;
		Mhypot =>
			return exprtype(e.kids[0]);
		}
		return 1;
	}
	return -1;
}

# min(), max() and clamp() take arguments of one type
sametype(kids: array of ref Expr): int
{
	t := -2;
	for(i := 0; i < len kids; i++) {
		k := exprtype(kids[i]);
		if(k < 0)
			return 1;	# (not told: let it be)
		if(t == -2)
			t = k;
		else if(k != t)
			return 0;
	}
	return 1;
}

sum(v: array of ref Tok, ctx: ref Ctx): ref Expr
{
	# split at top-level + and - (with whitespace removed, a signed
	# number token like -5px is an operand; a delim is an operator)
	e: ref Expr;
	op := '+';
	st := 0;
	for(i := 0; i <= len v; i++)
		if(i == len v || (v[i].kind == Kdelim && (v[i].s == "+" || v[i].s == "-") && i > st)) {
			p := product(v[st:i], ctx);
			if(p == nil)
				return nil;
			if(e == nil)
				e = p;
			else
				e = ref Expr(op, 0.0, 0.0, array[] of {e, p}, nil);
			if(i < len v)
				op = v[i].s[0];
			st = i+1;
		}
	return e;
}

product(v: array of ref Tok, ctx: ref Ctx): ref Expr
{
	if(len v == 0)
		return nil;
	e := operand(v[0], ctx);
	for(i := 1; e != nil && i+1 < len v; i += 2) {
		if(v[i].kind != Kdelim || (v[i].s != "*" && v[i].s != "/"))
			return nil;
		r := operand(v[i+1], ctx);
		if(r == nil)
			return nil;
		e = ref Expr(v[i].s[0], 0.0, 0.0, array[] of {e, r}, nil);
	}
	if(len v % 2 == 0)
		return nil;
	return e;
}

operand(t: ref Tok, ctx: ref Ctx): ref Expr
{
	case t.kind {
	Knumber =>
		return ref Expr('k', t.n, 0.0, nil, nil);
	Kpercent =>
		return ref Expr('n', 0.0, t.n, nil, nil);
	Kdimension =>
		case lower(t.s) {
		"deg" =>	return ref Expr('g', t.n * Math->Pi / 180.0, 0.0, nil, nil);
		"grad" =>	return ref Expr('g', t.n * Math->Pi / 200.0, 0.0, nil, nil);
		"rad" =>	return ref Expr('g', t.n, 0.0, nil, nil);
		"turn" =>	return ref Expr('g', t.n * 2.0 * Math->Pi, 0.0, nil, nil);
		"s" =>	return ref Expr('t', t.n, 0.0, nil, nil);
		"ms" =>	return ref Expr('t', t.n / 1000.0, 0.0, nil, nil);
		}
		(ok, p) := unit(t.n, t.s, ctx);
		if(!ok)
			return nil;
		return ref Expr('n', p, 0.0, nil, nil);
	Kblock =>
		if(t.s == "(")
			return sum(nows(t.kids), ctx);
	Kfunction =>
		return calcexpr1(t, ctx);
	Kident =>
		case lower(t.s) {
		"pi" => return ref Expr('k', Math->Pi, 0.0, nil, nil);
		"e" => return ref Expr('k', 2.718281828459045, 0.0, nil, nil);
		# (Values 4 §10.7.1): as large as a length can be, as
		# Chromium has it; NaN as 0.  Tailwind 4's rounded-full is
		# calc(infinity * 1px): Cloudflare's pills were squares
		"infinity" => return ref Expr('k', CALCMAX, 0.0, nil, nil);
		"-infinity" => return ref Expr('k', -CALCMAX, 0.0, nil, nil);
		"nan" => return ref Expr('k', Math->NaN, 0.0, nil, nil);
		}
	}
	return nil;
}

# Reduce an expression to px + pct% if it is linear: (ok, px, pct).
fold(e: ref Expr): (int, real, real)
{
	case e.op {
	'n' or 'k' or 'g' or 't' =>
		if(e.px != e.px)
			return (0, 0.0, 0.0);	# (NaN: evalexpr's 0)
		return (1, e.px, e.pct);
	'+' or '-' =>
		(a, ap, apc) := fold(e.kids[0]);
		(b, bp, bpc) := fold(e.kids[1]);
		if(!a || !b)
			return (0, 0.0, 0.0);
		if(e.op == '-')
			return (1, ap-bp, apc-bpc);
		return (1, ap+bp, apc+bpc);
	'*' =>
		(a, ap, apc) := fold(e.kids[0]);
		(b, bp, bpc) := fold(e.kids[1]);
		if(!a || !b)
			return (0, 0.0, 0.0);
		if(e.kids[0].op == 'k' || isnum(e.kids[0]))
			return (1, calcclamp(bp*ap), calcclamp(bpc*ap));
		return (1, calcclamp(ap*bp), calcclamp(apc*bp));
	'/' =>
		(a, ap, apc) := fold(e.kids[0]);
		(b, bp, nil) := fold(e.kids[1]);
		if(!a || !b)
			return (0, 0.0, 0.0);
		if(bp == 0.0) {
			if(apc != 0.0) {
				s := math->copysign(1.0, bp);
				if(ap != 0.0)
					ap = calcclamp(ap * s * 2.0 * CALCMAX / math->fabs(ap));
				if(apc < 0.0)
					s = -s;
				return (1, ap, s * CALCMAX);
			}
			if(ap == 0.0)
				return (0, 0.0, 0.0);	# (NaN)
			if((ap < 0.0) != (math->copysign(1.0, bp) < 0.0))
				return (1, -CALCMAX, 0.0);
			return (1, CALCMAX, 0.0);
		}
		return (1, ap/bp, apc/bp);
	'm' or 'M' or 'c' or 'r' or 'o' or 'e' or 'a' or 's' or 'f' =>
		# without percentages, evaluate now
		for(i := 0; i < len e.kids; i++) {
			(ok, nil, pc) := fold(e.kids[i]);
			if(!ok || pc != 0.0)
				return (0, 0.0, 0.0);
		}
		return (1, evalexpr(e, 0.0), 0.0);
	}
	return (0, 0.0, 0.0);
}

isnum(e: ref Expr): int
{
	return exprtype(e) == 1;
}

# a bare number, possibly computed with calc()
# an angle, in radians
# a linear gradient whose first argument is a dimension: an angle, or
# the declaration is invalid (angle-units-001: 90degree, 100gradian)
# image(<color>), a plain colour as an image (Images 4 §2.5), as the
# gradient that is it (clip-border-area-text); nil when it is neither
# that nor any other function
Plainimage: con 2.0;	# a function token's n: it was image() (cssom says it so)
plainimage(t: ref Tok): ref Tok
{
	if(t.kind != Kfunction || lower(t.s) != "image")
		return t;
	k := trim(t.kids);
	(ok, nil) := color(k);
	if(!ok)
		return nil;
	n := len k;
	d := array[2*n + 1] of ref Tok;
	d[0:] = k;
	d[n] = ref Tok(Kcomma, ",", 0.0, 0, nil, nil);
	d[n+1:] = k;
	return ref Tok(Kfunction, "linear-gradient", Plainimage, 0, d, nil);
}

gradok(t: ref Tok): int
{
	nm := lower(t.s);
	if(t.kind != Kfunction)
		return 1;
	if(suffix(nm, "gradient") && nm[0] != '-' && !gradstops(t))
		return 0;
	if(nm != "linear-gradient" && nm != "repeating-linear-gradient")
		return 1;
	parts := splitcommas(t.kids);
	if(parts == nil)
		return 0;
	a := nows(hd parts);
	if(len a == 1 && a[0].kind == Kdimension) {
		(ok, nil) := angle(a, nil);
		return ok;
	}
	return 1;
}

angle(v: array of ref Tok, ctx: ref Ctx): (int, real)
{
	v = trim(v);
	if(len v != 1)
		return (0, 0.0);
	t := v[0];
	if(t.kind == Knumber && t.n == 0.0)
		return (1, 0.0);
	if(t.kind == Kfunction)
		return calctyped(t, 2, ctx);
	if(t.kind != Kdimension)
		return (0, 0.0);
	case t.s {
	"deg" =>	return (1, t.n * Math->Pi / 180.0);
	"grad" =>	return (1, t.n * Math->Pi / 200.0);
	"rad" =>	return (1, t.n);
	"turn" =>	return (1, t.n * 2.0 * Math->Pi);
	}
	return (0, 0.0);
}

# a filter's functions (Filter Effects 1 §5); nil if it is not one.
# drop-shadow() and url() are not drawn: such a filter is none
nlengths(v: array of ref Tok, ctx: ref Ctx): int
{
	n := 0;
	for(i := 0; i < len v; i++)
		if(v[i].kind != Kws) {
			(ok, nil) := length(v[i:i+1], ctx);
			n += ok;
		}
	return n;
}

# v's percentages as the numbers they are of 1
perone(v: array of ref Tok): array of ref Tok
{
	r := array[len v] of ref Tok;
	for(i := 0; i < len v; i++)
		case v[i].kind {
		Kpercent =>	r[i] = num1(v[i].n / 100.0);
		Kfunction or Kblock =>	r[i] = ref Tok(v[i].kind, v[i].s, v[i].n, v[i].flag, perone(v[i].kids), v[i].raw);
		* =>	r[i] = v[i];
		}
	return r;
}

filters(v: array of ref Tok, ctx: ref Ctx): array of Filt
{
	x := nows(v);
	fl := array[len x] of Filt;
	for(i := 0; i < len x; i++) {
		t := x[i];
		if(t.kind == Kurl || t.kind == Kfunction && t.s == "url" && len t.kids > 0) {
			u := t.s;
			if(t.kind == Kfunction)
				u = trim(t.kids)[0].s;
			fl[i] = Filt(Furl, 0.0, 0.0, 0.0, 0, u);
			continue;
		}
		if(t.kind != Kfunction)
			return nil;
		args := trim(t.kids);
		f := Filt(0, 1.0, 0.0, 0.0, 0, nil);
		case t.s {
		"blur" =>
			f.op = Fblur;
			f.v = 0.0;
			if(len args > 0) {
				(ok, l) := length(args, ctx);
				if(!ok || l.kind != Lpx || l.pct != 0.0 || l.px < 0.0)
					return nil;
				f.v = l.px;
			}
		"hue-rotate" =>
			f.op = Fhuerotate;
			f.v = 0.0;
			if(len args > 0) {
				ok: int;
				(ok, f.v) = angle(args, ctx);
				if(!ok)
					return nil;
			}
		"brightness" or "contrast" or "grayscale" or "invert" or "opacity" or "saturate" or "sepia" =>
			case t.s {
			"brightness" => f.op = Fbrightness;
			"contrast" => f.op = Fcontrast;
			"grayscale" => f.op = Fgrayscale;
			"invert" => f.op = Finvert;
			"opacity" => f.op = Fopacity;
			"saturate" => f.op = Fsaturate;
			"sepia" => f.op = Fsepia;
			}
			(nok, nv) := number(perone(args), ctx);
			if(nok && nv < 0.0 && (args[0].kind == Kfunction || args[0].s == "calc"))
				nv = 0.0;	# (a calculation is held to what may be)
			if(nok && nv >= 0.0)
				f.v = nv;
			else if(len args == 1 && args[0].kind == Kpercent && args[0].n >= 0.0)
				f.v = args[0].n / 100.0;
			else if(len args != 0)
				return nil;
			if(f.op == Fgrayscale || f.op == Finvert || f.op == Fopacity || f.op == Fsepia)
				if(f.v > 1.0)
					f.v = 1.0;	# clamped (Filter Effects 1 §13.1)
		"drop-shadow" =>
			if(len splitcommas(args) != 1)
				return nil;
			sl := shadows(args, ctx);
			if(sl == nil || len sl != 1 || sl[0].inset || nlengths(args, ctx) > 3)
				return nil;
			f = Filt(Fshadow, sl[0].blur, sl[0].x, sl[0].y, sl[0].color, nil);
			if(sl[0].color == Ccurrent || index(lower(css->tostring(args)), "currentcolor", 0) >= 0)
				f.u = "currentcolor";
		* =>
			return nil;
		}
		fl[i] = f;
	}
	return fl;
}

# v as nm takes it: where that is integers, what calculations gave
# (worked) made them
wholesof(nm: string, v: array of ref Tok): array of ref Tok
{
	case nm {
	"z-index" or "order" or "reading-order" or "orphans" or "widows" or "max-lines" or "line-clamp" or "-webkit-line-clamp" or "column-span" or "column-count" or "columns" or
	"counter-increment" or "counter-reset" or "counter-set" or "font-feature-settings" or "text-combine-upright" or
	"grid-row" or "grid-column" or "grid-area" or "grid-row-start" or "grid-row-end" or "grid-column-start" or "grid-column-end" or
	"grid-template-rows" or "grid-template-columns" or "grid-template" or "grid" or "hyphenate-limit-chars" or "hyphenate-limit-lines" or
	"animation-timing-function" or "transition-timing-function" or "animation" or "transition" =>
		return wholes(v);
	"initial-letter" =>	# (its size is any number, its sink an integer)
		for(iw := 0; iw < len v && v[iw].kind == Kws; iw++)
			;
		if(iw+1 < len v) {
			w := array[len v] of ref Tok;
			w[0:] = v[0:iw+1];
			w[iw+1:] = wholes(v[iw+1:]);
			return w;
		}
	}
	return v;
}

# v with the numbers calculations gave (worked) as the nearest integers,
# up from half way (Values 4 §10.11), but a timing function's own
wholes(v: array of ref Tok): array of ref Tok
{
	r := array[len v] of ref Tok;
	for(i := 0; i < len v; i++) {
		t := v[i];
		r[i] = t;
		if(t.kind == Knumber && t.s == "calc")
			r[i] = ref Tok(Knumber, nil, math->floor(t.n + 0.5), 1, nil, nil);
		else if(t.kind == Kfunction && t.kids != nil && lower(t.s) != "cubic-bezier" && lower(t.s) != "linear")
			r[i] = ref Tok(t.kind, t.s, t.n, t.flag, wholes(t.kids), t.raw);
		if(t.kind == Kfunction && lower(t.s) == "steps")
			stepsleast(r[i].kids);
	}
	return r;
}

# a calculated number of steps held to the least there are
stepsleast(k: array of ref Tok)
{
	least := 1.0;
	for(i := 0; i < len k; i++)
		if(k[i].kind == Kident && lower(k[i].s) == "jump-none")
			least = 2.0;
	for(i = 0; i < len k; i++)
		if(k[i].kind == Knumber && k[i].n < least) {
			k[i] = ref Tok(Knumber, nil, least, 1, nil, nil);
			break;
		}
}

number(v: array of ref Tok, ctx: ref Ctx): (int, real)
{
	v = trim(v);
	if(len v != 1)
		return (0, 0.0);
	t := v[0];
	if(t.kind == Knumber)
		return (1, t.n);
	if(t.kind == Kfunction) {
		e := calcexpr(t, ctx);
		if(e != nil && isnum(e))
			return (1, evalexpr(e, 0.0));
	}
	return (0, 0.0);
}

# an <integer>: a number written as one, or a calculation, rounded
# (Values 4 §10.9); 1.5 is no integer (flexbox_order-noninteger-invalid)
integer(v: array of ref Tok, ctx: ref Ctx): (int, int)
{
	v = trim(v);
	if(len v != 1)
		return (0, 0);
	t := v[0];
	# out of the range an int holds: clamped to it (Values 4 §5.1; z-index-001)
	if(t.kind == Knumber) {
		if((t.flag & 1) == 0)
			return (0, 0);
		return (1, clampint(t.n));
	}
	(ok, n) := number(v, ctx);
	if(!ok)
		return (0, 0);
	return (1, clampint(math->floor(n + 0.5)));
}

wholenum(v: array of ref Tok): (int, int)
{
	return integer(v, ref Ctx(16.0, 16.0, 19.2, ref Env(1024, 768, 1.0, 0, 0, 0, 0, 0, 0, 0, nil, 0, 0), 0, nil, 400, 0, 1.0, 0, nil));
}

blendmodes := array[] of {
	"normal", "multiply", "screen", "overlay", "darken", "lighten", "color-dodge", "color-burn",
	"hard-light", "soft-light", "difference", "exclusion", "hue", "saturation", "color", "luminosity", "plus-lighter",
};

blendmode(s: string): int
{
	for(i := 0; i < len blendmodes; i++)
		if(blendmodes[i] == s)
			return i;
	return -1;
}

clampint(n: real): int
{
	if(n >= 2147483647.0)
		return 2147483647;
	if(n <= -2147483648.0)
		return -2147483647 - 1;
	return int n;
}

# lengths that may also be auto (or the sizing keywords)
lenauto(v: array of ref Tok, ctx: ref Ctx): (int, Len)
{
	v = trim(v);
	if(len v == 1 && v[0].kind == Kident)
		case lower(v[0].s) {
		"auto" =>
			return (1, kw(Lauto));
		"stretch" or "-webkit-fill-available" or "-moz-available" =>
			return (1, kw(Lstretch));
		"min-content" or "-webkit-min-content" =>
			return (1, kw(Lmin));
		"max-content" or "-webkit-max-content" =>
			return (1, kw(Lmax));
		"fit-content" or "-webkit-fit-content" or "-moz-fit-content" or "contain" =>
			return (1, kw(Lfit));	# (contain: with no ratio, fit-content)
		}
	if(len v == 1 && v[0].kind == Kfunction && lower(v[0].s) == "stretch") {
		# stretch(<length-percentage>): the margin box's size, its
		# argument kept as an expression (Sizing 4 §3.1)
		(ok, l) := length(nows(v[0].kids), ctx);
		if(!ok)
			return (0, kw(Lauto));
		case l.kind {
		Lpx =>
			return (1, Len(Lstretch, 0.0, 0.0, ref Expr('n', l.px, l.pct, nil, nil)));
		Lcalc =>
			return (1, Len(Lstretch, 0.0, 0.0, l.e));
		}
		return (0, kw(Lauto));
	}
	if(len v == 1 && v[0].kind == Kfunction && v[0].s == "fit-content") {
		# fit-content(<length-percentage>): the argument in px and pct
		(ok, l) := length(nows(v[0].kids), ctx);
		if(ok && l.kind == Lpx)
			return (1, Len(Lfit, l.px, l.pct, nil));
		if(ok && l.kind == Lcalc && l.e != nil) {
			# a calc() that is px plus a percentage
			(lin, px, pct) := fold(l.e);
			if(lin)
				return (1, Len(Lfit, px, pct, nil));
		}
		return (1, kw(Lfit));
	}
	return length(v, ctx);
}

# 0% across: a percentage, as small as makes no difference, so that what
# asks whether it is one (what a box contributes, how it is said) is told
tinypct(v: array of ref Tok, l: Len): Len
{
	v = trim(v);
	if(len v == 1 && v[0].kind == Kpercent && v[0].n == 0.0)
		return Len(Lpx, 0.0, 1.0e-12, nil);
	return l;
}

# 0% as a height: a percentage still, which an indefinite containing
# block makes auto, not 0px (a calculation of it, which needs its basis)
zeropct(v: array of ref Tok, l: Len): Len
{
	v = trim(v);
	if(len v == 1 && v[0].kind == Kpercent && v[0].n == 0.0)
		return Len(Lcalc, 0.0, 0.0, ref Expr('n', 0.0, 0.0, nil, nil));
	return l;
}

# calc-size(<basis>, <calculation>) (Values 5 §8.4) where the basis is
# auto or a sizing keyword and the calculation is linear in size: the
# basis's kind, the calculation as a 'z' expression, size times its pct
# plus its px
calcsize(v: array of ref Tok, ctx: ref Ctx): (int, Len)
{
	v = trim(v);
	if(len v != 1 || v[0].kind != Kfunction || lower(v[0].s) != "calc-size")
		return (0, kw(Lauto));
	args := splitcommas(v[0].kids);
	if(len args != 2)
		return (0, kw(Lauto));
	b := nows(hd args);
	e := nows(hd tl args);
	# a basis that is a calc-size() is its basis with its calculation for size
	while(len b == 1 && iscalcsize(b)) {
		args = splitcommas(b[0].kids);
		if(len args != 2)
			return (0, kw(Lauto));
		b = nows(hd args);
		if(len b == 1 && b[0].kind == Kident && lower(b[0].s) == "any")
			e = sizeby(e, trim(hd tl args));	# (its percentages kept: fixed-layout-2)
		else
			e = linsize(sizeby(e, linsize(trim(hd tl args), ctx)), ctx);
	}
	if(len b != 1)
		return (0, kw(Lauto));
	if(b[0].kind != Kident)
		return length(array[] of {ref Tok(Kfunction, "calc", 0.0, 0, sizeby(e, b), nil)}, ctx);
	k: int;
	case lower(b[0].s) {
	"auto" => k = Lauto;
	"min-content" => k = Lmin;
	"max-content" => k = Lmax;
	"fit-content" or "contain" => k = Lfit;
	"stretch" or "-webkit-fill-available" => k = Lstretch;
	"content" => k = Lcontent;	# (flex-basis's)
	"any" => return nopct(length(array[] of {ref Tok(Kfunction, "calc", 0.0, 0, e, nil)}, ctx));
	* => return (0, kw(Lauto));
	}
	if(haspct(e)) {
		# size only so many times nothing: what is left is of any basis
		(ok0, l0) := length(array[] of {ref Tok(Kfunction, "calc", 0.0, 0, sizesub(e, 0.0), nil)}, ctx);
		(ok1, l1) := length(array[] of {ref Tok(Kfunction, "calc", 0.0, 0, sizesub(e, 1000.0), nil)}, ctx);
		if(ok0 && ok1 && l0.kind == Lpx && l1.kind == Lpx && l0.px == l1.px && l0.pct == l1.pct)
			return nopct((1, l0));
	}
	pct := 0.0;
	vals := array[3] of real;
	at := array[] of {0.0, 100.0, 300.0};
	for(i := 0; i < 3; i++) {
		x := sizesub(e, at[i]);
		(ok, l) := length(array[] of {ref Tok(Kfunction, "calc", 0.0, 0, x, nil)}, ctx);
		if(ok && l.kind == Lcalc) {
			(lin, p, pc) := fold(l.e);	# (0% is kept as a calculation)
			if(lin)
				l = Len(Lpx, p, pc, nil);
		}
		if(!ok || l.kind != Lpx || i > 0 && l.pct != pct)
			return (0, kw(Lauto));
		pct = l.pct;
		vals[i] = l.px;
	}
	ps: string;	# the percentage added to it, of the containing block
	if(pct != 0.0)
		ps = string pct;
	a := (vals[1] - vals[0]) / 100.0;
	d := vals[2] - vals[0] - 3.0 * (vals[1] - vals[0]);
	if(d > 0.01 || d < -0.01) {
		# not linear in size (min(size, 100px)): the calculation kept,
		# size in it a percentage of what the basis comes to, which the
		# layout gives it (calc-size-flex-008); one with percentages of
		# its own is not taken
		if(haspct(e))
			return (0, kw(Lauto));
		(ok, l) := length(array[] of {ref Tok(Kfunction, "calc", 0.0, 0, sizepct(e), nil)}, ctx);
		if(!ok || l.kind != Lpx && l.kind != Lcalc)
			return (0, kw(Lauto));
		ce := l.e;
		if(l.kind == Lpx || ce == nil)
			ce = ref Expr('n', l.px, l.pct, nil, nil);
		return (1, Len(k, 0.0, 0.0, ref Expr('z', vals[0], a, array[] of {ce}, nil)));
	}
	return (1, Len(k, 0.0, 0.0, ref Expr('z', vals[0], a, nil, ps)));
}

# a percentage in calc-size()'s calculation where there is nothing for it
# to be of is 0, and does not make the size auto (Values 5 8.4): an e says so
nopct(v: (int, Len)): (int, Len)
{
	(ok, l) := v;
	if(ok && l.kind == Lpx && l.pct != 0.0)
		l.e = ref Expr('n', l.px, 0.0, nil, nil);
	return (ok, l);
}

# notes that size nm of st was given as calc-size() v, where l does not say so
saidsize(st: ref St, nm: string, v: array of ref Tok, l: Len, ok: int)
{
	if(!ok)
		return;
	if(st.sizesaid != nil) {
		r: list of (string, string);
		for(k := st.sizesaid; k != nil; k = tl k)
			if((hd k).t0 != nm)
				r = hd k :: r;
		st.sizesaid = r;
	}
	if(!iscalcsize(v) || l.e != nil && l.e.op == 'z')
		return;
	if(calcsizeauto(v))
		st.sizesaid = (nm, "calc-size(auto, size)") :: st.sizesaid;
	else {
		k := trim(v)[0].kids;
		b := nows(hd splitcommas(k));
		if(len b == 1 && b[0].kind == Kident && lower(b[0].s) != "any")
			return;
		if(selfstyle == nil)
			selfstyle = load Style "$self";
		cssom->init(selfstyle, css, dpr * st.zoom);
		bs := "any";
		if(haspct(b))
			bs = "0%";
		st.sizesaid = (nm, "calc-size(" + bs + ", " + cssom->lenstr(l) + ")") :: st.sizesaid;
	}
}

# a calculation e of size as so much of it and so much more, where that is
# all it is: a basis within a basis grows no longer (twenty deep, each with
# size in it twice, were a million)
linsize(e: array of ref Tok, ctx: ref Ctx): array of ref Tok
{
	if(len e < 4 || ctx == nil)
		return e;
	v := array[3] of real;
	p := 0.0;
	at := array[] of {0.0, 100.0, 300.0};
	for(i := 0; i < 3; i++) {
		(ok, l) := length(array[] of {ref Tok(Kfunction, "calc", 0.0, 0, sizesub(e, at[i]), nil)}, ctx);
		if(!ok || l.kind != Lpx || i > 0 && l.pct != p)
			return e;
		(v[i], p) = (l.px, l.pct);
	}
	d := v[2] - v[0] - 3.0 * (v[1] - v[0]);
	if(d > 0.001 || d < -0.001)
		return e;
	s := sys->sprint("size * %.17g + %.17gpx", (v[1] - v[0]) / 100.0, v[0]);
	if(p != 0.0)
		s += sys->sprint(" + %.17g%%", p);
	return trim(css->tokenize(s));
}

# v with size as w, in brackets
sizeby(v, w: array of ref Tok): array of ref Tok
{
	r := array[len v] of ref Tok;
	for(i := 0; i < len v; i++) {
		t := v[i];
		if(t.kind == Kident && lower(t.s) == "size")
			t = ref Tok(Kfunction, "calc", 0.0, 0, w, nil);
		else if(t.kids != nil)
			t = ref Tok(t.kind, t.s, t.n, t.flag, sizeby(t.kids, w), t.raw);
		r[i] = t;
	}
	return r;
}

# v with size as 100%
sizepct(v: array of ref Tok): array of ref Tok
{
	r := array[len v] of ref Tok;
	for(i := 0; i < len v; i++) {
		t := v[i];
		if(t.kind == Kident && lower(t.s) == "size")
			t = ref Tok(Kpercent, "", 100.0, 0, nil, nil);
		else if(t.kids != nil)
			t = ref Tok(t.kind, t.s, t.n, t.flag, sizepct(t.kids), t.raw);
		r[i] = t;
	}
	return r;
}

# a number a conversion left a hair off
tidied(n: real): real
{
	if(math->fabs(n) > 1e5)
		return n;
	return math->floor(n * 1e9 + 0.5) / 1e9;
}

custom(s: ref Styles, st: ref St, nm: string, what: int): string
{
	curprops = nil;
	if(s.idx != nil)
		(curprops, curfns) = (s.idx.props, s.idx.fns);
	case what {
	's' =>
		if((pr := propof(nm)) != nil)
			return pr.syntax;
		return nil;
	'n' =>
		r := "";
		rest := "";
		if(st != nil && st.vars != nil)
			for(i := 0; i < len st.vars.tab; i++)
				for(l := st.vars.tab[i]; l != nil; l = tl l)
					if((hd l).t1 == nil)
						;
					else if(propof((hd l).t0) != nil) {
						if(customtext(st, (hd l).t0) != "")	# (one that is not inherited and has no first value has none)
							r += " " + (hd l).t0;
					} else
						rest += " " + (hd l).t0;
		return r + rest;
	}
	return customtext(st, nm);
}

# the text of an element's custom property: a registered colour's
# currentcolor is the element's
customtext(st: ref St, nm: string): string
{
	v := st.vars.get(nm);
	if(v != nil && hascurrent(v) && (pr := propof(nm)) != nil && index(pr.syntax, "<color>", 0) >= 0) {
		r := array[len v] of ref Tok;
		r[0:] = v;
		out := "";
		for(i := 0; i < len r; i++) {
			s := css->tostring(r[i:i+1]);
			if(hascurrent(r[i:i+1])) {
				curexact = exactof(st, "color");
				(ok, c) := colorin(r[i:i+1], st.color);
				if(ok) {
					if(c == Ccurrent)
						c = st.color;
					s = rgbtext(c);
					if((x := exactcolour(r[i], st.color)) != nil && (e := exacttext(x)) != nil)
						s = e;
				}
			}
			out += s;
		}
		return out;
	}
	return css->aswritten(v);
}

haspct(v: array of ref Tok): int
{
	for(i := 0; i < len v; i++)
		if(v[i].kind == Kpercent || v[i].kids != nil && haspct(v[i].kids))
			return 1;
	return 0;
}

# v with size as so many px
sizesub(v: array of ref Tok, px: real): array of ref Tok
{
	r := array[len v] of ref Tok;
	for(i := 0; i < len v; i++) {
		t := v[i];
		if(t.kind == Kident && lower(t.s) == "size")
			t = ref Tok(Kdimension, "px", px, 0, nil, nil);
		else if(t.kids != nil)
			t = ref Tok(t.kind, t.s, t.n, t.flag, sizesub(t.kids, px), t.raw);
		r[i] = t;
	}
	return r;
}

# calc-size(auto, size) (Values 5 §8.4): auto's size, the one
# calculation of it taken
calcsizeauto(v: array of ref Tok): int
{
	v = trim(v);
	if(len v != 1 || v[0].kind != Kfunction || lower(v[0].s) != "calc-size")
		return 0;
	a := nows(v[0].kids);
	return len a == 3 && a[0].kind == Kident && lower(a[0].s) == "auto" && a[1].kind == Kcomma &&
		a[2].kind == Kident && lower(a[2].s) == "size";
}

lennone(v: array of ref Tok, ctx: ref Ctx): (int, Len)
{
	v = trim(v);
	if(len v == 1 && v[0].kind == Kident && lower(v[0].s) == "none")
		return (1, kw(Lnone));
	(ok, l) := lenauto(v, ctx);
	if(ok && l.kind == Lauto)
		return (1, kw(Lnone));
	return (ok, l);
}

ident(v: array of ref Tok): string
{
	v = trim(v);
	if(len v == 1 && v[0].kind == Kident)
		return lower(v[0].s);
	return nil;
}

# ---- font-variant (Fonts 4 §6) ----

# The groups of font-variant's keywords, by longhand
FVlig, FVcaps, FVnum, FVea, FVpos, FValt, FVn: con iota;

# a keyword's group and the features it sets, or (-1, nil)
fvkeyword(k: string): (int, list of (string, int))
{
	case k {
	"common-ligatures" =>	return (FVlig, ("liga", 1) :: ("clig", 1) :: nil);
	"no-common-ligatures" =>	return (FVlig, ("liga", 0) :: ("clig", 0) :: nil);
	"discretionary-ligatures" =>	return (FVlig, ("dlig", 1) :: nil);
	"no-discretionary-ligatures" =>	return (FVlig, ("dlig", 0) :: nil);
	"historical-ligatures" =>	return (FVlig, ("hlig", 1) :: nil);
	"no-historical-ligatures" =>	return (FVlig, ("hlig", 0) :: nil);
	"contextual" =>	return (FVlig, ("calt", 1) :: nil);
	"no-contextual" =>	return (FVlig, ("calt", 0) :: nil);
	"small-caps" =>	return (FVcaps, ("smcp", 1) :: nil);
	"all-small-caps" =>	return (FVcaps, ("c2sc", 1) :: ("smcp", 1) :: nil);
	"petite-caps" =>	return (FVcaps, ("pcap", 1) :: nil);
	"all-petite-caps" =>	return (FVcaps, ("c2pc", 1) :: ("pcap", 1) :: nil);
	"unicase" =>	return (FVcaps, ("unic", 1) :: nil);
	"titling-caps" =>	return (FVcaps, ("titl", 1) :: nil);
	"lining-nums" =>	return (FVnum, ("lnum", 1) :: nil);
	"oldstyle-nums" =>	return (FVnum, ("onum", 1) :: nil);
	"proportional-nums" =>	return (FVnum, ("pnum", 1) :: nil);
	"tabular-nums" =>	return (FVnum, ("tnum", 1) :: nil);
	"diagonal-fractions" =>	return (FVnum, ("frac", 1) :: nil);
	"stacked-fractions" =>	return (FVnum, ("afrc", 1) :: nil);
	"ordinal" =>	return (FVnum, ("ordn", 1) :: nil);
	"slashed-zero" =>	return (FVnum, ("zero", 1) :: nil);
	"jis78" =>	return (FVea, ("jp78", 1) :: nil);
	"jis83" =>	return (FVea, ("jp83", 1) :: nil);
	"jis90" =>	return (FVea, ("jp90", 1) :: nil);
	"jis04" =>	return (FVea, ("jp04", 1) :: nil);
	"simplified" =>	return (FVea, ("smpl", 1) :: nil);
	"traditional" =>	return (FVea, ("trad", 1) :: nil);
	"full-width" =>	return (FVea, ("fwid", 1) :: nil);
	"proportional-width" =>	return (FVea, ("pwid", 1) :: nil);
	"ruby" =>	return (FVea, ("ruby", 1) :: nil);
	"sub" =>	return (FVpos, ("subs", 1) :: nil);
	"super" =>	return (FVpos, ("sups", 1) :: nil);
	"historical-forms" =>	return (FValt, nil);
	}
	return (-1, nil);
}

# the keywords that set the features of l, all of group grp
fvwords := array[] of {"common-ligatures", "no-common-ligatures", "discretionary-ligatures", "no-discretionary-ligatures", "historical-ligatures",
	"no-historical-ligatures", "contextual", "no-contextual", "lining-nums", "oldstyle-nums", "proportional-nums", "tabular-nums", "diagonal-fractions",
	"stacked-fractions", "ordinal", "slashed-zero", "jis78", "jis83", "jis90", "jis04", "simplified", "traditional", "full-width",
	"proportional-width", "ruby", "sub", "super"};
fvtext(grp: int, l: list of (string, int)): string
{
	if(l == nil)
		return "normal";
	if(grp == FVlig && len l == 5)
		return "none";
	s := "";
	for(i := 0; i < len fvwords; i++) {
		(g, f) := fvkeyword(fvwords[i]);
		if(g != grp)
			continue;
		all := 1;
		for(; f != nil && all; f = tl f) {
			all = 0;
			for(m := l; m != nil && !all; m = tl m)
				all = (hd m).t0 == (hd f).t0 && (hd m).t1 == (hd f).t1;
		}
		if(!all)
			continue;
		if(s != "")
			s += " ";
		s += fvwords[i];
	}
	return s;
}

# the set of alternatives a keyword is one of, or 0
fvexclusive(k: string): int
{
	if(k == "lining-nums" || k == "oldstyle-nums")
		return 1;
	if(k == "proportional-nums" || k == "tabular-nums")
		return 2;
	if(k == "diagonal-fractions" || k == "stacked-fractions")
		return 3;
	if(k == "jis78" || k == "jis83" || k == "jis90" || k == "jis04" || k == "simplified" || k == "traditional")
		return 4;
	if(k == "full-width" || k == "proportional-width")
		return 5;
	return 0;
}

# font-variant or one of its longhands: each keyword (or alternates'
# function) in the group the property takes, none twice; the
# shorthand resets the groups it does not name
fontvariant(st: ref St, nm: string, x: array of ref Tok): int
{
	want := -1;
	case nm {
	"font-variant-ligatures" =>	want = FVlig;
	"font-variant-caps" =>	want = FVcaps;
	"font-variant-numeric" =>	want = FVnum;
	"font-variant-east-asian" =>	want = FVea;
	"font-variant-position" =>	want = FVpos;
	"font-variant-alternates" =>	want = FValt;
	}
	g := array[FVn] of list of (string, int);
	alts: list of (string, string);
	seen := array[FVn] of {* => 0};
	used: list of string;	# keywords and functions, each once
	xcl := 0;	# sets of alternatives used
	smallcaps := 0;
	k1 := "";
	if(len x == 1 && x[0].kind == Kident)
		k1 = lower(x[0].s);
	if(k1 == "normal" || k1 == "none" && (want < 0 || want == FVlig)) {
		if(k1 == "none")
			g[FVlig] = ("liga", 0) :: ("clig", 0) :: ("dlig", 0) :: ("hlig", 0) :: ("calt", 0) :: nil;
	} else {
		if(len x == 0)
			return 0;
		for(i := 0; i < len x; i++) {
			t := x[i];
			grp := -1;
			fl: list of (string, int);
			w: string;
			if(t.kind == Kident) {
				w = lower(t.s);
				(grp, fl) = fvkeyword(w);
				if(grp == FValt)
					alts = (w, "") :: alts;
			} else if(t.kind == Kfunction) {
				w = t.s;
				case w {
				"stylistic" or "styleset" or "character-variant" or "swash" or "ornaments" or "annotation" =>
					grp = FValt;
					names := 0;
					a := nows(t.kids);
					for(j := 0; j < len a; j++) {
						if(a[j].kind == Kident) {
							alts = (w, a[j].s) :: alts;
							names++;
						} else if(a[j].kind != Kcomma)
							return 0;
					}
					# only styleset and character-variant take several
					if(names == 0 || names > 1 && w != "styleset" && w != "character-variant")
						return 0;
				}
			}
			if(grp < 0 || want >= 0 && grp != want)
				return 0;
			for(u := used; u != nil; u = tl u)
				if(hd u == w)
					return 0;
			# caps and position take one keyword
			if((grp == FVcaps || grp == FVpos) && seen[grp])
				return 0;
			# one of each set of alternatives (lining or oldstyle, ...)
			xc := fvexclusive(w);
			if(xc) {
				if(xcl & (1<<xc))
						return 0;
				xcl |= 1<<xc;
			}
			# common-ligatures and no-common-ligatures and the like
			for(f := fl; f != nil; f = tl f)
				for(e := g[grp]; e != nil; e = tl e)
					if((hd e).t0 == (hd f).t0)
						return 0;
			used = w :: used;
			seen[grp] = 1;
			if(w == "small-caps" || w == "all-small-caps")
				smallcaps = 1;
			for(; fl != nil; fl = tl fl)
				g[grp] = hd fl :: g[grp];
		}
	}
	for(i := 0; i < FVn; i++)
		g[i] = revfeats(g[i]);
	ra: list of (string, string);
	for(; alts != nil; alts = tl alts)
		ra = hd alts :: ra;
	if(want < 0 || want == FVlig)
		st.fvlig = g[FVlig];
	if(want < 0 || want == FVcaps) {
		st.fvcaps = g[FVcaps];
		st.smallcaps = smallcaps;
	}
	if(want < 0 || want == FVnum)
		st.fvnum = g[FVnum];
	if(want < 0 || want == FVea)
		st.fvea = g[FVea];
	if(want < 0 || want == FVpos)
		st.fvpos = g[FVpos];
	if(want < 0 || want == FValt)
		st.fvalt = ra;
	return 1;
}

revfeats(l: list of (string, int)): list of (string, int)
{
	r: list of (string, int);
	for(; l != nil; l = tl l)
		r = hd l :: r;
	return r;
}

# four characters U+20 to U+7E (Fonts 4 §6.12)
featuretag(s: string): int
{
	if(len s != 4)
		return 0;
	for(i := 0; i < 4; i++)
		if(s[i] < 16r20 || s[i] > 16r7E)
			return 0;
	return 1;
}

# whether t is a palette-mix() (Fonts 4 §9.1): a color-mix() of
# palettes, each normal, light, dark, a rule's name or another mix, a
# percentage before or after it
palettemix(t: ref Tok): int
{
	if(lower(t.s) != "palette-mix")
		return 0;
	n := 0;
	st := 0;
	for(i := 0; i <= len t.kids; i++) {
		if(i < len t.kids && t.kids[i].kind != Kcomma)
			continue;
		x := nows(t.kids[st:i]);
		if(st == 0 && len x > 1 && x[0].kind == Kident && lower(x[0].s) == "in") {
			st = i + 1;
			continue;
		}
		st = i + 1;
		(pal, pct) := (0, 0);
		for(j := 0; j < len x; j++)
			if(x[j].kind == Kident) {
				case lower(x[j].s) {
				"normal" or "light" or "dark" =>
					;
				* =>
					if(len x[j].s < 3 || x[j].s[0:2] != "--")
						return 0;
				}
				pal++;
			} else if(x[j].kind == Kfunction && lower(x[j].s) == "palette-mix") {
				if(!palettemix(x[j]))
					return 0;
				pal++;
			} else if(x[j].kind == Kpercent || x[j].kind == Kfunction)
				pct++;
			else
				return 0;
		if(pal != 1 || pct > 1)
			return 0;
		n++;
	}
	return n > 0;
}

# ---- colours (CSS Color 4) ----

colorin(v: array of ref Tok, cur: int): (int, int)
{
	m := mixcur;
	mixcur = cur;
	r := color(v);
	mixcur = m;
	return r;
}

# what AccentColor is on the element being cascaded: its own
# accent-color, whose own AccentColor, and what its color would make
# go round, is its parent's (0: auto)
accentin := 0;
accentpar: ref St;
accentof(): int
{
	pc := 0;
	if(accentpar != nil && (pc = accentpar.accent) == Ccurrent)
		pc = accentpar.color;
	if(accentin)
		return pc;
	v: array of ref Tok;
	for(i := 0; i < len curmds; i++)
		if(curmds[i].decl.name == "accent-color" || curmds[i].decl.name == "all")
			v = trim(curmds[i].decl.val);
	if(len v != 1)
		return pc;
	if(v[0].kind == Kident)
		case lower(v[0].s) {
		"auto" or "initial" =>	return 0;
		"inherit" or "unset" or "revert" or "revert-layer" =>	return pc;
		"currentcolor" =>
			if(curdecl != nil && curdecl.name == "color" && accentpar != nil)
				return accentpar.color;
			return Ccurrent;
		}
	accentin = 1;
	(ok, c) := color(v);
	accentin = 0;
	if(!ok)
		return pc;
	return c;
}

color(v: array of ref Tok): (int, int)
{
	if(sys == nil)
		init();
	v = trim(v);
	if(len v != 1)
		return (0, 0);
	t := v[0];
	case t.kind {
	Kident =>
		nm := lower(t.s);
		case nm {
		"transparent" =>
			return (1, Ctransparent);
		"currentcolor" =>
			return (1, Ccurrent);
		}
		lo := 0;
		hi := len colornames;
		while(lo < hi) {
			m := (lo+hi)/2;
			if(colornames[m].t0 == nm) {
				if(nm == "accentcolor" && schemedark >= 0 && (ac := accentof()) != 0)
					return (1, ac);
				if(schemedark == 1 && (c := darkcolor(nm)) != 0)
					return (1, c);
				return (1, colornames[m].t1);
			}
			if(colornames[m].t0 < nm)
				lo = m+1;
			else
				hi = m;
		}
	Khash =>
		return hexcolor(t.s);
	Kfunction =>
		return colorfn(t);
	}
	return (0, 0);
}

hexcolor(s: string): (int, int)
{
	for(i := 0; i < len s; i++)
		if(hexval(s[i]) < 0)
			return (0, 0);
	r, g, b: int;
	a := 255;
	case len s {
	3 or 4 =>
		r = hexval(s[0])*17;
		g = hexval(s[1])*17;
		b = hexval(s[2])*17;
		if(len s == 4)
			a = hexval(s[3])*17;
	6 or 8 =>
		r = hexval(s[0])*16 + hexval(s[1]);
		g = hexval(s[2])*16 + hexval(s[3]);
		b = hexval(s[4])*16 + hexval(s[5]);
		if(len s == 8)
			a = hexval(s[6])*16 + hexval(s[7]);
	* =>
		return (0, 0);
	}
	return (1, rgba(r, g, b, a));
}

hexval(c: int): int
{
	if(c >= '0' && c <= '9')
		return c - '0';
	if(c >= 'a' && c <= 'f')
		return c - 'a' + 10;
	if(c >= 'A' && c <= 'F')
		return c - 'A' + 10;
	return -1;
}

rgba(r, g, b, a: int): int
{
	return (clamp(r) << 24) | (clamp(g) << 16) | (clamp(b) << 8) | clamp(a);
}

clamp(x: int): int
{
	if(x < 0)
		return 0;
	if(x > 255)
		return 255;
	return x;
}

# Limbo's real-to-int conversion rounds to nearest
round(x: real): int
{
	if(!(x < 1e9))
		return 1000000000;	# (and a NaN: a channel is clamped after)
	if(x < -1e9)
		return -1000000000;
	return int x;
}

# The arguments of a colour function: up to three channels and an alpha,
# from either the legacy comma syntax or the modern space syntax.
# A channel is (kind, value): Knumber, Kpercent, Kdimension (an angle,
# converted to degrees) or Kident "none".
# angles as numbers of degrees, for a calc() in a colour
anglenums(v: array of ref Tok): array of ref Tok
{
	r := array[len v] of ref Tok;
	for(i := 0; i < len v; i++) {
		t := v[i];
		if(t.kind == Kdimension)
			case lower(t.s) {
			"deg" => t = ref Tok(Knumber, nil, t.n, 0, nil, nil);
			"rad" => t = ref Tok(Knumber, nil, t.n * 180.0 / Math->Pi, 0, nil, nil);
			"grad" => t = ref Tok(Knumber, nil, t.n * 0.9, 0, nil, nil);
			"turn" => t = ref Tok(Knumber, nil, t.n * 360.0, 0, nil, nil);
			}
		else if(t.kids != nil)
			t = ref Tok(t.kind, t.s, t.n, t.flag, anglenums(t.kids), t.raw);
		r[i] = t;
	}
	return r;
}

channels(t: ref Tok): (int, array of (int, real), (int, real))
{
	v := nows(t.kids);
	ch := array[4] of (int, real);
	n := 0;
	alpha := (Knumber, 1.0);
	slash := 0;
	# with commas, one between each two values and none elsewhere
	# (hsla(0, 100%, 25%, 1.0,) is no colour: t425-hsla-parsing-f)
	commas := 0;
	for(i := 0; i < len v; i++)
		if(v[i].kind == Kcomma)
			commas++;
	if(commas > 0) {
		if(len v != 2*commas + 1)
			return (0, nil, alpha);
		for(i = 0; i < len v; i++)
			if((v[i].kind == Kcomma) != (i % 2 == 1) || v[i].kind == Kdelim)
				return (0, nil, alpha);
	}
	for(i = 0; i < len v; i++) {
		x := v[i];
		case x.kind {
		Kcomma =>
			continue;
		Kdelim =>
			if(x.s != "/")
				return (0, nil, alpha);
			slash = 1;
			continue;
		}
		c: (int, real);
		case x.kind {
		Knumber =>
			c = (Knumber, x.n);
		Kpercent =>
			c = (Kpercent, x.n);
		Kdimension =>
			case x.s {
			"deg" => c = (Kdimension, x.n);
			"rad" => c = (Kdimension, x.n*180.0/Math->Pi);
			"grad" => c = (Kdimension, x.n*0.9);
			"turn" => c = (Kdimension, x.n*360.0);
			* => return (0, nil, alpha);
			}
		Kident =>
			if(lower(x.s) != "none")
				return (0, nil, alpha);
			c = (Kident, 0.0);
		Kfunction =>
			# (an angle in it as its degrees: a hue)
			x = ref Tok(x.kind, x.s, x.n, x.flag, anglenums(x.kids), x.raw);
			e := calcexpr(x, ref Ctx(16.0, 16.0, 19.2, ref Env(1024, 768, 1.0, 0, 0, 0, 0, 0, 0, 0, nil, 0, 0), 0, nil, 400, 0, 1.0, 0, nil));
			if(e == nil)
				return (0, nil, alpha);
			(nil, p, pc) := fold(e);
			if(pc != 0.0)
				c = (Kpercent, pc);
			else
				c = (Knumber, p);
		* =>
			return (0, nil, alpha);
		}
		if(slash || n == 3) {
			alpha = c;
			if(!slash)
				n++;
		} else if(n >= 4)
			return (0, nil, alpha);	# too many values
		else
			ch[n++] = c;
	}
	if(n < 3 || v[len v - 1].kind == Kdelim)
		return (0, nil, alpha);
	return (1, ch[0:3], alpha);
}

alphaof(a: (int, real)): int
{
	(k, x) := a;
	if(k == Kpercent)
		x /= 100.0;
	return round(x*255.0);
}

# number or percentage, scaled so 100% = full
chval(c: (int, real), full: real): real
{
	(k, x) := c;
	if(k == Kpercent)
		return x*full/100.0;
	return x;
}

# Whether a color-scheme value comes out dark: "dark" alone, or with
# "light" when the user prefers dark; "normal" and "light" do not.
# A value that is no scheme is ignored, inherited instead.
# the page's own colour scheme, that of <meta name=color-scheme>, which
# color-scheme: normal is (HTML 4.2.5.1)
metadark := 0;
metascheme(d: ref Doc, env: ref Env): int
{
	metadark = 0;
	root := d.root();
	if(root == 0)
		return 0;
	for(h := d.nodes[root].first; h != 0; h = d.nodes[h].next) {
		if(d.nodes[h].tag != Dom->Thead || d.nodes[h].ns != Dom->HTML)
			continue;
		for(n := d.nodes[h].first; n != 0; n = d.nodes[n].next) {
			nd := d.nodes[n];
			if(nd.kind != Dom->Element || nd.ns != Dom->HTML || nd.tag != Dom->Tmeta || lower(d.attr(n, "name")) != "color-scheme")
				continue;
			dl := css->parsedecls("color-scheme:" + d.attr(n, "content"));
			if(len dl != 1 || len (v := trim(dl[0].val)) == 0)
				continue;
			for(i := 0; i < len v; i++)
				if(v[i].kind != Css->Kws && v[i].kind != Css->Kident)
					break;
			if(i == len v)
				return schemeof(dl[0].val, nil, env);
		}
	}
	return 0;
}

schemeof(v: array of ref Tok, parent: ref St, env: ref Env): int
{
	light := 0;
	dark := 0;
	other := 0;
	for(i := 0; i < len v; i++) {
		t := v[i];
		if(t.kind == Css->Kws)
			continue;
		if(t.kind != Css->Kident) {
			other = 1;
			continue;
		}
		case lower(t.s) {
		"light" =>
			light = 1;
		"dark" =>
			dark = 1;
		"normal" or "only" =>
			;
		"inherit" or "unset" =>
			if(parent != nil)
				return parent.dark;
			return 0;
		* =>
			;	# a scheme the page names that is not supported
		}
	}
	if(other) {
		if(parent != nil)
			return parent.dark;
		return 0;
	}
	if(dark && light)
		return env != nil && env.dark;
	if(!light && !dark)
		return metadark;	# normal
	return dark;
}

# the system colours of a dark colour scheme, as Chromium has them
darkcolor(nm: string): int
{
	case nm {
	"canvas" or "background" or "appworkspace" or "window" or "activecaption" or "inactivecaption" or "menu" or "infobackground" or "scrollbar" =>
		return int 16r121212FF;
	"canvastext" or "windowtext" or "captiontext" or "menutext" or "infotext" or "buttontext" or "fieldtext" =>
		return int 16rFFFFFFFF;
	"buttonface" or "threedface" or "threedhighlight" or "threedlightshadow" or "threedshadow" or "threeddarkshadow" or "buttonhighlight" or "buttonshadow" =>
		return int 16r6B6B6BFF;
	"field" =>
		return int 16r3B3B3BFF;
	"buttonborder" =>
		return int 16r858585FF;
	"linktext" or "activetext" =>
		return int 16r9E9EFFFF;
	"visitedtext" =>
		return int 16rD0ADF0FF;
	}
	return 0;
}

schemedark := -1;	# the element being cascaded's, or -1 outside the cascade

# an sRGB channel of 0 to 255, linear
lumch(v: int): real
{
	c := real v / 255.0;
	if(c <= 0.04045)
		return c / 12.92;
	return math->pow((c + 0.055) / 1.055, 2.4);
}

colorfn(t: ref Tok): (int, int)
{
	if((k := nows(t.kids)) != nil && k[0].kind == Kident && lower(k[0].s) == "from")
		return relcolor(t, k);
	case t.s {
	"light-dark" =>
		args := splitcommas(t.kids);
		if(len args != 2)
			return (0, 0);
		if(isdark())
			return color(hd tl args);
		return color(hd args);
	"color-mix" =>
		return colormix(t);
	"color" =>
		return colorspace(t);
	"contrast-color" =>
		# white or black, whichever contrasts more with the colour
		# (Color 5 §8; WCAG 2's relative luminance, white on a tie)
		(ok, c) := color(t.kids);
		if(!ok)
			return (0, 0);
		if(c == Ccurrent)
			c = mixcur;
		l := 0.2126*lumch((c >> 24) & 255) + 0.7152*lumch((c >> 16) & 255) + 0.0722*lumch((c >> 8) & 255);
		if(1.05 / (l + 0.05) >= (l + 0.05) / 0.05)
			return (1, int 16rFFFFFFFF);
		return (1, int 16r000000FF);
	}
	(ok, ch, a) := channels(t);
	if(!ok || !legacyok(t, ch))
		return (0, 0);
	al := alphaof(a);
	case t.s {
	"rgb" or "rgba" =>
		return (1, rgba(round(chval(ch[0], 255.0)), round(chval(ch[1], 255.0)), round(chval(ch[2], 255.0)), al));
	"hsl" or "hsla" =>
		(r, g, b) := hsl2rgb(chval(ch[0], 360.0), fmax(0.0, chval(ch[1], 100.0)/100.0), chval(ch[2], 100.0)/100.0);
		# (out of range each is clipped, as Chromium has them: more saturated than 100% is that)
		return (1, rgba(clamp(round(r*255.0)), clamp(round(g*255.0)), clamp(round(b*255.0)), al));
	"hwb" =>
		h := chval(ch[0], 360.0);
		w := chval(ch[1], 100.0)/100.0;
		bk := chval(ch[2], 100.0)/100.0;
		if(w + bk >= 1.0) {
			gr := w/(w+bk);
			return (1, rgba(round(gr*255.0), round(gr*255.0), round(gr*255.0), al));
		}
		(r, g, b) := hsl2rgb(h, 1.0, 0.5);
		f := 1.0 - w - bk;
		w += 1e-9;	# (a half is one, however 1 - w - b came out)
		return (1, rgba(round((r*f+w)*255.0), round((g*f+w)*255.0), round((b*f+w)*255.0), al));
	"lab" =>
		# lightness is clamped to its range (Color 4 §9.2); at the
		# ends the colour is white or black whatever the chroma
		l := clampl(chval(ch[0], 100.0), 100.0);
		return (1, lab2rgb(l, chval(ch[1], 125.0), chval(ch[2], 125.0), al));
	"lch" =>
		l := clampl(chval(ch[0], 100.0), 100.0);
		c := chval(ch[1], 150.0);
		if(c < 0.0)
			c = 0.0;
		h := chval(ch[2], 360.0)*Math->Pi/180.0;
		return (1, lab2rgb(l, c*math->cos(h), c*math->sin(h), al));
	"oklab" =>
		l := clampl(chval(ch[0], 1.0), 1.0);
		return (1, oklab2rgb(l, chval(ch[1], 0.4), chval(ch[2], 0.4), al));
	"oklch" =>
		l := clampl(chval(ch[0], 1.0), 1.0);
		c := chval(ch[1], 0.4);
		if(c < 0.0)
			c = 0.0;
		h := chval(ch[2], 360.0)*Math->Pi/180.0;
		return (1, oklab2rgb(l, c*math->cos(h), c*math->sin(h), al));
	}
	return (0, 0);
}

# elements of one type, as :first-of-type and the like count them: one
# name in one namespace (an XML element's, where it is none the parser
# knows: of-type-selectors.xhtml)
sametag(d: ref Doc, a, b: int): int
{
	return d.nodes[a].name == d.nodes[b].name && d.nodes[a].ns == d.nodes[b].ns &&
		d.attr(a, Dom->XMLNS) == d.attr(b, Dom->XMLNS);
}

# The kinds rgb() and hsl() take (Color 4 §5.1, §7.1): a hue is never a
# percentage; written with commas, rgb's channels are all numbers or
# all percentages and hsl's saturation and lightness percentages
legacyok(t: ref Tok, ch: array of (int, real)): int
{
	legacy := 0;
	for(i := 0; i < len t.kids; i++)
		if(t.kids[i].kind == Kcomma)
			legacy = 1;
	(k0, nil) := ch[0];
	(k1, nil) := ch[1];
	(k2, nil) := ch[2];
	case t.s {
	"rgb" or "rgba" =>
		return !legacy || (k0 == k1 && k1 == k2);
	"hsl" or "hsla" or "hwb" =>
		if(k0 == Kpercent)
			return 0;
		return !legacy || (k1 == Kpercent && k2 == Kpercent);
	}
	return 1;
}

# Relative colour syntax (Color 5 §4): f(from <origin> c1 c2 c3 [/ a]),
# the origin's channels in f's space standing for their names (one it has
# not is none, and 0 in a calculation), made into the absolute colour
# f(n1 n2 n3 / a) and read as that is
relcolor(t: ref Tok, v: array of ref Tok): (int, int)
{
	p := relexact(t, v);
	if(p == nil)
		return (0, 0);
	# one past what a pixel can say comes to it as the same written out does
	c := array[4] of real;
	for(i := 0; i < 4; i++)
		if((c[i] = p.c[i]) == Missing)
			c[i] = 0.0;
	(r, g, b) := linof(c, p.space);
	if(!ingamut(r, g, b)) {
		if(p.space == CSlab || p.space == CSlch || p.space == CSoklab || p.space == CSoklch)
			return (1, labpixel(r, g, b, round(c[3] * 255.0)));
		return (1, topixel(r, g, b, round(c[3] * 255.0)));
	}
	return (1, pixelcolour(p));
}

relexact(t: ref Tok, v: array of ref Tok): ref Pcol
{
	if(len v < 2 || (o := exactcolour(v[1], mixcur)) == nil)
		return nil;
	rest := v[2:];
	names: array of string;
	sp: int;
	scale := array[] of {1.0, 1.0, 1.0};
	fname := lower(t.s);
	case fname {
	"rgb" or "rgba" =>
		(names, sp, scale) = (array[] of {"r", "g", "b"}, CSsrgb, array[] of {255.0, 255.0, 255.0});
	"hsl" or "hsla" =>
		(names, sp, scale) = (array[] of {"h", "s", "l"}, CShsl, array[] of {1.0, 100.0, 100.0});
	"hwb" =>
		(names, sp, scale) = (array[] of {"h", "w", "b"}, CShwb, array[] of {1.0, 100.0, 100.0});
	"lab" =>
		(names, sp) = (array[] of {"l", "a", "b"}, CSlab);
	"oklab" =>
		(names, sp) = (array[] of {"l", "a", "b"}, CSoklab);
	"lch" =>
		(names, sp) = (array[] of {"l", "c", "h"}, CSlch);
	"oklch" =>
		(names, sp) = (array[] of {"l", "c", "h"}, CSoklch);
	"color" =>
		if(len rest < 1 || rest[0].kind != Kident)
			return nil;
		space := lower(rest[0].s);
		names = array[] of {"r", "g", "b"};
		if(prefix(space, "xyz"))
			names = array[] of {"x", "y", "z"};
		else if(!rgbspace(space))
			return nil;
		if((sp = mixspace(space)) < 0)
			return nil;
		rest = rest[1:];
	"alpha" =>	# (Color 5 §4.3: the origin, its alpha another)
		p := ref Pcol(o.space, array[4] of real, 0);
		p.c[0:] = o.c;
		if(len rest == 0)
			return p;
		if(len rest != 2 || rest[0].kind != Kdelim || rest[0].s != "/")
			return nil;
		x := relsub(rest[1:], nil, nil, o.c[3]);
		zero := ref Tok(Knumber, nil, 0.0, 0, nil, nil);
		(ok, nil, a) := channels(ref Tok(Kfunction, "color", 0.0, 0, array[] of {zero, zero, zero, rest[0], x[0]}, nil));
		if(!ok)
			return nil;
		p.c[3] = chexact(a, 1.0);
		if(p.c[3] != Missing)
			p.c[3] = clip01(p.c[3]);
		return p;
	* =>
		return nil;
	}
	p := convcolour(o, sp);
	for(i := 0; i < 3; i++)
		if(p.c[i] != Missing)
			p.c[i] *= scale[i];
	slash := 0;
	for(i = 0; i < len rest; i++) {
		if(rest[i].kind == Kcomma)
			return nil;
		if(rest[i].kind == Kdelim && rest[i].s == "/")
			slash = 1;
	}
	k := relsub(rest, names, p.c, p.c[3]);
	if(!slash) {
		n := array[len k + 2] of ref Tok;
		n[0:] = k;
		n[len k] = ref Tok(Kdelim, "/", 0.0, 0, nil, nil);
		n[len k + 1] = reltok(p.c[3], 0);
		k = n;
	}
	(ok, ch, al) := channels(ref Tok(Kfunction, fname, 0.0, 0, k, nil));
	if(!ok || !legacyok(ref Tok(Kfunction, fname, 0.0, 0, k, nil), ch))
		return nil;
	return chcolour(fname, sp, ch, al);
}

reltok(v: real, nested: int): ref Tok
{
	if(v == Missing) {
		if(!nested)
			return ref Tok(Kident, "none", 0.0, 0, nil, nil);
		v = 0.0;
	}
	return ref Tok(Knumber, nil, v, 0, nil, nil);
}

# the colour of a function's channels, as they are
chcolour(nm: string, space: int, ch: array of (int, real), al: (int, real)): ref Pcol
{
	full := array[] of {1.0, 1.0, 1.0};
	case nm {
	"rgb" or "rgba" =>
		full = array[] of {255.0, 255.0, 255.0};
	"hsl" or "hsla" or "hwb" =>
		full = array[] of {360.0, 100.0, 100.0};
	"lab" =>
		full = array[] of {100.0, 125.0, 125.0};
	"lch" =>
		full = array[] of {100.0, 150.0, 360.0};
	"oklab" =>
		full = array[] of {1.0, 0.4, 0.4};
	"oklch" =>
		full = array[] of {1.0, 0.4, 360.0};
	}
	r := array[4] of real;
	for(i := 0; i < 3; i++)
		r[i] = chexact(ch[i], full[i]);
	r[3] = chexact(al, 1.0);
	if(r[3] != Missing)
		r[3] = clip01(r[3]);
	case nm {
	"rgb" or "rgba" =>
		for(i = 0; i < 3; i++)
			if(r[i] != Missing)
				r[i] /= 255.0;
	"hsl" or "hsla" or "hwb" =>
		for(i = 1; i < 3; i++)
			if(r[i] != Missing)
				r[i] /= 100.0;
	"lab" or "lch" =>
		if(r[0] != Missing)
			r[0] = clampl(r[0], 100.0);
	"oklab" or "oklch" =>
		if(r[0] != Missing)
			r[0] = clampl(r[0], 1.0);
	}
	if((space == CSlch || space == CSoklch) && r[1] != Missing && r[1] < 0.0)
		r[1] = 0.0;
	return ref Pcol(space, r, 0);
}

# v with the channel names, and alpha, as their numbers (in calc() too)
relsub(v: array of ref Tok, names: array of string, vals: array of real, al: real): array of ref Tok
{
	return relsubs(v, names, vals, al, 0);
}

relsubs(v: array of ref Tok, names: array of string, vals: array of real, al: real, nested: int): array of ref Tok
{
	r := array[len v] of ref Tok;
	for(i := 0; i < len v; i++) {
		x := v[i];
		if(x.kind == Kident) {
			nm := lower(x.s);
			for(j := 0; j < len names; j++)
				if(nm == names[j])
					x = reltok(vals[j], nested);
			if(nm == "alpha")
				x = reltok(al, nested);
		} else if(x.kids != nil)
			x = ref Tok(x.kind, x.s, x.n, x.flag, relsubs(x.kids, names, vals, al, 1), x.raw);
		r[i] = x;
	}
	return r;
}

hsl2rgb(h, s, l: real): (real, real, real)
{
	if(h != h || h >= 1e20 || h <= -1e20)
		h = 0.0;	# (an endless angle is none)
	h = h - 360.0*math->floor(h/360.0);
	if(s < 0.0) s = 0.0;	# (Color 4: s and l are not clamped above; out of gamut is mapped)
	return (hslf(0.0, h, s, l), hslf(8.0, h, s, l), hslf(4.0, h, s, l));
}

hslf(n, h, s, l: real): real
{
	k := n + h/30.0;
	k = k - 12.0*math->floor(k/12.0);
	a := s * l;
	if(1.0 - l < l)
		a = s * (1.0 - l);
	m := k - 3.0;
	if(9.0 - k < m)
		m = 9.0 - k;
	if(m > 1.0)
		m = 1.0;
	if(m < -1.0)
		m = -1.0;
	return l - a*m;
}

# linear-light sRGB component to gamma-encoded 0..255
srgb(x: real): int
{
	if(x <= 0.0031308)
		x = 12.92*x;
	else
		x = 1.055*math->pow(x, 1.0/2.4) - 0.055;
	return clamp(round(x*255.0));
}

clampl(l, top: real): real
{
	if(l < 0.0)
		return 0.0;
	if(l > top)
		return top;
	return l;
}

lab2rgb(l, a, b: real, al: int): int
{
	# CIE Lab (D50) -> XYZ -> Bradford to D65 -> linear sRGB
	fy := (l + 16.0)/116.0;
	fx := fy + a/500.0;
	fz := fy - b/200.0;
	x := labf(fx) * 0.3457/0.3585;
	y := labf(fy);
	z := labf(fz) * (1.0 - 0.3457 - 0.3585)/0.3585;
	(x65, y65, z65) := d50to65(x, y, z);
	(r, g, bb) := xyz2srgb(x65, y65, z65);
	return labpixel(r, g, bb, al);
}

# CIE XYZ under D50 adapted to D65 (Bradford)
d50to65(x, y, z: real): (real, real, real)
{
	return (0.9554734527042182*x - 0.023098536874261423*y + 0.0632593086610217*z,
		-0.028369706963208136*x + 1.0099954580058226*y + 0.021041398966943008*z,
		0.012314001688319899*x - 0.020507696433477912*y + 1.3303659366080753*z);
}

# CIE XYZ (D65) to linear sRGB
xyz2srgb(x65, y65, z65: real): (real, real, real)
{
	r := 3.2409699419045226*x65 - 1.537383177570094*y65 - 0.4986107602930034*z65;
	g := -0.9692436362808796*x65 + 1.8759675015077202*y65 + 0.04155505740717559*z65;
	bb := 0.05563007969699366*x65 - 0.20397695888897652*y65 + 1.0569715142428786*z65;
	return (r, g, bb);
}

# color(<space> c1 c2 c3 [/ alpha]) (Color 4 §10): the predefined RGB
# spaces through their transfer functions and matrices to XYZ, then to
# sRGB; xyz, xyz-d65 and xyz-d50 directly
colorspace(t: ref Tok): (int, int)
{
	v := nows(t.kids);
	if(len v < 1 || v[0].kind != Kident)
		return (0, 0);
	space := lower(v[0].s);
	(ok, ch, a) := channels(ref Tok(Kfunction, "color", 0.0, 0, v[1:], nil));
	if(!ok)
		return (0, 0);
	al := alphaof(a);
	c0 := chval(ch[0], 1.0);
	c1 := chval(ch[1], 1.0);
	c2 := chval(ch[2], 1.0);
	case space {
	"srgb" =>
		return (1, rgba(clamp(round(c0*255.0)), clamp(round(c1*255.0)), clamp(round(c2*255.0)), al));
	"srgb-linear" =>
		return (1, topixel(c0, c1, c2, al));
	"xyz" or "xyz-d65" or "xyz-d50" =>
		;
	* =>
		if(!rgbspace(space))
			return (0, 0);
	}
	(x, y, z) := lin2xyz(space, translin(space, c0), translin(space, c1), translin(space, c2));
	(r, g, b) := xyz2srgb(x, y, z);
	return (1, topixel(r, g, b, al));
}

rgbspace(space: string): int
{
	case space {
	"srgb" or "srgb-linear" or "display-p3" or "display-p3-linear" or
	"a98-rgb" or "prophoto-rgb" or "rec2020" =>
		return 1;
	}
	return 0;
}

# a space's channel to linear light (XYZ's are linear already)
translin(space: string, v: real): real
{
	case space {
	"srgb" or "display-p3" => return srgblin(v);
	"a98-rgb" => return gammalin(v, 563.0/256.0);
	"prophoto-rgb" => return prophotolin(v);
	"rec2020" => return rec2020lin(v);
	}
	return v;
}

# and back: the transfer functions are odd and increasing, so bisection
linenc(space: string, v: real): real
{
	if(translin(space, 2.0) == 2.0)
		return v;
	s := 1.0;
	if(v < 0.0)
		(s, v) = (-1.0, -v);
	(lo, hi) := (0.0, 1.0);
	while(translin(space, hi) < v)
		hi *= 2.0;
	for(i := 0; i < 60; i++) {
		m := (lo + hi)/2.0;
		if(translin(space, m) < v)
			lo = m;
		else
			hi = m;
	}
	return s*(lo + hi)/2.0;
}

# linear light in a space to XYZ (D65)
lin2xyz(space: string, r, g, b: real): (real, real, real)
{
	case space {
	"srgb" or "srgb-linear" =>
		return (0.41239079926595934*r + 0.357584339383878*g + 0.1804807884018343*b,
			0.21263900587151027*r + 0.715168678767756*g + 0.07219231536073371*b,
			0.01933081871559182*r + 0.11919477979462598*g + 0.9505321522496607*b);
	"display-p3" or "display-p3-linear" =>
		return (0.4865709486482162*r + 0.26566769316909306*g + 0.1982172852343625*b,
			0.2289745640697488*r + 0.6917385218365064*g + 0.079286914093745*b,
			0.04511338185890264*g + 1.043944368900976*b);
	"a98-rgb" =>
		return (0.5766690429101305*r + 0.1855582379065463*g + 0.1882286462349947*b,
			0.29734497525053605*r + 0.6273635662554661*g + 0.07529145849399788*b,
			0.02703136138641234*r + 0.07068885253582723*g + 0.9913375368376388*b);
	"prophoto-rgb" =>
		return d50to65(0.7977604896723027*r + 0.13518583717574031*g + 0.0313493495815248*b,
			0.2880711282292934*r + 0.7118432178101014*g + 0.00008565396060525902*b,
			0.8251046025104601*b);
	"rec2020" =>
		return (0.6369580483012914*r + 0.14461690358620832*g + 0.1688809751641721*b,
			0.2627002120112671*r + 0.6779980715188708*g + 0.05930171646986196*b,
			0.028072693049087428*g + 1.060985057710791*b);
	"xyz-d50" =>
		return d50to65(r, g, b);
	}
	return (r, g, b);
}

# XYZ (D65) to a space's linear light: lin2xyz's matrix inverted
xyz2lin(space: string, x, y, z: real): (real, real, real)
{
	m := array[9] of real;
	for(j := 0; j < 3; j++) {
		(p, q, w) := lin2xyz(space, real (j == 0), real (j == 1), real (j == 2));
		(m[j], m[3+j], m[6+j]) = (p, q, w);
	}
	c0 := m[4]*m[8] - m[5]*m[7];
	c1 := m[5]*m[6] - m[3]*m[8];
	c2 := m[3]*m[7] - m[4]*m[6];
	d := m[0]*c0 + m[1]*c1 + m[2]*c2;
	if(d == 0.0)
		return (0.0, 0.0, 0.0);
	return ((c0*x + (m[2]*m[7] - m[1]*m[8])*y + (m[1]*m[5] - m[2]*m[4])*z)/d,
		(c1*x + (m[0]*m[8] - m[2]*m[6])*y + (m[2]*m[3] - m[0]*m[5])*z)/d,
		(c2*x + (m[1]*m[6] - m[0]*m[7])*y + (m[0]*m[4] - m[1]*m[3])*z)/d);
}

# the transfer functions, to linear light
srgblin(v: real): real
{
	s := 1.0;
	if(v < 0.0) {
		s = -1.0;
		v = -v;
	}
	if(v <= 0.04045)
		return s*v/12.92;
	return s*math->pow((v + 0.055)/1.055, 2.4);
}

gammalin(v, g: real): real
{
	if(v < 0.0)
		return -math->pow(-v, g);
	return math->pow(v, g);
}

prophotolin(v: real): real
{
	s := 1.0;
	if(v < 0.0) {
		s = -1.0;
		v = -v;
	}
	if(v <= 16.0/512.0)
		return s*v/16.0;
	return s*math->pow(v, 1.8);
}

# (Color 4 gives rec2020 BT.1886's 2.4 gamma, not BT.2020's camera curve)
rec2020lin(v: real): real
{
	return gammalin(v, 2.4);
}

labf(t: real): real
{
	if(t*t*t > 216.0/24389.0)
		return t*t*t;
	return (116.0*t - 16.0)/(24389.0/27.0);
}

oklab2rgb(l, a, b: real, al: int): int
{
	# the ends of lightness, and what lies within an epsilon of them
	# (oklch-009: oklch(100% 110 60) is white; oklab-l-almost-1:
	# 99.9999% renders as 100%)
	if(l >= 1.0 - 0.00001)
		return rgba(255, 255, 255, al);
	if(l <= 0.00001)
		return rgba(0, 0, 0, al);
	l_ := l + 0.3963377774*a + 0.2158037573*b;
	m_ := l - 0.1055613458*a - 0.0638541728*b;
	s_ := l - 0.0894841775*a - 1.2914855480*b;
	l3 := l_*l_*l_;
	m3 := m_*m_*m_;
	s3 := s_*s_*s_;
	r := 4.0767416621*l3 - 3.3077115913*m3 + 0.2309699292*s3;
	g := -1.2684380046*l3 + 2.6097574011*m3 - 0.3413193965*s3;
	bb := -0.0041960863*l3 - 0.7034186147*m3 + 1.7076147010*s3;
	return labpixel(r, g, bb, al);
}

oklab2lin(l, a, b: real): (real, real, real)
{
	l_ := l + 0.3963377774*a + 0.2158037573*b;
	m_ := l - 0.1055613458*a - 0.0638541728*b;
	s_ := l - 0.0894841775*a - 1.2914855480*b;
	l3 := l_*l_*l_;
	m3 := m_*m_*m_;
	s3 := s_*s_*s_;
	return (4.0767416621*l3 - 3.3077115913*m3 + 0.2309699292*s3,
		-1.2684380046*l3 + 2.6097574011*m3 - 0.3413193965*s3,
		-0.0041960863*l3 - 0.7034186147*m3 + 1.7076147010*s3);
}

lin2oklab(r, g, b: real): (real, real, real)
{
	l := cbrt(0.4122214708*r + 0.5363325363*g + 0.0514459929*b);
	m := cbrt(0.2119034982*r + 0.6806995451*g + 0.1073969566*b);
	s := cbrt(0.0883024619*r + 0.2817188376*g + 0.6299787005*b);
	return (0.2104542553*l + 0.7936177850*m - 0.0040720468*s,
		1.9779984951*l - 2.4285922050*m + 0.4505937099*s,
		0.0259040371*l + 0.7827717662*m - 0.8086757660*s);
}

cbrt(x: real): real
{
	if(x < 0.0)
		return -math->pow(-x, 1.0/3.0);
	return math->pow(x, 1.0/3.0);
}

ingamut(r, g, b: real): int
{
	return r >= -0.00001 && r <= 1.00001 && g >= -0.00001 && g <= 1.00001 && b >= -0.00001 && b <= 1.00001;
}

clip01(x: real): real
{
	if(x < 0.0)
		return 0.0;
	if(x > 1.0)
		return 1.0;
	return x;
}

# Linear sRGB to the pixel: of a colour outside the gamut each channel
# is clipped, as Chromium has it (Color 4's mapping by chroma made the
# same green white in srgb and green in hsl())
topixel(r, g, b: real, al: int): int
{
	return (srgb(r) << 24) | (srgb(g) << 16) | (srgb(b) << 8) | clamp(al);
}

# a Lab or Oklab colour's: outside the gamut it is white or black at the
# ends of lightness, whatever its chroma (oklab-l-almost-1, lch-009)
labpixel(r, g, b: real, al: int): int
{
	if(!ingamut(r, g, b)) {
		(l, nil, nil) := lin2oklab(r, g, b);
		if(l >= 1.0)
			(r, g, b) = (1.0, 1.0, 1.0);
		else if(l <= 0.0)
			(r, g, b) = (0.0, 0.0, 0.0);
	}
	return topixel(r, g, b, al);
}

# color-mix(in <space>, c1 [p1], c2 [p2]): mixed in sRGB whatever the space
colormix(t: ref Tok): (int, int)
{
	(ok, m) := colormixr(t);
	if(!ok)
		return (0, 0);
	return (1, pixelcolour(m));
}

# the mix unrounded, so that a mix within a mix loses nothing to it
colormixr(t: ref Tok): (int, ref Pcol)
{
	args := splitcommas(t.kids);
	if(args == nil)
		return (0, nil);
	if((x := nows(hd args)) == nil || x[0].kind != Kident || lower(x[0].s) != "in") {
		# with no space, in oklab (Color 5 §3)
		oklab := array[] of {ref Tok(Kident, "in", 0.0, 0, nil, nil), ref Tok(Kident, "oklab", 0.0, 0, nil, nil)};
		args = oklab :: args;
	}
	if(len args < 2)
		return (0, nil);
	# in <space> [<method> hue]
	sp := CSsrgb;
	hue := Hshorter;
	iv := nows(hd args);
	if(len iv < 2 || iv[0].kind != Kident || lower(iv[0].s) != "in" || iv[1].kind != Kident)
		return (0, nil);
	sp = mixspace(lower(iv[1].s));
	if(sp < 0)
		return (0, nil);
	if(len iv == 4 && iv[2].kind == Kident && iv[3].kind == Kident && lower(iv[3].s) == "hue") {
		hue = huemethod(lower(iv[2].s));
		if(hue < 0 || !polar(sp))
			return (0, nil);
	} else if(len iv != 2)
		return (0, nil);
	args = tl args;
	n := len args;
	cs := array[n] of ref Pcol;
	ps := array[n] of real;
	(tot, unset) := (0.0, 0);
	for(i := 0; i < n; i++) {
		ok: int;
		(ok, cs[i], ps[i]) = mixarg(hd args);
		args = tl args;
		if(!ok)
			return (0, nil);
		if(ps[i] < 0.0)
			unset++;
		else
			tot += ps[i];
	}
	# those with no percentage have what is left of 100% between them
	if(unset) {
		rest := fmax(0.0, 100.0 - tot) / real unset;
		for(i = 0; i < n; i++)
			if(ps[i] < 0.0)
				ps[i] = rest;
		tot += rest * real unset;
	}
	al := 1.0;
	if(tot <= 0.0) {
		(al, tot) = (0.0, real n);	# all of them none of it: as many shares, and transparent
		for(i = 0; i < n; i++)
			ps[i] = 1.0;
	} else if(tot < 100.0)
		al = tot / 100.0;	# percentages short of 100% leave it that much more transparent
	m := convcolour(cs[0], sp);
	was := ps[0];
	for(i = 1; i < n; i++) {
		was += ps[i];
		f := 0.0;
		if(was > 0.0)
			f = ps[i] / was;
		m = mixcolours(m, convcolour(cs[i], sp), f, hue);
	}
	if(n == 1)
		m.legacy = 0;
	if(al < 1.0 && m.c[3] != Missing)
		m.c[3] *= al;
	return (1, m);
}

# whether t is a percentage, or calc() of percentages, and which: below 0
# or past 100 as an animation that overshoots mixes its colours
# (background-color-animation-custom-timing-function)
mixpct(t: ref Tok): (int, real)
{
	if(t.kind == Kpercent)
		return (1, t.n);
	if(t.kind == Kfunction && tokpct(t.kids)) {
		e := calcexpr(t, ref Ctx(16.0, 16.0, 19.2, ref Env(1024, 768, 1.0, 0, 0, 0, 0, 0, 0, 0, nil, 0, 0), 0, nil, 400, 0, 1.0, 0, nil));
		if(e != nil) {
			(nil, nil, pc) := fold(e);
			return (1, fmin(100.0, fmax(0.0, pc)));
		}
	}
	return (0, -1.0);
}

mixarg(v: array of ref Tok): (int, ref Pcol, real)
{
	v = nows(v);
	p := -1.0;
	cv := v;
	if(len v == 2) {
		is: int;
		(is, p) = mixpct(v[1]);
		if(is)
			cv = v[0:1];
		else {
			(is, p) = mixpct(v[0]);
			if(is)
				cv = v[1:];
		}
	}
	if(len cv != 1 || (c := exactcolour(cv[0], mixcur)) == nil)
		return (0, nil, p);
	return (1, c, p);
}

# ---- shorthands ----

ofanchor(v: array of ref Tok): int
{
	for(i := 0; i < len v; i++)
		if(v[i].kind == Kfunction && (prefix(v[i].s, "anchor") || ofanchor(v[i].kids)))
			return 1;
	return 0;
}

# whether one of the sides given for a shorthand of lengths alone is no
# length: a number with no unit, or a negative one where there is none
badlength(nm: string, x: array of ref Tok): int
{
	neg := prefix(nm, "margin") || prefix(nm, "inset") || prefix(nm, "scroll-margin");
	if(!neg && !prefix(nm, "padding") && !prefix(nm, "scroll-padding") && !(prefix(nm, "border-") && suffix(nm, "-width")))
		return 0;
	ctx: ref Ctx;
	for(k := 0; k < len x; k++)
		case x[k].kind {
		Knumber =>
			if(x[k].n != 0.0)
				return 1;
		Kdimension or Kpercent =>
			if(x[k].n < 0.0 && !neg)
				return 1;
		Kfunction =>
			if(!ismath(x[k].s) || ofanchor(x[k:k+1]))
				break;	# (where an anchor is, layout says)
			if(ctx == nil)
				ctx = ref Ctx(16.0, 16.0, 19.2, ref Env(1024, 768, 1.0, 0, 0, 0, 0, 0, 0, 0, nil, 0, 0), 0, nil, 400, 0, 1.0, 0, nil);
			(ok, nil) := length(x[k:k+1], ctx);
			if(!ok || (e := calcexpr1(x[k], ctx)) != nil && isnum(e))
				return 1;	# (calc(2) is a number, no length)
		}
	return 0;
}

# The longhands a declaration sets, with their values.  For a longhand,
# itself.  nil if the value is invalid for a shorthand.  With v nil (an
# invalid var() substitution) the longhands are listed with nil values.
longhands(nm: string, v: array of ref Tok): list of (string, array of ref Tok)
{
	v = css->rekey(nm, v, 0);
	nm = alias(nm);
	if(prefix(nm, "page-break-")) {	# (Fragmentation 3 §3.4)
		if(ident(v) == "always")
			v = css->tokenize("page");
		return (nm[5:], v) :: nil;
	}
	sub := shorthand(nm);
	if(sub == nil)
		return (nm, v) :: nil;
	# logical longhands to the physical sides of this writing mode
	rs: list of string;
	for(; sub != nil; sub = tl sub)
		rs = alias(hd sub) :: rs;
	for(; rs != nil; rs = tl rs)
		sub = hd rs :: sub;
	if(v == nil || iswide(v) != nil) {
		r: list of (string, array of ref Tok);
		for(; sub != nil; sub = tl sub)
			r = (hd sub, v) :: r;
		return r;
	}
	x := nows(v);
	if(len x > 1 && len x <= 4 && badlength(nm, x))
		return nil;	# (one side that is wrong is all of it)
	if(prefix(nm, "corner"))
		return cornerparts(nm, x);
	if(prefix(nm, "rule") || prefix(nm, "column-rule") || prefix(nm, "row-rule"))
		return ruleparts(nm, sub, v);
	case nm {
	"margin" or "padding" or "inset" or "border-width" or "border-style" or "border-color" or "border-radius" or
	"scroll-margin" or "scroll-padding" =>
		if(nm == "border-radius") {
			for(k := 0; k < len x; k++)
				if(x[k].kind == Kdelim && x[k].s == "/") {
					# each corner's horizontal radius, then its vertical
					(h, u) := (box(sub, x[0:k]), box(sub, x[k+1:]));
					if(h == nil || u == nil)
						return nil;
					r: list of (string, array of ref Tok);
					for(; h != nil; h = tl h) {
						(cn, t) := hd h;
						for(l := u; l != nil; l = tl l)
							if((hd l).t0 == cn)
								r = (cn, array[] of {t[0], (hd l).t1[0]}) :: r;
					}
					return r;
				}
		}
		return box(sub, x);
	"margin-block" or "margin-inline" or "padding-block" or "padding-inline" or
	"scroll-margin-block" or "scroll-margin-inline" or "scroll-padding-block" or "scroll-padding-inline" or
	"inset-block" or "inset-inline" or "border-block-width" or "border-inline-width" or
	"border-block-style" or "border-inline-style" or "border-block-color" or "border-inline-color" =>
		if(len x == 1)
			return (hd sub, x) :: (hd tl sub, x) :: nil;
		if(len x == 2)
			return (hd sub, x[0:1]) :: (hd tl sub, x[1:2]) :: nil;
		return nil;
	"border" or "border-top" or "border-right" or "border-bottom" or "border-left" or
	"border-block" or "border-inline" or "outline" =>
		return borderparts(sub, x);
	"background" =>
		return background(v);
	"mask" =>
		return mask(v);
	"font" =>
		return font(x);
	"flex" =>
		return flex(x);
	"flex-flow" =>
		r: list of (string, array of ref Tok);
		wl: list of ref Tok;	# flex-wrap's keywords, together
		for(k := 0; k < len x; k++) {
			if(x[k].kind != Kident)
				return nil;
			case lower(x[k].s) {
			"row" or "row-reverse" or "column" or "column-reverse" =>
				r = ("flex-direction", x[k:k+1]) :: r;
			* =>
				wl = x[k] :: wl;
			}
		}
		if(wl != nil) {
			wa := array[2*len wl - 1] of ref Tok;
			for(k = len wa - 1; k >= 0; k -= 2) {
				wa[k] = hd wl;
				wl = tl wl;
				if(k > 0)
					wa[k-1] = ref Tok(Kws, " ", 0.0, 0, nil, nil);
			}
			r = ("flex-wrap", wa) :: r;
		}
		return fill(sub, r);
	"size" or "min-size" or "max-size" =>
		if(len x == 1)
			return (hd sub, x) :: (hd tl sub, x) :: nil;
		if(len x == 2)
			return (hd sub, x[0:1]) :: (hd tl sub, x[1:2]) :: nil;
		return nil;
	"border-top-radius" or "border-right-radius" or "border-bottom-radius" or "border-left-radius" or
	"border-block-start-radius" or "border-block-end-radius" or "border-inline-start-radius" or "border-inline-end-radius" =>
		for(k := 0; k < len x; k++)
			if(x[k].kind == Kdelim)
				break;
		h := x[0:k];
		u := h;
		if(k < len x)
			u = x[k+1:];
		if(len h < 1 || len h > 2 || len u < 1 || len u > 2)
			return nil;
		return (hd sub, array[] of {h[0], u[0]}) :: (hd tl sub, array[] of {h[len h - 1], u[len u - 1]}) :: nil;
	"gap" or "grid-gap" =>
		for(k := 0; k < len x; k++)
			if((x[k].kind == Knumber || x[k].kind == Kdimension || x[k].kind == Kpercent) && x[k].n < 0.0)
				return nil;	# (one that is wrong is all of it)
		if(len x == 1)
			return ("row-gap", x) :: ("column-gap", x) :: nil;
		if(len x == 2)
			return ("row-gap", x[0:1]) :: ("column-gap", x[1:2]) :: nil;
		return nil;
	"position-try" =>
		if(len x > 0 && x[0].kind == Kident && prefix(lower(x[0].s), "most-") || len x > 1 && x[0].kind == Kident && lower(x[0].s) == "normal")
			return (hd sub, x[0:1]) :: (hd tl sub, x[1:]) :: nil;
		return (hd sub, array[] of {ref Tok(Kident, "normal", 0.0, 0, nil, nil)}) :: (hd tl sub, x) :: nil;
	"place-items" or "place-content" or "place-self" =>
		a := x;
		b := x;
		if(len x >= 2) {
			# split before the second keyword group
			k := 1;
			if(x[0].kind == Kident && (lower(x[0].s) == "first" || lower(x[0].s) == "last" ||
			   lower(x[0].s) == "safe" || lower(x[0].s) == "unsafe"))
				k = 2;
			a = x[0:k];
			if(k < len x)
				b = x[k:];
		}
		return (hd sub, a) :: (hd tl sub, b) :: nil;
	"overflow" =>
		if(len x == 1)
			return ("overflow-x", x) :: ("overflow-y", x) :: nil;
		if(len x == 2)
			return ("overflow-x", x[0:1]) :: ("overflow-y", x[1:2]) :: nil;
		return nil;
	"interest-delay" =>
		if(len x == 1 || len x == 2)
			return ("interest-delay-start", x[0:1]) :: ("interest-delay-end", x[len x - 1:]) :: nil;
		return nil;
	"list-style" =>
		r: list of (string, array of ref Tok);
		nones := 0;
		for(k := 0; k < len x; k++) {
			t := x[k];
			if(t.kind == Kident) {
				case lower(t.s) {
				"inside" or "outside" =>
					r = ("list-style-position", x[k:k+1]) :: r;
				"none" =>
					nones++;
				* =>
					r = ("list-style-type", x[k:k+1]) :: r;
				}
			} else if(t.kind == Kfunction && lower(t.s) == "symbols")
				r = ("list-style-type", x[k:k+1]) :: r;
			else if(t.kind == Kurl || t.kind == Kfunction)
				r = ("list-style-image", x[k:k+1]) :: r;
			else if(t.kind == Kstring)
				r = ("list-style-type", x[k:k+1]) :: r;
			else
				return nil;
		}
		if(nones + haslh(r, "list-style-type") + haslh(r, "list-style-image") > 2)
			return nil;	# a none with nothing left for it to be
		if(nones > 0) {
			nonev := array[] of {ref Tok(Kident, "none", 0.0, 0, nil, nil)};
			if(!haslh(r, "list-style-type"))
				r = ("list-style-type", nonev) :: r;
			if(!haslh(r, "list-style-image"))
				r = ("list-style-image", nonev) :: r;
		}
		return fill(sub, r);
	"text-decoration" =>
		r: list of (string, array of ref Tok);
		lines: list of ref Tok;
		for(k := 0; k < len x; k++) {
			t := x[k];
			if(t.kind == Kident) {
				case lower(t.s) {
				"underline" or "overline" or "line-through" or "blink" or "none" or "spelling-error" or "grammar-error" =>
					lines = t :: lines;
					continue;
				"solid" or "double" or "dotted" or "dashed" or "wavy" =>
					r = ("text-decoration-style", x[k:k+1]) :: r;
					continue;
				"auto" or "from-font" =>
					r = ("text-decoration-thickness", x[k:k+1]) :: r;
					continue;
				}
			}
			(ok, nil) := color(x[k:k+1]);
			if(!ok) {
				if(t.kind != Kdimension && t.kind != Kpercent && t.kind != Knumber && t.kind != Kfunction)
					return nil;
				r = ("text-decoration-thickness", x[k:k+1]) :: r;	# (checked as the longhand's)
				continue;
			}
			r = ("text-decoration-color", x[k:k+1]) :: r;
		}
		if(lines != nil) {
			a := array[len lines] of ref Tok;
			for(k = len a - 1; k >= 0; k--) {
				a[k] = hd lines;
				lines = tl lines;
			}
			r = ("text-decoration-line", a) :: r;
		}
		return fill(sub, r);
	"columns" =>
		r: list of (string, array of ref Tok);
		for(k := 0; k < len x; k++)
			if(x[k].kind == Knumber && x[k].n != 0.0)	# (0 is a length: zero-column-width-layout)
				r = ("column-count", x[k:k+1]) :: r;
			else if(x[k].kind != Kident || lower(x[k].s) != "auto")
				r = ("column-width", x[k:k+1]) :: r;
		for(k = 0; k < len x; k++)
			if(x[k].kind == Kident && lower(x[k].s) != "auto" && lower(x[k].s)[0] != '-')
				return nil;	# (multicol-columns-invalid-001)
		for(k = 0; k < len x; k++)
			if(x[k].kind == Kdelim && x[k].s == "/") {
				# / column-height
				if(k + 2 != len x)
					return nil;
				r = ("column-height", x[k+1:]) :: nil;
				(cc, cw) := (0, 0);
				for(m := 0; m < k; m++)
					if(x[m].kind == Knumber && !cc++)
						r = ("column-count", x[m:m+1]) :: r;
					else if((x[m].kind != Kident || lower(x[m].s) != "auto") && !cw++)
						r = ("column-width", x[m:m+1]) :: r;
				return fill(sub, r);
			}
		# a width and a count at most, once each
		(nn, nw) := (0, 0);
		for(k = 0; k < len x; k++)
			if(x[k].kind == Knumber && x[k].n != 0.0)
				nn++;
			else if(x[k].kind != Kident || lower(x[k].s) != "auto")
				nw++;
		if(len x > 2 || nn > 1 || nw > 1)
			return nil;	# (multicol-columns-invalid-002)
		return fill(sub, r);
	"grid-row" or "grid-column" =>
		for(k := 0; k < len x; k++)
			if(x[k].kind == Kdelim && x[k].s == "/") {
				if(ident(x[0:k]) == "span" || ident(x[k+1:]) == "span")
					return nil;	# (gridline)
				return (hd sub, x[0:k]) :: (hd tl sub, x[k+1:]) :: nil;
			}
		# a single <custom-ident> sets both; otherwise the end is auto
		if(len x == 1 && x[0].kind == Kident)
			return (hd sub, x) :: (hd tl sub, x) :: nil;
		return (hd sub, x) :: (hd tl sub, autov()) :: nil;
	"grid-area" =>
		# row-start / column-start / row-end / column-end; a missing
		# value repeats a <custom-ident> before it, else is auto
		parts := slashes(x);
		if(len parts > 4)
			return nil;
		v := array[4] of array of ref Tok;
		for(k := 0; k < 4; k++) {
			if(k < len parts)
				v[k] = parts[k];
			else {
				from := v[0];
				if(k == 3)
					from = v[1];
				if(len from == 1 && from[0].kind == Kident)
					v[k] = from;
				else
					v[k] = autov();
			}
		}
		r := ("grid-row-start", v[0]) :: ("grid-column-start", v[1]) ::
			("grid-row-end", v[2]) :: ("grid-column-end", v[3]) :: nil;
		if(len x == 1 && x[0].kind == Kident)
			r = ("-x-grid-area-name", x) :: r;
		return r;
	"grid-template" or "grid" =>
		if((r := gridshort(nm, x)) == nil)
			return nil;
		return fill(sub, r);
	"all" =>
		return nil;	# only the CSS-wide keywords, handled above
	"border-image" =>
		return borderimage(x);
	"scroll-timeline" or "view-timeline" =>
		# <name> <axis>? (<inset>, for a view timeline), and more of them
		nl, al, il: list of ref Tok;
		comma := ref Tok(Kcomma, ",", 0.0, 0, nil, nil);
		for(cl := commas(v); cl != nil; cl = tl cl) {
			it := nows(hd cl);
			if(len it == 0)
				return nil;
			if(nl != nil)
				(nl, al, il) = (comma :: nl, comma :: al, comma :: il);
			nl = it[0] :: nl;
			(axis, ins) := (0, 0);
			for(k := 1; k < len it; k++)
				if(it[k].kind == Kident && tlaxis(lower(it[k].s)) >= 0 && axis++ == 0)
					al = it[k] :: al;
				else if(nm == "scroll-timeline" || ins++ >= 2)
					return nil;
				else
					il = it[k] :: il;
			if(!axis)
				al = ref Tok(Kident, "block", 0.0, 0, nil, nil) :: al;
			if(!ins)
				il = ref Tok(Kident, "auto", 0.0, 0, nil, nil) :: il;
		}
		r := (nm + "-name", listed(nl)) :: (nm + "-axis", listed(al)) :: nil;
		if(nm == "view-timeline")
			r = ("view-timeline-inset", listed(il)) :: r;
		return r;
	"container" =>
		# <name>... [/ <type>]
		parts := slashes(x);
		if(len parts == 0 || len parts > 2)
			return nil;
		ty := array[] of {ref Tok(Kident, "normal", 0.0, 0, nil, nil)};
		if(len parts == 2)
			ty = nows(parts[1]);
		return ("container-name", nows(parts[0])) :: ("container-type", ty) :: nil;
	"text-box" =>
		# normal, or the trim and the edge, trim-both and auto if not given
		trim, edge: list of ref Tok;
		for(k := 0; k < len x; k++)
			case lower(x[k].s) {
			"normal" =>
				if(len x != 1)
					return nil;
				return ("text-box-trim", array[] of {ref Tok(Kident, "none", 0.0, 0, nil, nil)}) :: ("text-box-edge", array[] of {ref Tok(Kident, "auto", 0.0, 0, nil, nil)}) :: nil;
			"none" or "trim-start" or "trim-end" or "trim-both" =>
				trim = x[k] :: trim;
			* =>
				edge = x[k] :: edge;
			}
		if(trim == nil)
			trim = ref Tok(Kident, "trim-both", 0.0, 0, nil, nil) :: nil;
		if(edge == nil)
			edge = ref Tok(Kident, "auto", 0.0, 0, nil, nil) :: nil;
		return ("text-box-trim", tokarray(trim)) :: ("text-box-edge", tokarray(edge)) :: nil;
	"text-emphasis" =>
		r: list of (string, array of ref Tok);
		sty: list of ref Tok;
		for(k := 0; k < len x; k++) {
			(ok, nil) := color(x[k:k+1]);
			if(ok)
				r = ("text-emphasis-color", x[k:k+1]) :: r;
			else
				sty = x[k] :: sty;
		}
		if(sty != nil) {
			a := array[len sty] of ref Tok;
			for(k = len a - 1; k >= 0; k--) {
				a[k] = hd sty;
				sty = tl sty;
			}
			r = ("text-emphasis-style", a) :: r;
		}
		return fill(sub, r);
	"offset" =>
		# offset-position, offset-path with a distance and a turn, and an
		# anchor after a slash
		r: list of (string, array of ref Tok);
		n := len x;
		for(k := 0; k < n; k++)
			if(x[k].kind == Kdelim && x[k].s == "/") {
				if(k == n - 1)
					return nil;
				r = ("offset-anchor", spaced(x[k+1:])) :: r;
				n = k;
			}
		pos, path, turn: list of ref Tok;
		dist: ref Tok;
		for(k = 0; k < n; k++) {
			t := x[k];
			w := "";
			if(t.kind == Kident)
				w = lower(t.s);
			else if(t.kind == Kfunction)
				w = lower(t.s) + "(";
			case w {
			"none" or "border-box" or "padding-box" or "content-box" or "fill-box" or "stroke-box" or "view-box" or
			"url(" or "ray(" or "path(" or "shape(" or "inset(" or "rect(" or "xywh(" or "circle(" or "ellipse(" or "polygon(" =>
				path = t :: path;
			"normal" or "left" or "right" or "top" or "bottom" or "center" =>
				if(path != nil)
					return nil;
				pos = t :: pos;
			"auto" or "reverse" =>
				if(path == nil)
					pos = t :: pos;
				else
					turn = t :: turn;
			* =>
				if(t.kind == Kurl)
					path = t :: path;
				else if(path == nil)
					pos = t :: pos;
				else if(angle(x[k:k+1], nil).t0 && t.kind != Knumber)
					turn = t :: turn;
				else if(dist == nil)
					dist = t;
				else
					return nil;
			}
		}
		if(path == nil && (pos == nil || dist != nil || turn != nil))
			return nil;
		if(pos != nil)
			r = ("offset-position", listed(pos)) :: r;
		if(path != nil)
			r = ("offset-path", listed(path)) :: r;
		if(dist != nil)
			r = ("offset-distance", array[] of {dist}) :: r;
		if(turn != nil)
			r = ("offset-rotate", listed(turn)) :: r;
		return fill(sub, r);
	"transition" or "animation" or "font-variant" =>
		return nil;
	}
	return nil;
}

# tokens listed last first, with spaces between them
listed(l: list of ref Tok): array of ref Tok
{
	a := array[len l] of ref Tok;
	for(k := len a - 1; k >= 0; k--) {
		a[k] = hd l;
		l = tl l;
	}
	return spaced(a);
}

# Properties that are other names for a longhand, in writing mode
# horizontal-tb: the inline ones depend on the direction of the element
# being styled (aliasrtl, set by whoever applies declarations).
aliasrtl := 0;
aliaswm := WMhtb;

# corners and their sides by their logical names: border-start-end-radius,
# corner-start-end-shape, corner-inline-start (Backgrounds and Borders 4)
corneralias(nm: string): string
{
	(n, l) := sys->tokenize(nm, "-");
	if(n < 3)
		return nm;
	(pre, a, b) := (hd l, hd tl l, hd tl tl l);
	post := "";
	for(l = tl tl tl l; l != nil; l = tl l)
		post += "-" + hd l;
	if((a == "start" || a == "end") && (b == "start" || b == "end")) {
		(u, v) := (alias("border-block-" + a)[7:], alias("border-inline-" + b)[7:]);
		if(u == "left" || u == "right")
			(u, v) = (v, u);
		return pre + "-" + u + "-" + v + post;
	}
	if(pre == "corner" && (a == "block" || a == "inline") && (b == "start" || b == "end"))
		return pre + "-" + alias("border-" + a + "-" + b)[7:] + post;
	return nm;
}

# corner-top, corner-left-shape and the like: the corners each sets, nil
# if nm is none, and whether shapes alone
cornershorthand(nm: string): (list of string, int)
{
	shape := suffix(nm, "-shape");
	if(shape)
		nm = nm[0:len nm - 6];
	r: list of string;
	case nm {
	"corner" =>	r = list of {"top-left", "top-right", "bottom-right", "bottom-left"};
	"corner-top" =>	r = list of {"top-left", "top-right"};
	"corner-right" =>	r = list of {"top-right", "bottom-right"};
	"corner-bottom" =>	r = list of {"bottom-left", "bottom-right"};
	"corner-left" =>	r = list of {"top-left", "bottom-left"};
	"corner-top-left" or "corner-top-right" or "corner-bottom-right" or "corner-bottom-left" =>
		if(shape)
			return (nil, 0);
		r = nm[7:] :: nil;
	}
	return (r, shape);
}

cornerparts(nm: string, x: array of ref Tok): list of (string, array of ref Tok)
{
	(cl, shape) := cornershorthand(nm);
	n := len cl;
	nc := n;	# values a list of them may give
	sh, h, v: list of array of ref Tok;
	i := 0;
	for(; i < len x && isshapename(x[i]); i++)
		sh = x[i:i+1] :: sh;
	for(; i < len x && !isshapename(x[i]) && !(x[i].kind == Kdelim && x[i].s == "/"); i++)
		h = x[i:i+1] :: h;
	if(i < len x && x[i].kind == Kdelim) {
		for(i++; i < len x && !isshapename(x[i]); i++)
			v = x[i:i+1] :: v;
		if(v == nil || h == nil)
			return nil;
	}
	if(sh == nil)
		for(; i < len x && isshapename(x[i]); i++)
			sh = x[i:i+1] :: sh;
	if(i < len x || shape && (h != nil || sh == nil) || sh == nil && h == nil)
		return nil;
	if(n == 1 && v == nil && len h == 2) {	# one corner's: a horizontal and a vertical one
		v = hd h :: nil;
		h = tl h;
	}
	if(v == nil)
		v = h;
	if(len sh > nc || len h > nc || len v > nc)
		return nil;
	(si, hi, vi) := (four4(sh, n, "round"), four4(h, n, "0px"), four4(v, n, "0px"));
	r: list of (string, array of ref Tok);
	for(i = 0; cl != nil; cl = tl cl) {
		r = ("corner-" + hd cl + "-shape", si[i]) :: r;
		if(!shape)
			r = ("border-" + hd cl + "-radius", array[] of {hi[i][0], vi[i][0]}) :: r;
		i++;
	}
	return r;
}

# values given last first, filled out to n as border-radius's are
four4(l: list of array of ref Tok, n: int, d: string): array of array of ref Tok
{
	a := array[n] of array of ref Tok;
	m := len l;
	if(m == 0) {
		m = 1;
		a[0] = trim(css->tokenize(d));
	}
	for(i := m - 1; l != nil; l = tl l)
		a[i--] = hd l;
	for(i = m; i < n; i++)
		if(i >= 2)
			a[i] = a[i-2];
		else
			a[i] = a[0];
	return a;
}

isshapename(t: ref Tok): int
{
	return cornerparam(t).t0;
}

# a corner-shape value's superellipse parameter
cornerparam(t: ref Tok): (int, real)
{
	case t.kind {
	Kident =>
		case lower(t.s) {
		"round" =>	return (1, 1.0);
		"squircle" =>	return (1, 2.0);
		"square" =>	return (1, Square);
		"bevel" =>	return (1, 0.0);
		"scoop" =>	return (1, -1.0);
		"notch" =>	return (1, -Square);
		}
	Kfunction =>
		if(lower(t.s) != "superellipse")
			break;
		x := nows(t.kids);
		if(len x == 1 && x[0].kind == Kident)
			case lower(x[0].s) {
			"infinity" =>	return (1, Square);
			"-infinity" =>	return (1, -Square);
			}
		(ok, k) := number(x, nil);
		if(ok) {
			if(k > Square)
				k = Square;
			if(k < -Square)
				k = -Square;
			return (1, k);
		}
	}
	return (0, 0.0);
}

# half way along a superellipse, which is what goes evenly from one to
# another (Borders 4 §3.5)
halfcorner(k: real): real
{
	if(k >= 30.0)
		return 1.0;
	if(k <= -30.0)
		return 0.0;
	h := math->pow(0.5, 1.0/math->pow(2.0, math->fabs(k)));
	if(k < 0.0)
		return 1.0 - h;
	return h;
}

mixcorner(a, b: array of ref Tok, q: real): array of ref Tok
{
	if(len a != 1 || len b != 1)
		return nil;
	(ok, u) := cornerparam(a[0]);
	(ok1, v) := cornerparam(b[0]);
	if(!ok || !ok1)
		return nil;
	h := halfcorner(u) + (halfcorner(v) - halfcorner(u))*q;
	s := "";
	if(h >= 1.0)
		s = "infinity";
	else if(h <= 0.0)
		s = "-infinity";
	else {
		c := h;
		if(h < 0.5)
			c = 1.0 - h;
		k := math->log(math->log(0.5)/math->log(c))/math->log(2.0);
		if(h < 0.5)
			k = -k;
		s = sys->sprint("%.17g", k);
	}
	return trim(css->tokenize("superellipse(" + s + ")"));
}

alias(nm: string): string
{
	if(prefix(nm, "corner-") || prefix(nm, "border-start-") || prefix(nm, "border-end-"))
		return corneralias(nm);
	if(aliaswm != WMhtb && (pn := valias(nm)) != nil)
		return pn;
	if(prefix(nm, "overflow-"))
		case nm {
		"overflow-inline" => return "overflow-x";
		"overflow-block" => return "overflow-y";
		}
	if(aliasrtl)
		case nm {
		"margin-inline-start" => return "margin-right";
		"margin-inline-end" => return "margin-left";
		"padding-inline-start" => return "padding-right";
		"padding-inline-end" => return "padding-left";
		"inset-inline-start" => return "right";
		"inset-inline-end" => return "left";
		"border-inline-start" => return "border-right";
		"border-inline-end" => return "border-left";
		"border-inline-start-width" => return "border-right-width";
		"border-inline-end-width" => return "border-left-width";
		"border-inline-start-color" => return "border-right-color";
		"border-inline-end-color" => return "border-left-color";
		"border-inline-start-style" => return "border-right-style";
		"border-inline-end-style" => return "border-left-style";
		}
	case nm {
	"block-overflow" => return "block-ellipsis";	# its name in earlier drafts of Overflow 4 (discard-multicol-001)
	"margin-block-start" => return "margin-top";
	"margin-block-end" => return "margin-bottom";
	"margin-inline-start" => return "margin-left";
	"margin-inline-end" => return "margin-right";
	"padding-block-start" => return "padding-top";
	"padding-block-end" => return "padding-bottom";
	"padding-inline-start" => return "padding-left";
	"padding-inline-end" => return "padding-right";
	"inset-block-start" => return "top";
	"inset-block-end" => return "bottom";
	"inset-inline-start" => return "left";
	"inset-inline-end" => return "right";
	"inline-size" => return "width";
	"block-size" => return "height";
	"min-inline-size" => return "min-width";
	"min-block-size" => return "min-height";
	"max-inline-size" => return "max-width";
	"max-block-size" => return "max-height";
	"contain-intrinsic-inline-size" => return "contain-intrinsic-width";
	"contain-intrinsic-block-size" => return "contain-intrinsic-height";
	"border-block-start" => return "border-top";
	"border-block-end" => return "border-bottom";
	"border-inline-start" => return "border-left";
	"border-inline-end" => return "border-right";
	"border-block-start-width" => return "border-top-width";
	"border-block-end-width" => return "border-bottom-width";
	"border-inline-start-width" => return "border-left-width";
	"border-inline-end-width" => return "border-right-width";
	"border-block-start-color" => return "border-top-color";
	"border-block-end-color" => return "border-bottom-color";
	"border-inline-start-color" => return "border-left-color";
	"border-inline-end-color" => return "border-right-color";
	"border-block-start-style" => return "border-top-style";
	"border-block-end-style" => return "border-bottom-style";
	"border-inline-start-style" => return "border-left-style";
	"border-inline-end-style" => return "border-right-style";
	"word-wrap" => return "overflow-wrap";
	"grid-row-gap" => return "row-gap";
	"grid-column-gap" => return "column-gap";
	"-webkit-box-sizing" or "-moz-box-sizing" => return "box-sizing";
	"-webkit-text-decoration" => return "text-decoration";
	"-webkit-appearance" or "-moz-appearance" => return "appearance";
	# (Compatibility Standard §3.1)
	"-webkit-align-content" or "-webkit-align-items" or "-webkit-align-self" or "-webkit-justify-content" or "-webkit-order" or
	"-webkit-flex-basis" or "-webkit-flex-direction" or "-webkit-flex-flow" or "-webkit-flex-grow" or "-webkit-flex-shrink" or "-webkit-flex-wrap" or
	"-webkit-background-clip" or "-webkit-background-origin" or "-webkit-background-size" or "-webkit-transform-origin" or
	"-webkit-border-top-left-radius" or "-webkit-border-top-right-radius" or "-webkit-border-bottom-right-radius" or "-webkit-border-bottom-left-radius" =>
		return nm[len "-webkit-":];
	"-webkit-flex" => return "flex";
	"-webkit-box-shadow" => return "box-shadow";
	"-webkit-user-select" or "-moz-user-select" => return "user-select";
	"-webkit-box-decoration-break" => return "box-decoration-break";
	"-webkit-border-radius" => return "border-radius";
	"-webkit-transform" => return "transform";
	"-webkit-transform-style" => return "transform-style";
	"-webkit-backface-visibility" => return "backface-visibility";
	"-webkit-perspective" => return "perspective";
	"-webkit-perspective-origin" => return "perspective-origin";
	"-webkit-clip-path" => return "clip-path";
	"-webkit-filter" => return "filter";
	"-webkit-backdrop-filter" => return "backdrop-filter";
	"-webkit-shape-outside" => return "shape-outside";
	"-webkit-mask" => return "mask";
	"-webkit-mask-image" => return "mask-image";
	"-webkit-mask-repeat" => return "mask-repeat";
	"-webkit-mask-position" => return "mask-position";
	"-webkit-mask-size" => return "mask-size";
	"-webkit-mask-origin" => return "mask-origin";
	"-webkit-mask-clip" => return "mask-clip";
	"-webkit-mask-composite" => return "mask-composite";
	}
	# (scroll-margin and scroll-padding have the logical sides margin has)
	if(prefix(nm, "scroll-margin-") || prefix(nm, "scroll-padding-")) {
		a := alias(nm[7:]);
		if(a != nm[7:])
			return "scroll-" + a;
	}
	return nm;
}

# a logical property's physical name in a vertical writing mode
# (Logical 1 §4): the block axis across, the inline axis down (up in
# sideways-lr), each reversed as the mode and direction say
valias(nm: string): string
{
	case nm {
	"overflow-inline" =>	return "overflow-y";
	"overflow-block" =>	return "overflow-x";
	"inline-size" =>	return "height";
	"block-size" =>	return "width";
	"min-inline-size" =>	return "min-height";
	"min-block-size" =>	return "min-width";
	"max-inline-size" =>	return "max-height";
	"max-block-size" =>	return "max-width";
	"contain-intrinsic-inline-size" =>	return "contain-intrinsic-height";	# (contain-intrinsic-size-logical-002)
	"contain-intrinsic-block-size" =>	return "contain-intrinsic-width";
	}
	(bs, be) := ("right", "left");
	if(aliaswm == WMvlr || aliaswm == WMslr)
		(bs, be) = ("left", "right");
	(is, ie) := ("top", "bottom");
	if((aliaswm == WMslr) != aliasrtl)
		(is, ie) = ("bottom", "top");
	if(len nm > 14 && prefix(nm, "border-") && suffix(nm, "-radius")) {	# (not border-radius: scroll-buttons-disabled-vertical-ltr)
		c := nm[7:len nm - 7];
		b, i: string;
		case c {
		"start-start" =>	(b, i) = (bs, is);
		"start-end" =>	(b, i) = (bs, ie);
		"end-start" =>	(b, i) = (be, is);
		"end-end" =>	(b, i) = (be, ie);
		* =>	return nil;
		}
		return "border-" + i + "-" + b + "-radius";
	}
	bases := array[] of {"margin", "padding", "border", "inset"};
	poss := array[] of {"block-start", "block-end", "inline-start", "inline-end"};
	sides := array[] of {bs, be, is, ie};
	for(k := 0; k < len bases; k++) {
		if(!prefix(nm, bases[k] + "-"))
			continue;
		rest := nm[len bases[k] + 1:];
		for(j := 0; j < len poss; j++) {
			if(!prefix(rest, poss[j]))
				continue;
			tail := rest[len poss[j]:];
			if(tail != nil && tail[0] != '-')
				continue;
			if(bases[k] == "inset")
				return sides[j] + tail;
			return bases[k] + "-" + sides[j] + tail;
		}
	}
	return nil;
}

shorthand(nm: string): list of string
{
	if(prefix(nm, "corner")) {
		(cl, shape) := cornershorthand(nm);
		r: list of string;
		for(; cl != nil; cl = tl cl) {
			r = "corner-" + hd cl + "-shape" :: r;
			if(!shape)
				r = "border-" + hd cl + "-radius" :: r;
		}
		return r;
	}
	case nm {
	"margin" => return list of {"margin-top", "margin-right", "margin-bottom", "margin-left"};
	"padding" => return list of {"padding-top", "padding-right", "padding-bottom", "padding-left"};
	"inset" => return list of {"top", "right", "bottom", "left"};
	"margin-block" => return list of {"margin-block-start", "margin-block-end"};
	"margin-inline" => return list of {"margin-inline-start", "margin-inline-end"};
	"padding-block" => return list of {"padding-block-start", "padding-block-end"};
	"padding-inline" => return list of {"padding-inline-start", "padding-inline-end"};
	"inset-block" => return list of {"inset-block-start", "inset-block-end"};
	"inset-inline" => return list of {"inset-inline-start", "inset-inline-end"};
	"border-width" => return list of {"border-top-width", "border-right-width", "border-bottom-width", "border-left-width"};
	"border-style" => return list of {"border-top-style", "border-right-style", "border-bottom-style", "border-left-style"};
	"border-color" => return list of {"border-top-color", "border-right-color", "border-bottom-color", "border-left-color"};
	"border-block-width" => return list of {"border-block-start-width", "border-block-end-width"};
	"border-inline-width" => return list of {"border-inline-start-width", "border-inline-end-width"};
	"border-block-style" => return list of {"border-block-start-style", "border-block-end-style"};
	"border-inline-style" => return list of {"border-inline-start-style", "border-inline-end-style"};
	"border-block-color" => return list of {"border-block-start-color", "border-block-end-color"};
	"border-inline-color" => return list of {"border-inline-start-color", "border-inline-end-color"};
	"size" => return list of {"width", "height"};
	"min-size" => return list of {"min-width", "min-height"};
	"max-size" => return list of {"max-width", "max-height"};
	"border-top-radius" => return list of {"border-top-left-radius", "border-top-right-radius"};
	"border-right-radius" => return list of {"border-top-right-radius", "border-bottom-right-radius"};
	"border-bottom-radius" => return list of {"border-bottom-left-radius", "border-bottom-right-radius"};
	"border-left-radius" => return list of {"border-top-left-radius", "border-bottom-left-radius"};
	"border-block-start-radius" => return list of {"border-start-start-radius", "border-start-end-radius"};
	"border-block-end-radius" => return list of {"border-end-start-radius", "border-end-end-radius"};
	"border-inline-start-radius" => return list of {"border-start-start-radius", "border-end-start-radius"};
	"border-inline-end-radius" => return list of {"border-start-end-radius", "border-end-end-radius"};
	"border-radius" => return list of {"border-top-left-radius", "border-top-right-radius", "border-bottom-right-radius", "border-bottom-left-radius"};
	"border" => return list of {"border-top-width", "border-right-width", "border-bottom-width", "border-left-width",
		"border-top-style", "border-right-style", "border-bottom-style", "border-left-style",
		"border-top-color", "border-right-color", "border-bottom-color", "border-left-color", "border-image-source"};
	"border-top" => return list of {"border-top-width", "border-top-style", "border-top-color"};
	"border-right" => return list of {"border-right-width", "border-right-style", "border-right-color"};
	"border-bottom" => return list of {"border-bottom-width", "border-bottom-style", "border-bottom-color"};
	"border-left" => return list of {"border-left-width", "border-left-style", "border-left-color"};
	"border-block" => return list of {"border-block-start-width", "border-block-end-width", "border-block-start-style", "border-block-end-style", "border-block-start-color", "border-block-end-color"};
	"border-inline" => return list of {"border-inline-start-width", "border-inline-end-width", "border-inline-start-style", "border-inline-end-style", "border-inline-start-color", "border-inline-end-color"};
	"outline" => return list of {"outline-width", "outline-style", "outline-color"};
	"rule" or "column-rule" or "row-rule" or "rule-width" or "rule-style" or "rule-color" or "rule-break" or "rule-visibility-items" or
	"rule-inset" or "column-rule-inset" or "row-rule-inset" or
	"rule-inset-start" or "column-rule-inset-start" or "row-rule-inset-start" or
	"rule-inset-end" or "column-rule-inset-end" or "row-rule-inset-end" or
	"rule-inset-cap" or "column-rule-inset-cap" or "row-rule-inset-cap" or
	"rule-inset-junction" or "column-rule-inset-junction" or "row-rule-inset-junction" =>
		return ruleshort(nm);
	"background" => return list of {"background-color", "background-image", "background-repeat",
		"background-position", "background-size", "background-attachment", "background-origin", "background-clip"};
	"font" => return list of {"font-style", "font-variant", "font-weight", "font-stretch", "font-size", "line-height", "font-family"};
	"flex" => return list of {"flex-grow", "flex-shrink", "flex-basis"};
	"flex-flow" => return list of {"flex-direction", "flex-wrap"};
	"gap" or "grid-gap" => return list of {"row-gap", "column-gap"};
	"place-items" => return list of {"align-items", "justify-items"};
	"place-content" => return list of {"align-content", "justify-content"};
	"place-self" => return list of {"align-self", "justify-self"};
	"overflow" => return list of {"overflow-x", "overflow-y"};
	"list-style" => return list of {"list-style-type", "list-style-position", "list-style-image"};
	"text-decoration" => return list of {"text-decoration-line", "text-decoration-style", "text-decoration-color", "text-decoration-thickness"};
	"columns" => return list of {"column-width", "column-count", "column-height"};
	"grid-row" => return list of {"grid-row-start", "grid-row-end"};
	"grid-column" => return list of {"grid-column-start", "grid-column-end"};
	"grid-area" => return list of {"grid-row-start", "grid-column-start", "grid-row-end", "grid-column-end"};
	"grid-template" => return list of {"grid-template-rows", "grid-template-columns", "grid-template-areas"};
	"grid" => return list of {"grid-template-rows", "grid-template-columns", "grid-template-areas", "grid-auto-flow", "grid-auto-rows", "grid-auto-columns"};
	"all" =>
		r: list of string;
		for(i := len allprops - 1; i >= 0; i--)
			r = allprops[i] :: r;
		return r;
	"border-image" => return list of {"border-image-source", "border-image-slice", "border-image-width", "border-image-outset", "border-image-repeat"};
	"mask" => return list of {"mask-image", "mask-repeat", "mask-position", "mask-size", "mask-origin", "mask-clip", "mask-mode", "mask-composite"};
	"container" => return list of {"container-name", "container-type"};
	"scroll-timeline" => return list of {"scroll-timeline-name", "scroll-timeline-axis"};
	"view-timeline" => return list of {"view-timeline-name", "view-timeline-axis", "view-timeline-inset"};
	"interest-delay" => return list of {"interest-delay-start", "interest-delay-end"};
	"scroll-margin" => return list of {"scroll-margin-top", "scroll-margin-right", "scroll-margin-bottom", "scroll-margin-left"};
	"scroll-padding" => return list of {"scroll-padding-top", "scroll-padding-right", "scroll-padding-bottom", "scroll-padding-left"};
	"scroll-margin-block" => return list of {"scroll-margin-block-start", "scroll-margin-block-end"};
	"scroll-margin-inline" => return list of {"scroll-margin-inline-start", "scroll-margin-inline-end"};
	"scroll-padding-block" => return list of {"scroll-padding-block-start", "scroll-padding-block-end"};
	"scroll-padding-inline" => return list of {"scroll-padding-inline-start", "scroll-padding-inline-end"};
	"text-box" => return list of {"text-box-trim", "text-box-edge"};
	"position-try" => return list of {"position-try-order", "position-try-fallbacks"};
	"text-emphasis" => return list of {"text-emphasis-style", "text-emphasis-color"};
	"offset" => return list of {"offset-position", "offset-path", "offset-distance", "offset-rotate", "offset-anchor"};
	"transition" or "animation" =>
		return "-x-ignored" :: nil;
	}
	return nil;
}

allprops := array[] of {
	"display", "position", "float", "clear", "box-sizing", "width", "height",
	"min-width", "min-height", "max-width", "max-height", "margin-top", "margin-right",
	"margin-bottom", "margin-left", "padding-top", "padding-right", "padding-bottom",
	"padding-left", "border-top-width", "border-right-width", "border-bottom-width",
	"border-left-width", "border-top-style", "border-right-style", "border-bottom-style",
	"border-left-style", "border-top-color", "border-right-color", "border-bottom-color",
	"border-left-color", "top", "right", "bottom", "left", "z-index", "overflow-x",
	"overflow-y", "visibility", "opacity", "transform", "transform-origin", "translate", "rotate", "scale", "offset-position", "offset-path", "offset-distance", "offset-rotate", "offset-anchor", "transform-box", "transform-style", "backface-visibility", "perspective", "perspective-origin", "color", "background-color", "background-image",
	"mask-image", "mask-type", "object-view-box", "object-fit", "object-position", "filter", "backdrop-filter", "isolation", "mix-blend-mode", "clip-path", "shape-outside", "shape-margin", "shape-image-threshold", "will-change", "container-type", "container-name",
	"font-family", "font-size", "font-weight", "font-style", "line-height", "text-align",
	"text-indent", "text-transform", "white-space", "text-decoration-line", "vertical-align",
	"letter-spacing", "word-spacing", "font-variant", "text-decoration-style", "text-decoration-color",
	"text-decoration-thickness", "text-decoration-inset", "text-underline-offset", "text-underline-position", "text-decoration-skip-ink", "text-emphasis-style", "text-emphasis-color", "text-emphasis-position",
	"list-style-type", "list-style-position", "list-style-image", "background-repeat", "background-position",
	"background-size", "background-attachment", "background-origin", "background-clip", "background-blend-mode",
	"outline-width", "outline-style", "outline-color", "outline-offset",	# (all: initial takes a focus ring away: text-overflow-ellipsis-editing-input)
	# the rest of what copyprop knows but direction and unicode-bidi,
	# which all is not for (Cascade 4 3.2): a button's all: unset left
	# its radius, shadow and cursor
	"-webkit-box-align", "-webkit-box-pack", "-webkit-box-orient", "line-clamp", "-webkit-line-clamp",
	"continue", "aspect-ratio", "corner-top-left-shape", "corner-top-right-shape", "corner-bottom-right-shape",
	"corner-bottom-left-shape", "border-top-left-radius", "border-top-right-radius", "border-bottom-right-radius",
	"border-bottom-left-radius", "contain", "word-space-transform", "hyphens", "hyphenate-character",
	"hyphenate-limit-chars", "text-justify", "hanging-punctuation", "text-autospace", "text-spacing-trim",
	"text-wrap-style", "text-fit", "clip", "margin-trim", "field-sizing", "contain-intrinsic-width",
	"contain-intrinsic-height", "border-shape", "scroll-timeline-name", "scroll-timeline-axis", "view-timeline-name",
	"view-timeline-axis", "view-timeline-inset", "animation-range", "timeline-scope", "mask-repeat",
	"mask-position", "mask-size", "mask-origin", "mask-clip", "mask-mode", "mask-composite", "box-shadow",
	"text-shadow", "border-image-source", "border-image-slice", "border-image-width", "border-image-outset",
	"border-image-repeat", "font-stretch", "font-size-adjust", "font-synthesis-weight", "font-synthesis-style",
	"font-synthesis-small-caps", "font-synthesis-position",
	"text-align-last", "text-group-align", "font-kerning", "font-optical-sizing", "math-style", "math-shift",
	"font-feature-settings", "font-language-override", "font-palette", "font-variation-settings",
	"white-space-trim", "word-break", "line-break", "overflow-wrap", "wrap-inside",
	"box-decoration-break", "break-inside", "break-before", "page", "break-after", "orphans", "widows",
	"text-overflow", "overflow-clip-margin", "writing-mode", "text-orientation", "text-combine-upright",
	"ruby-position", "initial-letter", "text-box-trim", "text-box-edge", "interpolate-size", "interest-delay-start",
	"interest-delay-end", "ruby-align", "ruby-overhang", "text-decoration-skip-spaces", "tab-size",
	"content", "quotes", "counter-reset", "counter-increment", "counter-set", "flex-direction", "flex-wrap",
	"flex-grow", "flex-shrink", "flex-basis", "order", "justify-content", "align-items", "align-self",
	"align-content", "justify-items", "justify-self", "row-gap", "column-gap", "grid-template-columns",
	"grid-template-rows", "grid-template-areas", "grid-auto-columns", "grid-auto-rows", "grid-auto-flow",
	"grid-lanes-direction", "grid-lanes-pack", "fit-tolerance", "flow-tolerance", "grid-row-start",
	"grid-row-end", "grid-column-start", "grid-column-end", "table-layout", "border-collapse", "border-spacing",
	"caption-side", "empty-cells", "column-count", "column-fill", "column-span", "column-width", "column-height",
	"column-wrap", "column-rule-width", "row-rule-width", "column-rule-style", "row-rule-style", "column-rule-color",
	"row-rule-color", "column-rule-break", "row-rule-break", "column-rule-visibility-items", "row-rule-visibility-items",
	"column-rule-inset-cap-start", "column-rule-inset-cap-end", "column-rule-inset-junction-start",
	"column-rule-inset-junction-end", "row-rule-inset-cap-start", "row-rule-inset-cap-end", "row-rule-inset-junction-start",
	"row-rule-inset-junction-end", "rule-overlap", "image-orientation", "image-rendering", "cursor",
	"pointer-events", "user-select", "appearance", "scroll-marker-group", "overflow-anchor", "scroll-target-group",
	"anchor-name", "anchor-scope", "position-anchor", "position-area", "position-visibility", "position-try-order",
	"position-try-fallbacks", "scroll-snap-type", "content-visibility", "scroll-snap-align", "scroll-snap-stop", "scroll-initial-target", "scroll-margin-top",
	"scroll-margin-right", "scroll-margin-bottom", "scroll-margin-left", "scroll-padding-top", "scroll-padding-right",
	"scroll-padding-bottom", "scroll-padding-left", "accent-color", "caret-color", "caret-shape", "scrollbar-color",
	"scrollbar-width", "-webkit-text-fill-color", "fill", "stroke",
};

# whether element n is replaced, its picture its contents
hasreplaced(d: ref Doc, n: int): int
{
	if(d == nil || n <= 0)
		return 0;
	nd := d.nodes[n];
	if(nd.ns == Dom->SVG)
		return nd.name == "svg";
	case nd.name {
	"img" or "canvas" or "video" or "iframe" or "embed" or "object" or "input" or "select" or "textarea" =>
		return 1;
	}
	return 0;
}

# a copy of the timelines st names, to change; and st given them
tldefof(st: ref St): ref Tldef
{
	if(st.tline != nil)
		return ref *st.tline;
	return ref Tldef(nil, nil, nil, nil, nil, nil, nil);
}

settldef(st: ref St, t: ref Tldef)
{
	if(t.sname == nil && t.saxis == nil && t.vname == nil && t.vaxis == nil && t.vinset == nil && t.scope == nil && t.arange == nil)
		t = nil;
	st.tline = t;
}

tunder0(): ref Tunder
{
	return ref Tunder(kw(Lauto), 0, SKauto, SSstart|SSend, "", 0, Ccurrent, EPauto);
}

# a copy of st's text-underline-* and text-emphasis-*, to change
tunderof(st: ref St): ref Tunder
{
	if(st.tu != nil)
		return ref *st.tu;
	return tunder0();
}

tdecoof(st: ref St): ref Tdeco
{
	if(st.td != nil)
		return st.td;
	return ref Tdeco(kw(Lauto), nil);
}

# a keyword of these: (it is one, its bits, which others it excludes)
undervalue(nm, k: string): (int, int, int)
{
	case nm {
	"text-underline-position" =>
		case k {
		"auto" =>	return (1, 0, 3);
		"under" =>	return (1, UPunder, 1);
		"from-font" =>	return (1, UPfromfont, 1);
		"left" =>	return (1, UPleft, 2);
		"right" =>	return (1, UPright, 2);
		}
	"text-decoration-skip-ink" =>
		case k {
		"auto" =>	return (1, SKauto, 1);
		"none" =>	return (1, SKnone, 1);
		"all" =>	return (1, SKall, 1);
		}
	"text-decoration-skip-spaces" =>
		case k {
		"none" =>	return (1, 0, 3);
		"all" =>	return (1, SSall, 3);
		"start" =>	return (1, SSstart, 1);
		"end" =>	return (1, SSend, 2);
		}
	"text-emphasis-position" =>
		case k {
		"auto" =>	return (1, EPauto, 3);
		"over" =>	return (1, 0, 1);
		"under" =>	return (1, EPunder, 1);
		"right" =>	return (1, 0, 2);
		"left" =>	return (1, EPleft, 2);
		}
	}
	return (0, 0, 0);
}

# a copy of the box's border-image to change, the initial values
# where it has none (source none, slice 100%, width 1, outset 0, stretch)
bimageof(st: ref St): ref Bimage
{
	if(st.bimage != nil)
		return ref *st.bimage;
	return ref Bimage(nil, array[] of {Len(Lpx, 0.0, 100.0, nil), Len(Lpx, 0.0, 100.0, nil), Len(Lpx, 0.0, 100.0, nil), Len(Lpx, 0.0, 100.0, nil)}, 0,
		array[] of {Len(Lnum, 1.0, 0.0, nil), Len(Lnum, 1.0, 0.0, nil), Len(Lnum, 1.0, 0.0, nil), Len(Lnum, 1.0, 0.0, nil)},
		array[] of {px(0.0), px(0.0), px(0.0), px(0.0)}, BIstretch, BIstretch);
}

# which side the property names: top, right, bottom or left
sideof(nm: string): int
{
	case nm[len nm - 3:] {
	"top" =>	return 0;
	"ght" =>	return 1;
	"tom" =>	return 2;
	}
	return 3;
}

# one to four values, in reverse, to top, right, bottom, left
foursides(vals: list of Len): array of Len
{
	n := len vals;
	if(n < 1 || n > 4)
		return nil;
	a := array[n] of Len;
	for(i := n - 1; i >= 0; i--) {
		a[i] = hd vals;
		vals = tl vals;
	}
	case n {
	1 =>	return array[] of {a[0], a[0], a[0], a[0]};
	2 =>	return array[] of {a[0], a[1], a[0], a[1]};
	3 =>	return array[] of {a[0], a[1], a[2], a[1]};
	}
	return a;
}

birepeat(t: ref Tok): int
{
	if(t.kind != Kident)
		return -1;
	case lower(t.s) {
	"stretch" =>	return BIstretch;
	"repeat" =>	return BIrepeat;
	"round" =>	return BIround;
	"space" =>	return BIspace;
	}
	return -1;
}

# the border-image shorthand: <source> || <slice> [ / <width> | /
# <width>? / <outset> ]? || <repeat>, every longhand it leaves out
# taking its initial value
borderimage(x: array of ref Tok): list of (string, array of ref Tok)
{
	none := array[] of {ref Tok(Kident, "none", 0.0, 0, nil, nil)};
	src := none;
	slice := array[] of {ref Tok(Kpercent, "", 100.0, 0, nil, nil)};
	width := array[] of {ref Tok(Knumber, "", 1.0, 0, nil, nil)};
	outset := array[] of {ref Tok(Knumber, "", 0.0, 0, nil, nil)};
	rep := array[] of {ref Tok(Kident, "stretch", 0.0, 0, nil, nil)};
	gotsrc := 0;
	gotslice := 0;
	gotrep := 0;
	i := 0;
	while(i < len x) {
		t := x[i];
		if(t.kind == Kident && (lower(t.s) == "none" || birepeat(t) >= 0)) {
			if(lower(t.s) == "none") {
				if(gotsrc)
					return nil;
				gotsrc = 1;
				src = none;
				i++;
			} else {
				if(gotrep)
					return nil;
				gotrep = 1;
				j := i + 1;
				if(j < len x && birepeat(x[j]) >= 0)
					j++;
				rep = x[i:j];
				i = j;
			}
			continue;
		}
		if(t.kind == Kurl || t.kind == Kfunction) {
			if(gotsrc)
				return nil;
			gotsrc = 1;
			src = x[i:i+1];
			i++;
			continue;
		}
		if(t.kind == Knumber || t.kind == Kpercent || t.kind == Kident && lower(t.s) == "fill") {
			if(gotslice)
				return nil;
			gotslice = 1;
			j := i;
			while(j < len x && (x[j].kind == Knumber || x[j].kind == Kpercent || x[j].kind == Kident && lower(x[j].s) == "fill"))
				j++;
			slice = x[i:j];
			i = j;
			if(i < len x && x[i].kind == Kdelim && x[i].s == "/") {
				i++;
				j = i;
				while(j < len x && !(x[j].kind == Kdelim && x[j].s == "/") && (x[j].kind == Knumber || x[j].kind == Kpercent || x[j].kind == Kdimension || x[j].kind == Kident && lower(x[j].s) == "auto"))
					j++;
				if(j > i)
					width = x[i:j];
				i = j;
				if(i < len x && x[i].kind == Kdelim && x[i].s == "/") {
					i++;
					j = i;
					while(j < len x && (x[j].kind == Knumber || x[j].kind == Kdimension))
						j++;
					if(j == i)
						return nil;
					outset = x[i:j];
					i = j;
				}
			}
			continue;
		}
		return nil;
	}
	return ("border-image-source", src) :: ("border-image-slice", slice) :: ("border-image-width", width) ::
		("border-image-outset", outset) :: ("border-image-repeat", rep) :: nil;
}

wrapstyle(w: string): int
{
	case w {
	"balance" => return 1;
	"stable" => return 2;
	"pretty" => return 3;
	}
	return 0;
}

autov(): array of ref Tok
{
	return array[] of {ref Tok(Kident, "auto", 0.0, 0, nil, nil)};
}

toarray(l: list of ref Tok): array of ref Tok
{
	a := array[len l] of ref Tok;
	for(k := len a - 1; k >= 0; k--) {
		a[k] = hd l;
		l = tl l;
	}
	return a;
}

# grid-template's longhands and grid's (Grid 2 §7.4, §7.8): rows with
# their areas, rows and columns, or one of them flowing on by itself
gridshort(nm: string, x: array of ref Tok): list of (string, array of ref Tok)
{
	parts := slashes(x);
	if(len parts > 2 || len parts[0] == 0 || len parts == 2 && len parts[1] == 0)
		return nil;
	areas: list of ref Tok;
	for(k := 0; k < len parts[0]; k++)
		if(parts[0][k].kind == Kstring)
			areas = parts[0][k] :: areas;
	if(len parts == 1 && areas == nil) {
		if(ident(x) != "none")
			return nil;
		return ("grid-template-rows", x) :: nil;
	}
	if(nm == "grid" && areas == nil)
		for(p := 0; p < 2; p++) {
			flow := dense := 0;
			rest: list of ref Tok;
			for(k = 0; k < len parts[p]; k++) {
				t := parts[p][k];
				if(t.kind == Kident && lower(t.s) == "auto-flow")
					flow++;
				else if(t.kind == Kident && lower(t.s) == "dense")
					dense++;
				else
					rest = t :: rest;
			}
			if(!flow)
				continue;
			(one, two, other, way) := ("grid-auto-rows", "grid-template-columns", parts[1], "row");
			if(p == 1)
				(one, two, other, way) = ("grid-auto-columns", "grid-template-rows", parts[0], "column");
			if(flow > 1 || dense > 1)
				return nil;
			if(dense)
				way += " dense";
			r := ("grid-auto-flow", css->tokenize(way)) :: (two, other) :: nil;
			if(rest != nil)
				r = (one, toarray(rest)) :: r;
			return r;
		}
	if(areas == nil)
		return ("grid-template-rows", parts[0]) :: ("grid-template-columns", parts[1]) :: nil;
	# each string is a row, auto where no size follows it
	rows: list of ref Tok;
	auto := ref Tok(Kident, "auto", 0.0, 0, nil, nil);
	open := 0;	# (a string whose size has not come)
	for(k = 0; k < len parts[0]; k++) {
		t := parts[0][k];
		case t.kind {
		Kstring =>
			if(open)
				rows = auto :: rows;
			open = 1;
		Kblock =>
			if(open)
				rows = auto :: rows;
			open = 0;
			if(rows != nil && (hd rows).kind == Kblock) {
				# (the names after a row and those before the next are one line's)
				b := hd rows;
				rows = ref Tok(b.kind, b.s, b.n, b.flag, join2(b.kids, join2(css->tokenize(" "), t.kids)), b.raw) :: tl rows;
			} else
				rows = t :: rows;
		* =>
			if(!open)
				return nil;
			rows = t :: rows;
			open = 0;
		}
	}
	if(open)
		rows = auto :: rows;
	r := ("grid-template-areas", toarray(areas)) :: ("grid-template-rows", toarray(rows)) :: nil;
	if(len parts == 2)
		r = ("grid-template-columns", parts[1]) :: r;
	return r;
}

slashes(x: array of ref Tok): array of array of ref Tok
{
	r: list of array of ref Tok;
	st := 0;
	for(k := 0; k <= len x; k++)
		if(k == len x || (x[k].kind == Kdelim && x[k].s == "/")) {
			r = x[st:k] :: r;
			st = k+1;
		}
	a := array[len r] of array of ref Tok;
	for(k = len a - 1; k >= 0; k--) {
		a[k] = hd r;
		r = tl r;
	}
	return a;
}

haslh(r: list of (string, array of ref Tok), nm: string): int
{
	for(; r != nil; r = tl r)
		if((hd r).t0 == nm)
			return 1;
	return 0;
}

# longhands the shorthand did not mention are reset to initial
fill(sub: list of string, r: list of (string, array of ref Tok)): list of (string, array of ref Tok)
{
	init := array[] of {ref Tok(Kident, "initial", 0.0, 0, nil, nil)};
	for(; sub != nil; sub = tl sub)
		if(!haslh(r, hd sub))
			r = (hd sub, init) :: r;
	return r;
}

# 1-4 values: top right bottom left
corners(st: ref St): array of Len
{
	return array[] of {st.rtl, st.rtr, st.rbr, st.rbl};
}

# corner i's vertical radius (0 the top left, clockwise)
cornery(st: ref St, i: int): Len
{
	if(st.ry != nil)
		return st.ry[i];
	return corners(st)[i];
}

# a colour as readsvg reads it
svgcolor(c: int): string
{
	if((c & 255) == 255)
		return sys->sprint("#%.6x", (c >> 8) & 16rFFFFFF);
	return sys->sprint("#%.6x%.2x", (c >> 8) & 16rFFFFFF, c & 255);
}

cornerindex(nm: string): int
{
	case nm {
	"corner-top-left-shape" =>	return 0;
	"corner-top-right-shape" =>	return 1;
	"corner-bottom-right-shape" =>	return 2;
	}
	return 3;
}

setshape(st: ref St, i: int, k: real)
{
	a := st.corner;
	if(a == nil) {
		if(k == 1.0)
			return;
		a = array[] of {1.0, 1.0, 1.0, 1.0};
	}
	st.corner = array[4] of real;
	st.corner[0:] = a;
	st.corner[i] = k;
}

setcorner(st: ref St, i: int, x, y: Len)
{
	if(st.ry != nil || x.kind != y.kind || x.px != y.px || x.pct != y.pct || x.e != y.e) {
		a := st.ry;
		if(a == nil)
			a = corners(st);
		st.ry = array[4] of Len;
		st.ry[0:] = a;	# (another style may share it)
		st.ry[i] = y;
	}
	case i {
	0 =>	st.rtl = x;
	1 =>	st.rtr = x;
	2 =>	st.rbr = x;
	3 =>	st.rbl = x;
	}
}

box(sub: list of string, x: array of ref Tok): list of (string, array of ref Tok)
{
	n := len x;
	if(n < 1 || n > 4)
		return nil;
	idx := array[] of {
		array[] of {0, 0, 0, 0},
		array[] of {0, 1, 0, 1},
		array[] of {0, 1, 2, 1},
		array[] of {0, 1, 2, 3},
	};
	r: list of (string, array of ref Tok);
	for(k := 0; k < 4; k++) {
		j := idx[n-1][k];
		r = (hd sub, x[j:j+1]) :: r;
		sub = tl sub;
	}
	return r;
}

# border-like shorthands: <width> || <style> || <color>
# ---- the rules in gaps (Gaps 1) ----

# a border's width in pixels, -1 if v is none
linewidth(v: array of ref Tok, ctx: ref Ctx): int
{
	x := trim(v);
	if(len x == 1 && x[0].kind == Kident)
		case lower(x[0].s) {
		"thin" =>	return dpx(1);
		"medium" =>	return dpx(3);
		"thick" =>	return dpx(5);
		}
	(ok, l) := length(v, ctx);
	if(ok && l.kind == Lpx && l.px < 0.0 && len x == 1 && x[0].kind == Kfunction)
		l.px = 0.0;	# (what calc() comes to is held to the range)
	if(!ok || l.kind != Lpx || l.pct != 0.0 || l.px < 0.0)
		return -1;
	w := int l.px;
	if(real w > l.px + 0.001)
		w--;	# whole pixels, down, as Chromium snaps a border (subpixel-collapsed-borders-001; int rounds; 25.4mm is 96, border-bottom-width-050)
	if(l.px > 0.0 && w == 0)
		w = 1;	# hairlines are at least a pixel
	return w;
}

# column-rule-X, row-rule-X: the axis (0 columns, 1 rows) and X
ruleprop(nm: string): (int, string)
{
	if(prefix(nm, "column-rule-"))
		return (0, nm[len "column-rule-":]);
	if(prefix(nm, "row-rule-"))
		return (1, nm[len "row-rule-":]);
	return (-1, nil);
}

# the rules of one axis of st, a copy to change (setrules puts it back)
ruledrows(st: ref St): int
{
	return len st.rules > 1 && st.rules[1] != nil && st.rules[1].s != nil;
}

rulecopy(st: ref St, i: int): ref Grule
{
	if(i < len st.rules && st.rules[i] != nil)
		return ref *st.rules[i];
	return ref Grule(nil, nil, nil, RBnormal, RVnormal, nil);
}

setrules(st: ref St, i: int, r: ref Grule)
{
	a := array[2] of ref Grule;
	if(st.rules != nil)
		a[0:] = st.rules;
	a[i] = r;
	st.rules = a;
}

setrule(st: ref St, nm: string, v: array of ref Tok, ctx: ref Ctx): int
{
	(i, p) := ruleprop(nm);
	r := rulecopy(st, i);
	id := "";
	if(len (x := trim(v)) == 1 && x[0].kind == Kident)
		id = lower(x[0].s);
	case p {
	"width" =>
		r.w = rulelist(v, 0, ctx);
		if(r.w == nil)
			return 0;
	"style" =>
		r.s = rulelist(v, 1, ctx);
		if(r.s == nil)
			return 0;
	"color" =>
		r.c = rulelist(v, 2, ctx);
		if(r.c == nil)
			return 0;
		st.colexprs = colxset(st.colexprs, nm, nil);
		if(len r.c == 1 && len r.c[0].v == 1 && r.c[0].v[0] != Ccurrent && x[0].s != "repeat" && hascurrent(v))
			st.colexprs = colxset(st.colexprs, nm, v);
	"break" =>
		case id {
		"none" =>	r.brk = RBnone;
		"normal" =>	r.brk = RBnormal;
		"intersection" =>	r.brk = RBinter;
		* =>	return 0;
		}
	"visibility-items" =>
		case id {
		"all" =>	r.vis = RVall;
		"around" =>	r.vis = RVaround;
		"between" =>	r.vis = RVbetween;
		"normal" =>	r.vis = RVnormal;
		* =>	return 0;
		}
	* =>
		k := insetindex(p);
		if(k < 0)
			return 0;
		l := kw(Lauto);
		if(id != "overlap-join") {
			ok: int;
			(ok, l) = length(v, ctx);
			if(!ok || l.kind != Lpx && l.kind != Lcalc)
				return 0;
		}
		setinset(r, k, l);
	}
	setrules(st, i, r);
	return 1;
}

setinset(r: ref Grule, k: int, l: Len)
{
	a := array[4] of {* => Len(Lpx, 0.0, 0.0, nil)};
	if(r.inset != nil)
		a[0:] = r.inset;
	a[k] = l;
	r.inset = a;
}

insetindex(p: string): int
{
	case p {
	"inset-cap-start" =>	return 0;
	"inset-cap-end" =>	return 1;
	"inset-junction-start" =>	return 2;
	"inset-junction-end" =>	return 3;
	}
	return -1;
}

copyrule(d, s: ref St, nm: string)
{
	(i, p) := ruleprop(nm);
	if(d.rules == nil && s.rules == nil)
		return;
	(r, f) := (rulecopy(d, i), rulecopy(s, i));
	case p {
	"width" =>	r.w = f.w;
	"style" =>	r.s = f.s;
	"color" =>	r.c = f.c;
	"break" =>	r.brk = f.brk;
	"visibility-items" =>	r.vis = f.vis;
	* =>
		if((k := insetindex(p)) < 0)
			return;
		l := Len(Lpx, 0.0, 0.0, nil);
		if(f.inset != nil)
			l = f.inset[k];
		setinset(r, k, l);
	}
	setrules(d, i, r);
}

# a list of widths (kind 0), styles (1) or colours (2), with repeat();
# nil if v is none
rulelist(v: array of ref Tok, kind: int, ctx: ref Ctx): array of ref Rval
{
	l := splitcommas(v);
	r := array[len l] of ref Rval;
	auto := 0;
	for(i := 0; i < len r; i++) {
		x := trim(hd l);
		l = tl l;
		if(len x == 0)
			return nil;
		n := 1;
		vals := x :: nil;
		if(len x == 1 && x[0].kind == Kfunction && x[0].s == "repeat") {
			(n, vals) = ruleargs(x[0]);
			if(n < 0)
				return nil;
			if(n == 0 && auto++)
				return nil;
		}
		a := array[len vals] of int;
		for(j := 0; j < len a; j++) {
			t := trim(hd vals);
			vals = tl vals;
			case kind {
			0 =>
				a[j] = linewidth(t, ctx);
				if(a[j] < 0)
					return nil;
			1 =>
				if(len t != 1 || t[0].kind != Kident || (a[j] = isbstyle(lower(t[0].s))) < 0)
					return nil;
			2 =>
				ok: int;
				(ok, a[j]) = color(t);
				if(!ok)
					return nil;
			}
		}
		r[i] = ref Rval(n, a);
	}
	return r;
}

# repeat(n | auto, value, ...): how many times (0 auto, -1 for what is
# not one) and the values
ruleargs(t: ref Tok): (int, list of array of ref Tok)
{
	l := splitcommas(t.kids);
	if(len l < 2)
		return (-1, nil);
	x := trim(hd l);
	if(len x != 1)
		return (-1, nil);
	if(x[0].kind == Kident && lower(x[0].s) == "auto")
		return (0, tl l);
	if(x[0].kind != Knumber || !(x[0].flag & 1) || x[0].n < 1.0)
		return (-1, nil);
	n := 10000;
	if(x[0].n < real n)
		n = int x[0].n;
	return (n, tl l);
}

# the longhands of a gap rule shorthand
ruleshort(nm: string): list of string
{
	axes := "column-rule" :: "row-rule" :: nil;
	rest := "";
	if(prefix(nm, "rule"))
		rest = nm[4:];
	else if(prefix(nm, "row-rule")) {
		axes = "row-rule" :: nil;
		rest = nm[len "row-rule":];
	} else {
		axes = "column-rule" :: nil;
		rest = nm[len "column-rule":];
	}
	parts: list of string;
	case rest {
	"" =>	parts = list of {"-width", "-style", "-color"};
	"-inset" =>	parts = list of {"-inset-cap-start", "-inset-cap-end", "-inset-junction-start", "-inset-junction-end"};
	"-inset-start" =>	parts = list of {"-inset-cap-start", "-inset-junction-start"};
	"-inset-end" =>	parts = list of {"-inset-cap-end", "-inset-junction-end"};
	"-inset-cap" =>	parts = list of {"-inset-cap-start", "-inset-cap-end"};
	"-inset-junction" =>	parts = list of {"-inset-junction-start", "-inset-junction-end"};
	* =>	parts = rest :: nil;
	}
	r: list of string;
	for(; axes != nil; axes = tl axes)
		for(l := parts; l != nil; l = tl l)
			r = (hd axes + hd l) :: r;
	return r;
}

ruleparts(nm: string, names: list of string, v: array of ref Tok): list of (string, array of ref Tok)
{
	a := array[4] of array of ref Tok;	# by insetindex, or width, style, colour
	x := nows(v);
	if(nm == "rule" || nm == "column-rule" || nm == "row-rule") {
		(a[0], a[1], a[2]) = ruletriple(v);
		if(a[0] == nil)
			return nil;
	} else if(suffix(nm, "-inset") || suffix(nm, "-inset-cap") || suffix(nm, "-inset-junction")) {
		n := len x;
		if(suffix(nm, "-inset"))
			for(k := 0; k < len x; k++)
				if(x[k].kind == Kdelim && x[k].s == "/") {
					n = k;
					break;
				}
		(c, j) := (x[0:n], x[0:n]);
		if(n < len x)
			j = x[n+1:];
		if(len c < 1 || len c > 2 || len j < 1 || len j > 2)
			return nil;
		(a[0], a[1]) = (c[0:1], c[len c - 1:]);
		(a[2], a[3]) = (j[0:1], j[len j - 1:]);
	} else
		a[0] = a[1] = a[2] = a[3] = trim(v);
	r: list of (string, array of ref Tok);
	for(; names != nil; names = tl names) {
		(nil, p) := ruleprop(hd names);
		k := insetindex(p);
		case p {
		"width" =>	k = 0;
		"style" =>	k = 1;
		"color" =>	k = 2;
		* =>
			if(k < 0)
				k = 0;
		}
		r = (hd names, a[k]) :: r;
	}
	return r;
}

# column-rule's list of rules as the lists of its widths, styles and
# colours; nil if it is none
ruletriple(v: array of ref Tok): (array of ref Tok, array of ref Tok, array of ref Tok)
{
	none: array of ref Tok;
	l := splitcommas(v);
	o := array[3] of list of ref Tok;
	comma := ref Tok(Kcomma, ",", 0.0, 0, nil, nil);
	for(first := 1; l != nil; l = tl l) {
		x := nows(hd l);
		if(len x == 0)
			return (none, none, none);
		k: int;
		if(!first)
			for(k = 0; k < 3; k++)
				o[k] = comma :: o[k];
		first = 0;
		if(len x == 1 && x[0].kind == Kfunction && x[0].s == "repeat") {
			(n, vals) := ruleargs(x[0]);
			if(n < 0)
				return (none, none, none);
			cnt := trim(hd splitcommas(x[0].kids));
			args := array[3] of {* => cnt[0] :: nil};
			for(; vals != nil; vals = tl vals) {
				t := onerule(nows(hd vals));
				if(t == nil)
					return (none, none, none);
				for(k = 0; k < 3; k++)
					args[k] = t[k] :: comma :: args[k];
			}
			for(k = 0; k < 3; k++)
				o[k] = ref Tok(Kfunction, "repeat", 0.0, 0, backwards(args[k]), nil) :: o[k];
			continue;
		}
		t := onerule(x);
		if(t == nil)
			return (none, none, none);
		for(k = 0; k < 3; k++)
			o[k] = t[k] :: o[k];
	}
	return (backwards(o[0]), backwards(o[1]), backwards(o[2]));
}

backwards(l: list of ref Tok): array of ref Tok
{
	a := array[len l] of ref Tok;
	for(i := len a - 1; i >= 0; i--) {
		a[i] = hd l;
		l = tl l;
	}
	return a;
}

# <gap-rule>: its width, style and colour
onerule(x: array of ref Tok): array of ref Tok
{
	if(len x == 0 || len x > 3)
		return nil;
	for(i := 0; i < len x; i++)
		if(x[i].kind == Kident && lower(x[i].s) == "auto")
			return nil;
	l := borderparts("w-width" :: "s-style" :: "c-color" :: nil, x);
	if(l == nil)
		return nil;
	r := array[3] of ref Tok;
	for(; l != nil; l = tl l)
		case (hd l).t0 {
		"w-width" =>	r[0] = (hd l).t1[0];
		"s-style" =>	r[1] = (hd l).t1[0];
		* =>	r[2] = (hd l).t1[0];
		}
	return r;
}

# two lists of widths or colours, q of the way from a to b (Gaps 1,
# "Interpolation of list values"): repeated to one length, each part
# about a repeat(auto) by itself; nil where they cannot be
mixrules(a, b: array of ref Tok, q: real): array of ref Tok
{
	(al, aa, at, aok) := rulesplit(a);
	(bl, ba, bt, bok) := rulesplit(b);
	if(!aok || !bok || (aa == nil) != (ba == nil))
		return nil;
	if(aa == nil)
		return rulejoin(mixlists(al, bl, q), nil, nil);
	if(len al != len bl || len at != len bt)
		return nil;
	return rulejoin(mixlists(al, bl, q), mixlists(aa, ba, q), mixlists(at, bt, q));
}

# v's values with its integer repeats written out: before repeat(auto),
# in it and after it
rulesplit(v: array of ref Tok): (array of array of ref Tok, array of array of ref Tok, array of array of ref Tok, int)
{
	part := array[3] of list of array of ref Tok;
	k := 0;
	n := 0;
	for(l := splitcommas(v); l != nil; l = tl l) {
		x := trim(hd l);
		c := 1;
		vals := x :: nil;
		if(len x == 1 && x[0].kind == Kfunction && x[0].s == "repeat") {
			(c, vals) = ruleargs(x[0]);
			if(c < 0 || c == 0 && k != 0)
				return (nil, nil, nil, 0);
			if(c == 0)
				k = 1;
		}
		m := c;
		if(m == 0)
			m = 1;
		for(; m > 0; m--)
			for(vl := vals; vl != nil; vl = tl vl) {
				if(++n > 1000)
					return (nil, nil, nil, 0);
				part[k] = trim(hd vl) :: part[k];
			}
		if(c == 0)
			k = 2;
	}
	r := array[3] of array of array of ref Tok;
	for(i := 0; i < 3; i++) {
		r[i] = array[len part[i]] of array of ref Tok;
		for(j := len r[i] - 1; j >= 0; j--) {
			r[i][j] = hd part[i];
			part[i] = tl part[i];
		}
	}
	if(k == 0)
		r[1] = nil;
	return (r[0], r[1], r[2], 1);
}

mixlists(a, b: array of array of ref Tok, q: real): array of array of ref Tok
{
	if(len a == 0 || len b == 0)
		return nil;
	n := len a;
	while(n % len b != 0 && n < 1000)
		n += len a;
	r := array[n] of array of ref Tok;
	for(i := 0; i < n; i++)
		if(q != Tracksum)
			r[i] = interpolate(a[i % len a], b[i % len b], q);
		else if((r[i] = addlist(a[i % len a], b[i % len b])) == nil)
			r[i] = b[i % len b];
	return r;
}

rulejoin(lead, auto, trail: array of array of ref Tok): array of ref Tok
{
	comma := ref Tok(Kcomma, ",", 0.0, 0, nil, nil);
	o: list of ref Tok;
	for(i := 0; i < len lead; i++) {
		if(o != nil)
			o = comma :: o;
		for(j := 0; j < len lead[i]; j++)
			o = lead[i][j] :: o;
	}
	if(auto != nil) {
		f := ref Tok(Kident, "auto", 0.0, 0, nil, nil) :: nil;
		for(i = 0; i < len auto; i++) {
			f = comma :: f;
			for(j := 0; j < len auto[i]; j++)
				f = auto[i][j] :: f;
		}
		if(o != nil)
			o = comma :: o;
		o = ref Tok(Kfunction, "repeat", 0.0, 0, backwards(f), nil) :: o;
	}
	for(i = 0; i < len trail; i++) {
		if(o != nil)
			o = comma :: o;
		for(j := 0; j < len trail[i]; j++)
			o = trail[i][j] :: o;
	}
	return backwards(o);
}

borderparts(sub: list of string, x: array of ref Tok): list of (string, array of ref Tok)
{
	w, s, c: array of ref Tok;
	for(k := 0; k < len x; k++) {
		t := x[k:k+1];
		if(x[k].kind == Kident && isbstyle(lower(x[k].s)) >= 0 || x[k].kind == Kident && lower(x[k].s) == "auto") {
			if(s != nil)
				return nil;
			s = t;
		} else if(x[k].kind == Kdimension || (x[k].kind == Knumber && x[k].n == 0.0) ||
			  (x[k].kind == Kident && (lower(x[k].s) == "thin" || lower(x[k].s) == "medium" || lower(x[k].s) == "thick")) ||
			  (x[k].kind == Kfunction && (x[k].s == "calc" || x[k].s == "min" || x[k].s == "max" || x[k].s == "clamp" || x[k].s == "round" || x[k].s == "mod" || x[k].s == "rem" || x[k].s == "abs"))) {
			if(w != nil || x[k].kind == Kdimension && x[k].n < 0.0)
				return nil;	# a negative width makes the whole shorthand invalid (border-width-010)
			w = t;
		} else {
			(ok, nil) := color(t);
			if(!ok || c != nil)
				return nil;
			c = t;
		}
	}
	if(w == nil)
		w = array[] of {ref Tok(Kident, "medium", 0.0, 0, nil, nil)};
	if(s == nil)
		s = array[] of {ref Tok(Kident, "none", 0.0, 0, nil, nil)};
	if(c == nil)
		c = array[] of {ref Tok(Kident, "currentcolor", 0.0, 0, nil, nil)};
	r: list of (string, array of ref Tok);
	for(; sub != nil; sub = tl sub) {
		nm := hd sub;
		if(suffix(nm, "-width"))
			r = (nm, w) :: r;
		else if(suffix(nm, "-style"))
			r = (nm, s) :: r;
		else if(nm == "border-image-source")
			r = (nm, array[] of {ref Tok(Kident, "none", 0.0, 0, nil, nil)}) :: r;	# reset, never set (Backgrounds 3 §4.4): a function colour was taken for an image
		else
			r = (nm, c) :: r;
	}
	return r;
}

isbstyle(s: string): int
{
	case s {
	"none" => return Bnone;
	"hidden" => return Bhidden;
	"solid" => return Bsolid;
	"dashed" => return Bdashed;
	"dotted" => return Bdotted;
	"double" => return Bdouble;
	"groove" => return Bgroove;
	"ridge" => return Bridge;
	"inset" => return Binset;
	"outset" => return Boutset;
	}
	return -1;
}

background(v: array of ref Tok): list of (string, array of ref Tok)
{
	layers := splitcommas(v);
	nl := len layers;
	img, rep, pos, size, att, org, clip: list of ref Tok;
	col := array[] of {ref Tok(Kident, "transparent", 0.0, 0, nil, nil)};
	comma := ref Tok(Kcomma, ",", 0.0, 0, nil, nil);
	li := 0;
	colset := 0;
	for(; layers != nil; layers = tl layers) {
		x := nows(hd layers);
		limg, lrep, lpos, lsize, latt: list of ref Tok;
		boxes: list of ref Tok;
		for(k := 0; k < len x; k++) {
			t := x[k];
			if(imagetok(t)) {
				limg = t :: limg;
				continue;
			}
			if(t.kind == Kident) {
				case lower(t.s) {
				"none" =>
					limg = t :: limg;
					continue;
				"repeat" or "no-repeat" or "repeat-x" or "repeat-y" or "space" or "round" =>
					lrep = t :: lrep;
					continue;
				"scroll" or "fixed" or "local" =>
					latt = t :: latt;
					continue;
				"border-box" or "padding-box" or "content-box" or "text" or "border-area" =>
					boxes = t :: boxes;
					continue;
				"fill-box" or "stroke-box" or "view-box" =>
					if(!maskboxes)
						return nil;
					boxes = t :: boxes;
					continue;
				"left" or "right" or "top" or "bottom" or "center" =>
					lpos = t :: lpos;
					continue;
				}
			}
			if(t.kind == Kdelim && t.s == "/") {
				# size follows the position
				k++;
				for(; k < len x; k++) {
					u := x[k];
					if(u.kind == Kdimension || u.kind == Kpercent || u.kind == Knumber || u.kind == Kfunction ||
					   (u.kind == Kident && (lower(u.s) == "auto" || lower(u.s) == "cover" || lower(u.s) == "contain")))
						lsize = u :: lsize;
					else
						break;
				}
				k--;
				continue;
			}
			if(t.kind == Kdimension || t.kind == Kpercent || t.kind == Knumber || (t.kind == Kfunction && t.s == "calc")) {
				lpos = t :: lpos;
				continue;
			}
			(ok, nil) := color(x[k:k+1]);
			if(ok && li == nl-1 && !colset) {
				col = x[k:k+1];
				colset = 1;	# a second colour makes the declaration invalid
				continue;
			}
			return nil;
		}
		if(len limg > 1 || len lpos > 4 || len lpos > 2 && (hd rev(lpos)).kind != Kident)
			return nil;	# (three or four values of a position are edges and offsets)
		if(li > 0) {
			img = comma :: img;
			rep = comma :: rep;
			pos = comma :: pos;
			size = comma :: size;
			att = comma :: att;
			org = comma :: org;
			clip = comma :: clip;
		}
		img = joinl(limg, "none", img);
		rep = joinl(lrep, "repeat", rep);
		pos = joinl(lpos, "0%", pos);
		size = joinl(lsize, "auto", size);
		att = joinl(latt, "scroll", att);
		bl := rev(boxes);
		if(bl == nil) {
			org = ref Tok(Kident, "padding-box", 0.0, 0, nil, nil) :: org;
			clip = ref Tok(Kident, "border-box", 0.0, 0, nil, nil) :: clip;
		} else if((ba := onlyof(bl, "border-area")) != nil) {
			# (border-area with text is one value: background-computed)
			if((bx := neither(bl, "border-area", "text")) != nil)
				org = bx :: org;
			else
				org = ref Tok(Kident, "border-box", 0.0, 0, nil, nil) :: org;
			clip = ba :: clip;
			if((bx = onlyof(bl, "text")) != nil)
				clip = bx :: ref Tok(Kws, " ", 0.0, 0, nil, nil) :: clip;
		} else {
			org = hd bl :: org;
			if(tl bl != nil)
				clip = hd tl bl :: clip;
			else
				clip = hd bl :: clip;
		}
		li++;
	}
	# the lists were built backwards; toarray turns them round
	return ("background-color", col) :: ("background-image", toarray(img)) ::
		("background-repeat", toarray(rep)) :: ("background-position", toarray(pos)) ::
		("background-size", toarray(size)) :: ("background-attachment", toarray(att)) ::
		("background-origin", toarray(org)) :: ("background-clip", toarray(clip)) :: nil;
}

# the word w of l, or the first that is neither a nor b
onlyof(l: list of ref Tok, w: string): ref Tok
{
	for(; l != nil; l = tl l)
		if(lower((hd l).s) == w)
			return hd l;
	return nil;
}

neither(l: list of ref Tok, a, b: string): ref Tok
{
	for(; l != nil; l = tl l)
		if((w := lower((hd l).s)) != a && w != b)
			return hd l;
	return nil;
}

rev(l: list of ref Tok): list of ref Tok
{
	r: list of ref Tok;
	for(; l != nil; l = tl l)
		r = hd l :: r;
	return r;
}

# prepend the layer's tokens (given reversed) to acc, or the default
joinl(l: list of ref Tok, dflt: string, acc: list of ref Tok): list of ref Tok
{
	if(l == nil) {
		if(dflt == "0%")	# a position: both axes, as one value would centre the other
			return ref Tok(Kpercent, nil, 0.0, 0, nil, nil) :: ref Tok(Kws, " ", 0.0, 0, nil, nil) ::
				ref Tok(Kpercent, nil, 0.0, 0, nil, nil) :: acc;
		return ref Tok(Kident, dflt, 0.0, 0, nil, nil) :: acc;
	}
	ws := ref Tok(Kws, " ", 0.0, 0, nil, nil);
	first := 1;
	for(r := rev(l); r != nil; r = tl r) {
		if(!first)
			acc = ws :: acc;
		acc = hd r :: acc;
		first = 0;
	}
	return acc;
}

# whether a calculation has an angle in it
angular(t: ref Tok): int
{
	for(i := 0; i < len t.kids; i++) {
		k := t.kids[i];
		if(k.kind == Kdimension)
			case lower(k.s) {
			"deg" or "rad" or "grad" or "turn" =>
				return 1;
			}
		if(k.kids != nil && angular(k))
			return 1;
	}
	return 0;
}

font(x: array of ref Tok): list of (string, array of ref Tok)
{
	if(len x == 1 && x[0].kind == Kident)
		case lower(x[0].s) {
		"caption" or "icon" or "menu" or "message-box" or "small-caption" or "status-bar" =>
			x = css->tokenize("13.333px sans-serif");
			x = nows(x);
		}
	r: list of (string, array of ref Tok);
	k := 0;
	for(; k < len x; k++) {
		t := x[k];
		if(t.kind == Kident) {
			case lower(t.s) {
			"normal" =>
				continue;
			"italic" or "oblique" =>
				if(lower(t.s) == "oblique" && k+2 < len x && x[k+1].kind == Kdimension)
					case lower(x[k+1].s) {
					"deg" or "rad" or "grad" or "turn" =>
						(aok, a) := angle(x[k+1:k+2], nil);
						a *= 180.0 / Math->Pi;
						if(!aok || a < -90.0 || a > 90.0)
							return nil;
						r = ("font-style", x[k:k+2]) :: r;
						k++;
						continue;
					}
				if(lower(t.s) == "oblique" && k+2 < len x && x[k+1].kind == Kfunction && angular(x[k+1])) {
					r = ("font-style", x[k:k+2]) :: r;
					k++;
					continue;
				}
				r = ("font-style", x[k:k+1]) :: r;
				continue;
			"small-caps" =>
				r = ("font-variant", x[k:k+1]) :: r;
				continue;
			"bold" or "bolder" or "lighter" =>
				r = ("font-weight", x[k:k+1]) :: r;
				continue;
			"ultra-condensed" or "extra-condensed" or "condensed" or "semi-condensed" or
			"semi-expanded" or "expanded" or "extra-expanded" or "ultra-expanded" =>
				r = ("font-stretch", x[k:k+1]) :: r;
				continue;
			}
		}
		# a number is a weight (1 to 1000); a 0 is the size, as a
		# length (font: 0/0 a, the image-replacement idiom: weather.gov's
		# header drew its text over its picture of it, the rule dropped)
		if((t.kind == Knumber && t.n >= 1.0 && t.n <= 1000.0 || t.kind == Kfunction && numtok(t)) && k+1 < len x &&
		   !(x[k+1].kind == Kdelim && x[k+1].s == "/")) {
			r = ("font-weight", x[k:k+1]) :: r;
			continue;
		}
		break;
	}
	# size [/ line-height] family
	if(k >= len x)
		return nil;
	if(x[k].kind == Kident) {
		# a word that is no size: the whole declaration is invalid
		# (font: bold highlighted 100% serif; c71-fwd-parsing-003)
		case lower(x[k].s) {
		"xx-small" or "x-small" or "small" or "medium" or "large" or "x-large" or
		"xx-large" or "xxx-large" or "larger" or "smaller" or "math" =>
			;
		* =>
			return nil;
		}
	}
	r = ("font-size", x[k:k+1]) :: r;
	k++;
	if(k < len x && x[k].kind == Kdelim && x[k].s == "/") {
		if(k+1 >= len x)
			return nil;
		if(x[k+1].kind != Kident && x[k+1].kind != Kfunction && x[k+1].n < 0.0)
			return nil;	# a negative line-height: the whole declaration is invalid (font-146)
		r = ("line-height", x[k+1:k+2]) :: r;
		k += 2;
	}
	if(k >= len x)
		return nil;
	r = ("font-family", x[k:]) :: r;
	return fill(shorthand("font"), r);
}

flex(x: array of ref Tok): list of (string, array of ref Tok)
{
	num := array[] of {ref Tok(Knumber, nil, 1.0, 1, nil, nil)};
	if(len x == 1 && x[0].kind == Kident) {
		case lower(x[0].s) {
		"none" =>
			return ("flex-grow", css->tokenize("0")) :: ("flex-shrink", css->tokenize("0")) :: ("flex-basis", autov()) :: nil;
		"auto" =>
			return ("flex-grow", num) :: ("flex-shrink", num) :: ("flex-basis", autov()) :: nil;
		}
	}
	grow, shrink, basis: array of ref Tok;
	for(k := 0; k < len x; k++) {
		if(numtok(x[k]) && grow == nil)
			grow = x[k:k+1];
		else if(numtok(x[k]) && shrink == nil && grow != nil && basis == nil)
			shrink = x[k:k+1];
		else if(basis == nil && !(x[k].kind == Knumber && x[k].n != 0.0))
			basis = x[k:k+1];
		else
			return nil;
	}
	if(grow == nil)
		grow = num;
	if(shrink == nil)
		shrink = num;
	if(basis == nil)
		basis = array[] of {ref Tok(Kpercent, nil, 0.0, 0, nil, nil)};
	return ("flex-grow", grow) :: ("flex-shrink", shrink) :: ("flex-basis", basis) :: nil;
}

# a number, or a calculation of one: no length or percentage in it
# (flex: calc(infinity) 0 0px, flex-grow-009)
numtok(t: ref Tok): int
{
	if(t.kind == Knumber)
		return 1;
	if(t.kind != Kfunction)
		return 0;
	case lower(t.s) {
	"sin" or "cos" or "tan" =>
		return 1;	# (a number, whatever angle it is of)
	}
	if(ismath(lower(t.s)))
		return nolength(t.kids);
	return 0;
}

nolength(v: array of ref Tok): int
{
	for(i := 0; i < len v; i++) {
		t := v[i];
		case t.kind {
		Kdimension or Kpercent =>
			return 0;
		Kfunction =>
			if(lower(t.s) == "var" || !nolength(t.kids))
				return 0;
		Kident =>
			case lower(t.s) {
			"infinity" or "-infinity" or "nan" or "pi" or "e" =>
				;
			* =>
				return 0;
			}
		}
	}
	return 1;
}

# counter(name [, style]) and counters(name, string [, style]), the
# style a name or symbols() (Lists 3 §4.5): another form drops the
# declaration (content-counter-016)
ctrfnok(t: ref Tok): int
{
	nm := lower(t.s);
	if(nm != "counter" && nm != "counters")
		return 1;
	a := array[len t.kids] of ref Tok;
	n := 0;
	for(i := 0; i < len t.kids; i++)
		if(t.kids[i].kind != Kws)
			a[n++] = t.kids[i];
	want := 1;	# where the style may be
	if(nm == "counters")
		want = 2;
	if(n < 2*want - 1 || a[0].kind != Kident)
		return 0;
	case lower(a[0].s) {
	"inherit" or "initial" or "unset" or "default" or "revert" or "revert-layer" or "none" =>
		return 0;	# not a counter's name (counter-invalid)
	}
	if(nm == "counters" && (a[1].kind != Kcomma || a[2].kind != Kstring))
		return 0;
	i = 2*want - 1;
	if(i == n)
		return 1;
	if(i + 2 != n || a[i].kind != Kcomma)
		return 0;
	sty := a[i+1];
	return sty.kind == Kident || counterstyle(sty) != nil;
}

# a colour longhand's value
setcolour(st: ref St, nm: string, c: int)
{
	case nm {
	"border-top-color" => st.bct = c;
	"border-right-color" => st.bcr = c;
	"border-bottom-color" => st.bcb = c;
	"border-left-color" => st.bcl = c;
	"outline-color" => st.outlinec = c;
	"text-decoration-color" => st.decorationcolor = c;
	"text-emphasis-color" =>
		st.tu = tunderof(st);
		st.tu.ecolor = c;
	"column-rule-color" or "row-rule-color" =>
		(ax, nil) := ruleprop(nm);
		r := rulecopy(st, ax);
		r.c = array[] of {ref Rval(1, array[] of {c})};
		setrules(st, ax, r);
	"accent-color" => st.accent = c;
	"caret-color" => st.caret = c;
	"-webkit-text-fill-color" => st.textfill = c;	# (gradient text: transparent, the background clipped to it)
	}
}

# l with nm's expression v (none if nil)
colxset(l: list of (string, array of ref Tok), nm: string, v: array of ref Tok): list of (string, array of ref Tok)
{
	r: list of (string, array of ref Tok);
	for(; l != nil; l = tl l)
		if((hd l).t0 != nm)
			r = hd l :: r;
	if(v != nil)
		r = (nm, v) :: r;
	return r;
}

colxget(l: list of (string, array of ref Tok), nm: string): array of ref Tok
{
	for(; l != nil; l = tl l)
		if((hd l).t0 == nm)
			return (hd l).t1;
	return nil;
}

# st takes v's colours, the visited state's, each with its own alpha
# (Chromium's: a visited link's colours can show nothing an unvisited
# one's do not)
viscolours(st, v: ref St)
{
	for(i := 0; i < len st.rules; i++) {
		if(st.rules[i] == nil)
			continue;
		r := rulecopy(st, i);
		u := r.c;
		if(u == nil)
			u = array[] of {ref Rval(1, array[] of {Ccurrent})};
		t: array of ref Rval;
		if(i < len v.rules && v.rules[i] != nil)
			t = v.rules[i].c;
		if(t == nil)
			t = array[] of {ref Rval(1, array[] of {Ccurrent})};
		r.c = array[len u] of ref Rval;
		for(j := 0; j < len u; j++) {
			a := array[len u[j].v] of int;
			for(k := 0; k < len a; k++)
				if((a[k] = u[j].v[k]) == Ccurrent)
					a[k] = st.color;
			r.c[j] = ref Rval(u[j].n, a);
		}
		# (a list of them stays the unvisited state's, and one colour
		# made a list currentcolor, as Chromium has it)
		if(len u == 1 && len u[0].v == 1 && u[0].n == 1) {
			c := Ccurrent;
			if(len t == 1 && len t[0].v == 1 && t[0].n == 1)
				c = t[0].v[0];
			if(c == Ccurrent)
				c = v.color;
			r.c[0].v[0] = visalpha(c, r.c[0].v[0]);
		}
		setrules(st, i, r);
	}
	st.color = visalpha(v.color, st.color);
	st.bgcolor = visalpha(v.bgcolor, st.bgcolor);
	st.bct = visalpha(v.bct, st.bct);
	st.bcr = visalpha(v.bcr, st.bcr);
	st.bcb = visalpha(v.bcb, st.bcb);
	st.bcl = visalpha(v.bcl, st.bcl);
	st.outlinec = visalpha(v.outlinec, st.outlinec);
	st.decorationcolor = visalpha(v.decorationcolor, st.decorationcolor);
	st.caret = visalpha(v.caret, st.caret);
	st.textfill = visalpha(v.textfill, st.textfill);
	st.svgfill = v.svgfill;
	st.svgstroke = v.svgstroke;
}

# d's word of how an alignment is safe, and whose start it is, from s
# in St.safe, of justify-items: legacy left, right or center; and given
# as anything but legacy alone, which is its container's when that is
JIlegacy:	con 16r2000;
JIsaid:	con 16r4000;

safeof(d, s: ref St, bit: int)
{
	m := bit | bit << 4 | bit << 8;
	if(bit == 8 << 16)
		m |= JIlegacy | JIsaid;
	d.safe = d.safe & ~m | s.safe & m;
	d.unsafe = d.unsafe & ~bit | s.unsafe & bit;
}

visalpha(vc, uc: int): int
{
	if(vc == Ccurrent || uc == Ccurrent)
		return vc;
	return vc & ~16rFF | uc & 16rFF;
}

# ---- applying a longhand ----

# whether what a calculation comes to is raised to 0 for the property
# (Values 4 §10.12), which a plain negative number is no value of
neverneg(nm: string): int
{
	case nm {
	"width" or "height" or "min-width" or "min-height" or "max-width" or "max-height" or "flex-basis" or
	"flex-grow" or "flex-shrink" or "font-size" or "line-height" or "column-width" or "column-count" or
	"border-spacing" or "-webkit-border-horizontal-spacing" or "-webkit-border-vertical-spacing" or
	"animation-duration" or "transition-duration" or "animation-iteration-count" or
	"outline-width" or "perspective" or "tab-size" or "widows" or "orphans" or "stroke-width" or "aspect-ratio" or
	"font-weight" or "font-stretch" or "stroke-miterlimit" or "font-style" or
	"column-height" or "rx" or "ry" or "r" or "stroke-dasharray" or "contain-intrinsic-width" or "contain-intrinsic-height" or
	"contain-intrinsic-inline-size" or "contain-intrinsic-block-size" or "background-size" or "mask-size" or
	"border-image-width" or "border-image-outset" or "border-image-slice" or "mask-border-width" or "mask-border-outset" or "mask-border-slice" or
	"font-size-adjust" or "text-size-adjust" or "row-gap" or "column-gap" or "shape-margin" or
	"scroll-padding-top" or "scroll-padding-right" or "scroll-padding-bottom" or "scroll-padding-left" or
	"border-top-left-radius" or "border-top-right-radius" or "border-bottom-left-radius" or "border-bottom-right-radius" =>
		return 1;
	}
	return 0;
}

# w, what the calculations in v came to, none below what nm takes
clamped(nm: string, v, w: array of ref Tok, ctx: ref Ctx): array of ref Tok
{
	if(len v != len w)
		return w;
	lo := 0.0;
	if(nm == "column-count" || nm == "widows" || nm == "orphans" || nm == "font-weight")
		lo = 1.0;
	hi := math->Infinity;
	if(nm == "font-weight")
		hi = 1000.0;
	else if(nm == "font-style")
		(lo, hi) = (-90.0, 90.0);
	r := w;
	for(i := 0; i < len w; i++)
		if(v[i].kind == Kfunction) {
			t := w[i];
			case t.kind {
			Knumber or Kdimension or Kpercent =>
				if(t.n >= lo && t.n <= hi || nm == "font-style" && t.s != "deg")
					continue;
				t = ref *t;
				t.raw = nil;
				if(t.n < lo)
					t.n = lo;
				else
					t.n = hi;
			Kfunction =>
				if(!ismath(t.s) || t.s == "anchor-size" || (e := calcexpr(t, ctx)) == nil)
					continue;
				(lin, p, pc) := fold(e);
				if(!lin || !(p <= 0.0 && pc < 0.0 || p < 0.0 && pc <= 0.0))
					continue;
				t = ref Tok(Kdimension, "px", 0.0, 0, nil, nil);
				if(pc != 0.0)
					t = ref Tok(Kpercent, nil, 0.0, 0, nil, nil);
			* =>
				continue;
			}
			if(r == w) {
				r = array[len w] of ref Tok;
				r[0:] = w;
			}
			r[i] = t;
		}
	return r;
}

apply(st: ref St, nm: string, v: array of ref Tok, parent: ref St, ctx: ref Ctx): int
{
	if(v == nil)
		return 0;
	if((w := iswide(v)) != nil) {
		wide(st, nm, w, parent, ctx);
		return 1;
	}
	mixcur = st.color;
	if(nm == "color" && parent != nil)
		mixcur = parent.color;
	case nm {
	"content" or "list-style-image" or "list-style" or "border-image" or "border-image-source" or
	"background-image" or "background" or "mask" or "mask-image" or "mask-border" or "mask-border-source" or "shape-outside" =>
		(ok, x) := pickimages(v, ctx);
		if(!ok)
			return 0;
		v = x;
	}
	if(anymath(v)) {
		w1 := worked(v, ctx);
		if(neverneg(nm))
			w1 = clamped(nm, v, w1, ctx);
		v = wholesof(nm, w1);
	}
	id := ident(v);
	case nm {
	"display" =>
		d := display(nows(v));
		if(d < 0)
			return 0;
		st.display = d;
		st.runin = sawrunin;
		st.ruby = sawruby;
		st.inlineli = sawinlineli;
		st.wbox &= ~WBbox;
		if(id == "-webkit-box" || id == "-webkit-inline-box")
			st.wbox |= WBbox;
	"-webkit-box-align" or "-webkit-box-pack" =>
		k := 0;
		case id {
		"start" =>	k = 1;
		"end" =>	k = 2;
		"center" =>	k = 3;
		"baseline" =>	k = 4;
		"stretch" =>	k = 5;
		"justify" =>	k = 4;
		}
		if(k == 0 || (nm == "-webkit-box-pack") != (id == "justify") && k > 3)
			return 0;
		if(nm == "-webkit-box-pack")
			st.wbox = st.wbox & ~(7 << WBpack) | k << WBpack;
		else
			st.wbox = st.wbox & ~(7 << WBalign) | k << WBalign;
	"-webkit-box-orient" =>
		case id {
		"vertical" or "block-axis" =>	st.wbox |= WBvert;
		"horizontal" or "inline-axis" =>	st.wbox &= ~WBvert;
		* =>	return 0;
		}
	"line-clamp" =>
		for(wl := 0; wl < len v; wl++)	# (-webkit-legacy says how, not what)
			if(v[wl].kind == Kident && lower(v[wl].s) == "-webkit-legacy") {
				w := array[len v] of ref Tok;
				w[0:] = v;
				w[wl] = ref Tok(Kws, " ", 0.0, 0, nil, nil);
				v = w;
			}
		# none, or a count (or auto) and a block-ellipsis, in either
		# order (Overflow 4 §4.1)
		x := nows(v);
		if(len x == 1 && x[0].kind == Kident && lower(x[0].s) == "none") {
			(st.clamp, st.bellipsis) = (0, "\u2026");
			st.wbox = st.wbox & ~WBclampht | WBclamp;
			return 1;
		}
		(nok, nr) := number(v, ctx);
		if(nok) {
			# a count alone, calc() too
			if(nr < 1.0 || nr != real int nr)
				return 0;
			(st.clamp, st.bellipsis) = (int nr, "\u2026");
			st.wbox = st.wbox & ~WBclampht | WBclamp;
			return 1;
		}
		n := 0;
		cset := 0;
		eset := 0;
		be := "\u2026";
		ht := 0;
		for(i := 0; i < len x; i++) {
			t := x[i];
			case t.kind {
			Knumber =>
				r := t.n;
				if(cset || r < 1.0 || r != real int r)
					return 0;
				(n, cset) = (int r, 1);
			Kstring =>
				if(eset)
					return 0;
				(be, eset) = (t.s, 1);
			Kident =>
				case lower(t.s) {
				"auto" =>
					# the count's if there is no number, else the ellipsis's
					hasnum := 0;
					for(j := 0; j < len x; j++)
						if(x[j].kind == Knumber)
							hasnum = 1;
					if(!hasnum && !cset)
						(n, cset) = (-1, 1);
					else if(!ht)
						ht = 1;	# a count and auto: its height too (line-clamp-041)
					else if(!eset)
						(be, eset) = ("\u2026", 1);
					else
						return 0;
				"no-ellipsis" =>
					if(eset)
						return 0;
					(be, eset) = ("", 1);
				* =>
					return 0;
				}
			* =>
				return 0;
			}
		}
		if(!cset && !eset)
			return 0;
		if(!cset)
			n = -1;	# an ellipsis alone: as many lines as fit (line-clamp-balance-009)
		(st.clamp, st.bellipsis) = (n, be);
		st.wbox = st.wbox & ~WBclampht | WBclamp;
		if(ht && n > 0)
			st.wbox |= WBclampht;
	"continue" =>
		# auto or discard (Overflow 4 §4.3); collapse is discard's
		# without a fragmentation context
		case id {
		"auto" =>	st.wbox &= ~(WBdiscard|WBcollapse);
		"collapse" =>	st.wbox = st.wbox & ~WBdiscard | WBcollapse;
		"discard" =>	st.wbox = st.wbox & ~WBcollapse | WBdiscard;
		* =>	return 0;
		}
	"block-ellipsis" =>
		x := nows(v);
		if(len x != 1)
			return 0;
		if(x[0].kind == Kstring)
			st.bellipsis = x[0].s;
		else if(x[0].kind == Kident && lower(x[0].s) == "auto")
			st.bellipsis = "\u2026";
		else if(x[0].kind == Kident && lower(x[0].s) == "no-ellipsis")
			st.bellipsis = "";
		else
			return 0;
	"-webkit-line-clamp" =>
		n := 0;
		if(id == "auto") {
			if(nm != "line-clamp")
				return 0;
			n = -1;	# as many as fit (Overflow 4 §4.1)
		} else if(id != "none") {
			(ok, r) := number(v, ctx);
			if(!ok || r < 1.0 || r != real int r)
				return 0;
			n = int r;
		}
		st.clamp = n;
		st.wbox &= ~(WBclamp|WBclampht);
		if(nm == "line-clamp")
			st.wbox |= WBclamp;
	"position" =>
		case id {
		"static" => st.position = Pstatic;
		"relative" => st.position = Prelative;
		"absolute" => st.position = Pabsolute;
		"fixed" => st.position = Pfixed;
		"sticky" or "-webkit-sticky" => st.position = Psticky;
		* => return 0;
		}
	"float" =>
		st.flog = st.flog & ~1 | (id == "inline-start" || id == "inline-end");
		case id {
		"none" => st.float = Fnone; st.flog &= ~1;
		"left" or "inline-start" => st.float = Fleft;
		"right" or "inline-end" => st.float = Fright;
		* => return 0;
		}
	"clear" =>
		st.flog = st.flog & ~2 | (id == "inline-start" || id == "inline-end") << 1;
		case id {
		"none" => st.clear = Cnone;
		"left" or "inline-start" => st.clear = Cleft;
		"right" or "inline-end" => st.clear = Cright;
		"both" => st.clear = Cboth;
		* => return 0;
		}
	"box-sizing" =>
		case id {
		"border-box" => st.borderbox = 1;
		"content-box" => st.borderbox = 0;
		* => return 0;
		}
	"width" or "height" or "min-width" or "min-height" or "flex-basis" =>
		anchorok = nm != "flex-basis";
		(ok, l) := lenauto(v, ctx);
		anchorok = 0;
		if(!ok && nm == "flex-basis" && id == "content")
			(ok, l) = (1, kw(Lcontent));
		if(!ok && nm == "height" && calcsizeauto(v))
			(ok, l) = (1, kw(Lfit));	# a block's content height, as auto's, but not auto (no quirk fills it)
		if(!ok)
			(ok, l) = calcsize(v, ctx);
		if(l.kind == Lcontent && nm != "flex-basis")
			ok = 0;
		saidsize(st, nm, v, l, ok);
		if(ok && (nm == "min-width" || nm == "min-height") && l.kind == Lcalc && l.e != nil) {
			# a minimum's percentages of an indefinite size are 0: its
			# cancelling ones need no basis (calc-min-width-block-intrinsic-1)
			(lin, p, pc) := fold(l.e);
			if(lin)
				l = Len(Lpx, p, pc, nil);
		}
		if(ok && (nm == "height" || nm == "min-height" || nm == "flex-basis"))
			l = zeropct(v, l);	# (a basis of 0% is a percentage, not 0px: percentage-heights-018)
		if(!ok || l.kind == Lpx && (l.px < 0.0 && l.pct == 0.0 || l.pct < 0.0 && l.px == 0.0))
			return 0;	# a negative length or percentage is invalid (height-089)
		case nm {
		"width" => st.width = tinypct(v, l);
		"height" => st.height = l;
		"min-width" => st.minwidth = l;
		"min-height" => st.minheight = l;
		"flex-basis" => st.basis = l;
		}
	"max-width" or "max-height" =>
		anchorok = 1;
		(ok, l) := lennone(v, ctx);
		anchorok = 0;
		if(!ok)
			(ok, l) = calcsize(v, ctx);
		saidsize(st, nm, v, l, ok);
		if(!ok || l.kind == Lauto || l.kind == Lpx && (l.px < 0.0 && l.pct == 0.0 || l.pct < 0.0 && l.px == 0.0))
			return 0;	# (none negative: max-width-089)
		if(nm == "max-width")
			st.maxwidth = tinypct(v, l);
		else
			st.maxheight = zeropct(v, l);
	"aspect-ratio" =>
		x := nows(v);
		auto := 0;
		if(len x >= 1 && x[0].kind == Kident && lower(x[0].s) == "auto") {
			x = x[1:];
			auto = 1;
		} else if(len x >= 2 && x[len x - 1].kind == Kident && lower(x[len x - 1].s) == "auto") {
			x = x[0:len x - 1];
			auto = 1;
		}
		if(len x == 0) {
			st.aspect = 0.0;
			st.aspectauto = 0;
			st.aspecttext = nil;
			return 1;
		}
		if(x[0].kind != Knumber)
			return 0;
		r := x[0].n;
		if(len x >= 3 && x[1].kind == Kdelim && x[1].s == "/" && x[2].kind == Knumber) {
			if(x[2].n == 0.0)
				r = 0.0;	# a degenerate ratio (0 or infinity) is auto
			else
				r /= x[2].n;
		}
		st.aspect = r;
		st.aspectauto = auto;
		s := sys->sprint("%.6g / ", x[0].n);
		if(len x >= 3)
			s += sys->sprint("%.6g", x[2].n);
		else
			s += "1";
		if(auto)
			s = "auto " + s;
		st.aspecttext = s;
	"margin-top" or "margin-right" or "margin-bottom" or "margin-left" =>
		anchorok = 1;
		(ok, l) := lenauto(v, ctx);
		anchorok = 0;
		if(!ok || (l.kind != Lpx && l.kind != Lauto && l.kind != Lcalc))
			return 0;
		l = tinypct(v, l);
		case nm {
		"margin-top" => st.mt = l;
		"margin-right" => st.mr = l;
		"margin-bottom" => st.mb = l;
		"margin-left" => st.ml = l;
		}
	"padding-top" or "padding-right" or "padding-bottom" or "padding-left" =>
		(ok, l) := length(v, ctx);
		if(!ok || l.kind == Lpx && (l.px < 0.0 && l.pct == 0.0 || l.pct < 0.0 && l.px == 0.0))
			return 0;	# a negative length or percentage is invalid (padding-top-089); a calc() is clamped
		case nm {
		"padding-top" => st.pt = l;
		"padding-right" => st.pr = l;
		"padding-bottom" => st.pb = l;
		"padding-left" => st.pl = l;
		}
	"top" or "right" or "bottom" or "left" =>
		anchorok = 2;
		(ok, l) := lenauto(v, ctx);
		anchorok = 0;
		if(!ok)
			return 0;
		case nm {
		"top" => st.top = l;
		"right" => st.right = l;
		"bottom" => st.bottom = l;
		"left" => st.left = l;
		}
	"border-top-width" or "border-right-width" or "border-bottom-width" or "border-left-width" or
	"outline-width" =>
		w := linewidth(v, ctx);
		if(w < 0)
			return 0;
		case nm {
		"border-top-width" => st.bt = w;
		"border-right-width" => st.br = w;
		"border-bottom-width" => st.bb = w;
		"border-left-width" => st.bl = w;
		"outline-width" => st.outlinew = w;
		}
	"border-top-style" or "border-right-style" or "border-bottom-style" or "border-left-style" or
	"outline-style" =>
		b := isbstyle(id);
		if(nm == "outline-style" && id == "auto")
			b = Bauto;
		if(b < 0)
			return 0;
		case nm {
		"border-top-style" => st.bst = b;
		"border-right-style" => st.bsr = b;
		"border-bottom-style" => st.bsb = b;
		"border-left-style" => st.bsl = b;
		"outline-style" => st.outlines = b;
		}
	"border-top-color" or "border-right-color" or "border-bottom-color" or "border-left-color" or
	"outline-color" or "text-decoration-color" or "text-emphasis-color" or "accent-color" or "caret-color" or
	"-webkit-text-fill-color" =>
		if(nm == "caret-color") {
			carett := "";
			x := nows(v);
			if(len x == 2) {
				# and what a block caret covers (Basic UI 4, 5.2.1)
				if(x[0].kind == Kident && lower(x[0].s) == "auto")
					return 0;
				if(x[1].kind != Kident || lower(x[1].s) != "auto") {
					(ok2, c2) := color(x[1:]);
					if(!ok2)
						return 0;
					carett = string c2;
				}
				if(!color(x[0:1]).t0)
					return 0;
				v = x[0:1];
			} else if(len x == 1 && !(x[0].kind == Kident && lower(x[0].s) == "auto") && !color(v).t0)
				return 0;
			if(len x == 1 && x[0].kind == Kident && lower(x[0].s) == "currentcolor")
				carett = " ";	# (which is not auto)
			st.carett = carett;
		}
		(ok, c) := color(v);
		if(!ok) {
			if(id == "auto" && (nm == "accent-color" || nm == "caret-color" || nm == "outline-color"))
				c = Ccurrent;
			else
				return 0;
			if(nm == "accent-color")
				c = 0;
		}
		setcolour(st, nm, c);
		setexact(st, nm, v);
		st.colexprs = colxset(st.colexprs, nm, nil);
		if(c != Ccurrent && hascurrent(v))
			st.colexprs = colxset(st.colexprs, nm, v);	# currentcolor in a function: resolved with the element's own color, once it is known (currentcolor-005)
	"fill" or "stroke" =>
		# for inline svg, which readsvg draws: kept as it can read it
		x := nows(v);
		after := "";
		if(len x == 2 && x[0].kind == Kurl) {	# (and what to paint with if there is none there)
			if(x[1].kind == Kident && (lower(x[1].s) == "none" || lower(x[1].s) == "currentcolor"))
				after = " " + lower(x[1].s);
			else {
				(ok, c) := color(x[1:]);
				if(!ok)
					return 0;
				if(c == Ccurrent)
					after = " currentcolor";
				else
					after = " " + svgcolor(c);
			}
			x = x[0:1];
		}
		if(len x != 1)
			return 0;
		pv: string;
		if(x[0].kind == Kident && lower(x[0].s) == "none")
			pv = "none";
		else if(x[0].kind == Kident && lower(x[0].s) == "currentcolor")
			pv = "currentcolor";
		else if(x[0].kind == Kurl)
			pv = "url(" + x[0].s + ")" + after;
		else {
			(ok, c) := color(x);
			if(!ok)
				return 0;
			if(c == Ccurrent)
				pv = "currentcolor";
			else
				pv = svgcolor(c);
		}
		if(nm == "fill")
			st.svgfill = pv;
		else
			st.svgstroke = pv;
	"border-image-source" =>
		x := nows(v);
		if(len x != 1)
			return 0;
		bi := bimageof(st);
		if(x[0].kind == Kident && lower(x[0].s) == "none")
			bi.src = nil;
		else if(x[0].kind == Kurl || x[0].kind == Kfunction)
			bi.src = lentoks(x[0:1], ctx)[0];
		else
			return 0;
		st.bimage = bi;
	"border-image-slice" =>
		# [<number> | <percentage>]{1,4} && fill?
		x := nows(v);
		vals: list of Len;
		fl := 0;
		for(k := 0; k < len x; k++) {
			case x[k].kind {
			Kident =>
				if(lower(x[k].s) != "fill" || fl)
					return 0;
				fl = 1;
			Knumber =>
				if(x[k].n < 0.0)
					return 0;
				vals = Len(Lpx, x[k].n, 0.0, nil) :: vals;
			Kpercent =>
				if(x[k].n < 0.0)
					return 0;
				vals = Len(Lpx, 0.0, fmax(x[k].n, 1.0e-12), nil) :: vals;	# (0% is not 0: cssom has it back)
			Kfunction =>
				(ok, l) := length(x[k:k+1], ctx);
				if(!ok || !ismath(x[k].s) || l.kind != Lpx || l.px != 0.0)
					return 0;
				vals = Len(Lpx, 0.0, fmax(l.pct, 1.0e-12), nil) :: vals;
			* =>
				return 0;
			}
		}
		a := foursides(vals);
		if(a == nil)
			return 0;
		bi := bimageof(st);
		bi.slice = a;
		bi.fill = fl;
		st.bimage = bi;
	"border-image-width" =>
		# [<length-percentage> | <number> | auto]{1,4}
		x := nows(v);
		vals: list of Len;
		for(k := 0; k < len x; k++) {
			if(x[k].kind == Kident && lower(x[k].s) == "auto")
				vals = kw(Lauto) :: vals;
			else if(x[k].kind == Knumber) {
				if(x[k].n < 0.0)
					return 0;
				vals = Len(Lnum, x[k].n, 0.0, nil) :: vals;
			} else {
				(ok, l) := length(x[k:k+1], ctx);
				if(ok && l.kind == Lpx && l.px < 0.0 && l.pct == 0.0 && x[k].kind == Kfunction)
					l.px = 0.0;	# (calc() is held to the range)
				if(!ok || l.px < 0.0 && l.pct == 0.0 || l.pct < 0.0 && l.px == 0.0)
					return 0;
				vals = l :: vals;
			}
		}
		a := foursides(vals);
		if(a == nil)
			return 0;
		bi := bimageof(st);
		bi.width = a;
		st.bimage = bi;
	"border-image-outset" =>
		# [<length> | <number>]{1,4}
		x := nows(v);
		vals: list of Len;
		for(k := 0; k < len x; k++) {
			if(x[k].kind == Knumber) {
				if(x[k].n < 0.0)
					return 0;
				vals = Len(Lnum, x[k].n, 0.0, nil) :: vals;
			} else {
				(ok, l) := length(x[k:k+1], ctx);
				if(!ok || l.kind != Lpx || l.pct != 0.0)
					return 0;
				vals = l :: vals;
			}
		}
		a := foursides(vals);
		if(a == nil)
			return 0;
		bi := bimageof(st);
		bi.outset = a;
		st.bimage = bi;
	"border-image-repeat" =>
		x := nows(v);
		if(len x < 1 || len x > 2)
			return 0;
		rx := birepeat(x[0]);
		ry := rx;
		if(len x == 2)
			ry = birepeat(x[1]);
		if(rx < 0 || ry < 0)
			return 0;
		bi := bimageof(st);
		bi.repx = rx;
		bi.repy = ry;
		st.bimage = bi;
	"outline-offset" =>
		if(id == "inset") {
			st.outlineoff = Oinset;
			break;
		}
		(ok, l) := length(v, ctx);
		if(!ok)
			return 0;
		# (to whole pixels as a line's width is: outline-offset-rounding)
		if(l.px > 0.0 && l.px < 1.0)
			st.outlineoff = 1;
		else if(l.px < 0.0 && l.px > -1.0)
			st.outlineoff = -1;
		else if(l.px < 0.0)
			st.outlineoff = -int math->floor(-l.px + 0.001);
		else
			st.outlineoff = int math->floor(l.px + 0.001);
	"corner-top-left-shape" or "corner-top-right-shape" or "corner-bottom-right-shape" or "corner-bottom-left-shape" =>
		x := nows(v);
		if(len x != 1)
			return 0;
		(ok, k) := cornerparam(x[0]);
		if(!ok)
			return 0;
		setshape(st, cornerindex(nm), k);
	"border-top-left-radius" or "border-top-right-radius" or "border-bottom-right-radius" or "border-bottom-left-radius" =>
		x := nows(v);
		if(len x < 1 || len x > 2)
			return 0;
		(ok, l) := length(x[0:1], ctx);
		(ok1, u) := length(x[len x - 1:], ctx);
		if(!ok || !ok1)
			return 0;
		if(l.kind == Lpx && (l.px < 0.0 && l.pct <= 0.0 || l.pct < 0.0 && l.px == 0.0)) {
			if(x[0].kind != Kfunction)
				return 0;
			l = Len(Lpx, 0.0, 0.0, nil);	# (a calculation's is clamped: calc-invalid-range-clamping)
		}
		if(u.kind == Lpx && (u.px < 0.0 && u.pct <= 0.0 || u.pct < 0.0 && u.px == 0.0)) {
			if(x[len x - 1].kind != Kfunction)
				return 0;
			u = Len(Lpx, 0.0, 0.0, nil);
		}
		case nm {
		"border-top-left-radius" => setcorner(st, 0, l, u);
		"border-top-right-radius" => setcorner(st, 1, l, u);
		"border-bottom-right-radius" => setcorner(st, 2, l, u);
		"border-bottom-left-radius" => setcorner(st, 3, l, u);
		}
	"z-index" =>
		if(id == "auto") {
			st.zauto = 1;
			st.z = 0;
		} else {
			(ok, n) := integer(v, ctx);
			if(!ok)
				return 0;
			st.z = n;
			st.zauto = 0;
		}
	"frame-sizing" =>
		# auto | content-width | content-height (Sizing 4 §5.3, responsive
		# iframes; the logical names as the physical in horizontal text)
		x := nows(v);
		if(len x != 1 || x[0].kind != Kident)
			return 0;
		case lower(x[0].s) {
		"auto" => st.framesizing &= ~3;
		"content-width" or "content-inline-size" => st.framesizing = st.framesizing & ~3 | 1;
		"content-height" or "content-block-size" => st.framesizing = st.framesizing & ~3 | 2;
		* => return 0;
		}
	"field-sizing" =>
		# fixed | content (UI 4 §4.6)
		x := nows(v);
		if(len x != 1 || x[0].kind != Kident)
			return 0;
		case lower(x[0].s) {
		"fixed" =>	st.framesizing &= ~4;
		"content" =>	st.framesizing |= 4;
		* =>	return 0;
		}
	"margin-trim" =>
		# none | block | inline | [ block-start || inline-start || block-end || inline-end ] (Box 4 §4)
		x := nows(v);
		t := 0;
		for(k := 0; k < len x; k++) {
			if(x[k].kind != Kident)
				return 0;
			case lower(x[k].s) {
			"none" => t = 0;
			"block" => t |= 3;
			"inline" => t |= 12;
			"block-start" => t |= 1;
			"block-end" => t |= 2;
			"inline-start" => t |= 4;
			"inline-end" => t |= 8;
			* => return 0;
			}
		}
		st.margintrim = t;
	"clip" =>
		# auto | rect(<top>, <right>, <bottom>, <left>), each a length or
		# auto, commas or spaces between (CSS 2.2 §11.1.2)
		if(id == "auto") {
			st.cliprect = nil;
			return 1;
		}
		x := nows(v);
		if(len x != 1 || x[0].kind != Kfunction || x[0].s != "rect")
			return 0;
		a := array[4] of Len;
		k := 0;
		nc := 0;
		args := nows(x[0].kids);
		for(i := 0; i < len args; i++) {
			if(args[i].kind == Kcomma) {
				if(++nc != k || k == 4)	# between every two or none
					return 0;
				continue;
			}
			if(k >= 4 || nc > 0 && nc != k)
				return 0;
			if(args[i].kind == Kident && lower(args[i].s) == "auto")
				a[k] = kw(Lauto);
			else {
				(ok, l) := length(args[i:i+1], ctx);
				if(!ok || l.kind != Lpx || l.pct != 0.0)
					return 0;
				a[k] = l;
			}
			k++;
		}
		if(k != 4)
			return 0;
		st.cliprect = a;
	"hyphens" =>
		case id {
		"none" => st.hyphens = 0;
		"manual" => st.hyphens = 1;
		"auto" => st.hyphens = 2;
		* => return 0;
		}
	"text-fit" =>
		# none | [ grow | shrink ] [ consistent | per-line | per-line-all ]? <percentage>? (Text 4 §9.4)
		fx := nows(v);
		(mode, method, lim) := (-1, -1, 0.0);
		for(k := 0; k < len fx; k++) {
			if(fx[k].kind == Kpercent && k == len fx - 1 && mode > 0 && fx[k].n > 0.0) {
				lim = fx[k].n / 100.0;
				continue;
			}
			if(fx[k].kind != Kident)
				return 0;
			case lower(fx[k].s) {
			"none" =>
				if(len fx != 1)
					return 0;
				mode = 0;
			"grow" or "shrink" =>
				if(mode >= 0 || k != 0)
					return 0;
				mode = 1;
				if(lower(fx[k].s) == "shrink")
					mode = 2;
			"consistent" or "per-line" or "per-line-all" =>
				if(mode <= 0 || method >= 0)
					return 0;
				case lower(fx[k].s) {
				"consistent" => method = 0;
				"per-line" => method = 1;
				* => method = 2;
				}
			* =>
				return 0;
			}
		}
		if(mode < 0)
			return 0;
		if(method < 0)
			method = 0;
		(st.fitmode, st.fitmethod, st.fitlimit) = (mode, method, lim);
	"text-wrap-style" =>
		# auto | balance | stable | pretty (Text 4 §6.3)
		wx := nows(v);
		if(len wx != 1 || wx[0].kind != Kident)
			return 0;
		w := lower(wx[0].s);
		if(w != "auto" && w != "balance" && w != "stable" && w != "pretty")
			return 0;
		st.textwrap = wrapstyle(w);
	"text-autospace" =>
		# normal | auto | no-autospace | [ ideograph-alpha || ideograph-numeric ] (Text 4 §8.3)
		ax := nows(v);
		if(len ax == 0)
			return 0;
		for(k := 0; k < len ax; k++) {
			if(ax[k].kind != Kident)
				return 0;
			case lower(ax[k].s) {
			"normal" or "auto" or "ideograph-alpha" or "ideograph-numeric" or "punctuation" => st.textautospace = 0;
			"no-autospace" => st.textautospace = 1;
			* => return 0;
			}
		}
	"text-spacing-trim" =>
		tx := nows(v);
		if(len tx != 1 || tx[0].kind != Kident)
			return 0;
		case lower(tx[0].s) {
		"normal" or "auto" => st.trimspace = 0;
		"space-all" => st.trimspace = 1;
		"space-first" => st.trimspace = 2;
		"trim-start" => st.trimspace = 3;
		"trim-both" => st.trimspace = 4;
		"trim-all" => st.trimspace = 5;
		* => return 0;
		}
	"hanging-punctuation" =>
		# none | [ first || [ force-end | allow-end ] || last ] (Text 3 §5.3)
		hx := nows(v);
		hp := 0;
		for(k := 0; k < len hx; k++) {
			if(hx[k].kind != Kident)
				return 0;
			case lower(hx[k].s) {
			"none" =>
				if(len hx != 1)
					return 0;
			"first" => hp |= 1;
			"last" => hp |= 2;
			"force-end" => hp |= 4;
			"allow-end" => hp |= 8;
			* => return 0;
			}
		}
		if((hp & 12) == 12)
			return 0;
		st.hangpunct = hp;
	"text-justify" =>
		case id {
		"auto" => st.textjustify = 0;
		"none" => st.textjustify = 1;
		"inter-word" => st.textjustify = 2;
		"inter-character" or "distribute" => st.textjustify = 3;
		* => return 0;
		}
	"hyphenate-limit-chars" =>
		# [ auto | <integer> ]{1,3}: the third as the second, the second auto (Text 4 §6.4)
		lx := nows(v);
		if(len lx < 1 || len lx > 3)
			return 0;
		lim := array[3] of {* => 0};
		for(k := 0; k < len lx; k++) {
			if(lx[k].kind == Kident && lower(lx[k].s) == "auto")
				continue;
			(ok, n) := number(lx[k :k+1], ctx);
			if(!ok || n < 1.0 || n != real int n)
				return 0;
			lim[k] = int n;
		}
		if(len lx == 2)
			lim[2] = lim[1];
		if(lim[0] == 0 && lim[1] == 0 && lim[2] == 0)
			lim = nil;
		st.hyphlim = lim;
	"hyphenate-character" =>
		hx := nows(v);
		if(id == "auto")
			st.hyphenchar = "\u2010";	# the hyphen, or hyphen-minus where the font has none (hyphenate())
		else if(len hx == 1 && hx[0].kind == Kstring)
			st.hyphenchar = hx[0].s;
		else
			return 0;
	"word-space-transform" =>
		# none | [ space | ideographic-space ] && auto-phrase? (Text 4 §8.3)
		x := nows(v);
		t := 0;
		for(k := 0; k < len x; k++) {
			if(x[k].kind != Kident)
				return 0;
			case lower(x[k].s) {
			"none" => t = 0;
			"space" => t = 1;
			"ideographic-space" => t = 2;
			"auto-phrase" => ;
			* => return 0;
			}
		}
		st.wst = t;
	"contain-intrinsic-size" or "contain-intrinsic-width" or "contain-intrinsic-height" or
	"contain-intrinsic-inline-size" or "contain-intrinsic-block-size" =>
		# one or two of: none | <length> | auto <length> (Sizing 4 §5.1;
		# the last remembered size of auto is not kept, so the length stands)
		x := nows(v);
		a := kw(Lnone);
		bv := kw(Lnone);
		(got, au) := (0, 0);
		for(k := 0; k < len x; k++) {
			l := kw(Lnone);
			if(!(x[k].kind == Kident && lower(x[k].s) == "none")) {
				if(x[k].kind == Kident && lower(x[k].s) == "auto") {
					k++;
					if(k >= len x)
						return 0;
					au |= 1 << got;
				}
				if(!(x[k].kind == Kident && lower(x[k].s) == "none")) {
					(ok, ll) := length(x[k:k+1], ctx);
					if(!ok || ll.kind != Lpx || ll.pct != 0.0 || ll.px < 0.0)
						return 0;
					l = ll;
				}
			}
			if(got == 0)
				a = l;
			else if(got == 1)
				bv = l;
			else
				return 0;
			got++;
		}
		if(got == 0 || got == 2 && nm != "contain-intrinsic-size")
			return 0;
		if(got == 1) {
			bv = a;
			au |= au << 1;
		}
		case nm {
		"contain-intrinsic-size" =>
			st.cisauto = au & 3;
			sawcisauto |= st.cisauto;
			st.cisw = a;
			st.cish = bv;
		"contain-intrinsic-width" or "contain-intrinsic-inline-size" =>
			st.cisauto = st.cisauto & 2 | au & 1;
			sawcisauto |= au;
			st.cisw = a;
		"contain-intrinsic-height" or "contain-intrinsic-block-size" =>
			st.cisauto = st.cisauto & 1 | (au & 1) << 1;
			sawcisauto |= au;
			st.cish = a;
		}
	"contain" =>
		c := 0;
		cv := nows(v);
		for(k := 0; k < len cv; k++) {
			if(cv[k].kind != Css->Kident)
				return 0;
			case lower(cv[k].s) {
			"none" => ;
			"strict" => c |= CTpaint|CTlayout|CTsize|CTstyle;
			"content" => c |= CTpaint|CTlayout|CTstyle;
			"paint" => c |= CTpaint;
			"layout" => c |= CTlayout;
			"size" => c |= CTsize;
			"inline-size" => c |= CTinlinesize;
			"style" => c |= CTstyle;
			* => return 0;
			}
		}
		st.contain = c;
	"overflow-x" or "overflow-y" =>
		o: int;
		case id {
		"visible" => o = Ovisible;
		"hidden" => o = Ohidden;
		"clip" => o = Oclip;
		"scroll" => o = Oscroll;
		"auto" or "overlay" => o = Oauto;
		* => return 0;
		}
		if(nm == "overflow-x")
			st.overflowx = o;
		else
			st.overflowy = o;
	"visibility" =>
		case id {
		"visible" => st.visibility = Vvisible;
		"hidden" => st.visibility = Vhidden;
		"collapse" => st.visibility = Vcollapse;
		* => return 0;
		}
	"opacity" =>
		(ook, o) := factor(v, ctx);
		if(!ook)
			return 0;
		if(o < 0.0) o = 0.0;
		if(o > 1.0) o = 1.0;
		st.opacity = o;
	"filter" =>
		if(id == "none") {
			st.filter = nil;
			return 1;
		}
		fl := filters(v, ctx);
		if(fl == nil)
			return 0;
		st.filter = fl;
	"backdrop-filter" =>
		if(id == "none") {
			st.behind = nil;
			return 1;
		}
		bfl := filters(v, ctx);
		if(bfl == nil)
			return 0;
		st.behind = bfl;
	"isolation" =>
		case id {
		"isolate" => st.ctx |= SCisolate;
		"auto" => st.ctx &= ~SCisolate;
		* => return 0;
		}
	"mix-blend-mode" =>
		bm := blendmode(id);
		if(bm < 0)
			return 0;
		st.blend = bm;
		st.ctx &= ~SCblend;
		if(bm != BMnormal)
			st.ctx |= SCblend;
	"container-type" =>
		# (scroll-state and anchored ask nothing of the box but that its
		# counters are its own)
		x := nows(v);
		(t, bits) := (0, 0);
		for(k := 0; k < len x; k++) {
			b := 0;
			case lower(x[k].s) {
			"normal" =>
				if(len x != 1)
					return 0;
			"inline-size" => (t, b) = (1, 1);
			"size" => (t, b) = (2, 1);
			"scroll-state" => b = 2;
			"anchored" => b = 4;
			* => return 0;
			}
			if(x[k].kind != Kident || bits & b)
				return 0;
			bits |= b;
		}
		st.cqtype = t;
		st.cqkinds = bits & 6;
	"scroll-timeline-name" or "view-timeline-name" or "timeline-scope" =>
		nl: list of string;
		for(cl := commas(v); cl != nil; cl = tl cl) {
			x := nows(hd cl);
			if(len x != 1 || x[0].kind != Kident)
				return 0;
			s := x[0].s;
			if(!prefix(s, "--") && (s = lower(s)) != "none" && (nm != "timeline-scope" || s != "all"))
				return 0;
			if(nm != "timeline-scope" && s != "none")
				s += tlmark;
			nl = s :: nl;
		}
		if(nl == nil || nm == "timeline-scope" && tl nl != nil && (strmember("none", nl) || strmember("all", nl)))
			return 0;
		o: list of string;
		for(; nl != nil; nl = tl nl)
			o = hd nl :: o;
		t := tldefof(st);
		case nm {
		"scroll-timeline-name" =>	t.sname = o;
		"view-timeline-name" =>	t.vname = o;
		* =>	t.scope = o;
		}
		settldef(st, t);
	"scroll-timeline-axis" or "view-timeline-axis" =>
		al: list of int;
		for(cl := commas(v); cl != nil; cl = tl cl) {
			x := nows(hd cl);
			if(len x != 1 || x[0].kind != Kident || (ax := tlaxis(lower(x[0].s))) < 0)
				return 0;
			al = ax :: al;
		}
		if(al == nil)
			return 0;
		o: list of int;
		for(; al != nil; al = tl al)
			o = hd al :: o;
		t := tldefof(st);
		if(nm == "scroll-timeline-axis")
			t.saxis = o;
		else
			t.vaxis = o;
		settldef(st, t);
	"view-timeline-inset" =>
		il: list of (Len, Len);
		for(cl := commas(v); cl != nil; cl = tl cl) {
			(ok, in) := tlinset(nows(hd cl), ctx);
			if(!ok)
				return 0;
			il = in :: il;
		}
		o: list of (Len, Len);
		for(; il != nil; il = tl il)
			o = hd il :: o;
		t := tldefof(st);
		t.vinset = o;
		settldef(st, t);
	"animation-timeline" =>
		# (read from the declarations, by animations: known here for
		# @supports, which pages ask before they use it)
		for(cl := commas(v); cl != nil; cl = tl cl) {
			x := nows(hd cl);
			if(len x == 1 && x[0].kind == Kident && ((s := lower(x[0].s)) == "auto" || s == "none"))
				continue;
			if((k := tlparse(hd cl, ctx)) == nil || k.from == TLnode || k.el != 0)
				return 0;
		}
	"animation-range" or "animation-range-start" or "animation-range-end" =>
		for(cl := commas(v); cl != nil; cl = tl cl)
			if(nm == "animation-range") {
				if(!tlranges(hd cl, ctx).t0)
					return 0;
			} else {
				x := nows(hd cl);
				(ok, nil, i) := tlrange(x, 0, 0.0, ctx);
				if(!ok || i != len x)
					return 0;
			}
		if(nm == "animation-range") {
			t := tldefof(st);
			t.arange = v;
			settldef(st, t);
		}
	"container-name" =>
		st.cqnames = nil;
		if(id != "none") {
			x := nows(v);
			for(k := len x - 1; k >= 0; k--) {
				if(x[k].kind != Kident)
					return 0;
				st.cqnames = x[k].s :: st.cqnames;
			}
		}
	"clip-path" =>
		# a stacking context, clipped to its shape
		if(id == "none") {
			st.ctx &= ~SCclippath;
			st.clip = nil;
			return 1;
		}
		sh := shapeof(nows(v), ctx, 0);
		if(sh == nil)
			return 0;
		st.clip = sh;
		st.ctx |= SCclippath;
	"border-shape" =>
		if(id == "none") {
			st.bshape = nil;
			return 1;
		}
		# one basic shape or two, each with its box (Borders 4 §8)
		x := nows(v);
		cut := len x;
		n := 0;
		for(i := 0; i < len x; i++)
			if(x[i].kind == Kfunction && n++ == 1) {
				cut = i;
				if(i > 1 && x[0].kind == Kident && x[i-1].kind == Kident)
					cut = i - 1;	# its box before it
			}
		if(n < 1 || n > 2)
			return 0;
		a := array[n] of ref Bshape;
		for(i = 0; i < n; i++) {
			y := x[0:cut];
			if(i == 1)
				y = x[cut:];
			a[i] = shapeof(y, ctx, 2);
			if(a[i] == nil || a[i].kind == SHurl || a[i].kind == SHbox)
				return 0;
			if(a[i].box == SBnone)
				if(n == 1)
					a[i].box = SBhalf;
				else if(i == 0)
					a[i].box = SBborder;
				else
					a[i].box = SBpadding;
		}
		st.bshape = a;
	"shape-outside" =>
		if(id == "none") {
			st.shapeout = nil;
			return 1;
		}
		sh := shapeof(nows(v), ctx, 1);
		if(sh == nil)
			return 0;
		st.shapeout = sh;
	"shape-margin" =>
		(ok, l) := length(v, ctx);
		if(!ok || l.kind == Lpx && (l.px < 0.0 || l.pct < 0.0))
			return 0;
		st.shapemargin = l;
	"shape-image-threshold" =>
		x := trim(v);
		if(len x != 1)
			return 0;
		(ok, f) := number(x, ctx);
		if(!ok) {
			if(x[0].kind != Kpercent)
				return 0;
			f = x[0].n / 100.0;
		}
		if(f < 0.0)
			f = 0.0;
		if(f > 1.0)
			f = 1.0;
		st.shapethresh = f;
	"will-change" =>
		# a property that would make a stacking context does (Will Change 1 §3)
		st.ctx &= ~(SCwillchange|SCroot|SCcb|SCfcb|SCabs|SCzindex);
		for(k := 0; k < len v; k++)
			if(v[k].kind == Css->Kident) {
				case lower(v[k].s) {
				"opacity" or "filter" or "backdrop-filter" or "mix-blend-mode" or "clip-path" or "mask" or "mask-image" or "mask-border" =>
					st.ctx |= SCroot|SCwillchange;
				}
				case lower(v[k].s) {
				"filter" or "backdrop-filter" =>
					st.ctx |= SCcb|SCfcb;
				"transform" or "translate" or "rotate" or "scale" or "perspective" or "-webkit-perspective" or "transform-style" or "contain" or "offset-path" =>
					st.ctx |= SCcb;
				"position" =>
					st.ctx |= SCabs;
				"z-index" =>
					st.ctx |= SCzindex;
				}
				case lower(v[k].s) {
				"opacity" or "transform" or "translate" or "rotate" or "scale" or "perspective" or "-webkit-perspective" or "transform-style" or "offset-path" or "filter" or "backdrop-filter" or "isolation" or "mix-blend-mode" or "clip-path" or "mask" or "contain" or "position" or "view-transition-name" =>
					st.ctx |= SCwillchange;
				}
			}
	"transform" =>
		if(id == "none") {
			st.tform &= ~TBset;
			st.tfown = nil;
			st.tftoks = nil;
		} else {
			tfl := transforms(nows(v), ctx);
			if(tfl == nil)
				return 0;
			st.tform |= TBset;
			st.tfown = tfl;
			st.tftoks = v;
			if(ofelement(v) || viewlen(v))
				st.tftoks = absolute(v, ctx);	# (later there is no ctx)
		}
	"translate" =>
		if(id == "none") {
			st.itrans = nil;
			return 1;
		}
		x := nows(v);
		if(len x < 1 || len x > 3)
			return 0;
		l := array[3] of {* => px(0.0)};
		for(k := 0; k < len x; k++) {
			ok: int;
			(ok, l[k]) = length(x[k:k+1], ctx);
			if(!ok || k == 2 && (l[k].kind != Lpx || l[k].pct != 0.0))
				return 0;
			if(k < 2)
				l[k] = zeropct(x[k:k+1], l[k]);	# (said as 0%)
		}
		st.itrans = ref Tf(TFtranslate, nil, l[0], l[1], nil, nil);
		if(l[2].px != 0.0)
			st.itrans.v = array[] of {l[2].px};
	"rotate" =>
		if(id == "none") {
			st.irot = nil;
			return 1;
		}
		x := nows(v);
		a := 0.0;
		found := 0;
		ax: list of real;
		for(k := 0; k < len x; k++) {
			(ok, d) := angle(x[k:k+1], ctx);
			if(ok && !found && x[k].kind != Knumber) {
				if(k != 0 && k != len x - 1)
					return 0;
				a = d;
				found = 1;
				continue;
			}
			if(x[k].kind == Kident && ax == nil) {
				case lower(x[k].s) {
				"x" =>	ax = list of {0.0, 0.0, 1.0};	# last first
				"y" =>	ax = list of {0.0, 1.0, 0.0};
				"z" =>	ax = list of {1.0, 0.0, 0.0};
				* =>	return 0;
				}
				continue;
			}
			(ok, d) = number(x[k:k+1], ctx);
			if(!ok || len ax >= 3)
				return 0;
			ax = d :: ax;
		}
		if(!found || len ax != 0 && len ax != 3)
			return 0;
		if(ax == nil)
			st.irot = ref Tf(TFrotate, array[] of {a}, px(0.0), px(0.0), nil, nil);
		else
			st.irot = rotation(hd tl tl ax, hd tl ax, hd ax, a);
	"scale" =>
		if(id == "none") {
			st.iscale = nil;
			return 1;
		}
		x := nows(v);
		if(len x < 1 || len x > 3)
			return 0;
		f := array[3] of {* => 1.0};
		for(k := 0; k < len x; k++) {
			ok: int;
			(ok, f[k]) = factor(x[k:k+1], ctx);
			if(!ok)
				return 0;
		}
		if(len x == 1)
			f[1] = f[0];
		if(f[2] == 1.0)
			f = f[0:2];
		st.iscale = ref Tf(TFscale, f, px(0.0), px(0.0), nil, nil);
	"transform-box" =>
		case id {
		"content-box" =>	st.tbox = SBcontent;
		"border-box" =>	st.tbox = SBborder;
		"fill-box" =>	st.tbox = SBfill;
		"stroke-box" =>	st.tbox = SBstroke;
		"view-box" =>	st.tbox = SBnone;
		* =>	return 0;
		}
	"transform-style" =>
		case id {
		"flat" =>	st.tform &= ~TBpreserve;
		"preserve-3d" =>	st.tform |= TBpreserve;
		* =>	return 0;
		}
	"backface-visibility" =>
		case id {
		"visible" =>	st.tform &= ~TBhidden;
		"hidden" =>	st.tform |= TBhidden;
		* =>	return 0;
		}
	"perspective" =>
		if(id == "none") {
			st.persp = -1.0;
			return 1;
		}
		(ok, l) := length(v, ctx);
		if(!ok || l.kind != Lpx || l.pct != 0.0 || l.px < 0.0)
			return 0;
		st.persp = l.px;
	"offset-path" =>
		mo := motionof(st);
		(mo.path, mo.ray, mo.at, mo.contain, mo.box) = (nil, MRnone, 0, 0, SBnone);
		if(id != "none" && !motionpath(mo, nows(v), ctx))
			return 0;
		mo.src = css->tostring(trim(v));
		st.motion = mo;
	"offset-distance" =>
		(ok, l) := length(v, ctx);
		if(!ok)
			return 0;
		mo := motionof(st);
		mo.dist = l;
		st.motion = mo;
	"offset-rotate" =>
		x := nows(v);
		if(len x < 1 || len x > 2)
			return 0;
		mo := motionof(st);
		(mo.along, mo.turn) = (0, 0.0);
		(kws, angles) := (0, 0);
		for(k := 0; k < len x; k++) {
			if(x[k].kind == Kident) {
				if(kws++)
					return 0;
				case lower(x[k].s) {
				"auto" =>
					mo.along = 1;
				"reverse" =>
					mo.along = 1;
					mo.turn += Math->Pi;
				* =>
					return 0;
				}
				continue;
			}
			(ok, a) := angle(x[k:k+1], ctx);
			if(!ok || angles++)
				return 0;
			mo.turn += a;
		}
		st.motion = mo;
	"offset-anchor" or "offset-position" =>
		mo := motionof(st);
		(ok, ox, oy) := (1, px(0.0), px(0.0));
		if(id != "auto" && (id != "normal" || nm == "offset-anchor"))
			(ok, ox, oy) = shapeposition(nows(v), ctx);
		if(!ok)
			return 0;
		if(id != "auto" && id != "normal")
			(ox, oy) = sidepcts(nows(v), ox, oy);
		if(nm == "offset-anchor") {
			(mo.ax, mo.ay) = (ox, oy);
			mo.anchor = id != "auto";
		} else {
			(mo.px, mo.py) = (ox, oy);
			mo.pos = MPset;
			if(id == "auto")
				mo.pos = MPauto;
			else if(id == "normal")
				mo.pos = MPnormal;
		}
		st.motion = mo;
	"perspective-origin" =>
		(ok, ox, oy) := position(nows(v), ctx);
		if(!ok)
			return 0;
		st.perspx = ox;
		st.perspy = oy;
	"stroke-width" or "stroke-linecap" or "stroke-linejoin" or "stroke-miterlimit" or "stroke-dasharray" or "stroke-dashoffset" or
	"stroke-opacity" or "fill-opacity" or "fill-rule" or "clip-rule" or "stop-color" or "stop-opacity" or "text-anchor" or
	"cx" or "cy" or "r" or "rx" or "ry" or "x" or "y" or "d" or "mask-type" or "vector-effect" or
	"flood-color" or "lighting-color" or "flood-opacity" or "color-interpolation-filters" or "color-interpolation" or "paint-order" =>
		# for inline svg, as readsvg reads it
		x := nows(v);
		if(len x == 0)
			return 0;
		pv := "";
		case nm {
		"d" =>
			if(len x != 1)
				return 0;
			if(id == "none")
				pv = " ";	# (a path of nothing)
			else if(x[0].kind == Kfunction && lower(x[0].s) == "path" && len (k := nows(x[0].kids)) == 1 && k[0].kind == Kstring)
				pv = k[0].s + " ";
			else
				return 0;
		"stop-color" =>
			(ok, c) := color(v);
			if(!ok)
				return 0;
			pv = "currentcolor";
			if(c != Ccurrent)
				pv = svgcolor(c);
		"flood-color" or "lighting-color" =>
			(ok, c) := color(v);
			if(!ok)
				return 0;
			pv = css->tostring(v);	# (page.b makes a colour of it: what is made from currentcolor differs)
		"paint-order" =>
			for(k := 0; k < len x; k++) {
				if(x[k].kind != Kident)
					return 0;
				case w := lower(x[k].s) {
				"normal" or "fill" or "stroke" or "markers" =>
					if(pv != "" && (w == "normal" || pv == "normal"))
						return 0;
					if(pv != "")
						pv += " ";
					pv += w;
				* =>
					return 0;
				}
			}
		"stroke-linecap" or "stroke-linejoin" or "fill-rule" or "clip-rule" or "text-anchor" or "mask-type" or "vector-effect" or "color-interpolation-filters" or "color-interpolation" =>
			if(id == nil || len x != 1)
				return 0;
			pv = id;
		* =>
			for(k := 0; k < len x; k++) {
				if(x[k].kind == Kcomma)
					continue;
				w: string;
				(ok, l) := length(x[k:k+1], ctx);
				if(x[k].kind == Knumber)
					w = sys->sprint("%g", x[k].n);
				else if(ok && l.kind == Lpx && l.px == 0.0)
					w = sys->sprint("%g%%", l.pct);
				else if(ok && l.kind == Lpx && l.pct == 0.0)
{
					w = sys->sprint("%g", l.px / dpr);
					if(nm == "stroke-dasharray" && l.px != 0.0)
						w += "px";
				} else if(ok && l.kind == Lpx && len x == 1)
					w = sys->sprint("calc(%g%% %g)", l.pct, l.px / dpr);	# (page.b's to resolve, in the viewport it is drawn in)
				else if(x[k].kind == Kident && (lower(x[k].s) == "none" || lower(x[k].s) == "auto"))
					w = lower(x[k].s);
				else
					return 0;
				if(pv != "")
					pv += " ";
				pv += w;
			}
		}
		r: list of (string, string);
		for(l := st.svgp; l != nil; l = tl l)
			if((hd l).t0 != nm)
				r = hd l :: r;
		st.svgp = (nm, pv) :: r;
	"transform-origin" =>
		x := nows(v);
		z := 0.0;
		if(len x == 3) {
			(zok, zl) := length(x[2:3], ctx);
			if(!zok || zl.kind != Lpx || zl.pct != 0.0)
				return 0;
			z = zl.px;
			x = x[0:2];
		}
		(ok, ox, oy) := position(x, ctx);
		if(!ok)
			return 0;
		st.toz = z;
		st.tox = ox;
		st.toy = oy;
	"color" =>
		(ok, c) := color(v);
		if(!ok)
			return 0;
		if(c == Ccurrent) {
			if(parent != nil)
				c = parent.color;
			else
				c = initial.color;
		}
		st.color = c;
		setexact(st, nm, v);
		st.cset |= 1;
	"background-color" =>
		(ok, c) := color(v);
		if(!ok)
			return 0;
		st.bgcolor = c;
		st.bgexpr = nil;
		setexact(st, nm, v);
		if(c != Ccurrent && hascurrent(v))
			st.bgexpr = v;	# currentcolor in a function: the computed value keeps it (Color 5 §4.1)
	"background-image" or "background-repeat" or "background-position" or "background-size" or
	"background-attachment" or "background-origin" or "background-clip" or "background-position-x" or
	"background-position-y" or "background-blend-mode" =>
		return bglonghand(st, nm, v, ctx);
	"mask-image" or "mask-repeat" or "mask-position" or "mask-size" or "mask-origin" or "mask-clip" or "mask-mode" or "mask-composite" =>
		return masklonghand(st, nm, v, ctx);
	"box-shadow" or "text-shadow" =>
		if(id == "none" && len nows(v) == 1) {
			if(nm == "box-shadow")
				st.shadows = nil;
			else
				st.textshadows = nil;
			return 1;
		}
		sh := shadows(v, ctx);
		if(sh == nil)
			return 0;
		if(nm == "box-shadow")
			st.shadows = sh;
		else
			st.textshadows = sh;
	"font-family" =>
		f := families(v);
		if(f == nil)
			return 0;
		st.family = f;
		st.famsaid = familysaid;
	"font-size" =>
		pfs := 16.0 * dpr;
		if(parent != nil)
			pfs = parent.fontsize;
		sz := -1.0;
		case id {
		"xx-small" => sz = 9.0 * dpr;
		"x-small" => sz = 10.0 * dpr;
		"small" => sz = 13.0 * dpr;
		"medium" => sz = 16.0 * dpr;
		"large" => sz = 18.0 * dpr;
		"x-large" => sz = 24.0 * dpr;
		"xx-large" => sz = 32.0 * dpr;
		"xxx-large" => sz = 48.0 * dpr;
		"smaller" => sz = pfs/1.2;
		"larger" => sz = pfs*1.2;
		"math" =>
			# by 0.71 a level, as with a font that has no MATH table
			sz = pfs;
			if(parent != nil && st.mathdepth != parent.mathdepth) {
				d := st.mathdepth - parent.mathdepth;
				if(d > 100)
					d = 100;
				if(d < -100)
					d = -100;
				sz = pfs * math->pow(0.71, real d);
			}
		* =>
			oldfs := ctx.fs;
			ctx.fs = pfs;
			(ok, l) := length(v, ctx);
			ctx.fs = oldfs;
			if(!ok)
				return 0;
			sz = l.resolve(pfs);
			if(sz < 0.0) {
				if(len v != 1 || v[0].kind != Kfunction)
					return 0;
				sz = 0.0;	# (one worked out is the nearest there is)
			}
		}
		st.fontsize = sz;
		# keyword sizes, and em and % of them, are medium's multiples,
		# which the family settles (monospace's medium is 13px, as
		# browsers have it); lengths are what they say
		pkw := 1.0;
		if(parent != nil)
			pkw = parent.fskw;
		case id {
		"xx-small" or "x-small" or "small" or "medium" or "large" or "x-large" or "xx-large" or "xxx-large" =>
			st.fskw = sz / (16.0 * dpr);
		"smaller" or "larger" or "math" =>
			st.fskw = pkw * sz / pfs;
		* =>
			st.fskw = 0.0;
			if(pkw > 0.0 && pfs > 0.0) {
				oldfs := ctx.fs;
				ctx.fs = 2.0 * pfs;
				(ok2, l2) := length(v, ctx);
				ctx.fs = oldfs;
				if(ok2 && math->fabs(l2.resolve(2.0 * pfs) - 2.0 * sz) < 0.001)
					st.fskw = pkw * sz / pfs;
			}
		}
	"font-weight" =>
		pw := 400;
		if(parent != nil)
			pw = parent.weight;
		st.wfrac = 0.0;
		case id {
		"normal" => st.weight = 400;
		"bold" => st.weight = 700;
		"bolder" =>
			if(pw < 350) st.weight = 400;
			else if(pw < 550) st.weight = 700;
			else if(pw < 900) st.weight = 900;
			else st.weight = pw;	# (Fonts 4 2.2.1)
		"lighter" =>
			if(pw < 100) st.weight = pw;
			else if(pw < 550) st.weight = 100;
			else if(pw < 750) st.weight = 400;
			else st.weight = 700;
		* =>
			(ok, n) := number(v, ctx);
			if(ok && len nows(v) == 1 && nows(v)[0].kind == Kfunction)
				n = fmax(1.0, fmin(1000.0, n));	# (what a calculation comes to is brought in range)
			if(!ok || n < 1.0 || n > 1000.0)
				return 0;
			st.weight = int math->floor(n);
			st.wfrac = n - real st.weight;
		}
	"font-style" =>
		case id {
		"normal" => st.fontstyle = FSnormal;
		"italic" => st.fontstyle = FSitalic;
		* =>
			x := nows(v);
			if(len x >= 1 && x[0].kind == Kident && lower(x[0].s) == "oblique") {
				# oblique [<angle>]: 14deg unless given (Fonts 4 §3.3)
				a := 14.0;
				if(len x >= 2) {
					(ok, r) := angle(x[1:2], ctx);
					if(!ok)
						return 0;
					a = r * 180.0 / Math->Pi;
					if(a < -90.0 || a > 90.0)
						return 0;
					if(a == 14.0)
						a = 14.000001;	# (said, where the word alone says none: getComputedStyle)
				}
				st.fontstyle = FSoblique;
				st.slant = a;
			} else
				return 0;
		}
	"font-synthesis" =>
		# none, or the kinds a browser may make up (Fonts 4 §5.1)
		x := nows(v);
		b := 0;
		for(i := 0; i < len x; i++) {
			if(x[i].kind != Kident)
				return 0;
			case lower(x[i].s) {
			"none" =>
				if(len x != 1)
					return 0;
			"weight" =>	b |= 1;
			"style" =>	b |= 2;
			"small-caps" =>	b |= 4;
			"position" =>	b |= 8;
			* =>	return 0;
			}
		}
		st.synth = b;
	"font-synthesis-weight" or "font-synthesis-style" or "font-synthesis-small-caps" or "font-synthesis-position" =>
		bit := 1;
		case nm {
		"font-synthesis-style" =>	bit = 2;
		"font-synthesis-small-caps" =>	bit = 4;	# (kept, but small capitals are never made up)
		"font-synthesis-position" =>	bit = 8;
		}
		case id {
		"auto" =>	st.synth |= bit;
		"none" =>	st.synth &= ~bit;
		* =>	return 0;
		}
	"font-stretch" or "font-width" =>
		x := nows(v);
		if(len x != 1)
			return 0;
		w := -1.0;
		if(x[0].kind == Kpercent && x[0].n >= 0.0)
			w = x[0].n;
		else if(x[0].kind == Kfunction && ismath(x[0].s)) {
			(ok, l) := length(x, ctx);
			if(ok && l.kind == Lpx && l.px == 0.0 && haspct(x))
				w = fmax(0.0, l.pct);
		}
		else if(x[0].kind == Kident)
			case lower(x[0].s) {
			"ultra-condensed" =>	w = 50.0;
			"extra-condensed" =>	w = 62.5;
			"condensed" =>	w = 75.0;
			"semi-condensed" =>	w = 87.5;
			"normal" =>	w = 100.0;
			"semi-expanded" =>	w = 112.5;
			"expanded" =>	w = 125.0;
			"extra-expanded" =>	w = 150.0;
			"ultra-expanded" =>	w = 200.0;
			}
		if(w < 0.0)
			return 0;
		st.stretch = w;
	"font-variant" or "font-variant-caps" or "font-variant-ligatures" or "font-variant-numeric" or
	"font-variant-east-asian" or "font-variant-position" or "font-variant-alternates" =>
		return fontvariant(st, nm, nows(v));
	"line-height" =>
		if(id == "normal") {
			st.lineheight = kw(Lnormal);
			return 1;
		}
		(ok, n) := number(v, ctx);
		if(ok) {
			if(n < 0.0)
				return 0;
			st.lineheight = Len(Lnum, n, 0.0, nil);
			return 1;
		}
		(okl, l) := length(v, ctx);
		if(!okl || l.kind == Lpx && (l.px < 0.0 && l.pct == 0.0 || l.pct < 0.0 && l.px == 0.0))
			return 0;	# a negative length or percentage is invalid (c548-ln-ht-002)
		st.lineheight = px(l.resolve(st.fontsize));	# % is of the font size
	"text-align" =>
		# the -webkit-, -moz- and -internal- values align the block
		# children too (HTML §15.3.3, <center> and align=: a table in
		# a <td align=center> is centred in it)
		st.kidalign = 0;
		case id {
		"start" => st.align = Astart;
		"end" => st.align = Aend;
		"left" => st.align = Aleft;
		"right" => st.align = Aright;
		"center" => st.align = Acenter;
		"-webkit-left" or "-moz-left" or "-internal-left" =>
			st.align = st.kidalign = Aleft;
		"-webkit-right" or "-moz-right" or "-internal-right" =>
			st.align = st.kidalign = Aright;
		"-internal-center" =>
			# a th's: centred, unless it inherits an alignment other
			# than start, which it keeps (th-text-align)
			if(parent != nil && parent.align != Astart) {
				st.align = parent.align;
				st.kidalign = parent.kidalign;
			} else
				st.align = st.kidalign = Acenter;
		"-webkit-center" or "-moz-center" =>
			st.align = st.kidalign = Acenter;
		"justify" => st.align = Ajustify;
		"justify-all" =>
			st.align = Ajustify;
			st.alignlast = Ajustify;	# the last line too (Text 3 §7.1)
		"match-parent" =>
			if(parent != nil) {
				st.align = parent.align;
				st.kidalign = parent.kidalign;
				# start and end as the parent's direction has them
				# (Text 3 §7.1: text-align-match-parent-05)
				if(st.align == Astart)
					st.align = Aleft + parent.dirrtl * (Aright - Aleft);
				else if(st.align == Aend)
					st.align = Aright - parent.dirrtl * (Aright - Aleft);
			}
		* => return 0;
		}
	"text-group-align" =>
		case id {
		"none" => st.tgalign = 0;
		"start" => st.tgalign = 1 + Astart;
		"end" => st.tgalign = 1 + Aend;
		"left" => st.tgalign = 1 + Aleft;
		"right" => st.tgalign = 1 + Aright;
		"center" => st.tgalign = 1 + Acenter;
		* => return 0;
		}
	"text-align-last" =>
		case id {
		"auto" => st.alignlast = Aauto;
		"start" => st.alignlast = Astart;
		"end" => st.alignlast = Aend;
		"left" => st.alignlast = Aleft;
		"right" => st.alignlast = Aright;
		"center" => st.alignlast = Acenter;
		"justify" => st.alignlast = Ajustify;
		* => return 0;
		}
	"text-indent" =>
		# <length-percentage> && hanging? && each-line? (Text 3 §8.1)
		x := nows(v);
		(got, each, hang) := (0, 0, 0);
		for(k := 0; k < len x; k++) {
			if(x[k].kind == Kident && lower(x[k].s) == "each-line" && !each)
				each = 1;
			else if(x[k].kind == Kident && lower(x[k].s) == "hanging" && !hang)
				hang = 1;
			else if(!got) {
				(ok, l) := length(x[k:k+1], ctx);
				if(!ok)
					return 0;
				st.indent = zeropct(x[k:k+1], l);
				got = 1;
			} else
				return 0;
		}
		if(!got)
			return 0;
		st.indenteach = each | hang << 1;	# (hanging: bit 2)
	"text-transform" =>
		# none, or a case, full-width and full-size-kana, each at most once
		x := nows(v);
		t := 0;
		for(k := 0; k < len x; k++) {
			if(x[k].kind != Kident)
				return 0;
			c := lower(x[k].s);
			b := 0;
			case c {
			"none" or "math-auto" =>
				if(len x != 1)
					return 0;
				if(c == "math-auto")
					t = TTmath;
			"uppercase" or "lowercase" or "capitalize" =>
				if(t & TTcase)
					return 0;
				case c {
				"uppercase" => t |= TTupper;
				"lowercase" => t |= TTlower;
				* => t |= TTcap;
				}
			"full-width" => b = TTfull;
			"full-size-kana" => b = TTkana;
			* => return 0;
			}
			if(t & b)
				return 0;
			t |= b;
		}
		if(len x == 0)
			return 0;
		st.transform = t;
	"letter-spacing" or "word-spacing" =>
		sp := 0.0;
		(a, pc) := (0.0, 0.0);
		if(id != "normal") {
			(ok, l) := length(v, ctx);
			if(!ok)
				return 0;
			sp = l.resolve(st.fontsize);
			a = l.resolve(0.0);
			pc = (l.resolve(100.0) - a) / 100.0;
		}
		if(nm == "letter-spacing") {
			st.letterspacing = sp;
			st.lsabs = a;
			st.lspct = pc;
		}
		else {
			st.wordspacing = sp;
			st.wsabs = a;
			st.wspct = pc;
		}
	"font-variation-settings" =>
		# normal, or "tag" number, ... (Fonts 4 §7.3); a tag given twice,
		# the last
		if(id == "normal") {
			st.fontvars = nil;
			return 1;
		}
		r: list of (string, real);
		x := nows(v);
		for(i := 0; i < len x; ) {
			if(x[i].kind != Kstring || len x[i].s != 4 || i + 1 >= len x)
				return 0;
			(nok, axis) := number(x[i+1:i+2], ctx);
			if(!nok)
				return 0;
			r = (x[i].s, axis) :: r;
			i += 2;
			if(i < len x) {
				if(x[i].kind != Kcomma)
					return 0;
				i++;
			}
		}
		fv: list of (string, real);
		for(; r != nil; r = tl r)
			fv = hd r :: fv;
		st.fontvars = fv;
	"font-size-adjust" =>
		# none, or a metric (ex-height when none is named) and its
		# aspect, a number or from-font (Fonts 5 §3.2)
		x := nows(v);
		if(len x == 1 && x[0].kind == Kident && lower(x[0].s) == "none") {
			st.fsadjkind = -1;
			return 1;
		}
		k := FAex;
		i := 0;
		if(len x >= 1 && x[0].kind == Kident)
			case lower(x[0].s) {
			"ex-height" => (k, i) = (FAex, 1);
			"cap-height" => (k, i) = (FAcap, 1);
			"ch-width" => (k, i) = (FAch, 1);
			"ic-width" => (k, i) = (FAicw, 1);
			"ic-height" => (k, i) = (FAich, 1);
			}
		if(i != len x - 1)
			return 0;
		(nok, nv) := number(x[i:i+1], ctx);
		if(nok && nv < 0.0 && x[i].s == "calc")
			nv = 0.0;
		if(nok && nv >= 0.0)
			st.fsadj = nv;	# (calc() too: font-size-adjust-009)
		else if(x[i].kind == Kident && lower(x[i].s) == "from-font")
			st.fsadj = -1.0;
		else
			return 0;
		st.fsadjkind = k;
	"font-kerning" =>
		case id {
		"none" => st.nokern = 1;
		"normal" or "auto" => st.nokern = 0;
		* => return 0;
		}
	"math-style" =>
		case id {
		"normal" => st.mathcompact = 0;
		"compact" => st.mathcompact = 1;
		* => return 0;
		}
	"math-shift" =>
		case id {
		"normal" => st.mathcramped = 0;
		"compact" => st.mathcramped = 1;
		* => return 0;
		}
	"math-depth" =>
		pd := 0;
		if(parent != nil)
			pd = parent.mathdepth;
		x := nows(v);
		if(id == "auto-add") {
			# one deeper where the parent's math-style is compact
			if(parent != nil && parent.mathcompact)
				pd++;
			st.mathdepth = pd;
		} else if(len x == 1 && x[0].kind == Kfunction && lower(x[0].s) == "add") {
			(ok, n) := integer(x[0].kids, ctx);
			if(!ok)
				return 0;
			st.mathdepth = clampint(real pd + real n);
		} else {
			(ok, n) := integer(v, ctx);
			if(!ok)
				return 0;
			st.mathdepth = n;
		}
	"font-optical-sizing" =>
		case id {
		"none" => st.noopsz = 1;
		"auto" => st.noopsz = 0;
		* => return 0;
		}
	"font-palette" =>
		x := nows(v);
		if(len x == 1 && x[0].kind == Kfunction && palettemix(x[0])) {
			st.fontpalette = css->tostring(x);
			return 1;
		}
		if(len x != 1 || x[0].kind != Kident)
			return 0;
		case id {
		"normal" =>	st.fontpalette = nil;
		"light" or "dark" =>	st.fontpalette = id;
		* =>
			if(len x[0].s < 3 || x[0].s[0:2] != "--")
				return 0;
			st.fontpalette = x[0].s;
		}
	"font-language-override" =>
		x := nows(v);
		if(id == "normal")
			st.langover = nil;
		else if(len x == 1 && x[0].kind == Kstring && len x[0].s >= 1 && len x[0].s <= 4 && featuretag(x[0].s + "    "[len x[0].s:]))
			st.langover = x[0].s + "    "[len x[0].s:];
		else
			return 0;
	"font-feature-settings" =>
		if(id == "normal") {
			st.ffs = nil;
			return 1;
		}
		x := nows(v);
		r: list of (string, int);
		for(i := 0; i < len x; ) {
			if(x[i].kind != Kstring || !featuretag(x[i].s))
				return 0;
			tag := x[i++].s;
			val := 1;
			if(i < len x && x[i].kind == Knumber) {
				if(!(x[i].flag & 1) || x[i].n < 0.0)
					return 0;
				val = int x[i++].n;
			} else if(i < len x && x[i].kind == Kident) {
				case lower(x[i++].s) {
				"on" =>	val = 1;
				"off" =>	val = 0;
				* =>	return 0;
				}
			}
			r = (tag, val) :: r;
			if(i < len x) {
				if(x[i].kind != Kcomma || i + 1 == len x)
					return 0;
				i++;
			}
		}
		st.ffs = revfeats(r);
	"white-space-trim" =>
		x := nows(v);
		t := 0;
		for(k := 0; k < len x; k++) {
			if(x[k].kind != Kident)
				return 0;
			b := 0;
			case lower(x[k].s) {
			"none" =>
				if(len x != 1)
					return 0;
			"discard-before" => b = WTbefore;
			"discard-after" => b = WTafter;
			"discard-inner" => b = WTinner;
			* => return 0;
			}
			if(t & b)
				return 0;
			t |= b;
		}
		if(len x == 0)
			return 0;
		st.wstrim = t;
	"white-space" or "white-space-collapse" or "text-wrap-mode" or "text-wrap" =>
		if(nm == "white-space")
			st.wstrim = 0;	# the shorthand's longhand too (Text 4 §4.1)
		x := nows(v);
		if(nm == "white-space" && len x == 2 && x[0].kind == Kident && x[1].kind == Kident) {
			# what is kept, and whether it wraps, in either order
			w := lower(x[0].s) + " " + lower(x[1].s) + " ";
			if(index(w, "nowrap ", 0) >= 0 && (index(w, "preserve ", 0) >= 0 || index(w, "break-spaces ", 0) >= 0)) {
				st.whitespace = Wpre;
				return 1;
			}
		}
		if(nm == "text-wrap") {
			(wr, ws) := (1, 0);
			for(k := 0; k < len x; k++)
				case lower(x[k].s) {
				"nowrap" =>	wr = 0;
				"wrap" or "auto" =>	;
				"balance" or "stable" or "pretty" =>	ws = wrapstyle(lower(x[k].s));
				* =>	return 0;
				}
			st.textwrap = ws;
			x = css->tokenize("nowrap");
			if(wr)
				x = css->tokenize("wrap");
		}
		for(k := 0; k < len x; k++) {
			if(x[k].kind != Kident)
				return 0;
			case lower(x[k].s) {
			"normal" or "collapse" => if(nm == "white-space-collapse" && (st.whitespace == Wpre || st.whitespace == Wnowrap)) st.whitespace = Wnowrap;
				else if(nm != "text-wrap" && nm != "text-wrap-mode") st.whitespace = Wnormal;
				else if(st.whitespace == Wnowrap) st.whitespace = Wnormal;
			"pre" or "preserve" =>
				if(nm == "white-space" || nm == "white-space-collapse" && (st.whitespace == Wpre || st.whitespace == Wnowrap)) st.whitespace = Wpre;	# (whether it wraps is another longhand's)
				else st.whitespace = Wprewrap;
			"nowrap" =>
				if(nm == "white-space")
					st.whitespace = Wnowrap;	# the shorthand: collapsing too
				else case st.whitespace {
				Wprewrap or Wbreakspaces => st.whitespace = Wpre;
				Wpre => ;
				* => st.whitespace = Wnowrap;
				}
			"wrap" or "balance" or "pretty" or "stable" =>
				case st.whitespace {
				Wpre => st.whitespace = Wprewrap;
				Wnowrap => st.whitespace = Wnormal;
				}
			"pre-wrap" => st.whitespace = Wprewrap;
			"pre-line" or "preserve-breaks" => st.whitespace = Wpreline;
			"break-spaces" => st.whitespace = Wbreakspaces;
			"-moz-pre-space" => ;
			* => return 0;
			}
		}
	"break-inside" or "page-break-inside" =>
		# a box not to be broken across columns (Fragmentation 3 §3.2)
		case id {
		"auto" => st.brkavoid = 0;
		"avoid" or "avoid-column" or "avoid-page" or "avoid-region" => st.brkavoid = 1;
		* => return 0;
		}
	"break-before" or "break-after" or "page-break-before" or "page-break-after" =>
		# a column break forced before or after the box (Fragmentation
		# 3 §3.1): column, or always, any fragmentainer's; page breaks
		# none on a screen
		bit := 1;
		if(nm == "break-after" || nm == "page-break-after")
			bit = 2;
		if(prefix(nm, "page-"))
			case id {
			"always" =>	id = "page";	# (§3.4: never a column's)
			"avoid" or "auto" or "left" or "right" =>	;
			* =>	return 0;
			}
		case id {
		"column" or "always" => st.brkcol = st.brkcol & ~(5 * bit) | bit;
		"avoid" or "avoid-column" => st.brkcol = st.brkcol & ~(5 * bit) | 4 * bit;
		"page" or "left" or "right" or "recto" or "verso" =>
			st.brkcol &= ~(5 * bit);
			if(ctx.env.print)
				st.brkcol |= bit;
		"avoid-page" =>
			st.brkcol &= ~(5 * bit);
			if(ctx.env.print)
				st.brkcol |= 4 * bit;
		"auto" or "region" or "avoid-region" =>
			st.brkcol &= ~(5 * bit);
		* => return 0;
		}
	"page" =>
		x := nows(v);
		if(len x != 1 || x[0].kind != Kident)
			return 0;
		st.page = x[0].s;
		if(id == "auto")
			st.page = nil;
	"orphans" or "widows" =>
		# lines kept together either side of a break (Fragmentation 3 §3.3)
		(ok, n) := number(v, ctx);
		if(!ok || n < 1.0)
			return 0;
		if(nm == "orphans")
			st.orphans = int n;
		else
			st.widows = int n;
	"box-decoration-break" =>
		case id {
		"slice" => st.wbox &= ~WBclone;
		"clone" => st.wbox |= WBclone;
		* => return 0;
		}
	"wrap-inside" =>
		# breaks inside the box only where there is no other (Text 4)
		case id {
		"auto" => st.wrapavoid = 0;
		"avoid" => st.wrapavoid = 1;
		* => return 0;
		}
	"word-break" =>
		case id {
		"normal" =>
			st.keepall = st.keepall & ~7;
			if(st.breakall == 1)
				st.breakall = 0;	# (line-break: anywhere, 2, is another property's)
		"break-all" =>
			st.keepall = st.keepall & ~7;
			if(st.breakall != 2)
				st.breakall = 1;	# anywhere already breaks everywhere break-all does
		# (one property: each value replaces an inherited break-all;
		# word-break-keep-all-063)
		"manual" =>
			st.keepall = st.keepall & ~7 | 2;	# no word boundaries found in Thai and the like (Text 4 §5.2; word-break-manual-001)
			if(st.breakall == 1)
				st.breakall = 0;
		"keep-all" =>
			st.keepall = st.keepall & ~7 | 1;
			if(st.breakall == 1)
				st.breakall = 0;
		"auto-phrase" =>
			if(st.breakall == 1)
				st.breakall = 0;
			st.keepall = st.keepall & ~7 | 3;	# as keep-all, there being no phrase segmenter, but with the dictionary's words (word-break-auto-phrase-001, -002)
		"break-word" =>
			st.keepall = st.keepall & ~7 | 4;	# as overflow-wrap: anywhere (Text 4 §5.2), whatever overflow-wrap says (word-break-break-word-overflow-wrap-interactions)
			if(st.breakall == 1)
				st.breakall = 0;
		* => return 0;
		}
		wrapany(st);
	"line-break" =>
		case id {
		"auto" or "loose" or "normal" or "strict" =>
			if(st.breakall == 2)
				st.breakall = 0;
			st.lbmode = 0;
			if(id == "loose")
				st.lbmode = 1;
			else if(id == "strict")
				st.lbmode = 2;
			else if(id == "normal")
				st.lbmode = 3;	# (as auto)
		"anywhere" =>
			st.breakall = 2;
			st.lbmode = 0;
		* => return 0;
		}
	"overflow-wrap" =>
		case id {
		"normal" => st.keepall = st.keepall & 7;
		"break-word" => st.keepall = st.keepall & 7 | 1<<3;	# only where a word fails to fit; not counted for min-content
		"anywhere" => st.keepall = st.keepall & 7 | 2<<3;	# counted for min-content too (Text 4 §5.5)
		* => return 0;
		}
		wrapany(st);
	"overflow-clip-margin" =>
		# a visual box, a length, or both (Overflow 4 §3.4; a negative
		# one clips inside the box, overflow-clip-margin-016)
		x := nows(v);
		if(len x < 1 || len x > 2)
			return 0;
		(cb, m, nb, nm) := (CBpadding, 0, 0, 0);
		for(i := 0; i < len x; i++) {
			t := x[i];
			if(t.kind == Kident && !nb) {
				case t.s {
				"padding-box" => cb = CBpadding;
				"content-box" => cb = CBcontent;
				"border-box" => cb = CBborder;
				* => return 0;
				}
				nb = 1;
			} else if(!nm && t.kind != Kpercent) {
				(ok, l) := length(x[i:i+1], ctx);
				if(!ok || l.kind != Lpx || l.pct != 0.0)
					return 0;
				m = int l.px;
				nm = 1;
			} else
				return 0;
		}
		st.clipbox = cb;
		st.clipmargin = m;
	"text-overflow" =>
		# one value, or the line's start edge's and its end's: the end's
		# is the one drawn
		x := nows(v);
		if(len x < 1 || len x > 2)
			return 0;
		t := x[len x - 1];
		st.ellipsistext = nil;
		if(t.kind == Kstring) {
			st.ellipsis = 1;
			st.ellipsistext = t.s;
			if(t.s == "")
				st.ellipsis = 2;
		} else if(t.kind == Kident && (t.s == "ellipsis" || t.s == "clip"))
			st.ellipsis = t.s == "ellipsis";
		else
			return 0;
	"text-decoration-line" =>
		dl := 0;
		x := nows(v);
		for(k := 0; k < len x; k++) {
			if(x[k].kind != Kident)
				return 0;
			case lower(x[k].s) {
			"underline" => dl |= TDunder;
			"overline" => dl |= TDover;
			"line-through" => dl |= TDthrough;
			"blink" => dl |= TDblink;
			"spelling-error" => dl |= TDspelling;
			"grammar-error" => dl |= TDgrammar;
			"none" => ;
			* => return 0;
			}
		}
		st.decoration = dl;
	"text-decoration-thickness" =>
		l := kw(Lauto);
		if(id == "from-font")
			l = kw(Lnormal);
		else if(id != "auto") {
			ok: int;
			(ok, l) = length(v, ctx);
			if(!ok)
				return 0;
		}
		if(id != "auto" && id != "from-font")
			l = zeropct(v, l);
		if(st.td == nil)
			st.td = ref Tdeco(l, nil);
		else
			st.td = ref Tdeco(l, st.td.inset);
	"text-decoration-inset" =>
		x := nows(v);
		if(len x == 0 || len x > 2)
			return 0;
		a := array[2] of Len;
		if(id == "auto" && len x == 1)
			a[0] = a[1] = kw(Lauto);
		else {
			for(k := 0; k < len x; k++) {
				(ok, l) := length(x[k:k+1], ctx);
				if(!ok)
					return 0;
				a[k] = l;
			}
			if(len x == 1)
				a[1] = a[0];
		}
		if(st.td == nil)
			st.td = ref Tdeco(kw(Lauto), a);
		else
			st.td = ref Tdeco(st.td.thick, a);
	"text-underline-offset" =>
		l := kw(Lauto);
		if(id != "auto") {
			ok: int;
			(ok, l) = length(v, ctx);
			if(!ok)
				return 0;
		}
		st.tu = tunderof(st);
		if(id != "auto")
			l = zeropct(v, l);
		st.tu.off = l;
	"text-underline-position" or "text-decoration-skip-ink" or "text-decoration-skip-spaces" or "text-emphasis-position" =>
		x := nows(v);
		b := 0;
		seen := 0;
		if(len x == 0)
			return 0;
		for(k := 0; k < len x; k++) {
			if(x[k].kind != Kident)
				return 0;
			(ok, c, g) := undervalue(nm, lower(x[k].s));
			if(!ok || seen & g)
				return 0;
			seen |= g;
			b |= c;
		}
		if(nm == "text-emphasis-position" && !(seen & 1))
			return 0;	# over or under is required
		st.tu = tunderof(st);
		case nm {
		"text-underline-position" => st.tu.pos = b;
		"text-decoration-skip-ink" => st.tu.ink = b;
		"text-decoration-skip-spaces" => st.tu.sp = b;
		"text-emphasis-position" => st.tu.epos = b;
		}
	"ruby-position" or "-webkit-ruby-position" =>
		case id {
		"over" or "before" or "alternate" =>	st.rubyp &= ~RPunder;
		"under" or "after" =>	st.rubyp |= RPunder;
		* =>
			return 0;
		}
	"initial-letter" =>
		x := nows(v);
		if(len x == 1 && id == "normal") {
			(st.ilsize, st.ilsink) = (0.0, 0);
			break;
		}
		if(len x == 0 || len x > 2)
			return 0;
		sink := 0;
		at := 0;
		for(k := 0; k < len x; k++)
			if(x[k].kind == Kident) {
				if(sink != 0)
					return 0;
				case lower(x[k].s) {
				"drop" =>	sink = -1;
				"raise" =>	sink = -2;
				* =>	return 0;
				}
				at = 1 - k;
			}
		if(at >= len x)
			return 0;
		(sok, size) := number(x[at:at+1], ctx);
		if(!sok || size < 1.0)
			return 0;
		if(sink == 0 && len x == 2) {
			(nok, r) := number(x[1:], ctx);
			if(!nok || x[1].kind == Knumber && r != real int r)
				return 0;
			sink = int r;
			if(sink < 1) {
				if(x[1].kind == Knumber)
					return 0;
				sink = 1;
			}
		}
		(st.ilsize, st.ilsink) = (size, sink);
	"text-box-trim" =>
		case id {
		"none" =>	st.tbtrim = 0;
		"trim-start" =>	st.tbtrim = 1;
		"trim-end" =>	st.tbtrim = 2;
		"trim-both" =>	st.tbtrim = 3;
		* =>
			return 0;
		}
	"text-box-edge" =>
		x := nows(v);
		if(len x == 1 && id == "auto") {
			st.tbedge = 0;
			break;
		}
		if(len x == 0 || len x > 2)
			return 0;
		n := 0;
		case lower(x[0].s) {
		"text" =>	n = TEtext;
		"cap" =>	n = TEcap;
		"ex" =>	n = TEex;
		* =>
			return 0;
		}
		if(len x == 1) {
			if(n != TEtext)
				return 0;
		} else
			case lower(x[1].s) {
			"text" =>	;
			"alphabetic" =>	n |= TEalpha;
			* =>
				return 0;
			}
		st.tbedge = n;
	"interest-delay-start" or "interest-delay-end" =>
		t := -1.0;	# normal
		if(id != "normal") {
			w := trim(v);
			if(len w != 1 || w[0].kind != Kfunction && (w[0].kind != Kdimension || w[0].n < 0.0 || lower(w[0].s) != "s" && lower(w[0].s) != "ms"))
				return 0;
			t = fmax(0.0, seconds(w));
		}
		if(nm == "interest-delay-start")
			st.interest = (t, st.interest.t1);
		else
			st.interest = (st.interest.t0, t);
	"interpolate-size" =>
		case id {
		"allow-keywords" =>	st.kwsizes = 1;
		"numeric-only" =>	st.kwsizes = 0;
		* =>	return 0;
		}
	"ruby-align" =>
		n := 0;
		case id {
		"space-around" =>	;
		"start" =>	n = RPstart;
		"center" =>	n = RPcenter;
		"space-between" =>	n = RPbetween;
		* =>
			return 0;
		}
		st.rubyp = st.rubyp & ~RPalign | n;
	"ruby-overhang" =>
		n := 0;
		case id {
		"auto" =>	;
		"none" =>	n = RPnohang;
		"spaces" =>	n = RPspaces;
		* =>
			return 0;
		}
		st.rubyp = st.rubyp & ~(RPnohang|RPspaces) | n;
	"text-emphasis-style" =>
		x := nows(v);
		sh := 0;
		mark := "";
		fillk := 0;
		if(len x == 0 || len x > 2)
			return 0;
		if(len x == 1 && x[0].kind == Kstring) {
			mark = x[0].s;
			if(len mark > 0) {
				# its first character, with the marks on it
				e := 1;
				while(e < len mark && (mark[e] >= 16r300 && mark[e] <= 16r36F || mark[e] >= 16rFE00 && mark[e] <= 16rFE0F))
					e++;
				mark = mark[0:e];
			}
		} else if(id != "none" || len x != 1) {
			for(k := 0; k < len x; k++) {
				if(x[k].kind != Kident)
					return 0;
				n := 0;
				case lower(x[k].s) {
				"filled" or "open" =>
					if(fillk)
						return 0;
					fillk = 1 + (lower(x[k].s) == "open");
					continue;
				"dot" =>	n = EMdot;
				"circle" =>	n = EMcircle;
				"double-circle" =>	n = EMdcircle;
				"triangle" =>	n = EMtriangle;
				"sesame" =>	n = EMsesame;
				* =>	return 0;
				}
				if(sh)
					return 0;
				sh = n;
			}
			if(sh == 0)
				sh = EMauto;
			if(fillk == 2)
				sh |= EMopen;
		}
		st.tu = tunderof(st);
		(st.tu.mark, st.tu.shape) = (mark, sh);
	"text-decoration-style" =>
		case id {
		"solid" => st.decorationstyle = Bsolid;
		"double" => st.decorationstyle = Bdouble;
		"dotted" => st.decorationstyle = Bdotted;
		"dashed" => st.decorationstyle = Bdashed;
		"wavy" => st.decorationstyle = Bgroove;
		* => return 0;
		}
	"vertical-align" =>
		case id {
		"baseline" => st.valign = VAbaseline;
		"top" => st.valign = VAtop;
		"middle" => st.valign = VAmiddle;
		"-webkit-baseline-middle" => st.valign = VAbasemid;
		"bottom" => st.valign = VAbottom;
		"text-top" => st.valign = VAtexttop;
		"text-bottom" => st.valign = VAtextbottom;
		"sub" => st.valign = VAsub;
		"super" => st.valign = VAsuper;
		* =>
			(ok, l) := length(v, ctx);
			if(!ok)
				return 0;
			st.valign = VAlen;
			st.valignlen = px(l.resolve(lineheightpx(st)));
			st.vasaid = l;
			st.valignlen.pct = l.pct;	# (resolved, but said: text-fit scales a percentage and not a length)
		}
	"direction" =>
		case id {
		"ltr" => st.dirrtl = 0;
		"rtl" => st.dirrtl = 1;
		* => return 0;
		}
	"writing-mode" =>
		# (and SVG 1.1's values, which CSS takes as these)
		case id {
		"horizontal-tb" or "lr" or "lr-tb" or "rl" or "rl-tb" => st.wmode = WMhtb;
		"vertical-rl" or "tb" or "tb-rl" => st.wmode = WMvrl;
		"vertical-lr" => st.wmode = WMvlr;
		"sideways-rl" => st.wmode = WMsrl;
		"sideways-lr" => st.wmode = WMslr;
		* => return 0;
		}
	"text-combine-upright" or "-webkit-text-combine" =>
		case id {
		"none" => st.tcombine = 0;
		"all" =>
			if(nm != "text-combine-upright")
				return 0;
			st.tcombine = 1;
		"horizontal" =>
			if(nm == "text-combine-upright")
				return 0;
			st.tcombine = 1;
		* => return 0;
		}
	"text-orientation" =>
		case id {
		"mixed" => st.torient = 0;
		"upright" => st.torient = 1;
		"sideways" or "sideways-right" => st.torient = 2;
		* => return 0;
		}
	"unicode-bidi" =>
		case id {
		"normal" => st.unicodebidi = UBnormal;
		"embed" => st.unicodebidi = UBembed;
		"isolate" => st.unicodebidi = UBisolate;
		"bidi-override" => st.unicodebidi = UBoverride;
		"isolate-override" => st.unicodebidi = UBisolateoverride;
		"plaintext" => st.unicodebidi = UBplaintext;
		* => return 0;
		}
	"zoom" =>
		(ok, nil) := zoomvalue(v, ctx);
		return ok;	# (taken by cascade)
	"tab-size" =>
		# a number of spaces, or a length (kept negated: px)
		(ok, n) := number(v, ctx);
		if(ok) {
			if(n < 0.0)
				return 0;
			st.tabsize = n;
		} else {
			(okl, l) := length(v, ctx);
			if(!okl || l.pct != 0.0 || l.px < 0.0)
				return 0;
			st.tabsize = -l.px;
		}
	"list-style-type" =>
		x := trim(v);
		if(len x != 1)
			return 0;
		st.listglyph = 0;
		if(x[0].kind == Kstring)
			st.liststyle = "\"" + x[0].s;
		else if((cn := counterstyle(x[0])) != nil)
			st.liststyle = cn;
		else
			return 0;
	"list-style-position" =>
		case id {
		"inside" => st.listinside = 1;
		"outside" => st.listinside = 0;
		* => return 0;
		}
	"list-style-image" =>
		if(id == "none")
			st.listimage = nil;
		else {
			x := trim(v);
			if(len x != 1 || (x[0].kind != Kurl && x[0].kind != Kfunction))
				return 0;
			st.listimage = x[0];
			if(x[0].kind == Kfunction && suffix(lower(x[0].s), "gradient"))
				st.listimage = lentoks(x, ctx)[0];
		}
	"content" =>
		x := trim(v);
		if(id == "normal" || id == "none") {
			st.content = nil;
			st.cset &= ~2;
			if(id == "none")
				st.cset |= 2;
		} else {
			for(k := 0; k < len x; k++)
				if(x[k].kind == Kfunction && !ctrfnok(x[k]))
					return 0;
			st.content = x;
			st.cset &= ~2;
		}
	"quotes" =>
		if(id == "none")
			st.quotes = array[0] of string;
		else if(id == "auto")
			st.quotes = nil;
		else {
			x := nows(v);
			if(len x % 2 != 0)
				return 0;
			q := array[len x] of string;
			for(k := 0; k < len x; k++) {
				if(x[k].kind != Kstring)
					return 0;
				q[k] = x[k].s;
			}
			st.quotes = q;
		}
	"counter-reset" =>
		st.counterreset = counters(v, ctx);
	"counter-increment" =>
		st.counterincrement = counters(v, ctx);
	"counter-set" =>
		st.counterset = counters(v, ctx);
	"flex-direction" =>
		case id {
		"row" => st.flexdir = 0;
		"row-reverse" => st.flexdir = 1;
		"column" => st.flexdir = 2;
		"column-reverse" => st.flexdir = 3;
		* => return 0;
		}
	"flex-wrap" =>
		# nowrap | [wrap | wrap-reverse] || balance (Flexbox 2 §5.2)
		(w, bal) := (-1, 0);
		x := nows(v);
		for(i := 0; i < len x; i++) {
			if(x[i].kind != Kident)
				return 0;
			case lower(x[i].s) {
			"nowrap" =>
				if(len x != 1)
					return 0;
				w = 0;
			"wrap" or "wrap-reverse" =>
				if(w >= 0)
					return 0;
				w = 1;
				if(lower(x[i].s) == "wrap-reverse")
					w = 2;
			"balance" =>
				if(bal)
					return 0;
				bal = 1;
			* =>
				return 0;
			}
		}
		if(len x == 0)
			return 0;
		if(w < 0)
			w = 1;
		st.flexwrap = w;
		st.flexbalance = bal;
	"flex-grow" or "flex-shrink" =>
		(ok, n) := number(v, ctx);
		if(!ok || n < 0.0)
			return 0;
		if(nm == "flex-grow")
			st.grow = n;
		else
			st.shrink = n;
	"order" =>
		(ok, n) := integer(v, ctx);
		if(!ok)
			return 0;
		st.order = n;
	"justify-content" or "align-items" or "align-self" or "align-content" or "justify-items" or "justify-self" =>
		a := alignment(nows(v));
		if(a < 0 || a == ALanchor && nm != "align-self" && nm != "justify-self")
			return 0;
		if(a == ALauto && nm != "align-self" && nm != "justify-self")
			return 0;
		if((a == ALleft || a == ALright) && nm[0] == 'a')
			return 0;	# (only what is along the lines has a left and a right)
		bit := 0;
		case nm {
		"justify-content" => st.justifycontent = a; bit = 2;
		"align-items" => st.alignitems = a; bit = 4 << 16;
		"align-self" => st.alignself = a; bit = 4;
		"align-content" => st.aligncontent = a; bit = 1;
		"justify-items" => st.justifyitems = a; bit = 8 << 16;
		"justify-self" => st.justifyself = a; bit = 8;
		}
		if(sawsafe)
			st.safe |= bit;
		else
			st.safe &= ~bit;
		if(sawunsafe)
			st.unsafe |= bit;
		else
			st.unsafe &= ~bit;
		# bit << 4: its start or end is the writing mode's, not the
		# flex line's (start, not flex-start: Align 3 §4.2), which a
		# reversed flex direction does not swap
		if(sawwm)
			st.safe |= bit << 4;
		else
			st.safe &= ~(bit << 4);
		# bit << 8: self-start or self-end, the item's own direction's
		if(sawself)
			st.safe |= bit << 8;
		else
			st.safe &= ~(bit << 8);
		if(nm == "justify-items") {
			st.safe &= ~(JIlegacy | JIsaid);
			if(sawlegacy && a != ALnormal)
				st.safe |= JIlegacy;
			if(!sawlegacy || a != ALnormal)
				st.safe |= JIsaid;
		}
		if(bit == 1) {
			st.safe &= ~16r1000;
			if(sawunsafe)
				st.safe |= 16r1000;
		}
	"column-rule-width" or "row-rule-width" or "column-rule-style" or "row-rule-style" or
	"column-rule-color" or "row-rule-color" or "column-rule-break" or "row-rule-break" or
	"column-rule-visibility-items" or "row-rule-visibility-items" or
	"column-rule-inset-cap-start" or "column-rule-inset-cap-end" or "column-rule-inset-junction-start" or "column-rule-inset-junction-end" or
	"row-rule-inset-cap-start" or "row-rule-inset-cap-end" or "row-rule-inset-junction-start" or "row-rule-inset-junction-end" =>
		if(!setrule(st, nm, v, ctx))
			return 0;
		if(nm == "column-rule-color" || nm == "row-rule-color") {
			x := nows(v);
			if(len x == 1 && x[0].kind == Kfunction && lower(x[0].s) == "repeat" && (l := splitcommas(x[0].kids)) != nil && len l == 2)
				x = nows(hd tl l);
			setexact(st, nm, x);	# (the only one, if it is: cssom's rulevals)
		}
	"rule-overlap" =>
		case id {
		"row-over-column" =>	st.ruleover = 0;
		"column-over-row" =>	st.ruleover = 1;
		* =>	return 0;
		}
	"row-gap" or "column-gap" =>
		l: Len;
		if(id == "normal")
			l = kw(Lnormal);
		else {
			ok: int;
			(ok, l) = length(v, ctx);
			if(!ok)
				return 0;
			if(l.kind == Lpx && (l.px < 0.0 && l.pct <= 0.0 || l.pct < 0.0 && l.px <= 0.0)) {
				if(len (tv := trim(v)) != 1 || tv[0].kind != Kfunction)
					return 0;	# (none is negative)
				l = Len(Style->Lpx, 0.0, 0.0, nil);
			}
		}
		if(nm == "row-gap")
			st.rowgap = l;
		else
			st.colgap = l;
	"grid-template-columns" or "grid-template-rows" or "grid-auto-columns" or "grid-auto-rows" =>
		x := trim(v);
		sub := 0;
		if(len x > 0 && x[0].kind == Kident && lower(x[0].s) == "subgrid" && nm[5] == 't') {
			sub = 1;	# subgrid: what follows names its lines
			x = trim(x[1:]);
		}
		if(id == "none")
			x = nil;
		else
			x = notunder0(lentoks(x, ctx));
		case nm {
		"grid-template-columns" =>
			st.gridcols = x;
			st.subcols = sub;
		"grid-template-rows" =>
			st.gridrows = x;
			st.subrows = sub;
		"grid-auto-columns" => st.autocols = x;
		"grid-auto-rows" => st.autorows = x;
		}
	"grid-template-areas" =>
		if(id == "none") {
			st.gridareas = nil;
			return 1;
		}
		x := nows(v);
		a := array[len x] of string;
		for(k := 0; k < len x; k++) {
			if(x[k].kind != Kstring)
				return 0;
			a[k] = x[k].s;
		}
		st.gridareas = a;
	"grid-auto-flow" =>
		f := 0;
		x := nows(v);
		for(k := 0; k < len x; k++) {
			if(x[k].kind != Kident)
				return 0;
			case lower(x[k].s) {
			"row" => ;
			"column" => f |= 1;
			"dense" => f |= 2;
			* => return 0;
			}
		}
		st.autoflow = f;
	"grid-lanes-direction" =>
		f := 0;
		x := nows(v);
		for(k := 0; k < len x; k++) {
			if(x[k].kind != Kident)
				return 0;
			case lower(x[k].s) {
			"normal" => ;
			"row" => f |= 1;
			"column" => f |= 2;
			"fill-reverse" => f |= 4;
			"track-reverse" => f |= 8;
			* => return 0;
			}
		}
		if((f & 3) == 3)
			return 0;
		st.lanesdir = f;
	"flex-line-count" =>
		x := nows(v);
		if(len x != 1 || x[0].kind != Knumber || x[0].n < 1.0 || x[0].n != real int x[0].n)
			return 0;
		st.flexlines = int x[0].n;
	"grid-lanes-pack" =>
		case id {
		"normal" => st.lanespack = 0;
		"dense" => st.lanespack = 1;
		* => return 0;
		}
	"fit-tolerance" or "flow-tolerance" =>
		case id {
		"normal" => st.tolerance = kw(Lnormal);
		"infinite" => st.tolerance = kw(Lnone);
		* =>
			(ok, l) := length(v, ctx);
			if(!ok)
				return 0;
			if(l.kind == Lpx && (l.px < 0.0 && l.pct == 0.0 || l.pct < 0.0 && l.px == 0.0))
				l = px(0.0);	# (one worked out: as written it is refused)
			st.tolerance = l;
		}
	"grid-row-start" or "grid-row-end" or "grid-column-start" or "grid-column-end" =>
		(ok, g) := gridline(nows(v));
		if(!ok)
			return 0;
		case nm {
		"grid-row-start" => st.rowstart = g;
		"grid-row-end" => st.rowend = g;
		"grid-column-start" => st.colstart = g;
		"grid-column-end" => st.colend = g;
		}
	"-x-grid-area-name" =>
		st.gridarea = trim(v)[0].s;
	"table-layout" =>
		case id {
		"auto" => st.tablefixed = 0;
		"fixed" => st.tablefixed = 1;
		* => return 0;
		}
	"border-collapse" =>
		case id {
		"collapse" => st.collapse = 1;
		"separate" => st.collapse = 0;
		* => return 0;
		}
	"border-spacing" =>
		x := nows(v);
		if(len x < 1 || len x > 2)
			return 0;
		(ok, l) := length(x[0:1], ctx);
		if(!ok)
			return 0;
		u := l;
		if(len x == 2) {
			(ok, u) = length(x[1:2], ctx);
			if(!ok)
				return 0;
		}
		(st.spacingx, st.spacingy) = (l.px, u.px);
	"caption-side" =>
		st.captionbottom = id == "bottom";
	"empty-cells" =>
		st.hideempty = id == "hide";
	"column-count" =>
		if(id == "auto")
			st.colcount = 0;
		else {
			(ok, n) := integer(v, ctx);
			if(!ok || n < 1)
				return 0;
			st.colcount = n;
		}
	"column-fill" =>
		case id {
		"auto" => st.colfill = 1;
		"balance" or "balance-all" => st.colfill = 0;
		* => return 0;
		}
	"column-span" =>
		case id {
		"all" => st.colspan = 1;
		"none" => st.colspan = 0;
		* => return 0;
		}
	"column-height" =>
		(ok, l) := lenauto(v, ctx);
		if(!ok || l.kind == Style->Lpx && (l.px < 0.0 || l.pct != 0.0))
			return 0;
		st.colheight = l;
	"column-wrap" =>
		case id {
		"auto" => st.colwrap = 0;
		"wrap" => st.colwrap = 1;
		"nowrap" => st.colwrap = 2;
		* => return 0;
		}
	"column-width" =>
		(ok, l) := lenauto(v, ctx);
		if(!ok)
			return 0;
		st.colwidth = l;
	"object-view-box" =>
		if(id == "none") {
			st.viewbox = nil;
			return 1;
		}
		x := nows(v);
		if(len x != 1 || x[0].kind != Kfunction)
			return 0;
		case lower(x[0].s) {
		"inset" or "rect" or "xywh" =>
			sh := basicshape(lower(x[0].s), x[0].kids, ctx);
			if(sh == nil)
				return 0;
			st.viewbox = sh;
		* =>
			return 0;
		}
	"object-fit" =>
		case id {
		"fill" => st.objectfit = 0;
		"contain" => st.objectfit = 1;
		"cover" => st.objectfit = 2;
		"none" => st.objectfit = 3;
		"scale-down" => st.objectfit = 4;
		* => return 0;
		}
	"image-rendering" =>
		case id {
		"auto" or "smooth" or "high-quality" or "optimizequality" or "optimizespeed" => st.imgrend = 0;
		"pixelated" => st.imgrend = 1;
		"crisp-edges" or "-webkit-optimize-contrast" => st.imgrend = 2;
		* => return 0;
		}
	"image-orientation" =>
		# from-image, or none; an angle is taken as from-image, as
		# browsers take it
		case id {
		"none" => st.imgorient = 1;
		"from-image" => st.imgorient = 0;
		* =>
			x := nows(v);
			if(len x == 0 || x[0].kind != Kdimension && !(x[0].kind == Kident && lower(x[0].s) == "flip"))
				return 0;
			st.imgorient = 0;
		}
	"object-position" =>
		(ok, ox, oy) := position(nows(v), ctx);
		if(!ok)
			return 0;
		st.objx = ox;
		st.objy = oy;
	"cursor" =>
		x := nows(v);
		if(len x > 0 && x[len x - 1].kind == Kident)
			st.cursor = lower(x[len x - 1].s);
		if(len x > 1)	# (images first, which nothing here draws: what is said of them, as computed)
		{
			w := worked(v[0:], ctx);
			s := "";
			for(; len w > 0; w = w[1:])
				if(w[0].kind == Kurl && w[0].kids == nil && index(w[0].s, "\u0001", 0) < 0)
					s += "url(\"" + w[0].s + "\")";
				else
					s += css->tostring(w[0:1]);
			st.cursor = s;
		}
	"scrollbar-width" =>
		case id {
		"auto" => st.sbwidth = 0;
		"thin" => st.sbwidth = 1;
		"none" => st.sbwidth = 2;
		* => return 0;
		}
	"scrollbar-color" =>
		x := nows(v);
		if(len x == 1 && id == "auto") {
			st.sbcolor = nil;
			return 1;
		}
		if(len x != 2)
			return 0;
		(ok1, c1) := color(x[0:1]);
		(ok2, c2) := color(x[1:]);
		if(!ok1 || !ok2)
			return 0;
		st.sbcolor = array[] of {c1, c2};
	"caret-shape" =>
		case id {
		"auto" => st.caretshape = 0;
		"bar" => st.caretshape = 1;
		"block" => st.caretshape = 2;
		"underscore" => st.caretshape = 3;
		* => return 0;
		}
	"pointer-events" =>
		case id {
		"none" =>	st.pointer = PEnone;
		"visiblefill" =>	st.pointer = PEvfill;
		"visiblestroke" =>	st.pointer = PEvstroke;
		"visible" =>	st.pointer = PEvisible;
		"painted" =>	st.pointer = PEpainted;
		"fill" =>	st.pointer = PEfill;
		"stroke" =>	st.pointer = PEstroke;
		"all" =>	st.pointer = PEall;
		"visiblepainted" =>	st.pointer = PEvpainted;
		"bounding-box" =>	st.pointer = PEbox;
		* =>	st.pointer = PEauto;
		}
	"user-select" =>
		case id {
		"auto" =>
			st.usersel = 0;
			if(parent != nil && parent.usersel != 3)
				st.usersel = parent.usersel;
		"text" =>	st.usersel = 1;
		"none" =>	st.usersel = 2;
		"contain" =>	st.usersel = 3;
		"all" =>	st.usersel = 4;
		* =>	return 0;
		}
	"appearance" =>
		st.appearance = id != "none";
		if(id == "menulist-button")
			st.appearance = 3;	# a select's arrow, but not its look
		else if(id == "base-select" || id == "base")
			st.appearance = 4;	# (styleof makes it 0 and St.base)
	"scroll-marker-group" =>
		(sg, tabs) := (0, 0);
		for(i := 0; i < len v; i++)
			if(v[i].kind == Kident)
				case lower(v[i].s) {
				"before" => sg = 1;
				"after" => sg = 2;
				"tabs" => tabs = 1;
				"links" => ;
				"none" =>
					if(len v > 1)
						return 0;
				* => return 0;
				}
			else if(v[i].kind != Kws)
				return 0;
		(st.smgroup, st.smtabs) = (sg, tabs);
	"content-visibility" =>
		case id {
		"visible" => st.cvis = 0;
		"auto" =>
			st.cvis = 1;
			sawcvauto = 1;
		"hidden" =>
			st.cvis = 2;
			sawcvhidden = 1;
		* => return 0;
		}
	"scroll-snap-type" =>
		x := nows(v);
		if(len x < 1 || len x > 2 || x[0].kind != Kident)
			return 0;
		t := 0;
		case lower(x[0].s) {
		"none" =>
			if(len x > 1)
				return 0;
		"x" => t = SNx;
		"y" => t = SNy;
		"block" => t = SNblock;
		"inline" => t = SNinline;
		"both" => t = SNboth;
		"pair" => t = SNboth | SNpair;
		* => return 0;
		}
		if(len x == 2)
			case lower(x[1].s) {
			"mandatory" => t |= SNmandatory;
			"proximity" => ;
			* => return 0;
			}
		st.snaptype = t;
	"scroll-initial-target" =>
		st.initarget = len (x := nows(v)) == 1 && x[0].kind == Kident && lower(x[0].s) == "nearest";
	"scroll-snap-stop" =>
		st.snapstop = len (x := nows(v)) == 1 && x[0].kind == Kident && lower(x[0].s) == "always";
	"scroll-snap-align" =>
		x := nows(v);
		if(len x < 1 || len x > 2)
			return 0;
		t := 0;
		for(i := 0; i < 2; i++) {
			j := i;
			if(j >= len x)
				j = 0;
			a := 0;
			case lower(x[j].s) {
			"none" => ;
			"start" => a = 1;
			"end" => a = 2;
			"center" => a = 3;
			* => return 0;
			}
			t |= a << 2*i;
		}
		st.snapalign = t;
	"scroll-margin-top" or "scroll-margin-right" or "scroll-margin-bottom" or "scroll-margin-left" =>
		(ok, l) := length(v, ctx);
		if(!ok || l.kind != Lpx || l.pct != 0.0)
			return 0;
		a := array[4] of {* => 0};
		if(st.smargin != nil)
			a[0:] = st.smargin;
		a[sideof(nm)] = int l.px;
		st.smargin = a;
	"scroll-padding-top" or "scroll-padding-right" or "scroll-padding-bottom" or "scroll-padding-left" =>
		(ok, l) := lenauto(v, ctx);
		l = zeropct(v, l);
		if(ok && l.kind == Lpx && len (w := trim(v)) == 1 && w[0].kind == Kfunction) {	# (a calculation is brought within its range)
			if(l.pct == 0.0)
				l.px = fmax(l.px, 0.0);
			else if(l.px == 0.0)
				l.pct = fmax(l.pct, 0.0);
		}
		if(!ok || l.kind != Lpx && l.kind != Lauto && l.kind != Lcalc || l.kind == Lpx && (l.px < 0.0 && l.pct == 0.0 || l.pct < 0.0 && l.px == 0.0))
			return 0;
		a := array[4] of {* => kw(Lauto)};
		if(st.spadding != nil)
			a[0:] = st.spadding;
		a[sideof(nm)] = l;
		st.spadding = a;
	"anchor-name" or "anchor-scope" =>
		(ok, l) := dashedlist(v, nm == "anchor-scope");
		if(!ok)
			return 0;
		if(nm == "anchor-name")
			st.ancname = l;
		else
			st.ancscope = l;
	"position-anchor" =>
		x := nows(v);
		if(len x != 1 || x[0].kind != Kident)
			return 0;
		if(prefix(x[0].s, "--"))
			st.posanchor = x[0].s + anctree();
		else case id {
		"normal" => st.posanchor = nil;
		"auto" or "none" or "match-parent" => st.posanchor = id;
		* => return 0;
		}
	"position-area" =>
		a := positionarea(v);
		if(a < 0)
			return 0;
		st.posarea = a;
	"position-visibility" =>
		x := nows(v);
		b := 0;
		for(i := 0; i < len x; i++) {
			w := 0;
			if(x[i].kind == Kident)
				case lower(x[i].s) {
				"always" => w = PValways;
				"anchors-valid" or "anchor-valid" => w = PVvalid;
				"anchors-visible" or "anchor-visible" => w = PVvisible;
				"no-overflow" => w = PVnoover;
				}
			if(w == 0 || b & w || (b|w) & PValways && len x > 1)
				return 0;
			b |= w;
		}
		if(b == 0)
			return 0;
		st.posvis = b;
	"position-try-order" =>
		case id {
		"normal" => st.tryord = TOnormal;
		"most-width" => st.tryord = TOwidth;
		"most-height" => st.tryord = TOheight;
		"most-block-size" => st.tryord = TOblock;
		"most-inline-size" => st.tryord = TOinline;
		* => return 0;
		}
	"position-try-fallbacks" =>
		r: list of array of ref Tok;
		if(id != "none")
			for(l := splitcommas(v); l != nil; l = tl l) {
				x := nows(hd l);
				if(!tryok(x))
					return 0;
				r = x :: r;
			}
		st.tryf = nil;
		for(; r != nil; r = tl r)
			st.tryf = hd r :: st.tryf;
	"overflow-anchor" =>
		case id {
		"none" => st.noanchor = 1;
		"auto" => st.noanchor = 0;
		* => return 0;
		}
	"scroll-target-group" =>
		case id {
		"none" => st.stgroup = 0;
		"auto" => st.stgroup = 1;
		* => return 0;
		}
	"-x-ignored" =>
		;
	* =>
		return 0;	# unknown property: the declaration is ignored
	}
	return 1;
}

lineheightpx(st: ref St): real
{
	case st.lineheight.kind {
	Lnum =>
		return st.lineheight.px * st.fontsize;
	Lpx =>
		return st.lineheight.px;
	}
	if(fontnormal != nil && st.fontsize > 0.0) {
		n := fontnormal(st.family, st.weight, st.fontstyle != FSnormal, st.fontsize);
		if(n > 0.0)
			return n;
	}
	return st.fontsize * 1.2;
}

# whether the last display parsed was run-in (laid out as a block, or
# put in the block after it by the box tree)
sawrunin := 0;
sawruby := 0;	# RB*
sawinlineli := 0;

# a display keyword that is the whole value, or -1 beside others
dsolo(x: array of ref Tok, d: int): int
{
	if(len x != 1)
		return -1;
	return d;
}

display(x: array of ref Tok): int
{
	sawrunin = 0;
	sawruby = 0;
	sawinlineli = 0;
	outer := "";
	inner := "";
	li := 0;
	for(k := 0; k < len x; k++) {
		if(x[k].kind != Kident)
			return -1;
		s := lower(x[k].s);
		case s {
		"none" => return dsolo(x, Dnone);
		"contents" => return dsolo(x, Dcontents);
		"block" or "inline" or "run-in" =>
			if(outer != "")
				return -1;
			outer = s;
		"flow" or "flow-root" or "table" or "flex" or "grid" or "grid-lanes" or "ruby" or "math" =>
			if(inner != "")
				return -1;
			inner = s;
		"list-item" =>
			if(li)
				return -1;
			li = 1;
		"inline-block" => return dsolo(x, Dinlineblock);
		"inline-flex" or "-webkit-inline-flex" or "-webkit-inline-box" => return dsolo(x, Dinlineflex);
		"inline-grid" => return dsolo(x, Dinlinegrid);
		"inline-grid-lanes" => return dsolo(x, Dinlinegridlanes);
		"inline-table" => return dsolo(x, Dinlinetable);
		"-webkit-flex" => return dsolo(x, Dflex);
		"-webkit-box" or "-moz-box" => return dsolo(x, Dblock);
		"table-row-group" => return dsolo(x, Dtablerowgroup);
		"table-header-group" => return dsolo(x, Dtableheadergroup);
		"table-footer-group" => return dsolo(x, Dtablefootergroup);
		"table-row" => return dsolo(x, Dtablerow);
		"table-cell" => return dsolo(x, Dtablecell);
		"table-column-group" => return dsolo(x, Dtablecolumngroup);
		"table-column" => return dsolo(x, Dtablecolumn);
		"table-caption" => return dsolo(x, Dtablecaption);
		"ruby-text" =>
			if(len x == 1)
				sawruby = RBtext;
			return dsolo(x, Dinline);
		"ruby-base" or "ruby-base-container" or "ruby-text-container" => return dsolo(x, Dinline);
		* => return -1;	# (a keyword that is the whole value is alone: dsolo; flexbox_display's "flex inline-flex")
		}
	}
	if(inner == "ruby" && !li)
		sawruby = RBruby;
	if(inner == "math") {
		# math on what is not a MathML element is flow, inline unless
		# said otherwise (Display 3 §2.2; display-math-on-pseudo-elements-002)
		if(li)
			return -1;
		if(outer == "block")
			return Dmath;
		if(outer == "run-in")
			return -1;
		return Dinlinemath;
	}
	if(li && outer == "inline" && (inner == "" || inner == "flow" || inner == "flow-root")) {
		sawinlineli = 1;
		if(inner == "flow-root")
			return Dinlineblock;
		return Dinline;
	}
	if(li) {
		if(inner == "flow-root")
			sawinlineli = 2;	# a block flow-root list-item: a formatting context root
		return Dlistitem;
	}
	if(outer == "run-in" && (inner == "" || inner == "flow"))
		sawrunin = 1;
	if(outer == "inline") {
		case inner {
		"" or "flow" or "ruby" => return Dinline;
		"flow-root" => return Dinlineblock;
		"table" => return Dinlinetable;
		"flex" => return Dinlineflex;
		"grid" => return Dinlinegrid;
		"grid-lanes" => return Dinlinegridlanes;
		}
	}
	case inner {
	"flow-root" => return Dflowroot;
	"table" => return Dtable;
	"flex" => return Dflex;
	"grid" => return Dgrid;
	"grid-lanes" => return Dgridlanes;
	"ruby" => return Dinline;
	}
	return Dblock;
}

# whether the last alignment value parsed had the "safe" keyword
sawunsafe := 0;
sawsafe := 0;
sawwm := 0;
sawlegacy := 0;
sawself := 0;	# and self-start or self-end: the item's own direction's

alignment(x: array of ref Tok): int
{
	a := -1;
	sawsafe = sawunsafe = 0;
	sawwm = 0;
	sawself = 0;
	sawlegacy = 0;
	for(k := 0; k < len x; k++) {
		if(x[k].kind != Kident)
			return -1;
		case lower(x[k].s) {
		"normal" => a = ALnormal;
		"stretch" => a = ALstretch;
		"flex-start" => a = ALstart;
		"flex-end" => a = ALend;
		"start" or "self-start" =>
			a = ALstart;
			sawwm = 1;
			sawself = len x[k].s > 5;
		"end" or "self-end" =>
			a = ALend;
			sawwm = 1;
			sawself = len x[k].s > 3;
		"center" => a = ALcenter;
		"anchor-center" => a = ALanchor;
		"first" => ;
		"last" => a = ALlastbaseline;
		"baseline" =>
			if(a != ALlastbaseline)
				a = ALbaseline;
		"space-between" => a = ALbetween;
		"space-around" => a = ALaround;
		"space-evenly" => a = ALevenly;
		"left" => a = ALleft;
		"right" => a = ALright;
		"auto" => a = ALauto;
		"flow-start" => a = ALflowstart;
		"flow-end" => a = ALflowend;
		"safe" => sawsafe = 1;
		"unsafe" => sawunsafe = 1;
		"legacy" => sawlegacy = 1;
		* => return -1;
		}
	}
	if(a < 0 && sawlegacy && len x == 1)
		a = ALnormal;
	return a;
}

gridline(x: array of ref Tok): (int, Gline)
{
	g := Gline(0, 0, nil);
	for(k := 0; k < len x; k++) {
		t := x[k];
		case t.kind {
		Kident =>
			case lower(t.s) {
			"auto" => ;
			"span" => g.span = 1;
			* => g.name = t.s;
			}
		Knumber =>
			if(g.span) {
				g.span = int t.n;
				if(g.span < 1)
					g.span = 1;
			} else
				g.n = int t.n;
		Kfunction =>	# (one of the element's: sibling-index())
			if(ctxnow == nil || g.n != 0)
				return (0, g);
			(ok, n) := integer(x[k:k+1], ctxnow);
			if(!ok || n == 0)
				return (0, g);
			g.n = n;
		* =>
			return (0, g);
		}
	}
	if(g.span && g.n != 0) {
		g.span = g.n;
		if(g.span < 1)
			g.span = 1;	# (one worked out)
		g.n = 0;
	}
	if(g.span && g.name == nil && len x < 2)
		return (0, g);	# span alone is nothing (grid-placement-invalid-double-span-001)
	return (1, g);
}

counters(v: array of ref Tok, ctx: ref Ctx): array of ref Tok
{
	if(ident(v) == "none")
		return nil;
	v = nows(v);
	# a calc() for a value: its integer (calc-in-counter-001), in a
	# copy (the declaration's own tokens are every element's)
	c: array of ref Tok;
	for(i := 0; i < len v; i++)
		if(v[i].kind == Kfunction) {
			(ok, n) := integer(v[i:i+1], ctx);
			if(!ok)
				continue;
			if(c == nil) {
				c = array[len v] of ref Tok;
				c[0:] = v;
			}
			c[i] = ref Tok(Knumber, "", real n, 1, nil, nil);
		}
	if(c != nil)
		return c;
	return v;
}

# A calc(), min(), max() or clamp() lentoks left in a track list, its
# lengths px and percentages, as a Len to resolve against the grid's
# width (Notion's hero grid: calc(100% - 128px) and min()s of it, and
# a track layout could not read was no track, every line after it moved)
tracklen(t: ref Tok): (int, Len)
{
	if(t == nil || t.kind != Kfunction)
		return (0, px(0.0));
	env := lastenv;
	if(env == nil)
		env = ref Env(1024, 768, 1.0, 0, 0, 0, 0, 0, 0, 0, nil, 0, 0);
	e := calcexpr(t, ref Ctx(16.0, 16.0, 19.2, env, 1, nil, 400, 0, 1.0, 0, nil));
	if(e == nil)
		return (0, px(0.0));
	(lin, p, pc) := fold(e);
	if(lin)
		return (1, Len(Lpx, p, pc, nil));
	return (1, Len(Lcalc, 0.0, 0.0, e));
}

# Compute the lengths inside a token list (grid tracks, transforms) to
# px dimensions, leaving the structure for layout to interpret.
# track sizes with their lengths none under 0: a calculation's is held
# to its range (Values 4 10.12)
notunder0(v: array of ref Tok): array of ref Tok
{
	r := array[len v] of ref Tok;
	for(k := 0; k < len v; k++) {
		t := v[k];
		if((t.kind == Kdimension || t.kind == Kpercent) && t.n < 0.0)
			(t = ref *t).n = 0.0;
		else if(t.kind == Kfunction && (t.s == "minmax" || t.s == "fit-content" || t.s == "repeat"))
			(t = ref *t).kids = notunder0(t.kids);
		r[k] = t;
	}
	return r;
}

lentoks(v: array of ref Tok, ctx: ref Ctx): array of ref Tok
{
	r := array[len v] of ref Tok;
	for(k := 0; k < len v; k++) {
		t := v[k];
		if(t.kind == Kdimension) {
			(ok, p) := unit(t.n, t.s, ctx);
			if(ok)
				t = ref Tok(Kdimension, "px", p, 0, nil, nil);
		} else if(t.kind == Kfunction && (t.s == "sibling-index" || t.s == "sibling-count")) {
			# the element's, now: the image is drawn without it
			if((e := calcexpr(t, ctx)) != nil)
				t = ref Tok(Knumber, nil, e.px, 1, nil, nil);
		} else if(t.kind == Kfunction && ismath(t.s)) {
			e := calcexpr(t, ctx);
			if(e != nil) {
				(lin, p, pc) := fold(e);
				if(p != p)
					p = 0.0;	# (0 times infinity)
				if(pc != pc)
					pc = 0.0;
				if(lin && pc == 0.0 && haspct(t.kids))
					t = ref Tok(Kpercent, nil, 0.0, 0, nil, nil);
				else if(lin && pc == 0.0)
					t = ref Tok(Kdimension, "px", p, 0, nil, nil);
				else if(lin && p == 0.0)
					t = ref Tok(Kpercent, nil, pc, 0, nil, nil);
				else	# px and %: its lengths px now, for tracklen at layout
					t = ref Tok(t.kind, t.s, t.n, t.flag, lentoks(t.kids, ctx), t.raw);
			} else
				t = ref Tok(t.kind, t.s, t.n, t.flag, lentoks(t.kids, ctx), t.raw);	# (an angle's, say: what is in it, now)
		} else if(t.kids != nil)
			t = ref Tok(t.kind, t.s, t.n, t.flag, lentoks(t.kids, ctx), t.raw);
		r[k] = t;
	}
	return r;
}

familysaid: list of string;	# and what families was given, nil if that is what it answers
families(v: array of ref Tok): list of string
{
	r, said: list of string;
	familysaid = nil;
	differ := 0;
	for(l := splitcommas(v); l != nil; l = tl l) {
		x := nows(hd l);
		if(len x == 0)
			return nil;
		nm := "";
		for(k := 0; k < len x; k++) {
			case x[k].kind {
			Kstring =>
				if(len x != 1)
					return nil;	# a string is a name alone, not with identifiers (font-family-invalid-characters-006)
				nm = x[k].s;
				if(nm == "")
					nm = "\u0001";	# the empty name, a name as any other (font-palette-empty-font-family); "" is nil
				case lower(nm) {
				"serif" or "sans-serif" or "monospace" or "cursive" or "fantasy" or "math" or "emoji" or "fangsong" or
				"system-ui" or "ui-serif" or "ui-sans-serif" or "ui-monospace" or "ui-rounded" =>
					nm = "\"" + nm;	# quoted, a font's name and not the generic family (quoted-generic-ignored)
				}
			Kident =>
				if(nm != "")
					nm += " ";
				nm += x[k].s;
			* =>
				return nil;
			}
		}
		r = lower(nm) :: r;
		if(hd r != nm)
			case hd r {
			"serif" or "sans-serif" or "monospace" or "cursive" or "fantasy" or "math" or "emoji" or "fangsong" or "system-ui" =>
				nm = hd r;
			* =>
				differ = 1;
			}
		said = nm :: said;
	}
	o: list of string;
	for(; r != nil; r = tl r)
		o = hd r :: o;
	if(differ)
		for(; said != nil; said = tl said)
			familysaid = hd said :: familysaid;
	return o;
}

negsize(l: Len): int
{
	return l.kind == Lpx && l.e == nil && (l.px < 0.0 || l.pct < 0.0);
}

shadows(v: array of ref Tok, ctx: ref Ctx): array of ref Shadow
{
	parts := splitcommas(v);
	a := array[len parts] of ref Shadow;
	i := 0;
	for(; parts != nil; parts = tl parts) {
		x := nows(hd parts);
		s := ref Shadow(0.0, 0.0, 0.0, 0.0, Ccurrent, 0, nil);
		nl := 0;
		ncol := 0;
		for(k := 0; k < len x; k++) {
			if(x[k].kind == Kident && lower(x[k].s) == "inset") {
				if(s.inset)
					return nil;
				s.inset = 1;
				continue;
			}
			if(x[k].kind == Kident && lower(x[k].s) == "none")
				return nil;	# none alone, not in a list (box-shadow-invalid-001)
			(ok, l) := length(x[k:k+1], ctx);
			if(ok && l.kind == Lpx) {
				case nl++ {
				0 => s.x = l.px;
				1 => s.y = l.px;
				2 =>
					if(l.px < 0.0) {
						if(x[k].kind != Kfunction)
							return nil;	# a blur is never negative
						l.px = 0.0;	# (a calculation's is held to it)
					}
					s.blur = l.px;
				3 => s.spread = l.px;
				* => return nil;
				}
				continue;
			}
			(okc, c) := color(x[k:k+1]);
			if(!okc || ncol++ > 0)
				return nil;
			s.color = c;
			if(x[k].kind == Kfunction && !plaincolour(x[k]) && (s.exact = exactcolour(x[k], mixcur)) != nil && s.exact.legacy)
				s.exact = nil;
		}
		if(nl < 2)
			return nil;
		a[i++] = s;
	}
	return a;
}

# image-set()'s choice for a screen of one pixel per px: the option at
# 1x, else the least above it, else the most (Images 4 §2.2); nil if it
# is not right.  A string is a URL.
# resolutions as numbers of dppx, for calc()
resnums(v: array of ref Tok): array of ref Tok
{
	r := array[len v] of ref Tok;
	for(i := 0; i < len v; i++) {
		t := v[i];
		if(t.kind == Kdimension)
			case lower(t.s) {
			"x" or "dppx" => t = ref Tok(Knumber, nil, t.n, 0, nil, nil);
			"dpi" => t = ref Tok(Knumber, nil, t.n / 96.0, 0, nil, nil);
			"dpcm" => t = ref Tok(Knumber, nil, t.n * 2.54 / 96.0, 0, nil, nil);
			}
		else if(t.kids != nil)
			t = ref Tok(t.kind, t.s, t.n, t.flag, resnums(t.kids), t.raw);
		r[i] = t;
	}
	return r;
}

# v with the image each image-set() and light-dark() of images in it comes
# to, (0, nil) when one is not right; "none" where there is none to show
pickimages(v: array of ref Tok, ctx: ref Ctx): (int, array of ref Tok)
{
	r := v;
	for(i := 0; i < len v; i++) {
		if(v[i].kind != Kfunction)
			continue;
		t := v[i];
		case lower(t.s) {
		"image-set" or "-webkit-image-set" =>
			(ok, im) := imageset(t, ctx);
			if(!ok)
				return (0, nil);
			t = im;
		"light-dark" =>
			args := splitcommas(t.kids);
			if(len args != 2)
				continue;
			(l, d) := (nows(hd args), nows(hd tl args));
			if(len l == 1 && len d == 1 && (lightdarkimage(l[0]) || lightdarkimage(d[0])))
				;
			else if(len l != 1 || len d != 1 || !imagetok(l[0]) && !imagetok(d[0]) && (ident(l) != "none" || ident(d) != "none"))
				continue;	# (of colours)
			if(!imagetok(l[0]) && !lightdarkimage(l[0]) && ident(l) != "none" || !imagetok(d[0]) && !lightdarkimage(d[0]) && ident(d) != "none")
				return (0, nil);
			dark := schemedark;
			if(dark < 0 && lastenv != nil)
				dark = lastenv.dark;
			if(dark > 0)
				l = d;
			(ok, x) := pickimages(l, ctx);
			if(!ok)
				return (0, nil);
			t = x[0];
			while(t.kind == Kfunction && lower(t.s) == "light-dark") {
				(ok, x) = pickimages(array[] of {t}, ctx);
				if(!ok || x[0] == t)
					return (0, nil);
				t = x[0];
			}
			if(t.kind == Kident)	# (none: Color 5 7.1)
				t = trim(css->tokenize("image(transparent)"))[0];
		* =>
			if(!haslightdark(t.kids))
				continue;
			t = ref Tok(t.kind, t.s, t.n, t.flag, schemecolours(t.kids), t.raw);	# a gradient's colours
		}
		if(r == v) {
			r = array[len v] of ref Tok;
			r[0:] = v;
		}
		r[i] = t;
	}
	return (1, r);
}

# a light-dark() of images
lightdarkimage(t: ref Tok): int
{
	if(t.kind != Kfunction || lower(t.s) != "light-dark")
		return 0;
	for(l := splitcommas(t.kids); l != nil; l = tl l) {
		x := nows(hd l);
		if(len x != 1 || !imagetok(x[0]) && !lightdarkimage(x[0]) && ident(x) != "none")
			return 0;
	}
	return 1;
}

haslightdark(v: array of ref Tok): int
{
	for(i := 0; i < len v; i++)
		if(v[i].kind == Kfunction && lower(v[i].s) == "light-dark" || v[i].kids != nil && haslightdark(v[i].kids))
			return 1;
	return 0;
}

# v with each light-dark() the colour it is for the element's scheme
schemecolours(v: array of ref Tok): array of ref Tok
{
	r := array[len v] of ref Tok;
	for(i := 0; i < len v; i++) {
		t := v[i];
		r[i] = t;
		if(t.kids == nil)
			continue;
		k := schemecolours(t.kids);
		r[i] = ref Tok(t.kind, t.s, t.n, t.flag, k, t.raw);
		if(t.kind == Kfunction && lower(t.s) == "light-dark") {
			args := splitcommas(k);
			dark := schemedark;
			if(dark < 0 && lastenv != nil)
				dark = lastenv.dark;
			if(len args == 2 && dark > 0)
				args = tl args;
			if(args != nil && len (x := nows(hd args)) == 1)
				r[i] = x[0];
		}
	}
	return r;
}

imagetok(t: ref Tok): int
{
	if(t.kind == Kurl)
		return 1;
	if(t.kind != Kfunction)
		return 0;
	nm := lower(t.s);
	if(suffix(nm, "gradient") && nm[0] != '-')
		return gradstops(t);
	return nm == "url" || nm == "image" || nm == "image-set" || nm == "-webkit-image-set" || nm == "cross-fade" || nm == "-webkit-cross-fade" || suffix(nm, "gradient");
}

# whether a gradient's colour stops can be (CSS Images 4 3.4.3): each a
# colour with two places at most, and a hint, a place alone, only between
# two of them; the first of its arguments may say its shape instead
gradstops(t: ref Tok): int
{
	first := 1;
	stops := 0;
	hint := 1;	# (as none may begin them)
	for(l := splitcommas(t.kids); l != nil; l = tl l) {
		a := nows(hd l);
		if(len a == 0)
			return 0;
		places := 0;
		col := 0;
		for(i := 0; i < len a; i++)
			case a[i].kind {
			Knumber or Kpercent or Kdimension =>
				places++;
			Kfunction =>
				if(ismathfn(lower(a[i].s)))
					places++;
				else
					col++;
			* =>
				col++;
			}
		if(col == 0 && places == 1 && !first) {
			if(hint)
				return 0;
			hint = 1;
		} else if(first && !gradcolor(a)) {
			if(len a == 1 && a[0].kind == Kpercent)
				return 0;
		} else {
			if(col != 1 || places > 2 || !gradcolor(a))
				return 0;
			stops++;
			hint = 0;
		}
		first = 0;
	}
	return stops > 0 && !hint;
}

# whether a gradient's argument has a colour in it
gradcolor(a: array of ref Tok): int
{
	for(i := 0; i < len a; i++)
		if(a[i].kind == Khash || a[i].kind == Kident && lower(a[i].s) == "in")
			return a[i].kind == Khash;
	for(i = 0; i < len a; i++)
		if((a[i].kind == Kident || a[i].kind == Kfunction && !ismathfn(lower(a[i].s))) && iscolorv(a[i:i+1]))
			return 1;
	return 0;
}

imageset(t: ref Tok, ctx: ref Ctx): (int, ref Tok)
{
	best: ref Tok;
	bestres := 0.0;
	said: list of ref Tok;	# as computed, the last first: image, resolution, type
	for(opts := splitcommas(t.kids); opts != nil; opts = tl opts) {
		o := nows(hd opts);
		if(len o == 0)
			return (0, nil);
		im := o[0];
		case im.kind {
		Kstring =>
			im = ref Tok(Kurl, im.s, 0.0, 0, nil, nil);
		Kurl =>
			;
		Kfunction =>
			case lower(im.s) {
			"light-dark" =>
				(okl, x) := pickimages(array[] of {im}, ctx);
				if(!okl || x[0] == im)
					return (0, nil);
				im = x[0];
			"cross-fade" or "-webkit-cross-fade" =>
				(okl, x) := pickimages(im.kids, ctx);
				if(!okl)
					return (0, nil);
				im = ref Tok(im.kind, im.s, im.n, im.flag, x, im.raw);
			"url" =>
				;
			* =>
				if(!suffix(lower(im.s), "gradient"))
					return (0, nil);
			}
		* =>
			return (0, nil);
		}
		res := 1.0;
		ok := 1;
		typed: ref Tok;
		for(k := 1; k < len o; k++) {
			x := o[k];
			if(x.kind == Kfunction && ismathfn(lower(x.s))) {
				# a resolution worked out: x and dppx are one
				e := calcexpr(ref Tok(x.kind, x.s, x.n, x.flag, resnums(x.kids), x.raw), ctx);
				if(e == nil)
					return (0, nil);
				(lin, v, nil) := fold(e);
				if(!lin)
					return (0, nil);
				res = fmax(v, 0.0);	# (clamped to its range)
			} else if(x.kind == Kdimension) {
				case lower(x.s) {
				"x" or "dppx" => res = x.n;
				"dpi" => res = x.n / 96.0;
				"dpcm" => res = x.n * 2.54 / 96.0;
				* => return (0, nil);
				}
			} else if(x.kind == Kfunction && lower(x.s) == "type") {
				ty := "";
				typed = x;
				if(len x.kids > 0 && x.kids[0].kind == Kstring)
					ty = lower(x.kids[0].s);
				case ty {
				"image/png" or "image/jpeg" or "image/gif" or "image/webp" or "image/svg+xml" => ;
				* => ok = 0;	# a type it cannot draw: not a choice
				}
			} else
				return (0, nil);
		}
		if(res < 0.0)
			return (0, nil);	# (image-set-negative-resolution-rendering)
		if(typed == nil)
			typed = ref Tok(Kws, " ", 0.0, 0, nil, nil);
		said = typed :: ref Tok(Knumber, nil, res, 0, nil, nil) :: im :: said;
		if(!ok || res == 0.0)
			continue;	# (no image is drawn at no resolution)
		want := ctx.env.dpr;
		if(best == nil || bestres < want && res > bestres || bestres > want && res >= want && res < bestres)
			(best, bestres) = (im, res);
	}
	if(best == nil)
		best = ref Tok(Kurl, "data:,", 0.0, 0, nil, nil);	# an image that is none
	if(best.kind == Kurl && bestres != 1.0 && bestres != 0.0)
		best = ref Tok(Kurl, best.s, bestres, best.flag, best.kids, nil);	# (n: the image's pixels to a px: layout's imgres)
	if(best.kind == Kurl) {
		all := array[len said] of ref Tok;
		for(i := len all - 1; i >= 0; i--) {
			all[i] = hd said;
			said = tl said;
		}
		best = ref Tok(Kurl, best.s, best.n, best.flag, array[] of {ref Tok(Kfunction, "image-set", 0.0, 0, all, nil)}, nil);	# (what scripts are told: Cssom)
	}
	return (1, best);
}

# mask-image and the rest: the background longhands' grammar, on the
# mask layers, whose origin is the border box (Masking 1 §6.6)
maskboxes := 0;
masking := 0;

masklonghand(st: ref St, nm: string, v: array of ref Tok, ctx: ref Ctx): int
{
	(saved, said) := (st.bg, st.bgsaid);
	st.bg = st.mask;
	masking = 1;
	ok := bglonghand(st, "background-" + nm[len "mask-":], v, ctx);
	masking = 0;
	st.mask = st.bg;
	(st.bg, st.bgsaid) = (saved, said);
	return ok;
}

deforigin(): int
{
	if(masking)
		return BOXborder;
	return BOXpadding;
}

# The mask shorthand: the background shorthand's layers without a
# colour or an attachment, each with its mode and how it is composited.
mask(v: array of ref Tok): list of (string, array of ref Tok)
{
	all, modes, comps, clips: list of ref Tok;
	comma := ref Tok(Kcomma, ",", 0.0, 0, nil, nil);
	for(layers := splitcommas(v); layers != nil; layers = tl layers) {
		x := hd layers;
		mode := "match-source";
		comp := "add";
		boxes: list of string;
		noclip := 0;
		if(all != nil)
			all = comma :: all;
		for(i := 0; i < len x; i++) {
			if(x[i].kind == Kident)
				case (k := lower(x[i].s)) {
				"alpha" or "luminance" or "match-source" =>
					mode = k;
					continue;
				"add" or "subtract" or "intersect" or "exclude" =>
					comp = k;
					continue;
				"no-clip" =>
					noclip = 1;
					continue;
				"border-box" or "padding-box" or "content-box" or "fill-box" or "stroke-box" or "view-box" =>
					boxes = k :: boxes;
					continue;
				}
			all = x[i] :: all;
		}
		if(boxes == nil)
			boxes = "border-box" :: nil;
		if(len boxes > 2)
			return nil;
		for(b := boxes; b != nil; b = tl b)
			if(tl b == nil)
				all = ref Tok(Kident, hd b, 0.0, 0, nil, nil) :: all;
		cb := hd boxes;	# the last said is the clip
		if(noclip)
			cb = "no-clip";
		if(modes != nil) {
			modes = comma :: modes;
			comps = comma :: comps;
			clips = comma :: clips;
		}
		modes = ref Tok(Kident, mode, 0.0, 0, nil, nil) :: modes;
		comps = ref Tok(Kident, comp, 0.0, 0, nil, nil) :: comps;
		clips = ref Tok(Kident, cb, 0.0, 0, nil, nil) :: clips;
	}
	maskboxes = 1;	# (SVG's boxes too)
	r := background(toarray(all));
	maskboxes = 0;
	if(r == nil)
		return nil;
	out := ("mask-mode", toarray(modes)) :: ("mask-composite", toarray(comps)) :: ("mask-clip", toarray(clips)) :: nil;
	for(; r != nil; r = tl r)
		case (hd r).t0 {
		"background-color" or "background-attachment" or "background-clip" =>
			;
		* =>
			out = ("mask-" + (hd r).t0[len "background-":], (hd r).t1) :: out;
		}
	return out;
}

# d's background layers with one longhand taken from s's (inherit,
# initial): that one alone, the others d's own (background-position-150);
# the image list says how many layers there are
bgcopy(d, s: array of ref Bg, nm: string): array of ref Bg
{
	if(d == s)
		return d;
	if(nm == "background-image" && d == nil || s == nil && d == nil)
		return s;
	nl := 1;
	if(nm == "background-image") {
		if(s != nil)
			nl = len s;
	} else if(d != nil)
		nl = len d;
	r := array[nl] of ref Bg;
	for(k := 0; k < nl; k++) {
		if(d != nil)
			r[k] = ref *d[k % len d];
		else
			r[k] = ref Bg(nil, Rrepeat, Rrepeat, px(0.0), px(0.0), kw(Lauto), kw(Lauto), BOXborder, deforigin(), 0, 0, 0, 0, 0, 0);
		f := ref Bg(nil, Rrepeat, Rrepeat, px(0.0), px(0.0), kw(Lauto), kw(Lauto), BOXborder, deforigin(), 0, 0, 0, 0, 0, 0);
		if(s != nil)
			f = s[k % len s];
		b := r[k];
		case nm {
		"background-image" => b.img = f.img;
		"background-repeat" => b.rx = f.rx; b.ry = f.ry;
		"background-position" => b.posx = f.posx; b.posy = f.posy;
		"background-position-x" => b.posx = f.posx;
		"background-position-y" => b.posy = f.posy;
		"background-size" => b.sizex = f.sizex; b.sizey = f.sizey;
		"background-attachment" => b.attfixed = f.attfixed; b.attlocal = f.attlocal;
		"background-origin" =>
			b.origin = f.origin;
			b.boxsaid = b.boxsaid & ~15 | f.boxsaid & 15;
		"background-clip" =>
			b.clip = f.clip;
			b.boxsaid = b.boxsaid & 15 | f.boxsaid & ~15;
		"background-blend-mode" => b.blend = f.blend;
		"background-mode" => b.mode = f.mode;	# (a mask's)
		"background-composite" => b.comp = f.comp;
		}
	}
	return r;
}

bglonghand(st: ref St, nm: string, v: array of ref Tok, ctx: ref Ctx): int
{
	nl := len st.bg;
	if(!bglonghand0(st, nm, v, ctx))
		return 0;
	if(nm == "background-image" || masking)
		return 1;
	n := len splitcommas(v);
	if(nl == 0)
		nl = n;
	said := st.bg[0:n];
	if(nl != len st.bg)
		st.bg = st.bg[0:nl];
	l := st.bgsaid;
	if(l == nil && n == nl && n == 1)
		return 1;	# (the usual)
	if(nm == "background-position")
		l = (nm + "-x", said) :: (nm + "-y", said) :: l;
	else
		l = (nm, said) :: l;
	st.bgsaid = nil;
	for(; l != nil; l = tl l) {	# (one of each)
		for(o := st.bgsaid; o != nil; o = tl o)
			if((hd o).t0 == (hd l).t0)
				break;
		if(o == nil)
			st.bgsaid = hd l :: st.bgsaid;
	}
	return 1;
}

bglonghand0(st: ref St, nm: string, v: array of ref Tok, ctx: ref Ctx): int
{
	vals := splitcommas(v);
	n := len vals;
	if(n == 0)
		return 0;
	# the image list says how many layers there are; the other lists
	# are repeated to fill them (Backgrounds 3 §2.3)
	nl := n;
	if(nm != "background-image" && st.bg != nil)
		nl = len st.bg;
	if(nl < n && !masking)
		nl = n;	# (bglonghand takes off what is more than the images)
	nb := array[nl] of ref Bg;
	for(k := 0; k < nl; k++) {
		if(st.bg != nil)
			nb[k] = ref *st.bg[k % len st.bg];	# the lists set so far repeat
		else
			nb[k] = ref Bg(nil, Rrepeat, Rrepeat, px(0.0), px(0.0), kw(Lauto), kw(Lauto), BOXborder, deforigin(), 0, 0, 0, 0, 0, 0);
	}
	st.bg = nb;
	layers := array[n] of array of ref Tok;
	for(k = 0; vals != nil; vals = tl vals)
		layers[k++] = nows(hd vals);
	for(k = 0; k < nl; k++) {
		x := layers[k % n];
		b := st.bg[k];
		if(len x == 0)
			return 0;
		case nm {
		"background-image" =>
			if(len x != 1)
				return 0;	# one image a layer (background-image-005: "url() repeat")
			if(x[0].kind == Kident && lower(x[0].s) == "none")
				b.img = nil;
			else if(x[0].kind == Kfunction && (lower(x[0].s) == "image-set" || lower(x[0].s) == "-webkit-image-set")) {
				(ok, im) := imageset(x[0], ctx);
				if(!ok)
					return 0;
				b.img = nil;	# no choice it can show: none
				if(im != nil)
					b.img = lentoks(array[] of {im}, ctx)[0];
			} else if(x[0].kind == Kurl || x[0].kind == Kfunction) {
				if(!gradok(x[0]) || (im := plainimage(x[0])) == nil)
					return 0;
				b.img = lentoks(array[] of {im}, ctx)[0];
			} else
				return 0;
		"background-repeat" =>
			rx, ry: int;
			case lower(x[0].s) {
			"repeat-x" => (rx, ry) = (Rrepeat, Rnorepeat);
			"repeat-y" => (rx, ry) = (Rnorepeat, Rrepeat);
			* =>
				rx = repeat(x[0]);
				ry = rx;
				if(len x > 1)
					ry = repeat(x[1]);
			}
			if(rx < 0 || ry < 0)
				return 0;
			b.rx = rx;
			b.ry = ry;
		"background-position" or "background-position-x" or "background-position-y" =>
			y := x;
			if(nm != "background-position" && len x == 2 && x[0].kind == Kident) {
				# an edge and an offset from it (Backgrounds 4 §2.5): as
				# the pair the shorthand takes, the other axis centred
				# (clip-border-area-border-shape-background-position)
				e := lower(x[0].s);
				if(nm == "background-position-x" && e != "left" && e != "right" ||
				   nm == "background-position-y" && e != "top" && e != "bottom")
					return 0;
				y = array[] of {x[0], x[1], ref Tok(Kident, "center", 0.0, 0, nil, nil)};
			}
			if(nm == "background-position-y" && len x == 1)
				y = array[] of {ref Tok(Kident, "center", 0.0, 0, nil, nil), x[0]};
			(ok, px, py) := position(y, ctx);
			if(!ok)
				return 0;
			if(nm == "background-position-y" && (len y == 3 && len x == 2 || len x == 1))
				px = py;
			if(nm != "background-position-y")
				b.posx = px;
			if(nm == "background-position-y")
				b.posy = px;
			else if(nm == "background-position")
				b.posy = py;
		"background-size" =>
			if(x[0].kind == Kident && lower(x[0].s) == "cover") {
				b.sizex = Len(Lcontent, -1.0, 0.0, nil);
				b.sizey = kw(Lauto);
			} else if(x[0].kind == Kident && lower(x[0].s) == "contain") {
				b.sizex = Len(Lcontent, -2.0, 0.0, nil);
				b.sizey = kw(Lauto);
			} else {
				(ok, l) := lenauto(x[0:1], ctx);
				if(!ok || negsize(l) && x[0].kind != Kfunction || len x > 2)
					return 0;	# a negative size is invalid (background-size-with-negative-value)
				b.sizex = zeropct(x[0:1], l);
				b.sizey = kw(Lauto);
				if(len x > 1) {
					(ok, l) = lenauto(x[1:2], ctx);
					if(!ok || negsize(l) && x[1].kind != Kfunction)
						return 0;
					b.sizey = zeropct(x[1:2], l);
				}
			}
		"background-mode" =>
			if(len x != 1 || x[0].kind != Kident)
				return 0;
			case lower(x[0].s) {
			"match-source" =>	b.mode = MMmatch;
			"alpha" =>	b.mode = MMalpha;
			"luminance" =>	b.mode = MMluminance;
			* =>	return 0;
			}
		"background-composite" =>
			if(len x != 1 || x[0].kind != Kident)
				return 0;
			case lower(x[0].s) {
			"add" =>	b.comp = MCadd;
			"subtract" =>	b.comp = MCsubtract;
			"intersect" =>	b.comp = MCintersect;
			"exclude" =>	b.comp = MCexclude;
			* =>	return 0;
			}
		"background-blend-mode" =>
			if(len x != 1 || x[0].kind != Kident || (bm := blendmode(lower(x[0].s))) < 0 || bm == BMplus)
				return 0;
			b.blend = bm;
		"background-attachment" =>
			b.attfixed = lower(x[0].s) == "fixed";
			b.attlocal = lower(x[0].s) == "local";
		"background-origin" or "background-clip" =>
			bx, bs: int;
			bs = 0;
			case lower(x[0].s) {
			"no-clip" or "fill-box" or "stroke-box" or "view-box" =>
				if(!masking || lower(x[0].s) == "no-clip" && nm != "background-clip")
					return 0;
				case lower(x[0].s) {
				"no-clip" =>	bx = BOXnone;
				"fill-box" =>	(bx, bs) = (BOXcontent, 1);	# (as SVG's boxes are CSS's: Masking 1 §6.5)
				"view-box" =>	(bx, bs) = (BOXview, 3);
				* =>	(bx, bs) = (BOXborder, 2);
				}
			"border-box" => bx = BOXborder;
			"padding-box" => bx = BOXpadding;
			"content-box" => bx = BOXcontent;
			"text" => bx = BOXtext;
			"border-area" => bx = BOXborderarea;
			* => return 0;
			}
			if(len x == 2 && nm == "background-clip" && (bx == BOXborderarea && lower(x[1].s) == "text" || bx == BOXtext && lower(x[1].s) == "border-area"))
				bx = BOXareatext;	# both (Backgrounds 4 §2.8)
			else if(len x > 1)
				return 0;
			if(nm == "background-origin" && (bx == BOXtext || bx == BOXborderarea))
				return 0;
			if(nm == "background-origin") {
				b.origin = bx;
				b.boxsaid = b.boxsaid & ~15 | bs;
			} else {
				b.clip = bx;
				b.boxsaid = b.boxsaid & 15 | bs<<4;
			}
		}
	}
	return 1;
}

repeat(t: ref Tok): int
{
	if(t.kind != Kident)
		return -1;
	case lower(t.s) {
	"repeat" => return Rrepeat;
	"no-repeat" => return Rnorepeat;
	"space" => return Rspace;
	"round" => return Rround;
	}
	return -1;
}

# background-position: up to four values, keywords and offsets
# l, t's length: one of no pixels is not 0%, though they are one place
# on a box, and so little of a pixel says which it was
nopx(t: ref Tok, l: Len): Len
{
	if((t.kind == Kdimension || t.kind == Knumber) && l.kind == Lpx && l.px == 0.0 && l.e == nil)
		l.px = 1e-30;
	return l;
}

position(x: array of ref Tok, ctx: ref Ctx): (int, Len, Len)
{
	h := Len(Lpx, 0.0, 50.0, nil);
	v := h;
	if(len x >= 3 && x[0].kind != Kident)
		return (0, h, v);	# (three and four values are edges and offsets)
	hset := 0;
	vset := 0;
	for(k := 0; k < len x; k++) {
		t := x[k];
		if(t.kind == Kident) {
			kwd := lower(t.s);
			off := px(0.0);
			# an offset after an edge keyword measures from that edge,
			# in the three- and four-value forms only: "right 10px" is
			# a horizontal keyword and a vertical length (Backgrounds 3 §3.6)
			if(len x >= 3 && k+1 < len x && x[k+1].kind != Kident && kwd != "center") {
				(ok, l) := length(x[k+1:k+2], ctx);
				if(!ok)
					return (0, h, v);
				off = nopx(x[k+1], l);
				k++;
			}
			case kwd {	# (each axis once: "left right", "top 100%" are none)
			"left" or "right" =>
				if(hset)
					return (0, h, v);
			"top" or "bottom" =>
				if(vset)
					return (0, h, v);
			}
			case kwd {
			"left" =>
				h = off;
				hset = 1;
			"right" =>
				h = Len(Lpx, -off.px, 100.0 - off.pct, nil);
				hset = 1;
			"top" =>
				v = off;
				vset = 1;
			"bottom" =>
				v = Len(Lpx, -off.px, 100.0 - off.pct, nil);
				vset = 1;
			"center" =>
				# horizontal unless that is set or comes next:
				# "center 100%" is x then y (background-position-132)
				nx := "";
				if(k+1 < len x && x[k+1].kind == Kident)
					nx = lower(x[k+1].s);
				if(!hset && nx != "left" && nx != "right")
					hset = 1;
				else
					vset = 1;
			* =>
				return (0, h, v);
			}
			continue;
		}
		(ok, l) := length(x[k:k+1], ctx);
		if(!ok)
			return (0, h, v);
		l = nopx(x[k], l);
		if(vset && len x == 2)
			return (0, h, v);
		if(!hset) {
			h = l;
			hset = 1;
		} else {
			v = l;
			vset = 1;
		}
	}
	return (1, h, v);
}

# 'inherit', 'initial' and friends: copy one longhand's computed value.
copyprop(d, s: ref St, nm: string)
{
	aliasrtl = d.dirrtl;
	aliaswm = d.wmode;
	if(s.colexprs != nil || d.colexprs != nil)
		d.colexprs = colxset(d.colexprs, alias(nm), colxget(s.colexprs, alias(nm)));
	if(s.exact != nil || d.exact != nil) {
		setexact(d, alias(nm), nil);
		if((p := exactof(s, alias(nm))) != nil)
			d.exact = (alias(nm), p) :: d.exact;
	}
	case alias(nm) {
	"display" => d.display = s.display; d.ruby = s.ruby; d.runin = s.runin; d.inlineli = s.inlineli; d.wbox = d.wbox & ~WBbox | s.wbox & WBbox;
	"-webkit-box-align" => d.wbox = d.wbox & ~(7 << WBalign) | s.wbox & 7 << WBalign;
	"-webkit-box-pack" => d.wbox = d.wbox & ~(7 << WBpack) | s.wbox & 7 << WBpack;
	"-webkit-box-orient" => d.wbox = d.wbox & ~WBvert | s.wbox & WBvert;
	"line-clamp" => d.clamp = s.clamp; d.wbox = d.wbox & ~WBclamp | s.wbox & WBclamp; d.bellipsis = s.bellipsis;
	"-webkit-line-clamp" => d.clamp = s.clamp; d.wbox = d.wbox & ~WBclamp | s.wbox & WBclamp;
	"continue" => d.wbox = d.wbox & ~(WBdiscard|WBcollapse) | s.wbox & (WBdiscard|WBcollapse);
	"block-ellipsis" => d.bellipsis = s.bellipsis;
	"position" => d.position = s.position;
	"float" => d.float = s.float; d.flog &= ~1;
	"clear" => d.clear = s.clear; d.flog &= ~2;
	"box-sizing" => d.borderbox = s.borderbox;
	"width" => d.width = s.width;
	"height" => d.height = s.height;
	"min-width" => d.minwidth = s.minwidth;
	"min-height" => d.minheight = s.minheight;
	"max-width" => d.maxwidth = s.maxwidth;
	"max-height" => d.maxheight = s.maxheight;
	"aspect-ratio" => d.aspect = s.aspect; d.aspecttext = s.aspecttext; d.aspectauto = s.aspectauto;
	"margin-top" => d.mt = s.mt;
	"margin-right" => d.mr = s.mr;
	"margin-bottom" => d.mb = s.mb;
	"margin-left" => d.ml = s.ml;
	"padding-top" => d.pt = s.pt;
	"padding-right" => d.pr = s.pr;
	"padding-bottom" => d.pb = s.pb;
	"padding-left" => d.pl = s.pl;
	"border-top-width" => d.bt = s.bt; if(s.bkeep != nil) d.bt = s.bkeep[0];
	"border-right-width" => d.br = s.br; if(s.bkeep != nil) d.br = s.bkeep[1];
	"border-bottom-width" => d.bb = s.bb; if(s.bkeep != nil) d.bb = s.bkeep[2];
	"border-left-width" => d.bl = s.bl; if(s.bkeep != nil) d.bl = s.bkeep[3];
	"border-top-style" => d.bst = s.bst;
	"border-right-style" => d.bsr = s.bsr;
	"border-bottom-style" => d.bsb = s.bsb;
	"border-left-style" => d.bsl = s.bsl;
	"border-top-color" => d.bct = s.bct; if(s.bkeep != nil) d.bct = s.bkeep[4];
	"border-right-color" => d.bcr = s.bcr; if(s.bkeep != nil) d.bcr = s.bkeep[5];
	"border-bottom-color" => d.bcb = s.bcb; if(s.bkeep != nil) d.bcb = s.bkeep[6];
	"border-left-color" => d.bcl = s.bcl; if(s.bkeep != nil) d.bcl = s.bkeep[7];
	"corner-top-left-shape" or "corner-top-right-shape" or "corner-bottom-right-shape" or "corner-bottom-left-shape" =>
		k := 1.0;
		if(s.corner != nil)
			k = s.corner[cornerindex(nm)];
		setshape(d, cornerindex(nm), k);
	"border-top-left-radius" => setcorner(d, 0, s.rtl, cornery(s, 0));
	"border-top-right-radius" => setcorner(d, 1, s.rtr, cornery(s, 1));
	"border-bottom-right-radius" => setcorner(d, 2, s.rbr, cornery(s, 2));
	"border-bottom-left-radius" => setcorner(d, 3, s.rbl, cornery(s, 3));
	"top" => d.top = s.top;
	"right" => d.right = s.right;
	"bottom" => d.bottom = s.bottom;
	"left" => d.left = s.left;
	"z-index" =>
		d.z = s.z;
		d.zauto = s.zauto;
	"overflow-x" => d.overflowx = s.overflowx;
	"contain" => d.contain = saidcontain(s);
	"word-space-transform" => d.wst = s.wst;
	"hyphens" => d.hyphens = s.hyphens;
	"hyphenate-character" => d.hyphenchar = s.hyphenchar;
	"hyphenate-limit-chars" => d.hyphlim = s.hyphlim;
	"text-justify" => d.textjustify = s.textjustify;
	"hanging-punctuation" => d.hangpunct = s.hangpunct;
	"text-autospace" => d.textautospace = s.textautospace;
	"text-spacing-trim" => d.trimspace = s.trimspace;
	"text-wrap-style" => d.textwrap = s.textwrap;
	"text-fit" => (d.fitmode, d.fitmethod, d.fitlimit) = (s.fitmode, s.fitmethod, s.fitlimit);
	"clip" => d.cliprect = s.cliprect;
	"margin-trim" => d.margintrim = s.margintrim;
	"frame-sizing" => d.framesizing = d.framesizing & ~3 | s.framesizing & 3;
	"field-sizing" => d.framesizing = d.framesizing & ~4 | s.framesizing & 4;
	"contain-intrinsic-size" =>
		d.cisauto = s.cisauto;
		d.cisw = s.cisw;
		d.cish = s.cish;
	"contain-intrinsic-width" or "contain-intrinsic-inline-size" =>
		d.cisauto = d.cisauto & 2 | s.cisauto & 1;
		d.cisw = s.cisw;
	"contain-intrinsic-height" or "contain-intrinsic-block-size" =>
		d.cisauto = d.cisauto & 1 | s.cisauto & 2;
		d.cish = s.cish;
	"overflow-y" => d.overflowy = s.overflowy;
	"visibility" => d.visibility = s.visibility;
	"opacity" => d.opacity = s.opacity;
	"filter" => d.filter = s.filter;
	"backdrop-filter" => d.behind = s.behind;
	"isolation" => d.ctx = d.ctx & ~SCisolate | s.ctx & SCisolate;
	"mix-blend-mode" => d.ctx = d.ctx & ~SCblend | s.ctx & SCblend; d.blend = s.blend;
	"clip-path" =>
		d.ctx = d.ctx & ~SCclippath | s.ctx & SCclippath;
		d.clip = s.clip;
	"border-shape" => d.bshape = s.bshape;
	"shape-outside" => d.shapeout = s.shapeout;
	"shape-margin" => d.shapemargin = s.shapemargin;
	"shape-image-threshold" => d.shapethresh = s.shapethresh;
	"container-type" => (d.cqtype, d.cqkinds) = (s.cqtype, s.cqkinds);
	"container-name" => d.cqnames = s.cqnames;
	"scroll-timeline-name" =>
		t := tldefof(d);
		t.sname = tldefof(s).sname;
		settldef(d, t);
	"scroll-timeline-axis" =>
		t := tldefof(d);
		t.saxis = tldefof(s).saxis;
		settldef(d, t);
	"view-timeline-name" =>
		t := tldefof(d);
		t.vname = tldefof(s).vname;
		settldef(d, t);
	"view-timeline-axis" =>
		t := tldefof(d);
		t.vaxis = tldefof(s).vaxis;
		settldef(d, t);
	"view-timeline-inset" =>
		t := tldefof(d);
		t.vinset = tldefof(s).vinset;
		settldef(d, t);
	"animation-range" =>
		t := tldefof(d);
		t.arange = tldefof(s).arange;
		settldef(d, t);
	"timeline-scope" =>
		t := tldefof(d);
		t.scope = tldefof(s).scope;
		settldef(d, t);
	"will-change" => d.ctx = d.ctx & ~(SCwillchange|SCroot|SCcb|SCfcb|SCabs|SCzindex) | s.ctx & (SCwillchange|SCroot|SCcb|SCfcb|SCabs|SCzindex);
	"transform" =>
		d.tfown = s.tfown;
		d.tftoks = s.tftoks;
		d.tform = d.tform & ~TBset | s.tform & TBset;
	"translate" => d.itrans = s.itrans;
	"rotate" => d.irot = s.irot;
	"scale" => d.iscale = s.iscale;
	"transform-box" => d.tbox = s.tbox;
	"transform-style" => d.tform = d.tform & ~TBpreserve | s.tform & TBpreserve;
	"backface-visibility" => d.tform = d.tform & ~TBhidden | s.tform & TBhidden;
	"perspective" => d.persp = s.persp;
	"perspective-origin" =>
		d.perspx = s.perspx;
		d.perspy = s.perspy;
	"transform-origin" =>
		d.tox = s.tox;
		d.toy = s.toy;
		d.toz = s.toz;
	"color" =>
		(d.color, d.cset) = (s.color, d.cset & ~1);
		if(s == initial && d.dark)
			d.color = int 16rFFFFFFFF;	# CanvasText (color-scheme-visited-link-initial)
	"background-color" =>
		d.bgcolor = s.bgcolor;
		d.bgexpr = s.bgexpr;
	"background-image" or "background-repeat" or "background-position" or "background-size" or
	"background-attachment" or "background-origin" or "background-clip" or
	"background-position-x" or "background-position-y" or "background-blend-mode" =>
		d.bg = bgcopy(d.bg, s.bg, nm);
		if(d.bgsaid != nil || s.bgsaid != nil) {
			nl: list of (string, array of ref Bg);
			for(sl := s.bgsaid; sl != nil; sl = tl sl)
				if((hd sl).t0 == nm || nm == "background-position" && prefix((hd sl).t0, nm))
					nl = hd sl :: nl;
			for(sl = d.bgsaid; sl != nil; sl = tl sl)
				if(!((hd sl).t0 == nm || nm == "background-position" && prefix((hd sl).t0, nm)))
					nl = hd sl :: nl;
			d.bgsaid = nl;
		}
	"mask-image" or "mask-repeat" or "mask-position" or "mask-size" or "mask-origin" or "mask-clip" or "mask-mode" or "mask-composite" =>
		masking = 1;
		d.mask = bgcopy(d.mask, s.mask, "background-" + nm[len "mask-":]);
		masking = 0;
	"box-shadow" => d.shadows = s.shadows;
	"text-shadow" => d.textshadows = s.textshadows;
	"outline-width" => d.outlinew = s.outlinew;
	"outline-style" => d.outlines = s.outlines;
	"outline-color" => d.outlinec = s.outlinec; if(s.bkeep != nil && len s.bkeep > 8) d.outlinec = s.bkeep[8];
	"outline-offset" => d.outlineoff = s.outlineoff;
	"border-image-source" or "border-image-slice" or "border-image-width" or "border-image-outset" or "border-image-repeat" =>
		(bi, f) := (bimageof(d), bimageof(s));
		case nm {
		"border-image-source" =>	bi.src = f.src;
		"border-image-slice" =>	(bi.slice, bi.fill) = (f.slice, f.fill);
		"border-image-width" =>	bi.width = f.width;
		"border-image-outset" =>	bi.outset = f.outset;
		* =>	(bi.repx, bi.repy) = (f.repx, f.repy);
		}
		d.bimage = bi;
	"font-family" => d.family = s.family; d.famsaid = s.famsaid;
	"font-size" =>
		d.fontsize = s.fontsize;
		d.fskw = s.fskw;
	"font-weight" => d.weight = s.weight; d.wfrac = s.wfrac;
	"font-style" =>
		d.fontstyle = s.fontstyle;
		d.slant = s.slant;
	"font-stretch" or "font-width" => d.stretch = s.stretch;
	"font-size-adjust" =>
		d.fsadjkind = s.fsadjkind;
		d.fsadj = s.fsadj;
	"font-synthesis" or "font-synthesis-weight" or "font-synthesis-style" or "font-synthesis-small-caps" or "font-synthesis-position" => d.synth = s.synth;
	"font-variant" =>
		d.smallcaps = s.smallcaps;
		d.fvlig = s.fvlig;
		d.fvcaps = s.fvcaps;
		d.fvnum = s.fvnum;
		d.fvea = s.fvea;
		d.fvpos = s.fvpos;
		d.fvalt = s.fvalt;
	"font-variant-caps" =>
		d.smallcaps = s.smallcaps;
		d.fvcaps = s.fvcaps;
	"font-variant-ligatures" => d.fvlig = s.fvlig;
	"font-variant-numeric" => d.fvnum = s.fvnum;
	"font-variant-east-asian" => d.fvea = s.fvea;
	"font-variant-position" => d.fvpos = s.fvpos;
	"font-variant-alternates" => d.fvalt = s.fvalt;
	"line-height" => d.lineheight = s.lineheight;
	"text-align" =>
		d.align = s.align;
		d.kidalign = s.kidalign;
	"text-align-last" => d.alignlast = s.alignlast;
	"text-group-align" => d.tgalign = s.tgalign;
	"text-indent" =>
		d.indent = s.indent;
		d.indenteach = s.indenteach;
	"text-transform" => d.transform = s.transform;
	"letter-spacing" =>
		d.lsabs = s.lsabs;
		d.lspct = s.lspct;
		d.letterspacing = s.letterspacing;
		if(s.lspct != 0.0)
			d.letterspacing = s.lsabs + s.lspct * d.fontsize;
	"font-kerning" => d.nokern = s.nokern;
	"font-optical-sizing" => d.noopsz = s.noopsz;
	"math-depth" => d.mathdepth = s.mathdepth;
	"math-style" => d.mathcompact = s.mathcompact;
	"math-shift" => d.mathcramped = s.mathcramped;
	"font-feature-settings" => d.ffs = s.ffs;
	"font-language-override" => d.langover = s.langover;
	"font-palette" => d.fontpalette = s.fontpalette;
	"font-variation-settings" => d.fontvars = s.fontvars;
	"word-spacing" =>
		d.wsabs = s.wsabs;
		d.wspct = s.wspct;
		d.wordspacing = s.wordspacing;
		if(s.wspct != 0.0)
			d.wordspacing = s.wsabs + s.wspct * d.fontsize;
	"white-space" or "white-space-collapse" or "text-wrap-mode" => d.whitespace = s.whitespace;
	"white-space-trim" => d.wstrim = s.wstrim;
	"text-wrap" =>
		d.whitespace = s.whitespace;
		d.textwrap = s.textwrap;
	"word-break" =>
		if(s.breakall != 2 && d.breakall != 2)
			d.breakall = s.breakall;	# (2 is line-break: anywhere's)
		else if(d.breakall != 2)
			d.breakall = 0;
		d.keepall = d.keepall & ~7 | s.keepall & 7;
		wrapany(d);
	"line-break" =>
		if(s.breakall == 2)
			d.breakall = 2;
		else if(d.breakall == 2)
			d.breakall = 0;
		d.lbmode = s.lbmode;
	"overflow-wrap" =>
		d.keepall = d.keepall & 7 | s.keepall & ~7;
		wrapany(d);
	"wrap-inside" => d.wrapavoid = s.wrapavoid;
	"box-decoration-break" => d.wbox = d.wbox & ~WBclone | s.wbox & WBclone;
	"break-inside" or "page-break-inside" => d.brkavoid = s.brkavoid;
	"break-before" or "page-break-before" => d.brkcol = d.brkcol & ~5 | s.brkcol & 5;
	"page" => d.page = s.page;
	"break-after" or "page-break-after" => d.brkcol = d.brkcol & ~10 | s.brkcol & 10;
	"orphans" => d.orphans = s.orphans;
	"widows" => d.widows = s.widows;
	"text-overflow" => d.ellipsis = s.ellipsis; d.ellipsistext = s.ellipsistext;
	"overflow-clip-margin" => d.clipmargin = s.clipmargin; d.clipbox = s.clipbox;
	"text-decoration-line" => d.decoration = s.decoration;
	"text-decoration-color" => d.decorationcolor = s.decorationcolor;
	"text-decoration-style" => d.decorationstyle = s.decorationstyle;
	"vertical-align" =>
		d.valign = s.valign;
		d.valignlen = s.valignlen;
		d.vasaid = s.vasaid;
	"direction" => d.dirrtl = s.dirrtl;
	"writing-mode" => d.wmode = s.wmode;
	"text-orientation" => d.torient = s.torient;
	"text-combine-upright" or "-webkit-text-combine" => d.tcombine = s.tcombine;
	"ruby-position" or "-webkit-ruby-position" => d.rubyp = d.rubyp & ~RPunder | s.rubyp & RPunder;
	"initial-letter" => (d.ilsize, d.ilsink) = (s.ilsize, s.ilsink);
	"text-box-trim" => d.tbtrim = s.tbtrim;
	"text-box-edge" => d.tbedge = s.tbedge;
	"interpolate-size" => d.kwsizes = s.kwsizes;
	"interest-delay-start" => d.interest = (s.interest.t0, d.interest.t1);
	"interest-delay-end" => d.interest = (d.interest.t0, s.interest.t1);
	"ruby-align" => d.rubyp = d.rubyp & ~RPalign | s.rubyp & RPalign;
	"ruby-overhang" => d.rubyp = d.rubyp & ~(RPnohang|RPspaces) | s.rubyp & (RPnohang|RPspaces);
	"text-decoration-thickness" =>
		(a, b) := (tdecoof(s), tdecoof(d));
		d.td = ref Tdeco(a.thick, b.inset);
	"text-decoration-inset" =>
		(a, b) := (tdecoof(s), tdecoof(d));
		d.td = ref Tdeco(b.thick, a.inset);
	"text-underline-offset" or "text-underline-position" or "text-decoration-skip-ink" or "text-decoration-skip-spaces" or
	"text-emphasis-style" or "text-emphasis-color" or "text-emphasis-position" =>
		a := tunderof(s);
		d.tu = tunderof(d);
		case nm {
		"text-underline-offset" =>	d.tu.off = a.off;
		"text-underline-position" =>	d.tu.pos = a.pos;
		"text-decoration-skip-ink" =>	d.tu.ink = a.ink;
		"text-decoration-skip-spaces" =>	d.tu.sp = a.sp;
		"text-emphasis-style" =>	(d.tu.mark, d.tu.shape) = (a.mark, a.shape);
		"text-emphasis-color" =>	d.tu.ecolor = a.ecolor;
		"text-emphasis-position" =>	d.tu.epos = a.epos;
		}
	"unicode-bidi" => d.unicodebidi = s.unicodebidi;
	"tab-size" => d.tabsize = s.tabsize;
	"list-style-type" => (d.liststyle, d.listglyph) = (s.liststyle, s.listglyph);
	"list-style-position" => d.listinside = s.listinside;
	"list-style-image" => d.listimage = s.listimage;
	"content" => (d.content, d.cset) = (s.content, d.cset & ~2 | s.cset & 2);
	"quotes" => d.quotes = s.quotes;
	"counter-reset" => d.counterreset = s.counterreset;
	"counter-increment" => d.counterincrement = s.counterincrement;
	"counter-set" => d.counterset = s.counterset;
	"flex-direction" => d.flexdir = s.flexdir;
	"flex-wrap" => d.flexwrap = s.flexwrap; d.flexbalance = s.flexbalance;
	"flex-grow" => d.grow = s.grow;
	"flex-shrink" => d.shrink = s.shrink;
	"flex-basis" => d.basis = s.basis;
	"order" => d.order = s.order;
	"justify-content" => d.justifycontent = s.justifycontent; safeof(d, s, 2);
	"align-items" => d.alignitems = s.alignitems; safeof(d, s, 4 << 16);
	"align-self" => d.alignself = s.alignself; safeof(d, s, 4);
	"align-content" => d.aligncontent = s.aligncontent; safeof(d, s, 1);
	"justify-items" => d.justifyitems = s.justifyitems; safeof(d, s, 8 << 16);
	"justify-self" => d.justifyself = s.justifyself; safeof(d, s, 8);
	"row-gap" => d.rowgap = s.rowgap;
	"column-gap" => d.colgap = s.colgap;
	"grid-template-columns" => d.gridcols = s.gridcols; d.subcols = s.subcols;
	"grid-template-rows" => d.gridrows = s.gridrows; d.subrows = s.subrows;
	"grid-template-areas" => d.gridareas = s.gridareas;
	"grid-auto-columns" => d.autocols = s.autocols;
	"grid-auto-rows" => d.autorows = s.autorows;
	"grid-auto-flow" => d.autoflow = s.autoflow;
	"grid-lanes-direction" => d.lanesdir = s.lanesdir;
	"grid-lanes-pack" => d.lanespack = s.lanespack;
	"flex-line-count" => d.flexlines = s.flexlines;
	"fit-tolerance" or "flow-tolerance" => d.tolerance = s.tolerance;
	"grid-row-start" => d.rowstart = s.rowstart;
	"grid-row-end" => d.rowend = s.rowend;
	"grid-column-start" => d.colstart = s.colstart;
	"grid-column-end" => d.colend = s.colend;
	"table-layout" => d.tablefixed = s.tablefixed;
	"border-collapse" => d.collapse = s.collapse;
	"border-spacing" =>
		d.spacingx = s.spacingx;
		d.spacingy = s.spacingy;
	"caption-side" => d.captionbottom = s.captionbottom;
	"empty-cells" => d.hideempty = s.hideempty;
	"column-count" => d.colcount = s.colcount;
	"column-fill" => d.colfill = s.colfill;
	"column-span" => d.colspan = s.colspan;
	"column-width" => d.colwidth = s.colwidth;
	"column-height" => d.colheight = s.colheight;
	"column-wrap" => d.colwrap = s.colwrap;
	"column-rule-width" or "row-rule-width" or "column-rule-style" or "row-rule-style" or
	"column-rule-color" or "row-rule-color" or "column-rule-break" or "row-rule-break" or
	"column-rule-visibility-items" or "row-rule-visibility-items" or
	"column-rule-inset-cap-start" or "column-rule-inset-cap-end" or "column-rule-inset-junction-start" or "column-rule-inset-junction-end" or
	"row-rule-inset-cap-start" or "row-rule-inset-cap-end" or "row-rule-inset-junction-start" or "row-rule-inset-junction-end" =>
		copyrule(d, s, nm);
	"rule-overlap" => d.ruleover = s.ruleover;
	"object-view-box" => d.viewbox = s.viewbox;
	"object-fit" => d.objectfit = s.objectfit;
	"image-orientation" => d.imgorient = s.imgorient;
	"image-rendering" => d.imgrend = s.imgrend;
	"object-position" =>
		d.objx = s.objx;
		d.objy = s.objy;
	"cursor" => d.cursor = s.cursor;
	"pointer-events" => d.pointer = s.pointer;
	"user-select" => d.usersel = s.usersel;
	"appearance" => d.appearance = s.appearance;
	"scroll-marker-group" => (d.smgroup, d.smtabs) = (s.smgroup, s.smtabs);
	"overflow-anchor" => d.noanchor = s.noanchor;
	"scroll-target-group" => d.stgroup = s.stgroup;
	"anchor-name" => d.ancname = s.ancname;
	"anchor-scope" => d.ancscope = s.ancscope;
	"position-anchor" => d.posanchor = s.posanchor;
	"position-area" => d.posarea = s.posarea;
	"position-visibility" => d.posvis = s.posvis;
	"position-try-order" => d.tryord = s.tryord;
	"position-try-fallbacks" => d.tryf = s.tryf;
	"scroll-snap-type" => d.snaptype = s.snaptype;
	"content-visibility" => d.cvis = s.cvis;
	"scroll-snap-align" => d.snapalign = s.snapalign;
	"scroll-snap-stop" => d.snapstop = s.snapstop;
	"scroll-initial-target" => d.initarget = s.initarget;
	"scroll-margin-top" or "scroll-margin-right" or "scroll-margin-bottom" or "scroll-margin-left" =>
		a := array[4] of {* => 0};
		if(d.smargin != nil)
			a[0:] = d.smargin;
		a[sideof(nm)] = 0;
		if(s.smargin != nil)
			a[sideof(nm)] = s.smargin[sideof(nm)];
		d.smargin = a;
	"scroll-padding-top" or "scroll-padding-right" or "scroll-padding-bottom" or "scroll-padding-left" =>
		a := array[4] of {* => kw(Lauto)};
		if(d.spadding != nil)
			a[0:] = d.spadding;
		a[sideof(nm)] = kw(Lauto);
		if(s.spadding != nil)
			a[sideof(nm)] = s.spadding[sideof(nm)];
		d.spadding = a;
	"accent-color" => d.accent = s.accent;
	"caret-color" =>
		d.caret = s.caret;
		d.carett = s.carett;
	"caret-shape" => d.caretshape = s.caretshape;
	"scrollbar-color" => d.sbcolor = s.sbcolor;
	"scrollbar-width" => d.sbwidth = s.sbwidth;
	"offset-path" or "offset-distance" or "offset-rotate" or "offset-anchor" or "offset-position" =>
		(m, f) := (motionof(d), motionof(s));
		case nm {
		"offset-path" =>
			(m.path, m.ray, m.angle, m.contain) = (f.path, f.ray, f.angle, f.contain);
			(m.at, m.atx, m.aty, m.box, m.src) = (f.at, f.atx, f.aty, f.box, f.src);
		"offset-distance" => m.dist = f.dist;
		"offset-rotate" => (m.along, m.turn) = (f.along, f.turn);
		"offset-anchor" => (m.anchor, m.ax, m.ay) = (f.anchor, f.ax, f.ay);
		"offset-position" => (m.pos, m.px, m.py) = (f.pos, f.px, f.py);
		}
		d.motion = m;
	"-webkit-text-fill-color" => d.textfill = s.textfill;
	"fill" => d.svgfill = s.svgfill;
	"stroke" => d.svgstroke = s.svgstroke;
	}
}

# ---- presentational hints (HTML §15) ----

declsof(s: string): list of ref Decl
{
	if(s == "")
		return nil;
	decls := css->parsedecls(s);
	r: list of ref Decl;
	for(k := len decls - 1; k >= 0; k--)
		r = decls[k] :: r;
	return r;
}

olstyle(c: int): string
{
	case c {
	'a' =>	return "lower-alpha";
	'A' =>	return "upper-alpha";
	'i' =>	return "lower-roman";
	'I' =>	return "upper-roman";
	}
	return "decimal";
}

backgroundhint(d: ref Doc, n: int): string
{
	b := trimstr(d.attr(n, "background"));
	if(b == "")
		return "";
	return "background-image:url(\"" + quoted(percent8(d.encquery(resolveurl(d.url, b)))) + "\");";
}

# a URL with what is not ASCII in it as its UTF-8, percent-encoded
percent8(u: string): string
{
	r := "";
	for(i := 0; i < len u; i++)
		if(u[i] < 16r80)
			r[len r] = u[i];
		else {
			b := array of byte u[i:i+1];
			for(j := 0; j < len b; j++)
				r += sys->sprint("%%%.2X", int b[j]);
		}
	return r;
}

# text for inside a CSS string
quoted(s: string): string
{
	r := "";
	for(i := 0; i < len s; i++) {
		if(s[i] == '"' || s[i] == '\\' || s[i] == '\n')
			r += sys->sprint("\\%x ", s[i]);
		else
			r[len r] = s[i];
	}
	return r;
}

spacehints(d: ref Doc, n: int): string
{
	s := "";
	if((h := d.attr(n, "hspace")) != nil)
		s += "margin-left:" + spaceof(h) + ";margin-right:" + spaceof(h) + ";";
	if((v := d.attr(n, "vspace")) != nil)
		s += "margin-top:" + spaceof(v) + ";margin-bottom:" + spaceof(v) + ";";
	return s;
}

# hspace or vspace as a margin: pixels, or a percentage
spaceof(v: string): string
{
	v = trimstr(v);
	for(i := 0; i < len v && (v[i] >= '0' && v[i] <= '9' || v[i] == '.' && i > 0); i++)
		;
	if(i == 0)
		return "0";
	u := "px";
	if(i < len v && v[i] == '%')
		u = "%";
	if(v[i-1] == '.')
		i--;
	return v[0:i] + u;
}

# a frameset (HTML §15.6): a grid of its rows and cols, over the whole
# view, or where it is in another
framesethint(d: ref Doc, n: int): string
{
	s := "display:grid;box-sizing:border-box;min-width:0;min-height:0;overflow:hidden;";
	p := d.nodes[n].parent;
	if(p != 0 && d.nodes[p].tag == Dom->Tframeset)
		s += "width:100%;height:100%;";
	else
		s += "width:100vw;height:100vh;";
	gap := 6;
	for(m := n; m != 0 && d.nodes[m].tag == Dom->Tframeset; m = d.nodes[m].parent)
		if((v := lower(d.attr(m, "frameborder"))) != nil) {
			if(v == "0" || v == "no")
				gap = 0;
			break;
		}
	if(gap != 0)
		for(m = n; m != 0 && d.nodes[m].tag == Dom->Tframeset; m = d.nodes[m].parent)
			if((w := d.attr(m, "border")) != nil) {
				gap = atoi(w);
				break;
			}
	s += sys->sprint("gap:%dpx;", gap);
	for(k := d.nodes[n].first; k != 0 && gap > 0; k = d.nodes[k].next)
		if(d.nodes[k].tag == Dom->Tframe || d.nodes[k].tag == Dom->Tframeset) {
			s += "background-color:#d0d0d0;";	# between its frames: one with none is blank
			break;
		}
	return s + "grid-template-rows:" + frametracks(d.attr(n, "rows")) + ";grid-template-columns:" + frametracks(d.attr(n, "cols")) + ";";
}

# rows or cols: lengths, percentages and shares of what is left; the
# percentages, then the lengths, cut to fit and, with no share, spread
frametracks(v: string): string
{
	(nil, l) := sys->tokenize(v, ",");
	if(l == nil)
		return "minmax(0,1fr)";
	(pct, px, rel) := (0.0, 0.0, 0.0);
	r: list of (int, real);
	for(; l != nil; l = tl l) {
		w := trimstr(hd l);
		for(i := 0; i < len w && (w[i] >= '0' && w[i] <= '9' || w[i] == '.'); i++)
			;
		x := real w[0:i];
		if(i < len w && w[i] == '%') {
			r = ('%', x) :: r;
			pct += x;
		} else if(i < len w && w[i] == '*' || i == 0) {
			if(i == 0)
				x = 1.0;
			r = ('*', x) :: r;
			rel += x;
		} else {
			r = ('p', x) :: r;
			px += x;
		}
	}
	s := "";
	for(; r != nil; r = tl r) {
		(k, x) := hd r;
		t := "0px";
		case k {
		'%' =>
			if(pct > 100.0)
				t = sys->sprint("minmax(0,%gfr)", x);
			else if(rel == 0.0 && px == 0.0)
				t = sys->sprint("minmax(0,%gfr)", x * 100.0 / pct);
			else
				t = sys->sprint("%g%%", x);
		'*' =>
			if(pct < 100.0)
				t = sys->sprint("minmax(0,%gfr)", x);
		'p' =>
			if(pct < 100.0)
				if(rel == 0.0)
					t = sys->sprint("minmax(0,%gfr)", x);
				else
					t = sys->sprint("%gpx", x);
		}
		s = t + " " + s;
	}
	return s;
}

# whether MathML element n is a token, which holds text
mathtoken(d: ref Doc, n: int): int
{
	if(n <= 0 || d.nodes[n].ns != Dom->MathML)
		return 0;
	case d.nodes[n].name {
	"mi" or "mn" or "mo" or "mtext" or "ms" or "annotation" or "annotation-xml" =>
		return 1;
	}
	return 0;
}

# the attributes of a MathML element that are its style (MathML Core 2.1.3)
mathhints(d: ref Doc, n: int): string
{
	s := "";
	for(l := d.nodes[n].attrs; l != nil; l = tl l) {
		(k, v) := hd l;
		if(index(v, ";", 0) >= 0)
			continue;
		case k {
		"mathcolor" =>	s += "color:" + v + ";";
		"mathbackground" =>	s += "background-color:" + v + ";";
		"mathsize" =>
			# (a length or percentage: the names MathML 3 had, and CSS's, are none)
			(nil, ms) := sys->tokenize(v, " \t\n\r\f");
			if(ms != nil && tl ms == nil && (hd ms)[0] < 'A' && !alldigits(hd ms))
				s += "font-size:" + hd ms + ";";
		"dir" =>
			case lower(v) {
			"ltr" or "rtl" =>	s += "direction:" + v + ";";
			}
		"mathvariant" =>
			if(d.nodes[n].name == "mi" && lower(v) == "normal")
				s += "text-transform:none;";
		"displaystyle" =>
			case lower(v) {
			"true" =>	s += "math-style:normal;";
			"false" =>	s += "math-style:compact;";
			}
		"scriptlevel" =>
			(nil, w) := sys->tokenize(v, " \t\n\r\f");
			if(w == nil || tl w != nil)
				continue;
			v = hd w;
			i := 0;
			if(v[0] == '+' || v[0] == '-')
				i = 1;
			if(!alldigits(v[i:]))
				continue;
			if(i)
				s += "math-depth:add(" + v + ");";
			else
				s += "math-depth:" + v + ";";
		}
	}
	return s;
}

alldigits(s: string): int
{
	for(i := 0; i < len s; i++)
		if(s[i] < '0' || s[i] > '9')
			return 0;
	return len s > 0;
}

hints(d: ref Doc, n: int): list of ref Decl
{
	nd := d.nodes[n];
	if(nd.ns == Dom->SVG && nd.name == "svg" && nd.attrs != nil) {
		# an outer svg's width and height attributes are its CSS width
		# and height (SVG 2 §7.2); px or %, as img's
		p := parentel(d, n);
		if(p == 0 || d.nodes[p].ns != Dom->SVG) {
			return declsof(dimhint(d, n, "width", "width") + dimhint(d, n, "height", "height") + svghints(d, n));
		}
	}
	if(nd.ns == Dom->SVG)
		return declsof(svghints(d, n));
	if(nd.ns == Dom->MathML)
		return declsof(mathhints(d, n));
	if(nd.ns != Dom->HTML)
		return nil;
	# a cell's hints come from its table's attributes (cellpadding,
	# border) whether or not it has any of its own
	if(nd.tag == Dom->Tframeset)
		return declsof(framesethint(d, n));
	if(nd.attrs == nil && (nd.tag != Dom->Tbody || d.bodym == nil) && nd.tag != Dom->Ttd && nd.tag != Dom->Tth && nd.tag != Dom->Timg && !rowish(nd.tag))	# (an img's may be its <source>'s)
		return nil;
	s := "";
	rules := "";
	if(nd.tag == Dom->Ttd || nd.tag == Dom->Tth || rowish(nd.tag))
		rules = tablerules(d, n);
	case nd.tag {
	Dom->Tbody =>
		s += colorhint(d, n, "bgcolor", "background-color");
		s += colorhint(d, n, "text", "color");
		s += backgroundhint(d, n);
		s += bodymargin(d, n, "marginheight", "topmargin", "top") + bodymargin(d, n, "marginheight", "topmargin", "bottom") +
			bodymargin(d, n, "marginwidth", "leftmargin", "left") + bodymargin(d, n, "marginwidth", "leftmargin", "right");	# (a right or bottom of its own is no browser's)
	Dom->Ttable =>
		s += dimhint0(d, n, "width", "width") + dimhint(d, n, "height", "height");
		s += colorhint(d, n, "bgcolor", "background-color");
		if(d.hasattr(n, "border")) {
			s += sys->sprint("border-width:%dpx;", borderof(d, n));
		}
		s += colorhint(d, n, "bordercolor", "border-color") + backgroundhint(d, n);
		if((cs := d.attr(n, "cellspacing")) != nil)
			s += sys->sprint("border-spacing:%dpx;", atoi(cs));
		case lower(d.attr(n, "align")) {
		"left" => s += "float:left;";
		"right" => s += "float:right;";
		"center" => s += "margin-left:auto;margin-right:auto;";
		}
		if(rulesof(d, n) != nil) {
			# rules= (HTML §15.3.11): the collapsing model, the parts
			# ruled below; the table's own border hidden unless given
			s += "border-collapse:collapse;";
			if(!d.hasattr(n, "border"))
				s += "border-style:hidden;";
		}
	Dom->Ttd or Dom->Tth =>
		s += dimhint0(d, n, "width", "width") + dimhint0(d, n, "height", "height");
		s += colorhint(d, n, "bgcolor", "background-color") + backgroundhint(d, n);
		if(d.hasattr(n, "nowrap"))
			s += "white-space:nowrap;";
		s += alignhint(d, n) + valignhint(d, n);
		# cellpadding of the table; and border=0 on it gives its
		# cells no border (HTML §15.3.9: only a value above zero does)
		for(t := d.nodes[n].parent; t != 0; t = d.nodes[t].parent)
			if(d.nodes[t].tag == Dom->Ttable) {
				if((cp := d.attr(t, "cellpadding")) != nil)
					s += sys->sprint("padding:%dpx;", atoi(cp));
				if(d.hasattr(t, "border") && borderof(d, t) == 0)
					s += "border-width:0;";
				break;
			}
		# (widths and styles only: the colour stays the table's, inherited)
		case rules {
		"cols" => s += "border-style:none;border-left-width:1px;border-left-style:solid;border-right-width:1px;border-right-style:solid;";
		"all" => s += "border-width:1px;border-style:solid;";
		"none" or "rows" or "groups" => s += "border-style:none;";	# (the rules are drawn, not the cells' boxes)
		}
	Dom->Ttr or Dom->Tthead or Dom->Ttbody or Dom->Ttfoot =>
		s += colorhint(d, n, "bgcolor", "background-color") + backgroundhint(d, n) + alignhint(d, n) + valignhint(d, n);
		s += dimhint(d, n, "height", "height");
		if(nd.tag == Dom->Ttr && (rules == "rows" || rules == "all") ||
		   nd.tag != Dom->Ttr && rules == "groups")
			s += "border-top-width:1px;border-top-style:solid;border-bottom-width:1px;border-bottom-style:solid;";
	Dom->Tcolgroup or Dom->Tcol =>
		s += dimhint(d, n, "width", "width");	# <col width=40> (HTML §15.3.9; border-image-repeat-002's reference)
		if(nd.tag == Dom->Tcolgroup && rules == "groups" || rules == "cols" || rules == "all")
			s += "border-left-width:1px;border-left-style:solid;border-right-width:1px;border-right-style:solid;";
	Dom->Timg or Dom->Tobject or Dom->Tvideo or Dom->Tcanvas or Dom->Tiframe or Dom->Tembed or Dom->Tinput =>
		if(nd.tag == Dom->Tiframe && d.hasattr(n, "frameborder") && atoi(unsigned(d.attr(n, "frameborder"))) == 0)
			s += "border-width:0;";
		if(nd.tag != Dom->Tinput || lower(d.attr(n, "type")) == "image") {
			dn := n;
			if(nd.tag != Dom->Tcanvas) {	# a canvas's width and height are its bitmap's: its natural size, not a hint
				# an <img>'s are its <picture>'s chosen <source>'s, should
				# that have either (HTML §4.8.4.3.4: Wikipedia's footer
				# badges, 84 by 29, were drawn in the <img>'s 25 by 25)
				if(nd.tag == Dom->Timg && (c := chosensource(d, n)) != 0 &&
				   (d.hasattr(c, "width") || d.hasattr(c, "height")))
					dn = c;
				s += dimhint(d, dn, "width", "width") + dimhint(d, dn, "height", "height");
			}
			if(nd.tag == Dom->Tvideo || nd.tag == Dom->Timg || nd.tag == Dom->Tinput) {
				# (numbers both, not percentages)
				(aw, ah) := (dimnumber(d.attr(dn, "width")), dimnumber(d.attr(dn, "height")));
				if(aw != nil && ah != nil)
					s += "aspect-ratio:auto " + aw + "/" + ah + ";";
			} else if(nd.tag == Dom->Tcanvas && d.hasattr(n, "width") && d.hasattr(n, "height")) {
				# (whole numbers: HTML 4.12.5)
				(aw, ah) := (trimstr(d.attr(n, "width")), trimstr(d.attr(n, "height")));
				if(aw != "" && ah != "" && aw[0] >= '0' && aw[0] <= '9' && ah[0] >= '0' && ah[0] <= '9')
					s += "aspect-ratio:auto " + string atoi(aw) + "/" + string atoi(ah) + ";";
			}	# (HTML §15.4.3)
			if(nd.tag == Dom->Timg || nd.tag == Dom->Tobject || nd.tag == Dom->Tinput || nd.tag == Dom->Tembed)
				s += spacehints(d, n);
			if((nd.tag == Dom->Timg || nd.tag == Dom->Tobject || nd.tag == Dom->Tinput) && (b := d.attr(n, "border")) != nil)
				s += sys->sprint("border:%dpx solid;", natural(b).t1);
			case lower(d.attr(n, "align")) {
			"left" => s += "float:left;";
			"right" => s += "float:right;";
			"middle" or "center" => s += "vertical-align:-webkit-baseline-middle;";
			"absmiddle" or "abscenter" => s += "vertical-align:middle;";
			"texttop" => s += "vertical-align:text-top;";
			"absbottom" => s += "vertical-align:bottom;";
			"top" => s += "vertical-align:top;";
			"bottom" or "baseline" => s += "vertical-align:baseline;";
			}
		}
	Dom->Tbr =>
		# clear (HTML §15.3.2): left, right, all or both
		case lower(d.attr(n, "clear")) {
		"left" => s += "clear:left;";
		"right" => s += "clear:right;";
		"all" or "both" => s += "clear:both;";
		}
	Dom->Tfont =>
		s += colorhint(d, n, "color", "color");
		if((f := d.attr(n, "face")) != nil)
			s += "font-family:" + f + ";";
		if((sz := d.attr(n, "size")) != nil && sz != "") {
			k := 3;
			if(sz[0] == '+')
				k = 3 + atoi(sz[1:]);
			else if(sz[0] == '-')
				k = 3 - atoi(sz[1:]);
			else
				k = atoi(sz);
			if(k < 1) k = 1;
			if(k > 7) k = 7;
			s += "font-size:" + names0[k] + ";";
		}
	Dom->Thr =>
		s += dimhint(d, n, "width", "width");
		solid := d.hasattr(n, "color") || d.hasattr(n, "noshade");
		if((sz := trimstr(d.attr(n, "size"))) != "" && (k := atoi(sz)) > 0) {
			if(solid)
				s += sys->sprint("border-width:%gpx;", real k / 2.0);
			else if(k == 1)
				s += "border-bottom-width:0;";
			else
				s += sys->sprint("height:%dpx;", k - 2);
		}
		if(solid)
			s += "border-style:solid;";
		s += colorhint(d, n, "color", "color");
		case lower(d.attr(n, "align")) {
		"left" => s += "margin-left:0;margin-right:auto;";
		"right" => s += "margin-left:auto;margin-right:0;";
		"center" => s += "margin-left:auto;margin-right:auto;";
		}
	Dom->Tdiv or Dom->Tp or Dom->Th1 or Dom->Th2 or Dom->Th3 or Dom->Th4 or Dom->Th5 or
	Dom->Th6 or Dom->Tcaption =>
		s += alignhint(d, n);
	Dom->Tlegend =>
		# the legend itself is moved, not its text (HTML §15.3.13)
		case lower(d.attr(n, "align")) {
		"left" => s += "justify-self:left;";
		"right" => s += "justify-self:right;";
		"center" => s += "justify-self:center;";
		}
	Dom->Tul or Dom->Tol or Dom->Tli =>
		if((t := d.attr(n, "type")) != nil)
			case t {
			"1" or "a" or "A" or "i" or "I" =>
				if(nd.tag != Dom->Tul)
					s += "list-style-type:" + olstyle(t[0]) + ";";
			* =>
				case w := lower(t) {
				"none" or "disc" or "circle" or "square" =>
					if(nd.tag != Dom->Tol)
						s += "list-style-type:" + w + ";";
				}
			}
		if(nd.tag == Dom->Tol) {
			# start= and reversed (HTML §15.3.8): the list-item counter
			# counts from start, or down (to 1, or from start)
			st := d.attr(n, "start");
			if(d.hasattr(n, "reversed")) {
				s += "counter-reset:reversed(list-item)";
				if(st != nil)
					s += " " + string (int st + 1);	# (int, not atoi: start may be negative)
				s += ";";
			} else if(st != nil)
				s += sys->sprint("counter-reset:list-item %d;", int st - 1);
		}
	Dom->Ttextarea =>
		;	# (cols and rows are layout's: its natural size)
	Dom->Tcenter =>
		;
	* =>
		if(dom->tagname(nd.tag) == "marquee")
			s += dimhint(d, n, "width", "width") + dimhint(d, n, "height", "height") + spacehints(d, n);
	}
	if(s == "")
		return nil;
	decls := css->parsedecls(s);
	r: list of ref Decl;
	for(k := len decls - 1; k >= 0; k--) {
		decls[k].ok = 1;	# (the browser's own words, as its sheet's are: -webkit-left and the like)
		r = decls[k] :: r;
	}
	return r;
}

# a colour attribute's value as CSS has it (HTML §2.4.6: a name, or
# whatever it holds read as hexadecimal digits); "" for none
legacyhint(v: string): string
{
	v = trimstr(v);
	l := lower(v);
	if(v == "" || l == "transparent")
		return "";
	if(l != "currentcolor") {
		(ok, nil) := color(array[] of {ref Tok(Kident, l, 0.0, 0, nil, nil)});
		if(ok)
			return l;
	}
	if(v[0] == '#') {
		v = v[1:];
		if(len v == 3 && hexval(v[0]) >= 0 && hexval(v[1]) >= 0 && hexval(v[2]) >= 0)
			return "#" + v;
	}
	h := "";
	for(i := 0; i < len v && len h < 128; i++)
		if(v[i] > 16rFFFF)
			h += "00";
		else if(hexval(v[i]) < 0)
			h += "0";
		else
			h[len h] = v[i];
	while(len h == 0 || len h % 3 != 0)
		h += "0";
	n := len h / 3;
	c := array[] of {h[0:n], h[n:2*n], h[2*n:]};
	if(n > 8) {
		for(i = 0; i < 3; i++)
			c[i] = c[i][n-8:];
		n = 8;
	}
	while(n > 2 && c[0][0] == '0' && c[1][0] == '0' && c[2][0] == '0') {
		for(i = 0; i < 3; i++)
			c[i] = c[i][1:];
		n--;
	}
	r := "#";
	for(i = 0; i < 3; i++)
		if(n == 1)
			r += "0" + c[i];
		else
			r += c[i][0:2];
	return r;
}

# a table's border attribute (HTML §15.3.8): 1 where it holds no number
borderof(d: ref Doc, t: int): int
{
	(ok, k) := natural(d.attr(t, "border"));
	if(!ok)
		return 1;
	return k;
}

# whether v is a number that is not negative, and which (HTML 2.3.4.2):
# blanks and a + before it, and what comes after it, are nothing
natural(v: string): (int, int)
{
	v = trimstr(v);
	if(v != "" && (v[0] == '+' || v[0] == '-' && len v > 1 && v[1] == '0' && atoi(v[1:]) == 0))
		v = v[1:];
	if(v == "" || v[0] < '0' || v[0] > '9')
		return (0, 0);
	return (1, atoi(v));
}

# as dimhint, of a length that is ignored if it is zero
dimhint0(d: ref Doc, n: int, attr, prop: string): string
{
	v := trimstr(d.attr(n, attr));
	for(k := 0; k < len v && (v[k] == '0' || v[k] == '.'); k++)
		;
	if(k == len v || v[k] < '0' || v[k] > '9')
		return "";
	return dimhint(d, n, attr, prop);
}

# a margin of the body's, from the first of attributes it has
bodymargin(d: ref Doc, n: int, a, b, side: string): string
{
	if(!d.hasattr(n, a))
		a = b;
	v := trimstr(d.attr(n, a));
	if(d.bodym != nil && !d.hasattr(n, a))
		v = trimstr(d.bodym[side == "top" || side == "bottom"]);
	(ok, k) := natural(v);
	if(!ok)
		return "";
	return sys->sprint("margin-%s:%dpx;", side, k);
}

colorhint(d: ref Doc, n: int, attr, prop: string): string
{
	v := d.attr(n, attr);
	if(v == nil || v == "")
		return "";
	v = legacyhint(v);
	if(v == "")
		return "";
	return prop + ":" + v + ";";
}

# the <source> of its <picture> an <img> shows, as layout's imgsrc
# chooses it: the first whose media matches, whose type is decoded, and
# that has a srcset; 0 for none (the <img>'s own)
chosensource(d: ref Doc, n: int): int
{
	p := d.nodes[n].parent;
	if(p == 0 || d.nodes[p].tag != Dom->Tpicture || d.nodes[p].ns != Dom->HTML)
		return 0;
	for(c := d.nodes[p].first; c != 0 && c != n; c = d.nodes[c].next) {
		nd := d.nodes[c];
		if(nd.kind != Dom->Element || nd.tag != Dom->Tsource)
			continue;
		if(d.hasattr(c, "media") && trimstr(d.attr(c, "media")) != "" &&
		   (lastenv == nil || !mediamatch(css->tokenize(d.attr(c, "media")), lastenv)))
			continue;
		if(d.hasattr(c, "type") && !decodedtype(d.attr(c, "type")))
			continue;
		if(trimstr(d.attr(c, "srcset")) != "")
			return c;
	}
	return 0;
}

# image types the engine decodes (layout's decodes)
decodedtype(t: string): int
{
	case lower(trimstr(t)) {
	"image/png" or "image/jpeg" or "image/jpg" or "image/gif" or "image/webp" or
	"image/svg+xml" =>
		return 1;
	}
	return 0;
}

# the number a dimension attribute says, nil for a percentage or none
dimnumber(v: string): string
{
	v = trimstr(v);
	(k, dots) := (0, 0);
	while(k < len v && (v[k] >= '0' && v[k] <= '9' || v[k] == '.' && dots++ == 0))
		k++;
	if(k == 0 || v[0] == '.' || k < len v && v[k] == '%')
		return nil;
	if(v[k-1] == '.')
		k--;
	return v[0:k];
}

dimhint(d: ref Doc, n: int, attr, prop: string): string
{
	v := d.attr(n, attr);
	if(v == nil)
		return "";
	v = trimstr(v);
	k := 0;
	while(k < len v && (v[k] >= '0' && v[k] <= '9' || v[k] == '.'))
		k++;
	if(k == 0 || v[0] == '.' && d.nodes[n].ns == Dom->HTML)	# (HTML 2.3.4.4)
		return "";
	u := "px";
	if(k < len v && v[k] == '%')
		u = "%";
	if(v[k-1] == '.')
		k--;
	return prop + ":" + v[0:k] + u + ";";
}

alignhint(d: ref Doc, n: int): string
{
	case lower(d.attr(n, "align")) {
	"left" => return "text-align:-internal-left;";
	"right" => return "text-align:-internal-right;";
	"center" or "middle" => return "text-align:-webkit-center;";
	"justify" => return "text-align:justify;";
	}
	return "";
}

valignhint(d: ref Doc, n: int): string
{
	case lower(d.attr(n, "valign")) {
	"top" => return "vertical-align:top;";
	"middle" or "center" => return "vertical-align:middle;";
	"bottom" => return "vertical-align:bottom;";
	"baseline" => return "vertical-align:baseline;";
	}
	return "";
}

trimstr(s: string): string
{
	i := 0;
	while(i < len s && (s[i] == ' ' || s[i] == '\t' || s[i] == '\n' || s[i] == '\r' || s[i] == '\f'))
		i++;
	e := len s;
	while(e > i && (s[e-1] == ' ' || s[e-1] == '\t' || s[e-1] == '\n' || s[e-1] == '\r' || s[e-1] == '\f'))
		e--;
	return s[i:e];
}

# a number's digits, whatever sign it has
unsigned(s: string): string
{
	s = trimstr(s);
	if(len s > 1 && (s[0] == '-' || s[0] == '+'))
		return s[1:];
	return s;
}

atoi(s: string): int
{
	v := 0;
	for(i := 0; i < len s && s[i] >= '0' && s[i] <= '9'; i++)
		v = v*10 + s[i] - '0';
	return v;
}

# ---- text form of a computed style ----

names0 := array[] of {"", "x-small", "small", "medium", "large", "x-large", "xx-large", "xxx-large"};
names1 := array[] of {"static", "relative", "absolute", "fixed", "sticky"};
names2 := array[] of {"none", "left", "right"};
names3 := array[] of {"normal", "italic", "oblique"};
names4 := array[] of {"start", "end", "left", "right", "center", "justify"};
names5 := array[] of {"normal", "pre", "nowrap", "pre-wrap", "pre-line", "break-spaces"};
names6 := array[] of {"visible", "hidden", "collapse"};
names7 := array[] of {"row", "row-reverse", "column", "column-reverse"};

anchdump(st: ref St): string
{
	s := sys->sprint("anchor %d %s %d %d %d", st.anch, st.posanchor, st.posarea, st.posvis, st.tryord);
	for(l := st.ancname; l != nil; l = tl l)
		s += " " + hd l;
	s += " scope";
	for(l = st.ancscope; l != nil; l = tl l)
		s += " " + hd l;
	for(i := 0; i < len st.tries; i++) {
		t := st.tries[i];
		s += sys->sprint("\n try %d %d %d", t.posarea, t.alignself, t.justifyself);
		a := array[] of {t.top, t.right, t.bottom, t.left, t.width, t.height, t.mt, t.mr, t.mb, t.ml};
		for(j := 0; j < len a; j++)
			s += " " + lenstr(a[j]);
	}
	return s + "\n";
}

dump(st: ref St): string
{
	s := "";
	s += "display " + nameof(displaynames, st.display) + "\n";
	s += "position " + nameof(names1, st.position) + "\n";
	s += "float " + nameof(names2, st.float) + "\n";
	if(st.anch != 0 || st.ancname != nil || st.ancscope != nil)
		s += anchdump(st);
	s += "width " + lenstr(st.width) + "\n";
	s += "height " + lenstr(st.height) + "\n";
	s += "margin " + lenstr(st.mt) + " " + lenstr(st.mr) + " " + lenstr(st.mb) + " " + lenstr(st.ml) + "\n";
	s += "padding " + lenstr(st.pt) + " " + lenstr(st.pr) + " " + lenstr(st.pb) + " " + lenstr(st.pl) + "\n";
	s += sys->sprint("border-width %d %d %d %d\n", st.bt, st.br, st.bb, st.bl);
	s += "color " + colstr(st.color) + "\n";
	if(st.textfill != Ccurrent)
		s += "-webkit-text-fill-color " + colstr(st.textfill) + "\n";
	s += "background-color " + colstr(st.bgcolor) + "\n";
	fam := "";
	for(l := st.family; l != nil; l = tl l) {
		if(fam != "")
			fam += ",";
		fam += hd l;
	}
	s += "font-family " + fam + "\n";
	s += "font-size " + realstr(st.fontsize) + "px\n";
	s += sys->sprint("font-weight %d\n", st.weight);
	s += "font-style " + nameof(names3, st.fontstyle) + "\n";
	s += "line-height " + lenstr(st.lineheight) + "\n";
	s += "text-align " + nameof(names4, st.align) + "\n";
	if(st.kidalign != 0)
		s += "-internal-align-children " + nameof(names4, st.kidalign) + "\n";
	s += "white-space " + nameof(names5, st.whitespace) + "\n";
	s += "opacity " + realstr(st.opacity) + "\n";
	if(st.translated)
		s += "transform translate(" + lenstr(st.tx) + ", " + lenstr(st.ty) + ")\n";
	s += "visibility " + nameof(names6, st.visibility) + "\n";
	if(st.display == Dflex || st.display == Dinlineflex) {
		s += "flex-direction " + nameof(names7, st.flexdir) + "\n";
		s += "flex " + realstr(st.grow) + " " + realstr(st.shrink) + " " + lenstr(st.basis) + "\n";
	}
	if(st.content != nil)
		s += "content " + css->tostring(st.content) + "\n";
	return s;
}

displaynames := array[] of {
	"none", "contents", "block", "inline", "inline-block", "flow-root", "list-item",
	"flex", "inline-flex", "grid", "inline-grid", "table", "inline-table",
	"table-row-group", "table-header-group", "table-footer-group", "table-row",
	"table-cell", "table-column-group", "table-column", "table-caption",
	"grid-lanes", "inline-grid-lanes",
};

# a value's name in a dump; one with none (a value added and not
# named: grid-lanes, which raised from the session's style file) its number
nameof(a: array of string, i: int): string
{
	if(i < 0 || i >= len a)
		return string i;
	return a[i];
}

lenstr(l: Len): string
{
	case l.kind {
	Lpx =>
		if(l.pct == 0.0)
			return realstr(l.px) + "px";
		if(l.px == 0.0)
			return realstr(l.pct) + "%";
		return "calc(" + realstr(l.pct) + "% + " + realstr(l.px) + "px)";
	Lauto => return "auto";
	Lnone => return "none";
	Lnormal => return "normal";
	Lnum => return realstr(l.px);
	Lmin => return "min-content";
	Lmax => return "max-content";
	Lfit => return "fit-content";
	Lstretch => return "stretch";
	Lcontent => return "content";
	Lcalc => return "calc(...)";
	}
	return "?";
}

realstr(r: real): string
{
	if(r == real int r)
		return string int r;
	return sys->sprint("%.4g", r);
}

colstr(c: int): string
{
	if(c == Ccurrent)
		return "currentcolor";
	return sys->sprint("#%.8ux", c);
}

mixspace(name: string): int
{
	case name {
	"srgb" => return CSsrgb;
	"srgb-linear" => return CSsrgblinear;
	"oklab" => return CSoklab;
	"oklch" => return CSoklch;
	"lab" => return CSlab;
	"lch" => return CSlch;
	"hsl" => return CShsl;
	"hwb" => return CShwb;
	"xyz" or "xyz-d65" => return CSxyz;
	"xyz-d50" => return CSxyzd50;
	"display-p3" => return CSp3;
	"display-p3-linear" => return CSp3linear;
	"a98-rgb" => return CSa98;
	"prophoto-rgb" => return CSprophoto;
	"rec2020" => return CSrec2020;
	}
	return -1;
}

huemethod(name: string): int
{
	case name {
	"shorter" => return Hshorter;
	"longer" => return Hlonger;
	"increasing" => return Hincreasing;
	"decreasing" => return Hdecreasing;
	}
	return -1;
}

polar(sp: int): int
{
	return sp == CSoklch || sp == CSlch || sp == CShsl || sp == CShwb;
}

NOHUE: con Missing;	# a hue that is missing (powerless)

pcolint(c: int): ref Pcol
{
	r := array[4] of real;
	for(i := 0; i < 4; i++)
		r[i] = real ((c >> (24 - 8*i)) & 255) / 255.0;
	return ref Pcol(CSsrgb, r, 1);
}

# a channel of channels()'s, full what 100% of it is, or Missing
chexact(c: (int, real), full: real): real
{
	if(c.t0 == Kident)
		return Missing;
	return chval(c, full);
}

# the colour t is as it was written (Color 4 §4.4, §12)
exactcolour(t: ref Tok, cur: int): ref Pcol
{
	(ok, c) := colorin(array[] of {t}, cur);
	if(!ok)
		return nil;
	if(c == Ccurrent) {
		if(curexact != nil)
			return ref *curexact;
		c = cur;
	}
	if(t.kind != Kfunction || (k := nows(t.kids)) == nil)
		return pcolint(c);
	m := mixcur;
	mixcur = cur;
	p := exactfn(t, k, c);
	mixcur = m;
	return p;
}

curexact: ref Pcol;	# what currentcolor is, when it is no pixel's

exactfn(t: ref Tok, k: array of ref Tok, c: int): ref Pcol
{
	if(k[0].kind == Kident && lower(k[0].s) == "from")
		return relexact(t, k);
	nm := lower(t.s);
	space := CSsrgb;
	case nm {
	"color-mix" =>
		(nil, p) := colormixr(t);
		return p;
	"light-dark" =>
		args := splitcommas(t.kids);
		if(isdark())
			args = tl args;
		return exactcolour(nows(hd args)[0], mixcur);
	"rgb" or "rgba" =>
		;
	"hsl" or "hsla" =>
		space = CShsl;
	"hwb" =>
		space = CShwb;
	"lab" =>
		space = CSlab;
	"lch" =>
		space = CSlch;
	"oklab" =>
		space = CSoklab;
	"oklch" =>
		space = CSoklch;
	"color" =>
		if((space = mixspace(lower(k[0].s))) < 0)
			return pcolint(c);
		k = k[1:];
	* =>
		return pcolint(c);
	}
	(cok, ch, al) := channels(ref Tok(Kfunction, nm, 0.0, 0, k, nil));
	if(!cok)
		return pcolint(c);
	p := chcolour(nm, space, ch, al);
	none := 0;
	for(i := 0; i < 4; i++)
		if(p.c[i] == Missing)
			none = 1;
	if(space == CSsrgb && nm != "color") {
		if(!none)
			return pcolint(c);	# (clipped and rounded, as it is painted)
		for(i = 0; i < 3; i++)
			if(p.c[i] != Missing)
				p.c[i] = clip01(p.c[i]);
	}
	if((space == CShsl || space == CShwb) && !none)
		p.legacy = 1;
	return p;
}

isdark(): int
{
	if(schemedark < 0 && lastenv != nil)
		return lastenv.dark > 0;
	return schemedark > 0;
}

# whether v is a colour that a pixel does not say all of: nm's in st's
# exact list, for the computed value
setexact(st: ref St, nm: string, v: array of ref Tok)
{
	p: ref Pcol;
	if(v != nil && (x := nows(v)) != nil && x[0].kind == Kfunction && !plaincolour(x[0])) {
		p = exactcolour(x[0], mixcur);
		if(p != nil && p.legacy)
			p = nil;
	}
	if(p == nil && st.exact == nil)
		return;
	r: list of (string, ref Pcol);
	for(l := st.exact; l != nil; l = tl l)
		if((hd l).t0 != nm)
			r = hd l :: r;
	if(p != nil)
		r = (nm, p) :: r;
	st.exact = r;
}

plaincolour(t: ref Tok): int
{
	case lower(t.s) {
	"rgb" or "rgba" or "hsl" or "hsla" or "hwb" =>
		for(i := 0; i < len t.kids; i++)
			if(t.kids[i].kind == Kident)
				return 0;	# from, none
		return 1;
	}
	return 0;
}

exactof(st: ref St, nm: string): ref Pcol
{
	for(l := st.exact; l != nil; l = tl l)
		if((hd l).t0 == nm)
			return (hd l).t1;
	return nil;
}

# a computed colour as CSSOM writes it (Color 4 §15); nil for one of the
# old kind, whose pixel says it
exacttext(p: ref Pcol): string
{
	if(p.legacy)
		return nil;
	none := 0;
	for(i := 0; i < 4; i++)
		if(p.c[i] == Missing)
			none = 1;
	if((p.space == CShsl || p.space == CShwb) && !none)
		p = convcolour(p, CSsrgb);
	(s, sep) := ("", "");
	pct := 0;
	case p.space {
	CSlab =>	s = "lab(";
	CSlch =>	s = "lch(";
	CSoklab =>	s = "oklab(";
	CSoklch =>	s = "oklch(";
	CShsl =>	(s, pct) = ("hsl(", 1);
	CShwb =>	(s, pct) = ("hwb(", 1);
	CSxyz =>	(s, sep) = ("color(xyz-d65", " ");
	* =>	(s, sep) = ("color(" + spacename(p.space), " ");
	}
	for(i = 0; i < 3; i++) {
		s += sep;
		sep = " ";
		v := p.c[i];
		if(v == Missing) {
			s += "none";
			continue;
		}
		if(p.space == CSlch && i == 2 || p.space == CSoklch && i == 2 || pct && i == 0)
			if(math->fabs(v) >= CALCMAX)
				v = 0.0;
			else
				v -= 360.0 * math->floor(v / 360.0);
		if((p.space == CSlch || p.space == CSoklch) && i == 1 && v >= CALCMAX)
			s += "calc(infinity)";
		else if(pct && i > 0)
			s += realtext(v * 100.0) + "%";
		else
			s += realtext(v);
	}
	if(p.c[3] == Missing)
		s += " / none";
	else if(p.c[3] != 1.0)
		s += " / " + realtext(p.c[3]);
	return s + ")";
}

realtext(v: real): string
{
	if(v != v)
		return "0";
	if(math->fabs(v) < 5e-7)
		return "0";
	if(math->fabs(v) < 0.001)
		return trimzeros(sys->sprint("%.8f", v));
	return sys->sprint("%.6g", v);
}

trimzeros(s: string): string
{
	n := len s;
	while(n > 1 && s[n-1] == '0')
		n--;
	if(s[n-1] == '.')
		n--;
	return s[0:n];
}

spacename(sp: int): string
{
	case sp {
	CSsrgb =>	return "srgb";
	CSsrgblinear =>	return "srgb-linear";
	CSxyzd50 =>	return "xyz-d50";
	CSp3 =>	return "display-p3";
	CSp3linear =>	return "display-p3-linear";
	CSa98 =>	return "a98-rgb";
	CSprophoto =>	return "prophoto-rgb";
	CSrec2020 =>	return "rec2020";
	}
	return "xyz";
}

# what a component is, for a missing one to stay missing in another
# space that has its like (Color 4 §12.2); 0 for none
analogue(sp, i: int): int
{
	case sp {
	CSlab or CSoklab =>	return 4 + i * 3;	# lightness 4, a 7, b 10
	CSlch or CSoklch =>	return 4 + i;	# lightness 4, colourfulness 5, hue 6
	CShsl =>	return 6 - i;	# hue 6, colourfulness 5, lightness 4
	CShwb =>	return 6 * (i == 0);
	}
	return i + 1;	# red (x) 1, green (y) 2, blue (z) 3
}

# whether c of space sp has no colour to speak of, its hue then saying
# nothing (Color 4 §12.1), as Chromium measures it
achromatic(sp: int, c: array of real): int
{
	case sp {
	CShsl =>	return math->fabs(c[1]) <= 1.0001e-5;
	CShwb =>	return c[1] + c[2] >= 1.0 - 1.0001e-5;
	CSlch =>	return math->fabs(c[1]) <= 0.0015001;
	CSoklch =>	return math->fabs(c[1]) <= 4.001e-6;
	}
	return 0;
}

grey(sp: int, c: array of real)
{
	case sp {
	CShsl or CSlch or CSoklch =>
		c[1] = 0.0;
	CShwb =>
		if((t := c[1] + c[2]) > 0.0 && t < 1.0)
			c[2] = 1.0 - c[1];
	}
}

# p in another space, unclipped
convcolour(p: ref Pcol, sp: int): ref Pcol
{
	c := array[4] of real;
	c[0:] = p.c;
	if(p.space == sp)
		return ref Pcol(sp, c, p.legacy);
	miss := 0;	# components missing, a bit each
	for(i := 0; i < 3; i++)
		if(c[i] == Missing) {
			miss |= 1 << i;
			c[i] = 0.0;
		}
	if(achromatic(p.space, c))
		grey(p.space, c);
	c3 := c[3];
	# to linear sRGB, and from there
	(r, g, b) := linof(c, p.space);
	(c[0], c[1], c[2]) = linto(r, g, b, sp);
	c[3] = c3;
	if(polar(sp) && achromatic(sp, c)) {
		grey(sp, c);
		c[hueof(sp)] = Missing;
	}
	if(miss == 7)
		c[0] = c[1] = c[2] = Missing;
	else if(miss != 0) {
		for(i = 0; i < 3; i++)
			if(miss & (1 << i))
				for(j := 0; j < 3; j++)
					if(analogue(sp, j) == analogue(p.space, i))
						c[j] = Missing;
		# sets that say one thing between them: all but the hue, and
		# the two of a Lab that its colourfulness and hue are of
		if(polar(p.space) && polar(sp) && miss == (7 & ~(1 << hueof(p.space)))) {
			for(j = 0; j < 3; j++)
				if(j != hueof(sp))
					c[j] = Missing;
		} else if((p.space == CSlab || p.space == CSoklab) && polar(sp) && (miss & 6) == 6 && sp != CShwb)
			for(j = 0; j < 3; j++) {
				if(analogue(sp, j) == 5 || analogue(sp, j) == 6)
					c[j] = Missing;
			}
		else if((p.space == CSlch || p.space == CSoklch) && (sp == CSlab || sp == CSoklab) && (miss & 6) == 6)
			c[1] = c[2] = Missing;
	}
	return ref Pcol(sp, c, 0);
}

# which component of a polar space its hue is
hueof(sp: int): int
{
	if(sp == CShsl || sp == CShwb)
		return 0;
	return 2;
}

# Two colours of one space mixed f of the way: what one has not is the
# other's, their alphas premultiplied into the components that are not a
# hue, the hue going round as asked (Color 4 §12.3, §12.4)
mixcolours(a, b: ref Pcol, f: real, hue: int): ref Pcol
{
	ca := array[4] of real;
	cb := array[4] of real;
	(ca[0:], cb[0:]) = (a.c, b.c);
	r := array[4] of real;
	for(i := 0; i < 4; i++) {
		r[i] = 0.0;
		if(ca[i] == Missing && cb[i] == Missing) {
			ca[i] = cb[i] = real (i == 3);
			r[i] = Missing;
		} else if(ca[i] == Missing)
			ca[i] = cb[i];
		else if(cb[i] == Missing)
			cb[i] = ca[i];
	}
	hi := -1;	# which component is a hue
	case a.space {
	CSoklch or CSlch =>
		hi = 2;
	CShsl or CShwb =>
		hi = 0;
	}
	if(hi >= 0)
		(ca[hi], cb[hi]) = huesof(ca[hi], cb[hi], hue);
	(aa, ba) := (ca[3], cb[3]);
	al := aa + (ba - aa) * f;
	for(i = 0; i < 3; i++) {
		if(r[i] == Missing)
			continue;
		if(i == hi || al <= 0.0)
			r[i] = ca[i] + (cb[i] - ca[i]) * f;
		else
			r[i] = (ca[i]*aa + (cb[i]*ba - ca[i]*aa) * f) / al;
	}
	if(r[3] != Missing)
		r[3] = clip01(al);
	return ref Pcol(a.space, r, 0);
}

huesof(h1, h2: real, hue: int): (real, real)
{
	h1 -= 360.0 * math->floor(h1/360.0);
	h2 -= 360.0 * math->floor(h2/360.0);
	d := h2 - h1;
	case hue {
	Hshorter =>
		if(d > 180.0)
			h1 += 360.0;
		else if(d < -180.0)
			h2 += 360.0;
	Hlonger =>
		if(d > 0.0 && d < 180.0)
			h1 += 360.0;
		else if(d > -180.0 && d <= 0.0)
			h2 += 360.0;
	Hincreasing =>
		if(h2 < h1)
			h2 += 360.0;
	Hdecreasing =>
		if(h1 < h2)
			h1 += 360.0;
	}
	return (h1, h2);
}

pixelcolour(p: ref Pcol): int
{
	c := array[4] of real;
	c[0:] = p.c;
	for(i := 0; i < 4; i++)
		if(c[i] == Missing)
			c[i] = 0.0;
	return fromspace(c[0], c[1], c[2], c[3], p.space);
}

# a colour's components as linear sRGB, unclipped
linof(c: array of real, sp: int): (real, real, real)
{
	case sp {
	CSsrgb =>
		return (srgblin(c[0]), srgblin(c[1]), srgblin(c[2]));
	CSsrgblinear =>
		return (c[0], c[1], c[2]);
	CShsl =>
		(r, g, b) := hsl2rgb(c[0], c[1], c[2]);
		return (srgblin(r), srgblin(g), srgblin(b));
	CShwb =>
		(w, bk) := (c[1], c[2]);
		if(w + bk >= 1.0) {
			gr := srgblin(w/(w+bk));
			return (gr, gr, gr);
		}
		(r, g, b) := hsl2rgb(c[0], 1.0, 0.5);
		f := 1.0 - w - bk;
		return (srgblin(r*f + w), srgblin(g*f + w), srgblin(b*f + w));
	CSoklab =>
		return oklab2lin(c[0], c[1], c[2]);
	CSoklch =>
		h := c[2] * Math->Pi / 180.0;
		return oklab2lin(c[0], c[1]*math->cos(h), c[1]*math->sin(h));
	}
	x, y, z: real;
	if(sp == CSlab || sp == CSlch) {
		(a, b) := (c[1], c[2]);
		if(sp == CSlch) {
			h := c[2] * Math->Pi / 180.0;
			(a, b) = (c[1]*math->cos(h), c[1]*math->sin(h));
		}
		fy := (c[0] + 16.0)/116.0;
		(x, y, z) = d50to65(labf(fy + a/500.0) * 0.3457/0.3585, labf(fy), labf(fy - b/200.0) * (1.0 - 0.3457 - 0.3585)/0.3585);
	} else {
		nm := spacename(sp);
		(x, y, z) = lin2xyz(nm, translin(nm, c[0]), translin(nm, c[1]), translin(nm, c[2]));
	}
	return (3.2409699419045226*x - 1.537383177570094*y - 0.4986107602930034*z,
		-0.9692436362808796*x + 1.8759675015077202*y + 0.04155505740717559*z,
		0.05563007969699366*x - 0.20397695888897652*y + 1.0569715142428786*z);
}

# and linear sRGB's in a space
linto(r, g, b: real, sp: int): (real, real, real)
{
	case sp {
	CSsrgblinear =>
		return (r, g, b);
	CSsrgb =>
		return (linenc("srgb", r), linenc("srgb", g), linenc("srgb", b));
	CShsl or CShwb =>
		(h, x, y, nil) := hslof(linenc("srgb", r), linenc("srgb", g), linenc("srgb", b), 1.0, sp);
		return (h, x, y);
	CSoklab =>
		return lin2oklab(r, g, b);
	CSoklch =>
		(l, a, bb) := lin2oklab(r, g, b);
		(l, a, bb, nil) = lchof(l, a, bb, 0.0002, 1.0);
		return (l, a, bb);
	}
	(x, y, z) := lin2xyz("srgb", r, g, b);
	if(sp == CSlab || sp == CSlch) {
		(x, y, z) = xyz2lin("xyz-d50", x, y, z);
		fx := mlabf(x * 0.3585/0.3457);
		fy := mlabf(y);
		fz := mlabf(z * 0.3585/(1.0 - 0.3457 - 0.3585));
		(l, a, bb) := (116.0*fy - 16.0, 500.0*(fx - fy), 200.0*(fy - fz));
		if(sp == CSlch)
			(l, a, bb, nil) = lchof(l, a, bb, 0.02, 1.0);
		return (l, a, bb);
	}
	nm := spacename(sp);
	(x, y, z) = xyz2lin(nm, x, y, z);
	return (linenc(nm, x), linenc(nm, y), linenc(nm, z));
}

# a colour in a space: three components and alpha (0 to 1)
tospace(c: int, sp: int): (real, real, real, real)
{
	r := real ((c >> 24) & 255) / 255.0;
	g := real ((c >> 16) & 255) / 255.0;
	b := real ((c >> 8) & 255) / 255.0;
	al := real (c & 255) / 255.0;
	case sp {
	CSsrgb =>
		return (r, g, b, al);
	CShsl or CShwb =>
		return hslof(r, g, b, al, sp);
	CSp3 or CSp3linear or CSa98 or CSprophoto or CSrec2020 =>
		(r, g, b) = linto(srgblin(r), srgblin(g), srgblin(b), sp);
		return (r, g, b, al);
	}
	(lr, lg, lb) := (mlin(r), mlin(g), mlin(b));
	if(sp == CSsrgblinear)
		return (lr, lg, lb, al);
	if(sp == CSoklab || sp == CSoklch) {
		l := mcbrt(0.4122214708*lr + 0.5363325363*lg + 0.0514459929*lb);
		m := mcbrt(0.2119034982*lr + 0.6806995451*lg + 0.1073969566*lb);
		s := mcbrt(0.0883024619*lr + 0.2817188376*lg + 0.6299787005*lb);
		L := 0.2104542553*l + 0.7936177850*m - 0.0040720468*s;
		A := 1.9779984951*l - 2.4285922050*m + 0.4505937099*s;
		B := 0.0259040371*l + 0.7827717662*m - 0.8086757660*s;
		if(sp == CSoklab)
			return (L, A, B, al);
		return lchof(L, A, B, 0.0002, al);
	}
	x := 0.4123908*lr + 0.3575843*lg + 0.1804808*lb;
	y := 0.2126390*lr + 0.7151687*lg + 0.0721923*lb;
	z := 0.0193308*lr + 0.1191948*lg + 0.9505322*lb;
	if(sp == CSxyz)
		return (x, y, z, al);
	# to D50, by Bradford
	(x, y, z) = (1.0479298*x + 0.0229469*y - 0.0501923*z, 0.0296278*x + 0.9904344*y - 0.0170738*z, -0.0092430*x + 0.0150552*y + 0.7518743*z);
	if(sp == CSxyzd50)
		return (x, y, z, al);
	fx := mlabf(x / 0.96422);
	fy := mlabf(y);
	fz := mlabf(z / 0.82521);
	L := 116.0*fy - 16.0;
	A := 500.0*(fx - fy);
	B := 200.0*(fy - fz);
	if(sp == CSlab)
		return (L, A, B, al);
	return lchof(L, A, B, 0.02, al);
}

hslof(r, g, b, al: real, sp: int): (real, real, real, real)
{
	mx := fmax(r, fmax(g, b));
	mn := fmin(r, fmin(g, b));
	d := mx - mn;
	h := NOHUE;
	if(d < 1e-6)
		d = 0.0;	# (a grey, but for rounding)
	if(d > 0.0) {
		if(mx == r)
			h = 60.0 * math->fmod((g - b) / d, 6.0);
		else if(mx == g)
			h = 60.0 * ((b - r) / d + 2.0);
		else
			h = 60.0 * ((r - g) / d + 4.0);
		if(h < 0.0)
			h += 360.0;
	}
	if(sp == CShwb)
		return (h, mn, 1.0 - mx, al);
	l := (mx + mn) / 2.0;
	sat := 0.0;
	if(d > 0.0)
		sat = d / (1.0 - math->fabs(2.0*l - 1.0));
	return (h, sat, l, al);
}

lchof(l, a, b, eps, al: real): (real, real, real, real)
{
	c := math->sqrt(a*a + b*b);
	h := NOHUE;
	if(c > eps) {
		h = math->atan2(b, a) * 180.0 / Math->Pi;
		if(h < 0.0)
			h += 360.0;
	}
	return (l, c, h, al);
}

# back to sRGB, clipped into its gamut, as 0xRRGGBBAA
fromspace(c1, c2, c3, al: real, sp: int): int
{
	(r, g, b) := (c1, c2, c3);
	case sp {
	CSsrgb =>
		;
	CShsl or CShwb =>
		h := math->fmod(c1, 360.0);
		if(h < 0.0)
			h += 360.0;
		if(sp == CShwb) {
			(w, bk) := (c2, c3);
			if(w + bk >= 1.0) {
				gr := w / (w + bk);
				(r, g, b) = (gr, gr, gr);
			} else {
				(r, g, b) = mhslrgb(h, 1.0, 0.5);
				f := 1.0 - w - bk;
				(r, g, b) = (r*f + w, g*f + w, b*f + w);
			}
		} else
			(r, g, b) = mhslrgb(h, c2, c3);
	CSp3 or CSp3linear or CSa98 or CSprophoto or CSrec2020 =>
		(lr, lg, lb) := linof(array[] of {c1, c2, c3}, sp);
		(r, g, b) = (mgam(lr), mgam(lg), mgam(lb));
	* =>
		(lr, lg, lb) := (c1, c2, c3);
		if(sp == CSoklab || sp == CSoklch) {
			(L, A, B) := (c1, c2, c3);
			if(sp == CSoklch)
				(A, B) = (c2 * math->cos(c3 * Math->Pi / 180.0), c2 * math->sin(c3 * Math->Pi / 180.0));
			l := L + 0.3963377774*A + 0.2158037573*B;
			m := L - 0.1055613458*A - 0.0638541728*B;
			s := L - 0.0894841775*A - 1.2914855480*B;
			(l, m, s) = (l*l*l, m*m*m, s*s*s);
			lr = 4.0767416621*l - 3.3077115913*m + 0.2309699292*s;
			lg = -1.2684380046*l + 2.6097574011*m - 0.3413193965*s;
			lb = -0.0041960863*l - 0.7034186147*m + 1.7076147010*s;
		} else if(sp != CSsrgblinear) {
			(x, y, z) := (c1, c2, c3);
			if(sp == CSlab || sp == CSlch) {
				(L, A, B) := (c1, c2, c3);
				if(sp == CSlch)
					(A, B) = (c2 * math->cos(c3 * Math->Pi / 180.0), c2 * math->sin(c3 * Math->Pi / 180.0));
				fy := (L + 16.0) / 116.0;
				fx := A / 500.0 + fy;
				fz := fy - B / 200.0;
				(x, y, z) = (mlabinv(fx) * 0.96422, mlabinv(fy), mlabinv(fz) * 0.82521);
			}
			if(sp != CSxyz)	# from D50
				(x, y, z) = (0.9554734*x - 0.0230985*y + 0.0632593*z, -0.0283697*x + 1.0099955*y + 0.0210414*z, 0.0123140*x - 0.0205077*y + 1.3303659*z);
			lr = 3.2409699*x - 1.5373832*y - 0.4986108*z;
			lg = -0.9692436*x + 1.8759675*y + 0.0415551*z;
			lb = 0.0556301*x - 0.2039770*y + 1.0569715*z;
		}
		(r, g, b) = (mgam(lr), mgam(lg), mgam(lb));
	}
	return (mbyte8(r) << 24) | (mbyte8(g) << 16) | (mbyte8(b) << 8) | mbyte8(al);
}

mhslrgb(h, s, l: real): (real, real, real)
{
	c := (1.0 - math->fabs(2.0*l - 1.0)) * s;
	x := c * (1.0 - math->fabs(math->fmod(h / 60.0, 2.0) - 1.0));
	m := l - c/2.0;
	(r, g, b) := (0.0, 0.0, 0.0);
	if(h < 60.0)
		(r, g, b) = (c, x, 0.0);
	else if(h < 120.0)
		(r, g, b) = (x, c, 0.0);
	else if(h < 180.0)
		(r, g, b) = (0.0, c, x);
	else if(h < 240.0)
		(r, g, b) = (0.0, x, c);
	else if(h < 300.0)
		(r, g, b) = (x, 0.0, c);
	else
		(r, g, b) = (c, 0.0, x);
	return (r + m, g + m, b + m);
}

mbyte8(v: real): int
{
	if(v <= 0.0)
		return 0;
	if(v >= 1.0)
		return 255;
	return int (v * 255.0 + 1e-9);	# (rounds; a half that came out a hair under it is up)
}

mlin(c: real): real
{
	if(c <= 0.04045)
		return c / 12.92;
	return math->pow((c + 0.055) / 1.055, 2.4);
}

mgam(c: real): real
{
	if(c <= 0.0031308)
		return 12.92 * c;
	return 1.055 * math->pow(c, 1.0/2.4) - 0.055;
}

mcbrt(x: real): real
{
	if(x < 0.0)
		return -math->pow(-x, 1.0/3.0);
	return math->pow(x, 1.0/3.0);
}

mlabf(t: real): real
{
	if(t > 216.0/24389.0)
		return mcbrt(t);
	return (24389.0/27.0 * t + 16.0) / 116.0;
}

mlabinv(f: real): real
{
	if(f*f*f > 216.0/24389.0)
		return f*f*f;
	return (116.0*f - 16.0) / (24389.0/27.0);
}

fmax(a, b: real): real
{
	if(a > b)
		return a;
	return b;
}

fmin(a, b: real): real
{
	if(a < b)
		return a;
	return b;
}

# overflow-wrap's own value is kept in keepall's bits 3 and 4, beside
# word-break's (keep-all 1, manual 2, auto-phrase 3, break-word 4);
# anywhere is what they make together: word-break: break-word is
# overflow-wrap: anywhere whatever overflow-wrap is (Text 4 §5.2)
wrapany(st: ref St)
{
	if((st.keepall & 7) == 4)
		st.anywhere = 2;
	else
		st.anywhere = (st.keepall >> 3) & 3;
}

tokarray(l: list of ref Tok): array of ref Tok
{
	n := len l;
	a := array[n] of ref Tok;
	for(; l != nil; l = tl l)
		a[--n] = hd l;
	return a;
}
