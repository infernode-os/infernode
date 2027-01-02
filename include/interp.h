typedef uchar		BYTE;		/* 8  bits */
/*
 * WORD and UWORD are now architecture-specific (intptr/uintptr).
 * On 64-bit systems like ARM64, these are 64 bits to match pointer size.
 * This follows the inferno64 pattern for 64-bit Dis VM support.
 */
typedef intptr		WORD;		/* pointer-sized signed int */
typedef uintptr		UWORD;		/* pointer-sized unsigned int */
typedef vlong		LONG;		/* 64 bits */
typedef uvlong		ULONG;		/* 64 bits */
typedef double		REAL;		/* 64 double IEEE754 */
typedef short		SHORT;		/* 16 bits */
typedef float		SREAL;		/* 32 float IEEE754 */

enum ProgState
{
	Palt,				/* blocked in alt instruction */
	Psend,				/* waiting to send */
	Precv,				/* waiting to recv */
	Pdebug,				/* debugged */
	Pready,				/* ready to be scheduled */
	Prelease,			/* interpreter released */
	Pexiting,			/* exit because of kill or error */
	Pbroken,			/* thread crashed */
};

enum
{
	propagator	= 3,		/* gc marking color */

	PRNSIZE	= 1024,
	BIHASH	= 23,
	PQUANTA	= 2048,	/* prog time slice */

	/* STRUCTALIGN is the unit to which the compiler aligns structs. */
	/* It really should be defined somewhere else */
	STRUCTALIGN = sizeof(int)	/* must be >=2 because of Strings */
};

enum
{
	/* Prog and Progs flags */
	Ppropagate = 1<<0,	/* propagate exceptions within group */
	Pnotifyleader = 1<<1,	/* send exceptions to group leader */
	Prestrict = 1<<2,	/* enforce memory limits */
	Prestricted = 1<<3,
	Pkilled = 1<<4,
	Pkillmark = 1<<6,	/* Prog alone: one of a killer's that kills by user (killsome) */
	Pbadpc = 1<<7,		/* #635: reported once by vmachine's queue scan */
	Pprivatemem = 1<<5	/* keep heap and stack private */
};

typedef struct Alt	Alt;
typedef struct Channel	Channel;
typedef struct Progq	Progq;
typedef struct Import	Import;
typedef struct Runtab	Runtab;
typedef struct ILock	ILock;
typedef struct Inst	Inst;
typedef struct Module	Module;
typedef struct Modlink	Modlink;
typedef struct Modl	Modl;
typedef struct Type	Type;
typedef struct Prog	Prog;
typedef struct Progs	Progs;
typedef struct Heap	Heap;
typedef struct Link	Link;
typedef struct List	List;
typedef struct Array	Array;
typedef struct String	String;
typedef union  Linkpc	Linkpc;
typedef struct REG	REG;
typedef struct Frame	Frame;
typedef union  Stkext	Stkext;
typedef struct Atidle	Atidle;
typedef struct Altc	Altc;
typedef struct Except Except;
typedef struct Carry Carry;
typedef struct Made Made;
typedef struct Place Place;
typedef struct Places Places;
typedef struct Handler Handler;
typedef struct Vm Vm;
typedef struct Pool Pool;

/*
 * R, the running VM's registers.
 *
 * On the native arm64 kernel each core's Mach holds, at offset 0, a
 * pointer to the registers of the VM whose process that core is
 * running (m is x28 there, os/arm64/dat.h), so R is one load from x28
 * -- the same cost as the global it replaces -- and the JIT keeps it in
 * X20 as before. That is what lets more than one VM run at once (#944).
 * The asm is not volatile on purpose: the value is the running
 * process's VM, which does not change while it runs, so a copy cached
 * across a preemption and a move to another core is still right. (What
 * must never be cached is x28 itself; this reads through it in the
 * same instruction.)
 *
 * Elsewhere -- the hosted emulator, the RISC-V kernel -- R is a global.
 */
