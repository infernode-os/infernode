#include	"dat.h"
#include	"fns.h"
#include	<isa.h>
#include	<interp.h>
#include	<kernel.h>
#include	"error.h"
#include	"raise.h"

struct
{
	Lock	l;
	Prog*	runhd;
	Prog*	runtl;
	Prog*	head;
	Prog*	tail;
	Rendez	irend;
	int	idle;
	int	nyield;
	int	creating;
	Proc*	vmq;		/* queue of procs wanting vm */
	Proc*	vmqt;
	Proc*	idlevmq;	/* queue of procs wanting work */
	Atidle*	idletasks;
} isched;

int	bflag = 1;	/* JIT array bounds checks; emu -B clears it */
int	cflag;
uvlong	gcbusy;
uvlong	gcidle;
uvlong	gcidlepass;
uvlong	gcpartial;
int keepbroken = 1;
extern int	vflag;
static Prog*	proghash[64];

static Progs*	delgrp(Prog*);
static void	addgrp(Prog*, Prog*);
void	printgrp(Prog*, char*);

static Prog**
pidlook(int pid)
{
	ulong h;
	Prog **l;

	h = (ulong)pid % nelem(proghash);
	for(l = &proghash[h]; *l != nil && (*l)->pid != pid; l = &(*l)->pidlink)
		;
	return l;
}

int
tready(void *a)
{
	USED(a);
	return isched.runhd != nil || isched.vmq != nil;
}

Prog*
progpid(int pid)
{
	return *pidlook(pid);
}

Prog*
progn(int n)
{
	Prog *p;

	for(p = isched.head; p && n--; p = p->next)
		;
	return p;
}

int
nprog(void)
{
	int n;
	Prog *p;

	n = 0;
	for(p = isched.head; p; p = p->next)
		n++;
	return n;
}

/*
 * The heap's activity (heapactivity) when the idle collector last went
 * round it all.  Going round again finds nothing new while nothing has
 * been allocated or freed since, and a heap of a few hundred MB (a web
 * page laid out) took a core to do it, over and over, for as long as
 * the emulator sat idle.
 *
 * A round (three colours) is counted from where it began, over however
 * many idle moments it takes, however the heap changes meanwhile
 * (idleround, idlefrom).  Counted from the heap's last change instead,
 * a program that wakes and allocates a little (lib/layers' watcher
 * lists a directory twice a second) restarted the count at every idle
 * moment: the round never ended, and a desktop left with two such
 * watchers and a page's timers spent three days going round a heap of
 * two million objects, 600,000 passes a second, a core for all of it.
 * The native kernel met this first (os/port/dis.c, idlegc).
 *
 * Nor does a round follow a round at once when the last found nothing
 * to free after a small change: a desktop is never still, so "the heap
 * has changed" is always true, and rounds back to back are a core.  The
 * collector rests (idlegap), from Idlegcmin doubling to Idlegcmax while
 * rounds find nothing.  A round that freed something (a page left, a
 * shell ended: cycles), or that followed a change of more than a
 * quarter of the heap's objects (a page loaded), is followed as before,
 * at the next change: what real work leaves is freed at once, and only
 * a trickle that leaves nothing waits, Idlegcmax at most.  The kernel
 * rests Idlegcgap after every round; emu frees a page left in seconds
 * (web_browser_test's testLeftPageFreed), so rests only when it finds
 * nothing.
 */
#ifndef Idlegcmin
#define Idlegcmin 1000
#endif
#ifndef Idlegcmax
#define Idlegcmax 60000
#endif
static ulong idleseen;
static int idleknown;
static int idleround;		/* a round under way */
static int idlefrom;		/* gccolor when it began */
static uvlong idledestroys;	/* gcdestroys then */
static int idlebig;		/* it began after a large change */
static long idlegap;		/* the rest after the last round, ms */
static long idlenext;		/* osmillisec() when that rest ends */

/*
 * Whether execatidle() would do anything now: asked by release(), which
 * need wake nobody for an idle VM with nothing to collect.  The same
 * questions execatidle asks before it begins or goes on with a round.
 */
static int
idlegcdue(void)
{
	long d;

	if(idleknown && heapactivity() == idleseen)
		return 0;
	if(idleround)
		return 1;
	if(idleknown && heapactivity() - idleseen <= heaplive()/4) {
		d = idlenext - osmillisec();
		if(d > 0 && d <= Idlegcmax)
			return 0;
	}
	return 1;
}

static void
execatidle(void)
{
	int done;
	long d;

	if(tready(nil))
		return;
	if(idleknown && heapactivity() == idleseen)
		return;
	if(!idleround) {
		idlebig = !idleknown || heapactivity() - idleseen > heaplive()/4;
		if(idleknown && !idlebig) {
			d = idlenext - osmillisec();
			if(d > 0 && d <= Idlegcmax)	/* resting (a clock gone back ends it) */
				return;
		}
		idleround = 1;
		idlefrom = gccolor;
		idledestroys = gcdestroys;
	}

	gcidle++;
	up->type = IdleGC;
	up->iprog = nil;
	addrun(up->prog);
	done = idlefrom+3;
	while(gccolor < done && gcruns()) {
		if(isched.vmq != nil || isched.runhd != isched.runtl) {
			gcpartial++;
			break;
		}
		rungc(&isched.head);
		gcidlepass++;
		if(((ulong)gcidlepass&0xFF) == 0)
			osyield();
	}
	if(gccolor >= done) {	/* three colours: what was garbage when it began is freed */
		idleround = 0;
		idleseen = heapactivity();
		idleknown = 1;
		if(idlebig || gcdestroys != idledestroys)
			idlegap = 0;
		else if(idlegap < Idlegcmin)
			idlegap = Idlegcmin;
		else if(idlegap < Idlegcmax/2)
			idlegap *= 2;
		else
			idlegap = Idlegcmax;
		idlenext = osmillisec() + idlegap;
	}
	up->type = Interp;
	delrunq(up->prog);
}

