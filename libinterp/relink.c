#include "lib9.h"
#include "isa.h"
#include "interp.h"
#include "pool.h"
#include "raise.h"
#include "kernel.h"
#include "mp.h"
#include "libsec.h"

/*
 * A module replaced under the programs that have it loaded.
 *
 * A program calls another module through its Modlink, and whatever
 * reads one reads it afresh at each call: the interpreter's OP(mcall),
 * and compiled code.  So the Modlinks of the old module are made ones
 * of the new, where they are, and each program's next call is into the
 * new one.  A call in progress is a frame that refers to a Modlink to
 * return by: those are given a copy of the old one, with the old
 * module and its data, and finish in what they began in.
 *
 * The new module's data begins as its file has it, and takes over what
 * the old one's had come to hold: carry says which bytes are the same
 * variable in both, of the same type (the caller's to know: relink(8)).
 * One that is still what the old file began it with is left as the
 * new file has it.
 *
 * A call left to finish in the old module sets the old data, which
 * nobody sees again: one that may still set a variable is waited for.
 *
 * A module that the replaced one has loaded (a handle) is called by its
 * place in the list of what the one that loaded it calls, and the new
 * version's list may be another.  A handle in a variable of the module's
 * is then linked again, by the new list.  One anywhere else, an array,
 * an adt, a frame, a channel, another module's data, cannot be: nothing
 * there says it is one that this module's code will call by, and it may
 * be shared with code that calls by the old list.  So each Modlink says
 * which list of which module it was made by (Modlink.by, list), and
 * where that list changed, a reference that is not such a variable's
 * refuses the whole.  One another module made, and gave this one, is by
 * the whole of its type, in the order of the type, as is the code that
 * calls it (limbo's modrefable): it is the same to both versions.
 *
 * Nothing is changed unless all can be; "busy" is when a call into the
 * module is half made, its frame there and the call not, or is part way
 * through an instruction that lets the VM go (a load), or something is
 * part way through being destroyed, each over in a moment, or when a
 * call that cannot go on in the new may still set a variable, or may
 * have a handle by a list that changed.  The VM is held throughout.
 *
 * The list is made for one old file and one new, and says so by their
 * hashes: what is replaced is every module loaded from that old file,
 * by whatever name.  One loaded from another version of it is left alone
 * (its variables are not where the list says), and a new file that is
 * not the one the list was made for replaces nothing.
 */

/*
 * Whether compiled code comes back from a built-in by the frame's lr
 * (comp-*.c's macmcal): where it does not, a call waiting in a built-in
 * finishes in the old module.
 */
#if defined(__x86_64__) || defined(_M_X64) || defined(__aarch64__) || defined(__riscv)
enum { Retbylr = 1 };
#else
enum { Retbylr = 0 };
#endif

typedef struct Old Old;
struct Old
{
	Modlink*	ml;
	int	nact;		/* frames and registers that refer to it */
	Modlink*	copy;	/* for them */
	uchar*	mp;		/* its data now */
	uchar*	nmp;		/* and to be */
};

static int
oldtype(Module *m, Type *t)
{
	int i;

	for(i = 0; i < m->ntype; i++)
		if(m->type[i] == t)
			return 1;
	return 0;
}

/* the frame made and not yet called, if there is one (as destroystack finds it) */
static Type*
uncalled(REG *r)
{
	Stkext *sx;
	Frame *f;
	Type *t;

	sx = (Stkext*)r->EX;
	if(sx == nil || r->FP == nil)
		return nil;
	if((uintptr)r->FP < (uintptr)r->EX || (uintptr)r->FP >= (uintptr)r->TS)
		return sx->reg.TR;
	f = (Frame*)r->FP;
	t = f->t;
	if(t == nil)
		t = sx->reg.TR;
	if(r->FP + t->size < r->SP)
		return ((Frame*)(r->FP + t->size))->t;
	return nil;
}

static int
isptr(Type *t, ulong o)
{
	return o/IBY2WD/8 < t->np && t->map[o/IBY2WD/8] & (0x80>>(o/IBY2WD%8));
}

static int
sameimports(Import *a, Import *b)
{
	for(; a->name != nil && b->name != nil; a++, b++)
		if(strcmp(a->name, b->name) != 0 || a->sig != b->sig
		|| a->dig == nil || b->dig == nil || memcmp(a->dig, b->dig, SIGDLEN) != 0)
			return 0;
	return a->name == nil && b->name == nil;
}

/* whether v is what the file began it with: an array in a module's data is a copy (newmp) */
static int
asbegun(void *v, void *o)
{
	Array *a, *b;

	if(v == o)
		return 1;
	if(v == H || o == H || D2H(o)->t != &Tarray || D2H(v)->t != &Tarray)
		return 0;
	a = v;
	b = o;
	return a->len == b->len && a->t == b->t && a->t->np == 0 && memcmp(a->data, b->data, a->len*a->t->size) == 0;
}

/* which of m's import lists would have linked ml as it is, or -1 */
static int
whichldt(Module *m, Modlink *ml)
{
	Import **l, *i;
	Link *e;
	int n, k;

	if(m->ldt == nil)
		return -1;
	for(n = 0, l = m->ldt; *l != nil; l++, n++){
		for(k = 0, i = *l; i->name != nil && k < ml->nlinks; i++, k++){
			for(e = ml->m->ext; e->name != nil; e++)
				if(strcmp(e->name, i->name) == 0)
					break;
			if(e->name == nil || e->u.pc != ml->links[k].u.pc)
				break;
		}
		if(i->name == nil && k == ml->nlinks)
			return n;
	}
	return -1;
}

