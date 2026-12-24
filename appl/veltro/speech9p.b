implement Speech9p;

#
# speech9p -- speech, both ways, for the whole system: speech(4).
#
#	speech9p [-m mountpoint] [-E enginedir] [-s settingsfile]
#
#	/mnt/speech/
#		talk	start, stop (push to talk); read: on or off, then
#			asked while a program waits on ask, and a later read
#			on a fid waits until that changes
#		listen	what is heard, as the engine gives it, a line each:
#			partial confidence=N words, final confidence=N
#			words, error reason; every reader gets every line
#			from its first read on
#		say	write text: queued and spoken; read: speaking <text>
#			or idle
#		cancel	any write: stop speaking now, the queue dropped
#		chime	start, stop, done, error: an earcon
#		voices	the engine's voices
#		ctl	engine <dir>, voice <v>, lang <l>, duplex half|full,
#			agentmic off|on; read: the settings, whether the
#			engine answers, talk and speaking
#		hear	the old interface: write start [ms] (5000), read
#			the words of what was said (the next final), then
#			end of file
#		ask	an agent's: write start [ms] (30000), read the words
#			of the next utterance the user begins, then end of
#			file; it never turns talk on unless agentmic is on
#
# Voice, lang, duplex and agentmic are kept in the settings file
# (/usr/<user>/lib/speech) as ctl lines, read when speech9p starts and
# written whenever one changes.
#
# The engine is a directory -- the native one, a desktop's programs
# behind speechcmd(4), a machine elsewhere over 9P -- serving ctl,
# audio, text, tts and voices (speech(4)); speech9p only uses it.  It
# keeps no engine of its own and no setting the engine has.
#
# Sound goes through the shared audio device (audio(3)'s mix): the
# microphone is a stream of its own at 16 kHz, opened only while talk is
# on, and what is said is a stream with the role speech, so a call
# lowers it and it lowers media.  With duplex half (the default) the
# microphone's sound is not given to the engine while speech plays, so
# the system does not hear itself; full is for hardware that cancels
# its own echo.
#
# One process owns every setting and file; the microphone's pump, the
# engine's text, the speaker and the chimes are processes of their own
# that block on the engine and the device, so a read or write of these
# files is never held up behind them.
#

include "sys.m";
	sys: Sys;
include "draw.m";
include "arg.m";
include "math.m";
	math: Math;
include "spoken.m";
	spokenmod: Spoken;

Speech9p: module
{
	init: fn(nil: ref Draw->Context, args: list of string);
};

Micrate:	con 16000;
Micchunk:	con Micrate / 50 * 2;	# 20 ms of 16-bit mono
Hearms:		con 5000;
Askms:		con 30000;

stderr: ref Sys->FD;
mountpt := "/mnt/speech";
engine := "/mnt/speechengine";
voice := "";
lang := "";
model := "";		# the recogniser's, for an engine that has models (#W)
duplex := "half";
agentmic := 0;		# may an ask turn talk on itself
wake := "";		# the wake phrase, lower case; nil: off, the default
audiodir := "";		# the audio path's directory (as audio(3)'s mix); nil: this machine's
openline := 0;		# -o: a line (a call, a radio): every utterance heard, as the wake phrase's are, and posted
settings := "";

talking := 0;
speaking := 0;		# read by the microphone's pump: what duplex half needs
speaktext := "";
micstop: chan of int;
answer := "voice";	# an agent's answers said: aloud (all), voice (those to what was said), silent
heardn := 0;		# what the user has said to be acted on (talk's finals, commands), counted
talked := 0;		# the microphone has been used on this machine: kept in the settings
micfloor := 0;		# the last talk's noise floor and peak (RMS): ctl's "level"
micpeak := 0;
mickeep: ref Sys->FD;	# where each talk's microphone is kept as it came, if ctl's "keep" names a file: for trying a fault again
mickeepname := "";
micended := "";		# how the last talk's microphone ended it, if it did: ctl's "ended"
micarm: chan of int;		# to the microphone's process: end at a pause

# talk ended by a pause (talk's "pause"): once something has been said,
# quiet this long ends it as "stop" would; nothing said at all, and it
# ends with nothing heard
Pausequiet:	con 60;		# chunks of quiet (1.2 s) after speech
Pauseover:	con 100;	# or chunks (2 s) of speech that is not the talker's: the room going on
Firstlong:	con 48;		# a first sentence longer than this many characters is begun at its first comma,
Firstmin:	con 12;		# which leaves this many each side at least
Firstmax:	con 70;		# and is not further in than this
Pausetail:	con 10;		# chunks (0.2 s) after the talker's last sound that the engine is given
Pausewait:	con 300;	# chunks (6 s) for speech to begin
Pausemax:	con 1500;	# and 30 s at most
pausec: chan of (int, int);	# from the microphone: (talk's seq, something was said)
heartalk := 0;		# talk was started by hear (or ask), and stops with it
talkseq := 0;		# talk's starts, counted: the utterance a final is of

# The wake phrase (opt-in): while it is set and talk is off, the
# microphone is open in standby; what is said is cut into utterances at
# its silences and each given to the engine, and of each final only the
# words after the wake phrase go anywhere, as "command <words>" to the
# readers of listen.  The rest is dropped unread.
Wakethresh:	con 700;	# a 20 ms chunk's RMS above this is speech
Wakeloud:	con 3;		# chunks of it to begin an utterance
Wakequiet:	con 40;		# chunks of quiet (800 ms) to end one
Wakemax:	con 500;	# and 10 s at most
Wakepre:	con 15;		# chunks kept from before it began (300 ms)
Wakeawait:	con 6000;	# ms after the phrase alone for its command
standby := 0;			# the standby process runs
standbywhy := "";		# why it could not start
standbystop: chan of chan of int;
wakec: chan of int;		# from standby: 1 an utterance began, 0 ended, -1 dropped
owners: list of string;		# whose each utterance ended with the engine is, oldest first
segmenting := 0;		# standby's utterance is with the engine: no partials posted
awaitcmd := 0;			# until when (millisec) an utterance is all command
retryc: chan of int;

# a reader of talk: the state its fid was last told, and a read waiting
Talker: adt {
	fid:	int;
	told:	string;	# nil: nothing yet
	rc:	Sys->Rread;
};
talkers: list of ref Talker;

# a reader of listen
Listener: adt {
	fid:	int;
	queue:	list of string;	# oldest first
	rc:	Sys->Rread;
	count:	int;
};
listeners: list of ref Listener;

# a fid of hear or ask: started, and the words when they come
Hearer: adt {
	fid:	int;
	ask:	int;		# of ask: only an utterance begun after seq
	seq:	int;
	waiting:	int;
	words:	string;
	done:	int;
	rc:	Sys->Rread;
};
hearers: list of ref Hearer;

recc: chan of string;		# records from the engine's text
spkc: chan of (int, string);	# the speaker: speaking or not, and what
hearendc: chan of (int, int);	# a hear's or ask's time is up (fid, ask)
sayc: chan of string;		# what is queued to be said
chimec: chan of string;
speakerpid := -1;
textpid := -1;

# the speech stream, the main process's: the speaker writes its data,
# a cancel flushes it through ctl
spkctl, spkdata: ref Sys->FD;
spkrate := 0;

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	math = load Math Math->PATH;
	spokenmod = load Spoken Spoken->PATH;	# without it, text is said as written
	stderr = sys->fildes(2);
	arg := load Arg Arg->PATH;
	if(arg != nil){
		arg->init(args);
		arg->setusage("speech9p [-o] [-m mountpoint] [-E enginedir] [-a audiodir] [-s settingsfile]");
		while((o := arg->opt()) != 0)
			case o {
			'm' =>	mountpt = arg->earg();
			'E' =>	engine = arg->earg();
			's' =>	settings = arg->earg();
			'a' =>	audiodir = arg->earg();
			'o' =>	openline = 1;
			'e' =>	arg->earg();	# the old engines are speechcmd(4)'s now
			* =>	arg->usage();
			}
	}
	if(settings == nil)
		settings = "/usr/" + user() + "/lib/speech";
	loadsettings();
	# a directory of its own: another speech9p (another line) has its own
	if(sys->bind("#sspeech." + string sys->pctl(0, nil), mountpt, Sys->MREPL) < 0){
		sys->fprint(stderr, "speech9p: bind %s: %r\n", mountpt);
		raise "fail:bind";
	}
	f := array[9] of ref Sys->FileIO;
	names := array[] of {"ctl", "talk", "listen", "say", "cancel", "chime", "voices", "hear", "ask"};
	for(i := 0; i < len names; i++)
		if((f[i] = sys->file2chan(mountpt, names[i])) == nil){
			sys->fprint(stderr, "speech9p: file2chan %s: %r\n", names[i]);
			raise "fail:file2chan";
		}
	sys->pctl(Sys->NEWPGRP|Sys->FORKFD, nil);
	recc = chan of string;
	spkc = chan of (int, string);
	hearendc = chan of (int, int);
	wakec = chan of int;	# unbuffered: the main loop knows before the engine hears
	retryc = chan of int;
	sayc = chan[64] of string;
	chimec = chan[8] of string;
	pausec = chan[1] of (int, int);
	starttext();
	spawn chimeproc();
	startspeaker();
	spawn retrier();
	# Someone who has talked to this machine will again: the engine is
	# told to have its models ready, so the first words after a start
	# do not wait for them (3.5 s of an 11.9 s first exchange on a
	# Galaxy A55).  One who never has is not charged the memory.
	if(talked)
		spawn warmengine();
	startstandby();		# the wake phrase kept, if it is on
	spawn serve(f);
}

