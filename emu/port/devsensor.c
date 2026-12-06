/*
 * #Θ / `sensor` — the phone's sensors that are not a position (sensor(3)).
 *
 *     #Θ/status    (r)  a line per sensor: heading, pressure, motion,
 *                       power, each present or absent
 *     #Θ/heading   (r)  "time true magnetic accuracy\n" for each change,
 *                       degrees; true and accuracy "-" where unknown
 *     #Θ/pressure  (r)  "time hPa altitude\n", the altitude the
 *                       pressure altitude of the standard atmosphere,
 *                       metres
 *     #Θ/motion    (r)  "time ax ay az gx gy gz\n", m/s² and rad/s in
 *                       the phone's frame
 *     #Θ/power     (r)  read whole: "battery=0.83 charging=yes
 *                       thermal=nominal lowpower=no\n"
 *
 * time is seconds since the epoch, to the microsecond.  The streams
 * read from the open on and block; each open has a queue of its own,
 * and a reader that falls behind loses whole lines, the newest.  The
 * first open of a stream starts its sensor, the last close stops it.
 * The platform calls live in emu/<plat>/sensorbridge.{c,m}
 * (sensorbridge.h); this file owns the namespace and the lines.
 */

#include	"dat.h"
#include	"fns.h"
#include	"error.h"
#include	"sensorbridge.h"

#define	QLIMIT	32768	/* per reader: about ten seconds of motion */

enum
{
	Qdir,
	Qstatus,
	Qheading,
	Qpressure,
	Qmotion,
	Qpower,
};

static
Dirtab sensortab[] =
{
	".",		{Qdir, 0, QTDIR},	0,	DMDIR|0555,
	"status",	{Qstatus, 0, 0},	0,	0444,
	"heading",	{Qheading, 0, 0},	0,	0444,
	"pressure",	{Qpressure, 0, 0},	0,	0444,
	"motion",	{Qmotion, 0, 0},	0,	0444,
	"power",	{Qpower, 0, 0},		0,	0444,
};

static char *sname[Nsensor] = { "heading", "pressure", "motion" };

typedef struct Listener Listener;
struct Listener
{
	Queue	*q;
	Listener *next;
};

static Listener	*listeners[Nsensor];
static int	nlisteners[Nsensor];
static Lock	slock;		/* the lists; bridge threads and kprocs */
static QLock	startlock;	/* serialises start and stop */

static int
stream(Chan *c)
{
	switch((ulong)c->qid.path){
	case Qheading:
		return Sheading;
	case Qpressure:
		return Spressure;
	case Qmotion:
		return Smotion;
	}
	return -1;
}

static void
post(int s, char *line, int n)
{
	Listener *l;

	lock(&slock);
	for(l = listeners[s]; l != nil; l = l->next)
		qproduce(l->q, line, n);
	unlock(&slock);
}

/* a value, or "-" where unknown (< 0) */
static char*
opt(char *p, char *e, double v)
{
	if(v < 0)
		return seprint(p, e, " -");
	return seprint(p, e, " %.1f", v);
}

void
sensorbridge_post_heading(double t, double heading, double mheading, double acc)
{
	char buf[96], *p, *e;	/* Flawfinder: ignore — written by seprint bounded by e */

	if(!(mheading >= 0 && mheading < 360))
		return;
	e = buf + sizeof buf;
	p = seprint(buf, e, "%.6f", t);
	p = opt(p, e, heading >= 0 && heading < 360 ? heading : -1);
	p = seprint(p, e, " %.1f", mheading);
	p = opt(p, e, acc);
	p = seprint(p, e, "\n");
	post(Sheading, buf, p - buf);
}

void
sensorbridge_post_pressure(double t, double hpa)
{
	char buf[96], *p;	/* Flawfinder: ignore — written by seprint bounded by its end */
	double alt;

	if(!(hpa > 0 && hpa < 2000))
		return;
	/* ICAO standard atmosphere, the pressure altitude an encoder gives */
	alt = 44330.77 * (1.0 - pow(hpa / 1013.25, 0.190263));
	p = seprint(buf, buf + sizeof buf, "%.6f %.2f %.1f\n", t, hpa, alt);
	post(Spressure, buf, p - buf);
}

void
sensorbridge_post_motion(double t, double ax, double ay, double az, double gx, double gy, double gz)
{
	char buf[160], *p;	/* Flawfinder: ignore — written by seprint bounded by its end */

	p = seprint(buf, buf + sizeof buf, "%.6f %.4f %.4f %.4f %.5f %.5f %.5f\n", t, ax, ay, az, gx, gy, gz);
	post(Smotion, buf, p - buf);
}

