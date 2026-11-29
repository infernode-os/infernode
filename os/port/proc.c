/*
 * Imported from upstream Inferno os/port/proc.c.
 *
 * DIVERGENCE FROM UPSTREAM: the embedded Locks in procalloc and Schedq
 * are named, and their call sites are explicit. Upstream uses Plan 9
 * anonymous members and passes the container; clang has no working
 * equivalent (see os/bcm2837/README.md).
 *
 * Note what "lock(runq)" meant and still means: runq is an ARRAY, so
 * that call locked runq[0], which serves as the single master lock
 * covering every run queue -- while rq = &runq[p->pri] selects which
 * queue is actually manipulated. It is now spelled lock(&runq[0].l),
 * which is the same lock. Rewriting it as lock(&rq->l) would look
 * tidier and would be a different, finer-grained locking discipline
 * than the one this code was written against.
 */

#include	"u.h"
#include	"../port/lib.h"
#include	"mem.h"
#include	"dat.h"
#include	"fns.h"
#include	"../port/error.h"
#include	<interp.h>

Ref	pidalloc;

struct
{
	Lock	l;
	Proc*	arena;
	Proc*	free;
}procalloc;

static void	procstacks(void);

typedef struct
{
	Lock	l;
	Proc*	head;
	Proc*	tail;
}Schedq;

static Schedq	runq[Nrq];
static ulong	occupied;
int	nrdy;

char *statename[] =
{			/* BUG: generate automatically */
	"Dead",
	"Moribund",
	"Ready",
	"Scheding",
	"Running",
	"Queueing",
	"Wakeme",
	"Broken",
	"Stopped",
	"Rendez",
};

/*
 * Always splhi()'ed.
 */
void
schedinit(void)		/* never returns */
{
	Proc *p;

	setlabel(&m->sched);
	/*
	 * CAPTURE the outgoing process before clearing m->proc -- and
	 * understand why, because this line held the whole SMP port
	 * hostage for a day. `up` is not a variable any more: it is
	 * m->proc behind a macro. Upstream's code nils m->proc early
	 * and goes on handling `up`, which upstream could do because
	 * its `up` was a separate global that kept its value. Here the
	 * nil went through the macro and every following reference --
	 * the state switch, ready(), the mach clear -- quietly operated
	 * on address zero. Preempted processes were never re-queued,
	 * sleeping processes kept a stale mach forever, and runproc
	 * rejected them on the mach test until the machine sat with
	 * four idle cores, two Ready processes, and half a billion
	 * futile lock acquisitions. The trace that convicted it was a
	 * SETm with no CLRm ever following.
	 */
	p = up;
	if(p) {
		m->proc = nil;
		/*
		 * mach is cleared BEFORE the proc becomes visible on the
		 * run queue: by the time this label resumes, setlabel()
		 * on the outgoing side has completed and the old core
		 * has no further claim. Clearing it after ready() would
		 * publish a Ready process that other cores' runproc
		 * must reject on the mach test.
		 */
		/*
		 * The barrier comes BEFORE the publish. mach=nil is the
		 * signal that this process may be resumed elsewhere; the
		 * stores it licenses are the context setlabel() just
		 * saved. Written the other way round -- nil first,
		 * barrier after -- another core can observe mach==0,
		 * dequeue, and gotolabel into a half-saved Label. That
		 * is not a theoretical ordering nicety: it presented as
		 * PC-alignment faults on addresses that decode as ASCII
		 * and error-stack overflows in processes that were
		 * momentarily running on two cores' worth of state.
		 */
		coherence();
		SETMACH(p, nil);
		switch(p->state) {
		case Running:
			p->samecore = 1;	/* see mayrun */
			ready(p);
			break;
		case Moribund:
			SETSTATE(p, Dead);
/*
			edfstop(p);
			if(p->edf){
				free(p->edf);
				p->edf = nil;
			}
*/
			/*
			 * Holding locks from pexit:
			 * 	procalloc
			 */
			p->qnext = procalloc.free;
			procalloc.free = p;
			unlock(&procalloc.l);
			break;
		}
	}
	sched();
}

/*
 * Kernel image bounds, from the linker script. Both boards define
 * these; text/rodata/data is [_start, __bss_start).
 */
extern char _start[], __bss_start[];