static char*
carryover(Module *om, Module *nm, uchar *mp, uchar *nmp, Carry *c, int nc)
{
	int i, n;
	ulong o, w, k, l;
	void *v, *was, **d;
	Modlink *ml;

	for(i = 0; i < nc; i++){
		if(c[i].code)
			continue;
		/* a word at a time: an adt held by value has pointers and not */
		for(k = 0; k < c[i].n; k += l){
		l = c[i].n-k;
		if(l > IBY2WD)
			l = IBY2WD;
		o = c[i].o+k;
		w = c[i].w+k;
		if(!isptr(om->type[0], o)){
			if(memcmp(mp+o, om->origmp+o, l) != 0)
				memmove(nmp+w, mp+o, l);
			continue;
		}
		v = *(void**)(mp+o);
		if(asbegun(v, *(void**)(om->origmp+o)))
			continue;
		if(v != H){
			if(D2H(v)->t == &Tmodlink){
				/* a module it has loaded: by the new one's list of what it calls */
				ml = v;
				n = ml->list;
				if(ml->by == om->id && !sameimports(om->ldt[n], nm->ldt[n])){
					ml->m->ref++;
					ml = linkmod(ml->m, nm->ldt[n], 0);	/* may raise: heap full */
					if(ml == H)
						return "a module it has loaded has not what the new one calls";
					ml->by = nm->id;
					ml->list = n;
					ml->MP = ((Modlink*)v)->MP;
					if(ml->MP != H){
						D2H(ml->MP)->ref++;
						Setmark(D2H(ml->MP));
					}
					v = ml;
				}else{
					/* given to it: by the whole of its type, unless it is one of the lists that changed */
					if(ml->by != om->id && (n = whichldt(om, ml)) >= 0 && !sameimports(om->ldt[n], nm->ldt[n]))
						return "a module it was given is called by another list now";
					D2H(v)->ref++;
				}
			}else
				D2H(v)->ref++;
			Setmark(D2H(v));
		}
		d = (void**)(nmp+w);
		was = *d;
		*d = v;
		destroy(was);
		}
	}
	return nil;
}

/*
 * A call that waits, or was stopped, in the old module goes on in the
 * new, if the function it is in is the same in both (code in the list),
 * and so is each it was called by up to the call into the module: a
 * server waiting for a message waits in what reads it, and what takes
 * the message apart, called next, is the new.
 */
static uchar*
codeat(Module *m, ulong pc)
{
	if(m->compiled)
		return (uchar*)m->prog + m->pctab[pc];
	return (uchar*)(m->prog+pc);
}

/* compiled: each instruction of the function as long in both, so a place within one is the same place */
static int
samelayout(Module *om, Module *nm, Carry *c)
{
	ulong j;

	if(c->o+c->n > om->nprog || c->w+c->n > nm->nprog)	/* pctab has the end of the last */
		return 0;
	for(j = 0; j < c->n; j++)
		if(om->pctab[c->o+j+1]-om->pctab[c->o+j] != nm->pctab[c->w+j+1]-nm->pctab[c->w+j])
			return 0;
	return 1;
}

/* the Dis instruction of m that pc is in, or -1 */
static long
dispc(Module *m, Inst *pc)
{
	ulong lo, hi, k;

	if(!m->compiled){
		if(pc < m->prog || pc >= m->prog+m->nprog)
			return -1;
		return pc - m->prog;
	}
	if(m->pctab == nil || (uchar*)pc < codeat(m, 0) || (uchar*)pc >= (uchar*)m->prog+m->jitsize)
		return -1;
	lo = 0;
	hi = m->nprog;
	while(lo+1 < hi){
		k = (lo+hi)/2;
		if(codeat(m, k) <= (uchar*)pc)
			lo = k;
		else
			hi = k;
	}
	return lo;
}

static Inst*
newpc(Module *om, Module *nm, Inst *pc, Carry *c, int nc)
{
	long j;
	ulong k;
	int i;

	if(om->compiled != nm->compiled || (nm->compiled && nm->pctab == nil))
		return nil;
	j = dispc(om, pc);
	if(j < 0)
		return nil;
	k = j;
	for(i = 0; i < nc; i++)
		if(c[i].code == 'c' && k >= c[i].o && k < c[i].o+c[i].n)
			break;
	if(i == nc)
		return nil;
	if(!om->compiled)
		return nm->prog + c[i].w + (k-c[i].o);
	if(!samelayout(om, nm, &c[i]))
		return nil;
	return (Inst*)(codeat(nm, c[i].w + (k-c[i].o)) + ((uchar*)pc - codeat(om, k)));
}

static Type*
newtype(Module *nm, Type *t)
{
	Type *n;
	int i;

	for(i = 0; i < nm->ntype; i++){
		n = nm->type[i];
		if(n->size == t->size && n->np == t->np && memcmp(n->map, t->map, t->np) == 0 && (n->initialize != nil) == (t->initialize != nil))
			return n;
	}
	return nil;
}

/* where v, an address in the old data, is in the new; nil if that has none */
static uchar*
newaddr(uchar *v, uchar *mp, uchar *nmp, Carry *c, int nc)
{
	ulong o;
	int i;

	o = v - mp;
	for(i = 0; i < nc; i++)
		if((!c[i].code || c[i].code == 'k') && o >= c[i].o && o < c[i].o+c[i].n)
			return nmp + c[i].w + (o-c[i].o);
	return nil;
}

