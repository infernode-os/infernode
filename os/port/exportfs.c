/*
 * exportfs -- serve a namespace over 9P.
 *
 * IMPORTED from emu/port/exportfs.c, with the same include change every
 * other import here needed: emu's sources start at dat.h and pull in
 * their own lib9.h, a native kernel leads with u.h and takes lib.h and
 * error.h from os/port.
 *
 * This is the other half of what a window system needs, and it pairs
 * with devsrv. #s lets a Limbo program serve names in ITS OWN
 * namespace; exportfs lets it hand a whole namespace to another
 * process down a pipe. wmsrv gives each client a private namespace
 * that way, which is why a client sees only its own window and cannot
 * reach anyone else's -- the isolation is the namespace, not a check.
 *
 * "exportfs not imported" was where wm/wm stopped once file2chan
 * worked.
 */
#include	"u.h"
#include	"../port/lib.h"
#include	"mem.h"
#include	"dat.h"
#include	"fns.h"
#include	"../port/error.h"
#include	"kernel.h"

typedef	struct Fid	Fid;
typedef	struct Export	Export;
typedef	struct Exq	Exq;
typedef	struct Uqid	Uqid;
typedef	struct Uqidtab	Uqidtab;

/*
 * Qid translation, carried over from emu/port/dat.h.
 *
 * An exported namespace is a UNION of things from different devices,
 * and two of them can hand out the same qid path -- they are only
 * unique per device. A client on the far end of the pipe sees one
 * namespace and would take two identical paths to be the same file.
 * So each (type, dev, path) is mapped to a fresh path that is unique
 * across the export, and the table below is that mapping.
 *
 * Defined here rather than in os/port/portdat.h because exportfs is
 * the only thing in this kernel that has any use for them, and a
 * structure in a shared header invites a second, subtly different
 * user.
 */
struct Uqid
{
	Ref	r;
	int	type;
	int	dev;
	vlong	oldpath;
	vlong	newpath;
	Uqid*	next;
};

enum
{
	Nqidhash = 32
};

struct Uqidtab
{
	QLock	l;
	Uqid*	qids[Nqidhash];
	ulong	pathgen;
};

/*
 * The Qid translation itself, folded in from emu/port/uqid.c.
 *
 * It is a separate file there because several devfs-* servers use it.
 * Here exportfs is the only user, and folding it in keeps Uqid and
 * Uqidtab private to the file that has a use for them rather than
 * putting two more structures into a shared header.
 *
 * It sits ABOVE the rest of exportfs, not at the end, so that every
 * definition precedes its use -- appending it would have left
 * uqidalloc and mkuqid implicitly declared, which is how mkuqid ended
 * up returning int and assigning to a Qid.
 */
/*
 * unique Qid path generation,
 * for exportfs.c and various devfs-*
 */

#define	QIDMASK	(((vlong)1<<48)-1)

void
uqidinit(Uqidtab *tab)
{
	memset(tab, 0, sizeof(*tab));
}

static int
uqidhash(vlong path)
{
	ulong p;
	p = (ulong)path;
	return ((p>>16) ^ (p>>8) ^ p) & (Nqidhash-1);
}

static Uqid **
uqidlook(Uqid **tab, Chan *c, vlong path)
{
	Uqid **hp, *q;

	for(hp = &tab[uqidhash(path)]; (q = *hp) != nil; hp = &q->next)
		if(q->type == c->type && q->dev == c->dev && q->oldpath == path)
			break;
	return hp;
}

static int
uqidexists(Uqid **tab, vlong path)
{
	int i;
	Uqid *q;

	for(i=0; i<Nqidhash; i++)
		for(q = tab[i]; q != nil; q = q->next)
			if(q->newpath == path)
				return 1;
	return 0;
}

Uqid *
uqidalloc(Uqidtab *tab, Chan *c)
{
	Uqid **hp, *q;

	qlock(&tab->l);
	hp = uqidlook(tab->qids, c, c->qid.path);
	if((q = *hp) != nil){
		incref(&q->r);
		qunlock(&tab->l);
		return q;
	}
	q = mallocz(sizeof(*q), 1);
	if(q == nil){
		qunlock(&tab->l);
		error(Enomem);
	}
	q->r.ref = 1;
	q->type = c->type;
	q->dev = c->dev;
	q->oldpath = c->qid.path;
	q->newpath = c->qid.path;
	while(uqidexists(tab->qids, q->newpath)){
		if(++tab->pathgen >= (1<<16))
			tab->pathgen = 1;
		q->newpath = ((vlong)tab->pathgen<<48) | (q->newpath & QIDMASK);
	}
	q->next = nil;
	*hp = q;
	qunlock(&tab->l);
	return q;
}

void
freeuqid(Uqidtab *tab, Uqid *q)
{
	Uqid **hp;

	if(q == nil)
		return;
	qlock(&tab->l);
	if(decref(&q->r) == 0){
		hp = &tab->qids[uqidhash(q->oldpath)];
		for(; *hp != nil; hp = &(*hp)->next)
			if(*hp == q){
				*hp = q->next;
				free(q);
				break;
			}
	}
	qunlock(&tab->l);
}

Qid
mkuqid(Chan *c, Uqid *qid)
{
	Qid q;

	if(qid == nil)
		return c->qid;
	q.path = qid->newpath;
	q.vers = c->qid.vers;
	q.type = c->qid.type;
	return q;
}

/*
 * exportfs proper resumes here.
 */

enum
{
	Version9Plen	= sizeof(VERSION9P)-1,
	Nfidhash	= 32,
	MAXFDATA	= 8192,
	MAXRPCDEF		= IOHDRSZ+MAXFDATA,	/* initial/default */
	MAXRPCMAX	= IOHDRSZ+64*1024,	/* most every allowed */
	MSGHDRSZ	= BIT32SZ+BIT8SZ+BIT16SZ
};

struct Export
{
	Lock	l;
	Ref	r;
	Exq*	work;
	Lock	fidlock;
	Fid*	fid[Nfidhash];
	Uqidtab	uqids;
	Chan*	io;
	Chan*	root;
	Pgrp*	pgrp;
	Egrp*	egrp;
	Fgrp*	fgrp;
	int	async;
	int	readonly;	/* Sys->EXPREADONLY: nothing is changed through it */
	int	uid;
	int	gid;
	int	msize;
	char*	user;
	Ref	nreq;	/* requests counted against Maxreqs */
	int	nfid;	/* fids in the table; locked by fidlock */
};

