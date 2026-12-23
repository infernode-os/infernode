implement ToolCalendar;

#
# calendar - read the user's schedule for Veltro agents
#
# Thin client over calendar9p (/mnt/cal). It holds no calendar data
# or parsing logic itself; calendar9p owns the store and recurrence
# expansion. The namespace grant derived for this tool exposes ONLY
# the read-only query files (today, upcoming) and draft, where an
# event is proposed. A proposal is added to a calendar only when the
# user approves it (/mnt/cal/approve, never granted); account
# management, event creation and the reminder stream stay with the
# trusted controller.
#
# Usage:
#   Calendar today          # today's events, sorted
#   Calendar upcoming       # the next 7 days, sorted
#   Calendar propose <account> <cal> <start> <end> <summary...>
#       [location <text>]   # optional lines after the first
#       [note <text>]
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
	return "Calendar - Read the user's schedule and propose events\n\n" +
		"Usage:\n" +
		"  Calendar today          # today's events\n" +
		"  Calendar upcoming       # the next 7 days\n" +
		"  Calendar propose <account> <cal> <start> <end> <summary...>\n" +
		"      then, on lines of their own, optionally:\n" +
		"      location <text>\n" +
		"      note <text>\n\n" +
		"Events show as: HH:MM-HH:MM  summary [@ location]  [account/calendar]\n" +
		"All times are local. Recurring events are already expanded.\n\n" +
		"propose asks the user to add an event; nothing is added until they\n" +
		"approve it. <account> and <cal> are as shown in brackets in the\n" +
		"listings. Times are iCalendar times: 20261210T140000 (local),\n" +
		"20261210T140000Z (UTC) or 20261210 (all day; the end the day after).\n\n" +
		"Examples:\n" +
		"  Calendar today\n" +
		"  Calendar upcoming\n" +
		"  Calendar propose local personal 20261210T140000 20261210T150000 Coffee with Dana\n" +
		"  location Kopi Tiam, Bras Basah\n" +
		"  note Agreed in WhatsApp chat with Dana, 8 Dec\n";
}

schema(): string
{
	return "{" +
		"\"name\":\"calendar\"," +
		"\"description\":\"Read the user's schedule and propose events. 'today' lists today's events; 'upcoming' lists the next 7 days (times local, recurring events expanded, each with [account/calendar]). 'propose <account> <cal> <start> <end> <summary>' asks the user to add an event, optionally followed by lines 'location <text>' and 'note <text>'; it is added only when the user approves. Times: 20261210T140000 (local), 20261210T140000Z (UTC), 20261210 (all day).\"," +
		"\"parameters\":{" +
			"\"type\":\"object\"," +
			"\"properties\":{" +
				"\"command\":{\"type\":\"string\",\"description\":\"'today', 'upcoming', or 'propose local personal 20261210T140000 20261210T150000 Coffee with Dana' with optional further lines 'location ...' and 'note ...'.\"}" +
			"}," +
			"\"required\":[\"command\"]" +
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
	"propose" =>
		return propose(args);
	* =>
		return "error: usage: Calendar today|upcoming|propose ...";
	}
}

# Everything after the word propose, as calendar9p's draft takes it.
propose(args: string): string
{
	i := 0;
	while(i < len args && (args[i] == ' ' || args[i] == '\t' || args[i] == '\n'))
		i++;
	i += len "propose";
	while(i < len args && (args[i] == ' ' || args[i] == '\t'))
		i++;
	draft := args[i:];
	if(draft == "")
		return "error: usage: Calendar propose <account> <cal> <start> <end> <summary...>";
	fd := sys->open("/mnt/cal/draft", Sys->OWRITE);
	if(fd == nil)
		return sys->sprint("error: cannot propose: %r (is calendar9p running?)");
	b := array of byte draft;
	if(sys->write(fd, b, len b) != len b)
		return sys->sprint("error: %r");
	return "proposed: the user has been asked to add it; it is not on the calendar until they approve it";
}

readfile(path: string): string
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return sys->sprint("error: cannot open %s: %r (is calendar9p running with an account connected?)", path);
	s := "";
	buf := array[8192] of byte;
	part := 0;	# bytes of a character that a read's end cut
	for(;;) {
		r := sys->read(fd, buf[part:], len buf - part);
		if(r <= 0)
			break;
		whole := sys->utfbytes(buf, part + r);
		s += string buf[0:whole];
		buf[0:] = buf[whole:part + r];
		part += r - whole;
	}
	if(s == "")
		return "(calendar empty)";
	return s;
}
