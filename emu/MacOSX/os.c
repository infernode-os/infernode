/*
 * Loosely based on FreeBSD/os.c and Solaris/os.c
 * Copyright © 1998, 1999 Lucent Technologies Inc.  All rights reserved.
 * Revisions Copyright © 1999, 2000 Vita Nuova Limited.  All rights reserved.
 * Revisions Copyright © 2002, 2003 Corpus Callosum Corporation.  All rights reserved.
 */

#include	"dat.h"
#include	"fns.h"
#include	"error.h"
#include	"interp.h"
#include	"raise.h"

#undef _POSIX_C_SOURCE 
#undef getwd

#include	<unistd.h>
#include        <pthread.h>
#include	<time.h>
#include	<termios.h>
#include	<signal.h>
#include	<dlfcn.h>	/* dladdr: symbolicate fault PC/LR in trapSEGV */
#include	<pwd.h>
#include	<sys/resource.h>
#include	<sys/time.h>

#include 	<sys/socket.h>
#include	<sched.h>
#include	<errno.h>
#include        <sys/ucontext.h>

#include <sys/types.h>
#include <sys/stat.h>

#include <mach/mach_init.h>
#include <mach/task.h>
#include <mach/vm_map.h>

#if defined(__ppc__)
#include <architecture/ppc/cframe.h>
#endif

#if defined(__aarch64__) || defined(__arm64__)
#include <libkern/OSCacheControl.h>
#endif

enum
{
    DELETE = 0x7F,
    CTRLC = 'C'-'@'
};
char *hosttype = "MacOSX";
#if defined(__aarch64__) || defined(__arm64__)
char *cputype = "arm64";
#elif defined(__x86_64__)
char *cputype = "amd64";
#else
char *cputype = "power";
#endif

static pthread_key_t  prdakey;
__thread Proc *machup;	/* up: see emu.h */

extern int dflag;

Proc *
getup(void) {
    return machup;
}

/*  Pthread version */
void
pexit(char *msg, int t)
{
    Osenv *e;
    Proc *p;

    USED(t);
    USED(msg);

    lock(&procs.l);
    p = up;
    if(p->prev)
        p->prev->next = p->next;
    else
        procs.head = p->next;

    if(p->next)
        p->next->prev = p->prev;
    else
        procs.tail = p->prev;
    unlock(&procs.l);

    if(0)
        print("pexit: %s: %s\n", p->text, msg);

    e = p->env;
    if(e != nil) {
        closefgrp(e->fgrp);
        closepgrp(e->pgrp);
        closeegrp(e->egrp);
        closesigs(e->sigs);
    }
    free(e->user);
    free(p->prog);
    /* forget p before freeing it: lock() counts into up->nlocks (see kproc-pthreads.c:/^pexit) */
    pthread_setspecific(prdakey, nil);
    machup = nil;
    free(p);
    pthread_exit(0);
}

/*
 * A fault at a nil address is a Limbo nil dereference, the program's
 * exception "dereference of nil", as on Linux: no register dump, and
 * R.PC set from the faulting instruction so a {...} exception block
 * around it catches it under the JIT (see jitfault).  It was reported
 * as "Segmentation violation"/"Bus error" with a dump, and with R.PC
 * stale under -c1 no handler matched and the program died Broken.
 */
static void
nilfault(siginfo_t *info, void *context)
{
    ucontext_t *uc;

    if(info == nil || !isnilfault((uintptr)info->si_addr))
        return;
    uc = (ucontext_t*)context;
    if(uc != nil) {
#if defined(__aarch64__)
        jitfaultfp((uintptr)uc->uc_mcontext->__ss.__pc,
            (uintptr)uc->uc_mcontext->__ss.__x[21]);	/* X21: the JIT's RFP */
#elif defined(__x86_64__)
        jitfaultfp((uintptr)uc->uc_mcontext->__ss.__rip,
            (uintptr)uc->uc_mcontext->__ss.__rbx);	/* RBX: the JIT's RFP */
#endif
    }
    disfault(nil, exNilref);
}

