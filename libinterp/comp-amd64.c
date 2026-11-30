/*
 * AMD64 (x86-64) JIT compiler for Dis Virtual Machine
 *
 * Based on comp-386.c but adapted for 64-bit AMD64.
 * Key differences from x86 (comp-386.c):
 *   - 64-bit registers (RAX, RBX, etc.)
 *   - REX prefixes for 64-bit operations
 *   - sizeof(WORD) = 8, sizeof(Modl) = 16
 *   - System V AMD64 ABI calling convention
 *   - RIP-relative addressing available
 */

#include "lib9.h"
#include "isa.h"
#include "interp.h"
#include "raise.h"

#ifdef _WIN32
/* Forward declarations to avoid windows.h/interp.h type conflicts */
__declspec(dllimport) void* __stdcall VirtualAlloc(void*, size_t, unsigned long, unsigned long);
__declspec(dllimport) int __stdcall VirtualFree(void*, size_t, unsigned long);
#define MEM_COMMIT	0x00001000
#define MEM_RESERVE	0x00002000
#define MEM_RELEASE	0x00008000
#define PAGE_READWRITE	0x04
#define PAGE_EXECUTE_READWRITE	0x40
#else
#include <sys/mman.h>
#endif
#ifdef __APPLE__
#include <pthread.h>
#include <libkern/OSCacheControl.h>
#endif

/*
 * Allocate executable memory within 2GB of the text segment.
 * This is needed because AMD64 JIT uses rel32 branches to C functions.
 * Tries hint addresses at decreasing distances from compile().
 * Returns NULL on failure (not MAP_FAILED).
 */
#ifdef _WIN32
/* Forward decls — emu/Nt/jit-unwind.c. Keeping a local declaration
 * here avoids dragging windows.h into a file that needs interp.h. */
int  jit_unwind_register(void *base, size_t length, int kind);
void jit_unwind_unregister(void *base);
#define JIT_UNWIND_HEADER	16	/* must match JIT_UNWIND_HEADER_SIZE in jit-unwind.h */
#define JIT_KIND_COMVEC_FRAME	1
#define JIT_KIND_LEAF		0
/* Internal: the next jitmalloc() call should register with this kind.
 * Defaults to COMVEC_FRAME (the common case for comvec + per-module).
 * Caller sets this to LEAF before allocating the typecom slab. */
static int next_jitmalloc_kind = JIT_KIND_COMVEC_FRAME;

static void
jitfree(void *p, size_t size)
{
	USED(size);
	/* p is the pointer returned by jitmalloc (past the unwind header).
	 * Recover the original VirtualAlloc base and unregister before freeing. */
	if(p == NULL)
		return;
	void *base = (void*)((uchar*)p - JIT_UNWIND_HEADER);
	jit_unwind_unregister(base);
	VirtualFree(base, 0, MEM_RELEASE);
}

static void*
jitmalloc(size_t size)
{
	void *p;
	uvlong base_addr = (uvlong)compile & ~0xFFFULL;
	uvlong try;
	int i;
	size_t alloc_size = size + JIT_UNWIND_HEADER;

	for(i = 1; i < 1024; i++) {
		try = base_addr - (uvlong)i * 0x10000ULL;
		if(try < 0x10000ULL)
			break;
		p = VirtualAlloc((void*)try, alloc_size,
		         MEM_COMMIT|MEM_RESERVE,
		         PAGE_READWRITE);
		if(p != NULL) {
			vlong diff = (vlong)((uvlong)p - base_addr);
			if(diff < 0) diff = -diff;
			if(diff < 0x70000000LL) {  /* within ~1.75 GB */
				if(jit_unwind_register(p, alloc_size, next_jitmalloc_kind) != 0) {
					VirtualFree(p, 0, MEM_RELEASE);
					return NULL;
				}
				return (uchar*)p + JIT_UNWIND_HEADER;
			}
			VirtualFree(p, 0, MEM_RELEASE);
		}
	}
	for(i = 1; i < 1024; i++) {
		try = base_addr + (uvlong)i * 0x10000ULL;
		p = VirtualAlloc((void*)try, alloc_size,
		         MEM_COMMIT|MEM_RESERVE,
		         PAGE_READWRITE);
		if(p != NULL) {
			vlong diff = (vlong)((uvlong)p - base_addr);
			if(diff < 0) diff = -diff;
			if(diff < 0x70000000LL) {
				if(jit_unwind_register(p, alloc_size, next_jitmalloc_kind) != 0) {
					VirtualFree(p, 0, MEM_RELEASE);
					return NULL;
				}
				return (uchar*)p + JIT_UNWIND_HEADER;
			}
			VirtualFree(p, 0, MEM_RELEASE);
		}
	}
	return NULL;
}
#else
/*
 * MAP_JIT is what the hardened runtime's allow-jit entitlement admits
 * on macOS; Intel Macs do not enforce its write protection, but the
 * pthread_jit_write_protect_np calls below are kept as on arm64.
 */
#ifdef __APPLE__
#define	MAP_JITMEM	MAP_JIT
#else
#define	MAP_JITMEM	0
#endif

static void
jitfree(void *p, size_t size)
{
	munmap(p, size);
}

static void*
jitmalloc(size_t size)
{
	void *p;
	uvlong base_addr = (uvlong)compile & ~0xFFFULL;
	uvlong try;
	int i;

	/* Try addresses below the text segment first, then above */
	for(i = 1; i < 1024; i++) {
		try = base_addr - (uvlong)i * 0x10000ULL;
		if(try < 0x10000ULL)
			break;
		p = mmap((void*)try, size,
		         PROT_READ|PROT_WRITE|PROT_EXEC,
		         MAP_PRIVATE|MAP_ANON|MAP_JITMEM, -1, 0);
		if(p != MAP_FAILED) {
			vlong diff = (vlong)((uvlong)p - base_addr);
			if(diff < 0) diff = -diff;
			if(diff < 0x70000000LL)  /* within ~1.75 GB */
				return p;
			munmap(p, size);
		}
	}
	for(i = 1; i < 1024; i++) {
		try = base_addr + (uvlong)i * 0x10000ULL;
		p = mmap((void*)try, size,
		         PROT_READ|PROT_WRITE|PROT_EXEC,
		         MAP_PRIVATE|MAP_ANON|MAP_JITMEM, -1, 0);
		if(p != MAP_FAILED) {
			vlong diff = (vlong)((uvlong)p - base_addr);
			if(diff < 0) diff = -diff;
			if(diff < 0x70000000LL)
				return p;
			munmap(p, size);
		}
	}
	return NULL;
}
#endif

#define DOT			((uvlong)code)

#define	RESCHED 1	/* check for interpreter reschedule */

/*
 * Windows x64 ABI requires 32 bytes of shadow space above the return
 * address for any CALL to a C function.  From JIT instruction code
 * RSP is 8 mod 16 (after preamble pushes), so we subtract 40 (32 shadow
 * + 8 alignment).  From JIT macro code RSP is 0 mod 16 (one extra CALL
 * deep), so we subtract 32.
 */
#ifdef _WIN32
#define	WINSHADOW_MAIN	40	/* 32 shadow + 8 alignment (from JIT main code) */
#define	WINSHADOW_MAC	32	/* 32 shadow (from JIT macro code) */
#endif

enum
{
	/* 64-bit registers */
	RAX	= 0,
	RCX	= 1,
	RDX	= 2,
	RBX	= 3,
	RSP	= 4,
	RBP	= 5,
	RSI	= 6,
	RDI	= 7,
	R8	= 8,
	R9	= 9,
	R10	= 10,
	R11	= 11,
	R12	= 12,
	R13	= 13,
	R14	= 14,
	R15	= 15,

	/* Legacy names */
	RAH	= 4,	/* Can't access AH with REX prefix */

	/*
	 * VM Register allocation
	 * Using callee-saved registers for VM state
	 */
	RLINK	= R14,	/* Pointer to REG (&R) - callee saved */
	RRTMP	= R15,	/* Temp register - callee saved */
	RRFP	= RBX,	/* Dis Frame Pointer - callee saved */
	RRMP	= R12,	/* Module Pointer - callee saved */
	RRTA	= R10,	/* Temp address - caller saved but we manage it */
	RRTMP2	= R11,	/* Additional temp */

	/* x86-64 opcodes */
	Omovzxb	= 0xb6,
	Omovzxw	= 0xb7,
	Omovsxb	= 0xbe,
	Omovsxw	= 0xbf,
	Omovsxd	= 0x63,	/* MOVSXD - sign extend 32 to 64 */
	Osal	= 0xd1,
	Oaddf	= 0xdc,
	Ocall	= 0xe8,
	Ocallrm	= 0xff,
	Ocqo	= 0x99,		/* Sign extend RAX to RDX:RAX */
	Ocdq	= 0x99,		/* Same opcode, different mode */
	Ocld	= 0xfc,
	Ocmpb	= 0x38,
	Ocmpw	= 0x39,
	Ocmpi	= 0x83,
	Ocmpi32	= 0x81,
	Odecrm	= 0xff,
	Oincrm	= 0xff,
	Ojccl	= 0x83,
	Ojcsl	= 0x82,
	Ojeqb	= 0x74,
	Ojeql	= 0x84,
	Ojgel	= 0x8d,
	Ojgtl	= 0x8f,
	Ojhil	= 0x87,
	Ojlel	= 0x8e,
	Ojlsl	= 0x86,
	Ojltl	= 0x8c,
	Ojol	= 0x80,
	Ojnol	= 0x81,
	Ojbl	= 0x82,
	Ojael	= 0x83,
	Ojal	= 0x87,
	Ojnel	= 0x85,
	Ojbel	= 0x86,
	Ojneb	= 0x75,
	Ojgtb	= 0x7f,
	Ojgeb	= 0x7d,
	Ojleb	= 0x7e,
	Ojltb	= 0x7c,
	Ojmp	= 0xe9,
	Ojmpb	= 0xeb,
	Ojmprm	= 0xff,
	Oldb	= 0x8a,
	Olds	= 0x89,
	Oldw	= 0x8b,
	Olea	= 0x8d,
	Otestib	= 0xf6,
	Oshld	= 0xa5,
	Oshrd	= 0xad,
	Osar	= 0xd3,
	Osarimm = 0xc1,
	Omov	= 0xc7,
	Omovf	= 0xdd,
	Omovimm	= 0xb8,
	Omovimm64 = 0xb8,	/* With REX.W */
	Omovsb	= 0xa4,
	Orep	= 0xf3,
	Oret	= 0xc3,
	Oshl	= 0xd3,
	Oshr	= 0xd1,
	Ostb	= 0x88,
	Ostw	= 0x89,
	Osubf	= 0xdc,
	Oxchg	= 0x87,
	OxchgAX	= 0x90,
	Oxor	= 0x31,
	Opopq	= 0x58,
	Opushq	= 0x50,
	Opushrm	= 0xff,
	Oneg	= 0xf7,

	/* REX prefixes */
	REX	= 0x40,
	REXW	= 0x48,		/* 64-bit operand size */
	REXR	= 0x44,		/* ModRM reg field extension */
	REXX	= 0x42,		/* SIB index field extension */
	REXB	= 0x41,		/* ModRM r/m, SIB base, opcode reg extension */

	/* Operation flags */
	SRCOP	= (1<<0),
	DSTOP	= (1<<1),
	WRTPC	= (1<<2),
	TCHECK	= (1<<3),
	NEWPC	= (1<<4),
	DBRAN	= (1<<5),
	THREOP	= (1<<6),

	/* Branch combination modes */
	ANDAND	= 1,
	OROR	= 2,
	EQAND	= 3,

	/* Macro indices */
	MacFRP	= 0,
	MacRET	= 1,
	MacCASE	= 2,
	MacCOLR	= 3,
	MacMCAL	= 4,
	MacFRAM	= 5,
	MacMFRA	= 6,
	MacRELQ = 7,
	NMACRO
};

static	uchar*	code;
static	uchar*	base;
static	uchar*	text;		/* the text being made, until the module has it */
static	ulong	textsize;
static	uvlong*	patch;
static	int	pass;
static	Module*	mod;
static	uchar*	tinit;
static	uvlong*	litpool;
static	int	nlit;
static	void	macfrp(void);
static	void	macret(void);
static	void	maccase(void);
static	void	maccolr(void);
static	void	macmcal(void);
static	void	macfram(void);
static	void	macmfra(void);
static	void	macrelq(void);
static	void	cmpl64(int, uvlong);
static	void	bra(uvlong, int);
static	uvlong	macro[NMACRO];
	void	(*comvec)(void);
extern	void	das(uchar*, int);

#define T(r)	*((void**)(R.r))

struct
{
	int	idx;
	void	(*gen)(void);
} mactab[] =
{
	MacFRP,		macfrp,		/* decrement and free pointer */
	MacRET,		macret,		/* return instruction */
	MacCASE,	maccase,	/* case instruction */
	MacCOLR,	maccolr,	/* increment and color pointer */
	MacMCAL,	macmcal,	/* mcall bottom half */
	MacFRAM,	macfram,	/* frame instruction */
	MacMFRA,	macmfra,	/* punt mframe because t->initialize==0 */
	MacRELQ,	macrelq,	/* reschedule */
};

/*
 * Helper functions
 */
static void
bounds(void)
{
	error(exBounds);
}

static void
nilref(void)
{
	error(exNilref);
}

#ifdef _WIN32
extern uvlong getrbp(void);
uvlong diagjitret;	/* diag/win-heap: where compiled code called macfrp */
#endif

static void
rdestroy(void)
{
#ifdef _WIN32
	uvlong *bp, old;

	old = diagjitret;
	bp = (uvlong*)getrbp();	/* macfrp's: its caller's return address above it */
	diagjitret = bp != nil ? bp[1] : 0;
	destroy(R.s);
	diagjitret = old;
#else
	destroy(R.s);
#endif
}

/* diag/win-heap: a native address in compiled code as module and Dis pc */
void
jitwhere(uvlong a, char *buf, int n)
{
	Module *m;
	uvlong off;
	int i;

	snprint(buf, n, "jit %#llux in no module", a);
	for(m = modules; m != nil; m = m->link){
		if(!m->compiled || m->prog == nil)
			continue;
		if(a < (uvlong)m->prog || a >= (uvlong)m->prog + m->jitsize)
			continue;
		off = a - (uvlong)m->prog;
		i = -1;
		if(m->pctab != nil)
			for(i = 0; i < m->nprog && m->pctab[i+1] <= off-1; i++)
				;
		snprint(buf, n, "jit %#llux in %s (%s) +%#llux dis pc %d of %d", a, m->name, m->path, off, i, m->nprog);
		return;
	}
}

/*
 * A call to a built-in module's function, as OP(mcall) makes it.
 * macmcal has made R.M the callee's Modlink, with a reference, and
 * commcall left the caller's in f->mr, its return in f->lr.  An
 * exception the function raises then finds no handler in the callee
 * (a built-in has none) and goes back through f->mr and f->lr to the
 * caller's, and unwinding f drops the reference.  With f->mr nil and
 * R.M the caller's, handler() looked in the caller's handlers at R.PC,
 * which a compiled call does not write: one left inside the caller's
 * handler took f for the caller's frame, and destroyed what was at
 * its exception slot (tests/jit_fault_test.b, BuiltinRaise).
 */
