/*
 * (This file was os/bcm2837/screen.c. It moved here unchanged when a
 * second board, os/virt, turned out to need every line of it: all it
 * asks of a board is boardfb(), an Fbinfo for a linear XRGB32
 * framebuffer, wherever that came from.)
 *
 * The framebuffer, presented to devdraw.
 *
 * This is the whole board-specific half of having a GUI, and it is
 * small because it should be: libmemdraw does every pixel of the
 * compositing, devdraw serves /dev/draw on top of it, and the board's
 * only job is to say where the screen is and what shape it is.
 *
 * OWNERSHIP. The framebuffer console (fbcons.c) draws characters into
 * the same memory. Both cannot own it, and the resolution here is that
 * the console gives way: attaching a screen tells fbcons to stop, and
 * from then on the pixels belong to the draw device. Trying to share it
 * would mean the console scribbling text over a window system's output
 * at unpredictable moments, which is worse than losing the console --
 * and the console is not lost anyway, because the serial one is still
 * there and is where kernel messages have always gone.
 */

#include	"u.h"
#include	"../port/lib.h"
#include	"mem.h"
#include	"dat.h"
#include	"fns.h"
#include	"io.h"
#include	"../port/error.h"
#include	"board.h"

#define	Image	IMAGE
#include	<draw.h>
#include	<memdraw.h>
#include	<memlayer.h>
#include	<cursor.h>
#include	"screen.h"

static Fbinfo *screenfb;
static int cursorstarted;

extern Cursor arrow;			/* Inferno's own, defined below */
void	setcursor(Cursor*);
static void	swcursorproc(void*);
extern void	drawqlock(void);		/* devdraw's lock: the screen's pixels */
extern void	drawqunlock(void);

/*
 * Hand devdraw the screen.
 *
 * The pixel format is not a guess. mailbox.c asks the firmware for
 * order 0, which puts blue at the lowest address, so a little-endian
 * 32-bit load reads 0xXXRRGGBB -- and that is exactly XRGB32 in
 * memdraw's channel notation. Getting this wrong does not fail: it
 * draws, in the wrong colours.
 *
 * width is in 32-bit WORDS per scanline, not bytes, which is what
 * memdraw means by width. The framebuffer's pitch is in bytes and the
 * firmware chooses it, so it is divided rather than computed from the
 * width in pixels -- a padded scanline is normal and assuming
 * otherwise skews every row after the first.
 *
 * softscreen is 0: drawing goes straight into the framebuffer the GPU
 * scans out, so there is no second copy to flush from.
 */
/* diagnostic counters, printed by the S debug key: what the pointer path costs */
ulong ncursorat, ndrawcursor, nflushscreen;

/*
 * Where the screen's pixels are: the top of the framebuffer, which is
 * what the glass shows -- the console never moves the scanout window
 * (os/fb/fbcons.c, screenscroll). Everything that touches screen pixels
 * -- the draw device, the software cursor, the debug captures -- goes
 * through here.
 */
static uchar*
screenbase(void)
{
	return (uchar*)screenfb->base;
}

uchar*
attachscreen(Rectangle *r, ulong *chan, int *d, int *width, int *softscreen)
{
	Fbinfo *fb;

	fb = boardfb();
	if(fb == nil || fb->base == 0 || fb->depth != 32)
		return nil;

	screenfb = fb;

	/*
	 * The console stops here.
	 *
	 * Done at attach rather than at boot so that a machine which
	 * never opens /dev/draw keeps its framebuffer console -- which is
	 * every machine, until something actually wants to draw.
	 */
	fbconsstop();

	r->min.x = 0;
	r->min.y = 0;
	r->max.x = fb->width;
	r->max.y = fb->height;

	*chan = XRGB32;
	*d = 32;
	*width = fb->pitch / sizeof(ulong);
	/*
	 * "Soft" screen, although the pixels go straight into scanout
	 * memory and nothing is ever copied: devdraw only reports the
	 * rectangles it has drawn through flushmemscreen() for a soft
	 * screen (addflush returns at once for a hard one), and that
	 * report is what keeps the SOFTWARE CURSOR honest. Declared
	 * hard, a whole desktop session produced fourteen flushes:
	 * every window draw under the shown cursor silently invalidated
	 * its saved patch, and each mouse move then put stale pixels
	 * back -- a flicker that followed the cursor across whatever had
	 * repainted last. Counted, not guessed: pointer moves in the
	 * dozens per second, draw flushes zero.
	 */
	*softscreen = 1;

	/*
	 * Give the screen a pointer the moment it becomes a screen.
	 * Waiting for a program to set one means waiting for ever.
	 */
	setcursor(&arrow);
	if(!cursorstarted){
		cursorstarted = 1;
		kproc("swcursor", swcursorproc, nil, 0);
	}

	return screenbase();
}