# now and then, standby if it should be and is not (the engine or the
# audio device was not there)
retrier()
{
	for(;;){
		sys->sleep(5000);
		retryc <-= 1;
	}
}

serve(f: array of ref Sys->FileIO)
{
	ctl := f[0];
	talk := f[1];
	listen := f[2];
	say := f[3];
	cancel := f[4];
	chime := f[5];
	voices := f[6];
	hear := f[7];
	ask := f[8];
	for(;;) alt {
	(off, nil, nil, rc) := <-ctl.read =>
		if(rc != nil)
			rc <-= (slice(array of byte ctlstatus(), off), nil);
	(nil, data, nil, wc) := <-ctl.write =>
		if(wc != nil)
			wc <-= reply(len data, ctlwrite(string data));

	(nil, nil, fid, rc) := <-talk.read =>
		t := talker(fid);
		if(rc == nil){
			droptalker(fid);
			continue;
		}
		t.rc = rc;
		telltalker(t);
	(nil, data, fid, wc) := <-talk.write =>
		if(wc == nil){
			droptalker(fid);
			continue;
		}
		e: string;
		case word(string data) {
		"start" =>	e = talkon();
		"stop" =>	talkoff("stop written");
		"pause" =>
			# the talk that is on ends itself at the speaker's pause
			if(!talking)
				e = "talk is not on";
			else
				alt { micarm <-= 1 => ; * => ; }
		* =>	e = "talk is start, stop or pause";
		}
		heartalk = 0;	# someone else has the switch now
		wc <-= reply(len data, e);

	(nil, count, fid, rc) := <-listen.read =>
		l := listener(fid);
		if(rc == nil){
			droplistener(fid);
			continue;
		}
		l.rc = rc;
		l.count = count;
		answerlistener(l);
	(nil, nil, fid, wc) := <-listen.write =>
		if(wc == nil){
			droplistener(fid);
			continue;
		}
		wc <-= (0, "listen is read");

	(off, nil, nil, rc) := <-say.read =>
		if(rc == nil)
			continue;
		s := "idle\n";
		if(speaking)
			s = "speaking " + speaktext + "\n";
		rc <-= (slice(array of byte s, off), nil);
	(nil, data, nil, wc) := <-say.write =>
		if(wc == nil)
			continue;
		text := string data;
		if(word(text) == nil){
			wc <-= (len data, nil);
			continue;
		}
		alt {
		sayc <-= text =>
			wc <-= (len data, nil);
		* =>
			wc <-= (0, "speech: too much queued to say");
		}

	(nil, nil, nil, rc) := <-cancel.read =>
		if(rc != nil)
			rc <-= (nil, "cancel is written");
	(nil, data, nil, wc) := <-cancel.write =>
		if(wc == nil)
			continue;
		docancel();
		wc <-= (len data, nil);

	(nil, nil, nil, rc) := <-chime.read =>
		if(rc != nil)
			rc <-= (nil, "chime is written");
	(nil, data, nil, wc) := <-chime.write =>
		if(wc == nil)
			continue;
		c := word(string data);
		case c {
		"start" or "stop" or "done" or "error" =>
			alt {
			chimec <-= c =>
				;
			* =>
				;
			}
			wc <-= (len data, nil);
		* =>
			wc <-= (0, "chime is start, stop, done or error");
		}

	(off, nil, nil, rc) := <-voices.read =>
		if(rc == nil)
			continue;
		(v, e) := readfile(engine + "/voices");
		if(e != nil)
			rc <-= (nil, e);
		else
			rc <-= (slice(array of byte v, off), nil);
	(nil, nil, nil, wc) := <-voices.write =>
		if(wc != nil)
			wc <-= (0, "voices is read");

	(nil, nil, fid, rc) := <-hear.read =>
		hearread(fid, 0, rc);
	(nil, data, fid, wc) := <-hear.write =>
		hearwrite(fid, 0, data, wc);
	(nil, nil, fid, rc) := <-ask.read =>
		hearread(fid, 1, rc);
	(nil, data, fid, wc) := <-ask.write =>
		hearwrite(fid, 1, data, wc);
	(fid, isask) := <-hearendc =>
		hearend(fid, isask);
	w := <-wakec =>
		wakeevent(w);
	(seq, said) := <-pausec =>
		if(!talking || seq != talkseq)
			continue;
		if(said){
			talkoff(nil);
			alt { chimec <-= "stop" => ; * => ; }
		}else{
			# nothing was said: nothing goes to the engine, and
			# whoever waits for this utterance's final has an empty one
			micstop <-= 1;
			talking = 0;
			micended = "nothing said: " + micended;
			enginectl("cancel");
			startstandby();
			post("final confidence=0");
			alt { chimec <-= "error" => ; * => ; }
			telltalkers();
		}
	<-retryc =>
		if((wake != nil || openline) && !standby && !talking)
			startstandby();

	rec := <-recc =>
		final := prefix("final ", rec) || prefix("error ", rec);
		# whose: standby's are the wake phrase's, never posted as they are
		# only what is ours: an engine may serve another line's speech9p
		# too, and its text goes to every reader
		if(!final && !(talking || segmenting && openline))
			continue;
		if(final && owners == nil)
			continue;
		if(final){
			o := hd owners;
			owners = tl owners;
			if(o == "wake"){
				wakefinal(rec);
				continue;
			}
		}
		post(rec);
		if(final){
			words := finalwords(rec);
			if(prefix("final ", rec) && words != "")
				heardn++;
			for(hl := hearers; hl != nil; hl = tl hl){
				h := hd hl;
				# an ask hears only what the user began after it
				if(h.waiting && (!h.ask || talkseq > h.seq)){
					h.waiting = 0;
					h.words = words;
					answerhearer(h);
				}
			}
			if(heartalk){
				talkoff("the hearer has its words");
				heartalk = 0;
			}
			telltalkers();
		}
	(on, text) := <-spkc =>
		speaking = on;
		speaktext = text;
	}
}

#
# hear and ask
#

hearread(fid, isask: int, rc: Sys->Rread)
{
	h := hearer(fid, isask);
	if(rc == nil){
		drophearer(fid, isask);
		return;
	}
	# the words once, then end of file: whatever the offset, which
	# the write of start has moved (some readers seek back, some not)
	if(h.done){
		rc <-= (nil, nil);
		return;
	}
	if(!h.waiting && h.words == nil){
		rc <-= (nil, "speech: write start first");
		return;
	}
	h.rc = rc;
	answerhearer(h);
}

hearwrite(fid, isask: int, data: array of byte, wc: Sys->Rwrite)
{
	if(wc == nil){
		drophearer(fid, isask);
		return;
	}
	(n, w) := sys->tokenize(string data, " \t\n");
	what := "hear";
	if(isask)
		what = "ask";
	if(n < 1 || hd w != "start"){
		wc <-= (0, what + ": write start [ms]");
		return;
	}
	ms := Hearms;
	max := 60000;
	if(isask){
		ms = Askms;
		max = 120000;
	}
	if(n > 1)
		ms = int hd tl w;
	if(ms <= 0 || ms > max){
		wc <-= (0, sys->sprint("%s: start 1 to %d ms", what, max));
		return;
	}
	h := hearer(fid, isask);
	h.waiting = 1;
	h.words = nil;
	h.done = 0;
	h.seq = talkseq;
	e: string;
	# hear is the user's (a key pressed in the program that wrote it);
	# an ask is an agent's, and opens the microphone only if the user
	# has said agents may
	if(!talking && (!isask || agentmic)){
		e = talkon();
		if(e == nil)
			heartalk = 1;
	}
	if(e == nil)
		spawn hearlimit(fid, isask, ms);
	else
		h.waiting = 0;
	telltalkers();
	wc <-= reply(len data, e);
}