static void
rmcall(void)
{
	Prog *p;
	Frame *f;
	Modlink *ml;
	Inst *lr;

	if((void*)R.dt == H)
		error(exModule);

	f = (Frame*)R.FP;
	if(f == H)
		error(exModule);

	ml = R.M;
	((void(*)(Frame*))R.dt)(f);
	R.M = f->mr;
	D2H(ml)->ref--;
	lr = f->lr;
	R.SP = (uchar*)f;
	R.FP = f->fp;
	if(f->t == nil)
		unextend(f);
	else
		freeptrs(f, f->t);
	p = currun();
	if(p->kill != nil){
		/*
		 * A kill that came while the call blocked (exprog, killprog
		 * of a released Prog) is raised here, in the caller's frame,
		 * as OP(mcall) raises it. Compiled code keeps the pc in a
		 * register, and R.PC was whatever it last was: the handler
		 * matched that with this frame, took another function's
		 * handler for it, and freed what that function's locals
		 * would be, here C addresses and nils (destroy of nil:
		 * sysfuzz, kill with exceptions propagate while a group's
		 * Progs export and mount). The call's return address is the
		 * caller's pc.
		 */
		R.PC = lr;
		error(p->kill);
	}
}

static void
rmfram(void)
{
	Type *t;
	Frame *f;
	uchar *nsp;

	t = (Type*)R.s;
	if(t == H)
		error(exModule);

	nsp = R.SP + t->size;
	if(nsp >= R.TS) {
		R.s = t;
		extend();
		T(d) = R.s;
		return;
	}
	f = (Frame*)R.SP;
	R.SP = nsp;
	f->t = t;
	f->mr = nil;
	initmem(t, f);
	T(d) = f;
}

/*
 * Check if displacement fits in signed byte
 */
static int
bc(vlong o)
{
	if(o < 127 && o > -128)
		return 1;
	return 0;
}

/*
 * Check if value fits in signed 32-bit
 */
static int
is32(vlong v)
{
	return v == (int)v;
}

static void
urk(void)
{
	error(exCompile);
}

/*
 * The instruction a branch goes to, as an index into patch[].  load.c
 * makes a destination an address, and checks it, only where it is an
 * immediate: any other mode is whatever the file's operand bytes
 * were, which was subtracted from the module's start and patch[] read
 * there.  limbo writes no such branch.
 */
static vlong
brpc(Inst *i)
{
	uvlong o;

	if(UXDST(i->add) != DST(AIMM))
		urk();
	o = (uvlong)((uchar*)i->d.ins - (uchar*)mod->prog);
	if(o % sizeof(Inst) != 0 || o/sizeof(Inst) >= (uvlong)mod->nprog)
		urk();
	return o/sizeof(Inst);
}

/*
 * The table of a case or goto, in the module's data: the word that
 * counts its entries is off bytes from the operand, the first entry
 * hdr words after that, an entry is width words, and more words follow
 * the last (a case's default).  nil if the operand is not module data
 * or the table is not all inside it: load.c looks at no table, and one
 * was marked and relocated wherever a file's operand said it was.  A
 * count that tabreloc has marked is read as the count it stands for.
 */
static WORD*
modtab(Inst *i, int off, int hdr, int width, int more)
{
	WORD *c, l;
	uvlong o, dsize, room;

	if(UXDST(i->add) != DST(AMP) || mod->origmp == H || mod->ntype < 1 || mod->type[0] == nil)
		return nil;
	dsize = mod->type[0]->size;
	o = (uvlong)(i->d.ind + off);
	if(o >= dsize || o % sizeof(WORD) != 0)
		return nil;
	room = (dsize - o)/sizeof(WORD);
	if(room < hdr + more)
		return nil;
	c = (WORD*)(mod->origmp + o);
	l = *c;
	if(l < 0)
		l = -(l+1);
	if((uvlong)l > (room - hdr - more)/width)
		return nil;
	return c + hdr;
}

/*
 * A table as limbo writes one: n entries whose pc (the word at pcoff
 * of each) is an instruction of this module.  Looked at in pass 0,
 * before there is anything to undo; patch[] was indexed by whatever
 * was there.
 */
static void
tabcheck(WORD *t, WORD n, int width, int pcoff)
{
	WORD *e;

	if(t == nil || n < 0)
		urk();
	for(e = t + n*width; t < e; t += width)
		if(t[pcoff] < 0 || t[pcoff] >= mod->nprog)
			urk();
}

static void
relocpc(WORD *w)
{
	if(*w >= 0 && *w < mod->nprog)
		*w = (uvlong)base + patch[*w];
}

static void
caserelocate(WORD *t, int hdr, int width)
{
	WORD *e, l;

	if(t == nil || (l = t[-hdr]) >= 0)
		return;
	l = -(l+1);
	t[-hdr] = l;
	for(e = t + l*width; t < e; t += width)
		relocpc(&t[2]);
	/* -1: no default, a pick with every tag (limbo/com.c): never taken */
	relocpc(t);
}

/*
 * The pcs in the module's case and goto tables made addresses of its
 * new code.  This is done last, when nothing can stop the compile:
 * the passes used to mark and relocate the tables as they met them,
 * and a compile that then failed (a type's code that could not be
 * made, in a module with a large frame or with the JIT's memory used
 * up) left the module to be interpreted with addresses where its
 * tables had pcs.  Its next case jumped to prog + an address.
 *
 * A table two instructions name is relocated once: all are marked
 * first, by a count made negative, and a marked one is relocated and
 * its count put back.  A goto's count is cleared instead: nothing
 * reads it again.
 */
static void
tabreloc(void)
{
	Inst *i, *ie;
	WORD *t, *e, l;

	ie = mod->prog + mod->nprog;
	for(i = mod->prog; i < ie; i++){
		t = nil;
		switch(i->op){
		case ICASE:
		case ICASEC:
			t = modtab(i, 0, 1, 3, 1);
			break;
		case ICASEL:
			t = modtab(i, 0, 2, 4, 1);
			if(t != nil)
				t--;	/* the count is two words before the entries */
			break;
		}
		if(t != nil && t[-1] >= 0)
			t[-1] = -t[-1]-1;
	}
	for(i = mod->prog; i < ie; i++){
		switch(i->op){
		case ICASE:
		case ICASEC:
			caserelocate(modtab(i, 0, 1, 3, 1), 1, 3);
			break;
		case ICASEL:
			caserelocate(modtab(i, 0, 2, 4, 1), 2, 4);
			break;
		case IGOTO:
			t = modtab(i, -(int)sizeof(WORD), 1, 1, 0);
			if(t == nil || (l = t[-1]) <= 0)
				break;
			t[-1] = 0;
			for(e = t + l; t < e; t++)
				relocpc(t);
			break;
		}
	}
}

/*
 * Code generation helpers
 */
static void
genb(uchar o)
{
	*code++ = o;
}

#ifdef _WIN32
/* SUB RSP, n / ADD RSP, n — for Windows x64 shadow space */
static void gen_subsp(int n) { genb(REXW); genb(0x83); genb(0xEC); genb(n); }
static void gen_addsp(int n) { genb(REXW); genb(0x83); genb(0xC4); genb(n); }
#endif

static void
gen2(uchar o1, uchar o2)
{
	code[0] = o1;
	code[1] = o2;
	code += 2;
}

static void
gen3(uchar o1, uchar o2, uchar o3)
{
	code[0] = o1;
	code[1] = o2;
	code[2] = o3;
	code += 3;
}

static void
genw(ulong o)
{
	*(u32int*)code = (u32int)o;
	code += 4;
}

static void
genq(uvlong o)
{
	*(uvlong*)code = o;
	code += 8;
}

/*
 * Generate REX prefix for 64-bit operation
 * w = 1 for 64-bit operand, r = high bit of reg, b = high bit of rm/base
 */
static void
rex(int w, int r, int x, int b)
{
	int prefix = REX;
	if(w) prefix |= 0x08;
	if(r) prefix |= 0x04;
	if(x) prefix |= 0x02;
	if(b) prefix |= 0x01;
	if(prefix != REX || w)
		genb(prefix);
}

/*
 * Generate mod/rm byte with displacement
 * For 64-bit, we need REX prefix for extended registers
 */
static void
modrm(int inst, vlong disp, int rm, int r)
{
	int rex_prefix = REXW;	/* Default to 64-bit operand */
	int rmlo = rm & 7;
	int rlo = r & 7;

	/* Handle extended registers R8-R15 */
	if(rm >= R8)
		rex_prefix |= REXB;
	if(r >= R8)
		rex_prefix |= REXR;

	genb(rex_prefix);
	genb(inst);

	if(disp == 0 && rmlo != RBP) {
		if(rmlo == RSP) {
			/* Need SIB byte */
			genb((0<<6)|(rlo<<3)|RSP);
			genb((0<<6)|(RSP<<3)|RSP);
		} else {
			genb((0<<6)|(rlo<<3)|rmlo);
		}
		return;
	}
	if(bc(disp)) {
		if(rmlo == RSP) {
			genb((1<<6)|(rlo<<3)|RSP);
			genb((0<<6)|(RSP<<3)|RSP);
		} else {
			genb((1<<6)|(rlo<<3)|rmlo);
		}
		genb(disp);
		return;
	}
	if(rmlo == RSP) {
		genb((2<<6)|(rlo<<3)|RSP);
		genb((0<<6)|(RSP<<3)|RSP);
	} else {
		genb((2<<6)|(rlo<<3)|rmlo);
	}
	genw(disp);
}

/*
 * ModRM for 32-bit operations (no REX.W)
 */
static void
modrm32(int inst, vlong disp, int rm, int r)
{
	int rex_prefix = 0;
	int rmlo = rm & 7;
	int rlo = r & 7;

	/* Handle extended registers R8-R15 */
	if(rm >= R8)
		rex_prefix |= REXB;
	if(r >= R8)
		rex_prefix |= REXR;

	if(rex_prefix)
		genb(REX | rex_prefix);

	genb(inst);

	if(disp == 0 && rmlo != RBP) {
		if(rmlo == RSP) {
			genb((0<<6)|(rlo<<3)|RSP);
			genb((0<<6)|(RSP<<3)|RSP);
		} else {
			genb((0<<6)|(rlo<<3)|rmlo);
		}
		return;
	}
	if(bc(disp)) {
		if(rmlo == RSP) {
			genb((1<<6)|(rlo<<3)|RSP);
			genb((0<<6)|(RSP<<3)|RSP);
		} else {
			genb((1<<6)|(rlo<<3)|rmlo);
		}
		genb(disp);
		return;
	}
	if(rmlo == RSP) {
		genb((2<<6)|(rlo<<3)|RSP);
		genb((0<<6)|(RSP<<3)|RSP);
	} else {
		genb((2<<6)|(rlo<<3)|rmlo);
	}
	genw(disp);
}

/*
 * Register-register ModRM (mod=3)
 */
static void
modrr(int inst, int rm, int r)
{
	int rex_prefix = REXW;
	int rmlo = rm & 7;
	int rlo = r & 7;

	if(rm >= R8)
		rex_prefix |= REXB;
	if(r >= R8)
		rex_prefix |= REXR;

	genb(rex_prefix);
	genb(inst);
	genb((3<<6)|(rlo<<3)|rmlo);
}

/*
 * Register-register for 32-bit operations
 */
static void
modrr32(int inst, int rm, int r)
{
	int rex_prefix = 0;
	int rmlo = rm & 7;
	int rlo = r & 7;

	if(rm >= R8)
		rex_prefix |= REXB;
	if(r >= R8)
		rex_prefix |= REXR;

	if(rex_prefix)
		genb(REX | rex_prefix);

	genb(inst);
	genb((3<<6)|(rlo<<3)|rmlo);
}

/*
 * Load 64-bit constant into register
 */
static void
con64(uvlong o, int r)
{
	int rlo = r & 7;

	if(o == 0) {
		/* XOR r, r - shorter encoding */
		modrr32(Oxor, r, r);
		return;
	}
	if(o <= 0xFFFFFFFF) {
		/* 32-bit move with zero-extend (no REX.W) */
		if(r >= R8)
			genb(REX | REXB);
		genb(Omovimm + rlo);
		genw(o);
		return;
	}
	/* Full 64-bit immediate */
	if(r >= R8)
		genb(REXW | REXB);
	else
		genb(REXW);
	genb(Omovimm + rlo);
	genq(o);
}

/*
 * Load 32-bit constant into register
 */
static void
con32(ulong o, int r)
{
	int rlo = r & 7;

	if(o == 0) {
		modrr32(Oxor, r, r);
		return;
	}
	if(r >= R8)
		genb(REX | REXB);
	genb(Omovimm + rlo);
	genw(o);
}

/*
 * Load operand from source addressing mode
 */
static void
opwld(Inst *i, int mi, int r)
{
	int ir;

	switch(UXSRC(i->add)) {
	default:
		print("%D\n", i);
		urk();
	case SRC(AFP):
		modrm(mi, i->s.ind, RRFP, r);
		return;
	case SRC(AMP):
		modrm(mi, i->s.ind, RRMP, r);
		return;
	case SRC(AIMM):
		con64((uvlong)(vlong)i->s.imm, r);
		return;
	case SRC(AIND|AFP):
		ir = RRFP;
		break;
	case SRC(AIND|AMP):
		ir = RRMP;
		break;
	}
	modrm(Oldw, i->s.i.f, ir, RRTA);
	modrm(mi, i->s.i.s, RRTA, r);
}

/*
 * Store/load operand to/from destination addressing mode
 */
static void
opwst(Inst *i, int mi, int r)
{
	int ir;

	switch(UXDST(i->add)) {
	default:
		print("%D\n", i);
		urk();
	case DST(AIMM):
		con64((uvlong)(vlong)i->d.imm, r);
		return;
	case DST(AFP):
		modrm(mi, i->d.ind, RRFP, r);
		return;
	case DST(AMP):
		modrm(mi, i->d.ind, RRMP, r);
		return;
	case DST(AIND|AFP):
		ir = RRFP;
		break;
	case DST(AIND|AMP):
		ir = RRMP;
		break;
	}
	modrm(Oldw, i->d.i.f, ir, RRTA);
	modrm(mi, i->d.i.s, RRTA, r);
}

/*
 * Branch with 32-bit displacement
 */
static void
bra(uvlong dst, int op)
{
	vlong rel = dst - (DOT + 5);
	if(!is32(rel)) {
		print("branch too far: %llx\n", rel);
		urk();
	}
	genb(op);
	genw((ulong)rel);
}

/*
 * Relative branch to patch address (within JIT buffer).
 * On pass 0, base is nil so we skip the range check (only sizes matter).
 */
static void
rbra(uvlong dst, int op)
{
	vlong rel;
	dst += (uvlong)base;
	rel = dst - (DOT + 5);
	if(pass && !is32(rel)) {
		print("rbra too far: %llx\n", rel);
		urk();
	}
	genb(op);
	genw((ulong)rel);
}

/*
 * Store literal in pool for later relocation
 */
static void
literal(uvlong imm, int roff)
{
	nlit++;

	/* Store address of literal pool entry */
	con64((uvlong)litpool, RAX);
	modrm(Ostw, roff, RLINK, RAX);

	if(pass == 0)
		return;

	*litpool = imm;
	litpool++;
}

/*
 * Generate conditional skip over a fault block.
 * Emits: Jcc <skip> / save R.FP, R.PC / call fn()
 * where fn is bounds() or nilref(), which raise the exception and
 * do not return. Jcc is the condition under which the instruction
 * is in order, so the block is skipped.
 * Uses backpatch for Jcc and fixed 10-byte MOVABS for R.PC
 * to ensure phase consistency between pass 0 and pass 1.
 *
 * R.PC is set to base+patch[i]+1 because handler() in
 * exception.c does pc-- after computing pc = R.PC - m->prog.
 * The +1 ensures pc-- lands at patch[i] (start of instruction i),
 * which falls within the handler's [pc1, pc2) range.
 */
