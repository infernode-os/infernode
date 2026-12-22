#include	<sys/types.h>
#include	<time.h>
#include	<termios.h>
#include	<sys/ucontext.h>
#include	<signal.h>
#include 	<pwd.h>
#include	<sched.h>
#include	<sys/resource.h>
#include	<sys/wait.h>
#include	<sys/time.h>

#include	<stdint.h>

#include	"dat.h"
#include	"fns.h"
#include	"error.h"
#include <fpuctl.h>

#include <semaphore.h>
#include <pthread.h>

#include	<raise.h>

/* glibc 2.3.3-NTPL messes up getpid() by trying to cache the result, so we'll do it ourselves */
#include	<sys/syscall.h>
#define	getpid()	syscall(SYS_getpid)

enum
{
	DELETE	= 0x7f,
	CTRLC	= 'C'-'@',
	NSTACKSPERALLOC = 16,
	X11STACK=	256*1024
};
char *hosttype = "Linux";
#if defined(__x86_64__)
char *cputype = "amd64";
#elif defined(__aarch64__)
char *cputype = "arm64";
#elif defined(__riscv) && __riscv_xlen == 64
char *cputype = "riscv64";
#endif

typedef sem_t	Sem;

extern int dflag;

int	gidnobody = -1;
int	uidnobody = -1;
static struct 	termios tinit;

static void
sysfault(char *what, void *addr)
{
	char buf[64];

	snprint(buf, sizeof(buf), "sys: %s%#p", what, addr);
	disfault(nil, buf);
}

static void
trapILL(int signo, siginfo_t *si, void *a)
{
	USED(signo);
	USED(a);
	sysfault("illegal instruction pc=", si->si_addr);
}

static int
isnilref(siginfo_t *si)
{
	return si != 0 && isnilfault((uintptr)si->si_addr);
}

/*
 * Report where a memory fault happened before handing it to disfault().
 *
 * A nil dereference from Limbo is an ordinary exception and needs no
 * commentary.  Anything else is an emulator bug, and the campaign that
 * motivated this (INFR-421) had to be re-run because all it left behind
 * was rc=-11: the ucontext was discarded here, so no PC, no symbol, no
 * faulting function.  The MacOSX port already prints this; keeping the
 * two in step means a Linux crash is diagnosable from its log alone,
 * whether or not a core was allowed.
 *
 * dladdr() is not async-signal-safe, strictly.  We are already on a
 * path that ends in disfault or death, the same trade the MacOSX
 * handler makes, and an unresolved PC is itself a finding: it means the
 * fault was in JIT-generated code.
 *
 * dladdr and REG_RIP live behind _GNU_SOURCE, which cannot be set here:
 * it makes features.h force _XOPEN_SOURCE to 700 and lib9.h then
 * redefines it to 500, warning on every build.  Declare the two pieces
 * we need instead.  REG_RIP/REG_EIP are fixed by the x86 psABI.
 */
typedef struct {
	const char	*dli_fname;
	void		*dli_fbase;
	const char	*dli_sname;
	void		*dli_saddr;
} Dlinfo;

extern int dladdr(const void*, Dlinfo*);

enum {
	Gregrbx	= 11,	/* REG_RBX: RRFP, the amd64 JIT's Dis frame pointer */
	Gregrbp	= 10,	/* REG_RBP */
	Gregrsp	= 15,	/* REG_RSP */
	Gregrip	= 16,	/* REG_RIP */
	Gregeip	= 14,	/* REG_EIP */
	Nframes	= 8,	/* callers reported after a fault */
};

/*
 * dladdr() only sees the dynamic symbol table, so a fault in a static
 * function (e.g. the JIT's own genw/typecom) resolves the image but
 * leaves dli_sname nil.  Reporting that as "not in any image" is wrong
 * and actively misleading: it sent INFR-421 chasing JIT-generated code
 * when the PC was in emu's own text the whole time.  Distinguish the
 * three cases: named symbol, image-but-no-symbol, and truly no image.
 */
static void
whereis(char *what, void *pc)
{
	Dlinfo di;

	if(dladdr(pc, &di) == 0)
		fprint(2, "  %s %p not in any loaded image (JIT-generated code?)\n", what, pc);
	else if(di.dli_sname != nil)
		fprint(2, "  %s in %s+%#lx\n", what, di.dli_sname,
			(ulong)((uintptr)pc - (uintptr)di.dli_saddr));
	else
		fprint(2, "  %s in %s+%#lx (no exported symbol; static function — addr2line the offset)\n",
			what, di.dli_fname != nil ? di.dli_fname : "?",
			(ulong)((uintptr)pc - (uintptr)di.dli_fbase));
}

/*
 * The same, into buf, for the allocator's refusals (poolnomem): where
 * the caller of malloc and the rest is, as addr2line takes it.
 */
