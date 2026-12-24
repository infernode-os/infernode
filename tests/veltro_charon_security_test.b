implement VeltroCharonSecurityTest;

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
	# not to this machine or a private network, as launch and the fetch
	# tools: the scheme alone was checked, and the loopback read back
	for(l := "http://127.0.0.1:8080/" :: "http://localhost/" :: "http://LOCALHOST:631/" ::
	    "http://169.254.169.254/latest/meta-data/" :: "http://10.0.0.1/" :: "http://192.168.1.1/admin" ::
	    "http://[::1]/" :: "http://0177.0.0.1/" :: "http://0x7f.1/" :: "http://2130706433/" ::
	    "http://user:pw@127.0.0.1/" :: "https://127.0.0.1/" :: nil; l != nil; l = tl l)
		check(tool, "navigate " + hd l, "not sent to a local or private address");
	check(tool, "go http://127.0.0.1/", "not sent to a local or private address");
	# a public name is the browser's to open (none runs here)
	check(tool, "navigate https://example.com/", "is charon running");
}
