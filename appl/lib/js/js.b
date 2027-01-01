implement Js;

#
# A JavaScript realm: the engine of docs/JS-ENGINE.md.
#
# The source is split into fragments included here, so that all of it
# is one module, whose globals (the heap's tables, the value stack) the
# whole engine reaches directly.  Each loaded instance is a realm.
#
#	jsval.b		values, strings, keys, shapes, own properties, the collector
#	jsobj.b		the object internal methods, conversions, comparisons
#	jsops.b		the bytecode
#	jscomp.b	the compiler
#	jsvm.b		the interpreter
#	jsrt.b		generators, promises, iteration, eval
#	jsbuiltin.b	the realm's intrinsics; Object, Function, errors, Symbol, Boolean, globals
#	jsarray.b	Array
#	jsstring.b	String, Number, Math, JSON
#	jscoll.b	Map, Set, weak collections, Promise, Reflect, iterators, generators
#	jsdom.b		a web page's realm: the DOM's natives, the event loop, fetching
#

include "sys.m";
	sys: Sys;

include "math.m";
	math: Math;

include "daytime.m";
	daytime: Daytime;

include "keyring.m";
	keyring: Keyring;
	IPint, RSAsk: import keyring;

include "unorm.m";
	unorm: Unorm;


include "jslex.m";
	jslex: Jslex;

include "jsparse.m";
	jsparse: Jsparse;
	Node, Kvar, Klet, Kconst, Kusing, Kawaitusing: import jsparse;

include "jsre.m";
	jsre: Jsre;

include "js.m";

include "web/dom.m";
	dom: Dom;
	Doc: import dom;
include "web/csp.m";
	csp: Csp;
include "jspq.m";
	jspq: Jspq;

include "web/originfs.m";
	originfs: Originfs;


include "jsjit.m";

include "filter.m";
	inflate, deflate: Filter;

include "jsval.b";
include "jsobj.b";
include "jsopc.b";
include "jsops.b";
include "jscomp.b";
include "jsvm.b";
include "jsrt.b";
include "jsglobal.b";
include "jsbuiltin.b";
include "jsarray.b";
include "jsstring.b";
include "jsv8math.b";
include "jscoll.b";
include "jsregexp.b";
include "jsdate.b";
include "jsproxy.b";
include "jsbigint.b";
include "jscrypt.b";
include "jsflate.b";
include "jstyped.b";
include "jsiter.b";
include "jsdispose.b";
include "jsmod.b";
include "jsdom.b";
include "jsimage.b";
include "jspagecode.b";
include "jstier.b";

output: ref fn(s: string);

init(): string
{
	sys = load Sys Sys->PATH;
	math = load Math Math->PATH;
	jslex = load Jslex Jslex->PATH;
	jsparse = load Jsparse Jsparse->PATH;
	jsre = load Jsre Jsre->PATH;
	unorm = load Unorm Unorm->PATH;
	if(math == nil || unorm == nil || jslex == nil || jsparse == nil || jsre == nil)
		return sys->sprint("cannot load the engine's modules: %r");
	unorm->init();
	jslex->init();
	jsparse->init();
	jsre->init();
	resetstate();
	valinit();
	strinit();
	atominit();
	objinit();
	shapeinit();
	vminit();
	{
		realminit();
	} exception e {
	"js:throw" =>
		return "making the realm: " + showexc(thrown);
	}
	return nil;
}