Prog*
newprog(Prog *p, Modlink *m)
{
	Heap *h;
	Prog *n, **ph;
	Osenv *on, *op;
	char *user;
	ulong ulen;
	static int pidnum;

	if(p != nil){
		if(p->group != nil)
			p->flags |= p->group->flags & Pkilled;
		if(p->kill != nil)
			error(p->kill);
		if(p->flags & Pkilled)
			error("");
	}
	n = malloc(sizeof(Prog)+sizeof(Osenv));
	if(n == 0){
		/*
		 * A first Prog, with no parent: at boot, with no error
		 * label, a panic; from a call that can fail, its error (as
		 * the native kernel's #X vmrun needs).
		 */
		if(p == nil && (up == nil || up->nerr == 0))
			panic("no memory");
		error(exNomem);
	}

	/*
	 * The child's copy of its user's name, made now, while a refusal
	 * can still be the spawn's error: it was kstrdup'd at the end, in
	 * smalloc, whose wait for memory with the VM held (spawn is an
	 * instruction) had no end, for only the Progs held up could give
	 * memory back (tools/sysfuzz -P: "VM token STUCK" in newprog).
	 */
	user = nil;
	if(p != nil && ((Osenv*)p->osenv)->user != nil){
		ulen = strlen(((Osenv*)p->osenv)->user)+1;
		user = malloc(ulen);
		if(user == nil){
			free(n);
			error(exNomem);
		}
		memmove(user, ((Osenv*)p->osenv)->user, ulen);
	}

	/*
	 * Asked before the count is stepped: stepping the largest int is
	 * not defined, and a compiler may then leave out a test, made
	 * after, that the pid is positive.
	 */
	if(pidnum == 0x7fffffff)
		panic("no pids");
	n->pid = ++pidnum;
	n->group = nil;

	if(isched.tail != nil) {
		n->prev = isched.tail;
		isched.tail->next = n;
	}
	else {
		isched.head = n;
		n->prev = nil;
	}
	isched.tail = n;

	ph = pidlook(n->pid);
	if(*ph != nil)
		panic("dup pid");
	n->pidlink = nil;
	*ph = n;

	n->osenv = (Osenv*)((uchar*)n + sizeof(Prog));
	n->xec = xec;
	n->quanta = PQUANTA;
	n->flags = 0;
	n->exval = H;

	h = D2H(m);
	h->ref++;
	Setmark(h);
	n->reg.M = m;
	n->reg.MP = m->MP;
	if(m->MP != H)
		Setmark(D2H(m->MP));
	addrun(n);

	if(p == nil){
		/*
		 * A first Prog is listed and ready to run by now.  If no
		 * group can be made for it, it goes, as one that newstack
		 * has no memory for does.  It was left as it was, to run
		 * with no group, no PC and an environment of zeros (the
		 * native kernel's #X run file, which anyone may write).
		 */
		if(waserror()){
			killprog(n, exNomem);
			nexterror();
		}
		newgrp(n);
		poperror();
		return n;
	}

	addgrp(n, p);
	n->flags = p->flags;
	if(p->flags & Prestrict)
		n->flags |= Prestricted;
	memmove(n->osenv, p->osenv, sizeof(Osenv));
	op = p->osenv;
	on = n->osenv;
	on->waitq = op->childq;
	on->childq = nil;
	on->debug = nil;
	incref(&on->pgrp->r);
	incref(&on->fgrp->r);
	incref(&on->egrp->r);
	if(on->sigs != nil)
		incref(&on->sigs->r);
	on->user = user;
	on->errstr = on->errbuf0;
	on->syserrstr = on->errbuf1;

	return n;
}

void
delprog(Prog *p, char *msg)
{
	Osenv *o;
	Prog **ph;

	tellsomeone(p, msg);	/* call before being removed from prog list */

	/*
	 * Unlink p before closing its groups with the VM released:
	 * devprog finds Progs by pid, through the list or their prog
	 * group, holding the VM, and reads their groups (INFR-373).
	 */
	delgrp(p);

	if(p->prev)
		p->prev->next = p->next;
	else
		isched.head = p->next;

	if(p->next)
		p->next->prev = p->prev;
	else
		isched.tail = p->prev;

	ph = pidlook(p->pid);
	if(*ph == nil)
		panic("lost pid");
	*ph = p->pidlink;

	o = p->osenv;
	release();
	/*
	 * The fds before the name space: a Prog that mounted a pipe and
	 * holds its other end (or shares a table that does) waited in the
	 * name space's close for a clunk only that end's close could
	 * answer, with a hangup, and never exited (nativefuzz).
	 */
	closefgrp(o->fgrp);
	closepgrp(o->pgrp);
	closeegrp(o->egrp);
	closesigs(o->sigs);
	acquire();

	if(p == isched.runhd) {
		isched.runhd = p->link;
		if(p->link == nil)
			isched.runtl = nil;
	}
	p->state = 0xdeadbeef;
	free(o->user);
	free(p->killstr);
	free(p->exstr);
	free(p);
}

void
renameproguser(char *old, char *new)
{
	Prog *p;
	Osenv *o;

	acquire();
	for(p = isched.head; p; p = p->next){
		o = p->osenv;
		if(o->user != nil && strcmp(o->user, old) == 0)
			kstrdup(&o->user, new);
	}
	release();
}

void
tellsomeone(Prog *p, char *buf)
{
	Osenv *o;

	if(waserror())
		return;
	o = p->osenv;
	if(o->childq != nil)
		qproduce(o->childq, buf, strlen(buf));
	if(o->waitq != nil) 
		qproduce(o->waitq, buf, strlen(buf)); 
	poperror();
}

static void
swiprog(Prog *p)
{
	Proc *q;

	lock(&procs.l);
	for(q = procs.head; q; q = q->next) {
		if(swiprogproc(q, p)) {
			unlock(&procs.l);
			return;
		}
	}
	unlock(&procs.l);
	/*print("didn't find\n");*/
}

static Prog*
grpleader(Prog *p)
{
	Progs *g;
	Prog *l;

	g = p->group;
	if(g != nil && (l = g->head) != nil && l->pid == g->id)
		return l;
	return nil;
}

int
exprog(Prog *p, char *exc)
{
	/* similar code to killprog but not quite */
	switch(p->state) {
	case Palt:
		altdone(p->reg.s, p, nil, -1);
		break;
	case Psend:
		cqdelp(&p->chan->send, p);
		break;
	case Precv:
		cqdelp(&p->chan->recv, p);
		break;
	case Pready:
		break;
	case Prelease:
		swiprog(p);
		break;
	case Pexiting:
	case Pbroken:
	case Pdebug:
		return 0;
	default:
		panic("exprog - bad state 0x%x\n", p->state);
	}
	if(p->state != Pready && p->state != Prelease)
		addrun(p);
	if(p->kill == nil){
		if(p->killstr == nil){
			p->killstr = malloc(ERRMAX);
			if(p->killstr == nil){
				p->kill = Enomem;
				return 1;
			}
		}
		kstrcpy(p->killstr, exc, ERRMAX);
		p->kill = p->killstr;
	}
	return 1;
}

/*
 * The group's other Progs are taken by pid and each looked up again
 * before it is touched, as killgrp does.  killprog can release the VM
 * (delprog does, to close the Prog's groups), and other threads run
 * meanwhile: any Prog of the group may exit and be freed then, the
 * leader too.  Walking grpnext across a killprog wrote into such a freed
 * Prog (its grpnext, through delgrp), corrupting whatever had been
 * allocated there: emu died now and then in poolfree, a block's
 * neighbour no longer a block.
 */
static void
propex(Prog *p, char *estr)
{
	Prog *f, *pgl;
	int i, n, gid, ppid, pglpid, propagate, *pids;

	if(!(p->flags & (Ppropagate|Pnotifyleader)) || p->group == nil)
		return;
	if(*estr == 0){
		if((p->flags & Pkilled) == 0)
			return;
		estr = "killed";
	}
	pgl = grpleader(p);
	if(pgl == nil)
		pgl = p;
	if(!(pgl->flags & (Ppropagate|Pnotifyleader)))
		return;	/* exceptions are local; don't propagate */
	propagate = pgl->flags & Ppropagate;
	gid = p->group->id;
	ppid = p->pid;
	pglpid = pgl->pid;
	n = 0;
	for(f = p->group->head; f != nil; f = f->grpnext)
		n++;
	pids = malloc(n*sizeof(int));
	if(pids == nil){
		print("propex: no memory to propagate \"%s\" from %d\n", estr, ppid);
		return;
	}
	n = 0;
	for(f = p->group->head; f != nil; f = f->grpnext)
		if(f->pid != ppid && f->pid != pglpid)
			pids[n++] = f->pid;
	for(i = 0; i < n; i++){
		f = progpid(pids[i]);
		if(f == nil || f->group == nil || f->group->id != gid)
			continue;	/* gone, or in a group of its own now */
		if(propagate)
			exprog(f, estr);
		else{
			f->flags &= ~(Ppropagate|Pnotifyleader);	/* prevent recursion */
			killprog(f, "killed");
		}
	}
	free(pids);
	if(pglpid != ppid && (pgl = progpid(pglpid)) != nil)
		exprog(pgl, estr);
}

