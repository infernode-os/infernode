implement Mickeytap;

#
# mickeytap [tap|hold] -- press the microphone key (mickey(2)) as a
# machine too busy to see the release in time would: the release, 120 ms
# (tap) or 900 ms (hold) after the press by the events' own times, is
# dealt with 900 ms after it.  Prints speech(4)'s talk a little later:
# a tap leaves it on (it hears until the talker's pause), a hold let go
# has ended it.  For tests/host/speech_test.sh (tests/speech/tap.sh).
#

include "sys.m";
	sys: Sys;
include "draw.m";
include "mickey.m";
	mickey: Mickey;

Mickeytap: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	mickey = load Mickey Mickey->PATH;
	if(mickey == nil){
		sys->print("cannot load %s: %r\n", Mickey->PATH);
		return;
	}
	down := 120;
	if(len args > 1 && hd tl args == "hold")
		down = 900;
	mickey->init("/mnt/speech", nil);
	t := sys->millisec();
	mickey->down(1, nil, t);
	sys->sleep(900);
	mickey->up(t + down);
	sys->sleep(900);
	fd := sys->open("/mnt/speech/ctl", Sys->OREAD);
	b := array[2048] of byte;
	n := sys->read(fd, b, len b);
	s := "";
	if(n > 0)
		s = string b[0:n];
	for(i := 0; i + 5 <= len s; i++)
		if((i == 0 || s[i-1] == '\n') && s[i:i+5] == "talk "){
			for(j := i; j < len s && s[j] != '\n'; j++)
				;
			sys->print("%s\n", s[i:j]);
		}
	mickey->down(0, nil, 0);	# and off, whatever it was
	sys->sleep(300);
}
