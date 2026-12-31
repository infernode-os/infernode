implement DrawscopeTest;

#
# The draw device's scopes (draw(3)): what a client attached as #i<spec>
# reaches, spoken to in the draw protocol, beside a client attached as #i:
#  - Listing: a scope's top directory has draw and not screen; its draw
#    lists the scope's clients and not others; screen and another
#    client's data cannot be opened through it;
#  - Zero: a scoped client's image 0 is a 1x1 image of its own, not the
#    screen; an unscoped client's is the screen, as before;
#  - Names: a scoped client finds neither an unscoped name nor another
#    scope's, finds an unscoped name beginning "<spec>." and draws on it,
#    its own names stay its scope's (the same name in two scopes, an
#    unscoped client not finding them), and it cannot delete a name not
#    its scope's;
#  - Screens: a scoped client attaches its own scope's public screen and
#    not an unscoped one's;
#  - Machine: a scoped client changes neither the colour map nor the
#    debugging flag;
#  - Warp: a scoped client's affine warp ('w') from the window lent to it
#    reads only the window: with a source point outside it, into an image
#    of its own or onto the window itself, clear or partly covered, none
#    of another window's pixels or the screen's come back (a clear
#    window was read from its screen's image, all of it), and a warp
#    into the window draws nothing outside it;
#  - Place: a scoped client neither moves ('o') nor raises or lowers
#    ('t') the window lent to it, which is on a screen of the machine's
#    (it put the window over anything on the display); windows on a
#    screen it makes, on an image of its own or on the lent window as a
#    window manager run there does, it moves and raises, and those stay
#    inside the lent window; an unscoped client moves and raises as ever;
#  - NewFail: an open of a scope's new that fails for want of image
#    memory (the image pool filled first) leaves no client behind in the
#    scope's draw (each kept a slot of the client table for good).
#

include "sys.m";
	sys: Sys;

include "draw.m";
	draw: Draw;
	Chans: import draw;

include "string.m";
	str: String;

include "testing.m";
	testing: Testing;
	T: import testing;

DrawscopeTest: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/drawscope_test.b";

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

Rect: adt {
	x0, y0, x1, y1: int;
};

# a client of the device: the directory it came by, its id, its files
Conn: adt {
	dir: string;
	id: string;
	ctl: ref Sys->FD;
	data: ref Sys->FD;
	info: array of string;
};

pl(a: array of byte, o: int, v: int): int
{
	a[o] = byte v;
	a[o+1] = byte (v>>8);
	a[o+2] = byte (v>>16);
	a[o+3] = byte (v>>24);
	return o+4;
}

pr(a: array of byte, o: int, r: Rect): int
{
	o = pl(a, o, r.x0);
	o = pl(a, o, r.y0);
	o = pl(a, o, r.x1);
	return pl(a, o, r.y1);
}

connect(dir: string): (ref Conn, string)
{
	ctl := sys->open(dir+"/draw/new", Sys->ORDWR);
	if(ctl == nil)
		return (nil, sys->sprint("%s/draw/new: %r", dir));
	info := array[12*12] of byte;
	n := sys->read(ctl, info, len info);
	if(n < 12*12)
		return (nil, sys->sprint("%s: ctl read %d: %r", dir, n));
	f := array[12] of string;
	for(i := 0; i < 12; i++)
		f[i] = str->drop(string info[i*12:i*12+11], " ");
	data := sys->open(dir+"/draw/"+f[0]+"/data", Sys->ORDWR);
	if(data == nil)
		return (nil, sys->sprint("%s/draw/%s/data: %r", dir, f[0]));
	return (ref Conn(dir, f[0], ctl, data, f), nil);
}

send(c: ref Conn, a: array of byte): string
{
	if(sys->write(c.data, a, len a) != len a)
		return sys->sprint("%r");
	return nil;
}

