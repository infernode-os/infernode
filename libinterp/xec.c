#include <lib9.h>
#include "isa.h"
#include "interp.h"
#include "raise.h"
#include "kernel.h"
#include "pool.h"

Vm	vm0 = {		/* the VM; R is the running VM's registers (interp.h) */
	.vgccolor = 3,
	.marker = 1,
	.sweeper = 2,
	.quanta = 50,		/* gc.c's Quanta */
	.gct = 1,
};
String	snil;			/* String known to be zero length */

#define Stmp	*((WORD*)(R.FP+NREG*IBY2WD))
#define Dtmp	*((WORD*)(R.FP+(NREG+2)*IBY2WD))

#include "opreg.h"
#define OP(fn)	void fn(OPARGS)
#define B(r)	*((BYTE*)(R.r))
#define W(r)	*((WORD*)(R.r))
#define UW(r)	*((UWORD*)(R.r))
#define F(r)	*((REAL*)(R.r))
#define V(r)	*((LONG*)(R.r))	
#define UV(r)	*((ULONG*)(R.r))	
#define	S(r)	*((String**)(R.r))
#define	A(r)	*((Array**)(R.r))
#define	L(r)	*((List**)(R.r))
#define P(r)	*((WORD**)(R.r))
#define C(r)	*((Channel**)(R.r))
#define T(r)	*((void**)(R.r))
#define JMP(r)	R.PC = *(Inst**)(R.r)
#define SH(r)	*((SHORT*)(R.r))

/*
 * A Limbo int is 32 bits. On this VM a WORD is the pointer size, 64
 * bits, and an int lives in a 64-bit slot; the invariant that makes
 * that work is that the slot always holds the int SIGN-EXTENDED.
 * Every comparison and every conversion reads the whole slot, so a
 * result left with junk in its upper half is a value that prints as
 * -1 and is not equal to -1 (a dossrv wstat that ignored nulldir,
 * a shift that would not sign-extend). CW() is that invariant: every
 * w-typed result goes through it. The JITs keep the same invariant
 * with a sign-extension before each store.
 */
#define CW(v)	((WORD)(int)(v))
#define SR(r)	*((SREAL*)(R.r))

/*
 * PC alignment check: valid for fixed-width ISAs (ARM64, ARM, MIPS, SPARC,
 * Power — all 4-byte instructions) but not for x86/AMD64 where instructions
 * are variable-length (1–15 bytes) and JIT code addresses have no alignment
 * guarantee.
 */
#if defined(__x86_64__) || defined(__i386__) || defined(_M_X64) || defined(_M_IX86)
#define PC_MISALIGNED(pc)	0
#else
#define PC_MISALIGNED(pc)	((ulong)(pc) & 3)
#endif

OP(runt) {}
OP(negf) { F(d) = -F(s); }
OP(jmp)  { JMP(d); }
OP(movpc){ T(d) = &R.M->prog[W(s)]; }
OP(movm) { memmove(R.d, R.s, W(m)); }
OP(lea)  { W(d) = (WORD)R.s; }
OP(movb) { B(d) = B(s); }
OP(movw) { W(d) = W(s); }
OP(movf) { F(d) = F(s); }
OP(movl) { V(d) = V(s); }
OP(cvtbw){ W(d) = B(s); }
OP(cvtwb){ B(d) = W(s); }
OP(cvtrf){ F(d) = SR(s); }
OP(cvtfr){ SR(d) = F(s); }
OP(cvtws){ SH(d) = W(s); }
OP(cvtsw){ W(d) = SH(s); }
OP(cvtwf){ F(d) = W(s); }
OP(addb) { B(d) = B(m) + B(s); }
OP(addw) { W(d) = CW(W(m) + W(s)); }
OP(addl) { V(d) = UV(m) + UV(s); }
OP(addf) { F(d) = F(m) + F(s); }
OP(subb) { B(d) = B(m) - B(s); }
OP(subw) { W(d) = CW(W(m) - W(s)); }
OP(subl) { V(d) = UV(m) - UV(s); }
OP(subf) { F(d) = F(m) - F(s); }
OP(divb) { if(B(s) == 0) error(exZdiv); B(d) = B(m) / B(s); }
OP(divw) { if(W(s) == 0) error(exZdiv); W(d) = CW((vlong)(int)W(m) / (vlong)(int)W(s)); }
/*
 * The most negative big over -1 overflows: in C it is undefined, and
 * x86's idiv traps on it ("sys: fp: exception") where arm64's sdiv
 * wraps. It wraps here, on every platform, and the JITs do the same.
 */
OP(divl) { if(V(s) == 0) error(exZdiv); if(V(s) == -1) V(d) = (LONG)-(ULONG)V(m); else V(d) = V(m) / V(s); }
OP(divf) { F(d) = F(m) / F(s); }
OP(modb) { if(B(s) == 0) error(exZdiv); B(d) = B(m) % B(s); }
OP(modw) { if(W(s) == 0) error(exZdiv); W(d) = CW((vlong)(int)W(m) % (vlong)(int)W(s)); }
OP(modl) { if(V(s) == 0) error(exZdiv); if(V(s) == -1) V(d) = 0; else V(d) = V(m) % V(s); }
OP(mulb) { B(d) = B(m) * B(s); }
OP(mulw) { W(d) = CW((UWORD)W(m) * (UWORD)W(s)); }
OP(mull) { V(d) = UV(m) * UV(s); }
OP(mulf) { F(d) = F(m) * F(s); }
OP(andb) { B(d) = B(m) & B(s); }
OP(andw) { W(d) = CW(W(m) & W(s)); }
OP(andl) { V(d) = V(m) & V(s); }
OP(xorb) { B(d) = B(m) ^ B(s); }
OP(xorw) { W(d) = CW(W(m) ^ W(s)); }
OP(xorl) { V(d) = V(m) ^ V(s); }
OP(orb)  { B(d) = B(m) | B(s); }
OP(orw)  { W(d) = CW(W(m) | W(s)); }
OP(orl)  { V(d) = V(m) | V(s); }
/*
 * A shift's count is taken mod 64 and the value as 64 bits, then cut to
 * its size, as shlw and lsrw already did: a byte or big shifted by its
 * width or more was undefined in C (int << 33 is a shift by 1 where the
 * compiler masks to 5 bits, so the interpreter gave 144 for 200 << 33
 * while the arm64 and riscv64 JITs gave 0). disfuzz found it.
 */
