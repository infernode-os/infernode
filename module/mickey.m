#
# The microphone key, as every program that draws one gives it: speaking
# is not a mode.  Held, it hears while it is held and what was said is
# sent when it is let go; tapped, it hears until the speaker pauses and
# sends then; pressed while it is on, it ends there.  What is heard is
# written to a file (a conversation's input), or is an agent's answer
# if one had asked (speech(4)'s ask).
#
Mickey: module
{
	PATH:	con "/dis/lib/mickey.dis";

	Idle, Open, Waiting: con iota;	# Waiting: what was said is with the engine

	# speechdir: speech(4)'s directory; notify, if not nil, is sent to
	# (never blocking) when state changes
	init:	fn(speechdir: string, notify: chan of int);
	# the key went down: held, by something that will call up (a
	# button, a finger); not held, a key with no release: a tap
	# ms is when it happened (the pointer event's msec, sys->millisec's
	# clock), 0 for now: a tap is told from a hold by how long the key
	# was down, not by when a busy machine came to hear of its release
	down:	fn(held: int, sendpath: string, ms: int);
	up:	fn(ms: int);
	state:	fn(): int;
	# why the key last could not open the microphone, for showing;
	# nil when it could, and from the next press
	why:	fn(): string;
};
