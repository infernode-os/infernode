/*
 * #u -- the USB device framework.
 *
 * IMPORTED VERBATIM from Plan 9 4th edition, sys/src/9/pc/devusb.c, via the
 * 0intro/plan9 mirror, which carries a repo-root LICENSE reading
 * "Copyright 2021 Plan 9 Foundation" with the full MIT text. Nokia
 * transferred Plan 9 copyright to the Foundation in 2021 and it
 * relicensed editions 1-4 under MIT; this tree's LICENSE already
 * credits the Plan 9 Foundation.
 *
 * Taken from Plan 9 directly and NOT through any third-party Raspberry
 * Pi fork. A line-level study (INFR-404) found those forks are
 * 96-99.8% verbatim Plan 9 on exactly these files, so the fork adds
 * nothing but a licensing question -- what is original to them is the
 * Inferno kernel glue, which os/arm64 and os/bcm2837 already provide
 * for AArch64.
 *
 * Compiled against this kernel's headers with ONE error, a header
 * path. That is not luck: these are native-kernel sources in the same
 * Plan 9 C dialect os/port is written in, and because InferNode is
 * LP64 with ulong the width of a pointer, upstream's "ulong holds a
 * pointer" convention is correct here by construction rather than
 * broken.
 */
/*
 * USB device driver framework.
 *
 * This is in charge of providing access to actual HCIs
 * and providing I/O to the various endpoints of devices.
 * A separate user program (usbd) is in charge of
 * enumerating the bus, setting up endpoints and
 * starting devices (also user programs).
 *
 * The interface provided is a violation of the standard:
 * you're welcome.
 *
 * The interface consists of a root directory with several files
 * plus a directory (epN.M) with two files per endpoint.
 * A device is represented by its first endpoint, which
 * is a control endpoint automatically allocated for each device.
 * Device control endpoints may be used to create new endpoints.
 * Devices corresponding to hubs may also allocate new devices,
 * perhaps also hubs. Initially, a hub device is allocated for
 * each controller present, to represent its root hub. Those can
 * never be removed.
 *
 * All endpoints refer to the first endpoint (epN.0) of the device,
 * which keeps per-device information, and also to the HCI used
 * to reach them. Although all endpoints cache that information.
 *
 * epN.M/data files permit I/O and are considered DMEXCL.
 * epN.M/ctl files provide status info and accept control requests.
 *
 * Endpoints may be given file names to be listed also at #u,
 * for those drivers that have nothing to do after configuring the
 * device and its endpoints.
 *
 * Drivers for different controllers are kept at usb[oue]hci.c
 * It's likely we could factor out much from controllers into
 * a generic controller driver, the problem is that details
 * regarding how to handle toggles, tokens, Tds, etc. will
 * get in the way. Thus, code is probably easier the way it is.
 */

#include	"u.h"
#include	"../port/lib.h"
#include	"mem.h"
#include	"dat.h"
#include	"fns.h"
#include	"io.h"
#include	"../port/error.h"
#include	"../port/usb.h"

typedef struct Hcitype Hcitype;

enum
{
	/* Qid numbers */
	Qdir = 0,		/* #u */
	Qusbdir,			/* #u/usb */
	Qctl,			/* #u/usb/ctl - control requests */

	Qep0dir,			/* #u/usb/ep0.0 - endpoint 0 dir */
	Qep0io,			/* #u/usb/ep0.0/data - endpoint 0 I/O */
	Qep0ctl,		/* #u/usb/ep0.0/ctl - endpoint 0 ctl. */
	Qep0dummy,		/* give 4 qids to each endpoint */

	Qepdir = 0,		/* (qid-qep0dir)&3 is one of these */
	Qepio,			/* to identify which file for the endpoint */
	Qepctl,

	/* ... */

	/* Usb ctls. */
	CMdebug = 0,		/* debug on|off */
	CMdump,			/* dump (data structures for debug) */

	/* Ep. ctls */
	CMnew = 0,		/* new nb ctl|bulk|intr|iso r|w|rw (endpoint) */
	CMnewdev,		/* newdev full|low|high portnb (allocate new devices) */
	CMhub,			/* hub (set the device as a hub) */
	CMspeed,		/* speed full|low|high|no */
	CMmaxpkt,		/* maxpkt size */
	CMntds,			/* ntds nb (max nb. of tds per µframe) */
	CMclrhalt,		/* clrhalt (halt was cleared on endpoint) */
	CMpollival,		/* pollival interval (interrupt/iso) */
	CMhz,			/* hz n (samples/sec; iso) */
	CMsamplesz,		/* samplesz n (sample size; iso) */
	CMinfo,			/* info infostr (ke.ep info for humans) */
	CMdetach,		/* detach (abort I/O forever on this ep). */
	CMaddress,		/* address (address is assigned) */
	CMdebugep,		/* debug n (set/clear debug for this ep) */
	CMname,			/* name str (show up as #u/name as well) */
	CMtmout,		/* timeout n (activate timeouts for ep) */
	CMsingleshot,		/* singleshot n (bulk: one channel op per transfer) */
	CMpreset,		/* reset the port */

	/* Hub feature selectors */
	Rportenable	= 1,
	Rportreset	= 4,

};

struct Hcitype
{
	char*	type;
	int	(*reset)(Hci*);
};

#define QID(q)	((int)(q).path)

static Cmdtab usbctls[] =
{
	{CMdebug,	"debug",	2},
	{CMdump,	"dump",		1},
};

static Cmdtab epctls[] =
{
	{CMnew,		"new",		4},
	{CMnewdev,	"newdev",	3},
	{CMhub,		"hub",		0},	/* hub [nports [ttt mtt]] */
	{CMspeed,	"speed",	2},
	{CMmaxpkt,	"maxpkt",	2},
	{CMntds,	"ntds",		2},
	{CMpollival,	"pollival",	2},
	{CMsamplesz,	"samplesz",	2},
	{CMhz,		"hz",		2},
	{CMinfo,	"info",		0},
	{CMdetach,	"detach",	1},
	{CMsingleshot,	"singleshot",	2},
	{CMaddress,	"address",	1},
	{CMdebugep,	"debug",	2},
	{CMclrhalt,	"clrhalt",	1},
	{CMname,	"name",		2},
	{CMtmout,	"timeout",	2},
	{CMpreset,	"reset",	1},
};

static Dirtab usbdir[] =
{
	"ctl",		{Qctl},		0,	0666,
};

char *usbmodename[] =
{
	[OREAD]	"r",
	[OWRITE]	"w",
	[ORDWR]	"rw",
};

static char *ttname[] =
{
	[Tnone]	"none",
	[Tctl]	"control",
	[Tiso]	"iso",
	[Tintr]	"interrupt",
	[Tbulk]	"bulk",
};

