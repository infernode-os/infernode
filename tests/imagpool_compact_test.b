implement ImagpoolCompactTest;

#
# Images moved when the image pool is compacted keep their neighbours.
#
# When an allocation does not fit and the pool may grow no more, emu
# compacts the image pool (alloc.c's poolcompact): every image's pixels
# are moved down over the holes.  A block's tail names its header, and
# poolfree of the next block joins backward through it; the move took
# the tail with it unchanged, still naming where the block had been.
# Free that block, then the one after it, and the second was joined to
# whatever free block now began at the old place: a free block spanning
# live images, given out again over them.  drawscope_test's NewFail
# fills the pool and freed its way through it, and the suite fell over
# later in subfont_free_test (alloc:D2B, "bad magic", a header of white
# pixels).
#
# The pool is filled with images of one size, every other one is freed,
# one too large for any hole is asked for (the compaction), the
# survivors are freed in an order that has blocks after freed blocks
# moved, and the pool is filled again; every image left must still be
# its own colour.
#

include "sys.m";
	sys: Sys;

include "draw.m";
	draw: Draw;
	Display, Image, Rect: import draw;

include "testing.m";
	testing: Testing;
	T: import testing;

ImagpoolCompactTest: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/imagpool_compact_test.b";

W: con 256;
H: con 256;	# 256 KB an image
MAXIMG: con 2048;

passed := 0;
failed := 0;
skipped := 0;

run(name: string, testfn: ref fn(t: ref T))
{
	t := testing->newTsrc(name, SRCFILE);
	{
		testfn(t);
	} exception {
	"fail:fatal" =>
		;
	"fail:skip" =>
		;
	* =>
		t.failed = 1;
	}

	if(testing->done(t))
		passed++;
	else if(t.skipped)
		skipped++;
	else
		failed++;
}

colour(i: int): int
{
	c := (i * 40503 + 16r123457) & 16rFFFFFF;
	return (c << 8) | 16rFF;
}

newimg(d: ref Display, i, w: int): ref Image
{
	return d.newimage(Rect((0, 0), (w, H)), Draw->XRGB32, 0, colour(i));
}

# Is every pixel of the first and last rows colour(i)?  nil if so.
check(im: ref Image, i: int): string
{
	want := (colour(i) >> 8) & 16rFFFFFF;
	w := im.r.dx();
	buf := array[w*4] of byte;
	for(y := 0; y < H; y += H-1){
		if(im.readpixels(Rect((0, y), (w, y+1)), buf) != len buf)
			return sys->sprint("image %d: readpixels: %r", i);
		for(x := 0; x < w; x++){
			p := (int buf[4*x+2]<<16) | (int buf[4*x+1]<<8) | int buf[4*x];
			if(p != want)
				return sys->sprint("image %d: pixel %d,%d is %.6ux, not its %.6ux", i, x, y, p, want);
		}
	}
	return nil;
}

testCompact(t: ref T)
{
	d := Display.allocate(nil);
	if(d == nil){
		t.skip(sys->sprint("no display: %r"));
		return;
	}
	imgs := array[MAXIMG] of ref Image;
	n := 0;
	j := 0;
	for(;;){
		if(n == MAXIMG)
			break;
		imgs[n] = newimg(d, n, W);
		if(imgs[n] == nil)
			break;
		n++;
	}
	if(n == MAXIMG)
		t.skip("the image pool does not fill");
	t.log(sys->sprint("%d images fill the pool", n));
	if(n < 16)
		t.skip("too few images fill the pool");

	# holes of one image each
	for(i := 1; i < n; i += 2)
		imgs[i] = nil;
	# none fits a hole: the pool is compacted to make room
	large := newimg(d, MAXIMG, 3*W);
	t.assert(large != nil, sys->sprint("an image of three holes' size after compaction: %r"));

	# the survivors, now moved: every second one, then those after them
	for(i = 0; i < n; i += 4)
		imgs[i] = nil;
	for(i = 2; i < n; i += 4){
		imgs[i] = nil;
		# the pool filled again, each new image its own colour
		for(j = 1; j < n; j += 2)
			if(imgs[j] == nil)
				imgs[j] = newimg(d, j, W);
	}
	for(i = 0; i < n; i++)
		if(imgs[i] == nil)
			imgs[i] = newimg(d, i, W);

	bad := 0;
	e: string;
	for(i = 0; i < n; i++){
		if(imgs[i] == nil)
			continue;
		e = check(imgs[i], i);
		if(e != nil && bad++ < 5)
			t.error(e);
	}
	if(large != nil){
		e = check(large, MAXIMG);
		if(e != nil){
			bad++;
			t.error("the large image: "+e);
		}
	}
	t.asserteq(bad, 0, "images not their own colour after the pool was compacted");
	imgs = nil;
	large = nil;
}

# The pool filled with small images and emptied has room for a large one.
# It grows by chunks of 4 MB, which were never joined or given back: an
# image larger than a chunk was refused from then on, whatever was free.
testLargeAfter(t: ref T)
{
	d := Display.allocate(nil);
	if(d == nil){
		t.skip(sys->sprint("no display: %r"));
		return;
	}
	for(round := 0; round < 3; round++){
		imgs := array[MAXIMG] of ref Image;
		for(n := 0; n < MAXIMG; n++)
			if((imgs[n] = newimg(d, n, W)) == nil)
				break;
		if(n == MAXIMG)
			t.skip("the image pool does not fill");
		# one kept: its chunk stays, its pixels with it
		kept := imgs[n/2];
		imgs = nil;
		large := newimg(d, MAXIMG, 128*W);	# 32 MB
		t.assert(large != nil, sys->sprint("round %d: a 32 MB image with the pool all but empty: %r", round));
		if(large != nil)
			t.assertnil(check(large, MAXIMG), "the large image");
		t.assertnil(check(kept, n/2), "the image kept");
		large = nil;
		kept = nil;
	}
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	draw = load Draw Draw->PATH;
	testing = load Testing Testing->PATH;
	if(testing == nil){
		sys->fprint(sys->fildes(2), "cannot load testing module: %r\n");
		raise "fail:cannot load testing";
	}
	testing->init();
	for(a := args; a != nil; a = tl a)
		if(hd a == "-v")
			testing->verbose(1);

	run("Compact", testCompact);
	run("LargeAfter", testLargeAfter);

	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
