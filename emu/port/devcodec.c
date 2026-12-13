/*
 * #Ψ / `codec` — the host's media hardware as files (codec(3)).
 *
 *	#Ψ/codec/clone		open: a new conversation; its ctl, which reads
 *				as the conversation's number
 *	#Ψ/codec/offers		what the hardware has, a line each
 *	#Ψ/codec/n/ctl		written one command:
 *				  encode h264 w h fps bitrate [keyint n]
 *				  decode h264 w h [aligned]
 *				  flush		what the hardware holds, out
 *				  eof		flush, then data's reader reads
 *						to its end and is told it
 *	#Ψ/codec/n/data		encode: I420 frames written, in any number of
 *				writes; read: the stream, Annex B, a read
 *				giving at most one picture's
 *				decode: the stream written, in any pieces;
 *				read: I420 frames, w*h*3/2 bytes each, a read
 *				giving at most one
 *	#Ψ/codec/n/status	the settings and counts
 *
 * The stream is split into access units here (Annex B's start codes, a
 * picture's first slice beginning one), so every platform's bridge is
 * given whole frames or whole access units (codecbridge.h).  A decoder
 * gives an access unit to the hardware when the next one begins, or at
 * flush; `aligned' says each write ends one, so none waits for the next.
 *
 * The output is a queue; a writer waits while it holds more than its
 * limit, so a reader that falls behind slows the writer, and nothing is
 * dropped.  The files are 0666: what a program reaches is what its name
 * space holds.
 */

#include	"dat.h"
#include	"fns.h"
#include	"error.h"
#include	"codecbridge.h"

enum
{
	Qtop,
	Qcodec,
	Qclone,
	Qoffers,
	Qconv,
	Qctl,
	Qdata,
	Qstatus,

	Nconv	= 16,
	Maxw	= 4096,
	Maxh	= 4096,
	Maxau	= 8*1024*1024,	/* the largest access unit taken */
	Encq	= 4*1024*1024,	/* an encoder's stream queued */
	Decframes	= 4,	/* a decoder's frames queued */

	Enc	= 1,
	Dec	= 2,
};

#define	QID(c, t)	(((c)<<4)|(t))
#define	QTYPE(p)	((ulong)(p)&0xF)
#define	QCONV(p)	(((ulong)(p)>>4)&0xFF)

typedef struct Conv Conv;
struct Conv
{
	QLock	ql;		/* settings, the input, the session */
	QLock	wl;		/* data's writers, one at a time waiting for room */
	int	inuse;
	int	ref;		/* opens of ctl, data, status; 0 while inuse: being closed, not to be opened */
	int	mode;
	int	w, h, fps, bitrate, keyint, aligned;
	void	*s;		/* the bridge's session */
	Queue	*out;		/* set once, when started; freed only at the last close */
	int	limit;		/* out's bytes a writer waits above */
	uchar	*in;		/* encode: a frame so far; decode: the stream not yet given */
	long	nin, inmax;
	ulong	nwrit, nout, drops;
	Rendez	room;
	char	user[KNAMELEN];
};

static Conv	convs[Nconv];
static Lock	convlock;

static long
framesize(Conv *c)
{
	return (long)c->w*c->h + 2L*(c->w/2)*(c->h/2);
}

/* whether conversation n can be opened and listed: taken, and not being closed */
static int
convlive(int n)
{
	return convs[n].inuse && convs[n].ref > 0;
}

Block*	iallocb(int);	/* qio.c's: no proc needed, so a bridge's thread may call it */

/*
 * The bridge's output, from any thread: one picture's stream, or one
 * frame, as one block, so a read of data gives at most one
 */
static void
convout(void *arg, const unsigned char *p, int n)
{
	Conv *c;
	Block *b;

	c = arg;
	if(c->out == nil || n <= 0)
		return;
	b = iallocb(n);
	if(b == nil){
		c->drops++;
		return;
	}
	memmove(b->wp, p, n);
	b->wp += n;
	if(qpass(c->out, b) < 0){
		c->drops++;
		return;
	}
	c->nout++;
}

