#include "lib9.h"
#include "interp.h"
#include "isa.h"
#include "runt.h"
#include "raise.h"

/*
 * $Jskern: the JavaScript interpreter's kernel; see appl/lib/js/jskern.m.
 * jsvm.b's loop hands it a pc, and it runs the operations that touch only
 * values, registers, environments' slots and inline caches that hit, until
 * it meets one that does not (a call, an allocation, a cache that missed,
 * an operand it has no fast case for), and returns that pc: the Limbo loop
 * runs that operation as it always did, so the kernel decides nothing
 * about the language's edges.
 *
 * It makes no code and allocates nothing.  A V holds no pointers, so
 * storing one counts no reference.  Every index, whether from the code,
 * a register or an inline cache, is checked against the array it goes
 * into; one out of range ends the run at that operation, where Limbo's
 * own bounds check will raise.
 *
 * It holds the VM: it returns at a backward jump once budget of them have
 * been taken, so a loop gives up its time slice and meets the collector's
 * safe point as it does interpreted.
 */

typedef struct V V;
typedef struct Shape Shape;
typedef struct Kst Kst;
typedef struct Jitst Jitst;	/* jsjit.m's, named by jskernif.h */

/* appl/lib/js/jsjit.m */
struct V
{
	WORD	t;
	WORD	x;
	REAL	n;
};

struct Shape
{
	Array*	keys;
	Array*	attrs;
	WORD	n;
	Array*	index;
	List*	trans;
	WORD	owned;
	WORD	gen;
	WORD	ntrans;
	Array*	transtab;
};

/* appl/lib/js/jskern.m */
struct Kst
{
	Array*	vs;
	WORD	base;
	Array*	ops;
	Array*	consts;
	Array*	ics;
	Array*	icslot;
	Array*	icgen;
	Array*	oshape;
	Array*	oslots;
	Array*	okind;
	Array*	onelem;
	Array*	oelems;
	Array*	oproto;
	WORD	nops;
	WORD	last;
};

#include "jskernif.h"
#include "jskernmod.h"
#include "jskernops.h"		/* made from jsops.b and jsval.b */

enum
{
	Renv	= 3,		/* jsops.b */
};

void
jskernmodinit(void)
{
	builtinmod("$Jskern", Jskernmodtab, Jskernmodlen);
}

void
Jskern_abi(void *fp)
{
	F_Jskern_abi *f;

	f = fp;
	*f->ret = Onop | Kmodns<<16 | Timport<<24;
}

#define	ALEN(a)	((a) == H ? 0 : (uvlong)(a)->len)
/* r = the register operand i names, or leave */
#define	REG(r, i)	{ r = base + o[i]; if((uvlong)r >= nvs) goto out; }

