/*
 * mediabridge — hosts whose volume InferNode does not reach.
 *
 * #Ω is there, and every read and write says so.  For tests,
 * $INFERNODE_MEDIA_FAKE set when the emulator starts gives three streams,
 * media at its number, ring at 50 and alarm at 60, and a player the keys start and stop.
 */

#include	"dat.h"
#include	"fns.h"
#include	"mediabridge.h"

static int	hasfake, playing;
static int	level[3] = {0, 50, 60}, muted[3];
static char	*fname[3] = {"media", "ring", "alarm"};
static char	none[] = "no media control on this host";

void
mediabridge_init(void)
{
	char *s;

	s = getenv("INFERNODE_MEDIA_FAKE");	/* Flawfinder: ignore — the user's own setting for tests; read by atoi and bounded */
	if(s == nil)
		return;
	level[0] = atoi(s);	/* Flawfinder: ignore — bounded below */
	if(level[0] < 0 || level[0] > 100)
		level[0] = 0;
	hasfake = 1;
}

static int
check(char *err, int errlen)
{
	if(hasfake)
		return 0;
	snprint(err, errlen, "%s", none);
	return -1;
}

int
mediabridge_volumes(char *buf, int n, char *err, int errlen)
{
	int i, m;

	if(check(err, errlen) < 0)
		return -1;
	for(m = i = 0; i < nelem(fname); i++)
		m += snprint(buf+m, n-m, "%s %d\n", fname[i], muted[i] ? 0 : level[i]);
	return m;
}

int
mediabridge_volume(const char *stream, int how, int n, char *err, int errlen)
{
	int i;

	if(check(err, errlen) < 0)
		return -1;
	for(i = 0; i < nelem(fname); i++)
		if(strcmp(stream, fname[i]) == 0)
			break;
	if(i == nelem(fname)){
		snprint(err, errlen, "no %s volume on this host", stream);
		return -1;
	}
	switch(how){
	case Vmute:
	case Vunmute:
		muted[i] = how == Vmute;
		return 0;
	case Vadd:
		n += level[i];
		break;
	}
	level[i] = n < 0 ? 0 : n > 100 ? 100 : n;
	muted[i] = 0;
	return 0;
}

int
mediabridge_playing(char *err, int errlen)
{
	if(check(err, errlen) < 0)
		return -1;
	return playing;
}

int
mediabridge_key(const char *key, char *err, int errlen)
{
	if(check(err, errlen) < 0)
		return -1;
	playing = strcmp(key, "pause") != 0 && strcmp(key, "stop") != 0;
	return 0;
}
