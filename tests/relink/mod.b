implement Relinkmod;

# tests/host/relink_test.sh makes versions of this by sed: VERSION is the
# version's name, and EXTRA, EXTRASET, SPARE and CHECK what it has that others
# have not.

include "sys.m"; sys: Sys;
include "draw.m";
include "string.m"; str: String;

Relinkmod: module
{
	init:	fn();
	version:	fn(): string;
	count:	fn(): int;
	parse:	fn(s: string): int;
	slow:	fn(c: chan of int): string;
	call:	fn(n: int): string;
	late:	fn(c: chan of int);
	lates:	fn(): int;
};

EXTRA
inited := 0;
n := 0;
SPARE
names: list of string;
nlate := 0;
tab := array[] of {1, 2, 3};
helper: ref fn(x: int): int;

twice(x: int): int
{
	return x*2;
}

init()
{
	sys = load Sys Sys->PATH;
	str = load String String->PATH;
	inited = 1;
	helper = twice;
	names = "first" :: nil;
	SPARESET
	EXTRASET
}

version(): string
{
	return sys->sprint("VERSION inited %d names %d helper %d str %s", inited, len names, helper(4), str->tolower("ABC"));
}

count(): int
{
	n++;
	names = string n :: names;
	return n;
}

# the flaw: a long string is not refused
parse(s: string): int
{
	CHECK
	return tab[len s % 3];
}

slow(c: chan of int): string
{
	<-c;
	return "VERSION slow";
}

# sets a variable when it is let go, in code that each version has of its own
late(c: chan of int)
{
	s := "VERSION";
	<-c;
	nlate += len s;
}

lates(): int
{
	return nlate;
}

call(k: int): string
{
	if(k == 0)
		return "VERSION";
	a := array[k] of int;
	return call(k-1) + string len a;
}
