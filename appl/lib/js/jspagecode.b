#
# jspagecode.b - the code of a page's own scripts, kept for the session.
#
# A site sends each of its pages the same bundles, and each page's realm
# parsed and compiled them again: on a news site's front page, half of
# what the realm did.  The code a realm makes of a script is kept
# (Js->Pagecode, in the host's Js->Shared), by the script's text and
# the page's origin, and a later realm of that origin given the same
# text takes the code and neither parses nor compiles.
#
# Functions are compiled when first called, so a script's code is kept a
# function at a time (Js->Fncode), in a tree of slots shaped as the
# script's functions are.  A realm that calls a function no realm has
# called finds its slot empty.  It then compiles the script for itself
# as it would have with nothing kept (its "shadow": parsed once, each
# function on the way down to the one wanted compiled), and puts what
# it made in the slot for the next realm.
#
# What is kept names atoms as the image does (jsimage.b), but a page's
# scripts are not compiled from the same start in every realm: an atom
# the realm had before any page's script (below pgbase, the same in
# every realm that starts from the session's image) is written as its
# number, and any other as pgbase plus the index of its string in the
# function's own table, which the realm taking the code interns.
#
# Nothing is locked.  A Fncode is made whole and then stored with one
# assignment; nobody writes it after; two realms that fill one slot at
# once store the same code.  The table of scripts is replaced a list at
# a time, and a script lost to a race is only compiled again.
#
# Kept by origin: a page learns nothing of what another origin's pages
# loaded from how long its own script took to start.
#

Pgmin: con 1024;	# shorter scripts are not kept
Pgbuckets: con 257;
Pgchars: con 24 * 1024 * 1024;	# of source in one of the table's two halves

pgmode := 0;
pgtab: ref Js->Pagecode;
pgorigin: string;
pgbase := 0;	# atoms below this number are every realm's
# for /env/jstime: scripts taken from the table, functions taken from
# it, functions this realm had to compile for itself, and the time of
# its own compiles of scripts it had taken (in tparse and tlazy too)
npgscripts, npgfns, npgmiss, npgfail, tpgshadow: int;
pgdiffs: int;	# mode 2: functions whose kept code was not this realm's own

pagecode(mode: int)
{
	pgmode = mode;
	if(mode == 0) {
		pgtab = nil;
		return;
	}
	npgscripts = npgfns = npgmiss = npgfail = tpgshadow = pgdiffs = 0;
	if(mode >= 3)
		pgsetup(ref Js->Shared(nil, nil, 0, big 0, nil), "");
}

pagecodestats(): (int, int, int, int)
{
	return (npgscripts, npgfns, npgmiss, pgdiffs);
}

# Use sh's table for pages of origin, if this realm's atoms are those of
# the realms that filled it.
pgsetup(sh: ref Js->Shared, origin: string)
{
	pgtab = nil;
	pgorigin = origin;
	pgbase = natom;
	if(sh == nil)
		return;
	t := sh.pages;
	if(t == nil) {
		t = ref Js->Pagecode(natom, atomsum(natom), array[Pgbuckets] of list of ref Js->Pagescript,
			array[Pgbuckets] of list of ref Js->Pagescript, 0, 0);
		sh.pages = t;
	}
	if(t.base != natom || t.sum != atomsum(natom))
		return;
	pgtab = t;
	if(pgmode == 2) {
		# atoms of its own first, so that this realm's numbers are not the
		# numbers of the realm that kept the code
		for(i := sys->millisec() % 61 + 1; i > 0; i--)
			intern(sys->sprint("\u0001%d", i));
	}
}

# a hash of a long string that does not read all of it (the text is
# compared whole when the hash is the same)
pghash(s: string): int
{
	n := len s;
	h := n;
	step := n / 61 + 1;
	for(i := 0; i < n; i += step)
		h = h * 1000003 + s[i];
	for(i = n - 64; i < n; i++)
		if(i >= 0)
			h = h * 31 + s[i];
	return h & 16r7fffffff;
}