hearend(fid, isask: int)
{
	for(l := hearers; l != nil; l = tl l){
		h := hd l;
		if(h.fid != fid || h.ask != isask || !h.waiting)
			continue;
		if(heartalk){
			# the final, when it comes, answers
			talkoff("the hearer's read ended");
			heartalk = 0;
		}else if(isask && !(talking && talkseq > h.seq)){
			# nothing begun in time: nothing heard
			h.waiting = 0;
			h.words = nil;
			answerhearer(h);
		}
	}
	telltalkers();
}

# a record to every reader of listen
post(rec: string)
{
	for(l := listeners; l != nil; l = tl l){
		(hd l).queue = append((hd l).queue, rec);
		answerlistener(hd l);
	}
}

#
# The wake phrase
#

startstandby()
{
	if(standby || talking || wake == nil && !openline)
		return;
	(mic, e) := openmic();
	if(mic == nil){
		standbywhy = e;
		return;
	}
	afd := sys->open(engine + "/audio", Sys->OWRITE);
	if(afd == nil){
		standbywhy = sys->sprint("speech: engine audio: %r");
		return;
	}
	standbywhy = nil;
	standbystop = chan of chan of int;
	spawn standbyproc(mic, afd, standbystop);
	standby = 1;
	telltalkers();
}

# standby stopped, its utterance (if any) cancelled, before anything
# else uses the microphone or the engine
stopstandby()
{
	if(!standby)
		return;
	ack := chan of int;
	for(sent := 0; !sent; ) alt {
	standbystop <-= ack =>
		sent = 1;
	w := <-wakec =>
		wakeevent(w);
	}
	for(done := 0; !done; ) alt {
	<-ack =>
		done = 1;
	w := <-wakec =>
		wakeevent(w);
	}
	standby = 0;
	segmenting = 0;
	telltalkers();
}

wakeevent(w: int)
{
	case w {
	1 =>
		segmenting = 1;
		if(openline)
			talkseq++;	# an utterance begun, as ask counts them
	0 =>
		if(openline)
			owners = append(owners, "line");
		else
			owners = append(owners, "wake");
		segmenting = 0;
	* =>
		segmenting = 0;
	}
}

standbyproc(mic, afd: ref Sys->FD, stop: chan of chan of int)
{
	buf := array[Micchunk] of byte;
	pre := array[Wakepre * 8] of array of byte;	# 300 ms, in reads as short as an eighth of a chunk
	npre := 0;
	prebytes := 0;
	inseg := 0;
	loud := 0;
	quiet := 0;
	nseg := 0;
	v := ref Vad(-1, 0, 0, 0, 0, 0, 0, 0);
	for(;;){
		alt {
		ack := <-stop =>
			if(inseg){
				enginectl("cancel");
				wakec <-= -1;
			}
			ack <-= 1;
			return;
		* =>
			;
		}
		n := sys->read(mic, buf, len buf);
		if(n <= 0){
			sys->sleep(20);
			continue;
		}
		if(speaking && duplex == "half"){
			# what plays is not heard: no utterance begins in it
			loud = 0;
			npre = 0;
			prebytes = 0;
			continue;
		}
		sp := v.speech(rms(buf[0:n]), n);
		if(!inseg){
			while(npre > 0 && (npre == len pre || prebytes + n > Wakepre * Micchunk)){
				prebytes -= len pre[0];
				pre[0:] = pre[1:npre];
				npre--;
			}
			pre[npre++] = array[n] of byte;
			pre[npre-1][0:] = buf[0:n];
			prebytes += n;
			if(sp)
				loud += n;
			else
				loud = 0;
			if(loud < Wakeloud * Micchunk)
				continue;
			wakec <-= 1;
			syncengine();
			if(enginectl("start") != nil){
				wakec <-= -1;
				loud = 0;
				npre = 0;
				continue;
			}
			inseg = 1;
			quiet = 0;
			nseg = 0;
			for(i := 0; i < npre; i++)
				sys->write(afd, pre[i], len pre[i]);
			npre = 0;
			prebytes = 0;
			continue;
		}
		sys->write(afd, buf, n);
		nseg += n;
		if(sp)
			quiet = 0;
		else
			quiet += n;
		if(quiet >= Wakequiet * Micchunk || nseg >= Wakemax * Micchunk){
			# the owner known before the final can come
			wakec <-= 0;
			enginectl("end");
			inseg = 0;
			loud = 0;
		}
	}
}

# Is this sound speech?  Not by a fixed loudness: microphones differ by
# ten times (a phone's is far quieter than a desk array's, which gates
# its silence to nothing).  The floor follows the quietest the room has
# been lately (down at once, up slowly); speech is well above it.
Vad: adt {
	floor:	int;	# the room's noise, RMS; -1 before any sound
	peak:	int;	# the loudest heard
	voice:	int;	# the talker's own level, RMS; 0 before they have spoken
	voiced:	int;	# chunks of steady sound at that level
	dip:	int;	# chunks under it since the last at it
	t:	int;	# chunks heard, of any kind (the microphone's count)
	first:	int;	# when the level was learned
	lastat:	int;	# and when a sound was last at it
	mine:	fn(v: self ref Vad): int;
	speech:	fn(v: self ref Vad, r, n: int): int;
	talker:	fn(v: self ref Vad, r, steady: int): int;
};
Vadmin:	con 60;		# above the floor by at least this
Vadmax:	con Wakethresh;	# and this loud is speech whatever the floor

Vad.speech(v: self ref Vad, r, n: int): int
{
	if(v.floor < 0 || r < v.floor)
		v.floor = r;
	else
		v.floor += (r - v.floor) * n / (Micchunk * 150);	# about 3 s to rise
	if(r > v.peak)
		v.peak = r;
	t := v.floor * 3;
	if(t < v.floor + Vadmin)
		t = v.floor + Vadmin;
	if(t > Vadmax)
		t = Vadmax;
	return r > t;
}

# Is this speech the talker's?  A room has other voices: someone
# across it, a television.  They are speech to Vad.speech, so a talk
# that ends at a pause never ended while they went on (13.9 s of a
# room's talk sent as one command, 2026-12-12).  The one talking to the
# machine is the nearest and so the loudest: their level is followed
# (up quickly, down slowly, and only by sound near it), and sound well
# under it is someone else's.  A louder voice further off cannot be
# told from the talker's this way.
Talkerdrop:	con 2;	# under half the talker's level (6 dB) is not theirs: at a third, a voice 8 dB under was let in five takes of seven (2026-12-13)
Talkerover:	con 2;		# and a voice twice what was heard so far (6 dB) and going on is the talker beginning: what came before was the room.  At three times, a room 8 dB under was never begun again from (its words before the question stayed: iPhone, 2026-12-14)
Talkertake:	con 8;		# chunks (0.16 s) of it, with a syllable's dips, before it is taken so
Leadkeep:	con 45;	# chunks (0.9 s) back that the level is measured against
Leadmax:	con 150;	# chunks (3 s) of sound kept to begin again from
Leadgap:	con 15;	# chunks (0.3 s) with no sound over the room's level: the louder voice had not begun before it
Leadsoft:	con 15;	# chunks (0.3 s) before its first loud sound kept: a word begins softly
Talkermin:	con 15;	# chunks (0.3 s) at a level before it is the talker's and shuts others out
Talkerfew:	con 8;		# or this many, over
Talkerspan:	con 20;	# this long (0.4 s) from the first to the last: a few short words
Talkerdip:	con 8;	# chunks (0.16 s) under it that are still the word being said, and count
Talkerrun:	con 5;	# chunks (0.1 s) a sound has gone on before the level is learned from it

# The level has been held long enough to be the talker's.  By the count
# of loud chunks alone a short question was on the edge ("What time is
# it?": 15 to 21 of them, 15 wanted; 15 the first time after a start,
# and one start in three fewer, the room then the talker for 30 s:
# iPhone, 2026-12-14).  A few words span more time than a moment does
# (a cough, an "mm": a quarter of a second), whatever their loud part.
Vad.mine(v: self ref Vad): int
{
	return v.voiced >= Talkermin || v.voiced >= Talkerfew && v.lastat - v.first >= Talkerspan;
}