alloc(c: ref Conn, id, screen, public: int, r: Rect, colour: int): string
{
	a := array[51] of byte;
	a[0] = byte 'b';
	o := pl(a, 1, id);
	o = pl(a, o, screen);
	a[o++] = byte 0;
	o = pl(a, o, Chans.mk("x8r8g8b8").desc);
	a[o++] = byte 0;
	o = pr(a, o, r);
	o = pr(a, o, r);
	pl(a, o, colour);
	e := send(c, a);
	if(e == nil && public >= 0){
		# 'A' id[4] imageid[4] fillid[4] public[1]: a screen on it
		s := array[14] of byte;
		s[0] = byte 'A';
		o = pl(s, 1, public);
		o = pl(s, o, id);
		o = pl(s, o, id);
		s[o] = byte 1;
		e = send(c, s);
	}
	return e;
}

name(c: ref Conn, id: int, nm: string, on: int): string
{
	b := array of byte nm;
	a := array[7+len b] of byte;
	a[0] = byte 'N';
	pl(a, 1, id);
	a[5] = byte on;
	a[6] = byte len b;
	a[7:] = b;
	return send(c, a);
}

importname(c: ref Conn, id: int, nm: string): string
{
	b := array of byte nm;
	a := array[6+len b] of byte;
	a[0] = byte 'n';
	pl(a, 1, id);
	a[5] = byte len b;
	a[6:] = b;
	return send(c, a);
}

attachscreen(c: ref Conn, id: int): string
{
	a := array[9] of byte;
	a[0] = byte 'S';
	pl(a, 1, id);
	pl(a, 5, Chans.mk("x8r8g8b8").desc);
	return send(c, a);
}

fill(c: ref Conn, id: int, r: Rect, colour: int): string
{
	# a 1x1 replicated colour (id 900) drawn over r of id
	alloc1 := array[51] of byte;
	alloc1[0] = byte 'b';
	o := pl(alloc1, 1, 900);
	o = pl(alloc1, o, 0);
	alloc1[o++] = byte 0;
	o = pl(alloc1, o, Chans.mk("r8g8b8a8").desc);	# opaque as its own mask
	alloc1[o++] = byte 1;
	o = pr(alloc1, o, Rect(0, 0, 1, 1));
	o = pr(alloc1, o, Rect(-16r3FFFFFFF, -16r3FFFFFFF, 16r3FFFFFFF, 16r3FFFFFFF));
	pl(alloc1, o, colour);
	if((e := send(c, alloc1)) != nil)
		return e;
	d := array[45] of byte;
	d[0] = byte 'd';
	o = pl(d, 1, id);
	o = pl(d, o, 900);
	o = pl(d, o, 900);
	o = pr(d, o, r);
	o = pl(d, o, 0);
	o = pl(d, o, 0);
	o = pl(d, o, 0);
	pl(d, o, 0);
	e = send(c, d);
	f := array[5] of byte;
	f[0] = byte 'f';
	pl(f, 1, 900);
	send(c, f);
	return e;
}

pixel(c: ref Conn, id, x, y: int): (int, string)
{
	a := array[21] of byte;
	a[0] = byte 'r';
	o := pl(a, 1, id);
	pr(a, o, Rect(x, y, x+1, y+1));
	if((e := send(c, a)) != nil)
		return (0, e);
	b := array[4] of byte;
	if(sys->read(c.data, b, 4) != 4)
		return (0, sys->sprint("read back: %r"));
	return ((int b[2]<<16)|(int b[1]<<8)|int b[0], nil);
}

# 'A' id[4] imageid[4] fillid[4] public[1]: a screen on an image
mkscreen(c: ref Conn, id, image, fillid, public: int): string
{
	s := array[14] of byte;
	s[0] = byte 'A';
	o := pl(s, 1, id);
	o = pl(s, o, image);
	o = pl(s, o, fillid);
	s[o] = byte public;
	return send(c, s);
}