# a module instance may be made a fresh realm again: everything starts over
resetstate()
{
	nstr = 0;
	nsfree = 0;
	strsince = 0;
	natom = 0;
	(pgmode, pgtab, pgstamp, pgloc, pgrec) = (0, nil, nil, nil, 0);
	nobj = 0;
	nofree = 0;
	objsince = 0;
	gcwanted = 0;
	gcstress = 0;
	gcobjlimit = 100000;
	gcstrlimit = 200000;
	nmark = 0;
	ncollect = 0;
	nintr = 0;
	intr = nil;
	sp = 0;
	nframe = 0;
	pc = 0;
	base = 0;
	ops = nil;
	code = nil;
	thrown = V(0, 0, 0.0);
	genreturning = 0;
	jobs = nil;
	jobstail = nil;
	running = nil;
	njobs = 0;
	gens = nil;
	rootstk = nil;
	globalcodes = nil;
	glex = nil;
	glexgen = 0;
	glexconst = nil;
	glexconsts = nil;
	symregistry = nil;
	joining = nil;
	mapiterators = 0;
	cs = nil;
	cscope = nil;
	completion = -1;
	pendinglabels = nil;
	envdepth = 0;
	output = nil;
	mods = nil;
	nmod = 0;
	loader = nil;
	hostfns = nil;
}

# ---- the sampling profiler ----

Sample: adt {
	code:	ref Code;
	pc:	int;
	native:	string;
	gc:	int;		# collecting
};

profms := 0;
samples: list of ref Sample;
nsamples := 0;
collecting := 0;

profile(ms: int)
{
	profms = ms;
	if(ms > 0) {
		samples = nil;
		nsamples = 0;
		spawn sampler(ms);
	}
}

tasksince := 0;		# when the task running began (sys->millisec), or 0
longtask: ref fn(s: string);	# told where a long task spends its time

sampler(ms: int)
{
	reported := 0;
	while(profms == ms) {
		sys->sleep(ms);
		if(tasksince != 0 && sys->millisec() - tasksince > 8000 && reported != tasksince && longtask != nil) {
			reported = tasksince;
			longtask(profiled(20));
		}
		if(nsamples < 200000) {
			samples = ref Sample(code, pc, lastnative, collecting) :: samples;
			nsamples++;
		}
	}
}

profiled(n: int): string
{
	# by function, then by line within the hottest
	byfn: list of (ref Code, int);
	gcs := 0;
	natives: list of (string, int);
	for(l := samples; l != nil; l = tl l) {
		s := hd l;
		if(s.gc) {
			gcs++;
			continue;
		}
		natives = bump(natives, s.native);
		for(f := byfn; f != nil; f = tl f)
			if((hd f).t0 == s.code)
				break;
		if(f == nil)
			byfn = (s.code, 1) :: byfn;
		else {
			r: list of (ref Code, int);
			for(f = byfn; f != nil; f = tl f)
				if((hd f).t0 == s.code)
					r = ((hd f).t0, (hd f).t1 + 1) :: r;
				else
					r = hd f :: r;
			byfn = r;
		}
	}
	out := sys->sprint("%d samples, %d collecting\n", nsamples, gcs);
	for(i := 0; i < n && byfn != nil; i++) {
		best := hd byfn;
		for(f := tl byfn; f != nil; f = tl f)
			if((hd f).t1 > best.t1)
				best = hd f;
		r: list of (ref Code, int);
		for(f = byfn; f != nil; f = tl f)
			if((hd f).t0 != best.t0)
				r = hd f :: r;
		byfn = r;
		(c, k) := best;
		name := "?";
		place := "";
		if(c != nil) {
			name = c.name;
			if(name == nil || name == "")
				name = "<anonymous>";
			place = codeplace(c, firstpc(c, samples));
		}
		out += sys->sprint("%6d %s %s\n", k, name, place);
	}
	for(i = 0; i < 5 && natives != nil; i++) {
		best := hd natives;
		for(nl := tl natives; nl != nil; nl = tl nl)
			if((hd nl).t1 > best.t1)
				best = hd nl;
		r: list of (string, int);
		for(nl = natives; nl != nil; nl = tl nl)
			if((hd nl).t0 != best.t0)
				r = hd nl :: r;
		natives = r;
		out += sys->sprint("  native last called %s: %d\n", best.t0, best.t1);
	}
	return out;
}

