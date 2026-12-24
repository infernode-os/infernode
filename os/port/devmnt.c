/*
 * IMPORTED from upstream Inferno (inferno-os/inferno-os), os/port/devmnt.c.
 * The NOTICE at that tree's root states "The bulk of the tree is
 * covered by the permissive MIT licence"; this tree's LICENSE already
 * credits Vita Nuova's revisions.
 *
 * #M -- the mount driver: the 9P CLIENT.
 *
 * Everything this kernel reaches through a mount goes through here.
 * Without it sys->mount() cannot work at all, which in an Inferno
 * kernel is close to saying that nothing composed of separate parts
 * can work: a service written as a program is reachable only if the
 * kernel can mount it.
 *
 * It arrived late in this port for the same reason #| did -- nothing
 * had needed it yet -- and it announced itself the same way, as
 * "panic: devno M 0x4d" the first time a Dis program tried to publish
 * a file interface. That is the twin recorded under "Smaller things
 * still open" in os/bcm2837/README.md, and the trigger was the USB
 * Ethernet driver: the driver-placement decision puts class drivers
 * outside the kernel, and a driver outside the kernel is reached by
 * mounting it.
 *
 * Dialect: one anonymous "Lock;" in Mntalloc became "Lock l;", and 38
 * container-passing call sites -- lock(c) for lock(&c->l), incref(m->c)
 * for incref(&m->c->r) and so on -- were made explicit, which is the
 * convention the rest of os/port already follows here. See the
 * decision recorded in os/bcm2837/README.md for why this is done by
 * hand rather than with -fplan9-extensions.
 */
#include	"u.h"
#include	"../port/lib.h"
#include	"mem.h"
#include	"dat.h"
#include	"fns.h"
#include	"../port/error.h"

/*
 * References are managed as follows:
 * The channel to the server - a network connection or pipe - has one
 * reference for every Chan open on the server.  The server channel has
 * c->mux set to the Mnt used for muxing control to that server.  Mnts
 * have no reference count; they go away when c goes away.
 * Each channel derived from the mount point has mchan set to c,
 * and increfs/decrefs mchan to manage references on the server
 * connection.
 */

/*
 * The largest 9P message a mount offers in Tversion; the server
 * answers with what it takes, and the smaller is used.  64K in all,
 * not IOHDRSZ+64K: exportfs before 2026-11 gave a Tstat the rest of
 * the message as its room, msize-9, in Fcall's 16-bit nstat, and
 * anything above 65544 wrapped (msize 65560 left 15 bytes, and every
 * stat through it was "stat buffer too small").  Every server already
 * running is one of those.  INFR-214 put a 64K bump's failure on
 * devssl; it was this, on plain mounts as on encrypted ones.
 */
#define MAXRPC (64*1024)

/*
 * The largest a mount over devssl (#D: mount -k, -C, listen's
 * connections) offers.  devssl before 2026-11 sent a write longer than
 * its record limit, (1<<15) less the digest and one, as pieces locked
 * one at a time, and two replies written at once interleaved; every
 * server already running has it.  Below the limit for any digest, a
 * reply is one write and cannot be split.
 */
#define SSLMAXRPC (32*1024 - 256)

struct Mntrpc
{
	Chan*	c;		/* Channel for whom we are working */
	Mntrpc*	list;		/* Free/pending list */
	Fcall	request;	/* Outgoing file system protocol message */
	Fcall 	reply;		/* Incoming reply */
	Mnt*	m;		/* Mount device during rpc */
	Rendez	r;		/* Place to hang out */
	uchar*	rpc;		/* I/O Data buffer */
	uint		rpclen;	/* len of buffer */
	Block	*b;		/* reply blocks */
	char	done;		/* Rpc completed */
	char	orphan;		/* abandoned by a killed caller: 1, that caller still holds it; 2, whoever takes its reply frees it (mntorphan) */
	uvlong	stime;		/* start time for mnt statistics */
	ulong	reqlen;		/* request length for mnt statistics */
	ulong	replen;		/* reply length for mnt statistics */
	Mntrpc*	flushed;	/* message this one flushes */
};

enum
{
	Version9Plen = sizeof(VERSION9P)-1,
	Min9pmsg = BIT32SZ+BIT8SZ+BIT16SZ,
	TAGSHIFT = 5,			/* ulong has to be 32 bits */
	TAGMASK = (1<<TAGSHIFT)-1,
	NMASK = (64*1024)>>TAGSHIFT,
};

struct Mntalloc
{
	Lock	l;
	Mnt*	list;		/* Mount devices in use */
	Mnt*	mntfree;	/* Free list */
	Mntrpc*	rpcfree;
	int	nrpcfree;
	int	nrpcused;
	ulong	id;
	u32int	tagmask[NMASK];	/* 32 tags a word, whatever a ulong is */
}mntalloc;

static char Enofit[] = "request does not fit the server's message size";
static ulong nunexpected;	/* replies to no call; a count for the console's sake, not exact */

void	mattach(Mnt*, Chan*, char*);
Mnt*	mntchk(Chan*);
void	mntdirfix(uchar*, Chan*);
Mntrpc*	mntflushalloc(Mntrpc*, ulong);
void	mntflushfree(Mnt*, Mntrpc*);
void	mntfree(Mntrpc*);
void	mntgate(Mnt*);
void	mntpntfree(Mnt*);
void	mntqrm(Mnt*, Mntrpc*);
Mntrpc*	mntralloc(Chan*, ulong);
long	mntrdwr(int, Chan*, void*, long, vlong);
int	mntrpcread(Mnt*, Mntrpc*);
void	mountio(Mnt*, Mntrpc*);
void	mountmux(Mnt*, Mntrpc*);
void	mountrpc(Mnt*, Mntrpc*);
int	rpcattn(void*);
Chan*	mntchan(void);
static int	versionrequested(char*);
static int	versioncompatible(char*, char*);
static int	versionexact(char*, char*);

char	Esbadstat[] = "invalid directory entry received from server";
char Enoversion[] = "version not established for mount channel";


static int
versionrequested(char *v)
{
	int i;

	for(i=0; i<Version9Plen; i++)
		if(v[i] == '\0' || v[i] != VERSION9P[i])
			return 0;
	return v[Version9Plen] == '\0' || v[Version9Plen] == '.';
}

