/*
 * #H -- a board's Bluetooth controllers as files (#1330):
 *
 *	#H/hci0/data	one whole HCI packet per read and per write, its
 *			H4 type byte first; the device frames them
 *	#H/hci0/ctl	baud N | reset | power on | power off
 *	#H/hci0/status	key value lines
 *
 * The radio's UART is driven by its board's PhysUart, as #t drives a
 * serial port, and through the same machinery: devuart.c's Uart, its
 * staging and queues (uart.h). What this adds is the framing, and that
 * the UART is the radio's alone: it is not in #t's table, nothing can
 * change its line settings, and hardware flow control is on whenever
 * it is open, as the radio needs (at 3 Mbaud a 16-byte FIFO overruns
 * within one event without it). Which UART, and whether the board can
 * switch the radio, is the board's hcitransports[] (hci.h).
 *
 * H4 cannot find its place again once a byte is lost. A type byte
 * that is none, or a byte the UART says it dropped (an overrun, a
 * framing error, no room), is counted, and data's reads are refused
 * from then on until ctl's "reset": that empties both directions and,
 * where the board can, switches the radio off and on. When to reset,
 * and the controller's own reset and firmware after it, are bt9p's.
 *
 * data is open to one at a time, so that a second bt9p or a stray cat
 * cannot take half the packets.
 */
#include	"u.h"
#include	"../port/lib.h"
#include	"mem.h"
#include	"dat.h"
#include	"fns.h"
#include	"io.h"
#include	"../port/error.h"

#include	"../port/uart.h"
#include	"../port/hci.h"

enum
{
	Qtopdir,
	Qdir,
	Qdata,
	Qctl,
	Qstatus,

	/* H4 packet types */
	Tcmd	= 1,
	Tacl	= 2,
	Tsco	= 3,
	Tevent	= 4,
	Tiso	= 5,

	Maxhdr	= 5,			/* type byte and ACL's or ISO's header */
	Maxpkt	= Maxhdr + 0xFFFF,	/* ACL's 16-bit length */
	Rbuf	= 4096,

	Radiobaud = 115200,		/* the controller's rate out of reset */
};

#define	QID(i, t)	(((i)<<8)|(t))
#define	QTYPE(q)	((ulong)(q).path & 0xFF)
#define	QDEV(q)		((ulong)(q).path >> 8)

typedef struct Hci Hci;
struct Hci
{
	Hcitransport*	t;
	Uart*		u;

	QLock	ql;		/* opens, ctl */
	int	dataopen;
	ulong	opens;		/* data's opens and hangups: a Chan's aux is its open's */
	int	poweron;

	QLock	rl;		/* one reader at a time */
	Lock	lk;		/* the packet, against a reset */
	uchar*	pkt;		/* what has been read: a packet's start, and after a reset perhaps more */
	int	have;
	uchar*	rbuf;		/* what one qread brings */
	ulong	rgen;		/* the open or reset the packet belongs to */
	ulong	gen;		/* opens and resets so far */
	int	resetting;	/* what qread brings now is from before the reset */
	ulong	nreset;		/* ctl's resets */
	int	lost;		/* framing lost: reads refused until reset */
	ulong	uerr;		/* the UART's error counts at the last reset */

	QLock	wl;

	ulong	rx, tx;
	ulong	badtype;
	ulong	refused;	/* writes that were not one packet */
};

static Hci*	hcis;
static int	nhci;

static char Elost[] = "HCI framing lost: write reset to ctl";
static char Enopower[] = "not on this board";

/*
 * The header's length, after the type byte, or -1 for a type that is
 * none; and the body's length, from a whole header.
 */
static int
hdrlen(int type)
{
	switch(type){
	case Tcmd:	return 3;
	case Tacl:	return 4;
	case Tsco:	return 3;
	case Tevent:	return 2;
	case Tiso:	return 4;
	}
	return -1;
}

static int
bodylen(uchar *p)
{
	switch(p[0]){
	case Tcmd:	return p[3];
	case Tacl:	return p[3] | p[4]<<8;
	case Tsco:	return p[3];
	case Tevent:	return p[2];
	case Tiso:	return (p[3] | p[4]<<8) & 0x3FFF;
	}
	return -1;
}

static ulong
uarterrs(Uart *u)
{
	return u->ferr + u->oerr + u->perr + u->berr + u->serr;
}

/*
 * At the first attach, not at reset: the arm64 kernels run no
 * chandevreset() (os/arm64/main.c names each reset it needs), and a
 * device most boards do not have is not named there.
 */