#if defined(__x86_64__)
/*
 * The amd64 counterpart of the arm64 dumps below: the JIT's own
 * registers (RLINK=R14 &R, RRFP=RBX, RRMP=R12, RRTA=R10) and where
 * the PC and the return address on the stack fall.
 */
static void
x86dump(ucontext_t *uc)
{
    Dl_info di;
    void *pc, *ret;

    if(uc == nil)
        return;
    pc = (void*)uc->uc_mcontext->__ss.__rip;
    fprint(2, "  RIP=%p RSP=%p RAX=%p RCX=%p RDX=%p RSI=%p RDI=%p\n",
        pc,
        (void*)uc->uc_mcontext->__ss.__rsp,
        (void*)uc->uc_mcontext->__ss.__rax,
        (void*)uc->uc_mcontext->__ss.__rcx,
        (void*)uc->uc_mcontext->__ss.__rdx,
        (void*)uc->uc_mcontext->__ss.__rsi,
        (void*)uc->uc_mcontext->__ss.__rdi);
    fprint(2, "  RLINK(R14)=%p RFP(RBX)=%p RMP(R12)=%p RTA(R10)=%p\n",
        (void*)uc->uc_mcontext->__ss.__r14,
        (void*)uc->uc_mcontext->__ss.__rbx,
        (void*)uc->uc_mcontext->__ss.__r12,
        (void*)uc->uc_mcontext->__ss.__r10);
    if(dladdr(pc, &di) == 0)
        fprint(2, "  PC not in any loaded image (JIT-generated code?)\n");
    else if(di.dli_sname != nil)
        fprint(2, "  PC in %s+%#lx\n", di.dli_sname,
            (ulong)((uintptr)pc - (uintptr)di.dli_saddr));
    else
        fprint(2, "  PC in %s+%#lx (no exported symbol; static function)\n",
            di.dli_fname != nil ? di.dli_fname : "?",
            (ulong)((uintptr)pc - (uintptr)di.dli_fbase));
    ret = *(void**)uc->uc_mcontext->__ss.__rsp;
    if(dladdr(ret, &di) && di.dli_sname != nil)
        fprint(2, "  [RSP] in %s+%#lx\n", di.dli_sname,
            (ulong)((uintptr)ret - (uintptr)di.dli_saddr));
}
#endif