void
Jskern_run(void *fp)
{
	F_Jskern_run *f;
	Kst *st;
	V *vs, *consts, *sl;
	WORD *ops, *o, *icslot, *icgen, *okind, *onelem, *oproto;
	Array **oslots, **oelems, *a;
	Shape **ics, **oshape, *sh;
	WORD pc, base, budget, op, d, s1, s2, e, t, n, ic, h, done;
	uvlong nvs, nops, nconsts, nics, nobj;
	REAL x, y;
	int xi, yi, r;

	f = fp;
	st = f->st;
	pc = f->pc;
	budget = f->budget;
	done = 0;
	if(st == H || st->vs == H || st->ops == H)
		error(exNilref);
	vs = (V*)st->vs->data;
	nvs = st->vs->len;
	ops = (WORD*)st->ops->data;
	nops = st->ops->len;
	base = st->base;
	consts = st->consts == H ? nil : (V*)st->consts->data;
	nconsts = ALEN(st->consts);
	/* the inline caches are three arrays of one length; the object table six */
	nics = ALEN(st->ics);
	if(ALEN(st->icslot) < nics)
		nics = ALEN(st->icslot);
	if(ALEN(st->icgen) < nics)
		nics = ALEN(st->icgen);
	ics = nics == 0 ? nil : (Shape**)st->ics->data;
	icslot = nics == 0 ? nil : (WORD*)st->icslot->data;
	icgen = nics == 0 ? nil : (WORD*)st->icgen->data;
	nobj = ALEN(st->oshape);
	if(ALEN(st->oslots) < nobj)
		nobj = ALEN(st->oslots);
	if(ALEN(st->okind) < nobj)
		nobj = ALEN(st->okind);
	if(ALEN(st->onelem) < nobj)
		nobj = ALEN(st->onelem);
	if(ALEN(st->oelems) < nobj)
		nobj = ALEN(st->oelems);
	if(ALEN(st->oproto) < nobj)
		nobj = ALEN(st->oproto);
	if(nobj == 0 || base < 0 || (uvlong)base + Renv >= nvs)
		goto out;
	oshape = (Shape**)st->oshape->data;
	oslots = (Array**)st->oslots->data;
	okind = (WORD*)st->okind->data;
	onelem = (WORD*)st->onelem->data;
	oelems = (Array**)st->oelems->data;
	oproto = (WORD*)st->oproto->data;

	for(;;){
		/* the longest operation run here has four operands */
		if(pc < 0 || (uvlong)pc + 5 > nops)
			goto out;
		o = ops + pc;
		op = o[0];
		switch(op){
		default:
			goto out;
		case Oundef:
			REG(d, 1);
			vs[d].t = Tundef; vs[d].x = 0; vs[d].n = 0;
			pc += 2;
			break;
		case Onull:
			REG(d, 1);
			vs[d].t = Tnull; vs[d].x = 0; vs[d].n = 0;
			pc += 2;
			break;
		case Otrue:
			REG(d, 1);
			vs[d].t = Tbool; vs[d].x = 1; vs[d].n = 0;
			pc += 2;
			break;
		case Ofalse:
			REG(d, 1);
			vs[d].t = Tbool; vs[d].x = 0; vs[d].n = 0;
			pc += 2;
			break;
		case Oempty:
			REG(d, 1);
			vs[d].t = Tempty; vs[d].x = 0; vs[d].n = 0;
			pc += 2;
			break;
		case Oint:
			REG(d, 1);
			vs[d].t = Tnum; vs[d].x = 0; vs[d].n = (REAL)o[2];
			pc += 3;
			break;
		case Oconst:
			REG(d, 1);
			if((uvlong)o[2] >= nconsts)
				goto out;
			vs[d] = consts[o[2]];
			pc += 3;
			break;
		case Omove:
			REG(d, 1);
			REG(s1, 2);
			vs[d] = vs[s1];
			pc += 3;
			break;
		case Ochktdz:
		case Ochkthis:
			REG(s1, 1);
			if(vs[s1].t == Tempty)
				goto out;
			pc += op == Ochktdz ? 3 : 2;
			break;
		case Ogetenv:
		case Ogetenvc:
		case Osetenv:
		case Osetenvc:
			/* get: r depth slot; set: depth slot r */
			if(op == Ogetenv || op == Ogetenvc){
				REG(d, 1);
				n = o[2];
				s2 = o[3];
			}else{
				n = o[1];
				s2 = o[2];
				REG(d, 3);
			}
			if(vs[base+Renv].t != Tobj)
				goto out;
			e = vs[base+Renv].x;
			if(n < 0 || n > 4096)
				goto out;
			for(; n > 0; n--){
				if((uvlong)e >= nobj)
					goto out;
				e = oproto[e];
			}
			if((uvlong)e >= nobj || (a = oslots[e]) == H || (uvlong)s2 >= (uvlong)a->len)
				goto out;
			sl = (V*)a->data + s2;
			if(op == Ogetenv || op == Ogetenvc){
				if(sl->t == Timport || op == Ogetenvc && sl->t == Tempty)
					goto out;
				vs[d] = *sl;
			}else{
				if(sl->t == Timport || op == Osetenvc && sl->t == Tempty)
					goto out;
				*sl = vs[d];
			}
			pc += (op == Ogetenv || op == Osetenv) ? 4 : 5;
			break;
		case Ogetprop:
			/* r r a n */
			REG(d, 1);
			REG(s1, 2);
			ic = o[4];
			if(vs[s1].t != Tobj || (uvlong)ic >= nics)
				goto out;
			h = vs[s1].x;
			if((uvlong)h >= nobj || (sh = oshape[h]) == H || ics[ic] != sh || icgen[ic] != sh->gen)
				goto out;
			a = oslots[h];
			if(a == H || (uvlong)icslot[ic] >= (uvlong)a->len)
				goto out;
			vs[d] = ((V*)a->data)[icslot[ic]];
			pc += 5;
			break;
		case Osetprop:
			/* r a r n */
			REG(s1, 1);
			REG(s2, 3);
			ic = o[4];
			if(vs[s1].t != Tobj || (uvlong)ic >= nics)
				goto out;
			h = vs[s1].x;
			if((uvlong)h >= nobj || (sh = oshape[h]) == H || ics[ic] != sh || icgen[ic] != sh->gen)
				goto out;
			a = oslots[h];
			if(a == H || (uvlong)icslot[ic] >= (uvlong)a->len)
				goto out;
			((V*)a->data)[icslot[ic]] = vs[s2];
			pc += 5;
			break;
		case Ogetelem:
		case Osetelem:
			/* get: dst obj key; set: obj key value */
			if(op == Ogetelem){
				REG(d, 1);
				REG(s1, 2);
				REG(s2, 3);
			}else{
				REG(s1, 1);
				REG(s2, 2);
				REG(d, 3);
			}
			if(vs[s1].t != Tobj || vs[s2].t != Tnum)
				goto out;
			h = vs[s1].x;
			x = vs[s2].n;
			if((uvlong)h >= nobj || !(x >= 0.0) || !(x < (REAL)onelem[h]))
				goto out;
			n = (WORD)x;
			if((REAL)n != x || (a = oelems[h]) == H || (uvlong)n >= (uvlong)a->len)
				goto out;
			sl = (V*)a->data + n;
			if(sl->t == Tempty)
				goto out;
			if(op == Ogetelem){
				if(okind[h] == Kargs)
					goto out;
				vs[d] = *sl;
			}else{
				if(okind[h] != Karray && okind[h] != Kord)
					goto out;
				*sl = vs[d];
			}
			pc += 4;
			break;
		case Oadd:
		case Osub:
		case Omul:
		case Odiv:
			REG(d, 1);
			REG(s1, 2);
			REG(s2, 3);
			if(vs[s1].t != Tnum || vs[s2].t != Tnum)
				goto out;
			x = vs[s1].n;
			y = vs[s2].n;
			switch(op){
			case Oadd:	x += y; break;
			case Osub:	x -= y; break;
			case Omul:	x *= y; break;
			default:	x /= y; break;
			}
			vs[d].t = Tnum; vs[d].x = 0; vs[d].n = x;
			pc += 4;
			break;
		case Omod:
		case Oband:
		case Obor:
		case Obxor:
		case Oshl:
		case Oshr:
			/* small integers, as they nearly always are */
			REG(d, 1);
			REG(s1, 2);
			REG(s2, 3);
			if(vs[s1].t != Tnum || vs[s2].t != Tnum)
				goto out;
			x = vs[s1].n;
			y = vs[s2].n;
			if(!(x >= -2147483648.0 && x <= 2147483647.0 && y >= -2147483648.0 && y <= 2147483647.0))
				goto out;
			xi = (int)x;
			yi = (int)y;
			if((REAL)xi != x || (REAL)yi != y)
				goto out;
			switch(op){
			case Omod:
				/* the sign of zero, and of a negative dividend, are the interpreter's */
				if(xi <= 0 || yi <= 0)
					goto out;
				r = xi % yi;
				break;
			case Oband:	r = xi & yi; break;
			case Obor:	r = xi | yi; break;
			case Obxor:	r = xi ^ yi; break;
			case Oshl:	r = (int)((u32int)xi << (yi & 31)); break;
			default:
				/* an arithmetic shift, written without one of a negative int */
				if(xi < 0)
					r = ~(int)(~(u32int)xi >> (yi & 31));
				else
					r = (int)((u32int)xi >> (yi & 31));
				break;
			}
			vs[d].t = Tnum; vs[d].x = 0; vs[d].n = (REAL)r;
			pc += 4;
			break;
		case Oeq:
		case One:
		case Oseq:
		case Osne:
			REG(d, 1);
			REG(s1, 2);
			REG(s2, 3);
			t = vs[s1].t;
			if(t != vs[s2].t){
				/* loose equality of unlike types converts */
				if(op == Oeq || op == One)
					goto out;
				r = 0;
			}else switch(t){
			case Tnum:
				r = vs[s1].n == vs[s2].n;
				break;
			case Tundef:
			case Tnull:
				r = 1;
				break;
			case Tbool:
			case Tobj:
			case Tsym:
				r = vs[s1].x == vs[s2].x;
				break;
			case Tstr:
				/* one handle is one string; two may be equal strings */
				if(vs[s1].x != vs[s2].x)
					goto out;
				r = 1;
				break;
			default:
				goto out;
			}
			if(op == One || op == Osne)
				r = !r;
			vs[d].t = Tbool; vs[d].x = r; vs[d].n = 0;
			pc += 4;
			break;
		case Olt:
		case Ole:
		case Ogt:
		case Oge:
			REG(d, 1);
			REG(s1, 2);
			REG(s2, 3);
			if(vs[s1].t != Tnum || vs[s2].t != Tnum)
				goto out;
			x = vs[s1].n;
			y = vs[s2].n;
			/* each is false of a NaN */
			switch(op){
			case Olt:	r = x < y; break;
			case Ole:	r = x <= y; break;
			case Ogt:	r = x > y; break;
			default:	r = x >= y; break;
			}
			vs[d].t = Tbool; vs[d].x = r; vs[d].n = 0;
			pc += 4;
			break;
		case Oneg:
		case Otonumeric:
		case Oinc:
		case Odec:
			REG(d, 1);
			REG(s1, 2);
			if(vs[s1].t != Tnum)
				goto out;
			x = vs[s1].n;
			switch(op){
			case Oneg:	x = -x; break;
			case Oinc:	x += 1.0; break;
			case Odec:	x += -1.0; break;
			}
			vs[d].t = Tnum; vs[d].x = 0; vs[d].n = x;
			pc += 3;
			break;
		case Onot:
			REG(d, 1);
			REG(s1, 2);
			switch(vs[s1].t){
			case Tbool:	r = !vs[s1].x; break;
			case Tundef:
			case Tnull:	r = 1; break;
			case Tnum:	x = vs[s1].n; r = !(x != 0.0 && x == x); break;
			default:	goto out;
			}
			vs[d].t = Tbool; vs[d].x = r; vs[d].n = 0;
			pc += 3;
			break;
		case Ojmp:
			t = o[1];
			if(t <= pc){
				/* the interpreter takes it: its safe point, and the time slice */
				if(--budget < 0)
					goto out;
			}
			pc = t;
			break;
		case Ojt:
		case Ojf:
			REG(s1, 1);
			switch(vs[s1].t){
			case Tbool:	r = vs[s1].x != 0; break;
			case Tundef:
			case Tnull:	r = 0; break;
			case Tnum:	x = vs[s1].n; r = x != 0.0 && x == x; break;
			default:	goto out;
			}
			if(op == Ojf)
				r = !r;
			if(r){
				t = o[2];
				if(t <= pc && --budget < 0)
					goto out;
				pc = t;
			}else
				pc += 3;
			break;
		case Ojnullish:
		case Ojnnullish:
		case Ojundef:
		case Ojnundef:
			REG(s1, 1);
			t = vs[s1].t;
			switch(op){
			case Ojnullish:	r = t == Tundef || t == Tnull; break;
			case Ojnnullish:	r = t != Tundef && t != Tnull; break;
			case Ojundef:	r = t == Tundef; break;
			default:	r = t != Tundef; break;
			}
			if(r){
				t = o[2];
				if(t <= pc && --budget < 0)
					goto out;
				pc = t;
			}else
				pc += 3;
			break;
		}
		done++;
	}
out:
	st->nops += done;
	st->last = done;
	*f->ret = pc;
}
