#include "u.h"
#include "../port/lib.h"
#include "mem.h"
#include "dat.h"
#include "fns.h"
#include "interp.h"
#include "../port/error.h"

#define left	u.s.bhl
#define right	u.s.bhr
#define fwd	u.s.bhf
#define prev	u.s.bhv
#define parent	u.s.bhp

#define RESERVED	256*1024

/*
 * What a restricted Prog (prog(3)) may not take of a pool: an eighth
 * of it, and at least RESERVED (see emu/port/alloc.c)
 */
#define	RESSIZE(max)	((max)/8 > RESERVED? (max) - (max)/8: (max) - RESERVED)

struct Pool
{
	char*	name;
	int	pnum;
	ulong	maxsize;
	int	quanta;
	int	chunk;
	ulong	ressize;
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
	int	warn;
	void	(*move)(void*, void*);
};

/*
 * Allocation granularity: every request is rounded up to a multiple of
 * Poolquanta+1, and that is also the smallest block the allocator can
 * ever create when it splits a free chunk.
 *
 * It therefore has a hard lower bound. A free block is not merely a
 * header and a tail -- pooladd() threads it into the free tree, which
 * writes the five Bhdr.u.s pointers. So a block must be able to hold a
 * COMPLETE Bhdr plus its Btail even when it holds no user data at all.
 *
 * Upstream's 31 is a 32-bit number. There, magic and size are 4 bytes
 * each and the tree pointers are 4 bytes each, so a free node fits in
 * exactly 32 bytes and 31 is precisely right. Under LP64 every one of
 * those fields doubles and the same node needs 64 bytes -- but nothing
 * stops the splitter from carving out a 32-byte remainder, at which
 * point pooladd() writes 24 bytes past the end of it, directly onto the
 * following block's magic and size.
 *
 * That is what corrupted this kernel's heap. It surfaced as a D2B
 * failure freeing an unrelated buffer in libinterp's module loader, and
 * cost a long hunt through parsemod before the allocator was suspected
 * at all -- the block that got destroyed had nothing to do with the
 * allocation that destroyed it.
 *
 * emu/port/alloc.c already carries this scar and uses 127, because its
 * Bhdr also has allocpc/reallocpc fields. os/port's Bhdr does not, so
 * 63 is the true minimum here. Asserted rather than trusted: if Bhdr
 * ever grows, this fails to compile instead of quietly corrupting
 * memory again.
 */
enum {
	Poolquanta	= 63
};

typedef char poolquantabigenough[
	(Poolquanta + 1) >= (int)(sizeof(Bhdr) + sizeof(Btail)) ? 1 : -1];

static
struct
{
	int	n;
	Pool	pool[MAXPOOL];
	// Lock	l;
} table = {
	3,
	{
		{ "main",  0,	 4*1024*1024, Poolquanta,  128*1024, 15*256*1024 },
		{ "heap",  1,	16*1024*1024, Poolquanta,  128*1024, 15*1024*1024 },
		{ "image", 2,	 8*1024*1024, Poolquanta, 300*1024, 15*512*1024 },
	}
};

Pool*	mainmem = &table.pool[0];
Pool*	heappool = &table.pool[1];	/* vm0's; heapmem is the running VM's (interp.h) */

/* how much of a pool is in use, and its limit: /dev/vm/N/status */
void
poolusage(Pool *p, ulong *cur, ulong *max)
{
	*cur = p->cursize;
	*max = p->maxsize;
}

/*
 * A heap pool for another Dis VM (#944): its own arenas, so its
 * collector walks only its own blocks, with the limits of vm0's.
 * Called with the VM table locked (os/port/dis.c); nil when the table
 * of pools is full.
 */