OP(shlb) { B(d) = (uvlong)B(m) << (W(s) & 63); }
OP(shlw) { W(d) = CW((uvlong)(u32int)W(m) << (W(s) & 63)); }
OP(shll) { V(d) = (uvlong)V(m) << (W(s) & 63); }
OP(shrb) { B(d) = (uvlong)B(m) >> (W(s) & 63); }
OP(shrw) { W(d) = CW((vlong)(int)W(m) >> (W(s) & 63)); }
OP(shrl) { V(d) = V(m) >> (W(s) & 63); }
OP(lsrw) { W(d) = CW((uvlong)(u32int)W(m) >> (W(s) & 63)); }
OP(lsrl) { V(d) = UV(m) >> (W(s) & 63); }
OP(beqb) { if(B(s) == B(m)) JMP(d); }
OP(bneb) { if(B(s) != B(m)) JMP(d); }
OP(bltb) { if(B(s) <  B(m)) JMP(d); }
OP(bleb) { if(B(s) <= B(m)) JMP(d); }
OP(bgtb) { if(B(s) >  B(m)) JMP(d); }
OP(bgeb) { if(B(s) >= B(m)) JMP(d); }
OP(beqw) { if(W(s) == W(m)) JMP(d); }
OP(bnew) { if(W(s) != W(m)) JMP(d); }
OP(bltw) { if(W(s) <  W(m)) JMP(d); }
OP(blew) { if(W(s) <= W(m)) JMP(d); }
OP(bgtw) { if(W(s) >  W(m)) JMP(d); }
OP(bgew) { if(W(s) >= W(m)) JMP(d); }
OP(beql) { if(V(s) == V(m)) JMP(d); }
OP(bnel) { if(V(s) != V(m)) JMP(d); }
OP(bltl) { if(V(s) <  V(m)) JMP(d); }
OP(blel) { if(V(s) <= V(m)) JMP(d); }
OP(bgtl) { if(V(s) >  V(m)) JMP(d); }
OP(bgel) { if(V(s) >= V(m)) JMP(d); }
OP(beqf) { if(F(s) == F(m)) JMP(d); }
OP(bnef) { if(F(s) != F(m)) JMP(d); }
OP(bltf) { if(F(s) <  F(m)) JMP(d); }
OP(blef) { if(F(s) <= F(m)) JMP(d); }
OP(bgtf) { if(F(s) >  F(m)) JMP(d); }
OP(bgef) { if(F(s) >= F(m)) JMP(d); }
OP(beqc) { if(stringcmp(S(s), S(m)) == 0) JMP(d); }
OP(bnec) { if(stringcmp(S(s), S(m)) != 0) JMP(d); }
OP(bltc) { if(stringcmp(S(s), S(m)) <  0) JMP(d); }
OP(blec) { if(stringcmp(S(s), S(m)) <= 0) JMP(d); }
OP(bgtc) { if(stringcmp(S(s), S(m)) >  0) JMP(d); }
OP(bgec) { if(stringcmp(S(s), S(m)) >= 0) JMP(d); }
OP(iexit){ error(""); }
OP(cvtwl){ V(d) = W(s); }
OP(cvtlw){ W(d) = CW(V(s)); }
OP(cvtlf){ F(d) = V(s); }
/*
 * A real to an integer rounds half away from zero. Adding .5 and
 * truncating is not that: f + .5 is rounded to a double first, so an odd
 * integer from 2^52 to 2^53 came out one too high, and
 * 0.49999999999999994 came out 1. Adding the double just below .5 and
 * truncating is exact for every f (the JITs use the same constant).
 */
#define RHALF	0.49999999999999994	/* 0x3FDFFFFFFFFFFFFF */