/*
 * Nothing to do, and it is worth saying why rather than leaving an
 * empty function.
 *
 * flushmemscreen exists for screens that are drawn into a soft buffer
 * and copied out, or that live behind a bus the CPU cannot write
 * through. Neither applies: attachscreen hands back the actual scanout
 * memory, and mmu.c maps it Normal non-cacheable, so a store is visible
 * to the GPU without any maintenance.
 */

/*
 * No palette on a 32-bit direct-colour screen. Returning failure is the
 * honest answer -- devdraw only asks for indexed screens.
 */
void
getcolor(ulong p, ulong *pr, ulong *pg, ulong *pb)
{
	USED(p); USED(pr); USED(pg); USED(pb);
}

int
setcolor(ulong p, ulong r, ulong g, ulong b)
{
	USED(p); USED(r); USED(g); USED(b);
	return 0;
}

/*
 * Blanking is not wired to anything.
 *
 * The firmware can turn the panel's backlight off through the mailbox
 * and HDMI has its own power management, but neither is driven yet.
 * Reporting that rather than silently doing nothing keeps the idle
 * timer honest about what it achieved.
 */
/*
 * blankscreen only. blanktime and drawblankscreen belong to devdraw --
 * they are its side of the contract, not the board's, and defining them
 * here as well is a duplicate symbol.
 */
void
blankscreen(int blank)
{
	USED(blank);
}

/*
 * The cursor.
 *
 * There is no hardware cursor on this SoC's scanout path, so this is a
 * software one: the pixels under it are saved, the cursor is painted
 * over them, and they are put back before anything else touches that
 * part of the screen. Without it the pointer is invisible and the
 * machine is unusable with a mouse even though the mouse works
 * perfectly -- which is exactly how it presented.
 *
 * The shape arrives through drawcursor(), which is the interface
 * include/cursor.h declares and every emu graphics backend implements.
 * Its format is not obvious and is taken from emu/MacOSX/win.c rather
 * than guessed at:
 *
 *	the bounds cover BOTH masks, stacked, so the real height is
 *	(maxy - miny) / 2;
 *	bpl is bytesperline at ONE bit per pixel;
 *	data holds the CLEAR mask for h rows, then the SET mask for h;
 *	a pixel is opaque where clr|set, black where set, white where
 *	clr and not set;
 *	hotx and hoty are NEGATIVE offsets from the pointer to the
 *	top-left of the shape.
 */

enum {
	Dumpcols = 100,			/* the console dump's shape */
	Dumprows = 40,
	Curswid = 32,			/* the most this will render */
	Curshgt = 32,
};

static struct {
	Lock	l;
	int	loaded;			/* a shape has been given */
	int	shown;			/* it is currently on the screen */
	int	w, h;			/* of the shape */
	int	hotx, hoty;
	uchar	clr[Curswid/8 * Curshgt];
	uchar	set[Curswid/8 * Curshgt];
	Point	pos;			/* where the pointer is */
	Point	at;			/* where the saved pixels came from */
	int	sw, sh;			/* how much was saved */
	u32int	save[Curswid * Curshgt];
} swc;

/*
 * Put back what the cursor is covering. Must be called with swc.l held.
 */
static void
swcursoff(void)
{
	u32int *fb;
	int x, y, stride;

	if(!swc.shown || screenfb == nil)
		return;
	stride = screenfb->pitch / sizeof(u32int);
	fb = (u32int*)screenbase();
	for(y = 0; y < swc.sh; y++)
		for(x = 0; x < swc.sw; x++)
			fb[(swc.at.y + y) * stride + swc.at.x + x] =
				swc.save[y * Curswid + x];
	swc.shown = 0;
}

/*
 * Save what is there and paint the cursor. Must be called with swc.l
 * held.
 */
