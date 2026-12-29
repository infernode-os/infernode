implement MatrixBad;

#
# For tests/host/matrix_module_test.sh, as /dis/matrix/bad.dis: a Matrix
# display module that raises an exception in the call its mount names
# (/x/update), or in none, counting its updates in the file of that name.
#

include "sys.m";
	sys: Sys;

include "draw.m";

MatrixBad: module
{
	init:	fn(display: ref Draw->Display, font: ref Draw->Font, mount: string): string;
	resize:	fn(r: Draw->Rect);
	update:	fn(): int;
	draw:	fn(dst: ref Draw->Image);
	pointer:	fn(p: ref Draw->Pointer): int;
	key:	fn(k: int): int;
	retheme:	fn(display: ref Draw->Display);
	shutdown:	fn();
};

path, op: string;
count := 0;

bad(o: string)
{
	if(o != op)
		return;
	a := array[1] of int;
	a[len o] = 1;	# array bounds error
}

init(nil: ref Draw->Display, nil: ref Draw->Font, mount: string): string
{
	sys = load Sys Sys->PATH;
	path = mount;
	for(i := 0; i < len mount; i++)
		if(mount[i] == '/')
			op = mount[i+1:];
	bad("init");
	return nil;
}

resize(nil: Draw->Rect)
{
	bad("resize");
}

update(): int
{
	bad("update");
	if(op == "none" && (fd := sys->create(path, Sys->OWRITE, 8r666)) != nil)
		sys->fprint(fd, "%d\n", ++count);
	return 1;
}

draw(nil: ref Draw->Image)
{
	bad("draw");
}

pointer(nil: ref Draw->Pointer): int
{
	bad("pointer");
	return 1;
}

key(nil: int): int
{
	bad("key");
	return 1;
}

retheme(nil: ref Draw->Display)
{
	bad("retheme");
}

shutdown()
{
	bad("shutdown");
}
