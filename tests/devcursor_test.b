implement DevcursorTest;

#
# /dev/cursor's write (pointer(3); emu/port/devpointer.c and
# os/port/devpointer.c): hotx[4] hoty[4] dx[4] dy[4], then dx/8 * dy bytes
# of bitmaps.  The header is the writer's, and the device checked it by
# multiplying in an int:
#  - Wrap: sizes whose product wraps (8<<17 by 1<<16 is 2^33, which is 0)
#    passed with a header and no bitmap, or with fewer bytes than the
#    sizes say; the native frame buffer then copied its rows from far past
#    what was written;
#  - Sizes: negative sizes, sizes of none, sizes past any cursor's, a
#    width not a multiple of 8 and a height not of 2, a count that is not
#    the sizes', a hot spot far from the cursor (the frame buffer adds it
#    to the pointer's position);
#  - Short: a header cut short (8 bytes were asked for and 16 read);
#  - Valid: the cursors programs set are still taken, the largest too,
#    and an empty write, which is the arrow;
#  - Together: six writers at once, each with its own size, all taken (the
#    native kernel parsed into one Drawcursor shared by them all).
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "testing.m";
	testing: Testing;
	T: import testing;

DevcursorTest: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/devcursor_test.b";
CURSOR: con "/dev/cursor";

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

pl(a: array of byte, o: int, v: int)
{
	a[o] = byte v;
	a[o+1] = byte (v>>8);
	a[o+2] = byte (v>>16);
	a[o+3] = byte (v>>24);
}

# a cursor message of n bytes in all with this header
msg(hotx, hoty, dx, dy, n: int): array of byte
{
	a := array[n] of {* => byte 16rAA};
	h := array[16] of byte;
	pl(h, 0, hotx);
	pl(h, 4, hoty);
	pl(h, 8, dx);
	pl(h, 12, dy);
	for(i := 0; i < 16 && i < n; i++)
		a[i] = h[i];
	return a;
}

# nil if the write was refused, else what it returned
put(a: array of byte): string
{
	fd := sys->open(CURSOR, Sys->OWRITE);
	if(fd == nil)
		return sys->sprint("open: %r");
	n := sys->write(fd, a, len a);
	if(n < 0)
		return nil;
	return sys->sprint("taken (%d)", n);
}

refused(t: ref T, a: array of byte, what: string)
{
	t.assertnil(put(a), what+" refused");
}

taken(t: ref T, a: array of byte, what: string)
{
	t.assertseq(put(a), sys->sprint("taken (%d)", len a), what+" taken");
}

arrow()
{
	fd := sys->open(CURSOR, Sys->OWRITE);
	if(fd != nil)
		sys->write(fd, array[0] of byte, 0);
}

testWrap(t: ref T)
{
	# 2^17 bytes a row by 2^16 rows: 2^33, which is 0 in an int
	refused(t, msg(0, 0, 8<<17, 1<<16, 16), "8<<17 by 1<<16 with no bitmap");
	refused(t, msg(0, 0, 1<<16, 1<<19, 16), "1<<16 by 1<<19 with no bitmap");
	refused(t, msg(0, 0, 1<<30, 32, 16), "1<<30 by 32 with no bitmap");
	# (2^16+1) bytes a row by 2^16 rows: 2^32 + 65536, which is 65536
	refused(t, msg(0, 0, 16r80008, 16r10000, 16+65536), "a product that wraps to the bytes given");
	# (2^20+1) bytes a row by 2^12 rows: 2^32 + 4096
	refused(t, msg(0, 0, 8*((1<<20)+1), 1<<12, 16+4096), "another");
	refused(t, msg(0, 0, 16r7FFFFFF8, 2, 16), "the widest width");
	refused(t, msg(0, 0, 8, 16r7FFFFFFE, 16), "the tallest height");
	arrow();
}

