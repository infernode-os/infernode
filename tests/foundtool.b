implement FoundTool;

#
# foundtool - a Veltro tool that is not in tools9p's table, for
# tests/host/tools9p_found_test.sh: the driver (tests/tools9p/found.sh)
# binds copies of it into /dis/veltro/tools under names of its own, with
# or without an authority manifest.  A call says what the call's name
# space lets it read:
#
#	args=the arguments
#	granted=yes|no		/lib/ftdata/x, which its manifest's paths= names
#	secret=yes|no		/lib/ftsecret/x, which nothing grants
#	llm=yes|no		/mnt/llm
#

include "sys.m";
	sys: Sys;

FoundTool: module {
	init:	fn(): string;
	name:	fn(): string;
	doc:	fn(): string;
	exec:	fn(args: string): string;
	schema:	fn(): string;
};

init(): string
{
	sys = load Sys Sys->PATH;
	return nil;
}

name(): string
{
	return "foundtool";
}

doc(): string
{
	return "foundtool - a test tool that reports what its call can read";
}

schema(): string
{
	return "";
}

exec(args: string): string
{
	return "args=" + args +
		" granted=" + can("/lib/ftdata/x") +
		" secret=" + can("/lib/ftsecret/x") +
		" llm=" + seen("/mnt/llm");
}

can(path: string): string
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return "no";
	buf := array[16] of byte;
	if(sys->read(fd, buf, len buf) <= 0)
		return "no";
	return "yes";
}

seen(path: string): string
{
	if(sys->stat(path).t0 < 0)
		return "no";
	return "yes";
}