/*
 * Is the Prog this proc works for being killed (devmnt: a killed
 * Prog's 9P calls are abandoned, not waited for)? Its kill, set and
 * not yet raised, or raised and exiting.
 */
int
upkilled(void)
{
	Prog *p;

	if(up == nil)
		return 0;
	if(up->killing)
		return 1;	/* closing a dying Prog's groups: killprog, progexit */
	if(up->type != Interp)
		return 0;
	p = up->iprog;
	if(p == nil){
		/*
		 * Holding the VM: the Prog it is running, if it is running
		 * one (vmachine sets up->env to that Prog's). The idle VM's
		 * own sleep is no Prog's: one queued with an exception
		 * pending, while the collector let the VM go to close a
		 * file, was taken for it, and "interrupted" raised in it
		 * with the registers of the last Prog to have run. The two
		 * then ran on one stack ("alloc:D2B", an exception nobody
		 * raised). tests/idle_killed_test.b.
		 */
		p = isched.runhd;
		if(p == nil || up->env != p->osenv)
			return 0;
	}
	return p->kill != nil || (p->flags & Pkilled) != 0;
}

int
killprog(Prog *p, char *cause)
{
	Osenv *env;
	char msg[ERRMAX+2*KNAMELEN];
	int okilling;

	if(p == isched.runhd) {
		p->kill = "";
		p->flags |= Pkilled;
		p->state = Pexiting;
		return 0;
	}

	switch(p->state) {
	case Palt:
		altdone(p->reg.s, p, nil, -1);
		break;
	case Psend:
		cqdelp(&p->chan->send, p);
		break;
	case Precv:
		cqdelp(&p->chan->recv, p);
		break;
	case Pready:
		delrunq(p);
		break;
	case Prelease:
		p->kill = "";
		p->flags |= Pkilled;
		p->state = Pexiting;
		swiprog(p);
		return 0;
	case Pexiting:
		swiprog(p);
		return 0;
	case Pbroken:
	case Pdebug:
		break;
	default:
		panic("killprog - bad state 0x%x\n", p->state);
	}

	if(p->addrun != nil) {
		p->kill = "";
		p->flags |= Pkilled;
		p->addrun(p);
		p->addrun = nil;
		return 0;
	}

	env = p->osenv;
	if(env->debug != nil) {
		p->state = Pbroken;
		dbgexit(p, 0, cause);
		return 0;
	}


	/*
	 * Exiting before propex: killing the group's others can release the
	 * VM (delprog), and a killprog or exprog of p from another thread
	 * then must leave p alone, not free it or queue it to run again.
	 */
	p->state = Pexiting;
	propex(p, "killed");

	snprint(msg, sizeof(msg), "%d \"%s\":%s", p->pid, p->reg.M->m->name, cause);

	/*
	 * Destroyed here, in the killer: its closes are a killed Prog's,
	 * and a 9P clunk among them is sent and not waited for (devmnt,
	 * upkilled). Waited for, one on a server that never answers held
	 * the killer -- a shell's kill, a group's leader -- for good
	 * (tools/sysfuzz).
	 */
	okilling = up->killing;
	up->killing = 1;
	gclock();
	destroystack(&p->reg);
	delprog(p, msg);
	gcunlock();
	up->killing = okilling;

	return 1;
}

void
newgrp(Prog *p)
{
	Progs *pg, *g;

	if(p->group != nil && p->group->id == p->pid)
		return;
	/*
	 * A group that is being killed is not left. Its killer has the
	 * group's Progs by pid, taken once, and lets the VM go as each
	 * dies: a Prog of the group run in one of those moments left
	 * for a group of its own, which is not marked, spawned, and its
	 * child was in nobody's list (killtree, which is how a confined
	 * command's processes are cleared away, left 36 of 42).
	 */
	if(p->group != nil && (p->group->flags & Pkilled))
		error("group is being killed");
	g = malloc(sizeof(*g));
	if(g == nil)
		error(Enomem);
	p->flags &= ~(Ppropagate|Pnotifyleader);
	g->id = p->pid;
	g->flags = 0;
	if(p->group != nil)
		g->flags |= p->group->flags&Pprivatemem;
	g->child = nil;
	pg = delgrp(p);
	g->head = g->tail = p;
	p->group = g;
	if(pg != nil){
		g->sib = pg->child;
		pg->child = g;
	}
	g->parent = pg;
}

static void
addgrp(Prog *n, Prog *p)
{
	Progs *g;

	n->group = p->group;
	if((g = n->group) != nil){
		n->grpnext = nil;
		if(g->head != nil){
			n->grpprev = g->tail;
			g->tail->grpnext = n;
		}else{
			n->grpprev = nil;
			g->head = n;
		}
		g->tail = n;
	}
}

/*
 * A read of /prog/n/grpwait waits for n's process group, as it was when
 * the file was opened, to have no Prog left: delgrp posts to each such
 * reader's queue as it frees the group (a group is freed with its last
 * Prog, and group ids are pids, never reused).  The list is changed and
 * walked with the interpreter held.
 */
typedef struct Grpwait Grpwait;
struct Grpwait
{
	int	gid;
	Queue*	q;
	Grpwait*	next;
};
static Grpwait *grpwaits;

void
grpwaitadd(int gid, Queue *q)
{
	Grpwait *w;

	w = malloc(sizeof(*w));
	if(w == nil)
		error(Enomem);
	w->gid = gid;
	w->q = q;
	w->next = grpwaits;
	grpwaits = w;
}

void
grpwaitdel(Queue *q)
{
	Grpwait **l, *w;

	for(l = &grpwaits; (w = *l) != nil; ){
		if(w->q == q){
			*l = w->next;
			free(w);
		}else
			l = &w->next;
	}
}

static void
grpgone(int gid)
{
	Grpwait *w;
	char buf[16];	/* Flawfinder: ignore — an int's decimal, bounded by sizeof buf below */
	int n;

	n = snprint(buf, sizeof(buf), "%d", gid);
	for(w = grpwaits; w != nil; w = w->next)
		if(w->gid == gid)
			qproduce(w->q, buf, n);
}

static Progs*
delgrp(Prog *p)
{
	Progs *g, *pg, *cg, **l;

	g = p->group;
	if(g == nil)
		return nil;
	if(p->grpprev)
		p->grpprev->grpnext = p->grpnext;
	else
		g->head = p->grpnext;
	if(p->grpnext)
		p->grpnext->grpprev = p->grpprev;
	else
		g->tail = p->grpprev;
	p->grpprev = p->grpnext = nil;
	p->group = nil;

	if(g->head == nil){
		/* move up, giving subgroups of groups with no Progs to their parents */
		do{
			if((pg = g->parent) != nil){
				pg = g->parent;
				for(l = &pg->child; *l != nil && *l != g; l = &(*l)->sib)
					;
				*l = g->sib;
			}
			/* put subgroups in new parent group */
			while((cg = g->child) != nil){
				g->child = cg->sib;
				cg->parent = pg;
				if(pg != nil){
					cg->sib = pg->child;
					pg->child = cg;
				}
			}
			grpgone(g->id);
			free(g);
		}while((g = pg) != nil && g->head == nil);
	}
	return g;
}

