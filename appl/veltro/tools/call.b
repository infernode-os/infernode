implement ToolCall;

#
# call - the call in hand: answer it, end it, or whether there is one,
# by phone(3)'s files, /phone/phone and /phone/calls.  It places none:
# that is dial, which the user must allow.
#
# Usage:
#   call answer|hangup|status
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "../tool.m";

ToolCall: module {
	init:	fn(): string;
	name:	fn(): string;
	doc:	fn(): string;
	exec:	fn(args: string): string;
	schema:	fn(): string;
};

init(): string
{
	sys = load Sys Sys->PATH;
	if(sys == nil)
		return "cannot load Sys";
	return nil;
}

PHONE: con "/phone/phone";
CALLS: con "/phone/calls";

name(): string
{
	return "call";
}

doc(): string
{
	return "Call - answer or end the phone call in hand.\n\n" +
		"Usage:\n" +
		"  call answer    answer the call that is ringing\n" +
		"  call hangup    end the call, or turn away one that is ringing\n" +
		"  call status    whether a call is ringing or active\n\n" +
		"Only when the user asks for it.  To place a call, use dial.\n\n" +
		"Requires /phone.";
}

schema(): string
{
	return "{\"name\":\"call\"," +
		"\"description\":\"Answer or end the phone call in hand, or say whether there is one. " +
			"Only when the user asks. Placing a call is the dial tool's.\"," +
		"\"parameters\":{\"type\":\"object\",\"properties\":{" +
			"\"command\":{\"type\":\"string\",\"description\":\"answer, hangup or status\"}" +
		"},\"required\":[\"command\"]}}";
}

exec(args: string): string
{
	if(sys == nil)
		init();
	(n, l) := sys->tokenize(args, " \t\r\n");
	if(n != 1)
		return "error: usage: call answer|hangup|status";
	case hd l {
	"answer" or "hangup" =>
		if((e := tell(PHONE, hd l)) != nil)
			return e;
		sys->sleep(700);
		return hd l + " done; now " + status();
	"status" =>
		return status();
	}
	return "error: usage: call answer|hangup|status";
}

status(): string
{
	(s, e) := readall(CALLS);
	if(e != nil)
		return "error: " + e;
	if(s == "")
		return "no call";
	(nil, l) := sys->tokenize(s, "\t\n");
	return "a call is " + hd l;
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