static int
versionexact(char *a, char *b)
{
	for(;; a++, b++){
		if(*a != *b)
			return 0;
		if(*a == '\0')
			return 1;
	}
}

static int
versioncompatible(char *req, char *got)
{
	if(versionexact(req, got))
		return 1;
	return versionexact(got, VERSION9P) && versionrequested(req) && req[Version9Plen] == '.';
}

/*
 * Debug key 'n': each mount, and the calls on it with no answer yet.
 * A call holds a buffer of the mount's message size, and one given up
 * on (an orphan) holds it until its reply comes or the mount goes: a
 * mount that outlives its server shows here with its orphans growing.
 */
static void
mntdump(void)
{
	Mnt *m;
	Mntrpc *q;
	int n, o, h, t, i;
	int ty[Tmax];

	print("mount rpcs: %d used %d free\n", mntalloc.nrpcused, mntalloc.nrpcfree);
	lock(&mntalloc.l);
	for(m = mntalloc.list; m != nil; m = m->list){
		n = o = h = t = 0;
		memset(ty, 0, sizeof ty);
		lock(&m->l);
		for(q = m->queue; q != nil; q = q->list){
			n++;
			if(q->request.type < Tmax)
				ty[q->request.type]++;
			if(q->orphan)
				o++;
			else
				t = q->request.type;
		}
		for(q = m->held; q != nil; q = q->list)
			h++;
		unlock(&m->l);
		print("mount %lud: %d calls (%d orphans, %d held; type %d) msize %d deaf %d reader %lud ref %ld %s\n",
			m->id, n, o, h, t, m->msize, m->deaf, m->rip? m->rip->pid: 0,
			m->c? m->c->r.ref: 0, m->c? channame(m->c): "");
		for(i = 0; i < Tmax; i++)
			if(ty[i] != 0)
				print("	%d of type %d\n", ty[i], i);
	}
	unlock(&mntalloc.l);
}

static void
mntreset(void)
{
	mntalloc.id = 1;
	mntalloc.tagmask[0] = 1;			/* don't allow 0 as a tag */
	mntalloc.tagmask[NMASK-1] = 0x80000000UL;	/* don't allow NOTAG */
	fmtinstall('F', fcallfmt);
/*	fmtinstall('D', dirfmt); */
/*	fmtinstall('M', dirmodefmt);  */

	cinit();
	debugkey('n', "mounts", mntdump, 0);
}

/*
 * Version is not multiplexed: message sent only once per connection.
 */
long
mntversion(Chan *c, char *version, int msize, int returnlen)
{
	Fcall f;
	uchar *msg;
	Mnt *m;
	Queue *q;
	char *v;
	long k, l;
	uvlong oo;
	char buf[128];

	qlock(&c->umqlock);	/* make sure no one else does this until we've established ourselves */
	if(waserror()){
		qunlock(&c->umqlock);
		nexterror();
	}

	/* defaults */
	if(msize == 0)
		msize = MAXRPC;
	if(msize > c->iounit && c->iounit != 0)
		msize = c->iounit;
	if(devtab[c->type]->dc == 'D' && msize > SSLMAXRPC)
		msize = SSLMAXRPC;
	v = version;
	if(v == nil || v[0] == '\0')
		v = VERSION9P;

	/* validity */
	if(msize < 0)
		error("bad iounit in version call");
	if(!versionrequested(v))
		error("bad 9P version specification");

	m = c->mux;

	if(m != nil){
		qunlock(&c->umqlock);
		poperror();

		strecpy(buf, buf+sizeof buf, m->version);
		k = strlen(buf);
		if(!versioncompatible(v, buf)){
			snprint(buf, sizeof buf, "incompatible 9P versions %s %s", m->version, v);
			error(buf);
		}
		if(returnlen > 0){
			if(returnlen < k)
				error(Eshort);
			memmove(version, buf, k);
		}
		return k;
	}

	f.type = Tversion;
	f.tag = NOTAG;
	f.msize = msize;
	f.version = v;
	msg = malloc(MAXRPC);
	if(msg == nil)
		exhausted("version memory");
	if(waserror()){
		free(msg);
		nexterror();
	}
	k = convS2M(&f, msg, MAXRPC);
	if(k == 0)
		error("bad fversion conversion on send");

	lock(&c->l);
	oo = c->offset;
	c->offset += k;
	unlock(&c->l);

	l = devtab[c->type]->write(c, msg, k, oo);

	if(l < k){
		lock(&c->l);
		c->offset -= k - l;
		unlock(&c->l);
		error("short write in fversion");
	}

	/* message sent; receive and decode reply */
	k = devtab[c->type]->read(c, msg, MAXRPC, c->offset);
	if(k <= 0)
		error("EOF receiving fversion reply");

	lock(&c->l);
	c->offset += k;
	unlock(&c->l);

	l = convM2S(msg, k, &f);
	if(l != k)
		error("bad fversion conversion on reply");
	if(f.type != Rversion){
		if(f.type == Rerror)
			error(f.ename);
		error("unexpected reply type in fversion");
	}
	if(f.msize > msize)
		error("server tries to increase msize in fversion");
	if(f.msize<256 || f.msize>1024*1024)
		error("nonsense value of msize in fversion");
	if(!versioncompatible(v, f.version))
		error("bad 9P version returned from server");

	/*
	 * now build Mnt associated with this connection; its queue first,
	 * outside the lock: qopen gives nil when malloc refuses it, and a
	 * Mnt with none faulted at its first reply (mntrpcread's qlen)
	 */
	q = qopen(10*MAXRPC, 0, nil, nil);
	if(q == nil)
		exhausted("mount queue");
	lock(&mntalloc.l);
	m = mntalloc.mntfree;
	if(m != 0) {
		mntalloc.mntfree = m->list;
		m->deaf = 0;
	} else {
		m = malloc(sizeof(Mnt));
		if(m == 0) {
			unlock(&mntalloc.l);
			qfree(q);
			exhausted("mount devices");
		}
	}
	m->list = mntalloc.list;
	mntalloc.list = m;
	m->version = nil;
	kstrdup(&m->version, f.version);
	m->id = mntalloc.id++;
	m->q = q;
	m->msize = f.msize;
	unlock(&mntalloc.l);

	poperror();	/* msg */
	free(msg);

	lock(&m->l);
	m->queue = 0;
	m->rip = 0;

	c->flag |= CMSG;
	c->mux = m;
	m->c = c;
	unlock(&m->l);

	poperror();	/* c */
	qunlock(&c->umqlock);

	/* m's copy: f.version points into msg, freed above */
	k = strlen(m->version);	/* Flawfinder: ignore — kstrdup'd, so NUL-terminated */
	if(returnlen > 0){
		if(returnlen < k)
			error(Eshort);
		memmove(version, m->version, k);
	}

	return k;
}

