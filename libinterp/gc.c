#include "lib9.h"
#include "interp.h"
#include "pool.h"

enum
{
	Quanta		= 50,		/* Allocated blocks to sweep each time slice usually */
	MaxQuanta	= 15*Quanta,
	PTRHASH		= (1<<5)
};

/* the running VM's collector (interp.h, struct Vm): initial values are vm0's in xec.c */
#define	quanta	(VM->quanta)
#define	gce	(VM->gce)
#define	gct	(VM->gct)
#define	marker	(VM->marker)
#define	sweeper	(VM->sweeper)
#define	visit	(VM->visit)
#define	base	(*(Bhdr**)&VM->gcbase)
#define	limit	(*(Bhdr**)&VM->gclimit)
#define	ptr	(*(Bhdr**)&VM->gcptr)

typedef struct Ptrhash Ptrhash;
struct Ptrhash
{
	Heap	*value;
	Ptrhash	*next;
};

	int	mflag;
#define	ptrtab	((Ptrhash**)VM->ptrtab)	/* PTRHASH of them: interp.h's 32 */
#define	ptrfree	(*(Ptrhash**)&VM->ptrfree)

#define	HASHPTR(p)	(((ulong)(p) >> 6) & (PTRHASH - 1))

void
ptradd(Heap *v)
{
	int h;
	Ptrhash *p;

	if ((p = ptrfree) != nil)
		ptrfree = p->next;
	else if ((p = malloc(sizeof (Ptrhash))) == nil)
		error("ptradd malloc");
	h = HASHPTR(v);
	p->value = v;
	p->next = ptrtab[h];
	ptrtab[h] = p;
}

void
ptrdel(Heap *v)
{
	Ptrhash	*p, **l;

	for (l = &ptrtab[HASHPTR(v)]; (p = *l) != nil; l = &p->next) {
		if (p->value == v) {
			*l = p->next;
			p->next = ptrfree;
			ptrfree = p;
			return;
		}
	}
	/* ptradd must have failed */
}

static void
ptrmark(void)
{
	int	i;
	Heap	*h;
	Ptrhash	*p;

	for (i = 0; i < PTRHASH; i++) {
		for (p = ptrtab[i]; p != nil; p = p->next) {
			h = p->value;
			Setmark(h);
		}
	}
}

void
noptrs(Type *t, void *vw)
{
	USED(t);
	USED(vw);
}

#define	markdepth	(VM->markdepth)	/* the running VM's */

/* code simpler with a depth search compared to a width search*/
void
markheap(Type *t, void *vw)
{
	Heap *h;
	uchar *p;
	int i, c, m;
	WORD **w, **q;
	Type *t1;

	if(t == nil || t->np == 0)
		return;

	markdepth++;
	w = (WORD**)vw;
	p = t->map;
	for(i = 0; i < t->np; i++) {
		c = *p++;
		if(c != 0) {
			q = w;
			for(m = 0x80; m != 0; m >>= 1) {
				if((c & m) && *q != H) {
					h = D2H(*q);
					Setmark(h);
					if(h->color == propagator && --visit >= 0 && markdepth < 64){
						gce--;
						h->color = mutator;
						if((t1 = h->t) != nil)
							t1->mark(t1, H2D(void*, h));
					}
				}
				q++;
			}
		}
		w += 8;
	}
	markdepth--;
}

/*
 * This routine should be modified to be incremental, but how?
 */
void
markarray(Type *t, void *vw)
{
	int i;
	Heap *h;
	uchar *v;
	Array *a;

	USED(t);

	a = vw;
	t = a->t;
	if(a->root != H) {
		h = D2H(a->root);
		Setmark(h);
	}

	if(t->np == 0)
		return;

	v = a->data;
	for(i = 0; i < a->len; i++) {
		markheap(t, v);
		v += t->size;
	}
	visit -= a->len;
}