#if defined(__aarch64__) && !__STDC_HOSTED__	/* the native kernel: -ffreestanding */
#define	VMREGPERMACH
static inline REG*
_vmreg(void)
{
	REG *r;

	__asm__("ldr %0, [x28]" : "=r"(r));
	return r;
}
#define	R	(*_vmreg())
#define	VM	((Vm*)_vmreg())	/* R is a Vm's first member */
#define	OPARGS	REG *Rp		/* an op's and a decoder's parameter: libinterp/opreg.h */
#define	OPCALL	Rp
#define	OPCALLR	(&R)		/* the same, from outside an op */
#else
#define	R	(vm0.reg)
#define	VM	(&vm0)
#define	OPARGS	void
#define	OPCALL
#define	OPCALLR
#endif

struct ILock
{
	int	lk;
	int	pid;
	void*	ql;
};

struct Frame
{
	Inst*		lr;	/* REGLINK isa.h */
	uchar*		fp;	/* REGFP */
	Modlink*	mr;	/* REGMOD */
	Type*		t;	/* REGTYPE */
};

union Stkext
{
	uchar	stack[1];
	struct {
		Type*	TR;
		uchar*	SP;
		uchar*	TS;
		uchar*	EX;
		union {
			uchar	fu[1];
			Frame	fr[1];
		} tos;
	} reg;
};

struct Array
{
	WORD	len;
	Type*	t;
	Array*	root;
	uchar*	data;
};

struct List
{
	List*	tail;
	Type*	t;
	WORD	data[1];
};

struct Channel
{
	Array*	buf;		/* For buffered channels - must be first */
	Progq*	send;		/* Queue of progs ready to send */
	Progq*	recv;		/* Queue of progs ready to receive */
	void*	aux;		/* Rock for devsrv */
	void	(*mover)(OPARGS);	/* Data mover: an op (libinterp/opreg.h) */
	union {
		WORD	w;
		Type*	t;
	} mid;
	int	front;	/* Front of buffered queue */
	int	size;		/* Number of data items in buffered queue */
};

struct Progq
{
	Prog*	prog;
	Progq*	next;
};
	
struct String
{
	int	len;		/* string length */
	int	max;		/* maximum length in representation */
	char*	tmp;
	union {
	#define	Sascii	data.ascii
	#define Srune	data.runes
		char	ascii[STRUCTALIGN];	/* string.c relies on having extra space (eg, in string2c) */
		Rune	runes[1];
	}data;	
};

union Linkpc
{
	void	(*runt)(void*);
	Inst*	pc;
};

#ifndef SIGDLEN
#define SIGDLEN		32	/* isa.h's, for the files that include this without it */
#endif

struct Link
{
	int	sig;
	Type*	frame;
	Linkpc	u;
	char	*name;
	uchar	*dig;		/* SIGDLEN bytes, the digest of the type's text; nil if the module has none */
};

/*
 * A builtin module's functions, as limbo -t writes them.
 */
struct Runtab
{
	char	*name;
	long	sig;
	void	(*fn)(void*);
	int	size;
	int	np;
	uchar	map[16];
	uchar	dig[SIGDLEN];
};

typedef union	Adr	Adr;
union Adr
{
	WORD	imm;
	WORD	ind;
	Inst*	ins;
	struct {
		ushort	f;	/* First indirection */	
		ushort	s;	/* Second indirection */
	} i;
};

struct Inst
{
	uchar	op;
	uchar	add;
	ushort	reg;
	Adr	s;
	Adr	d;
};

struct Altc
{
	Channel*	c;
	void*		ptr;
};

struct Alt
{
	WORD	nsend;	/* Must match IBY2WD in limbo compiler (pointer-sized) */
	WORD	nrecv;	/* Must match IBY2WD in limbo compiler (pointer-sized) */
	Altc	ac[1];
};

/*
 * A Type made at boot -- the static ones in heap.c and those the builtin
 * modules make in their init -- is shared by every VM, and its ref is
 * bumped by all of them without a lock. It starts at Permref, which no
 * number of lost updates brings to zero, so it is never freed and the
 * races cost nothing (#944). Types a module makes when it is loaded
 * belong to one VM and count as ever.
 */
enum { Permref = 1<<30 };
extern	int	typesperm;	/* dtype() makes permanent types while set: boot */

struct Type
{
	int	ref;
	void	(*free)(Heap*, int);
	void	(*mark)(Type*, void*);
	int	size;
	int	np;
	void*	destroy;
	void*	initialize;
	uchar	map[STRUCTALIGN];
};