void
trapBUS(int signo, siginfo_t *info, void *context)
{
    USED(signo);
    nilfault(info, context);
    if(info != nil) {
        fprint(2, "BUS: addr=%p code=%d\n", info->si_addr, info->si_code);
#if defined(__aarch64__)
        if(context != nil) {
            ucontext_t *uc = (ucontext_t*)context;
            fprint(2, "  PC=%p LR=%p X0=%p X1=%p X2=%p X3=%p X4=%p\n",
                (void*)uc->uc_mcontext->__ss.__pc,
                (void*)uc->uc_mcontext->__ss.__lr,
                (void*)uc->uc_mcontext->__ss.__x[0],
                (void*)uc->uc_mcontext->__ss.__x[1],
                (void*)uc->uc_mcontext->__ss.__x[2],
                (void*)uc->uc_mcontext->__ss.__x[3],
                (void*)uc->uc_mcontext->__ss.__x[4]);
            fprint(2, "  RREG(X20)=%p RFP(X21)=%p RMP(X22)=%p SP=%p\n",
                (void*)uc->uc_mcontext->__ss.__x[20],
                (void*)uc->uc_mcontext->__ss.__x[21],
                (void*)uc->uc_mcontext->__ss.__x[22],
                (void*)uc->uc_mcontext->__ss.__sp);
            {
                /* Name the faulting code so a crash log is
                 * post-mortem symbolicated without an lldb attach.
                 * An unresolvable PC (dladdr miss) is itself
                 * informative: the fault was in JIT-generated code. */
                Dl_info di;
                void *pc = (void*)uc->uc_mcontext->__ss.__pc;
                void *lr = (void*)uc->uc_mcontext->__ss.__lr;
                /* dladdr() sees only exported symbols: a static function
                 * resolves the image but not a name, which must not be
                 * reported as "not in any image" (INFR-421). */
                if(dladdr(pc, &di) == 0)
                    fprint(2, "  PC not in any loaded image (JIT-generated code?)\n");
                else if(di.dli_sname != nil)
                    fprint(2, "  PC in %s+%#lx\n", di.dli_sname,
                        (ulong)((uintptr)pc - (uintptr)di.dli_saddr));
                else
                    fprint(2, "  PC in %s+%#lx (no exported symbol; static function)\n",
                        di.dli_fname != nil ? di.dli_fname : "?",
                        (ulong)((uintptr)pc - (uintptr)di.dli_fbase));
                if(dladdr(lr, &di) && di.dli_sname != nil)
                    fprint(2, "  LR in %s+%#lx\n", di.dli_sname,
                        (ulong)((uintptr)lr - (uintptr)di.dli_saddr));
            }
        }
#elif defined(__x86_64__)
        x86dump((ucontext_t*)context);
#endif
        if(R.M != nil && R.M->m != nil && R.M->m->name != nil)
            fprint(2, "  module=%s compiled=%d R.PC=%p prog=%p\n",
                R.M->m->name, R.M->compiled, R.PC, R.M->m->prog);
    }
    disfault(nil, "Bus error");
}

void
trapUSR1(int signo)
{
    USED(signo);
    
    if(up == nil)               /* pexit has already forgotten the proc */
        return;
    if(up->type != Interp)      /* Used to unblock pending I/O */
        return;
    /*
     * As emu/Linux/os.c has it. If intwait is already 0, osleave gave
     * up waiting for this signal and cleared it itself (proc.c): the
     * signal is late, not "a sync error". This called disfault(nil,
     * Eintr) for it, from a signal handler, and disfault with no
     * Prog to blame ends the emulator, saying nothing.
     */
    up->intwait = 0;		/* Clear it so the proc can continue */
}

void
trapILL(int signo)
{
    USED(signo);
    disfault(nil, "Illegal instruction");
}

/* from geoff collyer's port */
void
printILL(int sig, siginfo_t *siginfo, void *v)
{
    USED(sig);
    USED(v);
    panic("Illegal instruction with code=%d at address=%x, opcode=%x.\n"
        ,siginfo->si_code, siginfo->si_addr,*(char*)siginfo->si_addr);
}