bump(l: list of (string, int), s: string): list of (string, int)
{
	r: list of (string, int);
	found := 0;
	for(; l != nil; l = tl l)
		if((hd l).t0 == s) {
			r = (s, (hd l).t1 + 1) :: r;
			found = 1;
		} else
			r = hd l :: r;
	if(!found)
		r = (s, 1) :: r;
	return r;
}

# a pc of c's that was sampled, for its place
firstpc(c: ref Code, l: list of ref Sample): int
{
	for(; l != nil; l = tl l)
		if((hd l).code == c)
			return (hd l).pc + 1;
	return 0;
}

lazymin := 16 * 1024;	# (Jsparse's, which has no way to ask)

lazy(minlen: int)
{
	lazymin = minlen;
	jsparse->setlazy(minlen);
}

skim(mode: int)
{
	jsparse->setskim(mode);
}

stress(n: int)
{
	gcstress = n;
	if(n > 0) {
		gcobjlimit = n;
		gcstrlimit = n;
	}
}

setoutput(out: ref fn(s: string))
{
	output = out;
}

emitout(s: string)
{
	if(output != nil)
		output(s);
	else
		sys->print("%s\n", runes(s));
}

# a UTF-16 string as Limbo's runes: a surrogate pair is one character
# (printed as it was, each half was U+FFFD); a half alone stays
runes(s: string): string
{
	for(i := 0; i < len s; i++)
		if(s[i] >= 16rD800 && s[i] <= 16rDBFF)
			break;
	if(i == len s)
		return s;
	r := s[0:i];
	for(; i < len s; i++) {
		c := s[i];
		if(c >= 16rD800 && c <= 16rDBFF && i+1 < len s && s[i+1] >= 16rDC00 && s[i+1] <= 16rDFFF) {
			c = 16r10000 + ((c - 16rD800) << 10) + (s[i+1] - 16rDC00);
			i++;
		}
		r[len r] = c;
	}
	return r;
}

evalscript(src, name: string): (string, string)
{
	sp0 := sp;
	nf := nframe;
	{
		(c, err, nil, nil) := scriptcode(src, name);
		if(err != nil)
			return (nil, "SyntaxError: " + name + ":" + err);
		keepcode(c);
		v := runcode(c);
		r := display(v);
		runjobs();
		sp = sp0;
		return (r, nil);
	} exception e {
	"js:throw" =>
		sp = sp0;
		nframe = nf;
		ex := showexc(thrown);
		{
			runjobs();
		} exception {
		"js:throw" =>
			;
		}
		return (nil, ex);
	}
	return (nil, "internal: not a program");
}

evalmodule(src, url: string): (string, string)
{
	sp0 := sp;
	nf := nframe;
	{
		runmodule(src, url, 0);
		runjobs();
		sp = sp0;
		return ("undefined", nil);
	} exception e {
	"js:throw" =>
		sp = sp0;
		nframe = nf;
		ex := showexc(thrown);
		{
			runjobs();
		} exception {
		"js:throw" =>
			;
		}
		return (nil, ex);
	}
	return (nil, nil);
}

# ---- the host's functions ----

hostfns: array of ref fn(args: array of string): string;

deffn(path: string, f: ref fn(args: array of string): string)
{
	idx := len hostfns;
	nf := array[idx + 1] of ref fn(args: array of string): string;
	nf[0:] = hostfns;
	nf[idx] = f;
	hostfns = nf;
	(o, name) := pathobj(path, 1);
	h := nativefn(name, 0, hostcall);
	setcap(h, array[] of {num(real idx)});
	defown(o, intern(name), Awrite|Aconf, objv(h));
}

