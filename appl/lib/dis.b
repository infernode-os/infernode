implement Dis;

#
# Derived by Vita Nuova Limited 1998 from /appl/wm/rt.b, which is
# Copyright © 1996-1999 Lucent Technologies Inc.  All rights reserved.
#

include "sys.m";
	sys: Sys;
	sprint: import sys;

include "math.m";
	math: Math;

include "dis.m";

disptr: int;
disobj: array of byte;

optab := array[] of {
	"nop",
	"alt",
	"nbalt",
	"goto",
	"call",
	"frame",
	"spawn",
	"runt",
	"load",
	"mcall",
	"mspawn",
	"mframe",
	"ret",
	"jmp",
	"case",
	"exit",
	"new",
	"newa",
	"newcb",
	"newcw",
	"newcf",
	"newcp",
	"newcm",
	"newcmp",
	"send",
	"recv",
	"consb",
	"consw",
	"consp",
	"consf",
	"consm",
	"consmp",
	"headb",
	"headw",
	"headp",
	"headf",
	"headm",
	"headmp",
	"tail",
	"lea",
	"indx",
	"movp",
	"movm",
	"movmp",
	"movb",
	"movw",
	"movf",
	"cvtbw",
	"cvtwb",
	"cvtfw",
	"cvtwf",
	"cvtca",
	"cvtac",
	"cvtwc",
	"cvtcw",
	"cvtfc",
	"cvtcf",
	"addb",
	"addw",
	"addf",
	"subb",
	"subw",
	"subf",
	"mulb",
	"mulw",
	"mulf",
	"divb",
	"divw",
	"divf",
	"modw",
	"modb",
	"andb",
	"andw",
	"orb",
	"orw",
	"xorb",
	"xorw",
	"shlb",
	"shlw",
	"shrb",
	"shrw",
	"insc",
	"indc",
	"addc",
	"lenc",
	"lena",
	"lenl",
	"beqb",
	"bneb",
	"bltb",
	"bleb",
	"bgtb",
	"bgeb",
	"beqw",
	"bnew",
	"bltw",
	"blew",
	"bgtw",
	"bgew",
	"beqf",
	"bnef",
	"bltf",
	"blef",
	"bgtf",
	"bgef",
	"beqc",
	"bnec",
	"bltc",
	"blec",
	"bgtc",
	"bgec",
	"slicea",
	"slicela",
	"slicec",
	"indw",
	"indf",
	"indb",
	"negf",
	"movl",
	"addl",
	"subl",
	"divl",
	"modl",
	"mull",
	"andl",
	"orl",
	"xorl",
	"shll",
	"shrl",
	"bnel",
	"bltl",
	"blel",
	"bgtl",
	"bgel",
	"beql",
	"cvtlf",
	"cvtfl",
	"cvtlw",
	"cvtwl",
	"cvtlc",
	"cvtcl",
	"headl",
	"consl",
	"newcl",
	"casec",
	"indl",
	"movpc",
	"tcmp",
	"mnewz",
	"cvtrf",
	"cvtfr",
	"cvtws",
	"cvtsw",
	"lsrw",
	"lsrl",
	"eclr",
	"newz",
	"newaz",
	"raise",
	"casel",
	"mulx",
	"divx",
	"cvtxx",
	"mulx0",
	"divx0",
	"cvtxx0",
	"mulx1",
	"divx1",
	"cvtxx1",
	"cvtfx",
	"cvtxf",
	"expw",
	"expl",
	"expf",
	"self",
};

init()
{
	sys = load Sys  Sys->PATH;
	math = load Math Math->PATH;	# optional
}

loadobj(disfile: string): (ref Mod, string)
{
	# a file cut short or damaged is an error, not its reader's end
	{
		return readobj(disfile);
	} exception e {
	"*" =>
		disobj = nil;
		return (nil, "malformed module: "+e);
	}
}

