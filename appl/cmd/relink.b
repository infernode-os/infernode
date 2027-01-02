implement Relink;

#
# relink: modules replaced under the programs that have them loaded.
#
# Each line of standard input names a module whose file has been
# replaced: path, the file as it is loaded, now the new one, and old,
# the file it was.  relink works out which variables of the module's data
# are the same in both, and where, and which functions are, from what
# the compiler puts in the files (dis(6)), and has the kernel put the
# new module in the old one's place (cons(3)).  docs/RELINK.md has the
# rules, and why.  It answers each line with one; what could not be
# replaced before a module after it was is tried again.  Given a file,
# it serves it, in the name space it was started in: such a line written
# to it is done when the write is answered, and what became of it is read
# from the file.  The control file is then its standard input.
#
# The control file is opened once in the life of the system, so there
# is one relink, started by the boot (lib/sh/distwatch).  -n prints the
# request and opens nothing.
#

include "sys.m"; sys: Sys;
include "draw.m";
include "bufio.m"; bufio: Bufio; Iobuf: import bufio;
include "keyring.m"; kr: Keyring;
include "dis.m"; dism: Dis;
include "relink.m";

Relink: module { init: fn(nil: ref Draw->Context, args: list of string); };

IBEQB: con 87;
ICONSP: con 28;
IEXIT: con 15;
IINDB: con 116;
IINDC: con 82;
IINDF: con 115;
IINDL: con 145;
IINDW: con 114;
IINDX: con 40;
ILEA: con 39;
IMOVMP: con 43;
IMOVP: con 41;
IMOVW: con 45;
IRAISE: con 158;
IRET: con 12;
ISEND: con 24;
ISLICEA: con 111;
IBGEC: con 110;
IBNEL: con 129;
IBEQL: con 134;
ICALL: con 4;
ICASE: con 14;
ICASEC: con 144;
ICASEL: con 159;
IFRAME: con 5;
IGOTO: con 3;
IJMP: con 13;
ILOAD: con 8;
IMCALL: con 9;
IMFRAME: con 11;
IMOVPC: con 146;
IMSPAWN: con 10;
INEW: con 16;
INEWA: con 17;
INEWAZ: con 157;
INEWCM: con 22;
INEWCMP: con 23;
INEWZ: con 156;
IALT: con 1;
INBALT: con 2;
IRECV: con 25;
ISELF: con 174;
ISPAWN: con 6;

Mv: adt {
	mod:	ref Dis->Mod;
	at:	array of string;	# what the file puts in each word of the data
	ends:	array of int;	# where each function ends
	names:	array of string;	# of its lists of imports
	ltyps:	array of string;	# the type of a variable of each (limbo's vtype)
	own:	array of string;	# of its types: the adt that what it is of is one of, by a ref to it
};

# a version and the next: their adts
Pair: adt {
	o, n:	ref Mv;
	next:	array of int;		# for each of the old's: the new's that is the same, or as it and longer; -1 none
	grown:	array of int;		# whether that is longer
	old:	array of int;		# and where the new has oldX, for those there are; 0 it has not
	others:	array of string;	# or, if only other modules make them: nil if they all have been made longer, or why not
};

# a module that is to be replaced, with others
Noted: adt {
	path, old:	string;
	done:	int;
	adts:	array of ref Dis->Adt;	# its old one's, and its new one's, once they are wanted
	nadts:	array of ref Dis->Adt;
};
noted: list of ref Noted;
allnoted := 1;	# and there are no more to come
soon := 0;	# one was refused only as there may be
ctlfd: ref Sys->FD;

Req: adt {
	text:	string;
	start:	string;		# why relinked is to be called, or nil
	longer:	int;		# what there is of some adt is to be longer
};

mkmv(m: ref Dis->Mod): ref Mv
{
	v := ref Mv(m, array[m.dsize/8+1] of string, array[len m.funcs] of int, array[len m.imports] of string, array[len m.imports] of string, array[len m.types] of string);
	in := -1;	# the word whose array is being filled
	deep := 0;
	for(l := m.data; l != nil; l = tl l){
		d := hd l;
		s := "";
		pick x := d {
		Aindex =>
			if(deep++ == 0)
				in = x.off/8;
			s = "[" + string x.index;
		Arestore =>
			if(--deep == 0)
				in = -1;
			s = "]";
		String =>
			s = "s" + x.str;
		Array =>
			s = sys->sprint("A%s,%d", tydesc(m, x.typex), x.length);
		Words =>
			for(i := 0; i < x.n; i++)
				put(v, in, x.off+8*i, "w" + string x.words[i]);
		Bigs =>
			for(i := 0; i < x.n; i++)
				put(v, in, x.off+8*i, "w" + string x.bigs[i]);
		Reals =>
			for(i := 0; i < len x.reals; i++)
				put(v, in, x.off+8*i, "f" + sys->sprint("%.17g", x.reals[i]));
		Bytes =>
			for(i := 0; i < x.n; i++)
				s += sys->sprint("b%d.%d", (x.off+i)&7, int x.bytes[i]);
		}
		if(s != "")
			put(v, in, d.off, s);
	}
	for(i := 0; i < len m.funcs; i++){
		e := len m.inst;
		for(j := 0; j < len m.funcs; j++)
			if(m.funcs[j].pc > m.funcs[i].pc && m.funcs[j].pc < e)
				e = m.funcs[j].pc;
		v.ends[i] = e;
	}
	# two of one name are told apart by their order
	for(i = 0; i < len m.ilists; i++){
		k := 0;
		for(j := 0; j < i; j++)
			if(m.ilists[j] == m.ilists[i])
				k++;
		v.names[i] = m.ilists[i] + " " + string k;
		name := m.ilists[i];
		if(len name > 3 && name[:3] == ".m.")
			name = name[3:];
		v.ltyps[i] = "m" + name;
	}
	for(i = 0; i < len m.adts; i++){
		a := m.adts[i];
		k := 0;
		for(j := 0; j < i; j++)
			if(m.adts[j].name == a.name)
				k++;
		name := a.name + " " + string k;
		setown(v, a, name);
		for(j = 0; j < len a.tags; j++)
			setown(v, a.tags[j], name + "." + a.tags[j].name);
	}
	return v;
}

setown(v: ref Mv, a: ref Dis->Adt, name: string)
{
	if(a.desc >= 0 && a.desc < len v.own)
		v.own[a.desc] = name;
}

