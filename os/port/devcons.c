/*
 * Imported from upstream Inferno os/port/devcons.c.
 *
 * DIVERGENCE FROM UPSTREAM: the embedded RWlock in kprintq and QLock in
 * kbd are named, along with Chan's Lock. See os/bcm2837/README.md.
 */

#include	"u.h"
#include	"../port/lib.h"
#include	"mem.h"
#include	"dat.h"
#include	"fns.h"
#ifdef FWRTC
int	rtcset(u32int);
#endif
#include	"../port/error.h"
#include	<version.h>

extern char*	heapaudittext(void);	/* libinterp/heapaudit.c */
#include	"mp.h"
#include	"libsec.h"
#include	"keyboard.h"

extern int cflag;
extern int strictlink;	/* libinterp/link.c */
extern int keepbroken;
extern ulong intrcount[];	/* portclock.c: clock interrupts, per core */
extern ulong fcallcount[];	/* portclock.c: Timer callbacks run, per core */

void	(*serwrite)(char *, int);

Queue*	kscanq;			/* keyboard raw scancodes (when needed) */
char*	kscanid;		/* name of raw scan format (if defined) */
Queue*	kbdq;			/* unprocessed console input */
Queue*	kbdrawq;		/* the local keyboard, while a /dev/keyboard reader holds it */
Queue*	lineq;			/* processed console input */
Queue*	printq;			/* console output */
Queue*	klogq;			/* kernel print (log) output */
int	iprintscreenputs;

static struct
{
	RWlock	rw;
	Queue*	q;
} kprintq;

static struct
{
	QLock	q;

	int	raw;		/* true if we shouldn't process input */
	int	ctl;		/* number of opens to the control file */
	int	kbdr;		/* number of open reads to the keyboard */
	int	scan;		/* true if reading raw scancodes */
	int	x;		/* index into line */
	char	line[1024];	/* current input line */

	char	c;
	int	count;
	int	repeat;
} kbd;

char*	sysname;
char*	eve;

enum
{
	CMreboot,
	CMtryboot,
	CMbooted,
	CMhalt,
	CMpanic,
	CMbroken,
	CMnobroken,
	CMconsole,
	CMcnsamode,
};

static Cmdtab sysctlcmd[] =
{
	CMreboot,	"reboot",	0,
	CMtryboot,	"tryboot",	0,
	CMbooted,	"booted",	0,	/* the boot is over: release its watchdog */
	CMhalt,	"halt", 0,
	CMpanic,	"panic", 0,
	CMconsole,	"console", 2,	/* lookupcmd counts the verb: console on|off */
	CMbroken,	"broken", 0,
	CMnobroken,	"nobroken", 0,
	CMcnsamode,	"cnsamode", 2,	/* cnsamode on: CNSA 2.0 strict authentication, from now on */
};

/*
 * CNSA 2.0 strict mode, for the machine: ML-KEM-1024 in every
 * authentication instead of ML-KEM-768 (libinterp/keyring.c). The hosted
 * emulator takes it from the host's CNSAMODE, fixed for its life; here
 * there is no host, so osinit throws this switch at boot when the card
 * has a cnsamode file. One way only, and for the whole machine: not the
 * environment, which every process may rewrite for itself, because a
 * process that could clear it could make its own connections weaker
 * than the machine's policy. keyring.c asks once, through getenv, and
 * keeps the answer, so the switch is refused once that answer was "no":
 * set after an authentication, it would say a mode the handshake is not
 * using.
 */
int	cnsastrict;
int	cnsaasked;
Lock	cnsalk;

void
printinit(void)
{
	lineq = qopen(2*1024, 0, nil, nil);
	if(lineq == nil)
		panic("printinit");
	qnoblock(lineq, 1);
}

/*
 *  return true if current user is eve
 */
int
iseve(void)
{
	Osenv *o;

	o = up->env;
	return strcmp(eve, o->user) == 0;
}

static int
consactive(void)
{
	if(printq)
		return qlen(printq) > 0;
	return 0;
}

static void
prflush(void)
{
	ulong now;

	now = m->ticks;
	while(serwrite==nil && consactive())
		if(m->ticks - now >= HZ)
			break;
}

/*
 *   Print a string on the console.  Convert \n to \r\n for serial
 *   line consoles.  Locking of the queues is left up to the screen
 *   or uart code.  Multi-line messages to serial consoles may get
 *   interspersed with other messages.
 */
static void
putstrn0(char *str, int n, int usewrite)
{
	int m;
	char *t;
	char buf[PRINTSIZE+2];

	/*
	 *  if kprint is open, put the message there, otherwise
	 *  if there's an attached bit mapped display,
	 *  put the message there.
	 */
	m = consoleprint;
	if(canrlock(&kprintq.rw)){
		if(kprintq.q != nil){
			if(waserror()){
				runlock(&kprintq.rw);
				nexterror();
			}
			if(usewrite)
				qwrite(kprintq.q, str, n);
			else
				qiwrite(kprintq.q, str, n);
			poperror();
			m = 0;
		}
		runlock(&kprintq.rw);
	}
	if(m && screenputs != nil)
		screenputs(str, n);

	/*
	 *  if there's a serial line being used as a console,
	 *  put the message there.
	 */
	if(serwrite != nil) {
		serwrite(str, n);
		return;
	}

	if(printq == 0)
		return;

	while(n > 0) {
		t = memchr(str, '\n', n);
		if(t && !kbd.raw) {
			m = t - str;
			if(m > sizeof(buf)-2)
				m = sizeof(buf)-2;
			memmove(buf, str, m);
			buf[m] = '\r';
			buf[m+1] = '\n';
			if(usewrite)
				qwrite(printq, buf, m+2);
			else
				qiwrite(printq, buf, m+2);
			str = t + 1;
			n -= m + 1;
		} else {
			if(usewrite)
				qwrite(printq, str, n);
			else 
				qiwrite(printq, str, n);
			break;
		}
	}
}

void
putstrn(char *str, int n)
{
	putstrn0(str, n, 0);
}

/*
 * snprint and sprint are in printfp.c, compiled with floating point:
 * a double passed to them must reach va_arg (see there).
 */

int
print(char *fmt, ...)
{
	int n;
	va_list arg;
	char buf[PRINTSIZE];

	va_start(arg, fmt);
	n = vseprint(buf, buf+sizeof(buf), fmt, arg) - buf;
	va_end(arg);
	putstrn(buf, n);

	return n;
}