# A count of things in the file, each of a byte at least.
count(n: int): int
{
	if(n < 0 || n > len disobj)
		raise "bad count";
	return n;
}

readobj(disfile: string): (ref Mod, string)
{
	fd := sys->open(disfile, sys->OREAD);
	if(fd == nil)
		return (nil, "open failed: "+sprint("%r"));

	(ok, d) := sys->fstat(fd);
	if(ok < 0)
		return (nil, "stat failed: "+sprint("%r"));

	objlen := int d.length;
	disobj = array[objlen] of byte;

	if(sys->read(fd, disobj, objlen) != objlen){
		disobj = nil;
		return (nil, "read failed: "+sprint("%r"));
	}

	disptr = 0;
	m := ref Mod;
	m.magic = operand();
	if(m.magic == SMAGIC) {
		n := operand();
		if(n < 0 || n > objlen-disptr){
			disobj = nil;
			return (nil, "corrupt signature");
		}
		m.sign = disobj[disptr:disptr+n];
		disptr += n;
	} else if(m.magic != XMAGIC){
		disobj = nil;
		return (nil, "bad magic number");
	}

	m.rt = operand();
	m.ssize = operand();
	m.isize = operand();
	m.dsize = operand();
	m.tsize = operand();
	m.lsize = operand();
	m.entry = operand();
	m.entryt = operand();

	m.inst = array[count(m.isize)] of ref Inst;
	for(i := 0; i < m.isize; i++) {
		o := ref Inst;
		o.op = int disobj[disptr++];
		o.addr = int disobj[disptr++];
		case o.addr & ARM {
		AXIMM or
		AXINF or
		AXINM =>
			o.mid = operand();
		}

		case (o.addr>>3) & 7 {
		AFP or
		AMP or
		AIMM =>
			o.src = operand();
		AIND|AFP or
		AIND|AMP =>
			o.src = operand()<<16;
			o.src |= operand();
		}

		case o.addr & 7	 {
		AFP or
		AMP or
		AIMM =>
			o.dst = operand();
		AIND|AFP or
		AIND|AMP =>
			o.dst = operand()<<16;
			o.dst |= operand();
		}
		m.inst[i] = o;
	}

	m.types = array[count(m.tsize)] of ref Type;
	for(i = 0; i < m.tsize; i++) {
		h := ref Type;
		operand();	# type id (unused)
		h.size = operand();
		h.np = operand();
		h.map = disobj[disptr:disptr+h.np];
		disptr += h.np;
		m.types[i] = h;
	}

	for(;;) {
		op := int disobj[disptr++];
		if(op == 0)
			break;

		n := op & (DMAX-1);
		if(n == 0)
			n = operand();

		offset := operand();

		dat: ref Data;
		case op>>4 {
		DEFB =>
			dat = ref Data.Bytes(op, n, offset, disobj[disptr:disptr+n]);
			disptr += n;
		DEFW =>
			words := array[count(n)] of int;
			for(i = 0; i < n; i++)
				words[i] = getw();
			dat = ref Data.Words(op, n, offset, words);
		DEFS =>
			dat = ref Data.String(op, n, offset, string disobj[disptr:disptr+n]);
			disptr += n;
		DEFF =>
			if(math != nil){
				reals := array[count(n)] of real;
				for(i = 0; i < n; i++)
					reals[i] = math->bits64real(getl());
				dat = ref Data.Reals(op, n, offset, reals);
			} else {
				disptr += 8*n;	# skip it
				dat = ref Data.Reals(op, n, offset, nil);
			}
			break;
		DEFA =>
			typex := getw();
			length := getw();
			dat = ref Data.Array(op, n, offset, typex, length);
		DIND =>
			dat = ref Data.Aindex(op, n, offset, getw());
		DAPOP =>
			dat = ref Data.Arestore(op, n, offset);
		DEFL =>
			bigs := array[count(n)] of big;
			for(i = 0; i < n; i++)
				bigs[i] = getl();
			dat = ref Data.Bigs(op, n, offset, bigs);
		* =>
			dat = ref Data.Zero(op, n, offset);
		}
		m.data = dat :: m.data;
	}

	m.data = revdat(m.data);

	m.name = gets();

	m.links = array[count(m.lsize)] of ref Link;
	for(i = 0; i < m.lsize; i++) {
		l := ref Link;
		l.pc = operand();
		l.desc = operand();
		l.sig = getw();
		l.name = gets();

		m.links[i] = l;
	}

	if(m.rt & Dis->HASLDT0)
		raise "obsolete dis";

	if(m.rt & Dis->HASLDT){
		nl := operand();
		imps := array[count(nl)] of array of ref Import;
		for(i = 0; i < nl; i++){
			n := operand();
			imps[i] = array[count(n)] of ref Import;
			for(j := 0; j < n; j++){
				imps[i][j] = im := ref Import;
				im.sig = getw();
				im.name = gets();
			}
		}
		disptr++;
		m.imports = imps;
	}

	if(m.rt & Dis->HASEXCEPT){
		nh := operand();	# number of handlers
		hs := array[count(nh)] of ref Handler;
		for(i = 0; i < nh; i++){
			h := hs[i] = ref Handler;
			h.eoff = operand();
			h.pc1 = operand();
			h.pc2 = operand();
			t := operand();
			if(t >= 0)
				h.t = m.types[t];
			n := operand();	
			h.ne = n>>16;
			n &= 16rffff;	# number of cases
			h.etab = array[n+1] of ref Except;
			for(j := 0; j < n; j++){
				e := h.etab[j] = ref Except;
				k := disptr;
				while(int disobj[disptr++])	# pattern
					;
				e.s = string disobj[k: disptr-1];
				e.pc = operand();
			}
			e := h.etab[j] = ref Except;
			e.pc = operand();	# * pc
		}
		disptr++;	# 0 byte
		m.handlers = hs;
	}

	m.srcpath = gets();

	# the digests of the links' and imports' types, in their order
	if(m.rt & Dis->HASSIGS){
		nd := len m.links;
		for(i = 0; i < len m.imports; i++)
			nd += len m.imports[i];
		n := operand();
		if(n != nd || disptr > len disobj || n > (len disobj - disptr)/SIGDLEN){
			disobj = nil;
			return (nil, "bad type digests");
		}
		for(i = 0; i < len m.links; i++)
			m.links[i].dig = getdig();
		for(i = 0; i < len m.imports; i++)
			for(j := 0; j < len m.imports[i]; j++)
				m.imports[i][j].dig = getdig();
	}

	if(m.rt & Dis->HASVARS){
		m.vars = getvars();
		m.funcs = array[count(operand())] of ref Func;
		for(i = 0; i < len m.funcs; i++){
			f := m.funcs[i] = ref Func;
			f.name = gets();
			f.pc = operand();
		}
		if(m.rt & Dis->HASFNS){
			if(operand() != len m.funcs){
				disobj = nil;
				return (nil, "bad function types");
			}
			for(i = 0; i < len m.funcs; i++){
				f := m.funcs[i];
				(f.dig, f.adts) = gettype();
				(f.fdig, f.fadts) = gettype();
				f.desc = operand();
			}
			m.ilists = array[count(operand())] of string;
			for(i = 0; i < len m.ilists; i++)
				m.ilists[i] = gets();
			m.mtypes = array[count(operand())] of ref Mtype;
			for(i = 0; i < len m.mtypes; i++){
				t := m.mtypes[i] = ref Mtype;
				t.name = gets();
				(t.dig, t.adts) = gettype();
			}
			m.calls = array[count(operand())] of (int, int);
			for(i = 0; i < len m.calls; i++){
				pc := operand();
				m.calls[i] = (pc, operand());
			}
			if(len m.ilists != len m.imports){
				disobj = nil;
				return (nil, "bad names of imports");
			}
			l: list of ref Adt;
			while((i = operand()) == 1){
				a := getadt();
				a.tags = array[count(operand())] of ref Adt;
				for(i = 0; i < len a.tags; i++)
					a.tags[i] = getadt();
				l = a :: l;
			}
			if(i != 0){
				disobj = nil;
				return (nil, "bad adts");
			}
			m.adts = array[len l] of ref Adt;
			for(i = len l; --i >= 0; l = tl l)
				m.adts[i] = hd l;
		}
	}

	disobj = nil;
	return (m, nil);
}