void
printgrp(Prog *p, char *v)
{
	Progs *g;
	Prog *q;

	g = p->group;
	print("%s pid %d grp %d pgrp %d: [pid", v, p->pid, g->id, g->parent!=nil?g->parent->id:0);
	for(q = g->head; q != nil; q = q->grpnext)
		print(" %d", q->pid);
	print(" subgrp");
	for(g = g->child; g != nil; g = g->sib)
		print(" %d", g->id);
	print("]\n");
}

/*
 * The group with id gid, found through those of pids still in it; nil
 * once none is.  A group is freed with its last Prog (delgrp), and
 * killprog can release the VM (delprog), so killgrp holds the group by
 * id, not by pointer: killing every Prog of another's group, it freed
 * the group and then cleared Pkilled in what had been allocated there.
 */
static Progs*
grpbyid(int gid, int *pids, int npid)
{
	int i;
	Prog *f;

	for(i = 0; i < npid; i++){
		f = progpid(pids[i]);
		if(f != nil && f->group != nil && f->group->id == gid)
			return f->group;
	}
	return nil;
}

/*
 * The group with id gid, found without allocating a pid list.  Group ids are
 * pids and are never reused.  This is the low-memory killgrp path: killprog
 * can release the VM and free the target group, so that path must reacquire
 * the group by identity after every kill rather than retain its pointer.
 */
static Progs*
grpbyidall(int gid)
{
	Prog *f;

	for(f = isched.head; f != nil; f = f->next)
		if(f->group != nil && f->group->id == gid)
			return f->group;
	return nil;
}

/*
 * For a killer with no memory for a list of pids, which takes the first
 * Prog not yet killed each time round: is f one killprog would still do
 * something to?  Not one already killed or on its way out, and not one a
 * debugger holds broken, which killprog leaves.  It left out every broken
 * Prog, though killprog destroys one nobody is debugging: those kept
 * their stacks and their group, and a reader of grpwait was never told.
 */
static int	grptreedescendant(Progs*, Progs*);

static int
killable(Prog *f)
{
	if((f->flags & Pkilled) != 0 || f->state == Pexiting)
		return 0;
	if(f->state == Pbroken && ((Osenv*)f->osenv)->debug != nil)
		return 0;
	return 1;
}

/*
 * A kill of a group or a tree by a user who is not the host owner, when
 * it holds Progs of other users: those of user alone die.  The host owner
 * starts services that become their callers (listen(1), runas), and a
 * caller's Prog stayed in the owner's group: its killgrp was the group's,
 * and one write to a ctl of its own ended the listener, the shell that
 * started it and the emulator.
 *
 * The group cannot be marked as killgrp marks it: the mark is every
 * Prog's of the group, and the others are to go on.  Each Prog to die
 * is marked instead, all of them before the first is killed: a marked
 * Prog cannot spawn (newprog), so one run in a moment killprog lets
 * the VM go leaves no child that nobody has; it may leave the group and
 * is still found, by its mark.  No memory is needed, and who, which
 * is a Prog's own, is not read after the first kill.
 */
static int
killsome(Progs *g, int tree, Osenv *who, char *msg)
{
	Prog *f;
	int n;

	n = 0;
	for(f = isched.head; f != nil; f = f->next){
		if(f == currun() || !killable(f))
			continue;
		if(tree? !grptreedescendant(f->group, g): f->group != g)
			continue;
		if(!sameuser(f->osenv, who))
			continue;
		f->flags |= Pkilled|Pkillmark;
		n++;
	}
	if(waserror()){
		/* those not reached are as they were */
		for(f = isched.head; f != nil; f = f->next)
			if(f->flags & Pkillmark)
				f->flags &= ~(Pkilled|Pkillmark);
		nexterror();
	}
	for(;;){
		for(f = isched.head; f != nil; f = f->next)
			if((f->flags & Pkillmark) != 0 && f != currun())
				break;
		if(f == nil)
			break;
		f->flags &= ~Pkillmark;
		killprog(f, msg);
	}
	poperror();
	return n;
}

/* Does g, or with tree its tree, hold a Prog that is not user's? */
static int
othersin(Progs *g, int tree, Osenv *who)
{
	Prog *f;

	for(f = isched.head; f != nil; f = f->next){
		if(tree? !grptreedescendant(f->group, g): f->group != g)
			continue;
		if(!sameuser(f->osenv, who))
			return 1;
	}
	return 0;
}

/*
 * own: the killer is not the host owner, and kills only the Progs of
 * the group that are p's user's.
 */
int
killgrp(Prog *p, char *msg, int own)
{
	int i, npid, *pids, pid, gid;
	Prog *f;
	Progs *g;

	/* interpreter has been acquired */
	g = p->group;
	if(g == nil || g->head == nil)
		return 0;
	pid = p->pid;
	gid = g->id;
	while(g->flags & Pkilled){
		release();
		acquire();
		/* p, and its group, may be gone */
		if((p = progpid(pid)) == nil || (g = p->group) == nil || g->id != gid || g->head == nil)
			return 0;
	}
	if(own && othersin(g, 0, p->osenv))
		return killsome(g, 0, p->osenv, msg);
	npid = 0;
	for(f = g->head; f != nil; f = f->grpnext)
		if(f->group != g)
			panic("killgrp");
		else
			npid++;
	/* use pids not Prog* because state can change during killprog (eg, in delprog) */
	pids = malloc(npid*sizeof(int));
	if(pids == nil){
		/*
		 * No memory for the list: kill them anyway, the first not
		 * yet killed each time round (killprog can change the
		 * group), as many times as it had Progs. A kill refused
		 * for want of memory left a group running when killing
		 * it is how memory is got back (os/port/chaos.c: a
		 * sysfuzz epoch's hundreds of Progs, never killed).
		 */
		g->flags |= Pkilled;
		if(waserror()){
			if((g = grpbyidall(gid)) != nil)
				g->flags &= ~Pkilled;
			nexterror();
		}
		for(i = 0; i < npid; i++){
			for(f = g->head; f != nil; f = f->grpnext)
				if(f != currun() && killable(f))
					break;
			if(f == nil)
				break;
			killprog(f, msg);
			if((g = grpbyidall(gid)) == nil)
				break;
		}
		poperror();
		if((g = grpbyidall(gid)) != nil)
			g->flags &= ~Pkilled;
		return 1;
	}
	npid = 0;
	for(f = g->head; f != nil; f = f->grpnext)
		pids[npid++] = f->pid;
	g->flags |= Pkilled;
	if(waserror()) {
		if((g = grpbyid(gid, pids, npid)) != nil)
			g->flags &= ~Pkilled;
		free(pids);
		nexterror();
	}
	for(i = 0; i < npid; i++) {
		f = progpid(pids[i]);
		if(f != nil && f != currun())
			killprog(f, msg);
	}
	poperror();
	if((g = grpbyid(gid, pids, npid)) != nil)
		g->flags &= ~Pkilled;
	free(pids);
	return 1;
}