Chan*
mntauth(Chan *c, char *spec)
{
	Mnt *m;
	Mntrpc *r;

	m = c->mux;

	if(m == nil){
		mntversion(c, VERSION9P, MAXRPC, 0);
		m = c->mux;
		if(m == nil)
			error(Enoversion);
	}

	c = mntchan();
	if(waserror()) {
		/* Close must not be called since it will
		 * call mnt recursively
		 */
		chanfree(c);
		nexterror();
	}

	r = mntralloc(0, m->msize);

	if(waserror()) {
		mntfree(r);
		nexterror();
	}

	r->request.type = Tauth;
	r->request.afid = c->fid;
	r->request.uname = up->env->user;
	r->request.aname = spec;
	mountrpc(m, r);

	c->qid = r->reply.aqid;
	c->mchan = m->c;
	incref(&m->c->r);
	c->mqid = c->qid;
	c->mode = ORDWR;

	poperror();	/* r */
	mntfree(r);

	poperror();	/* c */

	return c;

}

static Chan*
mntattach(char *muxattach)
{
	Mnt *m;
	Chan *c;
	Mntrpc *r;
	struct bogus{
		Chan	*chan;
		Chan	*authchan;
		char	*spec;
		int	flags;
	}bogus;

	bogus = *((struct bogus *)muxattach);
	c = bogus.chan;
	if(bogus.authchan != nil && bogus.authchan->mchan != c)
		error(Ebadusefd);

	m = c->mux;

	if(m == nil){
		mntversion(c, nil, 0, 0);
		m = c->mux;
		if(m == nil)
			error(Enoversion);
	}

	c = mntchan();
	if(waserror()) {
		/* Close must not be called since it will
		 * call mnt recursively
		 */
		chanfree(c);
		nexterror();
	}

	r = mntralloc(0, m->msize);

	if(waserror()) {
		mntfree(r);
		nexterror();
	}

	r->request.type = Tattach;
	r->request.fid = c->fid;
	if(bogus.authchan == nil)
		r->request.afid = NOFID;
	else
		r->request.afid = bogus.authchan->fid;
	r->request.uname = up->env->user;
	r->request.aname = bogus.spec;
	mountrpc(m, r);

	c->qid = r->reply.qid;
	c->mchan = m->c;
	incref(&m->c->r);
	c->mqid = c->qid;

	poperror();	/* r */
	mntfree(r);

	poperror();	/* c */

	if(bogus.flags&MCACHE)
		c->flag |= CCACHE;
	return c;
}

Chan*
mntchan(void)
{
	Chan *c;

	c = devattach('M', 0);
	lock(&mntalloc.l);
	c->dev = mntalloc.id++;
	unlock(&mntalloc.l);

	if(c->mchan)
		panic("mntchan non-zero %p", c->mchan);
	return c;
}

static Walkqid*
mntwalk(Chan *c, Chan *nc, char **name, int nname)
{
	int i;
	/*
	 * volatile for the same reason as devwalk's alloc (os/port/dev.c):
	 * set after waserror(), read in its handler, and clang -O2 folded
	 * the pre-setlabel 0 into the handler and dropped the cclose. Here
	 * the miss is an Rerror from the server, so every failed lookup
	 * under a 9P mount -- memfs on /tmp, dossrv, /mnt/ui -- leaked the
	 * cloned Chan.
	 */
	volatile int alloc;
	Mnt *m;
	Mntrpc *r;
	Walkqid *wq;

	if(nc != nil)
		print("mntwalk: nc != nil\n");
	if(nname > MAXWELEM)
		error("devmnt: too many name elements");
	alloc = 0;
	wq = smalloc(sizeof(Walkqid)+(nname > 0 ? nname-1 : 0)*sizeof(Qid));
	if(waserror()){
		if(alloc && wq->clone!=nil)
			cclose(wq->clone);
		free(wq);
		return nil;
	}

	alloc = 0;
	m = mntchk(c);
	r = mntralloc(c, m->msize);
	if(nc == nil){
		nc = devclone(c);
		/*
		 * Until the other side accepts this fid, we can't mntclose it.
		 * Therefore set type to 0 for now; rootclose is known to be safe.
		 */
		nc->type = 0;
		alloc = 1;
	}
	wq->clone = nc;

	if(waserror()) {
		/* not answered (flushed, given up on): the server may have made newfid */
		if(alloc)
			chanfidretire(nc);
		mntfree(r);
		nexterror();
	}
	r->request.type = Twalk;
	r->request.fid = c->fid;
	r->request.newfid = nc->fid;
	r->request.nwname = nname;
	if(nname > 0)
		memmove(r->request.wname, name, nname*sizeof(char*));

	mountrpc(m, r);

	if(r->reply.nwqid > nname)
		error("too many QIDs returned by walk");
	if(r->reply.nwqid < nname){
		if(alloc)
			cclose(nc);
		wq->clone = nil;
		if(r->reply.nwqid == 0){
			free(wq);
			wq = nil;
			goto Return;
		}
	}

	/* move new fid onto mnt device and update its qid */
	if(wq->clone != nil){
		if(wq->clone != c){
			wq->clone->type = c->type;
			wq->clone->mchan = c->mchan;
			incref(&c->mchan->r);
		}
		if(r->reply.nwqid > 0)
			wq->clone->qid = r->reply.wqid[r->reply.nwqid-1];
	}
	wq->nqid = r->reply.nwqid;
	for(i=0; i<wq->nqid; i++)
		wq->qid[i] = r->reply.wqid[i];

    Return:
	poperror();
	mntfree(r);
	poperror();
	return wq;
}