operand(): int
{
	if(disptr >= len disobj)
		return -1;

	b := int disobj[disptr++];

	case b & 16rC0 {
	16r00 =>
		return b;
	16r40 =>
		return b | ~16r7F;
	16r80 =>
		if(disptr >= len disobj)
			return -1;
		if(b & 16r20)
			b |= ~16r3F;
		else
			b &= 16r3F;
		return (b<<8) | int disobj[disptr++];
	16rC0 =>
		if(disptr+2 >= len disobj)
			return -1;
		if(b & 16r20)
			b |= ~16r3F;
		else
			b &= 16r3F;
		b = b<<24 |
			(int disobj[disptr]<<16) |
		    	(int disobj[disptr+1]<<8)|
		    	int disobj[disptr+2];
		disptr += 3;
		return b;
	}
	return 0;
}

getdig(): array of byte
{
	d := array[SIGDLEN] of byte;
	d[0:] = disobj[disptr:disptr+SIGDLEN];
	disptr += SIGDLEN;
	return d;
}

getw(): int
{
	if(disptr+3 >= len disobj)
		return -1;
	i := (int disobj[disptr+0]<<24) |
	     (int disobj[disptr+1]<<16) |
	     (int disobj[disptr+2]<<8) |
	      int disobj[disptr+3];

	disptr += 4;
	return i;
}

