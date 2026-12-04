/*
 * videobridge — hosts with no camera here (desktops).
 *
 * #Λ is there, and an open of its stream says there is no camera.  For
 * tests, $INFERNODE_VIDEO_FAKE set (to anything) when the emulator
 * starts gives a camera of colour bars: eight bars, white to black,
 * moving a pixel to the left each frame, at the size and rate asked; the
 * front camera's are upside down, so a test can tell them apart.
 */

#include	"dat.h"
#include	"fns.h"
#include	"videobridge.h"

static int	hasfake;
static int	gen;		/* the running fake's generation; a stop ends it */
static int	fw, fh, ffps, fcam;

/* Y, U, V of the eight bars of 75% colour bars, white to black */
static uchar bars[8][3] = {
	{180, 128, 128}, {162, 44, 142}, {131, 156, 44}, {112, 72, 58},
	{84, 184, 198}, {65, 100, 212}, {35, 212, 114}, {16, 128, 128},
};

void
videobridge_init(void)
{
	hasfake = getenv("INFERNODE_VIDEO_FAKE") != nil;	/* Flawfinder: ignore — only its presence is read */
}

static void
fakeproc(void *a)
{
	int g, n, x, y, k, i, cw, ch;
	uchar *f, *u, *v;

	g = (int)(uintptr)a;
	cw = fw/2;
	ch = fh/2;
	n = fw*fh + 2*cw*ch;
	f = malloc(n);
	if(f == nil)
		pexit("", 0);
	u = f + fw*fh;
	v = u + cw*ch;
	for(i = 0; g == gen; i++){
		for(y = 0; y < fh; y++)
			for(x = 0; x < fw; x++){
				k = ((x + i) % fw) * 8 / fw;
				if(fcam)
					k = 7 - k;
				f[y*fw + x] = bars[k][0];
				if(y % 2 == 0 && x % 2 == 0){
					u[(y/2)*cw + x/2] = bars[k][1];
					v[(y/2)*cw + x/2] = bars[k][2];
				}
			}
		videobridge_post_frame(f, fw, fh);
		osmillisleep(1000 / ffps);
	}
	free(f);
	pexit("", 0);
}

int
videobridge_start(int camera, int *w, int *h, int fps, char *err, int errlen)
{
	if(!hasfake){
		snprint(err, errlen, "no camera on this host");
		return -1;
	}
	fw = *w;
	fh = *h;
	ffps = fps;
	fcam = camera;
	gen++;
	kproc("videofake", fakeproc, (void*)(uintptr)gen, 0);
	return 0;
}

void
videobridge_stop(void)
{
	gen++;
}

int
videobridge_offers(char *buf, int n)
{
	if(!hasfake)
		return 0;
	return snprint(buf, n, "back front; any even size; 1 to 120 fps (colour bars)");
}
