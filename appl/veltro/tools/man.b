implement ToolMan;

#
# man - Veltro tool for controlling the wm/man page viewer
#
# Provides AI control over the manual page viewer through its served
# files (#sman/fs, mounted at /mnt/man by tools9p for this tool alone).
# The viewer must be running (launch man).  A command is done when it
# returns; one the viewer refuses is an error.
#
# Commands:
#   open [section] title       Open a man page by title
#   open /path/to/file         Open a man page by file path
#   view                       Read visible content
#   state                      Read viewer state
#   scroll up|down|top|bottom  Scroll the view
#   scroll <n>                 Scroll to line number
#   find <text>                Search for text
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "../tool.m";

ToolMan: module {
	init: fn(): string;
	name: fn(): string;
	doc:  fn(): string;
	exec: fn(args: string): string;
	schema: fn(): string;
};

MAN_ROOT: con "/mnt/man";

init(): string
{
	sys = load Sys Sys->PATH;
	if(sys == nil)
		return "cannot load Sys";
	return nil;
}

name(): string
{
	return "man";
}

doc(): string
{
	return "Man - AI control for the manual page viewer\n\n" +
		"Commands:\n" +
		"  open [section] title       Open a man page (e.g. open 1 ls)\n" +
		"  open /man/1/ls             Open a man page by path\n" +
		"  view                       Read visible page content\n" +
		"  state                      Read viewer state\n" +
		"  scroll up|down|top|bottom  Scroll the view\n" +
		"  scroll <n>                 Scroll to line number\n" +
		"  find <text>                Search for text in the page\n\n" +
		"The man viewer must be running. Use 'launch man' to start it.\n\n" +
		"Examples:\n" +
		"  man open ls                Open the ls(1) man page\n" +
		"  man open 2 sys             Open sys in section 2\n" +
		"  man view                   See what's on screen\n" +
		"  man scroll down            Scroll down one page\n" +
		"  man find SYNOPSIS          Jump to SYNOPSIS section\n";
}

schema(): string
{
	return "{" +
		"\"name\":\"man\"," +
		"\"description\":\"Control the manual page viewer (launch with 'launch man' first).\"," +
		"\"parameters\":{" +
			"\"type\":\"object\"," +
			"\"properties\":{" +
				"\"command\":{\"type\":\"string\",\"description\":\"One of: open, view, state, scroll, find.\"}," +
				"\"args\":{\"type\":\"string\",\"description\":\"For open: [section] title or a full /man/<sect>/<title> path. For scroll: up|down|top|bottom or a line number. For find: search text. Omit for view/state.\"}" +
			"}," +
			"\"required\":[\"command\"]" +
		"}" +
	"}";
}

exec(args: string): string
{
	if(sys == nil)
		init();

	args = strip(args);
	if(args == "")
		return "error: no command. Use: open, view, state, scroll, find";

	(cmd, rest) := splitfirst(args);

	case cmd {
	"state" =>
		return readfile(MAN_ROOT + "/state");
	"view" =>
		return readfile(MAN_ROOT + "/view");
	"open" =>
		if(rest == "")
			return "error: open requires a title or path";
		if(!safecontroltext(rest))
			return "error: open argument contains control delimiter";
		if(rest[0] == '/') {
			err := validmanpath(rest);
			if(err != nil)
				return "error: " + err;
		}
		return sendctl("open " + rest);
	"scroll" =>
		if(rest == "")
			return "error: scroll requires direction (up, down, top, bottom) or line number";
		if(!safecontroltext(rest))
			return "error: scroll argument contains control delimiter";
		return sendctl("scroll " + rest);
	"find" =>
		if(rest == "")
			return "error: find requires search text";
		if(!safecontroltext(rest))
			return "error: find argument contains control delimiter";
		return sendctl("find " + rest);
	* =>
		return sys->sprint("error: unknown command '%s'. Use: open, view, state, scroll, find", cmd);
	}
}

sendctl(cmd: string): string
{
	if(cmd == "")
		return "error: empty command";
	if(!safecontroltext(cmd))
		return "error: command contains control delimiter";
	err := writefile(MAN_ROOT + "/ctl", cmd);
	if(err != nil)
		return err;
	return "ok";
}

safecontroltext(s: string): int
{
	for(i := 0; i < len s; i++)
		if(s[i] == '\n' || s[i] == '\r' || s[i] == '\t')
			return 0;
	return 1;
}

validmanpath(path: string): string
{
	if(len path <= 5 || path[0:5] != "/man/")
		return "absolute man opens are restricted to /man";
	for(i := 0; i < len path; i++)
		if(path[i] == ' ' || path[i] == '\n' || path[i] == '\r' || path[i] == '\t')
			return "man path contains control delimiter";
	start := 1;
	for(i = 1; i <= len path; i++) {
		if(i == len path || path[i] == '/') {
			comp := path[start:i];
			if(comp == "")
				return "man path contains empty component";
			if(comp == "." || comp == "..")
				return "man path contains dot component";
			start = i + 1;
		}
	}
	(ok, d) := sys->stat(path);
	if(ok < 0)
		return "man path is outside the agent namespace: " + path;
	if(d.mode & Sys->DMDIR)
		return "cannot open directory: " + path;
	return nil;
}

# --- I/O helpers ---

readfile(path: string): string
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return notrunning(path);

	result := "";
	buf := array[8192] of byte;
	part := 0;	# bytes of a character that a read's end cut
	for(;;) {
		n := sys->read(fd, buf[part:], len buf - part);
		if(n <= 0)
			break;
		whole := sys->utfbytes(buf, part + n);
		result += string buf[0:whole];
		buf[0:] = buf[whole:part + n];
		part += n - whole;
	}
	fd = nil;
	return result;
}

writefile(path, data: string): string
{
	fd := sys->open(path, Sys->OWRITE);
	if(fd == nil)
		return notrunning(path);

	b := array of byte data;
	n := sys->write(fd, b, len b);
	fd = nil;

	if(n != len b)
		return sys->sprint("error: %r");

	return nil;
}

# The viewer's files are there only while it runs.
notrunning(path: string): string
{
	(ok, nil) := sys->stat(MAN_ROOT + "/ctl");
	if(ok < 0)
		return "error: wm/man is not running (start it with 'launch man')";
	return sys->sprint("error: cannot open %s: %r", path);
}

# --- String helpers ---

strip(s: string): string
{
	i := 0;
	while(i < len s && (s[i] == ' ' || s[i] == '\t' || s[i] == '\n'))
		i++;
	j := len s;
	while(j > i && (s[j-1] == ' ' || s[j-1] == '\t' || s[j-1] == '\n'))
		j--;
	if(i >= j)
		return "";
	return s[i:j];
}

splitfirst(s: string): (string, string)
{
	s = strip(s);
	for(i := 0; i < len s; i++) {
		if(s[i] == ' ' || s[i] == '\t')
			return (s[0:i], strip(s[i:]));
	}
	return (s, "");
}