# the object path's last name is in, and that name; objects on the way
# made if make is set, else -1 if one is missing
pathobj(path: string, make: int): (int, string)
{
	o := iglobal;
	for(;;) {
		for(i := 0; i < len path; i++)
			if(path[i] == '.')
				break;
		if(i == len path)
			return (o, path);
		k := intern(path[0:i]);
		v := get(o, k, objv(o));
		if(v.t != Tobj) {
			if(!make)
				return (-1, nil);
			v = objv(newplain());
			defown(o, k, Awrite|Aconf, v);
		}
		o = v.x;
		path = path[i+1:];
	}
}

hostcall(nil: V, a, n: int, nil: V, f: int): V
{
	idx := int capof(f, 0).n;
	args := array[n] of string;
	for(i := 0; i < n; i++)
		args[i] = fromjs(tostring(vs[a+i]));
	return strv(tojs(hostfns[idx](args)));
}

callfn(path: string, args: array of string): (string, string)
{
	sp0 := sp;
	nf := nframe;
	{
		(o, name) := pathobj(path, 0);
		if(o < 0)
			return (nil, nil);
		fv := get(o, intern(name), objv(o));
		if(fv.t != Tobj || (oflags[fv.x] & Ocallable) == 0)
			return (nil, nil);
		va := array[len args] of V;
		for(i := 0; i < len args; i++)
			va[i] = strv(tojs(args[i]));
		r := display(call(fv, objv(o), va));
		runjobs();
		sp = sp0;
		return (r, nil);
	} exception {
	"js:throw" =>
		sp = sp0;
		nframe = nf;
		return (nil, showexc(thrown));
	}
}

# the file a script's code (and its functions') came from: import() resolves against it
setfile(c: ref Code, name: string)
{
	c.file = name;
	for(i := 0; i < len c.funcs; i++)
		setfile(c.funcs[i], name);
}

# what an import() in c is of (Code.refer)
setrefer(c: ref Code, u: string)
{
	c.refer = u;
	for(i := 0; i < len c.funcs; i++)
		setrefer(c.funcs[i], u);
}

# and in c, code its caller made of a string: what one in that is
refersto(c: ref Code): string
{
	if(c.refer != nil)
		return c.refer;
	if(c.modid > 0)
		return mods[c.modid].url;
	return c.file;
}

# the same of what is making a string into code now
madeby(): string
{
	if(jobrefer != nil || nframe == 0)
		return jobrefer;
	return refersto(code);
}

# a script's code, kept for its template objects' sake while it may run again
keepcode(c: ref Code)
{
	n := array[len globalcodes + 1] of ref Code;
	n[0:] = globalcodes;
	n[len globalcodes] = c;
	globalcodes = n;
}

# a value as the shell shows it
display(v: V): string
{
	case v.t {
	Tstr =>
		return str(v.x);
	Tobj =>
		{
			return tostring(v);
		} exception {
		"js:throw" =>
			return "[object]";
		}
	}
	{
		return tostring(v);
	} exception {
	"js:throw" =>
		return show(v);
	}
	return show(v);
}

# an uncaught exception, as "Name: message"
showexc(v: V): string
{
	if(v.t == Tobj) {
		{
			n := getv(v, aname);
			m := getv(v, amessage);
			ns := "Error";
			if(n.t == Tstr)
				ns = str(n.x);
			if(m.t == Tstr && slen[m.x] > 0)
				return ns + ": " + str(m.x);
			if(n.t == Tstr)
				return ns;
		} exception {
		"js:throw" =>
			;
		}
	}
	{
		return "uncaught " + tostring(v);
	} exception {
	"js:throw" =>
		return "uncaught " + show(v);
	}
	return "uncaught exception";
}

# A lazy function's code holds what compiling it needs, which holds
# the code again (its compile's function list): a cycle only the
# collector frees, so a realm with lazy functions waited for an idle
# emulator to go.  Dropped when the realm is.
unlazy(c: ref Code)
{
	if(c == nil)
		return;
	c.lazy = nil;
	if(c.pg != nil && (s := c.pg.scr.shadow) != nil) {
		c.pg.scr.shadow = nil;
		unlazy(s);
	}
	for(i := 0; i < len c.funcs; i++)
		unlazy(c.funcs[i]);
}