# 'w' dstid[4] P[2*4] R[4*4] srcid[4] P[2*4] mskid[4] P[2*4] M[3*3*4] flags[1]:
# src warped by the identity, its point sp going to the destination's dp
warp(c: ref Conn, dst: int, dpx, dpy: int, r: Rect, src: int, spx, spy: int): string
{
	a := array[90] of byte;
	a[0] = byte 'w';
	o := pl(a, 1, dst);
	o = pl(a, o, dpx);
	o = pl(a, o, dpy);
	o = pr(a, o, r);
	o = pl(a, o, src);
	o = pl(a, o, spx);
	o = pl(a, o, spy);
	o = pl(a, o, src);
	o = pl(a, o, 0);
	o = pl(a, o, 0);
	for(i := 0; i < 9; i++){
		v := 0;
		if(i%4 == 0)
			v = 1<<13;
		o = pl(a, o, v);
	}
	a[o] = byte 0;
	return send(c, a);
}

# the colours of r of image id that are in bad
found(c: ref Conn, id: int, r: Rect, bad: array of int): string
{
	a := array[21] of byte;
	a[0] = byte 'r';
	o := pl(a, 1, id);
	pr(a, o, r);
	if((e := send(c, a)) != nil)
		return "read: "+e;
	n := (r.x1-r.x0)*(r.y1-r.y0)*4;
	b := array[n] of byte;
	if(sys->read(c.data, b, n) != n)
		return sys->sprint("read back: %r");
	for(i := 0; i < n; i += 4){
		p := (int b[i+2]<<16)|(int b[i+1]<<8)|int b[i];
		for(j := 0; j < len bad; j++)
			if(p == bad[j])
				return sys->sprint("pixel %.6ux at %d,%d", p, r.x0+(i/4)%(r.x1-r.x0), r.y0+(i/4)/(r.x1-r.x0));
	}
	return nil;
}

# 'o' id[4] r.min[2*4] screenr.min[2*4]: a window's origin
origin(c: ref Conn, id: int, lx, ly, sx, sy: int): string
{
	a := array[21] of byte;
	a[0] = byte 'o';
	o := pl(a, 1, id);
	o = pl(a, o, lx);
	o = pl(a, o, ly);
	o = pl(a, o, sx);
	pl(a, o, sy);
	return send(c, a);
}

# 't' top[1] nw[2] nw*id[4]: windows to the front or the back
totop(c: ref Conn, top: int, ids: array of int): string
{
	a := array[4+4*len ids] of byte;
	a[0] = byte 't';
	a[1] = byte top;
	a[2] = byte len ids;
	a[3] = byte 0;
	for(i := 0; i < len ids; i++)
		pl(a, 4+4*i, ids[i]);
	return send(c, a);
}

Blue: con 16r0000FF;
Red: con 16rFF0000;
Green: con 16r00FF00;
Grey: con 16r808080;

#
# What rcpu gives a scope: on a screen of the machine's (image 1, grey),
# the window lent to the scope (image 2, blue, at 0,0 16x16, named
# "<scope>.win.0") and a window of someone else's (image 3, red, at 32,0).
#
lend(t: ref T, plain: ref Conn, sc: string, screen: int): string
{
	t.assertnil(alloc(plain, 1, 0, screen, Rect(0, 0, 64, 32), int 16r808080FF), "the machine's screen");
	t.assertnil(alloc(plain, 2, screen, -1, Rect(0, 0, 16, 16), int 16r0000FFFF), "the window to lend");
	t.assertnil(alloc(plain, 3, screen, -1, Rect(32, 0, 48, 16), int 16rFF0000FF), "another's window");
	win := sc+".win.0";
	t.assertnil(name(plain, 2, win, 1), "the lent window's name");
	return win;
}

ls(dir: string): list of string
{
	fd := sys->open(dir, Sys->OREAD);
	if(fd == nil)
		return nil;
	l: list of string;
	for(;;){
		(n, d) := sys->dirread(fd);
		if(n <= 0)
			break;
		for(i := 0; i < n; i++)
			l = d[i].name :: l;
	}
	return l;
}