void
trapSEGV(int signo, siginfo_t *info, void *context)
{
    USED(signo);
    nilfault(info, context);
    if(info != nil) {
        fprint(2, "SEGV: addr=%p code=%d\n", info->si_addr, info->si_code);
#if defined(__aarch64__)
        if(context != nil) {
            ucontext_t *uc = (ucontext_t*)context;
            fprint(2, "  PC=%p LR=%p X0=%p X1=%p X2=%p X3=%p X4=%p\n",
                (void*)uc->uc_mcontext->__ss.__pc,
                (void*)uc->uc_mcontext->__ss.__lr,
                (void*)uc->uc_mcontext->__ss.__x[0],
                (void*)uc->uc_mcontext->__ss.__x[1],
                (void*)uc->uc_mcontext->__ss.__x[2],
                (void*)uc->uc_mcontext->__ss.__x[3],
                (void*)uc->uc_mcontext->__ss.__x[4]);
            fprint(2, "  RREG(X20)=%p RFP(X21)=%p RMP(X22)=%p SP=%p\n",
                (void*)uc->uc_mcontext->__ss.__x[20],
                (void*)uc->uc_mcontext->__ss.__x[21],
                (void*)uc->uc_mcontext->__ss.__x[22],
                (void*)uc->uc_mcontext->__ss.__sp);
            {
                Dl_info di;
                void *pc = (void*)uc->uc_mcontext->__ss.__pc;
                void *lr = (void*)uc->uc_mcontext->__ss.__lr;
                /* dladdr() sees only exported symbols: a static function
                 * resolves the image but not a name, which must not be
                 * reported as "not in any image" (INFR-421). */
                if(dladdr(pc, &di) == 0)
                    fprint(2, "  PC not in any loaded image (JIT-generated code?)\n");
                else if(di.dli_sname != nil)
                    fprint(2, "  PC in %s+%#lx\n", di.dli_sname,
                        (ulong)((uintptr)pc - (uintptr)di.dli_saddr));
                else
                    fprint(2, "  PC in %s+%#lx (no exported symbol; static function)\n",
                        di.dli_fname != nil ? di.dli_fname : "?",
                        (ulong)((uintptr)pc - (uintptr)di.dli_fbase));
                if(dladdr(lr, &di) && di.dli_sname != nil)
                    fprint(2, "  LR in %s+%#lx\n", di.dli_sname,
                        (ulong)((uintptr)lr - (uintptr)di.dli_saddr));
            }
        }
#elif defined(__x86_64__)
        x86dump((ucontext_t*)context);
#endif
    }
    disfault(nil, "Segmentation violation");
}

void
trapFPE(int signo, siginfo_t *info, void *context)
{
    USED(signo);
#if defined(__x86_64__)
    /*
     * x86's integer divide traps on a zero divisor.  In compiled code
     * that is the program's "zero divide", raised at the divide, as on
     * Linux (see emu/Linux/os.c:/^trapFPE).
     */
    if(info != nil && info->si_code == FPE_INTDIV && context != nil &&
       jitfaultfp((uintptr)((ucontext_t*)context)->uc_mcontext->__ss.__rip,
            (uintptr)((ucontext_t*)context)->uc_mcontext->__ss.__rbx))
        disfault(nil, exZdiv);
#else
    USED(info);
    USED(context);
#endif
    disfault(nil, "Floating point exception");
}

/*
 * The profiler interrupts the VM's proc to read where its compiled code
 * is (devprof.c, through hostprocpc)
 */
static volatile uintptr profpc;
static volatile int profseq;

static void
trapPROF(int signo, siginfo_t *info, void *context)
{
    ucontext_t *uc;

    USED(signo);
    USED(info);
    uc = (ucontext_t*)context;
#if defined(__aarch64__)
    profpc = (uintptr)uc->uc_mcontext->__ss.__pc;
#else
    profpc = (uintptr)uc->uc_mcontext->__ss.__rip;
#endif
    profseq++;
}

static uintptr
procpc(Proc *p)
{
    int s, i;

    s = profseq;
    if(pthread_kill((pthread_t)p->sigid, SIGPROF) != 0)
        return 0;
    for(i = 0; i < 10000 && profseq == s; i++)
        sched_yield();
    if(profseq == s)
        return 0;
    return profpc;
}

static void
setsigs(void)
{
    struct sigaction act;

    memset(&act, 0 , sizeof(act));
    
    /*
     * For the correct functioning of devcmd in the
     * face of exiting slaves
     */
    signal(SIGPIPE, SIG_IGN);
    if(signal(SIGTERM, SIG_IGN) != SIG_IGN)
        signal(SIGTERM, cleanexit);
    
    act.sa_handler=trapUSR1;
    sigaction(SIGUSR1, &act, nil);

    act.sa_sigaction = trapPROF;
    act.sa_flags = SA_SIGINFO|SA_RESTART;
    sigaction(SIGPROF, &act, nil);
    act.sa_flags = 0;
    hostprocpc = procpc;
    
    if(sflag == 0) {
        act.sa_sigaction = trapBUS;
        act.sa_flags = SA_SIGINFO;
        sigaction(SIGBUS, &act, nil);
        act.sa_flags = 0;
        act.sa_handler = trapILL;
        sigaction(SIGILL, &act, nil);
        act.sa_sigaction = trapSEGV;
        act.sa_flags = SA_SIGINFO;
        sigaction(SIGSEGV, &act, nil);
        act.sa_sigaction = trapFPE;
        sigaction(SIGFPE, &act, nil);
        if(signal(SIGINT, SIG_IGN) != SIG_IGN)
            signal(SIGINT, cleanexit);
    } else {
        act.sa_sigaction = printILL;
        act.sa_flags=SA_SIGINFO;
        sigaction(SIGILL, &act, nil);
    }    
}


