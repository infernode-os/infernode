implement CharonToolbench;

#
# charon_toolbench - the time a Veltro web tool takes, with no model:
# each call made through the tool server's files (/tool/<name>/run, as
# veltrosrv makes it) and timed by the millisecond clock.
#
#	charon_toolbench [-m /tool] [-n reps] [-x 'tool args']... url ...
#
# For each URL and repetition, one line, tab separated:
#
#	tool  url  step  ms  bytes  first-line-of-result
#
# step is "navigate" and "read" for charon (a page opened, then its
# text read: what an agent needs before it can say anything about the
# page) and "fetch" for webfetch (one call gives the text).  A tool
# not in the server is skipped.  Not a _test: the runner does not run
# it; tests/charon/agent/bench.sh does.
#

include "sys.m";
	sys: Sys;

include "draw.m";

CharonToolbench: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

mnt := "/tool";

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	reps := 5;
	args = tl args;
	while(args != nil && len hd args > 1 && (hd args)[0] == '-') {
		case hd args {
		"-m" =>
			args = tl args;
			mnt = hd args;
		"-n" =>
			args = tl args;
			reps = int hd args;
		"-p" =>
			# -p 'tool args': make that call once and print what it gave
			args = tl args;
			(tool, a) := splitfirst(hd args);
			sys->print("=== %s %s\n%s\n", tool, a, run(tool, a));
		"-x" =>
			# -x 'tool args': time that call alone, reps times
			args = tl args;
			(tool, a) := splitfirst(hd args);
			for(i := 0; i < reps; i++)
				call(tool, "-", a, a);
		* =>
			sys->fprint(sys->fildes(2), "usage: charon_toolbench [-m mnt] [-n reps] url ...\n");
			raise "fail:usage";
		}
		args = tl args;
	}
	havecharon := sys->stat(mnt + "/charon/run").t0 >= 0;
	havefetch := sys->stat(mnt + "/webfetch/run").t0 >= 0;
	for(; args != nil; args = tl args) {
		url := hd args;
		for(i := 0; i < reps; i++) {
			if(havecharon) {
				call("charon", url, "navigate", "navigate " + url);
				call("charon", url, "read", "read");
			}
			if(havefetch)
				call("webfetch", url, "fetch", url);
		}
	}
}

call(tool, url, step, a: string)
{
	t0 := sys->millisec();
	r := run(tool, a);
	ms := sys->millisec() - t0;
	first := r;
	for(i := 0; i < len first; i++)
		if(first[i] == '\n' || first[i] == '\t') {
			first = first[0:i];
			break;
		}
	if(len first > 60)
		first = first[0:60];
	sys->print("%s\t%s\t%s\t%d\t%d\t%s\n", tool, url, step, ms, len array of byte r, first);
}

splitfirst(s: string): (string, string)
{
	for(i := 0; i < len s; i++)
		if(s[i] == ' ')
			return (s[0:i], s[i+1:]);
	return (s, "");
}

run(tool, a: string): string
{
	fd := sys->open(mnt + "/" + tool + "/run", Sys->ORDWR);
	if(fd == nil)
		return sys->sprint("error: open: %r");
	b := array of byte a;
	if(sys->write(fd, b, len b) != len b)
		return sys->sprint("error: write: %r");
	sys->seek(fd, big 0, Sys->SEEKSTART);
	r := "";
	buf := array[Sys->ATOMICIO] of byte;
	while((n := sys->read(fd, buf, len buf)) > 0)
		r += string buf[0:n];
	return r;
}