testSizes(t: ref T)
{
	refused(t, msg(0, 0, -8, -2, 16+2), "a negative width and height, their product the bytes given");
	refused(t, msg(0, 0, -16, -32, 16+64), "the same, larger");
	refused(t, msg(0, 0, -8, 2, 16), "a negative width");
	refused(t, msg(0, 0, 8, -2, 16), "a negative height");
	refused(t, msg(0, 0, int 16r80000000, int 16r80000000, 16), "the most negative sizes");
	refused(t, msg(0, 0, 0, 0, 16), "a header of no size");
	refused(t, msg(0, 0, 0, 64, 16), "no width");
	refused(t, msg(0, 0, 16, 0, 16), "no height");
	refused(t, msg(0, 0, 12, 32, 16+48), "a width not a multiple of 8");
	refused(t, msg(0, 0, 16, 31, 16+62), "an odd height");
	refused(t, msg(0, 0, 16, 32, 16+63), "a byte too few");
	refused(t, msg(0, 0, 16, 32, 16+65), "a byte too many");
	refused(t, msg(0, 0, 16, 32, 16), "no bitmap");
	refused(t, msg(0, 0, 2048, 32, 16+256*32), "a width past any cursor's");
	refused(t, msg(0, 0, 16, 4096, 16+2*4096), "a height past any cursor's");
	refused(t, msg(16r7FFFFFF0, 0, 16, 32, 16+64), "a hot spot at the top of an int");
	refused(t, msg(0, int 16r80000000, 16, 32, 16+64), "a hot spot at the bottom of one");
	refused(t, msg(100000, 100000, 16, 32, 16+64), "a hot spot far from the cursor");
	arrow();
}

testShort(t: ref T)
{
	for(n := 1; n < 16; n++)
		refused(t, msg(0, 0, 16, 32, n), sys->sprint("a header of %d bytes", n));
	arrow();
}

testValid(t: ref T)
{
	taken(t, msg(-7, -7, 16, 32, 16+64), "a 16 by 16 cursor");
	taken(t, msg(0, 0, 8, 2, 16+2), "the smallest");
	taken(t, msg(-16, -16, 32, 64, 16+4*64), "a 32 by 32 cursor");
	taken(t, msg(-1, -1, 64, 128, 16+8*128), "a 64 by 64 cursor");
	taken(t, msg(-1024, -1024, 1024, 2048, 16+128*2048), "the largest");
	taken(t, msg(0, 0, 16, 32, 16+64), "a cursor after it");
	taken(t, array[0] of byte, "an empty write");
}

writer(i: int, done: chan of int)
{
	dx := 8*(1+i%4);
	dy := 2*(4+4*i);
	a := msg(-i, -i, dx, dy, 16+dx/8*dy);
	ok := 1;
	for(k := 0; k < 300; k++)
		if(put(a) == nil)
			ok = 0;
	done <-= ok;
}

testTogether(t: ref T)
{
	done := chan of int;
	for(i := 0; i < 6; i++)
		spawn writer(i, done);
	ok := 0;
	for(i = 0; i < 6; i++)
		ok += <-done;
	t.asserteq(ok, 6, "writers at once, every write taken");
	refused(t, msg(0, 0, 8<<17, 1<<16, 16), "and a wrapping size after them");
	arrow();
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	testing = load Testing Testing->PATH;
	if(testing == nil){
		sys->fprint(sys->fildes(2), "cannot load testing module: %r\n");
		raise "fail:cannot load testing";
	}
	testing->init();
	for(a := args; a != nil; a = tl a)
		if(hd a == "-v")
			testing->verbose(1);
	if(sys->open(CURSOR, Sys->OWRITE) == nil){
		sys->print("no %s: %r\n", CURSOR);
		raise "skip:no /dev/cursor";
	}

	run("Wrap", testWrap);
	run("Sizes", testSizes);
	run("Short", testShort);
	run("Valid", testValid);
	run("Together", testTogether);

	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