void
marklist(Type *t, void *vw)
{
	List *l;
	Heap *h;

	USED(t);

	/*
	 * The whole list at once, as markarray does an array, charged to
	 * the quantum. It stopped when the quantum ran out and left the
	 * next cell propagator, to be taken up when the sweep reached it;
	 * but a list made by prepending has its cells below its head,
	 * behind the sweep, so a list went one quantum's cells a traversal
	 * and an epoch took as many traversals as the longest list has
	 * quanta: with wm/osk's lexicon in the heap, some 57.
	 *
	 * A cell already the mutator's colour has been marked, or was made
	 * this epoch by cons(), which marks the tail it is given; a list
	 * does not change after, so the rest is seen to and the walk stops.
	 */
	l = vw;
	markheap(l->t, l->data);
	for(;;) {
		l = l->tail;
		if(l == H)
			return;
		h = D2H(l);
		if(h->color == mutator)
			return;
		gce--;
		h->color = mutator;
		markheap(l->t, l->data);
		visit--;
	}
}


/*
 * Is v garbage that the sweep is about to free, or part way through
 * freeing?  A block left the sweeper's colour was not marked in all of
 * the last epoch: no program can reach it, and none will again.  It is
 * for the kernel's own pointers to objects it does not keep (devsrv's
 * to a served file's channels).  Those are told when the object is
 * freed, but the sweep frees blocks in the order of their addresses
 * and lets programs run in between, so what the object points to (a
 * channel's buffer) may have gone before it.  The VM is held.
 */
int
gccondemned(void *v)
{
	return D2H(v)->color == sweeper;
}

static void
rootset(Prog *root)
{
	Heap *h;
	Type *t;
	Frame *f;
	Module *m;
	Stkext *sx;
	Modlink *ml;
	uchar *fp, *sp, *ex, *mp;

	mutator = gccolor % 3;
	marker = (gccolor-1)%3;
	sweeper = (gccolor-2)%3;

	while(root != nil) {
		ml = root->reg.M;
		h = D2H(ml);
		Setmark(h);
		mp = ml->MP;
		if(mp != H) {
			h = D2H(mp);
			Setmark(h);
		}

		sp = root->reg.SP;
		ex = root->reg.EX;
		while(ex != nil) {
			sx = (Stkext*)ex;
			fp = sx->reg.tos.fu;
			while(fp != sp) {
				f = (Frame*)fp;
				t = f->t;
				if(t == nil)
					t = sx->reg.TR;
				fp += t->size;
				t->mark(t, f);
				ml = f->mr;
				if(ml != nil) {
					h = D2H(ml);
					Setmark(h);
					mp = ml->MP;
					if(mp != H) {
						h = D2H(mp);
						Setmark(h);
					}
				}
			}
			ex = sx->reg.EX;
			sp = sx->reg.SP;
		}

		root = root->next;
	}

	/* the module OP(ret) is holding for release (xec.c) */
	ml = retpending;
	if(ml != nil) {
		h = D2H(ml);
		Setmark(h);
		mp = ml->MP;
		if(mp != H) {
			h = D2H(mp);
			Setmark(h);
		}
	}

	for(m = modules; m != nil; m = m->link) {
		if(m->origmp != H) {
			h = D2H(m->origmp);
			Setmark(h);
		}
	}

	ptrmark();
}

static int
okbhdr(Bhdr *b)
{
	if(b == nil)
		return 0;
	switch(b->magic) {
	case MAGIC_A:
	case MAGIC_F:
	case MAGIC_E:
	case MAGIC_I:
		return 1;
	}
	return 0;
}

static void
domflag(Heap *h)
{
	int i;
	Module *m;

	print("sweep h=0x%lux t=0x%lux c=%d", (ulong)h, (ulong)h->t, h->color);
	for(m = modules; m != nil; m = m->link) {
		for(i = 0; i < m->ntype; i++) {
			if(m->type[i] == h->t) {
				print(" module %s desc %d", m->name, i);
				break;
			}
		}
	}
	print("\n");
	if(mflag > 1)
		abort();
}

/*
 * What the last whole traversal found propagator, by type: an epoch ends
 * only at a traversal that finds none, so whatever is here traversal
 * after traversal is what keeps the epoch from ending.  Read through
 * /dev/heaptypes (heapaudit.c).  A diagnostic, kept for one VM's
 * collector at a time.
 */