static char *spname[] =
{
	[Fullspeed]	"full",
	[Lowspeed]	"low",
	[Highspeed]	"high",
	[Nospeed]	"no",
	[Superspeed]	"super",
};

static int	debug;
static Hcitype	hcitypes[Nhcis];
static Hci*	hcis[Nhcis];
static QLock	epslck;		/* add, del, lookup endpoints */
static Ep*	eps[Neps];	/* all endpoints known */
static int	devuid;		/* the last Udev.uid given; under epslck */
static int	epmax;		/* 1 + last endpoint index used  */

/*
 * Is there something like this in a library? should it be?
 */
char*
seprintdata(char *s, char *se, uchar *d, int n)
{
	int i, l;

	s = seprint(s, se, " %#p[%d]: ", d, n);
	l = n;
	if(l > 10)
		l = 10;
	for(i=0; i<l; i++)
		s = seprint(s, se, " %2.2ux", d[i]);
	if(l < n)
		s = seprint(s, se, "...");
	return s;
}

static int
name2speed(char *name)
{
	int i;

	for(i = 0; i < nelem(spname); i++)
		if(strcmp(name, spname[i]) == 0)
			return i;
	return Nospeed;
}

static int
name2ttype(char *name)
{
	int i;

	for(i = 0; i < nelem(ttname); i++)
		if(strcmp(name, ttname[i]) == 0)
			return i;
	/* may be a std. USB ep. type */
	i = strtol(name, nil, 0);
	switch(i+1){
	case Tctl:
	case Tiso:
	case Tbulk:
	case Tintr:
		return i+1;
	default:
		return Tnone;
	}
}

static int
name2mode(char *mode)
{
	int i;

	for(i = 0; i < nelem(usbmodename); i++)
		if(strcmp(mode, usbmodename[i]) == 0)
			return i;
	return -1;
}

static int
qid2epidx(int q)
{
	q = (q-Qep0dir)/4;
	if(q < 0 || q >= epmax || eps[q] == nil)
		return -1;
	return q;
}

static int
isqtype(int q, int type)
{
	if(q < Qep0dir)
		return 0;
	q -= Qep0dir;
	return (q & 3) == type;
}

void
addhcitype(char* t, int (*r)(Hci*))
{
	static int ntype;

	if(ntype == Nhcis)
		panic("too many USB host interface types");
	hcitypes[ntype].type = t;
	hcitypes[ntype].reset = r;
	ntype++;
}

static char*
seprintep(char *s, char *se, Ep *ep, int all)
{
	static char* dsnames[] = { "config", "enabled", "detached", "reset" };
	Udev *d;
	int i;
	int di;

	d = ep->dev;

	qlock(&ep->ql);
	if(waserror()){
		qunlock(&ep->ql);
		nexterror();
	}
	di = ep->dev->nb;
	if(all)
		s = seprint(s, se, "dev %d ep %d ", di, ep->nb);
	s = seprint(s, se, "%s", dsnames[ep->dev->state]);
	s = seprint(s, se, " %s", ttname[ep->ttype]);
	assert(ep->mode == OREAD || ep->mode == OWRITE || ep->mode == ORDWR);
	s = seprint(s, se, " %s", usbmodename[ep->mode]);
	s = seprint(s, se, " speed %s", spname[d->speed]);
	s = seprint(s, se, " maxpkt %ld", ep->maxpkt);
	s = seprint(s, se, " pollival %ld", ep->pollival);
	s = seprint(s, se, " samplesz %ld", ep->samplesz);
	s = seprint(s, se, " hz %ld", ep->hz);
	s = seprint(s, se, " hub %d", ep->dev->hub);
	s = seprint(s, se, " port %d", ep->dev->port);
	if(ep->inuse)
		s = seprint(s, se, " busy");
	else
		s = seprint(s, se, " idle");
	if(all){
		s = seprint(s, se, " load %uld", ep->load);
		s = seprint(s, se, " ref %ld addr %#p", ep->r.ref, ep);
		s = seprint(s, se, " idx %d", ep->idx);
		if(ep->name != nil)
			s = seprint(s, se, " name '%s'", ep->name);
		if(ep->tmout != 0)
			s = seprint(s, se, " tmout");
		if(ep == ep->ep0){
			s = seprint(s, se, " ctlrno %#x", ep->hp->ctlrno);
			s = seprint(s, se, " eps:");
			for(i = 0; i < nelem(d->eps); i++)
				if(d->eps[i] != nil)
					s = seprint(s, se, " ep%d.%d", di, i);
		}
	}
	if(ep->info != nil)
		s = seprint(s, se, "\n%s %s\n", ep->info, ep->hp->type);
	else
		s = seprint(s, se, "\n");
	qunlock(&ep->ql);
	poperror();
	return s;
}

static Ep*
epalloc(Hci *hp)
{
	Ep *ep;
	int i;

	for(i = 0; i < Neps; i++)
		if(eps[i] == nil)
			break;
	if(i == Neps)
		error("out of endpoints");

	ep = malloc(sizeof(Ep));
	if(ep == nil)
		error(Enomem);
	ep->r.ref = 1;
	ep->idx = i;
	ep->hp = hp;
	ep->maxpkt = 8;
	ep->ntds = 1;
	ep->samplesz = ep->pollival = ep->hz = 0; /* make them void */
	return ep;
}

/* called with epslck held, after every externally visible field is set */
static void
eppublish(Ep *ep)
{
	assert(eps[ep->idx] == nil);
	eps[ep->idx] = ep;
	if(epmax <= ep->idx)
		epmax = ep->idx+1;
}

static Ep*
getep(int i)
{
	Ep *ep;

	if(i < 0)
		return nil;
	qlock(&epslck);
	if(i >= epmax)
		ep = nil;
	else
		ep = eps[i];
	if(ep != nil)
		incref(&ep->r);
	qunlock(&epslck);
	return ep;
}

static void
putep(Ep *ep)
{
	Udev *d;

	if(ep != nil && decref(&ep->r) == 0){
		d = ep->dev;
		deprint("usb: ep%d.%d %#p released\n", d->nb, ep->nb, ep);
		qlock(&ep->ep0->ql);
		qlock(&epslck);
		assert(d->eps[ep->nb] == ep);
		d->eps[ep->nb] = nil;
		assert(eps[ep->idx] == ep);
		eps[ep->idx] = nil;
		if(ep->idx == epmax-1)
			while(epmax > 0 && eps[epmax-1] == nil)
				epmax--;
		qunlock(&epslck);
		qunlock(&ep->ep0->ql);
		if(ep->ep0 != ep){
			putep(ep->ep0);
			ep->ep0 = nil;
		}else if(d != nil && ep->hp != nil && ep->hp->devclose != nil)
			ep->hp->devclose(d);	/* the device's last reference: an xHC frees its slot */
		free(ep->info);
		free(ep->name);
		free(ep);
	}
}

