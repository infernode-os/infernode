#
# gen.py -- the versions of a module that relinkfuzz replaces one with
# another: write(seed, dir) makes dir/vN/mod.b for each and dir/plan.
#
# A version is the same variables and functions in an order of its own,
# with padding of its own between them, so that nothing is where it was.
#
# Each function has a kind and, in each version, a tag.  Its kind is the
# way it has of making a string of its tag: an operand in an instruction,
# a constant in the module's data, a case's table, a handler's pattern,
# which function it calls, and so on -- the ways one function can differ
# from another.  It makes the string, waits or calls the next, makes the
# string again, and says "bad" if the two are not the same: code a frame
# was moved to that is not the code it was in.  So a function's string
# also says which version's it was, and plan has them:
#
#	v N f0=... f1=...	version N, and what its functions answer
#	r N why f0=...	a version that must be refused, and what is said (_ for a blank)
#
# A version may have a function the others have not (zz), a variable they
# have not that looks after itself (zd), and ones only its start sets, with
# what relink(1) calls for that (zh, relinked).
#
# The variables are of each type there is, given values by step and shown
# by state: a replacement must leave what state shows as it was.
#
# The compiler writes into a module a list of what it calls of each module
# it loads, and only that.  A version that is full calls all there is of
# the one these load, so that two full ones have the one list; the rest
# have lists of their own, in an order of their own.  Where a handle is
# passed on (NEST, and a reference to one of its functions) the list is the
# whole of the module's type, which is then the same in every version.
#

import os
import random

NF = 12
DEPF = ["da", "db", "dc", "dd", "de", "df"]
PERM = [[0, 1, 2, 3], [1, 0, 3, 2], [2, 3, 1, 0], [3, 2, 0, 1]]


def arms(t, label):
	# four arms, arm i taken for label PERM[t][i]; x is 1
	p = PERM[t % 4]
	return "".join("\t\t%s =>\n\t\t\tn = %d;\n" % (label(p[i]), 40+i) for i in range(4)), str(40 + p.index(1))


# each: tag -> (statements that set s, what s is), x being 1
def k_imm(t):	return "\ts = string (x + %d);\n" % (t+3), str(t+4)
def k_word(t):	return "\ts = string (x + %d);\n" % (1000000000+t), str(1000000001+t)
def k_str(t):	return '\ts = "tag%d";\n' % t, "tag%d" % t
def k_real(t):	return "\ts = string int (real x * %d.25);\n" % (100+t), str(100+t)
def k_big(t):	return "\ts = string (big x + big %d);\n" % (2**33+t), str(2**33+t+1)
def k_case(t):
	a, r = arms(t, lambda v: str(v*10))
	return "\tn = 0;\n\tcase x*10 {\n%s\t}\n\ts = string n;\n" % a, r
def k_cases(t):
	a, r = arms(t, lambda v: '"k%d"' % v)
	return '\tn = 0;\n\tcase "k" + string x {\n%s\t}\n\ts = string n;\n' % a, r
def k_casel(t):
	a, r = arms(t, lambda v: "big %d" % (v*2**33))
	return "\tn = 0;\n\tcase big x * big %d {\n%s\t}\n\ts = string n;\n" % (2**33, a), r
def k_exc(t):
	a, r = arms(t, lambda v: '"%d:*"' % v)
	return '\tn = 0;\n\t{\n\t\traise string x + ":z";\n\t} exception {\n%s\t}\n\ts = string n;\n' % a, r
def k_array(t):	return "\ts = string (array[] of {5, %d, 7})[x];\n" % (60+t), str(60+t)
def k_len(t):	return "\ts = string len array[%d] of string;\n" % (t+2), str(t+2)
def k_index(t):	return "\ts = string ktab[%d];\n" % (t % 5), str(70 + t % 5)
def k_callee(t):	return "\ts = string help%d(x);\n" % (t % 3), str([11, 22, 33][t % 3])
def k_dep(t):	return "\ts = string gdep->%s(x);\n" % DEPF[t % 4], str(1000*(t % 4+1)+1)
def k_fmt(t):
	f = ["%d", "%x", "%o", "%5.5d"][t % 4]
	return '\ts = sys->sprint("%s", x+20);\n' % f, ["21", "15", "25", "00021"][t % 4]