static int
gen(Chan *ch, char *name, Dirtab *tab, int ntab, int s, Dir *dp)
{
	Qid q;
	int t, n;
	char buf[16], *e;	/* Flawfinder: ignore — a conversation's number, snprint'd */

	USED(tab); USED(ntab);
	t = QTYPE(ch->qid.path);
	if(s == DEVDOTDOT){
		switch(t){
		case Qtop:
		case Qcodec:
			mkqid(&q, QID(0, Qtop), 0, QTDIR);
			devdir(ch, q, "#Ψ", 0, eve, DMDIR|0555, dp);
			break;
		default:
			mkqid(&q, QID(0, Qcodec), 0, QTDIR);
			devdir(ch, q, "codec", 0, eve, DMDIR|0555, dp);
			break;
		}
		return 1;
	}
	switch(t){
	case Qtop:
		if(s != 0)
			return -1;
		mkqid(&q, QID(0, Qcodec), 0, QTDIR);
		devdir(ch, q, "codec", 0, eve, DMDIR|0555, dp);
		return 1;
	case Qcodec:
	case Qclone:
	case Qoffers:
		if(s == 0){
			mkqid(&q, QID(0, Qclone), 0, QTFILE);
			devdir(ch, q, "clone", 0, eve, 0666, dp);
			return 1;
		}
		if(s == 1){
			mkqid(&q, QID(0, Qoffers), 0, QTFILE);
			devdir(ch, q, "offers", 0, eve, 0444, dp);
			return 1;
		}
		if(name != nil){
			/*
			 * A walk to a conversation asks for it by number:
			 * counting the ones in use, which change under the
			 * count, missed one that was there throughout.
			 */
			if(s != 2 || name[0] < '0' || name[0] > '9')
				return -1;
			n = strtoul(name, &e, 10);
			if(*e != 0 || n < 0 || n >= Nconv || !convlive(n))
				return -1;
		}else{
			for(n = 0, s -= 2; n < Nconv; n++)
				if(convlive(n) && s-- == 0)
					break;
			if(n >= Nconv)
				return -1;
		}
		snprint(buf, sizeof buf, "%d", n);
		mkqid(&q, QID(n, Qconv), 0, QTDIR);
		devdir(ch, q, buf, 0, convs[n].user, DMDIR|0555, dp);
		return 1;
	default:
		n = QCONV(ch->qid.path);
		if(n >= Nconv)
			return -1;
		switch(s){
		case 0:
			mkqid(&q, QID(n, Qctl), 0, QTFILE);
			devdir(ch, q, "ctl", 0, convs[n].user, 0666, dp);
			return 1;
		case 1:
			mkqid(&q, QID(n, Qdata), 0, QTFILE);
			devdir(ch, q, "data", 0, convs[n].user, 0666, dp);
			return 1;
		case 2:
			mkqid(&q, QID(n, Qstatus), 0, QTFILE);
			devdir(ch, q, "status", 0, convs[n].user, 0444, dp);
			return 1;
		}
		return -1;
	}
}

static Chan*
codecattach(char *spec)
{
	Chan *c;

	c = devattach(0x03A8, spec);	/* Ψ */
	mkqid(&c->qid, QID(0, Qtop), 0, QTDIR);
	return c;
}

static Walkqid*
codecwalk(Chan *c, Chan *nc, char **name, int nname)
{
	return devwalk(c, nc, name, nname, nil, 0, gen);
}

static int
codecstat(Chan *c, uchar *db, int n)
{
	return devstat(c, db, n, nil, 0, gen);
}

/* the session and what it holds, ended; c->ql held */
static void
convreset(Conv *c)
{
	Queue *q;

	if(c->s != nil){
		codecbridge_close(c->s);
		c->s = nil;
	}
	lock(&convlock);
	q = c->out;
	c->out = nil;
	unlock(&convlock);
	if(q != nil)
		qfree(q);
	free(c->in);
	c->in = nil;
	c->nin = c->inmax = 0;
	c->mode = 0;
	c->nwrit = c->nout = c->drops = 0;
}

static Chan*
codecopen(Chan *c, int omode)
{
	Conv *cv;
	int n;

	switch(QTYPE(c->qid.path)){
	case Qtop:
	case Qcodec:
	case Qconv:
		if(omode != OREAD)
			error(Eperm);
		break;
	case Qclone:
		lock(&convlock);
		for(n = 0; n < Nconv; n++)
			if(!convs[n].inuse)
				break;
		if(n >= Nconv){
			unlock(&convlock);
			error("no free codec conversation");
		}
		cv = &convs[n];
		cv->inuse = 1;
		cv->ref = 1;
		strncpy(cv->user, up->env->user, sizeof cv->user - 1);	/* Flawfinder: ignore — bounded, terminated below */
		cv->user[sizeof cv->user - 1] = 0;
		unlock(&convlock);
		mkqid(&c->qid, QID(n, Qctl), 0, QTFILE);
		break;
	case Qctl:
	case Qdata:
	case Qstatus:
		/*
		 * A conversation whose last file has closed is not
		 * opened again: its close is ending the session and
		 * will give the slot to the next clone, which must not
		 * find a file of the old one still open on it.
		 */
		n = QCONV(c->qid.path);
		lock(&convlock);
		if(n >= Nconv || !convlive(n)){
			unlock(&convlock);
			error(Ehungup);
		}
		convs[n].ref++;
		unlock(&convlock);
		break;
	}
	c->mode = openmode(omode);
	c->flag |= COPEN;
	c->offset = 0;
	return c;
}