/*
 * What this layer costs, between the system call and the driver.
 *
 * The Limbo caller times a bulk write at 22.8ms; usbdwc times its own
 * epwrite for the same call at 3.2ms; and a bare release-and-acquire
 * of the Dis machine beside it costs 13us, so it is not contention
 * for the interpreter. Nineteen milliseconds are unaccounted for
 * between those two points, and this is the only layer in between.
 */
static ulong nbulkwr, nbulkrd;
static uvlong bulkwrns, bulkrdns;

static void
dumpeps(void)
{
	int i;
	static char buf[512];
	char *s;
	char *e;
	Ep *ep;

	print("usb dump eps: epmax %d Neps %d (ref=1+ for dump):\n", epmax, Neps);
	for(i = 0; i < epmax; i++){
		s = buf;
		e = buf+sizeof(buf);
		ep = getep(i);
		if(ep != nil){
			if(waserror()){
				putep(ep);
				nexterror();
			}
			s = seprint(s, e, "ep%d.%d ", ep->dev->nb, ep->nb);
			seprintep(s, e, ep, 1);
			print("%s", buf);
			ep->hp->seprintep(buf, e, ep);
			print("%s", buf);
			poperror();
			putep(ep);
		}
	}
	print("usb: bulk epwrite %lud calls mean %llud us; epread %lud mean %llud us"
		" (devusb's own view)\n",
		nbulkwr, nbulkwr ? bulkwrns/1000/nbulkwr : (uvlong)0,
		nbulkrd, nbulkrd ? bulkrdns/1000/nbulkrd : (uvlong)0);
	print("usb dump hcis:\n");
	for(i = 0; i < Nhcis; i++)
		if(hcis[i] != nil)
			hcis[i]->dump(hcis[i]);
}

static int
newusbid(Hci *)
{
	char used[128];
	Ep *ep;
	int i, id;

	memset(used, 0, sizeof(used));
	used[0] = 1;
	id = 1;
	for(i = 0; i < epmax; i++){
		if((ep = eps[i]) == nil)
			continue;
		used[ep->dev->nb % nelem(used)] = 1;
		if(ep->dev->nb >= id)
			id = ep->dev->nb + 1;
	}
	if(id >= nelem(used))
		for(id = 1; id < nelem(used); id++)
			if(used[id] == 0)
				break;
	if(id >= nelem(used))
		error("out of device addresses");
	return id;
}

/*
 * Create endpoint 0 for a new device
 */
static Ep*
newdev(Hci *hp, int ishub, int isroot)
{
	Ep *ep;
	Udev *d;

	d = malloc(sizeof(Udev));
	if(d == nil)
		error(Enomem);
	d->ishub = ishub;
	d->isroot = isroot;
	d->depth = -1;			/* a root hub's; newdev's caller says otherwise */
	if(hp->highspeed != 0)
		d->speed = Highspeed;
	else
		d->speed = Fullspeed;
	d->state = Dconfig;		/* address not yet set */

	qlock(&epslck);
	if(waserror()){
		qunlock(&epslck);
		free(d);
		nexterror();
	}
	d->nb = newusbid(hp);
	if(++devuid <= 0)
		devuid = 1;
	d->uid = devuid;
	ep = epalloc(hp);
	ep->nb = 0;
	ep->toggle[0] = ep->toggle[1] = 0;
	ep->dev = d;
	ep->ep0 = ep;			/* no ref counted here */
	ep->ttype = Tctl;
	ep->tmout = Xfertmout;
	ep->mode = ORDWR;
	d->eps[0] = ep;
	incref(&ep->r);			/* reference returned to the caller */
	eppublish(ep);
	qunlock(&epslck);
	poperror();

	dprint("newdev %#p ep%d.%d %#p\n", d, d->nb, ep->nb, ep);
	return ep;
}

/*
 * Where a new device is, for a controller that routes by topology
 * rather than by address: 9front's newdev arithmetic. hub is the device
 * it was found on.
 */
static void
settopology(Udev *d, Udev *hub)
{
	d->tthub = nil;
	d->ttport = 0;
	d->routestr = 0;
	if(hub->isroot){
		d->depth = 0;
		d->rootport = d->port;
		return;
	}
	d->depth = hub->depth + 1;
	d->rootport = hub->rootport;
	d->routestr = hub->routestr | (d->port < 15 ? d->port : 15) << 4*(d->depth-1);
	if(d->speed == Fullspeed || d->speed == Lowspeed){
		if(hub->speed == Highspeed){
			d->tthub = hub;
			d->ttport = d->port;
		}else{
			d->tthub = hub->tthub;
			d->ttport = hub->ttport;
		}
	}
}

/*
 * Create a new endpoint for the device
 * accessed via the given endpoint 0.
 */
static Ep*
newdevep(Ep *ep0, int i, int tt, int mode)
{
	Ep *ep;
	Udev *d;

	qlock(&ep0->ql);
	qlock(&epslck);
	if(waserror()){
		qunlock(&epslck);
		qunlock(&ep0->ql);
		nexterror();
	}

	d = ep0->dev;
	/*
	 * not on a device that has gone: detach takes the device's
	 * endpoints away under this lock, and one made after it has
	 * been through them stayed for good, with the device's slot
	 * and address. The device chooses when it is unplugged.
	 */
	if(d->state == Ddetach)
		error(Edetach);
	if(d->eps[i] != nil)
		error("endpoint already in use");
	ep = epalloc(ep0->hp);
	ep->nb = i;
	ep->toggle[0] = ep->toggle[1] = 0;
	ep->ep0 = ep0;
	ep->dev = d;
	ep->mode = mode;
	ep->ttype = tt;
	ep->debug = ep0->debug;
	/* set defaults */
	switch(tt){
	case Tctl:
		ep->tmout = Xfertmout;
		break;
	case Tintr:
		ep->pollival = 10;
		break;
	case Tiso:
		ep->tmout = Xfertmout;
		ep->pollival = 10;
		ep->samplesz = 4;
		ep->hz = 44100;
		break;
	}
	d->eps[i] = ep;
	incref(&ep0->r);
	incref(&ep->r);			/* reference returned to the caller */
	eppublish(ep);

	qunlock(&epslck);
	qunlock(&ep0->ql);
	poperror();

	deprint("newdevep ep%d.%d %#p\n", d->nb, ep->nb, ep);
	return ep;
}

static int
epdataperm(int mode)
{

	switch(mode){
	case OREAD:
		return 0440|DMEXCL;
		break;
	case OWRITE:
		return 0220|DMEXCL;
		break;
	default:
		return 0660|DMEXCL;
	}
}

