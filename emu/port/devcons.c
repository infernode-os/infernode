#include	"dat.h"
#include	"fns.h"
#include	"error.h"
#include	"version.h"
#include	"mp.h"
#include	"libsec.h"
#include	"keyboard.h"

extern char*	heapaudittext(void);	/* libinterp/heapaudit.c */

extern int cflag;
#include	"interp.h"
extern int strictlink;	/* libinterp/link.c */

/*
 * relink: a module replaced under the programs that have it loaded
 * (libinterp/relink.c).  It puts code into every program, the ones
 * whose memory is private too, so it is opened to write once, by eve,
 * and never again while the system runs: whoever starts first has it
 * (the boot, for the program that installs signed releases) and
 * nothing that comes later can.
 */
static int	relinkopened;
static char	relinksaid[512];

int	exdebug;
extern int keepbroken;

enum
{
	Qdir,
	Qcons,
	Qconsctl,
	Qdrivers,
	Qhostopen,
	Qheaptypes,
	Qhostowner,
	Qhoststdin,
	Qhoststdout,
	Qhoststderr,
	Qjit,
	Qkbdin,
	Qkeyboard,
	Qkeyboards,
	Qkprint,
	Qmemory,
	Qmsec,
	Qnotquiterandom,
	Qnull,
	Qrandom,
	Qscancode,
	Qsysctl,
	Qsysname,
	Qtime,
	Quser,
	Qstrictlink,
	Qrelink
};

Dirtab contab[] =
{
	".",	{Qdir, 0, QTDIR},	0,		DMDIR|0555,
	"cons",		{Qcons},	0,	0666,
	"consctl",	{Qconsctl},	0,	0222,
	"drivers",	{Qdrivers},	0,	0444,
	"heaptypes",	{Qheaptypes},	0,	0444,
	"hostopen",	{Qhostopen},	0,	0444,
	"hostowner",	{Qhostowner},	0,	0644,
	"hoststdin",	{Qhoststdin},	0,	0444,
	"hoststdout",	{Qhoststdout},	0,	0222,
	"hoststderr",	{Qhoststderr},	0,	0222,
	"jit",	{Qjit},	0,	0666,
	"kbdin",	{Qkbdin},	0,	0222,
	"keyboard",	{Qkeyboard},	0,	0666,
	"keyboards",	{Qkeyboards},	0,	0444,
	"kprint",	{Qkprint},	0,	0444,
	"memory",	{Qmemory},	0,	0444,
	"msec",		{Qmsec},	NUMSIZE,	0444,
	"notquiterandom",	{Qnotquiterandom},	0,	0444,
	"null",		{Qnull},	0,	0666,
	"random",	{Qrandom},	0,	0444,
	"scancode",	{Qscancode},	0,	0444,
	"relink",	{Qrelink},	0,	0600,
	"strictlink",	{Qstrictlink},	0,	0644,
	"sysctl",	{Qsysctl},	0,	0644,
	"sysname",	{Qsysname},	0,	0644,
	"time",		{Qtime},	0,	0644,
	"user",		{Quser},	0,	0644,
};

Queue*	gkscanq;		/* Graphics keyboard raw scancodes */
char*	gkscanid;		/* name of raw scan format (if defined) */
Queue*	gkbdq;			/* Graphics keyboard unprocessed input */
Queue*	kbdq;			/* Console window unprocessed keyboard input */
Queue*	lineq;			/* processed console input */
Queue*	hostopenq;		/* host paths the host asked us to open */

char	*ossysname;

static struct
{
	RWlock l;
	Queue*	q;
} kprintq;

vlong	timeoffset;

extern int	dflag;

static int	sysconwrite(void*, ulong);
extern char**	rebootargv;

static struct
{
	QLock	q;
	QLock	gq;		/* separate lock for the graphical input */

	int	raw;		/* true if we shouldn't process input */
	Ref	ctl;		/* number of opens to the control file */
	Ref	ptr;		/* number of opens to the ptr file */
	int	scan;		/* true if reading raw scancodes */
	int	x;		/* index into line */
	char	line[1024];	/* current input line */

