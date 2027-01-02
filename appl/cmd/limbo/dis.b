
NAMELEN:	con 64;	# as limbo/dis.c

cache:		array of byte;
ncached:	int;
ndatum:		int;
startoff:	int;
lastoff:	int;
lastkind:	int;

discon(val: int)
{
	if(val >= -64 && val <= 63){
		bout.putb(byte (val & ~16r80));
		return;
	}
	if(val >= -8192 && val <= 8191){
		bout.putb(byte ((val>>8) & ~16rC0 | 16r80));
		bout.putb(byte val);
		return;
	}
	if(val < 0 && ((val >> 29) & 7) != 7
	|| val > 0 && (val >> 29) != 0)
		fatal("overflow in constant 16r"+hex(val, 0));
	bout.putb(byte(val>>24 | 16rC0));
	bout.putb(byte(val>>16));
	bout.putb(byte(val>>8));
	bout.putb(byte val);
}

disword(w: int)
{
	bout.putb(byte(w >> 24));
	bout.putb(byte(w >> 16));
	bout.putb(byte(w >> 8));
	bout.putb(byte w);
}

disdata(kind, n: int)
{
	if(n < DMAX && n != 0)
		bout.putb(byte((kind << DBYTE) | n));
	else{
		bout.putb(byte kind << DBYTE);
		discon(n);
	}
}

dismod(m: ref Decl)
{
	fileoff := bout.seek(big 0, 1);
	name := array of byte m.sym.name;
	n := len name;
	if(n > NAMELEN-1)
		n = NAMELEN-1;
	bout.write(name, n);
	bout.putb(byte 0);
	for(m = m.ty.tof.ids; m != nil; m = m.next){
		case m.store{
		Dglobal =>
			discon(-1);
			discon(-1);
			disword(sign(m));
			bout.puts(".mp");
			bout.putb(byte 0);
		Dfn =>
			discon(m.pc.pc);
			discon(m.desc.id);
			disword(sign(m));
			if(m.dot.ty.kind == Tadt){
				bout.puts(m.dot.sym.name);
				bout.putb(byte '.');
			}
			bout.puts(m.sym.name);
			bout.putb(byte 0);
		* =>
			fatal("unknown kind in dismod: "+declconv(m));
		}
	}
	if(debug['s'])
		print("%bd linkage bytes start %bd\n", bout.seek(big 0, 1) - fileoff, fileoff);
}

dispath()
{
	sp := array of byte srcpath();
	bout.write(sp, len sp);
	bout.putb(byte 0);
}

#
# The digests of the signatures, for a loader that compares them: a
# count, then SIGDLEN bytes for each entry of the link section in its
# order and each entry of each import table in theirs (dismod's and
# disldt's loops).  It follows the source path, the last thing a
# loader that knows nothing of it reads, so such a loader still takes
# the module.
#
dissigs(m: ref Decl, ds: ref Decl)
{
	n := 0;
	for(pass := 0; pass < 2; pass++){
		if(pass)
			discon(n);
		for(id := m.ty.tof.ids; id != nil; id = id.next){
			if(pass)
				bout.write(signdigest(id), SIGDLEN);
			else
				n++;
		}
		for(d := ds; d != nil; d = d.next){
			if(d.store != Dglobal || d.init == nil)
				continue;
			for(id = d.init.decl.ty.ids; id != nil; id = id.next){
				if(!ldtentry(d.init.decl, id))
					continue;
				if(pass)
					bout.write(signdigest(id), SIGDLEN);
				else
					n++;
			}
		}
	}
}

#
# The text of a variable's type, as much of it as says how a value of
# it lies in memory and what each part is: for telling whether another
# version of the module has the same (relink(1)).  An adt is written
# out once and then by its number; a module type is its name, as what a
# loaded module is used for is in the import tables.
#
vbuf: list of string;
vadts: array of ref Decl;
nvadts := 0;
vment: list of int;	# the adts the text put is of: 2*place in the table, and 1 if it has one in it, not a ref to one