# the script (ismod 0) or module of this text that is kept, if one is
pgfind(src: string, h, ismod: int): ref Js->Pagescript
{
	t := pgtab;
	b := h % Pgbuckets;
	for(l := t.cur[b]; l != nil; l = tl l) {
		e := hd l;
		if(e.hash == h && (e.mod != nil) == ismod && e.origin == pgorigin && e.src == src)
			return e;
	}
	for(l = t.old[b]; l != nil; l = tl l) {
		e := hd l;
		if(e.hash == h && (e.mod != nil) == ismod && e.origin == pgorigin && e.src == src) {
			pgput(e);	# met again: kept on
			return e;
		}
	}
	return nil;
}

pgput(e: ref Js->Pagescript)
{
	t := pgtab;
	if(t.chars + len e.src > Pgchars) {
		# the half before is let go, and this one takes its place
		t.old = t.cur;
		t.cur = array[Pgbuckets] of list of ref Js->Pagescript;
		t.chars = 0;
	}
	b := e.hash % Pgbuckets;
	t.cur[b] = e :: t.cur[b];
	t.chars += len e.src;
}

# whether a script of this text is one to keep
pgkeeps(src: string): int
{
	return pgtab != nil && (len src >= Pgmin || pgmode >= 3) && len src < Pgchars / 2;
}

# The code of a kept script, if a realm has compiled it: nil if none has.
pgscript(src, file: string): ref Code
{
	(c, nil) := pgtake(src, file, 0);
	return c;
}

# The code of a kept module, as module modid here, and its imports and
# exports (pgmodents): (nil, nil) if no realm has compiled it.
pgmodule(src, file: string, modid: int): (ref Code, array of string)
{
	return pgtake(src, file, modid);
}

pgtake(src, file: string, modid: int): (ref Code, array of string)
{
	e := pgfind(src, pghash(src), modid != 0);
	if(e == nil)
		return (nil, nil);
	f := e.root.code;
	if(f == nil)
		return (nil, nil);
	# (the table's copy of the text is the one kept: this realm's is let go)
	scr := ref Pgscr(e.src, file, nil, e.root, modid);
	p := ref Pgfn(scr, e.root, nil);
	c := pgcode(f, p);
	if(pgmode >= 2)
		pgcheck(c, p);
	npgscripts++;
	return (c, e.mod);
}

# Keep the code c this realm compiled of a script, and what it compiles
# of its functions after.
pgkeep(c: ref Code, src, file: string)
{
	pgkeepx(c, src, file, nil);
}

# the same for a module's code (c.modid says which here), with ents
pgkeepmod(c: ref Code, src, file: string, ents: array of string)
{
	pgkeepx(c, src, file, ents);
}

pgkeepx(c: ref Code, src, file: string, ents: array of string)
{
	h := pghash(src);
	e := pgfind(src, h, ents != nil);
	if(e == nil) {
		e = ref Js->Pagescript(pgorigin, src, h, ref Js->Fnslot(nil, nil), ents);
		pgput(e);
	}
	pgattach(c, ref Pgfn(ref Pgscr(src, file, nil, e.root, c.modid), e.root, nil));
}

# c, compiled here and never run, is the function p says: its code is
# kept if its slot is empty, and the functions in it are given theirs.
pgattach(c: ref Code, p: ref Pgfn)
{
	c.pg = p;
	f := p.slot.code;
	if(f == nil) {
		f = pgrecord(c, p.scr.src);
		if(f == nil) {
			# code of a kind that is not kept: nor are the functions in it
			npgfail++;
			c.pg = nil;
			return;
		}
		p.slot.code = f;	# (whole: another realm sees all of it or none)
	}
	if(len f.kids != len c.funcs) {
		c.pg = nil;
		return;
	}
	for(i := 0; i < len c.funcs; i++) {
		k := c.funcs[i];
		kp := ref Pgfn(p.scr, f.kids[i], i :: p.path);
		if(k.lazy != nil)
			k.pg = kp;	# kept when it is compiled (lazycompile1)
		else
			pgattach(k, kp);
	}
}

# ---- writing ----

pgstamp: array of int;	# by atom: the record that last named it
pgloc: array of int;	# and its number there
pgrec := 0;

