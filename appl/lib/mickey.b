implement Mickey;

#
# The microphone key: see mickey.m.  It uses speech(4)'s talk (start,
# then stop for a hold or pause for a tap), listen (the utterance's
# final) and chime.
#

include "sys.m";
	sys: Sys;
include "mickey.m";

Holdms: con 350;	# held this long, a press is push-to-talk; shorter, a tap
Finalms: con 120000;	# how long the engine may take

speechdir: string;
notify: chan of int;
hold := 0;		# the press is still down
press := 0;		# when it went down
open := 0;		# talk has been started by this key
starting := 0;		# a press is being begun
want: string;		# what the press's end asks of talk, once it is on
nwaiting := 0;		# utterances whose words are awaited

init(dir: string, c: chan of int)
{
	sys = load Sys Sys->PATH;
	speechdir = dir;
	notify = c;
}

state(): int
{
	if(open || starting)
		return Open;
	if(nwaiting > 0)
		return Waiting;
	return Idle;
}

tell()
{
	if(notify != nil)
		alt { notify <-= 1 => ; * => ; }
}

lastwhy: string;

why(): string
{
	return lastwhy;
}

down(held: int, sendpath: string, ms: int)
{
	if(sys == nil)
		return;
	lastwhy = nil;
	if(open || starting) {
		# on already: this press ends it
		hold = 0;
		end("stop");
		return;
	}
	t := talkstate();
	if(t == nil)
		return;	# no speech here
	if(prefix("on", t)) {
		# on, by another key: ended all the same
		write("talk", "stop");
		write("chime", "stop");
		return;
	}
	hold = held;
	press = ms;
	if(press == 0)
		press = sys->millisec();
	want = nil;
	if(!held)
		want = "pause";
	starting = 1;
	tell();
	spawn start(contains(t, "asked"), sendpath);
}

up(ms: int)
{
	if(!hold)
		return;
	hold = 0;
	# How long the key was down, by the events' own times.  By the time
	# the release was dealt with, a phone that was busy (a model loading,
	# the agent at work) made every tap a hold let go: the microphone
	# opened and shut, and the question was said to nothing (iPhone,
	# 2026-12-14).
	if(ms == 0)
		ms = sys->millisec();
	if(ms - press >= Holdms)
		end("stop");
	else
		end("pause");
}

end(what: string)
{
	if(!open) {
		want = what;	# start does it, once talk is on
		return;
	}
	write("talk", what);
	if(what == "stop")
		write("chime", "stop");
}

start(asked: int, sendpath: string)
{
	write("chime", "start");
	sys->sleep(250);	# the chime played before the microphone opens (at 200 a phone heard its tail)
	recs: chan of string;
	rpid := -1;
	if(!asked) {
		# listen's records come to a reader from its first read on:
		# it reads before talk is turned on
		recs = chan[16] of string;
		ready := chan of int;
		spawn reader(recs, ready);
		rpid = <-ready;
	}
	if(!asked && rpid < 0 || write("talk", "start") < 0) {
		lastwhy = sys->sprint("%r");
		if(lastwhy == nil || rpid < 0 && !asked)
			lastwhy = "speech is not answering";
		# short enough for a phone's input row
		if(contains(lastwhy, "no recognition model"))
			lastwhy = "No model: Settings, Speech";
		else {
			if(prefix("speech: ", lastwhy))
				lastwhy = lastwhy[len "speech: ":];
			if(prefix("engine: ", lastwhy))
				lastwhy = lastwhy[len "engine: ":];
		}
		kill(rpid);
		want = nil;
		hold = 0;
		starting = 0;
		write("chime", "error");
		tell();
		return;
	}
	open = 1;
	starting = 0;
	if(want != nil) {
		w := want;
		want = nil;
		end(w);
	}
	if(asked) {
		# the answer is the agent's (ask): nothing to send
		fd := sys->open(speechdir + "/talk", Sys->OREAD);
		b := array[64] of byte;
		while(fd != nil && (n := sys->read(fd, b, len b)) > 0 && prefix("on", string b[0:n]))
			;
		open = 0;
		tell();
		return;
	}
	# The words are this utterance's only once its talk is off: a final
	# before that is an earlier utterance's.  Once talk is off the key
	# is free again: what is said next need not wait for these words.
	offc := chan[1] of int;
	spawn offwatch(offc);
	tick := chan[1] of int;
	off := 0;
	words := "";
	done := 0;
	while(!done) alt {
	<-offc =>
		if(!off) {
			off = 1;
			open = 0;
			hold = 0;
			nwaiting++;
			spawn timer(tick, Finalms);
			tell();
		}
	r := <-recs =>
		if(r == nil) {
			write("chime", "error");
			done = 1;
			continue;
		}
		if(!prefix("final ", r) && !prefix("error ", r))
			continue;
		if(!off) {
			# before talk was seen to go off: an earlier utterance's
			# if talk is still on; ours, come sooner than the news
			# that talk is off (a quick engine), if it is not
			if(prefix("on", talkstate()))
				continue;
			off = 1;
			open = 0;
			hold = 0;
			nwaiting++;
		}
		if(prefix("error ", r)) {
			write("chime", "error");
			done = 1;
		} else if(prefix("final ", r)) {
			words = said(finalwords(r));
			done = 1;
		}
	<-tick =>
		done = 1;
	}
	kill(rpid);
	if(off)
		nwaiting--;
	else {
		open = 0;
		hold = 0;
	}
	tell();
	if(words != "" && sendpath != nil) {
		fd := sys->open(sendpath, Sys->OWRITE);
		b := array of byte words;
		if(fd == nil || sys->write(fd, b, len b) != len b)
			write("chime", "error");
	}
}