/*
 * A view of one device: "#u3" is device 3's endpoints and nothing
 * else of the bus -- no other device's, and not usb/ctl, which lists
 * and controls all of them. "#u" is the whole bus, as before. The
 * view is the attach's, kept in the channel's dev and carried by
 * every walk from it, so a name space built on "#u3" cannot name
 * another device's endpoint: a class driver is given its device and
 * no more (#1437). What a device says of itself has no part in it:
 * the number is the attacher's.
 *
 * The view is of the device that had the number when it was attached,
 * by its uid, not of the number: numbers are used again (newusbid),
 * and a view kept by a driver whose device has gone would have been
 * of whatever was plugged in next. 0 is the whole bus.
 */
static int
usbviewnb(char *spec)
{
	char *e;
	ulong n;

	if(spec == nil || *spec == '\0')
		return 0;
	if(*spec < '0' || *spec > '9')
		return -1;
	n = strtoul(spec, &e, 10);
	if(*e != '\0' || n == 0 || n >= (1<<24))	/* a device number: never 0 (newusbid) */
		return -1;
	return n;
}

/* whether a channel with this view sees the device with this uid */
static int
epseen(int view, int uid)
{
	return view == 0 || view == uid;
}

/* the uid of the device now numbered nb, or 0 if there is none */
static int
devuidof(int nb)
{
	int i, uid;

	uid = 0;
	qlock(&epslck);
	for(i = 0; i < epmax; i++)
		if(eps[i] != nil && eps[i]->dev != nil && eps[i]->dev->nb == nb){
			uid = eps[i]->dev->uid;
			break;
		}
	qunlock(&epslck);
	return uid;
}

static int
usbgen(Chan *c, char *, Dirtab*, int, int s, Dir *dp)
{
	Qid q;
	Dirtab *dir;
	int perm;
	char *se;
	Ep *ep;
	int nb;
	int mode;

	if(0)ddprint("usbgen q %#x s %d...", QID(c->qid), s);
	if(s == DEVDOTDOT){
		if(QID(c->qid) <= Qusbdir){
			mkqid(&q, Qdir, 0, QTDIR);
			devdir(c, q, "#u", 0, eve, 0555, dp);
		}else{
			mkqid(&q, Qusbdir, 0, QTDIR);
			devdir(c, q, "usb", 0, eve, 0555, dp);
		}
		if(0)ddprint("ok\n");
		return 1;
	}

	switch(QID(c->qid)){
	case Qdir:				/* list #u */
		if(s == 0){
			mkqid(&q, Qusbdir, 0, QTDIR);
			devdir(c, q, "usb", 0, eve, 0555, dp);
			if(0)ddprint("ok\n");
			return 1;
		}
		s--;
		if(s < 0 || s >= epmax)
			goto Fail;
		ep = getep(s);
		if(ep == nil || ep->name == nil || !epseen(c->dev, ep->dev->uid)){
			if(ep != nil)
				putep(ep);
			if(0)ddprint("skip\n");
			return 0;
		}
		if(waserror()){
			putep(ep);
			nexterror();
		}
		mkqid(&q, Qep0io+s*4, 0, QTFILE);
		devdir(c, q, ep->name, 0, eve, epdataperm(ep->mode), dp);
		putep(ep);
		poperror();
		if(0)ddprint("ok\n");
		return 1;

	case Qusbdir:				/* list #u/usb */
	Usbdir:
		/* the bus's own files (ctl) are the whole bus's: not in a device's view */
		if(c->dev == 0){
			if(s < nelem(usbdir)){
				dir = &usbdir[s];
				mkqid(&q, dir->qid.path, 0, QTFILE);
				devdir(c, q, dir->name, dir->length, eve, dir->perm, dp);
				if(0)ddprint("ok\n");
				return 1;
			}
			s -= nelem(usbdir);
		}
		if(s < 0 || s >= epmax)
			goto Fail;
		ep = getep(s);
		if(ep == nil){
			if(0)ddprint("skip\n");
			return 0;
		}
		if(!epseen(c->dev, ep->dev->uid)){
			putep(ep);
			return 0;
		}
		if(waserror()){
			putep(ep);
			nexterror();
		}
		se = up->genbuf+sizeof(up->genbuf);
		seprint(up->genbuf, se, "ep%d.%d", ep->dev->nb, ep->nb);
		mkqid(&q, Qep0dir+4*s, 0, QTDIR);
		putep(ep);
		poperror();
		devdir(c, q, up->genbuf, 0, eve, 0755, dp);
		if(0)ddprint("ok\n");
		return 1;

	case Qctl:
		s = 0;
		goto Usbdir;

	default:				/* list #u/usb/epN.M */
		nb = qid2epidx(QID(c->qid));
		ep = getep(nb);
		if(ep == nil)
			goto Fail;
		mode = ep->mode;
		putep(ep);
		if(isqtype(QID(c->qid), Qepdir)){
		Epdir:
			switch(s){
			case 0:
				mkqid(&q, Qep0io+nb*4, 0, QTFILE);
				perm = epdataperm(mode);
				devdir(c, q, "data", 0, eve, perm, dp);
				break;
			case 1:
				mkqid(&q, Qep0ctl+nb*4, 0, QTFILE);
				devdir(c, q, "ctl", 0, eve, 0664, dp);
				break;
			default:
				goto Fail;
			}
		}else if(isqtype(QID(c->qid), Qepctl)){
			s = 1;
			goto Epdir;
		}else{
			s = 0;
			goto Epdir;
		}
		if(0)ddprint("ok\n");
		return 1;
	}
Fail:
	if(0)ddprint("fail\n");
	return -1;
}

static Hci*
hciprobe(int cardno, int ctlrno)
{
	Hci *hp;
	char *type;
	char name[64];
	static int epnb = 1;	/* guess the endpoint nb. for the controller */

	ddprint("hciprobe %d %d\n", cardno, ctlrno);
	hp = smalloc(sizeof(Hci));
	hp->ctlrno = ctlrno;
	hp->tbdf = BUSUNKNOWN;	/* not a PCI device */

	if(cardno < 0){
		if(isaconfig("usb", ctlrno, hp) == 0){
			free(hp);
			return nil;
		}
		for(cardno = 0; cardno < Nhcis; cardno++){
			if(hcitypes[cardno].type == nil)
				break;
			type = hp->type;
			if(type==nil || *type==0)
				type = "uhci";
			if(cistrcmp(hcitypes[cardno].type, type) == 0)
				break;
		}
	}

	if(cardno >= Nhcis || hcitypes[cardno].type == nil){
		free(hp);
		return nil;
	}
	dprint("%s...", hcitypes[cardno].type);
	if(hcitypes[cardno].reset(hp) < 0){
		free(hp);
		return nil;
	}

	/*
	 * IRQ2 doesn't really exist, it's used to gang the interrupt
	 * controllers together. A device set to IRQ2 will appear on
	 * the second interrupt controller as IRQ9.
	 */
	if(hp->irq == 2)
		hp->irq = 9;
	snprint(name, sizeof(name), "usb%s", hcitypes[cardno].type);
	/* a PCI controller's interrupt is its bridge's to deliver, and its reset asked (irq < 0) */
	if(hp->irq >= 0)
		intrenable(hp->irq, hp->interrupt, hp, hp->tbdf, name);

	/*
	 * modern machines have too many usb controllers to list on
	 * the console.
	 */
	dprint("#u/usb/ep%d.0: %s: port 0x%luX irq %d\n",
		epnb, hcitypes[cardno].type, hp->port, hp->irq);
	epnb++;
	return hp;
}