void
sched(void)
{
	/*
	 * sched() switches stacks, so it must be running on the stack it
	 * thinks it is. up and the actual stack pointer disagreeing is
	 * the one thing that makes every later symptom incomprehensible:
	 * setlabel() below records the WRONG stack into up->sched, and
	 * the eventual gotolabel() resumes the process somewhere it never
	 * ran, with the corruption surfacing an unbounded time later as a
	 * bad PSTATE, a jump into data, or a fault from an exception
	 * level this kernel never uses.
	 *
	 * Check it here, where the question is cheap and the answer is
	 * exact, rather than inferring it afterwards from wreckage.
	 */
	if(up != nil && up->kstack != nil){
		uintptr sp = (uintptr)&sp;	/* a local IS the stack */

		if(sp < (uintptr)up->kstack || sp > (uintptr)up->kstack + KSTACK)
			panic("sched: pid %lud sp %lux outside kstack %lux..%lux",
				up->pid, sp, (uintptr)up->kstack,
				(uintptr)up->kstack + KSTACK);
	}

	if(up) {
		splhi();
		procsave(up);
		if(setlabel(&up->sched)) {
			procrestore(up);
			spllo();
			return;
		}
		gotolabel(&m->sched);
	}
	up = runproc();
	if(!procok(up))
		panic("sched: runproc gave %#p, outside the Proc arena %#p..%#p",
			up, procalloc.arena, procalloc.arena + conf.nproc);
	/*
	 * Reader half of schedinit's publish: mach==0 was checked under
	 * the run-queue lock, but the Label about to be jumped through
	 * was written on another core after that core's last
	 * synchronising store. Pair the barrier so the context is fully
	 * visible before gotolabel trusts it.
	 */
	coherence();
	/*
	 * Tripwire: a dequeued process whose mach is still set is about
	 * to run on two cores at once. runproc checked this under the
	 * lock; if it trips HERE the corruption raced in after -- and
	 * naming both cores at the instant is worth infinitely more
	 * than the wild-PC panic thirty milliseconds later.
	 */
	if(up->mach != MACHP(m->machno))
		panic("double-run: %s mach=cpu%d on cpu%d",
			up->text, up->mach != nil ? (int)((Mach*)up->mach - MACHP(0)) : -1, m->machno);
	SETSTATE(up, Running);
	m->proc = up;
	/*
	 * R on this core is now this process's VM's (interp.h): a process
	 * holding one VM's interpreter must never run against another's
	 * registers, here or after a move to another core.
	 */
#ifdef VMREGPERMACH
	if(up->vm != nil)
		m->vmreg = up->vm;
#endif

	/*
	 * gotolabel() is an unconditional branch through up->sched.pc, so a
	 * bad word here fails at whatever address it lands on rather than
	 * where it was written. Label is also the first field of Proc, which
	 * makes it the first thing an overrun into a Proc destroys. Check it
	 * while it can still be attributed.
	 */
	if(up->sched.pc < (uintptr)_start || up->sched.pc >= (uintptr)__bss_start)
		panic("sched: pid %lud label pc %lux not in text (sp %lux kstack %lux)",
			up->pid, up->sched.pc, up->sched.sp, (uintptr)up->kstack);

	/*
	 * The label's sp matters as much as its pc: gotolabel installs it
	 * directly, so a bad one puts the resumed process on a stack it
	 * does not own, and the damage only surfaces once something
	 * overflows into whatever is next in .bss.
	 */
	if(up->sched.sp < (uintptr)up->kstack ||
	   up->sched.sp > (uintptr)up->kstack + KSTACK)
		panic("sched: pid %lud label sp %lux outside kstack %lux..%lux",
			up->pid, up->sched.sp, (uintptr)up->kstack,
			(uintptr)up->kstack + KSTACK);

	gotolabel(&up->sched);
}

void
ready(Proc *p)
{
	int s;
	Schedq *rq;

	s = splhi();
/*
	if(edfready(p)){
		splx(s);
		return;
	}
*/
	rq = &runq[p->pri];
	lock(&runq[0].l);
	/*
	 * Tripwire: readying a proc that is already Ready means two
	 * paths raced to enqueue it -- the queue would hold it twice
	 * and two cores would dequeue one context.
	 */
	if(p->state == Ready)
		panic("ready: %s already Ready (cpu%d, caller %#p)",
			p->text, m->machno, getcallerpc(&p));
	/*
	 * A proc that is Running with a core's Mach on it is not
	 * waiting for anything, and a proc that is Scheding has just
	 * been dequeued by a core that is about to run it. Readying
	 * either puts a live proc on the run queue a second time, and
	 * two cores then resume the same saved context -- the shared
	 * error stack of #622. The one legitimate ready() of a Running
	 * proc is schedinit's, for the proc it is switching away from,
	 * and that one has cleared mach first; a new proc is Scheding
	 * with no mach yet. Name any other.
	 */
	if((p->state == Running || p->state == Scheding) && p->mach != nil){
		print("ready: %lud:%s is %s on cpu%d, readied from cpu%d caller %#p\n",
			p->pid, p->text, statename[p->state],
			p->mach != nil ? (int)((Mach*)p->mach - MACHP(0)) : -1,
			m->machno, getcallerpc(&p));
		ptracedump(p);
	}
	p->rnext = 0;
	if(rq->tail)
		rq->tail->rnext = p;
	else
		rq->head = p;
	rq->tail = p;

	nrdy++;
	occupied |= 1<<p->pri;
	p->readyts = fastticks(nil);
	SETSTATEC(p, Ready, getcallerpc(&p));	/* who readied it */
	unlock(&runq[0].l);
	splx(s);
	idlewake();	/* an idle core may be waiting in wfe for exactly this */
}

int
anyready(void)
{
	/* same priority only */
	return occupied & (1<<up->pri);
}

int
anyhigher(void)
{
	return occupied & ((1<<up->pri)-1);
}

int
preemption(int tick)
{
	if(up != nil && up->state == Running && !up->preempted &&
	   (anyhigher() || tick && anyready())){
		up->preempted = 1;
		sched();
		splhi();
		up->preempted = 0;
		return 1;
	}
	return 0;
}
		
/*
 * May this core run p?
 *
 * Wired procs run where they are wired. And a proc that was PREEMPTED
 * -- interrupted at an arbitrary instruction and put on the run queue
 * by schedinit -- resumes only on the core it was taken from. Reason:
 * clang compiles `up` (m->proc, m being the fixed register x28) as a
 * copy of x28 into a scratch register followed by the load, and the
 * trap path restores every register but x28 on the way back. A proc
 * interrupted between those two instructions and resumed on another
 * core reads the OLD core's Mach through the copy: `up` is then
 * whichever proc that core happens to be running, and the caller pushes
 * its error label on that proc's stack, links that proc into the alarm
 * list, and so on. The board caught it in the act in tsleep (#622):
 * "up is 40:dis but the stack is 37:dis's, m->proc 37" -- two reads of
 * the same field in one statement, two answers. -ffixed-x28 keeps m in
 * a register; it cannot keep the compiler from copying it. A proc that
 * BLOCKED (Wakeme, Queueing) did so through a call, where no scratch
 * copy is live, and may migrate; one that was still Running when it
 * was switched out -- by either preemption path, or a yield from
 * inside a spinning lock -- is pinned by schedinit for one resume.
 * p->mp is the core that ran it last.
 */
static int
mayrun(Proc *p)
{
	if(p->wired != nil && p->wired != MACHP(m->machno))
		return 0;
	if(p->samecore && p->mp != nil && p->mp != MACHP(m->machno))
		return 0;
	return 1;
}