static void
sensorinit(void)
{
	sensorbridge_init();
}

static Chan*
sensorattach(char *spec)
{
	return devattach(0x0398, spec);	/* Θ */
}

static Walkqid*
sensorwalk(Chan *c, Chan *nc, char **name, int nname)
{
	return devwalk(c, nc, name, nname, sensortab, nelem(sensortab), devgen);
}

static int
sensorstat(Chan *c, uchar *db, int n)
{
	return devstat(c, db, n, sensortab, nelem(sensortab), devgen);
}

static Chan*
sensoropen(Chan *c, int omode)
{
	Listener *l;
	Queue *q;
	int s;
	char err[ERRMAX];	/* Flawfinder: ignore — filled by the bridge with snprint(err, sizeof err) */

	c = devopen(c, omode, sensortab, nelem(sensortab), devgen);
	s = stream(c);
	if(s < 0)
		return c;
	q = qopen(QLIMIT, 0, nil, nil);
	l = malloc(sizeof *l);
	if(q == nil || l == nil){
		if(q != nil)
			qfree(q);
		free(l);
		c->flag &= ~COPEN;
		error(Enomem);
	}
	l->q = q;
	qlock(&startlock);
	if(nlisteners[s] == 0){
		err[0] = 0;
		if(!sensorbridge_present(s) || sensorbridge_start(s, err, sizeof err) < 0){
			qunlock(&startlock);
			qfree(q);
			free(l);
			c->flag &= ~COPEN;
			if(err[0] == 0)
				snprint(err, sizeof err, "no %s sensor on this host", sname[s]);
			error(err);
		}
	}
	nlisteners[s]++;
	lock(&slock);
	l->next = listeners[s];
	listeners[s] = l;
	unlock(&slock);
	qunlock(&startlock);
	c->aux = q;
	return c;
}

static void
sensorclose(Chan *c)
{
	Listener **pp, *l;
	Queue *q;
	int s;

	s = stream(c);
	if((c->flag & COPEN) == 0 || s < 0 || c->aux == nil)
		return;
	q = c->aux;
	c->aux = nil;
	qlock(&startlock);
	lock(&slock);
	for(pp = &listeners[s]; (l = *pp) != nil; pp = &l->next)
		if(l->q == q){
			*pp = l->next;
			free(l);
			break;
		}
	unlock(&slock);
	if(--nlisteners[s] == 0)
		sensorbridge_stop(s);
	qunlock(&startlock);
	qhangup(q, nil);
	qfree(q);
}

static long
sensorread(Chan *c, void *va, long n, vlong offset)
{
	char buf[256], *p, *e;	/* Flawfinder: ignore — written by seprint and sensorbridge_power bounded by its size */
	int i, m;

	if(c->qid.type & QTDIR)
		return devdirread(c, va, n, sensortab, nelem(sensortab), devgen);
	switch((ulong)c->qid.path){
	case Qheading:
	case Qpressure:
	case Qmotion:
		return qread(c->aux, va, n);
	case Qstatus:
		e = buf + sizeof buf;
		p = buf;
		for(i = 0; i < Nsensor; i++)
			p = seprint(p, e, "%s %s\n", sname[i], sensorbridge_present(i) ? "present" : "absent");
		m = sensorbridge_power(buf + sizeof buf - 128, 127);
		p = seprint(p, e, "power %s\n", m >= 0 ? "present" : "absent");
		return readstr(offset, va, n, buf);
	case Qpower:
		m = sensorbridge_power(buf, sizeof buf - 2);
		if(m < 0)
			error("no power information on this host");
		buf[m++] = '\n';
		buf[m] = 0;
		return readstr(offset, va, n, buf);
	}
	error(Egreg);
	return 0;
}

static long
sensorwrite(Chan *c, void *va, long n, vlong offset)
{
	USED(c);
	USED(va);
	USED(n);
	USED(offset);
	error(Eperm);
	return 0;
}

Dev sensordevtab = {
	0x0398,	/* Θ */
	"sensor",

	sensorinit,
	sensorattach,
	sensorwalk,
	sensorstat,
	sensoropen,
	devcreate,
	sensorclose,
	sensorread,
	devbread,
	sensorwrite,
	devbwrite,
	devremove,
	devwstat,
};
