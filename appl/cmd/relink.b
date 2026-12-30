implement Relink;

#
# relink: modules replaced under the programs that have them loaded.
#
# Each line of standard input names a module whose file has been
# replaced:
#	path old.dis old.sbl new.sbl
# path is the file as programs load it, now the new one; old.dis is the
# file it was, and the .sbl files are the compiler's symbols for each.
# For each, relink works out which variables of the module's data are
# the same in both, and where, and which functions are, and has the
# kernel put the new module in the old one's place (relink(3)); it
# prints what the kernel says was done.
#
# The control file is opened once in the life of the system, so there
# is one relink, started by the boot.  -n prints the request and opens
# nothing.
#

include "sys.m"; sys: Sys;
include "draw.m";
include "bufio.m"; bufio: Bufio; Iobuf: import bufio;
include "keyring.m"; kr: Keyring;
include "debug.m"; debug: Debug;
	Sym, Type, Id: import debug;
include "dis.m"; dism: Dis;

Relink: module { init: fn(nil: ref Draw->Context, args: list of string); };

seen: list of string;

desc(s: ref Sym, t: ref Type): string
{
	if(t == nil)
		return "?";
	k := t.getkind(s);
	while(t.kind == Debug->Tid)
		t = s.adts[int t.name];
	r := string k;
	case k {
	Debug->Tadt or Debug->Tadtpick or Debug->Tmodule =>
		id := string k + t.name + "@" ;
		if(t.src != nil)
			id += string t.src.start.file;
		r += t.name;
		for(l := seen; l != nil; l = tl l)
			if(hd l == id)
				return r + "=";
		if(k == Debug->Tmodule)
			return r;
		seen = id :: seen;
		for(i := 0; i < len t.tags; i++)
			r += "|" + desc(s, t.tags[i]);
	}
	r += "/" + string t.size;
	if(t.Of != nil)
		r += "(" + desc(s, t.Of) + ")";
	for(i := 0; i < len t.ids; i++)
		r += sys->sprint(" %s.%d:%s", t.ids[i].name, t.ids[i].offset, desc(s, t.ids[i].t));
	return r;
}

size(k: int, t: ref Type): int
{
	case k {
	Debug->Tbyte => return 1;
	Debug->Tadt or Debug->Tadtpick or Debug->Ttuple => return t.size;
	}
	return 8;
}

words(s: ref Sym, o, w: int, t: ref Type): string
{
	k := t.getkind(s);
	while(t.kind == Debug->Tid)
		t = s.adts[int t.name];
	case k {
	Debug->Tadt or Debug->Ttuple =>
		r := "";
		for(i := 0; i < len t.ids; i++)
			r += words(s, o+t.ids[i].offset, w+t.ids[i].offset, t.ids[i].t);
		return r;
	Debug->Tadtpick =>
		raise "relink:a pick adt held by value";
	}
	return sys->sprint("v %d %d %d\n", o, w, size(k, t));
}

INEWA: con 17;
INEW: con 16;
IMSPAWN: con 10;
INEWCMP: con 23;
ICASE: con 14;
ILOAD: con 8;
ICALL: con 4;
IMFRAME: con 11;
IFRAME: con 5;
ISELF: con 174;
IJMP: con 13;
IMOVPC: con 146;
IGOTO: con 3;
IMCALL: con 9;
INEWCM: con 22;
ICASEC: con 144;
INEWAZ: con 157;
ISPAWN: con 6;
INEWZ: con 156;
ICASEL: con 159;

# what an operand in the module's data is: a variable's name and how far in, or a constant
Mv: adt { mod: ref Dis->Mod; sym: ref Sym; };

mpname(m: ref Mv, o: int): string
{
	for(i := 0; i < len m.sym.vars; i++){
		v := m.sym.vars[i];
		if(o >= v.offset && o < v.offset + size(v.t.getkind(m.sym), v.t))
			return v.name + "+" + string (o-v.offset);
	}
	r := "";
	for(l := m.mod.data; l != nil; l = tl l)
		pick d := hd l {
		String => if(d.off == o) r += "s" + d.str;
		Words => if(o >= d.off && o < d.off+8*d.n && (o-d.off)%8 == 0) r += "w" + string d.words[(o-d.off)/8];
		Bigs => if(o >= d.off && o < d.off+8*d.n && (o-d.off)%8 == 0) r += "l" + string d.bigs[(o-d.off)/8];
		Reals => if(o >= d.off && o < d.off+8*d.n && (o-d.off)%8 == 0) r += "f" + string math64(d.reals[(o-d.off)/8]);
		Bytes => if(o >= d.off && o < d.off+d.n) r += "b" + string int d.bytes[o-d.off];
		}
	return "=" + r;		# with nothing there, a zero
}

math64(r: real): string { return sys->sprint("%.17g", r); }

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
	for(i := 0; i < len m.sym.fns; i++)
		if(pc >= m.sym.fns[i].offset && pc < m.sym.fns[i].stoppc)
			return sys->sprint("%s+%d", m.sym.fns[i].name, pc-m.sym.fns[i].offset);
	return "?";
}