# an atom as kept code names it
pgatom(a: int): int
{
	if(a < pgbase)
		return a;
	if(a >= natom) {
		wfail = "a number that is no atom";
		return a;
	}
	if(a >= len pgstamp) {
		ns := array[2 * natom + 256] of int;
		ns[0:] = pgstamp;
		nl := array[len ns] of int;
		nl[0:] = pgloc;
		(pgstamp, pgloc) = (ns, nl);
	}
	if(pgstamp[a] != pgrec) {
		if(atomsym[a] != byte 0) {
			wfail = "a symbol of the realm's own";
			return a;
		}
		pgstamp[a] = pgrec;
		pgloc[a] = puts(atomstr[a]);
	}
	return pgbase + pgloc[a];
}

putaa(a: array of int)
{
	if(a == nil) {
		puti(-1);
		return;
	}
	puti(len a);
	for(i := 0; i < len a; i++)
		puti(pgatom(a[i]));
}

# which operand of an operation is an atom (0: none)
atomarg(op: int): int
{
	case op {
	Osetglobal or Oinitglobal or Osetname or Oinitname =>
		return 1;
	Ochktdz or Ogetglobal or Otypeofglobal or Odelglobal or Ogetname or Otypeofname or Odelname or
	Osetprop or Odefdataa or Onewprivate =>
		return 2;
	Ocallname or Ogetprop or Odelprop =>
		return 3;
	Ogetenvc or Osetenvc =>
		return 4;
	}
	return 0;
}

# What this realm's parse found in passing over the body of the function
# k is a stub of (nil: it did not pass over it, or k is no stub).
pgskim(k: ref Code): ref Js->Fnskim
{
	l := k.lazy;
	if(l == nil || l.node == nil || l.tab == nil)
		return nil;
	bodypos := l.node.bodypos;
	for(el := l.tab.t[bodypos % len l.tab.t]; el != nil; el = tl el) {
		e := hd el;
		if(e.bodypos != bodypos)
			continue;
		flags := e.specials;
		if(e.strict)
			flags |= Js->Kstrict;
		if(e.sawstrict)
			flags |= Js->Ksawstrict;
		if(e.expr)
			flags |= Js->Kexpr;
		if(e.skimmed)
			flags |= Js->Kskimmed;
		return ref Js->Fnskim(bodypos, e.end, flags, e.names);
	}
	return nil;
}

# Put in tab what was found in passing over the functions written in f,
# and in those of them that were compiled with it: what a parse of f's
# body meets.
pgseed(tab: ref Jsparse->Lazytab, f: ref Js->Fncode)
{
	if(tab == nil || f == nil)
		return;
	for(i := 0; i < len f.kids; i++) {
		s := f.kids[i];
		k := s.skim;
		if(k == nil) {
			pgseed(tab, s.code);
			continue;
		}
		h := k.bodypos % len tab.t;
		for(el := tab.t[h]; el != nil; el = tl el)
			if((hd el).bodypos == k.bodypos)
				break;
		if(el != nil)
			continue;
		fl := k.flags;
		tab.t[h] = ref Jsparse->Lazyfn(k.bodypos, k.end, k.names, fl & (Js->Kstrict - 1),
			(fl & Js->Kstrict) != 0, (fl & Js->Ksawstrict) != 0, (fl & Js->Kexpr) != 0,
			(fl & Js->Kskimmed) != 0) :: tab.t[h];
	}
}

