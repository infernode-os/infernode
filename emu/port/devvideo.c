/*
 * #Λ / `video` — a phone's camera as a live YUV4MPEG2 stream (video(3)).
 *
 *     #Λ/ctl   (rw)  "camera back|front", "size w h", "fps n", each
 *                    taking effect at the next start of the stream; a
 *                    read gives them, the size the camera gives, and
 *                    what the cameras offer
 *     #Λ/y4m   (r)   the stream: a YUV4MPEG2 header (C420jpeg), then
 *                    "FRAME\n" and a frame of I420 for each frame
 *
 * The first open of y4m starts the camera and the last close stops it.
 * Each open has a queue of its own, beginning with the header; a frame
 * is queued whole or not at all, so a reader that falls behind skips
 * whole frames.  Frames are as the camera's sensor gives them (a back
 * camera's are landscape): turning them is a reader's (camsrv's rotate).
 * vid9p(4) serves the stream as a feed: vid9p -f '#Λ/y4m'.
 */

#include	"dat.h"
#include	"fns.h"
#include	"error.h"
#include	"videobridge.h"

enum
{
	Qdir,
	Qctl,
	Qy4m,

	Maxw	= 3840,
	Maxh	= 2160,
	Nqueued	= 3,	/* frames a reader may have waiting */
};

static
Dirtab videotab[] =
{
	".",		{Qdir, 0, QTDIR},	0,	DMDIR|0555,
	"ctl",		{Qctl, 0, 0},		0,	0664,
	"y4m",		{Qy4m, 0, 0},		0,	0444,
};

typedef struct Listener Listener;
struct Listener
{
	Queue	*q;
	Listener *next;
};

static Listener	*listeners;
static int	nlisteners;
static Lock	vlock;		/* listeners, curw, curh; bridge threads and kprocs */
static QLock	startlock;	/* start, stop and the settings */
static int	camera;		/* 0 back, 1 front */
static int	askw = 640, askh = 480, askfps = 30;
static int	curw, curh, curfps;	/* the running stream's */

void
videobridge_post_frame(const unsigned char *i420, int w, int h)
{
	Listener *l;
	Block *b;
	int n;
	static char mark[] = "FRAME\n";

	n = w*h + 2*((w+1)/2)*((h+1)/2);
	lock(&vlock);
	if(w != curw || h != curh || listeners == nil){
		unlock(&vlock);
		return;
	}
	for(l = listeners; l != nil; l = l->next){
		if(qlen(l->q) > Nqueued * n)
			continue;	/* behind: this frame skipped, whole */
		b = iallocb(sizeof mark - 1 + n);
		if(b == nil)
			continue;
		memmove(b->wp, mark, sizeof mark - 1);
		memmove(b->wp + sizeof mark - 1, i420, n);
		b->wp += sizeof mark - 1 + n;
		qpass(l->q, b);
	}
	unlock(&vlock);
}

static void
videoinit(void)
{
	videobridge_init();
}

static Chan*
videoattach(char *spec)
{
	return devattach(0x039B, spec);	/* Λ */
}

static Walkqid*
videowalk(Chan *c, Chan *nc, char **name, int nname)
{
	return devwalk(c, nc, name, nname, videotab, nelem(videotab), devgen);
}

static int
videostat(Chan *c, uchar *db, int n)
{
	return devstat(c, db, n, videotab, nelem(videotab), devgen);
}

static Chan*
videoopen(Chan *c, int omode)
{
	Listener *l;
	Queue *q;
	int w, h;
	char err[ERRMAX], hdr[96];	/* Flawfinder: ignore — err filled by the bridge with snprint, hdr by snprint */

	c = devopen(c, omode, videotab, nelem(videotab), devgen);
	if((ulong)c->qid.path != Qy4m)
		return c;
	q = qopen(64*1024*1024, 0, nil, nil);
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
	if(nlisteners == 0){
		w = askw;
		h = askh;
		err[0] = 0;
		if(videobridge_start(camera, &w, &h, askfps, err, sizeof err) < 0){
			qunlock(&startlock);
			qfree(q);
			free(l);
			c->flag &= ~COPEN;
			error(err[0] ? err : "no camera on this host");
		}
		lock(&vlock);
		curw = w;
		curh = h;
		curfps = askfps;
		unlock(&vlock);
	}
	nlisteners++;
	snprint(hdr, sizeof hdr, "YUV4MPEG2 W%d H%d F%d:1 Ip A1:1 C420jpeg\n", curw, curh, curfps);
	qwrite(q, hdr, strlen(hdr));	/* Flawfinder: ignore — snprint terminates hdr */
	lock(&vlock);
	l->next = listeners;
	listeners = l;
	unlock(&vlock);
	qunlock(&startlock);
	c->aux = q;
	return c;
}

