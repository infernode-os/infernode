implement Jsparse;

#
# JavaScript's syntactic grammar (ECMAScript 2025 §13-16), by recursive
# descent, to an ESTree-shaped tree.
#
# Where the grammar is ambiguous for a while, the expression is parsed
# first and reinterpreted once it is known, as the specification's cover
# grammars do: (a, b) before => becomes parameters, [a] before = a
# pattern.  The lexer lexes / as division; where an operand is due and
# a / is found, it is lexed again as a regular expression.  Likewise a
# } that ends a template substitution is lexed again as the template's
# next part.
#
# Errors of the grammar and of context (yield in a generator, a reserved
# word as a name, octal in strict code) are raised here; errors of
# binding and scope (a let declared twice, a label, a break with nothing
# to break) belong to the checks over the finished tree.
#

include "sys.m";
	sys: Sys;

include "jslex.m";
	jslex: Jslex;
	Lex, Tok, Teof, Tident, Tprivate, Tpunct, Tnum, Tbigint, Tstr, Ttemplate, Tregex: import jslex;
	Onone, Olbrace, Orbrace, Olparen, Orparen, Olbrack, Orbrack, Osemi, Ocomma,
	Otilde, Ocolon, Oat, Odot, Oellipsis, Olt, Ogt, Ole, Oge, Oeq, One, Oseq,
	Osne, Oadd, Osub, Omul, Odiv, Omod, Opow, Oinc, Odec, Oshl, Oshr, Oushr,
	Oand, Oor, Oxor, Onot, Oandand, Ooror, Onullish, Oquest, Ooptchain, Oarrow,
	Oassign, Oaddeq, Osubeq, Omuleq, Odiveq, Omodeq, Opoweq, Oshleq, Oshreq,
	Oushreq, Oandeq, Ooreq, Oxoreq, Oandandeq, Oororeq, Onullisheq, Wawait,
	Wbreak, Wcase, Wcatch, Wclass, Wconst, Wcontinue, Wdebugger, Wdefault,
	Wdelete, Wdo, Welse, Wenum, Wexport, Wextends, Wfalse, Wfinally, Wfor,
	Wfunction, Wif, Wimport, Win, Winstanceof, Wnew, Wnull, Wreturn, Wsuper,
	Wswitch, Wthis, Wthrow, Wtrue, Wtry, Wtypeof, Wvar, Wvoid, Wwhile, Wwith,
	Wyield, Was, Wasync, Wfrom, Wget, Wlet, Wmeta, Wof, Wset, Wstatic, Wtarget,
	Wusing, Wimplements, Winterface, Wpackage, Wprivate, Wprotected, Wpublic,
	Weval, Warguments, Omax: import jslex;

include "jsparse.m";

include "jscheck.m";
	jscheck: Jscheck;

include "jsre.m";
	jsre: Jsre;

P: adt {
	l:	ref Lex;
	t:	ref Tok;	# the current token
	prevend:	int;	# where the previous token ended
	ismod:	int;
	strict:	int;
	gen:	int;		# in a generator's body or parameters: yield is an operator
	async:	int;		# in an async function's: await is
	infunc:	int;		# return is allowed
	inparams:	int;	# in parameters: yield and await expressions are not
	yieldat, awaitat:	int;	# the first yield or await expression since the mark, or -1
	toplevelawait:	int;	# module top level: await is an operator
	inclassfield:	int;
	instaticblock:	int;
	sawstrict:	int;	# the last directive prologue had "use strict"
	# lazy functions
	lazy:	int;		# nested functions' bodies are let go
	fdepth:	int;		# functions being parsed
	fkinds:	list of int;	# theirs, innermost first: 1 an arrow
	lroot:	int;		# the fdepth of the function whose body will be let go, or 0
	lnames:	list of string;	# the names its body mentions
	leval:	int;		# it has a direct eval: not let go
	tab:	ref Lazytab;	# the functions let go in this source (Lazytab)
	lheads:	list of list of string;	# lnames as each function inside the root began
	lspec:	list of int;	# what of Sthis... escapes each function, innermost first
	skimok:	int;		# a lazy root's body is passed over unparsed (skim)
	nskim:	int;		# how many were
	chk:	ref Lazyfn;	# what passing over the root's body found, to compare with its parse (skimmode 2)
	pk:	ref Tok;	# the token peek() read at pkat, which ends at pkend
	pkat, pkend:	int;
	depth:	int;	# statements, expressions and unary operators being parsed, nested
};

# How deeply a source's statements, expressions and unary operators may
# nest.  Each level costs the parser (and the compiler after it) Dis
# stack, from the emulator's main pool, which every program shares: a
# page of 100,000 '(' took all of it (V8 stops such a page too, with a
# RangeError).
Maxdepth: con 4000;

deeper(p: ref P)
{
	if(++p.depth > Maxdepth)
		fail(p, p.t.pos, "too deeply nested");
}

init()
{
	sys = load Sys Sys->PATH;
	jslex = load Jslex Jslex->PATH;
	jslex->init();
	mkprectab();
	ring = array[Nring] of ref Tok;
	for(i := 0; i < Nring; i++)
		ring[i] = ref Tok(Tpunct, 0, 0, nil, 0.0, nil, 0, 0, 0, 0, 0, nil, Onone);
}

# The tokens next() and peek() read are not made anew: a name or a
# punctuator is put in the next of these in turn (Lex.nextin), so the
# token a function takes from p.t is good until Nring - 1 more have
# been read, and no longer.  What is wanted of a token after more of
# the source has been parsed is taken from it first (its pos, its s).
# The parser needs a token for two more at most (a shorthand property's
# name, made the current token again after the token past it was read):
# with Nring 3 it makes the trees it makes with every token new, for
# every script tried (jsp -H).  The tokens read ahead with the lexer's
# own next() are new ones.
Nring: con 8;
ring: array of ref Tok;
ringi := 0;

parse(src: string, ismod, strict: int): (ref Node, string)
{
	return parseeval0(src, ismod, strict, 0, nil, 0);
}

parseeval(src: string, strict, ctx: int, privnames: list of string): (ref Node, string)
{
	return parseeval0(src, 0, strict, ctx, privnames, 1);
}

parseeval0(src: string, ismod, strict, ctx: int, privnames: list of string, iseval: int): (ref Node, string)
{
	return parse1(src, ismod, strict, ctx, privnames, iseval, skimmode);
}

parse1(src: string, ismod, strict, ctx: int, privnames: list of string, iseval, skimok: int): (ref Node, string)
{
	if(sys == nil)
		init();
	if(sp != 0)
		stkreset();
	p := ref P(Lex.new(src, ismod), nil, 0, ismod, strict || ismod, 0, 0, 0, 0, -1, -1, ismod, 0, 0, 0,
		!iseval && len src >= lazymin, 0, nil, 0, nil, 0, nil, nil, nil, skimok, 0, nil, nil, 0, 0, 0);
	if(p.lazy) {
		if(pretab != nil && skimok == 1 && pretab.src == src)
			p.tab = pretab;
		else
			p.tab = ref Lazytab(src, array[1021] of list of ref Lazyfn);
	}
	pretab = nil;
	lasttab = p.tab;
	{
		if(iseval && (ctx & Efield))
			p.inclassfield = 1;
		next(p);
		body := stmtlist(p, 1, 1);
		if(p.t.kind != Teof)
			fail(p, p.t.pos, "unexpected " + desc(p.t));
		prog := ref Node.Program(0, len src, body, ismod, p.strict);
		if(jscheck == nil) {
			m := load Jscheck Jscheck->PATH;
			if(m == nil)
				return (nil, sys->sprint("cannot load %s: %r", Jscheck->PATH));
			m->init();
			jscheck = m;
		}
		(at, msg) := jscheck->checkeval(prog, ctx, privnames);
		if(msg != nil)
			return (nil, where(src, at) + ": " + msg);
		return (prog, nil);
	} exception e {
	"parse:*" =>
		# with bodies passed over, the error may be of the passing
		# over (a body's end mistaken): the parse that passes over
		# none says
		if(p.nskim > 0)
			return parse1(src, ismod, strict, ctx, privnames, iseval, 0);
		return (nil, e[6:]);
	}
}

# ---- lazy functions ----
#
# In a large source, a function nested in another is parsed whole (so
# that its errors are found) but its tree is let go: what is kept is
# where its body begins and the names the body mentions, which the
# compiler takes to be captured from around it.  The body is parsed
# again when the function is first called.

lazymin := 16 * 1024;	# (measured: a 429 KB bundle compiles in 219 ms, not 496; a 212 KB one in 68 ms, not 180)

setlazy(n: int)
{
	lazymin = n;
}

# A function at the top of a source written (function () {...})() or
# !function () {...}() is called as soon as it is made (most bundles
# are one such): to pass over its body and then parse it would be to
# read it twice.  It is parsed where it is, and the functions in it are
# the lazy ones.  A guess: where it is wrong the cost is that second
# reading, or a body parsed that is not called.  A parenthesis that
# follows a comma, a colon or an open bracket is an argument, a
# property's value or an element, and is not taken for a call:
# __d("name", [...], (function (a, b) {...}), 98), a loader's module,
# is called when something requires it, and most never are (a site
# that sends 6.9 million characters of them had them all parsed and
# compiled).
calledatonce(src: string, at: int): int
{
	i := prevchar(src, at - 1);
	if(i < 0)
		return 0;
	if(src[i] == '!')
		return 1;
	if(src[i] != '(')
		return 0;
	i = prevchar(src, i - 1);
	return i < 0 || (c := src[i]) != ',' && c != ':' && c != '[';
}

# the last character at or before i that is not blank or in a /* */
# comment that ends there (-1: none)
prevchar(src: string, i: int): int
{
	for(; i >= 0; i--) {
		c := src[i];
		if(c == ' ' || c == '\t' || c == '\n' || c == '\r')
			continue;
		if(c == '/' && i >= 3 && src[i-1] == '*') {
			for(j := i - 2; j >= 1; j--)
				if(src[j] == '*' && src[j-1] == '/')
					break;
			if(j >= 1) {
				i = j - 1;
				continue;
			}
		}
		return i;
	}
	return -1;
}

# a function's body begins (the function, at)
lazyenter(p: ref P, arrow, at: int)
{
	p.fdepth++;
	p.fkinds = arrow :: p.fkinds;
	p.lspec = 0 :: p.lspec;
	if(p.lazy && p.lroot == 0 && (p.fdepth >= 2 || !calledatonce(p.l.src, at))) {
		p.lroot = p.fdepth;
		p.lnames = nil;
		p.leval = 0;
	}
	if(p.lroot != 0)
		p.lheads = p.lnames :: p.lheads;
}

# Sthis... used here: it escapes each function out from the innermost
# while they are arrows (a non-arrow function has its own)
lazyspecial(p: ref P, bit: int)
{
	fk := p.fkinds;
	r: list of int;
	l := p.lspec;
	for(; l != nil && fk != nil && hd fk; l = tl l) {
		r = (hd l | bit) :: r;
		fk = tl fk;
	}
	for(; r != nil; r = tl r)
		l = hd r :: l;
	p.lspec = l;
}

# A function's body ended at end: what it lets a later parse pass over.
# Kept for the lazy root's own functions alone: the parse of the root's
# body (when it is called) passes over them, and the parse of each of
# theirs keeps theirs; a body is parsed twice at most, not once for each
# function around it, and the names kept are each function's once.
lazyrecord(p: ref P, bodypos, end, expr: int)
{
	if(p.tab == nil || p.lroot == 0 || p.lheads == nil || p.fdepth != p.lroot + 1)
		return;
	head := hd p.lheads;
	names: list of string;
	for(l := p.lnames; l != head && l != nil; l = tl l) {
		s := hd l;
		if(s == "eval")
			return;	# (its body is kept, not let go: parsed again)
		if(s[0] == '%')
			continue;	# (%this...: the specials say so)
		names = s :: names;
	}
	e := ref Lazyfn(bodypos, end, dedup(names), hd p.lspec, p.strict, p.sawstrict, expr, 0);
	h := bodypos % len p.tab.t;
	p.tab.t[h] = e :: p.tab.t[h];
}

# Passing over a body unparsed.  The body of a lazy root is let go as
# soon as it is parsed, and parsed again when the function is called:
# its first parse was for its end, the names in it, and its errors.
# The lexer finds the first two from the characters (Lex.skim); the
# errors are then found when the function is called (as the checker's
# always were, for a lazy body), or never.  Where the lexer is not
# sure, and where the body has a direct eval, the body is parsed and
# kept, and it is the functions in it that are lazy.
# 0: none passed over; 1: passed over; 2: parsed all the same, and
# what the lexer found compared with what the parse did (skimbad
# counts those that differ, and each is printed).
skimmode := 1;
nskimmed := 0;
nskimrefused := 0;
nskimbad := 0;
nskimchars := 0;

setskim(mode: int)
{
	skimmode = mode;
}

