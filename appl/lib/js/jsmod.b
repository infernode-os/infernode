#
# jsmod.b - modules (ECMAScript 2025 §16.2): loading, linking,
# evaluation, namespace objects, import.meta and import().  Included by js.b.
#
# A module's code runs as a coroutine: first to its Omodinit stop, which
# makes its environment and function declarations; the loader then
# points each import binding at the exporting module's slot (a Timport
# value, followed on every read), and later resumes it to run its body.
# A module whose top level awaits runs as an async function would.
#

Mstatus_new, Mstatus_linking, Mstatus_linked, Mstatus_evaluating, Mstatus_evalasync, Mstatus_evaluated: con iota;

Mod: adt {
	id:	int;
	url:	string;
	code:	ref Code;
	g:	ref Genstate;
	env:	int;
	status:	int;
	err:	V;		# the evaluation's exception, if it threw
	failed:	int;
	imports:	list of (string, string, string);	# (specifier, import name, local name)
	localexports:	list of (string, string);	# (export name, local name)
	indirect:	list of (string, string, string);	# (export name, specifier, import name)
	stars:	list of string;
	requested:	list of string;
	resolved:	list of (string, int);	# specifier to module id
	ns:	int;		# its namespace object, or -1
	meta:	int;
	promise:	int;	# its own code's run, if that is async, or -1
	async:	int;
	inline:	int;	# a page's inline script: its URL is the page's, and not its name
	# (§16.2.1.6: [[DFSIndex]], [[DFSAncestorIndex]], [[CycleRoot]],
	# [[PendingAsyncDependencies]], [[AsyncEvaluationOrder]] (0 unset, -1
	# done), [[AsyncParentModules]], [[TopLevelCapability]]'s promise or -1)
	dfs, anc, root, pending, order:	int;
	parents:	list of int;
	whole:	int;
	wired:	int;	# its imports, and its imports', point where they should; or the pass that is doing it, less than 0
	top:	int;	# the environment of the second global it is of (jsglobal.b), or -1
};
npass := 0;
modtop := -1;	# of the module being parsed (Mod.top)

mods: array of ref Mod;
nmod := 0;
loader: ref fn(referrer, specifier: string): (string, string, string);
# a host's: start fetching these imports of referrer, all at once, before
# the loader asks for them one by one (a page's modules over the network)
prefetcher: ref fn(referrer: string, specifiers: list of string);
# a host that fetches modules itself (a page's: modules.js): import() of
# a specifier and its type, by the script at referrer, module id's if it
# is one; and what it adds to a module's import.meta
importhost: ref fn(spec, kind, referrer: string, id: int): V;
metahost: ref fn(url: string, meta: int);

setloader(l: ref fn(referrer, specifier: string): (string, string, string))
{
	loader = l;
}

markmods()
{
	for(i := 1; i < nmod; i++) {
		m := mods[i];
		if(m == nil)
			continue;
		markgen(m.g);
		marko(m.env);
		marko(m.top);
		markv(m.err);
		marko(m.ns);
		marko(m.meta);
		marko(m.promise);
		marko(m.whole);
		markcode(m.code);
	}
}

modbyurl(url: string): ref Mod
{
	for(i := 1; i < nmod; i++)
		if(mods[i] != nil && mods[i].url == url && !mods[i].inline)
			return mods[i];
	return nil;
}

modlost := 0;	# a module imported could not be had (dn_evalmodule's)

# a specifier (or a module's key), and the type asked for with it, "" if none
splittype(s: string): (string, string)
{
	for(i := 0; i < len s; i++)
		if(s[i] == 0)
			return (s[0:i], s[i+1:]);
	return (s, "");
}