static int
grptreedescendant(Progs *g, Progs *root)
{
	for(; g != nil; g = g->parent)
		if(g == root)
			return 1;
	return 0;
}

static void
cleargrptreekilled(int *gids, int n)
{
	int i;
	Prog *f;

	for(f = isched.head; f != nil; f = f->next)
		for(i = 0; i < n; i++)
			if(f->group != nil && f->group->id == gids[i]){
				f->group->flags &= ~Pkilled;
				break;
			}
}

/* Is a group of g's tree marked: is a killer at work in it? */
static int
grptreekilled(Progs *g)
{
	Prog *f;

	for(f = isched.head; f != nil; f = f->next)
		if(grptreedescendant(f->group, g) && (f->group->flags & Pkilled))
			return 1;
	return 0;
}

/*
 * A killer with no memory for a list of its groups' ids knows the marks
 * it set by a number of its own, kept above the flags in each group's
 * flags word (nothing else looks there) and taken away with the mark.
 */
enum
{
	Killershift	= 8,
	Killermax	= 1<<22,
};

static void
clearkiller(int k)
{
	Prog *f;

	for(f = isched.head; f != nil; f = f->next)
		if(f->group != nil && (f->group->flags >> Killershift) == k)
			f->group->flags &= (1<<Killershift)-1 & ~Pkilled;
}

/* Kill a cleanup domain, including groups made with NEWPGRP below it. */
int
killgrptree(Prog *p, char *msg, int own)
{
	int i, n, k, pid, *gids, *pids;
	Prog *f;
	Progs *g;
	static int killer;

	g = p->group;
	if(g == nil)
		return 0;
	/*
	 * Wait, as killgrp does, while another killer is at work in the
	 * tree: a mark then has one owner, who alone takes it away.  With
	 * no wait, a Prog of a tree (or group) being killed wrote killtree
	 * to its own ctl in one of the moments its killer let the VM go:
	 * this listed the writer's tree, killed all of it but the writer
	 * (the Prog running is never killed by its own kill) and cleared
	 * the mark on the writer's group, the first killer's.  The writer
	 * then spawned, and its children were in nobody's list.  Waiting,
	 * the writer is one of the first killer's and is killed in its
	 * write: what it does after is a killed Prog's, which cannot spawn.
	 */
	pid = p->pid;
	while(grptreekilled(g)){
		release();
		acquire();
		/* p, and its group, may be gone */
		if((p = progpid(pid)) == nil || (g = p->group) == nil)
			return 0;
	}
	if(own && othersin(g, 1, p->osenv)){
		killsome(g, 1, p->osenv, msg);
		return 0;
	}
	/*
	 * Scan the VM's flat Prog list rather than recursing through child groups:
	 * an adversary can build a deep NEWPGRP chain, and cleanup must not turn
	 * that into a C-stack overflow.
	 */
	n = 0;
	for(f = isched.head; f != nil; f = f->next)
		if(grptreedescendant(f->group, g))
			n++;
	pids = malloc(2*n*sizeof(int));
	if(pids == nil){
		/*
		 * No memory for the list, as killgrp's: the tree is killed
		 * anyway, the first of it not yet killed each time round.
		 * It was an error, and the tree that could not be killed
		 * was the one holding the memory. The groups are found by
		 * their mark once the root's may have gone: by this
		 * killer's, k.  They were found by any mark, and at the
		 * end every mark in the VM was cleared: another killer's
		 * groups, in a tree apart from this, were let go to spawn
		 * and to leave while it still had only their old pids.
		 */
		if(++killer >= Killermax)
			killer = 1;
		k = killer;
		for(f = isched.head; f != nil; f = f->next)
			if(grptreedescendant(f->group, g))
				f->group->flags |= Pkilled | (k << Killershift);
		if(waserror()){
			clearkiller(k);
			nexterror();
		}
		for(i = 0; i < n; i++){
			for(f = isched.head; f != nil; f = f->next)
				if(f != currun() && f->group != nil &&
				   (f->group->flags >> Killershift) == k && killable(f))
					break;
			if(f == nil)
				break;
			killprog(f, msg);
		}
		poperror();
		clearkiller(k);
		return 0;
	}
	gids = pids+n;
	n = 0;
	for(f = isched.head; f != nil; f = f->next)
		if(grptreedescendant(f->group, g)){
			f->group->flags |= Pkilled;
			pids[n] = f->pid;
			gids[n++] = f->group->id;
		}
	if(waserror()){
		cleargrptreekilled(gids, n);
		free(pids);
		nexterror();
	}
	for(i = 0; i < n; i++){
		f = progpid(pids[i]);
		if(f != nil && f != currun())
			killprog(f, msg);
	}
	poperror();
	cleargrptreekilled(gids, n);
	free(pids);
	return 0;
}

char	changup[] = "channel hangup";

void
killcomm(Progq **q)
{
	Prog *p;
	Progq *f;

	for (f = *q; f != nil; f = *q) {
		*q = f->next;
		p = f->prog;
		free(f);
		if(p == nil)
			return;
		p->ptr = nil;
		switch(p->state) {
		case Prelease:
			swiprog(p);
			break;
		case Psend:
		case Precv:
			p->kill = changup;
			addrun(p);
			break;
		case Palt:
			altgone(p);
			break;
		}
	}
}

void
addprog(Proc *p)
{
	Prog *n;

	/*
	 * Waited for, not panicked over, and not with an error: release()
	 * makes a VM's next kproc with isched.creating set, which an error
	 * would leave set (no kproc made again). A main pool too small
	 * (-pmain) panicked the emulator here.
	 */
	while((n = malloc(sizeof(Prog))) == nil)
		waitmem();
	p->prog = n;
	n->osenv = p->env;
}

static void
cwakeme(Prog *p)
{
	Osenv *o;

	p->addrun = nil;
	o = p->osenv;
	Wakeup(o->rend);
}

static int
cdone(void *vp)
{
	Prog *p = vp;

	return p->addrun == nil || p->kill != nil;
}

void
cblock(Prog *p)
{
	Osenv *o;

	p->addrun = cwakeme;
	o = p->osenv;
	o->rend = &up->sleep;
	release();

	/*
	 * To allow cdone(p) safely after release,
	 * p must be currun before the release.
	 * Exits in the error case with the vm acquired.
	 */
	if(waserror()) {
		acquire();
		p->addrun = nil;
		nexterror();
	}
	Sleep(o->rend, cdone, p);
	if (p->kill != nil)
		error(Eintr);
	poperror();
	acquire();
}

void
addrun(Prog *p)
{
	if(p->addrun != 0) {
		p->addrun(p);
		return;
	}
	p->state = Pready;
	p->link = nil;
	if(isched.runhd == nil)
		isched.runhd = p;
	else
		isched.runtl->link = p;

	isched.runtl = p;
}

Prog*
delrun(int state)
{
	Prog *p;

	p = isched.runhd;
	p->state = state;
	isched.runhd = p->link;
	if(p->link == nil)
		isched.runtl = nil;

	return p;
}

