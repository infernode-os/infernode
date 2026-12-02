/*
 * Raising and catching errors in the kernel. Moved from proc.c as it was.
 */

#include	"u.h"
#include	"../port/lib.h"
#include	"mem.h"
#include	"dat.h"
#include	"fns.h"
#include	"../port/error.h"
#include	<interp.h>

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