static void
jnefault(int cc, Inst *i, void (*fn)(void))
{
	uchar *patch_loc;
	uvlong pc;

	gen2(cc, 0);			/* Jcc with placeholder rel8 */
	patch_loc = code - 1;
	modrm(Ostw, O(REG, FP), RLINK, RRFP);		/* 4 bytes */
	/* Always use 10-byte MOVABS for phase consistency */
	pc = (uvlong)base + patch[i - mod->prog] + 1;
	genb(REXW);
	genb(Omovimm + (RAX & 7));
	genq(pc);						/* 10 bytes total */
	modrm(Ostw, O(REG, PC), RLINK, RAX);		/* 3 bytes */
#ifdef _WIN32
	gen_subsp(WINSHADOW_MAIN);			/* 4 bytes */
#endif
	bra((uvlong)fn, Ocall);				/* 5 bytes */
	/* fn() does not return (raises exception), but keep ABI-correct */
#ifdef _WIN32
	gen_addsp(WINSHADOW_MAIN);			/* 4 bytes */
#endif
	*patch_loc = code - (patch_loc + 1);		/* backpatch rel8 */
}

static void
jnebounds(int cc, Inst *i)
{
	jnefault(cc, i, bounds);
}

/*
 * Punt an operation to the interpreter
 */
static void
punt(Inst *i, int m, void (*fn)(void))
{
	uvlong pc;

	/*
	 * R.PC is always written for a real instruction, not only for the
	 * ops that read it: an op that raises (a big divide by zero, a
	 * conversion) then leaves R.PC inside this instruction, and the
	 * exception finds this instruction's handler, as comp-riscv64.c's
	 * puntop does (and comp-arm64.c's punt).  It was written for WRTPC
	 * ops only, so a big divide by zero inside a {...} exception block
	 * was not caught (tests/jit_fault_test.b).  The debug hook's and
	 * macret's dummy instructions are not real ones.
	 */
	if(i >= mod->prog && i < mod->prog + mod->nprog)
		m |= WRTPC;

	/* Save VM state to R structure */
	if(m & SRCOP) {
		if(UXSRC(i->add) == SRC(AIMM))
			literal((uvlong)(vlong)i->s.imm, O(REG, s));
		else {
			opwld(i, Olea, RAX);
			modrm(Ostw, O(REG, s), RLINK, RAX);
		}
	}

	if(m & DSTOP) {
		opwst(i, Olea, RAX);
		modrm(Ostw, O(REG, d), RLINK, RAX);
	}

	if(m & WRTPC) {
		pc = patch[i-mod->prog+1];
		con64((uvlong)base + pc, RAX);
		modrm(Ostw, O(REG, PC), RLINK, RAX);
	}

	if(m & DBRAN) {
		pc = patch[brpc(i)];
		literal((uvlong)base+pc, O(REG, d));
	}

	switch(i->add&ARM) {
	case AXNON:
		if(m & THREOP) {
			modrm(Oldw, O(REG, d), RLINK, RAX);
			modrm(Ostw, O(REG, m), RLINK, RAX);
		}
		break;
	case AXIMM:
		literal((uvlong)(vlong)(short)i->reg, O(REG, m));
		break;
	case AXINF:
		modrm(Olea, i->reg, RRFP, RAX);
		modrm(Ostw, O(REG, m), RLINK, RAX);
		break;
	case AXINM:
		modrm(Olea, i->reg, RRMP, RAX);
		modrm(Ostw, O(REG, m), RLINK, RAX);
		break;
	}
	modrm(Ostw, O(REG, FP), RLINK, RRFP);

	/* Align stack and call C function */
#ifdef _WIN32
	gen_subsp(WINSHADOW_MAIN);
	bra((uvlong)fn, Ocall);
	gen_addsp(WINSHADOW_MAIN);
#else
	genb(Opushq+RAX);
	bra((uvlong)fn, Ocall);
	genb(Opopq+RCX);
#endif

	if(m & TCHECK) {
		modrm(Ocmpi, O(REG, t), RLINK, 7);
		genb(0x00);
#ifdef _WIN32
		gen2(Ojeqb, 0x0a);	/* JEQ over exit: 2+2+2+1+1+1+1 = 10 bytes */
#else
		gen2(Ojeqb, 0x08);	/* JEQ over exit: 2+2+2+1+1 = 8 bytes */
#endif
		/* Restore callee-saved and return */
		genb(REX|REXB); genb(Opopq+R15-R8);
		genb(REX|REXB); genb(Opopq+R14-R8);
		genb(REX|REXB); genb(Opopq+R12-R8);
		genb(Opopq+RBX);
#ifdef _WIN32
		/* RSI and RDI are callee-saved on Windows x64 */
		genb(Opopq+RDI);
		genb(Opopq+RSI);
#endif
		genb(Oret);
	}

	modrm(Oldw, O(REG, FP), RLINK, RRFP);
	modrm(Oldw, O(REG, MP), RLINK, RRMP);

	if(m & NEWPC) {
		modrm(Oldw, O(REG, PC), RLINK, RAX);
		/* JMP *RAX */
		genb(REXW);
		gen2(Ojmprm, (3<<6)|(4<<3)|RAX);
	}
}

/*
 * Load middle operand
 */
static void
mid(Inst *i, uchar mi, int r)
{
	int ir;

	switch(i->add&ARM) {
	default:
		opwst(i, mi, r);
		return;
	case AXIMM:
		con64((uvlong)(vlong)(short)i->reg, r);
		return;
	case AXINF:
		ir = RRFP;
		break;
	case AXINM:
		ir = RRMP;
		break;
	}
	modrm(mi, i->reg, ir, r);
}

/*
 * Arithmetic operations
 */
static void
arith(Inst *i, int op2, int rm)
{
	/*
	 * The result is computed in RAX and sign-extended from 32 bits
	 * before it is stored: a Limbo int is 32 bits in a 64-bit slot,
	 * and the slot must hold it canonically (CW() in xec.c). The
	 * memory-destination forms cannot do that, so every form loads,
	 * operates, extends, stores.
	 */
	if(UXSRC(i->add) != SRC(AIMM)) {
		if(i->add&ARM) {
			mid(i, Oldw, RAX);
			opwld(i, op2|2, RAX);
		} else {
			opwld(i, Oldw, RRTMP);
			opwst(i, Oldw, RAX);
			modrr(op2, RAX, RRTMP);
		}
	} else {
		if(i->add&ARM)
			mid(i, Oldw, RAX);
		else
			opwst(i, Oldw, RAX);
		if(bc(i->s.imm)) {
			modrr(0x83, RAX, rm);
			genb(i->s.imm);
		} else {
			modrr(0x81, RAX, rm);
			genw(i->s.imm);
		}
	}
	modrr(Omovsxd, RAX, RAX);
	opwst(i, Ostw, RAX);
}

/*
 * Byte arithmetic
 */
static void
arithb(Inst *i, int op2)
{
	if(UXSRC(i->add) == SRC(AIMM))
		urk();

	if(i->add&ARM) {
		mid(i, Oldb, RAX);
		opwld(i, op2|2, RAX);
		opwst(i, Ostb, RAX);
		return;
	}
	opwld(i, Oldb, RAX);
	opwst(i, op2, RAX);
}

/*
 * Shift operations
 */
static void
shift(Inst *i, int ld, int st, int op, int r)
{
	mid(i, ld, RAX);
	opwld(i, Oldw, RCX);
	modrr(op, RAX, r);
	if(st == Ostw)
		modrr(Omovsxd, RAX, RAX);	/* a w result is stored sign-extended from 32 bits */
	opwst(i, st, RAX);
}

/*
 * Compare and set flags for 64-bit
 */
static void
cmpl64(int r, uvlong v)
{
	if(bc(v)) {
		modrr(0x83, r, 7);
		genb(v);
		return;
	}
	if(is32(v)) {
		modrr(0x81, r, 7);
		genw(v);
		return;
	}
	/* Value doesn't fit in 32-bit immediate - load and compare */
	con64(v, RRTMP2);
	modrr(Ocmpw, r, RRTMP2);
}

static int
swapbraop(int b)
{
	switch(b) {
	case Ojgel:
		return Ojlel;
	case Ojlel:
		return Ojgel;
	case Ojgtl:
		return Ojltl;
	case Ojltl:
		return Ojgtl;
	}
	return b;
}

static void
schedcheck(Inst *i)
{
	if(RESCHED && i->d.ins <= i) {
		/* sub $1, R.IC */
		modrm(0x83, O(REG, IC), RLINK, 5);
		genb(1);
		gen2(Ojgtb, 5);
		rbra(macro[MacRELQ], Ocall);
	}
}

/*
 * Conditional branch for WORD
 */
static void
cbra(Inst *i, int jmp)
{
	if(RESCHED)
		schedcheck(i);
	mid(i, Oldw, RAX);
	if(UXSRC(i->add) == SRC(AIMM)) {
		cmpl64(RAX, (uvlong)(vlong)i->s.imm);
		jmp = swapbraop(jmp);
	} else {
		opwld(i, Ocmpw, RAX);
	}
	genb(0x0f);
	rbra(patch[brpc(i)], jmp);
}

/*
 * Conditional branch for BIG (64-bit)
 */
static void
cbral(Inst *i, int jmsw, int jlsw, int mode)
{
	uvlong dst;
	uchar *label;

	if(RESCHED)
		schedcheck(i);

	/* Load both operands */
	opwld(i, Olea, RRTMP);
	mid(i, Olea, RRTA);

	/* Compare high words first */
	modrm32(Oldw, 4, RRTA, RAX);
	modrm32(Ocmpw, 4, RRTMP, RAX);

	label = nil;
	dst = patch[brpc(i)];

	switch(mode) {
	case ANDAND:
		gen2(Ojneb, 0);
		label = code-1;
		break;
	case OROR:
		genb(0x0f);
		rbra(dst, jmsw);
		break;
	case EQAND:
		genb(0x0f);
		rbra(dst, jmsw);
		gen2(Ojneb, 0);
		label = code-1;
		break;
	}

	/* Compare low words */
	modrm32(Oldw, 0, RRTA, RAX);
	modrm32(Ocmpw, 0, RRTMP, RAX);
	genb(0x0f);
	rbra(dst, jlsw);

	if(label != nil)
		*label = code-label-1;
}

/*
 * Conditional branch for BYTE
 */
static void
cbrab(Inst *i, int jmp)
{
	if(RESCHED)
		schedcheck(i);
	mid(i, Oldb, RAX);
	if(UXSRC(i->add) == SRC(AIMM))
		urk();

	opwld(i, Ocmpb, RAX);
	genb(0x0f);
	rbra(patch[brpc(i)], jmp);
}

/*
 * REALs in SSE2.  These all went to the interpreter (punt), the
 * conversions too, so a program doing arithmetic in reals -- every
 * number in the JavaScript engine is one -- left compiled code at every
 * operation: the same JavaScript ran ten to twenty times slower here than
 * under comp-arm64.c, which compiles them.  Each takes its operands by
 * address (RAX the source, RCX the middle), XMM0 and XMM1 the working
 * registers, and gives what the interpreter's (xec.c) gives, NaN and the
 * signed zeros included.
 */

/* op xmm, [rm]: rm a low register other than RSP and RBP */
static void
ssemem(int prefix, int w, int op, int x, int rm)
{
	genb(prefix);
	if(w)
		genb(REXW);
	gen2(0x0f, op);
	genb((0<<6)|((x&7)<<3)|(rm&7));
}

/* op x, r: register to register (x the ModRM reg field, r its r/m) */
static void
sserr(int prefix, int w, int op, int x, int r)
{
	genb(prefix);
	if(w)
		genb(REXW);
	gen2(0x0f, op);
	genb((3<<6)|((x&7)<<3)|(r&7));
}

enum
{
	Smovsd	= 0x10,	/* F2: movsd xmm, m64 */
	Smovsdst	= 0x11,	/* F2: movsd m64, xmm */
	Saddsd	= 0x58,
	Smulsd	= 0x59,
	Ssubsd	= 0x5c,
	Sdivsd	= 0x5e,
	Scvtsi2sd	= 0x2a,	/* F2 REX.W: from a 64-bit integer */
	Scvttsd2si	= 0x2c,	/* F2 REX.W: to a 64-bit integer, truncated */
	Sucomisd	= 0x2e,	/* 66 */
	Smovq	= 0x6e,	/* 66 REX.W: movq xmm, r64 */
};

/* a REAL operand cannot be an immediate: those go to the interpreter as before */
static int
realops(Inst *i)
{
	return UXSRC(i->add) != SRC(AIMM) && UXDST(i->add) != DST(AIMM) && (i->add&ARM) != AXIMM;
}

/* F(d) = F(m) op F(s) */
static void
arithf(Inst *i, int op)
{
	opwld(i, Olea, RAX);
	mid(i, Olea, RCX);
	ssemem(0xf2, 0, Smovsd, 0, RCX);
	ssemem(0xf2, 0, op, 0, RAX);
	opwst(i, Olea, RAX);
	ssemem(0xf2, 0, Smovsdst, 0, RAX);
}

/*
 * if(F(s) op F(m)) goto d.  ucomisd sets ZF, PF and CF all for an
 * unordered pair (a NaN), so > and >= (ja, jae) are false for one, as in
 * C; < and <= are those with the operands swapped; == wants ZF without
 * PF, and != is true when unordered.
 */
static void
cbraf(Inst *i, int op)
{
	uvlong dst;
	int a, b, jcc;

	if(RESCHED)
		schedcheck(i);
	opwld(i, Olea, RAX);	/* s */
	mid(i, Olea, RCX);	/* m */
	a = RAX;
	b = RCX;
	jcc = Ojal;
	switch(op) {
	case IBGTF:
		break;
	case IBGEF:
		jcc = Ojael;
		break;
	case IBLTF:
		a = RCX;
		b = RAX;
		break;
	case IBLEF:
		a = RCX;
		b = RAX;
		jcc = Ojael;
		break;
	}
	ssemem(0xf2, 0, Smovsd, 0, a);
	ssemem(0x66, 0, Sucomisd, 0, b);
	dst = patch[brpc(i)];
	switch(op) {
	case IBEQF:
		gen2(0x7a, 6);		/* jp over the je: unordered is not equal */
		genb(0x0f);
		rbra(dst, Ojeql);
		break;
	case IBNEF:
		genb(0x0f);
		rbra(dst, 0x8a);	/* jp: unordered is not equal */
		genb(0x0f);
		rbra(dst, Ojnel);
		break;
	default:
		genb(0x0f);
		rbra(dst, jcc);
	}
}

/*
 * W(d) = CW((vlong)(f < 0 ? f - .5 : f + .5)) (cvtfw), V(d) the same but
 * not CW (cvtfl): f + copysign(.5, f) truncated is that for every f, -0
 * and NaN included (a - .5 is a + -.5 exactly).
 */