	Rune	c;
	int	count;
} kbd;

void
kbdslave(void *a)
{
	char b;

	USED(a);
	for(;;) {
		b = readkbd();
		if(kbd.raw == 0){
			switch(b){
			case 0x15:
				if(write(1, "^U\n", 3)){/*nothing*/}
				break;
			case '\b':
			case 0x7f:
				/* Erase character on terminal: backspace, space, backspace */
				if(write(1, "\b \b", 3)){/*nothing*/}
				break;
			default:
				if(write(1, &b, 1)){/*nothing*/}
				break;
			}
		}
		qproduce(kbdq, &b, 1);
	}
	/* pexit("kbdslave", 0); */	/* not reached */
}

/*
 * The keyboards attached, and which kind typed last.
 *
 * A keyboard on the screen (wm/osk) types through /dev/kbdin; every
 * other source of keys -- the host's keyboard through the GUI backend,
 * a driver or test writing /dev/keyboard -- is a keyboard of the
 * machine's.  Both feed the one queue, so a program reading keys cannot
 * tell them apart and need not.  What the screen keyboard needs to
 * know, it reads from /dev/keyboards: one line per keyboard attached,
 *
 *	keyboard <id> <description>
 *
 * as whatever found it says (kbdattach: the GUI backend's hotplug, or
 * a driver's "kbd attach" on /dev/consctl), then
 *
 *	last none|hard|soft
 *
 * for which typed last.  The first read of an open file answers at
 * once; each later one waits until something it said has changed.  The
 * kind changes when typing moves from one kind of keyboard to the
 * other, not with every key, so a reader waiting here is not woken by
 * typing.  What to do about it -- show a keyboard on the screen, hide
 * it -- is the reader's to say.
 */
enum
{
	Nkbds	= 16,
	Kbdnone	= 0,
	Kbdhard,
	Kbdsoft,
};

static struct
{
	Lock	l;
	QLock	rq;		/* one reader waits at a time; the rest queue */
	Rendez	r;
	char*	id[Nkbds];
	char*	desc[Nkbds];
	int	last;
	ulong	gen;
} kbds;

static int
kbdschanged(void *a)
{
	return kbds.gen != *(ulong*)a;
}

static void
kbdsbump(void)
{
	kbds.gen++;
	Wakeup(&kbds.r);
}

static void
kbdtyped(int kind)
{
	if(kbds.last == kind)
		return;
	lock(&kbds.l);
	kbds.last = kind;
	unlock(&kbds.l);
	kbdsbump();
}

/*
 * A keyboard is there (id, which must be unique to it, and what it
 * calls itself).  From any thread: the GUI backend's main loop calls
 * it, as does the "kbd attach" verb.  A second attach of an id only
 * renames it.
 */
void
kbdattach(char *id, char *desc)
{
	int i, slot;
	char *nid, *ndesc, *oid, *odesc;

	if(id == nil || *id == 0)
		return;
	if(desc == nil)
		desc = "";
	nid = strdup(id);
	ndesc = strdup(desc);
	if(nid == nil || ndesc == nil){
		free(nid);
		free(ndesc);
		return;
	}
	oid = nil;
	odesc = nil;
	lock(&kbds.l);
	slot = -1;
	for(i = 0; i < Nkbds; i++){
		if(kbds.id[i] != nil && strcmp(kbds.id[i], id) == 0)
			break;
		if(kbds.id[i] == nil && slot < 0)
			slot = i;
	}
	if(i < Nkbds){
		oid = nid;
		odesc = kbds.desc[i];
		kbds.desc[i] = ndesc;
	}else if(slot >= 0){
		kbds.id[slot] = nid;
		kbds.desc[slot] = ndesc;
	}else{
		oid = nid;
		odesc = ndesc;
	}
	unlock(&kbds.l);
	free(oid);
	free(odesc);
	kbdsbump();
}

