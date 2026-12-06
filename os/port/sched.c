/*
 * The scheduler: the run queues, ready, sched, sleep and wakeup, and
 * the process table they share with proc.c. Moved from proc.c as it was.
 */

#include	"u.h"
#include	"../port/lib.h"
#include	"mem.h"
#include	"dat.h"
#include	"fns.h"
#include	"../port/error.h"
#include	<interp.h>

Procalloc	procalloc;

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
	int s, pri;
	Schedq *rq;

	s = splhi();
/*
	if(edfready(p)){
		splx(s);
		return;
	}
*/
	/*
	 * One reading of p->pri for both the queue and its bit. p may
	 * still be running on another core, at the tail of sleep(): it
	 * holds its rlock there at PriLock, and its unlock puts its own
	 * priority back while it is already on this queue (#1368).
	 */
	pri = p->pri;
	rq = &runq[pri];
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
	occupied |= 1<<pri;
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
	/*
	 * The bit of the queue p was on, not of p's priority now. They
	 * differ when p was readied while its own core was still in
	 * sleep() with its rlock held (PriLock) and that unlock put its
	 * priority back after: the old way cleared PriNormal's bit and
	 * left PriLock's set for good with nothing on its queue, so
	 * anyhigher() was true for ever, every unlock() and every tick
	 * yielded to nothing, and a core went round sched() without
	 * running its process again (#1368: the Pi 5, under the radio
	 * UART's open, kill and close).
	 */
	if(rq->head == nil){
		rq->tail = nil;
		occupied &= ~(1<<(rq - runq));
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

int
return0(void*)
{
	return 0;
}
