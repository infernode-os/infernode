#include "lib9.h"
#include "isa.h"
#include "interp.h"
#include "pool.h"
#include "raise.h"
#include "kernel.h"
#include "mp.h"
#include "libsec.h"

/*
 * A module replaced under the programs that have it loaded.  The rules,
 * and why they are these, are in docs/RELINK.md.
 *
 * A program calls another module through its Modlink, and whatever
 * reads one reads it afresh at each call: the interpreter's OP(mcall),
 * and compiled code.  So the Modlinks of the old module are made ones
 * of the new, where they are, and each program's next call is into the
 * new one.
 *
 * A call under way goes on in the new if its function is the same in
 * both ('c' in the list).  If all do, the variables are copied to the
 * new one's own data.  Otherwise the two have one data (shared): the
 * new is loaded with its variables where the old has them, and the rest
 * of its data after the end (Places), and the calls in functions that
 * changed go on in the old version loaded again (br), in which a call of
 * a function both have is a call of the new, by a Modlink kept in the
 * data (slot).
 *
 * A module that the replaced one has loaded (a handle) is called by its
 * place in a list of what is called of it, and the new version's list
 * may be another: the two are made one (Union), the old's order first,
 * and the new one's calls changed to go by that.  A handle too short for
 * it is replaced by a longer wherever there is a reference to it.  That
 * all of those were found is known by its count.
 *
 * Nothing is changed unless all can be; "busy" is for what is over in a
 * moment.  The VM is held from when the calls are looked at to the end.
 *
 * The list is made for one old file and one new, and says so by their
 * hashes: what is replaced is every module loaded from that old file,
 * by whatever name.  Offsets in it are the files'.
 */

/*
 * Whether compiled code comes back from a built-in by the frame's lr
 * (comp-*.c's macmcal): where it does not, a program waiting in one has
 * to come back first.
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
	Modlink*	copy;	/* of the old version: for the calls that finish there */
	Modl*	links;		/* what ml's are to be */
	uchar*	mp;		/* its data now */
	uchar*	nmp;		/* and to be */
	Modlink*	self;	/* what br calls the new by, in nmp */
	Modlink*	start;	/* the copy of the new that relinked was called in for it, or nil */
	int	first;		/* of those with this data */
	int	gone;		/* what a version before calls by has not all it has: that stays with the old one (and 2, makes what is to be longer) */
};

typedef struct Seg Seg;
struct Seg	/* calls under way in the old, one called by the next */
{
	Prog*	p;
	REG*	r;
	Frame*	above;		/* the frame whose lr is in the first; nil if r's PC is */
	Frame*	f;
	int	n;
	Modlink*	ml;
	Old*	v;
	int	stay;		/* it cannot be moved now */
	int	builtin;	/* above is a built-in's frame, the Prog waiting in it */
};

typedef struct Union Union;
struct Union
{
	int	old;		/* the old version's list, or -1 */
	Import*	l;		/* the two together */
	int	n;
	int*	at;		/* where each of the new one's is in l */
	int	grown;		/* l has what the old's has not */
	int	same;		/* l is the new one's as it was */
	int	ny;		/* how many that has */
	int	refs;		/* a handle by it is in references to functions, or a variable, and nothing else */
	ulong	id;
};

typedef struct Turn Turn;
struct Turn	/* a handle in references relinked made, by the file's list, and by un[x] */
{
	Modlink*	from;
	Modlink*	to;
	int	x;
};