#
# Which adts of the old are in the new: with the same fields in the same
# places, or with those and more after them.  A ref to one is a ref to
# the other, once what there are have been made as long.  One is not if
# what it has fields of is not: all are taken to be, until none is found
# that is not.
#
mkpair(o, n: ref Mv): ref Pair
{
	p := ref Pair(o, n, array[len o.mod.adts] of {* => -1}, array[len o.mod.adts] of {* => 0}, array[len o.mod.adts] of {* => 0}, array[len o.mod.adts] of string);
	for(i := 0; i < len p.next; i++){
		# two of a name are told apart by their order
		k := 0;
		for(j := 0; j < i; j++)
			if(o.mod.adts[j].name == o.mod.adts[i].name)
				k++;
		for(j = 0; j < len n.mod.adts; j++)
			if(n.mod.adts[j].name == o.mod.adts[i].name && k-- == 0){
				p.next[i] = j;
				p.grown[i] = len n.mod.adts[j].fields > len o.mod.adts[i].fields;
				for(k = 0; k < len n.mod.vars; k++)
					if(isoldof(n, n.mod.vars[k]) && n.mod.vars[k].adts[0] == 2*j)
						p.old[i] = n.mod.vars[k].off;
				if(p.grown[i] && o.mod.adts[i].desc < 0)
					p.others[i] = makers(o.mod.adts[i], n.mod.adts[j]);
				break;
			}
	}
	for(more := 1; more;){
		more = 0;
		for(i = 0; i < len p.next; i++)
			# (one nothing is said of is another: a call may hold one, but no variable)
			if(p.next[i] >= 0 && (p.grown[i] && !said(p, i) || !sameadt(p, i))){
				p.next[i] = -1;
				more = 1;
			}
	}
	return p;
}

# what the fields added are in those there are has been said: here, or where they are made
said(p: ref Pair, i: int): int
{
	if(p.o.mod.adts[i].desc < 0)
		return p.others[i] == nil;
	return p.old[i] != 0;
}

#
# An adt other modules make, and this has refs to.  Those there are are as
# long as in the new once each module that makes them has been replaced,
# so those go first.  nil if they have, or why not.
#
makers(a, b: ref Dis->Adt): string
{
	if(!allnoted){
		soon = 1;
		return "those there are are made by another module";
	}
	n := 0;
	for(l := noted; l != nil; l = tl l){
		m := hd l;
		if(m.adts == nil){
			(o, nil) := dism->loadobj(m.old);
			(w, nil) := dism->loadobj(m.path);
			if(o == nil || w == nil)
				continue;
			m.adts = array[len o.adts] of ref Dis->Adt;
			m.adts[0:] = o.adts;
			m.nadts = array[len w.adts] of ref Dis->Adt;
			m.nadts[0:] = w.adts;
		}
		if(!has(m.adts, a) || !has(m.nadts, b))
			continue;
		if(!m.done && ctlfd != nil)	# there may be none of it
			m.done = loaded(ctlfd, m.path, m.old).t1 == 0;
		if(!m.done)
			return "those there are are made by " + m.path + ", which has to be replaced first";
		n++;
	}
	if(n == 0)
		return "those there are are made by another module";
	return nil;
}

# one that is made there, of that name and those fields
has(l: array of ref Dis->Adt, a: ref Dis->Adt): int
{
	for(i := 0; i < len l; i++){
		b := l[i];
		if(b.name != a.name || b.desc < 0 || len b.fields != len a.fields)
			continue;
		for(j := 0; j < len a.fields; j++)
			if(a.fields[j].name != b.fields[j].name || a.fields[j].off != b.fields[j].off || a.fields[j].typ != b.fields[j].typ)
				break;
		if(j == len a.fields)
			return 1;
	}
	return 0;
}

# a line that says what is to be replaced, before any is
note(path, old: string)
{
	noted = ref Noted(path, old, 0, nil, nil) :: noted;
}

noteddone(path: string, n: int)
{
	for(l := noted; l != nil; l = tl l)
		if((hd l).path == path)
			(hd l).done = n;
}

sameadt(p: ref Pair, i: int): int
{
	a := p.o.mod.adts[i];
	b := p.n.mod.adts[p.next[i]];
	if(!samefields(p, a, b) || len a.tags != len b.tags)
		return 0;
	# what there are is found by the type they were made by: in each version, or it is lost
	if(a.desc >= 0 && b.desc < 0)
		return 0;
	if(p.grown[i])
		return len a.tags == 0;
	if(a.size != b.size)
		return 0;
	for(j := 0; j < len a.tags; j++)
		if(a.tags[j].name != b.tags[j].name || a.tags[j].size != b.tags[j].size
		|| len a.tags[j].fields != len b.tags[j].fields || !samefields(p, a.tags[j], b.tags[j]))
			return 0;
	return 1;
}

# whether b begins with the fields a has
samefields(p: ref Pair, a, b: ref Dis->Adt): int
{
	if(len a.fields > len b.fields)
		return 0;
	for(i := 0; i < len a.fields; i++){
		f := a.fields[i];
		g := b.fields[i];
		if(f.name != g.name || f.off != g.off || !samevar(p, f, g))
			return 0;
	}
	return 1;
}

samevar(p: ref Pair, v, w: ref Dis->Var): int
{
	return v.size == w.size && v.typ == w.typ && sameadts(p, v.adts, w.adts);
}

# a type's text, or digest, is the same: and what adts it has are
sameadts(p: ref Pair, a, b: array of int): int
{
	if(len a != len b)
		return 0;
	for(i := 0; i < len a; i++){
		x := a[i]>>1;
		if(x < 0 || x >= len p.next || p.next[x] < 0 || p.next[x] != b[i]>>1 || (a[i]&1) != (b[i]&1))
			return 0;
		if((a[i]&1) && p.grown[x])	# one is in it
			return 0;
	}
	return 1;
}

sametype(p: ref Pair, f, g: ref Dis->Func): int
{
	return eq(f.dig, g.dig) && sameadts(p, f.adts, g.adts);
}

#
# The types of what there is a ref to: those of the old that are of the
# new, and are to be as long.  What the fields added are in those there
# are is for the new one's relinked to say: it finds them in the array
# oldX, for an adt X, with what is a number or a string as it was.
#
shapes(p: ref Pair): (string, int)
{
	r := "";
	longer := 0;
	for(i := 0; i < len p.next; i++){
		if(p.next[i] < 0)
			continue;
		a := p.o.mod.adts[i];
		b := p.n.mod.adts[p.next[i]];
		for(j := 0; j < len a.tags; j++)
			if(a.tags[j].desc >= 0 && b.tags[j].desc >= 0)
				r += sys->sprint("y %d %d 0\n", a.tags[j].desc, b.tags[j].desc);
		if(a.desc < 0 || b.desc < 0)
			continue;
		end := 0;
		if(p.grown[i]){
			if(len a.fields == 0)
				raise "relink:" + a.name + " had nothing in it";
			f := a.fields[len a.fields-1];
			end = f.off+f.size;
			r += sys->sprint("h %d %d 0\n", a.desc, p.old[i]);
			longer = 1;
		}
		r += sys->sprint("y %d %d %d\n", a.desc, b.desc, end);
	}
	return (r, longer);
}

# whether v is an array oldX of ref X
isoldof(m: ref Mv, v: ref Dis->Var): int
{
	if(len v.name < 4 || v.name[:3] != "old" || len v.adts != 1 || (v.adts[0]&1))
		return 0;
	a := m.mod.adts[v.adts[0]>>1].name;
	return v.name[3:] == a && v.typ == "ARa" + a + "@0";
}