static void
hciinit(void)
{
	int i;
	Hci *h;
	Uart *u;
	int n;
	static QLock ql;
	static int done;

	qlock(&ql);
	if(done){
		qunlock(&ql);
		return;
	}
	for(n = 0; hcitransports[n].name != nil; n++)
		;
	hcis = malloc((n+1)*sizeof(Hci));
	if(hcis == nil)
		panic("hciinit: no memory");
	for(i = 0; i < n; i++){
		h = &hcis[i];
		h->t = &hcitransports[i];
		u = nil;
		if(h->t->phys->pnp != nil)
			u = h->t->phys->pnp();
		if(u == nil){
			print("#H: %s: no UART\n", h->t->name);
			continue;
		}
		u->dev = i;
		if(u->baud == 0)
			u->baud = Radiobaud;
		h->u = u;
		h->poweron = h->t->power != nil;	/* the firmware leaves it on */
	}
	nhci = n;
	done = 1;
	qunlock(&ql);
}

static int
hcigen(Chan *c, char*, Dirtab*, int, int s, Dir *dp)
{
	Qid q;
	Hci *h;
	int i;

	if(s == DEVDOTDOT){
		mkqid(&q, QID(0, Qtopdir), 0, QTDIR);
		devdir(c, q, "#H", 0, eve, 0555, dp);
		return 1;
	}
	if(QTYPE(c->qid) == Qtopdir){
		if(s >= nhci)
			return -1;
		mkqid(&q, QID(s, Qdir), 0, QTDIR);
		devdir(c, q, hcis[s].t->name, 0, eve, 0555, dp);
		return 1;
	}
	i = QDEV(c->qid);
	h = &hcis[i];
	switch(s){
	case 0:
		mkqid(&q, QID(i, Qdata), 0, QTFILE);
		devdir(c, q, "data", 0, eve, 0660, dp);
		return 1;
	case 1:
		mkqid(&q, QID(i, Qctl), 0, QTFILE);
		devdir(c, q, "ctl", 0, eve, 0660, dp);
		return 1;
	case 2:
		mkqid(&q, QID(i, Qstatus), 0, QTFILE);
		devdir(c, q, "status", 0, eve, 0444, dp);
		return 1;
	}
	USED(h);
	return -1;
}

static Chan*
hciattach(char *spec)
{
	hciinit();
	return devattach('H', spec);
}

static Walkqid*
hciwalk(Chan *c, Chan *nc, char **name, int nname)
{
	return devwalk(c, nc, name, nname, nil, 0, hcigen);
}

static int
hcistat(Chan *c, uchar *db, int n)
{
	return devstat(c, db, n, nil, 0, hcigen);
}

static Chan*
hciopen(Chan *c, int omode)
{
	Hci *h;
	Uart *u;

	c = devopen(c, omode, nil, 0, hcigen);
	if(QTYPE(c->qid) != Qdata)
		return c;
	h = &hcis[QDEV(c->qid)];
	u = h->u;
	qlock(&h->ql);
	if(waserror()){
		qunlock(&h->ql);
		c->flag &= ~COPEN;
		nexterror();
	}
	if(u == nil)
		error(Enodev);
	if(h->dataopen)
		error(Einuse);
	/*
	 * After a hangup the last opener's reader and writer may still
	 * be on their way out of qread and qwrite (the hangup closed the
	 * queues under them): they leave before the queues open again,
	 * so nothing of the new open's line reaches them.
	 */
	qlock(&h->rl);
	qunlock(&h->rl);
	qlock(&h->wl);
	qunlock(&h->wl);
	if(h->pkt == nil){
		h->pkt = malloc(Maxpkt);
		h->rbuf = malloc(Rbuf);
		if(h->pkt == nil || h->rbuf == nil){
			free(h->pkt);
			free(h->rbuf);
			h->pkt = h->rbuf = nil;
			error(Enomem);
		}
	}
	/* the radio's line, whatever it was left at, and its flow control */
	u->bits = 8;
	u->stop = 1;
	u->parity = 'n';
	u->modem = 1;
	if(uartenable(u) == nil)
		error(Enodev);
	(*u->phys->modemctl)(u, 1);
	h->dataopen = 1;
	c->aux = (void*)(uintptr)++h->opens;
	lock(&h->lk);
	h->have = 0;
	h->lost = 0;
	h->gen++;
	h->uerr = uarterrs(u);
	unlock(&h->lk);
	qunlock(&h->ql);
	poperror();
	c->iounit = qiomaxatomic;
	return c;
}

/* data's line closed, under ql: by its close, or by ctl's hangup */
static void
hcishut(Hci *h)
{
	Uart *u;

	u = h->u;
	qclose(u->iq);
	u->ir = u->iw = u->istage;
	qclose(u->oq);
	uartdisable(u);
	h->dataopen = 0;
}

static void
hciclose(Chan *c)
{
	Hci *h;

	if((c->flag & COPEN) == 0 || QTYPE(c->qid) != Qdata)
		return;
	h = &hcis[QDEV(c->qid)];
	qlock(&h->ql);
	if((uintptr)c->aux == h->opens)	/* not hung up */
		hcishut(h);
	qunlock(&h->ql);
}