void
kbddetach(char *id)
{
	int i;
	char *oid, *odesc;

	if(id == nil)
		return;
	oid = nil;
	odesc = nil;
	lock(&kbds.l);
	for(i = 0; i < Nkbds; i++)
		if(kbds.id[i] != nil && strcmp(kbds.id[i], id) == 0){
			oid = kbds.id[i];
			odesc = kbds.desc[i];
			kbds.id[i] = nil;
			kbds.desc[i] = nil;
			break;
		}
	unlock(&kbds.l);
	if(oid == nil)
		return;
	free(oid);
	free(odesc);
	kbdsbump();
}

static long
kbdsread(Chan *c, void *va, long n)
{
	char *buf, *p, *e;
	ulong seen;
	int i;
	static char *kinds[] = {"none", "hard", "soft"};

	qlock(&kbds.rq);
	if(waserror()){
		qunlock(&kbds.rq);
		nexterror();
	}
	/* c->aux: 0 before the first read, else 1 + the generation read */
	if(c->aux != nil){
		seen = (ulong)(uintptr)c->aux - 1;
		Sleep(&kbds.r, kbdschanged, &seen);
	}
	poperror();
	qunlock(&kbds.rq);

	buf = malloc(Nkbds*(16+2*KNAMELEN+64)+32);
	if(buf == nil)
		error(Enomem);
	p = buf;
	e = buf + Nkbds*(16+2*KNAMELEN+64)+32;
	lock(&kbds.l);
	seen = kbds.gen;
	for(i = 0; i < Nkbds; i++)
		if(kbds.id[i] != nil)
			if(kbds.desc[i][0] != 0)
				p = seprint(p, e, "keyboard %.*s %.*s\n", 2*KNAMELEN, kbds.id[i], 64, kbds.desc[i]);
			else
				p = seprint(p, e, "keyboard %.*s\n", 2*KNAMELEN, kbds.id[i]);
	p = seprint(p, e, "last %s\n", kinds[kbds.last]);
	unlock(&kbds.l);
	c->aux = (void*)(uintptr)(seen + 1);
	if(n > p - buf)
		n = p - buf;
	memmove(va, buf, n);
	free(buf);
	return n;
}

void
gkbdputc(Queue *q, int ch)
{
	int n;
	Rune r;
	static uchar kc[5*UTFmax];
	static int nk, collecting = 0;
	char buf[UTFmax];

	kbdtyped(Kbdhard);
	r = ch;
	if(r == Latin) {
		collecting = 1;
		nk = 0;
		return;
	}
	if(collecting) {
		int c;
		nk += runetochar((char*)&kc[nk], &r);
		c = latin1(kc, nk);
		if(c < -1)	/* need more keystrokes */
			return;
		collecting = 0;
		if(c == -1) {	/* invalid sequence */
			qproduce(q, kc, nk);
			return;
		}
		r = (Rune)c;
	}
	n = runetochar(buf, &r);
	if(n == 0)
		return;
	/* if(!isdbgkey(r)) */ 
		qproduce(q, buf, n);
}

void
consinit(void)
{
	kbdq = qopen(512, 0, nil, nil);
	if(kbdq == 0)
		panic("no memory");
	lineq = qopen(2*1024, 0, nil, nil);
	if(lineq == 0)
		panic("no memory");
	gkbdq = qopen(512, 0, nil, nil);
	if(gkbdq == 0)
		panic("no memory");
	hostopenq = qopen(16*1024, Qmsg, nil, nil);
	if(hostopenq == 0)
		panic("no memory");
	randominit();
}

/*
 *  a file the host asked us to open (a document opened with the app,
 *  a file dropped on the window), from any thread: one host path per
 *  read of /dev/hostopen; what to do with it is for the reader to say.
 *  Dropped, not blocked on, when nothing has read for a while.
 */