# the default loader: files, relative to the referrer's directory
fileloader(referrer, spec: string): (string, string, string)
{
	(spec, nil) = splittype(spec);
	(referrer, nil) = splittype(referrer);
	url := resolvepath(referrer, spec);
	fd := sys->open(url, Sys->OREAD);
	if(fd == nil)
		return (nil, nil, sys->sprint("cannot load module %s: %r", spec));
	buf := array[0] of byte;
	b := array[65536] of byte;
	for(;;) {
		n := sys->read(fd, b, len b);
		if(n <= 0)
			break;
		nb := array[len buf + n] of byte;
		nb[0:] = buf;
		nb[len buf:] = b[0:n];
		buf = nb;
	}
	return (url, jslex->utf16(buf), nil);
}

resolvepath(referrer, spec: string): string
{
	if(len spec > 0 && spec[0] == '/')
		return cleanpath(spec);
	dir := "";
	for(i := len referrer - 1; i >= 0; i--)
		if(referrer[i] == '/') {
			dir = referrer[0:i+1];
			break;
		}
	return cleanpath(dir + spec);
}

cleanpath(p: string): string
{
	(nil, parts) := sys->tokenize(p, "/");
	out: list of string;
	for(; parts != nil; parts = tl parts) {
		s := hd parts;
		if(s == ".")
			continue;
		if(s == ".." && out != nil && hd out != "..") {
			out = tl out;
			continue;
		}
		out = s :: out;
	}
	r := "";
	for(; out != nil; out = tl out)
		r = "/" + hd out + r;
	if(len p > 0 && p[0] != '/')
		r = r[1:];
	return r;
}

# load a module and (recursively) what it imports; its record
loadmodule(url, src: string, inline: int): ref Mod
{
	m: ref Mod;
	if(!inline && (m = modbyurl(url)) != nil)
		return m;
	if(!inline) {
		(path, kind) := splittype(url);
		if(kind == "json" || kind == "" && len path > 5 && path[len path-5:] == ".json")
			src = "export default " + jsonmodulesource(src) + ";";
		else if(kind == "text")
			src = "export default " + jsonquote(src) + ";";
	}
	m = parsemodule(url, src, inline);
	loadimports(m);
	return m;
}

# a module's record from its source: what it imports is not loaded yet
parsemodule(url, src: string, inline: int): ref Mod
{
	m: ref Mod;
	mt0 := sys->millisec();
	nscripts++;
	scriptchars += len src;
	# its code, if the session has kept it (jspagecode.b)
	keeps := modtop < 0 && pgkeeps(src);
	kc: ref Code;
	kents: array of string;
	prog: ref Node;
	if(keeps)
		(kc, kents) = pgmodule(src, url, nmod + (nmod == 0));
	if(kc == nil) {
		err: string;
		(prog, err) = jsparse->parse(src, 1, 1);
		if(err != nil) {
			tparse += sys->millisec() - mt0;
			throwerr(SyntaxError, url + ": " + err);
		}
	}
	mt1 := sys->millisec();
	tparse += mt1 - mt0;
	if(nmod == 0) {
		mods = array[16] of ref Mod;
		nmod = 1;
	}
	if(nmod == len mods) {
		a := array[2 * nmod] of ref Mod;
		a[0:] = mods;
		mods = a;
	}
	id := nmod++;
	m = ref Mod(id, url, nil, nil, -1, Mstatus_new, undef, 0, nil, nil, nil, nil, nil, nil, -1, -1, -1, 0, inline, 0, 0, -1, 0, 0, nil, -1, 0, modtop);
	mods[id] = m;
	if(kc != nil) {
		m.code = kc;
		m.async = (kc.flags & Casync) != 0;
		pgsetents(m, kents);
	} else
	pick p := prog {
	Program =>
		framedin = modtop >= 0;
		m.code = compilemodule(p, src, id);
		framedin = 0;
		tcompile += sys->millisec() - mt1;
		setfile(m.code, url);
		setmodid(m.code, id);
		m.async = (m.code.flags & Casync) != 0;
		entries(m, p.body);
		if(keeps) {
			pgkeepmod(m.code, src, url, pgmodents(m));
			# (mode 3: what runs is what was kept, read back)
			if(pgmode >= 3 && m.code.pg != nil) {
				(rc, rents) := pgmodule(src, url, id);
				if(rc != nil) {
					m.code = rc;
					pgsetents(m, rents);
				}
			}
		}
	}
	return m;
}