vput(s: string)
{
	vbuf = s :: vbuf;
}

vfields(id: ref Decl, store: int)
{
	vput("(");
	for(; id != nil; id = id.next){
		if(id.store != store)
			continue;
		if(id.sym != nil)
			vput(id.sym.name);
		vput(":");
		vtype(id.ty);
		vput(",");
	}
	vput(")");
}

vtype(t: ref Type)
{
	if(t == nil){
		vput("0");
		return;
	}
	if(t.kind == Tadtpick && t.decl != nil && t.decl.dot != nil)
		t = t.decl.dot.ty;
	d := t.decl;
	case t.kind {
	* =>
		vput("?");
	Tnone =>
		vput("n");
	Tany =>
		vput("N");
	Tint =>
		vput("i");
	Tbig =>
		vput("B");
	Tbyte =>
		vput("b");
	Treal =>
		vput("f");
	Tstring =>
		vput("s");
	Tpoly =>
		vput("P");
	Tfix =>
		vput("x" + string t.val.c.rval);
	Tfn =>
		vput("F");
		vfields(t.ids, Darg);
		vtype(t.tof);
	Tarray =>
		vput("A");
		vtype(t.tof);
	Tlist =>
		vput("L");
		vtype(t.tof);
	Tchan =>
		vput("C");
		vtype(t.tof);
	Tref =>
		vput("R");
		t = t.tof;
		if(t != nil && t.kind == Tadtpick && t.decl != nil && t.decl.dot != nil)
			t = t.decl.dot.ty;
		if(t != nil && t.kind == Tadt)
			vadt(t.decl, 1);
		else
			vtype(t);
	Ttuple or
	Texception =>
		vput("t");
		vfields(t.ids, Dfield);
	Tmodule =>
		vput("m");
		if(d != nil)
			vput(d.sym.name);
	Tadt =>
		vadt(d, 0);
	}
}

# the digest of what has been put, which is then gone
vsum(): array of byte
{
	dig := array[Keyring->SHA256dlen] of byte;
	st: ref Keyring->DigestState;
	fwd: list of string;
	for(; vbuf != nil; vbuf = tl vbuf)
		fwd = hd vbuf :: fwd;
	for(; fwd != nil; fwd = tl fwd){
		b := array of byte hd fwd;
		st = sha256(b, len b, nil, st);
	}
	sha256(nil, 0, dig, st);
	return dig[0:VDIGLEN];
}

# an adt is put by its name, and is in the table of them: what it is now is said there
vadt(d: ref Decl, isref: int)
{
	if(d.vnum == 0){
		if(nvadts == len vadts)
			vadts = (array[2*nvadts+16] of ref Decl)[0:] = vadts;
		vadts[nvadts++] = d;
		d.vnum = nvadts;
	}
	n := 2*(d.vnum-1);
	if(!isref)
		n++;
	i := len vment;
	for(l := vment; l != nil; l = tl l){
		i--;
		if(hd l == n)
			break;
	}
	if(l == nil){
		i = len vment;
		vment = n :: vment;
	}
	# two of a name in one text are told apart
	vput("a" + d.sym.name + "@" + string i);
}

vbegin()
{
	vbuf = nil;
	vment = nil;
}

# what has been put, or its digest, and the adts that is of
vend(brief: int)
{
	if(brief)
		bout.write(vsum(), VDIGLEN);
	else{
		s: list of string;
		for(; vbuf != nil; vbuf = tl vbuf)
			s = hd vbuf :: s;
		for(; s != nil; s = tl s){
			b := array of byte hd s;
			bout.write(b, len b);
		}
		bout.putb(byte 0);
	}
	discon(len vment);
	fwd: list of int;
	for(; vment != nil; vment = tl vment)
		fwd = hd vment :: fwd;
	for(; fwd != nil; fwd = tl fwd)
		discon(hd fwd);
}