int
fprint(int fd, char *fmt, ...)
{
	int n;
	va_list arg;
	char buf[PRINTSIZE];

	USED(fd);
	va_start(arg, fmt);
	n = vseprint(buf, buf+sizeof(buf), fmt, arg) - buf;
	va_end(arg);
	putstrn(buf, n);

	return n;
}

int
kprint(char *fmt, ...)
{
	va_list arg;
	char buf[PRINTSIZE];
	int n;

	va_start(arg, fmt);
	n = vseprint(buf, buf+sizeof(buf), fmt, arg) - buf;
	va_end(arg);
	if(qfull(klogq))
		qflush(klogq);
	return qproduce(klogq, buf, n);
}

int
iprint(char *fmt, ...)
{
	int n, s;
	va_list arg;
	char buf[PRINTSIZE];

	s = splhi();
	va_start(arg, fmt);
	n = vseprint(buf, buf+sizeof(buf), fmt, arg) - buf;
	va_end(arg);
	if(screenputs != nil && iprintscreenputs)
		screenputs(buf, n);
	uartputs(buf, n);
	splx(s);

	return n;
}

void
panic(char *fmt, ...)
{
	int n;
	va_list arg;
	char buf[PRINTSIZE];

	setpanic();
	kprintq.q = nil;
	strcpy(buf, "panic: ");
	va_start(arg, fmt);
	n = vseprint(buf+strlen(buf), buf+sizeof(buf)-1, fmt, arg) - buf;
	va_end(arg);
	buf[n] = '\n';
	putstrn(buf, n+1);
	spllo();
	dumpstack();

	exit(1);
}

void
_assert(char *fmt)
{
	panic("assert failed: %s", fmt);
}

/*
 * mainly for libmp
 */
void
sysfatal(char *fmt, ...)
{
	va_list arg;
	char buf[64];

	va_start(arg, fmt);
	vsnprint(buf, sizeof(buf), fmt, arg);
	va_end(arg);
	error(buf);
}

int
pprint(char *fmt, ...)
{
	int n;
	Chan *c;
	Osenv *o;
	va_list arg;
	char buf[2*PRINTSIZE];

	n = sprint(buf, "%s %ld: ", up->text, up->pid);
	va_start(arg, fmt);
	n = vseprint(buf+n, buf+sizeof(buf), fmt, arg) - buf;
	va_end(arg);

	o = up->env;
	if(o->fgrp == 0) {
		print("%s", buf);
		return 0;
	}
	c = o->fgrp->fd[2];
	if(c==0 || (c->mode!=OWRITE && c->mode!=ORDWR)) {
		print("%s", buf);
		return 0;
	}

	if(waserror()) {
		print("%s", buf);
		return 0;
	}
	devtab[c->type]->write(c, buf, n, c->offset);
	poperror();

	lock(&c->l);
	c->offset += n;
	unlock(&c->l);

	return n;
}

void
echo(Rune r, char *buf, int n)
{
	if(kbd.raw)
		return;

	if(r == '\n'){
		if(printq)
			qiwrite(printq, "\r", 1);
	} else if(r == 0x15){
		buf = "^U\n";
		n = 3;
	}
	if(consoleprint && screenputs != nil)
		screenputs(buf, n);
	if(printq)
		qiwrite(printq, buf, n);
}

/*
 *	Debug key support.  Allows other parts of the kernel to register debug
 *	key handlers, instead of devcons.c having to know whatever's out there.
 *	A kproc is used to invoke most handlers, rather than tying up the CPU at
 *	splhi, which can choke some device drivers (eg softmodem).
 */
typedef struct {
	Rune	r;
	char	*m;
	void	(*f)(Rune);
	int	i;	/* function called at interrupt time */
} Dbgkey;

static struct {
	Rendez	r;
	Dbgkey	*work;
	Dbgkey	keys[50];
	int	nkeys;
	int	on;
} dbg;

static Dbgkey *
finddbgkey(Rune r)
{
	int i;
	Dbgkey *dp;

	for(dp = dbg.keys, i = 0; i < dbg.nkeys; i++, dp++)
		if(dp->r == r)
			return dp;
	return nil;
}

static int
dbgwork(void *)
{
	return dbg.work != 0;
}

static void
dbgproc(void *)
{
	Dbgkey *dp;

	setpri(PriRealtime);
	for(;;) {
		do {
			sleep(&dbg.r, dbgwork, 0);
			dp = dbg.work;
		} while(dp == nil);
		dp->f(dp->r);
		dbg.work = nil;
	}
}

void
debugkey(Rune r, char *msg, void (*fcn)(), int iflag)
{
	Dbgkey *dp;

	if(dbg.nkeys >= nelem(dbg.keys))
		return;
	if(finddbgkey(r) != nil)
		return;
	for(dp = &dbg.keys[dbg.nkeys++] - 1; dp >= dbg.keys; dp--) {
		if(strcmp(dp->m, msg) < 0)
			break;
		dp[1] = dp[0];
	}
	dp++;
	dp->r = r;
	dp->m = msg;
	dp->f = fcn;
	dp->i = iflag;
}

static int
isdbgkey(Rune r)
{
	static int ctrlt;
	Dbgkey *dp;
	int echoctrlt = ctrlt;

	/*
	 * ^t hack BUG
	 */
	if(dbg.on || (ctrlt >= 2)) {
		if(r == 0x14 || r == 0x05) {
			ctrlt++;
			return 0;
		}
		if(dp = finddbgkey(r)) {
			if(dp->i || ctrlt > 2)
				dp->f(r);
			else {
				dbg.work = dp;
				wakeup(&dbg.r);
			}
			ctrlt = 0;
			return 1;
		}
		ctrlt = 0;
	}
	else if(r == 0x14){
		ctrlt++;
		return 1;
	}
	else
		ctrlt = 0;
	if(echoctrlt){
		char buf[UTFmax];

		buf[0] = 0x14;
		while(--echoctrlt >= 0){
			echo(buf[0], buf, 1);
			qproduce(kbdq, buf, 1);
		}
	}
	return 0;
}

static void
dbgtoggle(Rune)
{
	dbg.on = !dbg.on;
	print("Debug keys %s\n", dbg.on ? "HOT" : "COLD");
}

static void
dbghelp(void)
{
	int i;
	Dbgkey *dp;
	Dbgkey *dp2;
	static char fmt[] = "%c: %-22s";

	dp = dbg.keys;
	dp2 = dp + (dbg.nkeys + 1)/2;
	for(i = dbg.nkeys; i > 1; i -= 2, dp++, dp2++) {
		print(fmt, dp->r, dp->m);
		print(fmt, dp2->r, dp2->m);
		print("\n");
	}
	if(i)
		print(fmt, dp->r, dp->m);
	print("\n");
}