static int
mntstat(Chan *c, uchar *dp, int n)
{
	Mnt *m;
	Mntrpc *r;

	if(n < BIT16SZ)
		error(Eshortstat);
	m = mntchk(c);
	r = mntralloc(c, m->msize);
	if(waserror()) {
		mntfree(r);
		nexterror();
	}
	r->request.type = Tstat;
	r->request.fid = c->fid;
	mountrpc(m, r);

	if(r->reply.nstat > n){
		/* doesn't fit; just patch the count and return */
		PBIT16((uchar*)dp, r->reply.nstat);
		n = BIT16SZ;
	}else{
		n = r->reply.nstat;
		memmove(dp, r->reply.stat, n);
		validstat(dp, n);
		mntdirfix(dp, c);
	}
	poperror();
	mntfree(r);
	return n;
}

static Chan*
mntopencreate(int type, Chan *c, char *name, int omode, ulong perm)
{
	Mnt *m;
	Mntrpc *r;

	m = mntchk(c);
	r = mntralloc(c, m->msize);
	if(waserror()) {
		mntfree(r);
		nexterror();
	}
	r->request.type = type;
	r->request.fid = c->fid;
	r->request.mode = omode;
	if(type == Tcreate){
		r->request.perm = perm;
		r->request.name = name;
	}
	mountrpc(m, r);

	c->qid = r->reply.qid;
	c->offset = 0;
	c->mode = openmode(omode);
	c->iounit = r->reply.iounit;
	if(c->iounit == 0 || c->iounit > m->msize-IOHDRSZ)
		c->iounit = m->msize-IOHDRSZ;
	c->flag |= COPEN;
	poperror();
	mntfree(r);

	if(c->flag & CCACHE)
		copen(c);

	return c;
}

static Chan*
mntopen(Chan *c, int omode)
{
	return mntopencreate(Topen, c, nil, omode, 0);
}

static void
mntcreate(Chan *c, char *name, int omode, ulong perm)
{
	mntopencreate(Tcreate, c, name, omode, perm);
}

static void
mntclunk(Chan *c, int t)
{
	Mnt *m;
	Mntrpc *r;

	m = mntchk(c);
	r = mntralloc(c, m->msize);
	if(waserror()){
		/*
		 *  not answered: given up on (orphaned) or flushed, and a
		 *  flushed clunk that the server never answered was never
		 *  done.  The server may still hold the fid.
		 */
		chanfidretire(c);
		mntfree(r);
		nexterror();
	}

	r->request.type = t;
	r->request.fid = c->fid;
	mountrpc(m, r);
	mntfree(r);
	poperror();
}

void
muxclose(Mnt *m)
{
	Mntrpc *q, *r;

	/*
	 * The queue is taken from the mount before any of it is freed, and
	 * each call forgets the mount: mntfree looks along r->m's queue for
	 * a flush naming its tag, and walked the calls freed before it here
	 * (a use after free, sysfuzz -d under AddressSanitizer on Windows;
	 * a nil fault holding m->l without it), and a call its caller still
	 * holds had r->m left naming this Mnt, which mntpntfree frees below.
	 */
	q = m->queue;
	m->queue = nil;
	for(; q; q = r) {
		r = q->list;
		q->m = nil;
		if(q->orphan == 1){
			/* abandoned, its caller still holding it: that caller frees it */
			q->orphan = 0;
			q->done = 1;
			continue;
		}
		q->orphan = 0;
		mntfree(q);
	}
	for(q = m->held; q != nil; q = r){
		r = q->list;
		q->m = nil;
		mntfree(q);
	}
	m->held = nil;
	m->id = 0;
	free(m->version);
	m->version = nil;
	mntpntfree(m);
}

void
mntpntfree(Mnt *m)
{
	Mnt *f, **l;
	Queue *q;

	lock(&mntalloc.l);
	l = &mntalloc.list;
	for(f = *l; f; f = f->list) {
		if(f == m) {
			*l = m->list;
			break;
		}
		l = &f->list;
	}
	m->list = mntalloc.mntfree;
	mntalloc.mntfree = m;
	q = m->q;
	unlock(&mntalloc.l);

	qfree(q);
}

static void
mntclose(Chan *c)
{
	mntclunk(c, Tclunk);
}

static void
mntremove(Chan *c)
{
	mntclunk(c, Tremove);
}

static int
mntwstat(Chan *c, uchar *dp, int n)
{
	Mnt *m;
	Mntrpc *r;

	m = mntchk(c);
	/*
	 * A Twstat says its stat's length in 16 bits, and the stat's own
	 * size does not count itself: an entry of 65536 or 65537 bytes
	 * (size 65534 or 65535) has no Twstat.  Fcall's nstat is a ushort,
	 * so it went as 0 or 1 bytes of a stat, small enough to pass the
	 * message size, and a server that took it was said to have made
	 * the change asked for.
	 */
	if(n < 0 || n > 0xFFFF)
		error("stat too long for a 9P message");
	r = mntralloc(c, m->msize);
	if(waserror()) {
		mntfree(r);
		nexterror();
	}
	r->request.type = Twstat;
	r->request.fid = c->fid;
	r->request.nstat = n;
	r->request.stat = dp;
	mountrpc(m, r);
	poperror();
	mntfree(r);
	return n;
}

static long
mntread(Chan *c, void *buf, long n, vlong off)
{
	uchar *p, *e;
	int dirlen;

	p = buf;
	n = mntrdwr(Tread, c, buf, n, off);
	if(c->qid.type & QTDIR) {
		for(e = &p[n]; p+BIT16SZ < e; p += dirlen){
			dirlen = BIT16SZ+GBIT16(p);
			if(p+dirlen > e)
				break;
			validstat(p, dirlen);
			mntdirfix(p, c);
		}
		if(p != e)
			error(Esbadstat);
	}
	return n;
}

static long
mntwrite(Chan *c, void *buf, long n, vlong off)
{
	return mntrdwr(Twrite, c, buf, n, off);
}