struct REG
{
	Inst*		PC;		/* Program counter */
	uchar*		MP;		/* Module data */
	uchar*		FP;		/* Frame pointer */
	uchar*		SP;		/* Stack pointer */
	uchar*		TS;		/* Top of allocated stack */
	uchar*		EX;		/* Extent register */
	Modlink*	M;		/* Module */
	int		IC;		/* Instruction count for this quanta */
	Inst*		xpc;		/* Saved program counter */
	void*		s;		/* Source */
	void*		d;		/* Destination */
	void*		m;		/* Middle */
	WORD		t;		/* Middle temporary */
	WORD		st;		/* Source temporary */
	WORD		dt;		/* Destination temporary */
};

/*
 * A Dis VM (#944): its registers and its collector. There is one,
 * vm0, so far.
 *
 * reg, which R names, must stay first. The core's Mach.vmreg and the JIT's X20 point at a
 * Vm and use it as the REG, and the JIT reaches the collector's colours
 * the same way, as X20 plus an offset: mutator is stamped on what the
 * write barrier touches and nprop set when it propagates, so the barrier
 * costs no more than it did against globals.
 *
 * mutator, nprop, gccolor, gchalt and the collector's counters are
 * macros for the running VM's (below; the fields are v-prefixed so the
 * macros do not rewrite them); the rest of the collector's
 * state is private to gc.c.
 */
struct Vm
{
	REG	reg;		/* R: first, see above */
	int	vmutator;	/* colour the mutator allocates and marks with */
	int	vnprop;		/* something was coloured propagator this pass */
	int	vgccolor;	/* the epoch: mutator, marker and sweeper rotate from it */
	int	vgchalt;		/* rungc does nothing (devbench) */
	int	marker;
	int	sweeper;
	int	quanta;		/* blocks to sweep each time slice */
	int	gce, gct;	/* sweep efficiency, which sets quanta */
	int	visit;
	void*	gcbase;		/* gc.c's walk of the heap pool: Bhdr* */
	void*	gclimit;
	void*	gcptr;		/* os/port/alloc.c moves it past a block it frees */
	ulong	vgcnruns, vgcsweeps, vgcbroken, vgchalted, vgcepochs;
	uvlong	vgcdestroys, vgcinspects;
	void*	ptrtab[32];	/* Heap the C side holds, which the collector must mark: gc.c, ptradd */
	void*	ptrfree;
	Pool*	vheap;		/* the pool its Dis objects live in: no other VM's sweeper ever walks it */
	Module*	vmodules;	/* the modules loaded into it */
	ulong	nlists;		/* how many there have been: Module.lid */
	Modlink*	vretpending;	/* the module OP(ret) is holding for release: xec.c */
	void*	vsched;		/* its scheduler: the interpreter token, run queue and Progs (os/port/dis.c) */
	Heap**	dq;		/* destroy()'s queue of what is too deep to destroy now: heap.c */
	int	ndq, dqlen, ddepth;
	int	markdepth;	/* markheap()'s recursion: gc.c */
	int	id;		/* its number: /dev/vm/<id> */
	int	ready;		/* its builtin modules are registered */
};
enum { MAXVM = 4 };	/* Dis VMs: one a core on the Pi (#944); os/port/dis.c */
extern	Vm	vm0;
extern	void	vmbuiltins(void);
#define	mutator		(VM->vmutator)
#define	nprop		(VM->vnprop)
#define	gccolor		(VM->vgccolor)
#define	gchalt		(VM->vgchalt)
#define	gcnruns		(VM->vgcnruns)
#define	gcsweeps	(VM->vgcsweeps)
#define	gcbroken	(VM->vgcbroken)
#define	gchalted	(VM->vgchalted)
#define	gcepochs	(VM->vgcepochs)
#define	gcdestroys	(VM->vgcdestroys)
#define	gcinspects	(VM->vgcinspects)
#define	heapmem		(VM->vheap)
#define	modules		(VM->vmodules)
#define	retpending	(VM->vretpending)
extern	Pool*	heappool;	/* vm0's heap pool (os/port/alloc.c, emu/port/alloc.c) */

struct Progs
{
	int	id;
	int	flags;
	Progs*	parent;
	Progs*	child;
	Progs*	sib;
	Prog*	head;	/* live group leader is at head */
	Prog*	tail;
};