loadimports(m: ref Mod)
{
	url := m.url;
	if(prefetcher != nil && m.requested != nil)
		prefetcher(url, revstrs(m.requested));
	for(l := revstrs(m.requested); l != nil; l = tl l) {
		spec := hd l;
		if(lookupres(m, spec) >= 0)
			continue;
		ld := loader;
		if(ld == nil)
			ld = fileloader;
		(nil, kind) := splittype(spec);
		if(len kind > 0 && kind[0] == 1)	# (HTML 8.1.6.7.3)
			throwerr(SyntaxError, "unknown import attribute " + kind[1:]);
		(rurl, rsrc, lerr) := ld(url, spec);
		if(lerr != nil) {
			if(len lerr > 11 && lerr[0:11] == "cannot load")
				modlost = 1;
			throwerr(TypeError, lerr);
		}
		if(kind != "")
			rurl += "\u0000" + kind;
		dep := modbyurl(rurl);
		if(dep == nil)
			dep = loadmodule(rurl, rsrc, 0);
		m.resolved = (spec, dep.id) :: m.resolved;
	}
}

# a JSON module's source, as an expression the module exports: checked as JSON first
jsonmodulesource(src: string): string
{
	p := ref Jp(src, 0);
	jsonws(p);
	jsonvalue(p);
	jsonws(p);
	if(p.i < len src)
		jsonerr(p);
	return "JSON.parse(" + jsonquote(src) + ")";
}

revstrs(l: list of string): list of string
{
	r: list of string;
	for(; l != nil; l = tl l)
		r = hd l :: r;
	return r;
}

setmodid(c: ref Code, id: int)
{
	c.modid = id;
	for(i := 0; i < len c.funcs; i++)
		setmodid(c.funcs[i], id);
}

lookupres(m: ref Mod, spec: string): int
{
	for(l := m.resolved; l != nil; l = tl l)
		if((hd l).t0 == spec)
			return (hd l).t1;
	return -1;
}

addreq(m: ref Mod, spec: string)
{
	for(l := m.requested; l != nil; l = tl l)
		if(hd l == spec)
			return;
	m.requested = spec :: m.requested;
}

# the import and export entries of a module's statements (§16.2.1.6.1)
entries(m: ref Mod, body: array of ref Node)
{
	imported: list of (string, string, string);
	for(i := 0; i < len body; i++)
		pick x := body[i] {
		Import =>
			addreq(m, x.source);
			for(j := 0; j < len x.specs; j++)
				pick sp := x.specs[j] {
				ImportSpec =>
					imp := sp.imported;
					if(sp.kind == Jsparse->Inamespace)
						imp = "*";
					imported = (x.source, imp, sp.local) :: imported;
				}
		}
	m.imports = imported;
	for(i = 0; i < len body; i++)
		pick x := body[i] {
		Export =>
			if(x.source != nil)
				addreq(m, x.source);
			if(x.all) {
				if(x.allas != nil)
					m.indirect = (x.allas, x.source, "*") :: m.indirect;
				else
					m.stars = x.source :: m.stars;
				continue;
			}
			if(x.default) {
				local := "*default*";
				if(x.decl != nil)
					pick d := x.decl {
					Func =>
						if(d.flags & Jsparse->Fdecl && d.id != nil)
							local = idname(d.id);
					Class =>
						if(d.decl && d.id != nil)
							local = idname(d.id);
					}
				m.localexports = ("default", local) :: m.localexports;
				continue;
			}
			if(x.decl != nil) {
				pick d := x.decl {
				Var =>
					for(l := patnames(x.decl, nil); l != nil; l = tl l)
						m.localexports = (hd l, hd l) :: m.localexports;
				Func =>
					m.localexports = (idname(d.id), idname(d.id)) :: m.localexports;
				Class =>
					m.localexports = (idname(d.id), idname(d.id)) :: m.localexports;
				}
				continue;
			}
			for(j := 0; j < len x.specs; j++)
				pick sp := x.specs[j] {
				ExportSpec =>
					if(x.source != nil) {
						m.indirect = (sp.exported, x.source, sp.local) :: m.indirect;
						continue;
					}
					# a re-export of an import is indirect
					found := 0;
					for(il := imported; il != nil; il = tl il) {
						(src, imp, loc) := hd il;
						if(loc == sp.local) {
							found = 1;
							if(imp == "*")
								m.localexports = (sp.exported, sp.local) :: m.localexports;
							else
								m.indirect = (sp.exported, src, imp) :: m.indirect;
							break;
						}
					}
					if(!found)
						m.localexports = (sp.exported, sp.local) :: m.localexports;
				}
		}
}

