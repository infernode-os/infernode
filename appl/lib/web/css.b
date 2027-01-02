implement Css;

#
# CSS syntax.  See module/web/css.m.
#
# Tokenizing follows CSS Syntax 3 §4; the token stream is then folded
# into component values (functions and blocks hold their contents), and
# every later stage walks those arrays.  Rule and declaration parsing
# follows §5 with the 2023 nesting changes: inside a style rule, an
# identifier starts a declaration unless what follows is a {} block, in
# which case it is a nested rule.
#

include "sys.m";
	sys: Sys;
include "web/css.m";

init()
{
	sys = load Sys Sys->PATH;
}

# ---- tokenizer (§4) ----

Fint, Fplus: con 1<<iota;	# Tok.flag bits for numbers

Lx: adt {
	s:	string;
	i:	int;
	custom:	int;	# in a custom property's declaration, or a query of one: its tokens keep how they are written
};

preprocess(s: string): string
{
	for(i := 0; i < len s; i++)
		if(s[i] == '\r' || s[i] == '\f' || s[i] == 0)
			break;
	if(i == len s)
		return s;
	r := s[0:i];
	for(; i < len s; i++)
		case s[i] {
		'\r' =>
			r[len r] = '\n';
			if(i+1 < len s && s[i+1] == '\n')
				i++;
		'\f' =>
			r[len r] = '\n';
		0 =>
			r[len r] = 16rFFFD;
		* =>
			r[len r] = s[i];
		}
	return r;
}

peek(l: ref Lx, k: int): int
{
	if(l.i+k < len l.s)
		return l.s[l.i+k];
	return -1;
}

isws(c: int): int
{
	return c == ' ' || c == '\t' || c == '\n';
}

isdigit(c: int): int
{
	return c >= '0' && c <= '9';
}

ishex(c: int): int
{
	return isdigit(c) || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F');
}

isnamestart(c: int): int
{
	return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || c == '_' || c >= 16r80;
}

isname(c: int): int
{
	return isnamestart(c) || isdigit(c) || c == '-';
}

validescape(c0, c1: int): int
{
	return c0 == '\\' && c1 != '\n' && c1 != -1;
}

startsident(c0, c1, c2: int): int
{
	if(c0 == '-')
		return isnamestart(c1) || c1 == '-' || validescape(c1, c2);
	if(isnamestart(c0))
		return 1;
	return validescape(c0, c1);
}

startsnumber(c0, c1, c2: int): int
{
	if(c0 == '+' || c0 == '-') {
		if(isdigit(c1))
			return 1;
		return c1 == '.' && isdigit(c2);
	}
	if(c0 == '.')
		return isdigit(c1);
	return isdigit(c0);
}

# after the backslash
escape(l: ref Lx): int
{
	c := peek(l, 0);
	if(c == -1)
		return 16rFFFD;
	l.i++;
	if(!ishex(c))
		return c;
	v := hexdigit(c);
	for(n := 1; n < 6 && ishex(peek(l, 0)); n++)
		v = v*16 + hexdigit(l.s[l.i++]);
	if(isws(peek(l, 0)))
		l.i++;
	if(v == 0 || v > 16r10FFFF || (v >= 16rD800 && v <= 16rDFFF))
		v = 16rFFFD;
	return v;
}

hexdigit(c: int): int
{
	if(isdigit(c))
		return c - '0';
	if(c >= 'a' && c <= 'f')
		return c - 'a' + 10;
	return c - 'A' + 10;
}

name(l: ref Lx): string
{
	r := "";
	for(;;) {
		c := peek(l, 0);
		if(isname(c)) {
			r[len r] = c;
			l.i++;
		} else if(validescape(c, peek(l, 1))) {
			l.i++;
			r[len r] = escape(l);
		} else
			return r;
	}
}

tok(kind: int, s: string): ref Tok
{
	return ref Tok(kind, s, 0.0, 0, nil, nil);
}

# (value, flags): Fint if integer-valued, Fplus if written with a '+'
number(l: ref Lx): (real, int)
{
	st := l.i;
	isint := Fint;
	if(peek(l, 0) == '+')
		isint |= Fplus;
	if(peek(l, 0) == '+' || peek(l, 0) == '-')
		l.i++;
	while(isdigit(peek(l, 0)))
		l.i++;
	if(peek(l, 0) == '.' && isdigit(peek(l, 1))) {
		isint &= ~Fint;
		l.i += 2;
		while(isdigit(peek(l, 0)))
			l.i++;
	}
	c := peek(l, 0);
	if(c == 'e' || c == 'E') {
		c1 := peek(l, 1);
		if(isdigit(c1) || ((c1 == '+' || c1 == '-') && isdigit(peek(l, 2)))) {
			isint &= ~Fint;
			l.i += 2;
			while(isdigit(peek(l, 0)))
				l.i++;
		}
	}
	t := l.s[st:l.i];
	if(len t > 0 && t[0] == '+')
		t = t[1:];
	return (real t, isint);
}

numeric(l: ref Lx): ref Tok
{
	(n, isint) := number(l);
	if(startsident(peek(l, 0), peek(l, 1), peek(l, 2))) {
		t := tok(Kdimension, lower(name(l)));
		t.n = n;
		t.flag = isint;
		return t;
	}
	if(peek(l, 0) == '%') {
		l.i++;
		t := tok(Kpercent, nil);
		t.n = n;
		t.flag = isint;
		return t;
	}
	t := tok(Knumber, nil);
	t.n = n;
	t.flag = isint;
	return t;
}

identlike(l: ref Lx): ref Tok
{
	if((r := urange(l)) != nil)
		return r;
	s := name(l);
	if(peek(l, 0) == '(') {
		l.i++;
		if(lower(s) == "url") {
			while(isws(peek(l, 0)) && isws(peek(l, 1)))
				l.i++;
			c := peek(l, 0);
			if(isws(c))
				c = peek(l, 1);
			if(c != '"' && c != '\'')
				return url(l);
		}
		return tok(Kfunction, lower(s));
	}
	return tok(Kident, s);
}

# U+0000-00FF, u+4??: a unicode-range, as one identifier, as written.
# As numbers and dimensions its digits are lost ("+0131" is 131,
# "+1E00" is 1, "-00FF" is a dimension of unit "ff").  CSS Syntax now
# re-reads the tokens' text instead (§7.1); without that text, taken
# here, and only where it has a digit or "?", so that u+a, u+b (an
# adjacent-sibling selector) stay as they are.
urange(l: ref Lx): ref Tok
{
	c := peek(l, 0);
	if(c != 'u' && c != 'U' || peek(l, 1) != '+')
		return nil;
	i := l.i + 2;
	n := 0;
	digit := 0;
	while(i < len l.s && n < 6 && (ishex(l.s[i]) || l.s[i] == '?')) {
		if(isdigit(l.s[i]) || l.s[i] == '?')
			digit = 1;
		i++;
		n++;
	}
	if(n == 0)
		return nil;
	if(i + 1 < len l.s && l.s[i] == '-' && ishex(l.s[i+1])) {
		i++;
		m := 0;
		while(i < len l.s && m < 6 && ishex(l.s[i])) {
			if(isdigit(l.s[i]))
				digit = 1;
			i++;
			m++;
		}
	}
	if(!digit || i < len l.s && isname(l.s[i]))
		return nil;
	t := tok(Kident, l.s[l.i:i]);
	l.i = i;
	return t;
}

url(l: ref Lx): ref Tok
{
	while(isws(peek(l, 0)))
		l.i++;
	r := "";
	for(;;) {
		c := peek(l, 0);
		case c {
		')' or -1 =>
			l.i++;
			return tok(Kurl, r);
		'"' or '\'' or '(' =>
			return badurl(l);
		'\\' =>
			if(!validescape(c, peek(l, 1)))
				return badurl(l);
			l.i++;
			r[len r] = escape(l);
		* =>
			if(isws(c)) {
				while(isws(peek(l, 0)))
					l.i++;
				if(peek(l, 0) == ')' || peek(l, 0) == -1) {
					l.i++;
					return tok(Kurl, r);
				}
				return badurl(l);
			}
			r[len r] = c;
			l.i++;
		}
	}
}

badurl(l: ref Lx): ref Tok
{
	for(;;) {
		c := peek(l, 0);
		if(c == -1)
			break;
		l.i++;
		if(c == ')')
			break;
		if(validescape(c, peek(l, 0)))
			l.i++;
	}
	return tok(Kbadurl, nil);
}

str(l: ref Lx, q: int): ref Tok
{
	r := "";
	for(;;) {
		c := peek(l, 0);
		if(c == -1 || c == q) {
			l.i++;
			return tok(Kstring, r);
		}
		if(c == '\n')
			return tok(Kbadstring, r);
		l.i++;
		if(c == '\\') {
			n := peek(l, 0);
			if(n == -1)
				continue;
			if(n == '\n') {
				l.i++;
				continue;
			}
			r[len r] = escape(l);
		} else
			r[len r] = c;
	}
}

next(l: ref Lx): ref Tok
{
	st := l.i;
	t := next1(l);
	if(l.custom) {
		case t.kind {
		Ksemicolon or Krbrace or Klbrace or Keof =>
			l.custom = 0;
		* =>
			raw := l.s[st:l.i];
			if(raw != written(t))
				t.raw = raw;
		}
	} else if(t.kind == Kident && len t.s > 2 && t.s[0] == '-' && t.s[1] == '-') {
		for(i := l.i; i < len l.s && isws(l.s[i]); i++)
			;
		l.custom = i < len l.s && l.s[i] == ':';
	}
	return t;
}

# a token as tostring has it, a function or block as far as it opens
written(t: ref Tok): string
{
	case t.kind {
	Kfunction =>	return t.s + "(";
	Klparen or Klbracket or Klbrace =>	return t.s;
	Krparen =>	return ")";
	Krbracket =>	return "]";
	}
	return tostring(array[] of {t});
}

next1(l: ref Lx): ref Tok
{
	# comments
	while(peek(l, 0) == '/' && peek(l, 1) == '*') {
		e := index(l.s, "*/", l.i+2);
		if(e < 0)
			l.i = len l.s;
		else
			l.i = e+2;
	}
	c := peek(l, 0);
	if(c == -1)
		return tok(Keof, nil);
	if(isws(c)) {
		while(isws(peek(l, 0)))
			l.i++;
		return tok(Kws, " ");
	}
	case c {
	'"' or '\'' =>
		l.i++;
		return str(l, c);
	'#' =>
		if(isname(peek(l, 1)) || validescape(peek(l, 1), peek(l, 2))) {
			l.i++;
			isid := startsident(peek(l, 0), peek(l, 1), peek(l, 2));
			t := tok(Khash, name(l));
			t.flag = isid;
			return t;
		}
	'(' =>
		l.i++;
		return tok(Klparen, "(");
	')' =>
		l.i++;
		return tok(Krparen, ")");
	'[' =>
		l.i++;
		return tok(Klbracket, "[");
	']' =>
		l.i++;
		return tok(Krbracket, "]");
	'{' =>
		l.i++;
		return tok(Klbrace, "{");
	'}' =>
		l.i++;
		return tok(Krbrace, "}");
	',' =>
		l.i++;
		return tok(Kcomma, ",");
	':' =>
		l.i++;
		return tok(Kcolon, ":");
	';' =>
		l.i++;
		return tok(Ksemicolon, ";");
	'+' or '.' =>
		if(startsnumber(c, peek(l, 1), peek(l, 2)))
			return numeric(l);
	'-' =>
		if(startsnumber(c, peek(l, 1), peek(l, 2)))
			return numeric(l);
		if(peek(l, 1) == '-' && peek(l, 2) == '>') {
			l.i += 3;
			return tok(Kcdc, nil);
		}
		if(startsident(c, peek(l, 1), peek(l, 2)))
			return identlike(l);
	'<' =>
		if(l.i+4 <= len l.s && l.s[l.i:l.i+4] == "<!--") {
			l.i += 4;
			return tok(Kcdo, nil);
		}
	'@' =>
		if(startsident(peek(l, 1), peek(l, 2), peek(l, 3))) {
			l.i++;
			return tok(Katkeyword, lower(name(l)));
		}
	'\\' =>
		if(validescape(c, peek(l, 1)))
			return identlike(l);
	* =>
		if(isdigit(c))
			return numeric(l);
		if(isnamestart(c))
			return identlike(l);
	}
	l.i++;
	r := "";
	r[0] = c;
	return tok(Kdelim, r);
}

# ---- component values (§5.4.7, §5.4.8) ----

tokenize(s: string): array of ref Tok
{
	l := ref Lx(preprocess(s), 0, 0);
	(v, nil) := values(l, Keof);
	return v;
}

# Component values up to the closing token (or EOF).
values(l: ref Lx, close: int): (array of ref Tok, int)
{
	a := array[16] of ref Tok;
	n := 0;
	for(;;) {
		t := next(l);
		if(t.kind == Keof || t.kind == close)
			break;
		case t.kind {
		Kfunction =>
			(t.kids, nil) = values(l, Krparen);
		Klparen =>
			t = ref Tok(Kblock, "(", 0.0, 0, nil, t.raw);
			(t.kids, nil) = values(l, Krparen);
		Klbracket =>
			t = ref Tok(Kblock, "[", 0.0, 0, nil, t.raw);
			(t.kids, nil) = values(l, Krbracket);
		Klbrace =>
			t = ref Tok(Kblock, "{", 0.0, 0, nil, nil);
			(t.kids, nil) = values(l, Krbrace);
		}
		if(n == len a) {
			b := array[2*n] of ref Tok;
			b[0:] = a;
			a = b;
		}
		a[n++] = t;
	}
	return (own(a[0:n]), n);
}

# v in an array of its own.  A slice keeps the whole array it was cut
# from: a rule that kept a slice of its sheet's tokens (an @media
# prelude, a declaration's value) kept every token of the sheet, 18M of
# a 700K sheet.
own(v: array of ref Tok): array of ref Tok
{
	if(v == nil)
		return nil;	# an empty value is not none: --a: ; is set, to nothing
	a := array[len v] of ref Tok;
	a[0:] = v;
	return a;
}