enum { Ngcprop = 16 };
Type*	gcproptype[Ngcprop];
ulong	gcpropn[Ngcprop];
ulong	gcproptot, gcpropother;
static Type*	curproptype[Ngcprop];
static ulong	curpropn[Ngcprop];
static ulong	curproptot, curpropother;

static void
propnote(Type *t)
{
	int i;

	curproptot++;
	for(i = 0; i < Ngcprop; i++){
		if(curproptype[i] == t){
			curpropn[i]++;
			return;
		}
		if(curproptype[i] == nil){
			curproptype[i] = t;
			curpropn[i] = 1;
			return;
		}
	}
	curpropother++;
}

static void
propdone(void)
{
	int i;

	for(i = 0; i < Ngcprop; i++){
		gcproptype[i] = curproptype[i];
		gcpropn[i] = curpropn[i];
		curproptype[i] = nil;
		curpropn[i] = 0;
	}
	gcproptot = curproptot;
	gcpropother = curpropother;
	curproptot = curpropother = 0;
}

int	gcpending;
void	(*gcafter)(void);

static void	rungc1(Prog**);

void
rungc(Prog **head)	/* the VM's list of Progs */
{
	rungc1(head);
	/* the files it found to close, now that nothing of the sweep is held (interp.h) */
	gcidle();
}

static void
rungc1(Prog **head)
{
	Type *t;
	Heap *h;
	Bhdr *b;
	int halted;

	gcnruns++;
	if(gchalt) {
		gchalted++;
		return;
	}
	if(base == nil) {
		b = poolchain(heapmem);
		if(b == nil)
			return;		/* nothing allocated yet: a VM's pool before its first object (#944) */
		gcsweeps++;
		base = b;
		ptr = b;
		limit = B2LIMIT(b);
	}

	/* Chain broken ? */
	if(!okbhdr(ptr)) {
		base = nil;
		gcbroken++;
		return;
	}

	/*
	 * A free routine may let the VM go (freedrawimage waits for its
	 * display's lock), and when it has it back a Prog may be part way
	 * through destroying something, and have let the VM go in its turn:
	 * gchalt says so, as it does above.  To go on would mark or sweep
	 * what is half gone, or at the end of an epoch take roots from a
	 * stack being freed (rootset), so the pass ends here, at the next
	 * block.  One ended so at the last block has not finished the
	 * iteration: nprop is kept, and the next pass begins it again.
	 */
	halted = 0;
	for(visit = quanta; visit > 0; ) {
		if(ptr->magic == MAGIC_A) {
			visit--;
			gct++;
			gcinspects++;
			h = B2D(ptr);
			t = h->t;
			if(h->color == propagator) {
				gce--;
				propnote(t);
				h->color = mutator;
				if(t != nil)
					t->mark(t, H2D(void*, h));
			}
			else
			if(h->color == sweeper) {
				gce++;
				if(0 && mflag)
					domflag(h);
				if(heapmonitor != nil)
					heapmonitor(2, h, 0);
				if(t != nil) {
					gclock();
					t->free(h, 1);
					gcunlock();
					freetype(t);
				}
				gcdestroys++;
				poolfree(heapmem, h);
				halted = gchalt;
			}
		}
		ptr = B2NB(ptr);
		if(ptr >= limit) {
			base = base->clink;
			if(base == nil)
				break;
			ptr = base;
			limit = B2LIMIT(base);
		}
		if(halted)
			break;
	}

	quanta = (MaxQuanta+Quanta)/2 + ((MaxQuanta-Quanta)/20)*((100*gce)/gct);
	if(quanta < Quanta)
		quanta = Quanta;
	if(quanta > MaxQuanta)
		quanta = MaxQuanta;

	if(base != nil || halted)		/* Completed this iteration ? */
		return;
	propdone();
	if(nprop == 0) {	/* Completed the epoch ? */
		gcepochs++;
		gccolor++;
		/*
		 * The first Prog now: the one that was first when the pass
		 * began may have exited while a free routine let the VM go.
		 */
		rootset(*head);
		gce = 0;
		gct = 1;
		return;
	}
	nprop = 0;
}