static void
videoclose(Chan *c)
{
	Listener **pp, *l;
	Queue *q;

	if((c->flag & COPEN) == 0 || (ulong)c->qid.path != Qy4m || c->aux == nil)
		return;
	q = c->aux;
	c->aux = nil;
	qlock(&startlock);
	lock(&vlock);
	for(pp = &listeners; (l = *pp) != nil; pp = &l->next)
		if(l->q == q){
			*pp = l->next;
			free(l);
			break;
		}
	unlock(&vlock);
	if(--nlisteners == 0){
		videobridge_stop();
		lock(&vlock);
		curw = curh = 0;
		unlock(&vlock);
	}
	qunlock(&startlock);
	qhangup(q, nil);
	qfree(q);
}

static long
videoread(Chan *c, void *va, long n, vlong offset)
{
	char buf[512], *p, *e;	/* Flawfinder: ignore — written by seprint and videobridge_offers bounded by its end */
	int m;

	if(c->qid.type & QTDIR)
		return devdirread(c, va, n, videotab, nelem(videotab), devgen);
	switch((ulong)c->qid.path){
	case Qy4m:
		return qread(c->aux, va, n);
	case Qctl:
		e = buf + sizeof buf;
		qlock(&startlock);
		p = seprint(buf, e, "camera %s\nsize %d %d\nfps %d\n", camera ? "front" : "back", askw, askh, askfps);
		if(nlisteners > 0)
			p = seprint(p, e, "streaming %d %d\n", curw, curh);
		qunlock(&startlock);
		p = seprint(p, e, "offers ");
		m = videobridge_offers(p, e - p - 2);
		if(m <= 0)
			p = seprint(p, e, "none");
		else
			p += m;
		seprint(p, e, "\n");
		return readstr(offset, va, n, buf);
	}
	error(Egreg);
	return 0;
}

static long
videowrite(Chan *c, void *va, long n, vlong offset)
{
	Cmdbuf *cb;
	int w, h, f;

	USED(offset);
	if((ulong)c->qid.path != Qctl)
		error(Eperm);
	cb = parsecmd(va, n);
	if(waserror()){
		free(cb);
		nexterror();
	}
	qlock(&startlock);
	if(waserror()){
		qunlock(&startlock);
		nexterror();
	}
	if(cb->nf == 2 && strcmp(cb->f[0], "camera") == 0){
		if(strcmp(cb->f[1], "back") == 0)
			camera = 0;
		else if(strcmp(cb->f[1], "front") == 0)
			camera = 1;
		else
			error("camera back or front");
	}else if(cb->nf == 3 && strcmp(cb->f[0], "size") == 0){
		w = strtol(cb->f[1], nil, 10);
		h = strtol(cb->f[2], nil, 10);
		if(w < 16 || h < 16 || w > Maxw || h > Maxh || w % 2 || h % 2)
			error("size: w h, even, 16 to 3840 by 2160");
		askw = w;
		askh = h;
	}else if(cb->nf == 2 && strcmp(cb->f[0], "fps") == 0){
		f = strtol(cb->f[1], nil, 10);
		if(f < 1 || f > 120)
			error("fps: 1 to 120");
		askfps = f;
	}else
		error("unknown control: camera back|front, size w h, fps n");
	poperror();
	qunlock(&startlock);
	poperror();
	free(cb);
	return n;
}

Dev videodevtab = {
	0x039B,	/* Λ */
	"video",

	videoinit,
	videoattach,
	videowalk,
	videostat,
	videoopen,
	devcreate,
	videoclose,
	videoread,
	devbread,
	videowrite,
	devbwrite,
	devremove,
	devwstat,
};