static void
cvtfi(Inst *i, int w)
{
	opwld(i, Oldw, RAX);		/* f's bits */
	modrr(Ostw, RDX, RAX);		/* mov rdx, rax */
	modrr(0xc1, RDX, 5);		/* shr rdx, 63 */
	genb(63);
	modrr(0xc1, RDX, 4);		/* shl rdx, 63: f's sign */
	genb(63);
	con64(0x3FE0000000000000ULL, RCX);	/* .5 */
	modrr(0x09, RCX, RDX);		/* or rcx, rdx: copysign(.5, f) */
	sserr(0x66, 1, Smovq, 0, RAX);
	sserr(0x66, 1, Smovq, 1, RCX);
	sserr(0xf2, 0, Saddsd, 0, 1);
	sserr(0xf2, 1, Scvttsd2si, RAX, 0);
	if(w)
		modrr(Omovsxd, RAX, RAX);
	opwst(i, Ostw, RAX);
}

/* F(d) = W(s) (a WORD holds its int sign-extended: CW) or V(s) */
static void
cvtif(Inst *i)
{
	opwld(i, Olea, RAX);
	ssemem(0xf2, 1, Scvtsi2sd, 0, RAX);
	opwst(i, Olea, RAX);
	ssemem(0xf2, 0, Smovsdst, 0, RAX);
}

/*
 * Case dispatch
 */
static void
comcase(Inst *i, int w)
{
	WORD *t;

	/*
	 * The table is checked here and left as it is: tabreloc makes
	 * its pcs addresses when the compile is sure to finish.
	 */
	t = modtab(i, 0, 1, 3, 1);
	if(pass == 0){
		if(t == nil)
			urk();
		tabcheck(t, t[-1], 3, 2);
		if(t[t[-1]*3] >= mod->nprog)	/* the default; -1 for none */
			urk();
	}

	if(w != 0) {
		opwld(i, Oldw, RAX);		/* v */
		genb(Opushq+RSI);
		/*
		 * Use origmp address directly for case table.
		 * tabreloc() patches JIT addresses into origmp, but
		 * newmp() may not propagate them to Modlink->MP.
		 * origmp is stable for the module's lifetime.
		 */
		con64((uvlong)(mod->origmp+i->d.ind), RSI);
		rbra(macro[MacCASE], Ojmp);
	}
}

static void
comcasel(Inst *i)
{
	WORD *t;

	/* casel table (limbo dis.c Tcasel, 64-bit): count in a 2*IBY2WD
	 * slot, then per case [lo][hi][pc+pad] — a 4-WORD stride with the
	 * pc at t[2]. The old walk patched the 32-bit stride-6 shape and
	 * corrupted module data whenever a module used `case big`
	 * (INFR-355). Checked here, relocated by tabreloc. */
	if(pass != 0)
		return;
	t = modtab(i, 0, 2, 4, 1);
	if(t == nil)
		urk();
	tabcheck(t, t[-2], 4, 2);
	if(t[t[-2]*4] >= mod->nprog)	/* the default; -1 for none */
		urk();
}

/*
 * Module frame setup
 */
/*
 * R.PC for MacFRAM and MacMFRA, as punt writes it: the frame they make
 * can need a new stack segment (extend), whose allocation refused raises
 * "out of memory", and rmfram raises "module not loaded"; the exception
 * is looked for at R.PC. Left stale, it was taken by the handler of
 * wherever R.PC last pointed, another frame's, and the Prog ran on in a
 * frame not its own (a main pool too small: tools/sysfuzz -P; the native
 * chaos build's mframe faults). RCX is free on both paths: MacFRAM loads
 * it before using it, MacMFRA does not touch it (RAX holds its type).
 */
static void
framepc(Inst *i)
{
	con64((uvlong)base + patch[i-mod->prog+1], RCX);
	modrm(Ostw, O(REG, PC), RLINK, RCX);
}

static void
commframe(Inst *i)
{
	int o;
	uchar *punt_label, *mlnil, *notnil;
	vlong d;

	opwld(i, Oldw, RAX);
	cmpl64(RAX, (uvlong)H);
	/*
	 * A nil module goes to the interpreter's mframe, which raises
	 * "module not loaded" at this instruction, where the handler
	 * around the call finds it: MacMFRA's rmfram raised it with R.PC
	 * not this instruction's, and the Prog died (as commcall).
	 * The error does not return, so RAX is not needed after it.
	 */
	genb(0x0f);
	genb(Ojnel);
	genw(0);
	notnil = code;
	punt(i, SRCOP|DSTOP|THREOP, optab[i->op]);
	d = code - notnil;
	notnil[-4] = d;
	notnil[-3] = d >> 8;
	notnil[-2] = d >> 16;
	notnil[-1] = d >> 24;
	cmpl64(RAX, (uvlong)H);
	gen2(Ojeqb, 0);
	mlnil = code - 1;

	if((i->add&ARM) == AXIMM) {
		/* sizeof(Modl) = 16 on 64-bit, so shift by 4 */
		o = OA(Modlink, links)+i->reg*sizeof(Modl)+O(Modl, frame);
		modrm(Oldw, o, RAX, RRTA);
	} else {
		modrr(Oldw, RAX, RRTMP);
		mid(i, Oldw, RCX);
		/* RAX = RAX + RCX * sizeof(Modl) where sizeof(Modl) = 16 */
		/* x86 SIB max scale is 8, so use two LEAs: base + idx*8 + idx*8 */
		genb(REXW);
		gen3(Olea, (0<<6)|(RAX<<3)|4, (3<<6)|(RCX<<3)|RAX);
		genb(REXW);
		gen3(Olea, (0<<6)|(RAX<<3)|4, (3<<6)|(RCX<<3)|RAX);
		o = OA(Modlink, links)+O(Modl, frame);
		modrm(Oldw, o, RAX, RRTA);
		modrr(Oxchg, RAX, RRTMP);
	}

	modrm(Ocmpi, O(Type, initialize), RRTA, 7);	/* a pointer: all 64 bits */
	genb(0);
	gen2(Ojneb, 0);
	punt_label = code - 1;

	modrr(Oxchg, RAX, RRTA);
	opwst(i, Olea, RRTA);
	*mlnil = code-mlnil-1;
	framepc(i);
	rbra(macro[MacMFRA], Ocall);
	rbra(patch[i-mod->prog+1], Ojmp);

	*punt_label = code-punt_label-1;
	framepc(i);
	rbra(macro[MacFRAM], Ocall);
	opwst(i, Ostw, RCX);
}

/*
 * Module call
 */
static void
commcall(Inst *i)
{
	uchar *mlnil, *notnil;
	vlong d;

	/*
	 * A nil module goes to the interpreter's mcall, which raises
	 * "module not loaded" at this instruction in the caller's frame,
	 * where the handler around the call finds it. Compiled code went
	 * on into MacMCAL with RAX still the return address: for a builtin
	 * module that read Modlink.prog through H ("dereference of nil"),
	 * otherwise rmcall raised it from the new frame; neither reached a
	 * handler in the calling function, and the Prog died.
	 */
	opwst(i, Oldw, RRTA);
	cmpl64(RRTA, (uvlong)H);
	genb(0x0f);
	genb(Ojnel);
	genw(0);
	notnil = code;
	punt(i, SRCOP|DSTOP|THREOP|WRTPC|NEWPC, optab[i->op]);
	d = code - notnil;
	notnil[-4] = d;
	notnil[-3] = d >> 8;
	notnil[-2] = d >> 16;
	notnil[-1] = d >> 24;

	/* Load new frame pointer from source operand into RCX */
	opwld(i, Oldw, RCX);

	/* Store return address in Frame.lr */
	con64((uvlong)base+patch[i-mod->prog+1], RAX);
	modrm(Ostw, O(Frame, lr), RCX, RAX);
	modrm(Ostw, O(Frame, fp), RCX, RRFP);
	modrm(Oldw, O(REG, M), RLINK, RRTA);
	modrm(Ostw, O(Frame, mr), RCX, RRTA);

	opwst(i, Oldw, RRTA);
	cmpl64(RRTA, (uvlong)H);
	gen2(Ojeqb, 0);
	mlnil = code - 1;

	if((i->add&ARM) == AXIMM) {
		/* sizeof(Modl) = 16 */
		modrm(Oldw, OA(Modlink, links)+i->reg*sizeof(Modl)+O(Modl, u.pc), RRTA, RAX);
	} else {
		genb(Opushq+RCX);
		mid(i, Oldw, RCX);
		/* RAX = RRTA + RCX * sizeof(Modl) where sizeof(Modl) = 16 */
		/* x86 SIB max scale is 8, so use two LEAs: base + idx*8 + idx*8 */
		genb(REXW|REXB);	/* REXB for R10 base */
		gen3(Olea, (0<<6)|(RAX<<3)|4, (3<<6)|(RCX<<3)|(RRTA&7));
		genb(REXW);
		gen3(Olea, (0<<6)|(RAX<<3)|4, (3<<6)|(RCX<<3)|RAX);
		modrm(Oldw, OA(Modlink, links)+O(Modl, u.pc), RAX, RAX);
		genb(Opopq+RCX);
	}

	*mlnil = code-mlnil-1;
	rbra(macro[MacMCAL], Ocall);
}

/*
 * 64-bit arithmetic (BIG type)
 */
static void
larith(Inst *i, int op, int opc)
{
	opwld(i, Olea, RRTMP);
	mid(i, Olea, RRTA);
	modrm32(Oldw, 0, RRTA, RAX);
	modrm32(op, 0, RRTMP, RAX);
	modrm32(Oldw, 4, RRTA, RCX);
	modrm32(opc, 4, RRTMP, RCX);
	if((i->add&ARM) != AXNON)
		opwst(i, Olea, RRTA);
	modrm32(Ostw, 0, RRTA, RAX);
	modrm32(Ostw, 4, RRTA, RCX);
}

/*
 * Left shift BIG
 */
static void
shll(Inst *i)
{
	uchar *label, *label1;

	opwld(i, Oldw, RCX);
	mid(i, Olea, RRTA);
	gen2(Otestib, (3<<6)|(0<<3)|RCX);
	genb(0x20);
	gen2(Ojneb, 0);
	label = code-1;

	modrm32(Oldw, 0, RRTA, RAX);
	modrm32(Oldw, 4, RRTA, RDX);
	genb(0x0f);
	modrr32(Oshld, RDX, RAX);
	modrr32(Oshl, RAX, 4);
	gen2(Ojmpb, 0);
	label1 = code-1;

	*label = code-label-1;
	modrm32(Oldw, 0, RRTA, RDX);
	con32(0, RAX);
	modrr32(Oshl, RDX, 4);

	*label1 = code-label1-1;
	opwst(i, Olea, RRTA);
	modrm32(Ostw, 0, RRTA, RAX);
	modrm32(Ostw, 4, RRTA, RDX);
}

/*
 * Right shift BIG (arithmetic)
 */
static void
shrl(Inst *i)
{
	uchar *label, *label1;

	opwld(i, Oldw, RCX);
	mid(i, Olea, RRTA);
	gen2(Otestib, (3<<6)|(0<<3)|RCX);
	genb(0x20);
	gen2(Ojneb, 0);
	label = code-1;

	modrm32(Oldw, 0, RRTA, RAX);
	modrm32(Oldw, 4, RRTA, RDX);
	genb(0x0f);
	modrr32(Oshrd, RAX, RDX);
	modrr32(Osar, RDX, 7);
	gen2(Ojmpb, 0);
	label1 = code-1;

	*label = code-label-1;
	modrm32(Oldw, 4, RRTA, RDX);
	modrr32(Oldw, RDX, RAX);
	gen2(Osarimm, (3<<6)|(7<<3)|RDX);
	genb(0x1f);
	modrr32(Osar, RAX, 7);

	*label1 = code-label1-1;
	opwst(i, Olea, RRTA);
	modrm32(Ostw, 0, RRTA, RAX);
	modrm32(Ostw, 4, RRTA, RDX);
}

static void
compdbg(void)
{
	print("%s:%lud@%.16llux\n", R.M->m->name, *(ulong*)R.m, (uvlong)*(ulong*)R.s);
}

/*
 * Main instruction compiler
 */