void
hostopen(char *path)
{
	char buf[4096];
	int n;

	n = strlen(path);
	if(n == 0 || n >= sizeof buf)
		return;
	memmove(buf, path, n);
	buf[n++] = '\n';
	qproduce(hostopenq, buf, n);
}

static Chan*
consattach(char *spec)
{
	static int kp;

	if(kp == 0 && !dflag) {
		kp = 1;
		kproc("kbd", kbdslave, 0, 0);
	}
	return devattach('c', spec);
}

static Walkqid*
conswalk(Chan *c, Chan *nc, char **name, int nname)
{
	return devwalk(c, nc, name, nname, contab, nelem(contab), devgen);
}

static int
consstat(Chan *c, uchar *db, int n)
{
	return devstat(c, db, n, contab, nelem(contab), devgen);
}

static Chan*
consopen(Chan *c, int omode)
{
	if((ulong)c->qid.path == Qrelink && (omode&3) != OREAD){
		if(!iseve())
			error(Eperm);
		if(relinkopened)
			error("relink: opened once already; restart to patch again");
		relinkopened = 1;
	}
	c = devopen(c, omode, contab, nelem(contab), devgen);
	switch((ulong)c->qid.path) {
	case Qconsctl:
		incref(&kbd.ctl);
		break;

	case Qscancode:
		qlock(&kbd.gq);
		if(gkscanq != nil || gkscanid == nil) {
			/*
			 * gq, the lock just taken. This was kbd.q: gq stayed
			 * locked, so the next open of scancode waited for it
			 * for ever, unkillable (a qlock is not interruptible),
			 * and the console reader's kbd.q was let go under it.
			 * Every open on a host without scan codes (gkscanid
			 * nil) took this path (tools/sysfuzz -d, memfs).
			 */
			qunlock(&kbd.gq);
			c->flag &= ~COPEN;
			if(gkscanq)
				error(Einuse);
			else
				error("not supported");
		}
		gkscanq = qopen(256, 0, nil, nil);
		qunlock(&kbd.gq);
		break;

	case Qkprint:
		wlock(&kprintq.l);
		if(waserror()){
			wunlock(&kprintq.l);
			c->flag &= ~COPEN;
			nexterror();
		}
		if(kprintq.q != nil)
			error(Einuse);
		kprintq.q = qopen(32*1024, Qcoalesce, nil, nil);
		if(kprintq.q == nil)
			error(Enomem);
		qnoblock(kprintq.q, 1);
		poperror();
		wunlock(&kprintq.l);
		c->iounit = qiomaxatomic;
		break;
	}
	return c;
}

static QLock heaptypesl;	/* one reader of heaptypes at a time: its text is on the channel */

static void
consclose(Chan *c)
{
	if((c->flag & COPEN) == 0)
		return;

	switch((ulong)c->qid.path) {
	case Qconsctl:
		/* last close of control file turns off raw */
		if(decref(&kbd.ctl) == 0)
			kbd.raw = 0;
		break;

	case Qscancode:
		qlock(&kbd.gq);
		if(gkscanq) {
			qfree(gkscanq);
			gkscanq = nil;
		}
		qunlock(&kbd.gq);
		break;

	case Qkprint:
		wlock(&kprintq.l);
		qfree(kprintq.q);
		kprintq.q = nil;
		wunlock(&kprintq.l);
		break;

	case Qheaptypes:
		qlock(&heaptypesl);
		free(c->aux);
		c->aux = nil;
		qunlock(&heaptypesl);
		break;
	}
}

