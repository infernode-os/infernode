/*
 * #Ω / `media` — the host's volume and media keys (media(3)).
 *
 *     #Ω/volume	(rw)  a line a stream, "media 40": 0 to 100; written,
 *			"media 40", "media +10", "media -10",
 *			"media mute" or "media unmute", a line each
 *     #Ω/playing	(r)   "playing" or "stopped"
 *     #Ω/ctl		(w)   play, pause, next, previous, stop
 *
 * InferNode's own mixer is audio(3)'s; this is the machine's.  The
 * platform calls are mediabridge.h's; this file owns the name space and
 * what may be written.
 */

#include	"dat.h"
#include	"fns.h"
#include	"error.h"
#include	"mediabridge.h"

enum
{
	Qdir,
	Qvolume,
	Qplaying,
	Qctl,
};

static
Dirtab mediatab[] =
{
	".",		{Qdir, 0, QTDIR},	0,	DMDIR|0555,
	"volume",	{Qvolume, 0, 0},	0,	0666,
	"playing",	{Qplaying, 0, 0},	0,	0444,
	"ctl",		{Qctl, 0, 0},		0,	0222,
};

static char *streams[] = { "media", "ring", "call", "alarm", "notification" };
static char *keys[] = { "play", "pause", "next", "previous", "stop" };

static int
isone(char *s, char **l, int n)
{
	int i;

	for(i = 0; i < n; i++)
		if(strcmp(s, l[i]) == 0)
			return 1;
	return 0;
}

/* "40", "+10", "-10", "mute" or "unmute"; -1000 none of them */
static int
change(char *s, int *how)
{
	int n, neg;

	if(strcmp(s, "mute") == 0){
		*how = Vmute;
		return 0;
	}
	if(strcmp(s, "unmute") == 0){
		*how = Vunmute;
		return 0;
	}
	neg = 0;
	*how = Vset;
	if(*s == '+' || *s == '-'){
		*how = Vadd;
		neg = *s++ == '-';
	}
	if(*s == 0 || strlen(s) > 3)
		return -1000;
	for(n = 0; *s; s++){
		if(*s < '0' || *s > '9')
			return -1000;
		n = n*10 + *s - '0';
	}
	if(n > 100)
		return -1000;
	return neg ? -n : n;
}

static void
mediainit(void)
{
	mediabridge_init();
}

static Chan*
mediaattach(char *spec)
{
	return devattach(0x03A9, spec);	/* Ω */
}

static Walkqid*
mediawalk(Chan *c, Chan *nc, char **name, int nname)
{
	return devwalk(c, nc, name, nname, mediatab, nelem(mediatab), devgen);
}

static int
mediastat(Chan *c, uchar *db, int n)
{
	return devstat(c, db, n, mediatab, nelem(mediatab), devgen);
}

static Chan*
mediaopen(Chan *c, int omode)
{
	return devopen(c, omode, mediatab, nelem(mediatab), devgen);
}

static void
mediaclose(Chan *c)
{
	USED(c);
}

static long
mediaread(Chan *c, void *va, long n, vlong offset)
{
	char buf[256], err[ERRMAX];	/* Flawfinder: ignore — filled by the bridge, given its size */
	int m;

	if(c->qid.type & QTDIR)
		return devdirread(c, va, n, mediatab, nelem(mediatab), devgen);
	err[0] = 0;
	switch((ulong)c->qid.path){
	case Qvolume:
		m = mediabridge_volumes(buf, sizeof buf - 1, err, sizeof err);
		if(m < 0)
			error(err);
		buf[m] = 0;
		return readstr(offset, va, n, buf);
	case Qplaying:
		m = mediabridge_playing(err, sizeof err);
		if(m < 0)
			error(err);
		return readstr(offset, va, n, m ? "playing\n" : "stopped\n");
	}
	error(Eperm);
	return 0;
}

static long
mediawrite(Chan *c, void *va, long n, vlong offset)
{
	char buf[256], err[ERRMAX], *lines[8], *f[3];	/* Flawfinder: ignore — n checked before the copy */
	char *name[8];
	int i, nl, nf, how[8], v[8];

	USED(offset);
	if(n >= sizeof buf)
		error(Etoobig);
	memmove(buf, va, n);
	buf[n] = 0;
	err[0] = 0;
	nl = getfields(buf, lines, nelem(lines), 1, "\r\n");
	switch((ulong)c->qid.path){
	case Qvolume:
		/* all of them read before any is done */
		for(i = 0; i < nl; i++){
			nf = getfields(lines[i], f, nelem(f), 1, " \t");
			if(nf != 2 || (v[i] = change(f[1], &how[i])) == -1000)
				error("usage: stream 0-100|+n|-n|mute|unmute");
			if(!isone(f[0], streams, nelem(streams)))
				error("no such stream: media ring call alarm notification");
			name[i] = f[0];
		}
		for(i = 0; i < nl; i++)
			if(mediabridge_volume(name[i], how[i], v[i], err, sizeof err) < 0)
				error(err);
		return n;
	case Qctl:
		if(nl != 1 || !isone(lines[0], keys, nelem(keys)))
			error("usage: play|pause|next|previous|stop");
		if(mediabridge_key(lines[0], err, sizeof err) < 0)
			error(err);
		return n;
	}
	error(Eperm);
	return 0;
}

Dev mediadevtab = {
	0x03A9,	/* Ω */
	"media",

	mediainit,
	mediaattach,
	mediawalk,
	mediastat,
	mediaopen,
	devcreate,
	mediaclose,
	mediaread,
	devbread,
	mediawrite,
	devbwrite,
	devremove,
	devwstat,
};