static void
debuginit(void)
{
	kproc("consdbg", dbgproc, nil, 0);
	debugkey('|', "HOT|COLD keys", dbgtoggle, 0);
	debugkey('?', "help", dbghelp, 0);
}

/*
 *  Called by a uart interrupt for console input.
 *
 *  turn '\r' into '\n' before putting it into the queue.
 */
int
kbdcr2nl(Queue *q, int ch)
{
	if(ch == '\r')
		ch = '\n';
	return kbdputc(q, ch);
}

/*
 *  A byte of console input from a serial line, which carries UTF-8:
 *  the bytes of a character are collected and kbdputc given the
 *  rune. Given each byte as a rune of its own, as the UARTs did,
 *  a character outside ASCII arrived as two or three Latin-1 ones,
 *  each encoded again: an SSID with a curly apostrophe typed at a
 *  Zero 2 W's serial console named no network. A sequence cut short
 *  is U+FFFD, and the byte that cut it is kept. One line feeds this,
 *  at interrupt time, so the half-read character is static.
 */
int
kbdputbyte(Queue *q, int c)
{
	static char ub[UTFmax];
	static int nub;
	Rune r;

	c &= 0xFF;
	if(nub > 0 && (c & 0xC0) != 0x80){
		nub = 0;
		kbdputc(q, Runeerror);
	}
	if(nub == 0 && c < Runeself)
		return kbdputc(q, c);
	ub[nub++] = c;
	if(nub < UTFmax && !fullrune(ub, nub))
		return 0;
	chartorune(&r, ub);
	nub = 0;
	return kbdputc(q, r);
}

/*
 *  Put character, possibly a rune, into read queue at interrupt time.
 *  Performs translation for compose sequences
 *  Called at interrupt time to process a character.
 */
int
kbdputc(Queue *q, int ch)
{
	int n;
	char buf[UTFmax];
	Rune r;
	static Rune kc[15];
	static int nk, collecting = 0;

	r = ch;
	if(r == Latin) {
		collecting = 1;
		nk = 0;
		return 0;
	}
	if(collecting) {
		int c;
		nk += runetochar((char*)&kc[nk], &r);
		c = latin1(kc, nk);
		if(c < -1)	/* need more keystrokes */
			return 0;
		collecting = 0;
		if(c == -1) {	/* invalid sequence */
			echo(kc[0], (char*)kc, nk);
			qproduce(q, kc, nk);
			return 0;
		}
		r = (Rune)c;
	}
	kbd.c = r;
	n = runetochar(buf, &r);
	if(n == 0)
		return 0;
	if(!isdbgkey(r)) {
		echo(r, buf, n);
		if(qproduce(q, buf, n) != n){
			/*
			 * The queue is full and the character is gone --
			 * AFTER being echoed, so the user has watched the
			 * kernel accept input it is now discarding. That
			 * must never be silent: it presents as a shell
			 * waiting forever for a line that cannot complete,
			 * and it took a byte-level audit of this whole path
			 * to find the one branch that was quietly losing
			 * nine bytes. Rate-limited, since a stuffed queue
			 * drops in bursts.
			 */
			static ulong ndrop, lastsaid;

			ndrop++;
			if(TK2MS(MACHP(0)->ticks) - lastsaid > 1000){
				lastsaid = TK2MS(MACHP(0)->ticks);
				print("kbd: input queue full, %lud dropped\n",
					ndrop);
			}
		}
	}
	return 0;
}

void
kbdrepeat(int rep)
{
	kbd.repeat = rep;
	kbd.count = 0;
}

void
kbdclock(void)
{
	if(kbd.repeat == 0)
		return;
	if(kbd.repeat==1 && ++kbd.count>HZ){
		kbd.repeat = 2;
		kbd.count = 0;
		return;
	}
	if(++kbd.count&1)
		kbdputc(kbdq, kbd.c);
}

enum{
	Qdir,
	Qcons,
	Qsysctl,
	Qconsctl,
	Qdrivers,
	Qhostowner,
	Qkbdin,
	Qkeyboard,
	Qkeyboards,
	Qklog,
	Qkprint,
	Qscancode,
	Qmemory,
	Qmemtags,
	Qheaptypes,
	Qmsec,
	Qnull,
	Qrandom,
	Qnotquiterandom,
	Qhwrandom,
	Qhwrandomboot,
	Qsysname,
	Qtime,
	Quser,
	Qjit,
	Qsysstat,
	Qprobetrace,
	Qchaos,
	Qstrictlink,
};

static Dirtab consdir[]=
{
	".",	{Qdir, 0, QTDIR},	0,		DMDIR|0555,
	"cons",		{Qcons},	0,		0660,
	"consctl",	{Qconsctl},	0,		0220,
	"sysctl",	{Qsysctl},	0,		0644,
	"drivers",	{Qdrivers},	0,		0444,
	"hostowner",	{Qhostowner},	0,	0644,
	"kbdin",	{Qkbdin},	0,		0222,
	"keyboard",	{Qkeyboard},	0,		0666,
	"keyboards",	{Qkeyboards},	0,		0444,
	"klog",		{Qklog},	0,		0444,
	"kprint",		{Qkprint},	0,		0444,
	"scancode",	{Qscancode},	0,		0444,
	"memory",	{Qmemory},	0,		0444,
	"memtags",	{Qmemtags},	0,		0444,
	"heaptypes",	{Qheaptypes},	0,		0444,
	"msec",		{Qmsec},	NUMSIZE,	0444,
	"null",		{Qnull},	0,		0666,
	"random",	{Qrandom},	0,		0444,
	"notquiterandom", {Qnotquiterandom}, 0,	0444,
	"hwrandom",	{Qhwrandom},	0,		0400,	/* random.c: rngassess boots only */
	"hwrandomboot",	{Qhwrandomboot},	0,	0400,
	"sysname",	{Qsysname},	0,		0664,
	"time",		{Qtime},	0,		0664,
	"user",		{Quser},	0,	0644,
	"jit",		{Qjit},	0,	0666,
	"sysstat",	{Qsysstat},	0,	0444,
	"probetrace",	{Qprobetrace},	0,	0444,
	"strictlink",	{Qstrictlink},	0,	0644,
#ifdef CHAOS
	"chaos",	{Qchaos},	0,	0664,	/* chaos.c: faults made often */
#endif
};