static long
consread(Chan *c, void *va, long n, vlong offset)
{
	int send;
	char buf[64], ch;

	if(c->qid.type & QTDIR)
		return devdirread(c, va, n, contab, nelem(contab), devgen);

	/*
	 * as the native kernel has it. A read of no bytes went on to the
	 * files' own code, and the pool listing's (/dev/memory) formats
	 * into what room it is given: with none, snprint answers -1, the
	 * next line was written one byte before the buffer.
	 */
	if(n <= 0)
		return 0;

	switch((ulong)c->qid.path) {
	default:
		error(Egreg);

	case Qsysctl:
		return readstr(offset, va, n, VERSION);

	case Qsysname:
		if(ossysname == nil)
			return 0;
		return readstr(offset, va, n, ossysname);

	case Qrandom:
		return randomread(va, n);

	case Qnotquiterandom:
		/*
		 * libsec's genrandom: HMAC_DRBG (SP 800-90A) over the host's
		 * generator, the one keys come from here, as the native
		 * kernels' #c/notquiterandom is theirs.  It read the host's
		 * generator itself.  genrandomtry, not genrandom: this device
		 * serves every hosted process, so a host with no generator
		 * fails this read, it does not abort the emulator.
		 */
		if(genrandomtry(va, n) < 0)
			error("no secure random source");
		return n;

	case Qhostowner:
		return readstr(offset, va, n, eve);

	case Qhoststdin:
		return read(0, va, n);	/* should be pread */

	case Quser:
		return readstr(offset, va, n, up->env->user);

	case Qjit:
		snprint(buf, sizeof(buf), "%d", cflag);
		return readstr(offset, va, n, buf);

	case Qrelink:
		return readstr(offset, va, n, relinksaid);

	case Qstrictlink:
		snprint(buf, sizeof(buf), "%d", strictlink);
		return readstr(offset, va, n, buf);

	case Qtime:
		snprint(buf, sizeof(buf), "%.lld", timeoffset + osusectime());
		return readstr(offset, va, n, buf);

	case Qdrivers:
		return devtabread(c, va, n, offset);

	case Qmemory:
		return poolread(va, n, offset);

	/*
	 * The heap's live objects by type and module (libinterp/heapaudit.c):
	 * made at offset 0, the rest of the reads take the same text.
	 */
	case Qheaptypes:
		/*
		 * One reader at a time. The text is kept on the channel
		 * and made again at offset 0, and reads of one channel are
		 * not otherwise kept apart: two at once both freed the old
		 * text, or one freed what the other was copying from.
		 */
		qlock(&heaptypesl);
		if(waserror()){
			qunlock(&heaptypesl);
			nexterror();
		}
		if(offset == 0 || c->aux == nil){
			free(c->aux);
			c->aux = nil;
			c->aux = heapaudittext();
			if(c->aux == nil)
				error(Enomem);
		}
		n = readstr(offset, va, n, c->aux);
		poperror();
		qunlock(&heaptypesl);
		return n;

	case Qnull:
		return 0;

	case Qmsec:
		return readnum(offset, va, n, osmillisec(), NUMSIZE);

	case Qcons:
		qlock(&kbd.q);
		if(waserror()){
			qunlock(&kbd.q);
			nexterror();
		}

		if(dflag)
			error(Enonexist);

		while(!qcanread(lineq)) {
			if(qread(kbdq, &ch, 1) == 0) {
				if(qisclosed(kbdq)) {
					if(kbd.x > 0) {
						qwrite(lineq, kbd.line, kbd.x);
						kbd.x = 0;
						break;
					}
					qunlock(&kbd.q);
					poperror();
					return 0;
				}
				continue;
			}
			send = 0;
			if(ch == 0){
				/* flush output on rawoff -> rawon */
				if(kbd.x > 0)
					send = !qcanread(kbdq);
			}else if(kbd.raw){
				kbd.line[kbd.x++] = ch;
				send = !qcanread(kbdq);
			}else{
				switch(ch){
				case '\b':
					if(kbd.x)
						kbd.x--;
					break;
				case 0x15:
					kbd.x = 0;
					break;
				case 0x04:
					send = 1;
					break;
				case '\n':
					send = 1;
				default:
					kbd.line[kbd.x++] = ch;
					break;
				}
			}
			if(send || kbd.x == sizeof kbd.line){
				qwrite(lineq, kbd.line, kbd.x);
				kbd.x = 0;
			}
		}
		n = qread(lineq, va, n);
		qunlock(&kbd.q);
		poperror();
		return n;

	case Qscancode:
		if(offset == 0)
			return readstr(0, va, n, gkscanid);
		return qread(gkscanq, va, n);

	case Qkeyboard:
		return qread(gkbdq, va, n);

	case Qkeyboards:
		return kbdsread(c, va, n);

	case Qhostopen:
		return qread(hostopenq, va, n);

	case Qkprint:
		rlock(&kprintq.l);
		if(waserror()){
			runlock(&kprintq.l);
			nexterror();
		}
		n = qread(kprintq.q, va, n);
		poperror();
		runlock(&kprintq.l);
		return n;
	}
}
static long
conrelink(void *va, long n)
{
	char *volatile b, *e;
	Relinking k;

	b = smalloc(n+1);
	memmove(b, va, n);
	b[n] = 0;
	memset(&k, 0, sizeof k);
	acquire();
	if(waserror()){
		relinkfail(&k);
		release();
		free(b);
		nexterror();
	}
	e = relink(&k, b, relinksaid, sizeof relinksaid);
	poperror();
	release();
	free(b);
	if(e != nil)
		error(e);
	return n;
}