# c's code as plain values, the compiled functions in it with it; nil if
# it is not of a kind that is kept.  whole: its script's text.
pgrecord(c: ref Code, whole: string): ref Js->Fncode
{
	if(c.lazy != nil || c.evalctx != 0 || c.evalprivs != nil || c.jitstate != 0)
		return nil;
	# (the functions in it first: the writer's arrays are one record's)
	kids := array[len c.funcs] of ref Js->Fnslot;
	for(i := 0; i < len kids; i++) {
		k := c.funcs[i];
		kids[i] = ref Js->Fnslot(nil, pgskim(k));
		if(k.lazy == nil)
			kids[i].code = pgrecord(k, whole);
	}
	(iwi, niwi, iws, niws, iwr, niwr, wfail) = (array[len c.ops + 256] of int, 0, array[64] of string, 0, array[16] of real, 0, nil);
	if(++pgrec == 0 || pgstamp == nil) {
		pgstamp = array[natom + 256] of {* => 0};
		pgloc = array[len pgstamp] of int;
		pgrec = 1;
	}
	puti(puts(c.name));
	puti(c.flen);
	puti(c.flags);
	puti(c.spos);
	puti(c.send);
	puti(c.nparams);
	puti(c.nregs);
	puti(c.allreg);
	puti(len c.ics);
	# the source its positions are in: none, the script's, or its own
	if(c.whole == nil)
		puti(0);
	else if(c.whole == whole)
		puti(1);
	else {
		puti(2);
		puti(puts(c.whole));
	}
	# its own text: none, that source, or a string of its own (a
	# class's constructor that the class did not write)
	if(c.src == nil)
		puti(0);
	else if(c.src == c.whole)
		puti(1);
	else {
		puti(2);
		puti(puts(c.src));
	}
	putaa(c.paramnames);
	n := len c.ops;
	puti(n);
	o0 := niwi;
	for(i = 0; i < n; i++)
		puti(c.ops[i]);
	for(pc := 0; pc < n; ) {
		op := c.ops[pc];
		if((k := atomarg(op)) != 0)
			iwi[o0 + pc + k] = pgatom(c.ops[pc + k]);
		pc += oplen(op);
	}
	if(pc != n)
		wfail = "operations that do not end where the code does";
	putia(c.pos);
	puti(len c.consts);
	for(i = 0; i < len c.consts; i++) {
		v := c.consts[i];
		puti(v.t);
		case v.t {
		Tstr or Tbig =>
			a := satom[v.x];
			if(a < 0 || a >= natom || atomsh[a] != v.x)
				wfail = "a string constant that is no atom";
			else
				puti(pgatom(a));
			puti(0);
		Tundef or Tnull or Tbool or Tnum or Tempty =>
			puti(v.x);
			puti(putr(v.n));
		* =>
			wfail = "a constant of a kind that is not kept";
		}
	}
	# each function in it: what a closure of it needs before it is called
	puti(len c.funcs);
	for(i = 0; i < len c.funcs; i++) {
		k := c.funcs[i];
		puti(puts(k.name));
		puti(k.flen);
		puti(k.flags);
		puti(k.spos);
		puti(k.send);
		# one whose text is not its place in the script's is made with
		# the code it is in, not when it is called: a closure of it not
		# yet called has that text
		if(k.whole == whole && k.src == nil)
			puti(0);
		else {
			puti(1);
			if(kids[i].code == nil)
				wfail = "a function of another source, not compiled";
		}
	}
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
		putaa(s.names);
		putia(s.kinds);
		putia(s.tdz);
	}
	puti(len c.decls);
	for(i = 0; i < len c.decls; i++) {
		g := c.decls[i];
		putaa(g.vars);
		puti(len g.funcs);
		for(j := 0; j < len g.funcs; j++) {
			(nm, t) := g.funcs[j];
			puti(pgatom(nm));
			puti(t);
		}
		putaa(g.lets);
		putaa(g.consts);
		putaa(g.annexb);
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
		putaa(c.lits[i].keys);
	f: ref Js->Fncode;
	if(wfail == nil) {
		f = ref Js->Fncode(array[niwi] of int, array[niws] of string, array[niwr] of real, kids);
		f.ints[0:] = iwi[0:niwi];
		f.strs[0:] = iws[0:niws];
		f.reals[0:] = iwr[0:niwr];
		if(pgtab != nil)
			pgtab.words += niwi + niws + niwr;
	}
	if(f == nil && pgmode >= 2)
		emitout(sys->sprint("js: code of %s at %d not kept: %s", c.file, c.spos, wfail));
	(iwi, iws, iwr, wfail) = (nil, nil, nil, nil);
	return f;
}

# ---- reading ----

pgi: array of int;	# the record being read
pgs: array of string;
pgm: array of int;	# by string of the record: its atom here, once asked for (-1: not yet)
pgp: int;