Vad.talker(v: self ref Vad, r, steady: int): int
{
	# A bang is not a voice (the tap that opened the microphone, a
	# door): the level is learned only from sound that has gone on a
	# tenth of a second, and until it has, a sound is judged by the
	# level there is and teaches nothing.
	if(!steady)
		return v.voice == 0 || r * Talkerdrop >= v.voice;
	if(v.voice == 0){
		v.voice = r;
		v.voiced = 1;
		v.first = v.lastat = v.t;
		return 1;
	}
	if(r > v.voice){
		v.voice += (r - v.voice) / 2;
		v.voiced++;
		v.dip = 0;
		v.lastat = v.t;
		return 1;
	}
	# The level is that of the talker's loudest sounds, up at once and
	# hardly down (the room's voice 8 dB under has syllables half as
	# loud as the talker's middling ones, and each kept the talk open:
	# measured against the talker's loudest, none does).  Brought
	# down an eighth of the way by each sound over half of it, it was
	# the level of the next loudest voice within a second of the talker
	# stopping, and that voice went on as the talker (a voice 8 dB
	# under: tests/host/speech_room_test.sh, and two phones).
	if(r * Talkerdrop >= v.voice){
		v.voice -= v.voice / 1024;
		v.voiced++;
		v.dip = 0;
		v.lastat = v.t;
		return 1;
	}
	# Steady sound well under a level that was only ever held for a
	# moment: the moment was not the talker (the microphone's own
	# opening, an "mm" from across the room: the phone took each for
	# the talker and shut out the question that followed, twice in six
	# takes, 2026-12-12).  The level is learned again from this.
	# A word is not all at its loudest: the softer chunks inside it
	# are part of what was said, and a short question ("What time is
	# it?", 0.7 s) has few loud ones.  Counted only those, it was a
	# moment, the level was learned again from the room's voice after
	# it, and the room talked on as the talker for 20 and 30 s (iPhone,
	# 2026-12-14, the other voice 14 dB under).
	if(!v.mine() && v.dip < Talkerdip){
		v.dip++;
		v.voiced++;
		return 0;
	}
	if(!v.mine()){
		v.voice = r;
		v.voiced = 1;
		v.dip = 0;
		v.first = v.lastat = v.t;
		return 1;
	}
	return 0;
}

# Is this chunk the "listening" chime (chimeproc's start: 660 Hz, then
# 880 Hz)?  More than half its power at one of the two notes: speech
# has its power over many (a vowel's is in its harmonics).
Chimewait:	con 150;	# chunks (3 s) after the microphone opens in which it may still be heard

chimed(b: array of byte): int
{
	n := len b / 2;
	if(n < 64)
		return 0;
	c1 := 2.0 * math->cos(2.0 * Math->Pi * 660.0 / real Micrate);
	c2 := 2.0 * math->cos(2.0 * Math->Pi * 880.0 / real Micrate);
	a0 := 0.0; a1 := 0.0; a2 := 0.0;
	b0 := 0.0; b1 := 0.0; b2 := 0.0;
	e := 0.0;
	for(i := 0; i < n; i++){
		v := int b[2*i] | (int b[2*i+1] << 8);
		if(v >= 32768)
			v -= 65536;
		x := real v;
		e += x * x;
		a0 = x + c1 * a1 - a2; a2 = a1; a1 = a0;
		b0 = x + c2 * b1 - b2; b2 = b1; b1 = b0;
	}
	if(e < real n * 100.0 * 100.0)
		return 0;	# too quiet to matter
	p1 := a1 * a1 + a2 * a2 - c1 * a1 * a2;
	p2 := b1 * b1 + b2 * b2 - c2 * b1 * b2;
	# a pure note's power at its own frequency is n/2 times the chunk's energy
	return 2.0 * (p1 + p2) > 0.5 * real n * e;
}

rms(b: array of byte): int
{
	s := 0.0;
	k := 0;
	for(i := 0; i + 1 < len b; i += 2){
		v := int b[i] | (int b[i+1] << 8);
		if(v >= 32768)
			v -= 65536;
		s += real (v * v);
		k++;
	}
	if(k == 0)
		return 0;
	return int math->sqrt(s / real k);
}

# a final of standby's: a command if it begins with the wake phrase, or
# follows the phrase said alone; else nothing
wakefinal(rec: string)
{
	if(!prefix("final ", rec))
		return;
	(orig, norm) := wakewords(finalwords(rec));
	now := sys->millisec();
	if(awaitcmd != 0 && now < awaitcmd){
		awaitcmd = 0;
		if(orig != nil)
			command(join(orig));
		return;
	}
	awaitcmd = 0;
	(nil, phrase) := sys->tokenize(wake, " ");
	k := matchwake(norm, phrase);
	if(k < 0 && len phrase > 1 && isgreeting(hd phrase))
		k = matchwake(norm, tl phrase);	# "Veltro" for "hey Veltro"
	# After the greeting itself the name is taken by its sound: a
	# recogniser with no hint of the name writes what it hears in a
	# noisy room ("Hey, Beltroll", "Hey Deltrow": two of five missed,
	# 2026-12-12).  Only after the greeting: a word that merely sounds
	# like the name is not a call to the machine.
	if(k < 0 && len phrase > 1 && isgreeting(hd phrase) && norm != nil && isgreeting(hd norm)){
		k = 1;
		w := tl norm;
		for(p := tl phrase; p != nil; p = tl p){
			if(w == nil || !sounds(hd w, hd p)){
				k = -1;
				break;
			}
			w = tl w;
			k++;
		}
	}
	if(k < 0)
		return;
	for(; k > 0; k--)
		orig = tl orig;
	if(orig == nil){
		# the phrase alone: the next utterance is the command
		chime("start");
		awaitcmd = now + Wakeawait;
		return;
	}
	command(join(orig));
}

command(s: string)
{
	heardn++;
	post("command " + s);
	chime("done");
}

chime(c: string)
{
	alt {
	chimec <-= c =>
		;
	* =>
		;
	}
}

isgreeting(w: string): int
{
	return w == "hey" || w == "ok" || w == "okay" || w == "hi";
}

# how many of words the phrase takes at their start, or -1
matchwake(words, phrase: list of string): int
{
	k := 0;
	for(; phrase != nil; phrase = tl phrase){
		if(words == nil || !near(hd words, hd phrase))
			return -1;
		words = tl words;
		k++;
	}
	return k;
}

# a word heard as the word wanted: the same, or a few letters off
# (Voltro, Veltra), a quarter of its length at most
near(a, b: string): int
{
	if(a == b)
		return 1;
	d := len b / 4;
	if(d < 1)
		d = 1;
	if(len b < 4)
		d = 0;
	# and its consonants the same: what a recogniser gets wrong in a
	# name is a vowel (Voltro, Veltra, Veltru), and a word a consonant
	# off is another word ("Hey Velcro, call me later" was a command,
	# 2026-12-12)
	return editdist(a, b) <= d && consonants(a) == consonants(b);
}

# a word heard that sounds as the word wanted does: the same key, or
# the key and an l after it (Beltroll for Veltro)
sounds(a, b: string): int
{
	ka := soundkey(a);
	kb := soundkey(b);
	if(len kb < 4)
		return a == b;
	return ka == kb || ka == kb + "l";
}

# How a word sounds, roughly: its first letter by its kind where it is
# b, d, f, p or v (heard for one another across a room), each run of
# vowels as one, w and h left out, a doubled letter once.  Veltro,
# Voltro, Deltrow and Beltroll's first six letters are all "valtra";
# Velcro is "valcra", Vulture "valtara", Walter "altar".
soundkey(w: string): string
{
	r := "";
	for(i := 0; i < len w; i++){
		c := w[i];
		case c {
		'a' or 'e' or 'i' or 'o' or 'u' or 'y' =>
			c = 'a';
		'w' or 'h' =>
			continue;
		'b' or 'd' or 'f' or 'p' or 'v' =>
			if(r == "")
				c = 'v';
		}
		if(len r > 0 && r[len r - 1] == c)
			continue;
		r[len r] = c;
	}
	return r;
}

consonants(w: string): string
{
	r := "";
	for(i := 0; i < len w; i++)
		case w[i] {
		'a' or 'e' or 'i' or 'o' or 'u' or 'y' =>
			;
		* =>
			r[len r] = w[i];
		}
	return r;
}

editdist(a, b: string): int
{
	prev := array[len b + 1] of int;
	cur := array[len b + 1] of int;
	for(j := 0; j <= len b; j++)
		prev[j] = j;
	for(i := 1; i <= len a; i++){
		cur[0] = i;
		for(j = 1; j <= len b; j++){
			c := prev[j-1];
			if(a[i-1] != b[j-1])
				c++;
			if(prev[j] + 1 < c)
				c = prev[j] + 1;
			if(cur[j-1] + 1 < c)
				c = cur[j-1] + 1;
			cur[j] = c;
		}
		(prev, cur) = (cur, prev);
	}
	return prev[len b];
}

