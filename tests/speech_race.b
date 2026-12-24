implement SpeechRace;

#
# speech(3)'s tts file (#W/tts, emu/port/devspeech.c) read and written
# by several Progs through one open file, as any program holding it may
# (a descriptor is shared by a spawn).  With $INFERNODE_SPEECH_FAKE the
# sound is a tone, 100 ms for each byte written, every sample 8000 or
# -8000, so a byte that is not the tone's is not the file's sound.
#
#  - Follows: the fake itself: a write's sound read to its end on the
#    same file, a second write's from its start.
#  - ReadWrite: one Prog writes a long text and then none, again and
#    again, while four read.  A write freed the sound and put another
#    in its place with no lock a read took: a read that had found the
#    long sound's length copied from the freed block, or from that far
#    past the short one's: bytes of the emulator's heap given to the
#    program, or a fault.  Every byte read is the tone's, and the file
#    answers after.
#
# Not a _test: what it is for can end the emulator, so
# tests/host/speech_race_test.sh runs it in an emulator of its own.
#

include "sys.m";
	sys: Sys;
include "draw.m";
include "testing.m";
	testing: Testing;
	T: import testing;

SpeechRace: module
{
	init:	fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/speech_race.b";
TTS: con "#W/tts";
RACEMS: con 4000;
BYTE: con 3200;		# the fake's sound for a byte of text: 100 ms at 16 kHz, 16 bits

passed := 0;
failed := 0;
skipped := 0;

run(name: string, testfn: ref fn(t: ref T))
{
	t := testing->newTsrc(name, SRCFILE);
	{
		testfn(t);
	} exception e {
	"fail:fatal" =>
		;
	"fail:skip" =>
		;
	"*" =>
		t.error("exception: " + e);
	}
	if(testing->done(t))
		passed++;
	else if(t.skipped)
		skipped++;
	else
		failed++;
}

# how many of b's bytes are not the tone's (samples of 8000 or -8000)
nottone(b: array of byte, n: int): int
{
	bad := n & 1;
	for(i := 0; i + 1 < n; i += 2){
		v := int b[i] | (int b[i+1] << 8);
		if(v != 8000 && v != 65536 - 8000)
			bad++;
	}
	return bad;
}

readall(fd: ref Sys->FD): (int, int)
{
	b := array[8192] of byte;
	tot := 0;
	bad := 0;
	while((n := sys->read(fd, b, len b)) > 0){
		tot += n;
		bad += nottone(b, n);
	}
	return (tot, bad);
}

follows(t: ref T)
{
	fd := sys->open(TTS, Sys->ORDWR);
	if(fd == nil)
		t.fatal(sys->sprint("open %s: %r", TTS));
	a := array of byte "abc";
	t.asserteq(sys->write(fd, a, len a), len a, "three bytes written");
	(tot, bad) := readall(fd);
	t.asserteq(tot, 3 * BYTE, "three bytes' sound read to its end");
	t.asserteq(bad, 0, "all of it the tone");
	a = array of byte "defgh";
	t.asserteq(sys->write(fd, a, len a), len a, "five more written");
	(tot, bad) = readall(fd);
	t.asserteq(tot, 5 * BYTE, "the second write's sound, from its start");
	t.asserteq(bad, 0, "all of it the tone");
}

stop := 0;

reader(fd: ref Sys->FD, size: int, done: chan of (int, int, int))
{
	b := array[size] of byte;
	reads := 0;
	bad := 0;
	over := 0;
	while(!stop){
		n := sys->read(fd, b, len b);
		reads++;
		if(n > len b)
			over++;
		else if(n > 0)
			bad += nottone(b, n);
	}
	done <-= (reads, bad, over);
}

readwrite(t: ref T)
{
	fd := sys->open(TTS, Sys->ORDWR);
	if(fd == nil)
		t.fatal(sys->sprint("open %s: %r", TTS));
	long := array[200] of {* => byte 'a'};
	none := array[0] of byte;
	stop = 0;
	done := chan of (int, int, int);
	sizes := array[] of {256, 512, 2048, 16384};
	for(i := 0; i < len sizes; i++)
		spawn reader(fd, sizes[i], done);
	writes := 0;
	werr := "";
	for(t0 := sys->millisec(); sys->millisec() - t0 < RACEMS; writes += 2){
		if(sys->write(fd, long, len long) != len long)
			werr = sys->sprint("%r");
		if(sys->write(fd, none, 0) != 0)
			werr = sys->sprint("%r");
	}
	stop = 1;
	reads := 0;
	bad := 0;
	over := 0;
	for(i = 0; i < len sizes; i++){
		(r, b, o) := <-done;
		reads += r;
		bad += b;
		over += o;
	}
	t.log(sys->sprint("%d writes beside %d reads", writes, reads));
	t.assert(werr == nil, "every write taken: " + werr);
	t.assert(writes > 100 && reads > 1000, sys->sprint("writes and reads ran beside each other (%d, %d)", writes, reads));
	t.asserteq(bad, 0, "samples read that are not the sound's (the emulator's heap)");
	t.asserteq(over, 0, "reads given more than they asked for");
	a := array of byte "z";
	t.asserteq(sys->write(fd, a, 1), 1, "the file takes a write after");
	(tot, nb) := readall(fd);
	t.asserteq(tot, BYTE, "and gives its sound");
	t.asserteq(nb, 0, "the tone");
}

readfile(name: string): string
{
	fd := sys->open(name, Sys->OREAD);
	if(fd == nil)
		return nil;
	b := array[1024] of byte;
	n := sys->read(fd, b, len b);
	if(n <= 0)
		return nil;
	return string b[0:n];
}

has(s, sub: string): int
{
	for(i := 0; i + len sub <= len s; i++)
		if(s[i:i+len sub] == sub)
			return 1;
	return 0;
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	testing = load Testing Testing->PATH;
	if(testing == nil){
		sys->fprint(sys->fildes(2), "cannot load testing module: %r\n");
		raise "fail:cannot load testing";
	}
	testing->init();
	if(args != nil)
		args = tl args;
	for(a := args; a != nil; a = tl a)
		if(hd a == "-v")
			testing->verbose(1);
	ctl := readfile("#W/ctl");
	if(ctl == nil){
		sys->print("SKIP: no #W on this host\n");
		raise "skip:no #W on this host";
	}
	if(!has(ctl, "tts fake\n")){
		sys->print("SKIP: no fake synthesiser (INFERNODE_SPEECH_FAKE)\n");
		raise "skip:no fake synthesiser";
	}
	run("Follows", follows);
	run("ReadWrite", readwrite);
	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
