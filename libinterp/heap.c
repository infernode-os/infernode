#include "lib9.h"
#include "isa.h"
#include "interp.h"
#include "pool.h"
#include "raise.h"

void	freearray(Heap*, int);
void	freelist(Heap*, int);
void	freemodlink(Heap*, int);
void	freechan(Heap*, int);
Type	Tarray = { Permref, freearray, markarray, sizeof(Array) };
Type	Tstring = { Permref, freestring, noptrs, sizeof(String) };
Type	Tlist = { Permref, freelist, marklist, sizeof(List) };
Type	Tmodlink = { Permref, freemodlink, markheap, -1, 1, 0, 0, { 0x80 } };
Type	Tchannel = { Permref, freechan, markheap, sizeof(Channel), 1,0,0,{0x80} };
Type	Tptr = { Permref, 0, markheap, sizeof(WORD*), 1, 0, 0, { 0x80 } };
Type	Tbyte = { Permref, 0, 0, 1 };
Type Tword = { Permref, 0, 0, sizeof(WORD) };
Type Tlong = { Permref, 0, 0, sizeof(LONG) };
Type Treal = { Permref, 0, 0, sizeof(REAL) };


void	(*heapmonitor)(int, void*, ulong);

#define	BIT(bt, nb)	(bt & (1<<nb))

/*
 * Release a Type's compiled initialize/destroy code.
 *
 * Whether that pointer can be freed depends on where this build's
 * typecom() put it, which is a property of the BUILD, not of the
 * architecture -- and the four places that used to do this inline all
 * decided it on the architecture alone.
 *
 * The 64-bit JITs were given a blanket "never free it", with the
 * workaround's own comment saying what it cost: "This leaks type code
 * on module unload." The reason was real for a hosted build, where
 * typecom() maps type code with mmap() and handing that pointer to
 * free() panics the pool.
 *
 * The native kernel has no mmap. typecom() there calls malloc(), so the
 * pointer is ordinary pool memory and the guard was suppressing a free
 * that had been correct all along. It cost the whole pool, slowly:
 * running a command loads a module, compiles its types and unloads it
 * again, and every cycle left its type code behind. Measured on a Pi
 * 3B+ with a loop spawning about twenty processes a second, the main
 * pool grew 2 MB every six minutes, and walking it by allocation site
 * put 7452 of the 7468 blocks gained over four minutes on this one
 * malloc.
 *
 *
 * 52b8f796 made this a no-op as an experiment (INFR-458): the board was
 * calling through garbage function pointers, the theory was compiled
 * code reading a Type's code address after the Type was freed, and the
 * experiment was to put the leak back and see whether the panics
 * stopped. They stopped -- but because of #622 (a proc preempted
 * between clang's copy of x28 and its use, resumed on another core),
 * found and fixed with the leak still in place. The experiment's own
 * note said what to do in that case: the free goes straight back in.
 *
 * What the leak cost while it was in: any loop that loads modules is
 * an out-of-memory in minutes (#641 -- an acceptance battery's leftover
 * shell re-spawning cat 800 times a second took the 123 MB main pool
 * in three and a half; /dev/memtags put 266,716 of 266,717 new blocks
 * on typecom's malloc), and even a clean battery run left ~3 MB
 * behind. If a garbage-pointer panic ever names freed type code again,
 * /dev/memtags and the #622 detectors are both in the kernel to say so.
 *
 * Hosted builds (added when this met the hosted port of the same fix):
 * On hosted 64-bit builds the JIT maps that code rather than mallocs
 * it, so free() must not see it, and for a long time nothing released
 * it at all: "this leaks type code on module unload", this file said,
 * and it did -- about 52 KB for every command run, since a command
 * loads a module, compiles its types and drops them again. Measured on
 * Linux/arm64, 1000 commands in one emulator: resident +52 MB with the
 * JIT, +0 without. Hosted arm64 now unmaps it (freetypejit, in
 * comp-arm64.c, by a length typecom() keeps in front of the code).
 * Hosted amd64 carves its type code from slabs that must stay near the
 * text segment, so it cannot unmap per type; freetypejit in comp-amd64.c
 * puts the block on a free list instead, and the next type compiled
 * reuses it (#649).
 */
static void
freetypecode(Type *t)
{
#if defined(__aarch64__) || (defined(__riscv) && __riscv_xlen == 64)
	freetypejit(t);		/* free() on a native kernel, munmap() hosted: comp-arm64.c and comp-riscv64.c know which */
#elif !defined(INFERNO_NATIVE) && (defined(__x86_64__) || defined(_M_X64))
	freetypejit(t);		/* hosted amd64: back to comp-amd64.c's free list, for the next type */
#else
	free(t->initialize);
#endif
}

