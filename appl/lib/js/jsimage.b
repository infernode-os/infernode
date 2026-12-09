#
# jsimage.b - compiled code as plain arrays, for realms to share.
#
# Every page's realm starts by running the same scripts (lib/js/intl.js,
# lib/js/dom.js: a quarter of a megabyte), and a realm is a module
# instance of its own, so each parsed and compiled them again: 50 ms and
# more before a page's first script, and a parse and a compile at the
# first call of each of their functions after.  The first realm of a
# host compiles them whole, once, and writes the code as arrays of
# integers, strings and reals (Js->Image), which hold nothing of the
# realm that made them.  A realm given the arrays makes a function's
# code from them when the function is first called.
#
# Nothing here writes the arrays once they are made, and what a realm
# takes from them it copies: the arrays are the same for every realm
# that has them, whatever origin its page is from.
#
# Atoms are a realm's own numbers for strings.  The image's code names
# atoms by number, so a realm that uses it must number them as its
# maker did: the maker notes how many atoms it had before compiling
# (base) and the strings it interned while compiling, in order, and a
# user that has base atoms interns the same strings in the same order
# before anything else.  A realm that has another number of atoms then,
# or gets another number for one of the strings, does without the image.
#

Imagic: con 16r6a73696d + 1;	# the layout's version

# ints[0:Ihdr]: Imagic, base, natoms, nfn, nroots, the sum of the base
# atoms (atomsum); then each root's
# function, then where each function's record starts.  strs[0:natoms]
# are the atoms.  A record starts with what a closure of the function
# needs before it is called (Rname...), so a stub is made from that alone.
Ihdr: con 6;
Rname, Rflen, Rflags, Rspos, Rsend, Rwhole, Rrest: con iota;

# ---- writing ----

iwi: array of int;
niwi: int;
iws: array of string;
niws: int;
iwr: array of real;
niwr: int;
wfail: string;

puti(x: int)
{
	if(niwi == len iwi) {
		a := array[2 * niwi + 1024] of int;
		a[0:] = iwi;
		iwi = a;
	}
	iwi[niwi++] = x;
}

puts(s: string): int
{
	if(niws == len iws) {
		a := array[2 * niws + 256] of string;
		a[0:] = iws;
		iws = a;
	}
	iws[niws] = s;
	return niws++;
}

putr(r: real): int
{
	if(niwr == len iwr) {
		a := array[2 * niwr + 256] of real;
		a[0:] = iwr;
		iwr = a;
	}
	iwr[niwr] = r;
	return niwr++;
}

# an array of ints: its length (-1 for nil), then its elements
putia(a: array of int)
{
	if(a == nil) {
		puti(-1);
		return;
	}
	puti(len a);
	for(i := 0; i < len a; i++)
		puti(a[i]);
}

putsa(a: array of string)
{
	if(a == nil) {
		puti(-1);
		return;
	}
	puti(len a);
	for(i := 0; i < len a; i++)
		puti(puts(a[i]));
}

# the functions of a tree of code, each before those inside it
imgwalk(c: ref Code, l: list of ref Code): list of ref Code
{
	l = c :: l;
	for(i := 0; i < len c.funcs; i++)
		l = imgwalk(c.funcs[i], l);
	return l;
}