# ---- linking ----

# GetExportedNames
exportednames(m: ref Mod, visited: list of int): list of string
{
	if(hasint(visited, m.id))
		return nil;
	visited = m.id :: visited;
	names: list of string;
	for(l := m.localexports; l != nil; l = tl l)
		names = addname(names, (hd l).t0);
	for(il := m.indirect; il != nil; il = tl il)
		names = addname(names, (hd il).t0);
	for(sl := m.stars; sl != nil; sl = tl sl) {
		dep := mods[lookupres(m, hd sl)];
		for(nl := exportednames(dep, visited); nl != nil; nl = tl nl)
			if(hd nl != "default")
				names = addname(names, hd nl);
	}
	return names;
}

addname(l: list of string, s: string): list of string
{
	for(x := l; x != nil; x = tl x)
		if(hd x == s)
			return l;
	return s :: l;
}

# ResolveExport: (module id, local binding name), with "*namespace*" for
# a namespace; id 0: not found; id -1: ambiguous
resolveexport(m: ref Mod, name: string, set: list of (int, string)): (int, string)
{
	for(l := set; l != nil; l = tl l)
		if((hd l).t0 == m.id && (hd l).t1 == name)
			return (0, nil);	# a cycle
	set = (m.id, name) :: set;
	for(el := m.localexports; el != nil; el = tl el)
		if((hd el).t0 == name)
			return (m.id, (hd el).t1);
	for(il := m.indirect; il != nil; il = tl il) {
		(en, spec, imp) := hd il;
		if(en == name) {
			dep := mods[lookupres(m, spec)];
			if(imp == "*")
				return (dep.id, "*namespace*");
			return resolveexport(dep, imp, set);
		}
	}
	if(name == "default")
		return (0, nil);
	starid := 0;
	starname := "";
	for(sl := m.stars; sl != nil; sl = tl sl) {
		dep := mods[lookupres(m, hd sl)];
		(rid, rname) := resolveexport(dep, name, set);
		if(rid == -1)
			return (-1, nil);
		if(rid > 0) {
			if(starid == 0) {
				starid = rid;
				starname = rname;
			} else if(starid != rid || starname != rname)
				return (-1, nil);
		}
	}
	return (starid, starname);
}

# a module's binding slot, by name
modslot(m: ref Mod, name: string): int
{
	pick d := odata[m.env] {
	Env =>
		a := intern(name);
		for(i := 0; i < len d.scope.names; i++)
			if(d.scope.names[i] == a)
				return i;
	}
	return -1;
}

# Link: instantiate every module in the graph, then point the imports
linkmodule(m: ref Mod)
{
	instantiate(m);
	npass++;
	for(l := wire(m, nil); l != nil; l = tl l)
		mods[hd l].wired = 1;
}