typedef struct Seg Seg;
struct Seg
{
	REG*	r;	/* and its registers, if it is the last call */
	int	top;	/* the instruction it is at is r's */
	Frame*	above;	/* or this frame's lr, which it called */
	Frame*	f;	/* its frames, from here */
	int	n;
	Modlink*	ml;
	Old*	v;
	int	stay;
	uchar**	ptr;	/* where what it waits to send is, or to receive goes, if in the old */
	int	sets;	/* what it waits for is put in the old data */
	int	broken;	/* of a Prog kept for the debugger, which runs no more */
	int	builtin;	/* above is a built-in's frame, the Prog waiting in it */
};

/* f's type: the first of a stack extension's is with the extension */
static Type**
frametype(REG *r, Frame *f)
{
	Stkext *sx;

	if(f->t != nil)
		return &f->t;
	for(sx = (Stkext*)r->EX; sx != nil; sx = (Stkext*)sx->reg.EX)
		if(sx->reg.tos.fr == f)
			return &sx->reg.TR;
	return nil;
}

static int
within(void *p, uchar *mp, Module *m)
{
	return mp != H && (uchar*)p >= mp && (uchar*)p < mp+m->type[0]->size;
}

/*
 * whether p is in m's code: a constant is in the instruction that has
 * it, interpreted, or by it, compiled, and an operand is its address
 */
static int
incode(void *p, Module *m)
{
	if(m->compiled)
		return (uchar*)p >= (uchar*)m->prog && (uchar*)p < (uchar*)m->prog+m->jitsize;
	return (uchar*)p >= (uchar*)m->prog && (uchar*)p < (uchar*)(m->prog+m->nprog);
}

/*
 * Whether the word at off in the frame of a call at pc may be an address
 * of the module's data, or of a constant in its code: whether its function
 * puts one there ('a' in the list).  A word of another is what was on the
 * stack before the call, which nothing clears and nothing reads, and may
 * look like one.  At REGRET it is what the function puts in the frames of
 * those it calls.
 */
static int
holds(Module *om, Inst *pc, ulong off, Carry *c, int nc)
{
	long j;
	int i;

	j = dispc(om, pc);
	if(j < 0)
		return 1;
	for(i = 0; i < nc; i++)
		if(c[i].code == 'a' && (ulong)j >= c[i].o && (ulong)j < c[i].o+c[i].n && c[i].w == off)
			return 1;
	return 0;
}

/*
 * A constant's address in the new module.  It is only read: where it is
 * with the constants after compiled code, any place there with the same
 * value is as good.
 */
static uchar*
newconst(Module *om, Module *nm, uchar *v, Carry *c, int nc)
{
	uchar *p, *e;
	ulong j;

	if(!om->compiled){
		j = (v - (uchar*)om->prog)/sizeof(Inst);
		p = (uchar*)newpc(om, nm, om->prog+j, c, nc);
		return p == nil ? nil : p + (v - (uchar*)(om->prog+j));
	}
	if(om->pctab == nil || nm->pctab == nil || !nm->compiled)
		return nil;
	if(v < codeat(om, om->nprog))
		return (uchar*)newpc(om, nm, (Inst*)v, c, nc);
	e = (uchar*)om->prog+om->jitsize;
	if((uintptr)v%sizeof(uvlong) != 0 || v+sizeof(uvlong) > e)
		return nil;
	p = codeat(nm, nm->nprog);
	p += -(uintptr)p & (sizeof(uvlong)-1);
	for(e = (uchar*)nm->prog+nm->jitsize; p+sizeof(uvlong) <= e; p += sizeof(uvlong))
		if(memcmp(p, v, sizeof(uvlong)) == 0)
			return p;
	return nil;
}

/* what an address of the old module's is in the new: nil if it has none */
static uchar*
newplace(void *v, Module *om, Module *nm, uchar *mp, uchar *nmp, Carry *c, int nc)
{
	if(within(v, mp, om))
		return newaddr(v, mp, nmp, c, nc);
	return newconst(om, nm, v, c, nc);
}

/*
 * whether s's frames can go on in the new; with nmp, they do
 */
static int
moveseg(Seg *s, Module *om, Module *nm, uchar *nmp, Carry *c, int nc)
{
	Frame *f, *up;
	Type **t, *ty;
	Inst *pc, *opc;
	uchar *mp, **w;
	int i, k, ret;

	mp = s->ml->MP;
	up = s->above;
	pc = up != nil ? up->lr : s->r->PC;
	if(up != nil && within(((void**)up)[REGRET], mp, om) && holds(om, pc, REGRET*IBY2WD, c, nc)){
		if(newaddr(((void**)up)[REGRET], mp, mp, c, nc) == nil)
			return 0;
		if(nmp != nil)
			((void**)up)[REGRET] = newaddr(((void**)up)[REGRET], mp, nmp, c, nc);
	}
	if(s->ptr != nil && (within(*s->ptr, mp, om) || incode(*s->ptr, om))){
		if(newplace(*s->ptr, om, nm, mp, mp, c, nc) == nil)
			return 0;
		if(nmp != nil)
			*s->ptr = newplace(*s->ptr, om, nm, mp, nmp, c, nc);
	}
	for(i = 0, f = s->f; i < s->n; i++, f = (Frame*)f->fp){
		opc = pc;
		pc = newpc(om, nm, pc, c, nc);
		if(pc == nil)
			return 0;
		t = frametype(s->r, f);
		if(t == nil || (ty = newtype(nm, *t)) == nil)
			return 0;
		w = (uchar**)f;
		for(k = NREG; k < (*t)->size/IBY2WD; k++)
			if(!isptr(*t, k*IBY2WD) && (within(w[k], mp, om) || incode(w[k], om))
			&& holds(om, opc, k*IBY2WD, c, nc)){
				if(newplace(w[k], om, nm, mp, mp, c, nc) == nil)
					return 0;
				if(nmp != nil)
					w[k] = newplace(w[k], om, nm, mp, nmp, c, nc);
			}
		ret = i+1 < s->n && within(w[REGRET], mp, om) && holds(om, f->lr, REGRET*IBY2WD, c, nc);
		if(ret && newaddr(w[REGRET], mp, mp, c, nc) == nil)
			return 0;
		if(nmp != nil){
			if(up != nil)
				up->lr = pc;
			else
				s->r->PC = pc;
			*t = ty;
			if(ret)
				w[REGRET] = newaddr(w[REGRET], mp, nmp, c, nc);
		}
		up = f;
		pc = f->lr;
	}
	return 1;
}