def k_field(t):	return "\tp = P(x+1, x+2, x+3, x+4);\n\ts = string p.%s;\n" % "abcd"[t % 4], str(2 + t % 4)
def k_slice(t):	return '\ts = ("abcdefgh"+string x)[%d:%d];\n' % (t, t+3), "abcdefgh1"[t:t+3]
def k_op(t):	return "\ts = string (x %s 7);\n" % ["+", "-", "*", "<<"][t % 4], ["8", "-6", "7", "128"][t % 4]
def k_loop(t):	return "\tn = 0;\n\tfor(i = 0; i < %d; i++)\n\t\tn += i+x;\n\ts = string n;\n" % (t+3), str(sum(range(t+3))+t+3)
def k_pick(t):
	return "\tq = ref Pk.%s(x);\n\ts = pkname(q);\n" % "ABC"[t % 3], ["pa1", "pb1", "pc1"][t % 3]
def k_tuple(t):	return "\t(n, s) = (x, \"tu%d\");\n\ts += string n;\n" % t, "tu%d1" % t
def k_neg(t):	return "\tif(x %s 1)\n\t\ts = \"yes\";\n\telse\n\t\ts = \"no\";\n" % ["==", "!=", "<=", ">"][t % 4], ["yes", "no", "yes", "no"][t % 4]
def k_ref(t):	return "\th = help%d;\n\ts = string h(x);\n" % (t % 3), str([11, 22, 33][t % 3])

KINDS = [k_imm, k_word, k_str, k_real, k_big, k_case, k_cases, k_casel, k_exc, k_array, k_len, k_index,
	k_callee, k_dep, k_fmt, k_field, k_slice, k_op, k_loop, k_pick, k_tuple, k_neg, k_ref]

# how a function waits.  One that is killed must leave no call behind it
# for good: spawn's child answers into a buffer, as with no one to take
# the answer it waited for ever in the old version, and where a word its
# frame does not use had been left by the stack's last user looking like
# the address of a variable, relink rightly refused every version after
# ("may still set its variables"), one run in five with this wait alone.
WAITS = {
	"recv":	"\t\tn = <-w.c;\n",
	"recvg":	"\t\tgot = <-w.c;\n",
	"recvt":	"\t\t(n, nil) = (<-w.c, 1);\n",
	"alt":	"\t\talt {\n\t\tn = <-w.c =>\n\t\t\t;\n\t\t<-never =>\n\t\t\treturn \"bad never\";\n\t\t}\n",
	"altg":	"\t\talt {\n\t\tgot = <-w.c =>\n\t\t\t;\n\t\tgot = <-never =>\n\t\t\treturn \"bad never\";\n\t\t}\n",
	"alta":	"\t\tcs := array[] of {never, w.c};\n\t\t(n, nil) = <-cs;\n\t\tif(n != 1)\n\t\t\treturn \"bad alt\";\n",
	"send":	"\t\tw.o <-= 1;\n",
	"sleep":	"\t\tsys->sleep(w.ms);\n",
	"read":	"\t\tn = sys->read(w.fd, array[1] of byte, 1);\n",
	"readg":	"\t\tnread = sys->read(w.fd, array[1] of byte, 1);\n",
	"spin":	"\t\tz := \"\";\n\t\tt0 := sys->millisec();\n\t\twhile(sys->millisec()-t0 < w.ms){\n\t\t\tz += string n;\n\t\t\tif(len z > 100)\n\t\t\t\tz = \"\";\n\t\t}\n",
	"dep":	"\t\tn = gdep->block(w.c);\n",
	"depg":	"\t\tgot = gdep->block(w.c);\n",
	"back":	"\t\tn = gdep->call(waiter, w);\n",
	"exc":	"\t\t{\n\t\t\tn = <-w.c;\n\t\t\traise \"w:1\";\n\t\t} exception {\n\t\t\"w:*\" =>\n\t\t\t;\n\t\t}\n",
	"spawn":	"\t\td := chan[1] of int;\n\t\tspawn child(w, d);\n\t\tn = <-d;\n",
	"deep":	"\t\tn = deep(60, w);\n",
	"local":	"\t\tld := gdep;\n\t\tlf := ld->da;\n\t\tn = <-w.c;\n\t\tif(ld->db(1) != 2001 || lf(1) != 1001)\n\t\t\treturn \"bad local handle\";\n",
}