static long
conswrite(Chan *c, void *va, long n, vlong offset)
{
	char buf[128], *a, ch;
	int x;
	int ret;


	if(c->qid.type & QTDIR)
		error(Eperm);

	switch((ulong)c->qid.path) {
	default:
		error(Egreg);

	case Qcons:
		if(canrlock(&kprintq.l)){
			if(kprintq.q != nil){
				if(waserror()){
					runlock(&kprintq.l);
					nexterror();
				}
				qwrite(kprintq.q, va, n);
				poperror();
				runlock(&kprintq.l);
				return n;
			}
			runlock(&kprintq.l);
		}
		ret = write(1, va, n);
		return ret;

	case Qsysctl:
		return sysconwrite(va, n);

	case Qconsctl:
		if(n >= sizeof(buf))
			n = sizeof(buf)-1;
		strncpy(buf, va, n);
		buf[n] = 0;
		for(a = buf; a;){
			if(strncmp(a, "rawon", 5) == 0){
				kbd.raw = 1;
				/* clumsy hack - wake up reader */
				ch = 0;
				qwrite(kbdq, &ch, 1);
			} else if(strncmp(buf, "rawoff", 6) == 0){
				kbd.raw = 0;
			} else if(strncmp(a, "kbd attach ", 11) == 0 ||
				  strncmp(a, "kbd detach ", 11) == 0){
				/*
				 * A keyboard driver that is a program (the native
				 * kernel's kbdusb, bthid) says a keyboard came or
				 * went: "kbd attach <id> [description]",
				 * "kbd detach <id>".  The rest of the line is
				 * the keyboard's, so nothing after it is a verb.
				 */
				char *id, *d, *nl;
				int attach = a[4] == 'a';
				id = a + 11;
				while(*id == ' ' || *id == '\t')
					id++;
				if((nl = strchr(id, '\n')) != nil)
					*nl = 0;
				d = id;
				while(*d != 0 && *d != ' ' && *d != '\t')
					d++;
				if(*d != 0){
					*d++ = 0;
					while(*d == ' ' || *d == '\t')
						d++;
				}
				if(*id == 0)
					error(Ebadarg);
				if(attach)
					kbdattach(id, d);
				else
					kbddetach(id);
				break;
			} else if(strncmp(a, "kbd ontop", 9) == 0){
				/* workspace text app focused — raise the keyboard but
				 * keep the top pinned (don't slide the view up). */
				setsoftkbd(2);
			} else if(strncmp(a, "kbd on", 6) == 0){
				/* GUI focused a bottom input (chat) — raise + slide. */
				setsoftkbd(1);
			} else if(strncmp(a, "kbd off", 7) == 0){
				/* text field lost focus — hide the soft keyboard. */
				setsoftkbd(0);
			} else if(strncmp(a, "kbd rect", 8) == 0){
				/* Focused-widget rect in Inferno screen pixels (the
				 * backend maps them to window points; the GUI only
				 * knows screen pixels):
				 *   kbd rect <x> <y> <w> <h>
				 * Replaces the hard-coded "top" / "bottom 56pt"
				 * region in update_text_input_area, so SDL's
				 * iOS keyboard avoidance slides the *real*
				 * focused widget above the keyboard. The Limbo
				 * helper is /dis/lib/softkbd (see appl/lib/softkbd.b).
				 * Inline integer scan — Inferno port doesn't
				 * pull in stdio so sscanf isn't available, and
				 * atoi gives us no consumed-length back.
				 * Bad/missing fields zero the rect, which
				 * setsoftkbd_rect treats as "clear override". */
				int vals[4] = {0, 0, 0, 0};
				int got = 0;
				char *p = a + 8;
				while(got < 4){
					int sign = 1, digit = 0, val = 0;
					while(*p == ' ' || *p == '\t')
						p++;
					if(*p == '\0' || *p == '\n')
						break;
					if(*p == '-'){ sign = -1; p++; }
					else if(*p == '+') p++;
					while(*p >= '0' && *p <= '9'){
						val = val * 10 + (*p - '0');
						p++;
						digit = 1;
					}
					if(!digit)
						break;
					vals[got++] = sign * val;
				}
				if(got == 4)
					setsoftkbd_rect(vals[0], vals[1],
							vals[2], vals[3]);
				else
					setsoftkbd_rect(0, 0, 0, 0);
			}
			if((a = strchr(a, ' ')) != nil)
				a++;
		}
		break;

	case Qkeyboard:
		for(x=0; x<n; ) {
			Rune r;
			x += chartorune(&r, &((char*)va)[x]);
			gkbdputc(gkbdq, r);
		}
		break;

	case Qkbdin:
		/*
		 * Keys from a keyboard on the screen: the same queue as
		 * /dev/keyboard's, whole runes as written (no compose: the
		 * keyboard composes for itself), marked as typed by a screen
		 * keyboard in /dev/keyboards.
		 */
		kbdtyped(Kbdsoft);
		for(x=0; x<n; ) {
			Rune r;
			char ubuf[UTFmax];
			int l;
			x += chartorune(&r, &((char*)va)[x]);
			l = runetochar(ubuf, &r);
			if(l > 0)
				qproduce(gkbdq, ubuf, l);
		}
		break;

	case Qnull:
		break;

	case Qtime:
		if(n >= sizeof(buf))
			n = sizeof(buf)-1;
		strncpy(buf, va, n);
		buf[n] = '\0';
		timeoffset = strtoll(buf, 0, 0)-osusectime();
		break;

	case Qhostowner:
		if(!iseve())
			error(Eperm);
		if(offset != 0 || n >= sizeof(buf))
			error(Ebadarg);
		memmove(buf, va, n);
		buf[n] = '\0';
		if(n > 0 && buf[n-1] == '\n')
			buf[--n] = '\0';
		if(n == 0)
			error(Ebadarg);
		/* renameuser(eve, buf); */
		/* renameproguser(eve, buf); */
		/*
		 * The name before is not freed: eve is read with no lock (iseve,
		 * devprog's owner of a Prog's files, every device that asks) by
		 * processes that do not hold what this one does, and kstrdup
		 * freed it under them.  Only the host owner writes here, and a
		 * name is a few bytes.
		 */
		{
			char *t;

			t = smalloc(n+1);
			memmove(t, buf, n+1);
			eve = t;
		}
		setuser(up->env, buf);
		break;

	case Quser:
		if(!iseve())
			error(Eperm);
		if(offset != 0)
			error(Ebadarg);
		if(n <= 0 || n >= sizeof(buf))
			error(Ebadarg);
		strncpy(buf, va, n);
		buf[n] = '\0';
		if(n > 0 && buf[n-1] == '\n')
			buf[--n] = '\0';
		if(n == 0)
			error(Ebadarg);
		setid(buf, 0);
		break;

	case Qhoststdout:
		return write(1, va, n);

	case Qhoststderr:
		return write(2, va, n);

	case Qjit:
		if(n >= sizeof(buf))
			n = sizeof(buf)-1;
		strncpy(buf, va, n);
		buf[n] = '\0';
		x = atoi(buf);
		if(x < 0 || x > 9)
			error(Ebadarg);
		cflag = x;
		break;

	case Qrelink:
		if(n <= 0 || n > 1024*1024)
			error(Ebadarg);
		return conrelink(va, n);

	case Qstrictlink:
		/*
		 * Modules are linked by their type digests alone from now on
		 * (libinterp/link.c).  One way: a boot script sets it once it
		 * has loaded whatever old module it needs, and nothing that
		 * runs later can take it back.
		 */
		if(!iseve())
			error(Eperm);
		if(n >= sizeof(buf))
			n = sizeof(buf)-1;
		strncpy(buf, va, n);
		buf[n] = '\0';
		if(buf[0] != '1' || (buf[1] != '\0' && buf[1] != '\n'))
			error("strictlink: only 1; it stays set until the system restarts");
		strictlink = 1;
		break;

	case Qsysname:
		if(offset != 0)
			error(Ebadarg);
		if(n <= 0 || n >= sizeof(buf))
			error(Ebadarg);
		strncpy(buf, va, n);
		buf[n] = '\0';
		if(buf[n-1] == '\n')
			buf[n-1] = 0;
		kstrdup(&ossysname, buf);
		break;
	}
	return n;
}

