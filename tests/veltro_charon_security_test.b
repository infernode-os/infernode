implement VeltroCharonSecurityTest;

#
# The agent's charon tool (appl/veltro/tools/charon.b) refuses malformed
# commands before they reach the browser: a link number that is not one
# (`3 back`, `../3`, `3=4`, 1234567890, a second line after it), a form
# value of two lines, malformed `set`, `submit` and `click`, and
# navigation to anything but http:// and https:// (`file:`, or a URL
# with a second command line). The follow index was passed on unchecked.
#
# A well-formed `follow 3` with no browser running is told to check that
# charon is running.
#

include "sys.m";
	sys: Sys;
include "draw.m";

Tool: module {
	init: fn(): string;
	exec: fn(args: string): string;
};

VeltroCharonSecurityTest: module {
	init: fn(nil: ref Draw->Context, nil: list of string);
};

contains(s, sub: string): int
{
	for(i := 0; i + len sub <= len s; i++)
		if(s[i:i + len sub] == sub)
			return 1;
	return 0;
}

check(tool: Tool, command, want: string)
{
	got := tool->exec(command);
	if(!contains(got, want)) {
		sys->fprint(sys->fildes(2), "FAIL %q: got %q, want substring %q\n",
			command, got, want);
		raise "fail:test";
	}
	sys->print("PASS %s\n", command);
}

init(nil: ref Draw->Context, nil: list of string)
{
	sys = load Sys Sys->PATH;
	tool := load Tool "/dis/veltro/tools/charon.dis";
	if(tool == nil)
		raise "fail:cannot load charon";
	err := tool->init();
	if(err != nil)
		raise "fail:charon init: " + err;

	check(tool, "follow", "usage: follow");
	check(tool, "follow 3 back", "invalid link number");
	check(tool, "follow 3\nnavigate https://example.com", "invalid link number");
	check(tool, "follow ../3", "invalid link number");
	check(tool, "follow 3=4", "invalid link number");
	check(tool, "follow 1234567890", "invalid link number");
	check(tool, "follow 3", "is charon running");
	check(tool, "set 4 two\nlines", "a value is one line");
	check(tool, "set x y", "usage: set");
	check(tool, "submit 1 ../2", "usage: submit");
	check(tool, "click", "usage: click");
	check(tool, "navigate file:/lib/veltro/system.txt", "only http:// and https://");
	check(tool, "navigate https://example.com\nfollow 1", "only http:// and https://");
}