/*
 * The keyboards attached, and which kind typed last: as emu's
 * (emu/port/devcons.c), whose comment says why.  The keyboard drivers
 * here are programs (kbdusb, bthid): each says when its keyboard comes
 * and goes with "kbd attach <id> [description]" and "kbd detach <id>"
 * on /dev/consctl, and types through /dev/keyboard; a keyboard on the
 * screen types through /dev/kbdin.  /dev/keyboards lists them,
 *
 *	keyboard <id> [description]
 *	...
 *	last none|hard|soft
 *
 * and each read after a file's first waits until it would say
 * something else.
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
	ilock(&kbds.l);
	kbds.gen++;
	iunlock(&kbds.l);
	wakeup(&kbds.r);
}

static void
kbdtyped(int kind)
{
	if(kbds.last == kind)
		return;
	kbds.last = kind;
	kbdsbump();
}

static void
kbdattach(char *id, char *desc)
{
	int i, slot;
	char *nid, *ndesc, *oid, *odesc;

	if(id == nil || *id == 0)
		error(Ebadarg);
	if(desc == nil)
		desc = "";
	nid = nil;
	ndesc = nil;
	kstrdup(&nid, id);
	kstrdup(&ndesc, desc);
	oid = nil;
	odesc = nil;
	ilock(&kbds.l);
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
	iunlock(&kbds.l);
	free(oid);
	free(odesc);
	kbdsbump();
}

static void
kbddetach(char *id)
{
	int i;
	char *oid, *odesc;

	oid = nil;
	odesc = nil;
	ilock(&kbds.l);
	for(i = 0; i < Nkbds; i++)
		if(kbds.id[i] != nil && strcmp(kbds.id[i], id) == 0){
			oid = kbds.id[i];
			odesc = kbds.desc[i];
			kbds.id[i] = nil;
			kbds.desc[i] = nil;
			break;
		}
	iunlock(&kbds.l);
	if(oid == nil)
		return;
	free(oid);
	free(odesc);
	kbdsbump();
}

/* "kbd attach <id> [description]" or "kbd detach <id>", NUL-terminated */
static void
kbdctl(char *a)
{
	char *id, *d, *nl;
	int attach;

	attach = a[4] == 'a';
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
}

static long
kbdsread(Chan *c, void *va, long n)
{
	char *buf, *p, *e;
	ulong seen;
	int i, len;
	static char *kinds[] = {"none", "hard", "soft"};

	qlock(&kbds.rq);
	if(waserror()){
		qunlock(&kbds.rq);
		nexterror();
	}
	/* c->aux: nil before the first read, else 1 + the generation read */
	if(c->aux != nil){
		seen = (ulong)(uintptr)c->aux - 1;
		sleep(&kbds.r, kbdschanged, &seen);
	}
	poperror();
	qunlock(&kbds.rq);

	len = Nkbds*(16+2*KNAMELEN+64)+32;
	buf = smalloc(len);
	p = buf;
	e = buf + len;
	ilock(&kbds.l);
	seen = kbds.gen;
	for(i = 0; i < Nkbds; i++)
		if(kbds.id[i] != nil){
			if(kbds.desc[i][0] != 0)
				p = seprint(p, e, "keyboard %.*s %.*s\n", 2*KNAMELEN, kbds.id[i], 64, kbds.desc[i]);
			else
				p = seprint(p, e, "keyboard %.*s\n", 2*KNAMELEN, kbds.id[i]);
		}
	p = seprint(p, e, "last %s\n", kinds[kbds.last]);
	iunlock(&kbds.l);
	c->aux = (void*)(uintptr)(seen + 1);
	if(n > p - buf)
		n = p - buf;
	memmove(va, buf, n);
	free(buf);
	return n;
}

/*
 * DIVERGENCE FROM UPSTREAM: the time of day is tod.c's, as Plan 9's
 * is. Upstream had it as the boot time plus MACHP(0)->ticks, which
 * loses every tick the clock interrupt misses; tod.c reads the
 * hardware counter, which misses nothing. The kernel had two clocks
 * that had to be set together (the virt boards set both), and the
 * one /dev/time read was the one that drifted: 2.6 s an hour slow
 * on a Pi 5, 4.5 on a Pi 3.
 */
long
seconds(void)
{
	return todget(nil) / 1000000000LL;
}

vlong
mseconds(void)
{
	return todget(nil) / 1000000LL;
}

vlong
osusectime(void)
{
	return todget(nil) / 1000LL;
}

vlong
nsec(void)
{
	return todget(nil);
}

int
readnum(ulong off, char *buf, ulong n, ulong val, int size)
{
	char tmp[64];

	if(size > 64) size = 64;

	snprint(tmp, sizeof(tmp), "%*.0lud ", size, val);
	if(off >= size)
		return 0;
	if(off+n > size)
		n = size-off;
	memmove(buf, tmp+off, n);
	return n;
}

int
readstr(ulong off, char *buf, ulong n, char *str)
{
	int size;

	size = strlen(str);
	if(off >= size)
		return 0;
	if(off+n > size)
		n = size-off;
	memmove(buf, str+off, n);
	return n;
}

void
fddump()
{
	Proc *p;
	Osenv *o;
	int i;
	Chan *c;

	p = proctab(6);
	if(p == nil || (o = p->env) == nil || o->fgrp == nil)
		return;	/* (process 6 need not have descriptors, or be there) */
	for(i = 0; i <= o->fgrp->maxfd; i++) {
		if((c = o->fgrp->fd[i]) == nil)
			continue;
		print("%d: %s\n", i, c->name == nil? "???": c->name->s);
	}
}

static void
qpanic(Rune)
{
	panic("User requested panic.");
}

static void
rexit(Rune)
{
	exit(0);
}