# the realm's atom for one kept code names
pgxl(a: int): int
{
	if(a < pgbase)
		return a;
	a -= pgbase;
	if((x := pgm[a]) >= 0)
		return x;
	return pgm[a] = intern(pgs[a]);
}

pggeti(): int
{
	return pgi[pgp++];
}

pggetia(): array of int
{
	n := pgi[pgp++];
	if(n < 0)
		return nil;
	a := array[n] of int;
	a[0:] = pgi[pgp:pgp+n];
	pgp += n;
	return a;
}

pggetaa(): array of int
{
	n := pgi[pgp++];
	if(n < 0)
		return nil;
	a := array[n] of int;
	for(i := 0; i < n; i++)
		a[i] = pgxl(pgi[pgp++]);
	return a;
}

pggetsa(): array of string
{
	n := pgi[pgp++];
	if(n < 0)
		return nil;
	a := array[n] of string;
	for(i := 0; i < n; i++)
		a[i] = pgs[pgi[pgp++]];
	return a;
}

# a function of a kept script, not yet called
pgstub(name: string, flen, flags, spos, send: int, p: ref Pgfn): ref Code
{
	c := ref Code;
	c.name = name;
	c.flen = flen;
	c.flags = flags;
	c.spos = spos;
	c.send = send;
	c.whole = p.scr.src;
	c.file = p.scr.file;
	c.modid = p.scr.modid;
	c.lazy = ref Lazy(nil, nil, nil, nil, 0, 0, nil, 0);
	c.pg = p;
	return c;
}

# the code f holds, for the function p says; the functions in it stubs
pgcode(f: ref Js->Fncode, p: ref Pgfn): ref Code
{
	(pgi, pgs, pgp) = (f.ints, f.strs, 0);
	pgm = array[len pgs] of {* => -1};
	c := ref Code;
	c.whole = p.scr.src;
	c.file = p.scr.file;
	c.modid = p.scr.modid;
	c.pg = p;
	c.name = pgs[pggeti()];
	c.flen = pggeti();
	c.flags = pggeti();
	c.spos = pggeti();
	c.send = pggeti();
	c.nparams = pggeti();
	c.nregs = pggeti();
	c.allreg = pggeti();
	nic := pggeti();
	case pggeti() {
	0 =>
		c.whole = nil;
	2 =>
		c.whole = pgs[pggeti()];
	}
	case pggeti() {
	1 =>
		c.src = c.whole;
	2 =>
		c.src = pgs[pggeti()];
	}
	c.paramnames = pggetaa();
	n := pggeti();
	ops := array[n] of int;
	ops[0:] = pgi[pgp:pgp+n];
	pgp += n;
	for(pc := 0; pc < n; ) {
		op := ops[pc];
		if((k := atomarg(op)) != 0)
			ops[pc + k] = pgxl(ops[pc + k]);
		pc += oplen(op);
	}
	c.ops = ops;
	c.pos = pggetia();
	n = pggeti();
	c.consts = array[n] of V;
	for(i := 0; i < n; i++) {
		t := pggeti();
		x := pggeti();
		r := pggeti();
		case t {
		Tstr or Tbig =>
			c.consts[i] = V(t, atomsh[pgxl(x)], 0.0);
		* =>
			c.consts[i] = V(t, x, f.reals[r]);
		}
	}
	n = pggeti();
	c.funcs = array[n] of ref Code;
	now: list of ref Code;
	for(i = 0; i < n; i++) {
		k := pgstub(pgs[pgi[pgp]], pgi[pgp+1], pgi[pgp+2], pgi[pgp+3], pgi[pgp+4], ref Pgfn(p.scr, f.kids[i], i :: p.path));
		if(pgi[pgp+5])
			now = k :: now;
		c.funcs[i] = k;
		pgp += 6;
	}
	n = pggeti();
	c.handlers = array[n] of Handler;
	for(i = 0; i < n; i++) {
		c.handlers[i] = Handler(pgi[pgp], pgi[pgp+1], pgi[pgp+2], pgi[pgp+3], pgi[pgp+4], pgi[pgp+5]);
		pgp += 6;
	}
	n = pggeti();
	c.scopes = array[n] of ref Scope;
	for(i = 0; i < n; i++) {
		s := ref Scope;
		s.nslots = pggeti();
		s.evalvars = pggeti();
		s.isfunc = pggeti();
		s.names = pggetaa();
		s.kinds = pggetia();
		s.tdz = pggetia();
		c.scopes[i] = s;
	}
	n = pggeti();
	c.decls = array[n] of ref Gdecl;
	for(i = 0; i < n; i++) {
		g := ref Gdecl;
		g.vars = pggetaa();
		m := pggeti();
		g.funcs = array[m] of (int, int);
		for(j := 0; j < m; j++) {
			g.funcs[j] = (pgxl(pgi[pgp]), pgi[pgp+1]);
			pgp += 2;
		}
		g.lets = pggetaa();
		g.consts = pggetaa();
		g.annexb = pggetaa();
		c.decls[i] = g;
	}
	c.ics = array[nic] of ref Shape;
	c.icslot = array[nic] of int;
	c.icst = array[nic] of {* => -1};
	c.icproto = array[nic] of int;
	c.icgen = array[nic] of int;
	c.icref = array[nic] of ref V;
	n = pggeti();
	c.tmpls = array[n] of (array of string, array of string);
	for(i = 0; i < n; i++) {
		cooked := pggetsa();
		c.tmpls[i] = (cooked, pggetsa());
	}
	c.tmplcache = array[n] of {* => -1};
	n = pggeti();
	c.regexps = array[n] of (string, string);
	for(i = 0; i < n; i++) {
		c.regexps[i] = (pgs[pgi[pgp]], pgs[pgi[pgp+1]]);
		pgp += 2;
	}
	n = pggeti();
	c.lits = array[n] of ref Lit;
	for(i = 0; i < n; i++)
		c.lits[i] = ref Lit(pggetaa(), nil);
	(pgi, pgs, pgm) = (nil, nil, nil);
	# those made with the code they are in
	for(; now != nil; now = tl now) {
		k := hd now;
		if((kf := k.pg.slot.code) != nil) {
			*k = *pgcode(kf, k.pg);
			npgfns++;
		}
	}
	return c;
}