void
freeptrs(void *v, Type *t)
{
	int c;
	WORD **w, *x;
	uchar *p, *ep;

	if(t->np == 0)
		return;

	w = (WORD**)v;
	p = t->map;
	ep = p + t->np;
	while(p < ep) {
		c = *p;
		if(c != 0) {
 			if(BIT(c, 0) && (x = w[7]) != H) destroy(x);
			if(BIT(c, 1) && (x = w[6]) != H) destroy(x);
 			if(BIT(c, 2) && (x = w[5]) != H) destroy(x);
			if(BIT(c, 3) && (x = w[4]) != H) destroy(x);
			if(BIT(c, 4) && (x = w[3]) != H) destroy(x);
			if(BIT(c, 5) && (x = w[2]) != H) destroy(x);
			if(BIT(c, 6) && (x = w[1]) != H) destroy(x);
			if(BIT(c, 7) && (x = w[0]) != H) destroy(x);
		}
		p++;
		w += 8;
	}
}

/*
void
nilptrs(void *v, Type *t)
{
	int c, i;
	WORD **w;
	uchar *p, *ep;

	w = (WORD**)v;
	p = t->map;
	ep = p + t->np;
	while(p < ep) {
		c = *p;
		for(i = 0; i < 8; i++){
			if(BIT(c, 7)) *w = H;
			c <<= 1;
			w++;
		}
		p++;
	}
}
*/

void
freechan(Heap *h, int swept)
{
	Channel *c;

	USED(swept);
	c = H2D(Channel*, h);
	if(c->mover == movtmp)
		freetype(c->mid.t);
	killcomm(&c->send);
	killcomm(&c->recv);
	if (!swept && c->buf != H)
		destroy(c->buf);
}

void
freestring(Heap *h, int swept)
{
	String *s;

	USED(swept);
	s = H2D(String*, h);
	if(s->tmp != nil)
		free(s->tmp);
}

void
freearray(Heap *h, int swept)
{
	int i;
	Type *t;
	uchar *v;
	Array *a;

	a = H2D(Array*, h);
	t = a->t;

	if(!swept) {
		if(a->root != H)
			destroy(a->root);
		else
		if(t->np != 0) {
			v = a->data;
			for(i = 0; i < a->len; i++) {
				freeptrs(v, t);
				v += t->size;
			}
		}
	}
	if(t->ref-- == 1) {
		freetypecode(t);
		free(t);
	}
}

void
freelist(Heap *h, int swept)
{
	Type *t;
	List *l;
	Heap *th;

	l = H2D(List*, h);
	t = l->t;

	if(t != nil) {
		if(!swept && t->np)
			freeptrs(l->data, t);
		t->ref--;
		if(t->ref == 0) {
			freetypecode(t);
			free(t);
		}
	}
	if(swept)
		return;
	l = l->tail;
	while(l != (List*)H) {
		t = l->t;
		th = D2H((ulong)l);
		if(th->ref-- != 1)
			break;
		th->t->ref--;	/* should be &Tlist and ref shouldn't go to 0 here nor be 0 already */
		if(t != nil) {
			if (t->np)
				freeptrs(l->data, t);
			t->ref--;
			if(t->ref == 0) {
				freetypecode(t);
				free(t);
			}
		}
		l = l->tail;
		if(heapmonitor != nil)
			heapmonitor(1, th, 0);
		poolfree(heapmem, th);
	}
}

void
freemodlink(Heap *h, int swept)
{
	Modlink *ml;

	ml = H2D(Modlink*, h);
	if(!swept)
		destroy(ml->MP);
	unload(ml->m);
}

int
heapref(void *v)
{
	return D2H(v)->ref;
}

void
freeheap(Heap *h, int swept)
{
	Type *t;

	if(swept)
		return;

	t = h->t;
	if (t->np)
		freeptrs(H2D(void*, h), t);
}

/*
 * A block whose count reaches zero more than DDEPTH frees deep is
 * not freed by recursion (that would grow the C stack without bound
 * along a long list or chain).  It used to be abandoned, count zero,
 * for the mark-and-sweep collector, which a busy VM may not run for
 * a long time; dropping one deep structure then held all of it
 * past the first DDEPTH levels.  It is queued here instead and the
 * outermost destroy frees the queue, each entry again recursing at
 * most DDEPTH deep.  The queue is drained before destroy returns,
 * so the collector (which runs only between instructions) never
 * sees a queued block.  If the queue cannot grow, the block is
 * abandoned to the collector as before.
 */