struct Prog
{
	REG		reg;		/* Register set (R is the running VM's; see interp.h) */
	Vm*		vm;		/* the VM it runs in, for ever (#944) */
	Vm*		curvm;		/* the VM whose interpreter it is under now: vm, or another while inside a file that VM serves; see killprog */
	Prog*		link;		/* Run queue */
	Channel*		chan;	/* Channel pointer */
	void*		ptr;		/* Channel data pointer */
	enum ProgState	state;		/* Scheduler state */
	char*		kill;		/* Set if prog should error */
	char*		killstr;	/* kill string buffer when needed */
	int		pid;		/* unique Prog id */
	int		quanta;		/* time slice */
	ulong	ticks;		/* time used */
	int		flags;		/* error recovery flags */
	int		ranout;		/* ran its last slice out: the next is timed (emu vmachine) */
	Prog*		prev;
	Prog*		next;
	Prog*	pidlink;	/* next in pid hash chain */
	Progs*	group;	/* process group */
	Prog*	grpprev;	/* previous group member */
	Prog*	grpnext;	/* next group member */
	void*	exval;	/* current exception */
	char*	exstr;	/* last exception */
	void		(*addrun)(Prog*);
	void		(*xec)(Prog*);

	void*		osenv;
};

struct Module
{
	int	ref;		/* Use count */
	int	compiled;	/* Compiled into native assembler */
	ulong	ss;		/* Stack size */
	ulong	rt;		/* Runtime flags */
	ulong	mtime;		/* Modtime of dis file */
	uchar	hash[48];	/* SHA-384 of the file, for relink */
	Qid		qid;		/* Qid of dis file */
	ushort	dtype;		/* type of dis file's server*/
	uint	dev;	/* subtype of dis file's server */
	int	nprog;		/* number of instructions */
	Inst*	prog;		/* text segment */
	uchar*	origmp;		/* unpolluted Module data */
	int	ntype;		/* Number of type descriptors */
	Type**	type;		/* Type descriptors */
	Inst*	entry;		/* Entry PC */
	Type*	entryt;		/* Entry frame */
	char*	name;	/* Implements type */
	char*	path;		/* File module loaded from */
	Module*	link;		/* Links */
	Link*	ext;		/* External dynamic links */
	Import**	ldt;	/* Internal linkage descriptor tables */
	ulong*	lid;		/* each one's number, which no other has: Modlink.by */
	Places*	places;		/* fitted to the data of a version it replaced (relink.c); else nil */
	Carry*	addrs;		/* an old version calls are finishing in: where its frames have addresses */
	int	naddrs;
	Module*	newer;		/* and the version that replaced it */
	ulong	slot;		/* where in the data such has what it calls the newer by, or 0 */
	uchar	taken;		/* what its relinked set is a program's (relink) */
	Made*	made;	/* what there was, and the same longer, that its relinked was given (relink) */
	int	nmade;
	Handler*	htab;	/* Exception handler table */
	ulong*	pctab;	/* dis pc to code pc when compiled */
	ulong	jitsize;	/* bytes of executable memory at prog when compiled */
	void*	dlm;		/* dynamic C module */
	uchar*	sigs;		/* the file's type digests, which ext and ldt point into */
};

struct Modl
{
	Linkpc	u;		/* PC of Dynamic link */
	Type*	frame;		/* Frame type for this entry */
};

struct Modlink
{
	uchar*	MP;		/* Module data for this instance */
	Module*	m;		/* The real module */
	int	compiled;	/* Compiled into native assembler */
	Inst*	prog;		/* text segment */
	Type**	type;		/* Type descriptors */
	uchar*	data;		/* for dynamic C modules */
	ulong	by;		/* the list links is in the order of (Module.lid), 0 if none */
	int	nlinks;		/* ?apparently required by Java */
	Modl	links[1];
};

/* must be a multiple of 8 bytes */
struct Heap
{
	int	color;		/* Allocation color */
	ulong	ref;
	Type*	t;
	ulong	hprof;	/* heap profiling */
};

struct	Atidle
{
	int	(*fn)(void*);
	void*	arg;
	Atidle*	link;
};

struct Carry
{
	ulong	o;	/* in the old module's data */
	ulong	w;	/* in the new one's */
	ulong	n;	/* bytes */
	int	code;	/* what it is of: relink() says */
};

/* what a relink under way holds, for relinkfail if it raises */
typedef struct Relinking Relinking;
/* one of what there is of an adt with more fields in a module's new version, and the same with those */
struct Made
{
	void*	from;
	void*	to;
};