static void
swcurson(void)
{
	u32int *fb;
	int x, y, stride, bpl, bit, byte;
	Point p;

	if(swc.shown || !swc.loaded || screenfb == nil)
		return;

	p.x = swc.pos.x + swc.hotx;
	p.y = swc.pos.y + swc.hoty;

	/*
	 * Clip to the screen. A cursor near an edge is drawn in part
	 * rather than not at all, and -- more to the point -- a cursor
	 * PAST an edge must not write outside the framebuffer.
	 */
	if(p.x < 0) p.x = 0;
	if(p.y < 0) p.y = 0;
	/* wholly past the far edges: the sums below would pass an int */
	if(p.x >= (int)screenfb->width || p.y >= (int)screenfb->height)
		return;
	swc.sw = swc.w;
	swc.sh = swc.h;
	if(p.x + swc.sw > (int)screenfb->width)
		swc.sw = (int)screenfb->width - p.x;
	if(p.y + swc.sh > (int)screenfb->height)
		swc.sh = (int)screenfb->height - p.y;
	if(swc.sw <= 0 || swc.sh <= 0)
		return;

	stride = screenfb->pitch / sizeof(u32int);
	fb = (u32int*)screenbase();
	bpl = (swc.w + 7) / 8;

	for(y = 0; y < swc.sh; y++){
		for(x = 0; x < swc.sw; x++){
			swc.save[y * Curswid + x] =
				fb[(p.y + y) * stride + p.x + x];
			byte = y * bpl + (x >> 3);
			bit = 0x80 >> (x & 7);
			if(swc.set[byte] & bit)
				fb[(p.y + y) * stride + p.x + x] = 0x00000000;
			else if(swc.clr[byte] & bit)
				fb[(p.y + y) * stride + p.x + x] = 0x00FFFFFF;
		}
	}
	swc.at = p;
	swc.shown = 1;
}

/*
 * Take the cursor off the screen if this rectangle meets it, and only
 * then. It goes back at the end of the draw batch (swcursorshow) or at
 * the next pointer move, whichever is first.
 */
static ulong navoid;

static void
swcursoravoid(Rectangle r)
{
	lock(&swc.l);
	if(swc.shown
	&& r.min.x < swc.at.x + swc.sw && swc.at.x < r.max.x
	&& r.min.y < swc.at.y + swc.sh && swc.at.y < r.max.y){
		swcursoff();
		navoid++;
	}
	unlock(&swc.l);
}

/*
 * memdraw's hook, called at the top of every memimagedraw with what is
 * about to be drawn, and the ONE place every drawing operation passes
 * through: fills, copies, strings, lines, window moves, all of it.
 *
 * This is how the Plan 9 Raspberry Pi port keeps a software cursor out
 * of the way, in its bcm/screen.c: the cursor comes off only when an
 * operation's destination, source or mask is the framebuffer AND its
 * rectangle meets the cursor's. The destination, because the draw
 * would go over it; the source and mask, because the cursor's pixels
 * would be copied along with the content. It comes off BEFORE the
 * operation runs, so the saved patch under it is never stale.
 *
 * It replaces taking the cursor off for every draw batch from every
 * client, which was always right and, the cursor living in the scanout
 * memory itself, was an erase and a repaint in the visible frame each
 * time: an app animating thirty times a second made the pointer blink
 * thirty times a second from the far side of the screen (#654).
 *
 * Nothing is drawn here: 0 says "not handled, do it in software".
 */
int
hwdraw(Memdrawparam *par)
{
	uchar *fb;

	if(par == nil || screenfb == nil)
		return 0;
	fb = (uchar*)screenbase();
	if(par->dst != nil && par->dst->data != nil && par->dst->data->bdata == fb)
		swcursoravoid(par->r);
	if(par->src != nil && par->src->data != nil && par->src->data->bdata == fb)
		swcursoravoid(par->sr);
	if(par->mask != nil && par->mask->data != nil && par->mask->data->bdata == fb)
		swcursoravoid(par->mr);
	return 0;
}

void
flushmemscreen(Rectangle r)
{
	/*
	 * Nothing to do, and that is a correction.
	 *
	 * attachscreen hands back the real scanout memory, so there is
	 * nothing to copy out. What this did do was mend the software
	 * cursor: where the flushed rectangle met a displayed cursor it kept
	 * the pixels inside the rectangle as "just drawn", put the saved
	 * ones back outside it, and saved the lot afresh as what the cursor
	 * covers. That was sound while devdraw took the cursor off for the
	 * whole of every batch, because then a cursor still displayed here
	 * had been put back after the drawing.
	 *
	 * It stopped being sound with #654. The cursor now stays on the
	 * screen unless an operation meets it (hwdraw, above), and the
	 * rectangle passed here is the BOUNDING BOX of a batch, not the
	 * pixels drawn. A login screen that draws a field in the middle and
	 * a label in a corner flushes a box that covers a cursor nothing
	 * touched; the cursor's own pixels were then taken for new content
	 * and saved as the background, and the next move put an arrow back
	 * where the arrow had been. Found on the board the first time this
	 * ran there: the pointer moved and a second arrow stayed at 0,0.
	 *
	 * So the cursor is only ever taken off BEFORE something writes
	 * under it: by hwdraw for everything that goes through memdraw, and
	 * by devdraw itself for the two operations that do not (loading
	 * pixels into the screen, and reading them out). The saved patch is
	 * then never stale and there is nothing here to mend.
	 */
	USED(r);
	nflushscreen++;
}