enum
{
	DDEPTH = 64,
};

/* the running VM's (interp.h): two VMs destroying at once each have their own */
#define	dq	(VM->dq)
#define	ndq	(VM->ndq)
#define	dqlen	(VM->dqlen)
#define	ddepth	(VM->ddepth)

int	typesperm = 1;	/* until the first VM runs its first module: interp.h, Permref */

static void
destroyh(Heap *h, ulong pc)
{
	Type *t;
	Prog *p;

	if(heapmonitor != nil)
		heapmonitor(1, h, 0);
	t = h->t;
	if(t != nil) {
		gclock();
		t->free(h, 0);
		gcunlock();
		freetype(t);
	}
#ifdef INFERNO_NATIVE
	USED(pc);
	USED(p);
	poolfree(heapmem, h);
#else
	p = currun();
	poolfreepc(heapmem, h, pc, p != nil ? p->pid : 0);	/* who, for a block freed twice (alloc.c) */
#endif
}

void
destroy(void *v)
{
	Heap *h, **ndqp;

	if(v == H)
		return;

	h = D2H(v);
	{ Bhdr *b; D2B(b, h); }		/* consistency check */

	if(--h->ref > 0)
		return;

	if(ddepth >= DDEPTH) {	/* Protect 'C' thread stack */
		if(ndq == dqlen) {
			ndqp = realloc(dq, (dqlen+256)*sizeof(Heap*));
			if(ndqp == nil)
				return;		/* the collector will find it */
			dq = ndqp;
			dqlen += 256;
		}
		dq[ndq++] = h;
		return;
	}

	ddepth++;
	destroyh(h, getcallerpc(&v));
	if(ddepth == 1) {
		while(ndq > 0)
			destroyh(dq[--ndq], getcallerpc(&v));
	}
	ddepth--;
}

/*
 * A free routine that releases the VM (freeFD, closing a channel that
 * may block; devsrv's channels) lets another thread run the VM, and
 * destroy, while its own destroy is part done: and the depth and queue
 * above are the VM's, not the thread's. The other's destroy counted on
 * from this one's depth; this one, back at its outermost level, saw the
 * other's level still counted and did not drain the queue, then let
 * the collector run (gcunlock), which freed the queued blocks (count
 * zero) as garbage; the other then drained them, destroying freed
 * memory (sysfuzz: a destroy faulting at H-16 in an exception's
 * unwinding, under the JIT; one SEGV in two runs). So such a routine
 * keeps its destroy state across the release, and whoever holds the
 * VM meanwhile starts from none.
 */
void
destroysave(Dsave *s)
{
	s->sdq = dq;
	s->sndq = ndq;
	s->sdqlen = dqlen;
	s->sddepth = ddepth;
	dq = nil;
	ndq = dqlen = ddepth = 0;
}

void
destroyrestore(Dsave *s)
{
	/* what any other thread left is idle: its destroys drained */
	if(dq != nil && dq != s->sdq)
		free(dq);
	dq = s->sdq;
	ndq = s->sndq;
	dqlen = s->sdqlen;
	ddepth = s->sddepth;
}

Type*
dtype(void (*destroy)(Heap*, int), int size, uchar *map, int mapsize)
{
	Type *t;

	t = malloc(sizeof(Type)+mapsize);
	if(t != nil) {
		t->ref = typesperm ? Permref : 1;
		t->free = destroy;
		t->mark = markheap;
		t->size = size;
		t->np = mapsize;
		t->initialize = nil;
		t->destroy = nil;
		if(mapsize > 0)
			memmove(t->map, map, mapsize);
	}
	return t;
}

void*
checktype(void *v, Type *t, char *name, int newref)
{
	Heap *h;

	if(v == H || v == nil)
		error(exNilref);
	h = D2H(v);
	if(t == nil || h->t != t)
		errorf("%s: %s", exType, name);
	if(newref){
		h->ref++;
		Setmark(h);
	}
	return v;
}

void
freetype(Type *t)
{
	if(t == nil || --t->ref > 0)
		return;

	freetypecode(t);
	free(t);
}

void
incmem(void *vw, Type *t)
{
	Heap *h;
	uchar *p;
	int i, c, m;
	WORD **w, **q, *wp;

	w = (WORD**)vw;
	p = t->map;
	for(i = 0; i < t->np; i++) {
		c = *p++;
		if(c != 0) {
			q = w;
			for(m = 0x80; m != 0; m >>= 1) {
				if((c & m) && (wp = *q) != H) {
					h = D2H(wp);
					h->ref++;
					Setmark(h);
				}
				q++;
			}
		}
		w += 8;
	}
}