#
# Which of the old's functions make what, by their types: a call left in
# one goes on making them as they were, itself or in what it calls of its
# own version (link says which are not).
#
makes(m: ref Mv, link: array of int): string
{
	nf := len m.mod.funcs;
	l := array[nf] of list of int;
	for(more := 1; more;){
		more = 0;
		for(f := 0; f < nf; f++)
			for(pc := m.mod.funcs[f].pc; pc < m.ends[f]; pc++){
				i := m.mod.inst[pc];
				case i.op {
				INEW or INEWZ =>
					if(i.src >= 0 && i.src < len m.own && m.own[i.src] != nil && !isin(i.src, l[f])){
						l[f] = i.src :: l[f];
						more = 1;
					}
				ICALL or ISPAWN =>
					g := fnat1(m, i.dst);
					if(g < 0 || link[g] >= 0)
						break;
					for(t := l[g]; t != nil; t = tl t)
						if(!isin(hd t, l[f])){
							l[f] = hd t :: l[f];
							more = 1;
						}
				}
			}
	}
	r := "";
	for(f := 0; f < nf; f++)
		for(t := l[f]; t != nil; t = tl t)
			r += sys->sprint("x %d %d %d\n", m.mod.funcs[f].pc, hd t, m.ends[f]-m.mod.funcs[f].pc);
	return r;
}

isin(v: int, l: list of int): int
{
	for(; l != nil; l = tl l)
		if(hd l == v)
			return 1;
	return 0;
}

put(v: ref Mv, in, off: int, s: string)
{
	if(in >= 0){
		s = sys->sprint("%d:%s", off, s);
		off = in*8;
	}
	if(off >= 0 && off/8 < len v.at)
		v.at[off/8] += s;
}

# what an operand in the module's data is: a variable's name and how far in, or a constant
mpname(m: ref Mv, o: int): string
{
	for(i := 0; i < len m.mod.vars; i++){
		v := m.mod.vars[i];
		if(o >= v.off && o < v.off+v.size)
			return v.name + "+" + string (o-v.off);
	}
	return "=" + slot(m, o);	# with nothing there, a zero
}

slot(m: ref Mv, o: int): string
{
	if(o < 0 || o/8 >= len m.at)
		return "?";
	return string (o&7) + m.at[o/8];
}

word(m: ref Mv, o: int): int
{
	s := "";
	if(o >= 0 && o/8 < len m.at)
		s = m.at[o/8];
	if(s == nil)
		return 0;
	if(s[0] != 'w')
		raise "relink:bad case table";
	return int s[1:];
}

# a case's or goto's table, its places in the code by function
table(m: ref Mv, op, o: int): string
{
	n := word(m, o);
	if(op != IGOTO && n < 0)
		n = -n-1;
	first := o+8;
	wide := 3;
	pcat := 2;
	case op {
	IGOTO =>
		# its count is the word before
		n = word(m, o-8);
		first = o;
		wide = 1;
		pcat = 0;
	ICASEL =>
		first = o+16;
		wide = 4;
	}
	if(n < 0 || n > len m.at)
		raise "relink:bad case table";
	s := string n;
	for(i := 0; i < n; i++)
		for(j := 0; j < wide; j++){
			p := first + 8*(i*wide+j);
			if(j == pcat)
				s += "," + fnat(m, word(m, p));
			else if(j < pcat)
				s += "," + slot(m, p);
		}
	if(op != IGOTO)
		s += "," + fnat(m, word(m, first+8*n*wide));
	return s;
}

tydesc(m: ref Dis->Mod, i: int): string
{
	if(i < 0 || i >= len m.types)
		return "?";
	s := string m.types[i].size;
	for(j := 0; j < len m.types[i].map; j++)
		s += sys->sprint(".%2.2x", int m.types[i].map[j]);
	return s;
}

operand(m: ref Mv, mode, v: int): string
{
	case mode {
	Dis->AMP => return "mp " + mpname(m, v);
	Dis->AIND|Dis->AMP => return sys->sprint("%d(mp %s)", v&16rFFFF, mpname(m, (v>>16)&16rFFFF));
	Dis->AXXX => return "";
	}
	return sys->sprint("%d:%d", mode, v);
}

fnat(m: ref Mv, pc: int): string
{
	for(i := 0; i < len m.mod.funcs; i++)
		if(pc >= m.mod.funcs[i].pc && pc < m.ends[i])
			return sys->sprint("%s+%d", m.mod.funcs[i].name, pc-m.mod.funcs[i].pc);
	return "?";
}

# the handle a call is by, as an operand: its mode and where
handle(i: ref Dis->Inst): (int, int)
{
	if(i.op == IMFRAME)
		return ((i.addr>>3)&7, i.src);
	return (i.addr&7, i.dst);
}

iscall(i: ref Dis->Inst): int
{
	return (i.op == IMFRAME || i.op == IMCALL || i.op == IMSPAWN) && (i.addr&Dis->ARM) == Dis->AXIMM;
}

varat(m: ref Mv, o: int): ref Dis->Var
{
	for(i := 0; i < len m.mod.vars; i++){
		v := m.mod.vars[i];
		if(o >= v.off && o < v.off+v.size)
			return v;
	}
	return nil;
}

#
# Which list of imports the call at pc is by: that which modules of its
# type are loaded with.  Given: nothing of the type
# is loaded here, and the module was given to this one, which calls it by
# its place in the whole type (limbo's modrefable).  Unknown: it cannot
# be said.
#
Unknown: con -1;
Given: con -2;

listof(m: ref Mv, pc: int): int
{
	(mode, o) := handle(m.mod.inst[pc]);
	if(mode == Dis->AMP)
		return listofmp(m, o);
	lo := 0;
	hi := len m.mod.calls;
	while(lo < hi){
		k := (lo+hi)/2;
		(p, l) := m.mod.calls[k];
		if(p == pc){
			if(l > len m.mod.imports)
				return Unknown;
			if(l == 0)
				return Given;
			return l-1;
		}
		if(p < pc)
			lo = k+1;
		else
			hi = k;
	}
	return Unknown;
}

listofmp(m: ref Mv, o: int): int
{
	if((d := varat(m, o)) != nil){
		if(d.off != o)
			return Unknown;		# in something else
		for(i := 0; i < len m.ltyps; i++)
			if(d.typ == m.ltyps[i])
				return i;
		return Given;
	}
	k := Given;
	for(p := 0; p < len m.mod.inst; p++){
		l := m.mod.inst[p];
		if(l.op != ILOAD || (l.addr&7) != Dis->AMP || l.dst != o)
			continue;
		if((l.addr&Dis->ARM) != Dis->AXIMM || (k >= 0 && k != l.mid))
			return Unknown;
		k = l.mid;
	}
	return k;
}

# the module's own functions are called by reference through a handle of its
# own (load $self), in a variable with no name.  Only that has one of type t
isown(m: ref Mv, t: string): int
{
	some := 0;
	for(p := 0; p < len m.mod.inst; p++){
		l := m.mod.inst[p];
		if(l.op != ILOAD || (l.addr&Dis->ARM) != Dis->AXIMM || l.mid < 0 || l.mid >= len m.mod.ilists || m.mod.ilists[l.mid] != t)
			continue;
		if((l.addr&7) != Dis->AMP || varat(m, l.dst) != nil || ((l.addr>>3)&7) != Dis->AMP || slot(m, l.src) != "0s$self")
			return 0;
		some = 1;
	}
	return some;
}