# ---- a function first called ----

# This realm's own compile of the function p says, as it would have
# made it with nothing kept: the script parsed (once), and each function
# from it down to this one compiled.
pgshadow(p: ref Pgfn): ref Code
{
	scr := p.scr;
	t0 := sys->millisec();
	if(scr.shadow == nil) {
		savedtab := curtab;
		savedmap := scopemap;
		{
			ismod := scr.modid != 0;
			# (what the realms before found in passing over its
			# functions is not looked for again)
			if(scr.root != nil && scr.root.code != nil) {
				tab := ref Jsparse->Lazytab(scr.src, array[1021] of list of ref Jsparse->Lazyfn);
				pgseed(tab, scr.root.code);
				jsparse->usetab(tab);
			}
			(prog, err) := jsparse->parse(scr.src, ismod, ismod);
			if(err != nil)
				throwerr(SyntaxError, err);
			pick x := prog {
			Program =>
				if(ismod) {
					scr.shadow = compilemodule(x, scr.src, scr.modid);
					setmodid(scr.shadow, scr.modid);
				} else
					scr.shadow = compilescript(x, scr.src, 0, 0);
			}
		} exception e {
		"*" =>
			(curtab, scopemap) = (savedtab, savedmap);
			tpgshadow += sys->millisec() - t0;
			raise e;
		}
		(curtab, scopemap) = (savedtab, savedmap);
		setfile(scr.shadow, scr.file);
	}
	rl: list of int;
	for(l := p.path; l != nil; l = tl l)
		rl = hd l :: rl;
	s := scr.shadow;
	slot := scr.root;
	{
		for(; rl != nil; rl = tl rl) {
			if(s.lazy != nil) {
				if(slot != nil)
					pgseed(s.lazy.tab, slot.code);
				lazycompile1(s);
			}
			s = s.funcs[hd rl];
			if(slot != nil && slot.code != nil && hd rl < len slot.code.kids)
				slot = slot.code.kids[hd rl];
			else
				slot = nil;
		}
		if(s.lazy != nil)
			lazycompile1(s);
	} exception e {
	"*" =>
		tpgshadow += sys->millisec() - t0;
		raise e;
	}
	tpgshadow += sys->millisec() - t0;
	return s;
}

