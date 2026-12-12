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
# browser's own loader was then refused (charon-fuzz 962448).
#

include "sys.m";
	sys: Sys;

include "draw.m";

RestrictReserve: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

MB: con 1024*1024;

heap(): (big, big)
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
		if(nf >= 8 && hd tl tl tl tl tl tl tl f == "heap")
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
	sys->print("DONE\n");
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