static void
usbreset(void)
{
	int cardno, ctlrno;
	Hci *hp;

	if(getconf("*nousbprobe"))
		return;
	dprint("usbreset\n");

	for(ctlrno = 0; ctlrno < Nhcis; ctlrno++)
		if((hp = hciprobe(-1, ctlrno)) != nil)
			hcis[ctlrno] = hp;
	cardno = ctlrno = 0;
	while(cardno < Nhcis && ctlrno < Nhcis && hcitypes[cardno].type != nil)
		if(hcis[ctlrno] != nil)
			ctlrno++;
		else{
			hp = hciprobe(cardno, ctlrno);
			if(hp == nil)
				cardno++;
			hcis[ctlrno++] = hp;
		}
	if(hcis[Nhcis-1] != nil)
		print("usbreset: bug: Nhcis (%d) too small\n", Nhcis);
}

static void
usbinit(void)
{
	Hci *hp;
	int ctlrno;
	Ep *d;
	char info[40];

	dprint("usbinit\n");
	for(ctlrno = 0; ctlrno < Nhcis; ctlrno++){
		hp = hcis[ctlrno];
		if(hp != nil){
			if(hp->init != nil)
				hp->init(hp);
			d = newdev(hp, 1, 1);		/* new root hub */
			d->dev->state = Denabled;	/* although addr == 0 */
			d->maxpkt = 64;
			snprint(info, sizeof(info), "ports %d", hp->nports);
			kstrdup(&d->info, info);
			putep(d);
		}
	}
}

static Chan*
usbattach(char *spec)
{
	Chan *c;
	int view;

	view = usbviewnb(spec);
	if(view < 0)
		error(Ebadspec);
	if(view > 0 && (view = devuidof(view)) == 0)
		error("no such usb device");
	c = devattach(L'u', spec);
	c->dev = view;
	return c;
}

static Walkqid*
usbwalk(Chan *c, Chan *nc, char **name, int nname)
{
	return devwalk(c, nc, name, nname, nil, 0, usbgen);
}

static int
usbstat(Chan *c, uchar *db, int n)
{
	return devstat(c, db, n, nil, 0, usbgen);
}

/*
 * µs for the given transfer, for bandwidth allocation.
 * This is a very rough worst case for what 5.11.3
 * of the usb 2.0 spec says.
 * Also, we are using maxpkt and not actual transfer sizes.
 * Only when we are sure we
 * are not exceeding b/w might we consider adjusting it.
 */
static ulong
usbload(int speed, int maxpkt)
{
	enum{ Hostns = 1000, Hubns = 333 };
	ulong l;
	ulong bs;

	l = 0;
	bs = 10UL * maxpkt;
	switch(speed){
	case Highspeed:
		l = 55*8*2 + 2 * (3 + bs) + Hostns;
		break;
	case Fullspeed:
		l = 9107 + 84 * (4 + bs) + Hostns;
		break;
	case Lowspeed:
		l = 64107 + 2 * Hubns + 667 * (3 + bs) + Hostns;
		break;
	default:
		print("usbload: bad speed %d\n", speed);
		/* let it run */
	}
	return l / 1000UL;	/* in µs */
}

static Chan*
usbopen(Chan *c, int omode)
{
	int q;
	Ep *ep;
	int mode;

	mode = openmode(omode);
	q = QID(c->qid);

	if(q >= Qep0dir && qid2epidx(q) < 0)
		error(Eio);
	if(q < Qep0dir || isqtype(q, Qepctl) || isqtype(q, Qepdir))
		return devopen(c, omode, nil, 0, usbgen);

	ep = getep(qid2epidx(q));
	if(ep == nil)
		error(Eio);
	deprint("usbopen q %#x fid %d omode %d\n", q, c->fid, mode);
	if(waserror()){
		putep(ep);
		nexterror();
	}
	qlock(&ep->ql);
	if(ep->inuse){
		qunlock(&ep->ql);
		error(Einuse);
	}
	ep->inuse = 1;
	qunlock(&ep->ql);
	if(waserror()){
		ep->inuse = 0;
		nexterror();
	}
	if(mode != OREAD && ep->mode == OREAD)
		error(Eperm);
	if(mode != OWRITE && ep->mode == OWRITE)
		error(Eperm);
	if(ep->ttype == Tnone)
		error(Enotconf);
	ep->clrhalt = 0;
	ep->rhrepl = -1;
	if(ep->load == 0)
		ep->load = usbload(ep->dev->speed, ep->maxpkt);
	ep->hp->epopen(ep);

	poperror();	/* ep->inuse */
	poperror();	/* don't putep(): ref kept for fid using the ep. */

	c->mode = mode;
	c->flag |= COPEN;
	c->offset = 0;
	c->aux = nil;	/* paranoia */
	return c;
}

static void
epclose(Ep *ep)
{
	qlock(&ep->ql);
	if(waserror()){
		/*
		 * The controller's close failed. The endpoint is still no
		 * longer open: leaving inuse set here made it unopenable
		 * for the rest of the machine's life -- "device or object
		 * already in use" with no process holding it, one boot in
		 * three, the USB Ethernet never coming up.
		 */
		ep->inuse = 0;
		qunlock(&ep->ql);
		nexterror();
	}
	if(ep->inuse){
		ep->hp->epclose(ep);
		ep->inuse = 0;
	}
	qunlock(&ep->ql);
	poperror();
}

static void
usbclose(Chan *c)
{
	int q;
	Ep *ep;

	q = QID(c->qid);
	if(q < Qep0dir || isqtype(q, Qepctl) || isqtype(q, Qepdir))
		return;

	ep = getep(qid2epidx(q));
	if(ep == nil)
		return;
	deprint("usbclose q %#x fid %d ref %ld\n", q, c->fid, ep->r.ref);
	if(waserror()){
		putep(ep);
		nexterror();
	}
	if(c->flag & COPEN){
		free(c->aux);
		c->aux = nil;
		epclose(ep);
		putep(ep);	/* release ref kept since usbopen */
		c->flag &= ~COPEN;
	}
	poperror();
	putep(ep);
}