# the words of a final, as said (their edges' punctuation off) and in
# lower case, letters and digits only, for matching
wakewords(s: string): (list of string, list of string)
{
	(nil, l) := sys->tokenize(s, " \t");
	ro, rn: list of string;
	for(; l != nil; l = tl l){
		w := hd l;
		while(len w > 0 && !alnum(w[0]))
			w = w[1:];
		while(len w > 0 && !alnum(w[len w - 1]))
			w = w[0:len w - 1];
		n := "";
		for(i := 0; i < len w; i++)
			if(alnum(w[i])){
				c := w[i];
				if(c >= 'A' && c <= 'Z')
					c += 'a' - 'A';
				n[len n] = c;
			}
		if(n == "")
			continue;
		ro = w :: ro;
		rn = n :: rn;
	}
	o, nl: list of string;
	for(; ro != nil; ro = tl ro){
		o = hd ro :: o;
		nl = hd rn :: nl;
		rn = tl rn;
	}
	return (o, nl);
}

alnum(c: int): int
{
	return c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' || c >= 16r80;
}

join(l: list of string): string
{
	s := "";
	for(; l != nil; l = tl l){
		if(s != "")
			s += " ";
		s += hd l;
	}
	return s;
}

reply(n: int, e: string): (int, string)
{
	if(e != nil)
		return (0, e);
	return (n, nil);
}

#
# ctl
#

ctlstatus(): string
{
	state := "missing";
	if(sys->stat(engine + "/ctl").t0 >= 0)
		state = "ok";
	s := "engine " + engine + "\n";
	s += "engine " + state + "\n";
	if(voice != nil)
		s += "voice " + voice + "\n";
	if(lang != nil)
		s += "lang " + lang + "\n";
	if(model != nil)
		s += "model " + model + "\n";
	s += "duplex " + duplex + "\n";
	s += "agentmic " + onoff(agentmic) + "\n";
	s += "answer " + answer + "\n";
	s += "heard " + string heardn + "\n";
	s += "level " + string micfloor + " " + string micpeak + "\n";
	if(micended != "")
		s += "ended " + micended + "\n";
	if(mickeep != nil)
		s += "keep " + mickeepname + "\n";
	if(saylag >= 0)
		s += "saylag " + string saylag + "\n";
	if(openline)
		s += "line open\n";
	if(audiodir != nil)
		s += "audio " + audiodir + "\n";
	if(wake == nil)
		s += "wake off\n";
	else
		s += "wake " + wake + "\n";
	if(wake != nil && !standby && standbywhy != nil)
		s += "standby " + standbywhy + "\n";
	s += "settings " + settings + "\n";
	s += "talk " + onoff(talking) + "\n";
	s += "asked " + string asking() + "\n";
	s += "speaking " + string speaking + "\n";
	return s;
}

ctlwrite(s: string): string
{
	(n, f) := sys->tokenize(s, " \t\n");
	if(n == 0)
		return nil;
	if(hd f == "wake"){
		if((e := setwake(tl f, 1)) != nil)
			return e;
		return savesettings();
	}
	if(n != 2)
		return "speech: ctl is engine dir, voice v, lang l, model m, duplex half|full, agentmic off|on, answer aloud|voice|silent, wake off|phrase or keep file|off";
	v := hd tl f;
	case hd f {
	"keep" =>
		# not a setting: it is gone when this is
		mickeep = nil;
		mickeepname = "";
		if(v == "off")
			return nil;
		if((mickeep = sys->create(v, Sys->OWRITE, 8r600)) == nil)
			return sys->sprint("speech: keep %s: %r", v);
		mickeepname = v;
		return nil;
	"engine" =>
		if(talking)
			return "speech: not while talk is on";
		stopstandby();
		engine = v;
		# its text read from now on, not the old engine's
		kill(textpid);
		starttext();
		startstandby();
	"voice" =>
		if((e := enginectl("voice " + v)) != nil)
			return e;
		voice = v;
	"lang" =>
		if((e := enginectl("lang " + v)) != nil)
			return e;
		lang = v;
	"model" =>
		if(!safename(v))
			return "speech: a model is a name";
		if((e := enginectl("model " + v)) != nil)
			return e;
		model = v;
	"duplex" =>
		if(v != "half" && v != "full")
			return "speech: duplex is half or full";
		duplex = v;
	"agentmic" =>
		if(v != "on" && v != "off")
			return "speech: agentmic is off or on";
		agentmic = v == "on";
	"answer" =>
		if(v != "aloud" && v != "voice" && v != "silent")
			return "speech: answer is aloud, voice or silent";
		answer = v;
	* =>
		return "speech: no such setting " + hd f;
	}
	if(hd f != "engine")
		return savesettings();
	return nil;
}

# wake off, or wake and its phrase: a word to four of letters and digits
setwake(w: list of string, start: int): string
{
	if(w == nil)
		return "speech: wake off, or wake and its words";
	if(hd w == "off" && tl w == nil){
		wake = nil;
		if(!openline)
			stopstandby();
		awaitcmd = 0;
		enginehint();
		return nil;
	}
	p := "";
	n := 0;
	for(; w != nil; w = tl w){
		(nil, l) := wakewords(hd w);
		if(l == nil || tl l != nil || n >= 4)
			return "speech: a wake phrase is one to four words";
		if(p != "")
			p += " ";
		p += hd l;
		n++;
	}
	wake = p;
	enginehint();
	if(start){
		stopstandby();
		startstandby();
	}
	return nil;
}

# the settings kept, as ctl lines
loadsettings()
{
	(s, e) := readfile(settings);
	if(e != nil)
		return;
	(nil, l) := sys->tokenize(s, "\n");
	for(; l != nil; l = tl l){
		(n, f) := sys->tokenize(hd l, " \t");
		if(n >= 2 && hd f == "wake"){
			setwake(tl f, 0);	# started once serve runs
			continue;
		}
		if(n != 2)
			continue;
		v := hd tl f;
		case hd f {
		"voice" =>
			if(safename(v))
				voice = v;
		"lang" =>
			if(safename(v))
				lang = v;
		"model" =>
			if(safename(v))
				model = v;
		"duplex" =>
			if(v == "half" || v == "full")
				duplex = v;
		"agentmic" =>
			agentmic = v == "on";
		"talked" =>
			talked = v == "on";
		"answer" =>
			if(v == "aloud" || v == "voice" || v == "silent")
				answer = v;
		}
	}
}

savesettings(): string
{
	s := "";
	if(voice != nil)
		s += "voice " + voice + "\n";
	if(lang != nil)
		s += "lang " + lang + "\n";
	if(model != nil)
		s += "model " + model + "\n";
	s += "duplex " + duplex + "\n";
	s += "agentmic " + onoff(agentmic) + "\n";
	s += "answer " + answer + "\n";
	if(wake != nil)
		s += "wake " + wake + "\n";
	if(talked)
		s += "talked on\n";
	fd := sys->create(settings, Sys->OWRITE, 8r600);
	if(fd == nil){
		# its directories, once (a phone's user has no /usr/user yet)
		for(i := 1; i < len settings; i++)
			if(settings[i] == '/' && sys->stat(settings[0:i]).t0 < 0)
				sys->create(settings[0:i], Sys->OREAD, Sys->DMDIR | 8r700);
		fd = sys->create(settings, Sys->OWRITE, 8r600);
	}
	b := array of byte s;
	if(fd == nil || sys->write(fd, b, len b) != len b)
		return sys->sprint("speech: set, but not kept in %s: %r", settings);
	return nil;
}

# what speech9p tells an engine of its own accord: the voice and language
# kept, which an engine started after them, or started again, has not had
syncengine()
{
	if(voice != nil)
		enginectl("voice " + voice);
	if(lang != nil)
		enginectl("lang " + lang);
	if(model != nil)
		enginectl("model " + model);
	enginehint();
}

# the wake phrase told to the engine as a hint, so that a recogniser
# which does not know the word spells it as it is ("Veltro", not
# "Filtro" or "Beltro", which near() cannot bring back).  Its form is
# what a recogniser takes as said before: each word with a capital, a
# full stop after; and after a greeting the name again by itself
# ("Hey Veltro. Veltro."), as it may be said.  Lower case and without
# the stop, whisper took the phrase as said already and left it out.
# An engine without hint refuses it: nothing lost.
enginehint()
{
	if(wake == nil){
		enginectl("hint");
		return;
	}
	(nil, w) := sys->tokenize(wake, " ");
	h := capwords(w) + ".";
	if(len w > 1 && isgreeting(hd w))
		h += " " + capwords(tl w) + ".";
	enginectl("hint " + h);
}

capwords(w: list of string): string
{
	s := "";
	for(; w != nil; w = tl w){
		x := hd w;
		if(len x > 0 && x[0] >= 'a' && x[0] <= 'z')
			x[0] += 'A' - 'a';
		if(s != "")
			s += " ";
		s += x;
	}
	return s;
}

safename(s: string): int
{
	if(s == nil || len s > 64)
		return 0;
	for(i := 0; i < len s; i++){
		c := s[i];
		if(!(c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' ||
		     c == '.' || c == '-' || c == '_'))
			return 0;
	}
	return 1;
}

