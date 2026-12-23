#include "dat.h"
#include "fns.h"
#include "interp.h"
#include "error.h"
#ifndef _WIN32
#include "sys/mman.h"
#endif

enum
{
	MAXPOOL		= 4
};

#define left	u.s.bhl
#define right	u.s.bhr
#define fwd	u.s.bhf
#define prev	u.s.bhv
#define parent	u.s.bhp

#define RESERVED	512*1024

/*
 * What a restricted Prog (prog(3)) may not take of a pool: an eighth
 * of it, and at least RESERVED.  It was RESERVED alone, half a
 * megabyte of a gigabyte heap, which a browser, a window manager and a
 * shell could not live on while a page's script held the rest.
 */
#define	RESSIZE(max)	((max)/8 > RESERVED? (max) - (max)/8: (max) - RESERVED)

struct Pool
{
	char*	name;
	int	pnum;
	ulong	maxsize;
	int	quanta;
	int	chunk;
	int	monitor;
	ulong	ressize;	/* restricted size */
	ulong	cursize;
	ulong	arenasize;
	ulong	hw;
	Lock	l;
	Bhdr*	root;
	Bhdr*	chain;
	ulong	nalloc;
	ulong	nfree;
	int	nbrk;
	int	lastfree;
	ulong	nfail;		/* allocations refused, for poolnomem */
	void	(*move)(void*, void*);
};

void*	initbrk(ulong);

struct
{
	int	n;
	Pool	pool[MAXPOOL];
	/* Lock l; */
} table = {
	3,
	{
		/* quanta must be 127 for 64-bit (5 pointers + allocpc/reallocpc = 64 bytes min) */
		{ "main",  0, 	512*1024*1024, 127,  512*1024, 0, RESSIZE(512*1024*1024) },
		{ "heap",  1, 	512*1024*1024, 127,  512*1024, 0, RESSIZE(512*1024*1024) },
		{ "image", 2,   256*1024*1024+256, 127, 4*1024*1024, 1, RESSIZE(256*1024*1024+256) },
	}
};

Pool*	mainmem = &table.pool[0];
Pool*	heappool = &table.pool[1];	/* vm0's; heapmem is the running VM's (interp.h) */
Pool*	imagmem = &table.pool[2];

static void _auditmemloc(char *, void *);
void (*auditmemloc)(char *, void *) = _auditmemloc;
static void _poolfault(void *, char *, ulong);
void (*poolfault)(void *, char *, ulong) = _poolfault;

/*	non tracing
 *
enum {
	Npadlong	= 0,
	MallocOffset = 0,
	ReallocOffset = 0
};
 *
 */

enum {
	Maxblock	= 1024*1024*1024,	/* no block is this big: for sanity and to avoid overflow */
};

/* tracing */
enum {
	Npadlong	= 2,
	MallocOffset = 0,
	ReallocOffset = 1
};

enum {
	Monitor = 1
};

void	(*memmonitor)(int, ulong, ulong, ulong) = nil;
#define	MM(v,pc,base,size)	if(!Monitor || memmonitor==nil){} else memmonitor((v),(pc),(base),(size))

#define CKLEAK	0
int	ckleak;
#define	ML(v, sz, pc)	if(CKLEAK && ckleak && v){ if(sz) fprint(2, "%lux %lux %lux\n", (ulong)v, (ulong)sz, (ulong)pc); else fprint(2, "%lux\n", (ulong)v); }

int
memusehigh(void)
{
	return 	mainmem->cursize > mainmem->ressize ||
			heapmem->cursize > heapmem->ressize;
}

int
memlow(void)
{
	return heapmem->cursize > (heapmem->maxsize)/2;
}

/*
 * Whether the scheduler's pass n should run the collector because the
 * heap is filling: every pass past three quarters of it, one pass in
 * eight past half.  Every pass past half had the collector marking the
 * whole heap again and again while a large program ran, three quarters
 * of the CPU on a web page with a 400 MB JavaScript realm.
 */
/*
 * How much the heap has been used: its allocations and frees so far.
 * The idle collector compares it with what it was when it last went
 * round the whole heap, and does not go round again while nothing has
 * changed.
 */
ulong
heapactivity(void)
{
	return heapmem->nalloc + heapmem->nfree;
}

/*
 * How many objects the heap holds: what a round of the collector goes
 * round.  The idle collector measures a change in the heap against it.
 */
ulong
heaplive(void)
{
	return heapmem->nalloc - heapmem->nfree;
}

int
memlowpass(int n)
{
	ulong cur, max;

	cur = heapmem->cursize;
	max = heapmem->maxsize;
	if(cur > max/4*3)
		return 1;
	if(cur > max/2)
		return (n & 7) == 0;
	return 0;
}

int
poolsetsize(char *s, ulong size)
{
	int i;

	for(i = 0; i < table.n; i++) {
		if(strcmp(table.pool[i].name, s) == 0) {
			/*
			 * A pool smaller than its reserve cannot run: say which
			 * and how small is too small. It was "not enough memory"
			 * and nothing more, with ressize already wrapped round.
			 */
			if(size < RESERVED)
				panic("pool %s: -p%s=%lud is less than its reserve of %d bytes; give it more",
					s, s, size, RESERVED);
			table.pool[i].maxsize = size;
			table.pool[i].ressize = RESSIZE(size);
			return 1;
		}
	}
	return 0;
}

void
poolimmutable(void *v)
{
	Bhdr *b;

	D2B(b, v);
	b->magic = MAGIC_I;
}

void
poolmutable(void *v)
{
	Bhdr *b;

	D2B(b, v);
	b->magic = MAGIC_A;
	((Heap*)v)->color = mutator;
}

