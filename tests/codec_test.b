implement CodecTest;

#
# codec(3), the host's media hardware (#Ψ): H.264 frames made by the
# hardware's encoder from I420 the test draws (a gradient moving across
# a frame of edges), its stream read as Annex B (start codes, the
# parameter sets before the first picture, a key picture), and given
# back to the decoder: cut at random places and given whole by access
# unit (`aligned'), each frame back within the encoder's error, as many
# as went in; a frame out of `aligned' before the next is written; a
# reader that does not read holding the writer back, nothing dropped;
# a conversation's directory there while it is open and gone after;
# bad commands, sizes and codecs refused, data before a command, a
# second command.  Skips where the host offers none.
#

include "sys.m";
	sys: Sys;
include "draw.m";
include "math.m";
	math: Math;
include "testing.m";
	testing: Testing;
	T: import testing;

CodecTest: module
{
	init:	fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/codec_test.b";
DIR: con "#Ψ/codec";
W: con 320;
H: con 240;
N: con 60;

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

framesize(): int
{
	return W*H + 2*(W/2)*(H/2);
}

# frame i: edges and a gradient that moves
frame(i: int): array of byte
{
	f := array[framesize()] of byte;
	for(y := 0; y < H; y++)
		for(x := 0; x < W; x++){
			v := (x + 3*i) & 16rFF;
			if(((x/40) + (y/40)) & 1)
				v = 255 - v;
			f[y*W + x] = byte v;
		}
	u := W*H;
	for(y = 0; y < H/2; y++)
		for(x = 0; x < W/2; x++){
			f[u + y*(W/2) + x] = byte (64 + y);
			f[u + (W/2)*(H/2) + y*(W/2) + x] = byte (192 - x/2);
		}
	return f;
}

psnr(a, b: array of byte, n: int): real
{
	s := 0.0;
	for(i := 0; i < n; i++){
		d := real (int a[i] - int b[i]);
		s += d*d;
	}
	if(s == 0.0)
		return 99.0;
	return 10.0 * math->log10(255.0*255.0 / (s / real n));
}

Conv: adt {
	dir:	string;
	ctl:	ref Sys->FD;
	data:	ref Sys->FD;
};

newconv(t: ref T): ref Conv
{
	ctl := sys->open(DIR + "/clone", Sys->ORDWR);
	if(ctl == nil)
		t.fatal(sys->sprint("clone: %r"));
	b := array[32] of byte;
	n := sys->read(ctl, b, len b);
	if(n <= 0)
		t.fatal(sys->sprint("clone's ctl read: %r"));
	(nil, l) := sys->tokenize(string b[0:n], " \n");
	dir := DIR + "/" + hd l;
	data := sys->open(dir + "/data", Sys->ORDWR);
	if(data == nil)
		t.fatal(sys->sprint("%s/data: %r", dir));
	return ref Conv(dir, ctl, data);
}

cmd(c: ref Conv, s: string): string
{
	b := array of byte s;
	if(sys->write(c.ctl, b, len b) != len b)
		return sys->sprint("%r");
	return nil;
}

# everything data gives until its end
readall(fd: ref Sys->FD, r: chan of array of byte)
{
	all := array[0] of byte;
	buf := array[65536] of byte;
	while((n := sys->read(fd, buf, len buf)) > 0){
		a := array[len all + n] of byte;
		a[0:] = all;
		a[len all:] = buf[0:n];
		all = a;
	}
	r <-= all;
}

# frames read whole until data's end
readframes(fd: ref Sys->FD, r: chan of list of array of byte)
{
	fs := framesize();
	l: list of array of byte;
	for(;;){
		f := array[fs] of byte;
		for(o := 0; o < fs; ){
			n := sys->read(fd, f[o:], fs - o);
			if(n <= 0){
				rl: list of array of byte;
				for(; l != nil; l = tl l)
					rl = hd l :: rl;
				r <-= rl;
				return;
			}
			o += n;
		}
		l = f :: l;
	}
}

stream: array of byte;
frames: array of array of byte;

encode(t: ref T)
{
	c := newconv(t);
	e := cmd(c, sys->sprint("encode h264 %d %d 30 2000000 keyint 30", W, H));
	if(e != nil)
		t.fatal("encode: " + e);
	r := chan of array of byte;
	spawn readall(c.data, r);
	frames = array[N] of array of byte;
	for(i := 0; i < N; i++)
		frames[i] = frame(i);
	t0 := sys->millisec();
	for(i = 0; i < N; i++){
		# a frame in two writes, to show writes need not be frames
		h := len frames[i] / 3;
		if(sys->write(c.data, frames[i][0:h], h) != h || sys->write(c.data, frames[i][h:], len frames[i] - h) != len frames[i] - h)
			t.fatal(sys->sprint("frame %d: %r", i));
	}
	if((e = cmd(c, "eof")) != nil)
		t.fatal("eof: " + e);
	stream = <-r;
	ms := sys->millisec() - t0;
	t.log(sys->sprint("%d frames of %dx%d in %d ms (%.1f ms a frame), %d bytes of stream (%d bits a frame)", N, W, H, ms, real ms / real N, len stream, len stream * 8 / N));
	t.assert(len stream > 1000 && len stream < N * framesize() / 10, sys->sprint("a stream of %d bytes, much smaller than the frames", len stream));
	t.assert(len stream >= 4 && int stream[0] == 0 && int stream[1] == 0 && int stream[2] == 0 && int stream[3] == 1, "it begins with a start code");
	types := array[32] of {* => 0};
	for(i = 0; i+3 < len stream; i++)
		if(int stream[i] == 0 && int stream[i+1] == 0 && int stream[i+2] == 1)
			types[int stream[i+3] & 16r1F]++;
	t.assert(types[7] >= 1 && types[8] >= 1, sys->sprint("its parameter sets (%d SPS, %d PPS)", types[7], types[8]));
	t.assert(types[5] >= 2, sys->sprint("key pictures, one every 30 frames (%d)", types[5]));
	t.assert(types[1] + types[5] >= N, sys->sprint("a slice for every frame (%d)", types[1] + types[5]));
}

decodecheck(t: ref T, got: list of array of byte, what: string)
{
	t.asserteq(len got, N, what + ": as many frames as went in");
	worst := 99.0;
	i := 0;
	for(; got != nil && i < N; got = tl got){
		p := psnr(hd got, frames[i], W*H);
		if(p < worst)
			worst = p;
		i++;
	}
	t.log(sys->sprint("%s: worst frame %.1f dB", what, worst));
	t.assert(worst > 30.0, sys->sprint("%s: each frame within the encoder's error (worst %.1f dB)", what, worst));
}

testEncode(t: ref T)
{
	encode(t);
}

testDecodePieces(t: ref T)
{
	if(stream == nil)
		t.skip("no stream");
	c := newconv(t);
	if((e := cmd(c, sys->sprint("decode h264 %d %d", W, H))) != nil)
		t.fatal("decode: " + e);
	r := chan of list of array of byte;
	spawn readframes(c.data, r);
	# pieces of 1 to 3000 bytes, cut anywhere
	seed := 7;
	for(o := 0; o < len stream; ){
		seed = (seed * 1103515245 + 12345) & 16r7FFFFFFF;
		k := 1 + seed % 3000;
		if(o + k > len stream)
			k = len stream - o;
		if(sys->write(c.data, stream[o:o+k], k) != k)
			t.fatal(sys->sprint("stream at %d: %r", o));
		o += k;
	}
	cmd(c, "eof");
	decodecheck(t, <-r, "cut anywhere");
}

# the access units of the stream: one begins, once a picture has been
# seen, at an access unit delimiter, SEI or parameter set, or at a slice
# whose first_mb_in_slice is 0 (the first bit after the unit's header)
units(): list of array of byte
{
	l: list of array of byte;
	start := -1;
	vcl := 0;
	for(i := 0; i+4 < len stream; i++){
		if(!(int stream[i] == 0 && int stream[i+1] == 0 && int stream[i+2] == 1))
			continue;
		ty := int stream[i+3] & 16r1F;
		s := i;
		if(s > 0 && int stream[s-1] == 0)
			s--;
		isvcl := ty == 1 || ty == 5;
		if(start < 0)
			start = s;
		else if(vcl && (ty == 6 || ty == 7 || ty == 8 || ty == 9 || isvcl && (int stream[i+4] & 16r80))){
			l = stream[start:s] :: l;
			start = s;
			vcl = 0;
		}
		if(isvcl)
			vcl = 1;
		i += 2;
	}
	if(start >= 0)
		l = stream[start:] :: l;
	r: list of array of byte;
	for(; l != nil; l = tl l)
		r = hd l :: r;
	return r;
}

testDecodeAligned(t: ref T)
{
	if(stream == nil)
		t.skip("no stream");
	c := newconv(t);
	if((e := cmd(c, sys->sprint("decode h264 %d %d aligned", W, H))) != nil)
		t.fatal("decode: " + e);
	us := units();
	t.asserteq(len us, N, "the stream's access units");
	fs := framesize();
	got: list of array of byte;
	n := 0;
	for(; us != nil; us = tl us){
		u := hd us;
		if(sys->write(c.data, u, len u) != len u)
			t.fatal(sys->sprint("unit %d: %r", n));
		# the frame is there before the next unit is written
		f := array[fs] of byte;
		for(o := 0; o < fs; ){
			k := sys->read(c.data, f[o:], fs - o);
			if(k <= 0)
				t.fatal(sys->sprint("frame %d not given after its unit: %r", n));
			o += k;
		}
		got = f :: got;
		n++;
	}
	rl: list of array of byte;
	for(; got != nil; got = tl got)
		rl = hd got :: rl;
	decodecheck(t, rl, "a unit a write");
}

testBackpressure(t: ref T)
{
	if(stream == nil)
		t.skip("no stream");
	c := newconv(t);
	if((e := cmd(c, sys->sprint("decode h264 %d %d aligned", W, H))) != nil)
		t.fatal("decode: " + e);
	# write every unit with nobody reading: the writer is held, not refused
	done := chan of int;
	spawn writeunits(c, units(), done);
	sys->sleep(1500);
	st := readfile(c.dir + "/status");
	t.log(st);
	alt {
	<-done =>
		t.error("all written with nothing read: the frames were dropped or queued without limit");
	* =>
		;
	}
	r := chan of list of array of byte;
	spawn readframes(c.data, r);
	<-done;
	cmd(c, "eof");
	got := <-r;
	t.asserteq(len got, N, "every frame, once a reader came");
	t.assert(contains(readfile(c.dir + "/status"), "dropped 0"), "none dropped");
}

writeunits(c: ref Conv, us: list of array of byte, done: chan of int)
{
	for(; us != nil; us = tl us)
		sys->write(c.data, hd us, len hd us);
	done <-= 1;
}

# An access unit of one-byte slices, each after a three-byte start
# code: the bridge that gives each a four-byte length has a byte more
# to write for every four it read, and overran its buffer of the
# input's length (emu's heap).  Whatever is made of such a unit, the
# device goes on working: a good stream decodes after it.
testOneByteSlices(t: ref T)
{
	c := newconv(t);
	if((e := cmd(c, sys->sprint("decode h264 %d %d aligned", W, H))) != nil)
		t.fatal("decode: " + e);
	nslices := 256*1024;
	au := array[4*nslices] of byte;
	for(i := 0; i < nslices; i++){
		au[4*i] = byte 0;
		au[4*i+1] = byte 0;
		au[4*i+2] = byte 1;
		au[4*i+3] = byte 16r21;	# a non-IDR slice's first byte
	}
	for(i = 0; i < 4; i++)
		sys->write(c.data, au, len au);	# taken or refused: either
	c = nil;
	if(stream == nil)
		return;
	c = newconv(t);
	if((e = cmd(c, sys->sprint("decode h264 %d %d aligned", W, H))) != nil)
		t.fatal("decode after it: " + e);
	r := chan of list of array of byte;
	spawn readframes(c.data, r);
	done := chan of int;
	spawn writeunits(c, units(), done);
	<-done;
	cmd(c, "eof");
	t.asserteq(len <-r, N, "every frame of a good stream after it");
}

# each frame's stream is out before the next frame is written; a read
# gives one picture's, however many are queued
testOneByOne(t: ref T)
{
	if(frames == nil)
		t.skip("no frames");
	c := newconv(t);
	if((e := cmd(c, sys->sprint("encode h264 %d %d 30 2000000", W, H))) != nil)
		t.fatal("encode: " + e);
	buf := array[256*1024] of byte;
	worst := 0;
	for(i := 0; i < 10; i++){
		t0 := sys->millisec();
		if(sys->write(c.data, frames[i], len frames[i]) != len frames[i])
			t.fatal(sys->sprint("frame %d: %r", i));
		n := sys->read(c.data, buf, len buf);
		if(n <= 0)
			t.fatal(sys->sprint("frame %d's stream: %r", i));
		if(sys->millisec() - t0 > worst)
			worst = sys->millisec() - t0;
		# a picture's stream ends with its slices; another read would wait
		t.assert(pictures(buf[0:n]) == 1, sys->sprint("frame %d: its own picture, one (%d)", i, pictures(buf[0:n])));
	}
	t.log(sys->sprint("a frame written to its stream read: at most %d ms", worst));
	# two frames written before a read: a read still gives one picture
	for(i = 10; i < 12; i++)
		sys->write(c.data, frames[i], len frames[i]);
	sys->sleep(200);
	for(i = 10; i < 12; i++){
		n := sys->read(c.data, buf, len buf);
		t.assert(n > 0 && pictures(buf[0:n]) == 1, sys->sprint("with two queued, a read gives one picture (%d)", pictures(buf[0:n])));
	}
}

# the pictures in a stream: slices whose first_mb_in_slice is 0 (its
# ue(v) a single 1 bit).  A picture may be in several slices: Intel
# Macs' software encoder makes two of each
pictures(b: array of byte): int
{
	n := 0;
	for(i := 0; i+4 < len b; i++)
		if(int b[i] == 0 && int b[i+1] == 0 && int b[i+2] == 1){
			ty := int b[i+3] & 16r1F;
			if((ty == 1 || ty == 5) && (int b[i+4] & 16r80))
				n++;
		}
	return n;
}

# noise at a low rate: every frame still comes out (a rate control that
# drops frames to keep the rate gave 15 of 30)
testNoDrops(t: ref T)
{
	c := newconv(t);
	if((e := cmd(c, sys->sprint("encode h264 %d %d 30 200000", W, H))) != nil)
		t.fatal("encode: " + e);
	r := chan of array of byte;
	spawn readall(c.data, r);
	seed := 1;
	f := array[framesize()] of byte;
	for(i := 0; i < 30; i++){
		for(j := 0; j < len f; j++){
			seed = (seed * 1103515245 + 12345) & 16r7FFFFFFF;
			f[j] = byte (seed >> 16);
		}
		if(sys->write(c.data, f, len f) != len f)
			t.fatal(sys->sprint("frame %d: %r", i));
	}
	cmd(c, "eof");
	s := <-r;
	t.asserteq(pictures(s), 30, "a picture for each of 30 frames of noise at 200 kbit/s");
}

testDirs(t: ref T)
{
	c := newconv(t);
	(ok, nil) := sys->stat(c.dir);
	t.asserteq(ok, 0, "the conversation's directory while open");
	d := c.dir;
	c = nil;
	# the descriptors go with the last reference
	sys->sleep(100);
	(ok, nil) = sys->stat(d);
	t.assert(ok < 0, "and gone when closed");
}

testRefusals(t: ref T)
{
	c := newconv(t);
	b := array[16] of byte;
	t.assert(sys->write(c.data, b, len b) < 0, "data before a command refused");
	for(l := list of {
		"encode h264 15 240 30 2000000",
		"encode h264 321 240 30 2000000",
		"encode h264 320 240 0 2000000",
		"encode h264 320 240 30 5",
		"encode vp9 320 240 30 2000000",
		"encode h264 320 240 30 2000000 keyint 0",
		"encode h264 320 240 30 2000000 colour red",
		"decode h264 320 240 sideways",
		"decode h264 320",
		"transcode",
	}; l != nil; l = tl l)
		t.assert(cmd(c, hd l) != nil, "refused: " + hd l);
	t.assertnil(cmd(c, "decode h264 320 240"), "a good command");
	t.assert(cmd(c, "decode h264 320 240") != nil, "a second refused");
}

readfile(f: string): string
{
	fd := sys->open(f, Sys->OREAD);
	if(fd == nil)
		return nil;
	b := array[1024] of byte;
	n := sys->read(fd, b, len b);
	if(n <= 0)
		return nil;
	return string b[0:n];
}

contains(s, sub: string): int
{
	for(i := 0; i + len sub <= len s; i++)
		if(s[i:i+len sub] == sub)
			return 1;
	return 0;
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	math = load Math Math->PATH;
	testing = load Testing Testing->PATH;
	testing->init();
	for(; args != nil; args = tl args)
		if(hd args == "-v")
			testing->verbose(1);
	offers := readfile(DIR + "/offers");
	if(!contains(offers, "h264 encode") || !contains(offers, "h264 decode")){
		sys->print("codec_test: no H.264 hardware here (%q): skipped\n", offers);
		testing->summary(0, 0, 1);
		return;
	}
	run("Encode", testEncode);
	run("DecodePieces", testDecodePieces);
	run("DecodeAligned", testDecodeAligned);
	run("Backpressure", testBackpressure);
	run("Dirs", testDirs);
	run("OneByOne", testOneByOne);
	run("NoDrops", testNoDrops);
	run("Refusals", testRefusals);
	run("OneByteSlices", testOneByteSlices);
	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