/*
 * Move the cursor. Called from the pointer device on every position
 * change.
 *
 * It only says where the pointer is; swcursorproc moves the picture,
 * holding the draw device's lock. Moving it here, under swc.l alone,
 * put the cursor on the screen in the middle of whatever devdraw was
 * drawing: hwdraw takes it off before an operation that meets it, and
 * a move then painted it back while the operation was still running.
 * A window dragged across the screen is a copy of the screen onto
 * itself with the pointer inside it, moving: the copy took the freshly
 * painted cursor along with the window's pixels and left it where the
 * window landed, and a fill under way was saved half done as "what the
 * cursor covers" and put back at the next move. It showed once drawing
 * let the Dis VM go (#1301): until then the program that writes
 * /dev/pointer could not run while another's draw was in the kernel.
 * The Plan 9 Pi port moves its cursor under drawlock for the same
 * reason. A kproc, so that a button's event does not wait for a long
 * draw, and so that this may be called where a qlock may not be taken.
 */
static Rendez swcr;
static int swcmoved;

static int
swcismoved(void *v)
{
	USED(v);
	return swcmoved;
}

static void
swcursorproc(void *v)
{
	USED(v);
	for(;;){
		sleep(&swcr, swcismoved, nil);
		drawqlock();
		lock(&swc.l);
		swcmoved = 0;
		swcursoff();
		swcurson();
		unlock(&swc.l);
		drawqunlock();
	}
}

void
swcursorat(int x, int y)
{
	ncursorat++;
	lock(&swc.l);
	swc.pos.x = x;
	swc.pos.y = y;
	swcmoved = 1;
	unlock(&swc.l);
	wakeup(&swcr);
}

/*
 * Take the cursor off the screen for the duration of somebody else's
 * drawing, and put it back afterwards.
 *
 * Coarse on purpose: devdraw calls these around a whole message batch
 * rather than per operation, so drawing never has to know where the
 * cursor is and the cursor never has to know what was drawn.
 */
void
swcursorhide(void)
{
	lock(&swc.l);
	swcursoff();
	unlock(&swc.l);
}

void
swcursorshow(void)
{
	lock(&swc.l);
	swcurson();
	unlock(&swc.l);
}

/*
 * The cursor to start with, and it is Inferno's own.
 *
 * Taken verbatim from upstream os/pc/screen.c, where it has been since
 * long before this port. It is 16x16, two bytes a row, clear mask then
 * set mask -- which is exactly the shape of the Cursor struct
 * screen.h already declares here, CURSWID and CURSHGT both 16.
 *
 * A default is needed at all because nothing supplies one: Inferno's
 * Draw module has no cursor call, and wmlib writes /dev/cursor only
 * when a program wants a DIFFERENT shape. On a hosted system the arrow
 * you see belongs to the host's window system. There is no host here,
 * which is why the mouse worked and the screen showed nothing to say
 * where it was.
 */
Cursor arrow = {
	{ -1, -1 },
	{ 0xFF, 0xFF, 0x80, 0x01, 0x80, 0x02, 0x80, 0x0C, 
	  0x80, 0x10, 0x80, 0x10, 0x80, 0x08, 0x80, 0x04, 
	  0x80, 0x02, 0x80, 0x01, 0x80, 0x02, 0x8C, 0x04, 
	  0x92, 0x08, 0x91, 0x10, 0xA0, 0xA0, 0xC0, 0x40, 
	},
	{ 0x00, 0x00, 0x7F, 0xFE, 0x7F, 0xFC, 0x7F, 0xF0, 
	  0x7F, 0xE0, 0x7F, 0xE0, 0x7F, 0xF0, 0x7F, 0xF8, 
	  0x7F, 0xFC, 0x7F, 0xFE, 0x7F, 0xFC, 0x73, 0xF8, 
	  0x61, 0xF0, 0x60, 0xE0, 0x40, 0x40, 0x00, 0x00, 
	},
};