static void
comp(Inst *i)
{
	int r;
	WORD *t;
	uchar *rune, *done;
	char buf[64];

	if(0) {
		Inst xx;
		xx.add = AXIMM|SRC(AIMM);
		xx.s.imm = (uvlong)code;
		xx.reg = i-mod->prog;
		punt(&xx, SRCOP, compdbg);
	}

	switch(i->op) {
	default:
		snprint(buf, sizeof buf, "%s compile, no '%D'", mod->name, i);
		error(buf);
		break;
	case IMCALL:
		if((i->add&ARM) == AXIMM)
			commcall(i);
		else
			punt(i, SRCOP|DSTOP|THREOP|WRTPC|NEWPC, optab[i->op]);
		break;
	case ISEND:
	case IRECV:
	case IALT:
		punt(i, SRCOP|DSTOP|TCHECK|WRTPC, optab[i->op]);
		break;
	case ISPAWN:
		punt(i, SRCOP|DBRAN, optab[i->op]);
		break;
	case IBNEC:
	case IBEQC:
	case IBLTC:
	case IBLEC:
	case IBGTC:
	case IBGEC:
		punt(i, SRCOP|DBRAN|NEWPC|WRTPC, optab[i->op]);
		break;
	case ICASEC:
		comcase(i, 0);
		punt(i, SRCOP|DSTOP|NEWPC, optab[i->op]);
		break;
	case ICASEL:
		comcasel(i);
		punt(i, SRCOP|DSTOP|NEWPC, optab[i->op]);
		break;
	case IADDC:
	case IMNEWZ:
	case ILSRW:	/* no compiler emits these */
	case ILSRL:
		punt(i, SRCOP|DSTOP|THREOP, optab[i->op]);
		break;
	case ILOAD:
	case INEWA:
	case INEWAZ:
	case INEW:
	case INEWZ:
	case ISLICEA:
	case ISLICELA:
	case ICONSB:
	case ICONSW:
	case ICONSL:
	case ICONSF:
	case ICONSM:
	case ICONSMP:
	case ICONSP:
	case IMOVMP:
	case IHEADMP:
	case IINSC:
	case ICVTAC:
	case ICVTCW:
	case ICVTWC:
	case ICVTLC:
	case ICVTCL:
	case ICVTFC:
	case ICVTCF:
	case ICVTRF:
	case ICVTFR:
	case ICVTWS:
	case ICVTSW:
	case IMSPAWN:
	case ICVTCA:
	case ISLICEC:
	case INBALT:
		punt(i, SRCOP|DSTOP|TCHECK|WRTPC, optab[i->op]);
		break;
	case INEWCM:
	case INEWCMP:
		punt(i, SRCOP|DSTOP|THREOP, optab[i->op]);
		break;
	case IMFRAME:
		if((i->add&ARM) == AXIMM)
			commframe(i);
		else
			punt(i, SRCOP|DSTOP|THREOP, optab[i->op]);
		break;
	case INEWCB:
	case INEWCW:
	case INEWCF:
	case INEWCP:
	case INEWCL:
		punt(i, DSTOP|THREOP, optab[i->op]);
		break;
	case IEXIT:
		punt(i, 0, optab[i->op]);
		break;
	case ICVTBW:
		opwld(i, Oldb, RAX);
		genb(0x0f);
		modrr32(0xb6, RAX, RAX);
		opwst(i, Ostw, RAX);
		break;
	case ICVTWB:
		opwld(i, Oldw, RAX);
		opwst(i, Ostb, RAX);
		break;
	case ICVTFW:
	case ICVTWF:
	case ICVTLF:
	case ICVTFL:
		if(!realops(i)) {
			punt(i, SRCOP|DSTOP, optab[i->op]);
			break;
		}
		switch(i->op) {
		case ICVTFW:
			cvtfi(i, 1);
			break;
		case ICVTFL:
			cvtfi(i, 0);
			break;
		default:
			cvtif(i);
		}
		break;
	case IHEADM:
		opwld(i, Oldw, RAX);
		modrm(Olea, OA(List, data), RAX, RAX);
		goto movm;
	case IMOVM:
		opwld(i, Olea, RAX);
	movm:
		opwst(i, Olea, RDI);
		mid(i, Oldw, RCX);
		/* Save RSI, use RAX as source */
		modrr(Oxchg, RAX, RSI);
		genb(Ocld);
		gen2(Orep, Omovsb);
		modrr(Oxchg, RAX, RSI);
		break;
	case IRET:
		rbra(macro[MacRET], Ojmp);
		break;
	case IFRAME:
		if(UXSRC(i->add) != SRC(AIMM)) {
			punt(i, SRCOP|DSTOP, optab[i->op]);
			break;
		}
		/* the type's number is the file's: tinit[] was written and type[] read wherever it said */
		if(i->s.imm < 0 || i->s.imm >= mod->ntype || mod->type[i->s.imm] == nil)
			urk();
		tinit[i->s.imm] = 1;
		framepc(i);
		con64((uvlong)mod->type[i->s.imm], RRTA);
		rbra(macro[MacFRAM], Ocall);
		opwst(i, Ostw, RCX);
		break;
	case ILEA:
		if(UXSRC(i->add) == SRC(AIMM)) {
			gen2(Ojmpb, 8);
			genq(i->s.imm);
			con64(DOT-8, RAX);
		} else {
			opwld(i, Olea, RAX);
		}
		opwst(i, Ostw, RAX);
		break;
	case IHEADW:
	case IHEADL:		/* a big is a word here: the same 8 bytes */
		opwld(i, Oldw, RAX);
		modrm(Oldw, OA(List, data), RAX, RAX);
		opwst(i, Ostw, RAX);
		break;
	case IHEADF:
		opwld(i, Oldw, RAX);
		gen2(0xDB, 0xE3);	/* FNINIT: reset x87 FPU state */
		modrm(Omovf, OA(List, data), RAX, 0);
		opwst(i, Omovf, 3);
		break;
	case IHEADB:
		opwld(i, Oldw, RAX);
		modrm(Oldb, OA(List, data), RAX, RAX);
		opwst(i, Ostb, RAX);
		break;
	case ITAIL:
		opwld(i, Oldw, RAX);
		modrm(Oldw, O(List, tail), RAX, RDI);
		goto movp;
	case IMOVP:
	case IHEADP:
		opwld(i, Oldw, RDI);
		if(i->op == IHEADP)
			modrm(Oldw, OA(List, data), RDI, RDI);
	movp:
		cmpl64(RDI, (uvlong)H);
		gen2(Ojeqb, 0x05);
		rbra(macro[MacCOLR], Ocall);
		opwst(i, Oldw, RAX);
		opwst(i, Ostw, RDI);
		rbra(macro[MacFRP], Ocall);
		break;
	case ILENA: {
		uchar *skip;
		opwld(i, Oldw, RDI);
		con64(0, RAX);
		cmpl64(RDI, (uvlong)H);
		gen2(Ojeqb, 0);
		skip = code - 1;
		modrm(Oldw, O(Array, len), RDI, RAX);	/* a WORD */
		*skip = code - (skip + 1);
		opwst(i, Ostw, RAX);
		break;
	}
	case ILENC: {
		uchar *skip;
		opwld(i, Oldw, RDI);
		con64(0, RAX);
		cmpl64(RDI, (uvlong)H);
		gen2(Ojeqb, 0);
		skip = code - 1;
		modrm32(Oldw, O(String, len), RDI, RAX);
		/*
		 * String.len is int (32-bit): negative means rune string.
		 * Use 32-bit TEST/NEG — a 32-bit load zero-extends to 64 bits,
		 * so a 64-bit CMP would see negative 32-bit values as positive.
		 */
		genb(0x85);		/* TEST EAX, EAX */
		genb(0xC0);
		gen2(Ojgeb, 0x02);	/* JGE +2 (skip NEG) */
		genb(0xF7);		/* NEG EAX */
		genb(0xD8);
		*skip = code - (skip + 1);
		opwst(i, Ostw, RAX);
		break;
	}
	case ILENL: {
		uchar *looptop, *loopend;
		con64(0, RAX);
		opwld(i, Oldw, RDI);
		looptop = code;
		cmpl64(RDI, (uvlong)H);
		gen2(Ojeqb, 0);
		loopend = code-1;
		modrm(Oldw, O(List, tail), RDI, RDI);
		modrr(0x83, RAX, 0);
		genb(1);
		gen2(Ojmpb, looptop - code - 2);
		*loopend = code - loopend - 1;
		opwst(i, Ostw, RAX);
		break;
	}
	case IBEQF:
	case IBNEF:
	case IBLEF:
	case IBLTF:
	case IBGEF:
	case IBGTF:
		if((i->add&ARM) == AXIMM || UXSRC(i->add) == SRC(AIMM)) {
			punt(i, SRCOP|DSTOP|DBRAN|NEWPC|WRTPC, optab[i->op]);
			break;
		}
		cbraf(i, i->op);
		break;
	case IBEQW:
		cbra(i, Ojeql);
		break;
	case IBLEW:
		cbra(i, Ojlel);
		break;
	case IBNEW:
		cbra(i, Ojnel);
		break;
	case IBGTW:
		cbra(i, Ojgtl);
		break;
	case IBLTW:
		cbra(i, Ojltl);
		break;
	case IBGEW:
		cbra(i, Ojgel);
		break;
	case IBEQB:
		cbrab(i, Ojeql);
		break;
	case IBLEB:
		cbrab(i, Ojlsl);
		break;
	case IBNEB:
		cbrab(i, Ojnel);
		break;
	case IBGTB:
		cbrab(i, Ojhil);
		break;
	case IBLTB:
		cbrab(i, Ojbl);
		break;
	case IBGEB:
		cbrab(i, Ojael);
		break;
	case ISUBW:
		arith(i, 0x29, 5);
		break;
	case ISUBB:
		arithb(i, 0x28);
		break;
	case ISUBF:
		if(!realops(i)) {
			punt(i, SRCOP|DSTOP|THREOP, optab[i->op]);
			break;
		}
		arithf(i, Ssubsd);
		break;
	case IADDW:
		arith(i, 0x01, 0);
		break;
	case IADDB:
		arithb(i, 0x00);
		break;
	case IADDF:
		if(!realops(i)) {
			punt(i, SRCOP|DSTOP|THREOP, optab[i->op]);
			break;
		}
		arithf(i, Saddsd);
		break;
	case IORW:
		arith(i, 0x09, 1);
		break;
	case IORB:
		arithb(i, 0x08);
		break;
	case IANDW:
		arith(i, 0x21, 4);
		break;
	case IANDB:
		arithb(i, 0x20);
		break;
	case IXORW:
		arith(i, Oxor, 6);
		break;
	case IXORB:
		arithb(i, 0x30);
		break;
	case ISHLW:
		shift(i, Oldw, Ostw, 0xd3, 4);
		break;
	case ISHLB:
	case ISHRB:
		/*
		 * x86's 8-bit shifts take the count mod 32; Dis takes it mod 64
		 * (xec.c's shlb): 200 << 33 is 0, not 144. Rare enough to give
		 * to the interpreter, as ILSRL is.
		 */
		punt(i, SRCOP|DSTOP|THREOP, optab[i->op]);
		break;
	case ISHRW:
		shift(i, Oldw, Ostw, 0xd3, 7);
		break;
	case IMOVF:
		/* the eight bytes as they are: through the x87, with an FNINIT
		 * each time, it was slow and quieted a signalling NaN */
		opwld(i, Oldw, RAX);
		opwst(i, Ostw, RAX);
		break;
	case INEGF:
		opwld(i, Oldw, RAX);
		genb(REXW);			/* btc rax, 63: the sign flipped, as -x is */
		gen2(0x0f, 0xba);
		genb(0xf8);
		genb(63);
		opwst(i, Ostw, RAX);
		break;
	case IMOVB:
		opwld(i, Oldb, RAX);
		opwst(i, Ostb, RAX);
		break;
	case IMOVW:
	case ICVTLW:
		if(UXSRC(i->add) == SRC(AIMM)) {
			opwst(i, Omov, RAX);
			genw(i->s.imm);
			break;
		}
		opwld(i, Oldw, RAX);
		/*
		 * Only the conversion narrows. movw is W(d) = W(s) in xec.c
		 * and a plain load and store in the arm64 JIT: all 64 bits.
		 * This sign-extended both from 32 (fb64f7767, written with
		 * no amd64 machine to run it on), and a word that was not an
		 * int -- the first CI run on amd64 found one in llmsrv --
		 * came out as the low half of itself: "SEGV: addr=39a9d420".
		 */
		if(i->op == ICVTLW)
			modrr(Omovsxd, RAX, RAX);
		opwst(i, Ostw, RAX);
		break;
	case ICVTWL:
		opwst(i, Olea, RRTMP);
		opwld(i, Oldw, RAX);
		/* Sign extend 32 to 64 then store both halves */
		modrr32(Oldw, RAX, RAX);		/* Zero extend to RAX */
		modrm32(Ostw, 0, RRTMP, RAX);
		genb(Ocdq);
		modrm32(Ostw, 4, RRTMP, RDX);
		break;
	case ICALL:
		if(UXDST(i->add) != DST(AIMM))
			opwst(i, Oldw, RRTA);
		opwld(i, Oldw, RAX);
		con64((uvlong)base+patch[i-mod->prog+1], RRTMP);
		modrm(Ostw, O(Frame, lr), RAX, RRTMP);
		modrm(Ostw, O(Frame, fp), RAX, RRFP);
		modrr(Oldw, RAX, RRFP);
		if(UXDST(i->add) != DST(AIMM)) {
			genb(REXW|REXB);
			gen2(Ojmprm, (3<<6)|(4<<3)|(RRTA&7));
			break;
		}
		/* fall through */
	case IJMP:
		if(RESCHED)
			schedcheck(i);
		rbra(patch[brpc(i)], Ojmp);
		break;
	case IMOVPC:
		/* the pc is the file's: patch[] was read wherever it said */
		if(UXSRC(i->add) != SRC(AIMM) || i->s.imm < 0 || i->s.imm >= mod->nprog)
			urk();
		con64(patch[i->s.imm]+(uvlong)base, RAX);
		opwst(i, Ostw, RAX);
		break;
	case IGOTO:
		opwst(i, Olea, RDI);
		opwld(i, Oldw, RAX);
		/* JMP [RDI + RAX*8] */
		genb(REXW);
		gen2(Ojmprm, (0<<6)|(4<<3)|4);
		genb((3<<6)|(RAX<<3)|RDI);

		/* the table is checked here; tabreloc relocates it */
		if(pass == 0){
			t = modtab(i, -(int)sizeof(WORD), 1, 1, 0);
			if(t == nil)
				urk();
			tabcheck(t, t[-1], 1, 0);
		}
		break;
	case IMULF:
	case IDIVF:
		if(!realops(i)) {
			punt(i, SRCOP|DSTOP|THREOP, optab[i->op]);
			break;
		}
		arithf(i, i->op == IMULF? Smulsd: Sdivsd);
		break;
	case IMODW:
	case IDIVW:
	case IMULW:
		mid(i, Oldw, RAX);
		opwld(i, Oldw, RRTMP);
		if(i->op == IMULW) {
			modrr(0xf7, RRTMP, 4);
		} else {
			genb(REXW);
			genb(Ocqo);
			modrr(0xf7, RRTMP, 7);
			if(i->op == IMODW)
				modrr(Oxchg, RAX, RDX);
		}
		modrr(Omovsxd, RAX, RAX);
		opwst(i, Ostw, RAX);
		break;
	case IMODL:
	case IDIVL:
	case IMULL:
		/*
		 * As the word forms, all 64 bits kept. A zero divisor faults
		 * in idiv and is raised as a zero divide (jitfaultfp), as
		 * divl raises it. A divisor of -1 does not reach idiv: the
		 * most negative big over -1 would fault too, and divl and
		 * modl wrap it instead (the quotient negated, the remainder 0).
		 */
		mid(i, Oldw, RAX);
		opwld(i, Oldw, RRTMP);
		if(i->op == IMULL) {
			modrr(0xf7, RRTMP, 4);
		} else {
			uchar *lnorm, *ldone;

			modrr(0x83, RRTMP, 7);		/* cmp rrtmp, -1 */
			genb(0xff);
			gen2(Ojneb, 0);
			lnorm = code-1;
			if(i->op == IDIVL)
				modrr(0xf7, RAX, 3);	/* neg rax */
			else
				modrr32(0x33, RAX, RAX);	/* xor eax, eax */
			gen2(Ojmpb, 0);
			ldone = code-1;
			*lnorm = code-lnorm-1;
			genb(REXW);
			genb(Ocqo);
			modrr(0xf7, RRTMP, 7);
			if(i->op == IMODL)
				modrr(Oxchg, RAX, RDX);
			*ldone = code-ldone-1;
		}
		opwst(i, Ostw, RAX);
		break;
	case IMODB:
	case IDIVB:
	case IMULB:
		mid(i, Oldb, RAX);
		opwld(i, Oldb, RRTMP);
		if(i->op == IMULB) {
			modrr32(0xf6, RRTMP, 4);
		} else {
			/*
			 * Bytes are unsigned, as OP(divb) and OP(modb) have them:
			 * both zero-extended to 32 bits, then an unsigned divide,
			 * the quotient in EAX and the remainder in EDX. It was
			 * cdq and the 8-bit idiv: that divides AX, whose AH is
			 * whatever RAX held before (an earlier value's bits made
			 * 0 % 1 overflow the quotient, raised as a zero divide),
			 * signed (255/200 was -4), and modb then took EDX, the
			 * sign of EAX, for the remainder, which is in AH.
			 * A zero divisor faults in div and is raised as a zero
			 * divide (jitfaultfp), as the interpreter raises it.
			 */
			genb(0x0f);				/* movzx eax, al */
			modrr32(Omovzxb, RAX, RAX);
			genb(REX|REXR|REXB);			/* movzx r15d, r15b */
			genb(0x0f);
			genb(Omovzxb);
			genb((3<<6)|((RRTMP&7)<<3)|(RRTMP&7));
			modrr32(0x33, RDX, RDX);		/* xor edx, edx */
			modrr32(0xf7, RRTMP, 6);		/* div r15d */
			if(i->op == IMODB)
				modrr32(Oxchg, RAX, RDX);
		}
		opwst(i, Ostb, RAX);
		break;
	case IINDX:
		opwld(i, Oldw, RRTMP);
		cmpl64(RRTMP, (uvlong)H);
		jnebounds(Ojneb, i);
		if(bflag) {
			opwst(i, Oldw, RAX);
			/*
			 * The index is a sign-extended 64-bit word and
			 * Array.len a WORD: one unsigned 64-bit compare
			 * rejects a negative index with an overlarge one,
			 * as OP(indx)'s (ulong)i >= a->len does.
			 */
			modrm(0x3b, O(Array, len), RRTMP, RAX);	/* CMP RAX, len */
			jnebounds(0x72, i);			/* JB: in range */
			modrm(Oldw, O(Array, t), RRTMP, RRTA);
			modrm32(0xf7, O(Type, size), RRTA, 5);
		} else {
			modrm(Oldw, O(Array, t), RRTMP, RAX);
			modrm32(Oldw, O(Type, size), RAX, RAX);
			if(UXDST(i->add) == DST(AIMM)) {
				modrr32(0x69, RAX, 0);
				genw(i->d.imm);
			} else {
				opwst(i, 0xf7, 5);
			}
		}
		modrm(0x03, O(Array, data), RRTMP, RAX);
		r = RRMP;
		if((i->add&ARM) == AXINF)
			r = RRFP;
		modrm(Ostw, i->reg, r, RAX);
		break;
	case IINDB:
		r = 0;
		goto idx;
	case IINDF:
	case IINDL:
		r = 3;
		goto idx;
	case IINDW:
		r = 3;	/* 64-bit on AMD64 */
	idx:
		opwld(i, Oldw, RAX);
		opwst(i, Oldw, RRTMP);
		cmpl64(RAX, (uvlong)H);
		jnebounds(Ojneb, i);
		if(bflag) {
			/* unsigned 64-bit, as for IINDX above */
			modrm(0x3b, O(Array, len), RAX, RRTMP);	/* CMP RRTMP, len */
			jnebounds(0x72, i);			/* JB: in range */
		}
		modrm(Oldw, O(Array, data), RAX, RAX);
		/* LEA (RAX)(RRTMP*scale), RAX */
		genb(REXW|REXX);
		gen2(Olea, (0<<6)|(0<<3)|4);
		genb((r<<6)|((RRTMP&7)<<3)|(RAX&7));
		r = RRMP;
		if((i->add&ARM) == AXINF)
			r = RRFP;
		modrm(Ostw, i->reg, r, RAX);
		break;
	case IINDC:
		/*
		 * s[i]. String.len is an int: negative means a rune
		 * string of -len runes. The index is a sign-extended
		 * 64-bit word and the (zero-extended) length a non-negative
		 * 32-bit one, so one unsigned 64-bit compare rejects a
		 * negative index with an overlarge one, as OP(indc) in
		 * string.c does. The 386 original compared the index with
		 * the length and counted its own bytes for the jumps; the
		 * amd64 port had the operands the other way round and the
		 * REX prefixes put its counts off by one, which is why
		 * bflag was never set: every string index faulted.
		 */
		opwld(i, Oldw, RAX);
		mid(i, Oldw, RDI);
		cmpl64(RAX, (uvlong)H);
		jnefault(Ojneb, i, nilref);
		modrm32(Oldw, O(String, len), RAX, RRTA);	/* MOV R10D, len: zero-extends */
		modrr32(0x85, RRTA, RRTA);			/* TEST R10D, R10D */
		gen2(Ojltb, 0);					/* JL rune string */
		rune = code - 1;
		if(bflag) {
			modrr(0x3b, RRTA, RDI);			/* CMP RDI, R10 */
			jnebounds(0x72, i);			/* JB: in range */
		}
		genb(0x0f);					/* MOVZX EAX, byte [RAX+RDI+data] */
		gen2(Omovzxb, (1<<6)|(0<<3)|4);
		gen2((0<<6)|(RDI<<3)|RAX, O(String, data));
		gen2(Ojmpb, 0);
		done = code - 1;
		*rune = code - (rune + 1);
		modrr32(Oneg, RRTA, 3);				/* NEG R10D: the rune count */
		if(bflag) {
			modrr(0x3b, RRTA, RDI);			/* CMP RDI, R10 */
			jnebounds(0x72, i);			/* JB: in range */
		}
		gen2(Oldw, (1<<6)|(0<<3)|4);			/* MOV EAX, dword [RAX+RDI*4+data]: a Rune is 32 bits; zero-extends */
		gen2((2<<6)|(RDI<<3)|RAX, O(String, data));
		/*
		 * MOVSXD RAX, EAX: a rune is a signed int, and an int is kept
		 * sign-extended in its word, as OP(indc)'s W(d) = Srune[i]
		 * has it. Zero-extended, a negative rune (-77) printed as
		 * itself but compared unequal to -77 (disfuzz).
		 */
		modrr(Omovsxd, RAX, RAX);
		*done = code - (done + 1);
		opwst(i, Ostw, RAX);
		break;
	case ICASE:
		comcase(i, 1);
		break;
	case IMOVL:
		opwld(i, Oldw, RAX);
		opwst(i, Ostw, RAX);
		break;
	case IADDL:
		larith(i, 0x03, 0x13);
		break;
	case ISUBL:
		larith(i, 0x2b, 0x1b);
		break;
	case IORL:
		larith(i, 0x0b, 0x0b);
		break;
	case IANDL:
		larith(i, 0x23, 0x23);
		break;
	case IXORL:
		larith(i, 0x33, 0x33);
		break;
	case IBEQL:
		cbral(i, Ojnel, Ojeql, ANDAND);
		break;
	case IBNEL:
		cbral(i, Ojnel, Ojnel, OROR);
		break;
	case IBLEL:
		cbral(i, Ojltl, Ojbel, EQAND);
		break;
	case IBGTL:
		cbral(i, Ojgtl, Ojal, EQAND);
		break;
	case IBLTL:
		cbral(i, Ojltl, Ojbl, EQAND);
		break;
	case IBGEL:
		cbral(i, Ojgtl, Ojael, EQAND);
		break;
	case ISHLL:
		shll(i);
		break;
	case ISHRL:
		shrl(i);
		break;
	case IRAISE:
		punt(i, SRCOP|WRTPC|NEWPC, optab[i->op]);
		break;
	case IMULX:
	case IDIVX:
	case ICVTXX:
	case IMULX0:
	case IDIVX0:
	case ICVTXX0:
	case IMULX1:
	case IDIVX1:
	case ICVTXX1:
	case ICVTFX:
	case ICVTXF:
	case IEXPW:
	case IEXPL:
	case IEXPF:
		punt(i, SRCOP|DSTOP|THREOP, optab[i->op]);
		break;
	case ISELF:
		punt(i, DSTOP, optab[i->op]);
		break;
	}
}

