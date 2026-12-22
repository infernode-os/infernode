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

include "dialspeech.m";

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
CONTACTS: con "/phone/contacts";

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
		"  call status    whether a call is ringing or active, and who is calling\n\n" +
		"Only when the user asks for it.  To place a call, use dial.\n\n" +
		"Requires /phone.";
}

schema(): string
{
	return "{\"name\":\"call\"," +
		"\"description\":\"Answer or end the phone call in hand, or say whether there is one and who is calling. " +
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
	(n, l) := sys->tokenize(s, "\t\n");
	r := "a call is " + hd l;
	if(n < 2 || hd tl l == "-")
		return r + "; who it is with is not known (the user can let InferNode know who is calling: Settings, Messaging, Calls)";
	number := hd tl l;
	if(number == "withheld")
		return r + ", from a caller who withholds their number";
	who := "";
	ds := load Dialspeech Dialspeech->PATH;
	if(ds != nil) {
		ds->init();
		(book, nil) := readall(CONTACTS);
		who = ds->whose(book, number);
	}
	if(who == "")
		return r + ", from " + number + ", which is not in the contacts read";
	return r + ", from " + who + " (" + number + ")";
}

readall(f: string): (string, string)
{
	fd := sys->open(f, Sys->OREAD);
	if(fd == nil)
		return (nil, sys->sprint("%s: %r", f));
	# made a string only when whole: a read can end inside a letter
	b := array[8192] of byte;
	n := 0;
	while((r := sys->read(fd, b[n:], len b - n)) > 0) {
		n += r;
		if(n == len b) {
			nb := array[2 * n] of byte;
			nb[0:] = b;
			b = nb;
		}
	}
	if(r < 0)
		return (nil, sys->sprint("%s: %r", f));
	return (string b[0:n], nil);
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