user(): string
{
	(s, nil) := readfile("/dev/user");
	if(s == nil)
		return "inferno";
	return s;
}

enginectl(s: string): string
{
	fd := sys->open(engine + "/ctl", Sys->OWRITE);
	if(fd == nil)
		return sys->sprint("speech: no engine at %s: %r", engine);
	b := array of byte s;
	if(sys->write(fd, b, len b) != len b)
		return sys->sprint("speech: engine: %r");
	return nil;
}

#
# talk: the microphone, to the engine
#

# An engine that knows no "warm" says so, and that is all.
warmengine()
{
	syncengine();
	enginectl("warm");
}

talkon(): string
{
	if(talking)
		return nil;
	if(!talked){
		talked = 1;
		savesettings();
	}
	stopstandby();
	syncengine();
	if((e := enginectl("start")) != nil){
		startstandby();
		return e;
	}
	(mic, e2) := openmic();
	if(mic == nil){
		enginectl("cancel");
		return e2;
	}
	afd := sys->open(engine + "/audio", Sys->OWRITE);
	if(afd == nil){
		enginectl("cancel");
		return sys->sprint("speech: engine audio: %r");
	}
	micstop = chan[1] of int;
	micarm = chan[1] of int;
	talking = 1;
	talkseq++;
	micended = "";
	spawn micproc(mic, afd, micstop, micarm, talkseq);
	telltalkers();
	return nil;
}

# why: how it came to end, for ctl's "ended"; nil when the microphone
# has said (its pause)
talkoff(why: string)
{
	if(!talking)
		return;
	if(why != nil)
		micended = why;
	micstop <-= 1;
	talking = 0;
	owners = append(owners, "talk");
	enginectl("end");
	startstandby();
	telltalkers();
}

# the microphone as a stream of the shared device's at 16 kHz mono
openmic(): (ref Sys->FD, string)
{
	(c, dir) := newstream();
	if(c == nil)
		return (nil, sys->sprint("speech: no audio device: %r"));
	if(sys->fprint(c, "in rate %d chans 1 bits 16 enc pcm", Micrate) < 0)
		return (nil, sys->sprint("speech: microphone format: %r"));
	d := sys->open(dir + "/data", Sys->OREAD);
	if(d == nil)
		return (nil, sys->sprint("speech: microphone: %r"));
	return (d, nil);
}

# a stream of the shared device: its ctl and its directory
newstream(): (ref Sys->FD, string)
{
	l := "/dev/mix/" :: "#A/mix/" :: nil;
	if(audiodir != nil)
		l = audiodir + "/" :: nil;
	for(; l != nil; l = tl l){
		c := sys->open(hd l + "new", Sys->ORDWR);
		if(c == nil)
			continue;
		b := array[32] of byte;
		n := sys->read(c, b, len b);
		if(n <= 0)
			continue;
		(nil, w) := sys->tokenize(string b[0:n], " \n");
		if(w == nil)
			continue;
		return (c, hd l + hd w);
	}
	return (nil, nil);
}

micproc(mic, afd: ref Sys->FD, stop, arm: chan of int, seq: int)
{
	buf := array[Micchunk] of byte;
	nbuf := 0;
	armed := 0;
	held := array[(Pauseover + 1) * Micchunk] of byte;
	nheld := 0;
	loud := 0;
	said := 0;
	quiet := 0;
	total := 0;
	v := ref Vad(-1, 0, 0, 0, 0, 0, 0, 0);
	# the last half second, for a talker who begins over the room's voices
	lead := array[Leadmax * Micchunk] of byte;
	nlead := 0;
	rlead := array[Leadmax] of {* => 0};	# each kept chunk's level, the oldest first
	vhist := array[Leadkeep] of {* => 0};	# the talker's level, a chunk each, the oldest at vh
	vh := 0;
	base := 0;	# the level the room's voices had when a far louder one began
	over := 0;	# and for how long it has gone on
	taken := 0;
	nkeep := 0;	# of what is held, how much is to the last sound as loud as the talker
	nspoke := 0;	# and how much to the last speech of any loudness
	still := 0;	# how long since any speech
	for(;;){
		alt {
		<-stop =>
			return;
		<-arm =>
			armed = 1;
		* =>
			;
		}
		# A microphone gives what it has, not a chunk: 10 ms at a time
		# on one machine, other pieces on a phone.  Everything below is
		# reckoned in chunks (the level's rise, how long a sound has
		# gone on, 0.9 s back), so the sound is made up into
		# whole ones first: counted a read at a time, each rule ran at
		# another speed on each machine.
		got := sys->read(mic, buf[nbuf:], len buf - nbuf);
		if(got <= 0){
			micended = sys->sprint("the microphone gave no more after %d ms: %r", total / Micchunk * 20);
			return;
		}
		# duplex half: what plays is not heard back
		if(speaking && duplex == "half"){
			nbuf = 0;
			continue;
		}
		nbuf += got;
		if(nbuf < len buf)
			continue;
		n := nbuf;
		nbuf = 0;
		# the pause that ends it, if it is to end itself: the talker's
		# pause, whatever else the room goes on saying
		if(mickeep != nil)
			sys->write(mickeep, buf, n);
		total += n;
		r := rms(buf[0:n]);
		v.t++;
		# The sound this makes to say it is listening is not the
		# talker.  It is played before the microphone opens, but the
		# first sound after the app starts comes out late (the audio
		# session starting), into the open microphone and three times
		# as loud there as the talker: the level was learned from it,
		# and with another voice in the room the question after it
		# was a moment and the room the talker, for 30 s (iPhone,
		# 2026-12-14, one start of two).  Its two notes are known;
		# a chunk that is mostly one of them is left out of account.
		sp := 0;
		if(total <= Chimewait * Micchunk && chimed(buf[0:n]))
			;
		else
			sp = v.speech(r, n);
		if(sp){
			loud += n;
			if(loud >= Wakeloud * Micchunk)
				said = 1;
			still = 0;
		}else{
			loud = 0;
			still += n;
		}
		# The room spoke first (the microphone opened into someone's
		# sentence), and now a voice far louder goes on: that is the
		# talker, and what the engine has so far is not theirs.  The
		# utterance is begun again from 0.9 s back.  Once a
		# talk: a talker who then raises their voice is still the talker.
		if(nlead + n > len lead){
			k := nlead + n - len lead;
			lead[0:] = lead[k:nlead];
			rlead[0:] = rlead[k / Micchunk:nlead / Micchunk];
			nlead -= k;
		}
		lead[nlead:] = buf[0:n];
		rlead[nlead / Micchunk] = r;
		nlead += n;
		# measured against the level of 0.9 s ago: the level
		# itself has risen with the voice by the time it is looked at
		was := vhist[vh];
		if(armed && said && !taken && was > 0 && sp){
			if(base == 0 && r >= was * Talkerover)
				base = was;
			if(base > 0 && r >= base * Talkerover)
				over += n;
			else if(base > 0 && r * 2 >= base * Talkerover)
				;	# a syllable's dip
			else{
				base = 0;
				over = 0;
			}
			if(over >= Talkertake * Micchunk){
				taken = 1;
				enginectl("cancel");
				enginectl("start");
				# from where the louder voice began: back through its
				# sounds while they are not 0.3 s apart, and a soft
				# start before the first.  From 0.9 s before it was
				# seen, a question begun as the microphone opened had
				# lost its first word by then (it is not seen until
				# 0.9 s after the room's level was: "on my calendar
				# today.", the Galaxy, 2026-12-15, five takes of twelve).
				from := nlead / Micchunk - 1;
				gap := 0;
				for(j := from; j >= 0 && gap < Leadgap; j--)
					if(rlead[j] * 4 >= base * 5){	# over the room's loudest: twice it is only their loud sounds, and stopped inside the question (tests/host/speech_room_test.sh, 8 dB)
						from = j;
						gap = 0;
					}else
						gap++;
				from -= Leadsoft;
				if(from < 0)
					from = 0;
				from *= Micchunk;
				if(sys->write(afd, lead[from:nlead - n], nlead - n - from) != nlead - n - from)
					return;
				nheld = 0;
				nkeep = 0;
				nspoke = 0;
				# theirs beyond doubt, by that margin: not a level to be
				# given up for the room's when they stop
				v.voice = r;
				v.voiced = Talkermin;
				quiet = 0;
			}
		}else if(!sp && over == 0)
			base = 0;
		# quiet ends a word: what is softer after it is not the inside
		# of the word before (the chime, a second of quiet, then a
		# talker softer than it, who was not heard for 0.16 s more and
		# the pause came first: tests/host/speech_test.sh)
		if(!sp)
			v.dip = Talkerdip;
		mine := sp && v.talker(r, loud >= Talkerrun * Micchunk);
		vhist[vh] = v.voice;
		vh = (vh + 1) % len vhist;
		micfloor = v.floor;
		micpeak = v.peak;
		if(mine)
			quiet = 0;
		else
			quiet += n;
		# What follows the talker's last sound may be the room's: it is
		# kept back from the engine until the talker goes on, and if
		# they do not, only its start is given (the end of a word).
		if(armed && said && !mine && nheld + n <= len held){
			held[nheld:] = buf[0:n];
			nheld += n;
			# as loud as the talker, though not counted speech: a room
			# that goes on talking raises the floor speech is told from
			# to the talker's softer sounds, and the last word of a
			# question was kept back with the room's talk and dropped
			# ("What is on my calendar?" for "... calendar today?": iPhone,
			# 2026-12-15, the other voice 14 dB under, 2 takes of 14)
			if(v.voice > 0 && r * Talkerdrop >= v.voice)
				nkeep = nheld;
			if(sp)
				nspoke = nheld;
		}else{
			if(nheld > 0 && sys->write(afd, held, nheld) != nheld)
				return;
			nheld = 0;
			nkeep = 0;
			nspoke = 0;
			if(sys->write(afd, buf, n) != n)
				return;
		}
		# The pause: 1.2 s with no speech at all, or 2 s of speech that
		# is not the talker's (the room going on after them).  Speech
		# under half the talker's level was quiet, and 1.2 s of it a
		# pause: a question whose first word was its loudest ended in
		# the middle, in a room with nothing else in it ("Carbon." for
		# "How many days until Christmas?", the first word at 1700 to
		# 2100 and the rest at 400 to 830: the Galaxy, 2026-12-15, 2
		# takes of 12).  A person's voice falls through a sentence.
		if(armed && (said && (still >= Pausequiet * Micchunk || quiet >= Pauseover * Micchunk) || !said && total >= Pausewait * Micchunk || total >= Pausemax * Micchunk)){
			armed = 0;
			# what is given of it: to the last sound as loud as the
			# talker, and the end of a word after; ended by quiet, to
			# the last speech (nobody else was talking)
			if(still >= Pausequiet * Micchunk && nspoke > nkeep)
				nkeep = nspoke;
			if(nheld > nkeep + Pausetail * Micchunk)
				nheld = nkeep + Pausetail * Micchunk;
			if(nheld > 0)
				sys->write(afd, held, nheld);
			nheld = 0;
			# why, in ms, for whoever asks what happened (ctl)
			micended = sys->sprint("pause said %d open %d quiet %d voice %d voiced %d taken %d",
				said, total / Micchunk * 20, quiet / Micchunk * 20, v.voice, v.voiced, taken);
			pausec <-= (seq, said);
		}
	}
}

