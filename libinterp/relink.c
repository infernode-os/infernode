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
 * Nothing is changed unless all can be; "busy" is when a call into the
 * module is half made, its frame there and the call not, or is part way
 * through an instruction that lets the VM go (a load), or something is
 * part way through being destroyed; each is over in a moment.  The VM is held throughout.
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

/* which of m's import lists ml was linked by, or -1 */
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
				n = whichldt(om, ml);
				if(n < 0)
					return "a module it has loaded is by none of its lists";
				if(!sameimports(om->ldt[n], nm->ldt[n])){
					ml->m->ref++;
					ml = linkmod(ml->m, nm->ldt[n], 0);	/* may raise: heap full */
					if(ml == H)
						return "a module it has loaded has not what the new one calls";
					ml->MP = ((Modlink*)v)->MP;
					if(ml->MP != H){
						D2H(ml->MP)->ref++;
						Setmark(D2H(ml->MP));
					}
					v = ml;
				}else
					D2H(v)->ref++;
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

	if(c->o+c->n >= om->nprog || c->w+c->n >= nm->nprog)
		return 0;
	for(j = 0; j < c->n; j++)
		if(om->pctab[c->o+j+1]-om->pctab[c->o+j] != nm->pctab[c->w+j+1]-nm->pctab[c->w+j])
			return 0;
	return 1;
}

static Inst*
newpc(Module *om, Module *nm, Inst *pc, Carry *c, int nc)
{
	ulong lo, hi, k;
	int i;

	if(om->compiled != nm->compiled)
		return nil;
	if(om->compiled){
		if(om->pctab == nil || nm->pctab == nil || (uchar*)pc < codeat(om, 0) || (uchar*)pc >= (uchar*)om->prog+om->jitsize)
			return nil;
		lo = 0;
		hi = om->nprog;
		while(lo+1 < hi){
			k = (lo+hi)/2;
			if(codeat(om, k) <= (uchar*)pc)
				lo = k;
			else
				hi = k;
		}
		k = lo;
	}else{
		if(pc < om->prog || pc >= om->prog+om->nprog)
			return nil;
		k = pc - om->prog;
	}
	for(i = 0; i < nc; i++)
		if(c[i].code && k >= c[i].o && k < c[i].o+c[i].n)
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
		if(!c[i].code && o >= c[i].o && o < c[i].o+c[i].n)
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
	Old*	v;
	int	stay;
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
 * whether s's frames can go on in the new; with nmp, they do
 */
static int
moveseg(Seg *s, Module *om, Module *nm, uchar *nmp, Carry *c, int nc)
{
	Frame *f, *up;
	Type **t, *ty;
	Inst *pc;
	uchar *mp, **w;
	int i, k;

	mp = s->v->mp;
	up = s->above;
	pc = up != nil ? up->lr : s->r->PC;
	if(up != nil && within(((void**)up)[REGRET], mp, om)){
		if(newaddr(((void**)up)[REGRET], mp, mp, c, nc) == nil)
			return 0;
		if(nmp != nil)
			((void**)up)[REGRET] = newaddr(((void**)up)[REGRET], mp, nmp, c, nc);
	}
	for(i = 0, f = s->f; i < s->n; i++, f = (Frame*)f->fp){
		pc = newpc(om, nm, pc, c, nc);
		if(pc == nil)
			return 0;
		t = frametype(s->r, f);
		if(t == nil || (ty = newtype(nm, *t)) == nil)
			return 0;
		w = (uchar**)f;
		for(k = NREG; k < (*t)->size/IBY2WD; k++)
			if(!isptr(*t, k*IBY2WD) && (within(w[k], mp, om) || incode(w[k], om)))
				return 0;
		if(i+1 < s->n && within(w[REGRET], mp, om) && newaddr(w[REGRET], mp, mp, c, nc) == nil)
			return 0;
		if(nmp != nil){
			if(up != nil)
				up->lr = pc;
			else
				s->r->PC = pc;
			*t = ty;
			if(i+1 < s->n && within(w[REGRET], mp, om))
				w[REGRET] = newaddr(w[REGRET], mp, nmp, c, nc);
		}
		up = f;
		pc = f->lr;
	}
	return 1;
}

/* the calls into om there are; their number, and what there is room for in s */
static int
segs(Module *om, Old *v, int nv, Seg *s, int max)
{
	Prog *p;
	REG *r;
	Frame *f, *up;
	Modlink *ml;
	int i, k, n, in, bi;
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
						for(k = 0; k < nv && v[k].ml != ml; k++)
							;
						cs->v = &v[k];
						/* it waits for something to be put where p->ptr says */
						/* in an instruction of it that let the VM go: compiled, by that code */
						if(up == nil && p->state == Prelease)
							cs->stay = 1;
						if(cs->builtin && om->compiled && !Retbylr)
							cs->stay = 1;
						/* or sends what is there: c <-= 1's is in the code */
						if(p->ptr != nil && (within(p->ptr, ml->MP, om) || incode(p->ptr, om)))
							cs->stay = 1;
						/*
						 * a built-in's result goes to the data: its C may have
						 * the address in hand already, and stores there with
						 * the VM let go (Sys_read), wherever ret says by then
						 */
						if(cs->builtin && within(((void**)up)[REGRET], ml->MP, om))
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
	int i, j, k, n, max, ns;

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
	for(i = 0; i < nc; i++){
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

	/* its Modlinks */
	max = om->ref+1;
	v = mallocz(max*sizeof(Old), 1);
	if(v == nil)
		return "no memory";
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
	ns = segs(om, v, n, nil, 0);
	sg = mallocz((ns+1)*sizeof(Seg), 1);
	mk->seg = sg;
	if(sg == nil)
		e = "no memory";
	else
		segs(om, v, n, sg, ns);
	for(i = 0; i < ns && e == nil; i++){
		if(sg[i].v >= v+n)
			e = "a call by a link that is not there";
		else if(sg[i].stay || !moveseg(&sg[i], om, nm, nil, c, nc)){
			sg[i].stay = 1;
			sg[i].v->nact++;
		}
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
		if(tokenize(l, f+1, 4) != 4 || (f[1][0] != 'v' && f[1][0] != 'c') || f[1][1] != 0){
			relinkfail(k);
			return "relink: bad list";
		}
		c[nc].code = f[1][0] == 'c';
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