static void
codecclose(Chan *c)
{
	Conv *cv;
	int last;

	if((c->flag & COPEN) == 0)
		return;
	switch(QTYPE(c->qid.path)){
	case Qctl:
	case Qdata:
	case Qstatus:
		cv = &convs[QCONV(c->qid.path)];
		lock(&convlock);
		last = --cv->ref == 0;
		unlock(&convlock);
		if(last){
			qlock(&cv->ql);
			convreset(cv);
			qunlock(&cv->ql);
			lock(&convlock);
			cv->inuse = 0;
			unlock(&convlock);
		}
		break;
	}
}

static long
codecread(Chan *c, void *va, long n, vlong off)
{
	Conv *cv;
	char buf[512], *p, *e;	/* Flawfinder: ignore — written by seprint and codecbridge_offers bounded by its end */
	long r;
	Block *b;
	Queue *q;

	if(c->qid.type & QTDIR)
		return devdirread(c, va, n, nil, 0, gen);
	switch(QTYPE(c->qid.path)){
	case Qoffers:
		codecbridge_offers(buf, sizeof buf);
		return readstr(off, va, n, buf);
	case Qctl:
		return readnum(off, va, n, QCONV(c->qid.path), NUMSIZE);
	case Qstatus:
		cv = &convs[QCONV(c->qid.path)];
		e = buf + sizeof buf;
		qlock(&cv->ql);
		p = seprint(buf, e, "%s", cv->mode == Enc ? "encode h264" : cv->mode == Dec ? "decode h264" : "idle");
		if(cv->mode != 0)
			p = seprint(p, e, " %d %d", cv->w, cv->h);
		if(cv->mode == Enc)
			p = seprint(p, e, " %d %d keyint %d", cv->fps, cv->bitrate, cv->keyint);
		if(cv->mode == Dec && cv->aligned)
			p = seprint(p, e, " aligned");
		seprint(p, e, "\nin %lud out %lud dropped %lud queued %d\n",
			cv->nwrit, cv->nout, cv->drops, cv->out != nil ? qlen(cv->out) : 0);
		qunlock(&cv->ql);
		return readstr(off, va, n, buf);
	case Qdata:
		cv = &convs[QCONV(c->qid.path)];
		/*
		 * The queue is looked at once, under the spin lock that
		 * publishes it; it then lasts as long as this file is
		 * open (convreset alone frees it, at the last close).
		 * Not under ql: a writer holds that while the hardware
		 * decodes, and a decoder hands its frames out then, so
		 * a reader waiting for ql could not make room for them
		 * and they were dropped (a write holding several access
		 * units gave several frames at once).
		 */
		lock(&convlock);
		q = cv->out;
		unlock(&convlock);
		if(q == nil)
			error("codec: not started: write encode or decode to ctl");
		b = qbread(q, n);	/* at most one picture or frame; the rest of one left for the next read */
		Wakeup(&cv->room);
		if(b == nil)
			return 0;
		r = BLEN(b);
		memmove(va, b->rp, r);
		freeb(b);
		return r;
	}
	error(Egreg);
	return 0;
}

static int
roomfor(void *a)
{
	Conv *c;

	c = a;
	return c->out == nil || qlen(c->out) <= c->limit;
}

/*
 * Wait while the output holds more than its limit; a read wakes it, a
 * kill interrupts it.  The caller holds wl, as a writer to a queue holds
 * its wlock: a Rendez takes one sleeper (a second is a panic), and the
 * writer that found room is the one that fills it, so the queue never
 * holds more than its limit and one write's worth.  ql is not held: ctl,
 * status and the reader go on.
 */
static void
waitroom(Conv *c)
{
	Sleep(&c->room, roomfor, c);
}