struct Relinking
{
	Carry*	carry;		/* the list */
	int	ncarry;
	uchar*	file[2];	/* the new file and the old */
	ulong	len[2];
	uchar	hash[2][48];
	Dir*	dir[2];
	Module*	om;		/* the old version, as it runs */
	Module*	nm;		/* the new */
	Module*	br;		/* the old, its calls made calls of the new; or nil */
	int	shared;		/* the data is for both */
	ulong	slot;		/* then: where br has its link to the new */
	int	ncall;		/* and how many functions that is to */
	struct Union*	un;	/* for each import list of the new */
	int	nun;
	uchar*	raw;		/* br's data before it was compiled */
	struct Old*	old;
	int	nold;
	struct Seg*	seg;
	Modlink**	start;	/* the new one's data, its new variables set, for each of old's */
	struct Turn*	turn;	/* what is in references its relinked made */
	int	nturn;
	int	trying;		/* all but the doing of it */
	int	ntried;		/* of those, had by what was tried */
	int	nprog;		/* how many there are of the old one's data */
	Module*	md;		/* whose relinked was given what there is made longer, or nil */
	uchar*	live;		/* of each word of the old data, whether a running version has anything there */
	struct Grow*	grow;	/* handles to be made longer; then what there is a ref to */
	int	ngrow;
	struct Grow*	types;	/* room for retype */
	char	err[ERRMAX];	/* why not: relinkfail leaves it */
};

/* where what the file has at o, n bytes, is in the module's data: at w; what is in none is at base+o */
struct Place
{
	ulong	o;
	ulong	w;
	ulong	n;
};

struct Places
{
	ulong	base;
	int	n;
	Place	p[1];
};

struct Import
{
	int	sig;
	char*	name;
	uchar*	dig;		/* as Link's */
	uchar	opt;		/* only other versions of the module call it (relink): it may be missing */
};

struct Except
{
	char*	s;
	ulong	pc;
};

struct Handler
{
	ulong	pc1;
	ulong	pc2;
	ulong	eoff;
	ulong	ne;
	Type*	t;
	Except*	etab;
};

#define H2D(t, x)	((t)(((uchar*)(x))+sizeof(Heap)))
#define D2H(x)		((Heap*)(((uchar*)(x))-sizeof(Heap)))
#define H		((void*)(-1))
#define SEXTYPE(f)	((Stkext*)((uchar*)(f)-OA(Stkext, reg.tos.fu)))
#define Setmark(h)	if((h)->color!=mutator) { (h)->color = propagator; nprop=1; }
typedef struct Dsave Dsave;
struct Dsave		/* destroy's state, kept across a release (heap.c) */
{
	Heap**	sdq;
	int	sndq;
	int	sdqlen;
	int	sddepth;
};
extern	void	destroysave(Dsave*);
extern	void	destroyrestore(Dsave*);

#define gclock()	gchalt++
#define gcunlock()	gchalt--
#define gcruns()	(gchalt == 0)
/*
 * What the collector's sweep must not do while it sweeps, because it
 * may wait: closing the file of an FD it frees (freeFD; a 9P clunk
 * waits for its server).  The sweep holds the collector's lock round
 * each free, and a close that waited there stopped all collection for
 * as long.  The free routine queues it and sets gcpending; gcafter
 * does what is queued, when a round of the sweep is done and nothing
 * of it is held.
 */
extern	int	gcpending;
extern	void	(*gcafter)(void);
extern	int	gcdead(void*);
#define gcidle()	do{ if(gcpending && gchalt == 0 && gcafter != nil) gcafter(); }while(0)

extern	int	bflag;
extern	int	cflag;
extern	int	strictlink;
extern	int	nproc;
extern	Type	Tarray;
extern	Type	Tstring;
extern	Type	Tchannel;
extern	Type	Tlist;
extern	Type	Tmodlink;
extern	Type*	TImage;
extern	Type	Tptr;
extern	Type	Tbyte;
extern	Type Tword;
extern	Type Tlong;
extern	Type Treal;
extern	String	snil;
extern	void	(*optab[256])(OPARGS);
extern	void	(*comvec)(void);
extern	void	(*dec[])(OPARGS);
extern	int	minvalid;