long
mntrdwr(int type, Chan *c, void *buf, long n, vlong off)
{
	Mnt *m;
 	Mntrpc *r;
	char *uba;
	int cache;
	ulong cnt, nr, nreq;

	m = mntchk(c);
	uba = buf;
	cnt = 0;
	cache = c->flag & CCACHE;
	if(c->qid.type & QTDIR)
		cache = 0;
	for(;;) {
		if(cache && type == Tread) {
			nr = cread(c, (uchar*)uba, n, off);
			if(nr > 0) {
				nreq = nr;
				goto Next;
			}
		}

		r = mntralloc(c, m->msize);
		if(waserror()) {
			mntfree(r);
			nexterror();
		}
		r->request.type = type;
		r->request.fid = c->fid;
		r->request.offset = off;
		r->request.data = uba;
		nr = n;
		if(nr > m->msize-IOHDRSZ)
			nr = m->msize-IOHDRSZ;
		r->request.count = nr;
		mountrpc(m, r);
		nreq = r->request.count;
		nr = r->reply.count;
		if(nr > nreq)
			nr = nreq;

		if(cache) {
			/*
			 * Do not update the cache from uba: another process can
			 * change that user buffer before it is copied into cache.
			 */
			if(type == Tread) {
				ulong nc, nn;
				Block *b;

				nc = 0;
				for(b = r->b; b != nil; b = b->next) {
					nn = BLEN(b);
					if(nc+nn > nr)
						nn = nr - nc;
					cupdate(c, b->rp, nn, off + nc);
					nc += nn;
					if(nc >= nr)
						break;
				}
			} else {
				if(convM2S(r->rpc, r->rpclen, &r->request) == 0)
					panic("convM2S");
				cwrite(c, (uchar*)r->request.data, nr, off);
			}
		}

		if(type == Tread)
			r->b = bl2mem((uchar*)uba, r->b, nr);

		mntfree(r);
		poperror();

	Next:
		off += nr;
		uba += nr;
		cnt += nr;
		n -= nr;
		if(nr != nreq || n == 0 || up->killed)
			break;
	}
	return cnt;
}

void
mountrpc(Mnt *m, Mntrpc *r)
{
	char *sn, *cn;
	int t;

	r->reply.tag = 0;
	r->reply.type = Tmax;	/* can't ever be a valid message type */

	mountio(m, r);

	t = r->reply.type;
	switch(t) {
	case Rerror:
		error(r->reply.ename);
	case Rflush:
		error(Eintr);
	default:
		if(t == r->request.type+1)
			break;
		sn = "?";
		if(m->c->name != nil)
			sn = m->c->name->s;
		cn = "?";
		if(r->c != nil && r->c->name != nil)
			cn = r->c->name->s;
		print("mnt: proc %s %lud: mismatch from %s %s rep 0x%lux tag %d fid %d T%d R%d rp %d\n",
			up->text, up->pid, sn, cn,
			r, r->request.tag, r->request.fid, r->request.type,
			r->reply.type, r->reply.tag);
		error(Emountrpc);
	}
}

/*
 * A killed Prog's clunks, and its killer's for it (killprog), are waited
 * for a while and no longer: a kill is synchronous, so a server that
 * answers has clunked by the time the kill returns (a killed listener's
 * announcement gone), and one that never answers does not hold the
 * killer or the dying Prog for good. mntwatchproc interrupts a wait
 * that has gone on past its time; mountio then leaves the call orphaned
 * (mntorphan) and goes.
 */
/*
 * How long a dying Prog's call is waited for: a killed one's, and the
 * flush of one killed in a call, Mntwaitms; one exiting of itself
 * (up->killing 2), whose next command may depend on what the server
 * does at the clunk, a ctl file's action, Mntexitms.
 */
enum { Mntwaitms = 1000, Mntexitms = 5000 };

typedef struct Mwatch Mwatch;
struct Mwatch
{
	Proc*	p;
	ulong	deadline;
	int	fired;
	Mwatch*	next;
};

static struct
{
	Lock	l;
	Mwatch*	list;
	int	started;
} mwatch;

static void
mntwatchproc(void *a)
{
	Mwatch *w;
	ulong now;

	USED(a);
	for(;;){
		tsleep(&up->sleep, return0, nil, 100);
		now = TK2MS(MACHP(0)->ticks);
		lock(&mwatch.l);
		for(w = mwatch.list; w != nil; w = w->next)
			if(!w->fired && (long)(now - w->deadline) >= 0){
				w->fired = 1;
				swiproc(w->p, 0);
			}
		unlock(&mwatch.l);
	}
}

static void
mntwatch(Mwatch *w)
{
	int start;

	w->p = up;
	w->deadline = TK2MS(MACHP(0)->ticks) + (up->killing == 2 ? Mntexitms : Mntwaitms);
	w->fired = 0;
	lock(&mwatch.l);
	w->next = mwatch.list;
	mwatch.list = w;
	start = !mwatch.started;
	mwatch.started = 1;
	unlock(&mwatch.l);
	if(start)
		kproc("mntwatch", mntwatchproc, nil, 0);
}

/* off the list; a watch that fired leaves no interrupt behind for a later sleep */
static void
mntunwatch(Mwatch *w)
{
	Mwatch **l;

	lock(&mwatch.l);
	for(l = &mwatch.list; *l != nil; l = &(*l)->next)
		if(*l == w){
			*l = w->next;
			break;
		}
	unlock(&mwatch.l);
	if(w->fired)
		notkilled();
}

/*
 * A call abandoned by a killed caller (mountio). Each Mntrpc of its
 * chain -- the request and the flushes sent for it -- stays on the
 * queue holding its tag until its own reply comes, so the tag is not
 * used again while the server may still answer it; whoever reads that
 * reply frees it (mntorphanreply). The request is its caller's to free
 * as well (orphan 1: mntfree then leaves it to its reply), the flushes
 * nobody's (orphan 2). Flushes already answered are freed now. The
 * chain is not walked again: each orphan stands alone.
 */
static void
mntorphan(Mnt *m, Mntrpc *r)
{
	Mntrpc *f, *nf, *fl;

	fl = nil;
	lock(&m->l);
	for(f = r; f != nil; f = nf){
		nf = f->flushed;
		f->flushed = nil;
		if(f->done){
			if(f->request.type == Tflush){	/* mountio's own: freed now */
				f->list = fl;
				fl = f;
			}
			continue;
		}
		/*
		 * The buffer is for the request, which has been sent or never
		 * will be; the reply comes in Blocks.  Kept, it was a message's
		 * size (64K) held for as long as the server took to answer:
		 * a few thousand readers killed in their calls were the whole
		 * of a board's kernel pool, and loads, reads and pictures were
		 * refused at random after (tools/page-fuzz-native).
		 */
		free(f->rpc);
		f->rpc = nil;
		f->rpclen = 0;
		f->orphan = f->request.type == Tflush? 2: 1;
	}
	unlock(&m->l);
	for(; fl != nil; fl = nf){
		nf = fl->list;
		mntfree(fl);
	}
}