static char*
pcwhere(ulong pc, char *buf, int n)
{
	Dlinfo di;

	if(dladdr((void*)pc, &di) == 0)
		return nil;
	if(di.dli_sname != nil)
		snprint(buf, n, "%s+%#lux", di.dli_sname, (ulong)(pc - (uintptr)di.dli_saddr));
	else
		snprint(buf, n, "%s+%#lux", di.dli_fname != nil ? di.dli_fname : "?",
			(ulong)(pc - (uintptr)di.dli_fbase));
	return buf;
}

/*
 * The callers, by the frame-pointer chain (the Linux builds keep frame
 * pointers): a fault in a leaf such as _tas, the lock primitive, names
 * only the leaf, and the question is who took the lock.  (A leaf with no
 * frame of its own, _tas included, leaves its direct caller -- lock --
 * out of the chain; the next one up is the one that matters.)  Each frame
 * holds the previous frame pointer and then the return address; the
 * walk follows only frames that are aligned, above the stack pointer,
 * strictly rising and within 8 MB of it, so a corrupt chain ends it
 * rather than faulting again in the handler.
 */
#if defined(__x86_64__) || defined(__aarch64__)
static void
callers(uintptr sp, uintptr fp)
{
	uintptr *f;
	int i;

	for(i = 0; i < Nframes; i++){
		if(fp < sp || fp - sp > 8*1024*1024 || fp & (sizeof(uintptr)-1))
			return;
		f = (uintptr*)fp;
		if(f[1] == 0)
			return;
		whereis("caller", (void*)f[1]);
		if(f[0] <= fp)
			return;
		fp = f[0];
	}
}
#endif

/* the faulting PC from a signal's ucontext, or nil where we cannot say */
static void*
faultpc(void *a)
{
	ucontext_t *uc;

	if(a == nil)
		return nil;
	uc = (ucontext_t*)a;
#if defined(__x86_64__)
	return (void*)uc->uc_mcontext.gregs[Gregrip];
#elif defined(__i386__)
	return (void*)uc->uc_mcontext.gregs[Gregeip];
#elif defined(__aarch64__)
	return (void*)uc->uc_mcontext.pc;
#elif defined(__riscv)
	return (void*)uc->uc_mcontext.__gregs[0];	/* REG_PC */
#else
	USED(uc);
	return nil;
#endif
}

/*
 * The Dis frame pointer compiled code was running with, from the
 * register the JIT keeps it in (RFP in comp-<arch>.c), or 0 where we
 * do not say (see jitfaultfp).
 */
static uintptr
faultfp(void *a)
{
	ucontext_t *uc;

	if(a == nil)
		return 0;
	uc = (ucontext_t*)a;
#if defined(__x86_64__)
	return (uintptr)uc->uc_mcontext.gregs[Gregrbx];
#elif defined(__aarch64__)
	return (uintptr)uc->uc_mcontext.regs[21];	/* X21 */
#elif defined(__riscv)
	return (uintptr)uc->uc_mcontext.__gregs[18];	/* s2 (x18) */
#else
	USED(uc);
	return 0;
#endif
}

static void
faultwhere(void *a)
{
	ucontext_t *uc;
	void *pc;

	pc = faultpc(a);
	if(pc == nil)
		return;
	uc = (ucontext_t*)a;
	fprint(2, "  PC=%p\n", pc);
	whereis("PC", pc);
#if defined(__x86_64__)
	callers(uc->uc_mcontext.gregs[Gregrsp], uc->uc_mcontext.gregs[Gregrbp]);
#elif defined(__aarch64__)
	callers(uc->uc_mcontext.sp, uc->uc_mcontext.regs[29]);
#endif
	if(up != nil && up->nlocks > 0)
		fprint(2, "  holding %d lock(s)\n", up->nlocks);
}

static void
trapmemref(int signo, siginfo_t *si, void *a)
{
	if(isnilref(si)){
		/*
		 * In C with a spin lock held, disfault stops emu (it cannot
		 * release the lock): say where, as for any other fault.
		 */
		if(up != nil && up->nlocks > 0){
			fprint(2, "SEGV: addr=%p code=%d (nil, %d lock(s) held)\n", si->si_addr, si->si_code, up->nlocks);
			faultwhere(a);
		}else if(up != nil && (up->iprog != nil || up->type != Interp)){
			/*
			 * Released, or a kproc: in the kernel's C, not in a Prog's
			 * Dis. disfault says only "process ... faults";
			 * this is the emulator's bug, so say where (sysfuzz).
			 */
			fprint(2, "SEGV: addr=%p code=%d (nil, in a system call)\n", si->si_addr, si->si_code);
			faultwhere(a);
		}
		jitfaultfp((uintptr)faultpc(a), faultfp(a));
		disfault(nil, exNilref);
	}else if(signo == SIGBUS){
		fprint(2, "BUS: addr=%p code=%d\n", si->si_addr, si->si_code);
		faultwhere(a);
		sysfault("bad address addr=", si->si_addr);	/* eg, misaligned */
	}else{
		fprint(2, "SEGV: addr=%p code=%d\n", si->si_addr, si->si_code);
		faultwhere(a);
		sysfault("segmentation violation addr=", si->si_addr);
	}
}

