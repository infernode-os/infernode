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

/* what a fake was started with: its own, whatever is started after it */
typedef struct Fake Fake;
struct Fake
{
	int	gen, w, h, fps, cam;
};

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

/*
 * The size, rate and camera are the ones it was started with, in a
 * record of its own.  They were globals read again for each pixel: a
 * stop and a start at a larger size while this proc was still in a
 * frame had it fill, and post, past the buffer it made at the old size.
 */
static void
fakeproc(void *a)
{
	int g, n, x, y, k, i, cw, ch, w, h, fps, cam;
	uchar *f, *u, *v;
	Fake *fk;

	fk = a;
	g = fk->gen;
	w = fk->w;
	h = fk->h;
	fps = fk->fps;
	cam = fk->cam;
	free(fk);
	if(w < 2 || h < 2 || fps < 1)
		pexit("", 0);
	cw = w/2;
	ch = h/2;
	n = w*h + 2*cw*ch;
	f = malloc(n);
	if(f == nil)
		pexit("", 0);
	u = f + w*h;
	v = u + cw*ch;
	for(i = 0; g == gen; i++){
		for(y = 0; y < h; y++)
			for(x = 0; x < w; x++){
				k = ((x + i) % w) * 8 / w;
				if(cam)
					k = 7 - k;
				f[y*w + x] = bars[k][0];
				if(y % 2 == 0 && x % 2 == 0 && y/2 < ch && x/2 < cw){
					u[(y/2)*cw + x/2] = bars[k][1];
					v[(y/2)*cw + x/2] = bars[k][2];
				}
			}
		if(g != gen)
			break;
		videobridge_post_frame(f, w, h);
		osmillisleep(1000 / fps);
	}
	free(f);
	pexit("", 0);
}

int
videobridge_start(int camera, int *w, int *h, int fps, char *err, int errlen)
{
	Fake *fk;

	if(!hasfake){
		snprint(err, errlen, "no camera on this host");
		return -1;
	}
	fk = malloc(sizeof *fk);
	if(fk == nil){
		snprint(err, errlen, "no memory for the camera");
		return -1;
	}
	fk->w = *w;
	fk->h = *h;
	fk->fps = fps;
	fk->cam = camera;
	fk->gen = ++gen;
	kproc("videofake", fakeproc, fk, 0);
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