void *
tramp(void *arg)
{
    Proc *p = arg;
    p->sigid = (uintptr)pthread_self();
    if(pthread_setspecific(prdakey, arg)) {
        print("set specific data failed in tramp\n");
        pthread_exit(0);
    }
    machup = arg;
    p->func(p->arg);
    pexit("{Tramp}", 0);
    return NULL;
}

void
kproc(char *name, void (*func)(void*), void *arg, int flags)
{
    pthread_t thread;
    Proc *p;
    Pgrp *pg;
    Fgrp *fg;
    Egrp *eg;
    
    pthread_attr_t attr;

    /*
     * Waited for, not panicked over, as in emu/port/kproc-pthreads.c:
     * kproc gives its callers no error to raise, and a main pool set
     * too small (-pmain) took the emulator down here.
     */
    while((p = newproc()) == nil)
        waitmem();
    
    if(flags & KPDUPPG) {
        pg = up->env->pgrp;
        incref(&pg->r);
        p->env->pgrp = pg;
    }
    if(flags & KPDUPFDG) {
        fg = up->env->fgrp;
        incref(&fg->r);
        p->env->fgrp = fg;
    }
    if(flags & KPDUPENVG) {
        eg = up->env->egrp;
        incref(&eg->r);
        p->env->egrp = eg;
    }

    p->env->uid = up->env->uid;
    p->env->gid = up->env->gid;
    kstrdup(&p->env->user, up->env->user);

    strcpy(p->text, name);

    p->func = func;
    p->arg = arg;

    lock(&procs.l);
    if(procs.tail != nil) {
        p->prev = procs.tail;
        procs.tail->next = p;
    } else {
        procs.head = p;
        p->prev = nil;
    }
    procs.tail = p;
    unlock(&procs.l);
    
    up->kid = p;
    
    if((pthread_attr_init(&attr))== -1)
        panic("pthread_attr_init failed");

    errno=0;
    pthread_attr_setschedpolicy(&attr,SCHED_OTHER);
    if(errno)
        panic("pthread_attr_setschedpolicy failed");

    pthread_attr_setinheritsched(&attr, PTHREAD_INHERIT_SCHED);
    pthread_attr_setdetachstate(&attr, PTHREAD_CREATE_DETACHED);

    if(pthread_create(&thread, &attr, tramp, p))
        panic("thr_create failed\n");
    pthread_attr_destroy(&attr);
}

int
segflush(void *va, ulong len)
{
#if defined(__aarch64__) || defined(__arm64__)
    if(len)
        sys_icache_invalidate(va, len);
    return 0;
#elif defined(__x86_64__)
    /* x86 instruction fetch is coherent with stores */
    USED(va);
    USED(len);
    return 0;
#else
    kern_return_t   err;
    vm_machine_attribute_val_t value = MATTR_VAL_ICACHE_FLUSH;

    err = vm_machine_attribute( (vm_map_t)mach_task_self(),
                                (vm_address_t)va,
                                (vm_size_t)len,
                                MATTR_CACHE,
                                &value);
    if (err != KERN_SUCCESS) {
        print("segflush: failure (%d) address %lud\n", err, va);
    }
    return (int)err;
#endif
}