skimstats(): (int, int, int, int)
{
	return (nskimmed, nskimrefused, nskimbad, nskimchars);
}

skim(p: ref P, bodypos: int): ref Lazyfn
{
	if(!p.skimok || p.lroot == 0 || p.lroot != p.fdepth)
		return nil;
	k := p.l.skim(bodypos);
	if(k == nil) {
		nskimrefused++;
		if(p.skimok == 1) {
			# parsed where it is, and kept: it is no root, and
			# the functions in it are lazy in their turn (one
			# eval in a bundle's outer function is not every
			# function in it parsed)
			p.lroot = 0;
			p.lnames = nil;
			if(p.lheads != nil)
				p.lheads = tl p.lheads;
		}
		return nil;
	}
	nskimmed++;
	nskimchars += k.end - bodypos;
	names := k.names;
	if(!k.uniq)
		names = dedup(names);
	e := ref Lazyfn(bodypos, k.end, names, k.specials, p.strict || k.sawstrict, k.sawstrict, 0, 1);
	if(p.skimok == 2) {
		p.chk = e;
		return nil;
	}
	p.nskim++;
	# kept: a later parse of this source that meets the function as
	# this one did (lazyfound) does not read its body again
	if(p.tab != nil) {
		h := bodypos % len p.tab.t;
		p.tab.t[h] = e :: p.tab.t[h];
	}
	return e;
}

# the root's body has been parsed, to end: is that what passing over it found?
skimcheck(p: ref P, bodypos, end: int)
{
	e := p.chk;
	if(e == nil || e.bodypos != bodypos || p.lroot != p.fdepth)
		return;
	p.chk = nil;
	bad: string;
	if(e.end != end)
		bad = sys->sprint("ends at %d, not %d", e.end, end);
	else if(e.sawstrict != p.sawstrict)
		bad = sys->sprint("use strict %d, not %d", e.sawstrict, p.sawstrict);
	else if(p.leval)
		bad = "eval not seen";
	else if(p.lspec != nil && (hd p.lspec & ~e.specials) != 0)
		bad = sys->sprint("specials %d, not %d", e.specials, hd p.lspec);
	else {
		for(l := p.lnames; l != nil && bad == nil; l = tl l) {
			s := hd l;
			if(len s > 0 && s[0] == '%' || jslex->reserved(s))
				continue;	# (this..., which the specials say; a key that is no name, as in let {default: a} = b)
			for(m := e.names; m != nil; m = tl m)
				if(hd m == s)
					break;
			if(m == nil)
				bad = "name " + s + " not seen";
		}
	}
	if(bad != nil) {
		nskimbad++;
		sys->print("skim: %s: body at %d: %s\n", where(p.l.src, bodypos), bodypos, bad);
	}
}

lazyfound(p: ref P, bodypos: int): ref Lazyfn
{
	if(p.tab == nil || p.lroot == 0)
		return nil;
	for(l := p.tab.t[bodypos % len p.tab.t]; l != nil; l = tl l)
		if((e := hd l).bodypos == bodypos) {
			if(e.skimmed) {
				# what the lexer found, good where the lexer would be asked again (skim)
				if(p.skimok != 1 || p.lroot != p.fdepth)
					continue;
				p.nskim++;
			}
			return e;
		}
	return nil;
}

# pass over a body e records: its names and what it takes from around
# it are noted as if it had been parsed, and the lexer goes on after it
lazyskip(p: ref P, e: ref Lazyfn)
{
	# (the root's own names are its record's: lazyfn; they are noted
	# for the root when the body passed over is of a function inside it)
	inroot := p.lroot != 0 && p.fdepth > p.lroot;
	if(inroot)
		for(l := e.names; l != nil; l = tl l)
			lazyname(p, hd l);
	if(e.specials != 0) {
		lazyspecial(p, e.specials);
		if(inroot && lazyouter(p)) {
			if(e.specials & Sthis)
				lazyname(p, "%this");
			if(e.specials & Sarguments)
				lazyname(p, "%arguments");
			if(e.specials & Ssuper)
				lazyname(p, "%super");
			if(e.specials & Snewtarget)
				lazyname(p, "%newtarget");
		}
	}
	p.strict = e.strict;
	p.sawstrict = e.sawstrict;
	p.t.end = e.end;	# (the token next() takes for the previous one's end)
	p.l.pos = e.end;
	next(p);
}

lazyleave(p: ref P, f: ref Node.Func)
{
	if(p.lroot != 0 && p.lheads != nil)
		p.lheads = tl p.lheads;
	if(p.lspec != nil)
		p.lspec = tl p.lspec;
	if(p.lroot != 0 && p.lroot == p.fdepth) {
		p.lroot = 0;
		if(!p.leval && !(f.flags & Flazy)) {
			# (not one whose body was passed over: lazyfn has made it lazy)
			f.free = dedup(p.lnames);
			f.body = nil;
			f.flags |= Flazy;
		}
		p.lnames = nil;
	}
	p.fdepth--;
	if(p.fkinds != nil)
		p.fkinds = tl p.fkinds;
}

lazyname(p: ref P, s: string)
{
	if(p.lroot == 0)
		return;
	p.lnames = s :: p.lnames;
}

# this, super, new.target or arguments here belong to the functions
# around the lazy root: every function from the innermost out to the
# root is an arrow
lazyouter(p: ref P): int
{
	if(p.lroot == 0)
		return 0;
	l := p.fkinds;
	for(d := p.fdepth; d >= p.lroot && l != nil; d--) {
		if(!hd l)
			return 0;
		l = tl l;
	}
	return 1;
}

dedup(l: list of string): list of string
{
	# most functions name a few: compared with what is kept, with no
	# table made and cleared for each (it was a seventh of parsing
	# TypeScript's compiler)
	n := 0;
	for(t := l; t != nil && n <= Dedupsmall; t = tl t)
		n++;
	r: list of string;
	if(n <= Dedupsmall) {
		for(; l != nil; l = tl l) {
			s := hd l;
			for(m := r; m != nil; m = tl m)
				if(hd m == s)
					break;
			if(m == nil)
				r = s :: r;
		}
		return r;
	}
	tab := array[211] of list of string;
	for(; l != nil; l = tl l) {
		s := hd l;
		h := 0;
		for(i := 0; i < len s; i++)
			h = (h * 31 + s[i]) & 16r7FFFFFF;
		b := h % len tab;
		for(m := tab[b]; m != nil; m = tl m)
			if(hd m == s)
				break;
		if(m == nil) {
			tab[b] = s :: tab[b];
			r = s :: r;
		}
	}
	return r;
}

Dedupsmall: con 16;

lasttab: ref Lazytab;
pretab: ref Lazytab;

usetab(tab: ref Lazytab)
{
	pretab = tab;
}

lazytab(): ref Lazytab
{
	return lasttab;
}

parsebody(src: string, pos, flags, ismod: int, tab: ref Lazytab): (array of ref Node, string)
{
	return parsebody1(src, pos, flags, ismod, tab, skimmode);
}

parsebody1(src: string, pos, flags, ismod: int, tab: ref Lazytab, skimok: int): (array of ref Node, string)
{
	if(sys == nil)
		init();
	if(sp != 0)
		stkreset();
	strict := (flags & Fstrict) != 0;
	if(tab != nil && tab.src != src)
		tab = nil;	# (another source's: of no use here)
	p := ref P(Lex.new(src, ismod), nil, 0, ismod, strict || ismod, 0, 0, 1, 0, -1, -1, 0, 0, 0, 0,
		len src >= lazymin, 1, (flags & Farrow) :: nil, 0, nil, 0, tab, nil, 0 :: nil, skimok, 0, nil, nil, 0, 0, 0);
	p.gen = flags & Fgen;
	p.async = flags & Fasync;
	p.l.pos = pos;
	{
		next(p);
		body: array of ref Node;
		if(flags & Fexpr) {
			bpos := p.t.pos;
			e := assign(p, 0);
			body = array[1] of ref Node;
			body[0] = ref Node.Return(bpos, p.prevend, e);
		} else {
			expectop(p, Olbrace);
			body = stmtlist(p, 0, 1);
			expectop(p, Orbrace);
		}
		return (body, nil);
	} exception e {
	"parse:*" =>
		if(p.nskim > 0)
			return parsebody1(src, pos, flags, ismod, tab, 0);
		return (nil, e[6:]);
	}
}

# ---- errors ----

fail(p: ref P, at: int, msg: string)
{
	raise "parse:" + where(p.l.src, at) + ": " + msg;
}

where(s: string, at: int): string
{
	line := 1;
	col := 1;
	for(i := 0; i < at && i < len s; i++)
		if(s[i] == '\n') {
			line++;
			col = 1;
		} else
			col++;
	return sys->sprint("%d:%d", line, col);
}

desc(t: ref Tok): string
{
	case t.kind {
	Teof => return "end of input";
	Tident => return "'" + t.s + "'";
	Tpunct => return "'" + t.s + "'";
	Tnum or Tbigint => return "number";
	Tstr => return "string";
	Ttemplate => return "template";
	Tregex => return "regular expression";
	Tprivate => return "#" + t.s;
	}
	return "token";
}

# ---- tokens ----

next(p: ref P)
{
	if(p.t != nil)
		p.prevend = p.t.end;
	if(p.pk != nil && p.pkat == p.l.pos) {
		# the token peek() read from here
		p.t = p.pk;
		p.l.pos = p.pkend;
		p.pk = nil;
		return;
	}
	p.pk = nil;
	if(++ringi == Nring)
		ringi = 0;
	p.t = p.l.nextin(0, ring[ringi]);
	if(p.l.err != nil)
		fail(p, p.l.errpos, p.l.err);
}

# The token after the current one, without moving.  It is kept: the
# next() from the same place takes it, and it is not read twice (an
# expression that begins with a name peeks, to see an arrow function).
peek(p: ref P): ref Tok
{
	save := p.l.pos;
	if(p.pk != nil && p.pkat == save)
		return p.pk;
	if(++ringi == Nring)
		ringi = 0;
	t := p.l.nextin(0, ring[ringi]);
	if(p.l.err != nil) {
		p.l.pos = save;
		p.l.err = nil;
		p.pk = nil;
		return ref Tok(Teof, save, save, nil, 0.0, nil, 0, 0, 0, 0, 0, nil, Onone);
	}
	p.pk = t;
	p.pkat = save;
	p.pkend = p.l.pos;
	p.l.pos = save;
	return t;
}

is(p: ref P, s: string): int
{
	return p.t.kind == Tpunct && p.t.s == s;
}

# an unescaped word: a keyword or contextual keyword
iskw(p: ref P, w: string): int
{
	return p.t.kind == Tident && !p.t.esc && p.t.s == w;
}

# the current token is the punctuator or the unescaped word op (Olparen..., Wawait...)
eatop(p: ref P, op: int): int
{
	if(p.t.op == op) {
		next(p);
		return 1;
	}
	return 0;
}

expectop(p: ref P, op: int)
{
	if(p.t.op != op)
		fail(p, p.t.pos, "expected '" + jslex->opname[op] + "', found " + desc(p.t));
	next(p);
}

eat(p: ref P, s: string): int
{
	if(is(p, s)) {
		next(p);
		return 1;
	}
	return 0;
}

eatkw(p: ref P, w: string): int
{
	if(iskw(p, w)) {
		next(p);
		return 1;
	}
	return 0;
}

expect(p: ref P, s: string)
{
	if(!eat(p, s))
		fail(p, p.t.pos, "expected '" + s + "', found " + desc(p.t));
}

expectkw(p: ref P, w: string)
{
	if(!eatkw(p, w))
		fail(p, p.t.pos, "expected '" + w + "', found " + desc(p.t));
}

# a statement's end: a ; or where one may be inserted (§12.10)
semi(p: ref P)
{
	if(eatop(p, Osemi))
		return;
	if(p.t.op == Orbrace || p.t.kind == Teof || p.t.nlb)
		return;
	fail(p, p.t.pos, "expected ';', found " + desc(p.t));
}

# ---- names ----

strictreserved(s: string): int
{
	case s {
	"implements" or "interface" or "let" or "package" or "private" or "protected" or "public" or "static" or "yield" =>
		return 1;
	}
	return 0;
}

# whether the current token may be an identifier here (not consuming)
isidentok(p: ref P): int
{
	t := p.t;
	if(t.kind != Tident)
		return 0;
	if(t.op == Onone && !t.esc)
		return 1;	# (no word that is reserved anywhere)
	s := t.s;
	case s {
	"yield" =>
		return !p.gen && !p.strict;
	"await" =>
		return !p.async && !p.ismod && !p.instaticblock;
	"let" or "static" or "implements" or "interface" or "package" or "private" or "protected" or "public" =>
		return !p.strict;
	}
	return !jslex->reserved(s);
}

