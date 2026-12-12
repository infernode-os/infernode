implement Jsp;

#
# jsp - parse JavaScript and say whether it parsed.
#
#	jsp [-m] [-s] [-l] [-t] [-b] -e source | file...
#
# -l only tokenizes (no regular expression literals); -t says how long it took;
# -b then parses every function body the parse passed over, as first calls do.
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "jslex.m";
	jslex: Jslex;
	Lex: import jslex;

include "jsparse.m";
	jsparse: Jsparse;
	Node: import jsparse;

Jsp: module
{
	init:	fn(nil: ref Draw->Context, args: list of string);
};

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	jslex = load Jslex Jslex->PATH;
	jsparse = load Jsparse Jsparse->PATH;
	jsparse->init();
	ismod := 0;
	strict := 0;
	lexonly := 0;
	for(args = tl args; args != nil; args = tl args) {
		case hd args {
		"-m" =>
			ismod = 1;
		"-s" =>
			strict = 1;
		"-l" =>
			lexonly = 1;
		"-t" =>
			timing = 1;
		"-k" =>
			# compare passing over each lazy body with parsing it
			jsparse->setskim(2);
			skimstats = 1;
		"-c" =>
			skimstats = 1;	# count the bodies passed over
		"-z" =>
			jsparse->setlazy(0);	# every source is lazy
		"-K" =>
			jsparse->setskim(0);
		"-Z" =>
			jsparse->setlazy(16r7fffffff);	# no source is lazy
		"-H" =>
			hashing = 1;	# print a hash of each tree
		"-b" =>
			bodies = 1;	# then parse every body the parse let go, as first calls do
		"-e" =>
			args = tl args;
			report("-e", hd args, ismod, strict, lexonly);
		* =>
			report(hd args, readfile(hd args), ismod, strict, lexonly);
		}
	}
	if(skimstats) {
		(nok, nref, nbad, nch) := jsparse->skimstats();
		sys->print("skim: %d bodies passed over, %d refused, %d differ; %d characters\n", nok, nref, nbad, nch);
	}
}

timing := 0;
hashing := 0;
bodies := 0;

# Parse each function body the parse of src passed over, and each that
# those parses pass over, as calling every function once would (the
# kind of function is not known here: a body that needs to be a
# generator's or an async function's to parse is counted and left).
allbodies(name, src: string, ismod: int)
{
	tab := jsparse->lazytab();
	if(tab == nil) {
		sys->print("%s: no bodies let go\n", name);
		return;
	}
	seen := array[4093] of list of int;
	t0 := sys->millisec();
	n := 0;
	nch := 0;
	nerr := 0;
	for(more := 1; more; ) {
		more = 0;
		for(b := 0; b < len tab.t; b++)
			for(l := tab.t[b]; l != nil; l = tl l) {
				e := hd l;
				h := e.bodypos % len seen;
				for(sl := seen[h]; sl != nil; sl = tl sl)
					if(hd sl == e.bodypos)
						break;
				if(sl != nil)
					continue;
				seen[h] = e.bodypos :: seen[h];
				fl := 0;
				if(e.strict)
					fl |= Jsparse->Fstrict;
				if(e.expr)
					fl |= Jsparse->Fexpr | Jsparse->Farrow;
				# async and * in what comes before the body, back to
				# the end of the statement or body before
				for(i := e.bodypos - 1; i >= 0 && i > e.bodypos - 400; i--) {
					c := src[i];
					if(c == ';' || c == '}' || c == '{')
						break;
					if(c == '*')
						fl |= Jsparse->Fgen;
					if(c == 'c' && i >= 4 && src[i-4:i+1] == "async")
						fl |= Jsparse->Fasync;
				}
				(nil, err) := jsparse->parsebody(src, e.bodypos, fl, ismod, tab);
				if(err != nil)
					nerr++;
				n++;
				nch += e.end - e.bodypos;
				more = 1;
			}
	}
	sys->print("%s: %d bodies of %d characters parsed in %d ms, %d not parsed\n", name, n, nch, sys->millisec() - t0, nerr);
}
skimstats := 0;