OP(cvtfl)
{
	REAL f;

	f = F(s);
	V(d) = f < 0 ? f - RHALF : f + RHALF;
}
OP(cvtfw)
{
	REAL f;

	f = F(s);
	if(f != f){	/* NaN: 0, as amd64 and arm64 give it; C leaves it to the host (riscv64 -1) */
		W(d) = 0;
		return;
	}
	W(d) = CW((vlong)(f < 0 ? f - RHALF : f + RHALF));
}
OP(cvtcl)
{
	String *s;

	s = S(s);
	if(s == H)
		V(d) = 0;
	else
		V(d) = strtoll(string2c(s), nil, 10);
}
OP(iexpw)
{
	int inv;
	WORD x, n, r;

	x = W(m);
	n = W(s);
	inv = 0;
	if(n < 0){
		if(x == 0)
			error(exZdiv);	/* as the compiler says of a constant */
		n = -n;
		inv = 1;
	}
	r = 1;
	for(;;){
		if(n&1)
			r *= x;
		if((n >>= 1) == 0)
			break;
		x *= x;
	}
	if(inv)
		r = r == 1 || r == -1? r: 0;	/* 1/r, and r may have wrapped to 0 */
	W(d) = CW(r);
}
OP(iexpl)
{
	int inv;
	WORD n;
	LONG x, r;

	x = V(m);
	n = W(s);
	inv = 0;
	if(n < 0){
		if(x == 0)
			error(exZdiv);
		n = -n;
		inv = 1;
	}
	r = 1;
	for(;;){
		if(n&1)
			r *= x;
		if((n >>= 1) == 0)
			break;
		x *= x;
	}
	if(inv)
		r = r == 1 || r == -1? r: 0;	/* 1/r, and r may have wrapped to 0 */
	V(d) = r;
}
OP(iexpf)
{
	int inv;
	WORD n;
	REAL x, r;

	x = F(m);
	n = W(s);
	inv = 0;
	if(n < 0){
		n = -n;
		inv = 1;
	}
	r = 1;
	for(;;){
		if(n&1)
			r *= x;
		if((n >>= 1) == 0)
			break;
		x *= x;
	}
	if(inv)
		r = 1/r;
	F(d) = r;
}
OP(indx)
{
	ulong i;
	Array *a;

	a = A(s);
	i = W(d);
	if(a == H || i >= a->len)
		error(exBounds);
	W(m) = (WORD)(a->data+i*a->t->size);
}
OP(indw)
{
	ulong i;
	Array *a;

	a = A(s);
	i = W(d);
	if(a == H || i >= a->len)
		error(exBounds);
	W(m) = (WORD)(a->data+i*sizeof(WORD));
}
OP(indf)
{
	ulong i;
	Array *a;

	a = A(s);
	i = W(d);
	if(a == H || i >= a->len)
		error(exBounds);
	W(m) = (WORD)(a->data+i*sizeof(REAL));
}
OP(indl)
{
	ulong i;
	Array *a;

	a = A(s);
	i = W(d);
	if(a == H || i >= a->len)
		error(exBounds);
	W(m) = (WORD)(a->data+i*sizeof(LONG));
}
OP(indb)
{
	ulong i;
	Array *a;

	a = A(s);
	i = W(d);
	if(a == H || i >= a->len)
		error(exBounds);
	W(m) = (WORD)(a->data+i*sizeof(BYTE));
}
OP(movp)
{
	Heap *h;
	WORD *dv, *sv;

	sv = P(s);
	if(sv != H) {
		h = D2H(sv);
		h->ref++;
		Setmark(h);
	}
	dv = P(d);
	P(d) = sv;
	destroy(dv);
}
OP(movmp)
{
	Type *t;

	t = R.M->type[W(m)];

	/*
	 * Compiled code gives this copy to C with the addresses it made:
	 * of a nil ref, nil and a displacement.  Asked for here, as hd
	 * and tl are below.
	 */
	if((uintptr)R.s + 1 <= 64*1024 || (uintptr)R.d + 1 <= 64*1024)
		error(exNilref);
	incmem(R.s, t);
	if (t->np)
		freeptrs(R.d, t);
	memmove(R.d, R.s, t->size);
}
OP(new)
{
	Heap *h;
	WORD **wp, *t;

	h = heap(R.M->type[W(s)]);
	wp = R.d;
	t = *wp;
	*wp = H2D(WORD*, h);
	destroy(t);
}
OP(newz)
{
	Heap *h;
	WORD **wp, *t;

	h = heapz(R.M->type[W(s)]);
	wp = R.d;
	t = *wp;
	*wp = H2D(WORD*, h);
	destroy(t);
}
OP(mnewz)
{
	Heap *h;
	WORD **wp, *t;
	Modlink *ml;

	ml = *(Modlink**)R.s;
	if(ml == H)
		error(exModule);
	h = heapz(ml->type[W(m)]);
	wp = R.d;
	t = *wp;
	*wp = H2D(WORD*, h);
	destroy(t);
}
OP(frame)
{
	Type *t;
	Frame *f;
	uchar *nsp;

	t = R.M->type[W(s)];
	nsp = R.SP + t->size;
	if(nsp >= R.TS) {
		R.s = t;
		extend();
		T(d) = R.s;
		return;
	}
	f = (Frame*)R.SP;
	R.SP  = nsp;
	f->t  = t;
	f->mr = nil;
	if (t->np)
		initmem(t, f);
	T(d) = f;
}
OP(mframe)
{
	Type *t;
	Frame *f;
	uchar *nsp;
	Modlink *ml;
	int o;

	if(cflag > 3)
		fprint(2, "mframe ENTER: R.s=%p R.d=%p R.m=%p\n", R.s, R.d, R.m);
	if(cflag > 1) {
		print("mframe ENTRY: R.s=%p *R.s=%p R.m=%p R.MP=%p R.M=%p R.FP=%p\n",
			R.s, R.s ? *(void**)R.s : nil, R.m, R.MP, R.M, R.FP);
		/* Show what's at various FP offsets to diagnose indirect operand issues */
		print("mframe FP offsets: +80=%p +88=%p +96=%p +112=%p\n",
			*(void**)((uchar*)R.FP + 80),
			*(void**)((uchar*)R.FP + 88),
			*(void**)((uchar*)R.FP + 96),
			*(void**)((uchar*)R.FP + 112));
		/* Check if R.s matches any expected computation */
		if(R.s && (uchar*)R.s >= R.FP && (uchar*)R.s < R.FP + 256)
			print("  R.s is WITHIN frame! offset=%ld\n", (long)((uchar*)R.s - R.FP));
	}

	ml = *(Modlink**)R.s;
	if(ml == H) {
		error(exModule);
	}

	o = W(m);
	if(cflag > 1)
		print("mframe: o=%d ml=%p ml->nlinks=%d ml->m=%p\n", o, ml, ml->nlinks, ml->m);
	if(o >= 0){
		if(o >= ml->nlinks) {
			print("mframe ERROR: o=%d >= nlinks=%d\n", o, ml->nlinks);
			error("invalid mframe");
		}
		t = ml->links[o].frame;
		if(cflag > 1)
			print("mframe: links[%d].frame=%p\n", o, t);
	}
	else
		t = ml->m->ext[-o-1].frame;
	if(t == nil)
		error(exModule);	/* a function that version has not (Import.opt) */
	if(cflag > 1)
		print("mframe: t=%p about to access t->size\n", t);
	nsp = R.SP + t->size;
	if(nsp >= R.TS) {
		R.s = t;
		extend();
		if(cflag > 3)
			fprint(2, "mframe(extend): R.d=%p stored=%p\n", R.d, R.s);
		T(d) = R.s;
		return;
	}
	f = (Frame*)R.SP;
	R.SP = nsp;
	f->t = t;
	f->mr = nil;
	if (t->np)
		initmem(t, f);
	if(cflag > 3)
		fprint(2, "mframe: R.d=%p stored=%p\n", R.d, f);
	T(d) = f;
}
void
acheck(int tsz, int sz)
{
	uint maxalloc;

	if(tsz < 0 || sz < 0)
		error(exNegsize);
	/* nheap takes int, so bound the product to its actual input domain. */
	maxalloc = ~0U >> 1;
	if(tsz != 0 && (uint)sz > (maxalloc - sizeof(Array) - sizeof(Heap)) / (uint)tsz)
		error(exHeap);
}
OP(newa)
{
	int sz, nbytes;
	Type *t;
	Heap *h;
	Array *a, *at, **ap;

	t = R.M->type[W(m)];
	sz = W(s);
	acheck(t->size, sz);
	nbytes = t->size * sz;		/* element storage; acheck() bounded it */
	h = nheap(sizeof(Array) + nbytes);
	h->t = &Tarray;
	Tarray.ref++;
	a = H2D(Array*, h);
	a->t = t;
	a->len = sz;
	a->root = H;
	a->data = (uchar*)a + sizeof(Array);
	/*
	 * Zero the element storage.  Limbo specifies that array elements are
	 * created with their zero value, but nheap() returns recycled heap
	 * memory that still holds whatever the previous owner left behind.
	 * For pointer-element types initarray() rewrites every slot to H, but
	 * for value types (byte, int, real, ...) it is a no-op (t->np==0), so
	 * without this memset such arrays would expose stale bytes from freed
	 * objects -- a correctness bug (e.g. an uninitialised cipher IV) and an
	 * information-disclosure risk.  Fresh arena memory is zero, which is why
	 * the gap only shows up once a block is reused.  This makes INEWA match
	 * INEWAZ; the compiler's -z (arrayz) flag is now redundant for safety.
	 * nbytes is exactly the size handed to nheap() above, so this never
	 * writes past the element storage.
	 */
	memset(a->data, 0, nbytes);
	initarray(t, a);

	ap = R.d;
	at = *ap;
	*ap = a;
	destroy(at);
}
OP(newaz)
{
	int sz, nbytes;
	Type *t;
	Heap *h;
	Array *a, *at, **ap;

	t = R.M->type[W(m)];
	sz = W(s);
	acheck(t->size, sz);
	nbytes = t->size * sz;
	h = nheap(sizeof(Array) + nbytes);
	h->t = &Tarray;
	Tarray.ref++;
	a = H2D(Array*, h);
	a->t = t;
	a->len = sz;
	a->root = H;
	a->data = (uchar*)a + sizeof(Array);
	memset(a->data, 0, nbytes);
	initarray(t, a);

	ap = R.d;
	at = *ap;
	*ap = a;
	destroy(at);
}
Channel*
cnewc(Type *t, void (*mover)(OPARGS), int len)
{
	Heap *h;
	Channel *c;

	/*
	 * The buffer is an array of len elements, and len is the
	 * program's. It went to heaparray as it was, which multiplied it
	 * by the element's size in an int: chan[16r20000000] of big asks
	 * for 2^32 bytes, which is none, and got an array that says it has
	 * 2^29 elements and has no storage. Each send then stored its
	 * value further up the heap. Asked before anything is made.
	 */
	if(len < 0)
		error(exNegsize);
	if(len > 0)	/* (with no buffer there may be no type: newcm's) */
		acheck(t->size, len);

	h = heap(&Tchannel);
	c = H2D(Channel*, h);
	c->buf = H;
	c->send = malloc(sizeof(Progq));
	c->recv = malloc(sizeof(Progq));
	if(c->send == nil || c->recv == nil){
		/*
		 * The channel, unreferenced, is freed now (freechan): its
		 * queues nil, not the freed ones, and its buffer H, not
		 * nil. Left as they were, the collector freed it later
		 * through freed memory (killcomm; a malloc refused,
		 * os/port/chaos.c).
		 */
		free(c->send);
		free(c->recv);
		c->send = c->recv = nil;
		c->mover = nil;
		destroy(c);
		error(exNomem);
	}
	c->send->prog = c->recv->prog = nil;
	c->send->next = c->recv->next = nil;
	c->mover = mover;
	c->buf = H;
	if(len > 0)
		c->buf = H2D(Array*, heaparray(t, len));
	c->front = 0;
	c->size = 0;
	if(mover == movtmp){
		c->mid.t = t;
		t->ref++;
	}
	return c;
}
Channel*
newc(Type *t, void (*mover)(OPARGS))
{
	RPDECL;
	Channel **cp, *oldc;
	WORD len;

	len = 0;
	if(R.m != R.d){
		len = W(m);
		if(len < 0)
			error(exNegsize);
	}
	cp = R.d;
	oldc = *cp;
	*cp = cnewc(t, mover, len);
	destroy(oldc);
	return *cp;
}
OP(newcl)  { newc(&Tlong, movl);  }
OP(newcb)  { newc(&Tbyte, movb);  }
OP(newcw)  { newc(&Tword, movw);  }
OP(newcf)  { newc(&Treal, movf);  }
OP(newcp)  { newc(&Tptr, movp);  }
/*
 * A channel of values with no pointers, of a size no instruction names.
 * Its buffer is an array of a type made for it, which is malloc'd: made
 * first, it was lost whenever the channel or the buffer could not be
 * (a buffer too big for the heap, in a loop: the kernel's pool, for
 * good), and was not looked at for nil.  The channel is made first, with
 * no buffer, and then the type and the buffer's storage without raising.
 */