has(l: list of string, s: string): int
{
	for(; l != nil; l = tl l)
		if(hd l == s)
			return 1;
	return 0;
}

uniq := 0;
scope(): string
{
	return sys->sprint("dstest%d.%d", sys->pctl(0, nil), uniq++);
}

testListing(t: ref T)
{
	sc := scope();
	(plain, e) := connect("#i");
	if(plain == nil)
		t.fatal(e);
	(mine, e2) := connect("#i"+sc);
	if(mine == nil)
		t.fatal(e2);
	top := ls("#i"+sc);
	t.assert(has(top, "draw") && !has(top, "screen"), "a scope's top has draw and not screen");
	t.assert(has(ls("#i"), "screen"), "the device's own top still has screen");
	t.assert(sys->open("#i"+sc+"/screen", Sys->OREAD) == nil, "screen not opened through a scope");
	l := ls("#i"+sc+"/draw");
	t.assert(has(l, mine.id), "the scope lists its client");
	t.assert(!has(l, plain.id), "the scope does not list another client");
	t.assert(has(ls("#i/draw"), plain.id), "the device lists the unscoped client");
	t.assert(!has(ls("#i/draw"), mine.id), "the device does not list a scope's client unscoped");
	fd := sys->open("#i"+sc+"/draw/"+plain.id+"/data", Sys->ORDWR);
	t.assert(fd == nil, "another client's data not opened through a scope");
	other := scope();
	(theirs, nil) := connect("#i"+other);
	t.assert(theirs != nil && !has(ls("#i"+sc+"/draw"), theirs.id), "nor another scope's client listed");
}

testZero(t: ref T)
{
	(plain, e) := connect("#i");
	if(plain == nil)
		t.fatal(e);
	(mine, e2) := connect("#i"+scope());
	if(mine == nil)
		t.fatal(e2);
	# info: id, imageid, chan, repl, r(4), clipr(4)
	t.assert(mine.info[4] == "0" && mine.info[5] == "0" && mine.info[6] == "1" && mine.info[7] == "1",
		sys->sprint("a scoped client's image 0 is 1x1: %s %s %s %s", mine.info[4], mine.info[5], mine.info[6], mine.info[7]));
	t.assert(int plain.info[6] > 1 && int plain.info[7] > 1,
		sys->sprint("an unscoped client's image 0 is the screen: %s %s", plain.info[6], plain.info[7]));
	t.assertnil(fill(mine, 0, Rect(0, 0, 1, 1), int 16rFF0000FF), "a scoped client draws on its image 0");
	(p, pe) := pixel(mine, 0, 0, 0);
	t.assertnil(pe, "and reads it back");
	t.asserteq(p, 16rFF0000, "its own pixel");
}