static int	
sysconwrite(void *va, ulong count)
{
	Cmdbuf *cb;
	int e;
	cb = parsecmd(va, count);
	if(waserror()){
		free(cb);
		nexterror();
	}
	if(cb->nf == 0)
		error(Enoctl);
	if(strcmp(cb->f[0], "reboot") == 0){
		osreboot(rebootargv[0], rebootargv);
		error("reboot not supported");
	}else if(strcmp(cb->f[0], "halt") == 0){
		if(cb->nf > 1)
			e = atoi(cb->f[1]);
		else
			e = 0;
		cleanexit(e);		/* the exit status, where the host has one */
	}else if(strcmp(cb->f[0], "broken") == 0)
		keepbroken = 1;
	else if(strcmp(cb->f[0], "nobroken") == 0)
		keepbroken = 0;
	else if(strcmp(cb->f[0], "exdebug") == 0)
		exdebug = !exdebug;
	else
		error(Enoctl);
	poperror();
	free(cb);
	return count;
} 

Dev consdevtab = {
	'c',
	"cons",

	consinit,
	consattach,
	conswalk,
	consstat,
	consopen,
	devcreate,
	consclose,
	consread,
	devbread,
	conswrite,
	devbwrite,
	devremove,
	devwstat
};

static	ulong	randn;

static void
seedrand(void)
{
	randomread((void*)&randn, sizeof(randn));
}

int
nrand(int n)
{
	if(randn == 0)
		seedrand();
	randn = randn*1103515245 + 12345 + osusectime();
	return (randn>>16) % n;
}

int
rand(void)
{
	nrand(1);
	return randn;
}

/*
 * Seeds for libsec's genrandom (its X9.17 key) and the like.  From the
 * host's CSPRNG (prngtry, as #c/notquiterandom reads it): #c/random's clock jitter
 * gives a byte every 80ms or so, and genrandom's first use took 24 of
 * them, so the first TLS handshake in every process waited 3.9s for
 * its key exchange (emu runs under an OS here; os/port has its own).
 */
ulong
truerand(void)
{
	ulong x;

	if(prngtry((uchar*)&x, sizeof(x)) < 0)
		randomread(&x, sizeof(x));	/* no host source: the slow one */
	return x;
}

QLock grandomlk;

void
_genrandomqlock(void)
{
	qlock(&grandomlk);
}


void
_genrandomqunlock(void)
{
	qunlock(&grandomlk);
}