void
scanptrs(void *vw, Type *t, void (*f)(void*))
{
	uchar *p;
	int i, c, m;
	WORD **w, **q, *wp;

	w = (WORD**)vw;
	p = t->map;
	for(i = 0; i < t->np; i++) {
		c = *p++;
		if(c != 0) {
			q = w;
			for(m = 0x80; m != 0; m >>= 1) {
				if((c & m) && (wp = *q) != H)
					f(D2H(wp));
				q++;
			}
		}
		w += 8;
	}
}

void
initmem(Type *t, void *vw)
{
	int c;
	WORD **w;
	uchar *p, *ep;

	w = (WORD**)vw;
	p = t->map;
	ep = p + t->np;
	while(p < ep) {
		c = *p;
		if(c != 0) {
 			if(BIT(c, 0)) w[7] = H;
			if(BIT(c, 1)) w[6] = H;
			if(BIT(c, 2)) w[5] = H;
			if(BIT(c, 3)) w[4] = H;
			if(BIT(c, 4)) w[3] = H;
			if(BIT(c, 5)) w[2] = H;
			if(BIT(c, 6)) w[1] = H;
			if(BIT(c, 7)) w[0] = H;
		}
		p++;
		w += 8;
	}
}

enum {
	Slicecharge	= 32*1024,	/* blocks from this size are charged to the time slice */
	Slicebytes	= 2048,		/* an instruction's worth of one */
};

/*
 * nheap, or nil if there is no memory: for a caller that holds something
 * a raise would lose (libinterp has no error labels to give it back
 * with).
 */
Heap*
nheapok(int n)
{
	Heap *h;

	h = poolalloc(heapmem, sizeof(Heap)+n);
	if(h == nil)
		return nil;

	/*
	 * A time slice is a count of instructions, and one that makes
	 * megabytes (found, and cleared by whoever asked) is one: 2048 of
	 * them were a slice of a second. A large block is charged to the
	 * slice in hand, an instruction for each Slicebytes of it. The
	 * count is left at 2 at least, which is "run on to where a slice
	 * may end" to the interpreter, the compiled code's next backward
	 * branch or call, and a debugger's step cut short; 1 would stop
	 * the interpreter where it stands (xec.c:/^xec). Outside a slice
	 * the count is nobody's, and xec sets it afresh.
	 */
	if(n >= Slicecharge && R.IC > 2) {
		if(R.IC - 2 > n/Slicebytes)
			R.IC -= n/Slicebytes;
		else
			R.IC = 2;
	}

	h->t = nil;
	h->ref = 1;
	h->color = mutator;
	if(heapmonitor != nil)
		heapmonitor(0, h, n);

	return h;
}

Heap*
nheap(int n)
{
	Heap *h;

	h = nheapok(n);
	if(h == nil)
		error(exHeap);
	return h;
}

/*
 * A Type's ref when it is used to allocate: positive and plausible, or
 * in the band around Permref where shared types live (interp.h) -- an
 * unlocked count there drifts but never leaves it. Anything else is a
 * freed or corrupt Type.
 */
static int
badtyperef(int ref)
{
	if(ref <= 0)
		return 1;
	if(ref <= 50000000)
		return 0;
	return ref < Permref/2 || ref > Permref + Permref/2;
}

Heap*
heapz(Type *t)
{
	Heap *h;

	h = poolalloc(heapmem, sizeof(Heap)+t->size);
	if(h == nil)
		error(exHeap);

	h->t = t;
	if(badtyperef(t->ref)) panic("heap: Type %#p ref %d in use (size %d np %d) -- freed type?", t, t->ref, t->size, t->np);
	t->ref++;
	h->ref = 1;
	h->color = mutator;
	memset(H2D(void*, h), 0, t->size);
	if(t->np)
		initmem(t, H2D(void*, h));
	if(heapmonitor != nil)
		heapmonitor(0, h, t->size);
	return h;
}