# The image of roots (scripts compiled whole, with no function left
# lazy), which were compiled in order from a realm with base atoms; or
# nil and why not.
mkimage(roots: array of ref Code, base: int): (ref Js->Image, string)
{
	(iwi, niwi, iws, niws, iwr, niwr, wfail) = (array[1 << 18] of int, 0, array[8192] of string, 0, array[1024] of real, 0, nil);
	for(a := base; a < natom; a++) {
		if(atomsym[a] != byte 0)
			return (nil, "a symbol among the atoms");
		puts(atomstr[a]);
	}
	l: list of ref Code;
	for(i := 0; i < len roots; i++)
		l = imgwalk(roots[i], l);
	fns := array[len l] of ref Code;
	for(i = len fns - 1; i >= 0; i--) {
		fns[i] = hd l;
		l = tl l;
	}
	# a function's number: marked is free for it while nothing is collecting
	for(i = 0; i < len fns; i++) {
		if(fns[i].lazy != nil)
			return (nil, "a lazy function");
		fns[i].marked = -(i + 2);
	}
	puti(Imagic);
	puti(base);
	puti(natom - base);
	puti(len fns);
	puti(len roots);
	puti(atomsum(base));
	for(i = 0; i < len roots; i++)
		puti(-roots[i].marked - 2);
	offs := niwi;
	for(i = 0; i < len fns; i++)
		puti(0);
	whole := -1;
	wsrc: string;
	for(i = 0; i < len fns; i++) {
		c := fns[i];
		if(whole < 0 || c.whole != wsrc) {
			wsrc = c.whole;
			whole = puts(wsrc);
		}
		iwi[offs + i] = niwi;
		putfn(c, whole, natom);
	}
	for(i = 0; i < len fns; i++)
		fns[i].marked = 0;
	if(wfail != nil)
		return (nil, wfail);
	sh := ref Js->Image(nil, nil, nil);
	sh.strs = array[niws] of string;
	sh.strs[0:] = iws[0:niws];
	sh.reals = array[niwr] of real;
	sh.reals[0:] = iwr[0:niwr];
	sh.ints = array[niwi] of int;
	sh.ints[0:] = iwi[0:niwi];
	(iwi, iws, iwr) = (nil, nil, nil);
	return (sh, nil);
}

putfn(c: ref Code, whole, natoms: int)
{
	puti(puts(c.name));
	puti(c.flen);
	puti(c.flags);
	puti(c.spos);
	puti(c.send);
	puti(whole);
	# (Rrest)
	puti(c.nparams);
	puti(c.nregs);
	puti(c.allreg);
	puti(len c.ics);
	# its own text: none, the whole source, or a string of its own (a
	# class's constructor that the class did not write)
	if(c.src == nil)
		puti(0);
	else if(c.src == c.whole)
		puti(1);
	else {
		puti(2);
		puti(puts(c.src));
	}
	if(c.file != nil || c.modid != 0 || c.evalctx != 0 || c.evalprivs != nil)
		wfail = "code of a kind an image does not hold";
	putia(c.paramnames);
	putia(c.ops);
	putia(c.pos);
	puti(len c.consts);
	for(i := 0; i < len c.consts; i++) {
		v := c.consts[i];
		puti(v.t);
		case v.t {
		Tstr or Tbig =>
			# by its atom: a string's handle is the realm's
			a := satom[v.x];
			if(a < 0 || a >= natoms || atomsh[a] != v.x)
				wfail = "a string constant that is no atom";
			puti(a);
			puti(0);
		Tundef or Tnull or Tbool or Tnum or Tempty =>
			puti(v.x);
			puti(putr(v.n));
		* =>
			wfail = "a constant of a kind an image does not hold";
			puti(0);
			puti(0);
		}
	}
	puti(len c.funcs);
	for(i = 0; i < len c.funcs; i++)
		puti(-c.funcs[i].marked - 2);
	puti(len c.handlers);
	for(i = 0; i < len c.handlers; i++) {
		h := c.handlers[i];
		puti(h.start);
		puti(h.end);
		puti(h.target);
		puti(h.reg);
		puti(h.kind);
		puti(h.envdepth);
	}
	puti(len c.scopes);
	for(i = 0; i < len c.scopes; i++) {
		s := c.scopes[i];
		puti(s.nslots);
		puti(s.evalvars);
		puti(s.isfunc);
		putia(s.names);
		putia(s.kinds);
		putia(s.tdz);
	}
	puti(len c.decls);
	for(i = 0; i < len c.decls; i++) {
		g := c.decls[i];
		putia(g.vars);
		puti(len g.funcs);
		for(j := 0; j < len g.funcs; j++) {
			(nm, t) := g.funcs[j];
			puti(nm);
			puti(t);
		}
		putia(g.lets);
		putia(g.consts);
		putia(g.annexb);
	}
	puti(len c.tmpls);
	for(i = 0; i < len c.tmpls; i++) {
		(cooked, raw) := c.tmpls[i];
		putsa(cooked);
		putsa(raw);
	}
	puti(len c.regexps);
	for(i = 0; i < len c.regexps; i++) {
		(pat, fl) := c.regexps[i];
		puti(puts(pat));
		puti(puts(fl));
	}
	puti(len c.lits);
	for(i = 0; i < len c.lits; i++)
		putia(c.lits[i].keys);
}