void
delrunq(Prog *p)
{
	Prog *prev, *f;

	prev = nil;
	for(f = isched.runhd; f; f = f->link) {
		if(f == p)
			break;
		prev = f;
	}
	if(f == nil)
		return;
	if(prev == nil)
		isched.runhd = p->link;
	else
		prev->link = p->link;
	if(p == isched.runtl)
		isched.runtl = prev;
}

Prog*
delruntail(int state)
{
	Prog *p;

	p = isched.runtl;
	delrunq(p);
	p->state = state;
	return p;
}

Prog*
currun(void)
{
	return isched.runhd;
}

Prog*
schedmod(Module *m)
{
	Heap *h;
	Type *t;
	Prog *p;
	Modlink *ml;
	Frame f, *fp;

	ml = mklinkmod(m, 0);

	if(m->origmp != H && m->ntype > 0) {
		t = m->type[0];
		h = nheap(t->size);
		h->t = t;
		t->ref++;
		ml->MP = H2D(uchar*, h);
		newmp(ml->MP, m->origmp, t);
	}

	p = newprog(nil, ml);
	h = D2H(ml);
	h->ref--;
	p->reg.PC = m->entry;
	/*
	 * newstack copies the frame it is given, t->size bytes of it: a
	 * Frame on this stack is only its 32-byte header, so the rest of
	 * the entry frame was whatever followed it here (initmem resets
	 * the pointers, not the rest), read past f (AddressSanitizer:
	 * stack-buffer-overflow, 136 bytes from 32). Given a zeroed frame
	 * of the entry type's size, the Prog starts with one.
	 */
	t = m->entryt;
	if(t != nil && t->size > sizeof(Frame)){
		fp = mallocz(t->size, 1);
		if(fp == nil){
			/* p is ready to run: it goes, as in newstack */
			killprog(p, exNomem);
			error(exNomem);
		}
	}else{
		memset(&f, 0, sizeof(f));
		fp = &f;
	}
	fp->t = t;
	R.s = &fp;
	if(waserror()){
		if(fp != &f)
			free(fp);
		nexterror();
	}
	newstack(p);
	poperror();
	if(fp != &f)
		free(fp);
	initmem(m->entryt, p->reg.FP);

	return p;
}

/*
static char*
m(Prog *p)
{
	if(p)
		if(p->reg.M)
			if(p->reg.M->m)
				return p->reg.M->m->name;
	return "nil";
}
*/

/*
 * VM-token owner tracking (diagnostic).  The scheduler hands one
 * "token" between kprocs via acquire/release/iyield; a kproc that
 * dies or longjmps while holding it strands every other Dis proc in
 * acquire() forever, with no crash and nothing in the logs — the
 * whole emulator just freezes.  Track the owner at each handoff so
 * the watchdog (vmwatchdog, spawned from vmachine) can name the
 * culprit when starvation is detected.
 */
Proc*	vmowner;
/*
 * where a proc is in native code: its program counter, from a host that
 * can interrupt it (the profiler's view of compiled code, whose R.PC is
 * not kept as it runs); nil where the host cannot
 */
uintptr	(*hostprocpc)(Proc*);
char	vmownertext[KNAMELEN];
ulong	vmownerms;

static void
vmsetowner(void)
{
	vmowner = up;
	strncpy(vmownertext, up->text, KNAMELEN-1);
	vmownerms = osmillisec();
}

static void
vmclearowner(void)
{
	vmowner = nil;
	vmownerms = osmillisec();
}

void
vmwatchdog(void *a)
{
	ulong ms;
	Proc *o, *q;
	char now[KNAMELEN];

	USED(a);
	for(;;){
		osmillisleep(10000);
		if(isched.idle || isched.vmq == nil)
			continue;
		ms = osmillisec();
		if(ms - vmownerms < 30000)
			continue;
		if(vmowner == nil)
			print("vmwatchdog: VM token LOST %ludms ago (no owner, waiters queued) — last owner text=%s\n",
				ms - vmownerms, vmownertext);
		else{
			/*
			 * What the owner is doing now, if it is still a
			 * proc: a kproc that ended holding the VM has been
			 * freed, and its text was read through the pointer
			 * kept here.
			 */
			o = vmowner;
			kstrcpy(now, "gone", sizeof now);
			lock(&procs.l);
			for(q = procs.head; q != nil; q = q->next)
				if(q == o){
					kstrcpy(now, q->text, sizeof now);
					break;
				}
			unlock(&procs.l);
			print("vmwatchdog: VM token STUCK for %ludms: owner=%#p text=%s now=%s (waiters queued)\n",
				ms - vmownerms, o, vmownertext, now);
		}
	}
}

/*
 * A Prog's time slice is bounded in time as well as in instructions
 * (vmachine): a timed slice started at slicet0, and one that ran
 * longer than Slicelong microseconds has its Prog's count cut.
 * Both are the VM holder's alone.
 */
enum {
	Slicelong	= 500,
};
static vlong	slicet0;

void
acquire(void)
{
	int empty;
	Prog *p;

	lock(&isched.l);
	if(isched.idle) {
		isched.idle = 0;
		unlock(&isched.l);
	}
	else {
		up->qnext = nil;
		if(isched.vmq != nil){
			empty = 0;
			isched.vmqt->qnext = up;
		}else{
			isched.vmq = up;
			empty = 1;
		}
		isched.vmqt = up;

		unlock(&isched.l);
		strcpy(up->text, "acquire");
		if(empty)
			Wakeup(&isched.irend);
		osblock();
	}

	vmsetowner();

	if(up->type == Interp) {
		lock(&up->rlock);	/* with swiproc */
		p = up->iprog;
		up->iprog = nil;
		up->intpend = 0;	/* a kill pending for p is p's, not the next Prog's */
		up->swipend = 0;	/* nor one that marked the host call p has left */
		unlock(&up->rlock);
		irestore(p);
	}
	else
		p = up->prog;

	p->state = Pready;
	p->link = isched.runhd;
	isched.runhd = p;
	if(p->link == nil)
		isched.runtl = p;

	slicet0 = osusectime();	/* if the slice in hand is timed, from here */

	strcpy(up->text, "dis");
}

void
release(void)
{
	Proc *p, **pq;
	Prog *r;
	int f, quiet;

	vmclearowner();

	if(up->type == Interp){
		r = isave();
		lock(&up->rlock);
		up->iprog = r;
		if(r->kill != nil || (r->flags & Pkilled) != 0)
			up->intpend = 1;
		unlock(&up->rlock);
	}
	else
		delrun(Prelease);

	/*
	 * With no Prog ready and nothing for the idle collector, the VM
	 * is left free and no proc is woken to find that out: the proc
	 * woken would be on its way back to sleep when this one's call
	 * returned, and that one had to wait for it (idlepark).  Both
	 * are asked while the VM is still this proc's.
	 */
	quiet = isched.runhd == nil && !idlegcdue();

	lock(&isched.l);
	if(*(pq = &isched.vmq) == nil && (*(pq = &isched.idlevmq) == nil || quiet)) {
		isched.idle = 1;
		if(*pq != nil) {	/* a proc waits for work, and there is none */
			unlock(&isched.l);
			strcpy(up->text, "released");	/* Flawfinder: ignore — a constant, shorter than text */
			return;
		}
		f = isched.creating;
		isched.creating = 1;
		unlock(&isched.l);
		if(f == 0)
			kproc("dis", vmachine, nil, 0);
		return;
	}
	p = *pq;
	*pq = p->qnext;
	unlock(&isched.l);

	osready(p);		/* wake up thread to run VM */
	strcpy(up->text, "released");
}