instantiate(m: ref Mod)
{
	if(m.status != Mstatus_new)
		return;
	m.status = Mstatus_linking;
	for(l := m.resolved; l != nil; l = tl l)
		instantiate(mods[(hd l).t1]);
	# run the code to its stop: the environment, the function declarations
	c := m.code;
	dummy := newobj(Kord, -1);
	g := ref Genstate(Gstart, c, dummy, nil, 0, -1, -1, undef, 0, undef, m.async, -1, -1, nil, 0, 0);
	m.g = g;
	nb := sp;
	need := nb + c.nregs + 8;
	if(need > len vs)
		growvs(need);
	for(i := 0; i < c.nregs; i++)
		vs[nb+i] = undef;
	if(m.top >= 0)
		vs[nb+Renv] = objv(m.top);
	sp = nb + c.nregs;
	pushframe(Frame(c, nb, 0, -1, 0, g, 1));
	run();
	sp = nb;
	m.env = g.regs[Renv].x;
	m.status = Mstatus_linked;
}

wire(m: ref Mod, done: list of int): list of int
{
	if(m.wired == 1 || m.wired == -npass)
		return done;
	m.wired = -npass;
	done = m.id :: done;
	for(l := m.resolved; l != nil; l = tl l)
		done = wire(mods[(hd l).t1], done);
	# indirect exports must resolve
	for(il := m.indirect; il != nil; il = tl il) {
		(en, nil, nil) := hd il;
		(rid, nil) := resolveexport(m, en, nil);
		if(rid <= 0)
			throwerr(SyntaxError, "the requested module does not provide an export named '" + en + "'");
	}
	for(ml := m.imports; ml != nil; ml = tl ml) {
		(spec, imp, local) := hd ml;
		dep := mods[lookupres(m, spec)];
		slot := modslot(m, local);
		if(imp == "*") {
			oslots[m.env][slot] = objv(namespace(dep));
			continue;
		}
		(rid, rname) := resolveexport(dep, imp, nil);
		if(rid == -1)
			throwerr(SyntaxError, "the requested module contains conflicting star exports for name '" + imp + "'");
		if(rid == 0)
			throwerr(SyntaxError, "the requested module does not provide an export named '" + imp + "'");
		target := mods[rid];
		if(rname == "*namespace*") {
			oslots[m.env][slot] = objv(namespace(target));
			continue;
		}
		ts := modslot(target, rname);
		oslots[m.env][slot] = V(Timport, target.env, real ts);
	}
	return done;
}

# ---- evaluation ----

nasync := 0;	# modules given an [[AsyncEvaluationOrder]]
evstack: list of int;

# Evaluate (§16.2.1.6.1.3): the promise of m's evaluation
evaluatemodule(m: ref Mod): int
{
	if((m.status == Mstatus_evalasync || m.status == Mstatus_evaluated) && m.root >= 0)
		m = mods[m.root];
	if(m.whole >= 0)
		return m.whole;
	pr := newpromise(ipromisector);
	m.whole = pr;
	was := evstack;
	evstack = nil;
	sp0 := sp;
	nf := nframe;
	{
		innerevaluate(m, 0);
	} exception {
	"js:throw" =>
		err := thrown;
		sp = sp0;
		nframe = nf;
		for(; evstack != nil; evstack = tl evstack) {
			x := mods[hd evstack];
			x.status = Mstatus_evaluated;
			x.failed = 1;
			x.err = err;
		}
		evstack = was;
		rejectpromise(pr, err);
		return pr;
	}
	evstack = was;
	if(m.status == Mstatus_evaluated)	# (by now, or before: one imported and done)
		resolvepromise(pr, undef);
	return pr;
}

