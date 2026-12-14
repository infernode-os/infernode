/*
 * memlaffinewarp: memaffinewarp onto layers (windows), as memdraw is
 * onto them in draw.c.  From 9front's sys/src/libmemlayer/warp.c (MIT
 * licence, see NOTICE), with this change:
 *  - a source that is a window is read only inside the window.  A clear
 *    window's pixels are its screen's, and 9front's gave memaffinewarp
 *    the screen's image in its place with nothing to say which part of
 *    it was the window: the matrix and the source point are the
 *    client's, so a client warped the rest of the screen, other
 *    clients' windows with it, into an image of its own and read it
 *    back (memldraw clips the source by drawclip; a warp has no source
 *    rectangle to clip).  The window's part goes with the screen's
 *    image as a source clip (memaffinewarpclip), through every
 *    substitution, and a window's own clip bounds what is read of it,
 *    as an image's does.
 */
#include "lib9.h"
#include "draw.h"
#include "memdraw.h"
#include "memlayer.h"
struct Draw
{
	Memlayer	*dstlayer;
	Point		dp;
	Memimage	*src;
	Point		sp;
	Memimage	*msk;
	Point		mp;
	Warp		*warp;
	int		smooth;
	int		op;
	Rectangle	*sclip;
};

static void	lwarp(Memimage*, Point, Rectangle, Memimage*, Point, Memimage*, Point, Warp*, int, int, Rectangle*);

static
void
ldrawop(Memimage *dst, Rectangle screenr, Rectangle clipr, void *etc, int insave)
{
	struct Draw *d;
	Rectangle r;
	Point dp;

	d = etc;
	if(insave && d->dstlayer->save == nil)
		return;

	if(insave){
		dp = subpt(d->dp, d->dstlayer->delta);
		r = rectsubpt(screenr, d->dstlayer->delta);
		clipr = rectsubpt(clipr, d->dstlayer->delta);
	}else{
		dp = d->dp;
		r = screenr;
	}

	/* now in logical coordinates */

	/* clipr may have narrowed what we should draw on, so clip if necessary */
	if(!rectinrect(r, clipr) && rectclip(&r, clipr) == 0)
		return;
	lwarp(dst, dp, r, d->src, d->sp, d->msk, d->mp, d->warp, d->smooth, d->op, d->sclip);
}

void
memlaffinewarp(Memimage *dst, Point dp0, Rectangle r, Memimage *src, Point p0,
	Memimage *msk, Point p1, Warp *w, int smooth, int op)
{
	lwarp(dst, dp0, r, src, p0, msk, p1, w, smooth, op, nil);
}

/*
 * sclip, if not nil, is the part of src that may be read, in src's
 * coordinates: src stands there for a window that was put aside for
 * its screen's image or its save area.
 */
static void
lwarp(Memimage *dst, Point dp0, Rectangle r, Memimage *src, Point p0,
	Memimage *msk, Point p1, Warp *w, int smooth, int op, Rectangle *sclip)
{
	struct Draw d;
	Rectangle srcr, tr, sc;
	Memlayer *dl, *sl;

	if(sclip != nil){
		sc = *sclip;
		sclip = &sc;
	}

    Top:
	if(dst->layer == nil && src->layer == nil){
		memaffinewarpclip(dst, dp0, r, src, p0, msk, p1, w, smooth, op, sclip);
		return;
	}

	if(badrect(r))
		return;
	if(!rectclip(&r, dst->r) || !rectclip(&r, dst->clipr))
		return;

	/*
	 * What may be read of src: its clip within its rectangle, and
	 * within what it stands for.  With nothing to read there is
	 * nothing to draw, as memaffinewarp has it.
	 */
	srcr = src->clipr;
	if(!rectclip(&srcr, src->r))
		return;
	if(sclip != nil && !rectclip(&srcr, *sclip))
		return;

	/*
 	 * Convert to screen coordinates.
	 */
	dl = dst->layer;
	if(dl != nil){
		dp0.x += dl->delta.x;
		dp0.y += dl->delta.y;
		r.min.x += dl->delta.x;
		r.min.y += dl->delta.y;
		r.max.x += dl->delta.x;
		r.max.y += dl->delta.y;
    Clearlayer:
		if(dl->clear){
			if(src == dst){
				p0.x += dl->delta.x;
				p0.y += dl->delta.y;
				src = dl->screen->image;
				/* the window's part of its screen */
				sc = rectaddpt(srcr, dl->delta);
				sclip = &sc;
			}
			dst = dl->screen->image;
			goto Top;
		}
	}

	sl = src->layer;
	if(sl != nil){
		p0.x += sl->delta.x;
		p0.y += sl->delta.y;
		srcr.min.x += sl->delta.x;
		srcr.min.y += sl->delta.y;
		srcr.max.x += sl->delta.x;
		srcr.max.y += sl->delta.y;
	}

	/*
	 * Now everything is in screen coordinates.
	 * dst and src are images or obscured layers.
	 */

	/*
	 * if dst and src are the same layer, just draw in save area and expose.
	 */
	if(dl != nil && dst == src){
		if(dl->save == nil)
			return;	/* refresh function makes this case unworkable */
		if(rectXrect(r, srcr)){
			tr = r;
			if(srcr.min.x < tr.min.x)
				tr.min.x = srcr.min.x;
			if(srcr.min.y < tr.min.y)
				tr.min.y = srcr.min.y;
			if(srcr.max.x > tr.max.x)
				tr.max.x = srcr.max.x;
			if(srcr.max.y > tr.max.y)
				tr.max.y = srcr.max.y;
			memlhide(dst, tr);
		}else{
			memlhide(dst, r);
			memlhide(dst, srcr);
		}
		sc = rectsubpt(srcr, sl->delta);
		lwarp(dl->save, subpt(dp0, dl->delta), rectsubpt(r, dl->delta),
			dl->save, subpt(p0, sl->delta), msk, p1, w, smooth, op, &sc);
		memlexpose(dst, r);
		return;
	}

	if(sl != nil){
		if(sl->clear){
			src = sl->screen->image;
			/* the window's part of its screen */
			sc = srcr;
			sclip = &sc;
			if(dl != nil){
				dp0.x -= dl->delta.x;
				dp0.y -= dl->delta.y;
				r.min.x -= dl->delta.x;
				r.min.y -= dl->delta.y;
				r.max.x -= dl->delta.x;
				r.max.y -= dl->delta.y;
			}
			goto Top;
		}
		/* relatively rare case; use save area */
		if(sl->save == nil)
			return;	/* refresh function makes this case unworkable */
		memlhide(src, srcr);
		/* convert back to logical coordinates */
		p0.x -= sl->delta.x;
		p0.y -= sl->delta.y;
		srcr.min.x -= sl->delta.x;
		srcr.min.y -= sl->delta.y;
		srcr.max.x -= sl->delta.x;
		srcr.max.y -= sl->delta.y;
		src = src->layer->save;
		sc = srcr;
		sclip = &sc;
	}

	/*
	 * src is now an image.  dst may be an image or a clear layer
	 */
	if(dst->layer == nil)
		goto Top;
	if(dst->layer->clear)
		goto Clearlayer;

	/*
	 * dst is an obscured layer
	 */
	d.dstlayer = dl;
	d.dp = dp0;
	d.src = src;
	d.sp = p0;
	d.msk = msk;
	d.mp = p1;
	d.warp = w;
	d.smooth = smooth;
	d.op = op;
	d.sclip = sclip;
	_memlayerop(ldrawop, dst, r, r, &d);
}