# ---- reading ----

img: ref Js->Image;	# the image this realm uses, if it has one
rp: int;	# where the reader is in img.ints

geti(): int
{
	return img.ints[rp++];
}

getia(): array of int
{
	n := img.ints[rp++];
	if(n < 0)
		return nil;
	a := array[n] of int;
	a[0:] = img.ints[rp:rp+n];
	rp += n;
	return a;
}

getsa(): array of string
{
	n := img.ints[rp++];
	if(n < 0)
		return nil;
	a := array[n] of string;
	for(i := 0; i < n; i++)
		a[i] = img.strs[img.ints[rp++]];
	return a;
}

# Take sh for this realm's image: its atoms become the realm's, with
# the numbers its code has for them.  0 if they cannot.
useimage(sh: ref Js->Image): int
{
	if(sh == nil || sh.ints == nil || len sh.ints < Ihdr || sh.ints[0] != Imagic)
		return 0;
	base := sh.ints[1];
	n := sh.ints[2];
	if(natom != base && natom != base + n || atomsum(base) != sh.ints[5])
		return 0;
	for(i := 0; i < n; i++)
		if(intern(sh.strs[i]) != base + i)
			return 0;
	img = sh;
	return 1;
}

# The atoms a realm has before the image's: the image's code names
# them by number too, so they must be the maker's.
atomsum(n: int): int
{
	h := n;
	for(i := 0; i < n; i++)
		h = h * 1000003 + strhash(atomstr[i]) + int atomsym[i];
	return h;
}

# whether the image is of these sources, in order
imgof(srcs: array of string): int
{
	if(img.ints[4] != len srcs)
		return 0;
	for(i := 0; i < len srcs; i++)
		if(img.strs[img.ints[imgoff(img.ints[Ihdr + i]) + Rwhole]] != srcs[i])
			return 0;
	return 1;
}

# the image's own copy of its i'th source
imgsrc(i: int): string
{
	return img.strs[img.ints[imgoff(img.ints[Ihdr + i]) + Rwhole]];
}

# how many scripts the image holds
imgroots(): int
{
	return img.ints[4];
}

# the image's i'th script, to run
imgroot(i: int): ref Code
{
	return imgcode(img.ints[Ihdr + i]);
}

imgoff(fnn: int): int
{
	return img.ints[Ihdr + img.ints[4] + fnn];
}

# a function of the image not yet called: as lazystub makes one
imgstub(fnn: int): ref Code
{
	o := imgoff(fnn);
	c := ref Code;
	c.name = img.strs[img.ints[o + Rname]];
	c.flen = img.ints[o + Rflen];
	c.flags = img.ints[o + Rflags];
	c.spos = img.ints[o + Rspos];
	c.send = img.ints[o + Rsend];
	c.whole = img.strs[img.ints[o + Rwhole]];
	c.lazy = ref Lazy(nil, nil, nil, nil, 0, 0, nil, fnn + 1);
	return c;
}

