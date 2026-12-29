implement PngHostileTest;

#
# PNG files whose headers say what no image is (appl/lib/pngload.b, the
# decoder for large images, and appl/lib/readpng.b, the one for the rest).
# A PNG comes from wherever a page, a message or a card came from, and the
# decoders took its word for its size:
#  - a width or height whose products wrap an int was sized by the wrapped
#    product: an array of a negative size, an exception in whoever opened
#    the file
#  - a PLTE chunk's length was allocated as given, 2GB for the asking
#  - an IDAT whose deflate stream is bad ended the inflater, and the
#    decoder then waited for its next message, for ever
#  - a first IDAT shorter than the zlib header took its two bytes from the
#    next chunk
# Each is refused, with an error, in time.  And a large image that is one
# (grey, 4100 by 4100, its stream in stored blocks over several IDATs, the
# stream ending before the last IDAT does) is still decoded, at half size.
#

include "sys.m";
	sys: Sys;
include "draw.m";
	draw: Draw;
	Display, Image, Rect: import draw;
include "bufio.m";
	bufio: Bufio;
	Iobuf: import bufio;
include "crc.m";
	crc: Crc;
include "imagefile.m";
	readpng: RImagefile;
include "imgload.m";
include "pngload.m";
	pngload: Pngload;
include "testing.m";
	testing: Testing;
	T: import testing;