innerevaluate(m: ref Mod, index: int): int
{
	if(m.status == Mstatus_evalasync || m.status == Mstatus_evaluated) {
		if(m.failed)
			throwv(m.err);
		return index;
	}
	if(m.status == Mstatus_evaluating)
		return index;
	m.status = Mstatus_evaluating;
	m.dfs = m.anc = index++;
	m.pending = 0;
	evstack = m.id :: evstack;
	for(l := revres(m.resolved); l != nil; l = tl l) {
		r := mods[(hd l).t1];
		index = innerevaluate(r, index);
		if(r.status == Mstatus_evaluating) {
			if(r.anc < m.anc)
				m.anc = r.anc;
		} else {
			if(r.root >= 0)
				r = mods[r.root];
			if(r.failed)
				throwv(r.err);
		}
		if(r.order > 0) {
			m.pending++;
			r.parents = m.id :: r.parents;
		}
	}
	if(m.pending > 0 || m.async) {
		m.order = ++nasync;
		if(m.pending == 0)
			executeasync(m);
	} else
		resumegen(m.g, Rnext, undef, -1);
	if(m.dfs == m.anc)
		for(;;) {
			x := mods[hd evstack];
			evstack = tl evstack;
			x.root = m.id;
			if(x.order == 0)
				x.status = Mstatus_evaluated;
			else
				x.status = Mstatus_evalasync;
			if(x == m)
				break;
		}
	return index;
}

executeasync(m: ref Mod)
{
	pr := newpromise(ipromisector);
	m.promise = pr;
	m.g.promise = pr;
	ok := nativefn("", 1, modfulfilled);
	setcap(ok, array[] of {num(real m.id)});
	sp0 := sp;
	push(objv(ok));
	no := nativefn("", 1, modrejected);
	setcap(no, array[] of {num(real m.id)});
	performthen(pr, objv(ok), objv(no), -1);
	sp = sp0;
	asyncstep(m.g, Rnext, undef);
}

modfulfilled(nil: V, nil, nil: int, nil: V, f: int): V
{
	m := mods[int capof(f, 0).n];
	if(m.status == Mstatus_evaluated)
		return undef;	# (failed meanwhile)
	evaluated(m);
	for(l := byorder(ready(m, nil)); l != nil; l = tl l) {
		x := mods[hd l];
		if(x.status == Mstatus_evaluated)
			continue;
		if(x.async) {
			executeasync(x);
			continue;
		}
		sp0 := sp;
		nf := nframe;
		{
			resumegen(x.g, Rnext, undef, -1);
			evaluated(x);
		} exception {
		"js:throw" =>
			err := thrown;
			sp = sp0;
			nframe = nf;
			failmodule(x, err);
		}
	}
	return undef;
}

evaluated(m: ref Mod)
{
	m.order = -1;
	m.status = Mstatus_evaluated;
	if(m.whole >= 0)
		resolvepromise(m.whole, undef);
}

# GatherAvailableAncestors: those that waited for m alone
ready(m: ref Mod, l: list of int): list of int
{
	for(p := m.parents; p != nil; p = tl p) {
		x := mods[hd p];
		if(hasint(l, x.id) || x.root >= 0 && mods[x.root].failed)
			continue;
		if(--x.pending == 0) {
			l = x.id :: l;
			if(!x.async)
				l = ready(x, l);
		}
	}
	return l;
}

byorder(l: list of int): list of int
{
	r: list of int;
	for(; l != nil; l = tl l) {
		b: list of int;
		for(; r != nil && mods[hd r].order < mods[hd l].order; r = tl r)
			b = hd r :: b;
		r = hd l :: r;
		for(; b != nil; b = tl b)
			r = hd b :: r;
	}
	return r;
}

modrejected(nil: V, a, n: int, nil: V, f: int): V
{
	failmodule(mods[int capof(f, 0).n], arg(a, n, 0));
	return undef;
}

failmodule(m: ref Mod, err: V)
{
	if(m.status == Mstatus_evaluated)
		return;
	m.failed = 1;
	m.err = err;
	m.status = Mstatus_evaluated;
	m.order = -1;
	for(p := m.parents; p != nil; p = tl p)
		failmodule(mods[hd p], err);
	if(m.whole >= 0)
		rejectpromise(m.whole, err);
}