Proc*
runproc(void)
{
	Proc *p, *l;
	Schedq *rq, *erq;

	erq = runq + Nrq - 1;
loop:
	splhi();
	/*
	 * Walk EVERY priority looking for something this core may run,
	 * and only idle when none of them holds one. The first SMP
	 * version restarted the whole search whenever the best queue
	 * held only processes wired to another core -- which, with the
	 * run queue non-empty, is a hard spin at splhi hammering the run
	 * queue lock from every idle core at once. Three cores did
	 * exactly that to the fourth within a second of the first wired
	 * process becoming ready, and the machine stalled inside its own
	 * scheduler.
	 */
	for(rq = runq; ; rq++){
		if(rq > erq){
			idlehands();
			spllo();
			goto loop;
		}
		if(rq->head == 0)
			continue;
		/*
		 * Peek WITHOUT the lock first. Three idle cores taking
		 * the run-queue lock just to discover a queue holds only
		 * work wired to somebody else turned the scheduler into
		 * a lock convoy -- every PC sample on every core landed
		 * in runproc, canlock or _tas, and the machine stalled
		 * inside its own scheduler with all four cores busy.
		 * The peek races with concurrent dequeues, harmlessly:
		 * a stale sighting is re-checked under the lock, a
		 * missed one is caught on the next pass, and ready()'s
		 * sev ends any wait that matters.
		 */
		for(p = rq->head; p != nil; p = p->rnext)
			if(mayrun(p))
				break;
		if(p == nil)
			continue;	/* nothing here for this core */
		if(!canlock(&runq[0].l))
			continue;	/* busy; try the next queue, not the world */
		l = nil;
		for(p = rq->head; p != nil; l = p, p = p->rnext){
			if(!mayrun(p))
				continue;
			if(p->mp == nil || p->mp == MACHP(m->machno) ||
			   p->movetime < MACHP(0)->ticks)
				break;
		}
		if(p == nil){
			/* second pass: anything here this core MAY run */
			for(p = rq->head, l = nil; p != nil; l = p, p = p->rnext)
				if(mayrun(p))
					break;
		}
		if(p != nil)
			break;		/* found one; rq and l are set */
		unlock(&runq[0].l);	/* the peek was stale; move on */
	}
	/*
	 * Choose the first one we last ran on this processor at this
	 * level, or that hasn't moved recently.
	 *
	 * l must come out of this as p's PREDECESSOR: the unlink below
	 * uses it for both "l->rnext = p->rnext" and "rq->tail = l".
	 * Upstream never advances it -- the loop increments only p -- so
	 * l is always nil, and choosing anything other than the head then
	 * runs "rq->head = p->rnext", which drops every process ahead of
	 * p off the queue. They are never scheduled again, nrdy is
	 * decremented once for all of them, and the level's bit in
	 * "occupied" is left describing a queue that no longer holds
	 * them.
	 *
	 * It survives upstream because on a uniprocessor the head almost
	 * always satisfies the test and the loop breaks immediately.
	 * That makes it latent rather than absent, which is the worst
	 * kind of bug to inherit.
	 *
	 * When the loop runs to completion p is nil and we fall back to
	 * the head, so l has to be reset -- at that point it is the TAIL,
	 * not the head's predecessor.
	 */
	/*
	 * p->mach==0 only when the process's state is fully saved. A
	 * nonzero mach here means the proc was readied while its old
	 * core is still in the act of switching away from it -- a real
	 * window on SMP -- and running it now would resume a context
	 * that is still being written. Upstream answered with "goto
	 * loop", which on a uniprocessor retried into progress; with
	 * this core looping and the queue otherwise empty it became an
	 * invisible infinite rejection -- half a billion lock
	 * acquisitions, five dequeues, and a scheduler that looked
	 * haunted. Say so (rate-limited) while the window is studied,
	 * and retry.
	 */
	if(p == 0 || p->mach) {
		unlock(&runq[0].l);
		/*
		 * Not straight back round. A proc still marked with a core
		 * is here until that core gets the lock to finish with it,
		 * and this loop at splhi takes and frees that lock faster
		 * than a core spinning in ready() can win it: on a Pi 5 the
		 * lock read as held 20 million times in a row, with every
		 * holder having released it, until lock() called it a loop
		 * and panicked. Whether it did depended on where runq landed.
		 * Let go for a moment, with interrupts on.
		 */
		spllo();
		microdelay(1);
		goto loop;
	}
	if(p->rnext == nil)
		rq->tail = l;
	if(l)
		l->rnext = p->rnext;
	else
		rq->head = p->rnext;
	if(rq->head == nil){
		rq->tail = nil;
		occupied &= ~(1<<p->pri);
	}
	nrdy--;
	if(p->dbgstop){
		SETSTATE(p, Stopped);
		unlock(&runq[0].l);
		goto loop;
	}
	if(p->state != Ready)
		print("runproc %s %lud %s\n", p->text, p->pid, statename[p->state]);
	/*
	 * Claim it for this core HERE, under the run queue lock, not in
	 * sched() after the lock is dropped. Between this dequeue and
	 * sched() setting mach there was a window in which the proc was
	 * off the queue, Scheding, with mach nil -- and a ready() landing
	 * in it (one is known: see the print in ready()) put the proc
	 * back on the queue for a second core to dequeue with mach still
	 * nil, so that two cores resumed one saved context. With mach set
	 * at the dequeue, the second core's runproc refuses it.
	 */
	SETSTATE(p, Scheding);
	SETMACH(p, MACHP(m->machno));
	p->samecore = 0;
	unlock(&runq[0].l);
	if(p->readyts != 0){
		uvlong d = probeus(p->readyts);
		if(d > 20000)
			notelate("run", p->pid, p->text, d);
	}
	/*
	 * The birth of a double-run, if there is one: this core has just
	 * taken p off the run queue, and some other core's m->proc is p
	 * -- that core is still executing it. Say so, with p's recording
	 * of every state and mach write, before both cores go on.
	 */
	{
		int c;

		for(c = 0; c < conf.nmach; c++)
			if(c != m->machno && MACHP(c)->proc == p){
				print("runproc: cpu%d dequeued %lud:%s while cpu%d has it as its proc (state was %s)\n",
					m->machno, p->pid, p->text, c, statename[p->state]);
				ptracedump(p);
			}
	}
	if(p->mp != MACHP(m->machno))
		p->movetime = MACHP(0)->ticks + HZ/10;
	p->mp = MACHP(m->machno);

/*
	if(edflock(p)){
		edfrun(p, rq == &runq[PriEdf]);	// start deadline timer and do admin
		edfunlock();
	}
*/
	return p;
}