static long
ctlread(Chan *c, void *a, long n, vlong offset)
{
	int q;
	char *s;
	char *us;
	char *se;
	Ep *ep;
	int i;

	q = QID(c->qid);
	us = s = smalloc(READSTR);
	se = s + READSTR;
	if(waserror()){
		free(us);
		nexterror();
	}
	if(q == Qctl)
		for(i = 0; i < epmax; i++){
			ep = getep(i);
			if(ep != nil){
				if(waserror()){
					putep(ep);
					nexterror();
				}
				s = seprint(s, se, "ep%d.%d ", ep->dev->nb, ep->nb);
				s = seprintep(s, se, ep, 0);
				poperror();
			}
			putep(ep);
		}
	else{
		ep = getep(qid2epidx(q));
		if(ep == nil)
			error(Eio);
		if(waserror()){
			putep(ep);
			nexterror();
		}
		if(c->aux != nil){
			/* After a new endpoint request we read
			 * the new endpoint name back.
			 */
			strecpy(s, se, c->aux);
			free(c->aux);
			c->aux = nil;
		}else
			seprintep(s, se, ep, 0);
		poperror();
		putep(ep);
	}
	n = readstr(offset, a, n, us);
	poperror();
	free(us);
	return n;
}

/*
 * Fake root hub emulation.
 */
static long
rhubread(Ep *ep, void *a, long n)
{
	char *b;

	if(ep->dev->isroot == 0 || ep->nb != 0 || n < 2)
		return -1;
	if(ep->rhrepl < 0)
		return -1;

	b = a;
	memset(b, 0, n);
	PUT2(b, ep->rhrepl);
	ep->rhrepl = -1;
	return n;
}

static long
rhubwrite(Ep *ep, void *a, long n)
{
	uchar *s;
	int cmd;
	int feature;
	int port;
	Hci *hp;

	if(ep->dev == nil || ep->dev->isroot == 0 || ep->nb != 0)
		return -1;
	if(n != Rsetuplen)
		error("root hub is a toy hub");
	ep->rhrepl = -1;
	s = a;
	if(s[Rtype] != (Rh2d|Rclass|Rother) && s[Rtype] != (Rd2h|Rclass|Rother))
		error("root hub is a toy hub");
	hp = ep->hp;
	cmd = s[Rreq];
	feature = GET2(s+Rvalue);
	port = GET2(s+Rindex);
	if(port < 1 || port > hp->nports)
		error("bad hub port number");
	switch(feature){
	case Rportenable:
		ep->rhrepl = hp->portenable(hp, port, cmd == Rsetfeature);
		break;
	case Rportreset:
		ep->rhrepl = hp->portreset(hp, port, cmd == Rsetfeature);
		break;
	case Rgetstatus:
		ep->rhrepl = hp->portstatus(hp, port);
		break;
	default:
		ep->rhrepl = 0;
	}
	return n;
}

static long
usbread(Chan *c, void *a, long n, vlong offset)
{
	int q;
	Ep *ep;
	int nr;

	q = QID(c->qid);

	if(c->qid.type == QTDIR)
		return devdirread(c, a, n, nil, 0, usbgen);

	if(q == Qctl || isqtype(q, Qepctl))
		return ctlread(c, a, n, offset);

	ep = getep(qid2epidx(q));
	if(ep == nil)
		error(Eio);
	if(waserror()){
		putep(ep);
		nexterror();
	}
	if(ep->dev->state == Ddetach)
		error(Edetach);
	if(ep->mode == OWRITE || ep->inuse == 0)
		error(Ebadusefd);
	switch(ep->ttype){
	case Tnone:
		error("endpoint not configured");
	case Tctl:
		nr = rhubread(ep, a, n);
		if(nr >= 0){
			n = nr;
			break;
		}
		/* else fall */
	default:
		ddeprint("\nusbread q %#x fid %d cnt %ld off %lld\n",q,c->fid,n,offset);
		n = ep->hp->epread(ep, a, n);
		break;
	}
	poperror();
	putep(ep);
	return n;
}

static long
pow2(int n)
{
	return 1 << n;
}

static void
setmaxpkt(Ep *ep, char* s)
{
	long spp;	/* samples per packet */

	if(ep->dev->speed == Highspeed)
		spp = (ep->hz * ep->pollival * ep->ntds + 7999) / 8000;
	else
		spp = (ep->hz * ep->pollival + 999) / 1000;
	ep->maxpkt = spp * ep->samplesz;
	deprint("usb: %s: setmaxpkt: hz %ld poll %ld"
		" ntds %d %s speed -> spp %ld maxpkt %ld\n", s,
		ep->hz, ep->pollival, ep->ntds, spname[ep->dev->speed],
		spp, ep->maxpkt);
	if(ep->maxpkt > 1024){
		print("usb: %s: maxpkt %ld > 1024. truncating\n", s, ep->maxpkt);
		ep->maxpkt = 1024;
	}
}

/*
 * Many endpoint ctls. simply update the portable representation
 * of the endpoint. The actual controller driver will look
 * at them to setup the endpoints as dictated.
 */