/*
 * Load a Cursor -- the kernel's own form, as above -- rather than a
 * Drawcursor, which is the form a program writes to /dev/cursor.
 */
void
setcursor(Cursor *c)
{
	lock(&swc.l);
	swcursoff();
	swc.w = CURSWID;
	swc.h = CURSHGT;
	swc.hotx = c->offset.x;
	swc.hoty = c->offset.y;
	memmove(swc.clr, c->clr, sizeof c->clr);
	memmove(swc.set, c->set, sizeof c->set);
	swc.loaded = 1;
	swcurson();
	unlock(&swc.l);
}

void
drawcursor(Drawcursor *c)
{
	int h, bpl, y, n;

	ndrawcursor++;
	/*
	 * A new shape is the old one taken off and the new one painted,
	 * and like a move it must not happen in the middle of a draw:
	 * devdraw's lock first. This is /dev/cursor's write, a process.
	 */
	drawqlock();
	lock(&swc.l);
	swcursoff();

	if(c == nil || c->data == nil || c->minx >= c->maxx){
		/*
		 * BACK TO THE ARROW, not to nothing.
		 *
		 * Clearing the cursor is how a program says "I am done with
		 * mine" -- acme does it from acmeexit through
		 * cursorswitch(nil) -- and it means restore the default,
		 * which is what Plan 9's devmouse does for a zero-length
		 * write to /dev/cursor. Blanking instead leaves the machine
		 * with no pointer at all, and the kernel's arrow is set
		 * once at startup and never set again, so it never comes
		 * back: run acme once and the cursor is gone for the rest
		 * of the session.
		 */
		unlock(&swc.l);
		setcursor(&arrow);
		drawqunlock();
		return;
	}

	h = (c->maxy - c->miny) / 2;	/* the bounds cover both masks */
	bpl = bytesperline(Rect(c->minx, c->miny, c->maxx, c->maxy), 1);
	swc.w = c->maxx - c->minx;
	if(swc.w > Curswid)
		swc.w = Curswid;
	swc.h = h;
	if(swc.h > Curshgt)
		swc.h = Curshgt;
	swc.hotx = c->hotx;
	swc.hoty = c->hoty;

	n = (swc.w + 7) / 8;
	if(n > bpl)
		n = bpl;
	memset(swc.clr, 0, sizeof swc.clr);
	memset(swc.set, 0, sizeof swc.set);
	for(y = 0; y < swc.h; y++){
		memmove(swc.clr + y * ((swc.w + 7) / 8), c->data + y * bpl, n);
		memmove(swc.set + y * ((swc.w + 7) / 8),
			c->data + h * bpl + y * bpl, n);
	}
	swc.loaded = 1;

	swcurson();
	unlock(&swc.l);
	drawqunlock();
}

/*
 * Show the screen on the serial console.
 *
 * Bound to a debug key so that "what is on the display" can be answered
 * from here, over the one wire that always works, without a network, a
 * 9P mount, a filesystem or a command typed at a shell -- every one of
 * which failed at some point while trying to answer exactly that
 * question, and each failure looked like a fault in something else.
 *
 * /dev/screen is the real interface and is the one a program should
 * use; this is for when there is no working way to run a program.
 *
 * It prints characters, not pixels: the framebuffer is 1.5MB and the
 * console is 115200 baud, so a faithful dump would take two minutes and
 * still not be readable as a picture. Each character is one cell of the
 * screen, shaded by the average brightness of the pixels in it, which
 * is enough to tell a blank screen from a desktop, and a desktop from a
 * desktop with a window on it.
 */