# where that handle is, and by which list; -1 if it makes no such references
own(m: ref Mv): (int, int)
{
	for(p := 0; p < len m.mod.inst; p++){
		l := m.mod.inst[p];
		if(l.op == ILOAD && (l.addr&Dis->ARM) == Dis->AXIMM && (l.addr&7) == Dis->AMP && varat(m, l.dst) == nil
		&& ((l.addr>>3)&7) == Dis->AMP && slot(m, l.src) == "0s$self")
			return (l.dst, l.mid);
	}
	return (-1, -1);
}

# whether that handle goes nowhere but into references to functions, where a place in its list is beside it
onlyrefs(m: ref Mv, at, k: int): int
{
	for(p := 0; p < len m.mod.inst; p++){
		i := m.mod.inst[p];
		smode := (i.addr>>3)&7;
		if(i.op == ILOAD){
			if(i.mid == k && ((i.addr&7) != Dis->AMP || i.dst != at))
				return 0;
			continue;
		}
		if(branch(i.op) || i.op == IMCALL || i.op == IMSPAWN || i.op == IMFRAME)
			continue;
		if((i.addr&Dis->ARM) == Dis->AXINM && i.mid == at || (i.addr&7) == Dis->AMP && i.dst == at)
			return 0;
		if(smode == Dis->AMP && i.src == at && (i.op != IMOVP || p+1 >= len m.mod.inst || fnref(m, p+1) != k))
			return 0;
	}
	return 1;
}

# a reference to one is made of the handle and its place in the list: that, if it is one (movw), or -1
fnref(m: ref Mv, pc: int): int
{
	if(pc == 0)
		return -1;
	a := m.mod.inst[pc-1];
	b := m.mod.inst[pc];
	if(b.op != IMOVW || ((b.addr>>3)&7) != Dis->AIMM || (b.addr&7) != (Dis->AIND|Dis->AFP)
	|| a.op != IMOVP || ((a.addr>>3)&7) != Dis->AMP || (a.addr&7) != (Dis->AIND|Dis->AFP)
	|| a.dst+8 != b.dst || varat(m, a.src) != nil)
		return -1;
	k := listofmp(m, a.src);
	if(k >= 0 && b.src >= 0 && k < len m.mod.imports && b.src < len m.mod.imports[k])
		return k;
	return -1;
}

findlist(m: ref Mv, name: string): int
{
	for(i := 0; i < len m.names; i++)
		if(m.names[i] == name)
			return i;
	return -1;
}

# whether the calls at p of the old and q of the new are of the same function
samecall(o, n: ref Mv, p, q: int): int
{
	a := o.mod.inst[p].mid;
	b := n.mod.inst[q].mid;
	j := listof(o, p);
	k := listof(n, q);
	if(j >= 0 && k >= 0)
		return o.names[j] == n.names[k] && samelink(o, n, j, k, a, b) == 1;
	# its place in the whole type, which is the same in both (imports)
	return j == Given && k == Given && a == b;
}

# link a of list j of the old and b of k of the new: the same, not, or (-1) neither has it
samelink(o, n: ref Mv, j, k, a, b: int): int
{
	x := o.mod.imports[j];
	y := n.mod.imports[k];
	if(a < 0 || b < 0)
		return 0;
	if(a >= len x && b >= len y)
		return -1;
	return a < len x && b < len y && sameimport(x[a], y[b]);
}

sameimport(a, b: ref Dis->Import): int
{
	return a.name == b.name && a.sig == b.sig && eq(a.dig, b.dig);
}

eq(a, b: array of byte): int
{
	if(a == nil || b == nil || len a != len b)
		return 0;
	for(i := 0; i < len a; i++)
		if(a[i] != b[i])
			return 0;
	return 1;
}

branch(op: int): int
{
	return op == IJMP || op == ICALL || op == ISPAWN || op >= IBEQB && op <= IBGEC || op >= IBNEL && op <= IBEQL;
}

inst(m: ref Mv, pc: int): string
{
	i := m.mod.inst[pc];
	s := string i.op + " ";
	case i.op {
	ILOAD =>
		if((i.addr&Dis->ARM) == Dis->AXIMM && i.mid >= 0 && i.mid < len m.names)
			return s + operand(m, (i.addr>>3)&7, i.src) + "," + m.names[i.mid] + "," + operand(m, i.addr&7, i.dst);
	IMOVW =>
		k := fnref(m, pc);
		if(k >= 0)
			return s + "fn " + m.mod.imports[k][i.src].name + "," + operand(m, i.addr&7, i.dst);
	IGOTO or ICASE or ICASEC or ICASEL =>
		if((i.addr&7) != Dis->AMP)
			raise "relink:a case whose table is not in the module's data";
		s += operand(m, (i.addr>>3)&7, i.src);
		return s + "," + table(m, i.op, i.dst);
	IMOVPC =>
		return s + fnat(m, i.src) + "," + operand(m, i.addr&7, i.dst);
	INEW or INEWZ =>
		if(i.src >= 0 && i.src < len m.own && m.own[i.src] != nil)
			return s + m.own[i.src] + "," + operand(m, i.addr&7, i.dst);
		return s + tydesc(m.mod, i.src) + operand(m, i.addr&7, i.dst);
	IFRAME or INEWCM or INEWCMP =>
		s += tydesc(m.mod, i.src) + operand(m, i.addr&7, i.dst);
		return s;
	INEWA or INEWAZ =>
		s += operand(m, (i.addr>>3)&7, i.src) + "," + tydesc(m.mod, i.mid) + "," + operand(m, i.addr&7, i.dst);
		return s;
	}
	s += operand(m, (i.addr>>3)&7, i.src);
	case i.addr & Dis->ARM {
	Dis->AXINM => s += ",mp " + mpname(m, i.mid);
	Dis->AXNON => ;
	* => if(i.op != IMFRAME && i.op != IMCALL && i.op != IMSPAWN || (i.addr&Dis->ARM) != Dis->AXIMM)
			s += sys->sprint(",%d:%d", i.addr&Dis->ARM, i.mid);
	}
	# an array's index is a number too, and no place in the code
	if((i.addr&7) == Dis->AIMM && branch(i.op))
		s += ",pc " + fnat(m, i.dst);
	else
		s += "," + operand(m, i.addr&7, i.dst);
	return s;
}

# what the code from pc to end catches, and where it goes for it: no
# instruction says so
handlers(m: ref Mv, pc, end: int): string
{
	s := "";
	for(i := 0; i < len m.mod.handlers; i++){
		h := m.mod.handlers[i];
		if(h.pc1 < pc || h.pc1 >= end)
			continue;
		s += sys->sprint("%d-%d %d %d", h.pc1-pc, h.pc2-pc, h.eoff, h.ne);
		if(h.t != nil){
			s += " " + string h.t.size;
			for(j := 0; j < len h.t.map; j++)
				s += sys->sprint(".%2.2x", int h.t.map[j]);
		}
		for(j := 0; j < len h.etab; j++){
			e := h.etab[j];
			at := "none";
			if(e.pc >= 0)
				at = string (e.pc-pc);
			s += sys->sprint(" %q:%s", e.s, at);
		}
		s += "\n";
	}
	return s;
}