/* from geoff collyer's port
invalidate instruction cache and write back data cache from a to a+n-1,
at least.

void
segflush(void *a, ulong n)
{
    ulong *p;
    
    // paranoia, flush the world
    __asm__("isync\n\t"
            "eieio\n\t"
            : // no output
            :
            );
    // cache blocks are often eight words (32 bytes) long, sometimes 16 bytes.
    // need to determine it dynamically?
    for (p = (ulong *)((ulong)a & ~3UL); (char *)p < (char *)a + n; p++)
        __asm__("dcbst	0,%0\n\t"	// not dcbf, which writes back, then invalidates
            "icbi	0,%0\n\t"
            : // no output
            : "ar" (p)
            );
    __asm__("isync\n\t"
            "eieio\n\t"
            : // no output
            :
            );
}
*/

void
oshostintr(Proc *p)
{
    pthread_kill((pthread_t)p->sigid, SIGUSR1);
}

static ulong erendezvous(void*, ulong);

void
osblock(void)
{
    erendezvous(up, 0);
}

void
osready(Proc *p)
{
    erendezvous(p, 0);
}

void
oslongjmp(void *regs, osjmpbuf env, int val)
{
    USED(regs);
    siglongjmp(env, val);
}

struct termios tinit;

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


void
cleanexit(int x)
{
    USED(x);
    
    if(up->intwait) {
        up->intwait = 0;
        return;
    }
    
    if(dflag == 0)
        termrestore();
    
    exit(0);    
}

void
osreboot(char *file, char **argv)
{
    if(dflag == 0)
        termrestore();
    execvp(file, argv);
    panic("reboot failure");
}

int gidnobody= -1, uidnobody= -1;

void
getnobody()
{
    struct passwd *pwd;
    
    if((pwd = getpwnam("nobody"))) {
        uidnobody = pwd->pw_uid;
        gidnobody = pwd->pw_gid;
    }
}

/* Pthread version */
static	pthread_mutex_t rendezvouslock;
static	pthread_mutexattr_t	*pthread_mutexattr_default = NULL;

#ifdef GUI_SDL3
/*
 * Wrapper for emuinit when run on worker thread
 * Sets up thread-local Proc before calling emuinit
 */
static void*
emuinit_worker(void *arg)
{
    char *imod = (char*)arg;
    Proc *p;

    /* Create Proc for this worker thread */
    p = newproc();
    if(pthread_setspecific(prdakey, p))
        panic("emuinit_worker: pthread_setspecific failed");
    machup = p;

    /* Now emuinit can use 'up' */
    emuinit(imod);

    return NULL;  /* Never reached - emuinit never returns */
}
#endif

void
libinit(char *imod)
{
    struct passwd *pw;
    Proc *p;
    char sys[64];

    setsid();
        
    // setup personality
    gethostname(sys, sizeof(sys));
    kstrdup(&ossysname, sys);
    getnobody();
    
    if(dflag == 0)
        termset();

    setsigs();

    if(pthread_mutex_init(&rendezvouslock, pthread_mutexattr_default))
         panic("pthread_mutex_init");

    if(pthread_key_create(&prdakey,NULL))
        print("key_create failed\n");
    
    p = newproc();
    if(pthread_setspecific(prdakey, p))
        panic("set specific thread data failed\n");
    machup = p;
    
    pw = getpwuid(getuid());
    if(pw != nil)
        kstrdup(&eve, pw->pw_name);
    else
        print("cannot getpwuid\n");
    
    up->env->uid = getuid();
    up->env->gid = getgid();

#ifdef GUI_SDL3
    /* SDL3/Cocoa: Spawn emuinit on worker thread so main thread stays free for NSRunLoop */
    pthread_t worker_thread;

    /* Use emuinit_worker wrapper - sets up Proc for worker thread */
    if(pthread_create(&worker_thread, NULL, emuinit_worker, imod) != 0)
        panic("libinit: pthread_create failed for emuinit worker");

    pthread_detach(worker_thread);

    /* Give worker thread a moment to start */
    usleep(50000);  /* 50ms */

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
    if(n <= 0)
        pexit("keyboard thread", 0);
    
    switch(buf[0]) {
        case '\r':
            buf[0] = '\n';
            break;
        case DELETE:
            buf[0] = 'H' - '@';
            break;
        case CTRLC:
            cleanexit(0);
            break;
    }
    return buf[0];
}