struct Fid
{
	Fid*	next;
	Fid**	last;
	Chan*	chan;
	u32int	fid;		/* as the message has it: an int never equalled a fid past 2^31 */
	int	ref;		/* fcalls using the fid; locked by Export.fidlock */
	int	excl;		/* one fcall has the fid to itself; locked by Export.fidlock */
	int	dirbusy;	/* a directory read is in progress; locked by Export.fidlock */
	vlong	offset;	/* last offset used (within directory) */
	int	attached;	/* fid attached or cloned but not clunked */
	Uqid*	qid;	/* generated qid */
};

struct Exq
{
	Lock	l;
	int	busy;	/* fcall in progress */
	int	finished;	/* will do no more work on this request or flushes */
	Exq*	next;
	int	shut;		/* has been noted for shutdown */
	Exq*	flush;	/* queued flush requests */
	Exq*	flusht;	/* tail of flush queue */
	Export*	export;
	int	counted;	/* in export->nreq */
	Proc*	slave;
	Fcall	in, out;
	uchar*	buf;
	int	bsize;
	uvlong	tq;	/* probe: fastticks when it was queued */
	int	ptssl;	/* probe: over devssl, traced */
};

struct
{
	Lock	l;
	QLock	qwait;
	Rendez	rwait;
	Exq	*head;		/* work waiting for a slave */
	Exq	*tail;
}exq;

static void	exshutdown(Export*);
static int	exflushed(Export*, Exq*);
static void	exslave(void*);
static void	exfree(Export*);
static void	exfreeq(Exq*);
static void	exportproc(void*);
static void	exreply(Exq*, char*);
static int	exisroot(Export*, Chan*);
static int	versionrequested(char*);

static char*	Exversion(Export*, Fcall*, Fcall*);
static char*	Exauth(Export*, Fcall*, Fcall*);
static char*	Exattach(Export*, Fcall*, Fcall*);
static char*	Exclunk(Export*, Fcall*, Fcall*);
static char*	Excreate(Export*, Fcall*, Fcall*);
static char*	Exopen(Export*, Fcall*, Fcall*);
static char*	Exread(Export*, Fcall*, Fcall*);
static char*	Exremove(Export*, Fcall*, Fcall*);
static char*	Exstat(Export*, Fcall*, Fcall*);
static char*	Exwalk(Export*, Fcall*, Fcall*);
static char*	Exwrite(Export*, Fcall*, Fcall*);
static char*	Exwstat(Export*, Fcall*, Fcall*);

static char	*(*fcalls[Tmax])(Export*, Fcall*, Fcall*);

static char	Enofid[]   = "no such fid";
static char	Eseekdir[] = "can't seek on a directory";
static char	Eopen[]	= "walk of open fid";
static char	Emode[] = "open/create -- unknown mode";
static char	Edupfid[]	= "fid in use";
static char	Eaccess[] = "read/write -- not open in suitable mode";
static char	Ecount[] = "read/write -- count too big";
static char	Emanyfids[] = "too many fids";
static char	Emanyreqs[] = "too many requests outstanding";
static char	Ereadonly[] = "file system read only";

/*
 * What one connection may hold.  A request keeps a buffer of msize bytes
 * and, while it waits in a device, a slave; a fid keeps a Chan.  Nothing
 * counted either, so a peer chose how much of the kernel's memory and how
 * many of its processes an export held.  The limits are far above what a
 * mount asks for (a blocked read for each waiting reader of a file, a fid
 * for each open file and each name it has walked to and kept).
 */
enum
{
	Maxreqs	= 1024,	/* requests accepted and not yet answered */
	Maxfids	= 32768,	/* fids attached or walked to and not clunked */
};
int	exdebug = 0;

/*
 * readonly (Sys->EXPREADONLY) refuses what would change the tree: a
 * create, write, remove or wstat, and an open that could write,
 * truncate or remove on close.  The field was here and was looked at,
 * by a refusal no flag reached; it stood in the reader, before the
 * request had a fid, where a refused Tremove did not clunk its fid as
 * a remove must.  Each request's own function refuses now.
 */
int
export(int fd, char *dir, int async, int readonly)
{
	Chan *c, *dc;
	Pgrp *pg;
	Egrp *eg;
	Export *fs;

	if(waserror())
		return -1;
	c = fdtochan(up->env->fgrp, fd, ORDWR, 1, 1);
	poperror();

	if(waserror()){
		cclose(c);
		return -1;
	}
	dc = namec(dir, Atodir, 0, 0);
	poperror();

	fs = malloc(sizeof(Export));
	if(fs == nil){
		cclose(c);
		cclose(dc);
		error(Enomem);
	}

	fs->r.ref = 1;
	pg = up->env->pgrp;
	fs->pgrp = pg;
	incref(&pg->r);
	eg = up->env->egrp;
	fs->egrp = eg;
	incref(&eg->r);
	fs->fgrp = newfgrp(nil);
	fs->uid = up->env->uid;
	fs->gid = up->env->gid;
	kstrdup(&fs->user, up->env->user);
	fs->root = dc;
	fs->io = c;
	uqidinit(&fs->uqids);
	fs->msize = 0;
	c->flag |= CMSG;
	fs->async = async;
	fs->readonly = readonly;

	if(async){
		if(waserror())
			return -1;
		kproc("exportfs", exportproc, fs, 0);
		poperror();
	}else
		exportproc(fs);

	return 0;
}

static void
exportinit(void)
{
	lock(&exq.l);
	if(fcalls[Tversion] != nil) {
		unlock(&exq.l);
		return;
	}
	fcalls[Tversion] = Exversion;
	fcalls[Tauth] = Exauth;
	fcalls[Tattach] = Exattach;
	fcalls[Twalk] = Exwalk;
	fcalls[Topen] = Exopen;
	fcalls[Tcreate] = Excreate;
	fcalls[Tread] = Exread;
	fcalls[Twrite] = Exwrite;
	fcalls[Tclunk] = Exclunk;
	fcalls[Tremove] = Exremove;
	fcalls[Tstat] = Exstat;
	fcalls[Twstat] = Exwstat;
	unlock(&exq.l);
}