# the code of function fnn, the functions in it as stubs
imgcode(fnn: int): ref Code
{
	o := imgoff(fnn);
	c := ref Code;
	c.name = img.strs[img.ints[o + Rname]];
	c.flen = img.ints[o + Rflen];
	c.flags = img.ints[o + Rflags];
	c.spos = img.ints[o + Rspos];
	c.send = img.ints[o + Rsend];
	c.whole = img.strs[img.ints[o + Rwhole]];
	rp = o + Rrest;
	c.nparams = geti();
	c.nregs = geti();
	c.allreg = geti();
	nic := geti();
	case geti() {
	1 =>
		c.src = c.whole;
	2 =>
		c.src = img.strs[geti()];
	}
	c.paramnames = getia();
	c.ops = getia();
	c.pos = getia();
	n := geti();
	c.consts = array[n] of V;
	for(i := 0; i < n; i++) {
		t := geti();
		x := geti();
		r := geti();
		case t {
		Tstr or Tbig =>
			c.consts[i] = V(t, atomsh[x], 0.0);
		* =>
			c.consts[i] = V(t, x, img.reals[r]);
		}
	}
	n = geti();
	c.funcs = array[n] of ref Code;
	for(i = 0; i < n; i++)
		c.funcs[i] = imgstub(geti());
	n = geti();
	c.handlers = array[n] of Handler;
	for(i = 0; i < n; i++) {
		c.handlers[i] = Handler(img.ints[rp], img.ints[rp+1], img.ints[rp+2], img.ints[rp+3], img.ints[rp+4], img.ints[rp+5]);
		rp += 6;
	}
	n = geti();
	c.scopes = array[n] of ref Scope;
	for(i = 0; i < n; i++) {
		s := ref Scope;
		s.nslots = geti();
		s.evalvars = geti();
		s.isfunc = geti();
		s.names = getia();
		s.kinds = getia();
		s.tdz = getia();
		c.scopes[i] = s;
	}
	n = geti();
	c.decls = array[n] of ref Gdecl;
	for(i = 0; i < n; i++) {
		g := ref Gdecl;
		g.vars = getia();
		m := geti();
		g.funcs = array[m] of (int, int);
		for(j := 0; j < m; j++) {
			g.funcs[j] = (img.ints[rp], img.ints[rp+1]);
			rp += 2;
		}
		g.lets = getia();
		g.consts = getia();
		g.annexb = getia();
		c.decls[i] = g;
	}
	c.ics = array[nic] of ref Shape;
	c.icslot = array[nic] of int;
	c.icst = array[nic] of {* => -1};
	c.icproto = array[nic] of int;
	c.icgen = array[nic] of int;
	c.icref = array[nic] of ref V;
	n = geti();
	c.tmpls = array[n] of (array of string, array of string);
	for(i = 0; i < n; i++) {
		cooked := getsa();
		c.tmpls[i] = (cooked, getsa());
	}
	c.tmplcache = array[n] of {* => -1};
	n = geti();
	c.regexps = array[n] of (string, string);
	for(i = 0; i < n; i++) {
		c.regexps[i] = (img.strs[img.ints[rp]], img.strs[img.ints[rp+1]]);
		rp += 2;
	}
	n = geti();
	c.lits = array[n] of ref Lit;
	for(i = 0; i < n; i++)
		c.lits[i] = ref Lit(getia(), nil);
	return c;
}

# a stub's code, when it is first called (lazycompile1)
imgfill(c: ref Code, fnn: int)
{
	file := c.file;
	nc := imgcode(fnn);
	*c = *nc;
	c.file = file;
}

# ---- checking ----

sameia(a, b: array of int): int
{
	if(len a != len b || (a == nil) != (b == nil))
		return 0;
	for(i := 0; i < len a; i++)
		if(a[i] != b[i])
			return 0;
	return 1;
}

samesa(a, b: array of string): int
{
	if(len a != len b || (a == nil) != (b == nil))
		return 0;
	for(i := 0; i < len a; i++)
		if(a[i] != b[i])
			return 0;
	return 1;
}

