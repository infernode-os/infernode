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


static void	procstacks(void);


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