/*
 * One whole packet. What has been read is kept across reads, so an
 * interrupted read loses nothing. A reset (gen) discards it; what a
 * read brings while the reset empties the line is from before it and
 * is dropped too, and what comes after is the start of a new packet.
 * A read asks for no more than the packet it is reading needs, but the
 * first after a reset may bring the start of more than one, so what is
 * past the packet delivered is kept for the next read.
 */
static long
hciread1(Hci *h, uchar *buf, long n)
{
	Uart *u;
	char *err;
	long need, m, hl, total;

	u = h->u;
	for(;;){
		err = nil;
		need = 0;
		total = -1;
		lock(&h->lk);
		if(h->rgen != h->gen){
			h->rgen = h->gen;
			h->have = 0;
		}
		if(!h->lost && uarterrs(u) != h->uerr)
			h->lost = 1;
		if(!h->lost && h->have > 0 && hdrlen(h->pkt[0]) < 0){
			h->badtype++;
			h->lost = 1;
		}
		if(h->lost)
			err = Elost;
		else if(h->have == 0)
			need = 1;
		else{
			hl = 1 + hdrlen(h->pkt[0]);
			if(h->have < hl)
				need = hl - h->have;
			else{
				total = hl + bodylen(h->pkt);
				if(h->have < total)
					need = total - h->have;
			}
		}
		if(err == nil && need == 0){
			if(n < total)
				err = "read buffer shorter than the packet";
			else{
				memmove(buf, h->pkt, total);
				h->have -= total;
				memmove(h->pkt, h->pkt + total, h->have);
				h->rx++;
				u->nread += total;
			}
		}
		unlock(&h->lk);
		if(err != nil)
			error(err);
		if(need == 0)
			return total;
		if(need > Rbuf)
			need = Rbuf;
		m = qread(u->iq, h->rbuf, need);
		if(m <= 0)
			return 0;		/* hung up */
		lock(&h->lk);
		if(!h->resetting){
			if(h->rgen != h->gen){
				h->rgen = h->gen;
				h->have = 0;
			}
			memmove(h->pkt + h->have, h->rbuf, m);
			h->have += m;
		}
		unlock(&h->lk);
	}
}

static long
hcistatus(Hci *h, void *buf, long n, vlong off)
{
	Uart *u;
	char *s, *p, *e;
	char *pw;

	u = h->u;
	s = malloc(READSTR);
	if(s == nil)
		error(Enomem);
	if(h->t->power == nil)
		pw = "fixed";
	else if(h->poweron)
		pw = "on";
	else
		pw = "off";
	p = s;
	e = s + READSTR;
	p = seprint(p, e, "transport %s\n", h->t->phys->name);
	p = seprint(p, e, "baud %d\n", u->baud);
	p = seprint(p, e, "clock %lud\n", u->freq);
	p = seprint(p, e, "flow %s\n", u->modem ? "on" : "off");
	p = seprint(p, e, "power %s\n", pw);
	p = seprint(p, e, "open %d\n", h->dataopen);
	p = seprint(p, e, "lost %d\n", h->lost);
	p = seprint(p, e, "rx %lud\n", h->rx);
	p = seprint(p, e, "tx %lud\n", h->tx);
	p = seprint(p, e, "badtype %lud\n", h->badtype);
	p = seprint(p, e, "refused %lud\n", h->refused);
	p = seprint(p, e, "framing %d\n", u->ferr);
	p = seprint(p, e, "parity %d\n", u->perr);
	p = seprint(p, e, "overrun %d\n", u->oerr);
	p = seprint(p, e, "dropped %d\n", u->berr + u->serr);
	p = seprint(p, e, "held %lud\n", u->nhold);
	seprint(p, e, "resets %lud\n", h->nreset);
	n = readstr(off, buf, n, s);
	free(s);
	return n;
}

static long
hciread(Chan *c, void *buf, long n, vlong off)
{
	Hci *h;

	if(c->qid.type & QTDIR)
		return devdirread(c, buf, n, nil, 0, hcigen);
	h = &hcis[QDEV(c->qid)];
	switch(QTYPE(c->qid)){
	case Qdata:
		if((uintptr)c->aux != h->opens)
			error(Ehungup);
		qlock(&h->rl);
		if(waserror()){
			qunlock(&h->rl);
			nexterror();
		}
		n = hciread1(h, buf, n);
		if((uintptr)c->aux != h->opens)
			error(Ehungup);	/* hung up while it read */
		qunlock(&h->rl);
		poperror();
		return n;
	case Qctl:
		return 0;
	case Qstatus:
		if(h->u == nil)
			error(Enodev);
		return hcistatus(h, buf, n, off);
	}
	error(Egreg);
	return 0;
}