int
setpri(int pri)
{
	int p;

	/* called by up so not on run queue */
	p = up->pri;
	up->pri = pri;
	if(up->state == Running && anyhigher())
		sched();
	return p;
}

Proc*
newproc(void)
{
	Proc *p;

	lock(&procalloc.l);
	for(;;) {
		if(p = procalloc.free)
			break;

		unlock(&procalloc.l);
		resrcwait("no procs");
		lock(&procalloc.l);
	}
	procalloc.free = p->qnext;
	unlock(&procalloc.l);

	p->type = Unknown;
	p->vm = &vm0;		/* the VM a new process belongs to; kproc gives it its creator's */
#ifdef PROCTRACE
	p->ptracen = 0;
#endif
	SETSTATE(p, Scheding);
	p->pri = PriNormal;
	p->psstate = "New";
	SETMACH(p, 0);
	p->samecore = 0;
	p->qnext = 0;
	p->fpstate = FPINIT;
	p->kp = 0;
	p->killed = 0;
	p->swipend = 0;
	p->intpend = 0;
	p->mp = 0;
	p->wired = nil;		/* stale wiring on a recycled Proc is a proc
				 * no core will ever agree to run */
	p->movetime = 0;
	p->delaysched = 0;
	p->edf = nil;

	/*
	 * The previous occupant's user name, freed here because this is
	 * the last instant anyone can see it.
	 *
	 * Procs are recycled through procalloc.free, and defenv comes
	 * back with them. Nothing on the way out frees defenv.user:
	 * pexit() closes the four groups and stops, and the Moribund arm
	 * of sched() only relinks the Proc. So the string kstrdup()'d
	 * below -- and again in kproc(), which replaces "*nouser" with
	 * the real name -- was still allocated when the Proc was reused,
	 * and the memset that follows overwrote the only pointer to it.
	 * One leaked allocation per process, forever, which on a board
	 * that spawns and reaps constantly is the whole pool given away
	 * a few bytes at a time.
	 *
	 * free(nil) is a no-op and the arena arrives zeroed from
	 * xalloc(), so the first use of each Proc frees nothing. Nothing
	 * aliases this pointer either: every other holder of a user name
	 * -- Prog osenvs in dis.c, srv, exportfs, ssl -- takes its own
	 * kstrdup() copy, and delprog() frees the Prog's.
	 */
	free(p->defenv.user);
	memset(&p->defenv, 0, sizeof(p->defenv));
	p->env = &p->defenv;
	p->dbgreg = 0;
	kstrdup(&p->env->user, "*nouser");
	p->env->errstr = p->env->errbuf0;
	p->env->syserrstr = p->env->errbuf1;
	p->guard1 = Procguard;
	p->guard2 = Procguard;

	p->pid = incref(&pidalloc);
	if(p->pid == 0)
		panic("pidalloc");
	if(p->kstack == 0)
		p->kstack = smalloc(KSTACK);

	/*
	 * Guard word at the base of the kernel stack.
	 *
	 * A kernel stack that runs off its bottom does not fault -- it
	 * keeps descending into whatever the pool handed out below it, so
	 * the failure appears somewhere else entirely and much later. The
	 * guard turns "sp is somewhere impossible" into "this process
	 * overflowed its stack", which are very different bugs.
	 */
	*(ulong*)p->kstack = KSTACKGUARD;
	addprog(p);

	return p;
}

void
procinit(void)
{
	Proc *p;
	int i;

	procalloc.free = xalloc(conf.nproc*sizeof(Proc));
	procalloc.arena = procalloc.free;

	p = procalloc.free;
	for(i=0; i<conf.nproc-1; i++,p++)
		p->qnext = p+1;
	p->qnext = 0;

	debugkey('p', "processes", procdump, 0);
	debugkey('k', "kernel stacks", procstacks, 0);
	alarminit();
}

void
sleep(Rendez *r, int (*f)(void*), void *arg)
{
	int s;

	if(up == nil)
		panic("sleep() not in process (%lux)", getcallerpc(&r));
#ifdef CHAOS
	chaossleep();
#endif
	/*
	 * spl is to allow lock to be called
	 * at interrupt time. lock is mutual exclusion
	 */
	s = splhi();

	lock(&up->rlock);
	lock(&r->l);

	/*
	 * if killed or condition happened, never mind; or interrupted
	 * while it was not asleep (intpend: swiproc)
	 */
	/*
	 * A device layer may translate the first Eintr before a released Prog
	 * returns to the VM.  Revocation is durable, so it may not sleep again
	 * in that original call.  Exit cleanup uses bounded device-specific
	 * waits under up->killing and is deliberately exempt here.
	 */
	if(up->killed || up->intpend || (up->killing == 0 && upkilled()) || f(arg)){
		unlock(&r->l);
	}else{

		/*
		 * now we are committed to
		 * change state and call scheduler
		 */
		if(r->p != nil) {
			print("double sleep pc=0x%lux %lud %lud r=0x%lux\n", getcallerpc(&r), r->p->pid, up->pid, r);
			dumpstack();
			panic("sleep");
		}
		SETSTATE(up, Wakeme);
		r->p = up;
		unlock(&r->l);
		up->swipend = 0;
		up->r = r;	/* for swiproc */
		unlock(&up->rlock);

		sched();
		splhi();	/* sched does spllo */

		lock(&up->rlock);
		up->r = nil;
	}

	if(up->killed || up->swipend || up->intpend || (up->killing == 0 && upkilled())) {
		up->killed = 0;
		up->swipend = 0;
		up->intpend = 0;
		unlock(&up->rlock);
		splx(s);
		error(Eintr);
	}
	unlock(&up->rlock);
	splx(s);
}