static void
trapFPE(int signo, siginfo_t *si, void *a)
{
	char buf[64];

	USED(signo);
	/*
	 * x86's integer divide traps on a zero divisor.  In compiled code
	 * that is the program's "zero divide", as the interpreter raises
	 * it, at the divide (see jitfault); it was "sys: fp: ..." with a
	 * stale R.PC, so no handler for "zero divide" matched.
	 */
	if(si != nil && si->si_code == FPE_INTDIV && jitfaultfp((uintptr)faultpc(a), faultfp(a)))
		disfault(nil, exZdiv);
	snprint(buf, sizeof(buf), "sys: fp: exception status=%.4lux pc=%#p", getfsr(), si->si_addr);
	disfault(nil, buf);
}

static void
trapUSR1(int signo)
{
	USED(signo);

	if(up == nil)		/* pexit has already forgotten the proc */
		return;

	/*
	 * Let the proc continue in osleave.  Nothing more to do: swiproc
	 * set swipend with intwait, and osleave raises the Eintr.  If
	 * intwait is already 0, osleave gave up waiting for this signal and
	 * cleared it itself (proc.c), so the signal is late; it used to
	 * raise a second Eintr here, from a signal handler, wherever the
	 * proc had got to by then.
	 */
	up->intwait = 0;
}

void
oslongjmp(void *regs, osjmpbuf env, int val)
{
	USED(regs);
	siglongjmp(env, val);
}

static void
termset(void)
{
	struct termios t;

	tcgetattr(0, &t);
	tinit = t;
	t.c_lflag &= ~(ICANON|ECHO|ISIG);
	t.c_cc[VMIN] = 1;
	t.c_cc[VTIME] = 0;
	tcsetattr(0, TCSANOW, &t);
}

static void
termrestore(void)
{
	tcsetattr(0, TCSANOW, &tinit);
}

/*
 * Leave with status x: halt's argument, 1 for a panic or a fault in
 * emu, 128+n for signal n.  _exit ends every thread at once, as the
 * SIGKILL to our own group it replaces did; with the SIGKILL the
 * status was whichever of the signal and the exit(0) after it came
 * first, so the same run exited 0 on one machine and 137 on the next,
 * and a crash could exit 0.
 */
void
cleanexit(int x)
{
	if(up != nil && up->intwait) {
		up->intwait = 0;
		return;
	}

	if(dflag == 0)
		termrestore();

	_exit(x);
}

/*
 * SIGTERM and SIGINT: not cleanexit, whose intwait test would take a
 * signal landing on a proc waiting for its SIGUSR1 for that SIGUSR1,
 * swallowing it and leaving the SIGUSR1 to come late.
 */
static void
sigexit(int sig)
{
	if(dflag == 0)
		termrestore();
	_exit(128+sig);
}

void
osreboot(char *file, char **argv)
{
	if(dflag == 0)
		termrestore();
	execvp(file, argv);
	error("reboot failure");
}

#ifdef GUI_SDL3
/*
 * Worker thread wrapper for emuinit when using SDL3 GUI.
 * The main thread must remain free for sdl3_mainloop().
 */
static void*
emuinit_worker(void *arg)
{
	char *imod = (char*)arg;
	Proc *p;

	/* Create Proc for this worker thread */
	p = newproc();
	kprocsetup(p);

	/* Now emuinit can use 'up' */
	emuinit(imod);

	return NULL;  /* Never reached - emuinit never returns */
}
#endif

/*
 * The profiler interrupts the VM's proc to read where its compiled code
 * is (devprof.c, through hostprocpc), as MacOSX/os.c does: compiled code
 * does not keep R.PC as it runs, and a profile taken from R.PC under
 * the JIT names the last instruction the interpreter's C saw.
 */
static volatile uintptr profpc;
static volatile int profseq;
extern int osprocsignal(Proc*, int);

static void
trapPROF(int signo, siginfo_t *info, void *context)
{
	USED(signo);
	USED(info);
	profpc = (uintptr)faultpc(context);
	profseq++;
}

static uintptr
procpc(Proc *p)
{
	int s, i;

	s = profseq;
	if(osprocsignal(p, SIGPROF) != 0)
		return 0;
	for(i = 0; i < 10000 && profseq == s; i++)
		sched_yield();
	if(profseq == s)
		return 0;
	return profpc;
}