shutdown()
{
	(pgmode, pgtab, pgstamp, pgloc) = (0, nil, nil, nil);
	for(i := 0; i < len globalcodes; i++)
		unlazy(globalcodes[i]);
	for(i = 0; i < nmod && i < len mods; i++)
		if(mods[i] != nil)
			unlazy(mods[i].code);
	okind = nil;
	oflags = nil;
	oshape = nil;
	ostamp = nil;
	oproto = nil;
	oslots = nil;
	oelems = nil;
	onelem = nil;
	oalen = nil;
	odata = nil;
	omark = nil;
	ofree = nil;
	sflat = nil;
	sleft = nil;
	sright = nil;
	slen = nil;
	satom = nil;
	smark = nil;
	sfree = nil;
	atomstr = nil;
	atomsh = nil;
	atomsym = nil;
	atomidx = nil;
	atomhash = nil;
	vs = nil;
	frames = nil;
	jobs = nil;
	jobstail = nil;
	njobs = 0;
	unhandled = nil;
	latehandled = nil;
	gens = nil;
	globalcodes = nil;
	glex = nil;
	code = nil;
	ops = nil;
	cs = nil;
	cscope = nil;
	scopemap = nil;
	rootshape = nil;
	output = nil;
	intr = nil;
	markstk = nil;
	rootstk = nil;
	# the compiled tier's: jitst would otherwise keep the whole realm
	# for the collector to find (a busy emulator seldom runs it)
	jitst = nil;
	jitlast = nil;
	# a host's functions: a realm's own (a page's loader) would make it
	# a cycle only the collector frees
	loader = nil;
	prefetcher = nil;
	importhost = nil;
	fixedprotos = nil;
	metahost = nil;
	nasync = 0;
	evstack = nil;
	longtask = nil;
	hostfns = nil;
	jsjit = nil;
	jitok = -1;
	# what else is large, and waited for the collector: the patterns
	# parsed, Unicode's tables, code kept to be used again
	patcache = nil;
	(jsre, jslex, jsparse) = (nil, nil, nil);
	spareops = array[Nspare] of array of int;	# (a module instance may be made a fresh realm again)
	sparepos = array[Nspare] of array of int;
	nspare = 0;
	(linesof, symregistry) = (nil, nil);
	(iwi, iws, iwr) = (nil, nil, nil);
	(pgi, pgs, pgm) = (nil, nil, nil);
	img = nil;
	(markmore, markspare) = (nil, nil);
	(glexconst, glexconsts) = (nil, nil);
	(mods, nmod) = (nil, 0);
	curtab = nil;
}

test262()
{
	h := newplain();
	keep(h);
	defown(iglobal, intern("$262"), Awrite|Aconf, objv(h));
	value(h, "global", objv(iglobal));
	method(h, "evalScript", 1, t262_evalscript);
	method(h, "gc", 0, t262_gc);
	method(h, "disasm", 1, t262_disasm);
	method(h, "createRealm", 0, t262_createrealm);
	method(h, "detachArrayBuffer", 1, t262_detach);
	dda := nativefn("IsHTMLDDA", 0, t262_dda);
	oflags[dda] |= Ohtmldda;
	value(h, "IsHTMLDDA", objv(dda));
	agent := newplain();
	value(h, "agent", objv(agent));
}

t262_disasm(nil: V, a, n: int, nil: V, nil: int): V
{
	f := arg(a, n, 0);
	if(f.t != Tobj || okind[f.x] != Kfunc)
		typeerr("disasm: not a script function");
	pick d := odata[f.x] {
	Func =>
		return strv(disasm(d.code));
	}
	return undef;
}