static int
exisroot(Export *fs, Chan *c)
{
	return eqchan(fs->root, c, 1);
}

static int
exreadn(Chan *c, void *buf, int n)
{
	int nr, t;

	if(waserror())
		return -1;
	for(nr = 0; nr < n;){
		t = devtab[c->type]->read(c, (char*)buf+nr, n-nr, 0);
		if(t <= 0)
			break;
		nr += t;
	}
	poperror();
	return nr;
}

static int
exreadmsg(Chan *c, void *a, uint n)
{
	int m, len;
	uchar *buf;

	buf = a;
	m = exreadn(c, buf, BIT32SZ);
	if(m < BIT32SZ){
		if(m < 0)
			return -1;
		return 0;
	}
	len = GBIT32(buf);
	if(len < MSGHDRSZ || len > n){
		kwerrstr("bad length in Styx message header");
		return -1;
	}
	len -= BIT32SZ;
	m = exreadn(c, buf+BIT32SZ, len);
	if(m < len){
		if(m < 0)
			return -1;
		return 0;
	}
	return BIT32SZ+m;
}

static void
exportproc(void *a)
{
	Exq *q;
	int async, msize;
	int n, type;
	char *verr;
	Export *fs = a;

	exportinit();

	for(;;){

		msize = fs->msize;
		if(msize == 0)
			msize = MAXRPCDEF;
		uvlong ta = fastticks(nil), tr;
		for(n=0;; n++){	/* we don't use smalloc, to avoid memset */
			q = mallocz(sizeof(*q)+msize, 0);
			if(q != nil || n > 6000)
				break;
			if(n%600 == 0)
				print("exportproc %ld: waiting for memory (%d) for request\n", up->pid, msize);
			/*
			 * osenter/osleave bracket a call that blocks in
			 * the HOST, so emu's scheduler can run something
			 * else meanwhile. There is no host here and no
			 * scheduler to tell, so the bracket goes and the
			 * sleep becomes the kernel's own.
			 *
			 * return0 is the portable "no condition, just
			 * wait out the interval" predicate that tsleep
			 * takes.
			 */
			tsleep(&up->sleep, return0, nil, 100);
		}
		if(q == nil){
			kwerrstr("out of memory: read request");
			n = -1;
			break;
		}
		if(probeus(ta) > 20000)
			notelate("exalloc", up->pid, up->text, probeus(ta));
		memset(q, 0, sizeof(*q));
		q->buf = (uchar*)q + sizeof(*q);
		q->bsize = msize;

		tr = fastticks(nil);
		int isssl = devtab[fs->io->type]->dc == 'D';
		if(isssl)
			probetrace(1, 0);
		n = exreadmsg(fs->io, q->buf, msize);	/* TO DO: avoid copy */
		if(isssl)
			probetrace(5, n);
		q->ptssl = isssl;
		if(probeus(tr) > 20000)
			notelate("exread", up->pid, up->text, probeus(tr));
		if(n <= 0)
			break;
		if(convM2S(q->buf, n, &q->in) != n){
			kwerrstr("bad T-message");
			n = -1;
			break;
		}
		type = q->in.type;
		if(type < Tversion || type >= Tmax || type&1 || type == Terror){
			kwerrstr("invalid T-message type %d", type);
			n = -1;
			break;
		}

		if(exdebug)
			print("export %ld <- %F\n", up->pid, &q->in);

		q->out.type = type+1;
		q->out.tag = q->in.tag;

		q->export = fs;
		incref(&fs->r);

		if(q->in.type == Tflush){
			if(exflushed(fs, q)){
				/* not yet started or not found (flush arrived after reply); we reply */
				if(exdebug)
					print("export: flush %d\n", q->in.oldtag);
				exreply(q, "exportproc");
				exfreeq(q);
			}
			continue;
		}

		/*
		 * Tversion is answered here, not by a slave: the size it
		 * sets is the size of the next request's buffer, which
		 * this loop allocates before a slave would have run.
		 */
		if(type == Tversion){
			verr = Exversion(fs, &q->in, &q->out);
			if(verr != nil){
				q->out.type = Rerror;
				q->out.ename = verr;
			}
			exreply(q, "exportproc");
			exfreeq(q);
			continue;
		}

		if(fs->nreq.ref >= Maxreqs){
			q->out.type = Rerror;
			q->out.ename = Emanyreqs;
			exreply(q, "exportproc");
			exfreeq(q);
			continue;
		}
		incref(&fs->nreq);
		q->counted = 1;

		lock(&exq.l);
		if(exq.head == nil)
			exq.head = q;
		else
			exq.tail->next = q;
		q->next = nil;
		exq.tail = q;
		q->tq = fastticks(nil);
		if(q->ptssl)
			probetrace(6, q->in.type);
		unlock(&exq.l);
		if(exq.qwait.head == nil)
			kproc("exslave", exslave, nil, 0);
		/*
		 * Wakeup and Sleep are emu's names for these. It spells
		 * them with capitals because the host's libc already has
		 * a sleep(); a kernel has no libc to collide with, so
		 * they are simply wakeup() and sleep() here.
		 */
		wakeup(&exq.rwait);
	}

	if(exdebug){
		if(n < 0)
			print("exportproc %ld shut down: %s\n", up->pid, up->env->errstr);
		else
			print("exportproc %ld shut down\n", up->pid);
	}

	free(q);
	exshutdown(fs);
	async = fs->async;
	exfree(fs);

	if(async)
		pexit("mount shut down", 0);
}


/*
 * exq.tail again, after requests were taken out of exq: called with exq.l
 * held. exshutdown and exflushed unlinked them and left tail on one they
 * had freed, when it was the last; exportproc's next request was then put
 * after it (exq.tail->next = q), into freed memory. sysfuzz, under
 * AddressSanitizer: heap-use-after-free, Progs exporting their name
 * spaces and killed; without it, the allocator's free list corrupted
 * (a nil fault in pooldel).
 */
static void
exqtail(void)
{
	Exq *q;

	exq.tail = nil;
	for(q = exq.head; q != nil; q = q->next)
		exq.tail = q;
}