# the fields of an adt, or of one of its tags: where each is and its type
vadtfields(ids: ref Decl)
{
	n := 0;
	for(id := ids; id != nil; id = id.next)
		if(id.store == Dfield)
			n++;
	discon(n);
	for(id = ids; id != nil; id = id.next){
		if(id.store != Dfield)
			continue;
		s := "";
		if(id.sym != nil)
			s = id.sym.name;
		vname(s);
		discon(id.offset);
		discon(id.ty.size);
		vbegin();
		vtype(id.ty);
		vend(0);
	}
}

vadtone(d: ref Decl, t: ref Type)
{
	vname(d.sym.name);
	n := -1;
	if(t.decl.refto != nil && t.decl.refto.desc.used)
		n = t.decl.refto.desc.id;
	discon(n);
	discon(t.size);
	vadtfields(t.ids);
}

#
# Every adt there was in those texts, and in these: its name, the
# descriptor of what a ref to it is to, its size, its fields, and the
# same of each of its tags.  There are more as they are put: a zero byte
# is after the last, and a one before each.
#
disadts()
{
	for(i := 0; i < nvadts; i++){
		d := vadts[i];
		discon(1);
		vadtone(d, d.ty);
		n := 0;
		for(tg := d.ty.tags; tg != nil; tg = tg.next)
			n++;
		discon(n);
		for(tg = d.ty.tags; tg != nil; tg = tg.next)
			if(tg.ty.kind == Tref)
				vadtone(tg, tg.ty.tof);
			else
				vadtone(tg, tg.ty);
	}
	discon(0);
	vadts = nil;
	nvadts = 0;
}

vname(s: string)
{
	b := array of byte s;
	bout.write(b, len b);
	bout.putb(byte 0);
}

#
# The module's variables, each a name, its offset and size in the data
# and its type's text; and its functions,
# each a name and where it begins.  A count goes before each.
#
disvars(ids: ref Decl, fns: array of ref Decl, nfns: int)
{
	n := 0;
	for(id := ids; id != nil; id = id.next)
		if(id.store == Dglobal && isvis(id))
			n++;
	discon(n);
	for(id = ids; id != nil; id = id.next){
		if(id.store != Dglobal || !isvis(id))
			continue;
		vname(id.sym.name);
		discon(id.offset);
		discon(id.ty.size);
		vbegin();
		vtype(id.ty);
		vend(0);
	}
	discon(nfns);
	for(i := 0; i < nfns; i++){
		id = fns[i];
		s := id.sym.name;
		if(id.dot != nil && id.dot.ty.kind == Tadt)
			s = id.dot.sym.name + "." + s;
		vname(s);
		discon(id.pc.pc);
	}
}

#
# For each of those functions the digest of its type and of its frame's:
# where each argument, local and temporary is, and of what type.  A call
# can go on in another version only if what it holds is what that takes it for.
#
unsaid(in: ref Inst): int
{
	if(in.mod == nil || in.mod.kind != Tmodule)	# a function by reference: no call by place
		return 0;
	case in.op {
	IMFRAME =>
		return in.sm != Amp;
	IMCALL or
	IMSPAWN =>
		return in.dm != Amp;
	}
	return 0;
}

