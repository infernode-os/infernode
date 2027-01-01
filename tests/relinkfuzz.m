#
# What tools/relinkfuzz's modules implement, tests/relinkfuzz.b calls and
# a release would replace: include sys.m first.
#
Rfwait: adt {
	at:	int;	# the function that waits, once
	c:	chan of int;	# received from
	o:	chan of int;	# sent on
	fd:	ref Sys->FD;	# read from
	ms:	int;	# slept, or spun
};

Relinkfz: module
{
	init:	fn(dep: string): string;	# nil, or why not
	step:	fn(k: int);	# every variable is given another value
	state:	fn(): string;	# and shown: name=value ...
	late:	fn(k: int, c: chan of int);	# once let go, adds k to what lated answers
	lated:	fn(): int;
	stash:	fn(c: chan of int);	# once let go, puts a handle where fetch will call by it
	fetch:	fn(): string;	# 6001, or none
	work:	fn(i, x: int, w: ref Rfwait): string;	# functions i on: name=tag ...; or bad ...
};

# what the modules load, and hold handles of in every way there is
Relinkdep: module
{
	block:	fn(c: chan of int): int;
	call:	fn(f: ref fn(w: ref Rfwait): int, w: ref Rfwait): int;
	da:	fn(x: int): int;
	db:	fn(x: int): int;
	dc:	fn(x: int): int;
	dd:	fn(x: int): int;
	de:	fn(x: int): int;
	df:	fn(x: int): int;
};