/*
 * The reply to an orphan, called by mountmux holding m->l with q taken
 * off the queue: q is done. An answered flush means what it flushed will
 * not be answered: that request, found by its tag among the orphans
 * still queued, is done too.
 */
static void
mntorphanreply(Mnt *m, Mntrpc *q)
{
	Mntrpc **l, *g, *fl;

	fl = nil;
	if(q->request.type == Tflush){
		for(l = &m->queue; (g = *l) != nil; l = &g->list)
			if(g->orphan && g->request.tag == q->request.oldtag){
				*l = g->list;
				g->done = 1;
				if(g->orphan == 2){
					g->orphan = 0;
					g->list = fl;
					fl = g;
				}else
					g->orphan = 0;	/* its caller frees it */
				break;
			}
	}
	if(q->orphan == 2){
		q->orphan = 0;
		q->list = fl;
		fl = q;
	}else
		q->orphan = 0;
	unlock(&m->l);
	for(; fl != nil; fl = g){
		g = fl->list;
		mntfree(fl);
	}
}

void
mountio(Mnt *m, Mntrpc *r)
{
	int n;
	Mwatch w;
	volatile int watched;
	int armed, fired;

	watched = 0;
	while(waserror()) {
		armed = watched;
		fired = 0;
		if(watched){
			fired = w.fired;
			mntunwatch(&w);
			watched = 0;
		}
		if(m->rip == up)
			mntgate(m);
		if(strcmp(up->env->errstr, Eintr) != 0){
			mntflushfree(m, r);
			nexterror();
		}
		/*
		 * Killed: flushed, as anyone's call is -- the server learns the
		 * call is over, and lets go of what it held for it (a killed
		 * listener's announcement) -- but the flush's answer waited
		 * for Mntwaitms at most. Waited for without end, as it was, a
		 * server that never answers held the killed Prog in the call
		 * for good, and with it whatever it held: fd tables holding
		 * the far ends of other servers' pipes, the same (nativefuzz,
		 * an epoch's workers serving each other). Unanswered in time,
		 * the call is left on the queue, its tag held, for its reply.
		 */
		/*
		 * One flush is enough.  A second interrupt while its watchdog is
		 * armed (including durable Prog revocation refusing the next sleep)
		 * abandons the chain immediately instead of allocating flushes until
		 * the mount RPC pool is exhausted.  The watchdog remains the fallback
		 * when no second interrupt arrives.
		 */
		if(upkilled() && (armed || fired)){
			if(fired)
				m->deaf = 1;
			mntorphan(m, r);
			nexterror();
		}
		/*
		 * The flush made before the watch is set: refused memory
		 * (exhausted, in mntralloc), the error left this function
		 * with w, on this stack, still on the watchdog's list, and
		 * the call on the queue for whoever freed it (the native
		 * chaos build: mntunwatch walking a stack long gone). The
		 * call is left on the queue for its answer, as one given
		 * up on.
		 */
		if(waserror()){
			mntorphan(m, r);
			nexterror();
		}
		r = mntflushalloc(r, m->msize);
		poperror();
		if(upkilled()){
			mntwatch(&w);
		if(m->deaf)
			w.deadline = TK2MS(MACHP(0)->ticks);	/* see Mnt.deaf, mountmux */
			watched = 1;
		}
	}

	lock(&m->l);
	r->m = m;
	r->list = m->queue;
	m->queue = r;
	unlock(&m->l);

	/*
	 * A dying Prog's clunk or remove (a close in its exit, killed or
	 * not, or in its killer's thread) is waited for Mntwaitms at most,
	 * its write to a server that has stopped reading too: then the wait
	 * is interrupted and the call orphaned above. The fid is gone
	 * whatever the server says, and a server that never answered held
	 * the dying Prog, or its killer, for good.
	 */
	if(!watched && (r->request.type == Tclunk || r->request.type == Tremove) && upkilled()){
		mntwatch(&w);
		if(m->deaf)
			w.deadline = TK2MS(MACHP(0)->ticks);	/* see Mnt.deaf, mountmux */
		watched = 1;
	}

	/* Transmit a file system rpc */
	if(m->msize == 0)
		panic("msize");
	/*
	 * convS2M gives 0 for a request that does not fit msize, which the
	 * server chose (256 at least): a walk of long names, a wstat.  The
	 * test was n < 0, never true: nothing was written, and the caller
	 * waited for the answer to a request that was never sent.
	 */
	n = convS2M(&r->request, r->rpc, m->msize);
	if(n <= 0)
		error(Enofit);
	if(devtab[m->c->type]->write(m->c, r->rpc, n, 0) != n)
		error(Emountrpc);
/*	r->stime = fastticks(nil); */
	r->reqlen = n;


	/* Gate readers onto the mount point one at a time */
	for(;;) {
		lock(&m->l);
		if(m->rip == 0)
			break;
		unlock(&m->l);
		sleep(&r->r, rpcattn, r);
		if(r->done){
			if(watched)
				mntunwatch(&w);
			poperror();
			mntflushfree(m, r);
			return;
		}
	}
	m->rip = up;
	unlock(&m->l);
	while(r->done == 0) {
		if(mntrpcread(m, r) < 0)
			error(Emountrpc);
		mountmux(m, r);
	}
	mntgate(m);
	if(watched)
		mntunwatch(&w);
	poperror();
	mntflushfree(m, r);
}

static int
doread(Mnt *m, int len)
{
	Block *b;

	while(qlen(m->q) < len){
		b = devtab[m->c->type]->bread(m->c, m->msize, 0);
		if(b == nil)
			return -1;
		if(blocklen(b) == 0){
			freeblist(b);
			return -1;
		}
		qaddlist(m->q, b);
	}
	return 0;
}