OP(newcm)
{
	Channel *c, **cp, *oldc;
	Type *t;
	Heap *h;
	WORD len, size;

	size = W(s);
	len = 0;
	if(R.m != R.d)
		len = W(m);
	if(len < 0)
		error(exNegsize);
	if(len > 0)
		acheck(size, len);
	c = cnewc(nil, movm, 0);
	c->mid.w = size;
	if(len > 0){
		t = dtype(nil, size, nil, 0);
		h = nil;
		if(t != nil)
			h = heaparrayok(t, len);
		if(h == nil){
			destroy(c);
			if(t == nil)
				error(exNomem);
			freetype(t);
			error(exHeap);
		}
		c->buf = H2D(Array*, h);
		freetype(t);	/* the array has it now */
	}
	cp = R.d;
	oldc = *cp;
	*cp = c;
	destroy(oldc);
}
OP(newcmp)
{
	newc(R.M->type[W(s)], movtmp);
}
OP(icase)
{
	WORD v, *t, *l, d, n, n2;

	v = W(s);
	t = (WORD*)((WORD)R.d + IBY2WD);
	n = t[-1];
	if(n < 0)
		n = -n - 1;
	d = t[n*3];

	while(n > 0) {
		n2 = n >> 1;
		l = t + n2*3;
		if(v < l[0]) {
			n = n2;
			continue;
		}
		if(v >= l[1]) {
			t = l+3;
			n -= n2 + 1;
			continue;
		}
		d = l[2];
		break;
	}
	if(R.M->compiled) {
		R.PC = (Inst*)d;
		if(PC_MISALIGNED(R.PC))
			print("BUG: icase: misaligned PC=%p d=%lx module=%s prog=%p\n",
				R.PC, (ulong)d, R.M->m ? R.M->m->name : "?",
				(void*)R.M->m->prog);
		return;
	}
	R.PC = R.M->prog + d;
}
OP(casel)
{
	WORD *t, *l, d, n, n2;
	LONG v;

	/* casel table layout follows limbo dis.c Tcasel: a count in a
	 * 2*IBY2WD slot, then per case [lo][hi][pc+pad] where the 64-bit
	 * bounds are IBY2LG each and the pc pads to 2*IBY2WD, then the
	 * default pc. With IBY2WD == IBY2LG == 8 that is a 4-WORD stride
	 * with the pc at l[2]. The historical walk assumed the 32-bit
	 * shape (6 4-byte words, pc at l[4]); on this port it read garbage
	 * bounds and a wild destination the first time any module used
	 * `case big` (INFR-355 salvaged ventisrv, the first in the tree). */
	v = V(s);
	t = (WORD*)((WORD)R.d + 2*IBY2WD);
	n = t[-2];
	if(n < 0)
		n = -n - 1;
	d = t[n*4];

	while(n > 0) {
		n2 = n >> 1;
		l = t + n2*4;
		if(v < (LONG)l[0]) {
			n = n2;
			continue;
		}
		if(v >= (LONG)l[1]) {
			t = l+4;
			n -= n2 + 1;
			continue;
		}
		d = l[2];
		break;
	}
	if(R.M->compiled) {
		R.PC = (Inst*)d;
		if(PC_MISALIGNED(R.PC))
			print("BUG: casel: misaligned PC=%p d=%lx module=%s prog=%p\n",
				R.PC, (ulong)d, R.M->m ? R.M->m->name : "?",
				(void*)R.M->m->prog);
		return;
	}
	R.PC = R.M->prog + d;
}
OP(casec)
{
	WORD *l, *t, *e, n, n2, r;
	String *sl, *sh, *sv;

	sv = S(s);
	t = (WORD*)((WORD)R.d + IBY2WD);
	n = t[-1];
	if(n < 0)
		n = -n - 1;
	e = t + n*3;
	if(n > 2){
		while(n > 0){
			n2 = n>>1;
			l = t + n2*3;
			sl = (String*)l[0];
			r = stringcmp(sv, sl);
			if(r == 0){
				e = &l[2];
				break;
			}
			if(r < 0){
				n = n2;
				continue;
			}
			sh = (String*)l[1];
			if(sh == H || stringcmp(sv, sh) > 0){
				t = l+3;
				n -= n2+1;
				continue;
			}
			e = &l[2];
			break;
		}
		t = e;
	}
	else{
		while(t < e) {
			sl = (String*)t[0];
			sh = (String*)t[1];
			if(sh == H) {
				if(stringcmp(sl, sv) == 0) {
					t = &t[2];
					goto found;
				}
			}
			else
			if(stringcmp(sl, sv) <= 0 && stringcmp(sh, sv) >= 0) {
				t = &t[2];
				goto found;
			}
			t += 3;
		}
	}
found:
	if(R.M->compiled) {
		R.PC = (Inst*)*t;
		if(PC_MISALIGNED(R.PC))
			print("BUG: casec: misaligned PC=%p t=%p *t=%lx module=%s prog=%p\n",
				R.PC, t, (ulong)*t, R.M->m ? R.M->m->name : "?",
				(void*)R.M->m->prog);
		return;
	}
	R.PC = R.M->prog + t[0];
}
OP(igoto)
{
	WORD *t;

	t = (WORD*)((WORD)R.d + (W(s) * IBY2WD));
	if(R.M->compiled) {
		R.PC = (Inst*)t[0];
		if(PC_MISALIGNED(R.PC))
			print("BUG: igoto: misaligned PC=%p module=%s prog=%p\n",
				R.PC, R.M->m ? R.M->m->name : "?",
				(void*)R.M->m->prog);
		return;
	}
	R.PC = R.M->prog + t[0];
}
OP(call)
{
	Frame *f;

	f = T(s);
	f->lr = R.PC;
	f->fp = R.FP;
	R.FP = (uchar*)f;
	JMP(d);
}
OP(spawn)
{
	Prog *p;

	p = newprog(currun(), R.M);
	p->reg.PC = *(Inst**)R.d;
	newstack(p);
	unframe();
}
OP(mspawn)
{
	Prog *p;
	Modlink *ml;
	int o;

	ml = *(Modlink**)R.d;
	if(ml == H)
		error(exModule);
	if(ml->prog == nil)
		error(exSpawn);
	p = newprog(currun(), ml);
	o = W(m);
	if(o >= 0)
		p->reg.PC = ml->links[o].u.pc;
	else
		p->reg.PC = ml->m->ext[-o-1].u.pc;
	newstack(p);
	unframe();
}
/*
 * The Modlink a compiled module returned from for the last time (OP(ret)),
 * held until nothing can be executing its code. That is certain once
 * the compiled code has come back to xec, and it is also certain when
 * another return comes to OP(ret): that call is from another module's
 * code, and the first module has no reference left that could run it.
 * Each VM has one R, and so one of these (Vm.vretpending). Nothing else refers to it, so
 * the collector is told of it (gc.c, rootset), or it would be swept.
 */

static void
retrelease(void)
{
	RPDECL;
	Modlink *ml;

	ml = retpending;
	if(ml != nil){
		retpending = nil;
		destroy(ml);
	}
}