typedef struct Grow Grow;
struct Grow
{
	Modlink*	from;	/* (or any Heap's) */
	Modlink*	to;
	int	nref;
	ulong	end;		/* how much of an adt it was */
	int	w;		/* and its type, in the new */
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

/* the type of the frame made and not yet called, if there is one (as destroystack finds it), and the frame */
static Type**
uncalled(REG *r, Frame **fp)
{
	Stkext *sx;
	Frame *f;
	Type *t;

	sx = (Stkext*)r->EX;
	if(sx == nil || r->FP == nil)
		return nil;
	if((uintptr)r->FP < (uintptr)r->EX || (uintptr)r->FP >= (uintptr)r->TS){
		*fp = sx->reg.tos.fr;
		return &sx->reg.TR;
	}
	f = (Frame*)r->FP;
	t = f->t;
	if(t == nil)
		t = sx->reg.TR;
	if(r->FP + t->size < r->SP){
		*fp = (Frame*)(r->FP + t->size);
		return &(*fp)->t;
	}
	return nil;
}

static int
isptr(Type *t, ulong o)
{
	return o/IBY2WD/8 < t->np && t->map[o/IBY2WD/8] & (0x80>>(o/IBY2WD%8));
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

/* the size of data, which grows as it comes to be for more than one version */
static int
within(void *p, uchar *mp)
{
	return mp != H && (uchar*)p >= mp && (uchar*)p < mp+D2H(mp)->t->size;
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

/*
 * Whether the word at off in the frame of a call at pc may be an address
 * of the module's data, or of a constant in its code: whether its function
 * puts one there ('a' in the list).  A word of another is what was on the
 * stack before the call, which nothing clears and nothing reads, and may
 * look like one.  At REGRET it is what the function puts in the frames of
 * those it calls.
 */
static int
holds(Module *m, Inst *pc, ulong off, Carry *c, int nc)
{
	long j;
	int i;

	j = dispc(m, pc);
	if(j < 0)
		return 1;
	for(i = 0; i < nc; i++)
		if(c[i].code == 'a' && (ulong)j >= c[i].o && (ulong)j < c[i].o+c[i].n && c[i].w == off)
			return 1;
	return 0;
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

/* where what m's file has at o of its data is */
static ulong
placeof(Places *pl, ulong o)
{
	int i;

	if(pl == nil)
		return o;
	for(i = 0; i < pl->n; i++)
		if(o >= pl->p[i].o && o < pl->p[i].o+pl->p[i].n)
			return pl->p[i].w + (o-pl->p[i].o);
	return pl->base+o;
}

/* whether that is a place of its own, a variable's another version has too */
static int
isplaced(Places *pl, ulong o)
{
	int i;

	for(i = 0; i < pl->n; i++)
		if(o >= pl->p[i].o && o < pl->p[i].o+pl->p[i].n)
			return 1;
	return 0;
}

/* the type of number n in the file: fitted, a module's first is another's (fit) */
static Type*
filetype(Module *m, ulong n)
{
	if(n == 0 && m->places != nil)
		return m->type[m->ntype-1];
	return m->type[n];
}

/* m's type that is t of another load of the same file, or nil */
static Type*
sametype(Module *m, Module *from, Type *t)
{
	int i;

	for(i = m->places != nil || from->places != nil; i < from->ntype; i++)
		if(from->type[i] == t)
			return i < m->ntype ? m->type[i] : nil;
	return from->places == nil && from->ntype > 0 && from->type[0] == t ? filetype(m, 0) : nil;
}

/*
 * pc, in the old, in version m: the new, if its function is the same
 * there (inbr 0), or the old loaded again.  At the beginning of an
 * instruction that is the beginning of the same one.  Within one it has
 * to be compiled to as much in both.
 */
static Inst*
newpc(Relinking *k, int inbr, Inst *pc)
{
	Module *om, *m;
	Carry *c;
	long j;
	ulong w;
	int i;

	om = k->om;
	m = inbr ? k->br : k->nm;
	j = dispc(om, pc);
	if(m == nil || j < 0)
		return nil;
	w = j;
	if(!inbr){
		c = k->carry;
		for(i = 0; i < k->ncarry; i++)
			if(c[i].code == 'c' && (ulong)j >= c[i].o && (ulong)j < c[i].o+c[i].n)
				break;
		if(i == k->ncarry)
			return nil;
		w = c[i].w + (j-c[i].o);
	}
	if(!om->compiled || (uchar*)pc == codeat(om, j))
		return (Inst*)codeat(m, w);
	if(!m->compiled || om->pctab[j+1]-om->pctab[j] != m->pctab[w+1]-m->pctab[w])
		return nil;
	return (Inst*)(codeat(m, w) + ((uchar*)pc - codeat(om, j)));
}

/* whether the function pc is in is the same in the new */
static int
same(Relinking *k, Inst *pc)
{
	Carry *c;
	long j;
	int i;

	j = dispc(k->om, pc);
	c = k->carry;
	for(i = 0; i < k->ncarry; i++)
		if(c[i].code == 'c' && j >= 0 && (ulong)j >= c[i].o && (ulong)j < c[i].o+c[i].n)
			return 1;
	return 0;
}

/*
 * A constant's address in the other version.  It is only read: where it
 * is with the constants after compiled code, any place there with the
 * same value is as good.
 */
static uchar*
newconst(Relinking *k, int inbr, uchar *v)
{
	Module *om, *m;
	uchar *p, *e;
	ulong j;

	om = k->om;
	m = inbr ? k->br : k->nm;
	if(m == nil || om->compiled != m->compiled)
		return nil;
	if(!om->compiled){
		j = (v - (uchar*)om->prog)/sizeof(Inst);
		p = (uchar*)newpc(k, inbr, om->prog+j);
		return p == nil ? nil : p + (v - (uchar*)(om->prog+j));
	}
	if(v < codeat(om, om->nprog))
		return (uchar*)newpc(k, inbr, (Inst*)v);
	e = (uchar*)om->prog+om->jitsize;
	if((uintptr)v%sizeof(uvlong) != 0 || v+sizeof(uvlong) > e)
		return nil;
	p = codeat(m, m->nprog);
	p += -(uintptr)p & (sizeof(uvlong)-1);
	for(e = (uchar*)m->prog+m->jitsize; p+sizeof(uvlong) <= e; p += sizeof(uvlong))
		if(memcmp(p, v, sizeof(uvlong)) == 0)
			return p;
	return nil;
}

/*
 * What v, an address in the old data or a constant's in the old code, is
 * to be: nil if there is no such place.
 */
static uchar*
newaddr(Relinking *k, int inbr, void *v, uchar *mp, uchar *nmp)
{
	Carry *c;
	ulong o, oo;
	int i;

	if(!within(v, mp))
		return newconst(k, inbr, v);
	o = (uchar*)v - mp;
	if(k->shared)
		return nmp + o;
	c = k->carry;
	for(i = 0; i < k->ncarry; i++){
		if(c[i].code != 0 && c[i].code != 'k')
			continue;
		oo = placeof(k->om->places, c[i].o);
		if(o >= oo && o < oo+c[i].n)
			return nmp + c[i].w + (o-oo);
	}
	return nil;
}

/*
 * A call being made in what Prog p runs, its frame there and not yet
 * called: its arguments may wait.  It has to be one the function is
 * called with in the version it will be.
 */
static int
half(Relinking *k, Prog *p, int doit)
{
	REG *r;
	Frame *f;
	Type **t, *ty;
	Carry *c;
	int i;

	r = p == currun() ? &R : &p->reg;
	t = uncalled(r, &f);
	if(t == nil || *t == nil)
		return 1;
	if(oldtype(k->om, *t)){
		c = k->carry;
		if(r->M->m != k->om || !same(k, r->PC))
			for(i = 0; i < k->ncarry; i++)
				if(c[i].code == 't' && filetype(k->om, c[i].o) == *t)
					return 0;
		ty = newtype(k->nm, *t);
		if(ty == nil && k->br != nil)
			ty = sametype(k->br, k->om, *t);
		if(ty == nil)
			return 0;
		if(doit)
			*t = ty;
	}
	return 1;
}

static void
addref(Modlink *ml)
{
	D2H(ml)->ref++;
	Setmark(D2H(ml));
}

/*
 * The calls of a Seg put in the versions they go on in: or, doit 0, only
 * whether they can be.  Where one goes on in the one version and what
 * called it in the other, its frame has the Modlink to return to, as any
 * call from one module to another has.  0 if they cannot; 2 if some of it
 * goes on in the old.
 */
static int
move(Relinking *k, Seg *s, int doit)
{
	Module *om;
	Modlink *ml, **held;
	Prog *p;
	Frame *f, *up;
	Type **t, *ty;
	Inst *pc, *npc;
	uchar *mp, *nmp, *a, **w;
	int i, j, inbr, last, some;

	if(s->stay)
		return 0;
	om = k->om;
	p = s->p;
	mp = s->ml->MP;
	nmp = doit ? s->v->nmp : mp;
	up = s->above;
	pc = up != nil ? up->lr : s->r->PC;
	inbr = !same(k, pc);

	/* what it waits to send, or where what it receives goes; an alt's table */
	if(up == nil){
		w = nil;
		for(i = 0; i < 3; i++){
			switch(i){
			case 0:
				w = (uchar**)&p->ptr;
				break;
			case 1:
				w = (uchar**)&s->r->s;
				break;
			case 2:
				w = (uchar**)&s->r->d;
				break;
			}
			if(i == 0 ? p->state != Psend && p->state != Precv : p->state != Palt)
				continue;
			if(*w == nil || (!within(*w, mp) && !incode(*w, om)))
				continue;
			a = newaddr(k, inbr, *w, mp, nmp);
			if(a == nil)
				return 0;
			if(doit)
				*w = a;
		}
	}
	held = up != nil && up->mr != nil ? &up->mr : &s->r->M;
	some = 0;
	last = -1;
	for(i = 0, f = s->f; i < s->n; i++, f = (Frame*)f->fp){
		inbr = !same(k, pc);
		npc = newpc(k, inbr, pc);
		t = frametype(s->r, f);
		if(npc == nil || t == nil)
			return 0;
		ty = inbr ? sametype(k->br, om, *t) : newtype(k->nm, *t);
		if(ty == nil)
			return 0;
		w = (uchar**)f;
		for(j = NREG; j < (*t)->size/IBY2WD; j++){
			if(isptr(*t, j*IBY2WD) || (!within(w[j], mp) && !incode(w[j], om))
			|| !holds(om, pc, j*IBY2WD, k->carry, k->ncarry))
				continue;
			a = newaddr(k, inbr, w[j], mp, nmp);
			if(a == nil)
				return 0;
			if(doit)
				w[j] = a;
		}
		pc = f->lr;	/* of what called it: in this Seg, if it is not the last */
		if(doit){
			if(up != nil)
				up->lr = npc;
			else
				s->r->PC = npc;
			*t = ty;
			ml = inbr ? s->v->copy : s->v->ml;
			if(i == 0){
				if(inbr){
					addref(ml);
					D2H(s->v->ml)->ref--;
					*held = ml;
				}
			}else if(inbr != last){
				addref(ml);
				up->mr = ml;
			}
		}
		some |= inbr;
		last = inbr;
		up = f;
	}
	return 1+some;
}

/*
 * The calls under way in the old: how many runs of them, and up to max
 * of them in s.
 */
static int
segs(Module *om, Seg *s, int max)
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
						cs->p = p;
						cs->r = r;
						cs->builtin = up != nil && bi && r->FP == (uchar*)up;
						cs->above = up;
						cs->f = f;
						cs->ml = ml;
						/* in an instruction of it that let the VM go: compiled, by that code */
						if(up == nil && p->state == Prelease)
							cs->stay = 1;
						if(cs->builtin && om->compiled && !Retbylr)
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

/* fn of every Heap there is */
static void
eachheap(void (*fn)(Heap*, void*), void *a)
{
	Bhdr *bp, *base, *limit;

	bp = poolchain(heapmem);
	base = bp;
	limit = bp != nil ? B2LIMIT(bp) : nil;
	while(bp != nil){
		/*
		 * One that is garbage, not yet swept, may have had what it has
		 * freed before it (gcdead, gc.c).  Nothing calls by it.
		 */
		if(bp->magic == MAGIC_A && !gcdead(H2D(void*, (Heap*)B2D(bp))))
			fn(B2D(bp), a);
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

/*
 * Handles made longer.  Every reference to one is found, by the types of
 * all there is, and is as many as it is known to have; or nothing is done.
 */
typedef struct Walk Walk;
struct Walk
{
	Relinking*	k;
	int	doit;
	int	n;
	ulong	by;
	ulong	to;
	int	ok;
	Module*	m;
	uchar*	mp;
};

/* in the order of from, to be found by it */
static void
bymade(Grow *g, int n)
{
	Grow t;
	int i, j, gap;

	for(gap = n/2; gap > 0; gap /= 2)
		for(i = gap; i < n; i++){
			t = g[i];
			for(j = i; j >= gap && g[j-gap].from > t.from; j -= gap)
				g[j] = g[j-gap];
			g[j] = t;
		}
}

/* the last from that is not after v; -1 if none */
static int
grown(Relinking *k, void *v)
{
	int lo, hi, m;

	lo = -1;
	hi = k->ngrow;
	while(hi-lo > 1){
		m = (lo+hi)/2;
		if((void*)k->grow[m].from <= v)
			lo = m;
		else
			hi = m;
	}
	return lo;
}

static void
ref(Walk *w, void **v)
{
	Grow *g;
	int i;

	if(*v == H || *v == nil)
		return;
	g = w->k->grow;
	i = grown(w->k, *v);
	if(i < 0 || (void*)g[i].from != *v)
		return;
	if(w->doit){
		*v = g[i].to;
		D2H(g[i].to)->ref++;
		D2H(g[i].from)->ref--;
	}else
		g[i].nref++;
}

static void
refsin(Walk *w, Type *t, uchar *v)
{
	ulong o;

	for(o = 0; o < t->np*8*IBY2WD && o+IBY2WD <= t->size; o += IBY2WD)
		if(isptr(t, o))
			ref(w, (void**)(v+o));
}

/* the data of w->m there is, but for the file's own */
static void
datas(Heap *h, void *a)
{
	Walk *w;

	w = a;
	if(w->m->ntype > 0 && h->t == w->m->type[0] && H2D(uchar*, h) != w->m->origmp)
		w->n++;
}

static void
heaprefs(Heap *h, void *a)
{
	Array *ar;
	List *l;
	int i;

	if(h->t == nil || h->t == &Tmodlink || h->t == &Tchannel || h->t == &Tstring)
		return;		/* what a channel has buffered is an array, and here itself */
	if(h->t == &Tarray){
		ar = H2D(Array*, h);
		if(ar->root == H && ar->t->np != 0)
			for(i = 0; i < ar->len; i++)
				refsin(a, ar->t, ar->data+i*ar->t->size);
	}else if(h->t == &Tlist){
		l = H2D(List*, h);
		if(l->t != nil)
			refsin(a, l->t, (uchar*)l->data);
	}else
		refsin(a, h->t, H2D(uchar*, h));
}

static void
allrefs(Walk *w)
{
	Prog *p;
	REG *r;
	Stkext *sx;
	uchar *fp, *sp, *ex;
	Frame *f;
	Type *t;
	int i;

	eachheap(heaprefs, w);
	for(i = 0; (p = progn(i)) != nil; i++){
		r = p == currun() ? &R : &p->reg;
		ref(w, (void**)&r->M);
		sp = r->SP;
		for(ex = r->EX; ex != nil; ex = sx->reg.EX){
			sx = (Stkext*)ex;
			for(fp = sx->reg.tos.fu; fp != sp; fp += t->size){
				f = (Frame*)fp;
				t = f->t;
				if(t == nil)
					t = sx->reg.TR;
				refsin(w, t, fp);
				ref(w, (void**)&f->mr);
			}
			sp = sx->reg.SP;
		}
	}
	ref(w, (void**)&retpending);
}

static void
tooshort(Heap *h, void *a)
{
	Walk *w;
	Modlink *ml;

	w = a;
	ml = H2D(Modlink*, h);
	if(h->t != &Tmodlink || ml->by != w->by)
		return;
	if(w->doit)
		w->k->grow[w->n].from = ml;
	w->n++;
}

/* whether a handle by list w->by is anywhere but in a variable of w->mp */
static void
hidden(Heap *h, void *a)
{
	Walk *w;
	Modlink *ml;
	Type *t;
	ulong o;
	int n;

	w = a;
	ml = H2D(Modlink*, h);
	if(h->t != &Tmodlink || ml->by != w->by)
		return;
	n = 0;
	t = D2H(w->mp)->t;
	for(o = 0; o+IBY2WD <= t->size; o += IBY2WD)
		if(isptr(t, o) && *(void**)(w->mp+o) == ml)
			n++;
	if(n != h->ref)
		w->ok = 0;
}

static void
relabel1(Heap *h, void *a)
{
	Walk *w;

	w = a;
	if(h->t == &Tmodlink && H2D(Modlink*, h)->by == w->by)
		H2D(Modlink*, h)->by = w->to;
}

/* two lists that are the same have one number */
static void
relabel(Relinking *k, ulong from, ulong to)
{
	Module *m;
	Walk w;
	int j;

	if(from == to)
		return;
	memset(&w, 0, sizeof w);
	w.k = k;
	w.by = from;
	w.to = to;
	eachheap(relabel1, &w);
	for(m = modules; m != nil; m = m->link)
		for(j = 0; m->ldt != nil && m->ldt[j] != nil; j++)
			if(m->lid[j] == from)
				m->lid[j] = to;
}

static char*
grow(Relinking *k, Union *u)
{
	Module *om, *m;
	Walk w;
	Grow *g;
	Import *l;
	ulong was;
	char *e;
	int i, j;

	om = k->om;
	was = om->lid[u->old];
	memset(&w, 0, sizeof w);
	w.k = k;
	w.by = was;
	eachheap(tooshort, &w);
	k->grow = mallocz((w.n+1)*sizeof(Grow), 1);
	if(k->grow == nil)
		return "no memory";
	w.n = 0;
	w.doit = 1;
	eachheap(tooshort, &w);
	k->ngrow = w.n;
	g = k->grow;
	bymade(g, w.n);
	for(i = 0; i < k->ngrow; i++)
		g[i].to = H;
	for(i = 0; i < k->ngrow; i++){
		/* one of the old version's own has what is new when that is replaced */
		g[i].to = longerlink(g[i].from, u->l, u->n, g[i].from->nlinks, g[i].from->m == om);
		if(g[i].to == H){
			char why[ERRMAX];

			kgerrstr(why, sizeof why);
			snprint(k->err, sizeof k->err, "a module it has loaded has not what the new one calls: %s", why);
			return k->err;
		}
	}
	w.doit = 0;
	allrefs(&w);
	e = nil;
	for(i = 0; i < k->ngrow; i++)
		if(g[i].nref != D2H(g[i].from)->ref)
			e = "busy: a module it has loaded is held where that cannot be seen";
	/* every version of it that is running loads by the longer one from here */
	for(m = modules; m != nil && e == nil; m = m->link)
		for(j = 0; m->ldt != nil && m->ldt[j] != nil; j++)
			if(m->lid[j] == was && m != k->nm){
				l = dupimports(u->l, u->n);
				if(l == nil)
					return "no memory";	/* those done are good as they are */
				/* what it calls itself it needs, as before, and the rest it does not */
				for(i = 0; i < u->n; i++)
					l[i].opt = 1;
				for(i = 0; m->ldt[j][i].name != nil; i++)
					l[i].opt = m->ldt[j][i].opt;
				freeimports(m->ldt[j]);
				m->ldt[j] = l;
			}
	if(e != nil)
		return e;
	for(m = modules; m != nil; m = m->link)
		for(j = 0; m->ldt != nil && m->ldt[j] != nil; j++)
			if(m->lid[j] == was)
				m->lid[j] = u->id;
	w.doit = 1;
	allrefs(&w);
	for(i = 0; i < k->ngrow; i++){
		g[i].to->by = u->id;
		D2H(g[i].to)->ref--;		/* the one it was made with */
		Setmark(D2H(g[i].to));
		D2H(g[i].from)->ref = 1;
		destroy(g[i].from);
		g[i].to = H;
	}
	k->ngrow = 0;
	free(k->grow);
	k->grow = nil;
	return nil;
}

static int
samedig(uchar *a, uchar *b)
{
	return a != nil && b != nil && memcmp(a, b, SIGDLEN) == 0;
}

/*
 * the old's list x of what is called of a module, and the new's y, in one.
 * A function that they call as of two types is two: the one is missing in a
 * module that has the other, which is a refusal only if one is loaded now.
 */
static char*
together(Union *u, Import *x, Import *y)
{
	Import *t;
	int i, j, nx, ny;

	for(nx = 0; x != nil && x[nx].name != nil; nx++)
		;
	for(ny = 0; y[ny].name != nil; ny++)
		;
	u->at = malloc((ny+1)*sizeof(int));
	t = mallocz((nx+ny+1)*sizeof(Import), 1);
	if(u->at == nil || t == nil){
		free(t);
		return "no memory";
	}
	memmove(t, x, nx*sizeof(Import));
	u->n = nx;
	for(i = 0; i < nx; i++)
		t[i].opt = 1;	/* until it is seen that the new calls it */
	for(j = 0; j < ny; j++){
		for(i = 0; i < u->n; i++)
			if(strcmp(t[i].name, y[j].name) == 0 && t[i].sig == y[j].sig && samedig(t[i].dig, y[j].dig))
				break;
		if(i == u->n)
			t[u->n++] = y[j];
		u->at[j] = i;
		t[i].opt = y[j].opt;
	}
	u->ny = ny;
	u->grown = u->n > nx;
	u->same = u->n == ny;
	for(j = 0; j < ny; j++)
		u->same &= u->at[j] == j;
	u->l = dupimports(t, u->n);
	free(t);
	return u->l == nil ? "no memory" : nil;
}

/* a word of the data moved, from one place in it to another */
static void
moveword(uchar *to, uchar *from, ulong n, int ptr)
{
	memmove(to, from, n);
	if(ptr)
		*(void**)from = H;
	else
		memset(from, 0, n);
}

/*
 * m's data, as its file has it, put where pl says, in one of type t
 */
static void
relay(Module *m, Places *pl, Type *t)
{
	Heap *h;
	Type *ft;
	uchar *to, *from;
	ulong o, l, k;
	int i;

	ft = m->type[0];
	from = m->origmp;
	h = nheap(t->size);	/* may raise: heap full */
	h->t = t;
	t->ref++;
	to = H2D(uchar*, h);
	memset(to, 0, t->size);
	for(o = 0; o+IBY2WD <= t->size; o += IBY2WD)
		if(isptr(t, o))
			*(void**)(to+o) = H;
	Setmark(h);
	for(i = 0; i < pl->n; i++)
		for(k = 0; k < pl->p[i].n; k += l){
			l = pl->p[i].n-k;
			if(l > IBY2WD)
				l = IBY2WD;
			o = pl->p[i].o+k;
			moveword(to+pl->p[i].w+k, from+o, l, isptr(ft, o));
		}
	for(o = 0; o < ft->size; o += l){
		l = isptr(ft, o) ? IBY2WD : 1;
		if(!isplaced(pl, o))
			moveword(to+pl->base+o, from+o, l, l == IBY2WD);
	}
	m->origmp = to;
	destroy(from);
}

/* the instructions' operands in the data, and types by number, as they are now */
static char*
readdress(Module *m, Places *pl)
{
	Inst *i, *e;
	ulong w;
	int ntype;

	ntype = m->ntype-1;
	for(i = m->prog, e = i+m->nprog; i < e; i++){
		if((i->add & ARM) == AXINM){
			w = placeof(pl, i->reg);
			if(w > 0xFFFF)
				return "its data would be too big";
			i->reg = w;
		}
		if(UXSRC(i->add) == SRC(AMP))
			i->s.ind = placeof(pl, i->s.ind);
		else if(UXSRC(i->add) == SRC(AIND|AMP)){
			w = placeof(pl, i->s.i.f);
			if(w > 0xFFFF)
				return "its data would be too big";
			i->s.i.f = w;
		}
		if(UXDST(i->add) == DST(AMP))
			i->d.ind = placeof(pl, i->d.ind);
		else if(UXDST(i->add) == DST(AIND|AMP)){
			w = placeof(pl, i->d.i.f);
			if(w > 0xFFFF)
				return "its data would be too big";
			i->d.i.f = w;
		}
		switch(i->op){
		case IFRAME:
		case INEW:
		case INEWZ:
		case INEWCM:
		case INEWCMP:
			if(UXSRC(i->add) == SRC(AIMM) && i->s.imm == 0)
				i->s.imm = ntype;
			break;
		case INEWA:
		case INEWAZ:
			if(i->reg == 0)
				i->reg = ntype;
			break;
		}
	}
	return nil;
}

/* one more type: what the file's first was, which is to be the data's alone */
static int
addtype(Module *m, Type *t)
{
	Type **ty;

	ty = malloc((m->ntype+1)*sizeof(Type*));
	if(ty == nil)
		return -1;
	memmove(ty, m->type, m->ntype*sizeof(Type*));
	ty[m->ntype] = ty[0];
	ty[0] = t;
	free(m->type);
	m->type = ty;
	m->ntype++;
	return 0;
}

/* which modules have data of the type w->k->om's has: versions with calls in them, by the same data */
static void
sharers(Heap *h, void *a)
{
	Walk *w;
	Modlink *ml;

	w = a;
	if(h->t != &Tmodlink)
		return;
	ml = H2D(Modlink*, h);
	if(ml->m == w->m && ml->MP != H && D2H(ml->MP)->t == w->k->om->type[0])
		w->n++;
}

/* whether a version that is running has anything at o in the data */
static int
inuse(Relinking *k, ulong o)
{
	return o < k->om->type[0]->size && k->live[o/IBY2WD];
}

/*
 * What of the data is anything's: of the version being replaced, or of one
 * before it with calls left.  The rest was that of others, over since.
 */
static int
living(Relinking *k)
{
	Module *m;
	Type *t;
	Walk w;
	ulong o;

	k->live = mallocz(k->om->type[0]->size/IBY2WD+1, 1);
	if(k->live == nil)
		return -1;
	memset(&w, 0, sizeof w);
	w.k = k;
	for(m = modules; m != nil; m = m->link){
		if(m->prog == nil || m->ntype == 0)
			continue;
		if(m != k->om){
			w.m = m;
			w.n = 0;
			eachheap(sharers, &w);
			if(w.n == 0)
				continue;
		}
		t = filetype(m, 0);
		for(o = 0; o < t->size; o++)
			k->live[placeof(m->places, o)/IBY2WD] = 1;
		if(m->slot != 0)
			k->live[m->slot/IBY2WD] = 1;
	}
	return 0;
}

/* where what of the new file's data is not a variable both have can be, all of it by as much from where the file has it */
static ulong
room(Relinking *k, Places *pl, Type *ft)
{
	ulong base, size, o;

	size = (k->om->type[0]->size+IBY2WD-1)&~(ulong)(IBY2WD-1);
	for(base = 0; base < size; base += IBY2WD){
		for(o = 0; o < ft->size; o++)
			if(inuse(k, base+o) && !isplaced(pl, o))
				break;
		if(o == ft->size)
			break;
	}
	return base;
}

/* the instruction at pc, which calls or refers to a function by its place in the file's list l, is to by at's */
static int
reorder(Module *m, ulong pc, Import *l, int *at)
{
	Inst *in;
	int n;

	in = &m->prog[pc];
	for(n = 0; l[n].name != nil; n++)
		;
	if(in->op == IMOVW && UXSRC(in->add) == SRC(AIMM) && in->s.imm >= 0 && in->s.imm < n){
		in->s.imm = at[in->s.imm];
		return 1;
	}
	if((in->op != IMFRAME && in->op != IMCALL && in->op != IMSPAWN) || (in->add & ARM) != AXIMM || in->reg >= n)
		return 0;
	in->reg = at[in->reg];
	return 1;
}

/* where what the file's list l has is in the one there is */
static int*
places(Import *l, Import *is)
{
	int i, j, n, *at;

	for(n = 0; l[n].name != nil; n++)
		;
	at = malloc((n+1)*sizeof(int));
	if(at == nil)
		return nil;
	for(i = 0; i < n; i++){
		for(j = 0; is[j].name != nil && strcmp(l[i].name, is[j].name) != 0; j++)
			;
		if(is[j].name == nil){
			free(at);
			return nil;
		}
		at[i] = j;
	}
	return at;
}

/*
 * The new version, parsed and not yet compiled, made to go by the data
 * and the handles there are.
 */
static char*
fitnew(Relinking *k, Module *m)
{
	Module *om;
	Places *pl;
	Union *u;
	Carry *c;
	Type *ot, *ft, *t;
	uchar *map;
	char *e;
	ulong o, size, base, j;
	int i, n;

	om = k->om;
	c = k->carry;
	if(om->ntype == 0 || m->ntype == 0)
		return "it has no types";
	ot = om->type[0];
	ft = m->type[0];
	n = 0;
	for(i = 0; i < k->ncarry; i++){
		switch(c[i].code){
		case 'c':
			if(c[i].o+c[i].n > om->nprog || c[i].w+c[i].n > m->nprog)
				return "bad list of functions";
			break;
		case 'g':
		case 'a':
			if(c[i].o+c[i].n > om->nprog)
				return "bad list of functions";
			break;
		case 'r':
			if(c[i].o >= om->nprog || c[i].w >= m->nprog || c[i].n >= m->ntype)
				return "bad list of functions";
			break;
		case 't':
			if(c[i].o >= om->ntype)
				return "bad list of functions";
			break;
		case 'n':
			if(c[i].o+c[i].n > ft->size || (c[i].n >= IBY2WD && (c[i].o%IBY2WD || c[i].n%IBY2WD)))
				return "bad list of variables";
			break;
		case 'k':
			if(placeof(om->places, c[i].o)+c[i].n > ot->size || c[i].w+c[i].n > ft->size)
				return "bad list of constants";
			break;
		case 0:
			n++;
			o = placeof(om->places, c[i].o);
			if(o+c[i].n > ot->size || c[i].w+c[i].n > ft->size
			|| (c[i].n >= IBY2WD && (o%IBY2WD || c[i].w%IBY2WD || c[i].n%IBY2WD)))
				return "bad list of variables";
			for(j = 0; j < c[i].n; j++)
				if(isptr(ot, o+j) != isptr(ft, c[i].w+j) || (c[i].n < IBY2WD && isptr(ot, o+j)))
					return "bad list of variables";
			break;
		}
	}

	/* what it calls of what it loads */
	for(i = 0; m->ldt != nil && m->ldt[i] != nil; i++)
		;
	k->nun = i;
	k->un = mallocz((i+1)*sizeof(Union), 1);
	if(k->un == nil)
		return "no memory";
	for(i = 0; i < k->nun; i++)
		k->un[i].old = -1;
	for(i = 0; i < k->ncarry; i++)
		if(c[i].code == 'f'){
			if(c[i].o >= k->nun)
				return "bad list of imports";
			k->un[c[i].o].refs = 1;
		}
	for(i = 0; i < k->ncarry; i++){
		if(c[i].code != 'l')
			continue;
		for(j = 0; om->ldt != nil && om->ldt[j] != nil; j++)
			;
		if(c[i].o >= j || c[i].w >= k->nun || k->un[c[i].w].l != nil)
			return "bad list of imports";
		u = &k->un[c[i].w];
		u->old = c[i].o;
		e = together(u, om->ldt[u->old], m->ldt[c[i].w]);
		if(e != nil)
			return e;
		u->id = u->grown ? ++VM->nlists : om->lid[u->old];
	}
	for(i = 0; i < k->ncarry; i++){
		if(c[i].code != 'i')
			continue;
		if(c[i].o >= m->nprog || c[i].w >= k->nun || (u = &k->un[c[i].w])->l == nil)
			return "bad list of calls";
		if(!reorder(m, c[i].o, m->ldt[c[i].w], u->at))
			return "bad list of calls";
	}
	for(i = 0; i < k->nun; i++)
		if((u = &k->un[i])->l != nil){
			freeimports(m->ldt[i]);
			m->ldt[i] = u->l;
			u->l = dupimports(m->ldt[i], u->n);
			m->lid[i] = u->id;
			if(u->l == nil)
				return "no memory";
		}

	if(!k->shared)
		return nil;

	/* its data after the old's, but for the variables both have */
	for(n = i = 0; i < k->ncarry; i++)
		if(c[i].code == 0)
			n++;
	pl = malloc(sizeof(Places)+n*sizeof(Place));
	if(pl == nil)
		return "no memory";
	m->places = pl;
	pl->n = 0;
	for(i = 0; i < k->ncarry; i++)
		if(c[i].code == 0){
			pl->p[pl->n].o = c[i].w;
			pl->p[pl->n].w = placeof(om->places, c[i].o);
			pl->p[pl->n++].n = c[i].n;
		}
	if(living(k) < 0)
		return "no memory";
	base = room(k, pl, ft);
	pl->base = base;
	size = (ot->size+IBY2WD-1)&~(ulong)(IBY2WD-1);
	if(size < base+ft->size)
		size = (base+ft->size+IBY2WD-1)&~(ulong)(IBY2WD-1);
	/* a word for what the old version's calls go by */
	for(o = IBY2WD; o < size; o += IBY2WD)
		if(!inuse(k, o) && (o < base || o >= base+ft->size))
			break;
	k->slot = o;
	if(o == size)
		size += IBY2WD;
	n = (size/IBY2WD+7)/8;
	map = mallocz(n, 1);
	if(map == nil)
		return "no memory";
#define	SETPTR(o)	map[(o)/IBY2WD/8] |= 0x80>>((o)/IBY2WD%8)
	for(o = 0; o+IBY2WD <= ot->size; o += IBY2WD)
		if(isptr(ot, o) && inuse(k, o))
			SETPTR(o);
	for(o = 0; o+IBY2WD <= ft->size; o += IBY2WD)
		if(isptr(ft, o) && !isplaced(pl, o))
			SETPTR(base+o);
	SETPTR(k->slot);
#undef SETPTR
	t = dtype(freeheap, size, map, n);
	free(map);
	if(t == nil)
		return "no memory";
	relay(m, pl, t);	/* may raise; t is then lost, and no more */
	if(addtype(m, t) < 0){
		/* origmp has the one reference a type's module counts on */
		return "no memory";
	}
	return readdress(m, pl);
}

/*
 * The old version, parsed again: for the data as it has become, and with
 * each call of a function the new has too a call of that.
 */
static char*
fitold(Relinking *k, Module *m)
{
	Module *om, *nm;
	Carry *c;
	Inst *f, *p;
	Type *t;
	Import *l;
	char *e;
	ulong w;
	int i, j, *at;

	om = k->om;
	nm = k->nm;
	c = k->carry;
	if(m->nprog != om->nprog || m->ntype == 0)
		return "the old file is not what was loaded";
	t = nm->type[0];
	m->slot = k->slot;
	m->places = dupplaces(om->places);
	if(m->places == nil)
		return "no memory";
	relay(m, m->places, t);
	t->ref++;
	if(addtype(m, t) < 0)
		return "no memory";
	e = readdress(m, m->places);
	if(e != nil)
		return e;
	for(i = 0; i < k->ncarry; i++){
		if(c[i].code != 'b')
			continue;
		if(c[i].o >= m->nprog || c[i].w >= m->nprog || c[i].n >= k->ncall)
			return "bad list of calls";
		f = &m->prog[c[i].o];
		p = &m->prog[c[i].w];
		if(f->op != IFRAME || (p->op != ICALL && p->op != ISPAWN) || UXDST(p->add) != DST(AIMM))
			return "bad list of calls";
		w = k->slot;
		f->op = IMFRAME;
		f->add = AXIMM|SRC(AMP)|(f->add & AMASK);
		f->reg = c[i].n;
		f->s.ind = w;
		p->op = p->op == ICALL ? IMCALL : IMSPAWN;
		p->add = AXIMM|(p->add & (AMASK<<3))|DST(AMP);
		p->reg = c[i].n;
		p->d.ind = w;
	}
	for(i = 0; m->ldt != nil && m->ldt[i] != nil; i++){
		for(w = 0; om->ldt[i][w].name != nil; w++)
			;
		at = places(m->ldt[i], om->ldt[i]);
		if(at == nil)
			return "no memory";
		for(j = 0; j < k->ncarry; j++)
			if(c[j].code == 'j' && c[j].w == i && (c[j].o >= m->nprog || !reorder(m, c[j].o, m->ldt[i], at))){
				free(at);
				return "bad list of calls";
			}
		free(at);
		l = dupimports(om->ldt[i], w);
		if(l == nil)
			return "no memory";
		freeimports(m->ldt[i]);
		m->ldt[i] = l;
		m->lid[i] = om->lid[i];
	}
	k->raw = malloc(t->size);
	if(k->raw == nil)
		return "no memory";
	memmove(k->raw, m->origmp, t->size);
	return nil;
}

static char*
fit(Module *m, void *a)
{
	Relinking *k;

	k = a;
	return k->nm == nil ? fitnew(k, m) : fitold(k, m);
}

/*
 * What link j of ml is to be in the new: one of its interface, by name,
 * or one that the old version's calls are made by ('r').  One that only
 * the module's own list has, for references to its functions, may be
 * gone if there is none to it ('g'): it has no function then, until a
 * version has it again.
 */
#define	NOPC	((Inst*)(uintptr)-1)

static int
relinked(Relinking *k, Modlink *ml, int j, Modl *new)
{
	Module *m;
	Modl *l;
	Link *a, *b;
	Import *t;
	Carry *c;
	char *name;
	uchar *dig;
	int i, sig;
	long o;

	l = &ml->links[j];
	name = nil;
	sig = 0;
	dig = nil;
	if(l->u.pc == NOPC){
		for(m = modules; m != nil && name == nil; m = m->link)
			for(i = 0; m->ldt != nil && m->ldt[i] != nil; i++)
				if(m->lid[i] == ml->by){
					t = &m->ldt[i][j];
					name = t->name;
					sig = t->sig;
					dig = t->dig;
					break;
				}
	}else{
		for(a = k->om->ext; a->name != nil; a++)
			if(a->u.pc == l->u.pc){
				name = a->name;
				sig = a->sig;
				dig = a->dig;
				break;
			}
	}
	new->u.pc = NOPC;
	new->frame = nil;
	if(name != nil)
		for(b = k->nm->ext; b->name != nil; b++)
			if(strcmp(name, b->name) == 0 && sig == b->sig && samedig(dig, b->dig)){
				new->u = b->u;
				new->frame = b->frame;
				return 1;
			}
	if(l->u.pc == NOPC)
		return 1;
	o = dispc(k->om, l->u.pc);
	if(o >= 0 && (uchar*)l->u.pc == codeat(k->om, o))
		for(c = k->carry; c < k->carry+k->ncarry; c++){
			if((ulong)o != c->o)
				continue;
			if(c->code == 'r'){
				new->u.pc = (Inst*)codeat(k->nm, c->w);
				new->frame = filetype(k->nm, c->n);
				return 1;
			}
			if(c->code == 'g')
				for(i = 0; k->om->ldt != nil && k->om->ldt[i] != nil; i++)
					if(ml->by == k->om->lid[i])
						return 1;
		}
	snprint(k->err, sizeof k->err, "%s, in use, is gone, or is of another type", name != nil ? name : "a function of it");
	return 0;
}


/* whether what a variable begins with is the same in both files */
static int
samestart(Relinking *k, ulong o, ulong w, ulong l, int ptr)
{
	uchar *a, *b;

	a = k->om->origmp+o;
	b = k->nm->origmp+w;
	return ptr ? asbegun(*(void**)a, *(void**)b) : memcmp(a, b, l) == 0;
}

/*
 * The new data: for the new version alone, with the variables copied to
 * where it has them.  One that is still what the old file began it with,
 * and the new file begins with something else, is left as that.
 */
static void
copyvars(Relinking *k, uchar *mp, uchar *nmp)
{
	Carry *c;
	ulong o, w, l, j;
	void *v, *was;
	int i, ptr;

	for(i = 0; i < k->ncarry; i++){
		c = &k->carry[i];
		if(c->code != 0)
			continue;
		for(j = 0; j < c->n; j += l){
			l = c->n-j;
			if(l > IBY2WD)
				l = IBY2WD;
			o = placeof(k->om->places, c->o)+j;
			w = c->w+j;
			ptr = isptr(k->om->type[0], o);
			if(!ptr){
				if(memcmp(mp+o, k->om->origmp+o, l) != 0 || samestart(k, o, w, l, 0))
					memmove(nmp+w, mp+o, l);
				continue;
			}
			v = *(void**)(mp+o);
			if(asbegun(v, *(void**)(k->om->origmp+o)) && !samestart(k, o, w, l, 1))
				continue;
			if(v != H){
				D2H(v)->ref++;
				Setmark(D2H(v));
			}
			was = *(void**)(nmp+w);
			*(void**)(nmp+w) = v;
			destroy(was);
		}
	}
}

/*
 * Or for both: what the old data is, at the beginning of it, and what
 * nmp was made with there in its place, to be destroyed with it.
 */
static void
takevars(Relinking *k, uchar *mp, uchar *nmp)
{
	Module *om;
	Carry *c;
	uchar t[IBY2WD];
	ulong o, l, j, size;
	void *v;
	int i, ptr;

	om = k->om;
	for(i = 0; i < k->ncarry; i++){
		c = &k->carry[i];
		if(c->code != 0)
			continue;
		for(j = 0; j < c->n; j += l){
			l = c->n-j;
			if(l > IBY2WD)
				l = IBY2WD;
			o = placeof(om->places, c->o)+j;
			ptr = isptr(om->type[0], o);
			if(samestart(k, o, o, l, ptr)
			|| !(ptr ? asbegun(*(void**)(mp+o), *(void**)(om->origmp+o)) : memcmp(mp+o, om->origmp+o, l) == 0))
				continue;
			/* as the new file begins it: changed over here, and back below */
			memmove(t, mp+o, l);
			memmove(mp+o, nmp+o, l);
			memmove(nmp+o, t, l);
		}
	}
	size = om->type[0]->size;
	for(o = 0; o < size; o += l){
		l = size-o;
		if(l > IBY2WD)
			l = IBY2WD;
		if(!inuse(k, o))
			continue;		/* that of a version that is over: it goes with the old */
		memmove(t, mp+o, l);
		memmove(mp+o, nmp+o, l);
		memmove(nmp+o, t, l);
		if(isptr(om->type[0], o) && (v = *(void**)(nmp+o)) != H)
			Setmark(D2H(v));
	}
}

/*
 * What a new variable is to be where the file does not say ('n' in the
 * list): relink(1) has loaded the new module once more for each of the
 * programs, and had it set them (relinked).  Each of those is a module
 * of its own, by a name of its own, so that what it has loaded, by its
 * lists, is told from what any other has.
 */
static void
starters(Heap *h, void *a)
{
	Walk *w;
	Modlink *ml;
	Link *l;
	int i;

	w = a;
	if(h->t != &Tmodlink)
		return;
	ml = H2D(Modlink*, h);
	if(ml->nlinks != 1 || ml->MP == H || ml->m == w->k->nm || ml->m->taken || ml->m->prog == nil
	|| memcmp(ml->m->hash, w->k->hash[0], SHA384dlen) != 0)
		return;
	for(l = ml->m->ext; l->name != nil && strcmp(l->name, "relinked") != 0; l++)
		;
	if(l->name == nil || ml->links[0].u.pc != l->u.pc)
		return;
	if(w->doit){
		for(i = 0; i < w->n; i++)
			if(w->k->start[i]->m == ml->m)
				return;
		w->k->start[w->n] = ml;
	}
	w->n++;
}

/* whether the new version's list x is in the order of its file, as one that only relinked ran has it */
static int
inorder(Relinking *k, int x)
{
	return k->un[x].l == nil || k->un[x].same;
}

/* whether any process is in m, or has a call in it to go back to */
static int
isrunning(Module *m)
{
	Prog *p;
	REG *r;
	Frame *f;
	int i;

	for(i = 0; (p = progn(i)) != nil; i++){
		r = p == currun() ? &R : &p->reg;
		if(r->M != H && r->M != nil && r->M->m == m)
			return 1;
		for(f = (Frame*)r->FP; f != nil; f = (Frame*)f->fp)
			if(f->mr != nil && f->mr->m == m)
				return 1;
	}
	return 0;
}

/* h's handle, if it is a reference to a function (limbo's tfnptr): that, and its place in the list */
static Modlink**
reference(Heap *h)
{
	Modlink **p;

	if(h->t == nil || h->t->size != 2*IBY2WD || h->t->np != 1 || h->t->map[0] != 0x80)
		return nil;
	p = H2D(Modlink**, h);
	if(*p == H || *p == nil || D2H(*p)->t != &Tmodlink)
		return nil;
	return p;
}

/* references by the handle w->k->turn[w->n].from: how many, and if to be done, by the other */
static void
turn(Heap *h, void *a)
{
	Walk *w;
	Turn *t;
	Modlink **p;
	WORD *o;

	w = a;
	t = &w->k->turn[w->n];
	p = reference(h);
	if(p == nil || *p != t->from)
		return;
	o = (WORD*)(p+1);
	if(*o < 0 || *o >= w->k->un[t->x].ny){
		w->ok = 0;
		return;
	}
	w->by++;
	if(!w->doit)
		return;
	*o = w->k->un[t->x].at[*o];
	*p = t->to;
	D2H(t->to)->ref++;
	D2H(t->from)->ref--;	/* (k has one) */
	Setmark(D2H(t->to));
}

/*
 * The handles of m by its list x, on the data w->mp: one that relinked was
 * called in before, for a request refused, may be there yet, garbage, and
 * be of the same Module.
 */
static void
handles(Heap *h, void *a)
{
	Walk *w;
	Modlink *ml;

	w = a;
	if(h->t != &Tmodlink)
		return;
	ml = H2D(Modlink*, h);
	if(ml->m != w->m || ml->MP != w->mp || ml->by != w->by)
		return;
	if(w->doit)
		w->k->turn[w->k->nturn+w->n].from = ml;
	w->n++;
}

/*
 * What relinked, called in the copy m with the data mp, made references to
 * functions of is by the file's list x.  Those it has are to be by un[x].
 */
static char*
turned(Relinking *k, Module *m, uchar *mp, int x)
{
	Walk w, c;
	Turn *t;
	Type *ty;
	ulong o, n;
	int i, j;

	memset(&w, 0, sizeof w);
	w.k = k;
	w.m = m;
	w.mp = mp;
	w.by = m->lid[x];
	eachheap(handles, &w);
	if(w.n == 0)
		return nil;
	t = mallocz((k->nturn+w.n)*sizeof(Turn), 1);
	if(t == nil)
		return "no memory";
	if(k->nturn > 0)
		memmove(t, k->turn, k->nturn*sizeof(Turn));
	free(k->turn);
	k->turn = t;
	w.n = 0;
	w.doit = 1;
	eachheap(handles, &w);
	ty = D2H(mp)->t;
	for(i = w.n; i > 0; i--){
		j = k->nturn++;
		t[j].x = x;
		t[j].to = H;
		memset(&c, 0, sizeof c);
		c.k = k;
		c.n = j;
		c.ok = 1;
		D2H(t[j].from)->ref++;
		eachheap(turn, &c);
		n = c.by;
		for(o = 0; o+IBY2WD <= ty->size; o += IBY2WD)
			if(isptr(ty, o) && *(void**)(mp+o) == t[j].from)
				n++;
		if(!c.ok || n+1 != D2H(t[j].from)->ref){
			for(i--; i > 0; i--){	/* (those not come to have no reference of k's) */
				t[++j].to = H;
				t[j].from = H;
				k->nturn++;
			}
			return "what relinked sets has a module in it";
		}
		t[j].to = longerlink(t[j].from, k->un[x].l, k->un[x].n, 0, 0);
		if(t[j].to == H){
			for(i--; i > 0; i--){
				t[++j].to = H;
				t[j].from = H;
				k->nturn++;
			}
			return "no memory";
		}
		t[j].to->by = k->nm->lid[x];
	}
	return nil;
}

static char*
started(Relinking *k)
{
	Module *nm, *m;
	Modlink *ml;
	Carry *c;
	Walk w;
	Old *v;
	void *p, *was;
	char *e;
	uchar *to, *from;
	ulong o, l, j;
	int i, n, x;

	nm = k->nm;
	for(i = 0; i < k->ncarry && k->carry[i].code != 'n' && k->carry[i].code != 'h'; i++)
		;
	if(i == k->ncarry)
		return nil;
	memset(&w, 0, sizeof w);
	w.k = k;
	eachheap(starters, &w);
	k->start = mallocz((w.n+1)*sizeof(Modlink*), 1);
	if(k->start == nil)
		return "no memory";
	w.n = 0;
	w.doit = 1;
	eachheap(starters, &w);
	/* the one that was given what there is made longer is the program's before any other is */
	for(i = 1; i < w.n; i++)
		if(k->start[i]->m == k->md){
			ml = k->start[i];
			k->start[i] = k->start[0];
			k->start[0] = ml;
		}
	n = k->trying ? k->ntried : 0;	/* (each of several modules tried has its own) */
	for(v = k->old; v < k->old+k->nold; v++){
		if(&k->old[v->first] != v)
			continue;
		if(n == w.n)
			return "busy: relinked was not called for each program that has it";
		k->ntried += k->trying;
		ml = k->start[n++];
		m = ml->m;
		v->start = ml;
		if(isrunning(m))
			return "relinked has left a process";
		for(c = k->carry; c < k->carry+k->ncarry; c++){
			if(c->code != 'n')
				continue;
			for(j = 0; j < c->n; j += l){
				l = c->n-j;
				if(l > IBY2WD)
					l = IBY2WD;
				o = placeof(nm->places, c->o+j);
				to = v->nmp+o;
				from = ml->MP+placeof(m->places, c->o+j);
				if(!isptr(nm->type[0], o)){
					memmove(to, from, l);
					continue;
				}
				p = *(void**)from;
				if(p != H)
					D2H(p)->ref++;
				if(p != H && D2H(p)->t == &Tmodlink){
					/* by the file's list: by the one there is now, if it has another order */
					for(x = 0; x < k->nun && ((Modlink*)p)->by != m->lid[x]; x++)
						;
					if(x < k->nun && !inorder(k, x)){
						was = p;
						p = longerlink(p, k->un[x].l, k->un[x].n, 0, 0);
						D2H(was)->ref--;
						if(p == H)
							return "a module it has loaded has not what it calls";
						((Modlink*)p)->by = nm->lid[x];
					}
				}
				if(p != H)
					Setmark(D2H(p));
				was = *(void**)to;
				*(void**)to = p;
				destroy(was);
			}
		}
		/* one it has elsewhere than in a variable would be by the file's order */
		w.mp = ml->MP;
		for(x = 0; x < k->nun; x++){
			if(inorder(k, x))
				continue;
			if(k->un[x].refs){
				e = turned(k, m, ml->MP, x);
				if(e != nil)
					return e;
				continue;
			}
			w.by = m->lid[x];
			w.ok = 1;
			eachheap(hidden, &w);
			if(!w.ok)
				return "what relinked sets has a module in it";
		}
	}
	k->start[n] = nil;
	return nil;
}

/*
 * A handle on the copy relinked was called in, other than the one relink
 * called it by, is in what it set: a reference to a function of the module's
 * own has one.  It is the program's from here, with the program's data.
 */
static void
adopt(Heap *h, void *a)
{
	Walk *w;
	Old *v;
	Module *m, *nm;
	Modlink *ml;
	Link *b;
	int i, j;

	w = a;
	if(h->t != &Tmodlink)
		return;
	ml = H2D(Modlink*, h);
	v = w->k->old+w->n;
	m = v->start->m;
	if(ml->m != m || ml->MP != v->start->MP || ml == v->start)
		return;
	nm = w->k->nm;	/* of the same file: its functions are in the same order */
	for(j = 0; j < ml->nlinks; j++){
		if(ml->links[j].u.pc == NOPC)
			continue;
		for(i = 0; m->ext[i].name != nil; i++)
			if(m->ext[i].u.pc == ml->links[j].u.pc){
				b = &nm->ext[i];
				ml->links[j].u = b->u;
				ml->links[j].frame = b->frame;
				break;
			}
	}
	ml->m = nm;
	nm->ref++;
	m->ref--;	/* (v->start has it, and the data) */
	ml->prog = nm->prog;
	ml->type = nm->type;
	ml->compiled = nm->compiled;
	D2H(ml->MP)->ref--;
	ml->MP = v->nmp;
	D2H(ml->MP)->ref++;
	Setmark(D2H(ml->MP));
}

/* and when it is sure to be done: what those have is the programs' now */
static void
taken(Relinking *k)
{
	Module *m;
	Walk w;
	int x;

	memset(&w, 0, sizeof w);
	w.k = k;
	w.doit = 1;
	for(w.n = 0; w.n < k->nturn; w.n++)
		eachheap(turn, &w);
	for(w.n = 0; w.n < k->nold; w.n++){
		if(k->old[w.n].start == nil)
			continue;
		m = k->old[w.n].start->m;
		for(x = 0; x < k->nun; x++)
			if(inorder(k, x))
				relabel(k, m->lid[x], k->nm->lid[x]);
		eachheap(adopt, &w);
		m->taken = 1;
	}
}

static void counttype(Heap*, void*);

static int alone(Grow*, int, void*, int);

static int
allalone(Grow *g, int n, Type *t, uchar *v, int depth)
{
	ulong o;

	for(o = 0; o < t->np*8*IBY2WD && o+IBY2WD <= t->size; o += IBY2WD)
		if(isptr(t, o) && !alone(g, n, *(void**)(v+o), depth))
			return 0;
	return 1;
}

/*
 * Whether v, had by one that programs have from the relinked of another,
 * can be: nothing else has it, unless it is what cannot be changed or is
 * one of the n of those (g, sorted), and it leads to nothing of the
 * module that made it, as a reference to a function does.
 */
static int
alone(Grow *g, int n, void *v, int depth)
{
	Heap *h;
	Array *ar;
	List *l;
	int i, lo, hi;

	if(v == H)
		return 1;
	h = D2H(v);
	if(h->t == &Tstring)
		return 1;
	if(h->t == nil || h->t == &Tmodlink || depth > 8)
		return 0;
	if(h->t == &Tlist){
		for(l = v; l != (List*)H; l = l->tail)
			if(l->t != nil && !allalone(g, n, l->t, (uchar*)l->data, depth+1))
				return 0;
		return 1;
	}
	lo = -1;
	hi = n;
	while(hi-lo > 1){
		i = (lo+hi)/2;
		if((void*)g[i].from <= v)
			lo = i;
		else
			hi = i;
	}
	if(lo >= 0 && (void*)g[lo].from == v)
		return 1;
	if(h->ref != 1)
		return 0;
	if(h->t == &Tchannel)
		return H2D(Channel*, h)->buf == H || alone(g, n, H2D(Channel*, h)->buf, depth+1);
	if(h->t == &Tarray){
		ar = H2D(Array*, h);
		if(ar->root != H)
			return 0;
		if(ar->t->np != 0)
			for(i = 0; i < ar->len; i++)
				if(!allalone(g, n, ar->t, ar->data+i*ar->t->size, depth+1))
					return 0;
		return 1;
	}
	if(h->t->free != freeheap)		/* a kernel's */
		return 0;
	return allalone(g, n, h->t, v, depth+1);
}

/* whether t is a type of om's that is to be longer */
static int
islonger(Relinking *k, Type *t)
{
	Carry *c;

	for(c = k->carry; c < k->carry+k->ncarry; c++)
		if(c->code == 'y' && c->n != 0 && c->o < k->om->ntype && k->om->type[c->o] == t)
			return 1;
	return 0;
}

/* and whether the function of om's at pc makes one: what it calls of om's own is the new one's */
static int
makes(Relinking *k, Inst *pc)
{
	Carry *c;
	long j;

	j = dispc(k->om, pc);
	for(c = k->carry; c < k->carry+k->ncarry; c++)
		if(c->code == 'x' && (j < 0 || ((ulong)j >= c->o && (ulong)j < c->o+c->n))
		&& c->w < k->om->ntype && islonger(k, k->om->type[c->w]))
			return 1;
	return 0;
}

/* whether a call that goes on in a function of an older version may yet make one as they were */
static int
makesold(Relinking *k)
{
	Prog *p;
	REG *r;
	Frame *f;
	Modlink *ml;
	Module *m;
	Inst *pc;
	Carry *c;
	long j;
	int i, n;

	for(i = 0; (p = progn(i)) != nil; i++){
		r = p == currun() ? &R : &p->reg;
		ml = r->M;
		pc = r->PC;
		for(f = (Frame*)r->FP; f != nil; pc = f->lr, f = (Frame*)f->fp){
			m = ml->m;
			if(f->mr != nil)
				ml = f->mr;
			if(m->prog == nil || (m == k->om && same(k, pc)))
				continue;
			c = m == k->om ? k->carry : m->addrs;
			n = m == k->om ? k->ncarry : m->naddrs;
			if(c == nil)
				continue;
			j = dispc(m, pc);
			for(; n > 0; n--, c++)
				if(c->code == 'x' && (j < 0 || ((ulong)j >= c->o && (ulong)j < c->o+c->n))
				&& c->w < m->ntype && islonger(k, m->type[c->w]))
					return 1;
		}
	}
	return 0;
}

/*
 * What there is a ref to that has more fields in the new: each was made
 * again, as long, for relinked to set those (makelonger).  Any made since
 * was not, and there may be none next time.  Nothing is changed yet.
 */
static char*
longer(Relinking *k)
{
	Module *md;
	Carry *c, *h;
	Walk w;
	Grow *g, *to;
	Type *t, *nt;
	ulong o;
	int i, n;

	for(c = k->carry; c < k->carry+k->ncarry; c++){
		if(c->code == 'x' && (c->w == 0 || c->w >= k->om->ntype || c->n == 0 || c->o+c->n > k->om->nprog))
			return "bad list of types";
		if(c->code != 'y')
			continue;
		if(c->o == 0 || c->o >= k->om->ntype || c->w == 0 || c->w >= k->nm->ntype)
			return "bad list of types";
		t = k->om->type[c->o];
		nt = k->nm->type[c->w];
		if(c->n > t->size || c->n > nt->size || t->np > nt->np
		|| (c->n == 0 && (t->size != nt->size || t->np != nt->np || memcmp(t->map, nt->map, t->np) != 0)))
			return "bad list of types";
		for(o = 0; o+IBY2WD <= c->n; o += IBY2WD)
			if(isptr(t, o) != isptr(nt, o))
				return "bad list of types";
	}
	/* each that is longer has one h, and nothing else has */
	for(c = k->carry; c < k->carry+k->ncarry; c++){
		if(c->code != 'h' && (c->code != 'y' || c->n == 0))
			continue;
		i = 0;
		for(h = k->carry; h < k->carry+k->ncarry; h++)
			if(h->o == c->o)
				i += h->code == 'y' && h->n != 0 || h->code == 'h';
		if(i != 2 || (c->code == 'h' && !isptr(k->nm->type[0], placeof(k->nm->places, c->w))))
			return "bad list of types";
	}
	n = 0;
	for(c = k->carry; c < k->carry+k->ncarry; c++)
		n += c->code == 'y';
	k->types = mallocz((n*k->nold+1)*sizeof(Grow), 1);
	if(k->types == nil)
		return "no memory";
	for(c = k->carry; c < k->carry+k->ncarry; c++)
		if(c->code == 'h')
			break;
	if(c == k->carry+k->ncarry)
		return nil;
	/* (the last there was, if it was asked more than once) */
	for(md = modules; md != nil; md = md->link)
		if(md->made != nil && memcmp(md->hash, k->hash[0], SHA384dlen) == 0)
			break;
	k->md = md;
	if(md == nil)
		return "what there is was not made longer";
	k->grow = mallocz((md->nmade+1)*sizeof(Grow), 1);
	if(k->grow == nil)
		return "no memory";
	g = k->grow;
	memset(&w, 0, sizeof w);
	w.k = k;
	n = 0;
	for(c = k->carry; c < k->carry+k->ncarry; c++){
		if(c->code != 'y' || c->n == 0)
			continue;
		t = k->om->type[c->o];
		w.n = 0;
		w.mp = (uchar*)t;
		eachheap(counttype, &w);
		for(i = 0; i < md->nmade; i++)
			if(D2H(md->made[i].from)->t == t){
				g[n].from = md->made[i].from;
				g[n].to = md->made[i].to;
				g[n].end = c->n;
				g[n].w = c->w;
				D2H(g[n].to)->ref++;
				k->ngrow = ++n;
				w.n--;
			}
		if(w.n != 0)
			return "again";	/* one made since */
	}
	bymade(g, n);
	allrefs(&w);
	to = nil;
	if(k->nprog > 1){
		to = mallocz((n+1)*sizeof(Grow), 1);
		if(to == nil)
			return "no memory";
		for(i = 0; i < n; i++)
			to[i].from = g[i].to;
		bymade(to, n);
	}
	for(i = 0; i < n; i++){
		/*
		 * There may be fewer than are counted: one that was had by what
		 * the collector swept still counts it (freeheap).  The kernel
		 * keeps none of an adt of a module's but where allrefs looks.
		 */
		if(g[i].nref > D2H(g[i].from)->ref-1){
			free(to);
			return "busy: what is to be longer is held where that cannot be seen";
		}
		nt = D2H(g[i].to)->t;
		for(o = (g[i].end+IBY2WD-1)&~(ulong)(IBY2WD-1); to != nil && o+IBY2WD <= nt->size; o += IBY2WD)
			if(isptr(nt, o) && !alone(to, n, *(void**)((uchar*)g[i].to+o), 0)){
				free(to);
				return "what relinked sets in what there is is one program's, and several have it";
			}
	}
	free(to);
	if(makesold(k))
		return "busy: a call it is in makes what is longer in the new";
	for(i = 0; i < k->nold; i++)
		if(k->old[i].gone & 2)
			return "busy: a call it is in is of what is gone in the new, and makes what is longer";
	return nil;
}

/* an address in one of those, in the one that takes its place */
static void
inlonger(Relinking *k, uchar **w)
{
	int i;

	i = grown(k, *w);
	if(i >= 0 && *w < (uchar*)k->grow[i].from+D2H(k->grow[i].from)->t->size)
		*w = (uchar*)k->grow[i].to+(*w-(uchar*)k->grow[i].from);
}

/* and they take the place of what there is */
static void
lengthen(Relinking *k)
{
	Walk w;
	Grow *g;
	Prog *p;
	REG *r;
	Frame *f, *top;
	Modlink *ml;
	Module *m;
	Type **ty, *t;
	Inst *pc;
	uchar *a, *b, x[IBY2WD];
	void *v;
	ulong o, l;
	int i, j;

	if(k->ngrow == 0)
		return;
	for(g = k->grow; g < k->grow+k->ngrow; g++){
		a = (uchar*)g->from;
		b = (uchar*)g->to;
		t = D2H(a)->t;
		for(o = 0; o < g->end; o += l){
			l = g->end-o;
			if(l > IBY2WD)
				l = IBY2WD;
			memmove(x, a+o, l);
			memmove(a+o, b+o, l);
			memmove(b+o, x, l);
			if(!isptr(t, o))
				continue;
			/* (either may have been marked already, and not what it now has) */
			if((v = *(void**)(b+o)) != H)
				Setmark(D2H(v));
			if((v = *(void**)(a+o)) != H)
				Setmark(D2H(v));
		}
	}
	memset(&w, 0, sizeof w);
	w.k = k;
	w.doit = 1;
	allrefs(&w);
	for(g = k->grow; g < k->grow+k->ngrow; g++)
		Setmark(D2H(g->to));

	/* where what is received goes, and results; and what a function has the address of */
	for(i = 0; (p = progn(i)) != nil; i++){
		r = p == currun() ? &R : &p->reg;
		if(p->state == Psend || p->state == Precv)
			inlonger(k, (uchar**)&p->ptr);
		if(p->state == Palt){
			inlonger(k, (uchar**)&r->s);
			inlonger(k, (uchar**)&r->d);
		}
		ty = uncalled(r, &top);
		if(ty != nil && *ty != nil)
			inlonger(k, &((uchar**)top)[REGRET]);
		ml = r->M;
		pc = r->PC;
		for(f = (Frame*)r->FP; f != nil; pc = f->lr, f = (Frame*)f->fp){
			inlonger(k, &((uchar**)f)[REGRET]);
			m = ml->m;
			if(f->mr != nil)
				ml = f->mr;
			if(m->prog == nil || (m != k->om && m->addrs == nil) || (ty = frametype(r, f)) == nil)
				continue;
			for(j = NREG; j < (*ty)->size/IBY2WD; j++)
				if(!isptr(*ty, j*IBY2WD) && holds(m, pc, j*IBY2WD, m == k->om ? k->carry : m->addrs, m == k->om ? k->ncarry : m->naddrs))
					inlonger(k, &((uchar**)f)[j]);
		}
	}
}

static void
retype1(Heap *h, void *a)
{
	Walk *w;
	Grow *g;
	Type *t;
	int i;

	w = a;
	if(h->t == nil)
		return;
	i = grown(w->k, h->t);
	g = w->k->grow+i;
	if(i < 0 || (void*)g->from != h->t)
		return;
	t = h->t;
	h->t = (Type*)g->to;
	h->t->ref++;
	t->ref--;		/* (its module has it) */
}

static void
settype(Type **t, Type *n)
{
	Type *o;

	o = *t;
	if(o == n)
		return;
	n->ref++;
	*t = n;
	freetype(o);
}

/*
 * What a ref to an adt is to has one type in every version that runs, and
 * is found by it: that it had, or the new one's, if it is longer.
 */
static void
retype(Relinking *k)
{
	Module *m;
	Carry *c;
	Walk w;
	Type *t, *n;
	Grow *g, *was;
	int i, nwas, max;

	was = k->grow;
	nwas = k->ngrow;
	max = 0;
	for(c = k->carry; c < k->carry+k->ncarry; c++)
		max += c->code == 'y';
	if(max == 0)
		return;
	/* what the copies relinked was called in made of them, by their types */
	g = k->types;
	k->grow = g;
	k->ngrow = 0;
	for(i = 0; i < k->nold; i++){
		if(k->old[i].start == nil)
			continue;
		m = k->old[i].start->m;
		for(c = k->carry; c < k->carry+k->ncarry; c++)
			if(c->code == 'y'){
				g[k->ngrow].from = (Modlink*)m->type[c->w];
				g[k->ngrow++].to = (Modlink*)(c->n != 0 ? k->nm->type[c->w] : k->om->type[c->o]);
			}
	}
	if(k->ngrow > 0){
		bymade(g, k->ngrow);
		memset(&w, 0, sizeof w);
		w.k = k;
		eachheap(retype1, &w);
	}
	k->grow = was;
	k->ngrow = nwas;
	for(i = 0; i < nwas; i++)		/* (made for one of several, replaced before this) */
		settype(&D2H(was[i].to)->t, k->nm->type[was[i].w]);
	for(c = k->carry; c < k->carry+k->ncarry; c++){
		if(c->code != 'y')
			continue;
		t = k->om->type[c->o];
		n = k->nm->type[c->w];
		if(c->n == 0){
			settype(&k->nm->type[c->w], t);
			if(k->br != nil)
				settype(&k->br->type[c->o], t);
			continue;
		}
		if(k->br != nil)
			settype(&k->br->type[c->o], n);
		t->ref++;
		for(m = modules; m != nil; m = m->link)
			for(i = 1; i < m->ntype; i++)
				if(m->type[i] == t)
					settype(&m->type[i], n);
		freetype(t);
	}
}

static void
gather(Heap *h, void *a)
{
	Walk *w;
	Modlink *ml;

	w = a;
	if(h->t != &Tmodlink)
		return;
	ml = H2D(Modlink*, h);
	if(ml->m != w->m)
		return;
	if(w->doit)
		w->k->old[w->n].ml = ml;
	w->n++;
}

/* Modlinks with the data w->mp, of other versions than the one being replaced */
static void
others(Heap *h, void *a)
{
	Walk *w;
	Modlink *ml;

	w = a;
	if(h->t != &Tmodlink)
		return;
	ml = H2D(Modlink*, h);
	if(ml->MP != w->mp || ml->m == w->m)
		return;
	w->n++;
	if(w->doit){
		ml->MP = w->k->old[w->doit-1].nmp;
		addref((Modlink*)ml->MP);	/* (any Heap) */
		destroy(w->mp);
	}
}

/* addresses of the data in calls in a version older than that, all moved with it */
static void
oldaddrs(Relinking *k, uchar *mp, uchar *nmp, int doit, int *bad)
{
	Prog *p;
	REG *r;
	Frame *f, *up;
	Modlink *ml;
	Module *m;
	Type **t;
	Inst *pc;
	uchar **w;
	int i, j;

	for(i = 0; (p = progn(i)) != nil; i++){
		r = p == currun() ? &R : &p->reg;
		ml = r->M;
		up = nil;
		for(f = (Frame*)r->FP; f != nil; up = f, f = (Frame*)f->fp){
			m = ml->m;
			if(ml->MP == mp && m != k->om && m->prog != nil && (t = frametype(r, f)) != nil){
				pc = up != nil ? up->lr : r->PC;
				if(up == nil){
					if(p->state == Prelease)
						*bad = 1;
					if(doit){
						if(within(p->ptr, mp))
							p->ptr = nmp + ((uchar*)p->ptr-mp);
						if(p->state == Palt && within(r->s, mp))
							r->s = nmp + ((uchar*)r->s-mp);
						if(p->state == Palt && within(r->d, mp))
							r->d = nmp + ((uchar*)r->d-mp);
					}
				}
				w = (uchar**)f;
				for(j = NREG; doit && j < (*t)->size/IBY2WD; j++)
					if(!isptr(*t, j*IBY2WD) && within(w[j], mp) && holds(m, pc, j*IBY2WD, m->addrs, m->naddrs))
						w[j] = nmp + (w[j]-mp);
			}
			if(f->mr != nil)
				ml = f->mr;
		}
	}
}

/* whose data, of what is being replaced, v is an address in; or nil */
static Old*
datawith(Relinking *k, void *v)
{
	int i;

	for(i = 0; i < k->nold; i++)
		if(within(v, k->old[i].mp))
			return &k->old[k->old[i].first];
	return nil;
}

static int
moved(Relinking *k, uchar **w, int doit)
{
	Old *v;
	uchar *a;

	v = datawith(k, *w);
	if(v == nil)
		return 1;
	a = newaddr(k, 0, *w, v->mp, doit ? v->nmp : v->mp);
	if(a == nil)
		return 0;
	if(doit)
		*w = a;
	return 1;
}

/*
 * Where the results of the calls Prog p is in go (REGRET): an address in
 * the data if a version with it put one there, called or not yet, and the
 * same in what that calls in its turn, of any module, to have its result
 * for its own (return f()).  In what returns nothing it is what was on the
 * stack before, as others are (holds).  And where what it waits to receive
 * goes, when that is another module's result.  0 if one cannot be moved.
 */
static int
results(Relinking *k, Prog *p, int doit)
{
	REG *r;
	Modlink *ml;
	Module *m;
	Frame *f, *g, *from, *top;
	Type **t;
	Inst *pc;
	uchar *v;
	int real;

	r = p == currun() ? &R : &p->reg;
	ml = r->M;
	if(ml->m != k->om){
		if((p->state == Psend || p->state == Precv) && !moved(k, (uchar**)&p->ptr, doit))
			return 0;
		if(p->state == Palt && (!moved(k, (uchar**)&r->s, doit) || !moved(k, (uchar**)&r->d, doit)))
			return 0;
	}
	from = nil;
	v = nil;
	t = uncalled(r, &top);
	if(t != nil && *t != nil){
		from = top;
		v = ((uchar**)top)[REGRET];
	}
	pc = r->PC;
	for(f = (Frame*)r->FP; f != nil; f = (Frame*)f->fp){
		m = ml->m;
		if(from != nil && datawith(k, v) != nil){
			if(m == k->om)
				real = holds(m, pc, REGRET*IBY2WD, k->carry, k->ncarry);
			else
				real = m->addrs != nil && holds(m, pc, REGRET*IBY2WD, m->addrs, m->naddrs);
			if(real){
				for(g = from; g != f; g = g == top && t != nil && from == top ? (Frame*)r->FP : (Frame*)g->fp)
					if(!moved(k, &((uchar**)g)[REGRET], doit))
						return 0;
			}else if(((uchar**)f)[REGRET] == v)
				goto next;
		}
		from = f;
		v = ((uchar**)f)[REGRET];
	next:
		pc = f->lr;
		if(f->mr != nil)
			ml = f->mr;
	}
	return 1;
}

/* what has been made, nothing being changed yet */
static void
unmade(Relinking *k)
{
	Old *v;
	Module *m;
	int i;

	v = k->old;
	for(i = 0; v != nil && i < k->nold; i++){
		destroy(v[i].copy);
		destroy(v[i].self);
		destroy(v[i].nmp);
		free(v[i].links);
	}
	free(v);
	k->old = nil;
	k->nold = 0;
	for(i = 0; k->grow != nil && i < k->ngrow; i++)
		destroy(k->grow[i].to);
	free(k->grow);
	k->grow = nil;
	k->ngrow = 0;
	free(k->types);
	k->types = nil;
	free(k->seg);
	k->seg = nil;
	free(k->start);
	k->start = nil;
	for(i = 0; i < k->nturn; i++){
		destroy(k->turn[i].from);
		destroy(k->turn[i].to);
	}
	free(k->turn);
	k->turn = nil;
	k->nturn = 0;
	free(k->live);
	k->live = nil;
	for(i = 0; k->un != nil && i < k->nun; i++){
		freeimports(k->un[i].l);
		free(k->un[i].at);
	}
	free(k->un);
	k->un = nil;
	k->nun = 0;
	free(k->raw);
	k->raw = nil;
	m = k->br;
	k->br = nil;
	if(m != nil)
		unload(m);
	m = k->nm;
	k->nm = nil;
	if(m != nil)
		unload(m);
}

/* relink raised, with the heap full, or is done: what it had is given back */
void
relinkfail(Relinking *k)
{
	Module *m;
	int i;

	unmade(k);
	m = k->om;
	k->om = nil;
	if(m != nil)
		unload(m);
	free(k->carry);
	for(i = 0; i < 2; i++){
		free(k->file[i]);
		free(k->dir[i]);
	}
	memset(k, 0, offsetof(Relinking, err));
}

static Module*
parse(Relinking *k, char *path, int i)
{
	Module *m;
	uchar *code;
	Dir *d;

	code = malloc(k->len[i]);
	d = malloc(sizeof(Dir));
	if(code == nil || d == nil){
		free(code);
		free(d);
		return nil;
	}
	memmove(code, k->file[i], k->len[i]);
	*d = *k->dir[i];
	m = libparsemod(path, code, k->len[i], d, fit, k);	/* may raise; they are then freed */
	free(code);
	free(d);
	return m;
}

/* whose of the Modlinks in v, or its copy, the code of r goes on by: a built-in runs with its caller's data.  -1 if none's */
static int
calling(REG *r, Old *v, int n)
{
	Modlink *ml;
	Frame *f;
	int j;

	ml = r->M;
	for(f = (Frame*)r->FP; f != nil && ml->prog == nil; f = (Frame*)f->fp)
		if(f->mr != nil)
			ml = f->mr;
	for(j = 0; j < n; j++)
		if(v[j].mp == H && (v[j].ml == ml || v[j].copy == ml))
			return j;
	return -1;
}

/*
 * om replaced by nm, with its own data or (shared) the old's.  ask is set
 * if the first cannot be done and the second may.
 */
static char*
relink1(Relinking *k, char *path, int shared, int *ask, int *nrel, int *nact)
{
	Module *om, *nm, *br, *m;
	Prog *p;
	REG *r;
	Seg *sg;
	Heap *h;
	Old *v;
	Carry *c;
	Modlink *ml;
	Walk w;
	char *e;
	ulong o;
	int i, j, n, ns, bad;
	Type **ft;

	*ask = 0;
	om = k->om;
	k->shared = shared;
	k->nm = k->br = nil;
	kwerrstr("no memory");
	nm = parse(k, path, 0);
	if(nm == nil){
		kgerrstr(k->err, sizeof k->err);
		unmade(k);
		return k->err;
	}
	k->nm = nm;
	memmove(nm->hash, k->hash[0], SHA384dlen);
	if(shared){
		br = parse(k, om->path, 1);
		if(br == nil){
			kgerrstr(k->err, sizeof k->err);
			unmade(k);
			return k->err;
		}
		k->br = br;
		memmove(br->hash, k->hash[1], SHA384dlen);
		for(n = i = 0; i < k->ncarry; i++)
			n += k->carry[i].code == 'a' || k->carry[i].code == 'x';
		br->addrs = c = malloc((n+1)*sizeof(Carry));
		if(c == nil){
			unmade(k);
			return "no memory";
		}
		for(i = 0; i < k->ncarry; i++)
			if(k->carry[i].code == 'a' || k->carry[i].code == 'x')
				c[br->naddrs++] = k->carry[i];
	}
	br = k->br;

	/*
	 * Something is part way through being destroyed, by a Prog that has
	 * let the VM go to close a file (or draw): what it has reached is in
	 * the heap with no reference left, its own to free, and would be
	 * taken here for a Modlink or data in use.  The collector waits for
	 * it too (rungc1).
	 */
	if(!gcruns()){
		unmade(k);
		return "busy";
	}
	for(i = 0; (p = progn(i)) != nil; i++){
		r = p == currun() ? &R : &p->reg;
		/*
		 * and one in the middle of an instruction of the module's that
		 * lets the VM go, a load above all: what it does next it would
		 * do to the old data
		 */
		if(p != currun() && p->state == Prelease && r->M->m == om && r->FP != nil
		&& (ft = frametype(r, (Frame*)r->FP)) != nil && oldtype(om, *ft)){
			unmade(k);
			return "busy";
		}
	}

	for(i = 0; i < k->nun; i++)
		if(k->un[i].grown && (e = grow(k, &k->un[i])) != nil){
			unmade(k);
			return e;
		}

	ns = segs(om, nil, 0);
	sg = mallocz((ns+1)*sizeof(Seg), 1);
	k->seg = sg;
	if(sg == nil){
		unmade(k);
		return "no memory";
	}
	segs(om, sg, ns);
	for(i = 0; (p = progn(i)) != nil; i++)
		if(!half(k, p, 0)){
			*ask = !shared;
			unmade(k);
			return "busy: a call it is making is of a function whose frame is another";
		}
	for(i = 0; i < ns; i++)
		if(!move(k, &sg[i], 0)){
			*ask = !shared && !sg[i].stay;
			unmade(k);
			return "busy: a call is part way through an instruction";
		}

	/* its Modlinks */
	memset(&w, 0, sizeof w);
	w.k = k;
	w.m = om;
	eachheap(gather, &w);
	n = w.n;
	v = mallocz((n+1)*sizeof(Old), 1);
	k->old = v;
	if(v == nil){
		unmade(k);
		return "no memory";
	}
	w.doit = 1;
	w.n = 0;
	eachheap(gather, &w);
	for(i = 0; i < n; i++){
		v[i].copy = H;
		v[i].self = H;
		v[i].nmp = H;
		v[i].mp = v[i].ml->MP;
		/* with no data, nothing says which are one program's: each is another's */
		for(j = 0; v[j].mp != v[i].mp; j++)
			;
		v[i].first = v[i].mp != H ? j : i;
	}
	k->nold = n;
	w.doit = 0;
	bad = 0;
	for(i = 0; i < n; i++){
		if(v[i].first != i || v[i].mp == H)
			continue;
		w.mp = v[i].mp;
		w.n = 0;
		eachheap(others, &w);
		if(w.n != 0 && !shared){
			*ask = 1;
			unmade(k);
			return "busy: an older version is running";
		}
		if(w.n != 0)
			oldaddrs(k, v[i].mp, nil, 0, &bad);
	}
	if(bad){
		unmade(k);
		return "busy";
	}
	for(i = 0; (p = progn(i)) != nil; i++)
		if(!results(k, p, 0)){
			*ask = !shared;
			unmade(k);
			return "busy: a call it is in is to put its result where there is nothing in the new";
		}
	for(i = 0; i < ns; i++){
		for(j = 0; j < n && v[j].ml != sg[i].ml; j++)
			;
		if(j == n){
			unmade(k);
			return "busy: a call by a link that is not there";
		}
		sg[i].v = &v[j];
	}

	/* what is to be made is, before anything is changed */
	for(i = 0; i < n; i++){
		ml = v[i].ml;
		v[i].links = malloc((ml->nlinks+1)*sizeof(Modl));
		if(v[i].links == nil){
			unmade(k);
			return "no memory";
		}
		for(j = 0; j < ml->nlinks; j++)
			if(!relinked(k, ml, j, &v[i].links[j])){
				/*
				 * by no list: what a call in a version before this calls
				 * its module by (slot).  It is to call the last that had it.
				 */
				if(ml->by == 0 && br != nil){
					v[i].gone |= makes(k, ml->links[j].u.pc)? 3: 1;
					continue;
				}
				*ask = !shared && ml->by == 0;
				unmade(k);
				return k->err;
			}
		if(br != nil){
			h = nheapok(sizeof(Modlink)+(ml->nlinks-1)*sizeof(Modl));
			if(h == nil){
				unmade(k);
				return "no memory";
			}
			h->t = &Tmodlink;
			Tmodlink.ref++;
			v[i].copy = H2D(Modlink*, h);
			memmove(v[i].copy, ml, sizeof(Modlink)+(ml->nlinks-1)*sizeof(Modl));
			ml = v[i].copy;
			ml->MP = H;
			ml->m = br;
			br->ref++;
			ml->prog = br->prog;
			ml->type = br->type;
			ml->compiled = br->compiled;
			ml->by = 0;
			for(j = 0; j < ml->nlinks; j++){
				if(ml->links[j].u.pc == NOPC)
					continue;
				o = dispc(om, ml->links[j].u.pc);
				ml->links[j].u.pc = (Inst*)codeat(br, o <= br->nprog ? o : 0);
				ml->links[j].frame = sametype(br, om, ml->links[j].frame);
			}
		}
		if(v[i].first != i || nm->origmp == H)
			continue;
		h = nheapok(nm->type[0]->size);
		if(h == nil){
			unmade(k);
			return "no memory";
		}
		h->t = nm->type[0];
		h->t->ref++;
		v[i].nmp = H2D(uchar*, h);
		startmp(v[i].nmp, nm->origmp, h->t);	/* may raise: heap full */
		if(br != nil){
			ml = mklinkmod(nm, k->ncall > 0 ? k->ncall : 1);	/* may raise */
			nm->ref++;
			v[i].self = ml;
			ml->nlinks = k->ncall;
			for(j = 0, c = k->carry; c < k->carry+k->ncarry; c++)
				if(c->code == 'r'){
					ml->links[j].u.pc = (Inst*)codeat(nm, c->w);
					ml->links[j++].frame = filetype(nm, c->n);
				}
			*(Modlink**)(v[i].nmp+k->slot) = ml;
			addref(ml);
		}
	}

	e = longer(k);
	if(e == nil)
		e = started(k);
	if(e != nil){
		unmade(k);
		return e;
	}

	if(k->trying){
		unmade(k);
		return nil;
	}

	/* and from here nothing fails */
	taken(k);
	lengthen(k);
	retype(k);
	for(i = 0; i < n; i++){
		if(v[i].first != i || v[i].nmp == H)
			continue;
		if(shared){
			if(v[i].mp != H){
				takevars(k, v[i].mp, v[i].nmp);
				oldaddrs(k, v[i].mp, v[i].nmp, 1, &bad);
				w.mp = v[i].mp;
				w.doit = i+1;
				D2H(v[i].mp)->ref++;	/* (kept, to look for the others by) */
				eachheap(others, &w);
				D2H(v[i].mp)->ref--;
			}
			for(o = 0; br->compiled && o+IBY2WD <= nm->type[0]->size; o += IBY2WD)
				if(!isptr(nm->type[0], o) && memcmp(k->raw+o, br->origmp+o, IBY2WD) != 0)
					memmove(v[i].nmp+o, br->origmp+o, IBY2WD);
			v[i].self->MP = v[i].nmp;
			D2H(v[i].nmp)->ref++;
			destroy(v[i].self);	/* the data has it */
			v[i].self = H;
		}else if(v[i].mp != H)
			copyvars(k, v[i].mp, v[i].nmp);
	}
	for(i = 0; i < n; i++){
		j = v[i].first;
		if(j != i && v[j].nmp != H){
			v[i].nmp = v[j].nmp;
			D2H(v[i].nmp)->ref++;
		}
	}
	for(i = 0; (p = progn(i)) != nil; i++){
		half(k, p, 1);
		results(k, p, 1);
	}
	bad = 0;
	for(i = 0; i < ns; i++){
		if(move(k, &sg[i], 1) > 1 && sg[i].p->state != Pbroken)	/* (which is over) */
			++*nact;
		if(sg[i].builtin){
			/* a built-in it waits in leaves MP the caller's, and interpreted, PC */
			sg[i].r->PC = sg[i].above->lr;
			bad = 1;
		}
	}
	/*
	 * A built-in called from compiled code goes back by the old text's
	 * own macro (comp's macmcal) before it takes the lr: the old text
	 * is kept, for as long as the system runs.
	 */
	if(bad && om->compiled)
		om->ref++;
	/* the registers of whoever runs or will: its data */
	for(i = 0; (p = progn(i)) != nil; i++){
		r = p == currun() ? &R : &p->reg;
		for(j = 0; j < n; j++)
			if(v[j].mp != H && r->MP == v[j].mp)
				r->MP = v[j].nmp;
		if(r->MP == H && (j = calling(r, v, n)) >= 0)
			r->MP = v[j].nmp;
	}
	for(i = 0; i < n; i++){
		ml = v[i].ml;
		memmove(ml->links, v[i].links, ml->nlinks*sizeof(Modl));
		free(v[i].links);
		v[i].links = nil;
		ml->m = nm;
		nm->ref++;
		ml->prog = nm->prog;
		ml->type = nm->type;
		ml->compiled = nm->compiled;
		ml->MP = v[i].nmp;
		v[i].nmp = H;
		if(ml->MP != H)
			Setmark(D2H(ml->MP));
		if(v[i].copy != H && ml->MP != H){
			v[i].copy->MP = ml->MP;
			D2H(ml->MP)->ref++;
		}
		if(v[i].gone && ml->MP != H)
			for(o = 0; o+IBY2WD <= nm->type[0]->size; o += IBY2WD)
				if(isptr(nm->type[0], o) && *(Modlink**)(ml->MP+o) == ml){
					*(Modlink**)(ml->MP+o) = v[i].copy;
					addref(v[i].copy);
					D2H(ml)->ref--;
				}
	}
	/* handles by the old version's lists are by the new one's: they have the same numbers.  $self in an older one is the newest */
	for(m = modules; m != nil; m = m->link)
		if(m->newer == om){
			m->newer = nm;
			nm->ref++;
			unload(om);	/* (k has it too) */
		}
	if(br != nil){
		br->newer = nm;
		nm->ref++;
	}
	*nrel += n;
	for(i = 0; i < n; i++){
		if(D2H(v[i].ml)->ref == 0){	/* only calls that are not its now had it */
			D2H(v[i].ml)->ref = 1;
			destroy(v[i].ml);
		}
	}
	for(i = 0; i < n; i++){
		destroy(v[i].mp);
		unload(om);
	}
	unmade(k);	/* and what is used has references of its own */
	return nil;
}

/* a file's bytes, their hash and what it is: the VM is let go to read it */
static char*
readfile(Relinking *k, char *path, int i)
{
	int fd, n;
	Dir *d;
	uchar *b;

	b = nil;
	release();
	d = nil;
	fd = kopen(path, OREAD);
	if(fd >= 0 && (d = kdirfstat(fd)) != nil && d->length > 0 && d->length < 8*1024*1024){
		b = malloc(d->length);
		if(b != nil && kread(fd, b, d->length) != d->length){
			free(b);
			b = nil;
		}
	}
	if(fd >= 0)
		kclose(fd);
	n = d != nil ? d->length : 0;
	acquire();
	k->dir[i] = d;
	k->file[i] = b;
	k->len[i] = n;
	if(b == nil)
		return i == 0 ? "relink: cannot read the new module" : "relink: cannot read the old module";
	sha384(b, n, k->hash[i], nil);
	return nil;
}

/* whether m is what is to be replaced: the same file, by whatever name a program loaded it */
static int
isold(Module *m, uchar *oh)
{
	return m->path != nil && m->prog != nil && m->newer == nil && !m->taken && memcmp(m->hash, oh, SHA384dlen) == 0;
}

static void
program(Heap *h, void *a)
{
	Walk *w;
	Modlink *ml;
	int i;

	w = a;
	if(h->t != &Tmodlink)
		return;
	ml = H2D(Modlink*, h);
	if(ml->MP == H || !isold(ml->m, w->mp))
		return;
	if(w->doit){
		for(i = 0; i < w->n; i++)
			if(w->k->grow[i].from == (Modlink*)ml->MP)
				return;
		w->k->grow[w->n].from = (Modlink*)ml->MP;
	}
	w->n++;
}

/* how many have data of theirs, of all there are of the old; -1 if it cannot be said */
static int
programs(uchar *oh)
{
	Relinking k;
	Walk w;

	memset(&k, 0, sizeof k);
	memset(&w, 0, sizeof w);
	w.k = &k;
	w.mp = oh;
	eachheap(program, &w);
	k.grow = mallocz((w.n+1)*sizeof(Grow), 1);
	if(k.grow == nil)
		return -1;
	w.n = 0;
	w.doit = 1;
	eachheap(program, &w);
	free(k.grow);
	return w.n;
}

/*
 * A request: a line
 *	path oldhash newhash oldpath
 * path the new file, as programs load it, and oldpath a copy of the old;
 * then one for each thing the two have in common.  Places are in the files:
 * bytes of data, or instructions.
 *	v old new n		a variable, n bytes
 *	c old new n		a function the same in both: n instructions
 *	k old new n		a constant in the data, whose address may be held
 *	a old off n		n instructions of the old, a function: it may put an address of a
 *				variable or a constant at off in its frame
 *	r old new t		a function in both, of one type, where it begins; t is the
 *				number of its frame's type in the new
 *	b frame call r		in the old, the two instructions of a call of the r'th of those
 *	l old new 0		lists of what is called of one module
 *	i at new 0		an instruction of the new that calls by that list, or has a place in it
 *	j at old 0		or of the old, by its own
 *	g old 0 0		where a function begins that the new has not, and no reference is made to
 *	t old 0 0		a type of the old, by number, of the frame of a function whose frame
 *				is another in the new
 *	n new 0 n		a variable only the new has, n bytes, that relinked sets
 *	f new 0 0		a list: a handle by it is nowhere but in a variable and in references to functions
 *	y old new n		the types, by number, of what a ref to an adt both have is to: the same,
 *				or n not 0, longer in the new, the first n bytes what it was
 *	h old at 0		where the new has the variable, an array, for those there are of type old
 *	x old t n		n instructions of the old, a function: a call left in it may make one of type t
 * With a fifth word, longer, path is the name of the copy of the new that
 * relinked is to be called in: those of what there is that are to be longer are
 * made so for it, with what is a number or a string as it is now.
 * With a fifth word, loaded, and nothing more, it is only asked whether
 * anything has the old one loaded, and for how many sets of variables.
 * The VM is held by the caller.  nil, or why not; said is what was done.
 * It may raise, with the heap full: k, zero to begin with, has what is
 * then to be given back (relinkfail).
 */
static void
counttype(Heap *h, void *a)
{
	Walk *w;

	w = a;
	if(h->t != (Type*)w->mp)
		return;
	if(w->doit)
		w->k->grow[w->n].from = H2D(void*, h);
	w->n++;
}

/* the handle relink(1) has on the copy w->m */
static void
handleof(Heap *h, void *a)
{
	Walk *w;

	w = a;
	if(h->t == &Tmodlink && H2D(Modlink*, h)->m == w->m){
		w->mp = H2D(Modlink*, h)->MP;
		w->n++;
	}
}

static char*
makelonger(Relinking *k, char *path, uchar *oh, uchar *nh)
{
	Module *m, *o;
	Walk w;
	Carry *c, *e;
	Heap *h;
	Type *t, *nt;
	Array *ar;
	Made *md;
	Grow *g;
	uchar *mp, *to, *from;
	void *v;
	ulong i, l;
	int j, n, n0;

	for(m = modules; m != nil; m = m->link)
		if(m->path != nil && m->prog != nil && strcmp(m->path, path) == 0 && memcmp(m->hash, nh, SHA384dlen) == 0)
			break;
	if(m == nil || m->made != nil)
		return "relink: no such copy";
	/* one that was asked for before, and not used, has references to what there is */
	for(o = modules; o != nil; o = o->link)
		if(!o->taken)
			dropmade(o);
	if(!gcruns())
		return "busy";
	memset(&w, 0, sizeof w);
	w.k = k;
	w.m = m;
	eachheap(handleof, &w);
	if(w.n != 1 || w.mp == H)
		return "relink: no such copy";
	mp = w.mp;
	e = k->carry+k->ncarry;
	w.n = 0;
	for(j = 0; j < 2; j++){
		if(j == 1){
			k->grow = mallocz((w.n+1)*sizeof(Grow), 1);
			if(k->grow == nil)
				return "no memory";
			w.n = 0;
			w.doit = 1;
		}
		for(c = k->carry; c < e; c++){
			if(c->code != 'y' || c->n == 0)
				continue;
			for(o = modules; o != nil; o = o->link){
				if(!isold(o, oh))
					continue;
				if(c->o == 0 || c->o >= o->ntype || c->w == 0 || c->w >= m->ntype
				|| c->n > o->type[c->o]->size || c->n > m->type[c->w]->size)
					return "relink: bad types";
				w.mp = (uchar*)o->type[c->o];
				n0 = w.n;
				eachheap(counttype, &w);
				for(; j == 1 && n0 < w.n; n0++)
					k->grow[n0].nref = c-k->carry;
			}
		}
	}
	n = w.n;
	g = k->grow;
	for(j = 0; j < n; j++)
		g[j].to = H;
	k->ngrow = n;
	md = mallocz((n+1)*sizeof(Made), 1);
	if(md == nil)
		return "no memory";
	m->made = md;
	for(j = 0; j < n; j++){
		c = &k->carry[g[j].nref];
		from = (uchar*)g[j].from;
		t = D2H(from)->t;
		nt = m->type[c->w];
		h = nheapok(nt->size);
		if(h == nil)
			return "no memory";
		h->t = nt;
		nt->ref++;
		to = H2D(uchar*, h);
		memset(to, 0, nt->size);
		initmem(nt, to);
		for(i = 0; i < c->n; i += l){
			l = c->n-i;
			if(l > IBY2WD)
				l = IBY2WD;
			if(!isptr(t, i)){
				memmove(to+i, from+i, l);
				continue;
			}
			/* what refers to others may refer to one of these, as it was */
			v = *(void**)(from+i);
			if(v != H && D2H(v)->t == &Tstring){
				D2H(v)->ref++;
				Setmark(D2H(v));
				*(void**)(to+i) = v;
			}
		}
		md[j].from = from;
		D2H(from)->ref++;
		/* now: if nothing else has it, by the next epoch's rootset what it leads to would be garbage */
		Setmark(D2H(from));
		md[j].to = to;		/* the one reference it was made with */
		m->nmade = j+1;
	}
	for(c = k->carry; c < e; c++){
		if(c->code != 'h')
			continue;
		if(!isptr(m->type[0], c->w))
			return "relink: bad types";
		n0 = 0;
		for(j = 0; j < n; j++)
			n0 += k->carry[g[j].nref].o == c->o;
		h = nheapok(sizeof(Array)+n0*IBY2WD);
		if(h == nil)
			return "no memory";
		h->t = &Tarray;
		Tarray.ref++;
		ar = H2D(Array*, h);
		ar->t = &Tptr;
		Tptr.ref++;
		ar->len = n0;
		ar->root = H;
		ar->data = (uchar*)ar+sizeof(Array);
		n0 = 0;
		for(j = 0; j < n; j++)
			if(k->carry[g[j].nref].o == c->o){
				D2H(md[j].to)->ref++;
				((void**)ar->data)[n0++] = md[j].to;
			}
		v = *(void**)(mp+c->w);
		*(void**)(mp+c->w) = ar;
		destroy(v);
	}
	return nil;
}

char*
relink(Relinking *k, char *b, char *said, int nsaid)
{
	char *f[6], *l, *next, *e, *oldpath;
	uchar oh[SHA384dlen], nh[SHA384dlen];
	Carry *c;
	Module *m, *mm;
	int i, n, nc, max, nrel, nact, nmods, nother, ask, longer;
	Walk w;

	next = strchr(b, '\n');
	if(next != nil)
		*next++ = 0;
	nc = tokenize(b, f, 6);
	if(nc < 4 || nc > 5 || hexhash(f[1], oh) < 0 || hexhash(f[2], nh) < 0
	|| (nc == 5 && strcmp(f[4], "loaded") != 0 && strcmp(f[4], "longer") != 0))
		return "relink: path oldhash newhash oldpath";
	oldpath = f[3];
	longer = nc == 5 && f[4][1] == 'o' && f[4][2] == 'n';
	if(nc == 5 && !longer){
		nmods = nother = 0;
		memset(&w, 0, sizeof w);
		for(m = modules; m != nil; m = m->link){
			if(m->path == nil || m->prog == nil || m->newer != nil || m->taken || memcmp(m->hash, nh, SHA384dlen) == 0)
				continue;
			if(memcmp(m->hash, oh, SHA384dlen) == 0)
			{
				nmods++;
				w.m = m;
				eachheap(m->origmp != H ? datas : gather, &w);
			}else if(strcmp(m->path, f[0]) == 0)
				nother++;
		}
		snprint(said, nsaid, "%s: loaded %d in %d; of another version %d\n", f[0], nmods, w.n, nother);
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
		if(tokenize(l, f+1, 5) != 4 || f[1][0] == 0 || strchr("vckarblijtngfyhx", f[1][0]) == nil || f[1][1] != 0){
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
		if(c[nc].code == 'r')
			k->ncall++;
		nc++;
	}
	k->ncarry = nc;
	if(longer){
		e = makelonger(k, f[0], oh, nh);
		relinkfail(k);
		if(e == nil)
			snprint(said, nsaid, "%s: made\n", f[0]);
		return e;
	}
	nrel = nact = nmods = nother = 0;
	e = nil;
	for(i = 0; i < 2 && e == nil; i++){
		e = readfile(k, i == 0 ? f[0] : oldpath, i);
		if(e == nil && memcmp(k->hash[i], i == 0 ? nh : oh, SHA384dlen) != 0)
			e = i == 0 ? "the file is not the new module the list was made for" :
				"the copy is not the old module the list was made for";
	}
	/*
	 * A program that began between the file's coming and this has a module
	 * of its own of the same file.  One may be refused and another not, so
	 * each is tried before any is replaced: then only want of memory can
	 * leave some of them as they were.
	 */
	n = 0;
	memset(&w, 0, sizeof w);
	for(m = modules; m != nil; m = m->link)
		n += isold(m, oh);
	k->nprog = programs(oh);
	if(k->nprog < 0){
		relinkfail(k);
		return "no memory";
	}
	for(k->trying = n > 1; e == nil; k->trying = 0){
		for(m = modules; m != nil && e == nil; m = mm){
			mm = m->link;
			if(!isold(m, oh))
				continue;
			m->ref++;
			k->om = m;
			e = relink1(k, f[0], 0, &ask, &nrel, &nact);
			if(e != nil && ask)
				e = relink1(k, f[0], 1, &ask, &nrel, &nact);
			if(e == nil)
				nmods += !k->trying;
			mm = m->link;
			k->om = nil;
			unload(m);
		}
		if(!k->trying)
			break;
	}
	k->trying = 0;
	if(e == nil && k->md != nil)
		dropmade(k->md);
	k->md = nil;
	for(m = modules; m != nil; m = m->link)
		if(m->path != nil && m->prog != nil && m->newer == nil && !m->taken && strcmp(m->path, f[0]) == 0
		&& memcmp(m->hash, oh, SHA384dlen) != 0 && memcmp(m->hash, nh, SHA384dlen) != 0)
			nother++;
	relinkfail(k);
	snprint(said, nsaid, "%s: replaced %d, by %d links; calls left in the old %d; of another version %d%s%s\n",
		f[0], nmods, nrel, nact, nother, e? ": ": "", e? e: "");
	return e;
}

/* whether what is being loaded is a second of what is running, which needs no signature it has not */
int
relinkold(void *a)
{
	Relinking *k;

	k = a;
	return k->nm != nil && memcmp(k->hash[1], k->om->hash, SHA384dlen) == 0;
}