# talk gone off (the key, or the pause)
offwatch(offc: chan of int)
{
	fd := sys->open(speechdir + "/talk", Sys->OREAD);
	b := array[64] of byte;
	seen := 0;
	while(fd != nil && (n := sys->read(fd, b, len b)) > 0) {
		if(prefix("on", string b[0:n]))
			seen = 1;
		else if(seen)
			break;
	}
	offc <-= 1;
}

reader(recs: chan of string, ready: chan of int)
{
	fd := sys->open(speechdir + "/listen", Sys->OREAD);
	if(fd == nil) {
		ready <-= -1;
		return;
	}
	ready <-= sys->pctl(0, nil);
	b := array[8192] of byte;
	part := "";
	while((n := sys->read(fd, b, len b)) > 0) {
		part += string b[0:n];
		for(;;) {
			i := 0;
			while(i < len part && part[i] != '\n')
				i++;
			if(i == len part)
				break;
			recs <-= part[0:i];
			part = part[i+1:];
		}
	}
	recs <-= nil;
}

talkstate(): string
{
	fd := sys->open(speechdir + "/talk", Sys->OREAD);
	if(fd == nil)
		return nil;
	b := array[64] of byte;
	n := sys->read(fd, b, len b);
	if(n <= 0)
		return nil;
	return string b[0:n];
}

# final confidence=N words: the words
finalwords(r: string): string
{
	(nil, f) := sys->tokenize(r, " \n");
	w := "";
	for(f = tl f; f != nil; f = tl f) {
		if(w == "" && prefix("confidence=", hd f))
			continue;
		if(w != "")
			w += " ";
		w += hd f;
	}
	return w;
}

write(f, s: string): int
{
	fd := sys->open(speechdir + "/" + f, Sys->OWRITE);
	if(fd == nil)
		return -1;
	return sys->fprint(fd, "%s", s);
}

timer(c: chan of int, ms: int)
{
	sys->sleep(ms);
	alt { c <-= 1 => ; * => ; }
}

kill(pid: int)
{
	if(pid < 0)
		return;
	fd := sys->open("/prog/" + string pid + "/ctl", Sys->OWRITE);
	if(fd != nil)
		sys->fprint(fd, "kill");
}

prefix(p, s: string): int
{
	return len s >= len p && s[0:len p] == p;
}

contains(s, t: string): int
{
	for(i := 0; i + len t <= len s; i++)
		if(s[i:i + len t] == t)
			return 1;
	return 0;
}

# what the engine heard, without what it makes of no speech at all:
# "[BLANK_AUDIO]", "(silence)", "..." are not words anyone said
said(w: string): string
{
	out := "";
	depth := 0;
	any := 0;
	for(i := 0; i < len w; i++) {
		c := w[i];
		if(c == '[' || c == '(') {
			depth++;
			continue;
		}
		if(c == ']' || c == ')') {
			if(depth > 0)
				depth--;
			continue;
		}
		if(depth > 0)
			continue;
		if(c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' || c >= 16r80)
			any = 1;
		out[len out] = c;
	}
	if(!any)
		return "";
	while(len out > 0 && out[0] == ' ')
		out = out[1:];
	while(len out > 0 && out[len out - 1] == ' ')
		out = out[0:len out - 1];
	return out;
}