# a call by link i of the old is the call by link j of the new, in every list of imports that has it
linked(o, n: ref Mv, i, j: int): int
{
	if(i < 0 || j < 0 || len o.mod.imports != len n.mod.imports)
		return 0;
	some := 0;
	for(k := 0; k < len o.mod.imports; k++){
		a := o.mod.imports[k];
		b := n.mod.imports[k];
		if(i >= len a && j >= len b)
			continue;
		if(i >= len a || j >= len b || a[i].name != b[j].name || a[i].sig != b[j].sig || !eq(a[i].dig, b[j].dig))
			return 0;
		some = 1;
	}
	return some;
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

inst(m: ref Mv, base: int, i: ref Dis->Inst): string
{
	s := string i.op + " ";
	case i.op {
	IGOTO or ICASE or ICASEC or ICASEL or IMOVPC or ISELF =>
		return "no" + string base + string len m.mod.inst;	# a table of pcs: not looked into
	IFRAME or INEW or INEWZ or INEWCM or INEWCMP =>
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
	if((i.addr&7) == Dis->AIMM)
		s += ",pc " + fnat(m, i.dst);
	else
		s += "," + operand(m, i.addr&7, i.dst);
	return s;
}

# the functions that are the same in both
code(o, n: ref Mv): string
{
	r := "";
	for(i := 0; i < len o.sym.fns; i++){
		f := o.sym.fns[i];
		for(j := 0; j < len n.sym.fns; j++)
			if(n.sym.fns[j].name == f.name)
				break;
		if(j == len n.sym.fns)
			continue;
		g := n.sym.fns[j];
		k := f.stoppc - f.offset;
		if(k != g.stoppc - g.offset)
			continue;
		for(p := 0; p < k; p++){
			a := o.mod.inst[f.offset+p];
			b := n.mod.inst[g.offset+p];
			x := inst(o, f.offset, a);
			y := inst(n, g.offset, b);
			if(x != y || (a.op == IMFRAME || a.op == IMCALL || a.op == IMSPAWN) && (a.addr&Dis->ARM) == Dis->AXIMM && !linked(o, n, a.mid, b.mid))
				break;
		}
		if(p == k)
			r += sys->sprint("c %d %d %d\n", f.offset, g.offset, k);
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
request(path, odis, osbl, nsbl: string): string
{
	(o, e) := debug->sym(osbl);
	if(e != nil)
		raise "relink:" + e;
	n: ref Sym;
	(n, e) = debug->sym(nsbl);
	if(e != nil)
		raise "relink:" + e;
	(om, e1) := dism->loadobj(odis);
	if(om == nil)
		raise "relink:" + odis + ": " + e1;
	(nm, e2) := dism->loadobj(path);
	if(nm == nil)
		raise "relink:" + path + ": " + e2;
	r := path + " " + hash(odis) + " " + hash(path) + "\n";
	for(i := 0; i < len n.vars; i++){
		v := n.vars[i];
		for(j := 0; j < len o.vars; j++)
			if(o.vars[j].name == v.name)
				break;
		if(j == len o.vars)
			raise "relink:" + v.name + " is a new variable, which nothing would set";
		seen = nil;
		a := desc(o, o.vars[j].t);
		seen = nil;
		b := desc(n, v.t);
		if(a != b)
			raise "relink:" + v.name + " is of another type";
		r += words(n, o.vars[j].offset, v.offset, v.t);
	}
	return r + code(ref Mv(om, o), ref Mv(nm, n));
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	bufio = load Bufio Bufio->PATH;
	kr = load Keyring Keyring->PATH;
	debug = load Debug Debug->PATH;
	dism = load Dis Dis->PATH;
	debug->init();
	dism->init();
	stderr := sys->fildes(2);
	dry := 0;
	if(args != nil)
		args = tl args;
	if(args != nil && hd args == "-n"){
		dry = 1;
		args = tl args;
	}
	if(args != nil){
		sys->fprint(stderr, "usage: relink [-n]\n");
		raise "fail:usage";
	}
	ctl: ref Sys->FD;
	if(!dry){
		ctl = sys->open("/dev/relink", Sys->ORDWR);
		if(ctl == nil){
			sys->fprint(stderr, "relink: /dev/relink: %r\n");
			raise "fail:open";
		}
	}
	in := bufio->fopen(sys->fildes(0), Bufio->OREAD);
	bad := 0;
	while((l := in.gets('\n')) != nil){
		(nf, f) := sys->tokenize(l, " \t\n");
		if(nf == 0)
			continue;
		if(nf != 4){
			sys->fprint(stderr, "relink: path old.dis old.sbl new.sbl\n");
			bad = 1;
			continue;
		}
		path := hd f;
		{
			r := request(path, hd tl f, hd tl tl f, hd tl tl tl f);
			if(dry){
				sys->print("%s", r);
				continue;
			}
			b := array of byte r;
			e := "";
			# busy: a call into the module half made, over in a time slice
			for(i := 0; i < 200; i++){
				if(sys->write(ctl, b, len b) == len b){
					e = "";
					break;
				}
				e = sys->sprint("%r");
				if(e != "busy")
					break;
				sys->sleep(5);
			}
			if(e != ""){
				sys->print("%s: not replaced: %s\n", path, e);
				bad = 1;
				continue;
			}
			buf := array[1024] of byte;
			k := sys->pread(ctl, buf, len buf, big 0);
			if(k > 0)
				sys->print("%s", string buf[:k]);
		} exception x {
		"relink:*" =>
			sys->print("%s: not replaced: %s\n", path, x[7:]);
			bad = 1;
		}
	}
	if(bad)
		raise "fail:not replaced";
}