disasm(c: ref Code): string
{
	r := sys->sprint("%s nregs %d nparams %d flags %ux\n", c.name, c.nregs, c.nparams, c.flags);
	for(i := 0; i < len c.ops; ) {
		op := c.ops[i];
		l := oplen(op);
		nm := "?";
		if(op >= 0 && op < len opnames)
			nm = opnames[op];
		r += sys->sprint("%4d %s", i, nm);
		for(k := 1; k < l && i + k < len c.ops; k++)
			r += sys->sprint(" %d", c.ops[i+k]);
		r += "\n";
		i += l;
	}
	for(i = 0; i < len c.handlers; i++) {
		h := c.handlers[i];
		r += sys->sprint("handler [%d,%d) -> %d reg %d kind %d\n", h.start, h.end, h.target, h.reg, h.kind);
	}
	return r;
}

opnames := array[] of {
	"undef", "null", "true", "false", "empty", "int", "const", "move", "chktdz", "chkthis", "getenv", "getenvc", "setenv", "setenvc", "pushenv", "popenv", "copyenv", "getglobal", "typeofglobal", "setglobal", "initglobal", "delglobal", "globalinit", "getname", "typeofname", "setname", "initname", "delname", "callname", "getprop", "setprop", "getelem", "setelem", "delprop", "delelem", "in", "add", "sub", "mul", "div", "mod", "exp", "shl", "shr", "ushr", "band", "bor", "bxor", "eq", "ne", "seq", "sne", "lt", "le", "gt", "ge", "instof", "neg", "pos", "tonumeric", "not", "bnot", "typeof", "inc", "dec", "jmp", "jt", "jf", "jnullish", "jnnullish", "jundef", "jnundef", "call", "callspread", "new", "newspread", "supercall", "supercallspread", "eval", "ret", "throw", "throwerr", "closure", "newobj", "newarr", "arrpush", "arrhole", "arrspread", "defdata", "defdataa", "defacc", "setproto", "copyprops", "setfnname", "sethome", "template", "regexp", "getiter", "iternext", "iterclose", "forin", "forinnext", "args", "rest", "reqobj", "tokey", "tostr", "concat", "yield", "yieldraw", "await", "genstart", "class", "defmethod", "getsuper", "setsuper", "newprivate", "getpriv", "setpriv", "defpriv", "haspriv", "privmethod", "initfields", "debugger", "pushwith", "importmeta", "import", "spreadobj", "iterdone", "lineno", "home", "finish", "logicnot", "iterthrow", "iterreturn", "asynciter", "itercall", "iterres", "itreturn", "jempty", "chkobj", "ystep", "newdisp", "addres", "disnext", "discall", "accum", "modinit", "thisdyn", "genret", "newlit", "slot", "nop",
};

t262_evalscript(nil: V, a, n: int, nil: V, nil: int): V
{
	src := tostring(arg(a, n, 0));
	(c, err, nil, nil) := scriptcode(src, nil);
	if(err != nil)
		throwerr(SyntaxError, err);
	keepcode(c);
	return runcode(c);
}

t262_gc(nil: V, nil, nil: int, nil: V, nil: int): V
{
	gcwanted = 1;
	return undef;
}

t262_createrealm(nil: V, nil, nil: int, nil: V, nil: int): V
{
	typeerr("$262.createRealm is not supported");
	return undef;
}

t262_detach(nil: V, a, n: int, nil: V, nil: int): V
{
	detachbuffer(arg(a, n, 0));
	return null;
}

t262_dda(nil: V, nil, nil: int, nil: V, nil: int): V
{
	return null;
}

detachbuffer(v: V)
{
	if(v.t != Tobj || okind[v.x] != Kabuf)
		typeerr("not an ArrayBuffer");
	pick d := odata[v.x] {
	Abuf =>
		d.b = nil;
		d.detached = 1;
	}
}

reportuncaught(v: V)
{
	emitout("uncaught (in a job): " + showexc(v));
}