static void
consinit(void)
{
	randominit();
	debuginit();
	debugkey('f', "files/6", fddump, 0);
	debugkey('q', "panic", qpanic, 1);
	debugkey('r', "exit", rexit, 1);
	{
	extern void screendumpkey(void);
	/*
	 * Show the screen on the console. See screendump in
	 * os/fb/screen.c for why a kernel needs this when it
	 * already serves /dev/screen.
	 */
	debugkey('S', "screen", screendumpkey, 1);
	{
	extern void screenhexkey(void);
	debugkey('D', "screen as hex", screenhexkey, 1);
	}
	}
	klogq = qopen(128*1024, 0, 0, 0);

	/*
	 * The keyboard queue.
	 *
	 * devcons declares kbdq and every input path writes to it, but
	 * nothing here ever created it -- upstream leaves that to a
	 * platform keyboard driver, and this board has no keyboard. So
	 * reading /dev/cons reached qread() with a nil Queue and the
	 * kernel died in ilock() on a nil Lock:
	 *
	 *     panic: ilock: no way out: lock 0x0
	 *
	 * which is the shell asking for its first line of input.
	 */
	/*
	 * 64K, and the size is not generosity -- it is arithmetic that
	 * cost two days to learn.
	 *
	 * A queue's limit is enforced against ALLOCATED bytes, and
	 * console input arrives one character at a time: each qproduce
	 * of one byte allocates a whole Block -- header, headroom and
	 * alignment, about 150 bytes -- so a 4K limit was really a
	 * type-ahead capacity of about 27 CHARACTERS. (Qcoalesce cannot
	 * help: _allocb leaves exactly the requested room at the tail,
	 * so a one-byte block has one byte of it.)
	 *
	 * Type 30 characters while the reader is busy and qproduce
	 * starts returning -1, which kbdputc ignored -- after echoing.
	 * The characters appeared on screen and were never delivered: a
	 * command arrived without its newline and the shell waited
	 * forever for the rest of a line the kernel had discarded, which
	 * looks exactly like a hung machine. It took a byte ledger
	 * across the whole console path to find, because every layer
	 * below and above this queue was provably correct.
	 *
	 * 64K of allocated bytes is roughly 450 characters of backlog:
	 * seconds of full-rate typing against a busy reader, against a
	 * producer -- a keyboard -- that physically cannot run away. And
	 * kbdputc now says so when the queue overflows anyway, because
	 * input that vanishes without a trace is this bug again.
	 */
	kbdq = qopen(64*1024, 0, nil, nil);
	if(kbdq == nil)
		panic("consinit: cannot allocate kbdq");
	kbdrawq = qopen(64*1024, 0, nil, nil);
	if(kbdrawq == nil)
		panic("consinit: cannot allocate kbdrawq");
}

static Chan*
consattach(char *spec)
{
	return devattach('c', spec);
}

static Walkqid*
conswalk(Chan *c, Chan *nc, char **name, int nname)
{
	return devwalk(c, nc, name, nname, consdir, nelem(consdir), devgen);
}

static int
consstat(Chan *c, uchar *dp, int n)
{
	return devstat(c, dp, n, consdir, nelem(consdir), devgen);
}

static void
flushkbdline(Queue *q)
{
	if(kbd.x){
		qwrite(q, kbd.line, kbd.x);
		kbd.x = 0;
	}
}

static Chan*
consopen(Chan *c, int omode)
{
	c->aux = 0;
	/*
	 * Whether it may be opened, first. That was asked last, after the
	 * file's own state had been set up, and a refusal undid none of
	 * it: an open of kprint for reading and writing was refused and
	 * left its queue installed (in use for ever after, and the
	 * screen's console silent), one of keyboard with a mode no file
	 * has left the local keyboard taken from the console for good.
	 */
	c = devopen(c, omode, consdir, nelem(consdir), devgen);
	if(waserror()){
		c->flag &= ~COPEN;
		nexterror();
	}
	switch((ulong)c->qid.path){
	case Qhwrandom:
	case Qhwrandomboot:
		rngassessopen();
		break;

	case Qconsctl:
		if(!iseve())
			error(Eperm);
		qlock(&kbd.q);
		kbd.ctl++;
		qunlock(&kbd.q);
		break;

	case Qkeyboard:
		if((omode & 3) != OWRITE) {
			/*
			 * DIVERGENCE FROM UPSTREAM: no qlock(&kbd.q) here.
			 *
			 * consread holds kbd.q across a BLOCKING qread while
			 * it assembles a line, so whenever something is
			 * waiting for input on /dev/cons -- a shell at its
			 * prompt, which is the normal state of this board --
			 * that lock is held indefinitely. Opening
			 * /dev/keyboard then blocked for ever behind it.
			 *
			 * That is exactly what happened to the window
			 * manager. wmlib's startinput opens /dev/keyboard,
			 * and wm hung there, before it had filled its
			 * desktop: the screen kept the dark background
			 * wmclient pre-fills a new window with, and nothing
			 * else was ever drawn. It appeared to work now and
			 * then, which made it look like a drawing bug rather
			 * than a lock -- those were the times the shell had
			 * not yet got back to its read.
			 *
			 * Upstream can hold the lock because a window system
			 * is never started from a shell reading the console;
			 * the shell runs INSIDE the window system. On a board
			 * whose console is the only way in, it is.
			 *
			 * Dropping it is safe here. kbd.kbdr and kbd.raw are
			 * single words the reader samples once at the top of
			 * a read, and flushkbdline goes through the queue's
			 * own locking. The worst case is a reader part way
			 * through a line when raw mode arrives, which is what
			 * flushkbdline is for.
			 */
			/*
			 * A /dev/keyboard reader takes the LOCAL keyboard
			 * for itself -- see the Qkeyboard write case -- and
			 * leaves the console alone. It used to put the
			 * console into raw mode as well, so a shell reading
			 * /dev/cons and a login screen reading /dev/keyboard
			 * drained the same queue byte by byte: every
			 * keystroke went to whichever read happened to be
			 * waiting, and neither side got a whole word.
			 */
			kbd.kbdr++;
		}
		break;

	case Qscancode:
		qlock(&kbd.q);
		if(kscanq || !kscanid) {
			qunlock(&kbd.q);
			c->flag &= ~COPEN;
			if(kscanq)
				error(Einuse);
			else
				error(Ebadarg);
		}
		kscanq = qopen(256, 0, nil, nil);
		qunlock(&kbd.q);
		break;

	case Qkprint:
		if((omode & 3) != OWRITE) {
			wlock(&kprintq.rw);
			if(kprintq.q != nil){
				wunlock(&kprintq.rw);
				error(Einuse);
			}
			kprintq.q = qopen(32*1024, Qcoalesce, nil, nil);
			if(kprintq.q == nil){
				wunlock(&kprintq.rw);
				error(Enomem);
			}
			qnoblock(kprintq.q, 1);
			wunlock(&kprintq.rw);
			c->iounit = qiomaxatomic;
		}
		break;
	}
	poperror();
	return c;
}

static QLock heaptypesl;	/* one reader of heaptypes at a time: its text is on the channel */