void
libinit(char *imod)
{
	struct sigaction act;
	struct passwd *pw;
	Proc *p;
	char sys[64];

	setsid();
	poolpcwhere = pcwhere;

	gethostname(sys, sizeof(sys));
	kstrdup(&ossysname, sys);
	pw = getpwnam("nobody");
	if(pw != nil) {
		uidnobody = pw->pw_uid;
		gidnobody = pw->pw_gid;
	}

	if(dflag == 0)
		termset();

	memset(&act, 0, sizeof(act));
	act.sa_handler = trapUSR1;
	sigaction(SIGUSR1, &act, nil);

	act.sa_handler = SIG_IGN;
	sigaction(SIGCHLD, &act, nil);

	memset(&act, 0, sizeof(act));
	act.sa_sigaction = trapPROF;
	act.sa_flags = SA_SIGINFO|SA_RESTART;
	sigaction(SIGPROF, &act, nil);
	hostprocpc = procpc;
	memset(&act, 0, sizeof(act));

	/*
	 * For the correct functioning of devcmd in the
	 * face of exiting slaves
	 */
	signal(SIGPIPE, SIG_IGN);
	if(signal(SIGTERM, SIG_IGN) != SIG_IGN)
		signal(SIGTERM, sigexit);
	if(signal(SIGINT, SIG_IGN) != SIG_IGN)
		signal(SIGINT, sigexit);

	if(sflag == 0) {
		act.sa_flags = SA_SIGINFO;
		act.sa_sigaction = trapILL;
		sigaction(SIGILL, &act, nil);
		act.sa_sigaction = trapFPE;
		sigaction(SIGFPE, &act, nil);
		act.sa_sigaction = trapmemref;
		sigaction(SIGBUS, &act, nil);
		sigaction(SIGSEGV, &act, nil);
		act.sa_flags &= ~SA_SIGINFO;
	}

	p = newproc();
	kprocinit(p);

	pw = getpwuid(getuid());
	if(pw != nil)
		kstrdup(&eve, pw->pw_name);
	else
		print("cannot getpwuid\n");

	p->env->uid = getuid();
	p->env->gid = getgid();

#ifdef GUI_SDL3
	/* SDL3: Spawn emuinit on worker thread so main thread can run sdl3_mainloop() */
	{
		pthread_t worker_thread;

		if(pthread_create(&worker_thread, NULL, emuinit_worker, imod) != 0)
			panic("libinit: pthread_create failed for emuinit worker");

		pthread_detach(worker_thread);

		/* Give worker thread a moment to start */
		usleep(50000);  /* 50ms */
	}
	/* Return to main() which will call sdl3_mainloop() */
#else
	/* Headless: Run emuinit on main thread (never returns) */
	emuinit(imod);
#endif
}

int
readkbd(void)
{
	int n;
	char buf[1];

	n = read(0, buf, sizeof(buf));
	if(n < 0)
		print("keyboard close (n=%d, %s)\n", n, strerror(errno));
	if(n <= 0) {
		qhangup(kbdq, nil);
		pexit("keyboard thread", 0);
	}

	switch(buf[0]) {
	case '\r':
		buf[0] = '\n';
		break;
	case DELETE:
		buf[0] = 'H' - '@';
		break;
	case CTRLC:
		cleanexit(128+SIGINT);
		break;
	}
	return buf[0];
}

/*
 * Return an abitrary millisecond clock time
 */
long
osmillisec(void)
{
	static long sec0 = 0, usec0;
	struct timeval t;

	if(gettimeofday(&t,(struct timezone*)0)<0)
		return 0;

	if(sec0 == 0) {
		sec0 = t.tv_sec;
		usec0 = t.tv_usec;
	}
	return (t.tv_sec-sec0)*1000+(t.tv_usec-usec0+500)/1000;
}

/*
 * Return the time since the epoch in nanoseconds and microseconds
 * The epoch is defined at 1 Jan 1970
 */
vlong
osnsec(void)
{
	struct timeval t;

	gettimeofday(&t, nil);
	return (vlong)t.tv_sec*1000000000L + t.tv_usec*1000;
}

vlong
osusectime(void)
{
	struct timeval t;
 
	gettimeofday(&t, nil);
	return (vlong)t.tv_sec * 1000000 + t.tv_usec;
}

int
osmillisleep(ulong milsec)
{
	struct  timespec time;

	time.tv_sec = milsec/1000;
	time.tv_nsec= (milsec%1000)*1000000;
	nanosleep(&time, NULL);
	return 0;
}

int
limbosleep(ulong milsec)
{
	return osmillisleep(milsec);
}
