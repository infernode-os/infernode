implement Imgpoolcompact;

#
# The image pool run full, so that it compacts (emu/port/alloc.c,
# os/port/alloc.c: poolcompact moves image data down its arena), with
# windows on screens, their save images, draws from image to image,
# windows moved, raised and lowered, and plain images filled with a
# colour and read back before they are let go.  Not a _test: it wants
# an emulator with a small image pool of its own, which
# tests/host/imgpool_compact_test.sh gives it.
#
# poolcompact moved a block without its tail, which names the block's
# header: the free of the block after it joined whatever was at the
# old place, a free block over live ones.  The pool was corrupt from
# there: a free inside another block (panic "alloc:D2B ... in image"),
# a fault in the allocator, a bus error on ARM.
#
# usage: imgpool_compact [seed [rounds]]; prints "done ..." and the
# count of pixels wrong, or dies.
#

include "sys.m";
	sys: Sys;
include "draw.m";
	draw: Draw;
	Display, Image, Screen, Rect, Point: import draw;
include "rand.m";
	rand: Rand;

Imgpoolcompact: module
{
	init:	fn(nil: ref Draw->Context, args: list of string);
};

N: con 120;

imgs: array of ref Image;
vals: array of int;	# a plain image's colour as XRGB32 stores it (b, g), or -1
bad := 0;
nocolour := 0;

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	draw = load Draw Draw->PATH;
	rand = load Rand Rand->PATH;
	seed := 1;
	rounds := 30000;
	if(args != nil)
		args = tl args;
	if(args != nil){
		seed = int hd args;
		args = tl args;
	}
	if(args != nil)
		rounds = int hd args;
	rand->init(seed);
	d := Display.allocate(nil);
	if(d == nil){
		sys->fprint(sys->fildes(2), "imgpool_compact: no display: %r\n");
		raise "fail:no display";
	}
	scrs := array[4] of ref Screen;
	for(i := 0; i < len scrs; i++){
		b := d.newimage(Rect((0,0),(1500,1200)), Draw->XRGB32, 0, Draw->White);
		if(b == nil)
			raise "fail:no screen image";
		scrs[i] = Screen.allocate(b, d.color(Draw->Grey), 0);
	}
	imgs = array[N] of ref Image;
	vals = array[N] of {* => -1};
	fails := 0;
	n := 0;
	for(round := 0; round < rounds; round++){
		k := rand->rand(N);
		op := rand->rand(10);
		if(imgs[k] != nil && op < 3){
			check(k);
			imgs[k] = nil;
			continue;
		}
		if(imgs[k] != nil && op < 5){
			if(vals[k] < 0)
				imgs[k].origin(imgs[k].r.min, Point(rand->rand(1400)-100, rand->rand(1100)-100));
			else
				check(k);
			continue;
		}
		if(imgs[k] != nil && op < 7){
			if(vals[k] < 0){
				j := rand->rand(N);
				if(imgs[j] != nil)
					imgs[k].draw(imgs[k].r, imgs[j], nil, imgs[j].r.min);
				if(rand->rand(2))
					imgs[k].top();
				else
					imgs[k].bottom();
			}
			continue;
		}
		w := 1 + rand->rand(900);
		h := 1 + rand->rand(900);
		v := rand->rand(16rFFFFFF);
		im: ref Image;
		plain := rand->rand(2);
		if(plain)
			im = d.newimage(Rect((0,0),(w,h)), Draw->XRGB32, 0, Draw->Blue);
		else{
			x := rand->rand(1400)-200;
			y := rand->rand(1100)-200;
			im = scrs[rand->rand(len scrs)].newwindow(Rect((x,y),(x+w,y+h)), rand->rand(2)*Draw->Refbackup, Draw->Red);
		}
		if(im == nil){
			fails++;
			imgs[k] = nil;
			continue;
		}
		# (a colour is an image of its own, a pixel large, and with
		# the pool full may be refused as any other)
		c := d.color((v<<8)|16rFF);
		if(c == nil){
			nocolour++;
			fails++;
			imgs[k] = nil;
			continue;
		}
		n++;
		im.draw(im.r, c, nil, (0,0));
		imgs[k] = im;
		vals[k] = -1;
		if(plain)
			vals[k] = (v & 16rFF) | (((v>>8) & 16rFF)<<8);
	}
	for(k := 0; k < N; k++)
		if(imgs[k] != nil && vals[k] >= 0)
			check(k);
	sys->print("done seed %d made %d refused %d (%d of them colours) bad %d\n", seed, n, fails, nocolour, bad);
}

check(k: int)
{
	im := imgs[k];
	if(vals[k] < 0)
		return;
	buf := array[im.r.dx()*4] of byte;
	for(y := 0; y < im.r.dy(); y += 7){
		n := im.readpixels(Rect((0,y),(im.r.dx(),y+1)), buf);
		for(j := 0; j+1 < n; j += 4)
			if(int buf[j] != (vals[k] & 16rFF) || int buf[j+1] != (vals[k]>>8)){
				if(bad++ < 10)
					sys->print("bad: image %d (%dx%d) row %d pixel %d: %02x %02x, not %04x\n",
						k, im.r.dx(), im.r.dy(), y, j/4, int buf[j], int buf[j+1], vals[k]);
				return;
			}
	}
}
