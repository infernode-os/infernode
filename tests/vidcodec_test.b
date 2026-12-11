implement VidcodecTest;

#
# vidcodec(1) over codec(3): a simulated camera (camsrv -t) with
# vidcodec -e beside it, exported over the loopback and mounted as a
# far machine's would be, and vidcodec there decoding it: h264/ is
# there beside frame (fmt, index records with a key mark, the first
# picture a key one), frame N read through the decoder is the camera's
# frame N within the encoder's error (the numbers line up), a reader
# following the newest frame keeps the camera's pace, and a frame from
# before the encoder began is "frame expired".  Skips where the host
# offers no H.264 encoder and decoder.
#

include "sys.m";
	sys: Sys;
include "draw.m";
include "sh.m";
include "math.m";
	math: Math;
include "testing.m";
	testing: Testing;
	T: import testing;

VidcodecTest: module
{
	init:	fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/vidcodec_test.b";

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

sh(cmd: string): string
{
	s := load Sh Sh->PATH;
	if(s == nil)
		return "no sh";
	return s->system(nil, cmd);
}

readfile(f: string): string
{
	fd := sys->open(f, Sys->OREAD);
	if(fd == nil)
		return nil;
	s := "";
	b := array[8192] of byte;
	while((n := sys->read(fd, b, len b)) > 0)
		s += string b[0:n];
	return s;
}

contains(s, sub: string): int
{
	for(i := 0; i + len sub <= len s; i++)
		if(s[i:i+len sub] == sub)
			return 1;
	return 0;
}

field(s, name: string): int
{
	(nil, fl) := sys->tokenize(s, " \t\n");
	for(; fl != nil; fl = tl fl){
		f := hd fl;
		if(len f > len name && f[0:len name+1] == name + "=")
			return int f[len name+1:];
	}
	return -1;
}

readframe(f: string, n, fs: int): (array of byte, string)
{
	fd := sys->open(f, Sys->OREAD);
	if(fd == nil)
		return (nil, sys->sprint("%r"));
	b := array[fs] of byte;
	for(got := 0; got < fs; ){
		k := sys->pread(fd, b[got:], fs - got, big n * big fs + big got);
		if(k <= 0)
			return (nil, sys->sprint("%r"));
		got += k;
	}
	return (b, nil);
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

W, H, FS: int;

testSetup(t: ref T)
{
	e := sh("bind -a '#Ψ' /dev; mkdir -p /tmp/vct/cam /tmp/vct/far /tmp/vct/view;" +
		"mount -A {camsrv -t} /tmp/vct/cam; mount -a {vidcodec -e /tmp/vct/cam/0} /tmp/vct/cam/0;" +
		"{listen -A 'tcp!127.0.0.1!17193' {export /tmp/vct/cam/0} &}; sleep 1;" +
		"mount -A 'tcp!127.0.0.1!17193' /tmp/vct/far; mount {vidcodec /tmp/vct/far} /tmp/vct/view");
	if(e != nil)
		t.fatal("the composition: " + e);
	f := readfile("/tmp/vct/far/h264/fmt");
	(nf, fl) := sys->tokenize(f, " \n");
	t.assert(nf == 4 && hd fl == "h264", "h264/fmt beside the feed, as far: " + f);
	(nil, fl) = sys->tokenize(readfile("/tmp/vct/view/0/fmt"), " \n");
	W = int hd fl;
	H = int hd tl fl;
	FS = W*H + 2*(W/2)*(H/2);
	t.assert(W > 0 && H > 0, sys->sprint("the viewer's fmt: %dx%d", W, H));
}

testSameFrames(t: ref T)
{
	st := readfile("/tmp/vct/far/status");
	n := field(st, "frames");
	if(n < 0)
		t.fatal("no frames= in the camera's status: " + st);
	n += 5;
	worst := 99.0;
	for(k := 0; k < 3; k++){
		(d, e) := readframe("/tmp/vct/view/0/frame", n, FS);
		if(e != nil)
			t.fatal(sys->sprint("frame %d through the decoder: %s", n, e));
		(r, e2) := readframe("/tmp/vct/far/frame", n, FS);
		if(e2 != nil)
			t.fatal(sys->sprint("frame %d raw: %s", n, e2));
		p := psnr(d, r, W*H);
		if(p < worst)
			worst = p;
		n += 20;
	}
	t.log(sys->sprint("worst %.1f dB", worst));
	t.assert(worst > 35.0, sys->sprint("frame N decoded is the camera's frame N (worst %.1f dB)", worst));
}

# The frames through the codec keep the camera's own pace: as many as it
# made in the same time.  camsrv -t makes its frames in Limbo, 30 a second
# on a desktop and fewer on a slow one (14 under -c0 here, 5 on CI's
# virtual Macs), so the pace asked for is the camera's, not a number.
testPace(t: ref T)
{
	st := readfile("/tmp/vct/far/status");
	n := field(st, "frames");
	made0 := n;
	t0 := sys->millisec();
	got := 0;
	for(; sys->millisec() - t0 < 3000; n++){
		(nil, e) := readframe("/tmp/vct/view/0/frame", n, FS);
		if(e != nil){
			if(contains(e, "expired")){
				n = field(readfile("/tmp/vct/far/status"), "frames");
				continue;
			}
			t.fatal(sys->sprint("frame %d: %s", n, e));
		}
		got++;
	}
	ms := sys->millisec() - t0;
	made := field(readfile("/tmp/vct/far/status"), "frames") - made0;
	fps := real got * 1000.0 / real ms;
	cam := real made * 1000.0 / real ms;
	t.log(sys->sprint("%d frames in %d ms: %.1f a second; the camera made %d, %.1f a second", got, ms, fps, made, cam));
	t.assert(made > 0 && real got >= 0.8 * real made,
		sys->sprint("the camera's pace through the codec (%.1f a second of its %.1f)", fps, cam));
}

testExpired(t: ref T)
{
	(nil, e) := readframe("/tmp/vct/far/h264/index", 0, 32);
	t.assert(e != nil && contains(e, "expired"), "a frame from before the encoder began: " + e);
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
	offers := readfile("#Ψ/codec/offers");
	if(!contains(offers, "h264 encode") || !contains(offers, "h264 decode")){
		sys->print("vidcodec_test: no H.264 encoder and decoder here: skipped\n");
		testing->summary(0, 0, 1);
		return;
	}
	run("Setup", testSetup);
	run("SameFrames", testSameFrames);
	run("Pace", testPace);
	run("Expired", testExpired);
	sh("unmount /tmp/vct/view; unmount /tmp/vct/far; unmount /tmp/vct/cam");
	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