# an identifier, checked for where it is; binding: it names a binding
ident(p: ref P, binding: int): ref Node
{
	t := p.t;
	if(t.kind != Tident)
		fail(p, t.pos, "expected an identifier, found " + desc(t));
	s := t.s;
	if(t.op == Onone && !t.esc) {
		# the usual name: no word that is reserved anywhere, eval or arguments
		next(p);
		if(p.lroot)
			p.lnames = s :: p.lnames;
		return ref Node.Ident(t.pos, t.end, s);
	}
	if(jslex->reserved(s) && s != "yield" && s != "await")
		fail(p, t.pos, sys->sprint("'%s' is reserved", s));
	if(s == "yield" && (p.gen || p.strict))
		fail(p, t.pos, "'yield' is reserved here");
	if(s == "await" && (p.async || p.ismod || p.instaticblock))
		fail(p, t.pos, "'await' is reserved here");
	if(s == "await" && p.inparams && p.async)
		fail(p, t.pos, "'await' in async parameters");
	if(p.strict && strictreserved(s))
		fail(p, t.pos, sys->sprint("'%s' is reserved in strict code", s));
	if(binding && p.strict && (s == "eval" || s == "arguments"))
		fail(p, t.pos, sys->sprint("cannot bind '%s' in strict code", s));
	if(p.inclassfield && s == "arguments")
		fail(p, t.pos, "'arguments' in a class field");
	next(p);
	if(p.lroot) {
		lazyname(p, s);
		if(s == "arguments")
			lazyspecial(p, Sarguments);
		if(s == "arguments" && lazyouter(p))
			lazyname(p, "%arguments");
	}
	return ref Node.Ident(t.pos, t.end, s);
}

# a property name: any identifier name, a string, a number, [computed] or #private
# (key, computed)
propname(p: ref P, privok: int): (ref Node, int)
{
	t := p.t;
	case t.kind {
	Tident =>
		next(p);
		lazyname(p, t.s);	# (a shorthand property is a reference)
		return (ref Node.Ident(t.pos, t.end, t.s), 0);
	Tstr =>
		next(p);
		if(p.strict && t.esc)
			fail(p, t.pos, "octal escape in strict code");
		return (ref Node.Str(t.pos, t.end, t.s), 0);
	Tnum =>
		next(p);
		if(p.strict && t.octal)
			fail(p, t.pos, "octal literal in strict code");
		return (ref Node.Num(t.pos, t.end, t.n), 0);
	Tbigint =>
		next(p);
		return (ref Node.BigInt(t.pos, t.end, t.s), 0);
	Tprivate =>
		if(!privok)
			fail(p, t.pos, "private name outside a class");
		next(p);
		lazyname(p, "#" + t.s);
		return (ref Node.Private(t.pos, t.end, t.s), 0);
	Tpunct =>
		if(t.s == "[") {
			next(p);
			e := assign(p, 0);
			expectop(p, Orbrack);
			return (e, 1);
		}
	}
	fail(p, t.pos, "expected a property name, found " + desc(t));
	return (nil, 0);
}

# ---- statements ----

# statements to the end of a block (or the input); dirs: a directive prologue may begin it
stmtlist(p: ref P, top: int, dirs: int): array of ref Node
{
	base := sp;
	prologue := dirs;
	usestrict := 0;
	while(p.t.kind != Teof && p.t.op != Orbrace) {
		if(prologue) {
			if(p.t.kind == Tstr) {
				st := p.t;
				s := stmtitem(p, top);
				pick x := s {
				Expr =>
					pick e := x.e {
					Str =>
						if(e.pos == st.pos && e.end == st.end) {
							raw := p.l.src[st.pos+1:st.end-1];
							x.directive = raw;
							if(raw == "use strict") {
								usestrict = 1;
								if(!p.strict)
									checkoctals(p, base);
								p.strict = 1;
							}
							push(s);
							continue;
						}
					}
				}
				prologue = 0;
				push(s);
				continue;
			}
			prologue = 0;
		}
		push(stmtitem(p, top));
	}
	if(dirs)
		p.sawstrict = usestrict;
	return take(base);
}

# the strings of a directive prologue before "use strict" are strict too:
# an octal escape in one of them is an error (§12.9.4.1)
checkoctals(p: ref P, base: int)
{
	src := p.l.src;
	for(i := base; i < sp; i++)
		pick x := stk[i] {
		Expr =>
			if(x.directive != nil) {
				lx := Lex.new(src[x.e.pos:x.e.end], 0);
				t := lx.next(0);
				if(t.kind == Tstr && t.esc)
					fail(p, x.e.pos, "octal escape in strict code");
			}
		}
}

# a statement or declaration
stmtitem(p: ref P, top: int): ref Node
{
	t := p.t;
	if(t.kind == Tident && !t.esc) {
		case t.s {
		"function" =>
			return function(p, 1, 0, t.pos);
		"class" =>
			return class(p, 1);
		"const" =>
			return vardecl(p, Kconst, 1);
		"let" =>
			if(letdecl(p))
				return vardecl(p, Klet, 1);
		"async" =>
			n := peek(p);
			if(n.kind == Tident && !n.esc && n.s == "function" && !n.nlb) {
				next(p);
				return function(p, 1, 1, t.pos);
			}
		"import" =>
			n := peek(p);
			if(!(n.kind == Tpunct && (n.s == "(" || n.s == "."))) {
				if(!p.ismod || top != 1)
					fail(p, t.pos, "import declaration outside a module's top level");
				return importdecl(p);
			}
		"export" =>
			if(!p.ismod || top != 1)
				fail(p, t.pos, "export declaration outside a module's top level");
			return exportdecl(p);
		"using" =>
			if(usingstart(p, 0)) {
				usingplace(p, top, t.pos);
				return vardecl(p, Kusing, 1);
			}
		"await" =>
			if(awaitusingstart(p, 0)) {
				usingplace(p, top, t.pos);
				pos := t.pos;
				next(p);
				d := vardecl(p, Kawaitusing, 1);
				d.pos = pos;
				return d;
			}
		}
	}
	return stmt(p, 1);
}

# whether using here begins a declaration: using x, on one line;
# forhead: in a for's head, where using of is the name using
usingstart(p: ref P, forhead: int): int
{
	n := peek(p);
	if(n.kind != Tident || n.nlb)
		return 0;
	if(!n.esc && (n.s == "in" || n.s == "instanceof"))
		return 0;
	if(forhead && !n.esc && n.s == "of") {
		# for (using of = e;;) declares of; for (using of e) iterates e
		save := p.l.pos;
		p.l.next(0);
		n2 := p.l.next(0);
		p.l.pos = save;
		p.l.err = nil;
		return n2.kind == Tpunct && (n2.s == "=" || n2.s == ";" || n2.s == ",");
	}
	return 1;
}

# whether await here begins await using x, on one line, where await is an operator
awaitusingstart(p: ref P, nil: int): int
{
	if(!p.async && !p.toplevelawait)
		return 0;
	save := p.l.pos;
	n1 := p.l.next(0);
	n2 := p.l.next(0);
	p.l.pos = save;
	if(p.l.err != nil) {
		p.l.err = nil;
		return 0;
	}
	if(n1.kind != Tident || n1.esc || n1.s != "using" || n1.nlb)
		return 0;
	if(n2.kind != Tident || n2.nlb)
		return 0;
	if(!n2.esc && (n2.s == "in" || n2.s == "instanceof"))
		return 0;
	return 1;
}

# using declarations are not at a script's top level, nor directly in a case
usingplace(p: ref P, top, at: int)
{
	if(top == 1 && !p.ismod)
		fail(p, at, "using declaration at a script's top level");
	if(top == 2)
		fail(p, at, "using declaration in a case clause");
}

# whether a let here begins a declaration (else it is an identifier)
letdecl(p: ref P): int
{
	n := peek(p);
	if(n.kind == Tpunct && (n.s == "[" || n.s == "{"))
		return 1;
	if(n.kind == Tident) {
		if(n.nlb && (n.s == "in" || n.s == "instanceof" || n.s == "of"))
			return 0;
		if(!n.esc && (n.s == "in" || n.s == "instanceof"))
			return 0;
		return 1;
	}
	return 0;
}

# a statement (not a declaration); labelled: the body of a label, where
# a function declaration is allowed in sloppy code
stmt(p: ref P, labelled: int): ref Node
{
	deeper(p);
	r := stmt1(p, labelled);
	p.depth--;
	return r;
}

stmt1(p: ref P, labelled: int): ref Node
{
	t := p.t;
	pos := t.pos;
	tkind := t.kind;
	if(t.kind == Tpunct) {
		case t.s {
		"{" =>
			return block(p);
		";" =>
			next(p);
			return ref Node.Empty(pos, p.prevend);
		}
	}
	if(t.kind == Tident && !t.esc) {
		case t.s {
		"var" =>
			return vardecl(p, Kvar, 1);
		"if" =>
			next(p);
			expectop(p, Olparen);
			test := expr(p, 0);
			expectop(p, Orparen);
			cons := substmt(p);
			els: ref Node;
			if(eatop(p, Welse))
				els = substmt(p);
			return ref Node.If(pos, p.prevend, test, cons, els);
		"for" =>
			return forstmt(p);
		"while" =>
			next(p);
			expectop(p, Olparen);
			test := expr(p, 0);
			expectop(p, Orparen);
			body := stmt(p, 0);
			return ref Node.While(pos, p.prevend, test, body);
		"do" =>
			next(p);
			body := stmt(p, 0);
			expectop(p, Wwhile);
			expectop(p, Olparen);
			test := expr(p, 0);
			expectop(p, Orparen);
			eatop(p, Osemi);	# (always inserted after do-while, §12.10.1)
			return ref Node.DoWhile(pos, p.prevend, body, test);
		"continue" or "break" =>
			isbreak := t.op == Wbreak;
			next(p);
			label: string;
			if(p.t.kind == Tident && !p.t.nlb && !(p.t.op == Wyield && p.gen) && !(p.t.op == Wawait && (p.async || p.ismod))) {
				label = p.t.s;
				ident(p, 0);
			}
			semi(p);
			if(isbreak)
				return ref Node.Break(pos, p.prevend, label);
			return ref Node.Continue(pos, p.prevend, label);
		"return" =>
			if(!p.infunc)
				fail(p, pos, "return outside a function");
			next(p);
			arg: ref Node;
			if(p.t.op != Osemi && p.t.op != Orbrace && p.t.kind != Teof && !p.t.nlb)
				arg = expr(p, 0);
			semi(p);
			return ref Node.Return(pos, p.prevend, arg);
		"with" =>
			if(p.strict)
				fail(p, pos, "with in strict code");
			next(p);
			expectop(p, Olparen);
			obj := expr(p, 0);
			expectop(p, Orparen);
			body := stmt(p, 0);
			return ref Node.With(pos, p.prevend, obj, body);
		"switch" =>
			return switchstmt(p);
		"throw" =>
			next(p);
			if(p.t.nlb)
				fail(p, p.t.pos, "line break after throw");
			arg := expr(p, 0);
			semi(p);
			return ref Node.Throw(pos, p.prevend, arg);
		"try" =>
			return trystmt(p);
		"debugger" =>
			next(p);
			semi(p);
			return ref Node.Debugger(pos, p.prevend);
		"function" =>
			if(!labelled || p.strict)
				fail(p, pos, "function declaration in statement position");
			n := peek(p);
			if(n.kind == Tpunct && n.s == "*")
				fail(p, pos, "labelled generator declaration");
			return function(p, 1, 0, pos);
		"class" or "const" =>
			fail(p, pos, "declaration in statement position");
		"let" =>
			n := peek(p);
			if(n.kind == Tpunct && n.s == "[")
				fail(p, pos, "let [ cannot begin a statement");
		"async" =>
			n := peek(p);
			if(n.kind == Tident && !n.esc && n.s == "function" && !n.nlb)
				fail(p, pos, "async function declaration in statement position");
		"import" =>
			n := peek(p);
			if(!(n.kind == Tpunct && (n.s == "(" || n.s == ".")))
				fail(p, pos, "import declaration in statement position");
		"export" =>
			fail(p, pos, "export declaration in statement position");
		}
	}
	# an expression statement, or a labelled statement
	if(p.t.op == Olbrace || p.t.op == Wfunction || p.t.op == Wclass)
		fail(p, pos, "unexpected " + desc(t));
	e := expr(p, 0);
	pick id := e {
	Ident =>
		if(p.t.op == Ocolon && e.end == p.prevend && tkind == Tident) {
			next(p);
			body := stmt(p, labelled);
			return ref Node.Labeled(pos, p.prevend, id.name, body);
		}
	}
	semi(p);
	return ref Node.Expr(pos, p.prevend, e, nil);
}

# the body of if, else, while, for, with: a statement; in sloppy code an
# if may have a function declaration (Annex B.3.3)
substmt(p: ref P): ref Node
{
	if(p.t.op == Wfunction && !p.strict) {
		n := peek(p);
		if(!(n.kind == Tpunct && n.s == "*"))
			return function(p, 1, 0, p.t.pos);
	}
	return stmt(p, 0);
}

