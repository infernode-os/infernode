implement Fdcycle;

#
# fdcycle -- write a line on standard output through a global Iobuf and
# exit, its module data in a cycle: a global ref fn names one of its own
# functions, so the data refers to itself through the module instance
# and only the collector frees it, not its last Prog's exit.  The Iobuf
# holds an FD of fildes(1), which holds the fd group, and with it the
# pipe a reader waits on.  tests/host/fdcycle_test.sh pipes it into wc.
# appl/cmd/look.b was such a program (`look a lk | wc` waited).
#

include "sys.m";
	sys: Sys;
include "draw.m";
include "bufio.m";
	bufio: Bufio;
	Iobuf: import bufio;

Fdcycle: module
{
	init:	fn(nil: ref Draw->Context, args: list of string);
};

compare: ref fn(a, b: string): int;
bout: ref Iobuf;

cmp(a, b: string): int
{
	if(a < b)
		return -1;
	if(a > b)
		return 1;
	return 0;
}

init(nil: ref Draw->Context, nil: list of string)
{
	sys = load Sys Sys->PATH;
	bufio = load Bufio Bufio->PATH;
	compare = cmp;
	bout = bufio->fopen(sys->fildes(1), Bufio->OWRITE);
	if(compare("a", "b") < 0)
		bout.puts("cycle\n");
	bout.flush();
}