static void
consclose(Chan *c)
{
	if((c->flag&COPEN) == 0)
		return;

	switch((ulong)c->qid.path){
	case Qconsctl:
		/* last close of control file turns off raw */
		qlock(&kbd.q);
		if(--kbd.ctl == 0)
			kbd.raw = 0;
		qunlock(&kbd.q);
		break;

	case Qkeyboard:
		if(c->mode != OWRITE)
			--kbd.kbdr;	/* a single word; see the open side for why no lock */
		break;

	case Qscancode:
		qlock(&kbd.q);
		if(kscanq) {
			qfree(kscanq);
			kscanq = 0;
		}
		qunlock(&kbd.q);
		break;

	case Qkprint:
		wlock(&kprintq.rw);
		qfree(kprintq.q);
		kprintq.q = nil;
		wunlock(&kprintq.rw);
		break;

	case Qheaptypes:
		qlock(&heaptypesl);
		free(c->aux);
		c->aux = nil;
		qunlock(&heaptypesl);
		break;
	}
}


/*
 * Probe (probe/native-stall): waits longer than 20 ms, noted where they
 * end and listed after /dev/sysstat's cores. Not for master.
 */
typedef struct Late Late;
struct Late {
	char	what[8];
	char	text[16];
	ulong	pid;
	uvlong	us;
	int	cpu;
	ulong	at;
};
static Late	lateev[32];
static ulong	nlate;
static Lock	latelk;

uvlong
probeus(uvlong t0)
{
	uvlong t;

	t = fastticks(nil);
	if(t < t0)
		return 0;
	return fastticks2ns(t - t0) / 1000;
}

typedef struct Latekind Latekind;
struct Latekind {
	char	what[8];
	ulong	n;
	uvlong	total, max;
};
static Latekind	latekind[16];

typedef struct Ptev Ptev;
struct Ptev {
	uvlong	t;
	ulong	arg;
	int	code;
	int	cpu;
};
enum { Nptev = 4096 };
static Ptev	ptev[Nptev];
static ulong	nptev;
static Lock	ptlk;

void
probetrace(int code, ulong arg)
{
	Ptev *e;

	ilock(&ptlk);
	e = &ptev[nptev++ % Nptev];
	e->t = fastticks(nil);
	e->code = code;
	e->arg = arg;
	e->cpu = m->machno;
	iunlock(&ptlk);
}

static long
ptread(void *buf, long n, vlong offset)
{
	char *p;
	long l, r;
	ulong k, first, last;
	Ptev *e;

	p = malloc(Nptev*40);
	if(p == nil)
		error(Enomem);
	l = 0;
	ilock(&ptlk);
	last = nptev;
	first = last > Nptev ? last - Nptev : 0;
	iunlock(&ptlk);
	for(k = first; k < last; k++){
		e = &ptev[k % Nptev];
		l += snprint(p+l, Nptev*40-l, "%llud %d %lud %d\n", fastticks2ns(e->t)/1000, e->code, e->arg, e->cpu);
	}
	if(waserror()){
		free(p);
		nexterror();
	}
	r = readstr(offset, buf, n, p);
	poperror();
	free(p);
	return r;
}

void
notelate(char *what, ulong pid, char *text, uvlong us)
{
	Late *l;
	Latekind *k;
	int i;

	ilock(&latelk);
	for(i = 0; i < nelem(latekind); i++){
		k = &latekind[i];
		if(k->what[0] == 0)
			strncpy(k->what, what, sizeof(k->what)-1);
		if(strcmp(k->what, what) == 0){
			k->n++;
			k->total += us;
			if(us > k->max)
				k->max = us;
			break;
		}
	}
	/* a reader waiting for its client is idle, not late: counted, not listed */
	if(strcmp(what, "exread") == 0 || strcmp(what, "sslhdr") == 0){
		iunlock(&latelk);
		return;
	}
	l = &lateev[nlate % nelem(lateev)];
	strncpy(l->what, what, sizeof(l->what)-1);
	l->what[sizeof(l->what)-1] = 0;
	strncpy(l->text, text != nil ? text : "", sizeof(l->text)-1);
	l->text[sizeof(l->text)-1] = 0;
	l->pid = pid;
	l->us = us;
	l->cpu = m->machno;
	l->at = MACHP(0)->ticks;
	nlate++;
	iunlock(&latelk);
}