testNames(t: ref T)
{
	sc := scope();
	(plain, e) := connect("#i");
	if(plain == nil)
		t.fatal(e);
	(mine, e2) := connect("#i"+sc);
	if(mine == nil)
		t.fatal(e2);
	(theirs, e3) := connect("#i"+scope());
	if(theirs == nil)
		t.fatal(e3);
	r := Rect(0, 0, 8, 8);

	# the machine's: a name a scope must not find
	t.assertnil(alloc(plain, 1, 0, -1, r, int 16r00FF00FF), "unscoped image");
	priv := sc+"x-private";
	t.assertnil(name(plain, 1, priv, 1), "unscoped name");
	t.assert(importname(mine, 10, priv) != nil, "a scope does not find an unscoped name");
	t.assert(importname(plain, 10, priv) == nil, "an unscoped client still does");

	# given it: an unscoped name beginning "<scope>."
	t.assertnil(alloc(plain, 2, 0, -1, r, int 16r0000FFFF), "the window");
	win := sc+".win.0";
	t.assertnil(name(plain, 2, win, 1), "the window's name");
	t.assertnil(importname(mine, 11, win), "the scope finds its window");
	t.assert(importname(theirs, 11, win) != nil, "another scope does not");
	t.assertnil(fill(mine, 11, Rect(2, 2, 3, 3), int 16rFF0000FF), "the scope draws on its window");
	(p, pe) := pixel(plain, 2, 2, 2);
	t.assertnil(pe, "read back unscoped");
	t.asserteq(p, 16rFF0000, "the window has what the scope drew");

	# its own names: the scope's
	t.assertnil(alloc(mine, 3, 0, -1, r, int 16rFFFFFFFF), "a scoped image");
	t.assertnil(name(mine, 3, "shared", 1), "a scoped name");
	t.assertnil(alloc(theirs, 3, 0, -1, r, int 16rFFFFFFFF), "another scope's image");
	t.assertnil(name(theirs, 3, "shared", 1), "the same name in another scope");
	t.assert(importname(plain, 12, "shared") != nil, "an unscoped client does not find a scope's name");
	t.assert(name(mine, 3, priv, 1) == nil, "a scope may use a name the machine has, in its own scope");
	t.assert(importname(plain, 13, priv) == nil, "and the machine's is still the machine's");

	# deleting: only its scope's
	t.assert(name(mine, 1, win, 0) != nil, "a scope does not delete the name it was given");
	t.assert(importname(mine, 14, win) == nil, "which is still there");
}

# Ten numbers no screen has, for the tests' own.  libdraw numbers every
# screen a program makes, from 1 up, and draw_edge_test, run before this,
# makes them for three seconds: a fast machine (an M4) goes past 160000,
# and those not yet collected had the numbers used here.  A window names
# its screen in 16 bits, so there is no going above them.  The screens
# made to find out go with their connection.
scrbase(t: ref T): int
{
	(c, e) := connect("#i");
	if(c == nil)
		t.fatal(e);
	t.assertnil(alloc(c, 1, 0, -1, Rect(0, 0, 8, 8), int 16r808080FF), "an image for screens");
	for(base := 1000 + sys->pctl(0, nil)%1000 * 10; base < 65000; base += 10){
		for(k := 0; k < 10; k++)
			if(mkscreen(c, base+k, 1, 1, 0) != nil)
				break;
		if(k == 10)
			return base;
	}
	t.fatal("no ten screen numbers free");
	return 0;
}

testScreens(t: ref T)
{
	sc := scope();
	(plain, e) := connect("#i");
	if(plain == nil)
		t.fatal(e);
	(mine, e2) := connect("#i"+sc);
	if(mine == nil)
		t.fatal(e2);
	(mine2, e3) := connect("#i"+sc);
	if(mine2 == nil)
		t.fatal(e3);
	base := scrbase(t);
	r := Rect(0, 0, 16, 16);
	t.assertnil(alloc(plain, 1, 0, base, r, int 16r808080FF), "an unscoped public screen");
	t.assert(attachscreen(mine, base) != nil, "a scope does not attach it");
	t.assertnil(attachscreen(plain, base), "the screen is attached unscoped");
	t.assertnil(alloc(mine, 1, 0, base+1, r, int 16r808080FF), "a scope's public screen");
	t.assertnil(attachscreen(mine2, base+1), "the scope's other client attaches it");
	t.assert(attachscreen(plain, base+1) != nil, "an unscoped client does not");
}

testMachine(t: ref T)
{
	(mine, e) := connect("#i"+scope());
	if(mine == nil)
		t.fatal(e);
	a := array[2] of byte;
	a[0] = byte 'D';
	a[1] = byte 1;
	t.assert(send(mine, a) != nil, "a scope does not set the debugging flag");
	fd := sys->open(mine.dir+"/draw/"+mine.id+"/colormap", Sys->OWRITE);
	if(fd != nil){
		b := array of byte "0 0 0 0\n";
		t.assert(sys->write(fd, b, len b) < 0, "nor writes the colour map");
	}
}