char*
poolname(Pool *p)
{
	return p->name;
}

Bhdr*
poolchain(Pool *p)
{
	return p->chain;
}

void
pooldel(Pool *p, Bhdr *t)
{
	Bhdr *s, *f, *rp, *q;

	if(t->parent == nil && p->root != t) {
		t->prev->fwd = t->fwd;
		t->fwd->prev = t->prev;
		return;
	}

	if(t->fwd != t) {
		f = t->fwd;
		s = t->parent;
		f->parent = s;
		if(s == nil)
			p->root = f;
		else {
			if(s->left == t)
				s->left = f;
			else
				s->right = f;
		}

		rp = t->left;
		f->left = rp;
		if(rp != nil)
			rp->parent = f;
		rp = t->right;
		f->right = rp;
		if(rp != nil)
			rp->parent = f;

		t->prev->fwd = t->fwd;
		t->fwd->prev = t->prev;
		return;
	}

	if(t->left == nil)
		rp = t->right;
	else {
		if(t->right == nil)
			rp = t->left;
		else {
			f = t;
			rp = t->right;
			s = rp->left;
			while(s != nil) {
				f = rp;
				rp = s;
				s = rp->left;
			}
			if(f != t) {
				s = rp->right;
				f->left = s;
				if(s != nil)
					s->parent = f;
				s = t->right;
				rp->right = s;
				if(s != nil)
					s->parent = rp;
			}
			s = t->left;
			rp->left = s;
			s->parent = rp;
		}
	}
	q = t->parent;
	if(q == nil)
		p->root = rp;
	else {
		if(t == q->left)
			q->left = rp;
		else
			q->right = rp;
	}
	if(rp != nil)
		rp->parent = q;
}

void
pooladd(Pool *p, Bhdr *q)
{
	int size;
	Bhdr *tp, *t;

	q->magic = MAGIC_F;

	q->left = nil;
	q->right = nil;
	q->parent = nil;
	q->fwd = q;
	q->prev = q;

	t = p->root;
	if(t == nil) {
		p->root = q;
		return;
	}

	size = q->size;

	tp = nil;
	while(t != nil) {
		if(size == t->size) {
			q->prev = t->prev;
			q->prev->fwd = q;
			q->fwd = t;
			t->prev = q;
			return;
		}
		tp = t;
		if(size < t->size)
			t = t->left;
		else
			t = t->right;
	}

	q->parent = tp;
	if(size < tp->size)
		tp->left = q;
	else
		tp->right = q;
}