/*
 * whether what is left of s's calls, which finish in the old, may set a
 * variable: relink(1) says from where in the code it cannot
 */
static int
maysets(Seg *s, Module *om, Carry *c, int nc)
{
	Frame *f;
	Type **t;
	Inst *pc;
	uchar *mp, **w;
	long j;
	int i, k;

	if(s->sets)
		return 1;
	mp = s->ml->MP;
	pc = s->above != nil ? s->above->lr : s->r->PC;
	/* a result on its way to one */
	if(s->above != nil && within(((void**)s->above)[REGRET], mp, om) && holds(om, pc, REGRET*IBY2WD, c, nc))
		return 1;
	for(i = 0, f = s->f; i < s->n; i++, f = (Frame*)f->fp){
		j = dispc(om, pc);
		if(j < 0)
			return 1;
		for(k = 0; k < nc; k++)
			if(c[k].code == 's' && (ulong)j >= c[k].o && (ulong)j < c[k].o+c[k].n)
				break;
		if(k == nc)
			return 1;
		t = frametype(s->r, f);
		if(t == nil)
			return 1;
		/* an address of one */
		w = (uchar**)f;
		for(k = NREG; k < (*t)->size/IBY2WD; k++)
			if(!isptr(*t, k*IBY2WD) && within(w[k], mp, om) && holds(om, pc, k*IBY2WD, c, nc))
				return 1;
		if(i+1 < s->n && within(w[REGRET], mp, om) && holds(om, f->lr, REGRET*IBY2WD, c, nc))
			return 1;
		pc = f->lr;
	}
	return 0;
}

/* the calls into om there are; their number, and what there is room for in s */
static int
segs(Module *om, Seg *s, int max, Carry *c, int nc)
{
	Prog *p;
	REG *r;
	Frame *f, *up;
	Modlink *ml;
	int i, n, in, bi;
	Seg *cs;
	Type **ft;

	n = 0;
	for(i = 0; (p = progn(i)) != nil; i++){
		r = p == currun() ? &R : &p->reg;
		ml = r->M;
		up = nil;
		cs = nil;
		in = 0;
		bi = ml->prog == nil;
		for(f = (Frame*)r->FP; f != nil; f = (Frame*)f->fp){
			/*
			 * compiled code of some machines calls a built-in with R.M
			 * still the caller's: its frame is on top, and is not ours
			 */
			if(up == nil && ml->m == om && om->compiled && f->mr == nil
			&& (ft = frametype(r, f)) != nil && !oldtype(om, *ft)){
				up = f;
				bi = 1;
				continue;
			}
			if(ml->m == om){
				if(!in){
					in = 1;
					if(n < max){
						cs = &s[n];
						memset(cs, 0, sizeof *cs);
						cs->r = r;
						cs->top = up == nil;
						cs->broken = p->state == Pbroken;
						cs->builtin = up != nil && bi && r->FP == (uchar*)up;
						cs->above = up;
						cs->f = f;
						cs->ml = ml;
						/* in an instruction of it that let the VM go: compiled, by that code */
						if(up == nil && p->state == Prelease)
							cs->stay = 1;
						if(cs->builtin && om->compiled && !Retbylr)
							cs->stay = 1;
						/* or sends what is there: c <-= 1's is in the code */
						if(p->ptr != nil && (within(p->ptr, ml->MP, om) || incode(p->ptr, om))){
							if(up == nil && (p->state == Psend || p->state == Precv))
								cs->ptr = (uchar**)&p->ptr;
							else
								cs->stay = 1;
						}
						/* an alt whose table, or where it says which, is in the data */
						if(up == nil && p->state == Palt && (within(r->s, ml->MP, om) || within(r->d, ml->MP, om)))
							cs->stay = cs->sets = 1;
						if(p->ptr != nil && p->state != Psend && within(p->ptr, ml->MP, om))
							cs->sets = 1;
						/*
						 * a built-in's result goes to the data: its C may have
						 * the address in hand already, and stores there with
						 * the VM let go (Sys_read), wherever ret says by then
						 */
						if(cs->builtin && within(((void**)up)[REGRET], ml->MP, om)
						&& holds(om, up->lr, REGRET*IBY2WD, c, nc))
							cs->stay = 1;
					}
					n++;
				}
				if(cs != nil)
					cs->n++;
			}
			bi = ml->prog == nil;	/* f's own module, f being the one above from here */
			if(f->mr != nil){
				ml = f->mr;
				cs = nil;
				in = 0;
			}
			up = f;
		}
	}
	return n;
}

