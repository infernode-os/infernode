implement AnimimageTest;

#
# animimage(2): the frames of animated GIF, PNG and WebP pictures, when
# each is shown, and files cut short or changed (tests/imgload/anim.*,
# made by Pillow: red for 100 ms, green for 200, blue for 300)
#

include "sys.m";
	sys: Sys;
include "draw.m";
	draw: Draw;
	Display, Image, Point, Rect: import draw;
include "bufio.m";
	bufio: Bufio;
include "imagefile.m";
include "imgload.m";
	imgload: Imgload;
include "animimage.m";
	animimage: Animimage;
	Anim: import animimage;
include "testing.m";
	testing: Testing;
	T: import testing;

AnimimageTest: module
{
	init:	fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/animimage_test.b";
DIR: con "/tests/imgload/";

display: ref Display;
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

decode(b: array of byte): ref Image
{
	(i, nil) := imgload->readimagedata(b, "");
	return i;
}

readfile(t: ref T, f: string): array of byte
{
	fd := sys->open(DIR + f, Sys->OREAD);
	if(fd == nil)
		t.fatal(sys->sprint("%s: %r", f));
	b := array[4096] of byte;
	n := sys->readn(fd, b, len b);
	return b[0:n];
}

# the colour of a pixel, as rrggbb
at(i: ref Image, x, y: int): string
{
	p := array[4] of byte;
	one := display.newimage(((0, 0), (1, 1)), Draw->RGBA32, 0, Draw->Transparent);
	one.drawop(one.r, i, nil, i.r.min.add((x, y)), Draw->S);
	one.readpixels(one.r, p);
	return sys->sprint("%.2x%.2x%.2x", int p[3], int p[2], int p[1]);
}

frames(t: ref T, f: string, plays: int)
{
	a := animimage->open(readfile(t, f), decode);
	if(a == nil)
		t.fatal(f + " is no animation");
	t.asserteq(len a.frames, 3, f + ": frames");
	t.asserteq(a.w*100 + a.h, 806, f + ": canvas");
	t.asserteq(a.plays, plays, f + ": how often it runs");
	when := array[] of {0, 99, 100, 299, 300, 599, 600, 1500};
	want := array[] of {0, 0, 1, 1, 2, 2, 0, 2};
	left := array[] of {100, 1, 200, 1, 300, 1, 100, 300};
	for(i := 0; i < len when; i++) {
		(k, ms) := a.at(when[i]);
		if(plays == 2 && when[i] >= 1200) {
			t.asserteq(k*1000 + ms, 2*1000 - 1, f + ": at rest on its last frame");
			continue;
		}
		t.asserteq(k*1000 + ms, want[i]*1000 + left[i], sys->sprint("%s: at %d ms", f, when[i]));
	}
	col := array[] of {"ff0000", "00ff00", "0000ff"};
	for(i = 0; i < 6; i++) {	# (and round again)
		img := a.image(i%3);
		if(img == nil)
			t.fatal(sys->sprint("%s: frame %d not decoded", f, i%3));
		t.assertseq(at(img, 3, 3), col[i%3], sys->sprint("%s: frame %d", f, i%3));
	}
}

testGif(t: ref T)
{
	frames(t, "anim.gif", 0);
}

testPng(t: ref T)
{
	frames(t, "anim.png", 2);
}

testWebp(t: ref T)
{
	frames(t, "anim.webp", 0);
}

# a frame that is part of the canvas, over the one before
testPart(t: ref T)
{
	a := animimage->open(readfile(t, "animpart.png"), decode);
	if(a == nil)
		t.fatal("animpart.png is no animation");
	img := a.image(1);
	t.assertseq(at(img, 3, 3), "0000ff", "inside the second frame");
	t.assertseq(at(img, 0, 0), "ff0000", "outside it, the first's");
	t.assertseq(at(a.image(0), 3, 3), "ff0000", "the first again");
}

testStill(t: ref T)
{
	t.assert(animimage->open(readfile(t, "one.gif"), decode) == nil, "one frame is no animation");
	t.assert(animimage->open(array[0] of byte, decode) == nil, "nor is nothing");
}

# a video's first frame, and how long it is
testVideo(t: ref T)
{
	a := animimage->open(readfile(t, "anim.webm"), decode);
	if(a == nil)
		t.fatal("no video");
	t.assert(a.w == 64 && a.h == 48, "size");
	t.assert(a.ms > 500 && a.ms < 5000, sys->sprint("length %d", a.ms));
	t.asserteq(len a.frames, 1, "frames");
	im := a.image(0);
	if(im == nil)
		t.fatal("no picture");
	one := display.newimage(((0, 0), (1, 1)), Draw->RGB24, 0, Draw->Black);
	one.draw(one.r, im, nil, im.r.min.add((30, 20)));
	b := array[3] of byte;
	one.readpixels(one.r, b);
	t.assert(int b[2] > 230 && int b[1] < 25 && int b[0] < 25, "red");
}

# every length it can be cut to, and every byte changed: an answer, no
# exception
testHostile(t: ref T)
{
	fl := array[] of {"anim.gif", "anim.png", "anim.webp", "animpart.png", "anim.webm"};
	for(i := 0; i < len fl; i++) {
		b := readfile(t, fl[i]);
		for(k := 0; k < 2*len b; k++) {
			c := array[len b] of byte;
			c[0:] = b;
			if(k < len b)
				c = c[0:k];
			else
				c[k - len b] ^= byte 16rFF;
			{
				a := animimage->open(c, decode);
				if(a != nil) {
					a.at(250);
					a.image(len a.frames - 1);
				}
			} exception e {
			"*" =>
				t.error(sys->sprint("%s, %d: %s", fl[i], k, e));
				return;
			}
		}
	}
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	draw = load Draw Draw->PATH;
	bufio = load Bufio Bufio->PATH;
	testing = load Testing Testing->PATH;
	if(testing == nil)
		raise "fail:cannot load testing";
	testing->init();
	for(a := args; a != nil; a = tl a)
		if(hd a == "-v")
			testing->verbose(1);
	animimage = load Animimage Animimage->PATH;
	imgload = load Imgload Imgload->PATH;
	display = Display.allocate(nil);
	if(animimage == nil || imgload == nil)
		raise "fail:cannot load animimage or imgload";
	if(display != nil) {
		imgload->init(display);
		animimage->init(display);
		run("Gif", testGif);
		run("Png", testPng);
		run("Webp", testWebp);
		run("Part", testPart);
		run("Still", testStill);
		run("Video", testVideo);
		run("Hostile", testHostile);
	} else
		skipped++;
	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