# name, type, first value (in init), step's (k), what shows it
VARS = [
	("vint", "int", "vint = 1;", "vint = vint*31+k;", "string vint"),
	("vbig", "big", "vbig = big 1;", "vbig = vbig*big 1000003+big k;", "string vbig"),
	("vbyte", "byte", "vbyte = byte 1;", "vbyte = byte (int vbyte*7+k);", "string int vbyte"),
	("vbyte2", "byte", "vbyte2 = byte 9;", "vbyte2 = byte (int vbyte2*5+k);", "string int vbyte2"),
	("vreal", "real", "vreal = 0.5;", "vreal = real (k%1000)+0.25;", "string vreal"),
	("vstr", "string", 'vstr = "s";', 'vstr = "s" + string k;', "vstr"),
	("varr", "array of int", "varr = array[3] of {* => 1};", "varr = array[k%5+1] of {* => k};", "string len varr + \",\" + string varr[0]"),
	("vstrs", "array of string", 'vstrs = array[3] of {* => "e"};', "vstrs[k%3] = string k;", 'vstrs[0]+","+vstrs[1]+","+vstrs[2]'),
	("vlist", "list of string", 'vlist = "l" :: nil;', "if(len vlist > 6)\n\t\tvlist = nil;\n\tvlist = string k :: vlist;", "string len vlist + \",\" + hd vlist"),
	("vtree", "ref Tree", "vtree = ref Tree(nil, nil, 1);", "vtree = ref Tree(vtree, nil, k);\n\tif(vtree.l.l != nil && k%4 == 0)\n\t\tvtree.l.l = nil;", "string sum(vtree, 5)"),
	("vcyc", "ref Tree", "vcyc = ref Tree(nil, nil, 2);\n\tvcyc.r = vcyc;", "vcyc = ref Tree(nil, nil, k);\n\tvcyc.r = ref Tree(vcyc, vcyc, k+1);", "string vcyc.v + \",\" + string vcyc.r.v"),
	("vadt", "Mix", 'vadt = Mix(1, "m", byte 2, 0.5, 1 :: nil);', "vadt.a = k;\n\tvadt.s = \"m\" + string k;\n\tvadt.b = byte k;\n\tvadt.l = k :: nil;", 'string vadt.a+","+vadt.s+","+string int vadt.b+","+string hd (vadt.l)'),
	("vtup", "(int, string, big)", 'vtup = (1, "t", big 2);', "vtup = (k, \"t\" + string k, big k * big k);", 'string vtup.t0+","+vtup.t1+","+string vtup.t2'),
	("vchan", "chan of int", "vchan = chan[4] of int;", "vchan <-= k;\n\tvpeek = k;\n\tif(k > 0)\n\t\t<-vchan;\n\tvchan <-= k;\n\t<-vchan;", "chanok()"),
	("vpeek", "int", "vpeek = 0;", ";", "string vpeek"),
	("vpick", "ref Pk", "vpick = ref Pk.A(1);", "vpick = ref Pk.B(k);\n\tif(k%3 == 0)\n\t\tvpick = ref Pk.C(k);", "pkname(vpick)"),
	("vfn", "ref fn(x: int): int", "vfn = keep;", ";", "string vfn(vint)"),
	("vfns", "array of ref fn(x: int): int", "vfns = array[] of {keep, keep2};", "(vfns[0], vfns[1]) = (vfns[1], vfns[0]);", 'string vfns[0](1)+","+string vfns[1](1)'),
	("vself", "Relinkfz", 'vself = load Relinkfz "$self";', ";", 'string (vself != nil)'),
	("vnil", "string", 'vnil = nil;', "vnil = nil;\n\tif(k%2)\n\t\tvnil = \"n\";", '"<"+vnil+">"'),
	("vdep", "Relinkdep", "vdep = load Relinkdep dep;", ";", "string vdep->df(1)"),
	("vdfn", "ref fn(x: int): int", "vdfn = gdep->dc;", ";", "string vdfn(1)"),
]
# handles held inside something else
NEST = [
	("vdeps", "array of Relinkdep", "vdeps = array[2] of {* => load Relinkdep dep};", ";", 'string vdeps[0]->df(1)+","+string vdeps[1]->da(1)'),
	("vdepl", "list of Relinkdep", "vdepl = (load Relinkdep dep) :: nil;", ";", "string (hd vdepl)->df(1)"),
	("vdepa", "ref Hold", "vdepa = ref Hold(1, load Relinkdep dep);", "vdepa.n = k;", 'string vdepa.n+","+string vdepa.d->df(1)'),
]