fnamed(m: ref Mv, name: string): int
{
	k := -1;
	for(i := 0; i < len m.mod.funcs; i++)
		if(m.mod.funcs[i].name == name){
			if(k >= 0)
				return -1;	# two of a name are not told apart
			k = i;
		}
	return k;
}

isvar(m: ref Mv, o: int): int
{
	return varat(m, o) != nil;
}

# functions i of the old and j of the new, to the last instruction, and what they keep in a frame
samefn(pr: ref Pair, i, j: int): int
{
	o := pr.o;
	n := pr.n;
	f := o.mod.funcs[i];
	g := n.mod.funcs[j];
	k := o.ends[i] - f.pc;
	if(k != n.ends[j] - g.pc || !sametype(pr, f, g) || !eq(f.fdig, g.fdig) || !sameadts(pr, f.fadts, g.fadts))
		return 0;
	for(p := 0; p < k; p++){
		if(inst(o, f.pc+p) != inst(n, g.pc+p))
			return 0;
		if(iscall(o.mod.inst[f.pc+p]) && !samecall(o, n, f.pc+p, g.pc+p))
			return 0;
	}
	return handlers(o, f.pc, o.ends[i]) == handlers(n, g.pc, n.ends[j]);
}

# where the frame was made that the instruction at p calls the function at pc with; -1 if it does not
frameat(m: ref Mv, p, pc: int): int
{
	c := m.mod.inst[p];
	if((c.op != ICALL && c.op != ISPAWN) || (c.addr&7) != Dis->AIMM || (pc >= 0 && c.dst != pc))
		return -1;
	if(((c.addr>>3)&7) != Dis->AFP)
		raise "relink:a call by a frame that is not where one is kept";
	for(q := p-1; q >= 0; q--){
		f := m.mod.inst[q];
		if(f.op == IFRAME && (f.addr&7) == Dis->AFP && f.dst == c.src)
			return q;
	}
	raise "relink:a call with no frame";
}

# whether a reference is made to the function (fnref), or may be
referred(m: ref Mv, name: string): int
{
	for(p := 0; p < len m.mod.inst; p++)
		if((k := fnref(m, p)) >= 0 && m.mod.imports[k][m.mod.inst[p].src].name == name)
			return 1;
	return 0;
}

# what the two have in common: functions, constants, and calls
code(pr: ref Pair): string
{
	o := pr.o;
	n := pr.n;
	r := "";
	nr := 0;
	link := array[len o.mod.funcs] of {* => -1};
	for(i := 0; i < len o.mod.funcs; i++){
		f := o.mod.funcs[i];
		if(fnamed(o, f.name) < 0)
			continue;
		if((j := fnamed(n, f.name)) < 0){
			if(!referred(o, f.name))
				r += sys->sprint("g %d 0 0\n", f.pc);
			continue;
		}
		g := n.mod.funcs[j];
		if(samefn(pr, i, j)){
			k := o.ends[i] - f.pc;
			r += sys->sprint("c %d %d %d\n", f.pc, g.pc, k);
			for(p := 0; p < k; p++){		# a constant it may be waiting to send
				a := o.mod.inst[f.pc+p];
				if((a.op == ILEA || a.op == ISEND) && ((a.addr>>3)&7) == Dis->AMP && !isvar(o, a.src))
					r += sys->sprint("k %d %d 1\n", a.src, n.mod.inst[g.pc+p].src);
			}
		}
		if(!sametype(pr, f, g))
			continue;
		a := f.desc;
		b := g.desc;
		if(a < 0 || b < 0)
			raise "relink:no type for the frame of " + f.name;
		if(tydesc(o.mod, a) != tydesc(n.mod, b))
			r += sys->sprint("t %d 0 0\n", a);
		link[i] = nr++;
		r += sys->sprint("r %d %d %d\n", f.pc, g.pc, b);
	}
	for(p := 0; p < len o.mod.inst; p++){
		q := frameat(o, p, -1);
		if(q < 0)
			continue;
		i = fnat1(o, o.mod.inst[p].dst);
		if(i >= 0 && o.mod.funcs[i].pc == o.mod.inst[p].dst && link[i] >= 0)
			r += sys->sprint("b %d %d %d\n", q, p, link[i]);
	}
	return r + makes(o, link);
}

fnat1(m: ref Mv, pc: int): int
{
	for(i := 0; i < len m.mod.funcs; i++)
		if(pc >= m.mod.funcs[i].pc && pc < m.ends[i])
			return i;
	return -1;
}

#
# The lists of what is called of each module: a handle the program has is
# by the old one's, so the two are made one, the old one's and then what is
# new, and the new one's calls have to go by that where its own order is
# another (libinterp/relink.c).
#
imports(pr: ref Pair): string
{
	o := pr.o;
	n := pr.n;
	# one given to another module is called by its place in the type
	for(i := 0; i < len n.mod.mtypes; i++){
		t := n.mod.mtypes[i];
		for(j := 0; j < len o.mod.mtypes; j++)
			if(o.mod.mtypes[j].name == t.name && (!eq(o.mod.mtypes[j].dig, t.dig) || !sameadts(pr, o.mod.mtypes[j].adts, t.adts)) && !isown(n, t.name))
				raise "relink:module type " + t.name + ", had from others or given to them, is another";
	}
	r := "";
	had := array[len n.names] of int;
	for(k := 0; k < len n.names; k++){
		had[k] = findlist(o, n.names[k]);
		if(had[k] >= 0)
			r += sys->sprint("l %d %d 0\n", had[k], k);
	}
	# a program may be between loading its own and making a reference of it
	(a, i1) := own(o);
	(b, i2) := own(n);
	if(a >= 0 && b >= 0 && had[i2] == i1)
		r += sys->sprint("v %d %d 8\n", a, b);
	# all of them: the order is that of the list there is, which may be of a
	# version before the old one
	if(b >= 0 && onlyrefs(n, b, i2))
		r += sys->sprint("f %d 0 0\n", i2);
	return r + listed(n, 'i', had) + listed(o, 'j', nil);
}

# the instructions that call a module's function, or refer to one, by its place in a list
listed(m: ref Mv, c: int, had: array of int): string
{
	r := "";
	for(f := 0; f < len m.mod.funcs; f++)
		for(p := m.mod.funcs[f].pc; p < m.ends[f]; p++){
			if((k := fnref(m, p)) < 0){
				if(!iscall(m.mod.inst[p]))
					continue;
				k = listof(m, p);
				if(k == Unknown)
					raise "relink:what module " + m.mod.funcs[f].name + " calls cannot be told";
			}
			if(k >= 0 && (had == nil || had[k] >= 0))
				r += sys->sprint("%c %d %d 0\n", c, p, k);
		}
	return r;
}