Pool*
heappoolnew(char *name)
{
	Pool *p;

	if(table.n >= MAXPOOL)
		return nil;
	p = &table.pool[table.n];
	memset(p, 0, sizeof *p);
	p->name = name;
	p->pnum = table.n;
	p->maxsize = heappool->maxsize;
	p->quanta = heappool->quanta;
	p->chunk = heappool->chunk;
	p->ressize = heappool->ressize;
	p->move = heappool->move;
	table.n++;
	return p;
}
Pool*	imagmem = &table.pool[2];
ulong	heapreserve;		/* free memory no heap may take; see poolalloc */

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

int
memusehigh(void)
{
	return 	mainmem->cursize > mainmem->ressize ||
			heapmem->cursize > heapmem->ressize ||
			imagmem->cursize > imagmem->ressize;
}

/*
 * True once the heap is more than half spent.
 *
 * The scheduler collects lazily -- see the throttle in vmachine() --
 * and this is the valve that makes that safe: while it is false there
 * is room to let garbage float, and the moment it goes true collection
 * happens on every pass again, which is what this kernel did
 * unconditionally before. Half is the same fraction the emulator has
 * used for years against a heap it can grow; here the heap is fixed at
 * 16MB, so the reserve this leaves is a real 8MB rather than a hint.
 */
/*
 * How much the running VM's heap has been used: its allocations and
 * frees so far. The idle collector (dis.c, idlegc) does not go round
 * the whole heap again while this has not changed; emu/port/alloc.c's.
 */
ulong
heapactivity(void)
{
	return heapmem->nalloc + heapmem->nfree;
}