HEAD = """implement Relinkfz%s;

# tools/relinkfuzz/gen.py, seed %d, version %s

include "sys.m";
	sys: Sys;

Rfwait: adt {
	at:	int;
	c:	chan of int;
	o:	chan of int;
	fd:	ref Sys->FD;
	ms:	int;
};

Relinkfz: module
{
	init:	fn(dep: string): string;
	step:	fn(k: int);
	state:	fn(): string;
	late:	fn(k: int, c: chan of int);
	lated:	fn(): int;
	stash:	fn(c: chan of int);
	fetch:	fn(): string;
	work:	fn(i, x: int, w: ref Rfwait): string;
%s};

Relinkdep: module
{
%s};

Tree: adt { l, r: cyclic ref Tree; v: int; };
P: adt { a, b, c, d: int; };
Mix: adt { a: int; s: string; b: byte; r: real; l: list of int; };
Hold: adt { n: int; d: Relinkdep; };
Pk: adt { v: int; pick { A or B or C => } };

include "relink.m";
"""

FIXED = {
	"help0": "help0(x: int): int\n{\n\treturn x*11;\n}\n",
	"help1": "help1(x: int): int\n{\n\treturn x*22;\n}\n",
	"help2": "help2(x: int): int\n{\n\treturn x*33;\n}\n",
	"keep": "keep(x: int): int\n{\n\treturn x^16r55;\n}\n",
	"keep2": "keep2(x: int): int\n{\n\treturn x^16r3355;\n}\n",
	"waiter": "waiter(w: ref Rfwait): int\n{\n\treturn <-w.c;\n}\n",
	"child": "child(w: ref Rfwait, d: chan of int)\n{\n\tn := <-w.c;\n\td <-= n;\n}\n",
	"deep": "deep(n: int, w: ref Rfwait): int\n{\n\tif(n == 0)\n\t\treturn <-w.c;\n\ts := string n;\n\tr := deep(n-1, w);\n\tif(s != string n)\n\t\traise \"bad deep\";\n\treturn r;\n}\n",
	"sum": "sum(t: ref Tree, d: int): int\n{\n\tif(t == nil || d == 0)\n\t\treturn 0;\n\treturn t.v + 3*sum(t.l, d-1) + 5*sum(t.r, d-1);\n}\n",
	"chanok": "chanok(): string\n{\n\tif(vchan == nil)\n\t\treturn \"nil\";\n\tvchan <-= 77;\n\treturn string <-vchan;\n}\n",
	"pkname": "pkname(q: ref Pk): string\n{\n\tpick p := q {\n\tA =>\n\t\treturn \"pa\" + string p.v;\n\tB =>\n\t\treturn \"pb\" + string p.v;\n\tC =>\n\t\treturn \"pc\" + string p.v;\n\t}\n\treturn \"bad pick\";\n}\n",
}