#
# A variable the old one has not begins as the file begins it.  That is
# wrong if only the start of the program sets it, as that is over.  The
# start is what init does, and what it calls, once: not in a loop that
# waits or calls other modules, where the program is running, nor in a
# function called from such, from another module or by reference.
# A function that looks whether it is nil before anything else
# does not need it set.
#
unset(n: ref Mv, new: list of ref Dis->Var): string
{
	nf := len n.mod.funcs;
	ni := len n.mod.inst;
	if((init := fnamed(n, "init")) < 0)
		return nil;
	next := array[ni] of list of int;
	prev := array[ni] of list of int;
	p: int;
	for(f := 0; f < nf; f++)
		for(p = n.mod.funcs[f].pc; p < n.ends[f]; p++){
			next[p] = after(n, p);
			for(l := next[p]; l != nil; l = tl l)
				if(hd l >= 0 && hd l < ni)
					prev[hd l] = p :: prev[hd l];
		}
	once := array[nf] of {* => 1};
	for(i := 0; i < len n.mod.links; i++)
		if((f = fnat1(n, n.mod.links[i].pc)) >= 0 && f != init && n.mod.funcs[f].name != "relinked")
			once[f] = 0;
	for(more := 1; more;){
		more = 0;
		for(f = 0; f < nf; f++)
			for(p = n.mod.funcs[f].pc; p < n.ends[f]; p++){
				c := n.mod.inst[p];
				if((c.op != ICALL && c.op != ISPAWN) || (g := fnat1(n, c.dst)) < 0 || !once[g])
					continue;
				if(!once[f] || running(n, next, prev, p))
					once[g] = 0;
				if(!once[g])
					more = 1;
			}
	}
	for(; new != nil; new = tl new){
		v := hd new;
		set := 0;
		used := 0;
		for(f = 0; f < nf; f++){
			first := 1;
			for(p = n.mod.funcs[f].pc; p < n.ends[f]; p++){
				(rd, wr) := uses(n, p, v);
				if(!rd && !wr)
					continue;
				if(once[f] && wr && !running(n, next, prev, p))
					set = 1;
				if(rd && !once[f] || rd && running(n, next, prev, p)){
					if(!(first && looked(n, p)))
						used = 1;
					else
						break;		# and sees to it
				}
				first = 0;
			}
		}
		if(set && used)
			return v.name;
	}
	return nil;
}

# in a loop where the program waits, or calls out
running(n: ref Mv, next, prev: array of list of int, p: int): int
{
	a := reach(next, p);
	if(!a[p])
		return 0;
	b := reach(prev, p);
	for(q := 0; q < len a; q++)
		if(a[q] && b[q])
			case n.mod.inst[q].op {
			IALT or INBALT or IRECV or IMCALL =>
				return 1;
			}
	return 0;
}

reach(next: array of list of int, p: int): array of int
{
	on := array[len next] of {* => 0};
	todo := p :: nil;
	while(todo != nil){
		q := hd todo;
		todo = tl todo;
		for(l := next[q]; l != nil; l = tl l)
			if(hd l >= 0 && hd l < len on && !on[hd l]){
				on[hd l] = 1;
				todo = hd l :: todo;
			}
	}
	return on;
}

# what may follow the instruction at p, in its function
after(m: ref Mv, p: int): list of int
{
	i := m.mod.inst[p];
	case i.op {
	IRET or IEXIT or IRAISE =>
		return nil;
	IGOTO or ICASE or ICASEC or ICASEL =>
		return targets(m, i.op, i.dst);
	IJMP =>
		return i.dst :: nil;
	ICALL or ISPAWN =>
		return p+1 :: nil;
	}
	if(branch(i.op) && (i.addr&7) == Dis->AIMM)
		return i.dst :: p+1 :: nil;
	return p+1 :: nil;
}

# whether the instruction at p reads v, and whether it sets it to what it did not begin as
uses(m: ref Mv, p: int, v: ref Dis->Var): (int, int)
{
	i := m.mod.inst[p];
	smode := (i.addr>>3)&7;
	s := (smode == Dis->AMP && i.src >= v.off && i.src < v.off+v.size)
		|| (smode == (Dis->AIND|Dis->AMP) && ((i.src>>16)&16rFFFF) >= v.off && ((i.src>>16)&16rFFFF) < v.off+v.size)
		|| ((i.addr&Dis->ARM) == Dis->AXINM && i.mid >= v.off && i.mid < v.off+v.size);
	d := (i.addr&7) == Dis->AMP && i.dst >= v.off && i.dst < v.off+v.size;
	if((i.addr&7) == (Dis->AIND|Dis->AMP) && ((i.dst>>16)&16rFFFF) >= v.off && ((i.dst>>16)&16rFFFF) < v.off+v.size)
		s = 1;
	if(s && i.op == ILEA)
		return (1, 1);
	if(!d)
		return (s, 0);
	case i.op {
	ISEND or IMCALL or IMSPAWN or IMFRAME or IGOTO or ICASE or ICASEC or ICASEL =>
		return (1, 0);	# the last operand is only read
	IINDX or IINDB or IINDW or IINDF or IINDL =>
		return (1, 0);
	}
	if(branch(i.op))
		return (1, 0);
	# nil, and nought, are what one begins as
	if(slot(m, i.dst) == string (i.dst&7)
	&& ((smode == Dis->AIMM && i.src == 0) || (smode == Dis->AMP && !isvar(m, i.src) && slot(m, i.src) == string (i.src&7))))
		return (s, 0);
	return (s, 1);
}

# whether what it does with it is to see if it is nil, or nought
looked(m: ref Mv, p: int): int
{
	i := m.mod.inst[p];
	if(!branch(i.op))
		return 0;
	smode := (i.addr>>3)&7;
	case i.addr & Dis->ARM {
	Dis->AXIMM =>
		return i.mid == 0;
	Dis->AXINM =>
		return !isvar(m, i.mid) && slot(m, i.mid) == string (i.mid&7)
			|| smode == Dis->AMP && !isvar(m, i.src) && slot(m, i.src) == string (i.src&7)
			|| smode == Dis->AIMM && i.src == 0;
	}
	return smode == Dis->AIMM && i.src == 0;
}

# where a case or goto goes
targets(m: ref Mv, op, o: int): list of int
{
	wide := 3;
	first := o+8;
	pcat := 2;
	n := word(m, o);
	case op {
	IGOTO =>
		n = word(m, o-8);
		first = o;
		wide = 1;
		pcat = 0;
	ICASEL =>
		first = o+16;
		wide = 4;
	}
	if(op != IGOTO && n < 0)
		n = -n-1;
	if(n < 0 || n > len m.at)
		raise "relink:bad case table";
	l: list of int;
	for(i := 0; i < n; i++)
		l = word(m, first + 8*(i*wide+pcat)) :: l;
	if(op != IGOTO)
		l = word(m, first+8*n*wide) :: l;
	return l;
}

# where in its frame, or in one it calls by, each function puts the address of a
# variable or of a constant: nothing but lea makes one.  Any other word there
# that looks like one is left from an earlier call
addrs(m: ref Mv): string
{
	r := "";
	for(f := 0; f < len m.mod.funcs; f++){
		l: list of int;
		for(pc := m.mod.funcs[f].pc; pc < m.ends[f]; pc++){
			i := m.mod.inst[pc];
			# (and of what is in something there is a ref to)
			if(i.op != ILEA || ((i.addr>>3)&7) == Dis->AFP)
				continue;
			o: int;
			case i.addr&7 {
			Dis->AFP =>
				o = i.dst;
			Dis->AIND|Dis->AFP =>
				o = i.dst&16rFFFF;
			* =>
				continue;
			}
			for(k := l; k != nil; k = tl k)
				if(hd k == o)
					break;
			if(k == nil)
				l = o :: l;
		}
		for(; l != nil; l = tl l)
			r += sys->sprint("a %d %d %d\n", m.mod.funcs[f].pc, hd l, m.ends[f]-m.mod.funcs[f].pc);
	}
	return r;
}