void
iyield(void)
{
	Proc *p;

	lock(&isched.l);
	p = isched.vmq;
	if(p == nil) {
		unlock(&isched.l);
		return;
	}
	isched.nyield++;
	isched.vmq = p->qnext;

	if(up->iprog != nil)
		panic("iyield but iprog, type %d", up->type);
	if(up->type != Interp){
		static int once;
		if(!once++)
			print("tell charles: #%p->type==%d\n", up, up->type);
	}
	up->qnext = isched.idlevmq;
	isched.idlevmq = up;

	vmclearowner();
	unlock(&isched.l);
	osready(p);		/* wake up acquiring kproc */
	strcpy(up->text, "yield");
	osblock();		/* sleep */
	strcpy(up->text, "dis");
}

void
startup(void)
{
	static int watchdogged;

	if(!watchdogged){
		watchdogged = 1;
		kproc("vmwatchdog", vmwatchdog, nil, 0);
	}
	up->type = Interp;
	up->iprog = nil;

	lock(&isched.l);
	isched.creating = 0;
	if(isched.idle) {
		isched.idle = 0;
		unlock(&isched.l);
		return;
	}
	up->qnext = isched.idlevmq;
	isched.idlevmq = up;
	unlock(&isched.l);

	osblock();
}

void
progexit(void)
{
	Prog *r;
	Module *m;
	int broken;
	char *estr, msg[ERRMAX+2*KNAMELEN];

	estr = up->env->errstr;
	broken = 0;
	if(estr[0] != '\0' && strcmp(estr, Eintr) != 0 && strncmp(estr, "fail:", 5) != 0)
		broken = 1;

	r = up->iprog;
	if(r != nil)
		acquire();
	else
		r = currun();

	if(*estr == '\0' && r->flags & Pkilled)
		estr = "killed";
	/*
	 * A killed Prog that raised on its way out (a call the kill cut
	 * short gave it nothing, and it used it) is a killed one: it was
	 * reported broken and kept, its whole heap with it.
	 */
	if(r->flags & Pkilled && up->env->debug == nil)
		broken = 0;

	m = R.M->m;
	if(broken){
		if(cflag){	/* only works on Plan9 for now */
			char *pc = strstr(estr, "pc=");

			if(pc != nil)
				R.PC = r->reg.PC = (Inst*)strtol(pc+3, nil, 0);	/* for debugging */
		}
		print("[%s] Broken: \"%s\"\n", m->name, estr);
	}

	snprint(msg, sizeof(msg), "%d \"%s\":%s", r->pid, m->name, estr);

	if(up->env->debug != nil) {
		dbgexit(r, broken, estr);
		broken = 1;
		/* must force it to break if in debug */
	}else if(broken && (!keepbroken || strncmp(estr, "out of memory", 13)==0 || memusehigh()))
		broken = 0;	/* don't want them or short of memory */

	if(broken){
		tellsomeone(r, msg);
		r = isave();
		r->state = Pbroken;
		return;
	}

	/*
	 * Its closes are a dying Prog's, killed or not: a 9P clunk among
	 * them is sent and waited for Mntexitms at most (devmnt,
	 * upkilled). Waited for without end, Progs exiting on servers that
	 * never answer held their kprocs until none was left (nativefuzz,
	 * "no procs").
	 */
	up->killing = upkilled() ? 1 : 2;
	gclock();
	destroystack(&R);
	delprog(r, msg);
	gcunlock();
	up->killing = 0;

	if(isched.head == nil)
		cleanexit(0);
}

void
disfault(void *reg, char *msg)
{
	Prog *p;

	USED(reg);

	if(strncmp(msg, Eintr, 6) == 0)
		exits(0);

	if(up == nil) {
		print("EMU: faults: %s\n", msg);
		cleanexit(1);
	}
	if(up->type != Interp) {
		print("SYS: process %s faults: %s\n", up->text, msg);
		cleanexit(1);
	}
	if(up->nlocks > 0) {
		/*
		 * Fault taken while holding a spin lock (allocator, scheduler,
		 * …).  The longjmp below cannot release it; continuing leaves
		 * the lock — and usually the VM run token — stranded, freezing
		 * the whole emulator with no diagnostic.  Fail stop instead.
		 */
		panic("fault while holding %d lock(s): %s (proc %s)",
			up->nlocks, msg, up->text);
	}

	if(up->iprog != nil)
		acquire();

	p = currun();
	if(p == nil)
		panic("Interp faults with no dis prog");

	/* cause an exception in the dis prog.  As for error(), but Plan 9 needs reg*/
	kstrcpy(up->env->errstr, msg, ERRMAX);
	oslongjmp(reg, up->estack[--up->nerr], 1);
}

/*
 * A memory fault at this address is a Limbo nil dereference: Dis's nil
 * (H) is -1, and a field of a nil ref adt is that plus the field's
 * offset, which is whatever an operand's second displacement can carry:
 * up to 65535.  No host maps anything there.  The rule was "below 512":
 * a field further into a nil ref than that was "sys: segmentation
 * violation", and from compiled code was not caught by the handler
 * round it, since R.PC is put right only for a nil fault (jitfault).
 */
int
isnilfault(uintptr addr)
{
	return addr == ~(uintptr)0 || addr < 64*1024;
}

/*
 * A fault in JIT-compiled code, before it becomes the program's
 * exception; 1 if pc is in the running module's compiled code.  The JIT keeps R.PC only around calls, so at a fault it
 * still names the last call, and handler() searched the exception
 * tables at that place, not at the faulting instruction: a nil load
 * inside a {...} exception block was not caught and the program died
 * Broken.  The interpreter keeps R.PC current, so -c0 was right and
 * -c1 was not.  os/arm64/trap.c does the same for bare metal (#753).
 *
 * handler() takes R.PC as a return address and looks one byte back,
 * so R.PC is set just past the faulting instruction: the next word on
 * the fixed-width ISAs, which keeps it aligned, and one byte on x86.
 * A fault outside the running module's compiled code (in emu itself,
 * in a builtin) leaves R.PC alone.
 *
 * R.FP is stale in the same way: compiled code keeps the Dis frame
 * pointer in a register and stores it to R only where it leaves the
 * compiled code, not at a call.  A fault in a function called from
 * compiled code had handler() start from the caller's frame with the
 * callee's pc; it unwound to the wrong handler and freed the wrong
 * frames ("alloc:D2B", or a SEGV), where -c0 caught the exception.
 * jitfaultfp sets R.FP as well, from the register the JIT keeps it
 * in, where the trap handler can read it from the fault's context;
 * jitfault, for one that cannot, leaves R.FP as it is.
 */
int
jitfault(uintptr pc)
{
	return jitfaultfp(pc, 0);
}

int
jitfaultfp(uintptr pc, uintptr fp)
{
	Modlink *ml;

	if(up == nil || up->type != Interp)
		return 0;
	ml = R.M;
	if(ml == nil || ml == H || !ml->compiled || ml->m == nil)
		return 0;
	if(pc < (uintptr)ml->prog || pc - (uintptr)ml->prog >= ml->m->jitsize)
		return 0;
#if defined(__x86_64__) || defined(__i386__) || defined(_M_X64) || defined(_M_IX86)
	R.PC = (Inst*)(pc + 1);
#else
	R.PC = (Inst*)(pc + 4);
#endif
	if(fp != 0)
		R.FP = (uchar*)fp;
	return 1;
}
/*
 * The VM's holder has nothing to run: leave the VM free and wait to be
 * given it again (by release()); or return at once, still holding
 * it, if a proc came for it meanwhile.
 */
