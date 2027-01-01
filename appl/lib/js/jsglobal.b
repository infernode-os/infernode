# jsglobal.b - a second global object, for a script that is not the
# page's own: that of a frame of the page's origin.  Part of js.b.
#
# Its scripts run in the page's engine, with the page's intrinsics: what
# they have of their own is where a name they do not declare is looked
# for.  Such a script is compiled (jscomp.b's framedin) with every name
# found in none of its scopes left to be found as it runs, along its
# environments, as one within a with statement is; the last of those is
# this global's, a Data.Env whose lex says so: the object of the names
# its scripts' let, const and class declare, then withobj, the global
# object, and nothing past it.  Its one slot is what this is: the
# object the scripts see, which may not be the one that is asked.
#
# A name not declared costs a search each time, where the page's own
# have a cache.

# the environment of a global object, whose scripts see it as this
framedenv(o: int, this: V): int
{
	e := newobj(Kenv, -1);
	odata[e] = ref Data.Env(nil, o, newobj(Kord, -1));
	oslots[e] = array[] of {this};
	return e;
}

# the environment of the global that e is in
topenv(e: int): int
{
	while(oproto[e] >= 0)
		e = oproto[e];
	return e;
}

# what this is to sloppy code whose environment is e
globalof(e: int): V
{
	for(; e >= 0; e = oproto[e])
		pick d := odata[e] {
		Env =>
			if(d.lex >= 0)
				return oslots[e][0];
		}
	return objv(iglobal);
}

getframed(found, o, a, typeofop: int): V
{
	if(found == Fnone) {
		if(!typeofop)
			throwerr(ReferenceError, atomstr[a] + " is not defined");
		return undef;
	}
	v := get(o, a, objv(o));
	if(found == Flex && v.t == Tempty)
		tdzerr(a);
	return v;
}

# (a const's name is not configurable; until it has its value it can be written)
setframed(found, o, a: int, v: V, strict, init: int)
{
	case found {
	Flex =>
		at := ownattrs(o, a);
		if(init) {
			if((at & Aconf) == 0)
				defineown(o, a, datadesc(v, Aenum));
			else
				set(o, a, v, objv(o));
			return;
		}
		if(get(o, a, objv(o)).t == Tempty)
			tdzerr(a);
		if((at & Aconf) == 0)
			typeerr("assignment to constant variable '" + atomstr[a] + "'");
		set(o, a, v, objv(o));
	Fnone =>
		if(strict && !init)
			throwerr(ReferenceError, atomstr[a] + " is not defined");
		createdata(o, a, v);
	* =>
		if(!set(o, a, v, objv(o)) && strict)
			typeerr("cannot assign to read only property '" + atomstr[a] + "'");
	}
}

# GlobalDeclarationInstantiation, there
framedinit(g: ref Gdecl)
{
	e := envreg();
	pick d := odata[e] {
	Env =>
		framedvars(d, g);
		names := catint(g.lets, g.consts);
		for(i := 0; i < len names; i++)
			if(hasown(d.lex, names[i]) || framedfixed(d.withobj, names[i]))
				throwerr(SyntaxError, "identifier '" + atomstr[names[i]] + "' has already been declared");
		w := d.withobj;
		for(i = 0; i < len g.annexb; i++) {
			a := g.annexb[i];
			if(!hasown(d.lex, a) && !inlist(names, a) && !hasown(w, a))
				definevar(w, a);
		}
		for(i = 0; i < len g.funcs; i++) {
			(a, nil) := g.funcs[i];
			at := ownattrs(w, a);
			if(at < 0 || (at & Aconf))
				defineown(w, a, datadesc(undef, Awrite|Aenum));
			else if((at & (Awrite|Aenum)) != (Awrite|Aenum))
				typeerr("cannot declare global function " + atomstr[a]);
		}
		for(i = 0; i < len g.vars; i++)
			if(!hasown(w, g.vars[i]))
				definevar(w, g.vars[i]);
		for(i = 0; i < len g.lets; i++)
			addprop(d.lex, g.lets[i], Awrite|Aenum|Aconf, empty);
		for(i = 0; i < len g.consts; i++)
			addprop(d.lex, g.consts[i], Awrite|Aenum, empty);
	}
}

framedfixed(o, a: int): int
{
	at := ownattrs(o, a);
	return at >= 0 && (at & Aconf) == 0;
}

# a var or function may not have a let's name
framedvars(d: ref Data.Env, g: ref Gdecl)
{
	for(i := 0; i < len g.vars; i++)
		if(hasown(d.lex, g.vars[i]))
			throwerr(SyntaxError, "identifier '" + atomstr[g.vars[i]] + "' has already been declared");
	for(i = 0; i < len g.funcs; i++)
		if(hasown(d.lex, g.funcs[i].t0))
			throwerr(SyntaxError, "identifier '" + atomstr[g.funcs[i].t0] + "' has already been declared");
}

# src, a script, in the global whose environment is e; refer, what import() in it is of if not file
runframed(e: int, src, file, refer: string): V
{
	(prog, err) := jsparse->parse(src, 0, 0);
	if(err != nil)
		throwerr(SyntaxError, file + ":" + err + near(src, err));
	pick p := prog {
	Program =>
		framedin = 1;
		c := compilescript(p, src, 0, 0);
		framedin = 0;
		setfile(c, file);
		if(refer != nil)
			setrefer(c, refer);
		keepcode(c);
		nb := sp;
		need := nb + c.nregs + 8;
		if(need > len vs)
			growvs(need);
		for(i := 0; i < c.nregs; i++)
			vs[nb+i] = undef;
		vs[nb+Rthis] = oslots[e][0];
		vs[nb+Renv] = objv(e);
		sp = nb + c.nregs;
		pushframe(Frame(c, nb, 0, -1, 0, nil, 1));
		return run();
	}
	return undef;
}