/* a write is one packet, whole */
static int
ispacket(uchar *p, long n)
{
	int hl;

	if(n < 1)
		return 0;
	hl = hdrlen(p[0]);
	if(hl < 0 || p[0] == Tevent)	/* events are the controller's */
		return 0;
	if(n < 1 + hl)
		return 0;
	return n == 1 + hl + bodylen(p);
}

static void
hcipower(Hci *h, int on)
{
	(*h->t->power)(on);
	h->poweron = on;
}

static void
hcictl(Hci *h, char *cmd)
{
	Uart *u;
	Cmdbuf *cb;
	long b;

	u = h->u;
	cb = parsecmd(cmd, strlen(cmd));
	if(waserror()){
		free(cb);
		nexterror();
	}
	if(cb->nf == 2 && strcmp(cb->f[0], "baud") == 0){
		b = strtol(cb->f[1], nil, 10);
		if(b <= 0)
			error(Ebadarg);
		if(u->enabled){
			snprint(up->genbuf, sizeof up->genbuf, "b%ld", b);
			if(uartctl(u, up->genbuf) < 0)
				error(Ebadarg);
		}else
			u->baud = b;
	}else if(cb->nf == 1 && strcmp(cb->f[0], "reset") == 0){
		/*
		 * Empty both ways. The radio out of reset is at its own
		 * rate, so the line goes back to it when it is switched.
		 */
		lock(&h->lk);
		h->resetting = 1;
		h->gen++;
		unlock(&h->lk);
		if(u->enabled){
			qflush(u->oq);
			qflush(u->iq);
		}
		if(h->t->power != nil){
			hcipower(h, 0);
			tsleep(&up->sleep, return0, 0, 50);
			if(u->enabled){
				snprint(up->genbuf, sizeof up->genbuf, "b%d", Radiobaud);
				uartctl(u, up->genbuf);
			}else
				u->baud = Radiobaud;
			hcipower(h, 1);
		}
		/* what the UART staged before the flush reaches iq at its next tick */
		tsleep(&up->sleep, return0, 0, 50);
		if(u->enabled)
			qflush(u->iq);
		lock(&h->lk);
		h->uerr = uarterrs(u);
		h->lost = 0;
		h->gen++;
		h->resetting = 0;
		unlock(&h->lk);
		h->nreset++;
	}else if(cb->nf == 1 && strcmp(cb->f[0], "hangup") == 0){
		/*
		 * data's opener let go of, whether or not it has: its reads
		 * and writes fail from now on and data can be opened again.
		 * A dead bt9p's descriptor stays open until the collector
		 * frees what holds it, which can be a long time.
		 */
		if(h->dataopen){
			h->opens++;
			hcishut(h);
		}
	}else if(cb->nf == 2 && strcmp(cb->f[0], "power") == 0){
		if(h->t->power == nil)
			error(Enopower);
		if(strcmp(cb->f[1], "on") == 0)
			hcipower(h, 1);
		else if(strcmp(cb->f[1], "off") == 0)
			hcipower(h, 0);
		else
			error(Ebadarg);
	}else
		error(Ebadctl);
	free(cb);
	poperror();
}

static long
hciwrite(Chan *c, void *buf, long n, vlong)
{
	Hci *h;
	char *cmd;

	if(c->qid.type & QTDIR)
		error(Eperm);
	h = &hcis[QDEV(c->qid)];
	if(h->u == nil)
		error(Enodev);
	switch(QTYPE(c->qid)){
	case Qdata:
		if((uintptr)c->aux != h->opens)
			error(Ehungup);
		if(!ispacket(buf, n)){
			h->refused++;
			error("not one HCI packet");
		}
		qlock(&h->wl);
		if(waserror()){
			qunlock(&h->wl);
			nexterror();
		}
		n = qwrite(h->u->oq, buf, n);
		h->tx++;
		qunlock(&h->wl);
		poperror();
		return n;
	case Qctl:
		cmd = malloc(n+1);
		if(cmd == nil)
			error(Enomem);
		memmove(cmd, buf, n);
		cmd[n] = 0;
		qlock(&h->ql);
		if(waserror()){
			qunlock(&h->ql);
			free(cmd);
			nexterror();
		}
		hcictl(h, cmd);
		qunlock(&h->ql);
		poperror();
		free(cmd);
		return n;
	}
	error(Eperm);
	return 0;
}

Dev hcidevtab = {
	'H',
	"hci",

	devreset,
	devinit,
	devshutdown,
	hciattach,
	hciwalk,
	hcistat,
	hciopen,
	devcreate,
	hciclose,
	hciread,
	devbread,
	hciwrite,
	devbwrite,
	devremove,
	devwstat,
};