enum
{
    NHLOG	= 7,
    NHASH	= (1<<NHLOG)
};

typedef struct Tag Tag;
struct Tag
{
    void*	tag;
    ulong	val;
    pthread_cond_t cv;
    Tag*	next;
};

static	Tag*	ht[NHASH];

/*
 * A thread waits in one rendezvous at a time, so its Tag is its own.
 * It was malloc'd, and a main pool with no room for one took the
 * emulator down in osblock.
 */
static	__thread Tag	mytag = { .cv = PTHREAD_COND_INITIALIZER };
//static	Lock	hlock;

static ulong
erendezvous(void *tag, ulong value)
{
    int h;
    ulong rval;
    Tag *t, **l;
    
    h = (ulong)tag & (NHASH-1);

//    lock(&hlock);
    pthread_mutex_lock(&rendezvouslock);
    l = &ht[h];
    for(t = ht[h]; t; t = t->next) {
        if(t->tag == tag) {
            rval = t->val;
            t->val = value;
            t->tag = 0;
            /* before the unlock: after it, t's thread may have gone, and t with it */
            if(pthread_cond_signal(&(t->cv)))
                panic("pthread_cond_signal");
            pthread_mutex_unlock(&rendezvouslock);
//            unlock(&hlock);
            return rval;		
        }
    }
    
    t = &mytag;
    t->tag = tag;
    t->val = value;
    t->next = *l;
    *l = t;
//    pthread_mutex_unlock(&rendezvouslock);
//    unlock(&hlock);
    
    while(t->tag != nil)
        pthread_cond_wait(&(t->cv),&rendezvouslock);
    
//    pthread_mutex_lock(&rendezvouslock);
//    lock(&hlock);
    rval = t->val;
    for(l = &ht[h]; *l != nil; l = &(*l)->next)
        if(*l == t) {
            *l = t->next;
            break;
        }
    pthread_mutex_unlock(&rendezvouslock);
//    unlock(&hlock);

    return rval;
}

/*
 * Return an abitrary millisecond clock time
 */
long
osmillisec(void)
{
    static long sec0 = 0, usec0;
    struct timeval t;

    if(gettimeofday(&t, NULL)<0)
        return(0);
    if(sec0==0) {
        sec0 = t.tv_sec;
        usec0 = t.tv_usec;
    }
    return((t.tv_sec-sec0)*1000+(t.tv_usec-usec0+500)/1000);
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
    time.tv_sec = milsec / 1000;
    time.tv_nsec = (milsec % 1000) * 1000000;
    nanosleep(&time, nil);
    return 0;
}

int
limbosleep(ulong milsec)
{
    return osmillisleep(milsec);
}

void
osyield(void)
{
    pthread_yield_np();
    // sched_yield();
}

void
ospause(void)
{
    for(;;)
        pause();
}

void
oslopri(void)
{
//  pthread_setschedparam(pthread_t thread,  int policy, const struct sched_param *param);
    setpriority(PRIO_PROCESS, 0, getpriority(PRIO_PROCESS,0)+4);
}

__typeof__(sbrk(0))
sbrk(int size)
{
    void *brk;
    kern_return_t   err;
    
    err = vm_allocate( (vm_map_t) mach_task_self(),
                       (vm_address_t *)&brk,
                       size,
                       VM_FLAGS_ANYWHERE);
    if (err != KERN_SUCCESS)
        brk = (void*)-1;
    
    return brk;
}