disfns(fns: array of ref Decl, nfns: int, ldts: ref Decl, inst: ref Inst)
{
	discon(nfns);
	for(i := 0; i < nfns; i++){
		vbegin();
		vtype(fns[i].ty);
		vend(1);
		vbegin();
		ids := fns[i].ty.ids;
		for(j := 0; j < 2; j++){
			for(id := ids; id != nil; id = id.next){
				vput(string id.offset + ":");
				vtype(id.ty);
				vput(",");
			}
			ids = fns[i].locals;
		}
		vend(1);
		d := -1;	# the type of that
		if(fns[i].desc != nil)
			d = fns[i].desc.id;
		discon(d);
	}

	# and what each import list is of: the module type's name
	n := 0;
	for(l := ldts; l != nil; l = l.next)
		if(l.store == Dglobal && l.init != nil)
			n++;
	discon(n);
	for(l = ldts; l != nil; l = l.next){
		if(l.store != Dglobal || l.init == nil)
			continue;
		vname(l.init.decl.sym.name);
	}

	# and the module types whose modules may be had from another module,
	# or given to one: they are called by their place in the whole of
	# the type, which is then the same for both.  Of each, its name, and
	# the digest of that
	n = 0;
	for(eq := modclass(); eq != nil; eq = eq.eq)
		if(eq.ty.tof.linkall != byte 0)
			n++;
	discon(n);
	for(eq = modclass(); eq != nil; eq = eq.eq){
		if(eq.ty.tof.linkall == byte 0)
			continue;
		vname(eq.ty.tof.decl.sym.name);
		vbegin();
		for(m := eq.ty.tof.ids; m != nil; m = m.next){
			vput(m.sym.name);
			vput(":");
			vtype(m.ty);
			vput(",");
		}
		vend(1);
	}

	# and each instruction of a call by a module that is not in a
	# variable, which says: where it is, and its import list, counted
	# from 1; 0 if nothing loads its type here
	n = 0;
	for(in := inst; in != nil; in = in.next)
		if(unsaid(in))
			n++;
	discon(n);
	for(in = inst; in != nil; in = in.next){
		if(!unsaid(in))
			continue;
		discon(in.pc);
		k := 1;
		for(l = ldts; l != nil; l = l.next){
			if(l.store != Dglobal || l.init == nil)
				continue;
			if(l.init.decl == in.mod.tof.decl)
				break;
			k++;
		}
		if(l == nil)
			k = 0;
		discon(k);
	}

	disadts();
}

disentry(e: ref Decl)
{
	if(e == nil){
		discon(-1);
		discon(-1);
		return;
	}
	discon(e.pc.pc);
	discon(e.desc.id);
}

disdesc(d: ref Desc)
{
	fileoff := bout.seek(big 0, 1);
	for(; d != nil; d = d.next){
		discon(d.id);
		discon(d.size);
		discon(d.nmap);
		bout.write(d.map, d.nmap);
	}
	if(debug['s'])
		print("%bd type descriptor bytes start %bd\n", bout.seek(big 0, 1) - fileoff, fileoff);
}

disvar(nil: int, ids: ref Decl)
{
	fileoff := bout.seek(big 0, 1);
	lastkind = -1;
	ncached = 0;
	ndatum = 0;

	for(d := ids; d != nil; d = d.next)
		if(d.store == Dglobal && d.init != nil)
			disdatum(d.offset, d.init);

	disflush(-1, -1, 0);

	bout.putb(byte 0);

	if(debug['s'])
		print("%bd data bytes start %bd\n", bout.seek(big 0, 1) - fileoff, fileoff);
}

#
# is id an entry of the link table ldt?
# the tagged entries addiface puts in an interface are
# implemented only by this module; only $self links them.
#
ldtentry(ldt, id: ref Decl): int
{
	return id.tag == 0 || ldt == selfldt;
}

disldt(size: int, ds: ref Decl)
{
	if(0){
		discon(size);
		disvar(size, ds);
		return;
	}

	m := 0;
	for(d := ds; d != nil; d = d.next)
		if(d.store == Dglobal && d.init != nil)
			m++;
	discon(m);
	n: ref Node;
	for(d = ds; d != nil; d = d.next){
		if(d.store == Dglobal && d.init != nil){
			n = d.init;
			if(n.ty.kind != Tiface)
				nerror(n, "disldt: not Tiface");
			m = 0;
			for(id := n.decl.ty.ids; id != nil; id = id.next)
				if(ldtentry(n.decl, id))
					m++;
			discon(m);
			for(id = n.decl.ty.ids; id != nil; id = id.next){
				if(!ldtentry(n.decl, id))
					continue;
				disword(sign(id));
				if(id.dot.ty.kind == Tadt){
					s := array of byte id.dot.sym.name;
					bout.write(s, len s);
					bout.putb(byte '.');
				}
				s := array of byte id.sym.name;
				bout.write(s, len s);
				bout.putb(byte 0);
			}
		}
	}
	discon(0);
}