int
tfn(void *arg)
{
	return MACHP(0)->ticks >= up->twhen || (*up->tfn)(arg);
}

void
tsleep(Rendez *r, int (*fn)(void*), void *arg, int ms)
{
	ulong when;
	Proc *f, **l;

	if(up == nil)
		panic("tsleep() not in process (0x%lux)", getcallerpc(&r));
	/*
	 * Tripwire: a Rendez in the zero page is &up->sleep computed
	 * through a NULL up -- the caller read the macro on a core
	 * whose m->proc was nil and the null-check above never saw it
	 * because up was re-read non-null by the time control got here.
	 * Catch it by the address, at the callsite, with the core named.
	 */
	if((uintptr)r < 0x1000)
		panic("tsleep: zero-page rendez %#p caller %#lux cpu%d proc %s",
			r, getcallerpc(&r), m->machno, up->text);

	when = MS2TK(ms)+MACHP(0)->ticks;
	/*
	 * ilock, not lock: nobody may be taken off a core holding this.
	 *
	 * Every other lock that is spun for with interrupts off -- a
	 * Rendez, up->rlock, the run queue -- is only ever TAKEN with
	 * interrupts off, by sleep(), wakeup() and ready(), so its holder
	 * cannot be preempted and a spinner never waits for anything but
	 * a running proc. talarm was the exception. Ordinary callers took
	 * it here at spllo, where hzclock() may preempt them (most easily
	 * just after _tas() succeeds, still at ordinary priority with
	 * l->pc not yet set; also inside unlock()), while usbdwc's
	 * chanwait() calls tsleep() at splhi and so spins for it with
	 * interrupts off, unable to yield. Since #622 a proc preempted
	 * while Running returns only to the core it left: preempt a
	 * holder there, let that core run ether0rx, and ether0rx spins on
	 * the one core the holder needs. "lock loop ... key 0x1 ... held
	 * by pc 0x0" on talarm, five hours into the pre-release soak
	 * (#681); 40 to 125 seconds under tsleepstorm, six times of six.
	 *
	 * checkalarms() takes it with canlock() from the clock interrupt
	 * and is not held up: on this core interrupts are off while it is
	 * held here, and from another core canlock() simply fails and the
	 * next tick tries again.
	 */
	ilock(&talarm.l);
	/* take out of list if checkalarm didn't */
	if(up->trend) {
		l = &talarm.list;
		for(f = *l; f; f = f->tlink) {
			if(f == up) {
				*l = up->tlink;
				break;
			}
			l = &f->tlink;
		}
	}
	/* insert in increasing time order */
	l = &talarm.list;
	for(f = *l; f; f = f->tlink) {
		if(f->twhen >= when)
			break;
		l = &f->tlink;
	}
	up->trend = r;
	up->twhen = when;
	up->tfn = fn;
	up->tlink = *l;
	*l = up;
	iunlock(&talarm.l);

	if(waserror()){
		up->twhen = 0;
		nexterror();
	}
	sleep(r, tfn, arg);
	up->twhen = 0;
	poperror();
}

int
wakeup(Rendez *r)
{
	Proc *p;
	int s;

	s = splhi();
	lock(&r->l);
	p = r->p;
	if(p){
		r->p = nil;
		if(p->state != Wakeme)
			panic("wakeup: state");
	}
	unlock(&r->l);
	/* The awakened process can run now: hands off r before ready(). */
	if(p)
		ready(p);
	splx(s);
	return p != nil;
}

void
swiproc(Proc *p, int interp)
{
	ulong s;
	Rendez *r;

	if(p == nil)
		return;

	s = splhi();
	lock(&p->rlock);
	if(!interp)
		p->killed = 1;
	r = p->r;
	if(r != nil) {
		lock(&r->l);
		if(r->p == p){
			p->swipend = 1;
			r->p = nil;
			unlock(&r->l);
			unlock(&p->rlock);
			/* The interrupted process can run now: hands off r and p. */
			ready(p);
			splx(s);
			return;
		}
		unlock(&r->l);
	}else if(interp && p->iprog != nil){
		/*
		 * Not asleep: a released Prog's kill came while its proc ran
		 * the kernel between sleeps, and was lost; the proc then slept
		 * in the read or the mount it went on to, unkillable, until
		 * that returned of its own accord (a console read: when the
		 * next line was typed, taking it from the shell; nativefuzz).
		 * Kept for its next sleep, as emu does. Only for a Prog,
		 * released and not yet back in the VM: acquire clears it.
		 */
		p->intpend = 1;
	}
	unlock(&p->rlock);
	splx(s);
}

/* Interrupt p only while it still carries this exact released Prog. */
int
swiprogproc(Proc *p, void *iprog)
{
	ulong s;
	Rendez *r;

	if(p == nil)
		return 0;
	s = splhi();
	lock(&p->rlock);
	if(p->iprog != iprog){
		unlock(&p->rlock);
		splx(s);
		return 0;
	}
	p->intpend = 1;
	r = p->r;
	if(r != nil){
		lock(&r->l);
		if(r->p == p){
			p->swipend = 1;
			r->p = nil;
			unlock(&r->l);
			unlock(&p->rlock);
			ready(p);
			splx(s);
			return 1;
		}
		unlock(&r->l);
	}
	unlock(&p->rlock);
	splx(s);
	return 1;
}

void
notkilled(void)
{
	lock(&up->rlock);
	up->killed = 0;
	unlock(&up->rlock);
}

void
pexit(char*, int)
{
	Osenv *o;

	up->alarm = 0;

	o = up->env;
	if(o != nil){
		closefgrp(o->fgrp);
		closepgrp(o->pgrp);
		closeegrp(o->egrp);
		closesigs(o->sigs);
	}

	/* Sched must not loop for this lock */
	lock(&procalloc.l);

/*
	edfstop(up);
*/
	SETSTATE(up, Moribund);
	sched();
	panic("pexit");
}

Proc*
proctab(int i)
{
	return &procalloc.arena[i];
}