# what of c differs from the image's function fnn (nil: nothing), and
# so on for the functions in it: the image read back is the code it
# was made from
imgdiff(c: ref Code, fnn: int): string
{
	d := imgcode(fnn);
	if(d.name != c.name || d.flen != c.flen || d.flags != c.flags || d.spos != c.spos || d.send != c.send ||
	   d.whole != c.whole || d.nparams != c.nparams || d.nregs != c.nregs || d.allreg != c.allreg ||
	   len d.ics != len c.ics || d.src != c.src)
		return c.name + ": header";
	if(!sameia(d.paramnames, c.paramnames) || !sameia(d.ops, c.ops) || !sameia(d.pos, c.pos))
		return c.name + ": operations";
	if(len d.consts != len c.consts || len d.funcs != len c.funcs || len d.handlers != len c.handlers ||
	   len d.scopes != len c.scopes || len d.decls != len c.decls || len d.tmpls != len c.tmpls ||
	   len d.regexps != len c.regexps || len d.lits != len c.lits)
		return c.name + ": counts";
	for(i := 0; i < len c.consts; i++) {
		(x, y) := (d.consts[i], c.consts[i]);
		if(x.t != y.t || x.x != y.x || x.n != y.n && (x.n == x.n || y.n == y.n))
			return c.name + ": constants";
	}
	for(i = 0; i < len c.handlers; i++) {
		(x, y) := (d.handlers[i], c.handlers[i]);
		if(x.start != y.start || x.end != y.end || x.target != y.target || x.reg != y.reg || x.kind != y.kind || x.envdepth != y.envdepth)
			return c.name + ": handlers";
	}
	for(i = 0; i < len c.scopes; i++) {
		(x, y) := (d.scopes[i], c.scopes[i]);
		if(x.nslots != y.nslots || x.evalvars != y.evalvars || x.isfunc != y.isfunc ||
		   !sameia(x.names, y.names) || !sameia(x.kinds, y.kinds) || !sameia(x.tdz, y.tdz))
			return c.name + ": scopes";
	}
	for(i = 0; i < len c.decls; i++) {
		(x, y) := (d.decls[i], c.decls[i]);
		if(!sameia(x.vars, y.vars) || !sameia(x.lets, y.lets) || !sameia(x.consts, y.consts) || !sameia(x.annexb, y.annexb) || len x.funcs != len y.funcs)
			return c.name + ": declarations";
		for(j := 0; j < len x.funcs; j++) {
			(a, b) := x.funcs[j];
			(a1, b1) := y.funcs[j];
			if(a != a1 || b != b1)
				return c.name + ": declarations";
		}
	}
	for(i = 0; i < len c.tmpls; i++) {
		(a, b) := d.tmpls[i];
		(a1, b1) := c.tmpls[i];
		if(!samesa(a, a1) || !samesa(b, b1))
			return c.name + ": templates";
	}
	for(i = 0; i < len c.regexps; i++) {
		(a, b) := d.regexps[i];
		(a1, b1) := c.regexps[i];
		if(a != a1 || b != b1)
			return c.name + ": regular expressions";
	}
	for(i = 0; i < len c.lits; i++)
		if(!sameia(d.lits[i].keys, c.lits[i].keys))
			return c.name + ": literals";
	for(i = 0; i < len c.funcs; i++) {
		s := d.funcs[i];
		k := c.funcs[i];
		if(s.name != k.name || s.flen != k.flen || s.flags != k.flags || s.spos != k.spos || s.send != k.send || s.whole != k.whole)
			return k.name + ": stub";
		if((e := imgdiff(k, s.lazy.img - 1)) != nil)
			return e;
	}
	return nil;
}

# Compile srcs whole, in order, and make their image; nil and why not.
# The realm is left with the atoms the image needs, whether or not an
# image came of it.
buildimage(srcs: array of string): (ref Js->Image, string)
{
	base := natom;
	roots := array[len srcs] of ref Code;
	jsparse->setlazy(16r7fffffff);
	{
		for(i := 0; i < len srcs; i++) {
			(prog, err) := jsparse->parse(srcs[i], 0, 1);
			if(err != nil)
				raise "fail:" + err;
			pick p := prog {
			Program =>
				roots[i] = compilescript(p, srcs[i], 0, 1);
			}
		}
	} exception e {
	"*" =>
		jsparse->setlazy(lazymin);
		if(len e > 5 && e[0:5] == "fail:")
			return (nil, e[5:]);
		raise e;
	}
	jsparse->setlazy(lazymin);
	(sh, err) := mkimage(roots, base);
	if(sh == nil)
		return (nil, err);
	saved := img;
	img = sh;
	for(i := 0; i < len roots && err == nil; i++)
		err = imgdiff(roots[i], img.ints[Ihdr + i]);
	img = saved;
	if(err != nil)
		return (nil, "read back differs: " + err);
	return (sh, nil);
}