block(p: ref P): ref Node
{
	pos := p.t.pos;
	expectop(p, Olbrace);
	body := stmtlist(p, 0, 0);
	expectop(p, Orbrace);
	return ref Node.Block(pos, p.prevend, body);
}

# var, let or const and its declarators; full: the whole statement (with its ;)
vardecl(p: ref P, kind: int, full: int): ref Node
{
	pos := p.t.pos;
	next(p);
	decls := vardecls(p, kind, 0, full);
	if(full)
		semi(p);
	return ref Node.Var(pos, p.prevend, kind, decls);
}

vardecls(p: ref P, kind: int, noin: int, needinit: int): array of ref Node
{
	base := sp;
	for(;;) {
		pos := p.t.pos;
		id := bindingtarget(p);
		pick x := id {
		Ident =>
			if(kind != Kvar && x.name == "let")
				fail(p, pos, "let cannot name a lexical binding");
		* =>
			if(kind == Kusing || kind == Kawaitusing)
				fail(p, pos, "a using declaration binds names, not patterns");
		}
		init: ref Node;
		if(eatop(p, Oassign))
			init = assign(p, noin);
		else if(needinit) {
			if(kind != Kvar && kind != Klet)
				fail(p, p.t.pos, "declaration without an initialiser");
			pick x := id {
			Ident =>
				;
			* =>
				fail(p, p.t.pos, "destructuring declaration without an initialiser");
			}
		}
		push(ref Node.Decl(pos, p.prevend, id, init));
		if(!eatop(p, Ocomma))
			break;
	}
	return take(base);
}

# a binding name or pattern
bindingtarget(p: ref P): ref Node
{
	if(p.t.op == Olbrack || p.t.op == Olbrace) {
		pos := p.t.pos;
		e := primary(p);
		return topattern(p, e, 1, pos);
	}
	return ident(p, 1);
}

forstmt(p: ref P): ref Node
{
	pos := p.t.pos;
	next(p);
	await := 0;
	if(p.t.op == Wawait) {
		if(!p.async && !p.toplevelawait)
			fail(p, p.t.pos, "for await outside an async function");
		next(p);
		await = 1;
	}
	expectop(p, Olparen);
	init: ref Node;
	if(p.t.op == Osemi) {
		if(await)
			fail(p, p.t.pos, "for await needs of");
	} else {
		ipos := p.t.pos;
		kind := -1;
		if(p.t.op == Wvar)
			kind = Kvar;
		else if(p.t.op == Wconst)
			kind = Kconst;
		else if(p.t.op == Wlet) {
			n := peek(p);
			if(n.kind == Tpunct && (n.s == "[" || n.s == "{") || n.kind == Tident && !(n.s == "in" && !n.esc) && !(n.s == "of" && !n.esc))
				kind = Klet;
		} else if(p.t.op == Wusing && usingstart(p, 1))
			kind = Kusing;
		else if(p.t.op == Wawait && awaitusingstart(p, 1)) {
			kind = Kawaitusing;
			next(p);
		}
		if(kind >= 0) {
			next(p);
			decls := vardecls(p, kind, 1, 0);
			init = ref Node.Var(ipos, p.prevend, kind, decls);
			if(p.t.op == Wof || p.t.op == Win) {
				isof := p.t.op == Wof;
				if(len decls != 1)
					fail(p, ipos, "for-in/of with more than one binding");
				if(!isof && (kind == Kusing || kind == Kawaitusing))
					fail(p, ipos, "for-in with a using declaration");
				if(declinit(decls[0]) != nil) {
					# Annex B.3.5: for (var x = e in o) in sloppy code
					if(isof || p.strict || kind != Kvar || !simpleident(decls[0]))
						fail(p, ipos, "for-in/of binding with an initialiser");
				}
				return forinof(p, pos, init, isof, await);
			}
			if(await)
				fail(p, p.t.pos, "for await needs of");
			for(i := 0; i < len decls; i++)
				if(declinit(decls[i]) == nil) {
					if(kind != Kvar && kind != Klet)
						fail(p, decls[i].pos, "declaration without an initialiser");
					pick x := decls[i] {
					Decl =>
						pick y := x.id {
						Ident =>
							;
						* =>
							fail(p, decls[i].pos, "destructuring declaration without an initialiser");
						}
					}
				}
		} else {
			startsasync := p.t.op == Wasync;
			startslet := p.t.op == Wlet;
			e := expr(p, 1);
			if(p.t.op == Wof || p.t.op == Win) {
				isof := p.t.op == Wof;
				if(isof && startslet)
					fail(p, ipos, "for (let of ...)");
				if(isof && startsasync && !await) {
					pick x := e {
					Ident =>
						if(x.name == "async")
							fail(p, ipos, "for (async of ...)");
					}
				}
				target := toassigntarget(p, e, ipos);
				return forinof(p, pos, target, isof, await);
			}
			if(await)
				fail(p, p.t.pos, "for await needs of");
			init = e;
		}
	}
	expectop(p, Osemi);
	test: ref Node;
	if(p.t.op != Osemi)
		test = expr(p, 0);
	expectop(p, Osemi);
	update: ref Node;
	if(p.t.op != Orparen)
		update = expr(p, 0);
	expectop(p, Orparen);
	body := stmt(p, 0);
	return ref Node.For(pos, p.prevend, init, test, update, body);
}

declinit(d: ref Node): ref Node
{
	pick x := d {
	Decl =>
		return x.init;
	}
	return nil;
}

simpleident(d: ref Node): int
{
	pick x := d {
	Decl =>
		pick y := x.id {
		Ident =>
			return 1;
		}
	}
	return 0;
}

forinof(p: ref P, pos: int, left: ref Node, isof, await: int): ref Node
{
	next(p);
	right: ref Node;
	if(isof)
		right = assign(p, 0);
	else
		right = expr(p, 0);
	expectop(p, Orparen);
	body := stmt(p, 0);
	if(isof)
		return ref Node.ForOf(pos, p.prevend, left, right, body, await);
	return ref Node.ForIn(pos, p.prevend, left, right, body);
}

switchstmt(p: ref P): ref Node
{
	pos := p.t.pos;
	next(p);
	expectop(p, Olparen);
	disc := expr(p, 0);
	expectop(p, Orparen);
	expectop(p, Olbrace);
	cases: list of ref Node;
	seendefault := 0;
	while(!eatop(p, Orbrace)) {
		cpos := p.t.pos;
		test: ref Node;
		if(eatop(p, Wcase))
			test = expr(p, 0);
		else if(eatop(p, Wdefault)) {
			if(seendefault)
				fail(p, cpos, "two defaults in a switch");
			seendefault = 1;
		} else
			fail(p, p.t.pos, "expected case or default, found " + desc(p.t));
		expectop(p, Ocolon);
		body: list of ref Node;
		while(p.t.op != Wcase && p.t.op != Wdefault && p.t.op != Orbrace && p.t.kind != Teof)
			body = stmtitem(p, 2) :: body;
		cases = ref Node.Case(cpos, p.prevend, test, rev(body)) :: cases;
	}
	return ref Node.Switch(pos, p.prevend, disc, rev(cases));
}

trystmt(p: ref P): ref Node
{
	pos := p.t.pos;
	next(p);
	blk := block(p);
	param, handler, final: ref Node;
	if(eatop(p, Wcatch)) {
		if(eatop(p, Olparen)) {
			param = bindingtarget(p);
			expectop(p, Orparen);
		}
		handler = block(p);
	}
	if(eatop(p, Wfinally))
		final = block(p);
	if(handler == nil && final == nil)
		fail(p, p.t.pos, "try without catch or finally");
	return ref Node.Try(pos, p.prevend, blk, param, handler, final);
}

# ---- functions ----

# function [*] [name] (params) { body }; at is where it began (async before it)
function(p: ref P, decl, async, at: int): ref Node
{
	next(p);	# function
	gen := eatop(p, Omul);
	id: ref Node;
	if(p.t.kind == Tident && p.t.op != Olparen) {
		# a declaration's name is bound in the enclosing scope, under
		# its rules; an expression's in its own, under the function's
		og := p.gen;
		oa := p.async;
		osb := p.instaticblock;
		if(!decl) {
			p.gen = gen;
			p.async = async;
			p.instaticblock = 0;
		}
		id = ident(p, 1);
		p.gen = og;
		p.async = oa;
		p.instaticblock = osb;
	} else if(decl)
		fail(p, p.t.pos, "function declaration without a name");
	flags := 0;
	if(gen)
		flags |= Fgen;
	if(async)
		flags |= Fasync;
	if(decl)
		flags |= Fdecl;
	return funcrest(p, at, id, flags);
}

# (params) { body }, in the function's own context
funcrest(p: ref P, at: int, id: ref Node, flags: int): ref Node
{
	saved := *p;
	p.gen = flags & Fgen;
	p.async = flags & Fasync;
	p.infunc = 1;
	p.toplevelawait = 0;
	p.inclassfield = 0;
	p.instaticblock = 0;
	(params, simple) := formals(p);
	p.inparams = 0;	# its body is not, though it be in a default value itself
	if(simple)
		flags |= Fsimple;
	bodypos := p.t.pos;
	lazyenter(p, 0, at);
	body: array of ref Node;
	skipped: ref Lazyfn;
	if(p.t.op == Olbrace && ((skipped = lazyfound(p, bodypos)) != nil || (skipped = skim(p, bodypos)) != nil))
		lazyskip(p, skipped);
	else {
		expectop(p, Olbrace);
		body = stmtlist(p, 0, 1);
		expectop(p, Orbrace);
		if(p.chk != nil)
			skimcheck(p, bodypos, p.prevend);
		lazyrecord(p, bodypos, p.prevend, 0);
	}
	if(p.strict) {
		flags |= Fstrict;
		if(p.sawstrict && !simple)
			fail(p, at, "\"use strict\" in a function with non-simple parameters");
		strictparams(p, id, params);
	}
	if(p.strict || !simple || flags & (Fmethod | Farrow))
		dupparams(p, params);
	end := p.prevend;
	restore(p, saved);
	f := ref Node.Func(at, end, id, params, body, flags, bodypos, nil);
	if(skipped != nil)
		lazyfn(f, skipped, p.fdepth > p.lroot || p.fkinds != nil && hd p.fkinds);
	lazyleave(p, f);
	return f;
}

# A function whose body was passed over: lazy, as a lazy root is.
# outer: this, arguments, super and new.target in it may be those of
# the functions around it (it is an arrow, or is not the root: the
# root's are its own if it is no arrow).  The record's names are each
# there once, and none begins with %.
lazyfn(f: ref Node.Func, e: ref Lazyfn, outer: int)
{
	names := e.names;
	if(outer) {
		if(e.specials & Sthis)
			names = "%this" :: names;
		if(e.specials & Sarguments)
			names = "%arguments" :: names;
		if(e.specials & Ssuper)
			names = "%super" :: names;
		if(e.specials & Snewtarget)
			names = "%newtarget" :: names;
	}
	f.free = names;
	f.body = nil;
	f.flags |= Flazy;
}

# the context of an enclosing function, back (keeping the lexer's place)
restore(p: ref P, saved: P)
{
	p.strict = saved.strict;
	p.gen = saved.gen;
	p.async = saved.async;
	p.infunc = saved.infunc;
	p.inparams = saved.inparams;
	p.toplevelawait = saved.toplevelawait;
	p.inclassfield = saved.inclassfield;
	p.instaticblock = saved.instaticblock;
}

# (a, b = 1, [c], ...d): (params, whether all are plain names)
formals(p: ref P): (array of ref Node, int)
{
	expectop(p, Olparen);
	op := p.inparams;
	p.inparams = 1;
	base := sp;
	simple := 1;
	while(p.t.op != Orparen) {
		pos := p.t.pos;
		if(eatop(p, Oellipsis)) {
			arg := bindingtarget(p);
			push(ref Node.Rest(pos, p.prevend, arg));
			simple = 0;
			if(p.t.op != Orparen)
				fail(p, p.t.pos, "a rest parameter must be last");
			break;
		}
		t := bindingtarget(p);
		pick x := t {
		Ident =>
			;
		* =>
			simple = 0;
		}
		if(eatop(p, Oassign)) {
			d := assign(p, 0);
			t = ref Node.AssignPat(pos, p.prevend, t, d);
			simple = 0;
		}
		push(t);
		if(!eatop(p, Ocomma))
			break;
	}
	expectop(p, Orparen);
	p.inparams = op;
	return (take(base), simple);
}

# in strict code no parameter or function name is eval or arguments, or a strict reserved word
strictparams(p: ref P, id: ref Node, params: array of ref Node)
{
	if(id != nil)
		pick x := id {
		Ident =>
			strictname(p, x.name, x.pos);
		}
	for(l := boundnames(params, nil); l != nil; l = tl l)
		strictname(p, (hd l).t0, (hd l).t1);
}