OP(ret)
{
	Frame *f;
	Modlink *m;

	/*
	 * R.t says whether compiled code must leave for the interpreter
	 * when this returns (the JITs punt a return here and test it
	 * after).  It is set below only when it must; left as it was,
	 * it is whatever the last punted instruction said: OP(mcall)
	 * sets it on every call between modules, so a return punted
	 * after one (from a frame in a stack extension, say) left
	 * compiled code for the scheduler every time.
	 */
	R.t = 0;
	f = (Frame*)R.FP;
	R.FP = f->fp;
	if(R.FP == nil) {
		R.FP = (uchar*)f;
#ifdef _WIN32
		/*
		 * On Windows x64, longjmp uses RtlUnwindEx which requires
		 * stack unwind info (.pdata/.xdata) for every frame on the
		 * stack.  JIT code has no unwind tables, so longjmp through
		 * JIT frames crashes.  Instead, set p->kill so the next
		 * xec() call raises the error from C code (which has proper
		 * unwind info), and set R.t to exit comvec via TCHECK.
		 */
		if(R.M->compiled) {
			currun()->kill = "";
			R.t = 1;
			return;
		}
#endif
		error("");
	}
	R.SP = (uchar*)f;
	R.PC = f->lr;
	m = f->mr;

	if(R.M->compiled && m != nil && m->compiled && PC_MISALIGNED(R.PC)) {
		print("BUG: ret: misaligned f->lr=%p\n", R.PC);
		print("  returning to %s compiled=%d prog=%p\n",
			m->m ? m->m->name : "?", m->compiled,
			m->m ? (void*)m->m->prog : nil);
		print("  from %s\n", R.M->m ? R.M->m->name : "?");
	}

	if(f->t == nil)
		unextend(f);
	else if (f->t->np)
		freeptrs(f, f->t);

	if(m != nil) {
		Modlink *old;

		if(R.M->compiled != m->compiled) {
			R.IC = 1;
			R.t = 1;
		}
		old = R.M;
		R.M = m;
		R.MP = m->MP;
		/*
		 * A compiled module returns through this function by a call
		 * from its own code (the JITs' ret macro punts here when the
		 * module's Modlink is about to lose its last reference), and
		 * that call returns into the same code. Destroying the last
		 * reference now would unload the module and unmap its code
		 * (freemod, freejitcode) with the return still to run in it:
		 * a jump into unmapped memory. So the release waits until
		 * control is back in C (xec, retrelease).
		 */
		if(old->compiled && D2H(old)->ref == 1){
			retrelease();
			retpending = old;
		}else
			destroy(old);
	}
}
OP(iload)
{
	char *n;
	Import *ldt;
	Module *m;
	Modlink *ml, **mp, *t;
	Heap *h;
	Prog *p;
	int nn, list = 0;
	ulong by;
	char path[1024];

	/*
	 * The path is copied: readmod lets the VM go while it reads the
	 * file, and the string it came from may be another Prog's to free
	 * meanwhile.
	 */
	n = string2c(S(s));
	nn = strlen(n);
	if(nn >= sizeof(path)){
		/* no module: nil, as for any file that cannot be opened */
		kwerrstr("module path too long");
		mp = R.d;
		t = *mp;
		*mp = H;
		destroy(t);
		return;
	}
	memmove(path, n, nn+1);
	n = path;
	m = R.M->m;
	if(m->rt & HASLDT)
		ldt = m->ldt[list = W(m)];
	else{
		ldt = nil;
		error("obsolete dis");
	}

	by = m->lid[list];
	if(strcmp(n, "$self") == 0) {
		/* a call finishing in a version that was replaced: what it calls is the new (relink.c) */
		while(m->newer != nil)
			m = m->newer;
		m->ref++;
		ml = linkmod(m, ldt, 0);
		if(ml != H) {
			ml->MP = R.M->MP;
			h = D2H(ml->MP);
			h->ref++;
			Setmark(h);
		}
	}
	else {
		m = readmod(n, lookmod(n), 1);
		ml = linkmod(m, ldt, 1);
		if(R.M->compiled && PC_MISALIGNED(R.PC))
			print("BUG: iload: R.PC=%p misaligned after linkmod %s\n", R.PC, n);
	}

	/* whose list it is called by, for relink */
	if(ml != H){
		ml->by = by;
	}
	mp = R.d;
	t = *mp;
	*mp = ml;
	destroy(t);

	/*
	 * Killed while the file was read: the load gave nothing, and the
	 * Prog went on to use it and died of "module not loaded" instead,
	 * broken and kept (progexit).  As after any call that lets the VM go.
	 */
	p = currun();
	if(p->kill != nil)
		error(p->kill);
}
OP(mcall)
{
	Heap *h;
	Prog *p;
	Frame *f;
	Linkpc *l;
	Modlink *ml;
	int o;

	if(cflag > 1)
		print("mcall ENTRY: R.d=%p *R.d=%p R.m=%p R.FP=%p\n",
			R.d, R.d ? *(void**)R.d : nil, R.m, R.FP);

	ml = *(Modlink**)R.d;
	if(ml == H)
		error(exModule);
	f = T(s);
	f->lr = R.PC;
	f->fp = R.FP;
	f->mr = R.M;

	if(cflag > 1)
		print("mcall: f=%p f->fp=%p (saved R.FP)\n", f, f->fp);

	R.FP = (uchar*)f;
	if(cflag > 1)
		print("mcall: set R.FP=%p (new frame)\n", R.FP);
	R.M = ml;
	h = D2H(ml);
	h->ref++;

	o = W(m);
	if(cflag > 1)
		print("mcall: o=%d ml->prog=%p ml->compiled=%d ml->nlinks=%d\n",
			o, ml->prog, ml->compiled, ml->nlinks);
	if(o >= 0)
		l = &ml->links[o].u;
	else
		l = &ml->m->ext[-o-1].u;
	if(cflag > 1)
		print("mcall: l=%p l->pc=%p (as void*=%p)\n", l, l->pc, (void*)l->pc);
	if(ml->prog == nil) {
		if(cflag > 1)
			print("mcall: calling built-in runt=%p R.PC_before=%p\n", l->runt, R.PC);
		l->runt(f);
		if(cflag > 1)
			print("mcall: built-in returned R.PC_after=%p\n", R.PC);
		h->ref--;
		R.M = f->mr;
		R.SP = R.FP;
		if(cflag > 1)
			print("mcall: before restore: R.FP=%p f->fp=%p\n", R.FP, f->fp);
		R.FP = f->fp;
		if(cflag > 1)
			print("mcall: after restore: R.FP=%p\n", R.FP);
		if(f->t == nil)
			unextend(f);
		else if (f->t->np)
			freeptrs(f, f->t);
		p = currun();
		if(p->kill != nil)
			error(p->kill);
		R.t = 0;
		if(cflag > 1)
			print("mcall: built-in done R.PC_final=%p R.t=0 R.FP=%p\n", R.PC, R.FP);
		return;
	}
	R.MP = R.M->MP;
	R.PC = l->pc;
	R.t = 1;

	if(PC_MISALIGNED(R.PC)) {
		print("mcall: BAD PC=%p module=%s o=%d compiled=%d\n",
			R.PC, R.M->m ? R.M->m->name : "?", o, R.M->compiled);
		print("  caller=%s l=%p l->pc=%p\n",
			f->mr->m ? f->mr->m->name : "?", l, l->pc);
		error("misaligned PC in mcall");
	}

	if(f->mr->compiled != R.M->compiled)
		R.IC = 1;
}
OP(lena)
{
	WORD l;
	Array *a;

	a = A(s);
	l = 0;
	if(a != H)
		l = a->len;
	W(d) = l;
}
OP(lenl)
{
	WORD l;
	List *a;

	a = L(s);
	l = 0;
	while(a != H) {
		l++;
		a = a->tail;
	}
	W(d) = l;
}
static int
cgetb(Channel *c, void *v)
{
	RPDECL;
	Array *a;
	void *w;

	if((a = c->buf) == H)
		return 0;
	if(c->size > 0){
		w = a->data+c->front*a->t->size;
		c->front++;
		if(c->front == c->buf->len)
			c->front = 0;
		c->size--;
		R.s = w;
		R.m = &c->mid;
		R.d = v;
		c->mover(OPCALL);
		if(a->t->np){
			freeptrs(w, a->t);
			initmem(a->t, w);
		}
		return 1;
	}
	return 0;
}
static int
cputb(Channel *c, void *v)
{
	RPDECL;
	Array *a;
	WORD len, r;

	if((a = c->buf) == H)
		return 0;
	len = c->buf->len;
	if(c->size < len){
		r = c->front+c->size;
		if(r >= len)
			r -= len;
		c->size++;
		R.s = v;
		R.m = &c->mid;
		R.d = a->data+r*a->t->size;
		c->mover(OPCALL);
		return 1;
	}
	return 0;
}
/*
int
cqsize(Progq *q)
{
	int n;

	n = 0;
	for( ; q != nil; q = q->next)
		if(q->prog != nil)
			n++;
	return n;
}
*/
/*
 * A channel's queue always has a first element, whose prog is nil when
 * nobody waits; isend, irecv and alt look at q->prog without asking
 * whether q is there.  (Only killcomm, freeing the channel, takes the
 * first away.)
 */

/* is p waiting on q? */
int
cqhas(Progq *q, Prog *p)
{
	for( ; q != nil; q = q->next)
		if(q->prog == p)
			return 1;
	return 0;
}

/*
 * p queued on q, or 0 if there is no memory for it, q as it was. A
 * caller that has queued p elsewhere, or taken it off the run queue,
 * must undo that before raising the error: alt's queuing on its
 * channels, and isend and irecv, raised it with p left on the first
 * channels (to be woken freed) or off the run queue (its exception
 * handled with no Prog current). Malloc refused, os/port/chaos.c.
 *
 * A Prog is on a queue once.  An alt naming a channel twice (or an
 * array holding it n times) queued it once for each, at the queue's end
 * each time: n*n steps holding the VM for an array of n, and cqdelp
 * then freed the whole queue.
 */