testWarp(t: ref T)
{
	sc := scope();
	(plain, e) := connect("#i");
	if(plain == nil)
		t.fatal(e);
	(mine, e2) := connect("#i"+sc);
	if(mine == nil)
		t.fatal(e2);
	base := scrbase(t);
	win := lend(t, plain, sc, base+2);
	t.assertnil(importname(mine, 11, win), "the scope finds its window");
	whole := Rect(0, 0, 16, 16);
	others := array[] of {Red, Grey};
	t.assertnil(alloc(mine, 20, 0, -1, whole, int 16rFFFFFFFF), "an image of the scope's");

	# what a warp is for: the window's own pixels
	t.assertnil(warp(mine, 20, 0, 0, whole, 11, 0, 0), "a warp from the window");
	(p, pe) := pixel(mine, 20, 4, 4);
	t.assertnil(pe, "read back");
	t.asserteq(p, Blue, "the window's pixel");

	# a source point outside it: the other window is at 32,0, the screen between
	t.assertnil(warp(mine, 20, 0, 0, whole, 11, 32, 0), "a warp from outside the window");
	t.assertnil(found(mine, 20, whole, others), "nothing of another window through a warp");
	t.assertnil(warp(mine, 20, 0, 0, whole, 11, 20, 0), "a warp from beside the window");
	t.assertnil(found(mine, 20, whole, others), "nothing of the screen through a warp");
	t.assertnil(warp(mine, 20, 0, 0, whole, 11, 8, 0), "a warp from across the window's edge");
	t.assertnil(found(mine, 20, whole, others), "nothing past the window's edge");
	(p, pe) = pixel(mine, 20, 4, 4);
	t.asserteq(p, Blue, "and the window's pixels inside it");

	# the window warped onto itself
	t.assertnil(warp(mine, 11, 0, 0, whole, 11, 32, 0), "the window warped onto itself from outside");
	t.assertnil(found(mine, 11, whole, others), "nothing of another window in the window");
	t.assertnil(fill(mine, 11, whole, int 16r0000FFFF), "the window blue again");

	# into the window: nothing outside it
	t.assertnil(alloc(mine, 21, 0, -1, Rect(0, 0, 64, 32), int 16r00FF00FF), "a green image");
	t.assertnil(warp(mine, 11, 0, 0, Rect(0, 0, 64, 32), 21, 0, 0), "a warp into the window, past it");
	(p, pe) = pixel(plain, 1, 36, 4);
	t.assertnil(pe, "the screen read unscoped");
	t.asserteq(p, Red, "the other window as it was");
	(p, pe) = pixel(plain, 1, 20, 4);
	t.asserteq(p, Grey, "the screen beside the window as it was");
	(p, pe) = pixel(plain, 1, 4, 4);
	t.asserteq(p, Green, "the window drawn on");
	t.assertnil(fill(mine, 11, whole, int 16r0000FFFF), "the window blue again");

	# the window partly covered: read from its save area
	t.assertnil(alloc(plain, 4, base+2, -1, Rect(8, 8, 24, 24), int 16rFF0000FF), "a window over part of it");
	t.assertnil(warp(mine, 20, 0, 0, whole, 11, 0, 0), "a warp from the covered window");
	t.assertnil(found(mine, 20, whole, others), "nothing of the window over it");
	(p, pe) = pixel(mine, 20, 12, 12);
	t.asserteq(p, Blue, "the window's own pixel under the other");
	t.assertnil(warp(mine, 20, 0, 0, whole, 11, 32, 0), "a warp from outside the covered window");
	t.assertnil(found(mine, 20, whole, others), "nothing of another window, covered");
	t.assertnil(warp(mine, 11, 0, 0, whole, 11, 12, 12), "the covered window onto itself");
	t.assertnil(found(mine, 11, whole, others), "nothing of the window over it in the window");

	# an unscoped client's window is read no further than a scope's
	t.assertnil(alloc(plain, 5, 0, -1, whole, int 16rFFFFFFFF), "an unscoped image");
	t.assertnil(warp(plain, 5, 0, 0, whole, 3, 16, 16), "an unscoped warp from outside a window");
	t.assertnil(found(plain, 5, whole, array[] of {Grey, Blue}), "nothing outside the window unscoped");
}