static int
exflushed(Export *fs, Exq *fq)
{
	Exq *q, **last;
	ulong pid;

	/* not yet started? */
	lock(&exq.l);
	for(last = &exq.head; (q = *last) != nil; last = &q->next)
		if(q->export == fs && q->in.tag == fq->in.oldtag){
			*last = q->next;
			exqtail();
			unlock(&exq.l);
			/* not yet started: discard, and Rflush */
			exfreeq(q);
			return 1;
		}
	unlock(&exq.l);

	/* tricky case: in progress */
	lock(&fs->l);
	for(q = fs->work; q != nil; q = q->next)
		if(q->in.tag == fq->in.oldtag){
			pid = 0;
			lock(&q->l);
			if(q->finished){
				/* slave replied and emptied its flush queue; we can Rflush now */
				unlock(&q->l);
				unlock(&fs->l);
				return 1;
			}
			/* append to slave's flush queue */
			fq->next = nil;
			if(q->flush != nil)
				q->flusht->next = fq;
			else
				q->flush = fq;
			q->flusht = fq;
			if(q->busy){
				pid = q->slave->pid;
				swiproc(q->slave, 0);
			}
			unlock(&q->l);
			unlock(&fs->l);
			if(exdebug && pid)
				print("export: swiproc %ld to flush %d\n", pid, fq->in.oldtag);
			return 0;
		}
	unlock(&fs->l);

	/* not found */
	return 1;
}

static void
exfreeq(Exq *q)
{
	Exq *fq;

	while((fq = q->flush) != nil){
		q->flush = fq->next;
		exfree(fq->export);
		free(fq);
	}
	if(q->counted)
		decref(&q->export->nreq);
	exfree(q->export);
	free(q);
}

static void
exshutdown(Export *fs)
{
	Exq *q, **last;

	/* work not started */
	lock(&exq.l);
	for(last = &exq.head; (q = *last) != nil;)
		if(q->export == fs){
			*last = q->next;
			exfreeq(q);
		}else
			last = &q->next;
	exqtail();
	unlock(&exq.l);

	/* tell slaves to abandon work in progress */
	lock(&fs->l);
	while((q = fs->work) != nil){
		fs->work = q->next;
		lock(&q->l);
		q->shut = 1;
		swiproc(q->slave, 0);	/* whether busy or not */
		unlock(&q->l);
	}
	unlock(&fs->l);
}

static void
exfreefids(Export *fs)
{
	Fid *f, *n;
	int i;

	for(i = 0; i < Nfidhash; i++){
		for(f = fs->fid[i]; f != nil; f = n){
			n = f->next;
			f->attached = 0;
			if(f->ref == 0) {
				if(f->chan != nil)
					cclose(f->chan);
				freeuqid(&fs->uqids, f->qid);
				free(f);
			} else
				print("exfreefids: busy fid\n");
		}
	}
}

static void
exfree(Export *fs)
{
	if(exdebug)
		print("export p/s %ld free %p ref %ld\n", up->pid, fs, fs->r.ref);
	if(decref(&fs->r) != 0)
		return;
	closepgrp(fs->pgrp);
	closeegrp(fs->egrp);
	closefgrp(fs->fgrp);
	cclose(fs->root);
	cclose(fs->io);
	exfreefids(fs);
	free(fs->user);
	free(fs);
}

static int
exwork(void *a)
{
	USED(a);
	return exq.head != nil;
}