# url("..." cross-origin(anonymous) integrity("sha256-...")
# referrer-policy(origin)): the modifiers after the string, as fields
# put after the URL with \x01 before each; the fetch keeps to them
reqmods(v: array of ref Tok): string
{
	r := "";
	for(i := 0; i < len v; i++) {
		t := v[i];
		if(t.kind != Kfunction)
			continue;
		a := trim(t.kids);
		if(len a != 1)
			continue;
		case t.s {
		"cross-origin" =>
			if(a[0].kind == Kident && (a[0].s == "anonymous" || a[0].s == "use-credentials"))
				r += "\u0001cors=" + a[0].s;
		"integrity" =>
			if(a[0].kind == Kstring)
				r += "\u0001integrity=" + a[0].s;
		"referrer-policy" =>
			if(a[0].kind == Kident)
				r += "\u0001referrer=" + a[0].s;
		}
	}
	return r;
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

isblock(t: ref Tok, open: string): int
{
	return t.kind == Kblock && t.s == open;
}

# ---- rules (§5.4) ----

parse(s: string): ref Sheet
{
	if(sys == nil)
		init();
	t := ref Shared(array[Nshared] of list of (string, ref Tok), array[Nshared] of list of (string, ref Decl),
		array[Nshared] of list of (string, ref Simple));
	shared = t;
	(defns, nsprefixes) = (NSany, nil);
	sh := ref Sheet(rules(tokenize(s), 1), 0);
	(defns, nsprefixes) = (NSany, nil);
	if(shared == t)
		shared = nil;
	return sh;
}

# ---- sharing ----
#
# A sheet says the same things many times: GitHub's write
# var(--fgColor-default), 0, auto and the like thousands of times.
# Parsed values are never changed, so within one parse a declaration
# the same as one before it is that one, and so are its tokens.  The
# table lives for the parse; nothing is kept from page to page.  (A
# parse that starts while another runs takes the table over; the first
# then shares with the second, or with nothing, and is no less right.)

Nshared: con 4096;

Shared: adt {
	toks:	array of list of (string, ref Tok);
	decls:	array of list of (string, ref Decl);
	simples:	array of list of (string, ref Simple);
};

shared: ref Shared;

strhash(s: string): int
{
	h := 0;
	for(i := 0; i < len s; i++)
		h = (h*31 + s[i]) & 16r7FFFFFFF;
	return h % Nshared;
}

# t, or the token already seen that is the same; and what makes it so
sharetok(sh: ref Shared, t: ref Tok): (ref Tok, string)
{
	k := sys->sprint("%d %.17g %d %s", t.kind, t.n, t.flag, t.s);
	if(t.raw != nil)
		k += "\u0000" + t.raw;
	if(t.kids != nil) {
		(kids, kk) := sharetoks(sh, t.kids);
		k += "(" + kk + ")";
		if(kids != t.kids)
			t = ref Tok(t.kind, t.s, t.n, t.flag, kids, t.raw);
	}
	h := strhash(k);
	for(l := sh.toks[h]; l != nil; l = tl l)
		if((hd l).t0 == k)
			return ((hd l).t1, k);
	sh.toks[h] = (k, t) :: sh.toks[h];
	return (t, k);
}

sharetoks(sh: ref Shared, v: array of ref Tok): (array of ref Tok, string)
{
	k := "";
	a := v;
	for(i := 0; i < len v; i++) {
		(t, tk) := sharetok(sh, v[i]);
		if(t != v[i]) {
			if(a == v) {
				a = array[len v] of ref Tok;
				a[0:] = v;
			}
			a[i] = t;
		}
		k += tk + "\u0001";
	}
	return (a, k);
}

# a simple selector with no selectors in it; not '&', which is
# changed in place when its rule's parent is known
sharesimple(s: ref Simple): ref Simple
{
	sh := shared;
	if(sh == nil || s.sub != nil || s.kind == Spseudo && s.name == "&")
		return s;
	k := sys->sprint("%d %d %d %d %d %s\u0001%s\u0001%s", s.kind, s.op, s.icase, s.a, s.b, s.name, s.asis, s.val);
	if(s.val == nil)
		k += "\u0002";	# nil is not ""
	h := strhash(k);
	for(l := sh.simples[h]; l != nil; l = tl l)
		if((hd l).t0 == k)
			return (hd l).t1;
	sh.simples[h] = (k, s) :: sh.simples[h];
	return s;
}

sharedecl(d: ref Decl): ref Decl
{
	sh := shared;
	if(sh == nil)
		return d;
	(val, vk) := sharetoks(sh, d.val);
	k := sys->sprint("%s %d:", d.name, d.important) + vk;
	h := strhash(k);
	for(l := sh.decls[h]; l != nil; l = tl l)
		if((hd l).t0 == k)
			return (hd l).t1;
	d = ref Decl(d.name, val, d.important, d.ok);
	sh.decls[h] = (k, d) :: sh.decls[h];
	return d;
}

rules(v: array of ref Tok, top: int): array of ref Rule
{
	r: list of ref Rule;
	late := 0;
	for(i := 0; i < len v; ) {
		t := v[i];
		case t.kind {
		Kws =>
			i++;
			continue;
		# a stray ";" is not skipped: it starts the next rule's prelude
		# and so invalidates its selector (CSS Syntax 3 §5.4.1; Acid2)
		Kcdo or Kcdc =>
			if(top) {
				i++;
				continue;
			}
		Katkeyword =>
			# a block before the next ';': a statement at-rule
			# (@media;) is invalid, and no rule
			hb := 0;
			for(j := i+1; j < len v && v[j].kind != Ksemicolon; j++)
				if(isblock(v[j], "{")) {
					hb = 1;
					break;
				}
			ar: ref Rule;
			(ar, i) = atrule(v, i, nil);
			if(ar == nil)
				continue;
			pick a := ar {
			Import =>
				# @import only before every other rule but
				# @charset and @layer statements, and only at
				# the top of a sheet (CSS Cascade 5, 2.1)
				if(!top || late)
					continue;
			Other =>
				# an at-rule Charon does not know, or @charset,
				# is no rule at all here
				case a.name {
				"namespace" =>
					# only before every rule but @charset and @import
					if(top && onlyimports(r) && a.block == nil)
						atnamespace(a.prelude);
					late = 1;
				"keyframes" or "-webkit-keyframes" or "page" or "counter-style" or
				"property" or "font-feature-values" or "font-palette-values" or
				"view-transition" or "position-try" or "function" =>
					late |= hb;
				}
			* =>
				late |= hb;
			}
			r = ar :: r;
			continue;
		}
		# qualified rule: prelude up to a {} block
		st := i;
		while(i < len v && !isblock(v[i], "{"))
			i++;
		if(i == len v)
			break;
		sels := parsesellist(trim(v[st:i]), nil);
		blk := v[i++].kids;
		if(sels == nil)
			continue;	# invalid selector: the whole rule is dropped
		late = 1;
		for(l := blockrules(sels, blk); l != nil; l = tl l)
			r = hd l :: r;
	}
	return revrules(r);
}

inorder(r: list of ref Rule): array of ref Rule
{
	a := array[len r] of ref Rule;
	for(i := 0; r != nil; r = tl r)
		a[i++] = hd r;
	return a;
}

revrules(r: list of ref Rule): array of ref Rule
{
	a := array[len r] of ref Rule;
	for(i := len a - 1; i >= 0; i--) {
		a[i] = hd r;
		r = tl r;
	}
	return a;
}

# At v[i], an at-keyword.  parent is the enclosing style rule's selectors, if nested.
atrule(v: array of ref Tok, i: int, parent: array of ref Sel): (ref Rule, int)
{
	nm := v[i++].s;
	st := i;
	while(i < len v && v[i].kind != Ksemicolon && !isblock(v[i], "{"))
		i++;
	prelude := own(trim(v[st:i]));
	blk: array of ref Tok;
	hasblk := 0;
	if(i < len v) {
		if(isblock(v[i], "{")) {
			blk = v[i].kids;
			hasblk = 1;
		}
		i++;
	}
	inner := 0;
	case nm {
	"media" or "supports" or "container" or "layer" or "starting-style" or "document" =>
		inner = 1;
	}
	sub: array of ref Rule;
	if(inner && hasblk) {
		if(parent != nil)
			sub = inorder(blockrules(parent, blk));
		else
			sub = rules(blk, 0);
	}
	case nm {
	"media" =>
		return (ref Rule.Media(prelude, sub), i);
	"supports" =>
		return (ref Rule.Supports(selprefixes(prelude), sub), i);
	"container" =>
		for(k := 0; k < len prelude; k++)
			case prelude[k].kind {
			Kident or Kfunction or Kws or Kcomma or Kblock =>
				;
			* =>
				return (nil, i);	# (no name, and no condition even unknown)
			}
		return (ref Rule.Container(prelude, sub), i);
	"layer" =>
		names := layernames(prelude);
		if(!hasblk && parent != nil && (scopar == nil || parent[0] != scopar[0]))
			return (nil, i);	# (a statement is for the top level: nesting-layer)
		if(!hasblk)
			sub = nil;
		else if(names == nil)
			names = "" :: nil;	# anonymous layer
		return (ref Rule.Layer(names, sub), i);
	"scope" =>
		# @scope [(<root>)] [to (<limit>)] { rules } (Cascade 6 §2.5):
		# the rules' '&' is :where(:scope), and a selector with
		# neither '&' nor :scope is just that of an element in scope
		if(!hasblk)
			return (nil, i);
		roots, limits: array of ref Sel;
		k := 0;
		if(k < len prelude && isblock(prelude[k], "(")) {
			oi := noimply;
			noimply = 1;
			roots = parsesellist(trim(prelude[k].kids), parent);
			noimply = oi;
			if(roots == nil)
				return (nil, i);
			k++;
		}
		while(k < len prelude && prelude[k].kind == Kws)
			k++;
		if(k < len prelude && prelude[k].kind == Kident && lower(prelude[k].s) == "to") {
			for(k++; k < len prelude && prelude[k].kind == Kws; k++)
				;
			if(k >= len prelude || !isblock(prelude[k], "("))
				return (nil, i);
			limits = parsesellist(trim(prelude[k].kids), scopeparent());
			if(limits == nil)
				return (nil, i);
			k++;
		}
		if(k < len prelude)
			return (nil, i);
		sub = inorder(blockrules(scopeparent(), blk));
		return (ref Rule.Scope(roots, limits, sub), i);
	"starting-style" =>
		if(!hasblk || len prelude > 0)
			return (nil, i);
		return (ref Rule.Starting(sub), i);
	"document" =>
		# dead
		return (nil, i);
	"import" =>
		if(hasblk || len prelude == 0)
			return (nil, i);
		u := "";
		k := 0;
		case prelude[0].kind {
		Kstring or Kurl =>
			u = prelude[0].s;
		Kfunction =>
			if(prelude[0].s == "url" && len (uk := trim(prelude[0].kids)) > 0)
				u = uk[0].s + reqmods(uk[1:]);
		* =>
			return (nil, i);
		}
		k = 1;
		while(k < len prelude && prelude[k].kind == Kws)
			k++;
		layer: string;
		if(k < len prelude && prelude[k].kind == Kident && lower(prelude[k].s) == "layer") {
			layer = "";
			k++;
		} else if(k < len prelude && prelude[k].kind == Kfunction && prelude[k].s == "layer") {
			layer = tostring(prelude[k].kids);
			k++;
		}
		while(k < len prelude && prelude[k].kind == Kws)
			k++;
		sup: array of ref Tok;
		if(k < len prelude && prelude[k].kind == Kfunction && prelude[k].s == "supports") {
			sup = trim(prelude[k].kids);
			if(sup == nil)
				sup = array[0] of ref Tok;
			k++;
		}
		return (ref Rule.Import(u, trim(prelude[k:]), layer, sup), i);
	"font-face" =>
		if(!hasblk)
			return (nil, i);
		(d, nil) := declsandrules(blk, nil);
		return (ref Rule.Fontface(d), i);
	}
	return (ref Rule.Other(nm, prelude, blk), i);
}

layernames(v: array of ref Tok): list of string
{
	names: list of string;
	cur := "";
	for(k := 0; k < len v; k++) {
		t := v[k];
		case t.kind {
		Kident =>
			cur += t.s;
		Kdelim =>
			if(t.s == ".")
				cur += ".";
		Kcomma =>
			if(cur != "")
				names = cur :: names;
			cur = "";
		}
	}
	if(cur != "")
		names = cur :: names;
	r: list of string;
	for(; names != nil; names = tl names)
		r = hd names :: r;
	return r;
}

# The contents of a style rule's block, as rules in order: the rule's own
# declarations, then nested rules, with declarations that follow a nested
# rule becoming a rule of their own so the cascade sees them in order.
blockrules(sels: array of ref Sel, blk: array of ref Tok): list of ref Rule
{
	r: list of ref Rule;
	(decls, nested) := declsandrules(blk, sels);
	if(len decls > 0)
		r = ref Rule.Style(sels, decls) :: r;
	for(; nested != nil; nested = tl nested)
		r = hd nested :: r;
	# reverse into document order
	o: list of ref Rule;
	for(; r != nil; r = tl r)
		o = hd r :: o;
	return o;
}

# Declarations and nested rules of a block, both in document order.
# Without a parent (@font-face and the like) nested rules are skipped.
declsandrules(v: array of ref Tok, parent: array of ref Sel): (array of ref Decl, list of ref Rule)
{
	d := array[8] of ref Decl;
	nd := 0;
	nested: list of ref Rule;	# reverse order
	pend: list of ref Decl;		# declarations after a nested rule
	after := 0;	# there has been one, though with nothing in it
	for(i := 0; i < len v; ) {
		t := v[i];
		case t.kind {
		Kws or Ksemicolon =>
			i++;
			continue;
		Katkeyword =>
			if(parent == nil) {	# e.g. @font-face: skip at-rules
				(nil, i) = atrule(v, i, nil);
				continue;
			}
			if(pend != nil) {
				nested = ref Rule.Style(parent, revdecls(pend)) :: nested;
				pend = nil;
			}
			ar: ref Rule;
			after = 1;
			(ar, i) = atrule(v, i, parent);
			if(ar != nil && tagof ar != tagof Rule.Import)
				nested = ar :: nested;
			continue;
		}
		# a declaration?
		e := i;
		while(e < len v && v[e].kind != Ksemicolon)
			e++;
		decl := declaration(v[i:e]);
		if(decl != nil) {
			if(after)
				pend = decl :: pend;
			else {
				if(nd == len d) {
					a := array[2*nd] of ref Decl;
					a[0:] = d;
					d = a;
				}
				d[nd++] = decl;
			}
			i = e;
			continue;
		}
		# else a nested qualified rule, up to its {} block; a ';'
		# first means it was just an invalid declaration
		e = i;
		while(e < len v && !isblock(v[e], "{") && v[e].kind != Ksemicolon)
			e++;
		if(e == len v)
			break;
		if(v[e].kind == Ksemicolon) {
			i = e+1;
			continue;
		}
		if(parent != nil) {
			if(pend != nil) {
				nested = ref Rule.Style(parent, revdecls(pend)) :: nested;
				pend = nil;
			}
			sels := parsesellist(trim(v[i:e]), parent);
			after |= sels != nil;
			if(sels != nil)
				for(l := blockrules(sels, v[e].kids); l != nil; l = tl l)
					nested = hd l :: nested;
		}
		i = e+1;
		if(parent == nil)	# declarations alone: a block is part of one that is none, up to its ';' (style-attr-braces-003)
			while(i < len v && v[i].kind != Ksemicolon)
				i++;
	}
	if(pend != nil)
		nested = ref Rule.Style(parent, revdecls(pend)) :: nested;
	r: list of ref Rule;
	for(; nested != nil; nested = tl nested)
		r = hd nested :: r;
	return (d[0:nd], r);
}

revdecls(l: list of ref Decl): array of ref Decl
{
	a := array[len l] of ref Decl;
	for(i := len a - 1; i >= 0; i--) {
		a[i] = hd l;
		l = tl l;
	}
	return a;
}

# the property that one of the -webkit- names Chromium still takes means,
# nm itself for any other; style(2) knows the rest of them by name
unprefixed(nm: string): string
{
	if(len nm < 9 || nm[0:8] != "-webkit-")
		return nm;
	s := nm[8:];
	case s {
	"border-image" or "column-count" or "column-gap" or "column-rule" or "column-rule-color" or "column-rule-style" or "column-rule-width" or
	"column-span" or "column-width" or "columns" or "font-feature-settings" or "hyphenate-character" or "opacity" or "shape-image-threshold" or
	"shape-margin" or "text-emphasis" or "text-emphasis-color" or "text-emphasis-position" or "text-emphasis-style" or "text-orientation" or
	"writing-mode" or "line-break" or "text-size-adjust" or "print-color-adjust" =>
		return s;
	"logical-height" =>	return "block-size";
	"logical-width" =>	return "inline-size";
	"max-logical-height" =>	return "max-block-size";
	"max-logical-width" =>	return "max-inline-size";
	"min-logical-height" =>	return "min-block-size";
	"min-logical-width" =>	return "min-inline-size";
	"column-break-after" =>	return "break-after";
	"column-break-before" =>	return "break-before";
	"column-break-inside" =>	return "break-inside";
	}
	# margin-before and its kin: the block's start; border-before-color
	for(l := list of {"margin-", "padding-", "border-"}; l != nil; l = tl l) {
		p := hd l;
		if(len s <= len p || s[0:len p] != p)
			continue;
		t := s[len p:];
		for(w := list of {("before", "block-start"), ("after", "block-end"), ("start", "inline-start"), ("end", "inline-end")}; w != nil; w = tl w) {
			(a, b) := hd w;
			if(t == a || p == "border-" && (t == a + "-color" || t == a + "-style" || t == a + "-width"))
				return p + b + t[len a:];
		}
	}
	return nm;
}

# One declaration: ident ws* ':' value [! important].  nil if v is not one.
declaration(v: array of ref Tok): ref Decl
{
	v = trim(v);
	if(len v == 0 || v[0].kind != Kident)
		return nil;
	nm := v[0].s;
	i := 1;
	while(i < len v && v[i].kind == Kws)
		i++;
	if(i >= len v || v[i].kind != Kcolon)
		return nil;
	val := trim(v[i+1:]);
	custom := len nm > 2 && nm[0:2] == "--";
	if(!custom) {
		nm = unprefixed(lower(nm));
		for(k := 0; k < len val; k++)
			if(isblock(val[k], "{") && !(len val == 1 && hasvarfn(val)))
				return nil;	# a nested rule, as in a:hover {...}; a {} block that is the whole value is one, and with var() in it is invalid only at computed-value time (Syntax 3 �5.4.6; variable-reference-18)
	}
	if(!validvars(val) || !declvalue(val))
		return nil;
	imp := 0;
	n := len val;
	if(n >= 2 && val[n-1].kind == Kident && lower(val[n-1].s) == "important") {
		k := n-2;
		while(k >= 0 && val[k].kind == Kws)
			k--;
		if(k >= 0 && val[k].kind == Kdelim && val[k].s == "!") {
			imp = 1;
			val = trim(val[0:k]);
		}
	}
	# a '!' left at the top level of a custom property or of a value
	# with var() in it makes it invalid at parse time (Syntax 3's
	# <declaration-value>; variable-reference-30); others fail to
	# parse for their property
	if(custom || hasvarfn(val))
		for(k := 0; k < len val; k++)
			if(val[k].kind == Kdelim && val[k].s == "!")
				return nil;
	return sharedecl(ref Decl(nm, own(val), imp, 0));
}

# Is the blank-separated form of v an An+B (Syntax 3 �6.1)? Blanks
# may stand only round the sign before B: "1 n", "+ 5", "even .x" and
# "n + 1of" are not one (nth-of-invalid)
anbspaced(v: array of ref Tok): int
{
	t := "";
	for(i := 0; i < len v; i++) {
		case v[i].kind {
		Kws =>
			if(t != "" && t[len t - 1] != ' ')
				t += " ";
		Kident or Knumber or Kdimension or Kdelim =>
			t += tostring(v[i:i+1]);
		* =>
			return 0;
		}
	}
	if(t != "" && t[len t - 1] == ' ')
		t = t[0:len t - 1];
	t = lower(t);
	if(t == "even" || t == "odd")
		return 1;
	j := 0;
	if(j < len t && (t[j] == '+' || t[j] == '-'))
		j++;
	d := j;
	while(j < len t && t[j] >= '0' && t[j] <= '9')
		j++;
	if(j == len t)
		return j > d;
	if(t[j] != 'n')
		return 0;
	j++;
	if(j == len t)
		return 1;
	if(t[j] == ' ')
		j++;
	if(j >= len t || t[j] != '+' && t[j] != '-')
		return 0;
	j++;
	if(j < len t && t[j] == ' ')
		j++;
	d = j;
	while(j < len t && t[j] >= '0' && t[j] <= '9')
		j++;
	return j == len t && j > d;
}

# Syntax 3's <declaration-value>: no bad string or bad url anywhere, no
# ')', ']' or '}' left unmatched, in another's pair either
# (variable-declaration-59, variable-reference-32, test_variable_legal_values)
declvalue(v: array of ref Tok): int
{
	for(i := 0; i < len v; i++) {
		case v[i].kind {
		Kbadstring or Kbadurl =>
			return 0;
		Krparen or Krbracket or Krbrace =>
			return 0;
		}
		if(v[i].kids != nil && !declvalue(v[i].kids))
			return 0;
	}
	return 1;
}

hasvarfn(v: array of ref Tok): int
{
	for(i := 0; i < len v; i++)
		if(v[i].kind == Kfunction && v[i].s == "var" || v[i].kids != nil && hasvarfn(v[i].kids))
			return 1;
	return 0;
}

# A var() whose arguments are malformed makes the declaration invalid
# at parse time (Variables 2 §2.3): it must have an argument, and
# nothing at the top level of its arguments may be a '!' or a ';'.
# The name is any <declaration-value>, judged only at computed-value
# time (variable-declaration-11, variable-reference-07,
# variable-supports-30)
validvars(v: array of ref Tok): int
{
	for(k := 0; k < len v; k++) {
		t := v[k];
		if(t.kind == Kfunction && t.s == "var") {
			a := trim(t.kids);
			if(len a == 0)
				return 0;
			for(j := 0; j < len a; j++)
				if(a[j].kind == Ksemicolon || a[j].kind == Kdelim && a[j].s == "!")
					return 0;
		}
		if(t.kind == Kfunction && lower(t.s) == "ident") {
			a := trim(t.kids);
			if(len a == 0)
				return 0;
			for(j := 0; j < len a; j++)
				if(a[j].kind == Kcomma || a[j].kind == Kblock && a[j].s == "{")
					return 0;
		}
		if(t.kind == Kfunction && len t.s > 2 && t.s[0:2] == "--" && len trim(t.kids) > 0)
			for(l := splitcommas(t.kids); l != nil; l = tl l)
				if(!callarg(trim(hd l)))
					return 0;
		if(t.kids != nil && !validvars(t.kids))
			return 0;
	}
	return 1;
}

# whether a is what a custom function may be given: something, or that
# in braces, and no braces beside it (Values 5 2.2)
callarg(a: array of ref Tok): int
{
	if(len a == 1 && a[0].kind == Kblock && a[0].s == "{")
		a = trim(a[0].kids);
	else
		for(i := 0; i < len a; i++)
			if(a[i].kind == Kblock && a[i].s == "{")
				return 0;
	if(len a == 0)
		return 0;
	for(j := 0; j < len a; j++)
		if(a[j].kind == Ksemicolon || a[j].kind == Kdelim && a[j].s == "!")
			return 0;
	return 1;
}

quirksheet(sh: ref Sheet)
{
	if(sh == nil || sh.quirk)
		return;
	sh.quirk = 1;
	quirkrules(sh.rules);
}

quirkrules(l: array of ref Rule)
{
	for(i := 0; i < len l; i++)
		pick r := l[i] {
		Style =>	quirkdecls(r.decls);
		Media =>	quirkrules(r.rules);
		Supports =>	quirkrules(r.rules);
		Layer =>	quirkrules(r.rules);
		Container =>	quirkrules(r.rules);
		Scope =>	quirkrules(r.rules);
		Starting =>	quirkrules(r.rules);
		}
}

quirkdecls(l: array of ref Decl)
{
	for(i := 0; i < len l; i++)
		case l[i].name {
		"background-color" or "border-color" or "border-top-color" or "border-right-color" or
		"border-bottom-color" or "border-left-color" or "color" =>
			l[i].val = quirkval(l[i].val, 1);
		"background-position" or "border-spacing" or "border-top-width" or "border-right-width" or
		"border-bottom-width" or "border-left-width" or "border-width" or "bottom" or "font-size" or
		"height" or "left" or "letter-spacing" or "margin-right" or "margin-left" or "margin-top" or
		"margin-bottom" or "margin" or "max-height" or "max-width" or "min-height" or "min-width" or
		"padding-top" or "padding-right" or "padding-bottom" or "padding-left" or "padding" or
		"right" or "text-indent" or "top" or "vertical-align" or "width" or "word-spacing" =>
			l[i].val = quirkval(l[i].val, 0);
		"clip" =>
			v := l[i].val;
			if(len v == 1 && v[0].kind == Kfunction && v[0].s == "rect")
				l[i].val = array[] of {ref Tok(Kfunction, v[0].s, v[0].n, v[0].flag, quirkval(v[0].kids, 0), nil)};
		}
}

quirkval(v: array of ref Tok, colour: int): array of ref Tok
{
	r := v;
	for(i := 0; i < len v; i++) {
		t := v[i];
		n: ref Tok;
		if(colour)
			n = quirkcolour(t);
		else if(t.kind == Knumber && t.n != 0.0)
			n = ref Tok(Kdimension, "px", t.n, t.flag, nil, nil);
		if(n == nil)
			continue;
		if(r == v) {
			r = array[len v] of ref Tok;
			r[0:] = v;
		}
		r[i] = n;
	}
	return r;
}

quirkcolour(t: ref Tok): ref Tok
{
	s := "";
	case t.kind {
	Kident =>
		if(len t.s != 3 && len t.s != 6)
			return nil;
		s = t.s;
	Knumber or Kdimension =>
		if(!(t.flag & Fint) || t.n < 0.0 || t.n > 999999.0)
			return nil;
		s = string int t.n;
		if(t.kind == Kdimension)
			s += t.s;
		if(len s > 6)
			return nil;
		while(len s < 6)
			s = "0" + s;
	* =>
		return nil;
	}
	for(i := 0; i < len s; i++)
		if(!ishex(s[i]))
			return nil;
	return ref Tok(Khash, s, 0.0, 0, nil, nil);
}

parsedecls(s: string): array of ref Decl
{
	if(sys == nil)
		init();
	(d, nil) := declsandrules(tokenize(s), nil);
	return d;
}

# ---- selectors (Selectors 4) ----

parsesels(s: string): array of ref Sel
{
	if(sys == nil)
		init();
	return parsesellist(trim(tokenize(s)), nil);
}

# A selector list; nil if any selector in it is invalid.  With a
# parent (a nested rule), '&' means :is(parent) and a selector without
# one is relative to it.
parsesellist(v: array of ref Tok, parent: array of ref Sel): array of ref Sel
{
	parts := splitcommas(v);
	a := array[len parts] of ref Sel;
	i := 0;
	for(; parts != nil; parts = tl parts) {
		s := complex(trim(hd parts), parent, parent != nil);
		if(s == nil)
			return nil;
		a[i++] = s;
	}
	if(i == 0)
		return nil;
	return a;
}

# Like parsesellist, but invalid selectors are dropped (:is, :where).
forgiving(v: array of ref Tok, relative: int): array of ref Sel
{
	r: list of ref Sel;
	for(parts := splitcommas(v); parts != nil; parts = tl parts)
		if((s := complex(trim(hd parts), nil, relative)) != nil)
			r = s :: r;
	a := array[len r] of ref Sel;
	for(i := len a - 1; i >= 0; i--) {
		a[i] = hd r;
		r = tl r;
	}
	return a;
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

combinator(t: ref Tok): int
{
	if(t.kind == Kdelim)
		case t.s {
		">" or "+" or "~" =>
			return t.s[0];
		}
	return 0;
}

# A complex selector.  relative: may start with a combinator (nested
# rules, :has()).
complex(v: array of ref Tok, parent: array of ref Sel, relative: int): ref Sel
{
	if(len v == 0)
		return nil;
	cps: list of array of ref Simple;
	cbs: list of int;
	i := 0;
	lead := 0;
	if(relative) {
		lead = ' ';	# :has(.a .b) is :has(:scope .a .b)
		if((c := combinator(v[0])) != 0) {
			lead = c;
			i = 1;
		}
	}
	comb := lead;
	pseudo: string;
	hasnest := 0;
	# a selector in the (<root>) of an @scope in another, or one with :scope in it among
	# its rules, is not implied to be under what '&' is
	implied := parent != nil && (i == 1 || parent[0] != scopeparent()[0] || !noimply && !deepscope(v));
	untyped: list of int;
	for(;;) {
		while(i < len v && v[i].kind == Kws)
			i++;
		if(i >= len v)
			break;
		if(pseudo != nil)
			return nil;	# nothing may follow a pseudo-element
		cp: array of ref Simple;
		pseudoargs = nil;
		pestates = nil;
		cptyped = 0;
		(cp, i, pseudo) = compound(v, i, parent);
		typed := cptyped;
		if(cp == nil && pseudo == nil)
			return nil;
		for(k := 0; k < len cp; k++) {
			if(cp[k].kind == Spseudo && cp[k].name == "&")
				hasnest = 1;
		}
		if(pseudo == "scroll-button") {
			# ::scroll-button(<direction> | *) (Overflow 5 �3.3): named
			# by its logical direction, the physical ones as a
			# horizontal-tb, left-to-right box has them
			args := trim(pseudoargs);
			if(len args != 1)
				return nil;
			dir := "";
			if(args[0].kind == Kdelim && args[0].s == "*")
				dir = "*";
			else if(args[0].kind == Kident)
				case lower(args[0].s) {
				"block-start" or "up" =>	dir = "block-start";
				"block-end" or "down" =>	dir = "block-end";
				"inline-start" or "left" =>	dir = "inline-start";
				"inline-end" or "right" =>	dir = "inline-end";
				}
			if(dir == "")
				return nil;
			pseudo = "scroll-button(" + dir + ")" + pestates;
		} else if(pseudo == "highlight") {
			# ::highlight(<name>) (Highlight API 1 §4.1)
			args := trim(pseudoargs);
			if(len args != 1 || args[0].kind != Kident && !(args[0].kind == Kdelim && args[0].s == "*"))
				return nil;
			pseudo = "highlight(" + args[0].s + ")";
		} else if(prefix(pseudo, "picker") && pseudo != "picker-icon") {
			if((pseudo = pickername(pseudo)) == nil)
				return nil;
		} else if(pseudo == "scroll-marker" || pseudo == "scroll-marker-group" || pseudo == "column::scroll-marker")
			pseudo += pestates;
		if(pseudo == "slotted") {
			# A::slotted(B) (CSS Scoping §3.2.2): B a light node, A the
			# slot it is assigned to, joined by an 'S' combinator
			args := trim(pseudoargs);
			if(len args == 0)
				return nil;
			(b, j, bp) := compound(args, 0, parent);
			if(b == nil || bp != nil || j < len args)
				return nil;
			if(cp == nil)
				cp = array[] of {ref Simple(Suniversal, "*", 0, nil, 0, 0, 0, nil, nil)};
			cps = b :: cp :: cps;
			cbs = 'S' :: comb :: cbs;
			untyped = 0 :: 0 :: untyped;
			pseudo = nil;
			if(i < len v && v[i].kind == Kcolon) {
				tail: array of ref Simple;
				(tail, i, pseudo) = compound(v, i, nil);
				if(len tail > 0 && pseudo == nil) {
					# :is() and :where(), which what follows a
					# pseudo-element makes nothing (slotted-parsing)
					for(k = 0; k < len tail; k++)
						if(tail[k].kind != Spseudo || tail[k].name != "is" && tail[k].name != "where")
							return nil;
					(tail, nil, nil) = compound(tokenize(":is()"), 0, nil);
					if(len tail == 0)
						return nil;
					nb := array[len b + len tail] of ref Simple;
					nb[0:] = b;
					nb[len b:] = tail;
					cps = nb :: tl cps;
				} else if(len tail > 0 || pseudo == nil || pseudo == "slotted" || pseudo == "part" || pseudo == "first-line" || pseudo == "first-letter")
					return nil;	# only a pseudo-element of B may follow
				if(prefix(pseudo, "picker") && pseudo != "picker-icon" && (pseudo = pickername(pseudo)) == nil)
					return nil;
			}
			while(i < len v && v[i].kind == Kws)
				i++;
			if(i < len v)
				return nil;
			break;
		}
		if(pseudo == "cue") {
			# A::cue and A::cue(B) (WebVTT 1 8.2): the captions over
			# the video A, and what B selects in them.  They are a
			# shadow tree of the video's (lib/js/media.js), those its
			# parts, by names no page can write.
			np := ref Simple(Spseudo, "-part", 0, "\u0001cue", 0, 0, 0, nil, nil) :: nil;
			if(pseudoargs != nil) {
				args := trim(pseudoargs);
				if(len args == 0)
					return nil;
				nsdepth++;
				sub := parsesellistp(args, nil);
				nsdepth--;
				if(sub == nil)
					return nil;
				np = ref Simple(Spseudo, "-part", 0, "\u0001cuenode", 0, 0, 0, nil, nil) ::
					ref Simple(Spseudo, "-cuein", 0, tostring(args), 0, 0, 0, sub, nil) :: nil;
			}
			while(i < len v && v[i].kind == Kws)
				i++;
			if(i < len v)
				return nil;
			if(cp == nil)
				cp = array[] of {ref Simple(Suniversal, "*", 0, nil, 0, 0, 0, nil, nil)};
			pseudo = nil;
			cps = rev(np) :: cp :: cps;
			cbs = 'P' :: comb :: cbs;
			untyped = 0 :: 0 :: untyped;
			break;
		}
		if(pseudo == "part") {
			# A::part(names) (CSS Shadow Parts �3): an element with
			# those part names in the shadow tree of A, or passed on
			# by exportparts, joined to it by a 'P' combinator
			args := trim(pseudoargs);
			np: list of ref Simple;
			for(k = 0; k < len args; k++)
				if(args[k].kind == Kident)
					np = ref Simple(Spseudo, "-part", 0, args[k].s, 0, 0, 0, nil, nil) :: np;
				else if(args[k].kind != Kws)
					return nil;
			if(np == nil)
				return nil;
			pseudo = nil;
			if(i < len v && v[i].kind == Kcolon) {
				tail: array of ref Simple;
				(tail, i, pseudo) = compound(v, i, nil);
				if(len tail == 0 && pseudo == nil || pseudo == "slotted" || pseudo == "part" || structural(tail))
					return nil;
				for(k = 0; k < len tail; k++)
					np = tail[k] :: np;
			}
			if(cp == nil)
				cp = array[] of {ref Simple(Suniversal, "*", 0, nil, 0, 0, 0, nil, nil)};
			cps = rev(np) :: cp :: cps;
			cbs = 'P' :: comb :: cbs;
			untyped = 0 :: 0 :: untyped;
			while(i < len v && v[i].kind == Kws)
				i++;
			if(i < len v)
				return nil;
			break;
		}
		cps = cp :: cps;
		cbs = comb :: cbs;
		untyped = !typed :: untyped;
		# combinator
		sawws := 0;
		while(i < len v && v[i].kind == Kws) {
			i++;
			sawws = 1;
		}
		if(i >= len v)
			break;
		if((cb := combinator(v[i])) != 0) {
			comb = cb;
			i++;
			while(i < len v && v[i].kind == Kws)
				i++;
			if(i >= len v)
				return nil;	# a combinator needs something after it
		} else if(sawws)
			comb = ' ';
		else
			return nil;
	}
	if(cps == nil)
		return nil;
	n := len cps;
	s := ref Sel(array[n] of array of ref Simple, array[n] of int, 0, pseudo, nil);
	for(k := n-1; k >= 0; k--) {
		s.parts[k] = hd cps;
		s.combs[k] = hd cbs;
		# the default namespace, for a compound with no type selector,
		# but not for the subject of a selector in :is(), :where() or
		# :not() (Selectors 4 �4.2, �4.4; is-default-ns-003)
		if(hd untyped && defns != NSany && (nsdepth == 0 || k != n-1)) {
			a := array[len s.parts[k] + 1] of ref Simple;
			a[0:] = s.parts[k];
			a[len a - 1] = ref Simple(Spseudo, "-ns", 0, nil, 0, defns, 0, nil, nil);
			s.parts[k] = a;
		}
		cps = tl cps;
		cbs = tl cbs;
		untyped = tl untyped;
	}
	if(parent != nil) {
		# resolve '&'
		isp := ref Simple(Spseudo, "is", 0, nil, 0, 0, 0, parent, nil);
		if(hasnest || deepamp(v)) {	# one in :is(&) is one too (implicit-nesting)
			s.combs[0] = 0;	# '&' says where the parent goes; no implied descendant
			hostp := hostcompound(parent);
			for(k = 0; k < n; k++)
				for(j := 0; j < len s.parts[k]; j++)
					if(s.parts[k][j].kind == Spseudo && s.parts[k][j].name == "&") {
						if(hostp != nil) {
							# :host's compound itself, not :is(:host),
							# which matches no host from inside
							# (host-nesting-005: :host { &::before })
							a := array[len s.parts[k] - 1 + len hostp] of ref Simple;
							a[0:] = s.parts[k][0:j];
							a[j:] = hostp;
							a[j + len hostp:] = s.parts[k][j+1:];
							s.parts[k] = a;
							j += len hostp - 1;
						} else
							s.parts[k][j] = isp;
					}
		} else if(!implied) {
			s.combs[0] = 0;
		} else if(nsdepth == 0) {
			# relative: "& <comb> sel" (not in :is() and the like,
			# whose selectors are whole: nest-containing-forgiving)
			c := s.combs[0];
			if(c == 0)
				c = ' ';
			np := array[n+1] of array of ref Simple;
			nc := array[n+1] of int;
			np[0] = array[] of {isp};
			nc[0] = 0;
			np[1:] = s.parts;
			nc[1:] = s.combs;
			nc[1] = c;
			s.parts = np;
			s.combs = nc;
		}
	} else if(hasnest) {
		# '&' outside a nested rule is :scope
		for(k = 0; k < n; k++)
			for(j := 0; j < len s.parts[k]; j++)
				if(s.parts[k][j].kind == Spseudo && s.parts[k][j].name == "&")
					s.parts[k][j] = scopeparent()[0].parts[0][0];	# (of no specificity: top-level-parent-pseudo-specificity)
	}
	s.spec = specificity(s);
	return s;
}

# what '&' is for the rules directly in @scope: :where(:scope)
scopar: array of ref Sel;
noimply := 0;	# parsing an @scope's (<root>)

scopeparent(): array of ref Sel
{
	if(scopar == nil) {
		sc := ref Sel(array[] of {array[] of {ref Simple(Spseudo, "scope", 0, nil, 0, 0, 0, nil, nil)}}, array[] of {0}, 1<<10, nil, nil);
		scopar = array[] of {ref Sel(array[] of {array[] of {ref Simple(Spseudo, "where", 0, nil, 0, 0, 0, array[] of {sc}, nil)}}, array[] of {0}, 0, nil, nil)};
	}
	return scopar;
}

pseudoargs: array of ref Tok;	# a functional pseudo-element's (::slotted(...)), from compound
pestates: string;	# from compound: the pseudo-classes after a scroll button or marker, each after a bar

# A compound selector at v[i]: (simples, next index, pseudo-element).
compound(v: array of ref Tok, i: int, parent: array of ref Sel): (array of ref Simple, int, string)
{
	r: list of ref Simple;
	pseudo: string;
	first := 1;
	for(; i < len v; first = 0) {
		t := v[i];
		s: ref Simple;
		case t.kind {
		Kident =>
			if(!first)
				return (nil, i, nil);
			# a namespace prefix ("ns|tag", "ns|*")
			nsv := defns;
			if(i+2 < len v && v[i+1].kind == Kdelim && v[i+1].s == "|") {
				nsv = nsprefix(t.s);
				if(nsv == NSbad)
					return (nil, i, nil);
				i += 2;
				t = v[i];
				if(t.kind == Kdelim && t.s == "*") {
					r = nssimple(nsv, ref Simple(Suniversal, nil, 0, nil, 0, 0, 0, nil, nil) :: r);
					cptyped = 1;
					i++;
					continue;
				}
				if(t.kind != Kident)
					return (nil, i, nil);
			}
			r = nssimple(nsv, r);
			cptyped = 1;
			# val: the name as written, where it is not all lower
			# case, for XML documents, whose names match by case
			tv: string;
			if(lower(t.s) != t.s)
				tv = t.s;
			s = ref Simple(Stype, lower(t.s), 0, tv, 0, 0, 0, nil, nil);
			i++;
		Khash =>
			if(!t.flag)
				return (nil, i, nil);
			s = ref Simple(Sid, t.s, 0, nil, 0, 0, 0, nil, nil);
			i++;
		Kblock =>
			if(t.s != "[")
				return (nil, i, nil);
			s = attrsel(trim(t.kids));
			if(s == nil)
				return (nil, i, nil);
			i++;
		Kcolon =>
			if(i+1 < len v && v[i+1].kind == Kcolon) {
				# pseudo-element
				i += 2;
				if(i >= len v)
					return (nil, i, nil);
				pt := v[i++];
				if(pt.kind != Kident && pt.kind != Kfunction)
					return (nil, i, nil);
				if(pseudo == "details-content") {
					# ::details-content::before: the details
					# element's content, before or after it there
					r = sharesimple(ref Simple(Stype, "details", 0, nil, 0, 0, 0, nil, nil)) :: r;
				}
				pe := lower(pt.s);
				if(pe == "-webkit-file-upload-button")
					pe = "file-selector-button";
				if(!knownpe(pe))
					return (nil, i, nil);	# an unknown pseudo-element invalidates the rule (selectors-parsing-001)
				if(pseudo == "details-content" && (pe == "before" || pe == "after" || pe == "first-line" || pe == "first-letter"))
					pe = "details-content::" + pe;	# generated inside the content's box, not the element's
				else if(pseudo == "backdrop" && (pe == "before" || pe == "after" || pe == "marker"))
					return (nil, i, nil);	# (it has none: modal-dialog-generated-content)
				else if((pseudo == "before" || pseudo == "after") && pe == "marker")
					pe = pseudo + "::marker";	# the pseudo-element's own marker (nested-marker-styling)
				else if(pseudo == "picker" && (pe == "before" || pe == "after" || pe == "backdrop" || pe == "first-letter" || pe == "first-line"))
					pe = "picker::" + pe;
				else if(pseudo == "column" && pe == "scroll-marker")
					pe = "column::scroll-marker";	# a column's marker (Multicol 2 §5), not the element's own
				else if((pseudo == "before" || pseudo == "after") && pe == "column")
					pe = pseudo + "::column";
				else if((pseudo == "before::column" || pseudo == "after::column") && pe == "scroll-marker")
					pe = pseudo + "::scroll-marker";
				else if(pseudo == "column" || pseudo == "before::column" || pseudo == "after::column")
					return (nil, i, nil);	# (nothing else is of a column)
				else if(!pefollows(pseudo) || pe == "part" && pseudo != nil)
					return (nil, i, nil);
				pseudo = pe;
				if(pt.kind == Kfunction)
					pseudoargs = pt.kids;
				if(pe == "part" || pe == "slotted" || pe == "cue")
					return (rev(r), i, pseudo);	# what follows is its own (complex)
				continue;
			}
			i++;
			if(i >= len v)
				return (nil, i, nil);
			pt := v[i++];
			case pt.kind {
			Kident =>
				nm := lower(pt.s);
				case nm {
				"before" or "after" or "first-line" or "first-letter" =>
					if(pseudo != nil)
						return (nil, i, nil);	# a:before:after is no selector (before-after-001)
					pseudo = nm;	# legacy single-colon pseudo-elements
					continue;
				}
				if(!knownpseudo(nm))
					return (nil, i, nil);	# an unknown pseudo-class invalidates the rule
				if(pseudo == "scroll-button" || pseudo == "scroll-marker" || pseudo == "scroll-marker-group" || pseudo == "column::scroll-marker") {
					# a state of the pseudo-element, not of its
					# element (::scroll-button(up):enabled,
					# ::scroll-marker:target-current): kept with its
					# name, after a bar
					pestates += "|" + nm;
					continue;
				}
				if(nm == "host" && pseudo != nil || pseudo == "column" || ishighlight(pseudo) && !(pseudo == "search-text" && nm == "current"))
					return (nil, i, nil);
				s = ref Simple(Spseudo, nm, 0, nil, 0, 0, 0, nil, nil);
			Kfunction =>
				if((ps := pestatefn(pt)) != nil && (pseudo == "scroll-button" || pseudo == "scroll-marker" || pseudo == "scroll-marker-group" || pseudo == "column::scroll-marker")) {
					pestates += "|" + ps;
					continue;
				}
				s = pseudofn(pt, parent);
				if(ishighlight(pseudo) && !(pseudo == "search-text" && lower(pt.s) == "not" && tostring(pt.kids) == ":current"))
					return (nil, i, nil);
				if(s == nil)
					return (nil, i, nil);
				if(pseudo != nil)	# (it has no place in a tree, and no states of its own)
					case lower(pt.s) {
					"has" or "state" or "host" or "host-context" or "nth-child" or "nth-last-child" or "nth-of-type" or "nth-last-of-type" =>
						return (nil, i, nil);
					}
			* =>
				return (nil, i, nil);
			}
		Kdelim =>
			case t.s {
			"*" =>
				if(!first)
					return (nil, i, nil);
				cptyped = 1;
				nsv := defns;
				if(i+2 < len v && v[i+1].kind == Kdelim && v[i+1].s == "|") {
					nsv = NSany;	# "*|tag", "*|*": any namespace
					i += 2;
				}
				r = nssimple(nsv, r);
				if(nsv == NSany && v[i].kind == Kident) {
					tv: string;
					if(lower(v[i].s) != v[i].s)
						tv = v[i].s;
					s = ref Simple(Stype, lower(v[i].s), 0, tv, 0, 0, 0, nil, nil);
				} else
					s = ref Simple(Suniversal, nil, 0, nil, 0, 0, 0, nil, nil);
				i++;
			"." =>
				if(i+1 >= len v || v[i+1].kind != Kident)
					return (nil, i, nil);
				s = ref Simple(Sclass, v[i+1].s, 0, nil, 0, 0, 0, nil, nil);
				i += 2;
			"&" =>
				s = ref Simple(Spseudo, "&", 0, nil, 0, 0, 0, nil, nil);
				i++;
			"|" =>
				# "|tag", "|*": no namespace, which no element here has
				if(!first || i+1 >= len v)
					return (nil, i, nil);
				cptyped = 1;
				r = nssimple(NSnone, r);
				i++;
				if(v[i].kind == Kdelim && v[i].s == "*")
					s = ref Simple(Suniversal, nil, 0, nil, 0, 0, 0, nil, nil);
				else if(v[i].kind == Kident)
					s = ref Simple(Stype, lower(v[i].s), 0, nil, 0, 0, 0, nil, nil);
				else
					return (nil, i, nil);
				i++;
			* =>
				return (rev(r), i, pseudo);
			}
		* =>
			return (rev(r), i, pseudo);
		}
		if(pseudo != nil && s.kind != Spseudo)
			return (nil, i, nil);
		r = sharesimple(s) :: r;
	}
	return (rev(r), i, pseudo);
}

# whether any asks where an element is in its tree, which a ::part()
# does not tell (CSS Shadow Parts 3)
structural(l: array of ref Simple): int
{
	for(i := 0; i < len l; i++)
		if(l[i].kind == Spseudo)
			case l[i].name {
			"empty" or "first-child" or "last-child" or "only-child" or "first-of-type" or "last-of-type" or "only-of-type" or
			"nth-child" or "nth-last-child" or "nth-of-type" or "nth-last-of-type" or
			"host" or "host-context" or "has" or "scope" or "root" =>
				return 1;
			"not" =>
				for(j := 0; j < len l[i].sub; j++)
					for(k := 0; k < len l[i].sub[j].parts; k++)
						if(structural(l[i].sub[j].parts[k]))
							return 1;
			}
	return 0;
}

# ::picker(select) (Forms 1 �4.2) by its name in a rule, or its own
# ::before, ::after, ::backdrop and the like; nil for another argument
pickername(pseudo: string): string
{
	args := trim(pseudoargs);
	if(len args != 1 || args[0].kind != Kident || lower(args[0].s) != "select")
		return nil;
	return "picker(select)" + pseudo[6:];
}

# whether another pseudo-element may follow this one (Pseudo-Elements 4 §4)
pefollows(pseudo: string): int
{
	case pseudo {
	"before" or "after" or "marker" or "placeholder" or "file-selector-button" or "first-line" or "first-letter" or "backdrop" =>
		return 0;
	}
	return !ishighlight(pseudo);
}

# :is(:hover, :focus) and the like of a pseudo-element, as pestates has
# it: is(hover,focus); nil if it is of anything but pseudo-classes
pestatefn(t: ref Tok): string
{
	nm := lower(t.s);
	if(nm != "is" && nm != "where" && nm != "not")
		return nil;
	r := "";
	want := 0;	# 0 a colon, 1 a name, 2 a comma
	for(i := 0; i < len t.kids; i++) {
		k := t.kids[i];
		case k.kind {
		Kws =>
			;
		Kcolon =>
			if(want != 0)
				return nil;
			want = 1;
		Kident =>
			if(want != 1 || !knownpseudo(lower(k.s)))
				return nil;
			r += lower(k.s);
			want = 2;
		Kcomma =>
			if(want != 2)
				return nil;
			r += ",";
			want = 0;
		* =>
			return nil;
		}
	}
	if(want != 2)
		return nil;
	return nm + "(" + r + ")";
}

ishighlight(pseudo: string): int
{
	case pseudo {
	"selection" or "target-text" or "spelling-error" or "grammar-error" or "search-text" or "highlight" =>
		return 1;
	}
	return 0;
}

# the pseudo-elements a selector may name; Chromium takes any
# -webkit- one as valid (and matches nothing with it)
knownpe(nm: string): int
{
	case nm {
	"before" or "after" or "first-line" or "first-letter" or "marker" or
	"placeholder" or "selection" or "backdrop" or "file-selector-button" or
	"details-content" or "target-text" or "spelling-error" or "grammar-error" or
	"cue" or "cue-region" or "part" or "slotted" or "highlight" or "search-text" or
	"scroll-marker" or "scroll-marker-group" or "scroll-button" or "column" or
	"checkmark" or "picker-icon" or "picker" or "view-transition" or
	"view-transition-group" or "view-transition-image-pair" or
	"view-transition-old" or "view-transition-new" or "first-letter-text" =>
		return 1;
	}
	return len nm > 8 && nm[0:8] == "-webkit-";
}

pseudoclasses := array[] of {
	"-charon-base", "-charon-quirks", "active", "active-view-transition", "any-link", "autofill", "blank", "buffering", "checked", "closed", "current",
	"default", "defined", "disabled", "empty", "enabled", "first-child",
	"first-of-type", "focus", "focus-visible", "focus-within", "fullscreen",
	"future", "host", "hover", "in-range", "indeterminate", "interest-source",
	"interest-target", "invalid",
	"last-child", "last-of-type", "link", "local-link", "modal", "muted",
	"only-child", "only-of-type", "open", "optional", "out-of-range", "past",
	"paused", "picture-in-picture", "placeholder-shown", "playing",
	"popover-open", "read-only", "read-write", "required", "root", "scope", "seeking", "stalled",
	"target", "target-after", "target-before", "target-current", "target-within", "user-invalid", "user-valid", "valid", "visited", "volume-locked", "xr-overlay",
};

knownpseudo(nm: string): int
{
	lo := 0;
	hi := len pseudoclasses;
	while(lo < hi) {
		m := (lo+hi)/2;
		if(pseudoclasses[m] == nm)
			return 1;
		if(pseudoclasses[m] < nm)
			lo = m+1;
		else
			hi = m;
	}
	return 0;
}

rev(l: list of ref Simple): array of ref Simple
{
	if(l == nil)
		return nil;
	a := array[len l] of ref Simple;
	for(i := len a - 1; i >= 0; i--) {
		a[i] = hd l;
		l = tl l;
	}
	return a;
}

attrsel(v: array of ref Tok): ref Simple
{
	if(len v == 0)
		return nil;
	i := 0;
	ns := 0;	# (none; 1 any; Attrns + a namespace)
	if(len v > 2 && v[1].kind == Kdelim && v[1].s == "|" && (v[0].kind == Kident || v[0].kind == Kdelim) &&
	   !(v[2].kind == Kdelim && v[2].s == "=")) {
		i = 2;
		if(v[0].kind == Kdelim) {
			if(v[0].s != "*")
				return nil;
			ns = 1;
		} else {
			k := nsprefix(v[0].s);
			if(k == NSbad)
				return nil;
			if(k != NSnone)
				ns = Attrns + k;
		}
	} else if(v[0].kind == Kdelim && v[0].s == "|")
		i = 1;
	if(v[i].kind != Kident)
		return nil;
	s := ref Simple(Sattr, lower(v[i].s), Aexists, nil, 0, ns, 0, nil, nil);
	if(s.name != v[i].s)
		s.asis = v[i].s;
	i++;
	while(i < len v && v[i].kind == Kws)
		i++;
	if(i >= len v)
		return s;
	if(v[i].kind != Kdelim)
		return nil;
	case v[i].s {
	"=" =>
		s.op = Aequals;
		i++;
	"~" or "|" or "^" or "$" or "*" =>
		if(i+1 >= len v || v[i+1].kind != Kdelim || v[i+1].s != "=")
			return nil;
		case v[i].s {
		"~" => s.op = Aword;
		"|" => s.op = Adash;
		"^" => s.op = Aprefix;
		"$" => s.op = Asuffix;
		"*" => s.op = Asubstr;
		}
		i += 2;
	* =>
		return nil;
	}
	while(i < len v && v[i].kind == Kws)
		i++;
	if(i >= len v || (v[i].kind != Kident && v[i].kind != Kstring))
		return nil;
	s.val = v[i++].s;
	while(i < len v && v[i].kind == Kws)
		i++;
	if(i < len v && v[i].kind == Kident) {
		case lower(v[i].s) {
		"i" => s.icase = 1;
		"s" => s.icase = 2;	# (as written, HTML's own attributes too)
		* => return nil;
		}
		i++;
	}
	while(i < len v && v[i].kind == Kws)
		i++;
	if(i != len v)
		return nil;
	return s;
}

# (the selectors inside are parsed with compound too: what it has
# said of the compound around them is kept)
hasdepth := 0;	# in a :has()'s argument

pseudofn(t: ref Tok, parent: array of ref Sel): ref Simple
{
	ct := cptyped;
	x := pseudofn1(t, parent);
	cptyped = ct;
	return x;
}

pseudofn1(t: ref Tok, parent: array of ref Sel): ref Simple
{
	nm := t.s;
	args := trim(t.kids);
	s := ref Simple(Spseudo, nm, 0, tostring(args), 0, 0, 0, nil, nil);
	case nm {
	"is" or "matches" or "-webkit-any" or "where" =>
		s.name = nm;
		if(nm != "where")
			s.name = "is";
		nsdepth++;
		s.sub = forgivingp(args, parent);
		nsdepth--;
	"not" =>
		nsdepth++;
		s.sub = parsesellistp(args, parent);
		nsdepth--;
		if(s.sub == nil)
			return nil;
		for(k := 0; k < len s.sub; k++)
			if(s.sub[k].pseudo != nil)
				return nil;	# (no pseudo-element is taken there)
	"has" =>
		if(hasdepth)
			return nil;	# (none in another: Selectors 4 4.5)
		hasdepth++;
		s.sub = relatives(args, parent);
		hasdepth--;
		if(len s.sub == 0)
			return nil;
	"nth-child" or "nth-last-child" or "nth-of-type" or "nth-last-of-type" =>
		# an+b [of S]
		k := 0;
		while(k < len args && !(args[k].kind == Kident && lower(args[k].s) == "of"))
			k++;
		if(!anbspaced(ints(args[0:k])))
			return nil;
		ok: int;
		(ok, s.a, s.b) = anb(nows(tostring(ints(args[0:k]))));
		if(!ok)
			return nil;
		if(k < len args) {
			if(nm != "nth-child" && nm != "nth-last-child")
				return nil;
			s.sub = parsesellistp(trim(args[k+1:]), parent);
			if(s.sub == nil)
				return nil;
		}
	"host" or "host-context" =>
		# :host(<compound>)
		deep := nsdepth;
		nsdepth = 0;	# (the default namespace is its compound's: featureless-007)
		s.sub = parsesellist(trim(args), nil);
		nsdepth = deep;
		if(len s.sub != 1 || len s.sub[0].parts != 1 || s.sub[0].pseudo != nil)
			return nil;
		for(k := 0; k < len s.sub[0].parts[0]; k++)
			if((x := s.sub[0].parts[0][k]).kind == Spseudo && x.name == "not")
				for(j := 0; j < len x.sub; j++)
					if(len x.sub[j].parts != 1)
						return nil;	# (compound selectors alone)
	"active-view-transition-type" =>
		l := splitcommas(args);
		if(l == nil)
			return nil;
		for(; l != nil; l = tl l)
			if(len (x := trim(hd l)) != 1 || x[0].kind != Kident)
				return nil;
	"lang" or "dir" or "state" =>
		if(nm == "state" && (len (sa := trim(args)) != 1 || sa[0].kind != Kident))
			return nil;
		if(len args == 0)
			return nil;	# nothing to match: invalid (lang-selector-002)
	* =>
		return nil;
	}
	return s;
}

# Inside a nested rule, a '&' in :is()/:not() still refers to the parent.
forgivingp(v: array of ref Tok, parent: array of ref Sel): array of ref Sel
{
	if(parent == nil || !hasamp(v))
		return forgiving(v, 0);
	r: list of ref Sel;
	for(parts := splitcommas(v); parts != nil; parts = tl parts)
		if((s := complex(trim(hd parts), parent, 0)) != nil)
			r = s :: r;
	a := array[len r] of ref Sel;
	for(i := len a - 1; i >= 0; i--) {
		a[i] = hd r;
		r = tl r;
	}
	return a;
}

# :has()'s, each relative to what it is said of; '&' in one is the
# enclosing rule's selectors there too, not what it is relative to
# (has-with-nesting-parent-containing-complex)
relatives(v: array of ref Tok, parent: array of ref Sel): array of ref Sel
{
	if(parent == nil || !hasamp(v))
		return forgiving(v, 1);
	parent = nohas(parent);
	r: list of ref Sel;
	for(parts := splitcommas(v); parts != nil; parts = tl parts) {
		p := trim(hd parts);
		s: ref Sel;
		if(len p == 0 || !hasamp(p))
			s = complex(p, nil, 1);
		else if((s = complex(p, parent, 1)) != nil && (s.combs[0] = combinator(p[0])) == 0)
			s.combs[0] = ' ';
		if(s != nil)
			r = s :: r;
	}
	a := array[len r] of ref Sel;
	for(i := len a - 1; i >= 0; i--) {
		a[i] = hd r;
		r = tl r;
	}
	return a;
}

# a list as '&' brings it into a :has(), where another :has() is not
# allowed: a selector with one matches nothing, in the list or in an
# :is() or :where() of it, and the others are as they were (has-nesting)
nohas(l: array of ref Sel): array of ref Sel
{
	r := l;
	for(i := 0; i < len l; i++) {
		s := nohas1(l[i]);
		if(s == l[i])
			continue;
		if(r == l) {
			r = array[len l] of ref Sel;
			r[0:] = l;
		}
		r[i] = s;
	}
	return r;
}

nohas1(s: ref Sel): ref Sel
{
	o := s;
	for(i := 0; i < len s.parts; i++)
		for(j := 0; j < len s.parts[i]; j++) {
			x := s.parts[i][j];
			if(x.kind != Spseudo)
				continue;
			sub := x.sub;
			if(x.name != "has") {
				if(sub == nil || (sub = nohas(x.sub)) == x.sub)
					continue;
				if(x.name == "is" || x.name == "where") {
					if(s == o) {
						s = ref *o;
						s.parts = array[len o.parts] of array of ref Simple;
						s.parts[0:] = o.parts;
					}
					c := array[len s.parts[i]] of ref Simple;
					c[0:] = s.parts[i];
					c[j] = ref *x;
					c[j].sub = sub;
					s.parts[i] = c;
					continue;
				}
			}
			none := ref Simple(Spseudo, "is", 0, nil, 0, 0, 0, array[0] of ref Sel, nil);
			return ref Sel(array[] of {array[] of {none}}, array[] of {0}, 0, nil, nil);
		}
	return s;
}

parsesellistp(v: array of ref Tok, parent: array of ref Sel): array of ref Sel
{
	if(parent == nil || !hasamp(v))
		return parsesellist(v, nil);
	return parsesellist(v, parent);
}

# a parent selector that is one compound with :host in it: its simple
# selectors; nil otherwise
hostcompound(parent: array of ref Sel): array of ref Simple
{
	if(len parent != 1 || len parent[0].parts != 1 || parent[0].pseudo != nil)
		return nil;
	c := parent[0].parts[0];
	for(i := 0; i < len c; i++)
		if(c[i].kind == Spseudo && (c[i].name == "host" || c[i].name == "host-context"))
			return c;
	return nil;
}

# a '&' anywhere in v, inside functions' arguments too
deepscope(v: array of ref Tok): int
{
	for(i := 0; i < len v; i++)
		if(v[i].kind == Kident && i > 0 && v[i-1].kind == Kcolon && lower(v[i].s) == "scope" || v[i].kids != nil && deepscope(v[i].kids))
			return 1;
	return 0;
}

deepamp(v: array of ref Tok): int
{
	for(i := 0; i < len v; i++)
		if(v[i].kind == Kdelim && v[i].s == "&" || v[i].kids != nil && deepamp(v[i].kids))
			return 1;
	return 0;
}

# Namespaces (CSS Namespaces 3): the sheet's default, while its rules
# are parsed, and its prefixes; as the namespace of a node (Dom->HTML
# and so on), NSany for any, NSnone for none
NSany: con -2;
NSnone: con -1;
NSbad: con -3;		# a prefix not declared: the selector is invalid
defns := NSany;
nsprefixes: list of (string, int);
nsdepth := 0;		# within :is(), :where(), :not()
cptyped := 0;		# compound saw a type or universal selector

nsof(u: string): int
{
	case u {
	"http://www.w3.org/1999/xhtml" =>	return 0;	# Dom->HTML
	"http://www.w3.org/2000/svg" =>	return 1;	# Dom->SVG
	"http://www.w3.org/1998/Math/MathML" =>	return 2;	# Dom->MathML
	"" =>	return NSnone;
	}
	h := 0;		# (as html.b's otherns)
	for(i := 0; i < len u; i++)
		h = (h * 31 + u[i]) & 16r3ffffff;
	return 16 + h;
}

nsprefix(p: string): int
{
	for(l := nsprefixes; l != nil; l = tl l)
		if((hd l).t0 == p)
			return (hd l).t1;
	return NSbad;
}

onlyimports(r: list of ref Rule): int
{
	for(; r != nil; r = tl r)
		pick x := hd r {
		Import =>
			;
		Other =>
			if(x.name != "namespace" && x.name != "charset")
				return 0;
		* =>
			return 0;
		}
	return 1;
}

# an @supports condition with its selector()s' namespace prefixes looked
# up, while the sheet's are known: one not declared makes the selector
# invalid (at-supports-namespace-002)
selprefixes(v: array of ref Tok): array of ref Tok
{
	r: array of ref Tok;
	for(i := 0; i < len v; i++) {
		if(v[i].kids == nil)
			continue;
		k := v[i].kids;
		if(v[i].kind == Kfunction && lower(v[i].s) == "selector") {
			for(j := 0; j+2 < len k; j++)
				if(k[j].kind == Kident && k[j+1].kind == Kdelim && k[j+1].s == "|" && k[j+2].kind != Kdelim) {
					if(nsprefix(k[j].s) == NSbad)
						k = array[] of {k[j+1]};
					else {
						k = own(k);
						k[j] = ref Tok(Kdelim, "*", 0.0, 0, nil, nil);
					}
				}
		} else
			k = selprefixes(k);
		if(k != v[i].kids) {
			if(r == nil)
				r = own(v);
			r[i] = ref *v[i];
			r[i].kids = k;
		}
	}
	if(r == nil)
		return v;
	return r;
}

# @namespace [prefix] <string> | <url>
atnamespace(v: array of ref Tok)
{
	v = trim(v);
	p := "";
	i := 0;
	if(i < len v && v[i].kind == Kident) {
		p = v[i++].s;
		while(i < len v && v[i].kind == Kws)
			i++;
	}
	if(i != len v - 1)
		return;
	t := v[i];
	u: string;
	case t.kind {
	Kstring or Kurl =>
		u = t.s;
	Kfunction =>
		if(lower(t.s) != "url" || len trim(t.kids) != 1 || trim(t.kids)[0].kind != Kstring)
			return;
		u = trim(t.kids)[0].s;
	* =>
		return;
	}
	if(p == "")
		defns = nsof(u);
	else
		nsprefixes = (p, nsof(u)) :: nsprefixes;
}

nssimple(nsv: int, r: list of ref Simple): list of ref Simple
{
	if(nsv == NSany)
		return r;
	return ref Simple(Spseudo, "-ns", 0, nil, 0, nsv, 0, nil, nil) :: r;
}

hasamp(v: array of ref Tok): int
{
	for(i := 0; i < len v; i++)
		if(v[i].kind == Kdelim && v[i].s == "&")
			return 1;
	return 0;
}

nows(s: string): string
{
	r := "";
	for(i := 0; i < len s; i++)
		if(!isws(s[i]))
			r[len r] = s[i];
	return lower(r);
}

# An+B microsyntax, from its text with whitespace removed.
anb(s: string): (int, int, int)
{
	case s {
	"odd" =>
		return (1, 2, 1);
	"even" =>
		return (1, 2, 0);
	"" =>
		return (0, 0, 0);
	}
	for(i := 0; i < len s; i++)
		if(s[i] == 'n')
			break;
	if(i == len s) {
		(ok, b) := atoi(s);
		return (ok, 0, b);
	}
	a := 1;
	case s[0:i] {
	"" or "+" =>
		a = 1;
	"-" =>
		a = -1;
	* =>
		ok: int;
		(ok, a) = atoi(s[0:i]);
		if(!ok)
			return (0, 0, 0);
	}
	rest := s[i+1:];
	if(rest == "")
		return (1, a, 0);
	if(rest[0] != '+' && rest[0] != '-')
		return (0, 0, 0);
	(ok, b) := atoi(rest);
	return (ok, a, b);
}

atoi(s: string): (int, int)
{
	if(s == "")
		return (0, 0);
	neg := 0;
	i := 0;
	if(s[0] == '+' || s[0] == '-') {
		neg = s[0] == '-';
		i = 1;
	}
	if(i == len s)
		return (0, 0);
	v := 0;
	for(; i < len s; i++) {
		if(!isdigit(s[i]))
			return (0, 0);
		if(v > 214748363)
			v = 16r7fffffff;	# (held there: nth-child-large-anplusb-clamp)
		else
			v = v*10 + s[i] - '0';
	}
	if(neg)
		v = -v;
	return (1, v);
}

Cmax: con 1023;

specificity(s: ref Sel): int
{
	a := 0;
	b := 0;
	c := 0;
	for(k := 0; k < len s.parts; k++)
		for(j := 0; j < len s.parts[k]; j++) {
			x := s.parts[k][j];
			case x.kind {
			Sid =>
				a++;
			Sclass or Sattr =>
				b++;
			Stype =>
				c++;
			Spseudo =>
				case x.name {
				"where" or "-ns" or "-part" =>
					;
				"is" or "not" or "has" =>
					m := maxspec(x.sub);
					a += m >> 20;
					b += (m >> 10) & Cmax;
					c += m & Cmax;
				"nth-child" or "nth-last-child" or "host" or "host-context" =>
					b++;
					m := maxspec(x.sub);
					a += m >> 20;
					b += (m >> 10) & Cmax;
					c += m & Cmax;
				* =>
					b++;
				}
			}
		}
	if(len s.combs > 1 && (s.combs[len s.combs - 1] == 'S' || s.combs[len s.combs - 1] == 'P'))
		c++;	# ::slotted(), ::part()
	if(s.pseudo != nil) {
		c++;
		for(i := 0; i < len s.pseudo; i++)
			if(s.pseudo[i] == '|')
				b++;	# its states (::scroll-button(*):enabled)
	}
	if(a > Cmax) a = Cmax;
	if(b > Cmax) b = Cmax;
	if(c > Cmax) c = Cmax;
	return (a << 20) | (b << 10) | c;
}

maxspec(l: array of ref Sel): int
{
	m := 0;
	for(i := 0; i < len l; i++)
		if(l[i].spec > m)
			m = l[i].spec;
	return m;
}

# ---- serialization (for debugging and for style files) ----

# a string as CSSOM writes one
quoted(s: string): string
{
	r := "\"";
	for(i := 0; i < len s; i++)
		case s[i] {
		'"' or '\\' =>
			r[len r] = '\\';
			r[len r] = s[i];
		1 to 31 or 127 =>
			r += sys->sprint("\\%x ", s[i]);
		* =>
			r[len r] = s[i];
		}
	return r + "\"";
}

hasrandom(v: array of ref Tok): int
{
	for(i := 0; i < len v; i++)
		if(v[i].kids != nil && (v[i].kind == Kfunction && v[i].s == "random" || hasrandom(v[i].kids)))
			return 1;
	return 0;
}

rekey(nm: string, v: array of ref Tok, inif: int): array of ref Tok
{
	if(!hasrandom(v))
		return v;
	return rekey1(nm, v, inif, array[1] of {0});
}

rekey1(nm: string, v: array of ref Tok, inif: int, n: array of int): array of ref Tok
{
	r := array[len v] of ref Tok;
	for(i := 0; i < len v; i++) {
		t := r[i] = v[i];
		if(t.kids == nil)
			continue;
		kids := t.kids;
		fnn := "";
		if(t.kind == Kfunction)
			fnn = t.s;
		if(fnn == "random") {
			n[0]++;
			if(!inif)
				kids = randomkey(nm, n[0], kids);
		}
		if(hasrandom(kids))
			kids = rekey1(nm, kids, inif && fnn != "if", n);
		r[i] = ref Tok(t.kind, t.s, t.n, t.flag, kids, t.raw);
	}
	return r;
}

# random()'s arguments v, the nth of property nm's value: the name, the
# scope and the property's own identifier its first says, or stands for
randomkey(nm: string, n: int, v: array of ref Tok): array of ref Tok
{
	for(e := 0; e < len v && v[e].kind != Kcomma; e++)
		;
	name, ua: ref Tok;
	el := 0;
	nw := 0;
	for(i := 0; i < e; i++) {
		if(v[i].kind == Kws)
			continue;
		if(v[i].kind != Kident) {
			if(nw > 0)
				return v;	# fixed 0.5, or none
			break;
		}
		nw++;
		w := v[i].s;
		if(len w > 2 && w[0:2] == "--") {
			if(name != nil)
				return v;
			name = v[i];
			continue;
		}
		if(len w > 3 && w[0:3] == "ua-") {
			if(ua != nil)
				return v;
			ua = v[i];
			continue;
		}
		case lower(w) {
		"auto" =>
			nw--;
			for(i++; i < e; i++)
				if(v[i].kind != Kws)
					return v;
			v = v[e+1:];
			e = len v;
		"element-scoped" =>
			if(el++)
				return v;
		"property-scoped" =>
			if(ua != nil)
				return v;
			ua = ref Tok(Kident, "ua-" + nm, 0.0, 0, nil, nil);
		"property-index-scoped" =>
			if(ua != nil)
				return v;
			ua = ref Tok(Kident, "ua-" + nm + "-" + string n, 0.0, 0, nil, nil);
		* =>
			return v;	# (no key, or fixed)
		}
	}
	rest := v;
	if(nw == 0) {
		el = 1;
		ua = ref Tok(Kident, "ua-" + nm + "-" + string n, 0.0, 0, nil, nil);
	} else {
		if(e >= len v)
			return v;
		rest = v[e+1:];
	}
	r := array[6 + len rest] of ref Tok;
	k := 0;
	ws := ref Tok(Kws, " ", 0.0, 0, nil, nil);
	if(name != nil)
		r[k++] = name;
	if(el) {
		if(k > 0)
			r[k++] = ws;
		r[k++] = ref Tok(Kident, "element-scoped", 0.0, 0, nil, nil);
	}
	if(ua != nil) {
		if(k > 0)
			r[k++] = ws;
		r[k++] = ua;
	}
	r[k++] = ref Tok(Kcomma, ",", 0.0, 0, nil, nil);
	r[k:] = rest;
	return r[0:k + len rest];
}

# whether token b written after a would be read as part of it
runsinto(a, b: ref Tok): int
{
	case a.kind {
	Kident or Katkeyword or Khash or Kdimension or Knumber =>
		;
	* =>
		return 0;
	}
	case b.kind {
	Kident or Kfunction or Kurl =>
		return 1;
	Knumber or Kpercent or Kdimension =>
		return signstr(b) == "" && b.n >= 0.0;
	Kblock =>
		return a.kind == Kident && b.s == "(";
	}
	return 0;
}

# an identifier as it is written: what is no part of one escaped
identstr(s: string): string
{
	if(len s > 1 && (s[0] == 'U' || s[0] == 'u') && s[1] == '+')
		return s;	# (a unicode-range, kept as one)
	for(i := 0; i < len s; i++) {
		c := s[i];
		if(c <= ' ' || c < 16r80 && !(c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' || c == '-' || c == '_'))
			break;
	}
	d := 0;	# a digit it begins with, after a '-' or not
	if(len s > 1 && s[0] == '-')
		d = 1;
	if(d >= len s || s[d] < '0' || s[d] > '9')
		d = -1;
	if(i == len s && d < 0)
		return s;
	if(d >= 0)
		i = d;
	r := s[0:i];
	if(d >= 0) {
		r += sys->sprint("\\%x ", s[d]);
		i++;
	}
	for(; i < len s; i++) {
		c := s[i];
		if(c < ' ' || c == 16r7f)
			r += sys->sprint("\\%x ", c);
		else if(c >= 16r80 || c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' || c == '-' || c == '_')
			r[len r] = c;
		else
			r += "\\" + s[i:i+1];
	}
	return r;
}

tostring(v: array of ref Tok): string
{
	return asstring(v, 0);
}

aswritten(v: array of ref Tok): string
{
	return asstring(v, 1);
}

asstring(v: array of ref Tok, raw: int): string
{
	r := "";
	for(i := 0; i < len v; i++) {
		t := v[i];
		if(i > 0 && runsinto(v[i-1], t) && !(raw && len t.raw > 1 && t.raw[0:2] == "/*"))
			r += "/**/";	# (var() can put two words side by side: Syntax 3 §9)
		if(raw && t.raw != nil) {
			r += t.raw;
			if(t.kind == Kfunction)
				r += asstring(t.kids, 1) + ")";
			else if(t.kind == Kblock && t.s == "(")
				r += asstring(t.kids, 1) + ")";
			else if(t.kind == Kblock)
				r += asstring(t.kids, 1) + "]";
			continue;
		}
		case t.kind {
		Kident =>
			r += identstr(t.s);
		Kdelim =>
			r += t.s;
		Kfunction =>
			r += t.s + "(" + asstring(t.kids, raw) + ")";
		Katkeyword =>
			r += "@" + t.s;
		Khash =>
			r += "#" + t.s;
		Kstring or Kbadstring =>
			r += quoted(t.s);
		Kurl =>
			r += "url(" + t.s + ")";
		Knumber =>
			r += signstr(t) + numstr(t.n);
		Kpercent =>
			r += signstr(t) + numstr(t.n) + "%";
		Kdimension =>
			r += signstr(t) + numstr(t.n) + t.s;
		Kws =>
			r += " ";
		Kcolon =>
			r += ":";
		Ksemicolon =>
			r += ";";
		Kcomma =>
			r += ",";
		Kblock =>
			cl := ")";
			case t.s {
			"[" => cl = "]";
			"{" => cl = "}";
			}
			r += t.s + asstring(t.kids, raw) + cl;
		Kcdo =>
			r += "<!--";
		Kcdc =>
			r += "-->";
		}
	}
	return r;
}

signstr(t: ref Tok): string
{
	if(t.flag & Fplus)
		return "+";
	return "";
}

numstr(n: real): string
{
	if(n == real int n)
		return string int n;
	s := sys->sprint("%g", n);
	if(s[0] == '.')
		return "0" + s;
	if(len s > 1 && s[0] == '-' && s[1] == '.')
		return "-0" + s[1:];
	return s;
}

attrops := array[] of {"", "=", "~=", "|=", "^=", "$=", "*="};

seltostring(s: ref Sel): string
{
	r := "";
	for(k := 0; k < len s.parts; k++) {
		c := s.combs[k];
		if(c == ' ')
			r += " ";
		else if(c != 0) {
			if(k > 0)
				r += " ";
			r[len r] = c;
			r += " ";
		}
		for(j := 0; j < len s.parts[k]; j++) {
			x := s.parts[k][j];
			case x.kind {
			Stype => r += x.name;
			Suniversal => r += "*";
			Sid => r += "#" + x.name;
			Sclass => r += "." + x.name;
			Sattr =>
				if(x.asis != nil)
					r += "[" + x.asis;
				else
					r += "[" + x.name;
				if(x.op != Aexists)
					r += attrops[x.op] + "\"" + x.val + "\"";
				if(x.icase == 1)
					r += " i";
				else if(x.icase == 2)
					r += " s";
				r += "]";
			Spseudo =>
				r += ":" + x.name;
				if(x.sub != nil && !prefix(x.name, "nth-")) {
					r += "(";
					for(m := 0; m < len x.sub; m++) {
						if(m > 0)
							r += ", ";
						r += seltostring(x.sub[m]);
					}
					r += ")";
				} else if(x.val != nil)
					r += "(" + x.val + ")";
			}
		}
	}
	if(s.pseudo != nil)
		r += "::" + s.pseudo;
	return r;
}

# ---- selectors and media queries as text (CSSOM 1 §5, Media Queries 5) ----

# A selector list in its canonical text, or nil if it is not one.
# nsrules: the sheet's @namespace rules, whose prefixes it may use;
# nested: 1 in a style rule, where what is relative is said to be to '&',
# 2 in an @scope rule.
selectortext(s, nsrules: string, nested: int): string
{
	if(sys == nil)
		init();
	(defns, nsprefixes) = (NSany, nil);
	if(nsrules != nil)
		rules(tokenize(nsrules), 1);
	v := trim(tokenize(s));
	parent: array of ref Sel;
	if(nested)
		parent = scopeparent();
	r := "";
	if(!unclosed(s) && parsesellist(v, parent) != nil)
		r = listtext(v, nested, 0);
	(defns, nsprefixes) = (NSany, nil);
	return r;
}

# text that ends inside a string, a comment or an open bracket, or has a
# closing one too many: what is put after it would be part of it
unclosed(s: string): int
{
	st: list of int;
	for(i := 0; i < len s; i++)
		case s[i] {
		'\\' =>
			if(++i >= len s)
				return 1;
		'"' or '\'' =>
			q := s[i];
			for(i++; i < len s && s[i] != q; i++)
				if(s[i] == '\\')
					i++;
			if(i >= len s)
				return 1;
		'/' =>
			if(i+1 < len s && s[i+1] == '*')
				if((i = index(s, "*/", i+2)) < 0)
					return 1;
				else
					i++;
		'(' =>	st = ')' :: st;
		'[' =>	st = ']' :: st;
		'{' =>	st = '}' :: st;
		')' or ']' or '}' =>
			if(st == nil || hd st != s[i])
				return 1;
			st = tl st;
		}
	return st != nil;
}

# forgiving: those that are none are left out
listtext(v: array of ref Tok, nested, forgive: int): string
{
	r := "";
	for(l := splitcommas(v); l != nil; l = tl l) {
		c := trim(hd l);
		if(forgive) {
			nsdepth++;
			ok := complex(c, nil, 0) != nil;
			nsdepth--;
			if(!ok) {
				if(!deepamp(c))
					continue;
			}
		}
		if(r != "")
			r += ", ";
		r += seltext(c, nested);
	}
	return r;
}

seltext(v: array of ref Tok, nested: int): string
{
	r := "";
	if(nested == 1 && (combinator(v[0]) != 0 || !deepamp(v))) {
		r = "&";
		if(combinator(v[0]) == 0)
			r += " ";
	}
	i := 0;
	while(i < len v) {
		if(v[i].kind == Kws || combinator(v[i]) != 0) {
			c := 0;
			for(; i < len v && (v[i].kind == Kws || combinator(v[i]) != 0); i++)
				if(v[i].kind != Kws)
					c = combinator(v[i]);
			if(i >= len v)
				break;
			if(c != 0) {
				if(r != "")
					r += " ";
				r[len r] = c;
			}
			r += " ";
			continue;
		}
		j := i;
		while(j < len v && v[j].kind != Kws && combinator(v[j]) == 0)
			j++;
		r += cptext(v[i:j]);
		i = j;
	}
	return r;
}

# a compound selector
cptext(v: array of ref Tok): string
{
	r := "";
	i := 0;
	isbar(v, 0);
	# its type or universal selector, with a namespace
	pre: string;
	if(isbar(v, 0)) {
		pre = "|";
		i = 1;
	} else if(isbar(v, 1) && (v[0].kind == Kident || v[0].kind == Kdelim && v[0].s == "*")) {
		if(v[0].kind == Kident) {
			pre = ident(v[0].s) + "|";
			for(l := nsprefixes; l != nil; l = tl l)
				if((hd l).t0 == v[0].s) {
					if(defns != NSany && (hd l).t1 == defns)
						pre = nil;	# (the default one is not said)
					break;
				}
		} else if(defns != NSany)
			pre = "*|";
		i = 2;
	}
	if(i < len v && v[i].kind == Kident)
		r = pre + ident(v[i++].s);
	else if(i < len v && v[i].kind == Kdelim && v[i].s == "*") {
		i++;
		if(pre != nil || i == len v)
			r = pre + "*";
	}
	for(; i < len v; i++) {
		t := v[i];
		case t.kind {
		Khash =>
			r += "#" + ident(t.s);
		Kblock =>
			r += "[" + attrtext(trim(t.kids)) + "]";
		Kdelim =>
			r += t.s;
			if(t.s == "." && i+1 < len v && v[i+1].kind == Kident)
				r += ident(v[++i].s);
		Kident =>
			r += ident(t.s);
		Kcolon =>
			el := 0;
			if(i+1 < len v && v[i+1].kind == Kcolon) {
				el = 1;
				i++;
			}
			if(++i >= len v)
				break;
			t = v[i];
			n := lower(t.s);
			if(!el)
				case n {
				"before" or "after" or "first-line" or "first-letter" =>
					el = 1;
				}
			r += ":";
			if(el)
				r += ":";
			case n {
			"-webkit-autofill" or "-webkit-any-link" =>
				;
			}
			r += ident(n);
			if(t.kind == Kfunction)
				r += "(" + argtext(n, trim(t.kids)) + ")";
		* =>
			r += tostring(v[i:i+1]);
		}
	}
	return r;
}

isbar(v: array of ref Tok, i: int): int
{
	return i < len v && v[i].kind == Kdelim && v[i].s == "|";
}

# a functional pseudo-class's or -element's arguments
argtext(n: string, v: array of ref Tok): string
{
	case n {
	"is" or "where" =>
		return listtext(v, 0, 1);
	"not" or "has" or "-webkit-any" or "host" or "host-context" or "slotted" or "cue" or "cue-region" or "current" =>
		return listtext(v, 0, 0);
	"nth-child" or "nth-last-child" or "nth-of-type" or "nth-last-of-type" or "nth-col" or "nth-last-col" =>
		for(i := 0; i < len v; i++)
			if(v[i].kind == Kident && lower(v[i].s) == "of")
				break;
		r := anbtext(v[0:i]);
		if(i < len v)
			r += " of " + listtext(trim(v[i+1:]), 0, 0);
		return r;
	"part" or "active-view-transition-type" or "lang" or "highlight" or "state" or "heading" =>
		r := "";
		for(i := 0; i < len v; i++)
			case v[i].kind {
			Kident =>	r += ident(v[i].s);
			Kcomma =>	r += ", ";
			Kws =>
				if(i > 0 && v[i-1].kind != Kcomma && i+1 < len v && v[i+1].kind != Kcomma)
					r += " ";
			* =>	r += tostring(v[i:i+1]);
			}
		return r;
	}
	return tostring(v);
}

# v with its numbers held to what an int is
ints(v: array of ref Tok): array of ref Tok
{
	r := array[len v] of ref Tok;
	for(i := 0; i < len v; i++) {
		r[i] = t := v[i];
		if((t.kind == Knumber || t.kind == Kdimension) && (t.n > 2147483647.0 || t.n < -2147483647.0)) {
			n := 2147483647.0;
			if(t.n < 0.0)
				n = -n;
			r[i] = ref Tok(t.kind, t.s, n, t.flag, nil, nil);
		}
	}
	return r;
}

anbtext(v: array of ref Tok): string
{
	t := "";
	v = ints(v);
	for(i := 0; i < len v; i++)
		if(v[i].kind != Kws)
			t += tostring(v[i:i+1]);
	(ok, a, b) := anb(lower(t));
	if(!ok)
		return t;
	if(a == 0)
		return string b;
	r := "n";
	if(a == -1)
		r = "-n";
	else if(a != 1)
		r = string a + "n";
	if(b > 0)
		r += "+";
	if(b != 0)
		r += string b;
	return r;
}

attrtext(v: array of ref Tok): string
{
	r := "";
	i := 0;
	if(isbar(v, 0))
		i = 1;
	else if(isbar(v, 1) && len v > 2 && !(v[2].kind == Kdelim && v[2].s == "=")) {
		if(v[0].kind == Kident)
			r = ident(v[0].s) + "|";
		else
			r = "*|";
		i = 2;
	}
	r += ident(v[i++].s);
	seen := 0;
	for(; i < len v; i++)
		case v[i].kind {
		Kdelim =>	r += v[i].s;
		Kident or Kstring =>
			if(!seen)
				r += quoted(v[i].s);
			else
				r += " " + lower(v[i].s);
			seen = 1;
		}
	return r;
}

# an identifier as CSSOM 1 §2.1 writes one
ident(s: string): string
{
	r := "";
	for(i := 0; i < len s; i++) {
		c := s[i];
		if(c == 0)
			r[len r] = 16rfffd;
		else if(c < 16r20 || c == 16r7f || c >= '0' && c <= '9' && (i == 0 || i == 1 && s[0] == '-'))
			r += sys->sprint("\\%x ", c);
		else if(c == '-' && len s == 1)
			r += "\\-";
		else if(c >= 16r80 || c == '-' || c == '_' || c >= '0' && c <= '9' || c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z')
			r[len r] = c;
		else {
			r[len r] = '\\';
			r[len r] = c;
		}
	}
	return r;
}

# A media query list in its canonical text: each query in it that is
# none is "not all" (Media Queries 5 §3.2).
mediatext(s: string): string
{
	if(sys == nil)
		init();
	v := trim(tokenize(s));
	if(len v == 0)
		return "";
	r := "";
	for(l := splitcommas(v); l != nil; l = tl l) {
		q := querytext(squashed(hd l));
		if(q == nil)
			q = "not all";
		if(r != "")
			r += ", ";
		r += q;
	}
	return r;
}

# without its blanks
squashed(v: array of ref Tok): array of ref Tok
{
	n := 0;
	a := array[len v] of ref Tok;
	for(i := 0; i < len v; i++)
		if(v[i].kind != Kws)
			a[n++] = v[i];
	return a[0:n];
}

querytext(v: array of ref Tok): string
{
	if(len v == 0)
		return nil;
	i := 0;
	pre := "";
	if(v[0].kind == Kident) {
		w := lower(v[0].s);
		if((w == "not" || w == "only") && len v > 1 && v[1].kind == Kident) {
			pre = w + " ";
			i = 1;
		} else if(w == "not")
			return conditiontext(v, 1);
	}
	if(v[i].kind != Kident)
		return conditiontext(v[i:], 1);
	ty := lower(v[i].s);
	case ty {
	"and" or "or" or "not" or "only" or "layer" =>
		return nil;
	}
	i++;
	if(i == len v)
		return pre + ident(ty);
	if(v[i].kind != Kident || lower(v[i].s) != "and")
		return nil;
	for(k := i + 1; k < len v; k++)
		if(v[k].kind == Kident && lower(v[k].s) == "or")
			return nil;	# (an or with a media type)
	c := conditiontext(v[i+1:], 1);
	if(c == nil)
		return nil;
	if(ty == "all" && pre == "")
		return c;
	return pre + ident(ty) + " and " + c;
}

# <media-condition>: v has no blanks; nil if it is none
conditiontext(v: array of ref Tok, top: int): string
{
	if(len v == 0)
		return nil;
	if(v[0].kind == Kident && lower(v[0].s) == "not") {
		if(len v != 2 || (t := inparenstext(v[1])) == nil)
			return nil;
		return "not " + t;
	}
	op := "";
	r := inparenstext(v[0]);
	if(r == nil)
		return nil;
	for(i := 1; i < len v; i += 2) {
		if(v[i].kind != Kident || i+1 == len v)
			return nil;
		w := lower(v[i].s);
		if(w != "and" && w != "or" || op != "" && op != w)
			return nil;
		op = w;
		t := inparenstext(v[i+1]);
		if(t == nil)
			return nil;
		r += " " + w + " " + t;
	}
	return r;
}

suffix(s, e: string): int
{
	return len s >= len e && s[len s - len e:] == e;
}

# a resolution in dots to the px, or a sum or product of them; a number is itself
dots(v: array of ref Tok): (int, real)
{
	x := 0.0;
	for(i := 0; i < len v; i += 2) {
		(ok, b) := (1, v[i].n);
		case v[i].kind {
		Kdimension =>
			case lower(v[i].s) {
			"x" or "dppx" =>	;
			"dpi" =>	b /= 96.0;
			"dpcm" =>	b *= 2.54/96.0;
			* =>	return (0, 0.0);
			}
		Knumber =>	;
		Kblock or Kfunction =>
			if(v[i].kind == Kfunction && v[i].s != "calc")
				return (0, 0.0);
			(ok, b) = dots(squashed(v[i].kids));
		* =>	return (0, 0.0);
		}
		if(!ok)
			return (0, 0.0);
		if(i == 0) {
			x = b;
			continue;
		}
		if(v[i-1].kind != Kdelim)
			return (0, 0.0);
		case v[i-1].s {
		"*" =>	x *= b;
		"/" =>
			if(b == 0.0)
				return (0, 0.0);
			x /= b;
		"+" or "-" =>
			(ok, b) = dots(v[i:]);	# (what follows has its own products)
			if(v[i-1].s == "-")
				(ok, b) = dots(v[i:i+1]);
			if(!ok)
				return (0, 0.0);
			if(v[i-1].s == "+")
				return (1, x + b);
			x -= b;
			if(i+1 < len v && v[i+1].s != "+" && v[i+1].s != "-")
				return (0, 0.0);
		* =>	return (0, 0.0);
		}
	}
	return (len v % 2, x);
}

inparenstext(t: ref Tok): string
{
	if(t.kind == Kfunction)
		return t.s + "(" + tostring(t.kids) + ")";	# (<general-enclosed>)
	if(t.kind != Kblock || t.s != "(")
		return nil;
	v := squashed(t.kids);
	if(len v == 0)
		return nil;
	if((c := conditiontext(v, 0)) != nil)
		return "(" + c + ")";
	if(v[0].kind == Kident) {
		n := v[0].s;
		if(!prefix(n, "--"))
			n = lower(n);
		if(len v == 1)
			return "(" + ident(n) + ")";
		if(v[1].kind == Kcolon) {
			if(len v == 2)
				return nil;
			if(suffix(n, "resolution") && len v == 3 && v[2].kind == Kfunction && v[2].s == "calc") {
				(ok, x) := dots(v[2:]);
				if(ok)
					return "(" + n + ": calc(" + tostring(array[] of {ref Tok(Kdimension, "dppx", x, 0, nil, nil)}) + "))";
			}
			if(!suffix(n, "aspect-ratio"))	# (as it was written: no feature of these has a ratio)
				for(k := 2; k < len v; k++)
					if(v[k].kind == Kdelim && v[k].s == "/") {
						w := trim(t.kids);
						while(w[0].kind != Kcolon)
							w = w[1:];
						return "(" + ident(n) + ": " + tostring(trim(w[1:])) + ")";
					}
			return "(" + ident(n) + ": " + valuetext(v[2:]) + ")";
		}
	}
	# a range
	r := "(";
	for(i := 0; i < len v; i++) {
		if(v[i].kind == Kdelim && (v[i].s == "<" || v[i].s == ">" || v[i].s == "=")) {
			r += " " + v[i].s;
			if(v[i].s != "=" && i+1 < len v && v[i+1].kind == Kdelim && v[i+1].s == "=")
				r += v[++i].s;
			r += " ";
		} else if(v[i].kind == Kident)
			r += lower(v[i].s);
		else if(v[i].kind == Kdelim && v[i].s == "/")
			r += " / ";
		else
			r += tostring(v[i:i+1]);
	}
	return r + ")";
}

valuetext(v: array of ref Tok): string
{
	r := "";
	for(i := 0; i < len v; i++) {
		if(v[i].kind == Kdelim && v[i].s == "/") {
			r += " / ";
			continue;
		}
		if(r != "" && r[len r - 1] != ' ')
			r += " ";
		if(v[i].kind == Kident && !prefix(v[i].s, "--"))
			r += lower(v[i].s);
		else
			r += tostring(v[i:i+1]);
	}
	return r;
}

# ---- small things ----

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

# A gradient's arguments s, as CSSOM writes them, with the colour space
# it mixes in as Images 4 §3.1 has it: xyz as xyz-d65, "shorter hue" and
# the space it would be in anyway (srgb for colours of the old kind, oklab
# for others) left out
gradienttext(s: string): string
{
	(depth, e) := (0, -1);
	for(i := 0; i < len s && e < 0; i++)
		case s[i] {
		'(' =>	depth++;
		')' =>	depth--;
		',' =>
			if(depth == 0)
				e = i;
		}
	if(e < 0)
		return s;
	w := words(s[0:e]);
	r := "";
	was := "";
	found := 0;
	for(; w != nil; w = tl w) {
		h := hd w;
		if(h == "from" && tl w != nil && hd tl w == "0deg") {	# (from the top, and at the centre, unsaid)
			w = tl w;
			found = 1;
			continue;
		}
		if(h == "at" && tl w != nil && tl tl w != nil && ((x := hd tl w) == "center" || x == "50%") && ((x = hd tl tl w) == "center" || x == "50%") &&
		   (tl tl tl w == nil || hd tl tl tl w == "in")) {
			w = tl tl w;
			found = 1;
			continue;
		}
		if(was == "in") {
			found = 1;
			if(h == "xyz")
				h = "xyz-d65";
			polar := 0;
			case h {
			"hsl" or "hwb" or "lch" or "oklch" =>	polar = 1;
			}
			usual := "srgb";
			if(modern(s[e:]))
				usual = "oklab";
			if(h != usual) {
				if(r != "")
					r += " ";
				r += "in " + h;
			}
			if(polar && tl w != nil && hd tl w == "shorter")
				w = tl w;
			if(polar && tl w != nil && hd tl w == "hue")
				w = tl w;
		} else if(h != "in") {
			if(r != "")
				r += " ";
			r += h;
		}
		was = h;
	}
	if(!found)
		return s;
	if(r == "") {
		for(e++; e < len s && s[e] == ' '; e++)
			;
		return s[e:];
	}
	return r + s[e:];
}

modern(s: string): int
{
	l := array[] of {"color(", "color-mix(", "lab(", "lch(", "oklab(", "oklch("};
	for(i := 0; i < len s; i++)
		if(i == 0 || s[i-1] == ' ' || s[i-1] == ',' || s[i-1] == '(')
			for(j := 0; j < len l; j++)
				if(len s - i >= len l[j] && s[i:i+len l[j]] == l[j])
					return 1;
	return 0;
}

# what blanks part in s, but for those in brackets
words(s: string): list of string
{
	r: list of string;
	b := depth := 0;
	for(i := 0; i <= len s; i++) {
		if(i < len s && (depth > 0 || s[i] != ' ')) {
			if(s[i] == '(')
				depth++;
			else if(s[i] == ')')
				depth--;
			continue;
		}
		if(i > b)
			r = s[b:i] :: r;
		b = i + 1;
	}
	l: list of string;
	for(; r != nil; r = tl r)
		l = hd r :: l;
	return l;
}