#
# listen: the engine's text
#

starttext()
{
	pidc := chan of int;
	spawn textproc(pidc);
	textpid = <-pidc;
}

textproc(pidc: chan of int)
{
	pidc <-= sys->pctl(0, nil);
	buf := array[8192] of byte;
	cut := 0;	# bytes of a character that a read's end cut
	for(;;){
		fd := sys->open(engine + "/text", Sys->OREAD);
		if(fd == nil){
			sys->sleep(500);
			continue;
		}
		part := "";
		cut = 0;
		while((n := sys->read(fd, buf[cut:], len buf - cut)) > 0){
			whole := sys->utfbytes(buf, cut + n);
			part += string buf[0:whole];
			buf[0:] = buf[whole:cut + n];
			cut += n - whole;
			for(;;){
				i := 0;
				while(i < len part && part[i] != '\n')
					i++;
				if(i == len part)
					break;
				if(i > 0)
					recc <-= part[0:i];
				part = part[i+1:];
			}
		}
		sys->sleep(500);	# the engine went away, or was changed
	}
}

finalwords(rec: string): string
{
	if(prefix("error ", rec))
		return "error: " + rec[6:];
	# final confidence=N words
	(nil, f) := sys->tokenize(rec, " ");
	s := "";
	for(f = tl f; f != nil; f = tl f){
		if(prefix("confidence=", hd f) && s == "")
			continue;
		if(s != "")
			s += " ";
		s += hd f;
	}
	return s;
}

#
# say: the engine's sound, played as speech
#

startspeaker()
{
	pidc := chan of int;
	spawn speaker(pidc);
	speakerpid = <-pidc;
}

speaker(pidc: chan of int)
{
	pidc <-= sys->pctl(0, nil);
	for(;;){
		text := <-sayc;
		saystart = sys->millisec();
		saylag = -1;
		spkc <-= (1, oneline(text));
		e := speak(text);
		if(e != nil)
			sys->fprint(stderr, "speech: %s\n", e);
		drained();
		spkc <-= (0, nil);
	}
}

# What is to be said is said a sentence at a time: the engine makes the
# next while this one sounds, so that a long answer in a voice that
# takes a while to make (a neural one, on a phone) begins after its
# first sentence and not after its last.
speak(text: string): string
{
	syncengine();
	# handed over one at a time, so that a maker with nothing left to
	# make has had all it made taken
	made := chan of (ref Sys->FD, string);
	fin := chan of int;
	pidc := chan of int;
	spawn maker(text, made, fin, pidc);
	makerpid = <-pidc;
	for(;;){
		t: ref Sys->FD;
		err: string;
		alt {
		(t, err) = <-made =>
			;
		fin <-= 1 =>
			# the maker was waiting for more to say, and there is none
			makerpid = 0;
			return nil;
		}
		if(err != nil){
			kill(makerpid);
			makerpid = 0;
			return err;
		}
		rate := enginerate();
		if((e := speechstream(rate)) != nil){
			kill(makerpid);
			makerpid = 0;
			return e;
		}
		buf := array[8192] of byte;
		off := big 0;
		while((n := sys->pread(t, buf, len buf, off)) > 0){
			off += big n;
			if(saylag < 0)
				saylag = sys->millisec() - saystart;
			if(sys->write(spkdata, buf, n) != n){
				kill(makerpid);
				makerpid = 0;
				return sys->sprint("speaking: %r");
			}
		}
	}
}

saystart := 0;		# when what is being said was taken up, ms
saylag := -1;		# and how long after that its first sound was given to the audio device: ctl's "saylag"
makerpid := 0;	# the process making the sentences to come, while something is said

# The sentences of text made into sound, each handed over as the one
# before begins to play.  What is written to say meanwhile is taken up
# when they run out, without a gap: an answer said as it is written,
# its first sentence before its last is known (lucibridge), is one
# flow of speech and not a string of utterances with the making of
# each between them.
maker(text: string, made: chan of (ref Sys->FD, string), fin: chan of int, pidc: chan of int)
{
	pidc <-= sys->pctl(0, nil);
	for(;;){
		# as a person would say it, not as it was written to be read
		if(spokenmod != nil)
			text = spokenmod->spoken(text);
		for(parts := sentences(text); parts != nil; parts = tl parts){
			t := sys->open(engine + "/tts", Sys->ORDWR);
			if(t == nil){
				made <-= (nil, sys->sprint("no engine at %s: %r", engine));
				return;
			}
			b := array of byte hd parts;
			if(sys->write(t, b, len b) != len b){
				made <-= (nil, sys->sprint("engine tts: %r"));
				return;
			}
			made <-= (t, nil);
		}
		alt {
		text = <-sayc =>
			;
		<-fin =>
			return;
		}
	}
}

# text cut after each sentence's end (. ! ? followed by a space), a
# sentence at least a few words long so that "Dr. Patel" and "e.g. this"
# are not said in pieces; never empty
sentences(text: string): list of string
{
	l: list of string;
	start := 0;
	for(i := 0; i < len text - 1; i++){
		c := text[i];
		if((c == '.' || c == '!' || c == '?') && (text[i+1] == ' ' || text[i+1] == '\n') && i - start >= 24){
			l = text[start:i+1] :: l;
			start = i + 2;
		}
	}
	for(j := start; j < len text; j++)
		if(text[j] != ' ' && text[j] != '\n' && text[j] != '\t'){
			l = text[start:] :: l;
			break;
		}
	if(l == nil)
		l = text :: nil;
	r: list of string;
	for(; l != nil; l = tl l)
		r = hd l :: r;
	# The first thing said is what the listener waits for, and a voice
	# that takes as long to make a sentence as to say it (a neural one
	# on a phone: 2.5 and 4.8 s before any sound, 2026-12-12) is waited
	# for through the whole of its first sentence.  A long first
	# sentence is begun at its first comma, where a speaker breathes.
	first := hd r;
	if(len first > Firstlong){
		for(k := Firstmin; k < len first - Firstmin && k <= Firstmax; k++)
			if((first[k] == ',' || first[k] == ';' || first[k] == ':') && first[k+1] == ' '){
				r = first[0:k+1] :: first[k+2:] :: tl r;
				break;
			}else if(first[k] == ' ' && (first[k+1] == '(' || first[k+1] == 16r2014 || first[k+1] == 16r2013)){
				# or before a parenthesis or a dash
				r = first[0:k] :: first[k+1:] :: tl r;
				break;
			}
	}
	return r;
}