/*
 * nm's data as its file has it (newmp), but whole at every step: what is
 * not yet counted is H, so that one given up part way (arraycpy raises
 * with the heap full) can be destroyed.
 */
static void
startmp(uchar *dst, uchar *src, Type *t)
{
	void *v, **d;
	ulong o;

	memmove(dst, src, t->size);
	for(o = 0; o+IBY2WD <= t->size; o += IBY2WD)
		if(isptr(t, o))
			*(void**)(dst+o) = H;
	for(o = 0; o+IBY2WD <= t->size; o += IBY2WD){
		if(!isptr(t, o) || (v = *(void**)(src+o)) == H)
			continue;
		d = (void**)(dst+o);
		if(D2H(v)->t == &Tarray)
			*d = arraycpy(v);
		else{
			D2H(v)->ref++;
			Setmark(D2H(v));
			*d = v;
		}
	}
}

/* whether h was linked by a list of om's that nm has another of */
static int
byold(Modlink *h, Module *om, Module *nm)
{
	return h->by == om->id && !sameimports(om->ldt[h->list], nm->ldt[h->list]);
}

/*
 * Handles by a list that changed: each reference to one must be a
 * variable's of the module, where it is linked again, or a call's under
 * way in what it is a handle of, which only returns by it.
 */
static char*
handles(Old *v, int n, Module *om, Module *nm)
{
	Prog *p;
	REG *r;
	Frame *f;
	Heap *h;
	Modlink *ml, **held;
	Bhdr *bp, *base, *limit;
	uchar *mp;
	char *e;
	int *nref;
	int i, j, k, nh, pass;
	ulong o;

	held = nil;
	nref = nil;
	nh = 0;
	for(pass = 0; pass < 2; pass++){
		nh = 0;
		bp = poolchain(heapmem);
		base = bp;
		limit = bp != nil ? B2LIMIT(bp) : nil;
		while(bp != nil){
			if(bp->magic == MAGIC_A){
				h = B2D(bp);
				if(h->t == &Tmodlink && !gcdead(H2D(void*, h)) && byold(H2D(Modlink*, h), om, nm)){
					if(held != nil)
						held[nh] = H2D(Modlink*, h);
					nh++;
				}
			}
			bp = B2NB(bp);
			if(bp >= limit){
				base = base->clink;
				if(base == nil)
					break;
				bp = base;
				limit = B2LIMIT(base);
			}
		}
		if(nh == 0 || pass)
			break;
		held = malloc(nh*(sizeof(held[0])+sizeof(nref[0])));
		if(held == nil)
			return "no memory";
		nref = (int*)(held+nh);
		memset(nref, 0, nh*sizeof(nref[0]));
	}
	if(nh == 0)
		return nil;

#define	COUNT(m)	for(k = 0; k < nh; k++) if(held[k] == (Modlink*)(m)) nref[k]++
	for(i = 0; i < n; i++){
		mp = v[i].mp;
		for(j = 0; j < i && v[j].mp != mp; j++)
			;
		if(j < i || mp == H)
			continue;
		for(o = 0; o+IBY2WD <= om->type[0]->size; o += IBY2WD)
			if(isptr(om->type[0], o) && *(void**)(mp+o) != H){
				COUNT(*(void**)(mp+o));
			}
	}
	for(i = 0; (p = progn(i)) != nil; i++){
		r = p == currun() ? &R : &p->reg;
		COUNT(r->M);
		for(f = (Frame*)r->FP; f != nil; f = (Frame*)f->fp)
			if(f->mr != nil){
				COUNT(f->mr);
			}
	}
	COUNT(retpending);
#undef COUNT
	e = nil;
	for(k = 0; k < nh; k++){
		ml = held[k];
		if(ml->m == om || D2H(ml)->ref > nref[k])
			e = "a module it has loaded, and now calls by another list, is held elsewhere than in a variable of its own";
	}
	free(held);
	return e;
}

/* the handles of om's that go on, in variables and not, are nm's from here */
static void
relist(Module *om, Module *nm)
{
	Heap *h;
	Modlink *ml;
	Bhdr *bp, *base, *limit;

	bp = poolchain(heapmem);
	base = bp;
	limit = bp != nil ? B2LIMIT(bp) : nil;
	while(bp != nil){
		if(bp->magic == MAGIC_A){
			h = B2D(bp);
			if(h->t == &Tmodlink){
				ml = H2D(Modlink*, h);
				if(ml->by == om->id && !byold(ml, om, nm))
					ml->by = nm->id;
			}
		}
		bp = B2NB(bp);
		if(bp >= limit){
			base = base->clink;
			if(base == nil)
				break;
			bp = base;
			limit = B2LIMIT(base);
		}
	}
}

/* what relink1 has made, nothing being changed yet */
static void
unmade(Relinking *k)
{
	Old *v;
	int i;

	v = k->old;
	for(i = 0; v != nil && i < k->nold; i++){
		destroy(v[i].copy);
		destroy(v[i].nmp);
	}
	free(v);
	free(k->seg);
	k->old = nil;
	k->seg = nil;
	k->nold = 0;
}

/*
 * relink raised, with the heap full: what it had is given back
 */
void
relinkfail(Relinking *k)
{
	unmade(k);
	if(k->om != nil)
		unload(k->om);
	if(k->nm != nil)
		unload(k->nm);
	free(k->carry);
	memset(k, 0, sizeof *k);
}