disdatum(offset: int, n: ref Node)
{
	c: ref Case;
	lab: Label;
	id: ref Decl;
	wild: ref Node;
	i, e: int;

	case n.ty.kind{
	Tbyte =>
		disbyte(offset, byte n.c.val);
	Tint or
	Tfix =>
		disint(offset, int n.c.val);
	Tbig =>
		disbig(offset, n.c.val);
	Tstring =>
		disstring(offset, n.decl.sym);
	Treal =>
		disreal(offset, n.c.rval);
	Tadt or
	Tadtpick or
	Ttuple =>
		id = n.ty.ids;
		for(n = n.left; n != nil; n = n.right){
			disdatum(offset + id.offset, n.left);
			id = id.next;
		}
	Tany =>
		break;
	Tcase =>
		c = n.ty.cse;
		disint(offset, c.nlab);
		offset += IBY2WD;
		for(i = 0; i < c.nlab; i++){
			lab = c.labs[i];
			disint(offset, int lab.start.c.val);
			offset += IBY2WD;
			disint(offset, int lab.stop.c.val+1);
			offset += IBY2WD;
			disint(offset, lab.inst.pc);
			offset += IBY2WD;
		}
		if(c.iwild != nil)
			disint(offset, c.iwild.pc);
		else
			disint(offset, -1);
	Tcasel =>
		c = n.ty.cse;
		disint(offset, c.nlab);
		offset += 2*IBY2WD;
		for(i = 0; i < c.nlab; i++){
			lab = c.labs[i];
			disbig(offset, lab.start.c.val);
			offset += IBY2LG;
			disbig(offset, lab.stop.c.val+big 1);
			offset += IBY2LG;
			disint(offset, lab.inst.pc);
			offset += 2*IBY2WD;
		}
		if(c.iwild != nil)
			disint(offset, c.iwild.pc);
		else
			disint(offset, -1);
	Tcasec =>
		c = n.ty.cse;
		disint(offset, c.nlab);
		offset += IBY2WD;
		for(i = 0; i < c.nlab; i++){
			lab = c.labs[i];
			disstring(offset, lab.start.decl.sym);
			offset += IBY2WD;
			if(lab.stop != lab.start)
				disstring(offset, lab.stop.decl.sym);
			offset += IBY2WD;
			disint(offset, lab.inst.pc);
			offset += IBY2WD;
		}
		if(c.iwild != nil)
			disint(offset, c.iwild.pc);
		else
			disint(offset, -1);
	Tgoto =>
		c = n.ty.cse;
		disint(offset, n.ty.size/IBY2WD-1);
		offset += IBY2WD;
		for(i = 0; i < c.nlab; i++){
			disint(offset, c.labs[i].inst.pc);
			offset += IBY2WD;
		}
		if(c.iwild != nil)
			disint(offset, c.iwild.pc);
	Tarray =>
		disflush(-1, -1, 0);
		disdata(DEFA, 1);		# 1 is ignored
		discon(offset);
		disword(n.ty.tof.decl.desc.id);
		disword(int n.left.c.val);

		if(n.right == nil)
			break;

		disdata(DIND, 1);		# 1 is ignored
		discon(offset);
		disword(0);

		c = n.right.ty.cse;
		wild = nil;
		if(c.wild != nil)
			wild = c.wild.right;
		last := 0;
		esz := n.ty.tof.size;
		for(i = 0; i < c.nlab; i++){
			e = int c.labs[i].start.c.val;
			if(wild != nil){
				for(; last < e; last++)
					disdatum(esz * last, wild);
			}
			last = e;
			e = int c.labs[i].stop.c.val;
			elem := c.labs[i].node.right;
			for(; last <= e; last++)
				disdatum(esz * last, elem);
		}
		if(wild != nil)
			for(e = int n.left.c.val; last < e; last++)
				disdatum(esz * last, wild);

		disflush(-1, -1, 0);
		disdata(DAPOP, 1);		# 1 is ignored
		discon(0);
	Tiface =>
		disint(offset, int n.c.val);
		offset += IBY2WD;
		for(id = n.decl.ty.ids; id != nil; id = id.next){
			offset = align(offset, IBY2WD);
			disint(offset, sign(id));
			offset += IBY2WD;

			name: array of byte;
			if(id.dot.ty.kind == Tadt){
				name = array of byte id.dot.sym.name;
				disbytes(offset, name);
				offset += len name;
				disbyte(offset, byte '.');
				offset++;
			}
			name = array of byte id.sym.name;
			disbytes(offset, name);
			offset += len name;
			disbyte(offset, byte 0);
			offset++;
		}
	* =>
		fatal("can't gen global "+nodeconv(n));
	}
}