/*
 * JIT entry preamble
 */
static int
preamble(void)
{
	if(comvec)
		return 1;

	comvec = jitmalloc(128);
	if(comvec == NULL) {
		comvec = nil;
		return 0;
	}
#ifdef __APPLE__
	pthread_jit_write_protect_np(0);
#endif

	code = (uchar*)comvec;

	/* Save callee-saved registers */
#ifdef _WIN32
	/* RSI and RDI are callee-saved on Windows x64 but not System V */
	genb(Opushq+RSI);
	genb(Opushq+RDI);
#endif
	genb(Opushq+RBX);
	genb(REX|REXB); genb(Opushq+(R12-R8));
	genb(REX|REXB); genb(Opushq+(R14-R8));
	genb(REX|REXB); genb(Opushq+(R15-R8));

	/* Load R pointer into RLINK */
	con64((uvlong)&R, RLINK);

	/* Load VM registers */
	modrm(Oldw, O(REG, FP), RLINK, RRFP);
	modrm(Oldw, O(REG, MP), RLINK, RRMP);

	/* Jump to PC */
	modrm(Oldw, O(REG, PC), RLINK, RAX);
	genb(REXW);
	gen2(Ojmprm, (3<<6)|(4<<3)|RAX);

#ifdef __APPLE__
	pthread_jit_write_protect_np(1);
	sys_icache_invalidate(comvec, 128);
#else
	segflush(comvec, 128);
#endif

	if(cflag > 2) {
		int plen = code - (uchar*)comvec;
		print("comvec at %p len=%d:", comvec, plen);
		for(int j = 0; j < plen; j++)
			print(" %02x", ((uchar*)comvec)[j]);
		print("\n");
	}
	return 1;
}

/*
 * Case dispatch macro
 */
static void
maccase(void)
{
	uchar *loop, *def, *lab1;

	/* n = t[0]; t = &t[1] */
	modrm(Oldw, 0, RSI, RDX);
	modrm(Olea, sizeof(WORD), RSI, RSI);

	/* RDI = n*3 (for table indexing) */
	modrr(Oldw, RDX, RDI);
	modrr(0x01, RDI, RDI);		/* ADD RDI, RDI → RDI = n*2 */
	modrr(0x01, RDI, RDX);		/* ADD RDI, RDX → RDI = n*3 (RDX preserved) */

	/* Push default address */
	genb(REXW);
	gen2(Opushrm, (0<<6)|(6<<3)|4);
	genb((3<<6)|(RDI<<3)|RSI);

	loop = code;
	cmpl64(RDX, 0);
	gen2(Ojleb, 0);
	def = code-1;

	/* n2 = n >> 1 */
	modrr(Oldw, RDX, RCX);
	modrr(0xd1, RCX, 5);		/* SHR RCX, 1 */

	/* RDI = n2 * 3 */
	modrr(Oldw, RCX, RDI);
	modrr(0x01, RDI, RDI);		/* ADD RDI, RDI → RDI = n2*2 */
	modrr(0x01, RDI, RCX);		/* ADD RDI, RCX → RDI = n2*3 (RCX preserved) */

	/* Compare: RAX vs t[n2*3] */
	genb(REXW);
	gen2(0x3b, (0<<6)|(RAX<<3)|4);
	genb((3<<6)|(RDI<<3)|RSI);

	gen2(Ojgeb, 0);
	lab1 = code-1;

	/* RAX < t[n2*3]: n = n2 */
	modrr(Oldw, RCX, RDX);
	gen2(Ojmpb, loop-code-2);

	*lab1 = code-lab1-1;

	/* RAX >= t[n2*3]: check upper bound */
	genb(REXW);
	gen2(0x3b, (1<<6)|(RAX<<3)|4);
	gen2((3<<6)|(RDI<<3)|RSI, sizeof(WORD));

	gen2(Ojltb, 0);
	lab1 = code-1;

	/* In range: t = &t[n2*3 + 3], n = n - n2 - 1 */
	genb(REXW);
	gen2(Olea, (1<<6)|(RSI<<3)|4);
	gen2((3<<6)|(RDI<<3)|RSI, 3*sizeof(WORD));
	modrr(0x2b, RCX, RDX);
	modrr(0x83, RDX, 5);
	genb(1);
	gen2(Ojmpb, loop-code-2);

	*lab1 = code-lab1-1;
	/* Found: jump to t[n2*3 + 2] */
	genb(REXW);
	gen2(Oldw, (1<<6)|(RAX<<3)|4);
	gen2((3<<6)|(RDI<<3)|RSI, 2*sizeof(WORD));
	genb(Opopq+RSI);		/* Pop default */
	genb(Opopq+RSI);
	genb(REXW);
	gen2(Ojmprm, (3<<6)|(4<<3)|RAX);

	*def = code-def-1;
	/* Default */
	genb(Opopq+RAX);
	genb(Opopq+RSI);
	genb(REXW);
	gen2(Ojmprm, (3<<6)|(4<<3)|RAX);
}

/*
 * Free pointer macro
 */
static void
macfrp(void)
{
	cmpl64(RAX, (uvlong)H);
	gen2(Ojneb, 0x01);
	genb(Oret);

	modrm32(0x83, O(Heap, ref)-sizeof(Heap), RAX, 7);
	genb(0x01);
	gen2(Ojeqb, 0x04);
	modrm32(Odecrm, O(Heap, ref)-sizeof(Heap), RAX, 1);
	genb(Oret);

	modrm(Ostw, O(REG, FP), RLINK, RRFP);
	modrm(Ostw, O(REG, s), RLINK, RAX);
	/*
	 * macfrp is called from two different stack depths:
	 *   1. JIT instruction code (IMOVP): RSP = 0 mod 16
	 *   2. type destructor (comd) via macret: RSP varies
	 * Either way RSP is not guaranteed 16-aligned at the rdestroy call,
	 * so align dynamically via RBP.  Without this, destroy()->freeFD()->
	 * release()->kproc() can zero a pthread_attr_t with aligned SSE
	 * (movaps) on a misaligned stack and #GP-fault, which Linux reports
	 * as a spurious "dereference of nil".  The Windows path already did
	 * this; the SysV path was missing it.  See INFR-135.
	 */
	genb(Opushq+RBP);
	modrr(Oldw, RSP, RBP);		/* MOV RBP, RSP */
	genb(REXW);
	gen2(0x83, (3<<6)|(4<<3)|RSP);	/* AND RSP, imm8 */
	genb(0xf0);			/* -16 (align to 16) */
#ifdef _WIN32
	gen_subsp(WINSHADOW_MAC);
#endif
	bra((uvlong)rdestroy, Ocall);
	modrr(Oldw, RBP, RSP);		/* MOV RSP, RBP */
	genb(Opopq+RBP);
	modrm(Oldw, O(REG, FP), RLINK, RRFP);
	modrm(Oldw, O(REG, MP), RLINK, RRMP);
	genb(Oret);
}

/*
 * Return macro
 */
static void
macret(void)
{
	Inst i;
	uchar *s;
	static uvlong lpunt, lnomr, lfrmr, linterp;

	s = code;

	lpunt -= 2;
	lnomr -= 2;
	lfrmr -= 2;
	linterp -= 2;

	con64(0, RDI);
	modrm(Oldw, O(Frame, t), RRFP, RAX);
	modrr(Ocmpw, RAX, RDI);
#ifdef _WIN32
	/*
	 * On Windows, macret is >127 bytes so the JEQ rel8 to lpunt
	 * overflows.  Use JNE+JMP rel32 trampoline instead.
	 */
	gen2(Ojneb, 5);		/* JNE +5: skip JMP if t != nil */
	genb(0xE9);		/* JMP rel32 */
	{
		long d = (long)(lpunt - (code - s) - 2);
		genb(d); genb(d>>8); genb(d>>16); genb(d>>24);
	}
#else
	gen2(Ojeqb, lpunt-(code-s));
#endif

	modrm(Oldw, O(Type, destroy), RAX, RAX);
	modrr(Ocmpw, RAX, RDI);
	gen2(Ojeqb, lpunt-(code-s));

	modrm(Ocmpw, O(Frame, fp), RRFP, RDI);
	gen2(Ojeqb, lpunt-(code-s));

	modrm(Ocmpw, O(Frame, mr), RRFP, RDI);
	gen2(Ojeqb, lnomr-(code-s));

	modrm(Oldw, O(REG, M), RLINK, RRTA);
	modrm32(Odecrm, O(Heap, ref)-sizeof(Heap), RRTA, 1);
	gen2(Ojneb, lfrmr-(code-s));
	modrm32(Oincrm, O(Heap, ref)-sizeof(Heap), RRTA, 0);
	gen2(Ojmpb, lpunt-(code-s));

	lfrmr = code - s;
	modrm(Oldw, O(Frame, mr), RRFP, RRTA);
	modrm(Ostw, O(REG, M), RLINK, RRTA);
	modrm(Oldw, O(Modlink, MP), RRTA, RRMP);
	modrm(Ostw, O(REG, MP), RLINK, RRMP);
	modrm32(Ocmpi, O(Modlink, compiled), RRTA, 7);
	genb(0x00);
	gen2(Ojeqb, linterp-(code-s));

	lnomr = code - s;
#ifdef _WIN32
	gen_subsp(8);
#endif
	genb(REXW);
	gen2(Ocallrm, (3<<6)|(2<<3)|RAX);
#ifdef _WIN32
	gen_addsp(8);
#endif
	modrm(Ostw, O(REG, SP), RLINK, RRFP);
	modrm(Oldw, O(Frame, lr), RRFP, RAX);
	/* Check Frame.lr != nil before jumping to it */
	genb(REXW);
	gen2(0x85, (3<<6)|(RAX<<3)|RAX);	/* TEST RAX, RAX */
	gen2(Ojeqb, lpunt-(code-s));		/* JZ lpunt */
	modrm(Oldw, O(Frame, fp), RRFP, RRFP);
	modrm(Ostw, O(REG, FP), RLINK, RRFP);
	genb(REXW);
	gen2(Ojmprm, (3<<6)|(4<<3)|RAX);

	linterp = code - s;
#ifdef _WIN32
	gen_subsp(8);
#endif
	genb(REXW);
	gen2(Ocallrm, (3<<6)|(2<<3)|RAX);
#ifdef _WIN32
	gen_addsp(8);
#endif
	modrm(Ostw, O(REG, SP), RLINK, RRFP);
	modrm(Oldw, O(Frame, lr), RRFP, RAX);
	modrm(Ostw, O(REG, PC), RLINK, RAX);
	modrm(Oldw, O(Frame, fp), RRFP, RRFP);
	modrm(Ostw, O(REG, FP), RLINK, RRFP);
	/* Restore callee-saved and return */
	genb(REX|REXB); genb(Opopq+(R15-R8));
	genb(REX|REXB); genb(Opopq+(R14-R8));
	genb(REX|REXB); genb(Opopq+(R12-R8));
	genb(Opopq+RBX);
#ifdef _WIN32
	genb(Opopq+RDI);
	genb(Opopq+RSI);
#endif
	genb(Oret);

	lpunt = code - s;
	i.add = AXNON;
	punt(&i, TCHECK|NEWPC, optab[IRET]);
}