static char*
relink1(Relinking *mk, Module *om, Module *nm, Carry *c, int nc, int *nrel, int *nact)
{
	Prog *p;
	REG *r;
	Seg *sg;
	Heap *h;
	Link *a, *b;
	Old *v;
	Bhdr *bp, *base, *limit;
	Modlink *ml;
	Type *t, **ft;
	char *e;
	int i, j, k, n, max, ns, lists;

	*nrel = *nact = 0;
	if(om->ext == nil || nm->ext == nil || om->prog == nil || nm->prog == nil)
		return "not a module of a file";
	for(a = om->ext, b = nm->ext; a->name != nil && b->name != nil; a++, b++)
		if(strcmp(a->name, b->name) != 0 || a->sig != b->sig
		|| a->dig == nil || b->dig == nil || memcmp(a->dig, b->dig, SIGDLEN) != 0)
			break;
	if(a->name != nil || b->name != nil)
		return "its interface is another";
	for(i = 0; om->ldt != nil && om->ldt[i] != nil; i++)
		if(nm->ldt == nil || nm->ldt[i] == nil)
			break;
	if((om->ldt != nil && om->ldt[i] != nil) || (nm->ldt != nil && nm->ldt[i] != nil))
		return "it loads other modules";
	lists = 0;	/* of what it calls, that are others now */
	for(i = 0; om->ldt != nil && om->ldt[i] != nil; i++)
		if(!sameimports(om->ldt[i], nm->ldt[i]))
			lists++;
	for(i = 0; i < nc; i++){
		if(c[i].code == 's' || c[i].code == 'a'){
			if(c[i].o+c[i].n > om->nprog)
				return "bad list of functions";
			continue;
		}
		if(c[i].code == 'k'){
			if(c[i].o+c[i].n > om->type[0]->size || c[i].w+c[i].n > nm->type[0]->size)
				return "bad list of constants";
			continue;
		}
		if(c[i].code){
			if(c[i].o+c[i].n > om->nprog || c[i].w+c[i].n > nm->nprog)
				return "bad list of functions";
			continue;
		}
		if(om->ntype == 0 || nm->ntype == 0
		|| c[i].o+c[i].n > om->type[0]->size || c[i].w+c[i].n > nm->type[0]->size
		|| (c[i].n >= IBY2WD && (c[i].o%IBY2WD || c[i].w%IBY2WD || c[i].n%IBY2WD)))
			return "bad list of variables";
		for(j = 0; j < c[i].n; j++)
			if(isptr(om->type[0], c[i].o+j) != isptr(nm->type[0], c[i].w+j)
			|| (c[i].n < IBY2WD && isptr(om->type[0], c[i].o+j)))
				return "bad list of variables";
	}

	/*
	 * Something is part way through being destroyed, by a Prog that has
	 * let the VM go to close a file (or draw): what it has reached is in
	 * the heap with no reference left, its own to free, and would be
	 * taken here for a Modlink or data in use.  The collector waits for
	 * it too (rungc1).
	 */
	if(!gcruns())
		return "busy";

	for(i = 0; (p = progn(i)) != nil; i++){
		r = p == currun() ? &R : &p->reg;
		t = uncalled(r);
		if(t != nil && oldtype(om, t))
			return "busy";
		/*
		 * One in the middle of an instruction of the module's that
		 * lets the VM go, a load above all, cannot be moved, and what
		 * it does next it would do to the old data: an init stopped at
		 * its first load left the new with nothing set, for good.
		 */
		if(p != currun() && p->state == Prelease && r->M->m == om && r->FP != nil
		&& (ft = frametype(r, (Frame*)r->FP)) != nil && oldtype(om, *ft))
			return "busy";
	}

	/*
	 * The calls under way, before the heap is gone through: these are
	 * asked again and again until they are over.
	 */
	ns = segs(om, nil, 0, c, nc);
	sg = mallocz((ns+1)*sizeof(Seg), 1);
	mk->seg = sg;
	if(sg == nil)
		return "no memory";
	segs(om, sg, ns, c, nc);
	for(i = 0; i < ns; i++){
		if(!sg[i].stay && moveseg(&sg[i], om, nm, nil, c, nc))
			continue;
		sg[i].stay = 1;
		if(sg[i].broken)
			continue;
		/* and one may have a handle, or make one, and leave it where the new will find it */
		if(lists || maysets(&sg[i], om, c, nc)){
			unmade(mk);
			return lists ? "busy: a call that is in the old version may still pass on a module it has loaded" :
				"busy: a call that is in the old version may still set its variables";
		}
	}

	/* its Modlinks */
	max = om->ref+1;
	v = mallocz(max*sizeof(Old), 1);
	if(v == nil){
		unmade(mk);
		return "no memory";
	}
	n = 0;
	bp = poolchain(heapmem);
	base = bp;
	limit = bp != nil ? B2LIMIT(bp) : nil;
	while(bp != nil){
		if(bp->magic == MAGIC_A){
			h = B2D(bp);
			/*
			 * One that is garbage, not yet swept, may have had its
			 * data freed before it (gcdead, gc.c): a module that has
			 * loaded $self is a cycle, which only the sweep frees.
			 * Nothing calls by it, and it goes with the old module.
			 */
			if(h->t == &Tmodlink && !gcdead(H2D(void*, h)) && H2D(Modlink*, h)->m == om && n < max)
				v[n++].ml = H2D(Modlink*, h);
		}
		bp = B2NB(bp);
		if(bp >= limit){
			base = base->clink;
			if(base == nil)
				break;
			bp = base;
			limit = B2LIMIT(base);
		}
	}

	/* what is to be made is, before anything is changed */
	for(i = 0; i < n; i++){
		v[i].copy = H;
		v[i].nmp = H;
		v[i].mp = v[i].ml->MP;
	}
	mk->old = v;
	mk->nold = n;
	e = nil;
	for(i = 0; i < n && e == nil; i++){
		for(j = 0; j < v[i].ml->nlinks; j++){
			for(a = om->ext; a->name != nil; a++)
				if(a->u.pc == v[i].ml->links[j].u.pc)
					break;
			if(a->name == nil)
				e = "a link to none of its functions";
		}
	}
	if(e == nil && lists)
		e = handles(v, n, om, nm);
	for(i = 0; i < ns && e == nil; i++){
		for(k = 0; k < n && v[k].ml != sg[i].ml; k++)
			;
		sg[i].v = &v[k];
		if(k == n)
			e = "a call by a link that is not there";
		else if(sg[i].stay)
			v[k].nact++;
	}
	for(i = 0; i < n && e == nil; i++){
		if(retpending == v[i].ml)
			v[i].nact++;
		if(v[i].nact > 0){
			h = nheapok(sizeof(Modlink)+(v[i].ml->nlinks-1)*sizeof(Modl));
			if(h == nil){
				e = "no memory";
				break;
			}
			h->t = &Tmodlink;
			Tmodlink.ref++;
			v[i].copy = H2D(Modlink*, h);
			memmove(v[i].copy, v[i].ml, sizeof(Modlink)+(v[i].ml->nlinks-1)*sizeof(Modl));
			om->ref++;
			/*
			 * Marked too: the copy is new, so the collector takes it
			 * as looked at, and the Modlink that led to the old data
			 * will not when it comes to it.
			 */
			if(v[i].mp != H){
				D2H(v[i].mp)->ref++;
				Setmark(D2H(v[i].mp));
			}
		}
		for(j = 0; j < i; j++)
			if(v[j].mp == v[i].mp && v[i].mp != H)
				break;
		if(j < i){	/* one data to several links: $self */
			v[i].nmp = v[j].nmp;
			if(v[i].nmp != H)
				D2H(v[i].nmp)->ref++;
		}else if(nm->origmp != H && nm->ntype > 0 && v[i].mp != H){
			h = nheapok(nm->type[0]->size);
			if(h == nil){
				e = "no memory";
				break;
			}
			h->t = nm->type[0];
			h->t->ref++;
			v[i].nmp = H2D(uchar*, h);
			startmp(v[i].nmp, nm->origmp, h->t);	/* may raise: heap full */
			e = carryover(om, nm, v[i].mp, v[i].nmp, c, nc);
		}
	}
	if(e != nil){
		unmade(mk);
		return e;
	}
	mk->old = nil;
	mk->seg = nil;

	for(i = 0; i < ns; i++){
		if(!sg[i].stay){
			moveseg(&sg[i], om, nm, sg[i].v->nmp, c, nc);
			/* a built-in it waits in leaves MP the caller's, and interpreted, PC */
			if(sg[i].builtin){
				sg[i].r->MP = sg[i].v->nmp;
				sg[i].r->PC = sg[i].above->lr;
			}
			continue;
		}
		if(sg[i].top || sg[i].above->mr == nil)
			sg[i].r->M = sg[i].v->copy;
		else
			sg[i].above->mr = sg[i].v->copy;
	}
	/*
	 * A built-in called from compiled code goes back by the old text's
	 * own macro (comp's macmcal) before it takes the lr: the old text
	 * is kept, for as long as the system runs.
	 */
	for(i = 0; i < ns && om->compiled; i++)
		if(!sg[i].stay && sg[i].builtin){
			om->ref++;
			break;
		}
	/* what it has loaded is now the new one's, by the same list */
	relist(om, nm);
	/* the registers of whoever runs or will: its data */
	for(i = 0; (p = progn(i)) != nil; i++){
		r = p == currun() ? &R : &p->reg;
		for(k = 0; k < n; k++)
			if(r->M == v[k].ml)
				r->MP = v[k].nmp;
	}
	for(i = 0; i < n; i++){
		ml = v[i].ml;
		if(retpending == ml)
			retpending = v[i].copy;
		if(v[i].nact > 0){
			D2H(ml)->ref -= v[i].nact;
			D2H(v[i].copy)->ref += v[i].nact-1;
			Setmark(D2H(v[i].copy));
			*nact += v[i].nact;
		}
		for(j = 0; j < ml->nlinks; j++){
			for(a = om->ext, b = nm->ext; a->u.pc != ml->links[j].u.pc; a++)
				b++;
			ml->links[j].u = b->u;
			ml->links[j].frame = b->frame;
		}
		ml->m = nm;
		nm->ref++;
		ml->prog = nm->prog;
		ml->type = nm->type;
		ml->compiled = nm->compiled;
		ml->MP = v[i].nmp;
		if(ml->MP != H)
			Setmark(D2H(ml->MP));
	}
	*nrel = n;
	for(i = 0; i < ns; i++)
		if(sg[i].stay && sg[i].broken)
			(*nact)--;
	/* whoever held a Modlink only by a frame no longer has it */
	for(i = 0; i < n; i++){
		if(D2H(v[i].ml)->ref == 0){
			D2H(v[i].ml)->ref = 1;
			destroy(v[i].ml);
		}
	}
	for(i = 0; i < n; i++){
		destroy(v[i].mp);
		unload(om);
	}
	free(v);
	free(sg);
	return nil;
}