revres(l: list of (string, int)): list of (string, int)
{
	r: list of (string, int);
	for(; l != nil; l = tl l)
		r = hd l :: r;
	return r;
}

# run jobs until a promise settles; its rejection is thrown
waitpromise(p: int)
{
	d := promisedata(p);
	while(d.state == Ppending && (jobs != nil || jobstail != nil))
		runjobs1();
	if(d.state == Prejected)
		throwv(d.result);
}

# one job from the queue
runjobs1()
{
	if(jobs == nil) {
		for(; jobstail != nil; jobstail = tl jobstail)
			jobs = hd jobstail :: jobs;
	}
	if(jobs == nil)
		return;
	j := hd jobs;
	jobs = tl jobs;
	njobs--;
	sp0 := sp;
	{
		runjob(j);
	} exception e {
	"js:throw" =>
		reportuncaught(thrown);
	}
	sp = sp0;
}

# a module from source, linked and evaluated (Js->evalmodule)
runmodule(src, url: string, inline: int)
{
	m := loadmodule(url, src, inline);
	linkmodule(m);
	p := evaluatemodule(m);
	promisedata(p).handled = 1;
	waitpromise(p);
}

# ---- namespace objects (§10.4.6) ----

namespace(m: ref Mod): int
{
	if(m.ns >= 0)
		return m.ns;
	h := newobj(Kmodns, -1);
	oflags[h] &= ~Oext;
	odata[h] = ref Data.Prim(num(real m.id));
	defown(h, asymtostrtag, 0, strv("Module"));
	m.ns = h;
	return h;
}

nsmod(h: int): ref Mod
{
	pick d := odata[h] {
	Prim =>
		return mods[int d.v.n];
	}
	return nil;
}

# the namespace's export names, sorted
nsnames(m: ref Mod): array of string
{
	l := exportednames(m, nil);
	r: list of string;
	for(; l != nil; l = tl l) {
		(rid, nil) := resolveexport(m, hd l, nil);
		if(rid > 0)
			r = hd l :: r;
	}
	a := array[len r] of string;
	for(i := 0; r != nil; r = tl r)
		a[i++] = hd r;
	for(i = 1; i < len a; i++) {
		x := a[i];
		j := i - 1;
		while(j >= 0 && a[j] > x) {
			a[j+1] = a[j];
			j--;
		}
		a[j+1] = x;
	}
	return a;
}

nsvalue(m: ref Mod, name: string): V
{
	(rid, rname) := resolveexport(m, name, nil);
	if(rid <= 0)
		return undef;
	t := mods[rid];
	if(rname == "*namespace*")
		return objv(namespace(t));
	slot := modslot(t, rname);
	v := oslots[t.env][slot];
	if(v.t == Timport)
		v = oslots[v.x][int v.n];
	if(v.t == Tempty)
		throwerr(ReferenceError, "cannot access '" + name + "' before initialization");
	return v;
}

isnsname(m: ref Mod, name: string): int
{
	(rid, nil) := resolveexport(m, name, nil);
	return rid > 0;
}

modnsgetown(h, k: int): (int, ref Desc)
{
	if(issymkey(k)) {
		(ok, v, a) := getownprop(h, k);
		if(!ok)
			return (0, nil);
		return (1, ref Desc(Hvalue|Hwrite|Henum|Hconf, v, undef, undef, a));
	}
	m := nsmod(h);
	name := keystr(k);
	if(!isnsname(m, name))
		return (0, nil);
	v := nsvalue(m, name);
	return (1, ref Desc(Hvalue|Hwrite|Henum|Hconf, v, undef, undef, Awrite|Aenum));
}

modnsdefine(h, k: int, d: ref Desc): int
{
	if(issymkey(k))
		return ordinarydefine(h, k, d);
	(found, cur) := modnsgetown(h, k);
	if(!found)
		return 0;
	if((d.has & Hconf) && (d.attrs & Aconf))
		return 0;
	if((d.has & Henum) && (d.attrs & Aenum) == 0)
		return 0;
	if(isaccdesc(d))
		return 0;
	if((d.has & Hwrite) && (d.attrs & Awrite) == 0)
		return 0;
	if(d.has & Hvalue)
		return samevalue(d.value, cur.value);
	return 1;
}