static long
consread(Chan *c, void *buf, long n, vlong offset)
{
	int l;
	Osenv *o;
	int ch, eol, i;
	uchar c1;
	char *p, tmp[128];
	char *cbuf = buf;

	if(n <= 0)
		return n;
	o = up->env;
	switch((ulong)c->qid.path){
	case Qdir:
		return devdirread(c, buf, n, consdir, nelem(consdir), devgen);
	case Qsysctl:
		return readstr(offset, buf, n, VERSION);
	case Qkeyboard:
		return qread(kbdrawq, buf, n);
	case Qkeyboards:
		return kbdsread(c, buf, n);
	case Qcons:
		/*
		 * kbd.q is NOT held across the blocking reads below.
		 *
		 * Upstream holds it for the whole call, which on this board
		 * means for ever: the serial shell sits in this read at its
		 * prompt, and every other path that takes kbd.q -- closing
		 * /dev/keyboard when a window exits, consctl's rawon/rawoff
		 * as an editor starts -- blocked behind it. An exiting
		 * window then hung in consclose holding its namespace, and
		 * the whole desktop piled up in findmount behind THAT. The
		 * lock guards the line buffer, so it is taken only while
		 * the line buffer is touched.
		 */
		if(kbd.raw) {
			if(qcanread(lineq))
				n = qread(lineq, buf, n);
			else {
				/* read as much as possible */
				do {
					i = qread(kbdq, cbuf, n);
					cbuf += i;
					n -= i;
				} while(n>0 && qcanread(kbdq));
				n = cbuf - (char*)buf;
			}
			return n;
		}
		qlock(&kbd.q);
		if(waserror()) {
			qunlock(&kbd.q);
			nexterror();
		}
		{
			while(!qcanread(lineq)) {
				qunlock(&kbd.q);
				qread(kbdq, &c1, 1);
				qlock(&kbd.q);
				ch = c1;
				kbd.line[kbd.x] = ch;
				eol = 0;
				switch(ch){
				case '\b':
					/*
					 * A character, not a byte: the line holds
					 * UTF-8, and erasing one byte of a
					 * character outside ASCII left the rest of
					 * it, which read as U+FFFD.
					 */
					while(kbd.x > 0){
						kbd.x--;
						if((kbd.line[kbd.x] & 0xC0) != 0x80)
							break;
					}
					break;
				case 0x15:
					kbd.x = 0;
					break;
				case '\n':
				case 0x04:
					eol = 1;
				default:
					kbd.line[kbd.x++] = ch;
					break;
				}
				if(kbd.x == sizeof(kbd.line) || eol) {
					if(ch == 0x04)
						kbd.x--;
					qwrite(lineq, kbd.line, kbd.x);
					kbd.x = 0;
				}
			}
			n = qread(lineq, buf, n);
		}
		qunlock(&kbd.q);
		poperror();
		return n;

	case Qscancode:
		if(offset == 0)
			return readstr(0, buf, n, kscanid);
		else
			return qread(kscanq, buf, n);

	case Qtime:
		snprint(tmp, sizeof(tmp), "%.lld", osusectime());
		return readstr(offset, buf, n, tmp);

	case Qhostowner:
		return readstr(offset, buf, n, eve);

	case Quser:
		return readstr(offset, buf, n, o->user);

	case Qjit:
		snprint(tmp, sizeof(tmp), "%d", cflag);
		return readstr(offset, buf, n, tmp);

	case Qstrictlink:
		snprint(tmp, sizeof(tmp), "%d", strictlink);
		return readstr(offset, buf, n, tmp);

#ifdef CHAOS
	case Qchaos:
		return chaosread(buf, n, offset);
#endif

	case Qnull:
		return 0;

	case Qmsec:
		return readnum(offset, buf, n, TK2MS(MACHP(0)->ticks), NUMSIZE);

	case Qsysname:
		if(sysname == nil)
			return 0;
		return readstr(offset, buf, n, sysname);

	case Qnotquiterandom:
		genrandom(buf, n);
		return n;

	case Qrandom:
		return randomread(buf, n);

	case Qhwrandom:
		return hwrandomread(buf, n);

	case Qhwrandomboot:
		return hwrandombootread(buf, n, offset);

	case Qmemory:
		return poolread(buf, n, offset);

	/*
	 * The main pool's live blocks summed by the PC that allocated
	 * them, largest first (alloc.c pooltagsread). /dev/memory says a
	 * pool is filling; this says who is filling it.
	 */
	case Qmemtags:
		return pooltagsread(buf, n, offset);

	/*
	 * The heap's objects, as memtags is the main pool's blocks: the
	 * reader's VM's live objects by type and the module that declared
	 * it (libinterp/heapaudit.c). Made at offset 0; the later reads of
	 * the same open take the same text.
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
		n = readstr(offset, buf, n, c->aux);
		poperror();
		qunlock(&heaptypesl);
		return n;

	/*
	 * One line per running core: its tick count, how many clock
	 * interrupts it has taken and how many Timer callbacks it has
	 * run. Plan 9's #c/sysstat is the precedent; the fields are
	 * labelled here because the reader is a person at a serial
	 * console or a shell script, not a program with the layout
	 * compiled in.
	 *
	 * The tick count is the one that earns the file its place. A
	 * core whose clock interrupt arrives but whose hzclock never runs
	 * -- cores 1-3 of the bcm2837 port, for months -- shows intrs
	 * climbing and ticks frozen, and nothing else in the system can
	 * tell the two apart from outside. osinit reads this twice at
	 * boot and reports which cores' clocks move.
	 */
	case Qprobetrace:
		return ptread(buf, n, offset);

	case Qsysstat:
		p = malloc(READSTR);
		if(p == nil)
			error(Enomem);
		l = 0;
		for(i = 0; i < conf.nmach; i++){
			if((active.machs & (1<<i)) == 0)
				continue;
			l += snprint(p+l, READSTR-l, "cpu%d ticks %lud idle %lud intrs %lud timers %lud\n",
				i, MACHP(i)->ticks, MACHP(i)->idleticks, intrcount[i], fcallcount[i]);
		}
		{
			ulong k, first;
			Late *e;

			ilock(&latelk);
			first = nlate > nelem(lateev) ? nlate - nelem(lateev) : 0;
			l += snprint(p+l, READSTR-l, "late %lud\n", nlate);
			for(k = 0; k < nelem(latekind) && latekind[k].what[0]; k++)
				l += snprint(p+l, READSTR-l, "latekind %s n %lud total %llud max %llud us\n",
					latekind[k].what, latekind[k].n, latekind[k].total, latekind[k].max);
			for(k = first; k < nlate && l < READSTR-128; k++){
				e = &lateev[k % nelem(lateev)];
				l += snprint(p+l, READSTR-l, "late %s %lud %s %llud us cpu%d at %lud\n",
					e->what, e->pid, e->text, e->us, e->cpu, e->at);
			}
			iunlock(&latelk);
		}
		if(waserror()){
			free(p);
			nexterror();
		}
		n = readstr(offset, buf, n, p);
		poperror();
		free(p);
		return n;

	case Qdrivers:
		p = malloc(READSTR);
		if(p == nil)
			error(Enomem);
		l = 0;
		for(i = 0; devtab[i] != nil; i++)
			l += snprint(p+l, READSTR-l, "#%C %s\n", devtab[i]->dc,  devtab[i]->name);
		if(waserror()){
			free(p);
			nexterror();
		}
		n = readstr(offset, buf, n, p);
		free(p);
		poperror();
		return n;

	case Qklog:
		return qread(klogq, buf, n);

	case Qkprint:
		rlock(&kprintq.rw);
		if(waserror()){
			runlock(&kprintq.rw);
			nexterror();
		}
		n = qread(kprintq.q, buf, n);
		poperror();
		runlock(&kprintq.rw);
		return n;

	default:
		print("consread %llud\n", c->qid.path);
		error(Egreg);
	}
	return -1;		/* never reached */
}