static void*
dopoolalloc(Pool *p, ulong asize, ulong pc)
{
	Bhdr *q, *t;
	int alloc, ldr, ns, frag;
	int osize, size;

	if(asize >= 1024*1024*1024)	/* for sanity and to avoid overflow */
		return nil;
	size = asize;
	osize = size;
	size = (size + BHDRSIZE + p->quanta) & ~(p->quanta);

	lock(&p->l);
	p->nalloc++;

	t = p->root;
	q = nil;
	while(t) {
		if(t->size == size) {
			t = t->fwd;
			pooldel(p, t);
			t->magic = MAGIC_A;
			p->cursize += t->size;
			if(p->cursize > p->hw)
				p->hw = p->cursize;
			unlock(&p->l);
			if(p->monitor)
				MM(p->pnum, pc, (ulong)B2D(t), size);
			return B2D(t);
		}
		if(size < t->size) {
			q = t;
			t = t->left;
		}
		else
			t = t->right;
	}
	if(q != nil) {
		pooldel(p, q);
		q->magic = MAGIC_A;
		frag = q->size - size;
		if(frag < (size>>2) && frag < 0x8000) {
			p->cursize += q->size;
			if(p->cursize > p->hw)
				p->hw = p->cursize;
			unlock(&p->l);
			if(p->monitor)
				MM(p->pnum, pc, (ulong)B2D(q), size);
			return B2D(q);
		}
		/* Split */
		ns = q->size - size;
		q->size = size;
		B2T(q)->hdr = q;
		t = B2NB(q);
		t->size = ns;
		B2T(t)->hdr = t;
		pooladd(p, t);
		p->cursize += q->size;
		if(p->cursize > p->hw)
			p->hw = p->cursize;
		unlock(&p->l);
		if(p->monitor)
			MM(p->pnum, pc, (ulong)B2D(q), size);
		return B2D(q);
	}

	ns = p->chunk;
	if(size > ns)
		ns = size;
	ldr = p->quanta+1;

	alloc = ns+ldr+ldr;
	p->arenasize += alloc;
	if(p->arenasize > p->maxsize) {
		p->arenasize -= alloc;
		ns = p->maxsize-p->arenasize-ldr-ldr;
		ns &= ~p->quanta;
		if (ns < size) {
			if(poolcompact(p)) {
				unlock(&p->l);
				return dopoolalloc(p, osize, pc);
			}

			unlock(&p->l);
			return nil;	/* reported by the caller, poolnomem */
		}
		alloc = ns+ldr+ldr;
		p->arenasize += alloc;
	}

	p->nbrk++;
#ifdef _WIN32
	/* Windows: os.c provides sbrk() via VirtualAlloc */
	t = (Bhdr *)sbrk(alloc);
	if(t == (void*)-1) {
#elif defined(__APPLE__)
	/* macOS ARM64 hardened runtime doesn't allow PROT_EXEC without entitlements */
	t = (Bhdr *) mmap(0, alloc, PROT_READ|PROT_WRITE, MAP_PRIVATE|MAP_ANON, -1, 0);
	if(t == (void*)-1) {
#else
	t = (Bhdr *) mmap(0, alloc, PROT_READ|PROT_WRITE, MAP_PRIVATE|MAP_ANONYMOUS, -1, 0);
	if(t == (void*)-1) {
#endif
		p->nbrk--;
		unlock(&p->l);
		return nil;
	}
#ifdef __NetBSD__
	/* Align allocations to 16 bytes */
	{
		const size_t off = __builtin_offsetof(struct Bhdr, u.data)
					+ Npadlong*sizeof(ulong);
		struct assert_align {
			unsigned int align_ok : (off % 8 == 0) ? 1 : -1;
		};

		const ulong align = (off - 1) % 16;
		t = (Bhdr *)(((ulong)t + align) & ~align);
	}
#else
	/* Double alignment */
	t = (Bhdr *)(((ulong)t + 7) & ~7);
#endif
	if(p->chain != nil && (char*)t-(char*)B2LIMIT(p->chain)-ldr == 0){
		/* can merge chains */
		if(0)print("merging chains %p and %p in %s\n", p->chain, t, p->name);
		q = B2LIMIT(p->chain);
		q->magic = MAGIC_A;
		q->size = alloc;
		B2T(q)->hdr = q;
		t = B2NB(q);
		t->magic = MAGIC_E;
		p->chain->csize += alloc;
		p->cursize += alloc;
		unlock(&p->l);
		poolfree(p, B2D(q));		/* for backward merge */
		return poolalloc(p, osize);
	}
	
	t->magic = MAGIC_E;		/* Make a leader */
	t->size = ldr;
	t->csize = ns+ldr;
	t->clink = p->chain;
	p->chain = t;
	B2T(t)->hdr = t;
	t = B2NB(t);

	t->magic = MAGIC_A;		/* Make the block we are going to return */
	t->size = size;
	B2T(t)->hdr = t;
	q = t;

	ns -= size;			/* Free the rest */
	if(ns > 0) {
		q = B2NB(t);
		q->size = ns;
		B2T(q)->hdr = q;
		pooladd(p, q);
	}
	B2NB(q)->magic = MAGIC_E;	/* Mark the end of the chunk */

	p->cursize += t->size;
	if(p->cursize > p->hw)
		p->hw = p->cursize;
	unlock(&p->l);
	if(p->monitor)
		MM(p->pnum, pc, (ulong)B2D(t), size);
	return B2D(t);
}

/*
 * Where in the program a pc is, for poolnomem: set by the host (Linux:
 * the image and offset addr2line takes), else the bare pc.
 */
char*	(*poolpcwhere)(ulong, char*, int) = nil;

/* The largest free block: the free tree is ordered by size.  Under p->l. */
static ulong
poolbiggest(Pool *p)
{
	Bhdr *t;
	ulong big;

	big = 0;
	for(t = p->root; t != nil; t = t->right)
		big = t->size;
	return big;
}

extern Proc *vmowner;

/*
 * the Limbo code that asked, when the VM's own proc did: its module, and
 * in the interpreter the instruction, which R.PC has passed (resolve it
 * with the module's .sbl)
 */
static void
limbowhere(char *buf, int n)
{
	Module *m;

	buf[0] = 0;
	if(vmowner != up || R.M == nil || (m = R.M->m) == nil || m->name == nil)
		return;
	if(m->name[0] == '$')	/* a built-in module, in C */
		snprint(buf, n, "; asked by %s", m->name);
	else if(R.M->compiled || R.PC == nil || R.M->prog == nil)
		snprint(buf, n, "; asked by %s (compiled)", m->name);
	else
		snprint(buf, n, "; asked by %s at pc %ld", m->name, (long)(R.PC - R.M->prog) - 1);
}

/*
 * An allocation refused: say how much, why, for whom, and how the pool
 * stood, so that an "out of memory" with a pool nearly empty (INFR-472)
 * tells an oversized request from a full or fragmented pool.  The first
 * ten are reported, then every thousandth, so a degraded system that
 * keeps asking cannot fill its log.
 */
static void
poolnomem(Pool *p, ulong size, ulong pc, char *why)
{
	char where[128], limbo[128];
	ulong n, cur, arena, big;

	lock(&p->l);
	n = ++p->nfail;
	cur = p->cursize;
	arena = p->arenasize;
	big = poolbiggest(p);
	unlock(&p->l);
	if(n > 10 && n % 1000 != 0)
		return;
	if(poolpcwhere == nil || poolpcwhere(pc, where, sizeof(where)) == nil)
		snprint(where, sizeof(where), "pc %#lux", pc);
	limbowhere(limbo, sizeof(limbo));
	print("pool %s: cannot allocate %lud bytes (%s) for %s: cursize %lud arenasize %lud maxsize %lud largest free %lud%s; refusal %lud%s\n",
		p->name, size, why, where, cur, arena, p->maxsize, big, limbo, n,
		n == 10? ", now reporting every 1000th": "");
}


/*
 * experiment: allocations by Progs that are not restricted.  Each of
 * Auditbig or more, and one in each Auditsamp bytes, with its stack.
 * And those whose flag is asked of the wrong Prog (the VM let go).
 */
int	memaudit;
enum { Auditbig = 64*1024, Auditsamp = 1024*1024 };
extern int progstack(REG*, int, char*, int, long);
static void
audit(Pool *p, ulong asize, Prog *prog, int restr)
{
	static char buf[4096];
	static ulong acc[4];
	static ulong wn[4][2], wb[4][2], wnext;
	static ulong rel[4];
	Prog *own;
	char *kind;
	int n, r;

	if(up == nil)
		return;
	if(up->type == Interp && up->iprog != nil){
		own = up->iprog;
		r = (own->flags&Prestricted) != 0;
		__sync_fetch_and_add(&rel[p->pnum], asize);
		if(r != restr){
			__sync_fetch_and_add(&wn[p->pnum][r], 1);
			__sync_fetch_and_add(&wb[p->pnum][r], asize);
			if(asize >= Auditbig){
				char w[256];
				n = snprint(w, sizeof(w), "AUDITWRONG pool %s size %lud owner %d restricted %d asked %d\n", p->name, asize, own->pid, r, prog != nil? prog->pid: -1);
				write(2, w, n);
			}
		}
		return;
	}
	if(vmowner != up || prog == nil || restr || up->type != Interp || R.M == nil || R.M->m == nil || R.FP == nil)
		return;
	kind = nil;
	if(asize >= Auditbig)
		kind = "big";
	acc[p->pnum] += asize;
	if(acc[p->pnum] >= Auditsamp){
		acc[p->pnum] %= Auditsamp;
		kind = kind != nil? "bigsamp": "samp";
	}
	if(kind == nil)
		return;
	n = snprint(buf, 200, "AUDIT %s %s %lud %d %s\n", kind, p->name, asize, prog->pid, R.M->m->name? R.M->m->name: "?");
	n += progstack(&R, Prelease, buf+n, sizeof(buf)-n-20, 0);
	n += snprint(buf+n, sizeof(buf)-n, "AUDITEND\n");
	write(2, buf, n);
}

static void*
pallocpc(Pool *p, ulong asize, ulong pc)
{
	Prog *prog;
	void *v;
	char *why;

	int restr;

	prog = currun();
	if(getenv("FIXATTR") != nil && up != nil && up->type == Interp && up->iprog != nil)
		prog = up->iprog;
	restr = prog != nil && prog->flags&Prestricted;
	if(memaudit)
		audit(p, asize, prog, restr);
	/* the request counts: a Prog under the mark by a byte took as much
	 * as it asked for, the reserve with it (page-fuzz 962448) */
	if(restr && (asize > p->ressize || p->cursize > p->ressize - asize)){
		poolnomem(p, asize, pc, "restricted Prog, pool past its reserve");
		return nil;
	}
	v = dopoolalloc(p, asize, pc);
	if(v == nil){
		/* a restricted Prog's refusal says so, whatever the reason:
		 * it is the Prog's, not the system's */
		if(asize >= 1024*1024*1024)
			why = restr? "over the 1GB limit on one block, restricted Prog": "over the 1GB limit on one block";
		else if(p->arenasize + asize > p->maxsize)
			why = restr? "beyond the pool's maxsize, restricted Prog": "beyond the pool's maxsize";
		else
			why = restr? "host refused memory, restricted Prog": "host refused memory";
		poolnomem(p, asize, pc, why);
	}
	return v;
}

void *
poolalloc(Pool *p, ulong asize)
{
	return pallocpc(p, asize, getcallerpc(&p));
}

/*
 * Who freed a block, kept in it while it is free, past the free tree's
 * pointers: the code that freed it and, for the Dis heap, the Prog it
 * ran for.  A block freed a second time (alloc:D2B ... in free blk)
 * then says where the first free came from (_auditmemloc's report), which
 * the second's own pc does not.
 */
#define	Bhdrdata	((ulong)((Bhdr*)0)->u.data)
#define	Freedpc	((Bhdrdata + 5*sizeof(Bhdr*))/sizeof(ulong))
#define	Freedmin	((Freedpc+2)*sizeof(ulong) + sizeof(Btail))

void
poolfree(Pool *p, void *v)
{
	poolfreepc(p, v, getcallerpc(&p), 0);
}

void
poolfreepc(Pool *p, void *v, ulong pc, ulong who)
{
	Bhdr *b, *c;
	Bhdr **gcp;

	D2B(b, v);
	if(b->size >= Freedmin){
		((ulong*)b)[Freedpc] = pc;
		((ulong*)b)[Freedpc+1] = who;
	}
	gcp = (Bhdr**)&VM->gcptr;	/* the collector's place in its sweep (gc.c): moved off a block absorbed here */
	if(p->monitor)
		MM(p->pnum|(1<<8), pc, (ulong)v, b->size);

	lock(&p->l);
	p->nfree++;
	p->cursize -= b->size;
	c = B2NB(b);
	if(c->magic == MAGIC_F) {	/* Join forward */
		if(c == *gcp)
			*gcp = b;
		pooldel(p, c);
		c->magic = 0;
		b->size += c->size;
		B2T(b)->hdr = b;
	}

	c = B2PT(b)->hdr;
	if(c->magic == MAGIC_F) {	/* Join backward */
		if(b == *gcp)
			*gcp = c;
		pooldel(p, c);
		b->magic = 0;
		c->size += b->size;
		b = c;
		B2T(b)->hdr = b;
	}
	pooladd(p, b);
	unlock(&p->l);
}

static void*
dopoolrealloc(Pool *p, void *v, ulong size, ulong pc)
{
	Bhdr *b;
	void *nv;
	int osize;

	if(size >= 1024*1024*1024){	/* for sanity and to avoid overflow */
		poolnomem(p, size, pc, "over the 1GB limit on one block");
		return nil;
	}
	if(size == 0){
		poolfree(p, v);
		return nil;
	}
	osize = 0;	/* read only when v != nil, which sets it */
	if(v != nil){
		lock(&p->l);
		D2B(b, v);
		osize = b->size - BHDRSIZE;
		unlock(&p->l);
		if(osize >= size)
			return v;
	}
	nv = pallocpc(p, size, pc);
	if(nv != nil && v != nil){
		memmove(nv, v, osize);
		poolfree(p, v);
	}
	return nv;
}

void *
poolrealloc(Pool *p, void *v, ulong size)
{
	return dopoolrealloc(p, v, size, getcallerpc(&p));
}

ulong
poolmsize(Pool *p, void *v)
{
	Bhdr *b;
	ulong size;

	if(v == nil)
		return 0;
	lock(&p->l);
	D2B(b, v);
	size = b->size - BHDRSIZE;
	unlock(&p->l);
	return size;
}

static ulong
poolmax(Pool *p)
{
	Bhdr *t;
	ulong size;

	lock(&p->l);
	size = p->maxsize - p->cursize;
	t = p->root;
	if(t != nil) {
		while(t->right != nil)
			t = t->right;
		if(size < t->size)
			size = t->size;
	}
	if(size >= BHDRSIZE)
		size -= BHDRSIZE;
	unlock(&p->l);
	return size;
}

ulong
poolmaxsize(void)
{
	int i;
	ulong total;

	total = 0;
	for(i = 0; i < nelem(table.pool); i++)
		total += table.pool[i].maxsize;
	return total;
}

int
poolread(char *va, int count, ulong offset)
{
	Pool *p;
	int n, i, signed_off;

	n = 0;
	signed_off = offset;
	for(i = 0; i < table.n; i++) {
		p = &table.pool[i];
		n += snprint(va+n, count-n, "%11lud %11lud %11lud %11lud %11lud %11d %11lud %s\n",
			p->cursize,
			p->maxsize,
			p->hw,
			p->nalloc,
			p->nfree,
			p->nbrk,
			poolmax(p),
			p->name);

		if(signed_off > 0) {
			signed_off -= n;
			if(signed_off < 0) {
				memmove(va, va+n+signed_off, -signed_off);
				n = -signed_off;
			}
			else
				n = 0;
		}

	}
	return n;
}

#ifdef SANMALLOC
/*
 * A sanitizer build (-DSANMALLOC, with -fsanitize=address): C's own
 * allocations go to the C library's allocator, the sanitizer's, which
 * knows each block's bounds and lifetime; a pool knows neither, so an
 * overrun or a use after free in the kernel's C went unseen. Only
 * mainmem goes: the Dis heap and images stay in their pools, which the
 * collector and the draw code walk. Inferno's malloc zero-fills: run
 * with ASAN_OPTIONS=malloc_fill_byte=0:max_malloc_fill_size=2147483647
 * so the sanitizer's does too (tools/sanemu sets it).
 */
void*
smalloc(size_t size)
{
	void *v;

	v = calloc(1, size != 0? size: 1);
	if(v == nil)
		panic("smalloc: out of memory allocating %lud bytes", (ulong)size);
	return v;
}

/*
 * As the pools' (below): kproc and addprog wait with it for memory. Here
 * malloc fails only when the host has none, and it is waited for the
 * same way. Missing, the sanitizer build did not link.
 */
void
waitmem(void)
{
	if(up != nil)
		osenter();
	osmillisleep(100);
	if(up != nil)
		osleave();
}

void*
kmalloc(size_t size)
{
	return calloc(1, size != 0? size: 1);
}

void*
mallocz(ulong size, int clr)
{
	if(clr)
		return calloc(1, size != 0? size: 1);
	return malloc(size != 0? size: 1);
}

void
setmalloctag(void *v, ulong pc)
{
	USED(v);
	USED(pc);
}

ulong
getmalloctag(void *v)
{
	USED(v);
	return ~0;
}

void
setrealloctag(void *v, ulong pc)
{
	USED(v);
	USED(pc);
}

ulong
getrealloctag(void *v)
{
	USED(v);
	return ~0;
}

#ifdef _WIN32
/* the C runtime's, which MSVC's AddressSanitizer answers for its blocks */
extern size_t _msize(void*);
#define	malloc_usable_size	_msize
#else
extern size_t malloc_usable_size(void*);
#endif

ulong
msize(void *v)
{
	if(v == nil)
		return 0;
	return malloc_usable_size(v);
}

#else

static int smallocwarned;

/*
 * A must-have allocation refused: say so once, and wait a moment for
 * something to free memory. Uninterruptible; for callers that can raise
 * no error (kproc, addprog). smalloc is the interruptible one.
 */
void
waitmem(void)
{
	if(smallocwarned++ == 0)
		print("pool %s exhausted, waiting (-p%s= too small?)\n", mainmem->name, mainmem->name);
	if(up != nil)
		osenter();
	osmillisleep(100);
	if(up != nil)
		osleave();
}

void*
smalloc(size_t size)
{
	void *v;
	int retries;

	/*
	 * Waited for, for as long as it takes, as the native kernel's
	 * smalloc waits: what is needed is freed when something exits or
	 * is killed. It panicked after ten seconds, and a main pool set
	 * too small (-pmain, anyone's to set) took the whole emulator down
	 * at the first busy moment (tools/sysfuzz -P). The wait says so
	 * once, so a pool too small for what is run is not a silent hang,
	 * and a kill of the Prog waiting interrupts it, as a kill
	 * interrupts any sleep, where there is an error label to take it.
	 */
	/*
	 * but not for a size no pool gives: that wait had no end. It is
	 * an error where there is someone to take it.
	 */
	if(size >= Maxblock){
		if(up != nil && up->nerr > 0)
			error(Enomem);
		panic("smalloc: %lud bytes asked for, pc=%#lux", (ulong)size, getcallerpc(&size));
	}
	for(retries = 0;; retries++){
		v = malloc(size);
		if(v != nil)
			break;
		if(retries == 0 && smallocwarned++ == 0)
			print("pool %s exhausted, waiting (-p%s= too small?)\n",
				mainmem->name, mainmem->name);
		if(up != nil && up->nerr > 0){
			lock(&up->rlock);
			if(up->killed || up->swipend || up->intpend){
				up->killed = 0;
				up->swipend = 0;
				up->intpend = 0;
				unlock(&up->rlock);
				error(Eintr);
			}
			unlock(&up->rlock);
		}
		osenter();
		osmillisleep(100);
		osleave();
	}
	setmalloctag(v, getcallerpc(&size));
	setrealloctag(v, 0);
	return v;
}

/*
 * A size no block has, asked of the main pool. The pools refuse a block
 * of a gigabyte or more, but were asked only after the tag words were
 * added to the size: a size within sixteen bytes of the top of a ulong
 * (malloc(-1), which is what a negative int from a program is) came out
 * as a few bytes, was given, and was then zeroed for the size asked:
 * every byte after it, to the end of memory.
 */
static int
toobig(size_t size, ulong pc)
{
	if(size < Maxblock)
		return 0;
	poolnomem(mainmem, size, pc, "over the 1GB limit on one block");
	return 1;
}

void*
kmalloc(size_t size)
{
	void *v;

	if(toobig(size, getcallerpc(&size)))
		return nil;
	v = dopoolalloc(mainmem, size+Npadlong*sizeof(ulong), getcallerpc(&size));
	if(v != nil){
		ML(v, size, getcallerpc(&size));
		if(Npadlong){
			v = (ulong*)v+Npadlong;
			setmalloctag(v, getcallerpc(&size));
			setrealloctag(v, 0);
		}
		memset(v, 0, size);
		MM(0, getcallerpc(&size), (ulong)v, size);
	}
	return v;
}



void*
malloc(size_t size)
{
	void *v;

	if(toobig(size, getcallerpc(&size)))
		return nil;
	v = pallocpc(mainmem, size+Npadlong*sizeof(ulong), getcallerpc(&size));
	if(v != nil){
		ML(v, size, getcallerpc(&size));
		if(Npadlong){
			v = (ulong*)v+Npadlong;
			setmalloctag(v, getcallerpc(&size));
			setrealloctag(v, 0);
		}
		memset(v, 0, size);
		MM(0, getcallerpc(&size), (ulong)v, size);
	}
	return v;
}

void*
mallocz(ulong size, int clr)
{
	void *v;

	if(toobig(size, getcallerpc(&size)))
		return nil;
	v = pallocpc(mainmem, size+Npadlong*sizeof(ulong), getcallerpc(&size));
	if(v != nil){
		ML(v, size, getcallerpc(&size));
		if(Npadlong){
			v = (ulong*)v+Npadlong;
			setmalloctag(v, getcallerpc(&size));
			setrealloctag(v, 0);
		}
		if(clr)
			memset(v, 0, size);
		MM(0, getcallerpc(&size), (ulong)v, size);
	}
	return v;
}

/*
 * Check whether v (after Npadlong adjustment) is inside one of our pools.
 * Returns 1 if it is, 0 if it belongs to the C library or another allocator.
 */
static int
inpool(void *v)
{
	Pool *p;
	Bhdr *bc, *ec;

	for(p = &table.pool[0]; p < &table.pool[nelem(table.pool)]; p++){
		lock(&p->l);
		for(bc = p->chain; bc != nil; bc = bc->clink){
			ec = B2LIMIT(bc);
			if((Bhdr*)v >= bc && (Bhdr*)v < ec){
				unlock(&p->l);
				return 1;
			}
		}
		unlock(&p->l);
	}
	return 0;
}

/*
 * On hosted platforms, shared libraries (Mesa, LLVM, etc.) may call
 * free() with pointers from the C library's malloc.  Detect these
 * and forward them to the real C library free via __libc_free.
 */
#if defined(__linux__) && !defined(__BIONIC__)
extern void __libc_free(void*);
#endif
#if defined(__BIONIC__)
/*
 * Bionic has no __libc_free, but what is linked into libemu.so beside
 * the emulator can hold memory that is not from these pools: whisper.cpp
 * (ggml) takes its aligned blocks from posix_memalign, which is the C
 * library's, and gives them to free, which is this one: "alloc:D2B ...
 * not in pools" and the app was gone at the first utterance.  The C
 * library's own free is the next one after ours.
 */
extern void *dlsym(void*, const char*);
static void (*libcfree)(void*);

static void
__libc_free(void *v)
{
	if(libcfree == nil)
		libcfree = (void(*)(void*))dlsym((void*)-1L, "free");	/* RTLD_NEXT */
	if(libcfree != nil)
		libcfree(v);
}
#endif

void
free(void *v)
{
	Bhdr *b;

	if(v != nil) {
		if(Npadlong)
			v = (ulong*)v-Npadlong;
#if defined(__linux__)
		/* libc fallback: pointers not in our pool came from libc's
		 * own malloc (e.g. via dlopen'd libnss_systemd, or on
		 * Android posix_memalign for whisper.cpp); bypass the
		 * Inferno allocator and call the C library's real free
		 * (glibc's __libc_free; Bionic's found by dlsym above). */
		if(!inpool(v)){
			if(Npadlong)
				v = (ulong*)v+Npadlong;
			__libc_free(v);
			return;
		}
#endif
		D2B(b, v);
		ML(v, 0, 0);
		MM(1<<8|0, getcallerpc(&v), (ulong)((ulong*)v+Npadlong), b->size);
		poolfree(mainmem, v);
	}
}

void*
realloc(void *v, size_t size)
{
	void *nv;

	if(size == 0){
		free(v);
		return nil;
	}
	if(toobig(size, getcallerpc(&v)))
		return nil;
	if(v != nil)
		v = (ulong*)v-Npadlong;
	if(Npadlong!=0 && size!=0)
		size += Npadlong*sizeof(ulong);
	nv = dopoolrealloc(mainmem, v, size, getcallerpc(&v));
	ML(v, 0, 0);
	ML(nv, size, getcallerpc(&v));
	if(nv != nil) {
		nv = (ulong*)nv+Npadlong;
		setrealloctag(nv, getcallerpc(&v));
		if(v == nil)
			setmalloctag(v, getcallerpc(&v));
	}
	return nv;
}

void
setmalloctag(void *v, ulong pc)
{
	ulong *u;

	USED(v);
	USED(pc);
	if(Npadlong <= MallocOffset || v == nil)
		return;
	u = v;
	u[-Npadlong+MallocOffset] = pc;
}

ulong
getmalloctag(void *v)
{
	USED(v);
	if(Npadlong <= MallocOffset)
		return ~0;
	return ((ulong*)v)[-Npadlong+MallocOffset];
}

void
setrealloctag(void *v, ulong pc)
{
	ulong *u;

	USED(v);
	USED(pc);
	if(Npadlong <= ReallocOffset || v == nil)
		return;
	u = v;
	u[-Npadlong+ReallocOffset] = pc;
}

ulong
getrealloctag(void *v)
{
	USED(v);
	if(Npadlong <= ReallocOffset)
		return ((ulong*)v)[-Npadlong+ReallocOffset];
	return ~0;
}

ulong
msize(void *v)
{
	if(v == nil)
		return 0;
	return poolmsize(mainmem, (ulong*)v-Npadlong)-Npadlong*sizeof(ulong);
}

/*
 * Override glibc's malloc_usable_size.
 *
 * The emu interposes malloc/free/realloc, so all heap allocations
 * go through the pool allocator.  But glibc's malloc_usable_size
 * expects glibc chunk metadata.  If a dlopen'd library (e.g.
 * libnss_systemd) calls malloc_usable_size on a pool-allocated
 * pointer, glibc reads garbage metadata and crashes.
 *
 * Returning 0 is safe: callers use it to check whether realloc
 * is needed, so they'll just realloc (which goes to our version).
 * ARM64 UDIV with 0 dividend returns 0 (no trap).
 */
size_t
malloc_usable_size(const void *v)
{
	if(v == nil)
		return 0;
	return msize((void*)v);
}

void*
calloc(size_t n, size_t szelem)
{
	if(n == 0 || szelem == 0)
		return nil;
	if(szelem > (size_t)-1 / n)
		return nil;
	return malloc(n*szelem);
}

#endif	/* SANMALLOC */

/*
void
pooldump(Pool *p)
{
	Bhdr *b, *base, *limit, *ptr;

	b = p->chain;
	if(b == nil)
		return;
	base = b;
	ptr = b;
	limit = B2LIMIT(b);

	while(base != nil) {
		print("\tbase #%.8lux ptr #%.8lux", base, ptr);
		if(ptr->magic == MAGIC_A || ptr->magic == MAGIC_I)
			print("\tA%.5d\n", ptr->size);
		else if(ptr->magic == MAGIC_E)
			print("\tE\tL#%.8lux\tS#%.8lux\n", ptr->clink, ptr->csize);
		else
			print("\tF%.5d\tL#%.8lux\tR#%.8lux\tF#%.8lux\tP#%.8lux\tT#%.8lux\n",
				ptr->size, ptr->left, ptr->right, ptr->fwd, ptr->prev, ptr->parent);
		ptr = B2NB(ptr);
		if(ptr >= limit) {
			print("link to #%.8lux\n", base->clink);
			base = base->clink;
			if(base == nil)
				break;
			ptr = base;
			limit = B2LIMIT(base);
		}
	}
}
*/

void
poolsetcompact(Pool *p, void (*move)(void*, void*))
{
	p->move = move;
}

int
poolcompact(Pool *pool)
{
	Bhdr *base, *limit, *ptr, *end, *next;
	int compacted, nb;

	if(pool->move == nil || pool->lastfree == pool->nfree)
		return 0;

	pool->lastfree = pool->nfree;

	base = pool->chain;
	ptr = B2NB(base);	/* First Block in arena has clink */
	limit = B2LIMIT(base);
	compacted = 0;

	pool->root = nil;
	end = ptr;
	while(base != nil) {
		next = B2NB(ptr);
		if(ptr->magic == MAGIC_A || ptr->magic == MAGIC_I) {
			if(ptr != end) {
				memmove(end, ptr, ptr->size);
				/*
				 * The tail came with it, naming where the block was:
				 * poolfree of the block after it joins backward through
				 * that, and took whatever the old place held now for its
				 * neighbour (a free block there was joined to it, live
				 * blocks between them and all).
				 */
				B2T(end)->hdr = end;
				pool->move(B2D(ptr), B2D(end));
				compacted = 1;
			}
			end = B2NB(end);
		}
		if(next >= limit) {
			nb = (uchar*)limit - (uchar*)end;
			if(nb > 0){
				if(nb < pool->quanta+1){
					print("poolcompact: leftover too small\n");
					abort();
				}
				end->size = nb;
				B2T(end)->hdr = end;
				pooladd(pool, end);
			}
			base = base->clink;
			if(base == nil)
				break;
			ptr = B2NB(base);
			end = ptr;	/* could do better by copying between chains */
			limit = B2LIMIT(base);
		} else
			ptr = next;
	}

	return compacted;
}

/* who freed the block v was in, if poolfreepc's record of it is whole */
static void
freedby(void *v, Bhdr *fb, ulong fsz)
{
	ulong *ob, pc;
	char where[128];

	ob = (ulong*)((uchar*)v - Bhdrdata);
	if((uchar*)ob < (uchar*)fb || (uchar*)ob + Freedmin > (uchar*)fb + fsz)
		return;
	pc = ob[Freedpc];
	if(poolpcwhere == nil || poolpcwhere(pc, where, sizeof(where)) == nil)
		snprint(where, sizeof(where), "%lux", pc);
	print("first freed from %lux: %s, for pid %lud\n", pc, where, ob[Freedpc+1]);
}

static void
_poolfault(void *v, char *msg, ulong c)
{
	char w1[128], w2[128];
	ulong pc;

	auditmemloc(msg, v);
	pc = getcallerpc(&v);
	/* where in the image, which a bare address does not say under ASLR */
	if(poolpcwhere == nil || poolpcwhere(pc, w1, sizeof(w1)) == nil)
		snprint(w1, sizeof(w1), "%lux", pc);
	if(poolpcwhere == nil || poolpcwhere(c, w2, sizeof(w2)) == nil)
		snprint(w2, sizeof(w2), "%lux", c);
	panic("%s %lux (from %lux/%lux: %s, %s)", msg, v, pc, c, w1, w2);
}

static void
dumpvl(char *msg, ulong *v, int n)
{
	int i, l;

	l = print("%s at %p: ", msg, v);
	for (i = 0; i < n; i++) {
		if (l >= 60) {
			print("\n");
			l = print("    %p: ", v);
		}
		l += print(" %lux", *v++);
	}
	print("\n");
}

static void
corrupted(char *str, char *msg, Pool *p, Bhdr *b, void *v)
{
	print("%s(%p): pool %s CORRUPT: %s at %p'%lud(magic=%lux)\n",
		str, v, p->name, msg, b, b->size, b->magic);
	dumpvl("bad Bhdr", (ulong *)((ulong)b & ~7)-4, 10);
}

static void
_auditmemloc(char *str, void *v)
{
	Pool *p;
	Bhdr *bc, *ec, *b, *nb, *fb = nil;
	char *fmsg, *msg;
	ulong fsz;

	SET(fsz);
	SET(fmsg);
	for (p = &table.pool[0]; p < &table.pool[nelem(table.pool)]; p++) {
		lock(&p->l);
		for (bc = p->chain; bc != nil; bc = bc->clink) {
			if (bc->magic != MAGIC_E) {
				unlock(&p->l);
				corrupted(str, "chain hdr!=MAGIC_E", p, bc, v);
				goto nextpool;
			}
			ec = B2LIMIT(bc);
			if (((Bhdr*)v >= bc) && ((Bhdr*)v < ec))
				goto found;
		}
		unlock(&p->l);
nextpool:	;
	}
	print("%s: %p not in pools\n", str, v);
	return;

found:
	for (b = bc; b < ec; b = nb) {
		switch(b->magic) {
		case MAGIC_F:
			msg = "free blk";
			break;
		case MAGIC_I:
			msg = "immutable block";
			break;
		case MAGIC_A:
			msg = "block";
			break;
		default:
			if (b == bc && b->magic == MAGIC_E) {
				msg = "pool hdr";
				break;
			}
			unlock(&p->l);
			corrupted(str, "bad magic", p, b, v);
			goto badchunk;
		}
		if (b->size <= 0 || (b->size & p->quanta)) {
			unlock(&p->l);
			corrupted(str, "bad size", p, b, v);
			goto badchunk;
		}
		if (fb != nil)
			break;
		nb = B2NB(b);
		if ((Bhdr*)v < nb) {
			fb = b;
			fsz = b->size;
			fmsg = msg;
		}
	}
	unlock(&p->l);
	if (b >= ec) {
		if (b > ec)
			corrupted(str, "chain size mismatch", p, b, v);
		else if (b->magic != MAGIC_E)
			corrupted(str, "chain end!=MAGIC_E", p, b, v);
	}
badchunk:
	if (fb != nil) {
		print("%s: %p in %s:", str, v, p->name);
		if (fb == v)
			print(" is %s '%lux\n", fmsg, fsz);
		else
			print(" in %s at %p'%lux\n", fmsg, fb, fsz);
		dumpvl("area", (ulong *)((ulong)v & ~7)-4, 20);
		if(strcmp(fmsg, "free blk") == 0)
			freedby(v, fb, fsz);
	}
}

char *
poolaudit(char*(*audit)(int, Bhdr *))
{
	Pool *p;
	Bhdr *bc, *ec, *b;
	char *r = nil;

	for (p = &table.pool[0]; p < &table.pool[nelem(table.pool)]; p++) {
		lock(&p->l);
		for (bc = p->chain; bc != nil; bc = bc->clink) {
			if (bc->magic != MAGIC_E) {
				unlock(&p->l);
				return "bad chain hdr";
			}
			ec = B2LIMIT(bc);
			for (b = bc; b < ec; b = B2NB(b)) {
				if (b->size <= 0 || (b->size & p->quanta))
					r = "bad size in bhdr";
				else
					switch(b->magic) {
					case MAGIC_E:
						if (b != bc) {
							r = "unexpected MAGIC_E";
							break;
						}
					case MAGIC_F:
					case MAGIC_A:
					case MAGIC_I:
						r = audit(p->pnum, b);
						break;
					default:
						r = "bad magic";
					}
				if (r != nil) {
					unlock(&p->l);
					return r;
				}
			}
			if (b != ec || b->magic != MAGIC_E) {
				unlock(&p->l);
				return "bad chain ending";
			}
		}
		unlock(&p->l);
	}
	return r;
}