static int
hexhash(char *s, uchar *h)
{
	int i, c, v;

	if(strlen(s) != 2*SHA384dlen)
		return -1;
	for(i = 0; i < 2*SHA384dlen; i++){
		c = s[i];
		if(c >= '0' && c <= '9')
			v = c-'0';
		else if(c >= 'a' && c <= 'f')
			v = c-'a'+10;
		else
			return -1;
		if(i & 1)
			h[i/2] |= v;
		else
			h[i/2] = v<<4;
	}
	return 0;
}

/*
 * A request, as written to the control file:
 *	path oldhash newhash
 * With a fourth word, loaded, and nothing more, it is only asked whether
 * anything has the old one loaded.
 *	v old new n		a variable: n bytes at old in the old data, at new in the new
 *	c old new n		a function: n instructions from old, the same from new
 *	s old 0 n		n instructions of the old: from any of them what is left of
 *				the call sets no variable
 *	k old new n		a constant in the data, whose address may be held
 *	a old off n		n instructions of the old, a function: it may put an address of a
 *				variable or a constant at off in its frame
 * The VM is held by the caller.  nil, or why not; said is what was done.
 * It may raise, with the heap full: k, zero to begin with, has what is
 * then to be given back (relinkfail).
 */
char*
relink(Relinking *k, char *b, char *said, int nsaid)
{
	char *f[5], *l, *next, *e;
	uchar oh[SHA384dlen], nh[SHA384dlen];
	Carry *c;
	Module *nm, *m, *mm;
	int nc, max, nrel, nact, r, a, nmods, nother;

	next = strchr(b, '\n');
	if(next != nil)
		*next++ = 0;
	nc = tokenize(b, f, 5);
	if(nc < 3 || nc > 4 || hexhash(f[1], oh) < 0 || hexhash(f[2], nh) < 0
	|| (nc == 4 && strcmp(f[3], "loaded") != 0))
		return "relink: path oldhash newhash";
	if(nc == 4){
		nmods = nother = 0;
		for(m = modules; m != nil; m = m->link){
			if(m->path == nil || m->prog == nil || memcmp(m->hash, nh, SHA384dlen) == 0)
				continue;
			if(memcmp(m->hash, oh, SHA384dlen) == 0)
				nmods++;
			else if(strcmp(m->path, f[0]) == 0)
				nother++;
		}
		snprint(said, nsaid, "%s: loaded %d; of another version %d\n", f[0], nmods, nother);
		return nil;
	}
	max = 1;
	for(l = next; l != nil && *l != 0; l = strchr(l+1, '\n'))
		max++;
	c = malloc(max*sizeof(Carry));
	if(c == nil)
		return exNomem;
	k->carry = c;
	nc = 0;
	for(l = next; l != nil && *l != 0; l = next){
		next = strchr(l, '\n');
		if(next != nil)
			*next++ = 0;
		if(tokenize(l, f+1, 4) != 4 || (f[1][0] != 'v' && f[1][0] != 'c' && f[1][0] != 's' && f[1][0] != 'a' && f[1][0] != 'k') || f[1][1] != 0){
			relinkfail(k);
			return "relink: bad list";
		}
		c[nc].code = f[1][0] == 'v' ? 0 : f[1][0];
		c[nc].o = strtoul(f[2], 0, 10);
		c[nc].w = strtoul(f[3], 0, 10);
		c[nc].n = strtoul(f[4], 0, 10);
		if(c[nc].o > 1<<30 || c[nc].w > 1<<30 || c[nc].n > 1<<30){
			relinkfail(k);
			return "relink: bad list";
		}
		nc++;
	}
	nm = readmod(f[0], lookmod(f[0]), 1);
	/*
	 * A file replaced twice in a second can have the times and place of
	 * the one before, and be taken for it (readmod): read it.
	 */
	if(nm != nil && memcmp(nm->hash, nh, SHA384dlen) != 0){
		unload(nm);
		nm = readmod(f[0], nil, 1);
	}
	if(nm == nil){
		relinkfail(k);
		return "relink: cannot load the new module";
	}
	k->nm = nm;
	nrel = nact = nmods = nother = 0;
	e = nil;
	if(memcmp(nm->hash, nh, SHA384dlen) != 0)
		e = "the file is not the new module the list was made for";
	for(m = modules; m != nil && e == nil; m = mm){
		mm = m->link;
		if(m == nm || m->path == nil || m->prog == nil)
			continue;
		/* the same file, by whatever name a program loaded it */
		if(memcmp(m->hash, oh, SHA384dlen) != 0){
			if(strcmp(m->path, f[0]) == 0 && memcmp(m->hash, nh, SHA384dlen) != 0)
				nother++;
			continue;
		}
		m->ref++;
		k->om = m;
		e = relink1(k, m, nm, c, nc, &r, &a);
		nrel += r;
		nact += a;
		nmods++;
		mm = m->link;
		k->om = nil;
		unload(m);
	}
	relinkfail(k);	/* the list, and nm */
	snprint(said, nsaid, "%s: replaced %d, by %d links; calls left in the old %d; of another version %d%s%s\n",
		f[0], nmods, nrel, nact, nother, e? ": ": "", e? e: "");
	return e;
}