hash(file: string): string
{
	fd := sys->open(file, Sys->OREAD);
	if(fd == nil)
		raise sys->sprint("relink:%s: %r", file);
	buf := array[Sys->ATOMICIO] of byte;
	st: ref Keyring->DigestState;
	while((n := sys->read(fd, buf, len buf)) > 0)
		st = kr->sha384(buf, n, nil, st);
	if(n < 0)
		raise sys->sprint("relink:%s: %r", file);
	d := array[Keyring->SHA384dlen] of byte;
	kr->sha384(nil, 0, d, st);
	s := "";
	for(i := 0; i < len d; i++)
		s += sys->sprint("%2.2x", int d[i]);
	return s;
}

# the request for one module
request(path, old: string): ref Req
{
	(o, e1) := dism->loadobj(old);
	if(o == nil)
		raise "relink:" + old + ": " + e1;
	(n, e2) := dism->loadobj(path);
	if(n == nil)
		raise "relink:" + path + ": " + e2;
	if(o.vars == nil || n.vars == nil || o.ilists == nil && len o.imports > 0 || n.ilists == nil && len n.imports > 0)
		raise "relink:compiled without the names of its variables and functions";
	for(i := 0; i < len o.funcs; i++)
		if(o.funcs[i].dig == nil)
			raise "relink:compiled without the types of its functions";
	r := path + " " + hash(old) + " " + hash(path) + " " + old + "\n";
	mo := mkmv(o);
	mn := mkmv(n);
	pr := mkpair(mo, mn);
	new: list of ref Dis->Var;
	fresh := "";
	for(i = 0; i < len n.vars; i++){
		v := n.vars[i];
		for(j := 0; j < len o.vars; j++)
			if(o.vars[j].name == v.name)
				break;
		# (what there is, to be made longer: the new one begins with none)
		if(isoldof(mn, v))
			continue;
		if(j == len o.vars){
			new = v :: new;
			fresh += sys->sprint("n %d 0 %d\n", v.off, v.size);
			continue;
		}
		if(!samevar(pr, o.vars[j], v))
			raise "relink:" + v.name + " is of another type" + why(pr, o.vars[j], v);
		r += sys->sprint("v %d %d %d\n", o.vars[j].off, v.off, v.size);
	}
	start: string;
	if(new != nil)
		start = unset(mn, new);
	if(start != nil){
		for(i = 0; i < len n.links; i++)
			if(n.links[i].name == "relinked")
				break;
		if(i == len n.links)
			raise "relink:" + start + " is a new variable, which only the start of the program sets";
		r += fresh;
	}
	(sh, longer) := shapes(pr);
	if(longer){
		if(start == nil)
			start = "what there is, longer,";
		for(i = 0; i < len n.links; i++)
			if(n.links[i].name == "relinked")
				break;
		if(i == len n.links)
			raise "relink:it has oldX for an adt X, and no relinked";
	}
	return ref Req(r + sh + code(pr) + imports(pr) + addrs(mo), start, longer);
}

# what of the adt i is not the same, or of one that leads to
unlike(p: ref Pair, i, within: int, seen: list of int): string
{
	a := p.o.mod.adts[i];
	b: ref Dis->Adt;
	for(j := 0; j < len p.n.mod.adts && b == nil; j++)
		if(p.n.mod.adts[j].name == a.name)
			b = p.n.mod.adts[j];
	if(b == nil)
		return a.name + " is gone";
	for(j = 0; j < len a.fields; j++){
		f := a.fields[j];
		if(j >= len b.fields)
			return a.name + "." + f.name + " is gone";
		g := b.fields[j];
		if(f.name != g.name || f.off != g.off)
			return a.name + "." + g.name + " is where " + f.name + " was: a new one goes at the end";
		if(f.typ != g.typ)
			return a.name + "." + f.name + " is of another type";
	}
	if(len a.tags != len b.tags || len a.tags > 0 && len b.fields > len a.fields)
		return a.name + " is another pick";
	if(len b.fields > len a.fields){
		s := a.name + "." + b.fields[len a.fields].name + " is new, and ";
		if(within)
			return s + "one is within something, not by a ref to it";
		if(a.desc < 0)
			return s + p.others[i];
		if(p.old[i] == 0)
			return s + "nothing says what it is in those there are (old" + a.name + ", relink(1))";
	}
	seen = i :: seen;
	for(j = 0; j < len a.fields; j++)
		for(k := 0; k < len a.fields[j].adts; k++){
			n := a.fields[j].adts[k]>>1;
			if(!isin(n, seen) && (p.next[n] < 0 || (a.fields[j].adts[k]&1) && p.grown[n]))
				return unlike(p, n, a.fields[j].adts[k]&1, seen);
		}
	return a.name;
}

# what it is that is not the same, if it is an adt it leads to
why(p: ref Pair, v, w: ref Dis->Var): string
{
	if(v.typ != w.typ)
		return "";
	for(i := 0; i < len v.adts; i++)
		if(p.next[v.adts[i]>>1] < 0 || (v.adts[i]&1) && p.grown[v.adts[i]>>1])
			return ": " + unlike(p, v.adts[i]>>1, v.adts[i]&1, nil);
	return "";
}

# the request that what there is be made longer for the copy of that name: of the same list
longer(r, name: string): string
{
	for(i := 0; r[i] != ' '; i++)
		;
	for(j := i; r[j] != '\n'; j++)
		;
	return name + r[i:j] + " longer" + r[j:];
}

ncopy := 0;

# the nth other name of a file: n's bits as / and /. before it
aname(path: string, n: int): string
{
	s := path;
	for(; n > 0; n /= 2)
		if(n & 1)
			s = "/." + s;
		else
			s = "/" + s;
	return s;
}

# one module, and that it is done, for those that have refs to what it makes
replace(ctl: ref Sys->FD, path, old: string): (int, string)
{
	(ok, said) := replace1(ctl, path, old);
	# (one of another version that is left has what it made as it was)
	(n, f) := sys->tokenize(said, " ;\n");
	if(ok == 2 || ok == 1 && n >= 16 && number(f, "version") == 0)
		noteddone(path, 1);
	return (ok, said);
}

# the number after that word
number(f: list of string, w: string): int
{
	for(; f != nil && tl f != nil; f = tl f)
		if(hd f == w)
			return int hd tl f;
	return -1;
}