void
procdump(void)
{
	int i;
	char *s;
	Proc *p;
	char tmp[14];

	for(i=0; i<conf.nproc; i++) {
		p = &procalloc.arena[i];
		if(p->state == Dead)
			continue;

		s = p->psstate;
		if(s == nil)
			s = "kproc";
		if(p->state == Wakeme)
			snprint(tmp, sizeof(tmp), " /%.8lux", p->r);
		else
			*tmp = '\0';
		print("%lux:%3lud:%14s pc %.8lux %s/%s qpc %.8lux pri %d%s\n",
			p, p->pid, p->text, p->pc, s, statename[p->state], p->qpc, p->pri, tmp);
	}
}

/*
 * ^T^Tk: each process that is not running, and where in the kernel it
 * stopped: its saved label's pc and the frames above it (labelstack,
 * the architecture's walk of the frame-pointer chain from the label).
 * For a hang, where ^T^Tp says only which processes sleep, and on
 * what: tools/nativefuzz types it when the kernel stops answering,
 * and it works the same at a board's serial console.
 */
static void
procstacks(void)
{
	int i;
	Proc *p;

	for(i=0; i<conf.nproc; i++) {
		p = &procalloc.arena[i];
		if(p->state == Dead || p->state == Running)
			continue;
		print("%lud:%s %s qpc %#p r %#p", p->pid, p->text, statename[p->state], p->qpc, p->r);
		if(p->iprog != nil)	/* the Prog it carries, released: ^T^Td's pid */
			print(" prog %d", iprogpid(p->iprog));
		print("\n");
		labelstack(p);
	}
}

/*
 * For vmdump (dis.c, the debug key 'v'): every process that runs v's
 * interpreter -- type Interp, or one that has taken it to run a Prog
 * -- and what it is doing. The one that has it now is the Interp
 * process with no saved Prog that is not queueing for it.
 */
void
vmprocdump(struct Vm *v)
{
	int i;
	Proc *p;
	char *how;

	for(i=0; i<conf.nproc; i++) {
		p = &procalloc.arena[i];
		if(p->state == Dead || p->vm != v)
			continue;
		if(p->type == Interp && p->iprog == nil && p->state != Queueing)
			how = "HOLDS THE VM";
		else if(p->state == Queueing)
			how = "queued";
		else if(p->type == Interp)
			how = "released";
		else
			how = "";
		print("  proc %lud %s %s pc %.8lux qpc %.8lux %s\n",
			p->pid, p->text, statename[p->state], p->pc, p->qpc, how);
	}
}

void
kproc(char *name, void (*func)(void *), void *arg, int flags)
{
	Proc *p;
	Pgrp *pg;
	Fgrp *fg;
	Egrp *eg;

	p = newproc();
	p->psstate = 0;
	p->kp = 1;
	if(up != nil && up->vm != nil)
		p->vm = up->vm;	/* a VM's helpers -- its vmachine kprocs among them -- are its own */

	p->fpsave = up->fpsave;
	p->scallnr = up->scallnr;
	p->nerrlab = 0;

	kstrdup(&p->env->user, up->env->user);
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
		if(eg != nil)
			incref(&eg->r);
		p->env->egrp = eg;
	}

	kprocchild(p, func, arg);

	strcpy(p->text, name);

	ready(p);
}

void
errorf(char *fmt, ...)
{
	va_list arg;
	char buf[PRINTSIZE];

	va_start(arg, fmt);
	vseprint(buf, buf+sizeof(buf), fmt, arg);
	va_end(arg);
	error(buf);
}

/*
 * Refuse to push an error label past the end of up->errlab.
 *
 * NERR is 30, which is generous for legitimate nesting -- so hitting it
 * means waserror() calls are leaking, not that the depth is genuine.
 * Saying so here names the moment it happens; without it the array
 * simply overflows into the rest of Proc and the damage surfaces later
 * as a jump to a nonsense address.
 */
/*
 * Is this a Proc the allocator actually issued?
 *
 * procinit() takes the whole Proc array from xalloc in one go, so every
 * legitimate Proc* is inside [arena, arena+conf.nproc) and nil is fine.
 * Anything else did not come from here.
 *
 * This exists because of INFR-458. Three panics, weeks apart, on two
 * different cores and through two unrelated drivers, all had `up`
 * holding a real Proc address with 0x750000000 set in the top bits --
 * the SAME constant every time, and one that appears nowhere in this
 * tree as a literal. An invariant like that is one operation producing
 * one wrong value, not memory being scribbled on, and the way to find
 * it is to test the pointer somewhere it is cheap and say so loudly.
 */
int
procok(Proc *p)
{
	if(p == nil)
		return 1;
	return p >= procalloc.arena && p < procalloc.arena + conf.nproc;
}