class Family:
	def __init__(self, seed, nest, waits, kinds, dep):
		self.dep = dep
		r = self.r = random.Random(seed)
		self.seed = seed
		self.kinds = [r.choice(kinds or KINDS) for i in range(NF)]
		self.waits = [r.choice(waits or sorted(WAITS)) for i in range(NF)]
		self.next = [r.random() < 0.8 for i in range(NF)]
		self.base = [r.randrange(4) for i in range(NF)]
		# what may be held: anywhere, a reference to a function, or nothing but in variables
		hold = r.choice(["nest", "nest", "ref", "", ""]) if nest else "ref"
		nest = self.nest = hold == "nest"
		self.whole = hold != ""
		self.full = 0.7 if nest else 0.3
		self.vars = [v for v in VARS if v[0] in ("vint", "vchan", "vpeek") or r.random() < 0.8]
		if nest:
			self.vars += NEST
		if hold == "":
			self.vars = [v for v in self.vars if v[0] != "vdfn"]
			self.waits = ["recv" if w == "local" else w for w in self.waits]

	def version(self, name, special=None):
		r = self.r
		tags = [t if r.random() < 0.5 else r.randrange(4) for t in self.base]
		if name == "0":
			tags = self.base
		full = name in ("0", "1") or r.random() < self.full
		vs = list(self.vars)
		decls = ["%s: %s;\n" % (v[0], v[1]) for v in vs]
		decls += ["vlate: int;\n", "vcell: ref Hold;\n", "got: int;\n", "nread: int;\n", "never: chan of int;\n", "gdep: Relinkdep;\n", "vhelp: array of ref fn(x: int): int;\n",
			"ktab := array[] of {70, 71, 72, 73, 74};\n",
			"zt: %s;\n" % ("string" if special == "type" else "int")]
		zd, zz, zh = [r.random() < 0.6 for i in range(3)]
		zh = zh and special != "new"	# relinked would be for zextra too
		# relinked keeps a reference to a function of its own too (its own
		# random numbers: those of a seed are as they were)
		zf = zh and random.Random("zf %s %s" % (self.seed, name)).random() < 0.5
		if zd:
			decls.append("zd: int;\n")
		if zh:
			decls += ["zhc: chan of int;\n", "zhd: Relinkdep;\n"]
		if zf:
			decls.append("zhr: ref fn(): int;\n")
		if special == "new":
			decls.append("zextra: int;\n")
		for i in range(r.randrange(5)):
			decls.append("pad%d: con %s;\n" % (i, r.choice(["7", '"pad"'])))
		r.shuffle(decls)

		fns = dict(FIXED)
		answers = []
		used = set()
		for i in range(NF):
			body, ans = self.kinds[i](tags[i])
			answers.append("f%d=%s" % (i, ans))
			if self.kinds[i] is k_dep:
				used.add(DEPF[tags[i] % 4])
			s = "f%d(x: int, w: ref Rfwait): string\n{\n\ts, a, z: string;\n\tn, i: int;\n\tp: P;\n\tq: ref Pk;\n\th: ref fn(x: int): int;\n" % i
			s += body + "\ta = s;\n\ts = nil;\n"
			s += "\tif(w != nil && w.at == %d){\n%s\t}\n" % (i, WAITS[self.waits[i]].replace("z := ", "z = "))
			if self.next[i] and i+1 < NF:
				s += "\tr := f%d(x, w);\n" % (i+1)
			else:
				s += "\tr := \"\";\n"
			s += body
			s += "\tif(s != a)\n\t\treturn \"bad: f%d began as \" + a + \" and went on as \" + s;\n" % i
			s += "\treturn \"f%d=\" + a + \" \" + r;\n}\n" % i
			fns["f%d" % i] = s
		# what a call left in the old version does last: each has a number
		# of its version's, so that it is another function in each
		fns["late"] = "late(k: int, c: chan of int)\n{\n\tt := <-c * %d;\n\tvlate += k;\n\tif(t < 0)\n\t\tvlate = 0;\n}\n" % r.randrange(1, 10**6)
		fns["lated"] = "lated(): int\n{\n" + ("\tif(zhd->df(1) != 6001)\n\t\treturn -1;\n\tzhc <-= vlate;\n\treturn <-zhc;\n" if zh else "\treturn vlate;\n") + "}\n"
		# called by a reference, it must have the program's vlate
		fns["lated"] = fns["lated"].replace("{\n", "{\n\th := %s;\n\tif(h() != vlate)\n\t\treturn -2;\n" % ("zhr" if zf else "zhget"), 1)
		fns["zhget"] = "zhget(): int\n{\n\treturn vlate;\n}\n"
		if zh:
			fns["relinked"] = 'relinked()\n{\n\tzhc = chan[1] of int;\n\tzhd = load Relinkdep "%s";\n%s}\n' % (self.dep, "\tzhr = zhget;\n" if zf else "")
		if special == "gone":
			del fns["lated"]
		fns["stash"] = "stash(c: chan of int)\n{\n\tx := vcell;\n\tx.n = <-c * %d;\n\tx.d = gdep;\n}\n" % r.randrange(1, 10**6)
		fns["fetch"] = "fetch(): string\n{\n\tif(vcell.d == nil)\n\t\treturn \"none\";\n\ts := string vcell.d->df(1);\n\tvcell.d = nil;\n\treturn s;\n}\n"
		for i in range(r.randrange(6)):
			fns["padfn%d" % i] = "padfn%d(x: int): string\n{\n\tz := string x;\n\tfor(i := 0; i < %d; i++)\n\t\tz += \"pad%d\";\n\treturn z;\n}\n" % (i, r.randrange(99), r.randrange(99))
		if full:
			fns["all"] = "all(x: int): int\n{\n\treturn %s;\n}\n" % " + ".join("gdep->%s(x)" % d for d in DEPF)
		if zz:
			fns["zz"] = "zz(): int\n{\n\treturn 1;\n}\n"

		# (a variable nothing uses is not in the module at all)
		use = "\tvhelp = array[] of {help0, help1, help2};\n\tzt = %s;\n" % ('"z"' if special == "type" else "1")
		use += "\tzextra = 1;\n" if special == "new" else ""
		use += "\trelinked();\n" if zh else ""
		use += "\tzgone := zhget;\n\tzgone();\n" if special == "gone" else ""	# lated alone is gone
		fns["init"] = "init(dep: string): string\n{\n\tsys = load Sys Sys->PATH;\n\tgdep = load Relinkdep dep;\n\tif(gdep == nil)\n\t\treturn sys->sprint(\"%r\");\n\tnever = chan of int;\n\tvlate = 0;\n\tvcell = ref Hold(0, nil);\n" + \
			"".join("\t%s\n" % v[2] for v in vs) + use + "\treturn nil;\n}\n"
		fns["step"] = "step(k: int)\n{\n" + "".join("\t%s\n" % v[3] for v in vs) + "\tif(vpeek == -1)\n\t\tgot = nread%s%s;\n%s}\n" % (" + all(1)" if full else "", " + zextra" if special == "new" else "", "\tif(zd == 0)\n\t\tzd = 5;\n\tzd++;\n" if zd else "")
		fns["state"] = "state(): string\n{\n\ts := \"\";\n" + "".join("\ts += \" %s=\" + %s;\n" % (v[0], v[4]) for v in vs) + "\treturn s;\n}\n"
		fns["work"] = "work(i, x: int, w: ref Rfwait): string\n{\n\tcase i {\n" + "".join("\t%d =>\n\t\treturn f%d(x, w);\n" % (i, i) for i in range(NF)) + "\t}\n\treturn \"bad call\";\n}\n"

		# what the version says the module it loads has: all it calls, and of the rest some
		used |= set(DEPF) if full else {"da", "db", "dc", "df"}
		dep = "\tblock:\tfn(c: chan of int): int;\n\tcall:\tfn(f: ref fn(w: ref Rfwait): int, w: ref Rfwait): int;\n"
		drop = not self.whole and r.random() < 0.5
		for d in DEPF:
			if d in used or not drop or r.random() < 0.4:
				dep += "\t%s:\tfn(x: int): int;\n" % d
		order = sorted(fns)
		r.shuffle(order)
		src = HEAD % (", Relinked" if zh else "", self.seed, name, "\tzz:\tfn(): int;\n" if zz else "", dep)
		if special == "gone":
			src = src.replace("\tlated:\tfn(): int;\n", "")
		src += "\n" + "".join(decls) + "\n" + "\n".join(fns[f] for f in order)
		return src, answers


def write(seed, d, nv=5, nest=True, waits=None, kinds=None):
	f = Family(seed, nest, waits, kinds and [globals()["k_" + k] for k in kinds], "/tmp/relinkfuzz/%s/dep.dis" % os.path.basename(d))
	plan = []
	for i in range(nv):
		src, ans = f.version(str(i))
		plan.append("v %d %s" % (i, " ".join(ans)))
		put(d, i, src)
	for i, (sp, why) in enumerate([("new", "zextra is a new variable"), ("type", "zt is of another type"), ("gone", "lated, in use, is gone")]):
		src, ans = f.version(sp, sp)
		plan.append("r %d %s" % (nv+i, why.replace(" ", "_") + " " + " ".join(ans)))
		put(d, nv+i, src)
	with open(os.path.join(d, "plan"), "w") as p:
		p.write("\n".join(plan) + "\n")
	return nv+3


def put(d, i, src):
	os.makedirs(os.path.join(d, "v%d" % i), exist_ok=True)
	with open(os.path.join(d, "v%d" % i, "mod.b"), "w") as f:
		f.write(src)