getl(): big
{
	if(disptr+7 >= len disobj)
		return big -1;
	i := (big disobj[disptr+0]<<56) |
	     (big disobj[disptr+1]<<48) |
	     (big disobj[disptr+2]<<40) |
	     (big disobj[disptr+3]<<32) |
	     (big disobj[disptr+4]<<24) |
	     (big disobj[disptr+5]<<16) |
	     (big disobj[disptr+6]<<8) |
	      big disobj[disptr+7];

	disptr += 8;
	return i;
}

# the digest of a type, and the adts in it
gettype(): (array of byte, array of int)
{
	if(disptr + VDIGLEN > len disobj)
		raise "short";
	d := disobj[disptr:disptr+VDIGLEN];
	disptr += VDIGLEN;
	return (d, getadts());
}

getadts(): array of int
{
	a := array[count(operand())] of int;
	for(i := 0; i < len a; i++)
		a[i] = operand();
	return a;
}

getvars(): array of ref Var
{
	a := array[count(operand())] of ref Var;
	for(i := 0; i < len a; i++){
		v := a[i] = ref Var;
		v.name = gets();
		v.off = operand();
		v.size = operand();
		v.typ = gets();
		v.adts = getadts();
	}
	return a;
}

getadt(): ref Adt
{
	a := ref Adt;
	a.name = gets();
	a.desc = operand();
	a.size = operand();
	a.fields = getvars();
	return a;
}

gets(): string
{
	s := disptr;
	while(disptr < len disobj && disobj[disptr] != byte 0)
		disptr++;

	v := string disobj[s:disptr];
	disptr++;
	return v;
}

revdat(d: list of ref Data): list of ref Data
{
	t: list of ref Data;

	while(d != nil) {
		t = hd d :: t;
		d = tl d;
	}
	return t;
}

op2s(op: int): string
{
	if(op < 0 || op >= len optab)
		return sys->sprint("OP%d", op);
	return optab[op];
}