# a stub of a kept script, called for the first time (lazycompile1)
pgfill(c: ref Code)
{
	p := c.pg;
	f := p.slot.code;
	if(f == nil) {
		# no realm has called it: this one compiles it, and keeps that
		npgmiss++;
		s := pgshadow(p);
		f = pgrecord(s, p.scr.src);
		if(f == nil) {
			# not of a kind that is kept: the realm's own, and what is in it
			npgfail++;
			*c = *s;
			c.pg = nil;
			c.lazy = nil;
			return;
		}
		p.slot.code = f;
	} else
		npgfns++;
	nc := pgcode(f, p);
	*c = *nc;
	if(pgmode >= 2)
		pgcheck(c, p);
}

# ---- checking (mode 2) ----

pgsame(c, s: ref Code): string
{
	if(c.nparams != s.nparams || c.nregs != s.nregs || c.allreg != s.allreg ||
	   len c.ics != len s.ics || c.src != s.src || c.whole != s.whole)
		return "header";
	if(c.name != s.name || c.flen != s.flen || c.flags != s.flags || c.spos != s.spos || c.send != s.send)
		return "what a closure needs";
	if(!sameia(c.paramnames, s.paramnames) || !sameia(c.ops, s.ops) || !sameia(c.pos, s.pos))
		return "operations";
	if(len c.consts != len s.consts || len c.funcs != len s.funcs || len c.handlers != len s.handlers ||
	   len c.scopes != len s.scopes || len c.decls != len s.decls || len c.tmpls != len s.tmpls ||
	   len c.regexps != len s.regexps || len c.lits != len s.lits)
		return "counts";
	for(i := 0; i < len c.consts; i++) {
		(x, y) := (c.consts[i], s.consts[i]);
		if(x.t != y.t || x.x != y.x || x.n != y.n && (x.n == x.n || y.n == y.n))
			return "constants";
	}
	for(i = 0; i < len c.handlers; i++) {
		(x, y) := (c.handlers[i], s.handlers[i]);
		if(x.start != y.start || x.end != y.end || x.target != y.target || x.reg != y.reg || x.kind != y.kind || x.envdepth != y.envdepth)
			return "handlers";
	}
	for(i = 0; i < len c.scopes; i++) {
		(x, y) := (c.scopes[i], s.scopes[i]);
		if(x.nslots != y.nslots || x.evalvars != y.evalvars || x.isfunc != y.isfunc ||
		   !sameia(x.names, y.names) || !sameia(x.kinds, y.kinds) || !sameia(x.tdz, y.tdz))
			return "scopes";
	}
	for(i = 0; i < len c.decls; i++) {
		(x, y) := (c.decls[i], s.decls[i]);
		if(!sameia(x.vars, y.vars) || !sameia(x.lets, y.lets) || !sameia(x.consts, y.consts) || !sameia(x.annexb, y.annexb) || len x.funcs != len y.funcs)
			return "declarations";
		for(j := 0; j < len x.funcs; j++) {
			(a, b) := x.funcs[j];
			(a1, b1) := y.funcs[j];
			if(a != a1 || b != b1)
				return "declarations";
		}
	}
	for(i = 0; i < len c.tmpls; i++) {
		(a, b) := c.tmpls[i];
		(a1, b1) := s.tmpls[i];
		if(!samesa(a, a1) || !samesa(b, b1))
			return "templates";
	}
	for(i = 0; i < len c.regexps; i++) {
		(a, b) := c.regexps[i];
		(a1, b1) := s.regexps[i];
		if(a != a1 || b != b1)
			return "regular expressions";
	}
	for(i = 0; i < len c.lits; i++)
		if(!sameia(c.lits[i].keys, s.lits[i].keys))
			return "literals";
	for(i = 0; i < len c.funcs; i++) {
		(x, y) := (c.funcs[i], s.funcs[i]);
		if(x.name != y.name || x.flen != y.flen || x.flags != y.flags || x.spos != y.spos || x.send != y.send)
			return "the functions in it";
	}
	return nil;
}