extern	int		Dconv(Fmt*);
extern	void		acheck(int, int);
extern	void		acquire(void);
extern	void		addrun(Prog*);
extern	void		altdone(Alt*, Prog*, Channel*, int);
extern	void		altgone(Prog*);
extern	Array*		allocimgarray(Heap*, Heap*);
extern	Module*	builtinmod(char*, void*, int);
extern	void		cblock(Prog*);
extern	void*		checktype(void*, Type*, char*, int);
extern	void		cmovw(void*, void*);
extern	Channel*	cnewc(Type*, void (*)(OPARGS), int);
extern	int		compile(Module*, int, Modlink*);
extern	void		freejitcode(void*, ulong);
extern	void		compileabort(void);	/* the 64-bit code generators': a compile that raised gives back what it held */
/*
 * The detectors in heap.c and the JIT (#622, #635) call panic(). The
 * native kernel declares it in portfns.h and the hosted emulator in its
 * own fns.h, neither of which libinterp includes, so a hosted build
 * stopped on an implicit declaration. Both define it with this type.
 */
extern	void		panic(char*, ...);
extern	void		freetypejit(Type*);
extern	void		cqadd(Progq**, Prog*);
extern	int		cqaddok(Progq**, Prog*);
extern	void		cqdel(Progq**);
extern	void		cqdelp(Progq**, Prog*);
extern	int		cqhas(Progq*, Prog*);
extern	void		crecv(Channel*, void*);
extern	void		csend(Channel*, void*);
extern	int		csendalt(Channel*, void*, Type *, int);
extern	Prog*		currun(void);
extern	void		dbgexit(Prog*, int, char*);
extern	void		dbgxec(Prog*);
extern	void		delprog(Prog*, char*);
extern	Prog*		delrun(int);
extern	void		delrunq(Prog*);
extern	Prog*		delruntail(int);
extern	void		destroy(void*);
extern	void		destroyimage(ulong);
extern	void		destroylinks(Module*);
extern	void		destroystack(REG*);
extern	void		drawmodinit(void);
extern	Type*		dtype(void (*)(Heap*, int), int, uchar*, int);
extern	void		heapaudittype(char*, Type**);
extern	Module*		dupmod(Module*);
extern	int		dynldable(int);
extern	void		iqlock(ILock*);
extern	void		iqunlock(ILock*);
extern	void		loadermodinit(void);
#ifndef INF_NORETURN
#  if defined(__GNUC__) || defined(__clang__)
#    define INF_NORETURN __attribute__((noreturn))
#  else
#    define INF_NORETURN	/* kencc and other compilers: no-op */
#  endif
#endif
extern	void		error(char*) INF_NORETURN;
extern	void		errorf(char*, ...) INF_NORETURN;
extern	void		extend(void);
extern	void		freedyncode(Module*);
extern	void		freedyndata(Modlink*);
extern	void		freemod(Module*);
extern	void		freeheap(Heap*, int);
extern	void		freeptrs(void*, Type*);
extern	void		freestring(Heap*, int);
extern	void		freetype(Type*);
extern	void		freetypemodinit(void);
extern	long	getdbreg();
extern	int		gfltconv(Fmt*);
extern	void		go(Module*);
extern	int		handler(char*);
extern	Heap*	heap(Type*);
extern	Heap*	heaparray(Type*, int);
extern	Heap*	heaparrayok(Type*, int);
extern	void		(*heapmonitor)(int, void*, ulong);
extern	int		heapref(void*);
extern	Heap*		heapz(Type*);
extern	int		hmsize(void*);
extern	void		incmem(void*, Type*);
extern	void		initarray(Type*, Array*);
extern	void		initmem(Type*, void*);
extern	void		irestore(Prog*);
extern	Prog*		isave(void);
extern	void		i420modinit(void);
extern	void		keyringmodinit(void);
extern	void		killcomm(Progq **p);
extern	int		killprog(Prog*, char*);
extern	int		killgrp(Prog*, char*, int);
extern	int		killgrptree(Prog*, char*, int);
extern	char*		relink(Relinking*, char*, char*, int);
extern	void		relinkfail(Relinking*);
extern	int		relinkold(void*);
extern	Modlink*	longerlink(Modlink*, Import*, int, int, int);
extern	Import*		dupimports(Import*, int);
extern	void		freeimports(Import*);
extern	Places*		dupplaces(Places*);
extern	Modlink*	linkmod(Module*, Import*, int);
extern	Modlink*	mklinkmod(Module*, int);
extern	Module*		load(char*);
extern	Module*		lookmod(char*);
extern	long	magic(void);
extern	void		markarray(Type*, void*);
extern	void		markchan(Type*, void*);
extern	void		markheap(Type*, void*);
extern	void		marklist(Type*, void*);
extern	void		markmodl(Type*, void*);
extern	void		mathmodinit(void);
extern	Array*		mem2array(void*, int);
extern	void		mlink(Module*, Link*, uchar*, int, int, Type*);
extern	void		modinit(void);
extern	WORD		modstatus(REG*, char*, int);
extern	void		movp(OPARGS);
extern	void		movtmp(OPARGS);
extern	void		movtmpsafe(OPARGS);
extern	int			mustbesigned(char*, uchar*, ulong, Dir*);
extern	Module*		newmod(char*);
extern	Module*		newdyncode(int, char*, Dir*);
extern	void		newdyndata(Modlink*);
extern	void	newgrp(Prog*);
extern	void*		arraycpy(Array*);
extern	void		newmp(void*, void*, Type*);
extern	Prog*		newprog(Prog*, Modlink*);
extern	void		newstack(Prog*);
extern	Heap*		nheap(int);
extern	Heap*		nheapok(int);
extern	void		noptrs(Type*, void*);
extern	int		nprog(void);
extern	void		opinit(void);
extern	Module*		parsemod(char*, uchar*, ulong, Dir*, Module*volatile*, char*(*)(Module*, void*), void*);
extern	Module*		libparsemod(char*, uchar*, ulong, Dir*, char*(*)(Module*, void*), void*);
extern	void		parsefail(Module*);
extern	Module*		parsedmod(char*, int, ulong, Qid);
extern	void		prefabmodinit(void);
extern	Prog*		progn(int);
extern	Prog*		progpid(int);
extern	void		ptradd(Heap*);
extern	void		ptrdel(Heap*);
extern	void		pushrun(Prog*);
extern	Module*		readmod(char*, Module*, int);
extern	void		irecv(OPARGS);
extern	void		release(void);
extern	void		releasex(void);
extern	void		retnstr(char*, int, String**);
extern	void		retstr(char*, String**);
extern	void		rungc(Prog**);
extern	void		runtime(Module*, Link*, char*, int, uchar*, void(*)(void*), Type*);
extern	void		safemem(void*, Type*, void (*)(void*));
extern	int		segflush(void *, ulong);
extern	void		isend(OPARGS);
extern	void	setdbreg(uchar*);
extern	uchar*	setdbloc(uchar*);
extern	void		seterror(char*, ...);
extern	void		sethints(String*, int);
extern	String*		splitc(String**, int);
extern	uchar*		stack(Frame*);
extern	int		stringblen(String*);
extern	int		stringcmp(String*, String*);
extern	String*		stringdup(String*);
extern	String*		stringheap(int, int, int, int);
extern	char*		syserr(char*, char*, Prog*);
extern	void		sysinit(void);
extern	void		sysmodinit(void);
extern	void		tellsomeone(Prog*, char*);
extern	void		tkmodinit(void);
extern	void		unextend(Frame*);
extern	void		unframe(void);
extern	void		unload(Module*);
extern	void		dropmade(Module*);
extern	int		verifysigner(uchar*, int, uchar*, ulong);
extern	void		xec(Prog*);
extern	void		xecalt(int);
extern	int		xprint(Prog*, void*, void*, String*, char*, int);
extern	int		bigxprint(Prog*, void*, void*, String*, char**, int);
extern	void		iyield(void);
extern	String*		newrunes(int);
extern	String*		newstring(int);
extern	int		runeslen(Rune*, int);
extern	String*		c2string(char*, int);
extern	char*		string2c(String*);
extern	List*		cons(ulong, List**);
extern	String*		slicer(ulong, ulong, String*);
extern	String*		addstring(String*, String*, int);
extern	int		brpatch(Inst*, Module*);
extern	void		readimagemodinit(void);

#define	O(t,e)		((long)(&((t*)0)->e))
#define	OA(t,e)		((long)(((t*)0)->e))

#pragma	varargck	type	"D"	Inst*
#pragma varargck argpos errorf 1