/*
 * Color pointer macro
 */
static void
maccolr(void)
{
	modrm32(Oincrm, O(Heap, ref)-sizeof(Heap), RDI, 0);
	con64((uvlong)&mutator, RAX);
	modrm32(Oldw, 0, RAX, RAX);
	modrm32(Ocmpw, O(Heap, color)-sizeof(Heap), RDI, RAX);
	gen2(Ojneb, 0x01);
	genb(Oret);
	con64(propagator, RAX);
	modrm32(Ostw, O(Heap, color)-sizeof(Heap), RDI, RAX);
	genb(Opushq+RDI);
	con64((uvlong)&nprop, RDI);
	/*
	 * nprop and mutator are ints: a 64-bit store here zeroed the low
	 * half of whatever global the linker put after nprop.  Built by
	 * clang for macOS that was the collector's sweep pointer, and the
	 * next collection faulted at 0x100000000.
	 */
	modrm32(Ostw, 0, RDI, RAX);
	genb(Opopq+RDI);
	genb(Oret);
}

/*
 * Module call macro
 */
static void
macmcal(void)
{
	uchar *label, *mlnil, *interp;

	cmpl64(RAX, (uvlong)H);
	gen2(Ojeqb, 0);
	mlnil = code - 1;

	/*
	 * Modlink.prog is a pointer and all of it is compared: a built-in
	 * module's is nil. The low half alone was, so a compiled module
	 * whose text was mapped at a multiple of 4GB was taken for a
	 * built-in and its code called from C as a function, which never
	 * came back to rmcall (one launch in a thousand has such a place
	 * among jitmalloc's; the emulator went down a few calls later).
	 */
	modrm(0x83, O(Modlink, prog), RRTA, 7);
	genb(0x00);
	gen2(Ojneb, 0);
	label = code-1;

	*mlnil = code-mlnil-1;
	modrm(Ostw, O(REG, FP), RLINK, RCX);
	modrm(Ostw, O(REG, dt), RLINK, RAX);
	modrm(Ostw, O(REG, M), RLINK, RRTA);			/* R.M = the callee's, as OP(mcall) */
	modrm32(Oincrm, O(Heap, ref)-sizeof(Heap), RRTA, 0);	/* with a reference: rmcall drops it */
#ifdef _WIN32
	gen_subsp(WINSHADOW_MAC);
#endif
	bra((uvlong)rmcall, Ocall);
#ifdef _WIN32
	gen_addsp(WINSHADOW_MAC);
#endif
	modrm(Oldw, O(REG, FP), RLINK, RRFP);
	modrm(Oldw, O(REG, MP), RLINK, RRMP);
	genb(Oret);

	*label = code-label-1;
	modrr(Oldw, RCX, RRFP);
	modrm(Ostw, O(REG, M), RLINK, RRTA);
	modrm32(Oincrm, O(Heap, ref)-sizeof(Heap), RRTA, 0);
	modrm(Oldw, O(Modlink, MP), RRTA, RRMP);
	modrm(Ostw, O(REG, MP), RLINK, RRMP);

	modrm32(Ocmpi, O(Modlink, compiled), RRTA, 7);
	genb(0x00);
	genb(REX|REXB); genb(Opopq+(RRTA&7));
	gen2(Ojeqb, 0);
	interp = code-1;
	genb(REXW);
	gen2(Ojmprm, (3<<6)|(4<<3)|RAX);

	*interp = code-interp-1;
	modrm(Ostw, O(REG, FP), RLINK, RRFP);
	modrm(Ostw, O(REG, PC), RLINK, RAX);
	genb(REX|REXB); genb(Opopq+(R15-R8));
	genb(REX|REXB); genb(Opopq+(R14-R8));
	genb(REX|REXB); genb(Opopq+(R12-R8));
	genb(Opopq+RBX);
#ifdef _WIN32
	genb(Opopq+RDI);
	genb(Opopq+RSI);
#endif
	genb(Oret);
}

/*
 * Frame allocation macro
 */
static void
macfram(void)
{
	uchar *label;

	modrm(Oldw, O(REG, SP), RLINK, RAX);
	modrm32(Oldw, O(Type, size), RRTA, RCX);	/* 32-bit load, zero-extended */
	modrr(0x03, RCX, RAX);				/* 64-bit ADD RAX, RCX */
	modrm(0x3b, O(REG, TS), RLINK, RAX);
	gen2(0x7c, 0x00);
	label = code-1;

	modrm(Ostw, O(REG, s), RLINK, RRTA);
	modrm(Ostw, O(REG, FP), RLINK, RRFP);
#ifdef _WIN32
	gen_subsp(WINSHADOW_MAC);
#endif
	bra((uvlong)extend, Ocall);
#ifdef _WIN32
	gen_addsp(WINSHADOW_MAC);
#endif
	modrm(Oldw, O(REG, FP), RLINK, RRFP);
	modrm(Oldw, O(REG, MP), RLINK, RRMP);
	modrm(Oldw, O(REG, s), RLINK, RCX);
	genb(Oret);

	*label = code-label-1;
	modrm(Oldw, O(REG, SP), RLINK, RCX);
	modrm(Ostw, O(REG, SP), RLINK, RAX);
	modrm(Ostw, O(Frame, t), RCX, RRTA);
	modrm(Omov, O(Frame, mr), RCX, 0);
	genw(0);
	modrm(Oldw, O(Type, initialize), RRTA, RRTA);
	genb(REXW|REXB);
	gen2(Ojmprm, (3<<6)|(4<<3)|(RRTA&7));
	genb(Oret);
}

/*
 * Module frame allocation (when initialize==0)
 */
static void
macmfra(void)
{
	modrm(Ostw, O(REG, FP), RLINK, RRFP);
	modrm(Ostw, O(REG, s), RLINK, RAX);
	modrm(Ostw, O(REG, d), RLINK, RRTA);
#ifdef _WIN32
	gen_subsp(WINSHADOW_MAC);
#endif
	bra((uvlong)rmfram, Ocall);
#ifdef _WIN32
	gen_addsp(WINSHADOW_MAC);
#endif
	modrm(Oldw, O(REG, FP), RLINK, RRFP);
	modrm(Oldw, O(REG, MP), RLINK, RRMP);
	genb(Oret);
}

/*
 * Reschedule check macro
 */
static void
macrelq(void)
{
	modrm(Ostw, O(REG, FP), RLINK, RRFP);
	genb(Opopq+RAX);
	modrm(Ostw, O(REG, PC), RLINK, RAX);
	genb(REX|REXB); genb(Opopq+(R15-R8));
	genb(REX|REXB); genb(Opopq+(R14-R8));
	genb(REX|REXB); genb(Opopq+(R12-R8));
	genb(Opopq+RBX);
#ifdef _WIN32
	genb(Opopq+RDI);
	genb(Opopq+RSI);
#endif
	genb(Oret);
}

/*
 * Generate type destructor
 */
void
comd(Type *t)
{
	int i, j, m, c;

	for(i = 0; i < t->np; i++) {
		c = t->map[i];
		j = i * 8 * (int)sizeof(WORD*);
		for(m = 0x80; m != 0; m >>= 1) {
			if(c & m) {
				modrm(Oldw, j, RRFP, RAX);
				rbra(macro[MacFRP], Ocall);
			}
			j += sizeof(WORD*);
		}
	}
	genb(Oret);
}

/*
 * Generate type initializer
 */
void
comi(Type *t)
{
	int i, j, m, c;

	con64((uvlong)H, RAX);
	for(i = 0; i < t->np; i++) {
		c = t->map[i];
		j = i * 8 * (int)sizeof(WORD*);
		for(m = 0x80; m != 0; m >>= 1) {
			if(c & m)
				modrm(Ostw, j, RCX, RAX);
			j += sizeof(WORD*);
		}
	}
	genb(Oret);
}

static uchar *typecom_tmp = nil;
static ulong typecom_tmp_size = 0;

/*
 * Upper bound on the code comi() + comd() emit for t.
 *
 * Both walk t->map, which holds t->np bytes of pointer bitmap, so at most
 * t->np*8 pointer slots.  Per slot comi() emits one modrm (8 bytes worst
 * case: REX, opcode, modrm, SIB, disp32) and comd() emits one modrm plus
 * one rbra (5 bytes), so 21 bytes across the two; 24 leaves headroom.  The
 * fixed part is a con64 (11) and two RETs.
 *
 * This bound is the only thing standing between a pointer-rich type and a
 * wild write off the end of the measurement buffer, so it is deliberately
 * generous and is checked after the fact below (INFR-421).
 */
#define TYPECOM_FIXED	64
#define TYPECOM_PERPTR	24
#define TYPECOM_SLACK	4096	/* absorbs an under-estimate so the check can fire */

static ulong
typecom_bound(Type *t)
{
	uvlong n;

	if(t->np < 0)
		return 0;
	n = (uvlong)TYPECOM_FIXED + (uvlong)t->np * 8 * TYPECOM_PERPTR;
	if(n > 64*1024*1024)		/* refuse absurd type maps rather than try */
		return 0;
	return (ulong)n;
}

/*
 * Slab allocator for typecom init/destroy code blocks.
 * Each type needs a small (tens-to-hundreds of bytes) block of
 * near-text executable memory. Calling jitmalloc per type consumes
 * one VMA slot each, exhausting the 1024-hint scan after a few
 * hundred types. Instead, grab large slabs and bump-allocate.
 *
 * A block starts with a Typejithdr-byte header holding its size, and the
 * code follows it, where freetypejit() finds the header again (#649).  A
 * freed block goes on a free list and is reused; slabs themselves stay
 * mapped.  The lists live out of line, in malloc'd Typefree nodes, so
 * freeing never writes to code memory, which is read-only-execute on
 * Windows and write-protected under MAP_JIT on Apple.
 *
 * Blocks up to TYPEFREE_SMALL bytes are kept by exact size, which is the
 * common case: a module loaded again compiles the same types to the same
 * sizes.  Larger ones share one list and are reused first-fit.
 */
#define TYPECOM_SLAB_SIZE	(2*1024*1024)	/* 2MB holds thousands of types */
#define Typejithdr	16			/* keeps the code 16-byte aligned */
#define TYPEFREE_SMALL	4096
static uchar *typecom_slab = nil;
static ulong typecom_slab_used = 0;

typedef struct Typefree Typefree;
struct Typefree
{
	uchar*		p;
	ulong		size;
	Typefree*	next;
};
static Typefree *typefree_small[TYPEFREE_SMALL/16+1];
static Typefree *typefree_large;
static Typefree *typefree_nodes;		/* spare nodes */

static uchar*
typefree_take(ulong size)
{
	Typefree *f, **l;
	uchar *p;

	if(size <= TYPEFREE_SMALL)
		l = &typefree_small[size/16];
	else
		for(l = &typefree_large; *l != nil && (*l)->size < size; l = &(*l)->next)
			;
	f = *l;
	if(f == nil)
		return nil;
	*l = f->next;
	p = f->p;
	f->next = typefree_nodes;
	typefree_nodes = f;
	return p;
}

/*
 * Allocate a block of at least n bytes, header included.  Its size is
 * returned in *sizep; the caller writes the header once the block is
 * writable.
 */
static uchar*
typecom_alloc(int n, ulong *sizep)
{
	uchar *p;
	ulong aligned;

	if(n <= 0 || n > TYPECOM_SLAB_SIZE)
		return nil;
	aligned = (n + 15) & ~15;	/* 16-byte align for code */
	p = typefree_take(aligned);
	if(p != nil) {
		*sizep = *(ulong*)p;	/* a large block may be bigger than asked */
		return p;
	}
	if(typecom_slab == nil || typecom_slab_used > TYPECOM_SLAB_SIZE-aligned) {
#ifdef _WIN32
		/* typecom init/destroy snippets are called directly from C
		 * (via t->initialize / t->destroy function pointers), not
		 * through comvec. Use leaf-style unwind info for this slab. */
		next_jitmalloc_kind = JIT_KIND_LEAF;
#endif
		typecom_slab = jitmalloc(TYPECOM_SLAB_SIZE);
#ifdef _WIN32
		next_jitmalloc_kind = JIT_KIND_COMVEC_FRAME;
#endif
		if(typecom_slab == nil)
			return nil;
		/* not under MAP_JIT, whose write protection may be on here;
		 * fresh anonymous memory is zero already */
#ifndef __APPLE__
		memset(typecom_slab, 0, TYPECOM_SLAB_SIZE);
#endif
		typecom_slab_used = 0;
	}
	p = typecom_slab + typecom_slab_used;
	typecom_slab_used += aligned;
	*sizep = aligned;
	return p;
}

#ifdef _WIN32
/* diag/win-heap: every block of type code made, with its type */
typedef struct Typecomd Typecomd;
struct Typecomd
{
	uchar*	base;
	ulong	size;
	Type*	t;
	int	np;
	int	tsize;
	uchar	map[16];
	char	mod[48];
};
static Typecomd typecomd[20000];
static int ntypecomd;

void
typecomdwhere(uvlong a, char *buf, int n)
{
	int i, j, k;
	Typecomd *r;

	snprint(buf, n, "%#llux: in no type code made (%d made)", a, ntypecomd);
	for(i = ntypecomd-1; i >= 0; i--){
		r = &typecomd[i];
		if(a >= (uvlong)r->base && a < (uvlong)r->base + r->size){
			k = snprint(buf, n, "%#llux: type code +%#llux of type %#p size %d np %d, made for %s, map",
				a, a - (uvlong)r->base, r->t, r->tsize, r->np, r->mod);
			for(j = 0; j < r->np && j < (int)sizeof r->map && k < n-4; j++)
				k += snprint(buf+k, n-k, " %.2ux", r->map[j]);
			if(r->t->initialize == nil)
				snprint(buf+k, n-k, " (type freed since)");
			return;
		}
	}
}