static long
epctl(Ep *ep, Chan *c, void *a, long n)
{
	int i, l, mode, nb, tt;
	char *b, *s;
	Cmdbuf *cb;
	Cmdtab *ct;
	Ep *nep;
	Udev *d;
	static char *Info = "info ";

	d = ep->dev;

	cb = parsecmd(a, n);
	if(waserror()){
		free(cb);
		nexterror();
	}
	ct = lookupcmd(cb, epctls, nelem(epctls));
	if(ct == nil)
		error(Ebadctl);
	i = ct->index;
	if(i == CMnew || i == CMspeed || i == CMhub || i == CMpreset)
		if(ep != ep->ep0)
			error("allowed only on a setup endpoint");
	if(i != CMclrhalt && i != CMdetach && i != CMdebugep && i != CMname)
		if(ep != ep->ep0 && ep->inuse != 0)
			error("must configure before using");
	switch(i){
	case CMnew:
		deprint("usb epctl %s\n", cb->f[0]);
		nb = strtol(cb->f[1], nil, 0);
		if(nb < 0 || nb >= Ndeveps)
			error("bad endpoint number");
		tt = name2ttype(cb->f[2]);
		if(tt == Tnone)
			error("unknown endpoint type");
		mode = name2mode(cb->f[3]);
		if(mode < 0)
			error("unknown i/o mode");
		nep = newdevep(ep->ep0, nb, tt, mode);
		putep(nep);
		break;
	case CMnewdev:
		deprint("usb epctl %s\n", cb->f[0]);
		if(ep != ep->ep0 || d->ishub == 0)
			error("not a hub setup endpoint");
		l = name2speed(cb->f[1]);
		if(l == Nospeed)
			error("speed must be full|low|high");
		if(!d->isroot && d->depth >= 4)
			error("hub depth exceeded");	/* a route string has five tiers */
		nep = newdev(ep->hp, 0, 0);
		nep->dev->speed = l;
		if(nep->dev->speed == Superspeed)
			nep->maxpkt = 512;
		else if(nep->dev->speed  != Lowspeed)
			nep->maxpkt = 64;	/* assume full speed */
		nep->dev->hub = d->nb;
		nep->dev->port = atoi(cb->f[2]);
		settopology(nep->dev, d);
		/* next read request will read
		 * the name for the new endpoint
		 */
		l = sizeof(up->genbuf);
		snprint(up->genbuf, l, "ep%d.%d", nep->dev->nb, nep->nb);
		/*
		 * Chan.aux is void*; kstrdup takes char**. Plan 9's
		 * compiler accepts the mismatch and clang does not -- and
		 * this build escalates it to an error deliberately, since
		 * it is the same class of silent type confusion that the
		 * anonymous-member handling exists to catch.
		 */
		putep(nep);
		kstrdup((char**)&c->aux, up->genbuf);
		break;
	case CMhub:
		deprint("usb epctl %s\n", cb->f[0]);
		d->ishub = 1;
		/*
		 * "hub" alone is Plan 9's and all a controller that addresses
		 * by number needs. An xHC must also know how many ports, and
		 * a high-speed hub's TT think time and whether it has one TT
		 * or one per port, BEFORE anything behind the hub is
		 * addressed; whoever read the hub descriptor says.
		 */
		if(cb->nf >= 2){
			l = strtoul(cb->f[1], nil, 0);
			if(l < 1 || l > 127 || (l > 15 && d->speed == Superspeed))
				error("bad hub port count");
			if(d->depth >= 5)
				error("hub depth exceeded");
			d->nports = l;
			if(d->speed == Highspeed && cb->nf >= 4){
				d->ttt = strtoul(cb->f[2], nil, 0) & 3;
				d->mtt = strtoul(cb->f[3], nil, 0) != 0;
			}
			if(ep->hp->hubupdate != nil)
				ep->hp->hubupdate(ep->ep0);
		}
		break;
	case CMspeed:
		l = name2speed(cb->f[1]);
		deprint("usb epctl %s %d\n", cb->f[0], l);
		if(l == Nospeed)
			error("speed must be full|low|high");
		qlock(&ep->ep0->ql);
		d->speed = l;
		qunlock(&ep->ep0->ql);
		break;
	case CMmaxpkt:
		l = strtoul(cb->f[1], nil, 0);
		deprint("usb epctl %s %d\n", cb->f[0], l);
		if(l < 1 || l > 1024)
			error("maxpkt not in [1:1024]");
		qlock(&ep->ql);
		ep->maxpkt = l;
		qunlock(&ep->ql);
		break;
	case CMsingleshot:
		/*
		 * Opt-in, per endpoint, by the driver that knows the
		 * device -- because whether whole-transfer channel
		 * programming is SAFE is a property of the far end.
		 * The LAN78xx on real silicon completes multi-packet
		 * transfers exactly as the DWC databook says; QEMU's
		 * model of the same controller does not, and every
		 * regression of this experiment before the gate existed
		 * took the whole harness down with it. The kernel
		 * carries the mechanism; the policy lives with whoever
		 * wrote "singleshot 1" into the endpoint's ctl.
		 */
		l = strtoul(cb->f[1], nil, 0);
		deprint("usb epctl %s %d\n", cb->f[0], l);
		qlock(&ep->ql);
		ep->singleshot = l != 0;
		qunlock(&ep->ql);
		break;
	case CMntds:
		l = strtoul(cb->f[1], nil, 0);
		deprint("usb epctl %s %d\n", cb->f[0], l);
		if(l < 1 || l > 3)
			error("ntds not in [1:3]");
		qlock(&ep->ql);
		ep->ntds = l;
		qunlock(&ep->ql);
		break;
	case CMpollival:
		if(ep->ttype != Tintr && ep->ttype != Tiso)
			error("not an intr or iso endpoint");
		l = strtoul(cb->f[1], nil, 0);
		deprint("usb epctl %s %d\n", cb->f[0], l);
		if(ep->ttype == Tiso ||
		   (ep->ttype == Tintr && ep->dev->speed == Highspeed)){
			if(l < 1 || l > 16)
				error("pollival power not in [1:16]");
			l = pow2(l-1);
		}else
			if(l < 1 || l > 255)
				error("pollival not in [1:255]");
		qlock(&ep->ql);
		ep->pollival = l;
		if(ep->ttype == Tiso)
			setmaxpkt(ep, "pollival");
		qunlock(&ep->ql);
		break;
	case CMsamplesz:
		if(ep->ttype != Tiso)
			error("not an iso endpoint");
		l = strtoul(cb->f[1], nil, 0);
		deprint("usb epctl %s %d\n", cb->f[0], l);
		if(l <= 0 || l > 8)
			error("samplesz not in [1:8]");
		qlock(&ep->ql);
		ep->samplesz = l;
		setmaxpkt(ep, "samplesz");
		qunlock(&ep->ql);
		break;
	case CMhz:
		if(ep->ttype != Tiso)
			error("not an iso endpoint");
		l = strtoul(cb->f[1], nil, 0);
		deprint("usb epctl %s %d\n", cb->f[0], l);
		if(l <= 0 || l > 100000)
			error("hz not in [1:100000]");
		qlock(&ep->ql);
		ep->hz = l;
		setmaxpkt(ep, "hz");
		qunlock(&ep->ql);
		break;
	case CMclrhalt:
		qlock(&ep->ql);
		deprint("usb epctl %s\n", cb->f[0]);
		ep->clrhalt = 1;
		qunlock(&ep->ql);
		break;
	case CMinfo:
		deprint("usb epctl %s\n", cb->f[0]);
		l = strlen(Info);
		s = a;
		if(n < l+2 || strncmp(Info, s, l) != 0)
			error(Ebadctl);
		if(n > 1024)
			n = 1024;
		b = smalloc(n);
		memmove(b, s+l, n-l);
		b[n-l] = 0;
		if(b[n-l-1] == '\n')
			b[n-l-1] = 0;
		qlock(&ep->ql);
		free(ep->info);
		ep->info = b;
		qunlock(&ep->ql);
		break;
	case CMaddress:
		deprint("usb epctl %s\n", cb->f[0]);
		ep->dev->state = Denabled;
		break;
	case CMdetach:
		if(ep->dev->isroot != 0)
			error("can't detach a root hub");
		deprint("usb epctl %s ep%d.%d\n",
			cb->f[0], ep->dev->nb, ep->nb);
		/*
		 * Once, and only once. Each putep below drops the file
		 * system's ONE reference to an endpoint; a second pass
		 * drops references that belong to the open channels, and
		 * the endpoints are freed under whoever still holds them.
		 * ctlwrite turns away every write to a device already in
		 * Ddetach, so a second "detach" typed at the ctl file never
		 * gets here -- but two writers arriving together both pass
		 * that check, and both ran this loop. The transition is made
		 * under epslck so exactly one of them proceeds; the other
		 * finds the device detached, which is what it asked for, and
		 * succeeds quietly. epslck rather than the device's ep0 lock
		 * because ep->ql is held across a whole control transfer,
		 * and a transfer to a device that has just been unplugged is
		 * exactly what is stalling when detach is written.
		 */
		qlock(&epslck);
		if(ep->dev->state == Ddetach){
			qunlock(&epslck);
			break;
		}
		ep->dev->state = Ddetach;
		qunlock(&epslck);
		/*
		 * A driver asleep in a read of an interrupt endpoint has no
		 * timeout, and an xHC does not end a transfer because the
		 * device went away: the reader would sleep for ever, holding
		 * the endpoint, its device and the controller's slot -- 64
		 * unpluggings and there are no slots. So the controller is
		 * asked to stop each endpoint in use, which completes what is
		 * pending with an error. (9front's epstop. A DWC OTG's pending
		 * transfer fails by itself when the device stops answering,
		 * and it has no such hook.)
		 */
		if(ep->hp->epstop != nil)
			for(i = 0; i < nelem(ep->dev->eps); i++){
				Ep *e = ep->dev->eps[i];
				if(e != nil && e->inuse && !waserror()){
					ep->hp->epstop(e);
					poperror();
				}
			}
		/* Release file system ref. for its endpoints */
		for(i = 0; i < nelem(ep->dev->eps); i++)
			putep(ep->dev->eps[i]);
		break;
	case CMdebugep:
		if(strcmp(cb->f[1], "on") == 0)
			ep->debug = 1;
		else if(strcmp(cb->f[1], "off") == 0)
			ep->debug = 0;
		else
			ep->debug = strtoul(cb->f[1], nil, 0);
		print("usb: ep%d.%d debug %d\n",
			ep->dev->nb, ep->nb, ep->debug);
		break;
	case CMname:
		deprint("usb epctl %s %s\n", cb->f[0], cb->f[1]);
		validname(cb->f[1], 0);
		kstrdup(&ep->name, cb->f[1]);
		break;
	case CMtmout:
		deprint("usb epctl %s\n", cb->f[0]);
		if(ep->ttype == Tiso || ep->ttype == Tctl)
			error("ctl ignored for this endpoint type");
		ep->tmout = strtoul(cb->f[1], nil, 0);
		if(ep->tmout != 0 && ep->tmout < Xfertmout)
			ep->tmout = Xfertmout;
		break;
	case CMpreset:
		deprint("usb epctl %s\n", cb->f[0]);
		if(ep->ttype != Tctl)
			error("not a control endpoint");
		if(ep->dev->state != Denabled)
			error("forbidden on devices not enabled");
		ep->dev->state = Dreset;
		break;
	default:
		panic("usb: unknown epctl %d", ct->index);
	}
	free(cb);
	poperror();
	return n;
}

