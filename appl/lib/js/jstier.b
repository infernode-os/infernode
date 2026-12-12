#
# jstier.b - the engine's half of the compiled tier.  Included by js.b.
#
# The tier itself, which makes Dis code from a function's operations, is
# the module Jsjit (jsjit.b, jsjit.m).  It is loaded here, and only when
# the embedder has asked for compiled code: Js->jit(n) with n >= 0.
# Nothing in the environment or in a script turns it on, and jitnever()
# (an engine that is to run a page's scripts: jsdom.b) turns it off for
# good.  What is here counts toward compiling a function, hands the
# tier what it may read of it, and runs what it made.
#

jsjit: Jsjit;
jitthreshold := -1;	# calls and backward jumps before compiling; -1: never
jiton := 0;		# jitthreshold >= 0: the loop counts
jitlocked := 0;		# jitnever(): not to be turned on
jitok := -1;		# 1 ready, 0 cannot, -1 not tried
jitst: ref Jitst;
jitlast: ref Code;	# whose arrays jitst has

# Js->jit: when to compile (calls and loop iterations), -1 for never
jit(n: int)
{
	if(jitlocked)
		n = -1;
	jitthreshold = n;
	jiton = n >= 0;
}

# this engine compiles nothing, whatever is asked of it later
jitnever()
{
	jitlocked = 1;
	jit(-1);
}

jitstats(): (int, int)
{
	if(jsjit == nil)
		return (0, 0);
	return jsjit->stats();
}

jitinit(): int
{
	if(jitok >= 0)
		return jitok;
	jitok = 0;
	if(!jiton)
		return 0;
	jsjit = load Jsjit Jsjit->PATH;
	if(jsjit == nil || jsjit->init() != nil)
		return 0;
	jitst = ref Jitst(vs, 0, nil, nil, nil, nil, nil, nil, nil, nil, nil, nil, array[Inlmax] of V, nil, nil, nil);
	jitok = 1;
	return 1;
}

# count toward compiling c; compile it when it is hot
jithot(c: ref Code)
{
	if(c.jitstate != 0 || !jiton)
		return;
	if(++c.jitn < jitthreshold)
		return;
	if(jitinit() == 0 || jitcompile(c) == 0)
		c.jitstate = -1;
}

# what the tier may read of c
jitfn(c: ref Code): ref Jitfn
{
	return ref Jitfn(c.name, c.ops, c.consts, c.nregs, c.nparams, c.flags, c.ics != nil, nil);
}

jitcompile(c: ref Code): int
{
	if(c.ops == nil || c.lazy != nil)
		return 0;
	f := jitfn(c);
	callee: array of ref Code;
	if(c.calltarget != nil) {
		# the calls that have reached one plain function: it may go in line
		ops := c.ops;
		for(pc := 0; pc < len ops; pc += oplen(ops[pc])) {
			if(ops[pc] != Ocall || (h := c.calltarget[pc]) <= 0 || okind[h] != Kfunc)
				continue;
			pick d := odata[h] {
			Func =>
				cc := d.code;
				if(cc.lazy != nil || cc == c || cc.allreg >= 0 || cc.ops == nil)
					continue;
				if(callee == nil) {
					callee = array[len ops] of ref Code;
					f.calls = array[len ops] of ref Jitinl;
				}
				callee[pc] = cc;
				f.calls[pc] = ref Jitinl(h, d.env, jitfn(cc));
			}
		}
	}
	(jc, ent, sites) := jsjit->compile(f);
	if(jc == nil)
		return 0;
	c.jit = jc;
	c.jitent = ent;
	jitany = 1;
	if(len sites > 0) {
		js := ref Jitsites(array[len sites] of array of ref Shape, array[len sites] of array of int, array[len sites] of array of int);
		for(i := 0; i < len sites; i++) {
			cc := callee[sites[i]];
			js.ics[i] = cc.ics;
			js.icslot[i] = cc.icslot;
			js.icgen[i] = cc.icgen;
		}
		c.jitsites = js;
		jitlast = nil;	# (st's arrays are this code's again)
	}
	c.jitstate = 1;
	return 1;
}

# run compiled code from pc, which jitent says is compiled; the pc to go on from
jitrun(c: ref Code, pc: int, base: int): int
{
	# (each assigned only when it has changed: an assignment counts a
	# reference, a comparison does not)
	st := jitst;
	st.base = base;
	if(jitlast != c) {
		jitlast = c;
		st.consts = c.consts;
		st.ics = c.ics;
		st.icslot = c.icslot;
		st.icgen = c.icgen;
		if(c.jitsites != nil) {
			st.sics = c.jitsites.ics;
			st.sicslot = c.jitsites.icslot;
			st.sicgen = c.jitsites.icgen;
		}
	}
	if(st.vs != vs)
		st.vs = vs;
	if(st.oshape != oshape) {
		st.oshape = oshape;
		st.oslots = oslots;
		st.okind = okind;
		st.onelem = onelem;
		st.oelems = oelems;
		st.oproto = oproto;
	}
	r := c.jit->run(st, pc);
	if(r < 0) {
		# a function inlined at a call left at one of its operations
		r = -r - 1;
		return jitdeopt(r >> 8, r & 16rFF);
	}
	return r;
}

# the function inlined at the call at cpc stopped at its pc cp: it gets
# the frame the call would have made, its registers from st.inl, and the
# interpreter goes on in it; the pc to go on from
jitdeopt(cpc, cp: int): int
{
	f := vs[base+ops[cpc+2]];
	pick d := odata[f.x] {
	Func =>
		cc := d.code;
		dst := base + ops[cpc+1];
		nb := base + code.nregs;
		need := nb + cc.nregs + 8;
		if(need > len vs)
			growvs(need);
		vs[nb:] = jitst.inl[0:cc.nregs];
		frames[nframe-1].pc = cpc + 6;
		pushframe(Frame(cc, nb, cp, dst, 0, nil, 0));
		resume();
		return pc;
	}
	raise "js: jitdeopt: not a function";
}
