implement RestrictReserve;

#
# A restricted Prog (prog(3)) may not take the last eighth of a pool,
# not even in one allocation.  Run by tests/host/restrict_reserve_test.sh
# in an emulator with a small heap: a restricted Prog fills the heap to
# just short of seven eighths, then asks for a block that would take
# most of the eighth left; that must be refused, and an unrestricted
# Prog must then still get most of the eighth.  The allocator checked
# the pool's size before the allocation, not with it: a restricted
# Prog under the mark by a byte took as much as it asked for, and the
# browser's own loader was then refused (page-fuzz 962448).
#

include "sys.m";
	sys: Sys;

include "draw.m";
	draw: Draw;
	Display, Image, Rect: import draw;

RestrictReserve: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

MB: con 1024*1024;

heap(): (big, big)
{
	return pool("heap");
}

pool(name: string): (big, big)
{
	fd := sys->open("/dev/memory", Sys->OREAD);
	if(fd == nil)
		return (big 0, big 0);
	buf := array[1024] of byte;
	n := sys->read(fd, buf, len buf);
	if(n <= 0)
		return (big 0, big 0);
	(nil, lines) := sys->tokenize(string buf[0:n], "\n");
	for(; lines != nil; lines = tl lines){
		(nf, f) := sys->tokenize(hd lines, " \t");
		if(nf >= 8 && hd tl tl tl tl tl tl tl f == name)
			return (big hd f, big hd tl f);
	}
	return (big 0, big 0);
}

init(nil: ref Draw->Context, nil: list of string)
{
	sys = load Sys Sys->PATH;
	(nil, max) := heap();
	if(max == big 0){
		sys->print("FAIL no heap in /dev/memory\n");
		raise "fail:no heap";
	}
	res := max - max/big 8;
	sys->print("heap max %bd reserve mark %bd\n", max, res);

	result := chan of string;
	hold := chan of int;
	spawn restrictor(res, max, result, hold);
	r := <-result;
	sys->print("%s\n", r);
	(cur, nil) := heap();
	sys->print("heap after the restricted Prog %bd\n", cur);
	if(cur > res)
		sys->print("FAIL the restricted Prog took the heap past its mark: %bd > %bd\n", cur, res);

	# the reserve: three quarters of an eighth, for an unrestricted Prog
	want := int ((max/big 8)*big 3/big 4);
	{
		a := array[want] of byte;
		a[want-1] = byte 1;
		sys->print("RESULT reserve=ok %d\n", want);
	} exception e {
	"out of memory*" =>
		sys->print("RESULT reserve=refused %d: %s\n", want, e);
	}
	hold <-= 1;
	images();
	sys->print("DONE\n");
}

# Images too, though the VM is let go while one is made: beside busy
# Progs that are not restricted (the allocator asked whether the Prog
# then running was: every image was given, to the pool's end), and an
# unrestricted Prog beside busy restricted ones gets what is left.
images()
{
	draw = load Draw Draw->PATH;
	pidc := chan of int;
	spawn busy(pidc);
	p0 := <-pidc;
	spawn busy(pidc);
	p1 := <-pidc;
	c := chan of int;
	hold := chan of int;
	spawn imgrestrictor(c, hold);
	n := <-c;
	(cur, max) := pool("image");
	if(n < 0)
		sys->print("RESULT image=none (no display)\n");
	else if(cur > max - max/big 8)
		sys->print("RESULT image=past %bd of %bd\n", cur, max);
	else
		sys->print("RESULT image=held %bd of %bd\n", cur, max);
	kill(p0);
	kill(p1);
	if(n >= 0){
		spawn restrictedbusy(pidc);
		p0 = <-pidc;
		sys->print("RESULT imagereserve=%d\n", fill(4));
		kill(p0);
	}
	hold <-= 1;
}

x := 0;
busy(pidc: chan of int)
{
	pidc <-= sys->pctl(0, nil);
	for(;;)
		x++;
}

restrictedbusy(pidc: chan of int)
{
	sys->fprint(sys->open("#p/"+string sys->pctl(0, nil)+"/ctl", Sys->OWRITE), "restricted");
	spawn busy(pidc);
}

kill(pid: int)
{
	sys->fprint(sys->open("#p/"+string pid+"/ctl", Sys->OWRITE), "kill");
}

imgrestrictor(c, hold: chan of int)
{
	sys->fprint(sys->open("#p/"+string sys->pctl(0, nil)+"/ctl", Sys->OWRITE), "restricted");
	spawn imgfiller(c, hold);
}

imgfiller(c, hold: chan of int)
{
	c <-= fill(100000);
	<-hold;
}

keep: list of ref Image;

# images of half a megabyte (eight to a chunk of the pool), up to max
fill(max: int): int
{
	d := Display.allocate(nil);
	if(d == nil)
		return -1;
	for(n := 0; n < max; n++){
		i := d.newimage(Rect((0,0),(500,250)), Draw->XRGB32, 0, Draw->White);
		if(i == nil)
			break;
		keep = i :: keep;
	}
	return n;
}

restrictor(res, max: big, result: chan of string, hold: chan of int)
{
	fd := sys->open("#p/"+string sys->pctl(0, nil)+"/ctl", Sys->OWRITE);
	if(fd == nil || sys->fprint(fd, "restricted") < 0){
		result <-= sys->sprint("FAIL cannot restrict: %r");
		return;
	}
	fd = nil;
	spawn filler(res, max, result, hold);
}

filler(res, max: big, result: chan of string, hold: chan of int)
{
	kept: list of array of byte;
	# to two megabytes short of the mark, a megabyte at a time
	for(;;){
		(cur, nil) := heap();
		if(cur + big (3*MB) > res)
			break;
		{
			a := array[MB] of byte;
			kept = a :: kept;
		} exception {
		"out of memory*" =>
			result <-= "FAIL the restricted Prog refused before its mark";
			<-hold;
			return;
		}
	}
	# then most of what is left: past the mark with it.  Nothing else is
	# allocated between here and the report (the answers are made first),
	# so a small refusal after it cannot hide it
	n := int (max/big 8 - big MB);
	allowed := sys->sprint("RESULT big=allowed %d", n);
	refused := sys->sprint("RESULT big=refused %d", n);
	s := refused;
	b: array of byte;
	{
		b = array[n] of byte;
		s = allowed;
	} exception {
	"out of memory*" =>
		;
	}
	result <-= s;
	<-hold;
	kept = nil;
	b = nil;
}