strictname(p: ref P, s: string, at: int)
{
	if(s == "eval" || s == "arguments")
		fail(p, at, sys->sprint("cannot bind '%s' in strict code", s));
	if(strictreserved(s))
		fail(p, at, sys->sprint("'%s' is reserved in strict code", s));
}

dupparams(p: ref P, params: array of ref Node)
{
	names := boundnames(params, nil);
	for(l := names; l != nil; l = tl l)
		for(m := tl l; m != nil; m = tl m)
			if((hd l).t0 == (hd m).t0)
				fail(p, (hd l).t1, sys->sprint("duplicate parameter '%s'", (hd l).t0));
}

# the names a pattern binds, with where
boundnames(a: array of ref Node, acc: list of (string, int)): list of (string, int)
{
	for(i := 0; i < len a; i++)
		acc = bound(a[i], acc);
	return acc;
}

bound(n: ref Node, acc: list of (string, int)): list of (string, int)
{
	if(n == nil)
		return acc;
	pick x := n {
	Ident =>
		return (x.name, x.pos) :: acc;
	AssignPat =>
		return bound(x.target, acc);
	Rest =>
		return bound(x.arg, acc);
	ArrayPat =>
		return boundnames(x.elems, acc);
	ObjectPat =>
		for(i := 0; i < len x.props; i++) {
			pick pr := x.props[i] {
			Prop =>
				acc = bound(pr.value, acc);
			Rest =>
				acc = bound(pr.arg, acc);
			}
		}
		return acc;
	}
	return acc;
}

# an arrow function from its parameters' cover (already parsed) to its body
arrow(p: ref P, at: int, params: array of ref Node, async, noin: int): ref Node
{
	if(p.t.nlb)
		fail(p, p.t.pos, "line break before =>");
	expectop(p, Oarrow);
	saved := *p;
	p.async = async;
	p.gen = 0;
	p.infunc = 1;
	p.inparams = 0;
	p.toplevelawait = 0;
	p.instaticblock = 0;
	simple := 1;
	for(i := 0; i < len params; i++)
		pick x := params[i] {
		Ident =>
			;
		* =>
			simple = 0;
		}
	flags := Farrow;
	if(async)
		flags |= Fasync;
	if(simple)
		flags |= Fsimple;
	body: array of ref Node;
	bodypos := p.t.pos;
	lazyenter(p, 1, at);
	skipped := lazyfound(p, bodypos);
	if(skipped == nil && p.t.op == Olbrace)
		skipped = skim(p, bodypos);
	if(skipped != nil) {
		lazyskip(p, skipped);
		if(skipped.expr)
			flags |= Fexpr;
	} else if(p.t.op == Olbrace) {
		next(p);
		body = stmtlist(p, 0, 1);
		expectop(p, Orbrace);
		if(p.chk != nil)
			skimcheck(p, bodypos, p.prevend);
		lazyrecord(p, bodypos, p.prevend, 0);
	} else {
		bpos := p.t.pos;
		e := assign(p, noin);
		body = array[1] of ref Node;
		body[0] = ref Node.Return(bpos, p.prevend, e);
		flags |= Fexpr;
		p.sawstrict = 0;
		lazyrecord(p, bodypos, p.prevend, 1);
	}
	if(p.strict) {
		flags |= Fstrict;
		if(p.sawstrict && !simple)
			fail(p, at, "\"use strict\" in a function with non-simple parameters");
		strictparams(p, nil, params);
	}
	dupparams(p, params);
	end := p.prevend;
	restore(p, saved);
	f := ref Node.Func(at, end, nil, params, body, flags, bodypos, nil);
	if(skipped != nil)
		lazyfn(f, skipped, p.fdepth > p.lroot || p.fkinds != nil && hd p.fkinds);
	lazyleave(p, f);
	return f;
}

# ---- classes ----

class(p: ref P, decl: int): ref Node
{
	pos := p.t.pos;
	next(p);
	outerstrict := p.strict;
	p.strict = 1;	# all of a class is strict, its name too
	id: ref Node;
	if(p.t.kind == Tident && p.t.op != Wextends && p.t.op != Olbrace)
		id = ident(p, 1);
	else if(decl)
		fail(p, p.t.pos, "class declaration without a name");
	super: ref Node;
	if(eatop(p, Wextends))
		super = lhs(p);
	expectop(p, Olbrace);
	members: list of ref Node;
	seenctor := 0;
	while(!eatop(p, Orbrace)) {
		if(eatop(p, Osemi))
			continue;
		m := member(p);
		pick x := m {
		Method =>
			if(x.kind == Pctor) {
				if(seenctor)
					fail(p, m.pos, "two constructors in a class");
				seenctor = 1;
			}
		}
		members = m :: members;
	}
	p.strict = outerstrict;
	return ref Node.Class(pos, p.prevend, id, super, rev(members), decl);
}

member(p: ref P): ref Node
{
	pos := p.t.pos;
	static := 0;
	if(p.t.op == Wstatic) {
		n := peek(p);
		if(!(n.kind == Tpunct && (n.s == "(" || n.s == "=" || n.s == ";" || n.s == "}")) && !(n.nlb && !(n.kind == Tpunct && (n.s == "[" || n.s == "{" || n.s == "*")) && n.kind != Tident && n.kind != Tstr && n.kind != Tnum && n.kind != Tprivate)) {
			next(p);
			static = 1;
			if(p.t.op == Olbrace) {
				# static { ... }: a block run when the class is made
				saved := *p;
				p.instaticblock = 1;
				p.async = 0;
				p.gen = 0;
				p.infunc = 0;
				p.inclassfield = 1;
				blk := block(p);
				restore(p, saved);
				return ref Node.Method(pos, p.prevend, nil, blk, Pblock, 0, 1);
			}
		}
	}
	kind := Pmethod;
	async := 0;
	gen := 0;
	# a method's source text begins at async, * or get and set (after
	# static), as V8's toString gives it; it began at the name
	mpos := p.t.pos;
	if(p.t.op == Wasync) {
		n := peek(p);
		if(!(n.kind == Tpunct && (n.s == "(" || n.s == "=" || n.s == ";" || n.s == "}")) && !n.nlb) {
			next(p);
			async = 1;
		}
	}
	if(eatop(p, Omul))
		gen = 1;
	if(!async && !gen && (p.t.op == Wget || p.t.op == Wset)) {
		n := peek(p);
		if(!(n.kind == Tpunct && (n.s == "(" || n.s == "=" || n.s == ";" || n.s == "}" || n.s == "*" && n.nlb))) {
			if(p.t.s == "get")
				kind = Pget;
			else
				kind = Pset;
			next(p);
		}
	}
	kpos := p.t.pos;
	(key, computed) := propname(p, 1);
	keyname := "";
	if(!computed)
		pick k := key {
		Ident => keyname = k.name;
		Str => keyname = k.s;
		}
	isprivate := 0;
	pick k := key {
	Private =>
		isprivate = 1;
		if(k.name == "constructor")
			fail(p, kpos, "#constructor");
	}
	if(p.t.op == Olparen) {
		if(!static && !computed && !isprivate && keyname == "constructor") {
			if(kind != Pmethod || async || gen)
				fail(p, kpos, "constructor that is a getter, setter, generator or async");
			kind = Pctor;
		}
		if(static && !computed && keyname == "prototype")
			fail(p, kpos, "static method named prototype");
		flags := Fmethod;
		if(gen)
			flags |= Fgen;
		if(async)
			flags |= Fasync;
		f := funcrest(p, mpos, nil, flags);
		accessorparams(p, kind, f, kpos);
		return ref Node.Method(pos, p.prevend, key, f, kind, computed, static);
	}
	# a field
	if(kind != Pmethod || async || gen)
		fail(p, p.t.pos, "expected '(' in a method");
	if(!computed && !isprivate && (keyname == "constructor" || static && keyname == "prototype"))
		fail(p, kpos, "field named " + keyname);
	init: ref Node;
	if(eatop(p, Oassign)) {
		saved := *p;
		p.inclassfield = 1;
		p.async = 0;
		p.gen = 0;
		p.infunc = 0;
		p.toplevelawait = 0;
		init = assign(p, 0);
		restore(p, saved);
	}
	semi(p);
	return ref Node.Method(pos, p.prevend, key, init, Pfield, computed, static);
}

# a getter has no parameters, a setter exactly one (not a rest)
accessorparams(p: ref P, kind: int, f: ref Node, at: int)
{
	pick x := f {
	Func =>
		if(kind == Pget && len x.params != 0)
			fail(p, at, "getter with parameters");
		if(kind == Pset) {
			if(len x.params != 1)
				fail(p, at, "setter without exactly one parameter");
			pick r := x.params[0] {
			Rest =>
				fail(p, at, "setter with a rest parameter");
			}
		}
	}
}

# ---- modules ----

modname(p: ref P): string
{
	t := p.t;
	if(t.kind == Tstr) {
		next(p);
		if(!wellformed(t.s))
			fail(p, t.pos, "module export name is not well-formed Unicode");
		return t.s;
	}
	if(t.kind != Tident)
		fail(p, t.pos, "expected a name, found " + desc(t));
	next(p);
	return t.s;
}

# no lone surrogates
wellformed(s: string): int
{
	for(i := 0; i < len s; i++)
		if(s[i] >= 16rD800 && s[i] <= 16rDFFF)
			return 0;
	return 1;
}

fromclause(p: ref P): string
{
	expectop(p, Wfrom);
	t := p.t;
	if(t.kind != Tstr)
		fail(p, t.pos, "expected a module specifier");
	next(p);
	withclause(p);
	return t.s;
}

# with { type: "json" }: import attributes
withclause(p: ref P)
{
	if(p.t.op != Wwith || p.t.nlb && 0)
		return;
	next(p);
	expectop(p, Olbrace);
	keys: list of string;
	while(!eatop(p, Orbrace)) {
		k: string;
		if(p.t.kind == Tstr || p.t.kind == Tident) {
			k = p.t.s;
			next(p);
		} else
			fail(p, p.t.pos, "expected an attribute key");
		for(l := keys; l != nil; l = tl l)
			if(hd l == k)
				fail(p, p.t.pos, "duplicate import attribute " + k);
		keys = k :: keys;
		expectop(p, Ocolon);
		if(p.t.kind != Tstr)
			fail(p, p.t.pos, "an import attribute's value is a string");
		next(p);
		if(!eatop(p, Ocomma)) {
			expectop(p, Orbrace);
			break;
		}
	}
}

importdecl(p: ref P): ref Node
{
	pos := p.t.pos;
	next(p);
	specs: list of ref Node;
	if(p.t.kind == Tstr) {
		src := p.t.s;
		next(p);
		withclause(p);
		semi(p);
		return ref Node.Import(pos, p.prevend, nil, src);
	}
	if(p.t.kind == Tident && p.t.op != Olbrace && p.t.op != Omul) {
		spos := p.t.pos;
		id := ident(p, 1);
		pick x := id {
		Ident =>
			specs = ref Node.ImportSpec(spos, p.prevend, Idefault, "default", x.name) :: specs;
		}
		if(!eatop(p, Ocomma)) {
			src := fromclause(p);
			semi(p);
			return ref Node.Import(pos, p.prevend, rev(specs), src);
		}
	}
	if(p.t.op == Omul) {
		spos := p.t.pos;
		next(p);
		expectop(p, Was);
		id := ident(p, 1);
		pick x := id {
		Ident =>
			specs = ref Node.ImportSpec(spos, p.prevend, Inamespace, "*", x.name) :: specs;
		}
	} else if(eatop(p, Olbrace)) {
		while(!eatop(p, Orbrace)) {
			spos := p.t.pos;
			isstr := p.t.kind == Tstr;
			wordpos := p.t.pos;
			word := p.t;
			imported := modname(p);
			local := imported;
			if(eatop(p, Was)) {
				id := ident(p, 1);
				pick x := id {
				Ident =>
					local = x.name;
				}
			} else {
				if(isstr)
					fail(p, wordpos, "a string import name needs as");
				# the name binds as written: it must be a valid binding identifier
				if(jslex->reserved(word.s) || strictreserved(word.s) || word.s == "eval" || word.s == "arguments" || word.s == "await")
					fail(p, wordpos, sys->sprint("cannot import '%s' as a binding", word.s));
			}
			specs = ref Node.ImportSpec(spos, p.prevend, Inamed, imported, local) :: specs;
			if(!eatop(p, Ocomma)) {
				expectop(p, Orbrace);
				break;
			}
		}
	} else
		fail(p, p.t.pos, "unexpected " + desc(p.t) + " in import");
	src := fromclause(p);
	semi(p);
	return ref Node.Import(pos, p.prevend, rev(specs), src);
}

