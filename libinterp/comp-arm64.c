/*
 * ARM64 (AArch64) JIT compiler for Dis Virtual Machine — Apple Silicon
 *
 * Clean rewrite following the Inferno JIT architecture (comp-arm.c)
 * adapted for 64-bit ARM64 with hardware FP and divide.
 */

#include "lib9.h"
#include "isa.h"
#include "interp.h"
#include "raise.h"

/*
 * INFERNO_NATIVE: built into a bare-metal kernel (os/), which has no
 * mmap and needs none. See the allocation sites below.
 */
#ifdef INFERNO_NATIVE
extern void	cacheiflush(void*, ulong);
#else
#include <sys/mman.h>
#include <unistd.h>
#endif

/*
 * Apple's per-thread W^X JIT controls (pthread_jit_write_protect_np and
 * the MAP_JIT mapping) exist on macOS but are unavailable on iOS, where
 * stock apps get no executable JIT mapping at all (W^X). InferNode on
 * iOS is interpreter-only (-c0; see docs/IOS.md), so the codegen below
 * is compiled but never invoked. APPLE_JIT gates the macOS-only W^X
 * dance; iOS (and every non-Apple target) falls to the generic mmap
 * path so the file still builds. Inert off iOS: there APPLE_JIT ==
 * __APPLE__ exactly as before.
 */
#if defined(__APPLE__) && !defined(IOS_ARM64)
#define APPLE_JIT 1
#endif

#ifdef APPLE_JIT
#include <pthread.h>
#include <libkern/OSCacheControl.h>
#endif

#define	RESCHED	1	/* check for interpreter reschedule */

enum
{
	/* ARM64 register assignments for JIT */
	RA0	= 0,	/* X0: scratch / arg0 / return value */
	RA1	= 1,	/* X1: scratch / arg1 */
	RA2	= 2,	/* X2: scratch / arg2 */
	RA3	= 3,	/* X3: scratch / arg3 */
	RTA	= 4,	/* X4: temp address */
	RCON	= 5,	/* X5: constant builder */

	RREG	= 20,	/* X20: &R (callee-saved) */
	RFP	= 21,	/* X21: cached R.FP (callee-saved) */
	RMP	= 22,	/* X22: cached R.MP (callee-saved) */

	XZR	= 31,	/* zero register / SP encoding */

	/* FP scratch registers */
	FA0	= 0,	/* D0 */
	FA1	= 1,	/* D1 */
	FA2	= 2,	/* D2 */

	/* Condition codes */
	EQ	= 0,
	NE	= 1,
	CS	= 2,
	CC	= 3,
	MI	= 4,
	PL	= 5,
	VS	= 6,
	VC	= 7,
	HI	= 8,
	LS	= 9,
	GE	= 10,
	LT	= 11,
	GT	= 12,
	LE	= 13,
	AL	= 14,

	HS	= CS,
	LO	= CC,

	/* Memory operation types */
	Lea	= 100,
	Ldw,		/* load 64-bit word */
	Stw,		/* store 64-bit word */
	Ldb,		/* load byte */
	Stb,		/* store byte */
	Ldw32,		/* load 32-bit word (zero-extend) */
	Stw32,		/* store 32-bit word */
	Ldw32s,		/* load 32-bit word (sign-extend to 64-bit) */
	Ldh,		/* load halfword */
	Sth,		/* store halfword */

	/* Punt flags */
	SRCOP	= (1<<0),
	DSTOP	= (1<<1),
	WRTPC	= (1<<2),
	TCHECK	= (1<<3),
	NEWPC	= (1<<4),
	MODCHK	= (1<<7),	/* the op may have made R.M an interpreted module (IMCALL) */
	DBRAN	= (1<<5),
	THREOP	= (1<<6),

	/* Macro indices */
	MacFRP	= 0,
	MacRET,
	MacCASE,
	MacCOLR,
	MacMCAL,
	MacFRAM,
	MacMFRA,
	MacRELQ,
	MacBNDS,
	MacZDIV,
	MacNIL,
	NMACRO
};

/*
 * ARM64 instruction encoding macros.
 * All instructions are 32-bit words emitted via *code++.
 */

/* Data Processing — Immediate (64-bit, sf=1) */
#define ADD_IMM(Rd, Rn, imm12) \
	*code++ = (0x91000000 | ((imm12)<<10) | ((Rn)<<5) | (Rd))
#define SUB_IMM(Rd, Rn, imm12) \
	*code++ = (0xD1000000 | ((imm12)<<10) | ((Rn)<<5) | (Rd))
#define ADDS_IMM(Rd, Rn, imm12) \
	*code++ = (0xB1000000 | ((imm12)<<10) | ((Rn)<<5) | (Rd))
#define SUBS_IMM(Rd, Rn, imm12) \
	*code++ = (0xF1000000 | ((imm12)<<10) | ((Rn)<<5) | (Rd))

/* Data Processing — Immediate (32-bit, sf=0) */
#define SUBS_IMM32(Rd, Rn, imm12) \
	*code++ = (0x71000000 | ((imm12)<<10) | ((Rn)<<5) | (Rd))

/* Data Processing — Register (64-bit, sf=1) */
#define ADD_REG(Rd, Rn, Rm) \
	*code++ = (0x8B000000 | ((Rm)<<16) | ((Rn)<<5) | (Rd))
#define SUB_REG(Rd, Rn, Rm) \
	*code++ = (0xCB000000 | ((Rm)<<16) | ((Rn)<<5) | (Rd))
#define SUBS_REG(Rd, Rn, Rm) \
	*code++ = (0xEB000000 | ((Rm)<<16) | ((Rn)<<5) | (Rd))
#define AND_REG(Rd, Rn, Rm) \
	*code++ = (0x8A000000 | ((Rm)<<16) | ((Rn)<<5) | (Rd))
#define ORR_REG(Rd, Rn, Rm) \
	*code++ = (0xAA000000 | ((Rm)<<16) | ((Rn)<<5) | (Rd))
#define EOR_REG(Rd, Rn, Rm) \
	*code++ = (0xCA000000 | ((Rm)<<16) | ((Rn)<<5) | (Rd))
#define MOV_REG(Rd, Rm) \
	ORR_REG(Rd, XZR, Rm)
#define NEG_REG(Rd, Rm) \
	SUB_REG(Rd, XZR, Rm)

/* Compare — aliases */
#define CMP_REG(Rn, Rm)	SUBS_REG(XZR, Rn, Rm)
#define CMP_IMM(Rn, imm12)	SUBS_IMM(XZR, Rn, imm12)
#define CMN_IMM(Rn, imm12)	ADDS_IMM(XZR, Rn, imm12)
#define CMP_IMM32(Rn, imm12)	SUBS_IMM32(XZR, Rn, imm12)

/* Shift — 2-source (64-bit) */
#define LSLV_REG(Rd, Rn, Rm) \
	*code++ = (0x9AC02000 | ((Rm)<<16) | ((Rn)<<5) | (Rd))
#define LSRV_REG(Rd, Rn, Rm) \
	*code++ = (0x9AC02400 | ((Rm)<<16) | ((Rn)<<5) | (Rd))
#define ASRV_REG(Rd, Rn, Rm) \
	*code++ = (0x9AC02800 | ((Rm)<<16) | ((Rn)<<5) | (Rd))

/* Multiply / Divide (64-bit) */
#define MUL_REG(Rd, Rn, Rm) \
	*code++ = (0x9B007C00 | ((Rm)<<16) | ((Rn)<<5) | (Rd))
#define SDIV_REG(Rd, Rn, Rm) \
	*code++ = (0x9AC00C00 | ((Rm)<<16) | ((Rn)<<5) | (Rd))
#define MSUB_REG(Rd, Rn, Rm, Ra) \
	*code++ = (0x9B008000 | ((Rm)<<16) | ((Ra)<<10) | ((Rn)<<5) | (Rd))

/* Move Wide (64-bit, sf=1) */
#define MOVZ(Rd, imm16, hw) \
	*code++ = (0xD2800000 | ((hw)<<21) | ((imm16)<<5) | (Rd))
#define MOVK(Rd, imm16, hw) \
	*code++ = (0xF2800000 | ((hw)<<21) | ((imm16)<<5) | (Rd))

/* Sign extend word (SBFM Xd, Xn, #0, #31) */
#define SXTW(Rd, Rn) \
	*code++ = (0x93407C00 | ((Rn)<<5) | (Rd))

/* Load / Store — Unsigned Offset */
#define LDR_UOFF(Rt, Rn, scaled) \
	*code++ = (0xF9400000 | ((scaled)<<10) | ((Rn)<<5) | (Rt))
#define STR_UOFF(Rt, Rn, scaled) \
	*code++ = (0xF9000000 | ((scaled)<<10) | ((Rn)<<5) | (Rt))
#define LDR32_UOFF(Rt, Rn, scaled) \
	*code++ = (0xB9400000 | ((scaled)<<10) | ((Rn)<<5) | (Rt))
#define STR32_UOFF(Rt, Rn, scaled) \
	*code++ = (0xB9000000 | ((scaled)<<10) | ((Rn)<<5) | (Rt))
#define LDRB_UOFF(Rt, Rn, off) \
	*code++ = (0x39400000 | ((off)<<10) | ((Rn)<<5) | (Rt))
#define STRB_UOFF(Rt, Rn, off) \
	*code++ = (0x39000000 | ((off)<<10) | ((Rn)<<5) | (Rt))
#define LDRH_UOFF(Rt, Rn, scaled) \
	*code++ = (0x79400000 | ((scaled)<<10) | ((Rn)<<5) | (Rt))

/* Load / Store — Unscaled Immediate (signed 9-bit offset) */
#define LDUR(Rt, Rn, simm9) \
	*code++ = (0xF8400000 | (((simm9)&0x1FF)<<12) | ((Rn)<<5) | (Rt))
#define STUR(Rt, Rn, simm9) \
	*code++ = (0xF8000000 | (((simm9)&0x1FF)<<12) | ((Rn)<<5) | (Rt))
#define LDUR32(Rt, Rn, simm9) \
	*code++ = (0xB8400000 | (((simm9)&0x1FF)<<12) | ((Rn)<<5) | (Rt))
#define STUR32(Rt, Rn, simm9) \
	*code++ = (0xB8000000 | (((simm9)&0x1FF)<<12) | ((Rn)<<5) | (Rt))
/* Sign-extending 32-bit load (LDRSW): loads int32 and sign-extends to int64 */
#define LDRSW_UOFF(Rt, Rn, scaled) \
	*code++ = (0xB9800000 | ((scaled)<<10) | ((Rn)<<5) | (Rt))
#define LDURSW(Rt, Rn, simm9) \
	*code++ = (0xB8800000 | (((simm9)&0x1FF)<<12) | ((Rn)<<5) | (Rt))
#define LDURB(Rt, Rn, simm9) \
	*code++ = (0x38400000 | (((simm9)&0x1FF)<<12) | ((Rn)<<5) | (Rt))
#define STURB(Rt, Rn, simm9) \
	*code++ = (0x38000000 | (((simm9)&0x1FF)<<12) | ((Rn)<<5) | (Rt))
#define LDURH(Rt, Rn, simm9) \
	*code++ = (0x78400000 | (((simm9)&0x1FF)<<12) | ((Rn)<<5) | (Rt))

/* Load / Store Pair — Signed Offset (64-bit, scaled by 8) */
#define LDP(Rt1, Rt2, Rn, simm7) \
	*code++ = (0xA9400000 | (((simm7)&0x7F)<<15) | ((Rt2)<<10) | ((Rn)<<5) | (Rt1))
#define STP(Rt1, Rt2, Rn, simm7) \
	*code++ = (0xA9000000 | (((simm7)&0x7F)<<15) | ((Rt2)<<10) | ((Rn)<<5) | (Rt1))

/* FP Load / Store — Unsigned Offset (double, scaled by 8) */
#define FLDR_UOFF(Ft, Rn, scaled) \
	*code++ = (0xFD400000 | ((scaled)<<10) | ((Rn)<<5) | (Ft))
#define FSTR_UOFF(Ft, Rn, scaled) \
	*code++ = (0xFD000000 | ((scaled)<<10) | ((Rn)<<5) | (Ft))

/* FP Load / Store — Unscaled (double) */
#define FLDUR(Ft, Rn, simm9) \
	*code++ = (0xFC400000 | (((simm9)&0x1FF)<<12) | ((Rn)<<5) | (Ft))
#define FSTUR(Ft, Rn, simm9) \
	*code++ = (0xFC000000 | (((simm9)&0x1FF)<<12) | ((Rn)<<5) | (Ft))

/* FP Arithmetic (double) */
#define FADD_D(Fd, Fn, Fm)	*code++ = (0x1E602800 | ((Fm)<<16) | ((Fn)<<5) | (Fd))
#define FSUB_D(Fd, Fn, Fm)	*code++ = (0x1E603800 | ((Fm)<<16) | ((Fn)<<5) | (Fd))
#define FMUL_D(Fd, Fn, Fm)	*code++ = (0x1E600800 | ((Fm)<<16) | ((Fn)<<5) | (Fd))
#define FDIV_D(Fd, Fn, Fm)	*code++ = (0x1E601800 | ((Fm)<<16) | ((Fn)<<5) | (Fd))
#define FNEG_D(Fd, Fn)		*code++ = (0x1E614000 | ((Fn)<<5) | (Fd))
#define FCMP_D(Fn, Fm)		*code++ = (0x1E602000 | ((Fm)<<16) | ((Fn)<<5))

/* FP <-> Int Conversion */
#define SCVTF_DX(Fd, Rn)	*code++ = (0x9E620000 | ((Rn)<<5) | (Fd))  /* int64->double */
#define FCVTZS_XD(Rd, Fn)	*code++ = (0x9E780000 | ((Fn)<<5) | (Rd))  /* double->int64 */
#define FMOV_D_X(Fd, Rn)	*code++ = (0x9E670000 | ((Rn)<<5) | (Fd)) /* FMOV Dd, Xn */
#define FCMP_D_ZERO(Fn)	*code++ = (0x1E602008 | ((Fn)<<5))          /* FCMP Dn, #0.0 */