static void
idlepark(void)
{
	lock(&isched.l);
	if(isched.vmq != nil) {
		unlock(&isched.l);
		return;
	}
	vmclearowner();
	isched.idle = 1;
	up->qnext = isched.idlevmq;
	isched.idlevmq = up;
	unlock(&isched.l);
	osblock();
	vmsetowner();
}


void
vmachine(void *a)
{
	Prog *r;
	Osenv *o;
	int cycles, q, gcq, timed;
	vlong dt;
	static int gccounter, gcwork;

	USED(a);

	startup();

	while(waserror()) {
		/*
		 * An error out of the collector (execatidle, the busy pass
		 * below: a type's free function raising) is no Prog's
		 * exception. currun() is this proc's own up->prog then, with
		 * no registers and a nil exval, and handler() faulted reading
		 * them ("SYS: process dis faults" at handler+0x60, as
		 * keyring's freeSK did when a sweep had freed its SigAlg
		 * first). The collector's state is half-way through a block;
		 * say what was raised and stop, as os/port/dis.c does.
		 */
		if(up->type != Interp)
			panic("vmachine: error in the garbage collector (type %#x): %s",
				up->type, up->env->errstr);
		if(up->iprog != nil)
			acquire();
		/* A ctl kill revokes the Prog; a catch-all cannot retain it. */
		if((currun()->flags & Pkilled) != 0 || handler(up->env->errstr) == 0) {
			propex(currun(), up->env->errstr);
			progexit();
		}
		up->env = &up->defenv;
	}

	cycles = 0;
	for(;;) {
		if(tready(nil) == 0) {
			execatidle();
			strcpy(up->text, "idle");
			/*
			 * Only with nothing to run still: the collector lets
			 * the VM go to close the files it finds, and Progs may
			 * be ready by now.  Sleep would not have slept, but it
			 * raises Eintr for a Prog with a kill to come
			 * (upkilled), and takes the first in the queue for the
			 * one this proc works for.  Nothing has loaded that
			 * Prog's registers: R is what the last Prog here left,
			 * so the error's exit freed another Prog's stack.
			 *
			 * It does not sleep holding the VM.  A Prog back from a
			 * system call then had to queue, wake this proc and be
			 * woken by it in turn: three changes of thread for each
			 * call, where nothing else was ready, and a file server
			 * in Limbo makes four or five calls a request (a quarter
			 * of a millisecond each, whatever its size).  It leaves
			 * the VM free instead (isched.idle), as the first proc
			 * to release does, and waits among the procs wanting
			 * work: acquire() takes a free VM with no change of
			 * thread, and release() hands the VM to this proc when
			 * there may be something to run or collect.
			 */
			if(tready(nil) == 0)
				idlepark();
			strcpy(up->text, "dis");
		}

		if(isched.vmq != nil && (isched.runhd == nil || ++cycles > 2)){
			iyield();
			cycles = 0;
		}

		r = isched.runhd;
		if(r != nil) {
			vmsetowner();
			o = r->osenv;
			up->env = o;

			gcq = r->quanta;
			timed = r->ranout;
			r->ranout = 0;
			if(timed)
				slicet0 = osusectime();
			FPrestore(&o->fpu);
			r->xec(r);
			FPsave(&o->fpu);

			if(isched.runhd != nil)
			if(r == isched.runhd) {
				/*
				 * r is still ready: it ran its slice out. A slice
				 * is a count of instructions (of backward branches
				 * and calls, compiled), and one that clears a new
				 * array of megabytes counts as one: 2048 of them
				 * held the VM for a second, and a kproc back from a
				 * system call waits for three slices (above). So
				 * the count follows the time it took: cut, when a
				 * slice ran past Slicelong, to what would have
				 * taken half of that, and doubled again towards
				 * PQUANTA when a slice is well inside.
				 *
				 * Only a Prog that ran its last slice out is timed.
				 * Progs that pass values over channels block after
				 * a few instructions, a pass of this loop is some
				 * 30 ns for them, and reading the clock twice in
				 * each doubled it. slicet0 is when r last had the
				 * VM given to it (here, or acquire after a call
				 * that let it go), so time blocked is not counted.
				 */
				if(timed) {
					dt = osusectime() - slicet0;
					if(dt > Slicelong) {
						/* to half of Slicelong at the rate it ran */
						q = (vlong)r->quanta * (Slicelong/2) / dt;
						if(q < 1)
							q = 1;
						r->quanta = q;
					} else if(dt < Slicelong/4 && r->quanta < PQUANTA) {
						r->quanta <<= 1;
						if(r->quanta > PQUANTA)
							r->quanta = PQUANTA;
					}
				}
				r->ranout = 1;
				if(isched.runhd != isched.runtl) {
					isched.runhd = r->link;
					r->link = nil;
					isched.runtl->link = r;
					isched.runtl = r;
				}
			}
			up->env = &up->defenv;

			/*
			 * The busy collector's turn comes round by the
			 * instructions allowed, as it did when every slice was
			 * PQUANTA of them: short slices do not bring it sooner.
			 */
			gcwork += gcq;
			if(gcwork < PQUANTA)
				continue;
			gcwork -= PQUANTA;
		}
		if(isched.runhd != nil)
		if((++gccounter&0xFF) == 0 || memlowpass(gccounter)) {
			gcbusy++;
			up->type = BusyGC;
			pushrun(up->prog);
			rungc(&isched.head);
			up->type = Interp;
			delrunq(up->prog);
		}
	}
}

void
disinit(void *a)
{
	Prog *p;
	Osenv *o;
	Module *root;
	char *initmod = a;

	if(waserror())
		panic("disinit error: %r");

	if(vflag)
		print("Initial Dis: \"%s\"\n", initmod);

	fmtinstall('D', Dconv);

	FPinit();
	FPsave(&up->env->fpu);

	opinit();
	modinit();
	typesperm = 0;		/* builtin types are shared and permanent; a module's are its VM's (interp.h) */
	excinit();

	root = load(initmod);
	if(root == 0) {
		kgerrstr(up->genbuf, sizeof up->genbuf);
		panic("loading \"%s\": %s", initmod, up->genbuf);
	}

	p = schedmod(root);

	memmove(p->osenv, up->env, sizeof(Osenv));
	o = p->osenv;
	incref(&o->pgrp->r);
	incref(&o->fgrp->r);
	incref(&o->egrp->r);
	if(o->sigs != nil)
		incref(&o->sigs->r);
	o->user = nil;
	kstrdup(&o->user, up->env->user);
	o->errstr = o->errbuf0;
	o->syserrstr = o->errbuf1;

	isched.idle = 1;
	poperror();
	vmachine(nil);
}

void
pushrun(Prog *p)
{
	if(p->addrun != nil)
		panic("pushrun addrun");
	p->state = Pready;
	p->link = isched.runhd;
	isched.runhd = p;
	if(p->link == nil)
		isched.runtl = p;
}