exportdecl(p: ref P): ref Node
{
	pos := p.t.pos;
	next(p);
	if(eatop(p, Wdefault)) {
		d: ref Node;
		t := p.t;
		if(p.t.op == Wfunction)
			d = functionmaybeanon(p, 0, t.pos);
		else if(p.t.op == Wclass)
			d = classmaybeanon(p);
		else if(p.t.op == Wasync && (n := peek(p)).kind == Tident && !n.esc && n.s == "function" && !n.nlb) {
			next(p);
			d = functionmaybeanon(p, 1, t.pos);
		} else {
			d = assign(p, 0);
			semi(p);
		}
		return ref Node.Export(pos, p.prevend, d, nil, nil, 1, 0, nil);
	}
	if(eatop(p, Omul)) {
		as: string;
		if(eatop(p, Was))
			as = modname(p);
		src := fromclause(p);
		semi(p);
		return ref Node.Export(pos, p.prevend, nil, nil, src, 0, 1, as);
	}
	if(eatop(p, Olbrace)) {
		specs: list of ref Node;
		locals: list of (int, int, string);	# (where, is a string, local), to check if there is no from
		while(!eatop(p, Orbrace)) {
			spos := p.t.pos;
			isstr := p.t.kind == Tstr;
			word := p.t.s;
			local := modname(p);
			exported := local;
			if(eatop(p, Was))
				exported = modname(p);
			locals = (spos, isstr, word) :: locals;
			specs = ref Node.ExportSpec(spos, p.prevend, local, exported) :: specs;
			if(!eatop(p, Ocomma)) {
				expectop(p, Orbrace);
				break;
			}
		}
		src: string;
		if(p.t.op == Wfrom)
			src = fromclause(p);
		else
			for(l := locals; l != nil; l = tl l) {
				(at, isstr, w) := hd l;
				if(isstr)
					fail(p, at, "export of a string name without from");
				if(jslex->reserved(w) || strictreserved(w))
					fail(p, at, sys->sprint("cannot export '%s' without from", w));
			}
		semi(p);
		return ref Node.Export(pos, p.prevend, nil, rev(specs), src, 0, 0, nil);
	}
	d: ref Node;
	t := p.t;
	if(p.t.op == Wvar)
		d = vardecl(p, Kvar, 1);
	else if(p.t.op == Wlet)
		d = vardecl(p, Klet, 1);
	else if(p.t.op == Wconst)
		d = vardecl(p, Kconst, 1);
	else if(p.t.op == Wfunction)
		d = function(p, 1, 0, t.pos);
	else if(p.t.op == Wclass)
		d = class(p, 1);
	else if(p.t.op == Wasync) {
		next(p);
		if(p.t.op != Wfunction || p.t.nlb)
			fail(p, p.t.pos, "expected function after async");
		d = function(p, 1, 1, t.pos);
	} else
		fail(p, p.t.pos, "unexpected " + desc(p.t) + " after export");
	return ref Node.Export(pos, p.prevend, d, nil, nil, 0, 0, nil);
}

# export default function [name]: a declaration that may lack a name
functionmaybeanon(p: ref P, async, at: int): ref Node
{
	n := peek(p);
	gen := n.kind == Tpunct && n.s == "*";
	named := n.kind == Tident;
	if(gen) {
		save := p.l.pos;
		lx := p.l;
		lx.next(0);
		n2 := lx.next(0);
		lx.pos = save;
		named = n2.kind == Tident;
	}
	if(named)
		return function(p, 1, async, at);
	f := function(p, 0, async, at);
	pick x := f {
	Func =>
		x.flags |= Fdecl;
	}
	return f;
}

classmaybeanon(p: ref P): ref Node
{
	n := peek(p);
	if(n.kind == Tident && !(n.s == "extends" && !n.esc))
		return class(p, 1);
	c := class(p, 0);
	pick x := c {
	Class =>
		x.decl = 1;
	}
	return c;
}

# ---- expressions ----

# a comma expression; noin: no `in` operator (a for header's init)
expr(p: ref P, noin: int): ref Node
{
	pos := p.t.pos;
	e := assign(p, noin);
	if(p.t.op != Ocomma)
		return e;
	base := sp;
	push(e);
	while(eatop(p, Ocomma))
		push(assign(p, noin));
	return ref Node.Seq(pos, p.prevend, take(base));
}

isassignop(s: string): int
{
	case s {
	"=" or "+=" or "-=" or "*=" or "/=" or "%=" or "**=" or "<<=" or ">>=" or ">>>=" or "&=" or "|=" or "^=" or "&&=" or "||=" or "??=" =>
		return 1;
	}
	return 0;
}

assign(p: ref P, noin: int): ref Node
{
	deeper(p);
	r := assign1(p, noin);
	p.depth--;
	return r;
}

assign1(p: ref P, noin: int): ref Node
{
	t := p.t;
	pos := t.pos;
	if(p.t.op == Wyield && p.gen) {
		if(p.inparams)
			fail(p, pos, "yield in parameters");
		return yieldexpr(p, noin);
	}
	# x => ..., async x => ..., async (...) => ...
	if(t.kind == Tident && p.t.op != Olparen) {
		n := peek(p);
		if(n.op == Oarrow && (!t.esc || isidentok(p))) {
			if(isidentok(p) || t.s == "await" || t.s == "yield") {
				id := ident(p, 1);
				return arrow(p, pos, array[] of {id}, 0, noin);
			}
		}
		if(t.op == Wasync && !n.nlb && n.kind == Tident) {
			save := p.l.pos;
			p.l.next(0);
			n2 := p.l.next(0);
			p.l.pos = save;
			if(n2.op == Oarrow) {
				next(p);	# async
				oa := p.async;
				p.async = 1;
				p.inparams = 1;
				id := ident(p, 1);
				p.inparams = 0;
				p.async = oa;
				return arrow(p, pos, array[] of {id}, 1, noin);
			}
		}
	}
	oy := p.yieldat;
	oaw := p.awaitat;
	p.yieldat = -1;
	p.awaitat = -1;
	e := cond(p, noin);
	if(p.t.op == Oarrow) {
		# the parameters of an arrow function, from their cover
		pick c := e {
		Paren =>
			;
		Call =>
			;
		* =>
			fail(p, p.t.pos, "unexpected =>");
		}
		(params, async) := arrowparams(p, e);
		if(p.yieldat >= 0)
			fail(p, p.yieldat, "yield in arrow parameters");
		if(p.awaitat >= 0)
			fail(p, p.awaitat, "await in arrow parameters");
		p.yieldat = oy;
		p.awaitat = oaw;
		return arrow(p, pos, params, async, noin);
	}
	if(p.yieldat < 0)
		p.yieldat = oy;
	if(p.awaitat < 0)
		p.awaitat = oaw;
	o := p.t.op;
	if(o >= Oassign && o <= Onullisheq) {	# (the assignment operators' codes are together)
		op := p.t.s;
		target: ref Node;
		if(o == Oassign)
			target = toassigntarget(p, e, pos);
		else {
			target = e;
			if(!simpletarget(p, e, o == Oandandeq || o == Oororeq || o == Onullisheq))
				fail(p, pos, "invalid assignment target");
		}
		next(p);
		v := assign(p, noin);
		return ref Node.Assign(pos, p.prevend, op, target, v);
	}
	return e;
}

yieldexpr(p: ref P, noin: int): ref Node
{
	pos := p.t.pos;
	next(p);
	if(p.yieldat < 0)
		p.yieldat = pos;
	delegate := 0;
	arg: ref Node;
	if(!p.t.nlb) {
		if(eatop(p, Omul)) {
			delegate = 1;
			arg = assign(p, noin);
		} else if(!(p.t.op == Orparen || p.t.op == Orbrack || p.t.op == Orbrace || p.t.op == Ocomma || p.t.op == Osemi || p.t.op == Ocolon || p.t.kind == Teof || p.t.op == Win && noin) && startsexpr(p))
			arg = assign(p, noin);
	}
	return ref Node.Yield(pos, p.prevend, arg, delegate);
}

# whether the current token can begin an expression (after yield)
startsexpr(p: ref P): int
{
	t := p.t;
	case t.kind {
	Tpunct =>
		case t.s {
		"(" or "[" or "{" or "+" or "-" or "!" or "~" or "++" or "--" or "/" or "/=" or "..." or "#" or "<" =>
			return 1;
		}
		return 0;
	Tident =>
		return !(t.s == "in" || t.s == "of" || t.s == "instanceof") || t.esc;
	}
	return 1;
}

cond(p: ref P, noin: int): ref Node
{
	pos := p.t.pos;
	e := binary(p, 0, noin);
	if(!eatop(p, Oquest))
		return e;
	cons := assign(p, 0);
	expectop(p, Ocolon);
	els := assign(p, noin);
	return ref Node.Cond(pos, p.prevend, e, cons, els);
}

prec(s: string, noin: int): int
{
	case s {
	"??" => return 1;
	"||" => return 2;
	"&&" => return 3;
	"|" => return 4;
	"^" => return 5;
	"&" => return 6;
	"==" or "!=" or "===" or "!==" => return 7;
	"<" or ">" or "<=" or ">=" or "instanceof" => return 8;
	"in" =>
		if(noin)
			return 0;
		return 8;
	"<<" or ">>" or ">>>" => return 9;
	"+" or "-" => return 10;
	"*" or "/" or "%" => return 11;
	"**" => return 12;
	}
	return 0;
}

# an operator's precedence, by its code (0: not a binary operator)
prectab: array of int;

mkprectab()
{
	prectab = array[Omax + 1] of {* => 0};
	for(o := 0; o < Omax; o++)
		if(jslex->opname[o] != nil)
			prectab[o] = prec(jslex->opname[o], 0);
	# only the operators: a word's code is in the table for in and instanceof alone
	for(o = Wawait; o < Omax; o++)
		if(o != Win && o != Winstanceof)
			prectab[o] = 0;
}

binop(p: ref P): string
{
	t := p.t;
	if(t.kind == Tpunct)
		return t.s;
	if(t.kind == Tident && !t.esc && (t.s == "in" || t.s == "instanceof"))
		return t.s;
	return nil;
}

binary(p: ref P, minprec, noin: int): ref Node
{
	pos := p.t.pos;
	left: ref Node;
	if(p.t.kind == Tprivate) {
		# #x in obj: a private name only as in's left operand
		t := p.t;
		next(p);
		if(p.t.op != Win || noin)
			fail(p, t.pos, "private name outside in");
		lazyname(p, "#" + t.s);
		left = ref Node.Private(t.pos, t.end, t.s);
	} else
		left = unary(p);
	for(;;) {
		o := p.t.op;
		pr := prectab[o];
		if(pr == 0 || pr <= minprec || o == Win && noin)
			break;
		op := p.t.s;
		if(o == Opow) {
			# the left operand of ** may not be a unary expression (-a ** b)
			pick u := left {
			Unary =>
				fail(p, pos, "unary expression before **");
			Await =>
				fail(p, pos, "await expression before **");
			}
		}
		next(p);
		right: ref Node;
		if(o == Opow)
			right = binary(p, pr - 1, noin);	# right-associative
		else
			right = binary(p, pr, noin);
		if(o == Onullish || o == Ooror || o == Oandand) {
			# ?? does not mix with || or && without parentheses
			if(op == "??" && (islogical(left, "||") || islogical(left, "&&") || islogical(right, "||") || islogical(right, "&&")) ||
			   op != "??" && (islogical(left, "??") || islogical(right, "??")))
				fail(p, pos, "?? mixed with || or && without parentheses");
			left = ref Node.Logical(pos, p.prevend, op, left, right);
		} else
			left = ref Node.Binary(pos, p.prevend, op, left, right);
		if(o != Win)
			pick pv := left {
			Binary =>
				pick pl := pv.l {
				Private =>
					fail(p, pl.pos, "private name outside in");
				}
			}
	}
	pick pv := left {
	Private =>
		fail(p, pv.pos, "private name outside in");
	}
	return left;
}

islogical(n: ref Node, op: string): int
{
	pick x := n {
	Logical =>
		return x.op == op;
	}
	return 0;
}

unary(p: ref P): ref Node
{
	deeper(p);
	r := unary1(p);
	p.depth--;
	return r;
}

