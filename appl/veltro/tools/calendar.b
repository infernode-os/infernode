implement ToolCalendar;

#
# calendar - read the user's schedule for Veltro agents
#
# Thin client over the calendar9p read surface (/mnt/cal). It holds no
# calendar data or parsing logic itself; calendar9p owns the store and
# recurrence expansion. The namespace grant derived for this tool
# exposes ONLY the read-only query files (today, upcoming) — account
# management, event creation and the reminder stream stay with the
# trusted controller.
#
# Usage:
#   Calendar today          # today's events, sorted
#   Calendar upcoming       # the next 7 days, sorted
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "../tool.m";

ToolCalendar: module {
	init: fn(): string;
	name: fn(): string;
	doc:  fn(): string;
	exec: fn(args: string): string;
	schema: fn(): string;
};

init(): string
{
	sys = load Sys Sys->PATH;
	if(sys == nil)
		return "cannot load Sys";
	return nil;
}

name(): string
{
	return "calendar";
}

doc(): string
{
	return "Calendar - Read the user's schedule\n\n" +
		"Usage:\n" +
		"  Calendar today          # today's events\n" +
		"  Calendar upcoming       # the next 7 days\n\n" +
		"Events show as: HH:MM-HH:MM  summary [@ location]  [account/calendar]\n" +
		"All times are local. Recurring events are already expanded.\n\n" +
		"Examples:\n" +
		"  Calendar today\n" +
		"  Calendar upcoming\n";
}

schema(): string
{
	return "{" +
		"\"name\":\"calendar\"," +
		"\"description\":\"Read the user's schedule. 'today' lists today's events; 'upcoming' lists the next 7 days. Times are local; recurring events are expanded.\"," +
		"\"parameters\":{" +
			"\"type\":\"object\"," +
			"\"properties\":{" +
				"\"range\":{\"type\":\"string\",\"description\":\"'today' or 'upcoming'.\"}" +
			"}," +
			"\"required\":[\"range\"]" +
		"}" +
	"}";
}

exec(args: string): string
{
	if(sys == nil)
		init();

	(n, argv) := sys->tokenize(args, " \t\n");
	range := "today";
	if(n >= 1)
		range = hd argv;

	case range {
	"today" =>
		return readfile("/mnt/cal/today");
	"upcoming" or "week" =>
		return readfile("/mnt/cal/upcoming");
	* =>
		return "error: usage: Calendar today|upcoming";
	}
}

readfile(path: string): string
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return sys->sprint("error: cannot open %s: %r (is calendar9p running with an account connected?)", path);
	s := "";
	buf := array[8192] of byte;
	for(;;) {
		r := sys->read(fd, buf, len buf);
		if(r <= 0)
			break;
		s += string buf[0:r];
	}
	if(s == "")
		return "(calendar empty)";
	return s;
}