int
memlow(void)
{
	return heapmem->cursize > (heapmem->maxsize)/2;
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

void
poolsummary(void)
{
	int x = 0;
	char buf[400];

	print("\n");
	print("    cursize     maxsize       hw         nalloc       nfree      nbrk       max      name\n");

	x=poolread( buf, sizeof buf - 1, x );
	buf[x] = 0;
	putstrn(buf, x);
	print("\n");
}

/*
 * The Prog an allocation is for, whose restriction (prog(3)) counts; nil
 * if it is for none: with interrupts off it is the kernel's own.  A Prog in a system call has let the VM go and is
 * its Proc's iprog.  currun() is then whichever Prog runs meanwhile: an
 * image is allocated so (the draw device works with the VM let go), and
 * beside a busy Prog a restricted one took the whole image pool, or an
 * unrestricted one was refused for it.
 */
static Prog*
asker(void)
{
	if(up == nil || !islo())
		return nil;
	if(up->type != Interp)
		return up->prog;
	if(up->iprog != nil)
		return up->iprog;
	return currun();
}

void*
poolalloc(Pool *p, ulong asize)
{
	Bhdr *q, *t;
	int alloc, ldr, ns, frag;
	int osize, size;
	Prog *prog;

	if(asize >= 1024*1024*1024)	/* for sanity and to avoid overflow */
		return nil;
	/* the request counts, or one allocation under the mark takes the reserve */
	if((asize > p->ressize || p->cursize > p->ressize - asize) &&
	   (prog = asker()) != nil && prog->flags&Prestricted)
		return nil;
	size = asize;
	osize = size;
	size = (size + BHDRSIZE + p->quanta) & ~(p->quanta);

	ilock(&p->l);
	p->nalloc++;

	t = p->root;
	q = nil;
	while(t) {
		if(t->size == size) {
			t = t->fwd;
			pooldel(p, t);
			/* A block leaving the free tree must still be marked
			 * free; anything else means the tree and the magics
			 * disagree -- caught here with the culprit on the
			 * stack instead of three owners later. */
			if(t->magic != MAGIC_F)
				panic("poolalloc %s: tree block %#p magic %#lux cpu%d",
					p->name, t, t->magic, m->machno);
			t->magic = MAGIC_A;
			p->cursize += t->size;
			if(p->cursize > p->hw)
				p->hw = p->cursize;
			iunlock(&p->l);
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
		if(q->magic != MAGIC_F)
			panic("poolalloc %s: split block %#p magic %#lux cpu%d",
				p->name, q, q->magic, m->machno);
		q->magic = MAGIC_A;
		frag = q->size - size;
		if(frag < (size>>2) && frag < 0x8000) {
			p->cursize += q->size;
			if(p->cursize > p->hw)
				p->hw = p->cursize;
			iunlock(&p->l);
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
		iunlock(&p->l);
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
				iunlock(&p->l);
				return poolalloc(p, osize);
			}

			iunlock(&p->l);
			if(p->warn)
				return nil;
			p->warn = 1;
			if (p != mainmem || ns > 512)
				print("arena too large: %s size %d cursize %lud arenasize %lud maxsize %lud, alloc = %d\n", p->name, osize, p->cursize, p->arenasize, p->maxsize, alloc);
			return nil;
		}
		alloc = ns+ldr+ldr;
		p->arenasize += alloc;
	}

	/*
	 * Each VM's heap has the whole ceiling to itself, so together they
	 * could take what the kernel and the screen need next. A program
	 * that hits this gets "out of memory"; a kernel that did would not
	 * get so far.
	 */
	if(heapreserve != 0 && p != mainmem && p != imagmem && xbytesfree() < alloc + heapreserve){
		p->arenasize -= alloc;
		if(poolcompact(p)) {
			iunlock(&p->l);
			return poolalloc(p, osize);
		}
		iunlock(&p->l);
		return nil;
	}

	p->nbrk++;
	t = xalloc(alloc);
	if(t == nil) {
		p->nbrk--;
		iunlock(&p->l);
		return nil;
	}
	/* Double alignment */
	t = (Bhdr *)(((ulong)t + 7) & ~7);

	/* TBS xmerge */
	if(0 && p->chain != nil && (char*)t-(char*)B2LIMIT(p->chain)-ldr == 0){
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
		iunlock(&p->l);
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
	iunlock(&p->l);
	return B2D(t);
}

void
poolfree(Pool *p, void *v)
{
	Bhdr *b, *c;
	Bhdr **gcp;

	D2B(b, v);
	gcp = (Bhdr**)&VM->gcptr;	/* the collector's place in its sweep (gc.c): moved off a block absorbed here */

	ilock(&p->l);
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
	iunlock(&p->l);
}

void *
poolrealloc(Pool *p, void *v, ulong size)
{
	Bhdr *b;
	void *nv;
	int osize;

	if(size >= 1024*1024*1024)	/* for sanity and to avoid overflow */
		return nil;
	if(size == 0){
		poolfree(p, v);
		return nil;
	}
	SET(osize);
	if(v != nil){
		ilock(&p->l);
		D2B(b, v);
		osize = b->size - BHDRSIZE;
		iunlock(&p->l);
		if(osize >= size)
			return v;
	}
	nv = poolalloc(p, size);
	if(nv != nil && v != nil){
		memmove(nv, v, osize);
		poolfree(p, v);
	}
	return nv;
}

ulong
poolmsize(Pool *p, void *v)
{
	Bhdr *b;
	ulong size;

	if(v == nil)
		return 0;
	ilock(&p->l);
	D2B(b, v);
	size = b->size - BHDRSIZE;
	iunlock(&p->l);
	return size;
}

static ulong
poolmax(Pool *p)
{
	Bhdr *t;
	ulong size;

	ilock(&p->l);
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
	iunlock(&p->l);
	return size;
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

/*
 * Who holds the main pool.
 *
 * Every block malloc() hands out carries the PC of its caller (the
 * tracing Npadlong above: setmalloctag), and allocb() overwrites that
 * with ITS caller, so a Block is charged to the driver that asked for
 * it, not to allocb. Nothing read those tags back. This walks every
 * chunk of the pool and sums live bytes by tag, which is the question
 * a runaway pool actually poses -- not "how much" (/dev/memory has
 * said that for years) but "who" -- and the answer comes as PCs for
 * llvm-nm on the kernel's .elf. Written for #641: the main pool going
 * from 7 MB to 120 MB in four minutes after a phantom hub-port attach,
 * with nothing in the serial log and no way to provoke it by hand.
 *
 * The walk runs under the pool's ilock, as poolalloc does, so it sees
 * a consistent chain; the table and the text it is rendered into are
 * static and serialised by a QLock, so a read allocates nothing --
 * asking an exhausted pool for a buffer to say why it is exhausted is
 * the one thing this must not do. Direct-mapped by PC with linear
 * probing, so a walk over a hundred thousand blocks costs about as
 * many table lookups, not that many times the table's size.
 */
typedef struct Tagsum Tagsum;
struct Tagsum {
	ulong	pc;
	ulong	n;
	ulong	bytes;
};
enum {
	Ntagsum	= 512,		/* distinct allocating PCs; a kernel has a few hundred */
	Tagtext	= 8192,
};
static Tagsum tagsum[Ntagsum];
static int ntagsum;
static char tagtext[Tagtext];
static QLock tagsumlk;

static void
tagadd(ulong pc, ulong bytes)
{
	int i, k, start;

	start = (pc >> 2) % Ntagsum;
	/*
	 * once round and no more: with the table full and its last slot
	 * taken as the sink below, no slot is empty, and a pc not in it
	 * was looked for for ever, with the pool's lock held and
	 * interrupts off
	 */
	for(i = start, k = 0; k < Ntagsum; k++, i = (i + 1) % Ntagsum){
		if(tagsum[i].n == 0){
			if(ntagsum >= Ntagsum - 1)
				break;		/* full: charge to the sink below */
			tagsum[i].pc = pc;
			tagsum[i].n = 1;
			tagsum[i].bytes = bytes;
			ntagsum++;
			return;
		}
		if(tagsum[i].pc == pc){
			tagsum[i].n++;
			tagsum[i].bytes += bytes;
			return;
		}
	}
	/* overflow sink: everything the table had no room for, pc 0 */
	tagsum[Ntagsum-1].pc = 0;
	tagsum[Ntagsum-1].n++;
	tagsum[Ntagsum-1].bytes += bytes;
}

int
pooltagsread(char *va, int count, ulong offset)
{
	Pool *p;
	Bhdr *c, *b, *lim;
	Tagsum t;
	ulong live, nlive;
	int i, j, n, corrupt;

	p = mainmem;
	qlock(&tagsumlk);
	if(waserror()){
		qunlock(&tagsumlk);
		nexterror();
	}
	memset(tagsum, 0, sizeof tagsum);
	ntagsum = 0;
	live = nlive = 0;
	corrupt = 0;

	ilock(&p->l);
	for(c = p->chain; c != nil; c = c->clink){
		lim = B2LIMIT(c);
		for(b = B2NB(c); b < lim && b->magic != MAGIC_E; b = B2NB(b)){
			if(b->size == 0){
				corrupt++;
				break;
			}
			if(b->magic == MAGIC_A || b->magic == MAGIC_I){
				tagadd(((ulong*)B2D(b))[MallocOffset], b->size);
				live += b->size;
				nlive++;
			}else if(b->magic != MAGIC_F){
				corrupt++;
				break;
			}
		}
	}
	iunlock(&p->l);

	/* compact the table, then largest first: a leak is at the top */
	for(i = 0, j = 0; i < Ntagsum; i++)
		if(tagsum[i].n != 0)
			tagsum[j++] = tagsum[i];
	n = j;
	for(i = 1; i < n; i++){
		t = tagsum[i];
		for(j = i; j > 0 && tagsum[j-1].bytes < t.bytes; j--)
			tagsum[j] = tagsum[j-1];
		tagsum[j] = t;
	}

	j = snprint(tagtext, Tagtext, "main cursize %lud live %lud blocks %lud tags %d chunks %d corrupt %d\n",
		p->cursize, live, nlive, n, p->nbrk, corrupt);
	for(i = 0; i < n && j < Tagtext - 64; i++)
		j += snprint(tagtext + j, Tagtext - j, "%11lud %9lud %#lux\n",
			tagsum[i].bytes, tagsum[i].n, tagsum[i].pc);
	n = readstr(offset, va, count, tagtext);
	poperror();
	qunlock(&tagsumlk);
	return n;
}

/*
 * A size no block has. The pools refuse a block of a gigabyte or more,
 * but were asked only after the tag words were added to the size: a size
 * within sixteen bytes of the top of a ulong (malloc(-1), which is what
 * a negative int from a program is) came out as a few bytes, was given,
 * and was then zeroed for the size asked: the kernel's memory after it.
 */
void*
malloc(ulong size)
{
	void *v;

#ifdef CHAOS
	if(chaosmalloc())
		return nil;
#endif
	if(size >= Maxblock)
		return nil;
	v = poolalloc(mainmem, size+Npadlong*sizeof(ulong));
	if(v != nil){
		if(Npadlong){
			v = (ulong*)v+Npadlong;
			setmalloctag(v, getcallerpc(&size));
			setrealloctag(v, 0);
		}
		memset(v, 0, size);
	}
	return v;
}

void*
smalloc(ulong size)
{
	void *v;

	/* a size no pool gives is not waited for: that wait had no end */
	if(size >= Maxblock){
		if(up != nil && up->nerrlab > 0)
			error(Enomem);
		panic("smalloc: %lud bytes asked for, pc=%#p", size, getcallerpc(&size));
	}
	for(;;) {
		v = poolalloc(mainmem, size+Npadlong*sizeof(ulong));
		if(v != nil)
			break;
		tsleep(&up->sleep, return0, 0, 100);
	}
	if(Npadlong){
		v = (ulong*)v+Npadlong;
		setmalloctag(v, getcallerpc(&size));
		setrealloctag(v, 0);
	}
	memset(v, 0, size);
	return v;
}

void*
mallocz(ulong size, int clr)
{
	void *v;

#ifdef CHAOS
	if(chaosmalloc())
		return nil;
#endif
	if(size >= Maxblock)
		return nil;
	v = poolalloc(mainmem, size+Npadlong*sizeof(ulong));
	if(v != nil){
		if(Npadlong){
			v = (ulong*)v+Npadlong;
			setmalloctag(v, getcallerpc(&size));
			setrealloctag(v, 0);
		}
		if(clr)
			memset(v, 0, size);
	}
	return v;
}

void
free(void *v)
{
	Bhdr *b;

	if(v != nil) {
		if(Npadlong)
			v = (ulong*)v-Npadlong;
		D2B(b, v);
		poolfree(mainmem, v);
	}
}

void*
realloc(void *v, ulong size)
{
	void *nv;

	if(size == 0)
		return malloc(size);	/* temporary change until realloc calls can be checked */
#ifdef CHAOS
	if(chaosmalloc())
		return nil;
#endif
	if(size >= Maxblock)
		return nil;
	if(v != nil)
		v = (ulong*)v-Npadlong;
	if(Npadlong!=0 && size!=0)
		size += Npadlong*sizeof(ulong);
	nv = poolrealloc(mainmem, v, size);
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

void*
calloc(ulong n, ulong szelem)
{
	/* (the product was taken as it came, wrapped or not) */
	if(n != 0 && szelem > Maxblock / n)
		return nil;
	return malloc(n*szelem);
}

void
pooldump(Bhdr *b, int d, int c)
{
	Bhdr *t;

	if(b == nil)
		return;

	print("%.8lux %.8lux %.8lux %c %4d %lud (f %.8lux p %.8lux)\n",
		b, b->left, b->right, c, d, b->size, b->fwd, b->prev);
	d++;
	for(t = b->fwd; t != b; t = t->fwd)
		print("\t%.8lux %.8lux %.8lux\n", t, t->prev, t->fwd);
	pooldump(b->left, d, 'l');
	pooldump(b->right, d, 'r');
}

void
poolshow(void)
{
	int i;

	for(i = 0; i < table.n; i++) {
		print("Arena: %s root=%.8lux\n", table.pool[i].name, table.pool[i].root);
		pooldump(table.pool[i].root, 0, 'R');
	}
}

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
				if(nb < pool->quanta+1)
					panic("poolcompact: leftover too small\n");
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

void
poolsize(Pool *p, ulong max, int contig)
{
	void *x;

	p->maxsize = max;
	if(max == 0)
		p->ressize = max;
	else if(max < RESERVED)
		p->ressize = max;
	else
		p->ressize = RESSIZE(max);
	if (contig && max > 0) {
		p->chunk = max-1024;		/* who asks for this has under 2GB */
		x = poolalloc(p, p->chunk);
		if(x == nil)
			panic("poolsize: don't have %d bytes\n", p->chunk);
		poolfree(p, x);
		p->hw = 0;
	}
}

static void
_poolfault(void *v, char *msg, ulong c)
{
	setpanic();
	auditmemloc(msg, v);
	panic("%s %lux (from %lux/%lux)", msg, v, getcallerpc(&v), c);
}

static void
dumpvl(char *msg, ulong *v, int n)
{
	int i, l;

	l = print("%s at %p: ", msg, v);
	for(i = 0; i < n; i++) {
		if(l >= 60) {
			print("\n");
			l = print("    %p: ", v);
		}
		l += print(" %lux", *v++);
	}
	print("\n");
	USED(l);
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

	SET(fsz, fmsg);
	for (p = &table.pool[0]; p < &table.pool[nelem(table.pool)]; p++) {
		ilock(&p->l);
		for (bc = p->chain; bc != nil; bc = bc->clink) {
			if (bc->magic != MAGIC_E) {
				iunlock(&p->l);
				corrupted(str, "chain hdr!=MAGIC_E", p, bc, v);
				goto nextpool;
			}
			ec = B2LIMIT(bc);
			if (((Bhdr*)v >= bc) && ((Bhdr*)v < ec))
				goto found;
		}
		iunlock(&p->l);
nextpool:	;
	}
	print("%s: %lux not in pools\n", str, v);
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
			iunlock(&p->l);
			corrupted(str, "bad magic", p, b, v);
			goto badchunk;
		}
		if (b->size <= 0 || (b->size & p->quanta)) {
			iunlock(&p->l);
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
	iunlock(&p->l);
	if (b >= ec) {
		if (b > ec)
			corrupted(str, "chain size mismatch", p, b, v);
		else if (b->magic != MAGIC_E)
			corrupted(str, "chain end!=MAGIC_E", p, b, v);
	}
badchunk:
	if (fb != nil) {
		print("%s: %lux in %s:", str, v, p->name);
		if (fb == v)
			print(" is %s '%lux\n", fmsg, fsz);
		else
			print(" in %s at %lux'%lux\n", fmsg, fb, fsz);
		dumpvl("area", (ulong *)((ulong)v & ~7)-4, 20);
	}
}

char *
poolaudit(char*(*audit)(int, Bhdr *))
{
	Pool *p;
	Bhdr *bc, *ec, *b;
	char *r = nil;

	for (p = &table.pool[0]; p < &table.pool[nelem(table.pool)]; p++) {
		ilock(&p->l);
		for (bc = p->chain; bc != nil; bc = bc->clink) {
			if (bc->magic != MAGIC_E) {
				iunlock(&p->l);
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
					iunlock(&p->l);
					return r;
				}
			}
			if (b != ec || b->magic != MAGIC_E) {
				iunlock(&p->l);
				return "bad chain ending";
			}
		}
		iunlock(&p->l);
	}
	return r;
}

/*
 * Debug key 'l': the main pool, counted by who allocated each block.
 *
 * "The pool is growing" is where a leak hunt starts and not where it
 * ends; the next question is always which caller is holding the blocks,
 * and answering it by reading code does not scale. Every allocation
 * already knows: this kernel compiles alloc.c with tracing on
 * (Npadlong 2), so malloc() stashes its caller's PC in the two longs
 * ahead of the pointer it returns and getmalloctag() reads it back.
 * Nothing walked the pool to collect them.
 *
 * This does. It reports the busiest allocation sites by live block
 * count, which is the number a leak shows up in -- a site that has
 * leaked ten thousand blocks stands out from one holding a handful,
 * where total bytes can hide it behind a few large legitimate buffers.
 * Take one reading, do the thing you suspect a few thousand times, take
 * another, and the site whose count moved is the leak.
 *
 * PCs come out raw. Symbolise them on the host against the .elf that
 * built the running image, the same way a panic trace is read.
 *
 * The walk holds the pool's ilock, so it runs with interrupts off for
 * as long as the pool is big: a few million comparisons on a pool of
 * tens of thousands of blocks, which is milliseconds, not seconds. The
 * printing is deliberately outside the lock. Registered with iflag 0,
 * so it runs in the debug process rather than at interrupt time.
 */
enum {
	Nsite	= 128,	/* distinct allocation sites tracked */
	Nshow	= 20,	/* how many to print */
};

typedef struct Site Site;
struct Site {
	ulong	pc;
	ulong	n;
	ulong	bytes;
};

static Site sites[Nsite];

static void
poolbysite(void)
{
	Pool *p;
	Bhdr *a, *b, *lim;
	ulong pc, nblk, nbytes, nover, nnosite;
	int nsite, i, j, best;

	p = mainmem;
	memset(sites, 0, sizeof sites);
	nsite = 0;
	nblk = nbytes = nover = nnosite = 0;

	ilock(&p->l);
	for(a = p->chain; a != nil; a = a->clink){
		lim = B2LIMIT(a);
		for(b = B2NB(a); b < lim && b->magic != MAGIC_E; b = B2NB(b)){
			if(b->size == 0)	/* would not advance: corrupt */
				break;
			if(b->magic != MAGIC_A && b->magic != MAGIC_I)
				continue;
			nblk++;
			nbytes += b->size;
			pc = ((ulong*)B2D(b))[MallocOffset];
			if(pc == 0){
				nnosite++;
				continue;
			}
			for(i = 0; i < nsite; i++)
				if(sites[i].pc == pc)
					break;
			if(i == nsite){
				if(nsite >= Nsite){
					nover++;
					continue;
				}
				sites[nsite].pc = pc;
				sites[nsite].n = 0;
				sites[nsite].bytes = 0;
				nsite++;
			}
			sites[i].n++;
			sites[i].bytes += b->size;
		}
	}
	iunlock(&p->l);

	print("\n%s: %lud live blocks, %lud bytes, %d sites"
		" (%lud blocks untagged, %lud beyond %d sites)\n",
		p->name, nblk, nbytes, nsite, nnosite, nover, Nsite);
	print("      blocks        bytes  allocated at\n");
	for(j = 0; j < Nshow; j++){
		best = -1;
		for(i = 0; i < nsite; i++)
			if(sites[i].n != 0 && (best < 0 || sites[i].n > sites[best].n))
				best = i;
		if(best < 0)
			break;
		print("%12lud %12lud  %#lux\n",
			sites[best].n, sites[best].bytes, sites[best].pc);
		sites[best].n = 0;
	}
	print("\n");
}

void
poolinit(void)
{
	vm0.vheap = heappool;	/* vm0's heap is the heap pool, from the start (interp.h) */
	debugkey('m', "memory pools", poolsummary, 0);
	debugkey('l', "main pool by allocation site", poolbysite, 0);
}