PngHostileTest: module
{
	init:	fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/png_hostile_test.b";

passed := 0;
failed := 0;
skipped := 0;

display: ref Display;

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

put4(a: array of byte, o, v: int)
{
	a[o] = byte (v >> 24);
	a[o+1] = byte (v >> 16);
	a[o+2] = byte (v >> 8);
	a[o+3] = byte v;
}

# a chunk: length, type, data, CRC
chunk(typ: string, data: array of byte): array of byte
{
	n := len data;
	a := array[12 + n] of byte;
	put4(a, 0, n);
	a[4:] = array of byte typ;
	a[8:] = data;
	st := crc->init(0, int 16rffffffff);
	c := crc->crc(st, a[4:8+n], 4+n);
	put4(a, 8+n, c);
	return a;
}

# a chunk's first eight bytes with a length that is not its data's
chunkhdr(typ: string, n: int): array of byte
{
	a := array[8] of byte;
	put4(a, 0, n);
	a[4:] = array of byte typ;
	return a;
}

SIG := array[] of {byte 137, byte 'P', byte 'N', byte 'G', byte 13, byte 10, byte 26, byte 10};

ihdr(w, h, depth, colortype, interlace: int): array of byte
{
	d := array[13] of {* => byte 0};
	put4(d, 0, w);
	put4(d, 4, h);
	d[8] = byte depth;
	d[9] = byte colortype;
	d[12] = byte interlace;
	return chunk("IHDR", d);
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

contains(s, sub: string): int
{
	for(i := 0; i + len sub <= len s; i++)
		if(s[i:i+len sub] == sub)
			return 1;
	return 0;
}

timer(c, pidc: chan of int, ms: int)
{
	pidc <-= sys->pctl(0, nil);
	sys->sleep(ms);
	c <-= 1;
}

kill(pid: int)
{
	fd := sys->open(sys->sprint("/prog/%d/ctl", pid), Sys->OWRITE);
	if(fd != nil)
		sys->fprint(fd, "kill");
}

# which decoder
Large, Progressive, Small: con iota;

Res: adt {
	im:	ref Image;
	raw:	ref RImagefile->Rawimage;
	err:	string;		# the decoder's
	exc:	string;		# an exception it raised instead
};

loader(which: int, file: array of byte, pidc: chan of int, done: chan of ref Res)
{
	pidc <-= sys->pctl(0, nil);
	r := ref Res;
	{
		fd := bufio->aopen(file);
		case which {
		Large =>
			(r.im, r.err) = pngload->loadpng(fd, "test.png");
		Progressive =>
			(r.im, r.err) = pngload->loadpngprogressive(fd, "test.png", nil);
		Small =>
			(r.raw, r.err) = readpng->read(fd);
		}
	} exception e {
	"*" =>
		r.exc = e;
	}
	done <-= r;
}

# the decoder's answer, given 60 seconds; nil if it gave none
decode(which: int, file: array of byte): ref Res
{
	pidc := chan of int;
	done := chan[1] of ref Res;
	spawn loader(which, file, pidc, done);
	pid := <-pidc;
	tc := chan[1] of int;
	spawn timer(tc, pidc, 60000);
	tpid := <-pidc;
	alt{
	r := <-done =>
		kill(tpid);	# emu goes when the last process has
		return r;
	<-tc =>
		kill(pid);
		return nil;
	}
}

# file is refused by decoder which, saying want
refused(t: ref T, which: int, file: array of byte, want, what: string)
{
	r := decode(which, file);
	if(r == nil){
		t.error(what + ": the decoder never answered");
		return;
	}
	if(r.exc != nil){
		t.error(what + ": the decoder raised " + r.exc);
		return;
	}
	if(r.im != nil || r.raw != nil){
		t.error(what + ": decoded (error: " + r.err + ")");
		return;
	}
	t.assert(contains(r.err, want), what + " is refused: " + r.err);
}

needdisplay(t: ref T)
{
	if(display == nil)
		t.skip("no /dev/draw");
}

# widths and heights whose products do not fit an int
testSizes(t: ref T)
{
	needdisplay(t);
	for(which := Large; which <= Progressive; which++){
		# 1 by 2^31-1, interlaced: half of it by a third of an int
		refused(t, which, cat(SIG :: ihdr(1, 16r7fffffff, 8, 2, 1) :: nil), "too large", "a height of 2^31-1");
		# 100000 squared wraps to a positive int, and its half-size negative
		refused(t, which, cat(SIG :: ihdr(100000, 100000, 8, 2, 1) :: nil), "too large", "100000 by 100000, interlaced");
		refused(t, which, cat(SIG :: ihdr(100000, 100000, 8, 2, 0) :: nil), "too large", "100000 by 100000");
		# three bytes a pixel wraps the row to three bytes
		refused(t, which, cat(SIG :: ihdr(1431655766, 1, 8, 2, 0) :: nil), "too large", "a row whose bytes wrap");
		# within each limit and past them together: no factor is enough
		refused(t, which, cat(SIG :: ihdr(1 << 20, 1 << 20, 8, 0, 0) :: nil), "too large", "2^20 by 2^20");
		refused(t, which, cat(SIG :: ihdr(1 << 20, 1 << 20, 8, 0, 1) :: nil), "too large", "2^20 by 2^20, interlaced");
		# 16 bits deep goes to the other decoder, whatever its size
		refused(t, which, cat(SIG :: ihdr(65536, 65536, 16, 2, 0) :: nil), "too large", "65536 by 65536 of 16 bits");
	}
}

# the same of the decoder for small images, which is given any that is not 8 bits deep
testSmallSizes(t: ref T)
{
	iend := chunk("IEND", nil);
	refused(t, Small, cat(SIG :: ihdr(65536, 65536, 16, 2, 0) :: iend :: nil), "too large", "65536 by 65536 (a product of 0)");
	refused(t, Small, cat(SIG :: ihdr(46341, 46341, 8, 0, 0) :: iend :: nil), "too large", "46341 by 46341 (a negative product)");
	refused(t, Small, cat(SIG :: ihdr(16r7fffffff, 1, 1, 0, 0) :: iend :: nil), "too large", "a width of 2^31-1");
	refused(t, Small, cat(SIG :: ihdr(1, 16r7fffffff, 8, 6, 1) :: iend :: nil), "too large", "a height of 2^31-1");
	refused(t, Small, cat(SIG :: ihdr(20000, 20000, 8, 6, 0) :: iend :: nil), "too large", "20000 by 20000");
}

# 4100 by 4100 is past the size decoded whole: the large decoder's
BIG: con 4100;

testChunks(t: ref T)
{
	needdisplay(t);
	for(which := Large; which <= Progressive; which++){
		# a palette of 2GB, and one that is no number of colours
		refused(t, which, cat(SIG :: ihdr(BIG, BIG, 8, 3, 0) :: chunkhdr("PLTE", 16r7fffffff) :: nil), "bad PLTE", "a PLTE of 2^31-1 bytes");
		refused(t, which, cat(SIG :: ihdr(BIG, BIG, 8, 3, 0) :: chunk("PLTE", array[4] of {* => byte 0}) :: nil), "bad PLTE", "a PLTE of 4 bytes");

		# a zlib header, then a block of a type there is none of
		bad := array[] of {byte 16r78, byte 16r01, byte 16r07, byte 0, byte 0, byte 0, byte 0, byte 0};
		refused(t, which, cat(SIG :: ihdr(BIG, BIG, 8, 0, 0) :: chunk("IDAT", bad) :: chunk("IEND", nil) :: nil), "inflate error", "an IDAT that is not deflate");

		# less than the zlib header, and no more
		refused(t, which, cat(SIG :: ihdr(BIG, BIG, 8, 0, 0) :: chunk("IDAT", array[1] of {byte 16r78}) :: chunk("IEND", nil) :: nil), "EOF in IDAT", "an IDAT of one byte");

		# a chunk that says it is longer than the file
		refused(t, which, cat(SIG :: ihdr(BIG, BIG, 8, 0, 0) :: chunkhdr("tEXt", 1 << 30) :: array[100] of {* => byte 'x'} :: nil), "EOF", "a chunk longer than its file");
	}
}

# a file that ends inside an IDAT: inflate, told -1 for its input,
# ends saying nothing, and the decoders waited for its next message
# for ever (page-fuzz: a page never finished loading).  A short
# image may come back as far as it got, as a browser shows one; a
# large one, which pngload streams, is refused
testCutIDAT(t: ref T)
{
	# a zlib header and a stored block of 65535 bytes, 1000 of them here
	z := array[2 + 5 + 1000] of {* => byte 0};
	z[0] = byte 16r78;
	z[1] = byte 16r01;
	z[2] = byte 1;
	(z[3], z[4], z[5], z[6]) = (byte 16rff, byte 16rff, byte 0, byte 0);
	small := cat(SIG :: ihdr(64, 64, 8, 0, 0) :: chunkhdr("IDAT", 70000) :: z :: nil);
	r := decode(Small, small);
	if(r == nil)
		t.fatal("an IDAT cut short (readpng): the decoder never answered");
	t.assert(r.exc == nil, "an IDAT cut short (readpng) raises nothing: " + r.exc);
	t.assertseq(r.err, "truncated", "an IDAT cut short (readpng) says so");	# (and gives the rows that came: testTruncated)
	if(display == nil)
		return;
	large := cat(SIG :: ihdr(BIG, BIG, 8, 0, 0) :: chunkhdr("IDAT", 70000) :: z :: nil);
	refused(t, Large, large, "EOF", "an IDAT cut short (pngload)");
	refused(t, Progressive, large, "EOF", "an IDAT cut short (pngload, progressive)");
}

# raw as a zlib stream of stored blocks
stored(raw: array of byte): array of byte
{
	nb := (len raw + 65534) / 65535;
	z := array[2 + len raw + 5*nb + 4] of byte;
	z[0] = byte 16r78;
	z[1] = byte 16r01;
	o := 2;
	for(i := 0; i < len raw; i += 65535){
		n := len raw - i;
		final := 1;
		if(n > 65535){
			n = 65535;
			final = 0;
		}
		z[o++] = byte final;
		z[o++] = byte n;
		z[o++] = byte (n >> 8);
		z[o++] = byte ~n;
		z[o++] = byte (~n >> 8);
		z[o:] = raw[i:i+n];
		o += n;
	}
	# Adler-32
	a := 1;
	b := 0;
	for(i = 0; i < len raw; ){
		e := i + 5000;
		if(e > len raw)
			e = len raw;
		for(; i < e; i++){
			a += int raw[i];
			b += a;
		}
		a %= 65521;
		b %= 65521;
	}
	put4(z, o, (b << 16) | a);
	return z;
}

# a large image that is one: its left half white, its right half black
testLargeDecodes(t: ref T)
{
	needdisplay(t);
	row := array[1 + BIG] of {* => byte 0};
	for(x := 0; x < BIG/2; x++)
		row[1+x] = byte 255;
	raw := array[BIG * len row] of byte;
	for(y := 0; y < BIG; y++)
		raw[y * len row:] = row;
	z := stored(raw);
	raw = nil;

	# three IDATs: the last holds the stream's end and bytes past it
	third := len z / 3;
	last := array[len z - 2*third + 40] of {* => byte 16r55};
	last[0:] = z[2*third:];
	file := cat(SIG :: ihdr(BIG, BIG, 8, 0, 0) ::
		chunk("tEXt", array of byte "Comment\0a chunk to pass over") ::
		chunk("IDAT", z[0:third]) :: chunk("IDAT", z[third:2*third]) :: chunk("IDAT", last) ::
		chunk("IDAT", array[10] of {* => byte 16raa}) ::
		chunk("IEND", nil) :: nil);
	z = nil;

	for(which := Large; which <= Progressive; which++){
		r := decode(which, file);
		if(r == nil)
			t.fatal("the decoder never answered");
		if(r.exc != nil)
			t.fatal("the decoder raised " + r.exc);
		if(r.im == nil)
			t.fatal("not decoded: " + r.err);
		im := r.im;
		t.asserteq(im.r.dx(), BIG/2, "width, at half size");
		t.asserteq(im.r.dy(), BIG/2, "height, at half size");
		px := array[3] of byte;
		pts := array[] of {(10, 10), (BIG/4 - 2, BIG/2 - 1), (BIG/4 + 2, 10), (BIG/2 - 1, BIG/2 - 1)};
		want := array[] of {255, 255, 0, 0};
		for(i := 0; i < len pts; i++){
			(px0, py0) := pts[i];
			im.readpixels(Rect((px0, py0), (px0+1, py0+1)), px);
			t.asserteq(int px[0], want[i], sys->sprint("the pixel at %d,%d", px0, py0));
		}
	}
}

# A file that ends before its image does: readpng gives the rows that
# came, the rest transparent, and says it was cut short.  An inflater
# held for want of input was waited for until it said so and what it
# had was thrown away.
testTruncated(t: ref T)
{
	(w, h) := (8, 8);
	rows := array[h * (1 + w)] of {* => byte 200};
	for(y := 0; y < h; y++)
		rows[y * (1 + w)] = byte 0;
	z := array[2 + 5 + len rows + 4] of {* => byte 0};
	(z[0], z[1], z[2]) = (byte 16r78, byte 1, byte 1);
	(z[3], z[4], z[5], z[6]) = (byte len rows, byte 0, byte (len rows ^ 16rFF), byte 16rFF);
	z[7:] = rows;
	whole := cat(SIG :: ihdr(w, h, 8, 0, 0) :: chunk("IDAT", z) :: chunk("IEND", nil) :: nil);
	head := len SIG + 25 + 8 + 7;	# as far as the first row
	for(n := head + 3*(1+w) + 2; n <= len whole - 12 - 12; n += 5) {
		(raw, err) := readpng->read(bufio->aopen(whole[0:n]));
		if(raw == nil)
			t.fatal(sys->sprint("%d bytes: nothing: %s", n, err));
		t.assertseq(err, "truncated", sys->sprint("%d bytes", n));
		t.asserteq(raw.nchans, 4, "with an alpha channel");
		got := (n - head) / (1 + w);
		if(got > h)
			got = h;
		bad := 0;
		for(y = 0; y < h; y++)
			for(x := 0; x < w; x++) {
				a := 0;
				if(y < got)
					a = 255;
				if(int raw.chans[3][y*w + x] != a || a && int raw.chans[0][y*w + x] != 200)
					bad++;
			}
		t.asserteq(bad, 0, sys->sprint("%d bytes, %d rows: pixels wrong", n, got));
	}
	(raw, err) := readpng->read(bufio->aopen(whole));
	t.assert(raw != nil && err == nil, "the whole of it");
}

# a large image whose stream stops, at a chunk's end or within one: the
# decoder waited for an inflater that had gone
testLargeCut(t: ref T)
{
	needdisplay(t);
	z := stored(array[200000] of {* => byte 0});
	for(which := Large; which <= Progressive; which++){
		refused(t, which, cat(SIG :: ihdr(BIG, BIG, 8, 0, 0) :: chunk("IDAT", z[0:100000]) :: chunk("IEND", nil) :: nil), "EOF in IDAT", "a stream that stops at a chunk's end");
		c := chunk("IDAT", z);
		refused(t, which, cat(SIG :: ihdr(BIG, BIG, 8, 0, 0) :: c[0:100000] :: nil), "EOF in IDAT", "a file that stops within a chunk");
	}
}

# a small image's stream may be cut into IDATs anywhere: within the zlib
# header, within the checksum, and with chunks of nothing between
testSmallChunks(t: ref T)
{
	raw := array[] of {byte 0, byte 1, byte 2, byte 3, byte 0, byte 4, byte 5, byte 6};
	z := stored(raw);
	for(size := 1; size <= len z; size++){
		l := chunk("IEND", nil) :: nil;
		for(e := len z; e > 0; e -= size){
			b := e - size;
			if(b < 0)
				b = 0;
			l = chunk("IDAT", z[b:e]) :: chunk("IDAT", nil) :: l;
		}
		what := sys->sprint("IDATs of %d bytes", size);
		r := decode(Small, cat(SIG :: ihdr(3, 2, 8, 0, 0) :: l));
		if(r == nil)
			t.fatal(what + ": the decoder never answered");
		if(r.exc != nil || r.raw == nil || r.err != nil)
			t.fatal(what + ": " + r.exc + r.err);
		for(i := 0; i < 6; i++)
			t.asserteq(int r.raw.chans[0][i], i+1, what);
	}
}

# an interlaced image a row high has nothing in its last passes: all there,
# it was said to be short, and its alpha was dropped
testSmallPasses(t: ref T)
{
	# 3 by 1: a pixel in passes 1, 4 and 6
	raw := array[] of {byte 0, byte 1, byte 10, byte 0, byte 3, byte 30, byte 0, byte 2, byte 20};
	r := decode(Small, cat(SIG :: ihdr(3, 1, 8, 4, 1) :: chunk("IDAT", stored(raw)) :: chunk("IEND", nil) :: nil));
	if(r == nil || r.raw == nil || r.err != nil)
		t.fatal("3 by 1 interlaced: not decoded whole");
	t.asserteq(r.raw.nchans, 4, "channels");
	for(i := 0; i < 3; i++){
		t.asserteq(int r.raw.chans[0][i], i+1, "grey");
		t.asserteq(int r.raw.chans[3][i], 10*(i+1), "alpha");
	}
}

# a decoder that gives up leaves no process
testSmallCut(t: ref T)
{
	file := cat(SIG :: ihdr(100, 100, 8, 0, 0) :: chunk("IDAT", stored(array[101*100] of {* => byte 0})) :: chunk("IEND", nil) :: nil);
	for(n := len file - 1; n > 8; n -= 211)
		if((r := decode(Small, file[0:n])) == nil)
			t.fatal(sys->sprint("cut at %d: the decoder never answered", n));
		else if(r.exc != nil)
			t.error(sys->sprint("cut at %d: raised %s", n, r.exc));
	procs := 0;
	for(i := 0; i < 40; i++){
		procs = inflaters();
		if(procs == 0)
			break;
		sys->sleep(50);
	}
	t.asserteq(procs, 0, "inflaters left");
}

# processes running the inflate filter
inflaters(): int
{
	fd := sys->open("/prog", Sys->OREAD);
	n := 0;
	for(;;){
		(k, d) := sys->dirread(fd);
		if(k <= 0)
			return n;
		for(i := 0; i < k; i++){
			sfd := sys->open("/prog/" + d[i].name + "/status", Sys->OREAD);
			b := array[256] of byte;
			if(sfd != nil && (m := sys->read(sfd, b, len b)) > 0 && contains(string b[0:m], "Filter"))
				n++;
		}
	}
}

# a transparent colour of a grey or true-colour image: of a grey one under
# eight bits, the sample as it is in the file, and of sixteen bits all sixteen
testTransparent(t: ref T)
{
	# four grey pixels of two bits: 0 1 2 3, of which 2 is clear
	r := decode(Small, cat(SIG :: ihdr(4, 1, 2, 0, 0) :: chunk("tRNS", array[] of {byte 0, byte 2}) ::
		chunk("IDAT", stored(array[] of {byte 0, byte 2r00011011})) :: chunk("IEND", nil) :: nil));
	if(r == nil || r.raw == nil)
		t.fatal("two bits: not decoded");
	t.asserteq(r.raw.transp, 1, "two bits: one is transparent");
	for(i := 0; i < 4; i++)
		t.asserteq(r.raw.chans[0][i] == r.raw.trindex, i == 2, sys->sprint("two bits: sample %d", i));

	# two of sixteen bits that differ in the low byte alone
	r = decode(Small, cat(SIG :: ihdr(2, 1, 16, 0, 0) :: chunk("tRNS", array[] of {byte 16r12, byte 16r34}) ::
		chunk("IDAT", stored(array[] of {byte 0, byte 16r12, byte 16r34, byte 16r12, byte 16r35})) :: chunk("IEND", nil) :: nil));
	if(r == nil || r.raw == nil || r.raw.nchans != 4)
		t.fatal("sixteen bits grey: no alpha");
	t.asserteq(int r.raw.chans[3][0], 0, "sixteen bits grey: the colour");
	t.asserteq(int r.raw.chans[3][1], 255, "sixteen bits grey: another");

	r = decode(Small, cat(SIG :: ihdr(2, 1, 16, 2, 0) :: chunk("tRNS", array[] of {byte 0, byte 1, byte 0, byte 2, byte 0, byte 3}) ::
		chunk("IDAT", stored(array[] of {byte 0, byte 0, byte 1, byte 0, byte 2, byte 0, byte 3, byte 0, byte 1, byte 0, byte 2, byte 0, byte 4})) :: chunk("IEND", nil) :: nil));
	if(r == nil || r.raw == nil || r.raw.nchans != 4)
		t.fatal("sixteen bits RGB: no alpha");
	t.asserteq(int r.raw.chans[3][0], 0, "sixteen bits RGB: the colour");
	t.asserteq(int r.raw.chans[3][1], 255, "sixteen bits RGB: another");
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	draw = load Draw Draw->PATH;
	bufio = load Bufio Bufio->PATH;
	crc = load Crc Crc->PATH;
	readpng = load RImagefile RImagefile->READPNGPATH;
	pngload = load Pngload Pngload->PATH;
	testing = load Testing Testing->PATH;
	if(testing == nil || bufio == nil || crc == nil || readpng == nil || pngload == nil){
		sys->fprint(sys->fildes(2), "cannot load testing, bufio, crc, readpng or pngload: %r\n");
		raise "fail:load";
	}
	testing->init();
	for(a := args; a != nil; a = tl a)
		if(hd a == "-v")
			testing->verbose(1);
	readpng->init(bufio);
	display = Display.allocate(nil);
	if(display != nil)
		pngload->init(display);

	run("Sizes", testSizes);
	run("SmallSizes", testSmallSizes);
	run("Chunks", testChunks);
	run("CutIDAT", testCutIDAT);
	run("LargeDecodes", testLargeDecodes);
	run("Truncated", testTruncated);
	run("LargeCut", testLargeCut);
	run("SmallChunks", testSmallChunks);
	run("SmallPasses", testSmallPasses);
	run("SmallCut", testSmallCut);
	run("Transparent", testTransparent);

	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
