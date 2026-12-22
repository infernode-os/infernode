#ifndef _GNU_SOURCE
#define _GNU_SOURCE	/* for pthread_getattr_np on Linux */
#endif

#include	"dat.h"
#include	"fns.h"
#include	"error.h"

#undef _POSIX_C_SOURCE
#undef getwd

#include	<unistd.h>
#include	<signal.h>
#include 	<pthread.h>
#include	<limits.h>
#include	<errno.h>
#include	<semaphore.h>

#if defined(__NetBSD__) || defined(LINUX_ARM) || defined(LINUX_AMD64) || defined(LINUX_ARM64) || defined(LINUX_RISCV64) || defined(__BIONIC__)
#include	<sched.h>
/* pthread_yield is a glibc-era non-POSIX extension that Bionic dropped
 * in NDK r28+. sched_yield is the POSIX standard and identical in
 * semantics. Macro-redirect so the existing call site below builds
 * everywhere. */
#define pthread_yield() (sched_yield())
#endif

#ifdef __NetBSD__
#define PTHREAD_STACK_MIN ((size_t)sysconf(_SC_THREAD_STACK_MIN))
#endif



typedef struct Osdep Osdep;
struct Osdep {
	sem_t	sem;
	pthread_t	self;
};

static pthread_key_t  prdakey;
#ifdef __ANDROID__
static Proc *machup;	/* unused: up is getup() there (emu.h) */
#else
__thread Proc *machup;	/* up, where emu.h makes it this (see there) */
#endif

extern int dflag;

Proc*
getup(void)
{
	return pthread_getspecific(prdakey);
}

void
pexit(char *msg, int t)
{
	Osenv *e;
	Proc *p;
	Osdep *os;

	USED(t);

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
		free(e->user);
	}
	free(p->prog);
	os = p->os;
	if(os != nil){
		sem_destroy(&os->sem);
		free(os);
	}
	/*
	 * Forget p before freeing it. lock() and unlock() count into
	 * up->nlocks, and free(p) takes the pool lock (as can anything
	 * pthread_exit allocates through our malloc). With
	 * up still set they write into p after it is back in the pool;
	 * another thread that has just been handed that memory sees a
	 * transient +1 in the high half of a pointer (nlocks is at 0x64
	 * on amd64), and dereferences an address 4GB out. The kbd kproc
	 * exits at once when stdin is at EOF (</dev/null), so this raced
	 * the namespace setup in emuinit about one launch in 700.
	 */
	pthread_setspecific(prdakey, nil);
	machup = nil;
	free(p);
	pthread_exit(0);
}

static void*
tramp(void *arg)
{
	Proc *p;
	Osdep *os;

	p = arg;
	os = p->os;
	os->self = pthread_self();
	if(pthread_setspecific(prdakey, arg))
		panic("set specific data failed in tramp\n");
	machup = arg;
	p->func(p->arg);
	pexit("{Tramp}", 0);
	return nil;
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
	Osdep *os;

	/*
	 * Waited for, not panicked over: kproc gives its callers no error
	 * to raise (release() among them), and a main pool set too small
	 * (-pmain) took the emulator down here.
	 */
	while((p = newproc()) == nil)
		waitmem();

	while((os = malloc(sizeof(*os))) == nil)
		waitmem();
	os->self = 0;	/* set by tramp */
	sem_init(&os->sem, 0, 0);
	p->os = os;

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

	strncpy(p->text, name, KNAMELEN-1);
	p->text[KNAMELEN-1] = '\0';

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

	memset(&attr, 0, sizeof(attr));
	if(pthread_attr_init(&attr) == -1)
		panic("pthread_attr_init failed");
	if(flags & KPX11)
		pthread_attr_setstacksize(&attr, 512*1024);	/* could be a parameter */
	else if(KSTACK > 0)
		pthread_attr_setstacksize(&attr, (KSTACK < PTHREAD_STACK_MIN? PTHREAD_STACK_MIN: KSTACK)+1024);
#ifndef __BIONIC__
	/* Bionic does not implement pthread_attr_setinheritsched (the
	 * inherit-sched attribute is unsupported; new threads inherit
	 * scheduling from the creator by default, which is exactly what
	 * PTHREAD_INHERIT_SCHED requests). Skip on Bionic — no behavioural
	 * change, just removing a missing function reference. Phase 0. */
	pthread_attr_setinheritsched(&attr, PTHREAD_INHERIT_SCHED);
#endif
	pthread_attr_setdetachstate(&attr, PTHREAD_CREATE_DETACHED);
	if(pthread_create(&thread, &attr, tramp, p))
		panic("thr_create failed\n");
	pthread_attr_destroy(&attr);
}

/* called to wake up kproc blocked on a syscall */
void
oshostintr(Proc *p)
{
	Osdep *os;

	os = p->os;
	if(os != nil && os->self != 0)
		pthread_kill(os->self, SIGUSR1);
}

/*
 * a signal to p's thread: the profiler's, to read where its compiled
 * code is (Linux/os.c's procpc)
 */
int
osprocsignal(Proc *p, int sig)
{
	Osdep *os;

	os = p->os;
	if(os == nil || os->self == 0)
		return -1;
	return pthread_kill(os->self, sig);
}

void
osblock(void)
{
	Osdep *os;

	os = up->os;
	while(sem_wait(&os->sem))
		{}	/* retry on signals (which shouldn't happen) */
}

void
osready(Proc *p)
{
	Osdep *os;

	os = p->os;
	sem_post(&os->sem);
}

void
kprocinit(Proc *p)
{
	if(pthread_key_create(&prdakey, NULL))
		panic("key_create failed");
	if(pthread_setspecific(prdakey, p))
		panic("set specific thread data failed");
	machup = p;
}

/*
 * Set thread-local Proc for a new thread (prdakey must already exist).
 * Used by GUI worker threads that need their own Proc.
 */
void
kprocsetup(Proc *p)
{
	Osdep *os;

	os = malloc(sizeof(*os));
	if(os == nil)
		panic("kprocsetup: no memory");
	os->self = pthread_self();
	sem_init(&os->sem, 0, 0);
	p->os = os;

	if(pthread_setspecific(prdakey, p))
		panic("kprocsetup: pthread_setspecific failed");
	machup = p;
}

void
osyield(void)
{
//	pthread_yield_np();
	/* define pthread_yield to be sched_yield or pthread_yield_np if required */
	pthread_yield();
}

void
ospause(void)
{
	/* Keep the process leader visible while the emulator workers run. */
	for(;;)
		pause();
}

void
oslopri(void)
{
	struct sched_param param;
	int policy;
	pthread_t self;

	self = pthread_self();
	pthread_getschedparam(self, &policy, &param);
	param.sched_priority = sched_get_priority_min(policy);
	pthread_setschedparam(self,  policy, &param);
}
