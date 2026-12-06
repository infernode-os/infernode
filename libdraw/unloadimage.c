#include "lib9.h"
#include "draw.h"
#include "kernel.h"
#include "interp.h"

int
unloadimage(Image *i, Rectangle r, uchar *data, int ndata)
{
	int bpl, n, ntot, dy;
	uchar *a;
	Display *d;
	int chunk;

	/*
	 * rectinrect takes a rectangle whose max is before its min, and
	 * one of no width has no bytes in a line, which is the divisor
	 * below.
	 */
	if(!rectinrect(r, i->r) || r.max.x < r.min.x || r.max.y < r.min.y){
		kwerrstr("unloadimage: bad rectangle");
		return -1;
	}
	if(r.max.x == r.min.x || r.max.y == r.min.y)
		return 0;
	bpl = bytesperline(r, i->depth);
	if(bpl <= 0 || ndata < (vlong)bpl*Dy(r)){
		kwerrstr("unloadimage: buffer too small");
		return -1;
	}

	d = i->display;
	flushimage(d, 0);	/* make sure subsequent flush is for us only */

	/*
	 * Response data comes through the data channel (iounit 64KB),
	 * not through bufimage.  Use 64KB as the chunk limit instead of
	 * the old hardcoded 8000 which was the bufimage command buffer
	 * size — irrelevant for read responses.
	 */
	chunk = 64*1024;

	ntot = 0;
	while(r.min.y < r.max.y){
		a = bufimage(d, 1+4+4*4);
		if(a == 0){
			kwerrstr("unloadimage: %r");
			return -1;
		}
		dy = chunk/bpl;
		if(dy <= 0){
			/* Row wider than 64KB — still try one row at a time */
			dy = 1;
		}
		if(dy > Dy(r))
			dy = Dy(r);
		a[0] = 'r';
		BPLONG(a+1, i->id);
		BPLONG(a+5, r.min.x);
		BPLONG(a+9, r.min.y);
		BPLONG(a+13, r.max.x);
		BPLONG(a+17, r.min.y+dy);
		/*
		 * A local display: wait for any write in flight (it may carry
		 * what is to be read), then write the request and read its
		 * answer holding the VM and the flush, so no other Prog's
		 * request comes between them (one that does not take
		 * lockdisplay could). A remote display's lock does that.
		 */
		if(d->local){
			libqlock(d->flushq);
			d->holdvm++;
		}
		if(flushimage(d, 0) < 0){
			if(d->local){
				d->holdvm--;
				libqunlock(d->flushq);
			}
			return -1;
		}
		if(!d->local)
			release();
		n = kchanio(d->datachan, data+ntot, ndata-ntot, OREAD);
		if(!d->local)
			acquire();
		else{
			d->holdvm--;
			libqunlock(d->flushq);
		}
		if(n < 0)
			return n;
		ntot += n;
		r.min.y += dy;
	}
	return ntot;
}