disexc(es: ref Except)
{
	e: ref Except;

	n := 0;
	for(e = es; e != nil; e = e.next)
		if(int e.p1.reach || int e.p2.reach)
			n++;
	discon(n);
	for(e = es; e != nil; e = e.next){
		if(!int e.p1.reach && !int e.p2.reach)
			continue;
		c := e.c;
		discon(e.d.offset);
		discon(getpc(e.p1));
		discon(getpc(e.p2));
		if(e.desc != nil)
			discon(e.desc.id);
		else
			discon(-1);
		discon(c.nlab|(e.ne<<16));
		for(i := 0; i < c.nlab; i++){
			lab := c.labs[i];
			d := lab.start.decl;
			if(lab.start.ty.kind == Texception)
				d = d.init.decl;
			bout.puts(d.sym.name);
			bout.putb(byte 0);
			discon(lab.inst.pc);
		}
		if(c.iwild == nil)
			discon(-1);
		else
			discon(c.iwild.pc);
	}
	discon(0);
}

disbyte(off: int, v: byte)
{
	disflush(DEFB, off, 1);
	cache[ncached++] = v;
	ndatum++;
}

disbytes(off: int, v: array of byte)
{
	n := len v;
	disflush(DEFB, off, n);
	cache[ncached:] = v;
	ncached += n;
	ndatum += n;
}

disint(off, v: int)
{
	disflush(DEFW, off, IBY2WD);
	cache[ncached++] = byte(v >> 24);
	cache[ncached++] = byte(v >> 16);
	cache[ncached++] = byte(v >> 8);
	cache[ncached++] = byte(v);
	ndatum++;
}

disbig(off: int, v: big)
{
	disflush(DEFL, off, IBY2LG);
	iv := int(v >> 32);
	cache[ncached++] = byte(iv >> 24);
	cache[ncached++] = byte(iv >> 16);
	cache[ncached++] = byte(iv >> 8);
	cache[ncached++] = byte(iv);
	iv = int v;
	cache[ncached++] = byte(iv >> 24);
	cache[ncached++] = byte(iv >> 16);
	cache[ncached++] = byte(iv >> 8);
	cache[ncached++] = byte(iv);
	ndatum++;
}

disreal(off: int, v: real)
{
	disflush(DEFF, off, IBY2LG);
	export_real(cache[ncached:ncached+8], array[] of {v});
	ncached += IBY2LG;
	ndatum++;
}

disstring(offset: int, sym: ref Sym)
{
	disflush(-1, -1, 0);
	d := array of byte sym.name;
	disdata(DEFS, len d);
	discon(offset);
	bout.write(d, len d);
}

disflush(kind, off, size: int)
{
	if(kind != lastkind || off != lastoff){
		if(lastkind != -1 && ncached){
			disdata(lastkind, ndatum);
			discon(startoff);
			bout.write(cache, ncached);
		}
		startoff = off;
		lastkind = kind;
		ncached = 0;
		ndatum = 0;
	}
	lastoff = off + size;
	while(kind >= 0 && ncached + size >= len cache){
		c := array[ncached + 1024] of byte;
		c[0:] = cache;
		cache = c;
	}
}