inst2s(o: ref Inst): string
{
	fi := 0;
	si := 0;
	s := sprint("%-10s", op2s(o.op));
	src := "";
	dst := "";
	mid := "";
	case (o.addr>>3) & 7 {
	AFP =>
		src = sprint("%d(fp)", o.src);
	AMP =>
		src = sprint("%d(mp)", o.src);
	AIMM =>
		src = sprint("$%d", o.src);
	AIND|AFP =>
		fi = (o.src>>16) & 16rFFFF;
		si = o.src & 16rFFFF;
		src = sprint("%d(%d(fp))", si, fi);
	AIND|AMP =>
		fi = (o.src>>16) & 16rFFFF;
		si = o.src & 16rFFFF;
		src = sprint("%d(%d(mp))", si, fi);
	}

	case o.addr & ARM {
	AXIMM =>
		mid = sprint("$%d", o.mid);
	AXINF =>
		mid = sprint("%d(fp)", o.mid);
	AXINM =>
		mid = sprint("%d(mp)", o.mid);
	}

	case o.addr & 7 {
	AFP =>
		dst = sprint("%d(fp)", o.dst);
	AMP =>
		dst = sprint("%d(mp)", o.dst);
	AIMM =>
		dst = sprint("$%d", o.dst);
	AIND|AFP =>
		fi = (o.dst>>16) & 16rFFFF;
		si = o.dst & 16rFFFF;
		dst = sprint("%d(%d(fp))", si, fi);
	AIND|AMP =>
		fi = (o.dst>>16) & 16rFFFF;
		si = o.dst & 16rFFFF;
		dst = sprint("%d(%d(mp))", si, fi);
	}
	if(mid == "") {
		if(src == "")
			s += sprint("%s", dst);
		else if(dst == "")
			s += sprint("%s", src);
		else
			s += sprint("%s, %s", src, dst);
	}
	else
		s += sprint("%s, %s, %s", src, mid, dst);

	return s;
}

# The source path a module was compiled from, as loadobj reads it. It
# was the last string of the file until the type digests came after it
# (dis(6)); taken from the end, it was digest bytes, and every caller
# (debug(2), stack(1), the profiler, deb(1)) found no source.
src(disf: string): string
{
	(m, nil) := loadobj(disf);
	if(m == nil)
		return nil;
	s := m.srcpath;
	if(s != nil && s[0] == '/')
		return s;
	return nil;
}

# ---- writing an object file (loadobj's inverse; dis(6)) ----

Obuf: adt {
	b:	array of byte;
	n:	int;
};

obyte(o: ref Obuf, v: int)
{
	if(o.n >= len o.b) {
		nb := array[2 * len o.b] of byte;
		nb[0:] = o.b[0:o.n];
		o.b = nb;
	}
	o.b[o.n++] = byte v;
}

obytes(o: ref Obuf, a: array of byte)
{
	for(i := 0; i < len a; i++)
		obyte(o, int a[i]);
}

# an operand: one, two or four bytes, signed, as operand() reads them
oop(o: ref Obuf, v: int)
{
	if(v >= -64 && v <= 63)
		obyte(o, v & 16r7F);
	else if(v >= -8192 && v <= 8191) {
		obyte(o, 16r80 | ((v >> 8) & 16r3F));
		obyte(o, v & 16rFF);
	} else {
		obyte(o, 16rC0 | ((v >> 24) & 16r3F));
		obyte(o, (v >> 16) & 16rFF);
		obyte(o, (v >> 8) & 16rFF);
		obyte(o, v & 16rFF);
	}
}

oword(o: ref Obuf, v: int)
{
	obyte(o, (v >> 24) & 16rFF);
	obyte(o, (v >> 16) & 16rFF);
	obyte(o, (v >> 8) & 16rFF);
	obyte(o, v & 16rFF);
}

obig(o: ref Obuf, v: big)
{
	oword(o, int (v >> 32));
	oword(o, int v);
}