modnsdelete(h, k: int): int
{
	if(issymkey(k)) {
		(found, d) := getown(h, k);
		if(!found)
			return 1;
		if((d.attrs & Aconf) == 0)
			return 0;
		removeown(h, k);
		return 1;
	}
	return !isnsname(nsmod(h), keystr(k));
}

modnsownkeys(h: int): array of int
{
	names := nsnames(nsmod(h));
	r := array[len names + 1] of int;
	for(i := 0; i < len names; i++)
		r[i] = strkey(names[i]);
	r[len names] = asymtostrtag;
	return r;
}

# ---- import.meta and import() ----

importmeta(c: ref Code): V
{
	if(c.modid <= 0)
		throwerr(SyntaxError, "import.meta outside a module");
	m := mods[c.modid];
	if(m.meta < 0) {
		m.meta = newobj(Kord, -1);
		defown(m.meta, intern("url"), Adefault, strv(m.url));
		if(metahost != nil)
			metahost(m.url, m.meta);
	}
	return objv(m.meta);
}

# import(specifier, options): a promise for the namespace
dynimport(spec, opts: V): V
{
	pr := newpromise(ipromisector);
	sp0 := sp;
	push(objv(pr));
	referrer := refersto(code);
	{
		s := tostring(spec);
		kind := "";
		if(opts.t != Tundef) {
			if(opts.t != Tobj)
				typeerr("the second argument to import() must be an object");
			w := getv(opts, intern("with"));
			if(w.t != Tundef) {
				if(w.t != Tobj)
					typeerr("the 'with' option to import() must be an object");
				ks := ownkeys(w.x);
				for(i := 0; i < len ks; i++) {
					if(issymkey(ks[i]))
						continue;
					if(ownenum(w.x, ks[i])) {
						v := get(w.x, ks[i], w);
						if(v.t != Tstr)
							typeerr("import attribute values must be strings");
						if(keystr(ks[i]) == "type")
							kind = str(v.x);
						else if(importhost != nil)
							typeerr("import attribute '" + keystr(ks[i]) + "' is not supported");
					}
				}
			}
		}
		if(importhost != nil) {
			v := importhost(s, kind, referrer, code.modid);
			sp = sp0;
			return v;
		}
		if(kind != "")
			s += "\u0000" + kind;
		# load, link and evaluate in a job of its own, after the caller
		f := nativefn("", 0, importjob);
		setcap(f, array[] of {objv(pr), strv(s), strv(referrer)});
		enqueue(ref Job.Call(objv(f), nil));
	} exception e {
	"js:throw" =>
		rejectpromise(pr, thrown);
	}
	sp = sp0;
	return objv(pr);
}

importjob(nil: V, nil, nil: int, nil: V, f: int): V
{
	pr := capof(f, 0).x;
	spec := str(capof(f, 1).x);
	referrer := str(capof(f, 2).x);
	{
		ld := loader;
		if(ld == nil)
			ld = fileloader;
		(nil, kind) := splittype(spec);
		(url, src, err) := ld(referrer, spec);
		if(err != nil)
			throwerr(TypeError, err);
		if(kind != "")
			url += "\u0000" + kind;
		m := loadmodule(url, src, 0);
		linkmodule(m);
		whole := evaluatemodule(m);
		# resolve when its evaluation does
		ns := namespace(m);
		ok := nativefn("", 1, returnvalue);
		setcap(ok, array[] of {objv(ns)});
		(res, rej) := resolvingfns(pr);
		performthencap(whole, objv(ok), undef, pr, objv(res), objv(rej));
	} exception e {
	"js:throw" =>
		rejectpromise(pr, thrown);
	}
	return undef;
}