int
cqaddok(Progq **q, Prog *p)
{
	Progq *n;

	if((*q)->prog == nil){
		(*q)->prog = p;
		return 1;
	}
	for( ; *q != nil; q = &(*q)->next)
		if((*q)->prog == p)
			return 1;
	n = (Progq*)malloc(sizeof(Progq));
	if(n == nil)
		return 0;
	n->prog = p;
	n->next = nil;
	*q = n;
	return 1;
}

void
cqadd(Progq **q, Prog *p)
{
	if(!cqaddok(q, p))
		error(exNomem);
}
void
cqdel(Progq **q)
{
	Progq *f;

	if((*q)->next == nil){
		(*q)->prog = nil;
		return;
	}
	f = *q;
	*q = f->next;
	free(f);
}
/*
 * p off q, wherever it is.  The last element stays, empty: with p in
 * every element (an alt with a channel in two of its arms) they were
 * all freed and the channel left with no queue, which the alt's own
 * next look at it, and everything after, read through.  A queue that
 * killcomm has taken away has nothing of p's.
 */
void
cqdelp(Progq **q, Prog *p)
{
	Progq *f, **l;

	for(l = q; *l != nil; ){
		if((*l)->prog != p){
			l = &(*l)->next;
			continue;
		}
		f = *l;
		if(l == q && f->next == nil){
			f->prog = nil;
			return;
		}
		*l = f->next;
		free(f);
	}
}
OP(isend)
{
	Channel *c;
 	Prog *p;

	c = C(d);
	if(c == H)
		error(exNilref);

	if((p = c->recv->prog) == nil) {
		if(c->buf != H && cputb(c, R.s))
			return;
		/* queued first: refused, nothing has changed (cqaddok) */
		cqadd(&c->send, currun());
		p = delrun(Psend);
		p->ptr = R.s;
		p->chan = c;	/* for killprog */
		R.IC = 1;
		R.t = 1;
		return;
	}

	if(c->buf != H && c->size > 0)
		print("non-empty buffer in isend\n");

	cqdel(&c->recv);
	if(p->state == Palt)
		altdone(p->reg.s, p, c, 1);

	R.m = &c->mid;
	R.d = p->ptr;
	p->ptr = nil;
	c->mover(OPCALL);
	addrun(p);
	R.t = 0;
}
OP(irecv)
{
	Channel *c;
	Prog *p;

	c = C(s);
	if(c == H)
		error(exNilref);

	if((p = c->send->prog) == nil) {
		if(c->buf != H && cgetb(c, R.d))
			return;
		/* queued first: refused, nothing has changed (cqaddok) */
		cqadd(&c->recv, currun());
		p = delrun(Precv);
		p->ptr = R.d;
		p->chan = c;	/* for killprog */
		R.IC = 1;
		R.t = 1;
		return;
	}

	if(c->buf != H && c->size != c->buf->len)
		print("non-full buffer in irecv\n");

	cqdel(&c->send);
	if(p->state == Palt)
		altdone(p->reg.s, p, c, 0);

	if(c->buf != H){
		cgetb(c, R.d);
		cputb(c, p->ptr);
		p->ptr = nil;
	}
	else{
		R.m = &c->mid;
		R.s = p->ptr;
		p->ptr = nil;
		c->mover(OPCALL);
	}
	addrun(p);
	R.t = 0;
}
int
csendalt(Channel *c, void *ip, Type *t, int len)
{
	RPDECL;
	REG rsav;

	if(c == H)
		error(exNilref);

	if(c->recv->prog == nil && (c->buf == H || c->size == c->buf->len)){
		if(c->buf != H){
			print("csendalt failed\n");
			freeptrs(ip, t);
			return 0;
		}
		c->buf = H2D(Array*, heaparray(t, len));
	}

	rsav = R;
	R.s = ip;
	R.d = &c;
	isend(OPCALL);
	R = rsav;
	freeptrs(ip, t);
	return 1;
}

List*
cons(ulong size, List **lp)
{
	RPDECL;
	Heap *h;
	List *lv, *l;

	h = nheap(sizeof(List) + size - sizeof(((List*)0)->data));
	h->t = &Tlist;
	Tlist.ref++;
	l = H2D(List*, h);
	l->t = nil;

	lv = *lp;
	if(lv != H) {
		h = D2H(lv);
		Setmark(h);
	}
	l->tail = lv;
	*lp = l;
	return l;
}
OP(consb)
{
	List *l;

	l = cons(IBY2WD, R.d);
	*(BYTE*)l->data = B(s);
}
OP(consw)
{
	List *l;

	l = cons(IBY2WD, R.d);
	*(WORD*)l->data = W(s);
}
OP(consl)
{
	List *l;

	l = cons(IBY2LG, R.d);
	*(LONG*)l->data = V(s);
}
OP(consp)
{
	List *l;
	Heap *h;
	WORD *sv;

	l = cons(IBY2WD, R.d);
	sv = P(s);
	if(sv != H) {
		h = D2H(sv);
		h->ref++;
		Setmark(h);
	}
	l->t = &Tptr;
	Tptr.ref++;
	*(WORD**)l->data = sv;
}
OP(consf)
{
	List *l;

	l = cons(sizeof(REAL), R.d);
	*(REAL*)l->data = F(s);
}
OP(consm)
{
	int v;
	List *l;

	v = W(m);
	l = cons(v, R.d);
	memmove(l->data, R.s, v);
}
OP(consmp)
{
	List *l;
	Type *t;

	t = R.M->type[W(m)];
	l = cons(t->size, R.d);
	incmem(R.s, t);
	memmove(l->data, R.s, t->size);
	l->t = t;
	t->ref++;
}
/*
 * hd and tl of nil are asked, not found by the fault: compiled code
 * calls some of these (headmp), and a fault in the kernel's own C is a
 * panic in the native kernels.
 */
OP(headb)
{
	List *l;

	l = L(s);
	if(l == H)
		error(exNilref);
	B(d) = *(BYTE*)l->data;
}
OP(headw)
{
	List *l;

	l = L(s);
	if(l == H)
		error(exNilref);
	W(d) = *(WORD*)l->data;
}
OP(headl)
{
	List *l;

	l = L(s);
	if(l == H)
		error(exNilref);
	V(d) = *(LONG*)l->data;
}
OP(headp)
{
	List *l;

	l = L(s);
	if(l == H)
		error(exNilref);
	R.s = l->data;
	movp(OPCALL);
}
OP(headf)
{
	List *l;

	l = L(s);
	if(l == H)
		error(exNilref);
	F(d) = *(REAL*)l->data;
}
OP(headm)
{
	List *l;

	l = L(s);
	if(l == H)
		error(exNilref);
	memmove(R.d, l->data, W(m));
}
OP(headmp)
{
	List *l;

	l = L(s);
	if(l == H)
		error(exNilref);
	R.s = l->data;
	movmp(OPCALL);
}
OP(tail)
{
	List *l;

	l = L(s);
	if(l == H)
		error(exNilref);
	R.s = &l->tail;
	movp(OPCALL);
}
OP(slicea)
{
	Type *t;
	Heap *h;
	Array *at, *ss, *ds;
	int v, n, start;

	v = W(m);
	start = W(s);
	n = v - start;
	ds = A(d);

	if(ds == H) {
		if(n == 0)
			return;
		error(exNilref);
	}
	if(n < 0 || (ulong)start > ds->len || (ulong)v > ds->len)
		error(exBounds);

	t = ds->t;
	h = heap(&Tarray);
	ss = H2D(Array*, h);
	ss->len = n;
	ss->data = ds->data + start*t->size;
	ss->t = t;
	t->ref++;

	if(ds->root != H) {			/* slicing a slice */
		ds = ds->root;
		h = D2H(ds);
		h->ref++;
		at = A(d);
		A(d) = ss;
		ss->root = ds;
		destroy(at);
	}
	else {
		h = D2H(ds);
		ss->root = ds;
		A(d) = ss;
	}
	Setmark(h);
}
OP(slicela)
{
	Type *t;
	int l, dl;
	Array *ss, *ds;
	uchar *sp, *dp, *ep;

	ss = A(s);
	dl = W(m);
	ds = A(d);
	if(ss == H)
		return;
	if(ds == H)
		error(exNilref);
	if(dl < 0 || dl+ss->len > ds->len)
		error(exBounds);

	t = ds->t;
	if(t->np == 0) {
		memmove(ds->data+dl*t->size, ss->data, ss->len*t->size);
		return;
	}
	sp = ss->data;
	dp = ds->data+dl*t->size;

	if(dp > sp) {
		l = ss->len * t->size;
		sp = ss->data + l;
		ep = dp + l;
		while(ep > dp) {
			ep -= t->size;
			sp -= t->size;
			incmem(sp, t);
			if (t->np)
				freeptrs(ep, t);
		}
	}
	else {
		ep = dp + ss->len*t->size;
		while(dp < ep) {
			incmem(sp, t);
			if (t->np)
				freeptrs(dp, t);
			dp += t->size;
			sp += t->size;
		}
	}
	memmove(ds->data+dl*t->size, ss->data, ss->len*t->size);
}
OP(alt)
{
	R.t = 0;
	xecalt(1);
}
OP(nbalt)
{
	xecalt(0);
}
OP(tcmp)
{
	void *s, *d;

	s = T(s);
	d = T(d);
	if(s != H && (d == H || D2H(s)->t != D2H(d)->t))
		error(exTcheck);
}
OP(eclr)
{
	/* spare slot */
}
OP(badop)
{
	fprint(2, "BADOP: PC=%p, opcode=%d at instruction %p\n",
		(void*)R.PC, R.PC->op, (void*)R.PC);
	error(exOp);
}
OP(iraise)
{
	void *v;
	Heap *h;
	Prog *p;

	p = currun();
	v = T(s);
	if(v == H)
		error(exNilref);
	p->exval = v;
	h = D2H(v);
	h->ref++;
	if(h->t == &Tstring)
		error(string2c((String*)v));
	else
		error(string2c(*(String**)v));
}
OP(mulx)
{
	WORD p;
	LONG r;

	p = Dtmp;
	r = (LONG)W(m)*(LONG)W(s);
	if(p >= 0)
		r <<= p;
	else
		r >>= (-p);
	W(d) = CW(r);
}
/*
 * A fixed-point divide.  By zero it was the host's own trap (an
 * exception that was not "zero divide", or on arm64 and riscv64 no
 * exception and 0), and the most negative value over -1 traps too.
 */