Heap*
heap(Type *t)
{
	Heap *h;

	h = poolalloc(heapmem, sizeof(Heap)+t->size);
	if(h == nil)
		error(exHeap);

	h->t = t;
	if(badtyperef(t->ref)) panic("heap: Type %#p ref %d in use (size %d np %d) -- freed type?", t, t->ref, t->size, t->np);
	t->ref++;
	h->ref = 1;
	h->color = mutator;
	/*
	 * Zero the cell.  The Dis `new` instruction is specified to leave
	 * non-pointer slots undefined, and that is exactly what happened:
	 * initmem() rewrites the pointer slots to H, and the scalars between
	 * them kept whatever the recycled pool block last held.  Limbo's
	 * `ref T` with no initializer compiled to INEW (it is INEWZ now), so
	 * every integer member of such an adt was a function of allocation
	 * history -- which is why the interpreter and the JIT disagreed about
	 * which of Charon's Box fields were -1, and why a grid column
	 * collapsed.  Zeroing here makes INEW match INEWZ, as newa() already
	 * matches newaz(), closing the gap for bytecode from any compiler,
	 * and no caller can have depended on the garbage.  t->size is the
	 * exact size handed to poolalloc() above.
	 */
	memset(H2D(void*, h), 0, t->size);
	if(t->np)
		initmem(t, H2D(void*, h));
	if(heapmonitor != nil)
		heapmonitor(0, h, t->size);
	return h;
}

Heap*
heaparray(Type *t, int sz)
{
	Heap *h;
	uint maxalloc;

	/*
	 * The size is an int, and so is the product: the callers that
	 * have a program's number (a channel's buffer) are held to what
	 * nheap can be asked for, as xec.c's acheck holds an array's.
	 */
	if(sz < 0 || t->size < 0)
		error(exNegsize);
	maxalloc = ~0U >> 1;
	if(t->size != 0 && (uint)sz > (maxalloc - sizeof(Array) - sizeof(Heap)) / (uint)t->size)
		error(exHeap);
	h = heaparrayok(t, sz);
	if(h == nil)
		error(exHeap);
	return h;
}

/*
 * heaparray for a size already checked (as above, or acheck), or nil
 * if there is no memory.
 */
Heap*
heaparrayok(Type *t, int sz)
{
	Heap *h;
	Array *a;

	h = nheapok(sizeof(Array) + (t->size*sz));
	if(h == nil)
		return nil;
	h->t = &Tarray;
	Tarray.ref++;
	a = H2D(Array*, h);
	a->t = t;
	a->len = sz;
	a->root = H;
	a->data = (uchar*)a + sizeof(Array);
	initarray(t, a);
	return h;
}

int
hmsize(void *v)
{
	return poolmsize(heapmem, v);
}

void
initarray(Type *t, Array *a)
{
	int i;
	uchar *p;

	if(badtyperef(t->ref)) panic("heap: Type %#p ref %d in use (size %d np %d) -- freed type?", t, t->ref, t->size, t->np);
	t->ref++;
	if(t->np == 0)
		return;

	p = a->data;
	for(i = 0; i < a->len; i++) {
		initmem(t, p);
		p += t->size;
	}
}

void*
arraycpy(Array *sa)
{
	int i;
	Heap *dh;
	Array *da;
	uchar *elemp;
	void **sp, **dp;

	if(sa == H)
		return H;

	dh = nheap(sizeof(Array) + sa->t->size*sa->len);
	dh->t = &Tarray;
	Tarray.ref++;
	da = H2D(Array*, dh);
	da->t = sa->t;
	if(badtyperef(da->t->ref)) panic("heap: Type %#p ref %d in use (array) -- freed type?", da->t, da->t->ref);
	da->t->ref++;
	da->len = sa->len;
	da->root = H;
	da->data = (uchar*)da + sizeof(Array);
	if(da->t == &Tarray) {
		dp = (void**)da->data;
		sp = (void**)sa->data;
		/*
		 * Maximum depth of this recursion is set by DADEPTH
		 * in include/isa.h
		 */
		for(i = 0; i < sa->len; i++)
			dp[i] = arraycpy(sp[i]);			
	}
	else {
		memmove(da->data, sa->data, da->len*sa->t->size);
		elemp = da->data;
		for(i = 0; i < sa->len; i++) {
			incmem(elemp, da->t);
			elemp += da->t->size;
		}
	}
	return da;
}

void
newmp(void *dst, void *src, Type *t)
{
	Heap *h;
	int c, i, m;
	void **uld, *wp, **q;

	memmove(dst, src, t->size);
	uld = dst;
	for(i = 0; i < t->np; i++) {
		c = t->map[i];
		if(c != 0) {
			m = 0x80;
			q = uld;
			while(m != 0) {
				if((m & c) && (wp = *q) != H) {
					h = D2H(wp);
					if(h->t == &Tarray)
						*q = arraycpy(wp);
					else {
						h->ref++;
						Setmark(h);
					}
				}
				m >>= 1;
				q++;
			}
		}
		uld += 8;
	}
}