static long
usbctl(void *a, long n)
{
	Cmdtab *ct;
	Cmdbuf *cb;
	Ep *ep;
	int i;

	cb = parsecmd(a, n);
	if(waserror()){
		free(cb);
		nexterror();
	}
	ct = lookupcmd(cb, usbctls, nelem(usbctls));
	dprint("usb ctl %s\n", cb->f[0]);
	switch(ct->index){
	case CMdebug:
		if(strcmp(cb->f[1], "on") == 0)
			debug = 1;
		else if(strcmp(cb->f[1], "off") == 0)
			debug = 0;
		else
			debug = strtol(cb->f[1], nil, 0);
		print("usb: debug %d\n", debug);
		for(i = 0; i < epmax; i++)
			if((ep = getep(i)) != nil){
				ep->hp->debug(ep->hp, debug);
				putep(ep);
			}
		break;
	case CMdump:
		dumpeps();
		break;
	}
	free(cb);
	poperror();
	return n;
}

static long
ctlwrite(Chan *c, void *a, long n)
{
	int q;
	Ep *ep;

	q = QID(c->qid);
	if(q == Qctl)
		return usbctl(a, n);

	ep = getep(qid2epidx(q));
	if(ep == nil)
		error(Eio);
	if(waserror()){
		putep(ep);
		nexterror();
	}
	if(ep->dev->state == Ddetach)
		error(Edetach);
	if(isqtype(q, Qepctl) && c->aux != nil){
		/* Be sure we don't keep a cloned ep name */
		free(c->aux);
		c->aux = nil;
		error("read, not write, expected");
	}
	n = epctl(ep, c, a, n);
	putep(ep);
	poperror();
	return n;
}

static long
usbwrite(Chan *c, void *a, long n, vlong off)
{
	int nr, q, bulk;
	uvlong tenter;
	Ep *ep;

	if(c->qid.type == QTDIR)
		error(Eisdir);

	bulk = 0;
	q = QID(c->qid);

	if(q == Qctl || isqtype(q, Qepctl))
		return ctlwrite(c, a, n);

	/*
	 * From here, not from the driver call below.
	 *
	 * Bracketing only ep->hp->epwrite left getep() and putep()
	 * outside the measurement, and those take epslck -- one QLock
	 * shared by every endpoint on the machine, taken twice per
	 * transfer, by a receive loop running thirty thousand times as
	 * often as this. That is the only thing in this function that
	 * was never timed.
	 */
	tenter = fastticks(nil);
	ep = getep(qid2epidx(q));
	if(ep == nil)
		error(Eio);
	if(waserror()){
		putep(ep);
		nexterror();
	}
	if(ep->dev->state == Ddetach)
		error(Edetach);
	if(ep->mode == OREAD || ep->inuse == 0)
		error(Ebadusefd);

	switch(ep->ttype){
	case Tnone:
		error("endpoint not configured");
	case Tctl:
		nr = rhubwrite(ep, a, n);
		if(nr >= 0){
			n = nr;
			break;
		}
		/* else fall */
	default:
		ddeprint("\nusbwrite q %#x fid %d cnt %ld off %lld\n",q, c->fid, n, off);
		ep->hp->epwrite(ep, a, n);
		bulk = ep->ttype == Tbulk;
	}
	putep(ep);
	poperror();
	if(bulk){
		nbulkwr++;
		bulkwrns += fastticks2ns(fastticks(nil) - tenter);
	}
	return n;
}

void
usbshutdown(void)
{
	Hci *hp;
	int i;

	for(i = 0; i < Nhcis; i++){
		hp = hcis[i];
		if(hp == nil)
			continue;
		if(hp->shutdown == nil)
			print("#u: no shutdown function for %s\n", hp->type);
		else
			hp->shutdown(hp);
	}
}

Dev usbdevtab = {
	L'u',
	"usb",

	usbreset,
	usbinit,
	usbshutdown,
	usbattach,
	usbwalk,
	usbstat,
	usbopen,
	devcreate,
	usbclose,
	usbread,
	devbread,
	usbwrite,
	devbwrite,
	devremove,
	devwstat,
};