static LONG
xdiv(LONG s, LONG y)
{
	if(y == 0)
		error(exZdiv);
	if(y == -1)
		return (LONG)(0 - (uvlong)s);
	return s / y;
}

OP(divx)
{
	WORD p;
	LONG s;

	p = Dtmp;
	s = (LONG)W(m);
	if(p >= 0)
		s <<= p;
	else
		s >>= (-p);
	s = xdiv(s, (LONG)W(s));
	W(d) = CW(s);
}
OP(cvtxx)
{
	WORD p;
	LONG r;

	p = W(m);
	r = (LONG)W(s);
	if(p >= 0)
		r <<= p;
	else
		r >>= (-p);
	W(d) = CW(r);
}
OP(mulx0)
{
	WORD x, y, p, a;
	LONG r;

	x = W(m);
	y = W(s);
	p = Dtmp;
	a = Stmp;
	if(x == 0 || y == 0){
		W(d) = 0;
		return;
	}
	r = (LONG)x*(LONG)y;
	if(p >= 0)
		r <<= p;
	else
		r >>= (-p);
	r = xdiv(r, (LONG)a);
	W(d) = CW(r);
}
OP(divx0)
{
	WORD x, y, p, b;
	LONG s;

	x = W(m);
	y = W(s);
	p = Dtmp;
	b = Stmp;
	if(x == 0){
		W(d) = 0;
		return;
	}
	s = (LONG)b*(LONG)x;
	if(p >= 0)
		s <<= p;
	else
		s >>= (-p);
	s = xdiv(s, (LONG)y);
	W(d) = CW(s);
}
OP(cvtxx0)
{
	WORD x, p, a;
	LONG r;

	x = W(s);
	p = W(m);
	a = Stmp;
	if(x == 0){
		W(d) = 0;
		return;
	}
	r = (LONG)x;
	if(p >= 0)
		r <<= p;
	else
		r >>= (-p);
	r = xdiv(r, (LONG)a);
	W(d) = CW(r);
}
OP(mulx1)
{
	WORD x, y, p, a, v;
	int vnz, wnz;
	LONG w, r;

	x = W(m);
	y = W(s);
	p = Dtmp;
	a = Stmp;
	if(x == 0 || y == 0){
		W(d) = 0;
		return;
	}
	vnz = p&2;
	wnz = p&1;
	p >>= 2;
	v = 0;
	w = 0;
	if(vnz){
		v = a-1;
		if(x >= 0 && y < 0 || x < 0 && y >= 0)
			v = -v;
	}
	if(wnz){
		if((!vnz && (x > 0 && y < 0 || x < 0 && y > 0)) ||
		(vnz && (x > 0 && y > 0 || x < 0 && y < 0)))
			w = ((LONG)1<<(-p)) - 1;
	}
	r = (LONG)x*(LONG)y + w;
	if(p >= 0)
		r <<= p;
	else
		r >>= (-p);
	r += (LONG)v;
	r = xdiv(r, (LONG)a);
	W(d) = CW(r);
}
OP(divx1)
{
	WORD x, y, p, b, v;
	int vnz, wnz;
	LONG w, s;

	x = W(m);
	y = W(s);
	p = Dtmp;
	b = Stmp;
	if(x == 0){
		W(d) = 0;
		return;
	}
	vnz = p&2;
	wnz = p&1;
	p >>= 2;
	v = 0;
	w = 0;
	if(vnz){
		v = 1;
		if(x >= 0 && y < 0 || x < 0 && y >= 0)
			v = -v;
	}
	if(wnz){
		if(x <= 0)
			w = ((LONG)1<<(-p)) - 1;
	}
	s = (LONG)b*(LONG)x + w;
	if(p >= 0)
		s <<= p;
	else
		s >>= (-p);
	s = xdiv(s, (LONG)y);
	W(d) = CW(s + v);
}
OP(cvtxx1)
{
	WORD x, p, a, v;
	int vnz, wnz;
	LONG w, r;

	x = W(s);
	p = W(m);
	a = Stmp;
	if(x == 0){
		W(d) = 0;
		return;
	}
	vnz = p&2;
	wnz = p&1;
	p >>= 2;
	v = 0;
	w = 0;
	if(vnz){
		v = a-1;
		if(x < 0)
			v = -v;
	}
	if(wnz){
		if(!vnz && x < 0 || vnz && x > 0)
			w = ((LONG)1<<(-p)) - 1;
	}
	r = (LONG)x + w;
	if(p >= 0)
		r <<= p;
	else
		r >>= (-p);
	r += (LONG)v;
	r = xdiv(r, (LONG)a);
	W(d) = CW(r);
}
/*
OP(cvtxx)
{
	REAL v;

	v = (REAL)W(s)*F(m);
	v = v < 0 ? v-0.5: v+0.5;
	W(d) = (WORD)v;
}
*/
OP(cvtfx)
{
	REAL v;

	v = F(s)*F(m);
	v = v < 0 ? v-RHALF: v+RHALF;
	W(d) = CW((vlong)v);
}
OP(cvtxf)
{
	F(d) = (REAL)W(s)*F(m);
}

OP(self)
{
	Modlink *ml, **mp, *t;
	Heap *h;

	ml = R.M;
	h = D2H(ml);
	h->ref++;
	Setmark(h);
	mp = R.d;
	t = *mp;
	*mp = ml;
	destroy(t);
}