void
errlabcheck(void)
{
	Proc *p;
	int n;

	/*
	 * up once, and the count once.
	 *
	 * `up` is not a variable: it is a volatile read of this core's
	 * x28 followed by ->proc, so every mention of it is a fresh load
	 * from memory. The old code named it twice in the same statement
	 * -- test the count, then print the count -- and on 2026-09-07
	 * that produced a panic which contradicted itself:
	 *
	 *   panic: waserror: error stack overflow, nerrlab 3 pc b3560
	 *
	 * NERR is 30. The value that tripped the test and the value that
	 * reached the message were different reads, so the message named
	 * a number that had never overflowed anything and cost an hour
	 * of chasing a limit that had not been reached. Whatever is
	 * writing that field from outside the process is a real bug and
	 * still open, but the diagnostic must report the number it
	 * actually judged.
	 */
	p = up;
	if(p == nil)
		panic("waserror: not in a process");
	/*
	 * Say what is wrong with it, rather than leaving the next reader
	 * to work it out from a fault address. If this fires and the
	 * check in sched() never did, the pointer was written correctly
	 * and then overwritten, which is a very different bug from one
	 * that was computed wrong.
	 */
	if(!procok(p))
		panic("waserror: up %#p is outside the Proc arena %#p..%#p, pc %lux",
			p, procalloc.arena, procalloc.arena + conf.nproc,
			getcallerpc(&up));
	if(p->guard1 != Procguard || p->guard2 != Procguard)
		panic("waserror: Proc canaries broken in %lud:%s -- "
			"guard1 %#llux guard2 %#llux nerrlab %#ux pc %lux",
			p->pid, p->text, p->guard1, p->guard2,
			(uint)p->nerrlab, getcallerpc(&up));
	/*
	 * Is this Proc running HERE, and only here? sched() sets mach
	 * to the core that dequeued it and schedinit clears it on the
	 * way out; a Proc whose mach names another core while this core
	 * is executing its code is being run twice, and its error stack
	 * -- this very push -- is about to be shared. That is the #622
	 * signature (counts off both ways, labels from functions that
	 * balance). Say so with both cores named; the panic guard in
	 * sched() only sees the case where the second core comes through
	 * runproc.
	 */
	/*
	 * (A check that p->mach names this core lived here and fired
	 * often -- falsely: a proc preempted and resumed on another core
	 * between the compiler's load of m->machno and the compare. The
	 * ownership check that means something is in runproc.)
	 *
	 * This one is exact: the stack this waserror() runs on must be
	 * the kstack of the Proc it is about to push a label on. The
	 * board has shown one kproc's stack gaining rread's label while
	 * another's lost one, eleven seconds apart -- the shape of a
	 * push made through an `up` that named the wrong Proc. A local's
	 * address is the stack; if it is outside up->kstack, `up` is
	 * lying, and the owner of this stack is found by searching.
	 */
	if(p->kstack != nil && p->kp){	/* the boot proc runs on the boot stack, not its kstack */
		uintptr sp;
		Proc *o, *eo;

		sp = (uintptr)&sp;
		if(sp < (uintptr)p->kstack || sp >= (uintptr)p->kstack + KSTACK){
			for(o = procalloc.arena, eo = o + conf.nproc; o < eo; o++)
				if(o->kstack != nil && sp >= (uintptr)o->kstack && sp < (uintptr)o->kstack + KSTACK)
					break;
			print("waserror: up is %lud:%s but the stack is %lud:%s's (sp %#p, cpu%d, m->proc %lud, pc %lux)\n",
				p->pid, p->text,
				o < eo ? o->pid : 0UL, o < eo ? o->text : "?",
				sp, m->machno, m->proc != nil ? m->proc->pid : 0UL, getcallerpc(&up));
		}
	}
	n = p->nerrlab;
	if(n >= NERR)
		panic("waserror: error stack overflow, nerrlab %d in %lud:%s pc %lux",
			n, p->pid, p->text, getcallerpc(&up));
	/*
	 * A NEGATIVE count is worse than a deep one, and this is the last
	 * place it can be caught for free. waserror() is about to
	 * setlabel(&up->errlab[up->nerrlab]) -- at -1 that writes a whole
	 * Label, 104 bytes on this machine, BEFORE the array: over
	 * nerrlab itself, over inpreempt and scallnr, and into the tail
	 * of the FP save area. After that the process is telling lies
	 * about its own error stack and the damage surfaces somewhere
	 * else entirely.
	 */
	if(n < 0)
		panic("waserror: error stack underflowed to %d in %lud:%s pc %lux",
			n, p->pid, p->text, getcallerpc(&up));
}

/*
 * poperror() with nothing to pop.
 *
 * An unmatched poperror() is a bug in whoever wrote it, and until now
 * it was a silent one: nerrlab simply went negative and the next
 * waserror() or nexterror() indexed off the front of the array. Naming
 * it here costs one predicted branch on a hot path and turns a
 * corruption that surfaces later, somewhere else, into a line that says
 * which process and which caller.
 *
 * The count is clamped rather than left negative, because everything
 * that makes this fatal happens at errlab[-1].
 */
void
poperrunder(void)
{
	print("poperror: error stack underflow in %lud:%s pc %lux\n",
		up->pid, up->text, getcallerpc(&up));
	up->nerrlab = 0;
}

/*
 * The pop itself, with the frame check poperror() describes. The
 * frame's sp is the caller's, which getcallerpc's argument gives: it
 * is the address of a local in the frame that called poperror(). A
 * Label's sp is what setlabel saw, one frame below waserror()'s
 * caller as well, so the two agree for a matched pair and differ by
 * at least a frame for a mismatched one.
 */
__attribute__((noinline)) void
poperrchk(uintptr pc)
{
	Label *l;

	/*
	 * noinline is load-bearing too: inlined into its caller, &pc is
	 * a slot in the caller's own frame, above the sp its label
	 * recorded, and every pop is a mismatch.
	 */
	l = &up->errlab[up->nerrlab-1];
	if(l->pc != 0 && (l->sp < (uintptr)&pc || l->sp - (uintptr)&pc > 4096))
		print("poperror: label pushed at pc %#p sp %#p popped at pc %#p in %lud:%s\n",
			l->pc, l->sp, pc, up->pid, up->text);
	up->nerrlab--;
}

#ifdef PROCTRACE
__attribute__((noinline)) void
ptrace(Proc *p, int what, uintptr val, uintptr pc)
{
	Ptrace *t;

	/*
	 * The slot is claimed atomically: two cores writing this Proc's
	 * state at once is the very thing being recorded, and a plain ++
	 * would put their entries in each other's slots and out of order.
	 * A dmb after the entry so that a dump on another core sees it.
	 */
	t = &p->ptrace[(ainc(&p->ptracen) - 1) % NPTRACE];
	t->core = m->machno;
	t->what = what;
	t->tick = MACHP(0)->ticks;
	if(pc == 0)
		pc = (uintptr)__builtin_return_address(0);
	t->pc = pc;
	coherence();
	t->val = val;
}