unary1(p: ref P): ref Node
{
	t := p.t;
	pos := t.pos;
	if(t.op == Onone)
		return postfix(p);	# (no operator, no word)
	case t.op {
	Onot or Otilde or Oadd or Osub =>
		ts := t.s;
		next(p);
		arg := unary(p);
		return ref Node.Unary(pos, p.prevend, ts, arg);
	Oinc or Odec =>
		ts := t.s;
		next(p);
		arg := unary(p);
		if(!simpletarget(p, arg, 0))
			fail(p, pos, "invalid update target");
		return ref Node.Update(pos, p.prevend, ts, 1, arg);
	}
	{
		case t.op {
		Wdelete or Wvoid or Wtypeof =>
			ts := t.s;
			next(p);
			arg := unary(p);
			darg := arg;
			for(;;) {
				pick pa := darg {
				Paren =>
					darg = pa.e;
					continue;
				}
				break;
			}
			if(ts == "delete" && p.strict)
				pick a := darg {
				Ident =>
					fail(p, pos, "delete of a name in strict code");
				}
			if(ts == "delete")
				pick a := darg {
				Member =>
					pick pr := a.prop {
					Private =>
						fail(p, pos, "delete of a private field");
					}
				Chain =>
					if(chainendsprivate(a.e))
						fail(p, pos, "delete of a private field");
				}
			return ref Node.Unary(pos, p.prevend, ts, arg);
		Wawait =>
			if(p.async || p.toplevelawait) {
				if(p.inparams)
					fail(p, pos, "await in parameters");
				if(p.instaticblock)
					fail(p, pos, "await in a class static block");
				next(p);
				if(p.awaitat < 0)
					p.awaitat = pos;
				arg := unary(p);
				return ref Node.Await(pos, p.prevend, arg);
			}
		}
	}
	e := postfix(p);
	return e;
}

chainendsprivate(n: ref Node): int
{
	pick x := n {
	Member =>
		pick pr := x.prop {
		Private =>
			return 1;
		}
	}
	return 0;
}

postfix(p: ref P): ref Node
{
	pos := p.t.pos;
	e := lhs(p);
	if((p.t.op == Oinc || p.t.op == Odec) && !p.t.nlb) {
		if(!simpletarget(p, e, 0))
			fail(p, pos, "invalid update target");
		op := p.t.s;
		next(p);
		return ref Node.Update(pos, p.prevend, op, 0, e);
	}
	return e;
}

# whether e may be assigned to by a compound assignment or update: a
# name (not eval or arguments in strict code) or a property (not in an
# optional chain).  In sloppy code a call is allowed, to fail when run
# (Annex B web compatibility), but not for logical assignment.
simpletarget(p: ref P, e: ref Node, logical: int): int
{
	pick x := e {
	Ident =>
		if(p.strict && (x.name == "eval" || x.name == "arguments"))
			return 0;
		return 1;
	Member =>
		return 1;
	Paren =>
		return simpletarget(p, x.e, logical);
	Call =>
		return !p.strict && !logical;
	}
	return 0;
}

# the left of a plain =: a name, a property or a pattern (from its literal's cover)
toassigntarget(p: ref P, e: ref Node, pos: int): ref Node
{
	if(tagof e == tagof Node.Array || tagof e == tagof Node.Object)
		return topattern(p, e, 0, pos);
	if(!simpletarget(p, e, 0))
		fail(p, pos, "invalid assignment target");
	return e;
}

# an expression cover reinterpreted as a pattern; binding: a declaration's
# or a parameter's (names only), else an assignment's (properties too)
topattern(p: ref P, e: ref Node, binding: int, pos: int): ref Node
{
	pick x := e {
	Ident =>
		if(binding) {
			if(jslex->reserved(x.name) && x.name != "yield" && x.name != "await")
				fail(p, x.pos, sys->sprint("'%s' is reserved", x.name));
			if(p.strict && (x.name == "eval" || x.name == "arguments"))
				fail(p, x.pos, sys->sprint("cannot bind '%s' in strict code", x.name));
		} else if(p.strict && (x.name == "eval" || x.name == "arguments"))
			fail(p, x.pos, sys->sprint("cannot assign to '%s' in strict code", x.name));
		return e;
	Member =>
		if(binding)
			fail(p, x.pos, "a property cannot be bound");
		return e;
	Paren =>
		# ((a)) = 1 is fine; ([a]) = 1 and ({a}) = 1 are not; nothing is in a binding
		if(binding)
			fail(p, x.pos, "parenthesised binding");
		tg := tagof x.e;
		if(tg == tagof Node.Ident || tg == tagof Node.Member || tg == tagof Node.Paren)
			return topattern(p, x.e, 0, pos);
		fail(p, x.pos, "invalid assignment target");
	Assign =>
		if(x.op != "=")
			fail(p, x.pos, "invalid destructuring default");
		t := topattern(p, x.target, binding, pos);
		return ref Node.AssignPat(x.pos, x.end, t, x.value);
	AssignPat =>
		t := topattern(p, x.target, binding, pos);
		return ref Node.AssignPat(x.pos, x.end, t, x.dflt);
	Array =>
		el := array[len x.elems] of ref Node;
		for(i := 0; i < len x.elems; i++) {
			if(x.elems[i] == nil)
				continue;
			pick s := x.elems[i] {
			Spread =>
				if(i != len x.elems - 1 || x.end > 0 && trailingcomma(p, x.elems[i].end, x.end))
					fail(p, s.pos, "a rest element must be last");
				a := topattern(p, s.arg, binding, pos);
				pick ap := a {
				AssignPat =>
					fail(p, s.pos, "a rest element with a default");
				}
				el[i] = ref Node.Rest(s.pos, s.end, a);
				continue;
			}
			el[i] = topattern(p, x.elems[i], binding, pos);
		}
		return ref Node.ArrayPat(x.pos, x.end, el);
	Object =>
		pr := array[len x.props] of ref Node;
		for(i := 0; i < len x.props; i++) {
			pick q := x.props[i] {
			Prop =>
				if(q.kind != Pinit)
					fail(p, q.pos, "a method in a pattern");
				v := topattern(p, q.value, binding, pos);
				pr[i] = ref Node.Prop(q.pos, q.end, q.key, v, Pinit, q.computed, q.shorthand);
			Spread =>
				if(i != len x.props - 1 || trailingcomma(p, q.end, x.end))
					fail(p, q.pos, "a rest property must be last");
				a := topattern(p, q.arg, binding, pos);
				if(tagof a != tagof Node.Ident && tagof a != tagof Node.Member)
					fail(p, q.pos, "a rest property must be a name");
				pr[i] = ref Node.Rest(q.pos, q.end, a);
			}
		}
		return ref Node.ObjectPat(x.pos, x.end, pr);
	ArrayPat =>
		return e;
	ObjectPat =>
		return e;
	}
	fail(p, e.pos, "invalid destructuring target");
	return nil;
}

# whether a comma follows from in the source before end (a trailing comma after a spread)
trailingcomma(p: ref P, from, end: int): int
{
	s := p.l.src;
	lx := Lex.new(s, p.ismod);
	lx.pos = from;
	t := lx.next(0);
	return t.kind == Tpunct && t.s == "," && t.end <= end;
}

# an arrow's parameters from its cover: (a, b) parsed as a Paren, or async(a, b) as a Call
arrowparams(p: ref P, e: ref Node): (array of ref Node, int)
{
	async := 0;
	items: array of ref Node;
	pick x := e {
	Paren =>
		if(x.e == nil)
			items = array[0] of ref Node;
		else
			pick s := x.e {
			Seq =>
				items = s.exprs;
			* =>
				items = array[] of {x.e};
			}
	Call =>
		pick c := x.callee {
		Ident =>
			if(c.name != "async" || x.optional || p.l.src[c.pos:c.end] != "async")
				fail(p, e.pos, "unexpected =>");
			for(k := c.end; k < x.end && p.l.src[k] != '('; k++)
				if(jslex->islt(p.l.src[k]))
					fail(p, k, "line break after async");
			if(len x.args > 0 && tagof x.args[len x.args - 1] == tagof Node.Spread && trailingcomma(p, x.args[len x.args - 1].end, x.end))
				fail(p, x.args[len x.args - 1].pos, "a rest parameter must be last");
		* =>
			fail(p, e.pos, "unexpected =>");
		}
		async = 1;
		items = x.args;
	}
	params := array[len items] of ref Node;
	os := p.async;
	if(async)
		p.async = 1;
	for(i := 0; i < len items; i++) {
		pick s := items[i] {
		Spread =>
			if(i != len items - 1)
				fail(p, s.pos, "a rest parameter must be last");
			params[i] = ref Node.Rest(s.pos, s.end, topattern(p, s.arg, 1, s.pos));
			pick ap := params[i] {
			Rest =>
				pick aa := ap.arg {
				AssignPat =>
					fail(p, s.pos, "a rest parameter with a default");
				}
			}
			continue;
		}
		params[i] = topattern(p, items[i], 1, items[i].pos);
	}
	# a name may not be await in async arrow parameters, nor yield where it is reserved
	for(l := boundnames(params, nil); l != nil; l = tl l) {
		(nm, at) := hd l;
		if(nm == "await" && (async || p.ismod))
			fail(p, at, "'await' as a parameter");
		if(nm == "yield" && (p.strict || p.gen))
			fail(p, at, "'yield' as a parameter");
		if(p.strict && strictreserved(nm))
			fail(p, at, sys->sprint("'%s' is reserved in strict code", nm));
	}
	p.async = os;
	if(async)
		for(i = 0; i < len items; i++)
			noawait(p, items[i]);
	return (params, async);
}

# no await as a name in an async arrow's parameters, nor in the
# parameters of arrows within them (parsed before they were known to be async)
noawait(p: ref P, n: ref Node)
{
	if(n == nil)
		return;
	pick x := n {
	Ident =>
		if(x.name == "await")
			fail(p, x.pos, "'await' in async arrow parameters");
	Func =>
		if(x.flags & Farrow)
			for(i := 0; i < len x.params; i++)
				noawait(p, x.params[i]);
	Paren => noawait(p, x.e);
	Seq => for(i := 0; i < len x.exprs; i++) noawait(p, x.exprs[i]);
	Assign => noawait(p, x.target); noawait(p, x.value);
	AssignPat => noawait(p, x.target); noawait(p, x.dflt);
	Spread => noawait(p, x.arg);
	Rest => noawait(p, x.arg);
	Array => for(i := 0; i < len x.elems; i++) noawait(p, x.elems[i]);
	ArrayPat => for(i := 0; i < len x.elems; i++) noawait(p, x.elems[i]);
	Object => for(i := 0; i < len x.props; i++) noawait(p, x.props[i]);
	ObjectPat => for(i := 0; i < len x.props; i++) noawait(p, x.props[i]);
	Prop =>
		if(x.computed)
			noawait(p, x.key);
		noawait(p, x.value);
	Binary => noawait(p, x.l); noawait(p, x.r);
	Logical => noawait(p, x.l); noawait(p, x.r);
	Unary => noawait(p, x.arg);
	Cond => noawait(p, x.test); noawait(p, x.cons); noawait(p, x.els);
	Call => noawait(p, x.callee); for(i := 0; i < len x.args; i++) noawait(p, x.args[i]);
	Member =>
		noawait(p, x.obj);
		if(x.computed)
			noawait(p, x.prop);
	}
}

# ---- left-hand side: member, call, new, optional chains ----

lhs(p: ref P): ref Node
{
	pos := p.t.pos;
	e: ref Node;
	if(p.t.op == Wnew)
		e = newexpr(p);
	else if(p.t.op == Wsuper)
		e = superexpr(p);
	else if(p.t.op == Wimport)
		e = importexpr(p);
	else
		e = primary(p);
	return calltail(p, pos, e, 0);
}

# member accesses, calls, templates and optional chains after e; nonew:
# in new's callee, where calls stop
calltail(p: ref P, pos: int, e: ref Node, nonew: int): ref Node
{
	chain := 0;
	for(;;) {
		t := p.t;
		{
			case t.op {
			Odot =>
				next(p);
				e = ref Node.Member(pos, 0, e, dotname(p), 0, 0);
				e.end = p.prevend;
				continue;
			Ooptchain =>
				if(nonew)
					fail(p, t.pos, "optional chain in new's callee");
				next(p);
				chain = 1;
				if(p.t.op == Olparen) {
					args := arguments(p);
					e = ref Node.Call(pos, p.prevend, e, args, 1);
				} else if(eatop(p, Olbrack)) {
					prop := expr(p, 0);
					expectop(p, Orbrack);
					e = ref Node.Member(pos, p.prevend, e, prop, 1, 1);
				} else if(p.t.kind == Ttemplate)
					fail(p, p.t.pos, "template after ?.");
				else
					e = ref Node.Member(pos, 0, e, dotname(p), 0, 1);
				e.end = p.prevend;
				continue;
			Olbrack =>
				next(p);
				prop := expr(p, 0);
				expectop(p, Orbrack);
				e = ref Node.Member(pos, p.prevend, e, prop, 1, 0);
				continue;
			Olparen =>
				if(nonew)
					break;
				args := arguments(p);
				if(p.lroot != 0)
					pick id := e {
					Ident =>
						if(id.name == "eval")
							p.leval = 1;	# a direct eval: the function is kept
					}
				e = ref Node.Call(pos, p.prevend, e, args, 0);
				continue;
			}
		}
		if(t.kind == Ttemplate) {
			if(chain)
				fail(p, t.pos, "tagged template in an optional chain");
			q := template(p, 1);
			e = ref Node.Tagged(pos, p.prevend, e, q);
			continue;
		}
		break;
	}
	if(chain)
		e = ref Node.Chain(pos, p.prevend, e);
	return e;
}

