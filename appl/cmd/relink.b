implement Relink;

#
# relink: modules replaced under the programs that have them loaded.
#
# Each line of standard input names a module whose file has been
# replaced: path, the file as it is loaded, now the new one, and old,
# the file it was.  relink works out which variables of the module's data
# are the same in both, and where, and which functions are, from what
# the compiler puts in the files (dis(6)), and has the kernel put the
# new module in the old one's place (cons(3)).  It answers each line
# with one.  Given a file, it serves it, in the name space it was started
# in: such a line written to it is done when the write is answered, and
# what became of it is read from the file.  The control file is then
# its standard input.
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

Relink: module { init: fn(nil: ref Draw->Context, args: list of string); };

IBEQB: con 87;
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
ISELF: con 174;
ISPAWN: con 6;

Mv: adt {
	mod:	ref Dis->Mod;
	at:	array of string;	# what the file puts in each word of the data
	ends:	array of int;	# where each function ends
};

mkmv(m: ref Dis->Mod): ref Mv
{
	v := ref Mv(m, array[m.dsize/8+1] of string, array[len m.funcs] of int);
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
	return v;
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

branch(op: int): int
{
	return op == IJMP || op == ICALL || op == ISPAWN || op >= IBEQB && op <= IBGEC || op >= IBNEL && op <= IBEQL;
}

inst(m: ref Mv, i: ref Dis->Inst): string
{
	s := string i.op + " ";
	case i.op {
	IGOTO or ICASE or ICASEC or ICASEL =>
		if((i.addr&7) != Dis->AMP)
			raise "relink:a case whose table is not in the module's data";
		s += operand(m, (i.addr>>3)&7, i.src);
		return s + "," + table(m, i.op, i.dst);
	IMOVPC =>
		return s + fnat(m, i.src) + "," + operand(m, i.addr&7, i.dst);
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

# the functions that are the same in both
code(o, n: ref Mv): string
{
	r := "";
	for(i := 0; i < len o.mod.funcs; i++){
		f := o.mod.funcs[i];
		for(j := 0; j < len n.mod.funcs; j++)
			if(n.mod.funcs[j].name == f.name)
				break;
		if(j == len n.mod.funcs)
			continue;
		g := n.mod.funcs[j];
		k := o.ends[i] - f.pc;
		if(k != n.ends[j] - g.pc)
			continue;
		for(p := 0; p < k; p++){
			a := o.mod.inst[f.pc+p];
			b := n.mod.inst[g.pc+p];
			if(inst(o, a) != inst(n, b))
				break;
			if((a.op == IMFRAME || a.op == IMCALL || a.op == IMSPAWN) && (a.addr&Dis->ARM) == Dis->AXIMM && !linked(o, n, a.mid, b.mid))
				break;
		}
		if(p == k && handlers(o, f.pc, o.ends[i]) == handlers(n, g.pc, n.ends[j]))
			r += sys->sprint("c %d %d %d\n", f.pc, g.pc, k);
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
request(path, old: string): string
{
	(o, e1) := dism->loadobj(old);
	if(o == nil)
		raise "relink:" + old + ": " + e1;
	(n, e2) := dism->loadobj(path);
	if(n == nil)
		raise "relink:" + path + ": " + e2;
	if(o.vars == nil || n.vars == nil)
		raise "relink:compiled without the names of its variables";
	r := path + " " + hash(old) + " " + hash(path) + "\n";
	for(i := 0; i < len n.vars; i++){
		v := n.vars[i];
		for(j := 0; j < len o.vars; j++)
			if(o.vars[j].name == v.name)
				break;
		if(j == len o.vars)
			raise "relink:" + v.name + " is a new variable, which nothing would set";
		if(o.vars[j].size != v.size || !eq(o.vars[j].dig, v.dig))
			raise "relink:" + v.name + " is of another type";
		r += sys->sprint("v %d %d %d\n", o.vars[j].off, v.off, v.size);
	}
	return r + code(mkmv(o), mkmv(n));
}

# one module; what became of it, a line
replace(ctl: ref Sys->FD, path, old: string): (int, string)
{
	{
		# most of what a release changes nothing here has loaded
		(e, said) := ask(ctl, sys->sprint("%s %s %s loaded\n", path, hash(old), hash(path)));
		if(e != "")
			return (0, sys->sprint("%s: not replaced: %s\n", path, e));
		(n, f) := sys->tokenize(said, " ;\n");
		if(n != 7)
			return (0, path + ": not replaced: no answer\n");
		if(hd tl tl f == "0"){
			if(hd tl tl tl tl tl tl f == "0")
				return (1, path + ": not loaded\n");
			return (0, path + ": not replaced: what is loaded is of an older version\n");
		}
		(e, said) = ask(ctl, request(path, old));
		if(e != "")
			return (0, sys->sprint("%s: not replaced: %s\n", path, e));
		return (1, said);
	} exception x {
	"relink:*" =>
		return (0, sys->sprint("%s: not replaced: %s\n", path, x[7:]));
	}
}

ask(ctl: ref Sys->FD, r: string): (string, string)
{
	b := array of byte r;
	e := "";
	# busy: a call into the module half made, over in a time slice
	for(i := 0; i < 200; i++){
		if(sys->write(ctl, b, len b) == len b){
			buf := array[1024] of byte;
			k := sys->pread(ctl, buf, len buf, big 0);
			if(k <= 0)
				return (sys->sprint("%r"), nil);
			return ("", string buf[:k]);
		}
		e = sys->sprint("%r");
		if(e != "busy")
			break;
		sys->sleep(5);
	}
	return (e, nil);
}

# the file: a line written to it is done when the write is answered
serve(ctl: ref Sys->FD, file: string)
{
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
	in := bufio->fopen(sys->fildes(0), Bufio->OREAD);
	bad := 0;
	while((l := in.gets('\n')) != nil){
		(nf, f) := sys->tokenize(l, " \t\n");
		if(nf == 0)
			continue;
		if(nf != 2){
			sys->fprint(stderr, "relink: path old\n");
			bad = 1;
			continue;
		}
		if(dry){
			{
				sys->print("%s", request(hd f, hd tl f));
			} exception x {
			"relink:*" =>
				sys->fprint(stderr, "relink: %s: %s\n", hd f, x[7:]);
				bad = 1;
			}
			continue;
		}
		(ok, said) := replace(ctl, hd f, hd tl f);
		sys->print("%s", said);
		if(!ok)
			bad = 1;
	}
	if(bad)
		raise "fail:not replaced";
}