dismode := array[int Aend] of
{
	int Aimm =>	byte AIMM,
	int Amp =>	byte AMP,
	int Ampind =>	byte(AMP|AIND),
	int Afp =>	byte AFP,
	int Afpind =>	byte(AFP|AIND),
	int Apc =>	byte AIMM,
	int Adesc =>	byte AIMM,
	int Aoff =>	byte AIMM,
	int Anoff =>	byte AIMM,
	int Aerr =>	byte AXXX,
	int Anone =>	byte AXXX,
	int Aldt =>	byte AIMM,
};

disregmode := array[int Aend] of
{
	int Aimm =>	byte AXIMM,
	int Amp =>	byte AXINM,
	int Ampind =>	byte AXNON,
	int Afp =>	byte AXINF,
	int Afpind =>	byte AXNON,
	int Apc =>	byte AXIMM,
	int Adesc =>	byte AXIMM,
	int Aoff =>	byte AXIMM,
	int Anoff =>	byte AXIMM,
	int Aerr =>	byte AXNON,
	int Anone =>	byte AXNON,
	int Aldt =>	byte AXIMM,
};

MAXCON: con 4;
MAXADDR: con 2*MAXCON;
MAXINST: con 3*MAXADDR+2;
NIBUF: con 1024;

ibuf:	array of byte;
nibuf:	int;

disinst(in: ref Inst)
{
	fileoff := bout.seek(big 0, 1);
	ibuf = array[NIBUF] of byte;
	nibuf = 0;
	for(; in != nil; in = in.next){
		if(in.op == INOOP)
			continue;
		if(nibuf >= NIBUF-MAXINST){
			bout.write(ibuf, nibuf);
			nibuf = 0;
		}
		ibuf[nibuf++] = byte in.op;
		o := dismode[int in.sm] << SRC;
		o |= dismode[int in.dm] << DST;
		o |= disregmode[int in.mm];
		ibuf[nibuf++] = o;
		if(in.mm != Anone)
			disaddr(in.mm, in.m);
		if(in.sm != Anone)
			disaddr(in.sm, in.s);
		if(in.dm != Anone)
			disaddr(in.dm, in.d);
	}
	if(nibuf > 0)
		bout.write(ibuf, nibuf);
	ibuf = nil;

	if(debug['s'])
		print("%bd instruction bytes start %bd\n", bout.seek(big 0, 1) - fileoff, fileoff);
}

disaddr(m: byte, a: Addr)
{
	val := 0;
	case int m{
	int Aimm or
	int Apc or
	int Adesc =>
		val = a.offset;
	int Aoff =>
		val = a.decl.iface.offset;
	int Anoff =>
		val = -(a.decl.iface.offset+1);
	int Afp or
	int Amp or
	int Aldt =>
		val = a.reg;
	int Afpind or
	int Ampind =>
		disbcon(a.reg);
		val = a.offset;
	}
	disbcon(val);
}

disbcon(val: int)
{
	if(val >= -64 && val <= 63){
		ibuf[nibuf++] = byte(val & ~16r80);
		return;
	}
	if(val >= -8192 && val <= 8191){
		ibuf[nibuf++] = byte(val>>8 & ~16rC0 | 16r80);
		ibuf[nibuf++] = byte val;
		return;
	}
	if(val < 0 && ((val >> 29) & 7) != 7
	|| val > 0 && (val >> 29) != 0)
		fatal("overflow in constant 16r"+hex(val, 0));
	ibuf[nibuf++] = byte(val>>24 | 16rC0);
	ibuf[nibuf++] = byte(val>>16);
	ibuf[nibuf++] = byte(val>>8);
	ibuf[nibuf++] = byte val;
}