static void
screendump(void)
{
	static char shade[] = " .:-=+*#%@";
	u32int *fb;
	int cx, cy, x, y, stride, cw, ch, sum, n, i;
	char line[Dumpcols+2];

	if(screenfb == nil || screenfb->base == 0){
		uartputstr("screen: no framebuffer\n");
		return;
	}

	stride = screenfb->pitch / sizeof(u32int);
	fb = (u32int*)screenbase();
	/*
	 * Start where the PANEL is looking, not at the top of the
	 * buffer: the console scrolls by moving the scanout window, and
	 * dumping from the top reported a blank screen while the console
	 * was full of text.
	 */
	cw = screenfb->width / Dumpcols;
	ch = screenfb->height / Dumprows;
	if(cw < 1) cw = 1;
	if(ch < 1) ch = 1;

	uartputstr("screen: ");
	uartputd(screenfb->width);
	uartputstr("x");
	uartputd(screenfb->height);
	uartputstr(", one character per ");
	uartputd(cw);
	uartputstr("x");
	uartputd(ch);
	uartputstr(" pixels, base ");
	uartputstr("  cursorat=");
	uartputd(ncursorat);
	uartputstr(" drawcursor=");
	uartputd(ndrawcursor);
	uartputstr(" flushes=");
	uartputd(nflushscreen);
	uartputstr("\n  base=");
	uartputx((ulong)screenfb->base);
	uartputstr(" stride ");
	uartputd(stride);
	uartputstr(" px(5,5)=");
	uartputx(fb[5*stride + 5]);
	uartputstr(" px(320,240)=");
	uartputx(fb[240*stride + 320]);
	uartputstr("\n");

	for(cy = 0; cy < Dumprows; cy++){
		for(cx = 0; cx < Dumpcols; cx++){
			sum = 0;
			n = 0;
			/*
			 * Sample rather than average every pixel: four
			 * points a cell is plenty to shade by and keeps
			 * this from taking longer than the thing it is
			 * meant to diagnose.
			 */
			for(y = cy*ch; y < (cy+1)*ch; y += (ch+1)/2){
				for(x = cx*cw; x < (cx+1)*cw; x += (cw+1)/2){
					if(x >= (int)screenfb->width
					|| y >= (int)screenfb->height)
						continue;
					i = fb[y*stride + x];
					/* rough luminance, integer only */
					sum += ((i>>16 & 0xFF)*77
						+ (i>>8 & 0xFF)*151
						+ (i & 0xFF)*28) >> 8;
					n++;
				}
			}
			if(n == 0)
				n = 1;
			i = (sum/n) * (nelem(shade)-1) / 255;
			if(i < 0) i = 0;
			if(i > nelem(shade)-2) i = nelem(shade)-2;
			line[cx] = shade[i];
		}
		line[Dumpcols] = '\n';
		line[Dumpcols+1] = 0;
		uartputstr(line);
	}
}

void
screendumpkey(void)
{
	screendump();
}

/*
 * The screen as an actual picture, over the console, in hex.
 *
 * The shaded-character dump above answers "is anything there". This
 * answers "what is it", which sometimes only a picture can. It is here
 * because the alternatives are not dependable on this board: the 9P
 * mount that carries /dev/screen drops the connection part way through
 * a transfer, and typing the commands to start one cannot be done once
 * a window system is running -- /dev/cons and /dev/keyboard are the
 * same queue in devcons, so the shell and the window system split the
 * keystrokes between them. A debug key needs neither.
 *
 * Every fourth pixel in each direction. That is 200x120 for this panel,
 * about 150KB of hex, thirteen seconds at 115200 -- where the whole
 * screen would be 1.5MB and two minutes. Enough to see a desktop, a
 * window, a menu and a cursor.
 */
static void
screenhex(void)
{
	static char hex[] = "0123456789abcdef";
	u32int *fb;
	int x, y, stride, w, h;
	ulong v;
	char line[7];

	if(screenfb == nil || screenfb->base == 0){
		uartputstr("IMG none\n");
		return;
	}
	stride = screenfb->pitch / sizeof(u32int);
	/*
	 * From the offset the FIRMWARE reports, not the one software
	 * thinks it set: the two disagreed for a day, and every capture
	 * taken through the software value showed a screen the glass
	 * was not displaying. When the firmware will not answer, fall
	 * back to the console's number -- and SAY so in the header, so
	 * a capture can never again silently claim glass truth it does
	 * not have.
	 */
	fb = (u32int*)screenbase();
	uartputstr("IMG ");
	uartputd(screenfb->width / 4);
	uartputstr(" ");
	uartputd(screenfb->height / 4);
	uartputstr("\n");
	w = screenfb->width / 4;
	h = screenfb->height / 4;

	line[6] = 0;
	for(y = 0; y < h; y++){
		for(x = 0; x < w; x++){
			v = fb[(y*4)*stride + x*4];
			line[0] = hex[(v>>20) & 0xF];
			line[1] = hex[(v>>16) & 0xF];
			line[2] = hex[(v>>12) & 0xF];
			line[3] = hex[(v>>8) & 0xF];
			line[4] = hex[(v>>4) & 0xF];
			line[5] = hex[v & 0xF];
			uartputstr(line);
		}
		uartputstr("\n");
	}
	uartputstr("IMGEND\n");
}

void
screenhexkey(void)
{
	screenhex();
}