void
ptracedump(Proc *p)
{
	int i, n, k;
	Ptrace *t;

	n = (int)p->ptracen;
	k = n > NPTRACE ? NPTRACE : n;
	print("ptrace %lud:%s, %d writes, last %d:\n", p->pid, p->text, n, k);
	for(i = n - k; i < n; i++){
		t = &p->ptrace[i % NPTRACE];
		if(t->what == 's')
			print("  cpu%d tick %lud state %s pc %#p\n", t->core, t->tick,
				t->val < nelem(statename) ? statename[t->val] : "?", t->pc);
		else
			print("  cpu%d tick %lud mach %ld pc %#p\n", t->core, t->tick,
				t->val != 0 ? (long)((Mach*)t->val - MACHP(0)) : -1L, t->pc);
	}
}
#else
void
ptracedump(Proc*)
{
}
#endif

void
error(char *err)
{
	if(up == nil)
		panic("error(%s) not in a process", err);
	spllo();
	if(up->nerrlab > NERR)
		panic("error stack too deep");
	if(err != up->env->errstr)
		kstrcpy(up->env->errstr, err, ERRMAX);
	setlabel(&up->errlab[NERR-1]);
	nexterror();
}

#include "errstr.h"

/* Set kernel error string */
void
kerrstr(char *err, uint size)
{

	char tmp[ERRMAX];

	kstrcpy(tmp, up->env->errstr, sizeof(tmp));
	kstrcpy(up->env->errstr, err, ERRMAX);
	kstrcpy(err, tmp, size);
}

/* Get kernel error string */
void
kgerrstr(char *err, uint size)
{
	char tmp[ERRMAX];

	kstrcpy(tmp, up->env->errstr, sizeof(tmp));
	kstrcpy(up->env->errstr, err, ERRMAX);
	kstrcpy(err, tmp, size);
}

/* Set kernel error string, using formatted print */
void
kwerrstr(char *fmt, ...)
{
	va_list arg;
	char buf[ERRMAX];

	va_start(arg, fmt);
	vseprint(buf, buf+sizeof(buf), fmt, arg);
	va_end(arg);
	kstrcpy(up->env->errstr, buf, ERRMAX);
}

void
werrstr(char *fmt, ...)
{
	va_list arg;
	char buf[ERRMAX];

	va_start(arg, fmt);
	vseprint(buf, buf+sizeof(buf), fmt, arg);
	va_end(arg);
	kstrcpy(up->env->errstr, buf, ERRMAX);
}

/*
 * Unwind to the next handler -- or say so when there is not one.
 *
 * Unguarded, this decremented past zero and gotolabel()'d through
 * up->errlab[-1]. A Label here is 104 bytes, so errlab[-1] is not a
 * stale label but the tail of the FP save area read as one: the jump
 * goes to whatever an FP register happened to hold. That is how a
 * missing handler presented on this board -- a PC-alignment fault at
 * pc=1, with no hint of where it came from.
 *
 * Clamping to the outermost label instead means the unwind lands in
 * the kproc trampoline's catch-all, which names the process on its way
 * out. Every process here is a kernel process and enters through that
 * trampoline, so errlab[0] is always a live frame to land on.
 */
void
nexterror(void)
{
	if(up->nerrlab <= 0){
		print("nexterror: error stack underflow in %lud:%s pc %lux: %s\n",
			up->pid, up->text, getcallerpc(&up),
			up->env != nil && up->env->errstr != nil ?
				up->env->errstr : "");
		up->nerrlab = 1;
	}
	gotolabel(&up->errlab[--up->nerrlab]);
}

/* for dynamic modules - functions not macros */
	
void*
waserr(void)
{
	up->nerrlab++;
	return &up->errlab[up->nerrlab-1];
}

void
poperr(void)
{
	if(up->nerrlab <= 0){
		poperrunder();
		return;
	}
	up->nerrlab--;
}

char*
enverror(void)
{
	return up->env->errstr;
}

void
exhausted(char *resource)
{
	char buf[64];

	snprint(buf, sizeof(buf), "no free %s", resource);
	iprint("%s\n", buf);
	error(buf);
}

/*
 *  change ownership to 'new' of all processes owned by 'old'.  Used when
 *  eve changes.
 */
void
renameuser(char *old, char *new)
{
	Proc *p, *ep;
	Osenv *o;

	ep = procalloc.arena+conf.nproc;
	for(p = procalloc.arena; p < ep; p++) {
		o = &p->defenv;
		if(o->user != nil && strcmp(o->user, old) == 0)
			kstrdup(&o->user, new);
	}
}

int
return0(void*)
{
	return 0;
}

void
setid(char *name, int owner)
{
	if(!owner || iseve())
		kstrdup(&up->env->user, name);
}

void
rptwakeup(void *o, void *ar)
{
	Rept *r;

	r = ar;
	if(r == nil)
		return;
	lock(&r->l);
	r->o = o;
	unlock(&r->l);
	wakeup(&r->r);
}

static int
rptactive(void *a)
{
	Rept *r = a;
	int i;
	lock(&r->l);
	i = r->active(r->o);
	unlock(&r->l);
	return i;
}

static void
rproc(void *a)
{
	long now, then;
	ulong t;
	int i;
	void *o;
	Rept *r;

	r = a;
	t = r->t;

Wait:
	sleep(&r->r, rptactive, r);
	lock(&r->l);
	o = r->o;
	unlock(&r->l);
	then = TK2MS(MACHP(0)->ticks);
	for(;;){
		tsleep(&up->sleep, return0, nil, t);
		now = TK2MS(MACHP(0)->ticks);
		if(waserror())
			break;
		i = r->ck(o, now-then);
		poperror();
		if(i == -1)
			goto Wait;
		if(i == 0)
			continue;
		then = now;
		acquire();
		if(waserror()) {
			release();
			break;
		}
		r->f(o);
		poperror();
		release();
	}
	pexit("", 0);
}

void*
rptproc(char *s, int t, void *o, int (*active)(void*), int (*ck)(void*, int), void (*f)(void*))
{
	Rept *r;

	r = mallocz(sizeof(Rept), 1);
	if(r == nil)
		return nil;
	r->t = t;
	r->active = active;
	r->ck = ck;
	r->f = f;
	r->o = o;
	kproc(s, rproc, r, KPDUP);
	return r;
}
