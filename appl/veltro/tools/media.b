implement ToolMedia;

#
# media - the machine's volume and its media keys, media(3)'s files at
# /mnt/media.  A client of them and nothing more: each command is a read
# or a write anyone could make from a shell.
#
# Usage:
#   media [volume [stream]]
#   media volume <stream> <0-100|+n|-n|mute|unmute>
#   media play|pause|next|previous|stop
#   media playing
#

include "sys.m";
	sys: Sys;

include "draw.m";

include "../tool.m";

ToolMedia: module {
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

MEDIA: con "/mnt/media/";

name(): string
{
	return "media";
}

doc(): string
{
	return "Media - the phone's volume, and play, pause or skip what it plays.\n\n" +
		"Usage:\n" +
		"  media volume                      every stream's level, 0 to 100\n" +
		"  media volume <stream> <change>    a level (40), a change (+15, -15), mute or unmute\n" +
		"  media play|pause|next|previous|stop\n" +
		"  media playing                     whether anything plays\n\n" +
		"Streams: media (music, video, and your own voice), ring, call, alarm, notification.\n\n" +
		"Requires /mnt/media (media(3)).";
}

schema(): string
{
	return "{\"name\":\"media\"," +
		"\"description\":\"The phone's volume, and its player. command volume alone gives every " +
			"stream's level; with stream and change it changes one ('turn it down' is stream media, " +
			"change -15). play, pause, next, previous and stop go to whatever plays music or video " +
			"on the phone. Answers with the levels as they are after a change.\"," +
		"\"parameters\":{\"type\":\"object\",\"properties\":{" +
			"\"command\":{\"type\":\"string\",\"description\":\"volume, play, pause, next, previous, stop or playing\"}," +
			"\"stream\":{\"type\":\"string\",\"description\":\"for volume: media, ring, call, alarm or notification\"}," +
			"\"change\":{\"type\":\"string\",\"description\":\"for volume: 0 to 100, +n, -n, mute or unmute\"}" +
		"},\"required\":[\"command\"]}}";
}

exec(args: string): string
{
	if(sys == nil)
		init();
	(n, l) := sys->tokenize(args, " \t\r\n");
	if(n == 0)
		return volumes();
	cmd := hd l;
	l = tl l;
	case cmd {
	"volume" =>
		if(n == 1)
			return volumes();
		if(n != 3)
			return "error: usage: media volume <stream> <0-100|+n|-n|mute|unmute>";
		if((e := tell(MEDIA + "volume", hd l + " " + hd tl l)) != nil)
			return e;
		return volumes();
	"play" or "pause" or "next" or "previous" or "stop" =>
		if(n != 1)
			return "error: usage: media " + cmd;
		if((e := tell(MEDIA + "ctl", cmd)) != nil)
			return e;
		# the player is another program: what came of it is seen a
		# little later
		sys->sleep(700);
		(s, nil) := readall(MEDIA + "playing");
		return cmd + " sent; now " + s;
	"playing" =>
		(s, e) := readall(MEDIA + "playing");
		if(e != nil)
			return "error: " + e;
		return s;
	}
	return "error: unknown command " + cmd + " (volume, play, pause, next, previous, stop, playing)";
}

volumes(): string
{
	(s, e) := readall(MEDIA + "volume");
	if(e != nil)
		return "error: " + e;
	return s;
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