void
destroystack(REG *reg)
{
	Type *t;
	Frame *f, *fp;
	Modlink *m;
	Stkext *sx;
	uchar *ex;

	ex = reg->EX;
	reg->EX = nil;

	/*
	 * A frame not yet called on top: a Prog's time slice can end
	 * between a frame instruction and its call, and a Prog killed while
	 * ready is destroyed as it stood (killprog). Freed first, as
	 * handler() frees one, so what is left is called frames only. When
	 * the frame began an extension of its own, R.FP is still in the one
	 * before: the walk below took the new extension's type -- the
	 * uncalled frame's -- for the first frame of every extension it
	 * went down through, and freed as pointers what those frames held
	 * as anything else (a callee frame's address, "alloc:D2B ... in
	 * main", macOS CI's web_browser_test; an integer: a SEGV).
	 * tests/kill_uncalled_test.b.
	 */
	if(ex != nil && reg->FP != nil) {
		sx = (Stkext*)ex;
		/* FP may belong to the preceding separately allocated extension;
		 * compare addresses as integers, not unrelated C pointers. */
		if((uintptr)reg->FP < (uintptr)ex || (uintptr)reg->FP >= (uintptr)reg->TS) {
			t = sx->reg.TR;		/* the extension's only frame */
			if(t->np)
				freeptrs(sx->reg.tos.fr, t);
			ex = sx->reg.EX;
			free(sx);
		} else {
			f = (Frame*)reg->FP;
			t = f->t;
			if(t == nil)
				t = sx->reg.TR;
			if(reg->FP + t->size < reg->SP) {
				f = (Frame*)(reg->FP + t->size);	/* frame and mframe set its type */
				if(f->t != nil && f->t->np)
					freeptrs(f, f->t);
			}
		}
	}

	while(ex != nil) {
		sx = (Stkext*)ex;
		fp = sx->reg.tos.fr;
		do {
			f = (Frame*)reg->FP;
			if(f == nil)
				break;
			reg->FP = f->fp;
			t = f->t;
			if(t == nil)
				t = sx->reg.TR;
			m = f->mr;
			if (t->np)
				freeptrs(f, t);
			if(m != nil) {
				destroy(reg->M);
				reg->M = m;
			}
		} while(f != fp);
		ex = sx->reg.EX;
		free(sx);
	}
	destroy(reg->M);
	reg->M = H;	/* for devprof */
}

Prog*
isave(void)
{
	RPDECL;
	Prog *p;

	p = delrun(Prelease);
	/*
	 * The saved PC is what xec() will jump to when this Prog next
	 * runs. If it is already misaligned here, the compiled code that
	 * called into C left it so, and the C caller's address names
	 * which system call (#635: "misaligned PC in compiled module",
	 * R.PC one byte below the module's prog, twice on the board).
	 */
	if(R.M != H && R.M->compiled && PC_MISALIGNED(R.PC))
		print("BUG: isave: misaligned R.PC=%p in %s (prog %p) saved from %p\n",
			R.PC, R.M->m ? R.M->m->name : "?", R.M->m ? (void*)R.M->m->prog : nil,
			getcallerpc(&p));
	p->reg = R;
	return p;
}

void
irestore(Prog *p)
{
	RPDECL;
	if(p->reg.M != nil && p->reg.M != H && p->reg.M->compiled && PC_MISALIGNED(p->reg.PC))
		print("BUG: irestore: prog %d R.PC=%p misaligned\n", p->pid, p->reg.PC);
	R = p->reg;
	R.IC = 1;
}

void
movtmp(OPARGS)		/* Used by send & receive */
{
	Type *t;

	t = (Type*)W(m);

	incmem(R.s, t);
	if (t->np)
		freeptrs(R.d, t);
	memmove(R.d, R.s, t->size);
}

extern OP(cvtca);
extern OP(cvtac);
extern OP(cvtwc);
extern OP(cvtcw);
extern OP(cvtfc);
extern OP(cvtcf);
extern OP(insc);
extern OP(indc);
extern OP(addc);
extern OP(lenc);
extern OP(slicec);
extern OP(cvtlc);

#include "optab.h"

void
opinit(void)
{
	int i;

	if(vm0.vheap == nil)
		vm0.vheap = heappool;	/* before modinit and the first load allocate in it */

	for(i = 0; i < 256; i++)
		if(optab[i] == nil)
			optab[i] = badop;
}

void
xec(Prog *p)
{
	RPDECL;
	int op, over;
	Inst *pc0;
	uchar *fp0;
	enum { Over = 2 };	/* R.IC while running on to the slice's end */

	/*
	 * R is p's before the pending Modlink is released, not after.
	 * Destroying it destroys its module data, and a file descriptor
	 * there closes with the VM released (freeFD), and release()
	 * saves R as the running Prog's registers (isave): p's, since p
	 * is the head of the run queue. With retrelease() first, R still
	 * held the previous Prog's registers, which became p's, and p
	 * resumed on another Prog's stack, in its module, with its PC:
	 * two Progs running one stack, strings freed under their users,
	 * the heap's free tree corrupted. Only compiled modules defer
	 * their release, so only -c1 did it (a page load opening many
	 * TLS connections at once, docs/JS-ENGINE.md).
	 */
	R = p->reg;
	retrelease();
	R.MP = R.M->MP;
	R.IC = p->quanta;

	if(p->kill != nil) {
		char *m;
		m = p->kill;
		p->kill = nil;
		error(m);
	}

	if(R.M->compiled) {
		if(PC_MISALIGNED(R.PC)) {
			Frame *xf = (Frame*)R.FP;
			print("BUG: misaligned R.PC=%p before comvec\n", R.PC);
			print("  module=%s compiled=%d prog=%p\n",
				R.M->m ? R.M->m->name : "?", R.M->compiled,
				R.M->m ? (void*)R.M->m->prog : nil);
			print("  R.FP=%p R.MP=%p R.M=%p\n", R.FP, R.MP, (void*)R.M);
			if(xf != nil) {
				print("  frame: lr=%p fp=%p mr=%p\n",
					xf->lr, xf->fp, (void*)xf->mr);
				if(xf->mr != nil && xf->mr->m != nil)
					print("  caller: %s compiled=%d prog=%p\n",
						xf->mr->m->name, xf->mr->compiled,
						(void*)xf->mr->m->prog);
			}
			error("misaligned PC in compiled module");
		}
		comvec();
	}
	else {
		/*
		 * The slice is R.IC instructions, and it ends only where
		 * compiled code's would: after a backward branch, a call or
		 * a return.  It ended wherever the count ran out, between
		 * any two instructions, and the compiler's code is written
		 * for a VM that does not do that: an element's address is
		 * found by one instruction (indx) and used by the next, with
		 * nothing holding the array meanwhile.  Another Prog run
		 * between the two could drop the array, and the store went
		 * into whatever was allocated there.  So when the count is
		 * down to its last instruction the Prog goes on (over) until
		 * one that leaves the straight line.  An instruction that
		 * must stop the Prog now (it has blocked, or changed to a
		 * compiled module) sets R.IC to 1, as before: that is seen
		 * as a count that is no longer Over.
		 */
		over = 0;
		for(;;) {
			if(R.IC == 1 && !over) {
				over = 1;
				R.IC = Over;
			}
			pc0 = R.PC;
			fp0 = R.FP;
			dec[R.PC->add](OPCALL);
			op = R.PC->op;
			R.PC++;
			optab[op](OPCALL);
			if(!over) {
				if(--R.IC == 0)
					break;
				continue;
			}
			if(R.IC != Over || R.PC <= pc0 || R.FP != fp0) {
				R.IC = 0;
				break;
			}
		}
	}

	if(R.M->compiled && PC_MISALIGNED(R.PC)) {
		print("BUG: misaligned R.PC=%p AFTER comvec return\n", R.PC);
		print("  module=%s prog=%p\n",
			R.M->m ? R.M->m->name : "?",
			R.M->m ? (void*)R.M->m->prog : nil);
		print("  R.FP=%p R.MP=%p R.t=%d R.IC=%d\n",
			R.FP, R.MP, R.t, R.IC);
		{
			Frame *xf = (Frame*)R.FP;
			if(xf != nil) {
				print("  frame: lr=%p fp=%p mr=%p\n",
					xf->lr, xf->fp, (void*)xf->mr);
				if(xf->mr != nil && xf->mr->m != nil)
					print("  frame.mr: %s compiled=%d prog=%p\n",
						xf->mr->m->name, xf->mr->compiled,
						(void*)xf->mr->m->prog);
			}
		}
	}
	p->reg = R;
}