# the engine's sound's rate, from its ctl
enginerate(): int
{
	(s, nil) := readfile(engine + "/ctl");
	(nil, l) := sys->tokenize(s, "\n");
	rate := 16000;
	for(; l != nil; l = tl l){
		(n, f) := sys->tokenize(hd l, " ");
		if(n == 2 && hd f == "ttsrate")	# a voice's own, where it differs
			return int hd tl f;
		if(n == 2 && hd f == "rate")
			rate = int hd tl f;
	}
	return rate;
}

# the speech stream, in the engine's format; kept open between utterances
speechstream(rate: int): string
{
	if(spkdata != nil && rate == spkrate)
		return nil;
	if(spkctl == nil){
		(c, dir) := newstream();
		if(c == nil)
			return sys->sprint("no audio device: %r");
		spkdata = sys->open(dir + "/data", Sys->OWRITE);
		if(spkdata == nil)
			return sys->sprint("speech stream: %r");
		spkctl = c;
	}
	if(sys->fprint(spkctl, "out rate %d chans 1 bits 16 enc pcm", rate) < 0)
		return sys->sprint("speech stream format: %r");
	sys->fprint(spkctl, "role speech");	# a line that has no roles says no
	spkrate = rate;
	return nil;
}

# until the speech stream has played what it holds
drained()
{
	if(spkctl == nil)
		return;
	b := array[512] of byte;
	for(i := 0; i < 600; i++){	# a minute at most
		n := sys->pread(spkctl, b, len b, big 0);
		if(n <= 0)
			return;
		(nil, l) := sys->tokenize(string b[0:n], "\n");
		for(; l != nil; l = tl l){
			(k, f) := sys->tokenize(hd l, " ");
			if(k == 2 && hd f == "queued" && int hd tl f == 0)
				return;
		}
		sys->sleep(100);
	}
}

docancel()
{
	# the queue, then what is playing
	for(;;) alt {
	<-sayc =>
		;
	* =>
		kill(speakerpid);
		if(makerpid != 0){
			kill(makerpid);
			makerpid = 0;
		}
		if(spkctl != nil)
			sys->fprint(spkctl, "out flush");
		speaking = 0;
		speaktext = nil;
		startspeaker();
		return;
	}
}

#
# chime: earcons, synthesised here, as a stream with the role tone
#

chimeproc()
{
	fd: ref Sys->FD;
	ctl: ref Sys->FD;
	for(;;){
		c := <-chimec;
		if(fd == nil){
			dir: string;
			(ctl, dir) = newstream();
			if(ctl == nil)
				continue;
			if(sys->fprint(ctl, "out rate %d chans 1 bits 16 enc pcm", Micrate) < 0)
				continue;
			sys->fprint(ctl, "role tone");
			fd = sys->open(dir + "/data", Sys->OWRITE);
			if(fd == nil)
				continue;
		}
		b: array of byte;
		case c {
		"start" =>	b = cat(beep(660.0, 70), beep(880.0, 90));
		"stop" =>	b = cat(beep(880.0, 70), beep(660.0, 90));
		"done" =>	b = beep(880.0, 120);
		"error" =>	b = cat(beep(330.0, 120), beep(262.0, 180));
		}
		sys->write(fd, b, len b);
	}
}

beep(hz: real, ms: int): array of byte
{
	n := Micrate * ms / 1000;
	b := array[2*n] of byte;
	fade := Micrate * 8 / 1000;
	for(i := 0; i < n; i++){
		g := 1.0;
		if(i < fade)
			g = real i / real fade;
		else if(n - i < fade)
			g = real (n - i) / real fade;
		v := int (6000.0 * g * math->sin(2.0 * Math->Pi * hz * real i / real Micrate));
		b[2*i] = byte v;
		b[2*i+1] = byte (v >> 8);
	}
	return b;
}

cat(a, b: array of byte): array of byte
{
	c := array[len a + len b] of byte;
	c[0:] = a;
	c[len a:] = b;
	return c;
}

#
# the readers
#

talker(fid: int): ref Talker
{
	for(l := talkers; l != nil; l = tl l)
		if((hd l).fid == fid)
			return hd l;
	t := ref Talker(fid, nil, nil);
	talkers = t :: talkers;
	return t;
}

droptalker(fid: int)
{
	n: list of ref Talker;
	for(l := talkers; l != nil; l = tl l)
		if((hd l).fid != fid)
			n = hd l :: n;
	talkers = n;
}

telltalker(t: ref Talker)
{
	st := talkstate();
	if(t.rc == nil || t.told == st)
		return;
	t.told = st;
	t.rc <-= (array of byte (st + "\n"), nil);
	t.rc = nil;
}

# on or off, and asked while an agent waits to hear the user: what a
# microphone indicator shows
talkstate(): string
{
	s := onoff(talking);
	if(asking())
		s += " asked";
	if(standby && openline)
		s += " line";
	else if(standby)
		s += " wake";
	return s;
}

asking(): int
{
	n := 0;
	for(l := hearers; l != nil; l = tl l)
		if((hd l).ask && (hd l).waiting)
			n++;
	return n;
}

telltalkers()
{
	for(l := talkers; l != nil; l = tl l)
		telltalker(hd l);
}

listener(fid: int): ref Listener
{
	for(l := listeners; l != nil; l = tl l)
		if((hd l).fid == fid)
			return hd l;
	r := ref Listener(fid, nil, nil, 0);
	listeners = r :: listeners;
	return r;
}

droplistener(fid: int)
{
	n: list of ref Listener;
	for(l := listeners; l != nil; l = tl l)
		if((hd l).fid != fid)
			n = hd l :: n;
	listeners = n;
}

answerlistener(r: ref Listener)
{
	if(r.rc == nil || r.queue == nil)
		return;
	b := array of byte (hd r.queue + "\n");
	r.queue = tl r.queue;
	if(len b > r.count)
		b = b[0:r.count];
	r.rc <-= (b, nil);
	r.rc = nil;
}

hearer(fid, isask: int): ref Hearer
{
	for(l := hearers; l != nil; l = tl l)
		if((hd l).fid == fid && (hd l).ask == isask)
			return hd l;
	h := ref Hearer(fid, isask, 0, 0, nil, 0, nil);
	hearers = h :: hearers;
	return h;
}

drophearer(fid, isask: int)
{
	n: list of ref Hearer;
	for(l := hearers; l != nil; l = tl l)
		if((hd l).fid != fid || (hd l).ask != isask)
			n = hd l :: n;
	hearers = n;
	if(heartalk && n == nil){
		talkoff("the hearer went");
		heartalk = 0;
	}
	telltalkers();
}

answerhearer(h: ref Hearer)
{
	if(h.rc == nil || h.waiting)
		return;
	h.rc <-= (array of byte h.words, nil);
	h.rc = nil;
	h.done = 1;
}

hearlimit(fid, isask, ms: int)
{
	sys->sleep(ms);
	hearendc <-= (fid, isask);
}

#
# odds and ends
#

word(s: string): string
{
	(nil, f) := sys->tokenize(s, " \t\n");
	if(f == nil)
		return nil;
	return hd f;
}

oneline(s: string): string
{
	for(i := 0; i < len s; i++)
		if(s[i] == '\n')
			s[i] = ' ';
	return s;
}

onoff(b: int): string
{
	if(b)
		return "on";
	return "off";
}

prefix(p, s: string): int
{
	return len s >= len p && s[0:len p] == p;
}

append(l: list of string, s: string): list of string
{
	if(l == nil)
		return s :: nil;
	return hd l :: append(tl l, s);
}

slice(b: array of byte, off: int): array of byte
{
	if(off >= len b)
		return nil;
	return b[off:];
}

readfile(f: string): (string, string)
{
	fd := sys->open(f, Sys->OREAD);
	if(fd == nil)
		return (nil, sys->sprint("%s: %r", f));
	s := "";
	buf := array[8192] of byte;
	part := 0;	# bytes of a character that a read's end cut
	while((n := sys->read(fd, buf[part:], len buf - part)) > 0) {
		whole := sys->utfbytes(buf, part + n);
		s += string buf[0:whole];
		buf[0:] = buf[whole:part + n];
		part += n - whole;
	}
	return (s, nil);
}

kill(pid: int)
{
	if(pid < 0)
		return;
	fd := sys->open("/prog/" + string pid + "/ctl", Sys->OWRITE);
	if(fd != nil)
		sys->fprint(fd, "kill");
}
