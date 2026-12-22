implement ToolAlarm;

#
# alarm - timers and one-off alarms, alarmfs(4)'s files at /mnt/alarm.
# A client of them and nothing more; what sounds them is
# /lib/sh/alarmring.
#
# Usage:
#   alarm set <when> [words]
#   alarm list
#   alarm cancel <id>|all
#   alarm stop

include "sys.m";
	sys: Sys;

include "draw.m";

include "daytime.m";
	daytime: Daytime;

include "../tool.m";

ToolAlarm: module {
	init:	fn(): string;
	name:	fn(): string;
	doc:	fn(): string;
	exec:	fn(args: string): string;
	schema:	fn(): string;
};

ALARM: con "/mnt/alarm/";

init(): string
{
	sys = load Sys Sys->PATH;
	if(sys == nil)
		return "cannot load Sys";
	daytime = load Daytime Daytime->PATH;
	if(daytime == nil)
		return "cannot load Daytime";
	return nil;
}

name(): string
{
	return "alarm";
}

doc(): string
{
	return "Alarm - timers, alarms and reminders that sound once, on this machine.\n\n" +
		"Usage:\n" +
		"  alarm set <when> [words]    when: +10m, +1h30m, +45s; 17:00 (the next); 2026-12-23T09:00\n" +
		"  alarm list                  those set, and those sounding\n" +
		"  alarm cancel <id>|all\n" +
		"  alarm stop                  silence what is sounding\n\n" +
		"The words are said aloud when it is due: 'Your tea is ready.'\n\n" +
		"Requires /mnt/alarm (alarmfs(4)).";
}

schema(): string
{
	return "{\"name\":\"alarm\"," +
		"\"description\":\"Timers, alarms and reminders that sound once on this machine: 'set a " +
			"timer for ten minutes', 'wake me at seven', 'remind me at five to call the bank', 'how " +
			"long is left', 'stop the alarm'. Not the calendar.\"," +
		"\"parameters\":{\"type\":\"object\",\"properties\":{" +
			"\"command\":{\"type\":\"string\",\"description\":\"set, list, cancel, or stop (silence what is sounding)\"}," +
			"\"when\":{\"type\":\"string\",\"description\":\"for set: +10m, +1h30m or +45s from now; " +
				"17:00, the next there is; or 2026-12-23T09:00. Local time. For cancel: the alarm's number, or all\"}," +
			"\"words\":{\"type\":\"string\",\"description\":\"for set: what is said aloud when it is due, " +
				"as said to the user: Time to call the bank.\"}" +
		"},\"required\":[\"command\"]}}";
}

exec(args: string): string
{
	if(sys == nil && (ie := init()) != nil)
		return "error: " + ie;
	(cmd, rest) := word(args);
	case cmd {
	"set" =>
		if(rest == "")
			return "error: usage: alarm set <when> [words]";
		fd := sys->open(ALARM + "new", Sys->ORDWR);
		if(fd == nil)
			return sys->sprint("error: %snew: %r", ALARM);
		b := array of byte rest;
		if(sys->write(fd, b, len b) != len b)
			return sys->sprint("error: %r");
		sys->seek(fd, big 0, Sys->SEEKSTART);
		buf := array[2048] of byte;
		n := sys->read(fd, buf, len buf);
		if(n <= 0)
			return sys->sprint("error: %snew: %r", ALARM);
		return "set: " + told(string buf[0:n]);
	"" or "list" =>
		(s, e) := readall(ALARM + "list");
		if(e != nil)
			return "error: " + e;
		if(s == "")
			return "none set";
		r := "";
		(nil, l) := sys->tokenize(s, "\n");
		for(; l != nil; l = tl l)
			r += told(hd l);
		return r;
	"cancel" =>
		if(rest == "")
			return "error: usage: alarm cancel <id>|all";
		if((ce := tell(ALARM + "ctl", "cancel " + rest)) != nil)
			return ce;
		return "cancelled";
	"stop" =>
		if((de := tell(ALARM + "ctl", "done")) != nil)
			return de;
		return "stopped";
	}
	return "error: unknown command " + cmd + " (set, list, cancel, stop)";
}

# "3 1766412000 595 set tea" as "3: Tuesday 17:00:00, 9 min 55 s left: tea"
told(s: string): string
{
	id, due, left, state: string;
	while(len s > 0 && s[len s - 1] == '\n')
		s = s[0:len s - 1];
	(id, s) = word(s);
	(due, s) = word(s);
	(left, s) = word(s);
	(state, s) = word(s);
	tm := daytime->local(int due);
	days := array[] of {"Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"};
	months := array[] of {"January", "February", "March", "April", "May", "June", "July",
		"August", "September", "October", "November", "December"};
	r := sys->sprint("%s: %s %d %s %.2d:%.2d:%.2d, ", id, days[tm.wday], tm.mday, months[tm.mon], tm.hour, tm.min, tm.sec);
	n := int left;
	if(state == "due")
		r += "sounding or not yet stopped";
	else
		r += span(n) + " left";
	if(s != "")
		r += ": " + s;
	return r + "\n";
}

span(n: int): string
{
	if(n < 0)
		n = 0;
	if(n >= 3600)
		return sys->sprint("%d h %d min", n/3600, n%3600/60);
	if(n >= 60)
		return sys->sprint("%d min %d s", n/60, n%60);
	return sys->sprint("%d s", n);
}

word(s: string): (string, string)
{
	i := 0;
	while(i < len s && (s[i] == ' ' || s[i] == '\t' || s[i] == '\n'))
		i++;
	j := i;
	while(j < len s && s[j] != ' ' && s[j] != '\t' && s[j] != '\n')
		j++;
	k := j;
	while(k < len s && (s[k] == ' ' || s[k] == '\t' || s[k] == '\n'))
		k++;
	return (s[i:j], s[k:]);
}

readall(f: string): (string, string)
{
	fd := sys->open(f, Sys->OREAD);
	if(fd == nil)
		return (nil, sys->sprint("%s: %r", f));
	s := "";
	buf := array[4096] of byte;
	while((n := sys->read(fd, buf, len buf)) > 0)
		s += string buf[0:n];
	if(n < 0)
		return (nil, sys->sprint("%s: %r", f));
	return (s, nil);
}

tell(f, s: string): string
{
	fd := sys->open(f, Sys->OWRITE);
	if(fd == nil)
		return sys->sprint("error: %s: %r", f);
	b := array of byte s;
	if(sys->write(fd, b, len b) != len b)
		return sys->sprint("error: %r");
	return nil;
}