report(name, src: string, ismod, strict, lexonly: int)
{
	t0 := sys->millisec();
	err: string;
	if(lexonly) {
		l := Lex.new(src, ismod);
		n := 0;
		re := 1;
		for(;;) {
			at := l.pos;
			t := l.next(re);
			if(l.err != nil) {
				# the guess was wrong: the other reading
				l.err = nil;
				l.pos = at;
				t = l.next(!re);
			}
			# a regular expression may follow punctuation but ) ] }, and a keyword
			re = t.kind == Jslex->Tpunct && t.s != ")" && t.s != "]" && t.s != "}" ||
				t.kind == Jslex->Tident && jslex->reserved(t.s);
			if(t.kind == Jslex->Teof || l.err != nil)
				break;
			n++;
		}
		err = l.err;
		if(timing)
			sys->print("%s: %d tokens\n", name, n);
	} else {
		prog: ref Node;
		(prog, err) = jsparse->parse(src, ismod, strict);
		if(hashing && err == nil) {
			hv = 0;
			hn(prog);
			sys->print("%s: tree %d\n", name, hv);
		}
	}
	if(timing)
		sys->print("%s: %d ms\n", name, sys->millisec() - t0);
	if(bodies && !lexonly && err == nil)
		allbodies(name, src, ismod);
	if(err != nil)
		sys->print("%s: %s\n", name, err);
	else
		sys->print("%s: ok\n", name);
}

readfile(path: string): string
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return nil;
	buf := array[65536] of byte;
	n := 0;
	for(;;) {
		if(n == len buf) {
			nb := array[2 * len buf] of byte;
			nb[0:] = buf;
			buf = nb;
		}
		k := sys->read(fd, buf[n:], len buf - n);
		if(k <= 0)
			break;
		n += k;
	}
	buf = buf[0:n];
	return jslex->utf16(buf);
}

# ---- a hash of a tree (-H): every field of every node, generated from
# module/jsparse.m's Node; two parsers that
# differ anywhere in what they make of a source give different numbers ----

hv := 0;

hi(v: int)
{
	hv = (hv * 31 + v + 1) & 16r3FFFFFFF;
}

hs(s: string)
{
	if(s == nil) {
		hi(-7);
		return;
	}
	hi(len s);
	for(i := 0; i < len s; i++)
		hv = (hv * 31 + s[i]) & 16r3FFFFFFF;
}

hss(a: array of string)
{
	if(a == nil) {
		hi(-5);
		return;
	}
	hi(len a);
	for(i := 0; i < len a; i++)
		hs(a[i]);
}

hl(l: list of string)
{
	# a set: the order names were met in is not part of the tree
	keep := hv;
	sum := 0;
	n := len l;
	for(; l != nil; l = tl l) {
		hv = 0;
		hs(hd l);
		sum = (sum + hv) & 16r3FFFFFFF;
	}
	hv = keep;
	hi(n);
	hi(sum);
}

ha(a: array of ref Node)
{
	if(a == nil) {
		hi(-3);
		return;
	}
	hi(len a);
	for(i := 0; i < len a; i++)
		hn(a[i]);
}

