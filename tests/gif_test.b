implement GifTest;

#
# readgif: a picture in rows out of order that does not begin at the
# screen's top (an array bounds error), sizes past what there is memory for
# (the width times the height wrapped an int, or was gigabytes: an exception in
# whoever opened the file), a transparent colour that is one picture's and not
# the next's, and a file that goes wrong within a picture leaving no process
# behind.
#

include "sys.m";
	sys: Sys;

include "draw.m";
	draw: Draw;
	Rect: import draw;

include "bufio.m";
	bufio: Bufio;

include "imagefile.m";
	readgif: RImagefile;
	Rawimage: import readgif;

include "testing.m";
	testing: Testing;
	T: import testing;

GifTest: module
{
	init:	fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/gif_test.b";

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

bytes(l: list of int): array of byte
{
	a := array[len l] of byte;
	for(i := 0; l != nil; l = tl l)
		a[i++] = byte hd l;
	return a;
}

cat(l: list of array of byte): array of byte
{
	n := 0;
	for(m := l; m != nil; m = tl m)
		n += len hd m;
	a := array[n] of byte;
	o := 0;
	for(; l != nil; l = tl l){
		a[o:] = hd l;
		o += len hd l;
	}
	return a;
}

lo(v: int): int { return v & 255; }
hi(v: int): int { return v >> 8; }

# a screen of 128 grey levels, 0 to 127
header(): array of byte
{
	a := array[13 + 3*128] of {* => byte 0};
	a[0:] = array of byte "GIF89a";
	a[10] = byte 16rF6;
	for(i := 0; i < 128; i++)
		a[13+3*i] = a[14+3*i] = a[15+3*i] = byte i;
	return a;
}

desc(x, y, w, h, flags: int): array of byte
{
	return bytes(16r2C :: lo(x) :: hi(x) :: lo(y) :: hi(y) :: lo(w) :: hi(w) :: lo(h) :: hi(h) :: flags :: nil);
}

# seven-bit colours as codes of eight bits, none longer: a clear (128) every hundred
data(p: array of byte): array of byte
{
	l := array[1] of {byte 7} :: nil;
	for(i := 0; i < len p; i += 100){
		e := i+100;
		if(e > len p)
			e = len p;
		l = p[i:e] :: bytes(e-i+1 :: 128 :: nil) :: l;
	}
	l = bytes(1 :: 129 :: 0 :: nil) :: l;
	r: list of array of byte;
	for(; l != nil; l = tl l)
		r = hd l :: r;
	return cat(r);
}

control(transp, index: int): array of byte
{
	return bytes(16r21 :: 16rF9 :: 4 :: transp :: 0 :: 0 :: index :: 0 :: nil);
}

END: con 16r3B;

testInterlaceOffset(t: ref T)
{
	# rows 0 to 9 of a picture at (3, 5), each its own number, in the order
	# they are sent
	order := array[] of {0, 8, 4, 2, 6, 1, 3, 5, 7, 9};
	p := array[2*10] of byte;
	for(i := 0; i < 10; i++)
		p[2*i] = p[2*i+1] = byte order[i];
	(im, err) := readgif->read(bufio->aopen(cat(header() :: desc(3, 5, 2, 10, 16r40) :: data(p) :: bytes(END :: nil) :: nil)));
	if(im == nil)
		t.fatal("refused: " + err);
	t.asserteq(im.r.min.y, 5, "top");
	for(i = 0; i < 10; i++)
		t.asserteq(int im.chans[0][2*i], i, sys->sprint("row %d", i));
}

testTooLarge(t: ref T)
{
	sizes := array[] of {(65535, 65535), (65535, 32768), (46341, 46341), (30000, 30000)};
	for(i := 0; i < len sizes; i++){
		(w, h) := sizes[i];
		(im, err) := readgif->read(bufio->aopen(cat(header() :: desc(0, 0, w, h, 0) :: data(array[4] of {* => byte 1}) :: bytes(END :: nil) :: nil)));
		t.assert(im == nil && err != nil, sys->sprint("%d by %d is refused: %s", w, h, err));
	}
}

testTransparent(t: ref T)
{
	px := array[4] of {* => byte 7};
	(ims, err) := readgif->readmulti(bufio->aopen(cat(header() ::
		control(1, 7) :: desc(0, 0, 2, 2, 0) :: data(px) ::
		control(0, 7) :: desc(0, 0, 2, 2, 0) :: data(px) ::
		desc(0, 0, 2, 2, 0) :: data(px) :: bytes(END :: nil) :: nil)));
	if(len ims != 3)
		t.fatal(sys->sprint("%d pictures of 3: %s", len ims, err));
	t.asserteq(ims[0].transp, 1, "the first has a transparent colour");
	t.asserteq(int ims[0].trindex, 7, "which");
	t.asserteq(ims[1].transp, 0, "the second says it has none");
	t.asserteq(ims[2].transp, 0, "the third says nothing");
}

nprog(): int
{
	fd := sys->open("/prog", Sys->OREAD);
	n := 0;
	for(;;){
		(k, nil) := sys->dirread(fd);
		if(k <= 0)
			return n;
		n += k;
	}
}

testDamaged(t: ref T)
{
	was := nprog();
	p := array[1000] of {* => byte 5};
	d := data(p);
	d[3] = byte 200;	# a code there is none of yet
	(im, err) := readgif->read(bufio->aopen(cat(header() :: desc(0, 0, 100, 10, 0) :: d :: bytes(END :: nil) :: nil)));
	t.assert(im == nil, "a bad code is refused: " + err);
	# cut short within a sub-block, and after one
	whole := cat(header() :: desc(0, 0, 100, 10, 0) :: data(p) :: nil);
	for(n := len whole - 1; n > 400; n -= 97)
		readgif->read(bufio->aopen(whole[0:n]));
	for(i := 0; i < 40 && nprog() > was; i++)
		sys->sleep(50);
	t.assert(nprog() <= was, "no process is left");
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	draw = load Draw Draw->PATH;
	bufio = load Bufio Bufio->PATH;
	readgif = load RImagefile RImagefile->READGIFPATH;
	testing = load Testing Testing->PATH;
	if(testing == nil || bufio == nil || readgif == nil){
		sys->fprint(sys->fildes(2), "cannot load testing, bufio or readgif: %r\n");
		raise "fail:load";
	}
	testing->init();
	for(a := args; a != nil; a = tl a)
		if(hd a == "-v")
			testing->verbose(1);
	readgif->init(bufio);

	run("InterlaceOffset", testInterlaceOffset);
	run("TooLarge", testTooLarge);
	run("Transparent", testTransparent);
	run("Damaged", testDamaged);

	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