static long
conswrite(Chan *c, void *va, long n, vlong offset)
{
	vlong t, us;
	long l, bp;
	char *a = va;
	Cmdbuf *cb;
	Cmdtab *ct;
	char buf[256];
	int x;

	switch((ulong)c->qid.path){
	case Qcons:
		/*
		 * Can't page fault in putstrn, so copy the data locally.
		 */
		l = n;
		while(l > 0){
			bp = l;
			if(bp > sizeof buf)
				bp = sizeof buf;
			memmove(buf, a, bp);
			putstrn0(a, bp, 1);
			a += bp;
			l -= bp;
		}
		break;

	case Qconsctl:
		if(n >= sizeof(buf))
			n = sizeof(buf)-1;
		strncpy(buf, a, n);
		buf[n] = 0;
		for(a = buf; a;){
			if(strncmp(a, "rawon", 5) == 0){
				qlock(&kbd.q);
				flushkbdline(kbdq);
				kbd.raw = 1;
				qunlock(&kbd.q);
			} else if(strncmp(a, "rawoff", 6) == 0){
				qlock(&kbd.q);
				kbd.raw = 0;
				kbd.x = 0;
				qunlock(&kbd.q);
			} else if(strncmp(a, "kbd attach ", 11) == 0 ||
				  strncmp(a, "kbd detach ", 11) == 0){
				/* the rest of the line is the keyboard's */
				kbdctl(a);
				break;
			}
			if(a = strchr(a, ' '))
				a++;
		}
		break;

	case Qkeyboard:
		/*
		 * Keys written here come from the local keyboard driver.
		 * While something holds /dev/keyboard open for reading --
		 * a login screen, a window system -- they are ITS keys,
		 * delivered whole and raw on their own queue. With no such
		 * reader they feed the console as they always did, so a
		 * machine with no GUI still types at its shell. Serial
		 * input never comes through here: it belongs to the
		 * console regardless, which is what keeps a serial session
		 * from typing into somebody's password field.
		 */
		kbdtyped(Kbdhard);
		if(kbd.kbdr > 0){
			qproduce(kbdrawq, a, n);
			break;
		}
		for(x=0; x<n; ) {
			Rune r;
			x += chartorune(&r, &a[x]);
			kbdputc(kbdq, r);
		}
		break;

	case Qkbdin:
		/*
		 * Keys from a keyboard on the screen: delivered as the
		 * local keyboard's are, marked in /dev/keyboards as typed
		 * by a screen keyboard.
		 */
		kbdtyped(Kbdsoft);
		if(kbd.kbdr > 0){
			qproduce(kbdrawq, a, n);
			break;
		}
		for(x=0; x<n; ) {
			Rune r;
			x += chartorune(&r, &a[x]);
			kbdputc(kbdq, r);
		}
		break;
	
	case Qtime:
		if(n >= sizeof(buf))
			n = sizeof(buf)-1;
		strncpy(buf, a, n);
		buf[n] = 0;
		us = strtoll(buf, 0, 0);
		todset(us * 1000LL, 0, 0);
		t = us / 1000000;
#ifdef FWRTC
		rtcset((u32int)t);	/* a clock worth setting is worth keeping */
#endif
		break;

	case Qhostowner:
		if(!iseve())
			error(Eperm);
		if(offset != 0 || n >= sizeof(buf))
			error(Ebadarg);
		memmove(buf, a, n);
		buf[n] = '\0';
		if(n > 0 && buf[n-1] == '\n')
			buf[--n] = 0;
		if(n <= 0)
			error(Ebadarg);
		renameuser(eve, buf);
		renameproguser(eve, buf);
		kstrdup(&eve, buf);
		kstrdup(&up->env->user, buf);
		break;

	case Quser:
		if(!iseve())
			error(Eperm);
		if(offset != 0)
			error(Ebadarg);
		if(n <= 0 || n >= sizeof(buf))
			error(Ebadarg);
		strncpy(buf, a, n);
		buf[n] = 0;
		if(buf[n-1] == '\n')
			buf[n-1] = 0;
		kstrdup(&up->env->user, buf);
		break;

#ifdef CHAOS
	case Qchaos:
		return chaoswrite(va, n);
#endif

	case Qjit:
		if(n >= sizeof(buf))
			n = sizeof(buf)-1;
		strncpy(buf, va, n);
		buf[n] = '\0';
		x = atoi(buf);
		if(x < 0 || x > 9)
			error(Ebadarg);
		cflag = x;
		return n;

	case Qstrictlink:
		/*
		 * Modules are linked by their type digests alone from now on
		 * (libinterp/link.c).  One way: init sets it when the card
		 * has a strictlink file, and nothing that runs later can
		 * take it back.
		 */
		if(!iseve())
			error(Eperm);
		if(n >= sizeof(buf))
			n = sizeof(buf)-1;
		strncpy(buf, va, n);
		buf[n] = '\0';
		if(buf[0] != '1' || (buf[1] != '\0' && buf[1] != '\n'))
			error("strictlink: only 1; it stays set until the machine restarts");
		strictlink = 1;
		return n;

	case Qnull:
		break;

	case Qsysname:
		if(offset != 0)
			error(Ebadarg);
		if(n <= 0 || n >= sizeof(buf))
			error(Ebadarg);
		strncpy(buf, a, n);
		buf[n] = 0;
		if(buf[n-1] == '\n')
			buf[n-1] = 0;
		kstrdup(&sysname, buf);
		break;

	case Qsysctl:
		if(!iseve())
			error(Eperm);
		cb = parsecmd(a, n);
		if(waserror()){
			free(cb);
			nexterror();
		}
		ct = lookupcmd(cb, sysctlcmd, nelem(sysctlcmd));
		switch(ct->index){
		case CMreboot:
			reboot();
			break;
		case CMtryboot:
			tryboot();
			break;
		case CMbooted:
			booted();
			break;
		case CMhalt:
			halt();
			break;
		case CMpanic:
			panic("sysctl");
		case CMconsole:
			consoleprint = strcmp(cb->f[1], "off") != 0;
			break;
		case CMbroken:
			keepbroken = 1;
			break;
		case CMnobroken:
			keepbroken = 0;
			break;
		case CMcnsamode:
			if(strcmp(cb->f[1], "on") != 0)
				error("cnsamode: only on; it is off until the machine restarts");
			lock(&cnsalk);
			if(cnsaasked && !cnsastrict){
				unlock(&cnsalk);
				error("cnsamode: too late, an authentication has already run without it");
			}
			cnsastrict = 1;
			unlock(&cnsalk);
			break;
		}
		poperror();
		free(cb);
		break;

	default:
		print("conswrite: %llud\n", c->qid.path);
		error(Egreg);
	}
	return n;
}

Dev consdevtab = {
	'c',
	"cons",

	devreset,
	consinit,
	devshutdown,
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
	devwstat,
};

static	ulong	randn;

/*
 * nrand's seed: port numbers and TCP sequence numbers, not secrets --
 * nrand is an LCG over the clock, as upstream's is. So it must never
 * wait: it used to read the pool, which on a machine with no entropy
 * source (os/port/random.c) now waits for ever, and the first network
 * conversation would have waited with it. The generator if it has a
 * word, and the clock with it either way.
 */
static void
seedrand(void)
{
	ulong r;

	r = 0;
	if(rnghw((uchar*)&r, sizeof(r)) < 0)
		r = 0;
	randn = r ^ (ulong)fastticks(nil);
	if(randn == 0)
		randn = 1;
}

int
nrand(int n)
{
	if(randn == 0)
		seedrand();
	randn = randn*1103515245 + 12345 + MACHP(0)->ticks;
	return (randn>>16) % n;
}

int
rand(void)
{
	nrand(1);
	return randn;
}

ulong
truerand(void)
{
	ulong x;

	randomread(&x, sizeof(x));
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