ostr(o: ref Obuf, s: string)
{
	obytes(o, array of byte s);
	obyte(o, 0);
}

# an instruction's src or dst: one operand, or two for an indirection
oaddr(o: ref Obuf, mode, v: int)
{
	case mode {
	AFP or AMP or AIMM =>
		oop(o, v);
	AIND|AFP or AIND|AMP =>
		# (the halves are 16 bits each: an outer offset past 32767
		# makes v negative)
		oop(o, (v >> 16) & 16rFFFF);
		oop(o, v & 16rFFFF);
	}
}

writeobj(m: ref Mod): array of byte
{
	o := ref Obuf(array[4096] of byte, 0);
	if(m.sign != nil) {
		oop(o, SMAGIC);
		oop(o, len m.sign);
		obytes(o, m.sign);
	} else
		oop(o, XMAGIC);
	rt := m.rt & ~(HASLDT|HASEXCEPT|HASSIGS|HASVARS|HASFNS);
	if(m.imports != nil)
		rt |= HASLDT;
	if(m.handlers != nil)
		rt |= HASEXCEPT;
	# the digests are written when every link and import has one
	nd := 0;
	sigs := 1;
	for(i := 0; i < len m.links; i++){
		nd++;
		if(len m.links[i].dig != SIGDLEN)
			sigs = 0;
	}
	for(i = 0; i < len m.imports; i++) {
		for(j := 0; j < len m.imports[i]; j++) {
			nd++;
			if(len m.imports[i][j].dig != SIGDLEN)
				sigs = 0;
		}
	}
	if(sigs)
		rt |= HASSIGS;
	vars := sigs && m.vars != nil;	# they follow the digests
	if(vars)
		rt |= HASVARS;
	fns := vars && m.ilists != nil && len m.ilists == len m.imports;
	for(i = 0; fns && i < len m.funcs; i++)
		fns = len m.funcs[i].dig == VDIGLEN && len m.funcs[i].fdig == VDIGLEN;
	if(fns)
		rt |= HASFNS;
	oop(o, rt);
	oop(o, m.ssize);
	oop(o, len m.inst);
	oop(o, m.dsize);
	oop(o, len m.types);
	oop(o, len m.links);
	oop(o, m.entry);
	oop(o, m.entryt);
	for(i = 0; i < len m.inst; i++) {
		in := m.inst[i];
		obyte(o, in.op);
		obyte(o, in.addr);
		case in.addr & ARM {
		AXIMM or AXINF or AXINM =>
			oop(o, in.mid);
		}
		oaddr(o, (in.addr >> 3) & 7, in.src);
		oaddr(o, in.addr & 7, in.dst);
	}
	for(i = 0; i < len m.types; i++) {
		t := m.types[i];
		oop(o, i);
		oop(o, t.size);
		oop(o, len t.map);
		obytes(o, t.map);
	}
	for(dl := m.data; dl != nil; dl = tl dl) {
		d := hd dl;
		kind := d.op >> 4;
		if(d.n > 0 && d.n < DMAX)
			obyte(o, (kind << 4) | d.n);
		else {
			obyte(o, kind << 4);
			oop(o, d.n);
		}
		oop(o, d.off);
		pick dd := d {
		Bytes =>
			obytes(o, dd.bytes);
		Words =>
			for(j := 0; j < len dd.words; j++)
				oword(o, dd.words[j]);
		String =>
			obytes(o, array of byte dd.str);
		Reals =>
			if(math == nil)
				raise "dis: writeobj: reals need the math module";
			for(j := 0; j < len dd.reals; j++)
				obig(o, math->realbits64(dd.reals[j]));
		Array =>
			oword(o, dd.typex);
			oword(o, dd.length);
		Aindex =>
			oword(o, dd.index);
		Bigs =>
			for(j := 0; j < len dd.bigs; j++)
				obig(o, dd.bigs[j]);
		}
	}
	obyte(o, 0);
	ostr(o, m.name);
	for(i = 0; i < len m.links; i++) {
		l := m.links[i];
		oop(o, l.pc);
		oop(o, l.desc);
		oword(o, l.sig);
		ostr(o, l.name);
	}
	if(m.imports != nil) {
		oop(o, len m.imports);
		for(i = 0; i < len m.imports; i++) {
			oop(o, len m.imports[i]);
			for(j := 0; j < len m.imports[i]; j++) {
				oword(o, m.imports[i][j].sig);
				ostr(o, m.imports[i][j].name);
			}
		}
		obyte(o, 0);
	}
	if(m.handlers != nil) {
		oop(o, len m.handlers);
		for(i = 0; i < len m.handlers; i++) {
			h := m.handlers[i];
			oop(o, h.eoff);
			oop(o, h.pc1);
			oop(o, h.pc2);
			t := -1;
			for(j := 0; j < len m.types; j++)
				if(m.types[j] == h.t)
					t = j;
			oop(o, t);
			n := len h.etab - 1;
			oop(o, (h.ne << 16) | n);
			for(j = 0; j < n; j++) {
				ostr(o, h.etab[j].s);
				oop(o, h.etab[j].pc);
			}
			oop(o, h.etab[n].pc);
		}
		obyte(o, 0);
	}
	ostr(o, m.srcpath);
	if(sigs) {
		oop(o, nd);
		for(i = 0; i < len m.links; i++)
			obytes(o, m.links[i].dig);
		for(i = 0; i < len m.imports; i++) {
			for(j := 0; j < len m.imports[i]; j++)
				obytes(o, m.imports[i][j].dig);
		}
	}
	if(vars) {
		ovars(o, m.vars);
		oop(o, len m.funcs);
		for(i = 0; i < len m.funcs; i++) {
			ostr(o, m.funcs[i].name);
			oop(o, m.funcs[i].pc);
		}
		if(fns) {
			oop(o, len m.funcs);
			for(i = 0; i < len m.funcs; i++) {
				otype(o, m.funcs[i].dig, m.funcs[i].adts);
				otype(o, m.funcs[i].fdig, m.funcs[i].fadts);
				oop(o, m.funcs[i].desc);
			}
			oop(o, len m.ilists);
			for(i = 0; i < len m.ilists; i++)
				ostr(o, m.ilists[i]);
			oop(o, len m.mtypes);
			for(i = 0; i < len m.mtypes; i++){
				ostr(o, m.mtypes[i].name);
				otype(o, m.mtypes[i].dig, m.mtypes[i].adts);
			}
			oop(o, len m.calls);
			for(i = 0; i < len m.calls; i++){
				(pc, k) := m.calls[i];
				oop(o, pc);
				oop(o, k);
			}
			for(i = 0; i < len m.adts; i++){
				oop(o, 1);
				oadt(o, m.adts[i]);
				oop(o, len m.adts[i].tags);
				for(j := 0; j < len m.adts[i].tags; j++)
					oadt(o, m.adts[i].tags[j]);
			}
			oop(o, 0);
		}
	}
	return o.b[0:o.n];
}

otype(o: ref Obuf, dig: array of byte, adts: array of int)
{
	obytes(o, dig);
	oadts(o, adts);
}

oadts(o: ref Obuf, adts: array of int)
{
	oop(o, len adts);
	for(i := 0; i < len adts; i++)
		oop(o, adts[i]);
}

ovars(o: ref Obuf, v: array of ref Var)
{
	oop(o, len v);
	for(i := 0; i < len v; i++) {
		ostr(o, v[i].name);
		oop(o, v[i].off);
		oop(o, v[i].size);
		ostr(o, v[i].typ);
		oadts(o, v[i].adts);
	}
}

oadt(o: ref Obuf, a: ref Adt)
{
	ostr(o, a.name);
	oop(o, a.desc);
	oop(o, a.size);
	ovars(o, a.fields);
}