static void
exslave(void *a)
{
	Export *fs;
	Exq *q, *t, *fq, **last;
	char *err;
	Pgrp *opg;
	Egrp *oeg;
	Fgrp *ofg;

	USED(a);

	for(;;){
		qlock(&exq.qwait);
		if(waserror()){
			qunlock(&exq.qwait);
			continue;
		}
		sleep(&exq.rwait, exwork, nil);
		poperror();

		lock(&exq.l);
		q = exq.head;
		if(q == nil) {
			unlock(&exq.l);
			qunlock(&exq.qwait);
			continue;
		}
		exq.head = q->next;
		if(q->tq != 0){
			uvlong d = probeus(q->tq);
			if(d > 20000)
				notelate("exq", up->pid, up->text, d);
		}

		qunlock(&exq.qwait);

		/*
		 * put the job on the work queue before it's
		 * visible as off of the head queue, so it's always
		 * findable for flushes and shutdown
		 */
		uvlong tw = fastticks(nil);
		if(q->ptssl)
			probetrace(7, q->in.type);
		notkilled();
		q->slave = up;
		q->busy = 1;	/* fcall in progress: interruptible */
		fs = q->export;
		lock(&fs->l);
		q->next = fs->work;
		fs->work = q;
		unlock(&fs->l);
		unlock(&exq.l);

		/*
		 * Adopt the exporting process's namespace, WITH A
		 * REFERENCE, and let go of whatever this slave was
		 * holding before.
		 *
		 * Upstream simply assigns these three pointers. That is
		 * survivable in the emulator and is not survivable here:
		 * a kproc's exit path closes the groups its env points
		 * at, so a slave that adopted a namespace it never
		 * increfed decremented it on the way out. Slaves are a
		 * POOL, dispatched per request, so it happened once per
		 * slave -- and when the count reached zero closepgrp tore
		 * down a namespace that was still in use, cclosing its
		 * root and freeing every mount in it.
		 *
		 * The symptoms were spectacular and looked unrelated to
		 * exportfs. /prog disappeared from a namespace nobody had
		 * touched. A walk of "/mnt" came back holding a channel
		 * that belonged to an unrelated 9P mount -- the root
		 * Chan had been freed and the allocator had handed the
		 * same memory to the next attach. Then the kernel
		 * panicked in cclose on a channel that was already free.
		 *
		 * incref BEFORE close, in that order, because the group
		 * being adopted may be the one already held: closing
		 * first could take the last reference to the thing about
		 * to be adopted.
		 */
		{
			incref(&q->export->pgrp->r);
			incref(&q->export->egrp->r);
			incref(&q->export->fgrp->r);

			opg = up->env->pgrp;
			oeg = up->env->egrp;
			ofg = up->env->fgrp;

			up->env->pgrp = q->export->pgrp;
			up->env->egrp = q->export->egrp;
			up->env->fgrp = q->export->fgrp;

			/*
			 * What it held before is let go once this request has
			 * been answered (the end of the loop), not here: a close
			 * waits on whatever the old name space mounted, and one
			 * on a server that never answers held the slave, and
			 * the request it had just taken -- a client's walk, a
			 * shell's open -- for good (nativefuzz).
			 */
		}
		up->env->uid = q->export->uid;
		up->env->gid = q->export->gid;
		kstrdup(&up->env->user, q->export->user);

		if(exdebug > 1)
			print("exslave %ld dispatch %F\n", up->pid, &q->in);

		if(waserror()){
			print("exslave %ld err %s\n", up->pid, up->env->errstr);	/* shouldn't happen */
			err = up->env->errstr;
		}else{
			if(q->in.type >= Tmax || !fcalls[q->in.type]){
				snprint(up->genbuf, sizeof(up->genbuf), "unknown message: %F", &q->in);
				err = up->genbuf;
			}else{
				switch(q->in.type){
				case Tread:
					q->out.data = (char*)q->buf + IOHDRSZ;
					/* the room for data, for Exread: this request's
					 * buffer, whatever msize has become since */
					q->out.count = q->bsize - IOHDRSZ;
					break;
				case Tstat:
					q->out.stat = q->buf + MSGHDRSZ + BIT16SZ;	/* leaves it just where we want it */
					q->out.nstat = q->bsize-(MSGHDRSZ+BIT16SZ);
					/* nstat is 16 bits: a client's msize above
					 * 65544 wrapped it, and the stat failed */
					if(q->bsize-(MSGHDRSZ+BIT16SZ) > 0xFFFF)
						q->out.nstat = 0xFFFF;
					break;
				}
				err = (*fcalls[q->in.type])(fs, &q->in, &q->out);
			}
			poperror();
		}

		/*
		 * if the fcall completed without error we must reply,
		 * even if a flush is pending (because the underlying server
		 * might have changed state), unless the export has shut down completely.
		 * must also reply to each flush in order, and only after the original reply (if sent).
		 */
		if(probeus(tw) > 20000)
			notelate("exwork", up->pid, up->text, probeus(tw));
		lock(&q->l);
		notkilled();
		q->busy = 0;	/* operation complete */
		if(!q->shut){
			if(q->flush == nil || err == nil){
				unlock(&q->l);
				q->out.type = q->in.type+1;
				q->out.tag = q->in.tag;
				if(err){
					q->out.type = Rerror;
					q->out.ename = err;
				}
				exreply(q, "exslave");
				lock(&q->l);
			}
			while((fq = q->flush) != nil && !q->shut){
				q->flush = fq->next;
				unlock(&q->l);
				exreply(fq, "exslave");
				exfreeq(fq);
				lock(&q->l);
			}
		}
		q->finished = 1;	/* promise not to send any more */
		unlock(&q->l);

		lock(&fs->l);
		for(last = &fs->work; (t = *last) != nil; last = &t->next)
			if(t == q){
				*last = q->next;
				break;
			}
		unlock(&fs->l);

		notkilled();
		exfreeq(q);

		closepgrp(opg);
		closeegrp(oeg);
		closefgrp(ofg);
	}
}

static void
exreply(Exq *q, char *who)
{
	Export *fs;
	Fcall *r;
	int n;

	fs = q->export;
	r = &q->out;

	n = convS2M(r, q->buf, q->bsize);
	if(n == 0){
		r->type = Rerror;
		if(fs->msize == 0)
			r->ename = "Tversion not seen";
		else
			r->ename = "failed to convert R-message";
		n = convS2M(r, q->buf, q->bsize);
	}

	if(exdebug)
		print("%s %ld -> %F\n", who, up->pid, r);

	if(!waserror()){
		uvlong t0 = fastticks(nil), d;
		if(q->ptssl)
			probetrace(8, n);
		devtab[fs->io->type]->write(fs->io, q->buf, n, 0);
		if(q->ptssl)
			probetrace(9, n);
		d = probeus(t0);
		if(d > 20000)
			notelate("exreply", up->pid, up->text, d);
		poperror();
	}
}

static int
exiounit(Export *fs, Chan *c)
{
	int iounit, msize;

	/* before a Tversion, the size requests are read at (it was -24) */
	msize = fs->msize;
	if(msize == 0)
		msize = MAXRPCDEF;
	iounit = msize-IOHDRSZ;
	if(c->iounit != 0 && c->iounit < msize)
		iounit = c->iounit;
	return iounit;
}

/*
 * A new fid, the caller's alone (excl) until its Exputfid: it has no Chan
 * yet, and every other request on it is refused until it has.  It was in
 * the table at once, and a request sent with the Tattach or Twalk that
 * made it found it with a nil Chan.
 */
static Fid*
Exmkfid(Export *fs, ulong fid, char **why)
{
	ulong h;
	Fid *f, *nf;

	*why = Enomem;
	nf = malloc(sizeof(Fid));
	if(nf == nil)
		return nil;
	lock(&fs->fidlock);
	h = fid % Nfidhash;
	for(f = fs->fid[h]; f != nil; f = f->next){
		if(f->fid == fid){
			unlock(&fs->fidlock);
			free(nf);
			*why = Edupfid;
			return nil;
		}
	}
	if(fs->nfid >= Maxfids){
		unlock(&fs->fidlock);
		free(nf);
		*why = Emanyfids;
		return nil;
	}
	fs->nfid++;

	nf->next = fs->fid[h];
	if(nf->next != nil)
		nf->next->last = &nf->next;
	nf->last = &fs->fid[h];
	fs->fid[h] = nf;

	nf->fid = fid;
	nf->ref = 1;
	nf->excl = 1;
	nf->dirbusy = 0;
	nf->attached = 1;
	nf->offset = 0;
	nf->chan = nil;
	nf->qid = nil;
	unlock(&fs->fidlock);
	return nf;
}