testPlace(t: ref T)
{
	sc := scope();
	(plain, e) := connect("#i");
	if(plain == nil)
		t.fatal(e);
	(mine, e2) := connect("#i"+sc);
	if(mine == nil)
		t.fatal(e2);
	base := scrbase(t);
	win := lend(t, plain, sc, base+5);
	# a third window, the user's, over a corner of the lent one
	t.assertnil(alloc(plain, 4, base+5, -1, Rect(8, 8, 24, 24), int 16r00FF00FF), "a window over the lent one");
	t.assertnil(importname(mine, 11, win), "the scope finds its window");

	# the lent window stays where, and under what, the machine put it
	t.assert(totop(mine, 1, array[] of {11}) != nil, "a scope does not raise the window lent to it");
	(p, pe) := pixel(plain, 1, 12, 12);
	t.assertnil(pe, "the screen read unscoped");
	t.asserteq(p, Green, "the window over the lent one still over it");
	t.assert(origin(mine, 11, 0, 0, 32, 0) != nil, "nor move it");
	(p, pe) = pixel(plain, 1, 36, 4);
	t.asserteq(p, Red, "another's window not covered");
	(p, pe) = pixel(plain, 1, 4, 4);
	t.asserteq(p, Blue, "the lent window where it was");
	t.assert(origin(mine, 11, 100, 100, 0, 0) != nil, "nor change its origin where it is");
	t.assert(totop(mine, 0, array[] of {11}) != nil, "nor lower it");
	t.assertnil(fill(mine, 11, Rect(0, 0, 2, 2), int 16r0000FFFF), "and the scope still draws on it");

	# a screen of the scope's own, on an image of its own
	area := Rect(0, 0, 32, 32);
	t.assertnil(alloc(mine, 30, 0, base+6, area, int 16r808080FF), "the scope's screen");
	t.assertnil(alloc(mine, 31, base+6, -1, Rect(0, 0, 16, 16), int 16r0000FFFF), "a window on it");
	t.assertnil(alloc(mine, 32, base+6, -1, Rect(8, 8, 24, 24), int 16r00FF00FF), "another over it");
	(p, pe) = pixel(mine, 30, 12, 12);
	t.asserteq(p, Green, "the second window on top");
	t.assertnil(totop(mine, 1, array[] of {31}), "the scope raises its own window");
	(p, pe) = pixel(mine, 30, 12, 12);
	t.asserteq(p, Blue, "which is on top");
	t.assertnil(totop(mine, 0, array[] of {31}), "and lowers it");
	(p, pe) = pixel(mine, 30, 12, 12);
	t.asserteq(p, Green, "which is underneath");
	t.assertnil(origin(mine, 32, 8, 8, 16, 16), "the scope moves its own window");
	(p, pe) = pixel(mine, 30, 28, 28);
	t.asserteq(p, Green, "which is where it was moved to");
	(p, pe) = pixel(mine, 30, 10, 10);
	t.asserteq(p, Blue, "and not where it was");

	# a screen of the scope's on the lent window, as a window manager makes
	t.assertnil(alloc(mine, 40, 0, -1, Rect(0, 0, 1, 1), int 16rFFFFFFFF), "a fill");
	t.assertnil(mkscreen(mine, base+7, 11, 40, 0), "the scope's screen on the lent window");
	t.assertnil(alloc(mine, 41, base+7, -1, Rect(0, 0, 6, 6), int 16rFFFF00FF), "a window in the lent window");
	t.assertnil(alloc(mine, 42, base+7, -1, Rect(2, 2, 8, 8), int 16r00FFFFFF), "another over it");
	(p, pe) = pixel(plain, 1, 4, 4);
	t.asserteq(p, 16r00FFFF, "drawn in the lent window, on the machine's screen");
	t.assertnil(totop(mine, 1, array[] of {41}), "the scope raises a window of its screen there");
	(p, pe) = pixel(plain, 1, 4, 4);
	t.asserteq(p, 16rFFFF00, "which is on top");
	t.assertnil(origin(mine, 41, 0, 0, 34, 2), "and moves it, to where another's window is");
	(p, pe) = pixel(plain, 1, 36, 4);
	t.asserteq(p, Red, "which stays inside the lent window: another's not covered");
	(p, pe) = pixel(plain, 1, 12, 12);
	t.asserteq(p, Green, "nor the window over the lent one");

	# unscoped: as ever
	t.assertnil(totop(plain, 1, array[] of {2}), "an unscoped client raises a window");
	(p, pe) = pixel(plain, 1, 12, 12);
	t.assert(p != Green, sys->sprint("which is on top: %.6ux", p));
	t.assertnil(origin(plain, 3, 32, 0, 40, 16), "and moves one");
	(p, pe) = pixel(plain, 1, 44, 20);
	t.asserteq(p, Red, "which is where it was moved to");
	(theirs, e3) := connect("#i");
	if(theirs == nil)
		t.fatal(e3);
	t.assertnil(importname(theirs, 11, win), "an unscoped client with a window by name");
	t.assertnil(origin(theirs, 11, 0, 0, 2, 2), "moves it, as a window's program does");
}