int
mntrpcread(Mnt *m, Mntrpc *r)
{
	int i, t, len, hlen;
	Block *b, **l, *nb;

	if(r->b != nil){
		freeblist(r->b);
		r->b = nil;
	}
	r->reply.type = 0;
	r->reply.tag = 0;

	/* read at least length, type, and tag and pullup to a single block */
	if(doread(m, Min9pmsg) < 0)
		return -1;
	nb = pullupqueue(m->q, Min9pmsg);

	/* read in the rest of the message, avoid ridiculous (for now) message sizes */
	len = GBIT32(nb->rp);
	if(len < Min9pmsg || len > m->msize){
		qdiscard(m->q, qlen(m->q));
		return -1;
	}
	if(doread(m, len) < 0)
		return -1;

	/* pullup the header (i.e. everything except data) */
	t = nb->rp[BIT32SZ];
	switch(t){
	case Rread:
		hlen = Min9pmsg+BIT32SZ;
		break;
	default:
		hlen = len;
		break;
	}
	if(hlen > len){
		qdiscard(m->q, qlen(m->q));
		return -1;
	}
	nb = pullupqueue(m->q, hlen);

	if(convM2S(nb->rp, len, &r->reply) <= 0){
		/* bad message, dump it */
		print("mntrpcread: convM2S failed\n");
		qdiscard(m->q, len);
		return -1;
	}

	/* hang the data off of the fcall struct */
	l = &r->b;
	*l = nil;
	do {
		b = qremove(m->q);
		if(hlen > 0){
			b->rp += hlen;
			len -= hlen;
			hlen = 0;
		}
		i = BLEN(b);
		if(i <= len){
			len -= i;
			*l = b;
			l = &(b->next);
		} else {
			/* split block and put unused bit back */
			nb = allocb(i-len);
			memmove(nb->wp, b->rp+len, i-len);
			b->wp = b->rp+len;
			nb->wp += i-len;
			qputback(m->q, nb);
			*l = b;
			return 0;
		}
	}while(len > 0);

	return 0;
}

void
mntgate(Mnt *m)
{
	Mntrpc *q;

	lock(&m->l);
	m->rip = 0;
	for(q = m->queue; q; q = q->list) {
		if(q->done == 0)
		if(wakeup(&q->r))
			break;
	}
	unlock(&m->l);
}

/* the held calls whose tag the flush now answered named; m->l held */
static Mntrpc*
mntunhold(Mnt *m, int tag)
{
	Mntrpc **l, *x, *hl;

	hl = nil;
	for(l = &m->held; (x = *l) != nil;)
		if(x->request.tag == tag){
			*l = x->list;
			x->m = nil;	/* nothing left to wait for */
			x->list = hl;
			hl = x;
		}else
			l = &x->list;
	return hl;
}

static void
mntfreelist(Mntrpc *hl)
{
	Mntrpc *x;

	for(; hl != nil; hl = x){
		x = hl->list;
		mntfree(hl);
	}
}

void
mountmux(Mnt *m, Mntrpc *r)
{
	Mntrpc **l, *q, *hl;
	ulong n;

	/*
	 * The server has answered something: it is listening.  One that
	 * left a dying Prog's clunk unanswered for its whole wait is taken
	 * to be gone, and the clunks after it are sent and not waited for
	 * (a killed program with a dozen files open on a server killed
	 * with it waited a second for each, its killer holding the
	 * collector's lock throughout: a web page's script engine and its
	 * file servers, at every page left), until it answers again.
	 */
	m->deaf = 0;
	lock(&m->l);
	l = &m->queue;
	for(q = *l; q; q = q->list) {
		/* look for a reply to a message */
		if(q->request.tag == r->reply.tag) {
			*l = q->list;
			if(q != r) {
				/*
				 * Completed someone else.
				 * Trade pointers to receive buffer.
				 */
				q->reply = r->reply;
				q->b = r->b;
				r->b = nil;
			}
			/*
			 * Publish the completed reply only after every field above is
			 * stable.  mntflushfree takes m->l before observing done, so
			 * it cannot recycle q while this path is still waking its owner.
			 */
			q->done = 1;
			hl = nil;
			if(q->request.type == Tflush)
				hl = mntunhold(m, q->request.oldtag);
			if(q->orphan){
				mntorphanreply(m, q);	/* unlocks m->l */
				mntfreelist(hl);
				return;
			}
			if(q != r)
				wakeup(&q->r);
			unlock(&m->l);
			mntfreelist(hl);
			return;
		}
		l = &q->list;
	}
	unlock(&m->l);
	/*
	 * the first few, then one in a thousand: a server sends these as
	 * fast as it likes, and each was a line on the console.
	 * An Rerror's string lies in the reply's Block: it is printed
	 * before the Block is freed (after, it was whatever message
	 * had the Block next).
	 */
	n = ++nunexpected;
	if(n <= 8 || n%1000 == 0){
		if(r->reply.type == Rerror)
			print("unexpected reply tag %ud; type %d (error %q)\n", r->reply.tag, r->reply.type, r->reply.ename);
		else
			print("unexpected reply tag %ud; type %d\n", r->reply.tag, r->reply.type);
		if(n == 8)
			print("unexpected reply tags: one in a thousand reported from here\n");
	}
	if(r->b != nil){
		freeblist(r->b);
		r->b = nil;
	}
}

/*
 * Create a new flush request and chain the previous
 * requests from it
 */
Mntrpc*
mntflushalloc(Mntrpc *r, ulong iounit)
{
	Mntrpc *fr;

	fr = mntralloc(0, iounit);

	fr->request.type = Tflush;
	if(r->request.type == Tflush)
		fr->request.oldtag = r->request.oldtag;
	else
		fr->request.oldtag = r->request.tag;
	fr->flushed = r;

	return fr;
}

/*
 *  Free a chain of flushes.  Remove each unanswered
 *  flush and the original message from the unanswered
 *  request queue.  Mark the original message as done
 *  and if it hasn't been answered set the reply to to
 *  Rflush.
 */