hn(n: ref Node)
{
	if(n == nil) {
		hi(-1);
		return;
	}
	hi(n.pos);
	hi(n.end);
	pick x := n {
	Program =>
		hi(1);
		ha(x.body);
		hi(x.ismod);
		hi(x.strict);
	Expr =>
		hi(2);
		hn(x.e);
		hs(x.directive);
	Block =>
		hi(3);
		ha(x.body);
	Empty =>
		hi(4);
	Debugger =>
		hi(5);
	With =>
		hi(6);
		hn(x.obj);
		hn(x.body);
	Return =>
		hi(7);
		hn(x.arg);
	Labeled =>
		hi(8);
		hs(x.label);
		hn(x.body);
	Break =>
		hi(9);
		hs(x.label);
	Continue =>
		hi(10);
		hs(x.label);
	If =>
		hi(11);
		hn(x.test);
		hn(x.cons);
		hn(x.els);
	Switch =>
		hi(12);
		hn(x.disc);
		ha(x.cases);
	Case =>
		hi(13);
		hn(x.test);
		ha(x.body);
	Throw =>
		hi(14);
		hn(x.arg);
	Try =>
		hi(15);
		hn(x.block);
		hn(x.param);
		hn(x.handler);
		hn(x.final);
	While =>
		hi(16);
		hn(x.test);
		hn(x.body);
	DoWhile =>
		hi(17);
		hn(x.body);
		hn(x.test);
	For =>
		hi(18);
		hn(x.init);
		hn(x.test);
		hn(x.update);
		hn(x.body);
	ForIn =>
		hi(19);
		hn(x.left);
		hn(x.right);
		hn(x.body);
	ForOf =>
		hi(20);
		hn(x.left);
		hn(x.right);
		hn(x.body);
		hi(x.await);
	Var =>
		hi(21);
		hi(x.kind);
		ha(x.decls);
	Decl =>
		hi(22);
		hn(x.id);
		hn(x.init);
	Func =>
		hi(23);
		hn(x.id);
		ha(x.params);
		ha(x.body);
		hi(x.flags);
		hi(x.bodypos);
		hl(x.free);
	Class =>
		hi(24);
		hn(x.id);
		hn(x.super);
		ha(x.body);
		hi(x.decl);
	Method =>
		hi(25);
		hn(x.key);
		hn(x.value);
		hi(x.kind);
		hi(x.computed);
		hi(x.static);
	Import =>
		hi(26);
		ha(x.specs);
		hs(x.source);
	ImportSpec =>
		hi(27);
		hi(x.kind);
		hs(x.imported);
		hs(x.local);
	Export =>
		hi(28);
		hn(x.decl);
		ha(x.specs);
		hs(x.source);
		hi(x.default);
		hi(x.all);
		hs(x.allas);
	ExportSpec =>
		hi(29);
		hs(x.local);
		hs(x.exported);
	Ident =>
		hi(30);
		hs(x.name);
	Private =>
		hi(31);
		hs(x.name);
	Num =>
		hi(32);
		hs(sys->sprint("%.17g", x.n));
	BigInt =>
		hi(33);
		hs(x.digits);
	Str =>
		hi(34);
		hs(x.s);
	Regex =>
		hi(35);
		hs(x.pattern);
		hs(x.flags);
	Bool =>
		hi(36);
		hi(x.v);
	Null =>
		hi(37);
	This =>
		hi(38);
	Super =>
		hi(39);
	Template =>
		hi(40);
		hss(x.quasis);
		hss(x.raws);
		ha(x.exprs);
		hi(x.bad);
	Tagged =>
		hi(41);
		hn(x.tag);
		hn(x.quasi);
	Array =>
		hi(42);
		ha(x.elems);
	Object =>
		hi(43);
		ha(x.props);
	Prop =>
		hi(44);
		hn(x.key);
		hn(x.value);
		hi(x.kind);
		hi(x.computed);
		hi(x.shorthand);
	Spread =>
		hi(45);
		hn(x.arg);
	Unary =>
		hi(46);
		hs(x.op);
		hn(x.arg);
	Update =>
		hi(47);
		hs(x.op);
		hi(x.prefix);
		hn(x.arg);
	Binary =>
		hi(48);
		hs(x.op);
		hn(x.l);
		hn(x.r);
	Logical =>
		hi(49);
		hs(x.op);
		hn(x.l);
		hn(x.r);
	Assign =>
		hi(50);
		hs(x.op);
		hn(x.target);
		hn(x.value);
	Cond =>
		hi(51);
		hn(x.test);
		hn(x.cons);
		hn(x.els);
	Call =>
		hi(52);
		hn(x.callee);
		ha(x.args);
		hi(x.optional);
	New =>
		hi(53);
		hn(x.callee);
		ha(x.args);
	Member =>
		hi(54);
		hn(x.obj);
		hn(x.prop);
		hi(x.computed);
		hi(x.optional);
	Chain =>
		hi(55);
		hn(x.e);
	Seq =>
		hi(56);
		ha(x.exprs);
	Yield =>
		hi(57);
		hn(x.arg);
		hi(x.delegate);
	Await =>
		hi(58);
		hn(x.arg);
	Meta =>
		hi(59);
		hs(x.meta);
		hs(x.prop);
	ImportCall =>
		hi(60);
		hn(x.source);
		hn(x.options);
	Paren =>
		hi(61);
		hn(x.e);
	ArrayPat =>
		hi(62);
		ha(x.elems);
	ObjectPat =>
		hi(63);
		ha(x.props);
	AssignPat =>
		hi(64);
		hn(x.target);
		hn(x.dflt);
	Rest =>
		hi(65);
		hn(x.arg);
	}
}