testNewFail(t: ref T)
{
	sc := scope();
	(mine, e) := connect("#i"+sc);
	if(mine == nil)
		t.fatal(e);
	(hog, e2) := connect("#i");
	if(hog == nil)
		t.fatal(e2);
	# fill the image pool: squares of each size, largest first, until none is given
	id := 100;
	for(side := 2048; side >= 1; side /= 2){
		while(alloc(hog, id, 0, -1, Rect(0, 0, side, side), int 16r000000FF) == nil)
			if(++id > 200000)
				t.skip("the image pool does not fill");
	}
	t.log(sys->sprint("%d images fill the pool", id-100));
	refused := 0;
	for(i := 0; i < 20; i++)
		if(sys->open("#i"+sc+"/draw/new", Sys->ORDWR) == nil)
			refused++;
	if(refused == 0)
		t.skip("an open of new was not refused with the pool full");
	hog = nil;	# its images go with it
	l := ls("#i"+sc+"/draw");
	n := 0;
	for(; l != nil; l = tl l)
		if(hd l != "new" && hd l != mine.id)
			n++;
	if(refused < 20)
		t.log(sys->sprint("%d of 20 opens refused", refused));
	else
		t.asserteq(n, 0, "clients left in the scope by refused opens of new");
	(again, e3) := connect("#i"+sc);
	t.assert(again != nil, "the scope opens new once there is room: "+e3);
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	draw = load Draw Draw->PATH;
	str = load String String->PATH;
	testing = load Testing Testing->PATH;
	if(testing == nil){
		sys->fprint(sys->fildes(2), "cannot load testing module: %r\n");
		raise "fail:cannot load testing";
	}
	testing->init();
	for(a := args; a != nil; a = tl a)
		if(hd a == "-v")
			testing->verbose(1);
	if(sys->stat("#i/draw/new").t0 < 0){
		sys->print("no draw device: %r\n");
		testing->summary(0, 0, 1);
		return;
	}

	run("Listing", testListing);
	run("Zero", testZero);
	run("Names", testNames);
	run("Screens", testScreens);
	run("Machine", testMachine);
	run("Warp", testWarp);
	run("Place", testPlace);
	run("NewFail", testNewFail);

	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