/*
 * The fid, for one fcall.  A fcall that replaces the fid's Chan (an open,
 * a create, a walk that keeps the fid, a remove) asks for it alone (excl)
 * and gets it only if no other fcall is using it; while it has it, every
 * other is refused.  The others share it: reads and writes on one fid at
 * once are ordinary (a mount sends them), and each uses the Chan the fid
 * has.  Nothing kept the two apart: requests sent together on one fid
 * closed the Chan another was cloning or reading.  A mount opens and
 * removes only a fid it has just walked to for itself, so it is never
 * refused.
 */
static Fid*
Exgetfid(Export *fs, ulong fid, int excl, char **why)
{
	Fid *f;
	ulong h;

	*why = Enofid;
	lock(&fs->fidlock);
	h = fid % Nfidhash;
	for(f = fs->fid[h]; f; f = f->next) {
		if(f->fid == fid){
			if(f->attached == 0)
				break;
			if(f->excl || excl && f->ref != 0){
				*why = Edupfid;
				break;
			}
			f->ref++;
			f->excl = excl;
			unlock(&fs->fidlock);
			return f;
		}
	}
	unlock(&fs->fidlock);
	return nil;
}

static void
Exputfid(Export *fs, Fid *f)
{
	Chan *c;

	lock(&fs->fidlock);
	f->ref--;
	f->excl = 0;	/* whoever had it alone was the only one using it */
	if(f->ref == 0 && f->attached == 0){
		c = f->chan;
		f->chan = nil;
		*f->last = f->next;
		if(f->next != nil)
			f->next->last = f->last;
		fs->nfid--;
		unlock(&fs->fidlock);
		freeuqid(&fs->uqids, f->qid);
		free(f);
		if(c != nil)
			cclose(c);
		return;
	}
	unlock(&fs->fidlock);
}

static Chan*
exmount(Chan *c, Mhead **mp, int doname)
{
	struct {Chan *nc;} nc;
	Cname *oname;
	Mhead *mh, **mhp;
	int mflag;

	nc.nc = nil;
	mh = nil;
	mhp = mp != nil ? mp : &mh;
	if((c->flag & COPEN) == 0 && findmount(&nc.nc, mhp, c->type, c->dev, c->qid)){
		if(waserror()){
			cclose(nc.nc);
			if(*mhp != nil){
				putmhead(*mhp);
				*mhp = nil;
			}
			nexterror();
		}
		nc.nc = cunique(nc.nc);
		mh = *mhp;
		mflag = 0;
		if(mh != nil){
			rlock(&mh->lock);
			if(mh->mount != nil)
				mflag = mh->mount->mflag;
			runlock(&mh->lock);
		}
		nc.nc->mflag = mflag;
		if(mp == nil){
			putmhead(mh);
			mh = nil;
		}
		poperror();
		if(doname){
			oname = c->name;
			incref(&oname->r);
			cnameclose(nc.nc->name);
			nc.nc->name = oname;
		}
		return nc.nc;
	}
	incref(&c->r);
	return c;
}

static char*
Exversion(Export *fs, Fcall *t, Fcall *r)
{
	static char version[] = VERSION9P;
	int iounit;

	r->msize = t->msize;
	if(r->msize > MAXRPCMAX)
		r->msize = MAXRPCMAX;
	iounit = fs->io->iounit;
	if(iounit != 0 && iounit > 64 && iounit < r->msize)
		r->msize = iounit;
	if(r->msize < 64)
		return "message size too small";
	if(0)
		print("msgsize=%d\n", r->msize);
	if(versionrequested(t->version)){
		r->version = version;
		fs->msize = r->msize;
	}else
		r->version = "unknown";
	return nil;
}

static int
versionrequested(char *v)
{
	int i;

	for(i=0; i<Version9Plen; i++)
		if(v[i] == '\0' || v[i] != VERSION9P[i])
			return 0;
	return v[Version9Plen] == '\0' || v[Version9Plen] == '.';
}

static char*
Exauth(Export *fs, Fcall *t, Fcall *r)
{
	USED(fs);
	USED(t);
	USED(r);
	return "authentication not required";
}

static char*
Exattach(Export *fs, Fcall *t, Fcall *r)
{
	Fid *f;
	char *err;

	f = Exmkfid(fs, t->fid, &err);
	if(f == nil)
		return err;
	if(waserror()){
		f->attached = 0;
		Exputfid(fs, f);
		return up->env->errstr;
	}
	f->chan = cclone(fs->root);
	f->qid = uqidalloc(&fs->uqids, f->chan);
	poperror();
	r->qid = mkuqid(f->chan, f->qid);
	Exputfid(fs, f);
	return nil;
}

static char*
Exclunk(Export *fs, Fcall *t, Fcall *r)
{
	Fid *f;
	char *err;

	USED(r);
	f = Exgetfid(fs, t->fid, 0, &err);
	if(f == nil)
		return err;
	f->attached = 0;
	Exputfid(fs, f);
	return nil;
}

static int
safewalk(Chan **cp, char **names, int nnames, int nomount, int *nerror)
{
	int r;

	/* walk can raise error */
	if(waserror())
		return -1;
	r = walk(cp, names, nnames, nomount, nerror);
	poperror();
	return r;
}

static char*
Exwalk(Export *fs, Fcall *t, Fcall *r)
{
	Fid *f, *nf;
	volatile struct {Chan *c;} c;
	volatile struct {Uqid *q;} qid;
	char *name, *err;
	int i;

	f = Exgetfid(fs, t->fid, t->newfid == t->fid, &err);
	if(f == nil)
		return err;
	if(f->chan->flag & COPEN){
		Exputfid(fs, f);
		return Eopen;
	}
	/*
	 * one handler for all of it: validname and uqidalloc raise, and
	 * raised past this function with the clone, the qid and the fid
	 * all still held (a name with a slash in it kept the fid in use
	 * for good, and a Chan with it).
	 */
	c.c = nil;
	qid.q = nil;
	if(waserror()){
		if(c.c != nil)
			cclose(c.c);
		freeuqid(&fs->uqids, qid.q);
		Exputfid(fs, f);
		return up->env->errstr;
	}
	c.c = cclone(f->chan);
	qid.q = f->qid;
	incref(&qid.q->r);
	r->nwqid = 0;
	for(i=0; i<t->nwname; i++){
		name = t->wname[i];
		validname(name, 0);
		if(!exisroot(fs, c.c) || *name != '\0' && strcmp(name, "..") != 0){
			if(safewalk((Chan**)&c.c, &name, 1, 0, nil) < 0){
				/* leave the original state on error */
				poperror();
				cclose(c.c);
				freeuqid(&fs->uqids, qid.q);
				Exputfid(fs, f);
				if(i == 0)
					return up->env->errstr;
				return nil;
			}
			freeuqid(&fs->uqids, qid.q);
			qid.q = nil;
			qid.q = uqidalloc(&fs->uqids, c.c);
		}
		r->wqid[r->nwqid++] = mkuqid(c.c, qid.q);
	}
	poperror();

	if(t->newfid != t->fid){
		nf = Exmkfid(fs, t->newfid, &err);
		if(nf == nil){
			cclose(c.c);
			freeuqid(&fs->uqids, qid.q);
			Exputfid(fs, f);
			return err;
		}
		nf->chan = c.c;
		nf->qid = qid.q;
		Exputfid(fs, nf);
	}else{
		cclose(f->chan);
		f->chan = c.c;
		freeuqid(&fs->uqids, f->qid);
		f->qid = qid.q;
	}
	Exputfid(fs, f);
	return nil;
}