static void
give(Conv *c, uchar *p, long n)
{
	char err[ERRMAX];	/* Flawfinder: ignore — filled by the bridge with snprintf */

	err[0] = 0;
	if(codecbridge_write(c->s, p, n, err, sizeof err) < 0)
		error(err[0] ? err : "codec: the hardware refused the input");
	c->nwrit++;
}

static int
nalstart(uchar *p, long n, long i)
{
	return i+3 <= n && p[i] == 0 && p[i+1] == 0 && p[i+2] == 1;
}

/*
 * Whether the unit at u (after its start code) begins a new access
 * unit, given that the one so far has a picture: an access unit
 * delimiter, SEI, a parameter set, or a slice whose first_mb_in_slice
 * is 0 (ue(v) 0 is a single 1 bit, the first after the header).
 */
static int
newau(uchar *u, long n)
{
	int t;

	if(n < 1)
		return 0;
	t = u[0] & 0x1F;
	if(t == 9 || t == 6 || t == 7 || t == 8)
		return 1;
	if(t == 1 || t == 5)
		return n >= 2 && (u[1] & 0x80) != 0;
	return 0;
}

/* the access units in c->in given to the hardware; the last too if end */
static void
splitau(Conv *c, int end)
{
	long i, au, n;
	int vcl, t;
	uchar *p;

	p = c->in;
	n = c->nin;
	au = -1;
	vcl = 0;
	for(i = 0; i+3 < n; i++){
		if(!nalstart(p, n, i))
			continue;
		/* a unit at i, its header at i+3 */
		if(au < 0)
			au = i;
		else if(vcl && newau(p+i+3, n-(i+3))){
			give(c, p+au, i-au);
			au = i;
			vcl = 0;
		}
		t = p[i+3] & 0x1F;
		if(t == 1 || t == 5)
			vcl = 1;
		i += 2;
	}
	if(au < 0){
		/* no start code yet: keep the last bytes, which may begin one */
		if(n > 3){
			memmove(p, p+n-3, 3);
			c->nin = 3;
		}
		return;
	}
	if(end && vcl){
		give(c, p+au, n-au);
		au = n;
	}
	memmove(p, p+au, n-au);
	c->nin = n-au;
}

/* room for need bytes of input; the callers bound need (a frame, Maxau) */
static void
grow(Conv *c, long need)
{
	uchar *b;
	long m;

	if(need <= c->inmax)
		return;
	m = c->inmax ? c->inmax : 64*1024;
	while(m < need)
		m *= 2;
	b = realloc(c->in, m);
	if(b == nil)
		error(Enomem);
	c->in = b;
	c->inmax = m;
}

static void
startconv(Conv *c, Cmdbuf *cb)
{
	char err[ERRMAX];	/* Flawfinder: ignore — filled by the bridge with snprintf */
	int enc, w, h, fps, rate, keyint, aligned, i;
	Queue *q;
	void *s;

	if(c->mode != 0)
		error("codec: already started");
	enc = strcmp(cb->f[0], "encode") == 0;
	if(cb->nf < (enc ? 6 : 4))
		error(enc ? "usage: encode h264 w h fps bitrate [keyint n]" : "usage: decode h264 w h [aligned]");
	if(strcmp(cb->f[1], "h264") != 0)
		error("codec: h264 is the only codec");
	w = strtol(cb->f[2], nil, 10);
	h = strtol(cb->f[3], nil, 10);
	if(w < 16 || h < 16 || w > Maxw || h > Maxh || w % 2 || h % 2)
		error("codec: size: w h, even, 16 to 4096");
	fps = 30;
	rate = 0;
	keyint = 0;
	aligned = 0;
	if(enc){
		fps = strtol(cb->f[4], nil, 10);
		rate = strtol(cb->f[5], nil, 10);
		if(fps < 1 || fps > 240)
			error("codec: fps: 1 to 240");
		if(rate < 10000 || rate > 200000000)
			error("codec: bitrate: 10000 to 200000000 bits a second");
		keyint = fps;
		for(i = 6; i+1 < cb->nf; i += 2)
			if(strcmp(cb->f[i], "keyint") == 0)
				keyint = strtol(cb->f[i+1], nil, 10);
			else
				error("codec: unknown option");
		if(i < cb->nf || keyint < 1 || keyint > 10000)
			error("codec: keyint: 1 to 10000 frames");
	}else{
		for(i = 4; i < cb->nf; i++)
			if(strcmp(cb->f[i], "aligned") == 0)
				aligned = 1;
			else
				error("codec: unknown option");
	}
	c->w = w;
	c->h = h;
	c->fps = fps;
	c->bitrate = rate;
	c->keyint = keyint;
	c->aligned = aligned;
	c->limit = enc ? Encq : Decframes * (long)framesize(c);
	/*
	 * Everything that can fail comes before the conversation is
	 * started, and a failure leaves it as it was: idle, to be started
	 * by another command.  An encoder's input is one frame, at most
	 * Maxw by Maxh of I420 (24 MB), whatever Maxau is.  The queue is
	 * in c->out only once the session is open: data's reader, which
	 * holds no lock while it waits in it, never has one that a
	 * refused command then frees.  (A session's output before that,
	 * if a bridge made any inside its open, has no queue and is not
	 * taken; none does.)
	 */
	if(enc)
		grow(c, framesize(c));
	q = qopen(c->limit + framesize(c), 0, nil, nil);
	if(q == nil)
		error(Enomem);
	err[0] = 0;
	s = codecbridge_open(enc, "h264", w, h, fps, rate, keyint, convout, c, err, sizeof err);
	if(s == nil){
		qfree(q);
		error(err[0] ? err : "codec: no media hardware for that");
	}
	c->nin = 0;
	lock(&convlock);
	c->out = q;
	unlock(&convlock);
	c->s = s;
	c->mode = enc ? Enc : Dec;
}