# after a dot: a name or #private
dotname(p: ref P): ref Node
{
	t := p.t;
	if(t.kind == Tident) {
		next(p);
		return ref Node.Ident(t.pos, t.end, t.s);
	}
	if(t.kind == Tprivate) {
		next(p);
		lazyname(p, "#" + t.s);
		return ref Node.Private(t.pos, t.end, t.s);
	}
	fail(p, t.pos, "expected a property name after ., found " + desc(t));
	return nil;
}

arguments(p: ref P): array of ref Node
{
	expectop(p, Olparen);
	base := sp;
	while(p.t.op != Orparen) {
		pos := p.t.pos;
		if(eatop(p, Oellipsis)) {
			arg := assign(p, 0);
			push(ref Node.Spread(pos, p.prevend, arg));
		} else
			push(assign(p, 0));
		if(!eatop(p, Ocomma))
			break;
	}
	expectop(p, Orparen);
	return take(base);
}

newexpr(p: ref P): ref Node
{
	pos := p.t.pos;
	next(p);
	if(eatop(p, Odot)) {
		if(p.t.op != Wtarget)
			fail(p, p.t.pos, "expected new.target");
		next(p);
		lazyspecial(p, Snewtarget);
		if(lazyouter(p))
			lazyname(p, "%newtarget");
		return ref Node.Meta(pos, p.prevend, "new", "target");
	}
	cpos := p.t.pos;
	callee: ref Node;
	if(p.t.op == Wnew)
		callee = newexpr(p);
	else if(p.t.op == Wsuper)
		callee = superexpr(p);
	else if(p.t.op == Wimport) {
		n := peek(p);
		if(n.kind == Tpunct && n.s == "(")
			fail(p, cpos, "new import(...)");
		callee = importexpr(p);
	} else
		callee = primary(p);
	callee = calltail(p, cpos, callee, 1);
	args: array of ref Node;
	if(p.t.op == Olparen)
		args = arguments(p);
	return ref Node.New(pos, p.prevend, callee, args);
}

superexpr(p: ref P): ref Node
{
	pos := p.t.pos;
	next(p);
	if(p.t.op != Olparen && p.t.op != Odot && p.t.op != Olbrack)
		fail(p, p.t.pos, "super must be called or have a property taken");
	lazyspecial(p, Ssuper);
	if(lazyouter(p))
		lazyname(p, "%super");
	return ref Node.Super(pos, p.prevend);
}

importexpr(p: ref P): ref Node
{
	pos := p.t.pos;
	next(p);
	if(eatop(p, Odot)) {
		if(p.t.op != Wmeta)
			fail(p, p.t.pos, "expected import.meta");
		if(!p.ismod)
			fail(p, pos, "import.meta outside a module");
		next(p);
		return ref Node.Meta(pos, p.prevend, "import", "meta");
	}
	expectop(p, Olparen);
	if(p.t.op == Orparen)
		fail(p, p.t.pos, "import() needs a specifier");
	src := assign(p, 0);
	opts: ref Node;
	if(eatop(p, Ocomma) && p.t.op != Orparen) {
		opts = assign(p, 0);
		eatop(p, Ocomma);
	}
	expectop(p, Orparen);
	return ref Node.ImportCall(pos, p.prevend, src, opts);
}

# ---- primary expressions ----

primary(p: ref P): ref Node
{
	t := p.t;
	pos := t.pos;
	case t.kind {
	Tnum =>
		if(p.strict && t.octal)
			fail(p, pos, "octal literal in strict code");
		next(p);
		return ref Node.Num(pos, t.end, t.n);
	Tbigint =>
		next(p);
		return ref Node.BigInt(pos, t.end, t.s);
	Tstr =>
		if(p.strict && t.esc)
			fail(p, pos, "octal escape in strict code");
		next(p);
		return ref Node.Str(pos, t.end, t.s);
	Ttemplate =>
		return template(p, 0);
	Tprivate =>
		fail(p, pos, "unexpected private name");
	Tpunct =>
		case t.op {
		Olparen =>
			return paren(p);
		Olbrack =>
			return arrayliteral(p);
		Olbrace =>
			return objectliteral(p);
		Odiv or Odiveq =>
			# an operand is due: this / begins a regular expression
			p.l.pos = t.pos;
			r := p.l.next(1);
			if(p.l.err != nil)
				fail(p, p.l.errpos, p.l.err);
			r.nlb = t.nlb;
			p.t = r;
			# a pattern's errors are early errors
			if(jsre == nil) {
				m := load Jsre Jsre->PATH;
				if(m == nil)
					fail(p, pos, sys->sprint("cannot load %s: %r", Jsre->PATH));
				m->init();
				jsre = m;
			}
			(rf, ferr) := jsre->parseflags(r.flags);
			if(ferr == nil)
				(nil, ferr) = jsre->parse(r.s, rf);
			if(ferr != nil)
				fail(p, pos, ferr);
			next(p);
			return ref Node.Regex(pos, r.end, r.s, r.flags);
		}
	Tident =>
		if(t.op != Onone)
			case t.op {
			Wthis =>
				next(p);
				lazyspecial(p, Sthis);
				if(lazyouter(p))
					lazyname(p, "%this");
				return ref Node.This(pos, t.end);
			Wnull =>
				next(p);
				return ref Node.Null(pos, t.end);
			Wtrue or Wfalse =>
				next(p);
				return ref Node.Bool(pos, t.end, t.op == Wtrue);
			Wfunction =>
				return function(p, 0, 0, pos);
			Wclass =>
				return class(p, 0);
			Wasync =>
				n := peek(p);
				if(n.op == Wfunction && !n.nlb) {
					next(p);
					return function(p, 0, 1, pos);
				}
			Wnew =>
				return newexpr(p);
			}
		return ident(p, 0);
	}
	fail(p, pos, "unexpected " + desc(t));
	return nil;
}

# ( ... ): a parenthesised expression, or an arrow's parameters (which
# may be empty, end in a comma or have a rest)
paren(p: ref P): ref Node
{
	pos := p.t.pos;
	next(p);
	if(eatop(p, Orparen)) {
		if(p.t.op != Oarrow)
			fail(p, p.t.pos, "empty parentheses");
		return ref Node.Paren(pos, p.prevend, nil);
	}
	base := sp;
	needarrow := 0;
	epos := p.t.pos;
	for(;;) {
		spos := p.t.pos;
		if(eatop(p, Oellipsis)) {
			arg := bindingtarget(p);
			push(ref Node.Spread(spos, p.prevend, arg));
			needarrow = 1;
			break;
		}
		push(assign(p, 0));
		if(!eatop(p, Ocomma))
			break;
		if(p.t.op == Orparen) {
			needarrow = 1;	# (a, ) only as parameters
			break;
		}
	}
	expectop(p, Orparen);
	if(needarrow && p.t.op != Oarrow)
		fail(p, pos, "parameters without =>");
	items := take(base);
	e: ref Node;
	if(len items == 1 && !needarrow)
		e = items[0];
	else
		e = ref Node.Seq(epos, p.prevend - 1, items);
	return ref Node.Paren(pos, p.prevend, e);
}

arrayliteral(p: ref P): ref Node
{
	pos := p.t.pos;
	next(p);
	base := sp;
	while(p.t.op != Orbrack) {
		if(p.t.op == Ocomma) {
			next(p);
			push(nil);
			continue;
		}
		spos := p.t.pos;
		if(eatop(p, Oellipsis)) {
			arg := assign(p, 0);
			push(ref Node.Spread(spos, p.prevend, arg));
		} else
			push(assign(p, 0));
		if(p.t.op != Orbrack)
			expectop(p, Ocomma);
	}
	expectop(p, Orbrack);
	return ref Node.Array(pos, p.prevend, take(base));
}

objectliteral(p: ref P): ref Node
{
	pos := p.t.pos;
	next(p);
	base := sp;
	while(p.t.op != Orbrace) {
		push(property(p));
		if(p.t.op != Orbrace)
			expectop(p, Ocomma);
	}
	expectop(p, Orbrace);
	return ref Node.Object(pos, p.prevend, take(base));
}

property(p: ref P): ref Node
{
	pos := p.t.pos;
	if(eatop(p, Oellipsis)) {
		arg := assign(p, 0);
		return ref Node.Spread(pos, p.prevend, arg);
	}
	async := 0;
	gen := 0;
	kind := Pinit;
	if(p.t.op == Wasync) {
		n := peek(p);
		if(!(n.kind == Tpunct && (n.s == "," || n.s == ":" || n.s == "(" || n.s == "}" || n.s == "=")) && !n.nlb) {
			next(p);
			async = 1;
		}
	}
	if(eatop(p, Omul))
		gen = 1;
	if(!async && !gen && (p.t.op == Wget || p.t.op == Wset)) {
		n := peek(p);
		if(!(n.kind == Tpunct && (n.s == "," || n.s == ":" || n.s == "(" || n.s == "}" || n.s == "="))) {
			if(p.t.s == "get")
				kind = Pget;
			else
				kind = Pset;
			next(p);
		}
	}
	kt := p.t;
	ktpos := kt.pos;
	(key, computed) := propname(p, 0);
	if(p.t.op == Olparen) {
		flags := Fmethod;
		if(gen)
			flags |= Fgen;
		if(async)
			flags |= Fasync;
		f := funcrest(p, pos, nil, flags);	# its text from async, * or get and set
		accessorparams(p, kind, f, ktpos);
		k := kind;
		if(k == Pinit)
			k = Pmethod;
		return ref Node.Prop(pos, p.prevend, key, f, k, computed, 0);
	}
	if(async || gen || kind != Pinit)
		fail(p, p.t.pos, "expected '(' in a method");
	if(eatop(p, Ocolon)) {
		v := assign(p, 0);
		return ref Node.Prop(pos, p.prevend, key, v, Pinit, computed, 0);
	}
	# shorthand: a, or a = 1 (a CoverInitializedName: only in a pattern)
	if(computed || kt.kind != Tident)
		fail(p, ktpos, "expected ':' after a property name");
	p.t = kt;	# the name, as a reference this time
	p.l.pos = kt.end;
	id := ident(p, 0);
	if(eatop(p, Oassign)) {
		d := assign(p, 0);
		v := ref Node.AssignPat(id.pos, p.prevend, id, d);
		return ref Node.Prop(pos, p.prevend, key, v, Pinit, 0, 1);
	}
	return ref Node.Prop(pos, p.prevend, key, id, Pinit, 0, 1);
}

# a template; tagged: invalid escapes are allowed (their cooked value undefined)
template(p: ref P, tagged: int): ref Node
{
	pos := p.t.pos;
	quasis: list of string;
	raws: list of string;
	exprs: list of ref Node;
	bad := 0;
	for(;;) {
		t := p.t;
		if(t.kind != Ttemplate)
			fail(p, t.pos, "expected the rest of a template");
		if(t.bad) {
			if(!tagged)
				fail(p, t.pos, "invalid escape in a template");
			bad = 1;
			quasis = nil :: quasis;
		} else
			quasis = t.s :: quasis;
		raws = t.raw :: raws;
		if(t.tail) {
			next(p);
			break;
		}
		next(p);
		exprs = expr(p, 0) :: exprs;
		if(p.t.op != Orbrace)
			fail(p, p.t.pos, "expected } in a template");
		# the } continues the template
		r := p.l.template(p.t.pos);
		if(p.l.err != nil)
			fail(p, p.l.errpos, p.l.err);
		p.t = r;
	}
	return ref Node.Template(pos, p.prevend, revs(quasis), revs(raws), rev(exprs), bad);
}

# ---- lists ----

# A list being parsed is kept on a stack of the module's (push), above
# those of what it is in, and taken off as an array when it ends: a
# cell for each item is not made and dropped.  A parse that fails
# leaves its items there; the next parse begins with none.
stk: array of ref Node;
sp := 0;

push(x: ref Node)
{
	if(sp == len stk) {
		a := array[2 * sp + 64] of ref Node;
		for(i := 0; i < sp; i++)
			a[i] = stk[i];
		stk = a;
	}
	stk[sp++] = x;
}

# (what a parse that failed left)
stkreset()
{
	for(i := 0; i < sp; i++)
		stk[i] = nil;
	sp = 0;
}

take(base: int): array of ref Node
{
	n := sp - base;
	a := array[n] of ref Node;
	for(i := 0; i < n; i++) {
		a[i] = stk[base+i];
		stk[base+i] = nil;
	}
	sp = base;
	return a;
}

rev(l: list of ref Node): array of ref Node
{
	n := len l;
	a := array[n] of ref Node;
	for(i := n - 1; i >= 0; i--) {
		a[i] = hd l;
		l = tl l;
	}
	return a;
}

revs(l: list of string): array of string
{
	n := len l;
	a := array[n] of string;
	for(i := n - 1; i >= 0; i--) {
		a[i] = hd l;
		l = tl l;
	}
	return a;
}