/* diag/win-heap: the type code freed lately, to name a block a stale call lands in */
typedef struct Typefreed Typefreed;
struct Typefreed
{
	uchar*	base;
	ulong	size;
	Type*	t;
	int	np;
	int	tsize;
	int	map0;
};
static Typefreed typefreed[512];
static ulong ntypefreed;

void
typefreedwhere(uvlong a, char *buf, int n)
{
	int i;
	Typefreed *r;

	snprint(buf, n, "%#llux: not freed type code (of %lud freed)", a, ntypefreed);
	for(i = 0; i < nelem(typefreed); i++){
		r = &typefreed[i];
		if(r->base != nil && a >= (uvlong)r->base && a < (uvlong)r->base + r->size){
			snprint(buf, n, "%#llux: freed type code, block %#p size %lud, type %#p size %d np %d map0 %#ux (%lud freed)",
				a, r->base, r->size, r->t, r->tsize, r->np, r->map0, ntypefreed);
			return;
		}
	}
}
#endif

/*
 * Release a type's compiled initialize/destroy code to the free list,
 * by the size in the header typecom() put in front of it.  Called from
 * freetypecode() in heap.c when the type goes away.
 */
void
freetypejit(Type *t)
{
	uchar *base;
	ulong size;
	Typefree *f, **l;

	if(t == nil || t->initialize == nil)
		return;
	base = (uchar*)t->initialize - Typejithdr;
	size = *(ulong*)base;
#ifdef _WIN32
	{
		/* diag/win-heap: poison freed type code with int3, never reuse it */
		unsigned long old;
		__declspec(dllimport) int __stdcall VirtualProtect(void*, size_t, unsigned long, unsigned long*);
		Typefreed *r;

		r = &typefreed[ntypefreed++ % nelem(typefreed)];
		r->base = base;
		r->size = size;
		r->t = t;
		r->np = t->np;
		r->tsize = t->size;
		r->map0 = t->np > 0 ? t->map[0] : 0;
		VirtualProtect(base, size, PAGE_READWRITE, &old);
		memset(base + Typejithdr, 0xCC, size - Typejithdr);
		segflush(base, size);
		t->initialize = nil;
		t->destroy = nil;
		return;
	}
#endif
	f = typefree_nodes;
	if(f != nil)
		typefree_nodes = f->next;
	else {
		f = malloc(sizeof(*f));
		if(f == nil)
			return;		/* leak the block rather than fail a free */
	}
	f->p = base;
	f->size = size;
	if(size <= TYPEFREE_SMALL)
		l = &typefree_small[size/16];
	else
		l = &typefree_large;
	f->next = *l;
	*l = f;
	t->initialize = nil;
	t->destroy = nil;
}

/* a type whose code typecom could not make for want of memory: compile fails, the module interpreted */
static int typecomfailed;

void
typecom(Type *t)
{
	int n;
	uchar *tmp, *base;
	ulong need, size;

	if(t == nil || t->initialize != 0)
		return;

	/*
	 * The scratch buffer must hold everything comi() and comd() can emit
	 * for this type.  It used to be a fixed 8KB, which a type with a large
	 * pointer map overruns: /dis/limbo.dis carries one with np=542, needing
	 * ~100KB, and the overrun wrote past the end of the mapping (INFR-421).
	 */
	need = typecom_bound(t);
	if(need == 0)
		{ typecomfailed = 1; return; }
	if(need > typecom_tmp_size) {
		if(typecom_tmp != nil) {
#ifdef __APPLE__
			free(typecom_tmp);
#else
			jitfree(typecom_tmp, typecom_tmp_size);
#endif
			typecom_tmp = nil;
			typecom_tmp_size = 0;
		}
#ifdef __APPLE__
		typecom_tmp = mallocz(need + TYPECOM_SLACK, 0);
		if(typecom_tmp == nil)
			{ typecomfailed = 1; return; }
#else
		typecom_tmp = jitmalloc(need + TYPECOM_SLACK);
		if(typecom_tmp == NULL)
			{ typecomfailed = 1; return; }
#endif
		typecom_tmp_size = need + TYPECOM_SLACK;
	}
	tmp = typecom_tmp;

	code = tmp;
	comi(t);
	n = code - tmp;
	code = tmp;
	comd(t);
	n += code - tmp;

	/*
	 * If this ever trips the bound above is wrong for the current
	 * generators.  The slack means we are still inside the buffer, so fail
	 * loudly here rather than corrupt whatever follows it.
	 */
	if((ulong)n > need) {
		print("typecom: emitted %d > bound %lud for np=%d\n", n, need, t->np);
		urk();
	}

	base = typecom_alloc(n + Typejithdr, &size);
	if(base == nil)
		{ typecomfailed = 1; return; }

#ifdef __APPLE__
	pthread_jit_write_protect_np(0);
#elif defined(_WIN32)
	{
		/* W^X: ensure slab is writable for codegen. segflush() below
		 * flips it back to PAGE_EXECUTE_READ. jitmalloc allocates as
		 * PAGE_READWRITE; this VirtualProtect is a no-op on the first
		 * typecom into a fresh slab and a flip-back on subsequent ones
		 * after the slab has already been segflush'd RX. */
		unsigned long old;
		__declspec(dllimport) int __stdcall VirtualProtect(void*, size_t, unsigned long, unsigned long*);
		VirtualProtect(base, size, PAGE_READWRITE, &old);
	}
#endif

	*(ulong*)base = size;
#ifdef _WIN32
	{
		/* diag/win-heap: which type each block of type code is */
		Typecomd *r;

		if(ntypecomd < nelem(typecomd)){
			r = &typecomd[ntypecomd++];
			r->base = base;
			r->size = size;
			r->t = t;
			r->np = t->np;
			r->tsize = t->size;
			memmove(r->map, t->map, t->np < (int)sizeof r->map ? t->np : (int)sizeof r->map);
			strncpy(r->mod, mod != nil && mod->path != nil ? mod->path : "?", sizeof r->mod - 1);
		}
	}
#endif
	code = base + Typejithdr;
	t->initialize = code;
	comi(t);
	t->destroy = code;
	comd(t);

	if(cflag > 3)
		print("typ= %.16llux %4d i %.16llux d %.16llux asm=%d\n",
			(uvlong)t, t->size, (uvlong)t->initialize, (uvlong)t->destroy, n);

#ifdef __APPLE__
	pthread_jit_write_protect_np(1);
	sys_icache_invalidate(base, size);
#else
	segflush(base, size);
#endif
}

static void
patchex(Module *m, uvlong *p)
{
	Handler *h;
	Except *e;

	if((h = m->htab) == nil)
		return;
	for( ; h->etab != nil; h++) {
		h->pc1 = p[h->pc1];
		h->pc2 = p[h->pc2];
		for(e = h->etab; e->s != nil; e++)
			e->pc = p[e->pc];
		if(e->pc != -1)
			e->pc = p[e->pc];
	}
}

/*
 * Release a compiled module's executable text.  Called from freemod()
 * when the module's last reference goes away (INFR-421).
 */
void
freejitcode(void *p, ulong size)
{
	if(p == nil || size == 0)
		return;
#ifdef _WIN32
	/* jitmalloc() hands back a pointer past an unwind header, and the
	 * registration has to be undone before the memory is released. */
	jitfree(p, size);
#else
	munmap(p, size);
#endif
}

/*
 * Pass 0's scratch: each instruction, then each macro, is generated
 * into it from its start to be measured, so it holds one at a time and
 * its size does not depend on the module's.  The largest one generated
 * is a few hundred bytes (an indc, 126); upstream's is 4096.  It must be
 * near the text segment, so that bra()'s rel32 displacements to C have
 * the length they will have in pass 1; it is made once and kept.
 */
enum {
	COMPILE_TMP = 8192,
};
static uchar *compile_tmp = nil;

/*
 * What a compile holds, given back, and its state as it was before:
 * for every way out of compile() that is not a module compiled.
 */
static void
compclean(void)
{
	free(patch);
	patch = nil;
	free(tinit);
	tinit = nil;
	if(text != nil) {
#ifdef __APPLE__
		pthread_jit_write_protect_np(1);
#endif
		jitfree(text, textsize);
		text = nil;
		textsize = 0;
	}
	base = nil;
	mod = nil;
}

/*
 * For libcompile's error label (emu/port/discall.c): the code generator
 * raises for an instruction it will not compile, and a fault in it is
 * raised too.  compile() has no label of its own, so everything it had
 * allocated stayed allocated: megabytes of the kernel's pool for each
 * load of a module with one such instruction, by any program that
 * could have a file loaded.
 */
void
compileabort(void)
{
	compclean();
}

/*
 * Main compilation entry point
 */

int
compile(Module *m, int size, Modlink *ml)
{
	uvlong v;
	Modl *e;
	Link *l;
	int i, n = 0;
	uchar *s, *tmp = nil;

	if(getenv("INFERNODE_NOJIT") != nil)
		return 0;

	compclean();
	mod = m;
	/*
	 * Cleared: pass 0 encodes base+patch[i+1] before patch[i+1] is
	 * set, and con64's length depends on the value, so a stale entry
	 * that put the sum below 4GB made pass 0 shorter than pass 1, and
	 * the module failed to compile ("phase error").
	 */
	patch = mallocz((size+1)*sizeof(*patch), 1);
	/*
	 * Cleared too: it was not, and a stale byte had typecom make
	 * code for a type no frame instruction names, and fail the
	 * compile when that type's code was more than a slab holds.
	 */
	tinit = mallocz(m->ntype*sizeof(*tinit), 1);
	if(compile_tmp == nil) {
		compile_tmp = jitmalloc(COMPILE_TMP);
		if(compile_tmp == nil)
			goto bad;
	}
	tmp = compile_tmp;
	if(tinit == nil || patch == nil) {
		goto bad;
	}

	if(!preamble())
		goto bad;
	if(comvec == nil)
		goto bad;

	n = 0;
	pass = 0;
	nlit = 0;
	/*
	 * Set base and litpool to tmp during pass 0 so that con64() generates
	 * the same size encodings as pass 1 (both will be near the text segment).
	 */
	base = tmp;
	litpool = (uvlong*)tmp;

	for(i = 0; i < size; i++) {
		code = tmp;
		comp(&m->prog[i]);
		if(code - tmp >= COMPILE_TMP) {
			print("JIT: instruction %d overflowed tmp (%ld >= %d)\n",
				i, (long)(code - tmp), COMPILE_TMP);
			goto bad;
		}
		patch[i] = n;
		n += code - tmp;
	}
	patch[size] = n;	/* sentinel: offset past last instruction */

	for(i = 0; i < nelem(mactab); i++) {
		code = tmp;
		mactab[i].gen();
		if(code - tmp >= COMPILE_TMP) {
			print("JIT: macro %d overflowed tmp (%ld >= %d)\n",
				i, (long)(code - tmp), COMPILE_TMP);
			goto bad;
		}
		macro[mactab[i].idx] = n;
		n += code - tmp;
	}

	n = (n+7)&~7;

	nlit *= sizeof(uvlong);

	text = jitmalloc(n + nlit);
	if(text == NULL) {
		text = nil;
		goto bad;
	}
	textsize = n + nlit;
	base = text;
#ifdef __APPLE__
	pthread_jit_write_protect_np(0);
#endif
	memset(base, 0, n + nlit);

	if(cflag > 3)
		print("dis=%5d %5d amd64=%5d asm=%.16llux lit=%d: %s\n",
			size, (int)(size*sizeof(Inst)), n, (uvlong)base, nlit, m->name);

	pass++;
	nlit = 0;
	litpool = (uvlong*)(base+n);
	code = base;

	{
	for(i = 0; i < size; i++) {
		s = code;
		comp(&m->prog[i]);
		/* name the instruction whose size changed, not the next one */
		if(patch[i] + (code - s) != patch[i+1]) {
			print("amd64 jit phase error: instr %d %D: pass0=%lud bytes pass1=%d\n",
				i, &m->prog[i], patch[i+1] - patch[i], (int)(code - s));
			urk();
		}
		if(cflag > 4) {
			print("[%d] +0x%lux: %D\n", i, patch[i+1], &m->prog[i]);
			das(s, code-s);
		}
	}
	}

	for(i = 0; i < nelem(mactab); i++) {
		s = code;
		mactab[i].gen();
		if(cflag > 3) {
			int j, len = (int)(code - s);
			print("macro[%d] at +0x%lux len=%d:",
				mactab[i].idx, (ulong)(s - base), len);
			for(j = 0; j < len; j++)
				print(" %02x", s[j]);
			print("\n");
		}
	}

#ifdef __APPLE__
	pthread_jit_write_protect_np(1);
	sys_icache_invalidate(base, n + nlit);
#endif

	v = (uvlong)base;
	/*
	 * A module's exported global data -- the ".mp" link, which the
	 * compiler emits with pc -1 and load.c admits as a sentinel -- is
	 * not code and has no entry in patch[]: relocating it read
	 * patch[-1], the pool word before the array, and gave the link
	 * base + whatever that was. It is left as loaded, exactly as the
	 * interpreter sees it; nothing ever jumps to it.
	 */
	/*
	 * Every type's code first, before a link is changed: typecom
	 * refused memory leaves the module interpreted and whole. It
	 * raised "out of memory" from in here, and lockedcompile's lock
	 * was never let go: every module load after it waited, each
	 * holding its VM (the native chaos build; a VM stopped for good).
	 */
	typecomfailed = 0;
	for(l = m->ext; l->name; l++)
		typecom(l->frame);
	if(ml != nil)
		for(i = 0; i < ml->nlinks; i++)
			typecom(ml->links[i].frame);
	for(i = 0; i < m->ntype; i++)
		if(tinit[i] != 0)
			typecom(m->type[i]);
	if(typecomfailed)
		goto bad;

	/*
	 * Nothing from here on fails or raises, and only from here on is
	 * the module changed: its tables, links, handlers and entry.
	 */
	tabreloc();

	for(l = m->ext; l->name; l++) {
		if(l->u.pc-m->prog != -1)
			l->u.pc = (Inst*)(v+patch[l->u.pc-m->prog]);
		typecom(l->frame);
	}
	if(ml != nil) {
		e = &ml->links[0];
		for(i = 0; i < ml->nlinks; i++) {
			if(e->u.pc-m->prog != -1)
				e->u.pc = (Inst*)(v+patch[e->u.pc-m->prog]);
			typecom(e->frame);
			e++;
		}
	}
	for(i = 0; i < m->ntype; i++) {
		if(tinit[i] != 0)
			typecom(m->type[i]);
	}



	patchex(m, patch);
	m->entry = (Inst*)(v+patch[mod->entry-mod->prog]);
	free(m->prog);
	m->prog = (Inst*)text;
	m->jitsize = textsize;
	m->compiled = 1;
	/* diag/win-heap: keep the Dis pc to code table */
	free(m->pctab);
	m->pctab = malloc((size+1)*sizeof(*m->pctab));
	if(m->pctab != nil)
		for(i = 0; i <= size; i++)
			m->pctab[i] = patch[i];

#ifndef __APPLE__
	segflush(text, textsize);
#endif

	text = nil;	/* the module's now */
	compclean();
	return 1;
bad:
	/*
	 * The module goes on as it was, interpreted: the code made for
	 * its types calls into the text given back below.
	 */
	for(i = 0; i < m->ntype; i++)
		freetypejit(m->type[i]);
	compclean();
	return 0;
}