# one module: whether it is done, 2 if there was nothing to do, and what became of it, a line
replace1(ctl: ref Sys->FD, path, old: string): (int, string)
{
	{
		# most of what a release changes nothing here has loaded
		(e, n, ndata) := loaded(ctl, path, old);
		if(e != nil)
			return (0, sys->sprint("%s: not replaced: %s\n", path, e));
		if(n == 0)
			return (2, path + ": not loaded\n");
		said: string;
		r := request(path, old);
		# one of what is to be longer may be made while relinked says what is in those there were
		for(try := 0; try < 50; try++){
			made: list of Relinked;
			if(r.start != nil){
				# one for each that runs: what it sets is that one's alone
				for(i := 0; i < ndata; i++){
					# a name nothing has it by, nor had: a module of its own,
					# not one left by a request refused
					m := load Relinked aname(path, ++ncopy);
					if(m == nil)
						raise sys->sprint("relink:%r");
					# what there is is once: the first is given it
					if(r.longer && made == nil){
						(e, nil) = ask(ctl, longer(r.text, aname(path, ncopy)));
						if(e != "")
							return (0, sys->sprint("%s: not replaced: %s\n", path, e));
					}
					{
						m->relinked();
					} exception x {
					"*" =>
						raise "relink:relinked: " + x;
					}
					made = m :: made;
				}
			}
			(e, said) = ask(ctl, r.text);
			made = nil;
			if(e == "again")
				continue;
			if(e != "")
				return (0, sys->sprint("%s: not replaced: %s\n", path, e));
			return (1, said);
		}
		return (0, path + ": not replaced: what is to be longer is made too often\n");
	} exception x {
	"relink:*" =>
		return (0, sys->sprint("%s: not replaced: %s\n", path, x[7:]));
	}
}

# how many have the old one, or another that is not the new (an error if only such), and how many data of its
loaded(ctl: ref Sys->FD, path, old: string): (string, int, int)
{
	(e, said) := ask(ctl, sys->sprint("%s %s %s %s loaded\n", path, hash(old), hash(path), old));
	if(e != "")
		return (e, -1, 0);
	(n, f) := sys->tokenize(said, " ;\n");
	if(n != 9)
		return ("no answer", -1, 0);
	nmod := int hd tl tl f;
	f = tl tl tl tl f;
	if(nmod == 0 && hd tl tl tl tl f != "0")
		return ("what is loaded is of an older version", -1, 0);
	return (nil, nmod, int hd f);
}

ask(ctl: ref Sys->FD, r: string): (string, string)
{
	b := array of byte r;
	e := "";
	# busy: a call into the module half made, over in a time slice, or
	# (and why) one that has to finish first, which may never.  That is
	# waited for by the clock: beside busy programs on a slow machine a
	# try can take a second, and two hundred took minutes
	t0 := sys->millisec();
	for(i := 0; i < 200; i++){
		if(sys->write(ctl, b, len b) == len b){
			buf := array[1024] of byte;
			k := sys->pread(ctl, buf, len buf, big 0);
			if(k <= 0)
				return (sys->sprint("%r"), nil);
			return ("", string buf[:k]);
		}
		e = sys->sprint("%r");
		if(len e < 4 || e[:4] != "busy")
			return (e, nil);
		if(len e > 6 && i >= 4 && sys->millisec()-t0 >= 1000)
			break;
		sys->sleep(5);
	}
	if(len e > 6)
		e = e[6:];
	return (e + ": a program needs a restart to have the new one", nil);
}

# the file: a line written to it is done when the write is answered
serve(ctl: ref Sys->FD, file: string)
{
	ctlfd = ctl;
	for(i := len file; i > 0 && file[i-1] != '/'; i--)
		;
	dir := ".";
	if(i > 0)
		dir = file[:i];
	if(sys->bind("#s", dir, Sys->MBEFORE|Sys->MCREATE) < 0 || (io := sys->file2chan(dir, file[i:])) == nil){
		sys->fprint(sys->fildes(2), "relink: %s: %r\n", file);
		raise "fail:file";
	}
	last := array[0] of byte;
	for(;;) alt {
	(off, n, nil, rc) := <-io.read =>
		if(rc == nil)
			continue;
		if(off < 0 || off > len last)
			off = len last;
		if(n > len last - off)
			n = len last - off;
		rc <-= (last[off:off+n], nil);
	(nil, data, nil, wc) := <-io.write =>
		if(wc == nil)
			continue;
		(nf, f) := sys->tokenize(string data, " \t\n");
		if(nf >= 1 && hd f == "note" && nf != 2){
			# what is to be replaced, before any is: note path old, and note alone to begin
			if(nf == 1)
				noted = nil;
			else
				note(hd tl f, hd tl tl f);
			last = array[0] of byte;
			wc <-= (len data, nil);
			continue;
		}
		if(nf != 2){
			wc <-= (0, "relink: path old");
			continue;
		}
		(ok, said) := replace(ctl, hd f, hd tl f);
		last = array of byte said;
		if(ok)
			wc <-= (len data, nil);
		else
			wc <-= (0, "not replaced");
	}
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	bufio = load Bufio Bufio->PATH;
	kr = load Keyring Keyring->PATH;
	dism = load Dis Dis->PATH;
	dism->init();
	stderr := sys->fildes(2);
	dry := 0;
	if(args != nil)
		args = tl args;
	if(args != nil && hd args == "-n"){
		dry = 1;
		args = tl args;
	}
	if(len args > 1 || (dry && args != nil)){
		sys->fprint(stderr, "usage: relink [-n]\n       relink file <>[0] /dev/relink\n");
		raise "fail:usage";
	}
	if(args != nil){
		serve(sys->fildes(0), hd args);
		return;
	}
	ctl: ref Sys->FD;
	if(!dry){
		ctl = sys->open("/dev/relink", Sys->ORDWR);
		if(ctl == nil){
			sys->fprint(stderr, "relink: /dev/relink: %r\n");
			raise "fail:open";
		}
	}
	ctlfd = ctl;
	in := bufio->fopen(sys->fildes(0), Bufio->OREAD);
	bad := 0;
	again: list of (string, string);
	done := 0;
	allnoted = 0;
	while((l := in.gets('\n')) != nil){
		(nf, f) := sys->tokenize(l, " \t\n");
		if(nf == 0)
			continue;
		if(nf != 2){
			sys->fprint(stderr, "relink: path old\n");
			bad = 1;
			continue;
		}
		(path, old) := (hd f, hd tl f);
		note(path, old);
		if(dry){
			{
				sys->print("%s", request(path, old).text);
			} exception x {
			"relink:*" =>
				sys->fprint(stderr, "relink: %s: %s\n", path, x[7:]);
				bad = 1;
			}
			continue;
		}
		(ok, said) := replace(ctl, path, old);
		sys->print("%s", said);
		if(ok == 0)
			again = (path, old) :: again;
		else if(ok == 1)
			done = 1;
	}
	allnoted = 1;
	if(soon)
		done = 1;
	# one may call what only the new one of another has: those refused are
	# tried again for as long as another is replaced
	while(done && again != nil){
		done = 0;
		not: list of (string, string);
		for(; again != nil; again = tl again){
			(path, old) := hd again;
			(ok, said) := replace(ctl, path, old);
			if(ok){
				done = 1;
				sys->print("%s", said);
			}else
				not = hd again :: not;
		}
		again = not;
	}
	if(bad || again != nil)
		raise "fail:not replaced";
}