/* Branch */
#define B_IMM(imm26)		*code++ = (0x14000000 | ((imm26) & 0x3FFFFFF))
#define BL_IMM(imm26)		*code++ = (0x94000000 | ((imm26) & 0x3FFFFFF))
#define BR_REG(Rn)		*code++ = (0xD61F0000 | ((Rn)<<5))
#define BLR_REG(Rn)		*code++ = (0xD63F0000 | ((Rn)<<5))
#define RET_X30()		*code++ = 0xD65F03C0
#define NOP_INSN()		*code++ = 0xD503201F	/* HINT 0 */

/* Conditional Branch */
#define BCOND(cond, imm19) \
	*code++ = (0x54000000 | (((imm19) & 0x7FFFF)<<5) | (cond))
#define CBZ_X(Rt, imm19) \
	*code++ = (0xB4000000 | (((imm19) & 0x7FFFF)<<5) | (Rt))
#define CBNZ_X(Rt, imm19) \
	*code++ = (0xB5000000 | (((imm19) & 0x7FFFF)<<5) | (Rt))

/* Patch helpers */
#define RELPC(pc)		((ulong)(base + (pc)))
#define IA(s, o)		(base + s[o])

#define PATCH_BCOND(ptr)	do { \
	long _off = (long)((code) - (ptr)); \
	*(ptr) = (*(ptr) & ~(0x7FFFF << 5)) | (((_off) & 0x7FFFF) << 5); \
} while(0)

#define PATCH_B(ptr)		do { \
	long _off = (long)((code) - (ptr)); \
	*(ptr) = (*(ptr) & ~0x3FFFFFF) | ((_off) & 0x3FFFFFF); \
} while(0)

/*
 * Static globals
 */
static	u32int*	code;
static	u32int*	base;
static	ulong	codesize;	/* bytes at base, until the module has them */
static	u32int*	comptmp;	/* pass 0's scratch */
static	ulong*	patch;
static	int	incompile;	/* #635 tripwire: compile() is not reentrant */
static	int	toofar;		/* a conditional branch out of its 19 bits: compile fails, the module interpreted */

void
compiledone(void)
{
	incompile = 0;
}
static	ulong	codeoff;
static	int	pass;
static	Module*	mod;
static	uchar*	tinit;
static	ulong*	litpool;
static	ulong*	litlimit;	/* end of literal pool (bounds check) */
static	int	nlit;
static	ulong	macro[NMACRO];
	void	(*comvec)(void);
static	void	macfrp(void);
static	void	macret(void);
static	void	maccase(void);
static	void	maccolr(void);
static	void	macmcal(void);
static	void	macfram(void);
static	void	macmfra(void);
static	void	macrelq(void);
static	void	macbounds(void);
static	void	maczdiv(void);
static	void	macnil(void);
static	void	movmem(Inst*);
static	void	mid(Inst*, int, int);
static	void	mem(int, long, int, int);

/*
 * X20 = &R. On the native kernel R is the running VM's, found through
 * the core's Mach (x28, offset 0: include/interp.h), so it is loaded
 * from there, which a process moved to another core still gets right.
 * Hosted, R is a global and its address a constant.
 */
#ifdef VMREGPERMACH
#define	LOADRREG()	mem(Ldw, 0, 28, RREG)
#else
#define	LOADRREG()	con((uvlong)&R, RREG)
#endif
static	void	memfl(int, long, int, int);
static	void	faultif(int, int);
static	void	bradis(int);
static	void	bramac(int);
static	void	blmac(int);
extern	void	das(u32int*, int);

#define T(r)	*((void**)(R.r))

static struct
{
	int	idx;
	void	(*gen)(void);
	char*	name;
} mactab[] =
{
	{ MacFRP,	macfrp,		"FRP" },
	{ MacRET,	macret,		"RET" },
	{ MacCASE,	maccase,	"CASE" },
	{ MacCOLR,	maccolr,	"COLR" },
	{ MacMCAL,	macmcal,	"MCAL" },
	{ MacFRAM,	macfram,	"FRAM" },
	{ MacMFRA,	macmfra,	"MFRA" },
	{ MacRELQ,	macrelq,	"RELQ" },
	{ MacBNDS,	macbounds,	"BNDS" },
	{ MacZDIV,	maczdiv,	"ZDIV" },
	{ MacNIL,	macnil,		"NIL" },
};

/*
 * C helper functions called from JIT code via punt/macros.
 */
static void
rdestroy(void)
{
	destroy(R.s);
}