# c was made from kept code: it is what this realm compiles of the same
# function, or the difference is said
pgcheck(c: ref Code, p: ref Pgfn)
{
	s: ref Code;
	{
		s = pgshadow(p);
	} exception {
	"*" =>
		pgdiffs++;
		emitout(sys->sprint("js: kept code of %s at %d: this realm does not compile it", p.scr.file, c.spos));
		return;
	}
	if((d := pgsame(c, s)) != nil) {
		pgdiffs++;
		emitout(sys->sprint("js: kept code of %s at %d differs from this realm's: %s", p.scr.file, c.spos, d));
	}
}

# A script's code to run, from what is kept if it is there, else
# compiled here (and kept): (the code, nil, ms parsing, ms compiling),
# or (nil, the parse's error, ...).
scriptcode(src, file: string): (ref Code, string, int, int)
{
	t0 := sys->millisec();
	keeps := pgkeeps(src);
	if(keeps && (c := pgscript(src, file)) != nil)
		return (c, nil, 0, sys->millisec() - t0);
	(prog, err) := jsparse->parse(src, 0, 0);
	t1 := sys->millisec();
	if(err != nil)
		return (nil, err, t1 - t0, 0);
	pick p := prog {
	Program =>
		c := compilescript(p, src, 0, 0);
		setfile(c, file);
		if(keeps) {
			pgkeep(c, src, file);
			# (mode 3: what runs is what was kept, read back)
			if(pgmode >= 3 && c.pg != nil && (kc := pgscript(src, file)) != nil)
				c = kc;
		}
		return (c, nil, t1 - t0, sys->millisec() - t1);
	}
	return (nil, "not a script", t1 - t0, 0);
}

# ---- modules ----

# a module's imports and exports (Mod's lists) as strings, and back
pgmodents(m: ref Mod): array of string
{
	l: list of string;
	n := 0;
	for(a := m.imports; a != nil; a = tl a) {
		(x, y, z) := hd a;
		l = z :: y :: x :: l;
		n++;
	}
	l = string n :: l;
	n = 0;
	for(b := m.localexports; b != nil; b = tl b) {
		(x, y) := hd b;
		l = y :: x :: l;
		n++;
	}
	l = string n :: l;
	n = 0;
	for(a = m.indirect; a != nil; a = tl a) {
		(x, y, z) := hd a;
		l = z :: y :: x :: l;
		n++;
	}
	l = string n :: l;
	n = 0;
	for(s := m.stars; s != nil; s = tl s) {
		l = hd s :: l;
		n++;
	}
	l = string n :: l;
	n = 0;
	for(s = m.requested; s != nil; s = tl s) {
		l = hd s :: l;
		n++;
	}
	l = string n :: l;
	r := array[len l] of string;
	for(i := 0; l != nil; l = tl l)
		r[i++] = hd l;
	return r;
}

# (what pgmodents wrote, read from its end: each list comes back in its order)
pgsetents(m: ref Mod, e: array of string)
{
	i := 0;
	n := int e[i++];
	m.requested = nil;
	for(; n > 0; n--)
		m.requested = e[i++] :: m.requested;
	n = int e[i++];
	m.stars = nil;
	for(; n > 0; n--)
		m.stars = e[i++] :: m.stars;
	n = int e[i++];
	m.indirect = nil;
	for(; n > 0; n--) {
		m.indirect = (e[i+2], e[i+1], e[i]) :: m.indirect;
		i += 3;
	}
	n = int e[i++];
	m.localexports = nil;
	for(; n > 0; n--) {
		m.localexports = (e[i+1], e[i]) :: m.localexports;
		i += 2;
	}
	n = int e[i++];
	m.imports = nil;
	for(; n > 0; n--) {
		m.imports = (e[i+2], e[i+1], e[i]) :: m.imports;
		i += 3;
	}
}