void
mntflushfree(Mnt *m, Mntrpc *r)
{
	Mntrpc *fr, **l, *f;

	while(r){
		fr = r->flushed;
		lock(&m->l);
		if(!r->done){
			r->reply.type = Rflush;
			r->done = 1;
			l = &m->queue;
			for(f = *l; f; f = f->list) {
				if(f == r) {
					*l = r->list;
					break;
				}
				l = &f->list;
			}
		}
		unlock(&m->l);
		if(fr)
			mntfree(r);
		r = fr;
	}
}

static int
alloctag(void)
{
	int i, j;
	u32int v;

	for(i = 0; i < NMASK; i++){
		v = mntalloc.tagmask[i];
		if(v == ~(u32int)0)
			continue;
		for(j = 0; j < 1<<TAGSHIFT; j++)
			if((v & ((u32int)1<<j)) == 0){
				mntalloc.tagmask[i] |= (u32int)1<<j;
				return (i<<TAGSHIFT) + j;
			}
	}
	/* panic("no devmnt tags left"); */
	return NOTAG;
}

static void
freetag(int t)
{
	mntalloc.tagmask[t>>TAGSHIFT] &= ~((u32int)1<<(t&TAGMASK));
}

Mntrpc*
mntralloc(Chan *c, ulong msize)
{
	Mntrpc *new;

	lock(&mntalloc.l);
	new = mntalloc.rpcfree;
	if(new == nil){
		new = malloc(sizeof(Mntrpc));
		if(new == nil) {
			unlock(&mntalloc.l);
			exhausted("mount rpc header");
		}
		/*
		 * The header is split from the data buffer as
		 * mountmux may swap the buffer with another header.
		 */
		new->rpc = mallocz(msize, 0);
		if(new->rpc == nil){
			free(new);
			unlock(&mntalloc.l);
			exhausted("mount rpc buffer");
		}
		new->rpclen = msize;
		new->request.tag = alloctag();
		if(new->request.tag == NOTAG){
			free(new->rpc);
			free(new);
			unlock(&mntalloc.l);
			exhausted("rpc tags");
		}
	}
	else {
		mntalloc.rpcfree = new->list;
		mntalloc.nrpcfree--;
		if(new->rpclen < msize){
			free(new->rpc);
			new->rpc = mallocz(msize, 0);
			if(new->rpc == nil){
				freetag(new->request.tag);	/* (its tag was lost, and used counted down for a call not counted) */
				free(new);
				unlock(&mntalloc.l);
				exhausted("mount rpc buffer");
			}
			new->rpclen = msize;
		}
	}
	mntalloc.nrpcused++;
	unlock(&mntalloc.l);
	new->c = c;
	new->m = nil;
	new->done = 0;
	new->orphan = 0;
	new->flushed = nil;
	new->b = nil;
	return new;
}

void
mntfree(Mntrpc *r)
{
	Mntrpc *x;

	/*
	 *  A flush still out names this call's tag: the tag is not used
	 *  again until the flush is answered.  An orphaned call answered
	 *  before its flush was freed at once, its tag given to the next
	 *  call, and the server flushed that one when the old flush reached
	 *  it, and the client took the old flush's answer for it: replies
	 *  went to the wrong calls (an Rclunk to a Twalk, an Rwalk to a
	 *  Tclunk: "too many QIDs returned by walk"), and the mount, which
	 *  every reader of a feed shares, went out of step.  Held on
	 *  m->held; mountmux lets it go.
	 */
	if(r->m != nil && r->request.type != Tflush){
		lock(&r->m->l);
		for(x = r->m->queue; x != nil; x = x->list)
			if(x->request.type == Tflush && x->request.oldtag == r->request.tag)
				break;
		if(x != nil && r->orphan != 1){
			r->orphan = 0;
			r->list = r->m->held;
			r->m->held = r;
			unlock(&r->m->l);
			return;
		}
		unlock(&r->m->l);
	}
	if(r->orphan){
		lock(&r->m->l);
		if(r->orphan == 1){
			/* its caller is done with it; it waits on the queue for its reply */
			r->orphan = 2;
			unlock(&r->m->l);
			return;
		}
		unlock(&r->m->l);
	}
	if(r->b != nil)
		freeblist(r->b);
	lock(&mntalloc.l);
	if(mntalloc.nrpcfree >= 10){
		free(r->rpc);
		freetag(r->request.tag);
		free(r);
	}
	else{
		r->list = mntalloc.rpcfree;
		mntalloc.rpcfree = r;
		mntalloc.nrpcfree++;
	}
	mntalloc.nrpcused--;
	unlock(&mntalloc.l);
}

void
mntqrm(Mnt *m, Mntrpc *r)
{
	Mntrpc **l, *f;

	lock(&m->l);
	r->done = 1;

	l = &m->queue;
	for(f = *l; f; f = f->list) {
		if(f == r) {
			*l = r->list;
			break;
		}
		l = &f->list;
	}
	unlock(&m->l);
}

Mnt*
mntchk(Chan *c)
{
	Mnt *m;

	/* This routine is mostly vestiges of prior lives; now it's just sanity checking */

	if(c->mchan == nil)
		panic("mntchk 1: nil mchan c %s\n", channame(c));

	m = c->mchan->mux;

	if(m == nil)
		print("mntchk 2: nil mux c %s c->mchan %s \n", channame(c), channame(c->mchan));

	/*
	 * Was it closed and reused (was error(Eshutdown); now, it can't happen)
	 */
	if(m->id == 0 || m->id >= c->dev)
		panic("mntchk 3: can't happen");

	return m;
}

/*
 * Rewrite channel type and dev for in-flight data to
 * reflect local values.  These entries are known to be
 * the first two in the Dir encoding after the count.
 */
void
mntdirfix(uchar *dirbuf, Chan *c)
{
	uint r;

	r = devtab[c->type]->dc;
	dirbuf += BIT16SZ;	/* skip count */
	PBIT16(dirbuf, r);
	dirbuf += BIT16SZ;
	PBIT32(dirbuf, c->dev);
}

int
rpcattn(void *v)
{
	Mntrpc *r;

	r = v;
	return r->done || r->m->rip == 0;
}

Dev mntdevtab = {
	'M',
	"mnt",

	mntreset,
	devinit,
	devshutdown,
	mntattach,
	mntwalk,
	mntstat,
	mntopen,
	mntcreate,
	mntclose,
	mntread,
	devbread,
	mntwrite,
	devbwrite,
	mntremove,
	mntwstat,
};