static char*
Exopen(Export *fs, Fcall *t, Fcall *r)
{
	Fid *f;
	/*
	 * volatile: both are nil at waserror(), set after it, and given
	 * back by the handler.  Not volatile, clang took them for nil
	 * there, and an open the device refused (no permission, a file
	 * that is busy) kept the channel exmount had made: one for every
	 * refused open, from whoever the tree is exported to.
	 */
	Chan *volatile c;
	Uqid *qid;
	Mhead *volatile m;
	Mhead *tm;
	char *err;

	f = Exgetfid(fs, t->fid, 1, &err);
	if(f == nil)
		return err;
	if(f->chan->flag & COPEN){
		Exputfid(fs, f);
		return Emode;
	}
	c = nil;
	m = nil;
	if(waserror()){
		if(c != nil)
			cclose(c);
		if(m != nil)
			putmhead(m);
		Exputfid(fs, f);
		return up->env->errstr;
	}
	if(fs->readonly && mutatingmode(t->mode))
		error(Ereadonly);
	tm = nil;
	c = exmount(f->chan, &tm, 1);	/* which gives tm back itself if it raises */
	m = tm;
	if(mutatingmode(t->mode))
		checkwritable(c);

	/* only save the mount head if it's a multiple element union */
	if(m && m->mount && m->mount->next){
		c->umh = m;
		m = nil;
	}else{
		putmhead(m);
		m = nil;
	}

	c = devtab[c->type]->open(c, t->mode);
	if(t->mode & ORCLOSE)
		c->flag |= CRCLOSE;

	qid = uqidalloc(&fs->uqids, c);
	poperror();
	freeuqid(&fs->uqids, f->qid);
	cclose(f->chan);
	f->chan = c;
	f->qid = qid;
	f->offset = 0;
	r->qid = mkuqid(c, f->qid);
	r->iounit = exiounit(fs, c);
	Exputfid(fs, f);
	return nil;
}

static char*
Excreate(Export *fs, Fcall *t, Fcall *r)
{
	Fid *f;
	volatile struct {Chan *c;} c, dc;
	Cname *oname;
	Uqid *qid;
	Mhead *m;
	char *err;

	f = Exgetfid(fs, t->fid, 1, &err);
	if(f == nil)
		return err;
	if(f->chan->flag & COPEN){
		Exputfid(fs, f);
		return Emode;
	}
	if(waserror()){
		Exputfid(fs, f);
		return up->env->errstr;
	}
	if(fs->readonly)
		error(Ereadonly);
	validname(t->name, 0);
	if(t->name[0] == '.' && (t->name[1] == '\0' || t->name[1] == '.' && t->name[2] == '\0'))
		error(Efilename);	/* underlying server should check, but stop it here */

	m = nil;
	c.c = exmount(f->chan, &m, 1);
	if(waserror()){
		cclose(c.c);
		if(m != nil)
			putmhead(m);
		nexterror();
	}
	checkwritable(c.c);
	if(m != nil){
		oname = c.c->name;
		incref(&oname->r);
		if(waserror()){
			cnameclose(oname);
			nexterror();
		}
		dc.c = createdir(c.c, m);
		if(waserror()){
			cclose(dc.c);
			nexterror();
		}
		c.c = cunique(dc.c);
		poperror();
		cnameclose(c.c->name);
		poperror();
		c.c->name = oname;
	}
	devtab[c.c->type]->create(c.c, t->name, t->mode, t->perm);
	c.c->name = addelem(c.c->name, t->name);
	if(t->mode & ORCLOSE)
		c.c->flag |= CRCLOSE;
	qid = uqidalloc(&fs->uqids, c.c);
	poperror();
	if(m != nil)
		putmhead(m);

	poperror();
	cclose(f->chan);
	f->chan = c.c;
	freeuqid(&fs->uqids, f->qid);
	f->qid = qid;
	r->qid = mkuqid(c.c, f->qid);
	r->iounit = exiounit(fs, c.c);
	Exputfid(fs, f);
	return nil;
}

/*
 * Is a count more than a read or write may ask for?  count is unsigned
 * and msize is 0 until a Tversion: msize-IOHDRSZ was then -24, which the
 * comparison made 4294967272, so no count was too big.
 */
static int
countover(Export *fs, u32int count)
{
	return fs->msize != 0 && count > (u32int)(fs->msize-IOHDRSZ);
}

static void
exdirdone(Export *fs, Fid *f)
{
	lock(&fs->fidlock);
	f->dirbusy = 0;
	unlock(&fs->fidlock);
}