static long
codecwrite(Chan *ch, void *va, long n, vlong off)
{
	Conv *c;
	Cmdbuf *cb;
	uchar *p;
	long k, fs;

	USED(off);
	c = &convs[QCONV(ch->qid.path)];
	switch(QTYPE(ch->qid.path)){
	case Qctl:
		cb = parsecmd(va, n);
		if(waserror()){
			free(cb);
			nexterror();
		}
		if(cb->nf < 1)
			error(Ebadarg);
		if(strcmp(cb->f[0], "encode") == 0 || strcmp(cb->f[0], "decode") == 0){
			qlock(&c->ql);
			if(waserror()){
				qunlock(&c->ql);
				nexterror();
			}
			startconv(c, cb);
			poperror();
			qunlock(&c->ql);
		}else if(strcmp(cb->f[0], "flush") == 0 || strcmp(cb->f[0], "eof") == 0){
			qlock(&c->ql);
			if(waserror()){
				qunlock(&c->ql);
				nexterror();
			}
			if(c->mode == 0)
				error("codec: not started");
			if(c->mode == Dec && c->nin > 0)
				splitau(c, 1);
			codecbridge_flush(c->s);
			if(strcmp(cb->f[0], "eof") == 0)
				qhangup(c->out, nil);
			poperror();
			qunlock(&c->ql);
		}else
			error("unknown control: encode, decode, flush, eof");
		poperror();
		free(cb);
		return n;
	case Qdata:
		if(c->mode == 0)
			error("codec: not started: write encode or decode to ctl");
		qlock(&c->wl);
		if(waserror()){
			qunlock(&c->wl);
			nexterror();
		}
		waitroom(c);
		qlock(&c->ql);
		if(waserror()){
			qunlock(&c->ql);
			nexterror();
		}
		p = va;
		if(c->mode == Enc){
			fs = framesize(c);
			for(k = n; k > 0; ){
				long m = fs - c->nin;
				if(m > k)
					m = k;
				memmove(c->in + c->nin, p, m);
				c->nin += m;
				p += m;
				k -= m;
				if(c->nin == fs){
					give(c, c->in, fs);
					c->nin = 0;
				}
			}
		}else{
			if(n > Maxau - c->nin)	/* not nin + n, which a long of 32 bits cannot hold */
				error("codec: an access unit past 8 MB");
			grow(c, c->nin + n);
			memmove(c->in + c->nin, p, n);
			c->nin += n;
			splitau(c, c->aligned);
		}
		poperror();
		qunlock(&c->ql);
		poperror();
		qunlock(&c->wl);
		return n;
	}
	error(Eperm);
	return 0;
}

Dev codecdevtab = {
	0x03A8,	/* Ψ */
	"codec",

	devinit,
	codecattach,
	codecwalk,
	codecstat,
	codecopen,
	devcreate,
	codecclose,
	codecread,
	devbread,
	codecwrite,
	devbwrite,
	devremove,
	devwstat,
};