static void
rmcall(void)
{
	Frame *f;
	Prog *p;
	Inst *lr;

	if((void*)R.dt == H)
		error(exModule);

	f = (Frame*)R.FP;
	if(f == H)
		error(exModule);

	f->mr = nil;
	/*
	 * R.PC before the caller's every handler, while the builtin runs:
	 * an exception it raises (exBounds from utfbytes, out of memory,
	 * an interrupted call) is then matched not with this frame, the
	 * builtin's, but through its lr with the caller's pc and frame, as
	 * the interpreter's mcall has it. R.PC was whatever was last
	 * punted: inside the caller's handler block, the handler was taken
	 * with this frame for the caller's, its locals' zeroing and the
	 * exception written into the builtin's frame, and the caller went
	 * on in it (destroy of nil; a nil R.FP in compiled code: tests
	 * jit_builtinexc_test.b, tools/sysfuzz -P, the native chaos build).
	 */
	R.PC = (Inst*)R.M->prog;
	((void(*)(Frame*))R.dt)(f);
	lr = f->lr;
	R.SP = (uchar*)f;
	R.FP = f->fp;
	if(f->t == nil)
		unextend(f);
	else
		freeptrs(f, f->t);
	R.PC = lr;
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

	if(R.d == H)
		error(exModule);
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

static void
urk(char *s)
{
	USED(s);
	error(exCompile);
}

/*
 * The instruction a branch goes to, as an index into patch[].  load.c
 * makes a destination an address, and checks it, only where it is an
 * immediate: any other mode is whatever the file's operand bytes
 * were, which was subtracted from the module's start and patch[] read
 * there.  limbo writes no such branch.
 */
static int
brpc(Inst *i)
{
	uvlong o;

	if(UXDST(i->add) != DST(AIMM))
		urk("branch destination");
	o = (uvlong)((uchar*)i->d.ins - (uchar*)mod->prog);
	if(o % sizeof(Inst) != 0 || o/sizeof(Inst) >= (uvlong)mod->nprog)
		urk("branch destination");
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
		urk("table");
	for(e = t + n*width; t < e; t += width)
		if(t[pcoff] < 0 || t[pcoff] >= mod->nprog)
			urk("table pc");
}

static void
relocpc(WORD *w)
{
	if(*w >= 0 && *w < mod->nprog)
		*w = RELPC(patch[*w]);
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
 * made) left the module to be interpreted with addresses where its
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

static void
bounds(void)
{
	error(exBounds);
}

static void
zdiv(void)
{
	error(exZdiv);
}

static void
nilref(void)
{
	error(exNilref);
}

/*
 * con — load a 64-bit constant into register rd.
 * Always emits exactly 4 instructions for phase consistency.
 */
/*
 * The double just below .5 (0.49999999999999994): f + RHALF truncated
 * rounds half away from zero exactly, as xec.c's cvtfw and cvtfl do; with
 * .5 an odd integer from 2^52 to 2^53 came out one too high. Not an FMOV
 * immediate, so it goes through a general register.
 */
#define RHALFBITS	0x3FDFFFFFFFFFFFFFULL

static void
con(uvlong val, int rd)
{
	MOVZ(rd, (val >>  0) & 0xFFFF, 0);
	MOVK(rd, (val >> 16) & 0xFFFF, 1);
	MOVK(rd, (val >> 32) & 0xFFFF, 2);
	MOVK(rd, (val >> 48) & 0xFFFF, 3);
}

/*
 * faultif — call fault macro macidx if cond holds.
 *
 * Always two slots, the same in both passes:
 *
 *     B.<inv_cond> +2     ; no fault: skip the call
 *     BL           macro  ; 26-bit imm = ±128MB, reaches the macros
 *
 * It is a call, not a branch, so the macro has the link: a PC inside
 * the faulting Dis instruction, which it stores as R.PC for handler().
 * This was a B.cond straight to the macro (bcondbra, INFR-22 for its
 * reach); the macro then raised the error with R.PC still naming the
 * last call, so handler() looked in the wrong place, and a {...}
 * exception block around an out-of-range index did not catch it.
 */
static void
faultif(int cond, int macidx)
{
	long off;

	BCOND(cond ^ 1, 2);
	if(pass == 0) {
		BL_IMM(0);
		return;
	}
	off = ((long)(IA(macro, macidx)) - (long)(code + codeoff)) >> 2;
	if(off > 0x1FFFFFF || off < -0x2000000) {
		print("faultif overflow: off=%ld macidx=%d\n", off, macidx);
		urk("faultif: branch too far");
	}
	BL_IMM(off);
}

/*
 * bradis — emit unconditional B to a Dis PC.
 */
static void
bradis(int dispc)
{
	long off;

	if(pass == 0) {
		B_IMM(0);
		return;
	}
	off = ((long)(IA(patch, dispc)) - (long)(code + codeoff)) >> 2;
	if(off > 0x1FFFFFF || off < -0x2000000) {
		print("bradis overflow: off=%ld base=%p code=%p codeoff=%lud dispc=%d\n",
			off, base, code, codeoff, dispc);
		urk("bradis: branch too far");
	}
	B_IMM(off);
}

/*
 * bramac — emit unconditional B to a macro.
 */
static void
bramac(int macidx)
{
	long off;

	if(pass == 0) {
		B_IMM(0);
		return;
	}
	off = ((long)(IA(macro, macidx)) - (long)(code + codeoff)) >> 2;
	if(off > 0x1FFFFFF || off < -0x2000000) {
		print("bramac overflow: off=%ld base=%p code=%p codeoff=%lud macidx=%d\n",
			off, base, code, codeoff, macidx);
		urk("bramac: branch too far");
	}
	B_IMM(off);
}

/*
 * blmac — emit BL (branch with link) to a macro.
 */
static void
blmac(int macidx)
{
	long off;

	if(pass == 0) {
		BL_IMM(0);
		return;
	}
	off = ((long)(IA(macro, macidx)) - (long)(code + codeoff)) >> 2;
	if(off > 0x1FFFFFF || off < -0x2000000) {
		print("blmac overflow: off=%ld base=%p code=%p codeoff=%lud macidx=%d\n",
			off, base, code, codeoff, macidx);
		urk("blmac: branch too far");
	}
	BL_IMM(off);
}

/*
 * mem — load or store at base register + byte offset.
 */
static void
mem(int inst, long off, int rbase, int r)
{
	if(inst == Lea) {
		if(off == 0)
			MOV_REG(r, rbase);
		else if(off > 0 && off < 4096)
			ADD_IMM(r, rbase, off);
		else if(off < 0 && -off < 4096)
			SUB_IMM(r, rbase, -off);
		else {
			con((uvlong)(ulong)off, RCON);
			ADD_REG(r, rbase, RCON);
		}
		return;
	}

	switch(inst) {
	case Ldw:
		if(off >= 0 && (off & 7) == 0 && (off >> 3) < 4096)
			LDR_UOFF(r, rbase, off >> 3);
		else if(off >= -256 && off <= 255)
			LDUR(r, rbase, off);
		else {
			con((uvlong)(ulong)off, RCON);
			ADD_REG(RCON, rbase, RCON);
			LDR_UOFF(r, RCON, 0);
		}
		break;
	case Stw:
		if(off >= 0 && (off & 7) == 0 && (off >> 3) < 4096)
			STR_UOFF(r, rbase, off >> 3);
		else if(off >= -256 && off <= 255)
			STUR(r, rbase, off);
		else {
			con((uvlong)(ulong)off, RCON);
			ADD_REG(RCON, rbase, RCON);
			STR_UOFF(r, RCON, 0);
		}
		break;
	case Ldb:
		if(off >= 0 && off < 4096)
			LDRB_UOFF(r, rbase, off);
		else if(off >= -256 && off <= 255)
			LDURB(r, rbase, off);
		else {
			con((uvlong)(ulong)off, RCON);
			ADD_REG(RCON, rbase, RCON);
			LDRB_UOFF(r, RCON, 0);
		}
		break;
	case Stb:
		if(off >= 0 && off < 4096)
			STRB_UOFF(r, rbase, off);
		else if(off >= -256 && off <= 255)
			STURB(r, rbase, off);
		else {
			con((uvlong)(ulong)off, RCON);
			ADD_REG(RCON, rbase, RCON);
			STRB_UOFF(r, RCON, 0);
		}
		break;
	case Ldw32:
		if(off >= 0 && (off & 3) == 0 && (off >> 2) < 4096)
			LDR32_UOFF(r, rbase, off >> 2);
		else if(off >= -256 && off <= 255)
			LDUR32(r, rbase, off);
		else {
			con((uvlong)(ulong)off, RCON);
			ADD_REG(RCON, rbase, RCON);
			LDR32_UOFF(r, RCON, 0);
		}
		break;
	case Ldw32s:	/* sign-extending 32-bit load (LDRSW) */
		if(off >= 0 && (off & 3) == 0 && (off >> 2) < 4096)
			LDRSW_UOFF(r, rbase, off >> 2);
		else if(off >= -256 && off <= 255)
			LDURSW(r, rbase, off);
		else {
			con((uvlong)(ulong)off, RCON);
			ADD_REG(RCON, rbase, RCON);
			LDRSW_UOFF(r, RCON, 0);
		}
		break;
	case Stw32:
		if(off >= 0 && (off & 3) == 0 && (off >> 2) < 4096)
			STR32_UOFF(r, rbase, off >> 2);
		else if(off >= -256 && off <= 255)
			STUR32(r, rbase, off);
		else {
			con((uvlong)(ulong)off, RCON);
			ADD_REG(RCON, rbase, RCON);
			STR32_UOFF(r, RCON, 0);
		}
		break;
	case Ldh:
		if(off >= 0 && (off & 1) == 0 && (off >> 1) < 4096)
			LDRH_UOFF(r, rbase, off >> 1);
		else if(off >= -256 && off <= 255)
			LDURH(r, rbase, off);
		else {
			con((uvlong)(ulong)off, RCON);
			ADD_REG(RCON, rbase, RCON);
			LDRH_UOFF(r, RCON, 0);
		}
		break;
	}
}

/*
 * Float memory operations — load/store doubles via Dn registers.
 */
static void
memfl(int inst, long off, int rbase, int fr)
{
	switch(inst) {
	case Ldw:	/* load double */
		if(off >= 0 && (off & 7) == 0 && (off >> 3) < 4096)
			FLDR_UOFF(fr, rbase, off >> 3);
		else if(off >= -256 && off <= 255)
			FLDUR(fr, rbase, off);
		else {
			con((uvlong)(ulong)off, RCON);
			ADD_REG(RCON, rbase, RCON);
			FLDR_UOFF(fr, RCON, 0);
		}
		break;
	case Stw:	/* store double */
		if(off >= 0 && (off & 7) == 0 && (off >> 3) < 4096)
			FSTR_UOFF(fr, rbase, off >> 3);
		else if(off >= -256 && off <= 255)
			FSTUR(fr, rbase, off);
		else {
			con((uvlong)(ulong)off, RCON);
			ADD_REG(RCON, rbase, RCON);
			FSTR_UOFF(fr, RCON, 0);
		}
		break;
	}
}

/*
 * opx — decode Dis addressing mode and perform load/store.
 */
static void
opx(int mode, Adr *a, int mi, int r, int li)
{
	int ir, rta;

	switch(mode) {
	default:
		urk("opx");
	case AFP:
		mem(mi, a->ind, RFP, r);
		return;
	case AMP:
		mem(mi, a->ind, RMP, r);
		return;
	case AIMM:
		con(a->imm, r);
		if(mi == Lea) {
			mem(Stw, li, RREG, r);
			mem(Lea, li, RREG, r);
		}
		return;
	case AIND|AFP:
		ir = RFP;
		break;
	case AIND|AMP:
		ir = RMP;
		break;
	}
	rta = RTA;
	if(mi == Lea)
		rta = r;
	mem(Ldw, a->i.f, ir, rta);
	mem(mi, a->i.s, rta, r);
}

static void
opwld(Inst *i, int op, int r)
{
	opx(USRC(i->add), &i->s, op, r, O(REG, st));
}

static void
opwst(Inst *i, int op, int r)
{
	opx(UDST(i->add), &i->d, op, r, O(REG, dt));
}

/*
 * Float operand decode.
 */
static void
opfl(Adr *a, int am, int mi, int fr)
{
	int ir;

	switch(am) {
	default:
		urk("opfl");
	case AFP:
		memfl(mi, a->ind, RFP, fr);
		return;
	case AMP:
		memfl(mi, a->ind, RMP, fr);
		return;
	case AIND|AFP:
		ir = RFP;
		break;
	case AIND|AMP:
		ir = RMP;
		break;
	}
	mem(Ldw, a->i.f, ir, RTA);
	memfl(mi, a->i.s, RTA, fr);
}

static void
opflld(Inst *i, int mi, int fr)
{
	opfl(&i->s, USRC(i->add), mi, fr);
}

static void
opflst(Inst *i, int mi, int fr)
{
	opfl(&i->d, UDST(i->add), mi, fr);
}

/*
 * mid — decode middle operand.
 */
static void
mid(Inst *i, int mi, int r)
{
	int ir;

	switch(i->add & ARM) {
	default:
		opwst(i, mi, r);
		return;
	case AXIMM:
		if(mi == Lea)
			urk("mid/lea");
		con((short)i->reg, r);
		return;
	case AXINF:
		ir = RFP;
		break;
	case AXINM:
		ir = RMP;
		break;
	}
	mem(mi, i->reg, ir, r);
}

static void
midfl(Inst *i, int mi, int fr)
{
	int ir;

	switch(i->add & ARM) {
	default:
		opflst(i, mi, fr);
		return;
	case AXIMM:
		urk("midfl/imm");
		return;
	case AXINF:
		ir = RFP;
		break;
	case AXINM:
		ir = RMP;
		break;
	}
	memfl(mi, i->reg, ir, fr);
}

/*
 * literal — store value in literal pool and put its address in R.roff.
 */
static void
literal(uvlong imm, int roff)
{
	nlit++;
	con((uvlong)litpool, RTA);
	mem(Stw, roff, RREG, RTA);
	if(pass == 0)
		return;
	if(litpool >= litlimit) {
		print("JIT: literal pool overflow (nlit=%d)\n", nlit);
		urk("literal pool overflow");
	}
	*litpool = imm;
	litpool++;
}

/*
 * schedcheck — decrement IC at backward branches; reschedule if expired.
 */
static void
schedcheck(Inst *i)
{
	u32int *skip;

	if(!RESCHED || i->d.ins > i)
		return;

	mem(Ldw32, O(REG, IC), RREG, RA0);
	SUBS_IMM32(RA0, RA0, 1);
	mem(Stw32, O(REG, IC), RREG, RA0);
	skip = code;
	BCOND(GT, 0);		/* IC > 0: continue */

	/* IC <= 0: reschedule.
	 * BL sets LR = address of next instruction (the comparison code).
	 * MacRELQ saves LR as R.PC so re-entry resumes at the comparison,
	 * not past the branch — matching AMD64's call/pop approach.
	 */
	mem(Stw, O(REG, FP), RREG, RFP);
	blmac(MacRELQ);

	PATCH_BCOND(skip);
}

/*
 * punt — fall back to C interpreter for an instruction.
 */
static void
punt(Inst *i, int m, void (*fn)(OPARGS))
{
	ulong pc;

	/*
	 * R.PC is always written for a real instruction, not only for the
	 * ops that read it: an op that raises (a string index, a slice, a
	 * conversion) then leaves R.PC inside this instruction, and the
	 * exception finds this instruction's handler, as comp-riscv64.c's
	 * puntop does.  It was written for WRTPC ops only, so a string
	 * index out of range inside a {...} exception block was not caught
	 * (tests/jit_bounds_test.b).  macret's dummy IRET is not one.
	 */
	if(i >= mod->prog && i < mod->prog + mod->nprog)
		m |= WRTPC;

	if(m & SRCOP) {
		if(UXSRC(i->add) == SRC(AIMM))
			literal(i->s.imm, O(REG, s));
		else {
			opwld(i, Lea, RA0);
			mem(Stw, O(REG, s), RREG, RA0);
		}
	}

	if(m & DSTOP) {
		opwst(i, Lea, RA0);
		mem(Stw, O(REG, d), RREG, RA0);
	}
	if(m & WRTPC) {
		con(RELPC(patch[i - mod->prog + 1]), RA0);
		mem(Stw, O(REG, PC), RREG, RA0);
	}
	if(m & DBRAN) {
		pc = patch[brpc(i)];
		literal(RELPC(pc), O(REG, d));
	}

	switch(i->add & ARM) {
	case AXNON:
		/* R.m = R.d (matches dec[] behaviour regardless of THREOP) */
		mem(Ldw, O(REG, d), RREG, RA0);
		mem(Stw, O(REG, m), RREG, RA0);
		break;
	case AXIMM:
		literal((short)i->reg, O(REG, m));
		break;
	case AXINF:
		mem(Lea, i->reg, RFP, RA2);
		mem(Stw, O(REG, m), RREG, RA2);
		break;
	case AXINM:
		mem(Lea, i->reg, RMP, RA2);
		mem(Stw, O(REG, m), RREG, RA2);
		break;
	}

	mem(Stw, O(REG, FP), RREG, RFP);
	con((uvlong)fn, RTA);
#ifdef VMREGPERMACH
	MOV_REG(0, RREG);	/* the op's argument: its VM's registers (opreg.h) */
#endif
	BLR_REG(RTA);

	LOADRREG();

	if(m & TCHECK) {
		mem(Ldw, O(REG, t), RREG, RA0);
		CBZ_X(RA0, 3);
		mem(Ldw, O(REG, xpc), RREG, RTA);
		BR_REG(RTA);
	}

	mem(Ldw, O(REG, FP), RREG, RFP);
	mem(Ldw, O(REG, MP), RREG, RMP);

	if(m & NEWPC) {
		/*
		 * IMCALL is punted, and OP(mcall) leaves R.M the callee and
		 * R.PC its entry. If the callee was compiled that is native
		 * code and the branch below is right; if it was not -- the
		 * JIT switched off at run time, or a module built with
		 * limbo -C -- R.PC is a Dis Inst array, and branching to it
		 * executes bytecode as instructions: a kernel panic on the
		 * board and a SEGV in JIT code hosted (#687). The interpreter
		 * takes it from here instead, through xpc, exactly as
		 * macret() hands a return to an interpreted caller back.
		 * amd64 inlines the call and makes the same test.
		 */
		if(m & MODCHK) {
			mem(Ldw, O(REG, M), RREG, RA0);
			mem(Ldw32, O(Modlink, compiled), RA0, RA0);
			CBNZ_X(RA0, 3);
			mem(Ldw, O(REG, xpc), RREG, RTA);
			BR_REG(RTA);
		}
		mem(Ldw, O(REG, PC), RREG, RTA);
		BR_REG(RTA);
	}
}

/*
 * Branch helpers.
 */
static int
swapbraop(int b)
{
	switch(b) {
	case GE:	return LE;
	case LE:	return GE;
	case GT:	return LT;
	case LT:	return GT;
	}
	return b;
}

/*
 * condbra — B.cond to a Dis instruction.  The displacement is 19 bits
 * of instructions, a megabyte either way, and was masked to that with
 * no check: a conditional branch over more code (one function with an
 * `if' around some thousands of statements) went somewhere else in the
 * module.  Such a module is not compiled; the unconditional branches
 * reach 128MB, more than a module's code may be.
 */
static void
condbra(int r, Inst *i)
{
	long off;
	int dst;

	dst = brpc(i);
	if(pass == 0) {
		BCOND(r, 0);
		return;
	}
	off = ((long)(IA(patch, dst)) - (long)(code + codeoff)) >> 2;
	if(off > 0x3FFFF || off < -0x40000) {
		toofar = 1;
		off = 0;
	}
	BCOND(r, off);
}

static void
cbra(Inst *i, int r)
{
	if(RESCHED)
		schedcheck(i);
	opwld(i, Ldw, RA0);
	mid(i, Ldw, RA1);
	CMP_REG(RA0, RA1);
	condbra(r, i);
}

static void
cbrab(Inst *i, int r)
{
	if(RESCHED)
		schedcheck(i);
	opwld(i, Ldb, RA0);
	mid(i, Ldb, RA1);
	CMP_REG(RA0, RA1);
	condbra(r, i);
}

static void
cbral(Inst *i, int r)
{
	if(RESCHED)
		schedcheck(i);
	opwld(i, Ldw, RA0);
	mid(i, Ldw, RA1);
	CMP_REG(RA0, RA1);
	condbra(r, i);
}

static void
cbraf(Inst *i, int r)
{
	if(RESCHED)
		schedcheck(i);
	opflld(i, Ldw, FA0);
	midfl(i, Ldw, FA1);
	FCMP_D(FA0, FA1);
	condbra(r, i);
}

/*
 * comcase — binary search case statement.
 */
static void
comcase(Inst *i, int w)
{
	WORD *t;

	/*
	 * The table is checked here and left as it is: tabreloc makes
	 * its pcs addresses when the compile is sure to finish.
	 */
	if(pass == 0) {
		t = modtab(i, 0, 1, 3, 1);
		if(t == nil)
			urk("case table");
		tabcheck(t, t[-1], 3, 2);
		if(t[t[-1]*3] >= mod->nprog)	/* the default; -1 for none */
			urk("case default");
	}

	if(w != 0) {
		opwld(i, Ldw, RA1);
		opwst(i, Lea, RA3);
		bramac(MacCASE);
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
		urk("casel table");
	tabcheck(t, t[-2], 4, 2);
	if(t[t[-2]*4] >= mod->nprog)	/* the default; -1 for none */
		urk("casel default");
}

static void
comgoto(Inst *i)
{
	WORD *t;

	/* the table is checked here; tabreloc relocates it */
	if(pass == 0) {
		t = modtab(i, -(int)sizeof(WORD), 1, 1, 0);
		if(t == nil)
			urk("goto table");
		tabcheck(t, t[-1], 1, 0);
	}

	opwld(i, Ldw, RA1);		/* index */
	opwst(i, Lea, RA0);		/* table base */
	/* each entry is IBY2WD bytes; compute RA0 + RA1 * IBY2WD */
	con(IBY2WD, RCON);
	MUL_REG(RA1, RA1, RCON);
	ADD_REG(RA0, RA0, RA1);
	LDR_UOFF(RTA, RA0, 0);
	BR_REG(RTA);
}

/*
 * commframe — inline module frame allocation.
 */
static void
commframe(Inst *i)
{
	u32int *mlnil, *punt_lab;

	opwld(i, Ldw, RA0);
	CMN_IMM(RA0, 1);
	mlnil = code;
	BCOND(EQ, 0);

	if((i->add & ARM) == AXIMM) {
		mem(Ldw, OA(Modlink, links) + i->reg * sizeof(Modl) + O(Modl, frame),
			RA0, RA3);
	} else {
		mid(i, Ldw, RA1);
		con(sizeof(Modl), RCON);
		MUL_REG(RA1, RA1, RCON);
		ADD_IMM(RA1, RA1, OA(Modlink, links) + O(Modl, frame));
		ADD_REG(RA1, RA0, RA1);
		LDR_UOFF(RA3, RA1, 0);
	}

	mem(Ldw, O(Type, initialize), RA3, RA1);
	punt_lab = code;
	CBNZ_X(RA1, 0);	/* initialize != 0: jump to MacFRAM path */

	opwst(i, Lea, RA0);

	PATCH_BCOND(mlnil);
	con(RELPC(patch[i - mod->prog + 1]), RA1);
	mem(Stw, O(REG, st), RREG, RA1);
	mem(Stw, O(REG, PC), RREG, RA1);	/* R.PC as punt writes it: rmfram can raise (comp-amd64.c framepc) */
	bramac(MacMFRA);

	PATCH_BCOND(punt_lab);
	blmac(MacFRAM);	/* it sets R.PC if it must extend the stack */
	opwst(i, Stw, RA2);
}

/*
 * commcall — inline module call.
 */
static void
commcall(Inst *i)
{
	u32int *mlnil;

	opwld(i, Ldw, RA2);
	con(RELPC(patch[i - mod->prog + 1]), RA0);
	mem(Stw, O(Frame, lr), RA2, RA0);
	mem(Stw, O(Frame, fp), RA2, RFP);
	mem(Ldw, O(REG, M), RREG, RA3);
	mem(Stw, O(Frame, mr), RA2, RA3);
	opwst(i, Ldw, RA3);
	CMN_IMM(RA3, 1);
	mlnil = code;
	BCOND(EQ, 0);
	if((i->add & ARM) == AXIMM) {
		mem(Ldw, OA(Modlink, links) + i->reg * sizeof(Modl) + O(Modl, u.pc),
			RA3, RA0);
	} else {
		mid(i, Ldw, RA1);
		con(sizeof(Modl), RCON);
		MUL_REG(RA1, RA1, RCON);
		ADD_IMM(RA1, RA1, OA(Modlink, links) + O(Modl, u.pc));
		ADD_REG(RA1, RA3, RA1);
		LDR_UOFF(RA0, RA1, 0);
	}
	PATCH_BCOND(mlnil);
	blmac(MacMCAL);
}

/*
 * movmem — block memory copy for MOVM instruction.
 */
static void
movmem(Inst *i)
{
	u32int *cp;

	/* source address already in RA1 */
	if((i->add & ARM) != AXIMM) {
		mid(i, Ldw, RA3);
		CMP_IMM(RA3, 0);
		cp = code;
		BCOND(LE, 0);
		opwst(i, Lea, RA2);
		/* byte-by-byte loop */
		LDRB_UOFF(RA0, RA1, 0);
		STRB_UOFF(RA0, RA2, 0);
		ADD_IMM(RA1, RA1, 1);
		ADD_IMM(RA2, RA2, 1);
		SUB_IMM(RA3, RA3, 1);
		CBNZ_X(RA3, -5);
		PATCH_BCOND(cp);
		return;
	}
	switch(i->reg) {
	case 0:
		break;
	case 8:
		opwst(i, Lea, RA2);
		LDR_UOFF(RA0, RA1, 0);
		STR_UOFF(RA0, RA2, 0);
		break;
	case 16:
		opwst(i, Lea, RA2);
		LDP(RA0, RA3, RA1, 0);
		STP(RA0, RA3, RA2, 0);
		break;
	default:
		if((i->reg & 7) == 0) {
			con(i->reg >> 3, RA3);
			opwst(i, Lea, RA2);
			LDR_UOFF(RA0, RA1, 0);
			STR_UOFF(RA0, RA2, 0);
			ADD_IMM(RA1, RA1, 8);
			ADD_IMM(RA2, RA2, 8);
			SUB_IMM(RA3, RA3, 1);
			CBNZ_X(RA3, -5);
		} else {
			con(i->reg, RA3);
			opwst(i, Lea, RA2);
			LDRB_UOFF(RA0, RA1, 0);
			STRB_UOFF(RA0, RA2, 0);
			ADD_IMM(RA1, RA1, 1);
			ADD_IMM(RA2, RA2, 1);
			SUB_IMM(RA3, RA3, 1);
			CBNZ_X(RA3, -5);
		}
		break;
	}
}

/*
 * comp — compile one Dis instruction to ARM64.
 */
static void
comp(Inst *i)
{
	int r;

#if 0 /* PUNT_ALL: punt data ops to C, keep control flow inline */
	switch(i->op) {
	/*
	 * Control flow — must stay inline because they use compiled addresses
	 */
	case IJMP:
		if(RESCHED)
			schedcheck(i);
		bradis(i->d.ins - mod->prog);
		return;
	case ICALL:
	/*
	 * A call to an earlier address -- every recursive call is one -- is a
	 * backward branch as far as the interpreter's time slice goes: without
	 * this a recursion with no loop in it never gave up the VM, and
	 * jitbench's fib(30) held a Zero 2 W's for 4.7 s (amd64's ICALL falls
	 * into IJMP's check).  Before the frame is linked, so a reschedule
	 * resumes with the caller's frame, as schedcheck saves it.
	 */
	if(RESCHED)
		schedcheck(i);
		opwld(i, Ldw, RA0);
		con(RELPC(patch[i - mod->prog + 1]), RA1);
		mem(Stw, O(Frame, lr), RA0, RA1);
		mem(Stw, O(Frame, fp), RA0, RFP);
		MOV_REG(RFP, RA0);
		bradis(i->d.ins - mod->prog);
		return;
	case IRET:
		mem(Ldw, O(Frame, t), RFP, RA1);
		bramac(MacRET);
		return;
	case IFRAME:
		if(UXSRC(i->add) != SRC(AIMM)) {
			punt(i, SRCOP|DSTOP, optab[i->op]);
			return;
		}
		tinit[i->s.imm] = 1;
		con((uvlong)mod->type[i->s.imm], RA3);
		blmac(MacFRAM);	/* it sets R.PC if it must extend the stack */
		opwst(i, Stw, RA2);
		return;
	case ICASE:
		comcase(i, 1);
		return;
	case ICASEC:
		comcase(i, 0);
		punt(i, SRCOP|DSTOP|NEWPC, optab[i->op]);
		return;
	case ICASEL:
		comcasel(i);
		punt(i, SRCOP|DSTOP|NEWPC, optab[i->op]);
		return;
	case IGOTO:
		comgoto(i);
		return;
	case IMOVPC:
		con(RELPC(patch[i->s.imm]), RA0);
		opwst(i, Stw, RA0);
		return;

	/*
	 * Branches — must stay inline because JMP(d) in the C handlers
	 * dereferences R.d as a pointer, which doesn't work when R.d
	 * holds a compiled code address.
	 */
	case IBEQW: cbra(i, EQ); return;
	case IBNEW: cbra(i, NE); return;
	case IBLTW: cbra(i, LT); return;
	case IBLEW: cbra(i, LE); return;
	case IBGTW: cbra(i, GT); return;
	case IBGEW: cbra(i, GE); return;
	case IBEQB: cbrab(i, EQ); return;
	case IBNEB: cbrab(i, NE); return;
	case IBLTB: cbrab(i, LT); return;
	case IBLEB: cbrab(i, LE); return;
	case IBGTB: cbrab(i, GT); return;
	case IBGEB: cbrab(i, GE); return;
	case IBEQL: cbral(i, EQ); return;
	case IBNEL: cbral(i, NE); return;
	case IBLTL: cbral(i, LT); return;
	case IBLEL: cbral(i, LE); return;
	case IBGTL: cbral(i, GT); return;
	case IBGEL: cbral(i, GE); return;
	case IBEQF: cbraf(i, EQ); return;
	case IBNEF: cbraf(i, NE); return;
	case IBLTF: cbraf(i, MI); return;
	case IBLEF: cbraf(i, LS); return;
	case IBGTF: cbraf(i, GT); return;
	case IBGEF: cbraf(i, GE); return;

	/*
	 * Everything else — punt to C interpreter
	 */
	default:
		break;
	}
	{
		int flags = SRCOP|DSTOP;
		switch(i->op) {
		case IMCALL:
			flags = SRCOP|DSTOP|THREOP|WRTPC|NEWPC|MODCHK;
			break;
		case ISEND: case IRECV: case IALT:
			flags = SRCOP|DSTOP|TCHECK|WRTPC;
			break;
		case INBALT:
			flags = SRCOP|DSTOP|TCHECK|WRTPC;
			break;
		case ISPAWN:
			flags = SRCOP|DBRAN;
			break;
		case IMSPAWN:
			flags = SRCOP|DSTOP;
			break;
		case IBNEC: case IBLTC: case IBLEC: case IBGTC: case IBGEC: case IBEQC:
			flags = SRCOP|DBRAN|WRTPC|NEWPC;
			break;
		case IMFRAME:
			flags = SRCOP|DSTOP|THREOP;
			break;
		case INEWCM: case INEWCMP:
			flags = SRCOP|DSTOP|THREOP;
			break;
		case INEWCB: case INEWCW: case INEWCF: case INEWCP: case INEWCL:
			flags = DSTOP|THREOP;
			break;
		case IEXIT:
			flags = 0;
			break;
		case IRAISE:
			flags = SRCOP|WRTPC;
			break;
		case ISELF:
			flags = DSTOP;
			break;
		case IMULX: case IDIVX: case ICVTXX:
		case IMULX0: case IDIVX0: case ICVTXX0:
		case IMULX1: case IDIVX1: case ICVTXX1:
		case ICVTFX: case ICVTXF:
		case IEXPW: case IEXPL: case IEXPF:
		case IMNEWZ: case IADDC:
			flags = SRCOP|DSTOP|THREOP;
			break;
		}
		punt(i, flags, optab[i->op]);
		return;
	}
#endif

	switch(i->op) {
	default:
		punt(i, SRCOP|DSTOP, optab[i->op]);
		break;

	/* ---- Punted opcodes ---- */
	case IMCALL:
		punt(i, SRCOP|DSTOP|THREOP|WRTPC|NEWPC|MODCHK, optab[i->op]);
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
		punt(i, SRCOP|DSTOP, optab[i->op]);
		break;
	case INBALT:
		punt(i, SRCOP|DSTOP|TCHECK|WRTPC, optab[i->op]);
		break;
	case INEWCM:
	case INEWCMP:
		punt(i, SRCOP|DSTOP|THREOP, optab[i->op]);
		break;
	case IMFRAME:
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
	case ITCMP:
		punt(i, SRCOP|DSTOP, optab[i->op]);
		break;

	/* ---- Inline case/goto ---- */
	case ICASE:
		comcase(i, 1);
		break;
	case IGOTO:
		comgoto(i);
		break;

	/* ---- Data Movement ---- */
	case IMOVW:
		opwld(i, Ldw, RA0);
		opwst(i, Stw, RA0);
		break;
	case IMOVB:
		opwld(i, Ldb, RA0);
		opwst(i, Stb, RA0);
		break;
	case IMOVL:
	case IMOVF:
		opwld(i, Ldw, RA0);
		opwst(i, Stw, RA0);
		break;
	case ILEA:
		opwld(i, Lea, RA0);
		opwst(i, Stw, RA0);
		break;
	case IMOVPC:
		/*
		 * The address of the code for that pc, as the other code
		 * generators store: it was the address of the Dis
		 * instruction, which compile() frees.  And the pc is the
		 * file's: it was not looked at.
		 */
		if(UXSRC(i->add) != SRC(AIMM) || i->s.imm < 0 || i->s.imm >= mod->nprog)
			urk("movpc");
		con(RELPC(patch[i->s.imm]), RA0);
		opwst(i, Stw, RA0);
		break;

	/* ---- Arithmetic (word) ---- */
	/*
	 * Every w result is sign-extended before it is stored: a Limbo int
	 * is 32 bits living in a 64-bit slot, and the slot must hold it
	 * canonically or 64-bit compares and conversions read junk (CW()
	 * in xec.c says why). A 64-bit operation followed by SXTW is
	 * exactly 32-bit wraparound.
	 */
	case IADDW:
		mid(i, Ldw, RA1);
		opwld(i, Ldw, RA0);
		ADD_REG(RA0, RA1, RA0);
		SXTW(RA0, RA0);
		opwst(i, Stw, RA0);
		break;
	case ISUBW:
		mid(i, Ldw, RA1);
		opwld(i, Ldw, RA0);
		SUB_REG(RA0, RA1, RA0);
		SXTW(RA0, RA0);
		opwst(i, Stw, RA0);
		break;
	case IMULW:
		opwld(i, Ldw, RA1);
		mid(i, Ldw, RA0);
		MUL_REG(RA0, RA1, RA0);
		SXTW(RA0, RA0);
		opwst(i, Stw, RA0);
		break;
	case IDIVW:
		opwld(i, Ldw, RA1);
		mid(i, Ldw, RA0);
		CMP_IMM32(RA1, 0);	/* SDIV does not trap */
		faultif(EQ, MacZDIV);
		SDIV_REG(RA0, RA0, RA1);
		SXTW(RA0, RA0);
		opwst(i, Stw, RA0);
		break;
	case IMODW:
		opwld(i, Ldw, RA1);
		mid(i, Ldw, RA0);
		CMP_IMM32(RA1, 0);	/* SDIV does not trap */
		faultif(EQ, MacZDIV);
		SDIV_REG(RA2, RA0, RA1);
		MSUB_REG(RA0, RA1, RA2, RA0);
		SXTW(RA0, RA0);
		opwst(i, Stw, RA0);
		break;

	/* ---- Arithmetic (byte) ---- */
	case IADDB:
		mid(i, Ldb, RA1);
		opwld(i, Ldb, RA0);
		ADD_REG(RA0, RA1, RA0);
		opwst(i, Stb, RA0);
		break;
	case ISUBB:
		mid(i, Ldb, RA1);
		opwld(i, Ldb, RA0);
		SUB_REG(RA0, RA1, RA0);
		opwst(i, Stb, RA0);
		break;
	case IMULB:
		opwld(i, Ldb, RA1);
		mid(i, Ldb, RA0);
		MUL_REG(RA0, RA1, RA0);
		opwst(i, Stb, RA0);
		break;
	case IDIVB:
		opwld(i, Ldb, RA1);
		mid(i, Ldb, RA0);
		CMP_IMM(RA1, 0);	/* SDIV does not trap */
		faultif(EQ, MacZDIV);
		SDIV_REG(RA0, RA0, RA1);
		opwst(i, Stb, RA0);
		break;
	case IMODB:
		opwld(i, Ldb, RA1);
		mid(i, Ldb, RA0);
		CMP_IMM(RA1, 0);	/* SDIV does not trap */
		faultif(EQ, MacZDIV);
		SDIV_REG(RA2, RA0, RA1);
		MSUB_REG(RA0, RA1, RA2, RA0);
		opwst(i, Stb, RA0);
		break;

	/* ---- Arithmetic (long = word on 64-bit) ---- */
	case IADDL:
		mid(i, Ldw, RA1);
		opwld(i, Ldw, RA0);
		ADD_REG(RA0, RA1, RA0);
		opwst(i, Stw, RA0);
		break;
	case ISUBL:
		mid(i, Ldw, RA1);
		opwld(i, Ldw, RA0);
		SUB_REG(RA0, RA1, RA0);
		opwst(i, Stw, RA0);
		break;
	case IMULL:
		opwld(i, Ldw, RA1);
		mid(i, Ldw, RA0);
		MUL_REG(RA0, RA1, RA0);
		opwst(i, Stw, RA0);
		break;
	case IDIVL:
		opwld(i, Ldw, RA1);
		mid(i, Ldw, RA0);
		CMP_IMM(RA1, 0);	/* SDIV does not trap */
		faultif(EQ, MacZDIV);
		SDIV_REG(RA0, RA0, RA1);
		opwst(i, Stw, RA0);
		break;
	case IMODL:
		opwld(i, Ldw, RA1);
		mid(i, Ldw, RA0);
		CMP_IMM(RA1, 0);	/* SDIV does not trap */
		faultif(EQ, MacZDIV);
		SDIV_REG(RA2, RA0, RA1);
		MSUB_REG(RA0, RA1, RA2, RA0);
		opwst(i, Stw, RA0);
		break;

	/* ---- Logic (word) ---- */
	case IANDW:
		mid(i, Ldw, RA1);
		opwld(i, Ldw, RA0);
		AND_REG(RA0, RA1, RA0);
		SXTW(RA0, RA0);
		opwst(i, Stw, RA0);
		break;
	case IORW:
		mid(i, Ldw, RA1);
		opwld(i, Ldw, RA0);
		ORR_REG(RA0, RA1, RA0);
		SXTW(RA0, RA0);
		opwst(i, Stw, RA0);
		break;
	case IXORW:
		mid(i, Ldw, RA1);
		opwld(i, Ldw, RA0);
		EOR_REG(RA0, RA1, RA0);
		SXTW(RA0, RA0);
		opwst(i, Stw, RA0);
		break;

	/* ---- Logic (byte) ---- */
	case IANDB:
		mid(i, Ldb, RA1);
		opwld(i, Ldb, RA0);
		AND_REG(RA0, RA1, RA0);
		opwst(i, Stb, RA0);
		break;
	case IORB:
		mid(i, Ldb, RA1);
		opwld(i, Ldb, RA0);
		ORR_REG(RA0, RA1, RA0);
		opwst(i, Stb, RA0);
		break;
	case IXORB:
		mid(i, Ldb, RA1);
		opwld(i, Ldb, RA0);
		EOR_REG(RA0, RA1, RA0);
		opwst(i, Stb, RA0);
		break;

	/* ---- Logic (long = word on 64-bit) ---- */
	case IANDL:
		mid(i, Ldw, RA1);
		opwld(i, Ldw, RA0);
		AND_REG(RA0, RA1, RA0);
		opwst(i, Stw, RA0);
		break;
	case IORL:
		mid(i, Ldw, RA1);
		opwld(i, Ldw, RA0);
		ORR_REG(RA0, RA1, RA0);
		opwst(i, Stw, RA0);
		break;
	case IXORL:
		mid(i, Ldw, RA1);
		opwld(i, Ldw, RA0);
		EOR_REG(RA0, RA1, RA0);
		opwst(i, Stw, RA0);
		break;

	/* ---- Shifts (word) ---- */
	case ISHLW:
		mid(i, Ldw, RA1);
		opwld(i, Ldw, RA0);
		LSLV_REG(RA0, RA1, RA0);
		SXTW(RA0, RA0);
		opwst(i, Stw, RA0);
		break;
	case ISHRW:
		mid(i, Ldw, RA1);
		opwld(i, Ldw, RA0);
		ASRV_REG(RA0, RA1, RA0);
		SXTW(RA0, RA0);
		opwst(i, Stw, RA0);
		break;
	case ILSRW:
		/* logical: shift the 32-bit value zero-extended, or the slot's sign bits would shift in */
		mid(i, Ldw, RA1);
		opwld(i, Ldw32, RA0);
		LSRV_REG(RA0, RA1, RA0);
		SXTW(RA0, RA0);
		opwst(i, Stw, RA0);
		break;

	/* ---- Shifts (byte) ---- */
	case ISHLB:
		mid(i, Ldb, RA1);
		opwld(i, Ldb, RA0);
		LSLV_REG(RA0, RA1, RA0);
		opwst(i, Stb, RA0);
		break;
	case ISHRB:
		mid(i, Ldb, RA1);
		opwld(i, Ldb, RA0);
		ASRV_REG(RA0, RA1, RA0);
		opwst(i, Stb, RA0);
		break;

	/* ---- Shifts (long) ---- */
	case ISHLL:
		mid(i, Ldw, RA1);
		opwld(i, Ldw, RA0);
		LSLV_REG(RA0, RA1, RA0);
		opwst(i, Stw, RA0);
		break;
	case ISHRL:
		mid(i, Ldw, RA1);
		opwld(i, Ldw, RA0);
		ASRV_REG(RA0, RA1, RA0);
		opwst(i, Stw, RA0);
		break;
	case ILSRL:
		mid(i, Ldw, RA1);
		opwld(i, Ldw, RA0);
		LSRV_REG(RA0, RA1, RA0);
		opwst(i, Stw, RA0);
		break;

	/* ---- Float arithmetic ---- */
	case IADDF:
		opflld(i, Ldw, FA0);
		midfl(i, Ldw, FA1);
		FADD_D(FA1, FA1, FA0);
		opflst(i, Stw, FA1);
		break;
	case ISUBF:
		opflld(i, Ldw, FA0);
		midfl(i, Ldw, FA1);
		FSUB_D(FA1, FA1, FA0);
		opflst(i, Stw, FA1);
		break;
	case IMULF:
		opflld(i, Ldw, FA0);
		midfl(i, Ldw, FA1);
		FMUL_D(FA1, FA1, FA0);
		opflst(i, Stw, FA1);
		break;
	case IDIVF:
		opflld(i, Ldw, FA0);
		midfl(i, Ldw, FA1);
		FDIV_D(FA1, FA1, FA0);
		opflst(i, Stw, FA1);
		break;
	case INEGF:
		opflld(i, Ldw, FA0);
		FNEG_D(FA0, FA0);
		opflst(i, Stw, FA0);
		break;

	/* ---- Conversions ---- */
	case ICVTBW:
		opwld(i, Ldb, RA0);
		opwst(i, Stw, RA0);
		break;
	case ICVTWB:
		opwld(i, Ldw, RA0);
		opwst(i, Stb, RA0);
		break;
	case ICVTWL:
		opwld(i, Ldw, RA0);
		SXTW(RA0, RA0);
		opwst(i, Stw, RA0);
		break;
	case ICVTLW:
		opwld(i, Ldw, RA0);
		SXTW(RA0, RA0);
		opwst(i, Stw, RA0);
		break;
	case ICVTWF:
		opwld(i, Ldw, RA0);
		SXTW(RA0, RA0);
		SCVTF_DX(FA0, RA0);
		opflst(i, Stw, FA0);
		break;
	case ICVTFW: {
		/* Match interpreter: W(d) = f < 0 ? f - RHALF : f + RHALF */
		u32int *brpatch;
		opflld(i, Ldw, FA0);
		con(RHALFBITS, RA0);
		FMOV_D_X(FA1, RA0);         /* FA1 = RHALF */
		FCMP_D_ZERO(FA0);           /* compare FA0 with 0.0 */
		brpatch = code;
		BCOND(GE, 0);               /* if FA0 >= 0.0, skip to add */
		FSUB_D(FA0, FA0, FA1);      /* FA0 = FA0 - RHALF (negative) */
		{
			u32int *brskip = code;
			B_IMM(0);
			PATCH_BCOND(brpatch);   /* patch: GE lands here */
			FADD_D(FA0, FA0, FA1);  /* FA0 = FA0 + RHALF (positive) */
			PATCH_B(brskip);
		}
		FCVTZS_XD(RA0, FA0);
		SXTW(RA0, RA0);
		opwst(i, Stw, RA0);
		break;
	}
	case ICVTLF:
		opwld(i, Ldw, RA0);
		SCVTF_DX(FA0, RA0);
		opflst(i, Stw, FA0);
		break;
	case ICVTFL: {
		/* Match interpreter: V(d) = f < 0 ? f - RHALF : f + RHALF */
		u32int *brpatch;
		opflld(i, Ldw, FA0);
		con(RHALFBITS, RA0);
		FMOV_D_X(FA1, RA0);         /* FA1 = RHALF */
		FCMP_D_ZERO(FA0);           /* compare FA0 with 0.0 */
		brpatch = code;
		BCOND(GE, 0);               /* if FA0 >= 0.0, skip to add */
		FSUB_D(FA0, FA0, FA1);      /* FA0 = FA0 - RHALF (negative) */
		{
			u32int *brskip = code;
			B_IMM(0);
			PATCH_BCOND(brpatch);   /* patch: GE lands here */
			FADD_D(FA0, FA0, FA1);  /* FA0 = FA0 + RHALF (positive) */
			PATCH_B(brskip);
		}
		FCVTZS_XD(RA0, FA0);
		opwst(i, Stw, RA0);
		break;
	}

	/* ---- Branches (word) ---- */
	case IBEQW:	cbra(i, EQ);	break;
	case IBNEW:	cbra(i, NE);	break;
	case IBLTW:	cbra(i, LT);	break;
	case IBLEW:	cbra(i, LE);	break;
	case IBGTW:	cbra(i, GT);	break;
	case IBGEW:	cbra(i, GE);	break;

	/* ---- Branches (byte) ---- */
	case IBEQB:	cbrab(i, EQ);	break;
	case IBNEB:	cbrab(i, NE);	break;
	case IBLTB:	cbrab(i, LT);	break;
	case IBLEB:	cbrab(i, LE);	break;
	case IBGTB:	cbrab(i, GT);	break;
	case IBGEB:	cbrab(i, GE);	break;

	/* ---- Branches (long = word on 64-bit) ---- */
	case IBEQL:	cbral(i, EQ);	break;
	case IBNEL:	cbral(i, NE);	break;
	case IBLTL:	cbral(i, LT);	break;
	case IBLEL:	cbral(i, LE);	break;
	case IBGTL:	cbral(i, GT);	break;
	case IBGEL:	cbral(i, GE);	break;

	/* ---- Branches (float) ---- */
	case IBEQF:	cbraf(i, EQ);	break;
	case IBNEF:	cbraf(i, NE);	break;
	case IBLTF:	cbraf(i, MI);	break;
	case IBLEF:	cbraf(i, LS);	break;
	case IBGTF:	cbraf(i, GT);	break;
	case IBGEF:	cbraf(i, GE);	break;

	/* ---- Control Flow ---- */
	case IJMP:
		if(RESCHED)
			schedcheck(i);
		bradis(brpc(i));
		break;
	case ICALL:
	/*
	 * A call to an earlier address -- every recursive call is one -- is a
	 * backward branch as far as the interpreter's time slice goes: without
	 * this a recursion with no loop in it never gave up the VM, and
	 * jitbench's fib(30) held a Zero 2 W's for 4.7 s (amd64's ICALL falls
	 * into IJMP's check).  Before the frame is linked, so a reschedule
	 * resumes with the caller's frame, as schedcheck saves it.
	 */
	if(RESCHED)
		schedcheck(i);
		opwld(i, Ldw, RA0);
		con(RELPC(patch[i - mod->prog + 1]), RA1);
		mem(Stw, O(Frame, lr), RA0, RA1);
		mem(Stw, O(Frame, fp), RA0, RFP);
		MOV_REG(RFP, RA0);
		bradis(brpc(i));
		break;
	case IRET:
		mem(Ldw, O(Frame, t), RFP, RA1);
		bramac(MacRET);
		break;
	case IFRAME:
		if(UXSRC(i->add) != SRC(AIMM)) {
			punt(i, SRCOP|DSTOP, optab[i->op]);
			break;
		}
		/* the type's number is the file's: tinit[] was written and type[] read wherever it said */
		if(i->s.imm < 0 || i->s.imm >= mod->ntype || mod->type[i->s.imm] == nil)
			urk("frame type");
		tinit[i->s.imm] = 1;
		con((uvlong)mod->type[i->s.imm], RA3);
		blmac(MacFRAM);	/* it sets R.PC if it must extend the stack */
		opwst(i, Stw, RA2);
		break;

	/* ---- Array Indexing ---- */
	case IINDW:
	case IINDF:
	case IINDL:
	case IINDB:
		opwld(i, Ldw, RA0);
		CMN_IMM(RA0, 1);
		faultif(EQ, MacBNDS);
		if(bflag)
			mem(Ldw, O(Array, len), RA0, RA2);
		mem(Ldw, O(Array, data), RA0, RA0);
		r = 0;
		switch(i->op) {
		case IINDL:
		case IINDF:
		case IINDW:
			r = 3;
			break;
		}
		if(UXDST(i->add) == DST(AIMM)) {
			if(bflag) {
				/*
				 * CMP (immediate) takes 12 bits: a negative
				 * or larger literal index (a[-1], a[5000])
				 * would be encoded into the wrong instruction.
				 * Sign-extended into a register it compares
				 * unsigned with the length like any other.
				 */
				if(i->d.imm >= 0 && i->d.imm < 4096)
					CMP_IMM(RA2, i->d.imm);
				else {
					con((uvlong)(vlong)i->d.imm, RCON);
					CMP_REG(RA2, RCON);
				}
				faultif(LS, MacBNDS);
			}
			{
				long off = (r > 0) ? ((long)i->d.imm << r) : i->d.imm;
				if(off >= 0 && off < 4096)
					ADD_IMM(RA0, RA0, off);
				else {
					con(off, RCON);
					ADD_REG(RA0, RA0, RCON);
				}
			}
		} else {
			opwst(i, Ldw, RA1);
			SXTW(RA1, RA1);	/* index is Dis int (32-bit) */
			if(bflag) {
				CMP_REG(RA2, RA1);
				faultif(LS, MacBNDS);
			}
			if(r > 0) {
				con(r, RCON);
				LSLV_REG(RA1, RA1, RCON);
			}
			ADD_REG(RA0, RA0, RA1);
		}
		mid(i, Stw, RA0);
		break;
	case IINDX:
		opwld(i, Ldw, RA0);
		CMN_IMM(RA0, 1);
		faultif(EQ, MacBNDS);
		opwst(i, Ldw, RA1);
		SXTW(RA1, RA1);	/* index is Dis int (32-bit) */
		if(bflag) {
			mem(Ldw, O(Array, len), RA0, RA2);
			CMP_REG(RA2, RA1);
			faultif(LS, MacBNDS);
		}
		mem(Ldw, O(Array, t), RA0, RA2);
		mem(Ldw, O(Array, data), RA0, RA0);
		mem(Ldw32, O(Type, size), RA2, RA2);
		MUL_REG(RA1, RA1, RA2);
		ADD_REG(RA0, RA0, RA1);
		mid(i, Stw, RA0);
		break;
	case IINDC:
		punt(i, SRCOP|DSTOP|THREOP, optab[i->op]);
		break;

	/* ---- Pointer Move ---- */
	case ITAIL:
		opwld(i, Ldw, RA0);
		CMN_IMM(RA0, 1);
		faultif(EQ, MacNIL);
		mem(Ldw, O(List, tail), RA0, RA1);
		goto movp;
	case IMOVP:
		opwld(i, Ldw, RA1);
		goto movp;
	case IHEADP:
		opwld(i, Ldw, RA0);
		CMN_IMM(RA0, 1);
		faultif(EQ, MacNIL);
		mem(Ldw, OA(List, data), RA0, RA1);
	movp:
		CMN_IMM(RA1, 1);
		{
			u32int *skip_colr = code;
			BCOND(EQ, 0);
			blmac(MacCOLR);
			PATCH_BCOND(skip_colr);
		}
		opwst(i, Lea, RA2);
		mem(Ldw, 0, RA2, RA0);
		mem(Stw, 0, RA2, RA1);
		blmac(MacFRP);
		break;

	/* ---- Head (scalar from list) ---- */
	case IHEADW:
	case IHEADL:
	case IHEADF:
		opwld(i, Ldw, RA0);
		CMN_IMM(RA0, 1);
		faultif(EQ, MacNIL);
		mem(Ldw, OA(List, data), RA0, RA0);
		opwst(i, Stw, RA0);
		break;
	case IHEADB:
		opwld(i, Ldw, RA0);
		CMN_IMM(RA0, 1);
		faultif(EQ, MacNIL);
		mem(Ldb, OA(List, data), RA0, RA0);
		opwst(i, Stb, RA0);
		break;

	/* ---- Memory Move ---- */
	case IHEADM:
		opwld(i, Ldw, RA1);
		CMN_IMM(RA1, 1);
		faultif(EQ, MacNIL);
		ADD_IMM(RA1, RA1, OA(List, data));
		movmem(i);
		break;
	case IMOVM:
		opwld(i, Lea, RA1);
		movmem(i);
		break;

	/* ---- Length ---- */
	case ILENA:
		opwld(i, Ldw, RA1);
		MOV_REG(RA0, XZR);
		CMN_IMM(RA1, 1);
		{
			u32int *skip = code;
			BCOND(EQ, 0);
			mem(Ldw, O(Array, len), RA1, RA0);
			PATCH_BCOND(skip);
		}
		opwst(i, Stw, RA0);
		break;
	case ILENC:
		opwld(i, Ldw, RA1);
		MOV_REG(RA0, XZR);
		CMN_IMM(RA1, 1);
		{
			u32int *skip = code;
			BCOND(EQ, 0);
			mem(Ldw32s, O(String, len), RA1, RA0);
			/* if len < 0, negate (Rune vs byte) */
			CMP_IMM(RA0, 0);
			{
				u32int *skip2 = code;
				BCOND(GE, 0);
				NEG_REG(RA0, RA0);
				PATCH_BCOND(skip2);
			}
			PATCH_BCOND(skip);
		}
		opwst(i, Stw, RA0);
		break;
	case ILENL:
		MOV_REG(RA0, XZR);
		opwld(i, Ldw, RA1);
		{
			u32int *loop, *done;
			loop = code;
			CMN_IMM(RA1, 1);
			done = code;
			BCOND(EQ, 0);
			mem(Ldw, O(List, tail), RA1, RA1);
			ADD_IMM(RA0, RA0, 1);
			{
				long off = (long)(loop - code);
				B_IMM(off);
			}
			PATCH_BCOND(done);
		}
		opwst(i, Stw, RA0);
		break;

	case INOP:
		break;
	}
}

/*
 * preamble — comvec entry/exit trampoline (allocated once).
 */
static int
preamble(void)
{
	ulong sz;
	u32int *start, *xpc_loc, *epilogue;

	if(comvec)
		return 1;

	sz = 64 * sizeof(u32int);
#ifdef INFERNO_NATIVE
	/*
	 * No mmap on bare metal, and no need for one: the kernel maps all
	 * RAM without PXN/UXN, so ordinary kernel memory is already
	 * executable. That is RWX everywhere -- a weaker posture than the
	 * hosted builds, which deliberately keep JIT pages off the heap
	 * (see the module-code site below). Making it W^X here means an
	 * executable-only pool and page-granular mappings; this port maps
	 * in 2MB blocks today.
	 */
	comvec = malloc(sz);
	if(comvec == nil)
		return 0;
#elif defined(APPLE_JIT)
	comvec = mmap(0, sz, PROT_READ|PROT_WRITE|PROT_EXEC,
			MAP_PRIVATE|MAP_ANON|MAP_JIT, -1, 0);
	if(comvec == MAP_FAILED) {
		comvec = nil;
		return 0;
	}
	pthread_jit_write_protect_np(0);
#else
	comvec = mmap(0, sz, PROT_READ|PROT_WRITE|PROT_EXEC,
			MAP_PRIVATE|MAP_ANON, -1, 0);
	if(comvec == MAP_FAILED) {
		comvec = nil;
		return 0;
	}
#endif

	code = (u32int*)comvec;
	start = code;

	/* Prologue: save callee-saved registers.
	 * Emit as raw encodings because SP (31) conflicts with XZR (31). */
	*code++ = 0xA9BD7BFD;	/* STP X29, X30, [SP, #-48]! */
	*code++ = 0x910003FD;	/* MOV X29, SP */
	*code++ = 0xA90157F4;	/* STP X20, X21, [SP, #16] */
	*code++ = 0xA9024FF6;	/* STP X22, X19, [SP, #32] */

	/* RREG = &R */
	LOADRREG();

	/* R.xpc = epilogue (placeholder, patched below) */
	xpc_loc = code;
	con(0ULL, RTA);
	mem(Stw, O(REG, xpc), RREG, RTA);

	/* Load VM state */
	mem(Ldw, O(REG, FP), RREG, RFP);
	mem(Ldw, O(REG, MP), RREG, RMP);
	mem(Ldw, O(REG, PC), RREG, RTA);
	BR_REG(RTA);

	/* Epilogue */
	epilogue = code;
	*code++ = 0xA9424FF6;	/* LDP X22, X19, [SP, #32] */
	*code++ = 0xA94157F4;	/* LDP X20, X21, [SP, #16] */
	*code++ = 0xA8C37BFD;	/* LDP X29, X30, [SP], #48 */
	RET_X30();

	/* Patch epilogue address */
	{
		u32int *save = code;
		code = xpc_loc;
		con((uvlong)epilogue, RTA);
		code = save;
	}

#ifdef INFERNO_NATIVE
	cacheiflush(start, sz);
#elif defined(APPLE_JIT)
	pthread_jit_write_protect_np(1);
	sys_icache_invalidate(start, sz);
#else
	segflush(start, sz);
#endif

	if(cflag > 3) {
		int k;
		print("preamble at %.8p (%ld words):\n", start, (long)(code - start));
		for(k = 0; k < code - start; k++)
			print("  %.8p  %.8ux\n", &start[k], start[k]);
	}
	return 1;
}

/*
 * Macro implementations.
 */
/*
 * Free-pointer macro: drop one reference to the heap cell in RA0.
 *
 * The shape is comp-amd64.c's, and the two things it gets right are
 * both load-bearing. The test is "ref == 1" BEFORE any decrement, and
 * the last-reference path does not store one: destroy() in heap.c
 * does its own --ref, so a macro that stored ref-1 first would hand
 * it a zero, the unsigned decrement would wrap, and the cell would
 * read as referenced for ever. And the flags the branch consumes are
 * set by the compare on the refcount, not left over from the nil
 * check. The previous version did SUB_IMM (which sets no flags) and
 * then BCOND(NE) on the nil check's flags, always NE for a non-nil
 * pointer, so rdestroy was unreachable and no compiled code ever ran
 * a destructor: a dropped fd stayed open until the collector found
 * it. Found by reading; confirmed by etherusb's #l handoff, whose
 * endpoint stayed "inuse" after fd = nil.
 */
static void
macfrp(void)
{
	u32int *nilcheck, *lastref;

	CMN_IMM(RA0, 1);		/* H is (void*)-1: nothing to count */
	nilcheck = code;
	BCOND(EQ, 0);

	mem(Ldw, O(Heap, ref) - sizeof(Heap), RA0, RA2);
	CMP_IMM(RA2, 1);
	lastref = code;
	BCOND(EQ, 0);

	/* ref > 1: one fewer, and done */
	SUB_IMM(RA2, RA2, 1);
	mem(Stw, O(Heap, ref) - sizeof(Heap), RA0, RA2);
	RET_X30();

	/* ref == 1: save state, let rdestroy take the last one */
	PATCH_BCOND(lastref);
	mem(Stw, O(REG, FP), RREG, RFP);
	mem(Stw, O(REG, s), RREG, RA0);
	mem(Stw, O(REG, st), RREG, 30);
	con((uvlong)rdestroy, RTA);
	BLR_REG(RTA);
	LOADRREG();
	mem(Ldw, O(REG, st), RREG, 30);
	mem(Ldw, O(REG, FP), RREG, RFP);
	mem(Ldw, O(REG, MP), RREG, RMP);

	PATCH_BCOND(nilcheck);
	RET_X30();
}

static void
maccolr(void)
{
	u32int *done;

	mem(Ldw, O(Heap, ref) - sizeof(Heap), RA1, RA0);
	ADD_IMM(RA0, RA0, 1);
	mem(Stw, O(Heap, ref) - sizeof(Heap), RA1, RA0);

	/* the running VM's colours, X20-relative: X20 is its Vm (interp.h) */
	mem(Ldw32, O(Heap, color) - sizeof(Heap), RA1, RA0);
	mem(Ldw32, O(Vm, vmutator), RREG, RA2);
	CMP_REG(RA0, RA2);
	done = code;
	BCOND(EQ, 0);

	con(propagator, RA2);
	mem(Stw32, O(Heap, color) - sizeof(Heap), RA1, RA2);
	con(1, RA0);
	mem(Stw32, O(Vm, vnprop), RREG, RA0);

	PATCH_BCOND(done);
	RET_X30();
}

static void
macret(void)
{
	u32int *notypelab, *nodestroylab, *nofplab, *nomrlab, *noreflab;
	u32int *linterp, *nolrlab;
	Inst dummy;

	CBZ_X(RA1, 0);
	notypelab = code - 1;

	mem(Ldw, O(Type, destroy), RA1, RA0);
	CBZ_X(RA0, 0);
	nodestroylab = code - 1;

	mem(Ldw, O(Frame, fp), RFP, RA2);
	CBZ_X(RA2, 0);
	nofplab = code - 1;

	mem(Ldw, O(Frame, mr), RFP, RA3);
	CBZ_X(RA3, 0);
	nomrlab = code - 1;

	mem(Ldw, O(REG, M), RREG, RA2);
	mem(Ldw, O(Heap, ref) - sizeof(Heap), RA2, RA3);
	SUB_IMM(RA3, RA3, 1);
	CBZ_X(RA3, 0);
	noreflab = code - 1;
	mem(Stw, O(Heap, ref) - sizeof(Heap), RA2, RA3);

	mem(Ldw, O(Frame, mr), RFP, RA1);
	mem(Stw, O(REG, M), RREG, RA1);
	mem(Ldw, O(Modlink, MP), RA1, RMP);
	mem(Stw, O(REG, MP), RREG, RMP);
	mem(Ldw32, O(Modlink, compiled), RA1, RA3);
	CBZ_X(RA3, 0);
	linterp = code - 1;

	/*
	 * Compiled: call destroy, jump to lr.  R.SP comes down to the
	 * frame before destroy runs, as OP(ret) does it, on all three
	 * paths here.  destroy can release the VM (closing a file in
	 * freeFD), and the collector on another thread then walks this
	 * Prog's frames up to R.SP (gc.c, rootset): left above, it walks
	 * the frame being destroyed and marks the cells already freed
	 * out of it, writing into the pool's free blocks.
	 */
	mem(Stw, O(REG, SP), RREG, RFP);
	BLR_REG(RA0);
	mem(Ldw, O(Frame, lr), RFP, RA1);
	mem(Ldw, O(Frame, fp), RFP, RFP);
	mem(Stw, O(REG, FP), RREG, RFP);
	BR_REG(RA1);

	/* Not compiled: return to interpreter */
	PATCH_BCOND(linterp);
	mem(Stw, O(REG, SP), RREG, RFP);
	BLR_REG(RA0);
	mem(Ldw, O(Frame, lr), RFP, RA1);
	mem(Ldw, O(Frame, fp), RFP, RFP);
	mem(Stw, O(REG, PC), RREG, RA1);
	mem(Stw, O(REG, FP), RREG, RFP);
	mem(Ldw, O(REG, xpc), RREG, RTA);
	BR_REG(RTA);

	/*
	 * No mr: a return within the module, which is every return of a
	 * recursive function. The module is the one running, so it is
	 * compiled and lr is native code: call destroy and jump to lr, as
	 * amd64's macret does. This used to punt to OP(ret) and re-enter
	 * through R.PC, a C call and a dispatch on every such return, and
	 * recursion ran no faster than the interpreter (#689). lr is
	 * tested before destroy is called, so the punt below never runs
	 * destroy twice.
	 */
	PATCH_BCOND(nomrlab);
	mem(Ldw, O(Frame, lr), RFP, RA1);
	CBZ_X(RA1, 0);
	nolrlab = code - 1;
	mem(Stw, O(REG, SP), RREG, RFP);
	BLR_REG(RA0);
	mem(Ldw, O(Frame, lr), RFP, RA1);
	mem(Ldw, O(Frame, fp), RFP, RFP);
	mem(Stw, O(REG, FP), RREG, RFP);
	BR_REG(RA1);

	/* Punt fallback */
	PATCH_BCOND(notypelab);
	PATCH_BCOND(nodestroylab);
	PATCH_BCOND(nofplab);
	PATCH_BCOND(noreflab);
	PATCH_BCOND(nolrlab);
	dummy.add = AXNON;
	punt(&dummy, TCHECK|NEWPC, optab[IRET]);
}

static void
maccase(void)
{
	u32int *out, *notlt, *notfound;

	mem(Ldw, 0, RA3, RA2);		/* count */
	MOV_REG(6, RA3);		/* save initial table in X6 */

	u32int *loop = code;
	CMP_IMM(RA2, 0);
	out = code;
	BCOND(LE, 0);

	con(1, RTA);
	LSRV_REG(RA0, RA2, RTA);	/* n2 = n >> 1 */
	con(3 * IBY2WD, RTA);
	MUL_REG(RCON, RA0, RTA);
	ADD_REG(RCON, RA3, RCON);	/* pivot = table + n2*3*IBY2WD */

	mem(Ldw, IBY2WD, RCON, RTA);
	CMP_REG(RA1, RTA);
	notlt = code;
	BCOND(GE, 0);
	MOV_REG(RA2, RA0);		/* n = n2 */
	{
		long off = (long)(loop - code);
		B_IMM(off);
	}

	PATCH_BCOND(notlt);
	mem(Ldw, 2 * IBY2WD, RCON, RTA);
	CMP_REG(RA1, RTA);
	notfound = code;
	BCOND(GE, 0);
	mem(Ldw, 3 * IBY2WD, RCON, RTA);
	BR_REG(RTA);			/* found! */

	PATCH_BCOND(notfound);
	ADD_IMM(RA3, RCON, 3 * IBY2WD);
	ADD_IMM(RA0, RA0, 1);
	SUB_REG(RA2, RA2, RA0);
	{
		long off = (long)(loop - code);
		B_IMM(off);
	}

	/* Default */
	PATCH_BCOND(out);
	mem(Ldw, 0, 6, RA2);
	con(3 * IBY2WD, RTA);
	MUL_REG(RA2, RA2, RTA);
	ADD_REG(6, 6, RA2);
	mem(Ldw, IBY2WD, 6, RTA);
	BR_REG(RTA);
}

static void
macmcal(void)
{
	u32int *notnil, *hasprog;

	CMN_IMM(RA0, 1);
	notnil = code;
	BCOND(NE, 0);

	/* RA0 == H: punt to rmcall */
	mem(Stw, O(REG, st), RREG, 30);
	mem(Stw, O(REG, FP), RREG, RA2);
	mem(Stw, O(REG, dt), RREG, RA0);
	con((uvlong)rmcall, RTA);
	BLR_REG(RTA);
	LOADRREG();
	mem(Ldw, O(REG, st), RREG, 30);
	mem(Ldw, O(REG, FP), RREG, RFP);
	mem(Ldw, O(REG, MP), RREG, RMP);
	RET_X30();

	PATCH_BCOND(notnil);
	mem(Ldw, O(Modlink, prog), RA3, RA1);
	CBNZ_X(RA1, 0);
	hasprog = code - 1;

	/* prog == nil: same punt */
	mem(Stw, O(REG, st), RREG, 30);
	mem(Stw, O(REG, FP), RREG, RA2);
	mem(Stw, O(REG, dt), RREG, RA0);
	con((uvlong)rmcall, RTA);
	BLR_REG(RTA);
	LOADRREG();
	/*
	 * back by the frame's lr, which rmcall left in R.PC: what X30 was,
	 * but when the module was replaced while the built-in waited
	 * (relink.c)
	 */
	mem(Ldw, O(REG, PC), RREG, 30);
	mem(Ldw, O(REG, FP), RREG, RFP);
	mem(Ldw, O(REG, MP), RREG, RMP);
	RET_X30();

	PATCH_BCOND(hasprog);
	MOV_REG(RFP, RA2);
	mem(Stw, O(REG, M), RREG, RA3);
	mem(Ldw, O(Heap, ref) - sizeof(Heap), RA3, RA1);
	ADD_IMM(RA1, RA1, 1);
	mem(Stw, O(Heap, ref) - sizeof(Heap), RA3, RA1);
	mem(Ldw, O(Modlink, MP), RA3, RMP);
	mem(Stw, O(REG, MP), RREG, RMP);
	mem(Ldw32, O(Modlink, compiled), RA3, RA1);
	CBNZ_X(RA1, 5);	/* skip 4 insns (Stw FP, Stw PC, Ldw xpc, BR xpc) to compiled path */
	/* Not compiled */
	mem(Stw, O(REG, FP), RREG, RFP);
	mem(Stw, O(REG, PC), RREG, RA0);
	mem(Ldw, O(REG, xpc), RREG, RTA);
	BR_REG(RTA);
	/* Compiled */
	BR_REG(RA0);
}

static void
macfram(void)
{
	u32int *expand;

	mem(Ldw, O(REG, SP), RREG, RA0);
	mem(Ldw32, O(Type, size), RA3, RA1);
	ADD_REG(RA0, RA0, RA1);
	mem(Ldw, O(REG, TS), RREG, RA1);
	CMP_REG(RA0, RA1);
	expand = code;
	BCOND(HS, 0);

	mem(Ldw, O(REG, SP), RREG, RA2);
	mem(Stw, O(REG, SP), RREG, RA0);
	mem(Stw, O(Frame, t), RA2, RA3);
	MOV_REG(RA0, XZR);
	mem(Stw, O(Frame, mr), RA2, RA0);
	/* Save RA2 (frame ptr) and LR before calling initialize */
	mem(Stw, O(REG, dt), RREG, RA2);
	mem(Stw, O(REG, st), RREG, 30);
	mem(Ldw, O(Type, initialize), RA3, RTA);
	BLR_REG(RTA);
	mem(Ldw, O(REG, st), RREG, 30);
	mem(Ldw, O(REG, dt), RREG, RA2);
	RET_X30();

	PATCH_BCOND(expand);
	mem(Stw, O(REG, s), RREG, RA3);
	mem(Stw, O(REG, FP), RREG, RFP);
	mem(Stw, O(REG, st), RREG, 30);
	/*
	 * R.PC for extend, whose allocation refused raises "out of memory"
	 * and is looked for at R.PC (stale, another frame's handler took
	 * it: comp-amd64.c framepc). The return address is inside the
	 * IFRAME or MFRAME that called, as good to the handler as punt's
	 * next instruction, and stored here, on the rare path: stored
	 * before every call it cost recursive calls 6% (jitbench2's fib
	 * on the native kernel under -icount).
	 */
	mem(Stw, O(REG, PC), RREG, 30);
	con((uvlong)extend, RTA);
	BLR_REG(RTA);
	LOADRREG();
	mem(Ldw, O(REG, st), RREG, 30);
	mem(Ldw, O(REG, FP), RREG, RFP);
	mem(Ldw, O(REG, s), RREG, RA2);
	mem(Ldw, O(REG, MP), RREG, RMP);
	RET_X30();
}

static void
macmfra(void)
{
	mem(Stw, O(REG, s), RREG, RA3);
	mem(Stw, O(REG, d), RREG, RA0);
	mem(Stw, O(REG, FP), RREG, RFP);
	mem(Stw, O(REG, st), RREG, 30);
	con((uvlong)rmfram, RTA);
	BLR_REG(RTA);
	LOADRREG();
	mem(Ldw, O(REG, st), RREG, 30);
	mem(Ldw, O(REG, FP), RREG, RFP);
	mem(Ldw, O(REG, MP), RREG, RMP);
	RET_X30();
}

static void
macrelq(void)
{
	/* Save LR (set by BL in schedcheck) as R.PC.
	 * On re-entry after reschedule, comvec jumps to R.PC,
	 * which is the comparison code — not past the branch.
	 */
	mem(Stw, O(REG, PC), RREG, 30);	/* R.PC = LR (X30) */
	mem(Stw, O(REG, MP), RREG, RMP);
	mem(Ldw, O(REG, xpc), RREG, RTA);
	BR_REG(RTA);
}

/*
 * The fault macros.  Reached by faultif's BL from inside the faulting
 * instruction, so X30 is a PC in that instruction: handler() takes
 * R.PC as a return address, subtracts one and lands inside it.  R.FP
 * is stored too, as the riscv64 JIT does, so the search starts from
 * the frame the fault is in.
 */
static void
macfault(void (*fn)(void))
{
	mem(Stw, O(REG, FP), RREG, RFP);
	mem(Stw, O(REG, PC), RREG, 30);	/* R.PC = LR (X30) */
	con((uvlong)fn, RTA);
	BLR_REG(RTA);
	*code++ = 0xD4200000;	/* BRK #0: fn raises, it does not return */
}

static void
macbounds(void)
{
	macfault(bounds);
}

static void
maczdiv(void)
{
	macfault(zdiv);
}

static void
macnil(void)
{
	macfault(nilref);
}

/*
 * comi / comd — type initializer and destroyer.
 */
void
comi(Type *t)
{
	int i, j, m, c;

	con((uvlong)H, RA0);
	for(i = 0; i < t->np; i++) {
		c = t->map[i];
		j = i * 8 * (int)sizeof(WORD*);
		for(m = 0x80; m != 0; m >>= 1) {
			if(c & m)
				mem(Stw, j, RA2, RA0);
			j += sizeof(WORD*);
		}
	}
	RET_X30();
}

void
comd(Type *t)
{
	int i, j, m, c;
	uvlong macfrp_addr;

	/*
	 * Use absolute addressing (con + BLR) instead of relative BL
	 * for calling MacFRP.  typecom() allocates a separate mmap buffer
	 * which can be >128MB from the module's code buffer, exceeding
	 * the ARM64 BL instruction's ±128MB PC-relative range.
	 */
	macfrp_addr = (uvlong)IA(macro, MacFRP);

	mem(Stw, O(REG, dt), RREG, 30);
	for(i = 0; i < t->np; i++) {
		c = t->map[i];
		j = i * 8 * (int)sizeof(WORD*);
		for(m = 0x80; m != 0; m >>= 1) {
			if(c & m) {
				mem(Ldw, j, RFP, RA0);
				con(macfrp_addr, RTA);
				BLR_REG(RTA);
			}
			j += sizeof(WORD*);
		}
	}
	mem(Ldw, O(REG, dt), RREG, 30);
	RET_X30();
}

/*
 * Worst-case instructions comi() + comd() emit per pointer slot: a mem()
 * that may need its offset materialised, a con() of a 64-bit address, and
 * a BLR.  24 leaves headroom over the ~16 they actually take.
 */
#define TYPECOM_FIXED	64
#define TYPECOM_PERPTR	24
#define TYPECOM_SLACK	1024

#define Typejithdr	16	/* the mapping's length, in front of a type's code; keeps the code 16-aligned */

/* a type whose code typecom could not make for want of memory: compile fails, the module interpreted */
static int typecomfailed;

void
typecom(Type *t)
{
	int n;
	u32int *tmp, *start;
	ulong sz, need;

	if(t == nil || t->initialize != 0)
		return;

	/*
	 * The scratch buffer must hold every instruction comi() and comd() can
	 * emit for this type.  It used to be a fixed 4096 words, which a type
	 * with a large pointer map overruns: both walk t->map's t->np bytes, so
	 * up to t->np*8 pointer slots, and comd() alone emits a mem(), a con()
	 * of the MacFRP address and a BLR per slot.  /dis/limbo.dis carries a
	 * type with np=542.  The overrun scribbled past a heap buffer
	 * (INFR-421; the amd64 side of the same defect faulted outright).
	 */
	if(t->np < 0 || (uvlong)t->np * 8 * TYPECOM_PERPTR > 16*1024*1024)
		{ typecomfailed = 1; return; }
	need = TYPECOM_FIXED + (ulong)t->np * 8 * TYPECOM_PERPTR;

	tmp = mallocz((need + TYPECOM_SLACK) * sizeof(u32int), 0);
	if(tmp == nil)
		{ typecomfailed = 1; return; }

	code = tmp;
	comi(t);
	n = code - tmp;
	code = tmp;
	comd(t);
	n += code - tmp;

	/*
	 * If this trips, the bound is wrong for the current generators.  The
	 * slack keeps us inside the buffer, so fail loudly rather than corrupt
	 * whatever follows it.
	 */
	if((ulong)n > need) {
		free(tmp);
		print("typecom: emitted %d > bound %lud for np=%d\n", n, need, t->np);
		error(exCompile);
	}
	free(tmp);

	/*
	 * The code is a mapping of its own, and a mapping is unmapped by
	 * length, which Type does not carry: so the length goes in a header
	 * in front of the code, where freetypejit() finds it.
	 */
	sz = n * sizeof(u32int) + Typejithdr;

	/*
	 * No memory for it is a compile that fails, like the two above:
	 * these three returned as though the type had its code, the
	 * module was compiled, and its frame instruction called the
	 * type's initialize, which was nil.
	 */
#ifdef INFERNO_NATIVE
	start = malloc(sz);
	if(start == nil)
		{ typecomfailed = 1; return; }
#elif defined(APPLE_JIT)
	start = mmap(0, sz, PROT_READ|PROT_WRITE|PROT_EXEC,
			MAP_PRIVATE|MAP_ANON|MAP_JIT, -1, 0);
	if(start == MAP_FAILED)
		{ typecomfailed = 1; return; }
	pthread_jit_write_protect_np(0);
#else
	start = mmap(0, sz, PROT_READ|PROT_WRITE|PROT_EXEC,
			MAP_PRIVATE|MAP_ANONYMOUS, -1, 0);
	if(start == MAP_FAILED)
		{ typecomfailed = 1; return; }
#endif

	*(ulong*)start = sz;
	code = (u32int*)((uchar*)start + Typejithdr);
	t->initialize = code;
	comi(t);
	t->destroy = code;
	comd(t);

#ifdef INFERNO_NATIVE
	cacheiflush(start, sz);
#elif defined(APPLE_JIT)
	pthread_jit_write_protect_np(1);
	sys_icache_invalidate(start, sz);
#else
	segflush(start, sz);
#endif

	if(cflag > 3)
		print("typ= %.8p %4d i %.8p d %.8p asm=%lud\n",
			t, t->size, t->initialize, t->destroy, sz);
}

static void
patchex(Module *m, ulong *p)
{
	Handler *h;
	Except *e;

	if((h = m->htab) == nil)
		return;
	for( ; h->etab != nil; h++) {
		h->pc1 = p[h->pc1] * sizeof(u32int);
		h->pc2 = p[h->pc2] * sizeof(u32int);
		for(e = h->etab; e->s != nil; e++)
			if(e->pc != (ulong)-1)
				e->pc = p[e->pc] * sizeof(u32int);
		if(e->pc != (ulong)-1)
			e->pc = p[e->pc] * sizeof(u32int);
	}
}

/*
 * Release a type's compiled initialize/destroy code: a mapping, with
 * its length in the header typecom() put in front of it.
 */
void
freetypejit(Type *t)
{
	uchar *base;

	if(t == nil || t->initialize == nil)
		return;
	base = (uchar*)t->initialize - Typejithdr;
#ifdef INFERNO_NATIVE
	free(base);		/* typecom() took it from the pool: there is no mmap in a kernel */
#else
	munmap(base, *(ulong*)base);
#endif
	t->initialize = nil;
	t->destroy = nil;
}

/*
 * Release a compiled module's executable text.  Called from freemod()
 * when the module's last reference goes away (INFR-421).  Without it
 * every compiled module's mapping leaked for the life of the process.
 */
void
freejitcode(void *p, ulong size)
{
	if(p == nil || size == 0)
		return;
#ifdef INFERNO_NATIVE
	/* the text came from malloc: see the allocation sites above */
	USED(size);
	free(p);
#else
	munmap(p, size);
#endif
}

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
	free(comptmp);
	comptmp = nil;
	if(base != nil && codesize != 0) {
#ifdef INFERNO_NATIVE
		free(base);
#else
#ifdef APPLE_JIT
		pthread_jit_write_protect_np(1);
#endif
		munmap(base, codesize);
#endif
	}
	base = nil;
	codesize = 0;
	mod = nil;
	compiledone();
}

/*
 * For libcompile's error label (emu/port/discall.c, os/port/discall.c):
 * the code generator raises for an instruction it will not compile, and
 * a fault in it is raised too.  compile() has no label of its own, so
 * what it had allocated stayed allocated, and incompile stayed set: the
 * next compile, of any module, panicked on it.
 */
void
compileabort(void)
{
	compclean();
}

int
compile(Module *m, int size, Modlink *ml)
{
	Link *l;
	Modl *e;
	int i, n;
	u32int *s, *tmp;
	ulong tmpsize;

	/*
	 * #635 tripwires. The compiler's state -- base, patch, mod, code
	 * -- is static: a second compile() entered before the first has
	 * returned would relocate the first module's entries with the
	 * second's tables, and every compiled address is base+patch[idx],
	 * so a wrong table gives exactly the "prog - 1" the board keeps
	 * printing (patch[idx] read as all-ones). Say so at once.
	 */
	if(incompile)
		panic("compile: re-entered while compiling %s (this: %s)", mod? mod->name : "?", m->name);
	compclean();
	incompile = 1;
	mod = m;
	toofar = 0;
	patch = mallocz((size + 1) * sizeof(*patch), 0);
	tinit = malloc(m->ntype * sizeof(*tinit));
	/* Pass 0 generates each instruction, then each macro, into tmp
	 * from its start to measure it, so tmp holds one at a time and its
	 * size does not depend on the module's (upstream's is 4096 words).
	 * One that does not fit is caught below. */
	tmpsize = 8192;
	comptmp = malloc(tmpsize * sizeof(u32int));
	tmp = comptmp;
	if(tinit == nil || patch == nil || tmp == nil)
		goto bad;

	if(!preamble())
		goto bad;

	n = 0;
	pass = 0;
	nlit = 0;

	if(cflag > 3) {
		print("compile: entry=%.8p prog=%.8p idx=%ld size=%d\n",
			m->entry, m->prog, (long)(m->entry - m->prog), size);
		print("  &m->entry=%.8p &m->ext[0].u.pc=%.8p\n",
			&m->entry, &m->ext[0].u.pc);
	}

	for(i = 0; i < size; i++) {
		codeoff = n;
		code = tmp;
		comp(&m->prog[i]);
		if(code - tmp >= (int)tmpsize) {
			print("JIT: instruction %d overflow tmp buffer (%lud >= %lud)\n",
				i, (ulong)(code - tmp), tmpsize);
			goto bad;
		}
		patch[i] = n;
		n += code - tmp;
		/* Check for total size overflow before continuing */
		if(n > 16*1024*1024) {
			print("JIT: module too large for compilation (%d instructions)\n", n);
			goto bad;
		}
	}
	patch[size] = n;	/* sentinel: one past last Dis instruction */

	/* BRK trap: catch fall-through from last instruction into macros */
	n++;

	for(i = 0; i < nelem(mactab); i++) {
		codeoff = n;
		code = tmp;
		mactab[i].gen();
		if(code - tmp >= (int)tmpsize) {
			print("JIT: macro %d overflow tmp buffer (%lud >= %lud)\n",
				i, (ulong)(code - tmp), tmpsize);
			goto bad;
		}
		macro[mactab[i].idx] = n;
		n += code - tmp;
	}

	/* Add 25% safety margin on literal pool for Phase 0/1 divergence */
	codesize = n * sizeof(u32int) + (nlit + nlit/4 + 16) * sizeof(ulong);

	/* Round up to page boundary + guard page for safety */
	{
		ulong pagesz = 16384;	/* ARM64 macOS uses 16KB pages */
		codesize = (codesize + pagesz - 1) & ~(pagesz - 1);
		codesize += pagesz;	/* extra guard page */
	}

#ifdef INFERNO_NATIVE
	base = malloc(codesize);
	if(base == nil)
		goto bad;
#elif defined(APPLE_JIT)
	base = mmap(0, codesize, PROT_READ|PROT_WRITE|PROT_EXEC,
			MAP_PRIVATE|MAP_ANON|MAP_JIT, -1, 0);
	if(base == MAP_FAILED) {
		base = nil;
		goto bad;
	}
	pthread_jit_write_protect_np(0);
#else
	/* Use mmap for JIT code: heap no longer has PROT_EXEC */
	base = mmap(0, codesize, PROT_READ|PROT_WRITE|PROT_EXEC,
			MAP_PRIVATE|MAP_ANONYMOUS, -1, 0);
	if(base == MAP_FAILED) {
		base = nil;
		goto bad;
	}
#endif

	{
		static int ncompiled;
		ncompiled++;
		if(cflag > 3)
			print("[%d] dis=%5d arm64=%5d mmap=%5lud base=%.8p end=%.8p lit=%.8p: %s\n",
				ncompiled, size, n, (ulong)codesize,
				(void*)base, (void*)(base + n), (void*)litpool, m->name);
	}

	pass = 1;
	nlit = 0;
	/*
	 * The literals are 8 bytes each and C reads them through the
	 * addresses stored in R.s and R.d: the pool starts on an 8-byte
	 * boundary.  After an odd number of instructions it was 4 off.
	 * There is room: the pool is sized with 16 entries to spare.
	 */
	litpool = (ulong*)(base + ((n + 1) & ~1));
	litlimit = (ulong*)((uchar*)base + codesize);
	code = base;
	n = 0;
	codeoff = 0;

	for(i = 0; i < size; i++) {
		s = code;
		comp(&m->prog[i]);
		if(patch[i] != n) {
			print("%3d %D\n", i, &m->prog[i]);
			print("%lud != %d\n", patch[i], n);
			urk("phase error");
		}
		n += code - s;
		if(cflag > 4) {
			print("%3d %D\n", i, &m->prog[i]);
			das(s, code - s);
		}
	}

	/* BRK trap: catch fall-through from last instruction into macros */
	*code++ = 0xd4200000;	/* BRK #0 */
	n++;
	if(cflag > 4)
		print("TRAP:\n");

	for(i = 0; i < nelem(mactab); i++) {
		s = code;
		mactab[i].gen();
		if(macro[mactab[i].idx] != n) {
			print("mac phase err: %lud != %d\n", macro[mactab[i].idx], n);
			urk("phase error");
		}
		n += code - s;
		if(cflag > 4) {
			print("%s:\n", mactab[i].name);
			das(s, code - s);
		}
	}

	if(toofar) {
		print("JIT: %s: a conditional branch over more than 1MB of code\n", m->name);
		goto bad;
	}

	if(cflag > 3)
		print("A: mod->entry=%.8p\n", mod->entry);
	/*
	 * A module's exported global data -- the ".mp" link, which the
	 * compiler emits with pc -1 and load.c admits as a sentinel -- is
	 * not code and has no entry in patch[]: relocating it read
	 * patch[-1], the pool word before the array, and gave the link
	 * base + whatever that was, which for a block header is often
	 * all-ones, so base - 1. That is the "misaligned R.PC = prog - 1"
	 * of #635, found by the tripwire below on the board: "compile IP:
	 * export .mp pc index -1". The sentinel stays a sentinel.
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
		if(l->u.pc - m->prog == -1){
			l->u.pc = (Inst*)-1;
			typecom(l->frame);
			continue;
		}
		if(l->u.pc - m->prog < 0 || l->u.pc - m->prog > size)
			panic("compile %s: export %s pc index %ld outside 0..%d (already relocated?)",
				m->name, l->name, (long)(l->u.pc - m->prog), size);
		l->u.pc = (Inst*)RELPC(patch[l->u.pc - m->prog]);
		typecom(l->frame);
	}
	if(cflag > 3)
		print("B: mod->entry=%.8p\n", mod->entry);
	if(ml != nil) {
		e = &ml->links[0];
		for(i = 0; i < ml->nlinks; i++) {
			if(e->u.pc - m->prog == -1){
				e->u.pc = (Inst*)-1;
				typecom(e->frame);
				e++;
				continue;
			}
			if(e->u.pc - m->prog < 0 || e->u.pc - m->prog > size)
				panic("compile %s: link %d pc index %ld outside 0..%d (already relocated?)",
					m->name, i, (long)(e->u.pc - m->prog), size);
			e->u.pc = (Inst*)RELPC(patch[e->u.pc - m->prog]);
			typecom(e->frame);
			e++;
		}
	}
	if(cflag > 3)
		print("C: mod->entry=%.8p\n", mod->entry);
	for(i = 0; i < m->ntype; i++) {
		if(tinit[i] != 0)
			typecom(m->type[i]);
	}
	if(cflag > 3)
		print("D: mod->entry=%.8p\n", mod->entry);

	patchex(m, patch);

	if(cflag > 3)
		print("E: mod->entry=%.8p\n", mod->entry);
	{
		long eidx = mod->entry - mod->prog;
		if(cflag > 3)
			print("setting entry: eidx=%ld RELPC=%.8p\n",
				eidx, (void*)RELPC(patch[eidx]));
		m->entry = (Inst*)RELPC(patch[eidx]);
	}
	/*
	 * the code's offsets in bytes, as pc2dispc reads them (the profiler,
	 * a Prog's stack): they were counted in instructions
	 */
	for(i = 0; i <= size; i++)
		patch[i] *= sizeof(u32int);
	m->pctab = patch;

#ifdef INFERNO_NATIVE
	/*
	 * The icache maintenance is load-bearing on real silicon and
	 * invisible under emulation: QEMU's TCG does not model split
	 * I/D caches, so a JIT that skips this works perfectly in QEMU
	 * and executes stale instructions on a Cortex-A53. Any change
	 * here has to be validated on the board.
	 */
	cacheiflush(base, codesize);
#elif defined(APPLE_JIT)
	pthread_jit_write_protect_np(1);
	sys_icache_invalidate(base, codesize);
#else
	segflush(base, codesize);
#endif

	if(cflag > 3) {
		long eidx;
		print("code at %.8p: %.8ux %.8ux %.8ux %.8ux\n",
			base, base[0], base[1], base[2], base[3]);
		print("before entry: mod->entry=%.8p mod->prog=%.8p\n",
			mod->entry, mod->prog);
		eidx = mod->entry - mod->prog;
		print("entry idx=%ld patch[0]=%lud\n", eidx, patch[0]);
	}

	free(m->prog);
	m->prog = (Inst*)base;
	m->jitsize = codesize;
	m->compiled = 1;
	patch = nil;	/* the module's now: its pctab */
	base = nil;	/* and its text */
	codesize = 0;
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