static char*
Exread(Export *fs, Fcall *t, Fcall *r)
{
	Fid *f;
	Chan *c;
	Lock *cl;
	vlong off, d;
	int n, seek;
	u32int max;
	char *err;
	volatile struct {int dir;} dir;

	f = Exgetfid(fs, t->fid, 0, &err);
	if(f == nil)
		return err;

	dir.dir = 0;
	if(waserror()) {
		if(dir.dir)
			exdirdone(fs, f);
		Exputfid(fs, f);
		return up->env->errstr;
	}
	c = f->chan;
	if((c->flag & COPEN) == 0)
		error(Emode);
	if(c->mode != OREAD && c->mode != ORDWR)
		error(Eaccess);
	/*
	 * the data goes into this request's own buffer, which has room
	 * for max bytes (exslave says).  The count was held only to
	 * msize, which is 0 before a Tversion (see countover) and may
	 * have grown since the buffer was made: either way the device
	 * was given more room than there was.
	 */
	max = r->count;
	if(t->count > max || countover(fs, t->count))
		error(Ecount);
	if(t->offset < 0)
		error(Enegoff);
	if(c->qid.type & QTDIR){
		/*
		 * a directory's place is the fid's (offset, and the
		 * Chan's for a union): one read of it at a time
		 */
		lock(&fs->fidlock);
		if(f->dirbusy){
			unlock(&fs->fidlock);
			error(Edupfid);
		}
		f->dirbusy = 1;
		unlock(&fs->fidlock);
		dir.dir = 1;
	}
	if(dir.dir && t->offset != f->offset){
		if(t->offset != 0)
			error(Eseekdir);
		f->offset = 0;
		c->uri = 0;
		c->dri = 0;
	}

	for(;;){
		n = t->count;
		seek = 0;
		off = t->offset;
		if(dir.dir && f->offset != off){
			off = f->offset;
			d = t->offset - off;
			if(d <= 0)
				error(Eseekdir);
			if(d > MAXFDATA)
				d = MAXFDATA;
			n = d;
			if(n > max)
				n = max;
			seek = 1;
		}
		if(dir.dir && c->umh != nil){
			if(0)
				print("union read %d uri %d dri %d\n", seek, c->uri, c->dri);
			n = unionread(c, r->data, n);
		}
		else{
			cl = &c->l;
			lock(cl);
			c->offset = off;
			unlock(cl);
			n = devtab[c->type]->read(c, r->data, n, off);
			lock(cl);
			c->offset += n;
			unlock(cl);
		}
		f->offset = off + n;
		if(n == 0 || !seek)
			break;
	}
	r->count = n;

	poperror();
	if(dir.dir)
		exdirdone(fs, f);
	Exputfid(fs, f);
	return nil;
}

static char*
Exwrite(Export *fs, Fcall *t, Fcall *r)
{
	Fid *f;
	Chan *c;
	char *err;

	f = Exgetfid(fs, t->fid, 0, &err);
	if(f == nil)
		return err;
	if(waserror()){
		Exputfid(fs, f);
		return up->env->errstr;
	}
	if(fs->readonly)
		error(Ereadonly);
	c = f->chan;
	checkwritable(c);
	if((c->flag & COPEN) == 0)
		error(Emode);
	if(c->mode != OWRITE && c->mode != ORDWR)
		error(Eaccess);
	if(c->qid.type & QTDIR)
		error(Eisdir);
	if(countover(fs, t->count))
		error(Ecount);
	if(t->offset < 0)
		error(Enegoff);
	r->count = devtab[c->type]->write(c, t->data, t->count, t->offset);
	poperror();
	Exputfid(fs, f);
	return nil;
}

static char*
Exstat(Export *fs, Fcall *t, Fcall *r)
{
	Fid *f;
	Chan *volatile c;	/* as Exopen's: a stat the device refused kept it */
	int n;
	char *err;

	f = Exgetfid(fs, t->fid, 0, &err);
	if(f == nil)
		return err;
	c = nil;
	if(waserror()){
		if(c != nil)
			cclose(c);
		Exputfid(fs, f);
		return up->env->errstr;
	}
	c = exmount(f->chan, nil, 1);
	n = devtab[c->type]->stat(c, r->stat, r->nstat);
	if(n <= BIT16SZ)
		error(Eshortstat);
	r->nstat = n;
	poperror();
	/* TO DO: need to change qid */
	cclose(c);
	Exputfid(fs, f);
	return nil;
}

static char*
Exwstat(Export *fs, Fcall *t, Fcall *r)
{
	Fid *f;
	Chan *c;
	char *err;

	USED(r);
	f = Exgetfid(fs, t->fid, 0, &err);
	if(f == nil)
		return err;
	if(waserror()){
		Exputfid(fs, f);
		return up->env->errstr;
	}
	if(fs->readonly)
		error(Ereadonly);
	validstat(t->stat, t->nstat);	/* check name */

	c = exmount(f->chan, nil, 0);
	if(waserror()){
		cclose(c);
		nexterror();
	}
	checkwritable(c);
	devtab[c->type]->wstat(c, t->stat, t->nstat);
	poperror();

	cclose(c);
	poperror();
	Exputfid(fs, f);
	return nil;
}

static char*
Exremove(Export *fs, Fcall *t, Fcall *r)
{
	Fid *f;
	Chan *c;
	char *err;
	volatile struct {int removing;} rm;

	USED(r);
	f = Exgetfid(fs, t->fid, 1, &err);
	if(f == nil){
		/*
		 * in use by another fcall: not removed, but a remove
		 * clunks its fid whatever becomes of it
		 */
		if(err == Edupfid && (f = Exgetfid(fs, t->fid, 0, &err)) != nil){
			f->attached = 0;
			Exputfid(fs, f);
			return Edupfid;
		}
		return err;
	}
	if(waserror()){
		f->attached = 0;
		Exputfid(fs, f);
		return up->env->errstr;
	}
	if(fs->readonly)
		error(Ereadonly);	/* and the fid is clunked, as above */
	c = exmount(f->chan, nil, 0);
	rm.removing = 0;
	if(waserror()){
		/*
		 * only once the device's remove has been called has it
		 * clunked the Chan: refused before that (a read-only
		 * mount), the Chan is still the device's to close.  It
		 * was given to device 0 either way, and may be the fid's.
		 */
		if(rm.removing)
			c->type = 0;	/* see below */
		cclose(c);
		nexterror();
	}
	checkwritable(c);
	rm.removing = 1;
	devtab[c->type]->remove(c);
	poperror();
	poperror();

	/*
	 * chan is already clunked by remove.
	 * however, we need to recover the chan,
	 * and follow sysremove's lead in making it point to root.
	 */
	c->type = 0;
	cclose(c);

	f->attached = 0;
	Exputfid(fs, f);
	return nil;
}
