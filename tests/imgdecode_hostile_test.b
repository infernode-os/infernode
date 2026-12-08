implement ImgdecodeHostileTest;

#
# The image decoders given images that are not what they say
# (appl/lib/read*.b through imgload(2), as Charon, Xenith and wm/view
# reach them).  An image comes from a web page, a message or a card, and
# png_hostile_test is the only test that gave a decoder bytes it did not
# expect.  Here every fixture of tests/imgload is mutated (cut short,
# bytes changed, a run of 0xff or 0x00 written over a header field, a
# piece repeated) a few hundred times by a seeded generator, and each
# result decoded:
#  - every decode ends within its deadline: a decoder that loops or
#    waits for ever on a bad image holds up the page that showed it;
#  - a decoder returns an error rather than raising: imgload and Charon
#    catch an exception, but an array bounds error or a nil dereference
#    is a decoder reading where its input does not say it may.  How many
#    each format nraise is printed with -v; MAXRAISE is what a format may
#    still do (lowered as decoders are fixed);
#  - the emulator is still answering afterwards.
# It found readpng(2) waiting for ever on an inflater that had gone: a
# file cut short in its image data, a zlib stream ending before its
# chunk, a first IDAT shorter than the zlib header (25 of 450 cut or
# changed PNGs held a decode for good); and that Charon showed nothing
# for a GIF the decoder returned with a warning (web_page_test's
# InstallGif).
#
# -seed N and -n N choose the mutations; a failure prints the seed and
# the case, which -x SEED:FIXTURE:CASE decodes alone (-w FILE writes its
# bytes there).
#

include "sys.m";
	sys: Sys;
include "draw.m";
	draw: Draw;
	Display, Image: import draw;
include "bufio.m";
	bufio: Bufio;
include "imagefile.m";
include "imgload.m";
	imgload: Imgload;
include "testing.m";
	testing: Testing;
	T: import testing;

ImgdecodeHostileTest: module
{
	init:	fn(nil: ref Draw->Context, args: list of string);
};

SRCFILE: con "/tests/imgdecode_hostile_test.b";
FIXTURES: con "/tests/imgload";
DEADLINE: con 10000;	# ms for one decode

passed := 0;
failed := 0;
skipped := 0;

display: ref Display;
seed := 1;
ncases := 150;
only := "";
wfile := "";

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

# a generator of our own, so a seed means the same cases everywhere
rstate := 0;
rnd(n: int): int
{
	rstate = (rstate * 1103515245 + 12345) & 16r7fffffff;
	if(n <= 0)
		return 0;
	return (rstate >> 8) % n;
}

readfile(path: string): array of byte
{
	fd := sys->open(path, Sys->OREAD);
	if(fd == nil)
		return nil;
	(ok, d) := sys->fstat(fd);
	if(ok < 0)
		return nil;
	a := array[int d.length] of byte;
	n := 0;
	while(n < len a){
		r := sys->read(fd, a[n:], len a - n);
		if(r <= 0)
			break;
		n += r;
	}
	return a[0:n];
}

# case k of a fixture: the same bytes for the same seed, fixture and k
mutate(orig: array of byte, k: int): array of byte
{
	rstate = seed * 7919 + k * 104729 + len orig;
	rnd(1);
	n := len orig;
	a := array[n] of byte;
	a[0:] = orig;
	case k % 6 {
	0 =>	# cut short (past the format's signature, so it is still taken for one)
		return a[0:8 + rnd(n - 8)];
	1 or 2 =>	# a few bytes changed, most in the first 256 (the headers)
		m := 1 + rnd(8);
		for(i := 0; i < m; i++){
			p := rnd(n);
			if(rnd(4) != 0 && n > 32)
				p = 8 + rnd(min(n, 256) - 8);
			a[p] = byte rnd(256);
		}
	3 =>	# a run of 0xff (a length or size that is everything)
		p := 8 + rnd(min(n, 256) - 8);
		for(i := p; i < n && i < p + 1 + rnd(4); i++)
			a[i] = byte 16rff;
	4 =>	# a run of zeros (a length, a size or a count that is nothing)
		p := 8 + rnd(min(n, 256) - 8);
		for(i := p; i < n && i < p + 1 + rnd(4); i++)
			a[i] = byte 0;
	5 =>	# a piece repeated in place of what followed it
		p := 8 + rnd(n - 8);
		l := 1 + rnd(64);
		b := array[n + l] of byte;
		b[0:] = a[0:p];
		for(i := 0; i < l; i++)
			b[p+i] = a[((p - l + i) % n + n) % n];
		b[p+l:] = a[p:];
		return b;
	}
	return a;
}

contains(s, sub: string): int
{
	for(i := 0; i + len sub <= len s; i++)
		if(s[i:i+len sub] == sub)
			return 1;
	return 0;
}

min(a, b: int): int
{
	if(a < b)
		return a;
	return b;
}

# the decode, in a process of its own: "ok", "err <text>" or "raise <text>"
decoder(fmt, name: string, data: array of byte, pidc: chan of int, rc: chan of string)
{
	pidc <-= sys->pctl(0, nil);
	r: string;
	{
		(rd, err) := imgload->reader(fmt);
		if(rd == nil){
			# PPM and Inferno images: imgload reads them itself
			(im, e) := imgload->readimagedata(data, name);
			if(im != nil)
				r = "ok";
			else
				r = "err " + e;
		}else{
			# an image with an error string is an image, the string a
			# warning (imagefile(2))
			(raw, e) := rd->read(bufio->aopen(data));
			if(raw != nil)
				r = "ok";
			else if(e != nil)
				r = "err " + e;
			else
				r = "err (none)";
			err = nil;
		}
	} exception e {
	"*" =>
		r = "raise " + e;
	}
	rc <-= r;
}

timer(c: chan of int, ms: int)
{
	sys->sleep(ms);
	c <-= 1;
}

kill(pid: int)
{
	fd := sys->open("#p/" + string pid + "/ctl", Sys->OWRITE);
	if(fd != nil)
		sys->fprint(fd, "killgrp");
}

# decode one case; "timeout" if it did not end by the deadline
decodeone(fmt, name: string, data: array of byte): string
{
	pidc := chan of int;
	rc := chan[1] of string;
	spawn decoder(fmt, name, data, pidc, rc);
	pid := <-pidc;
	tc := chan[1] of int;
	spawn timer(tc, DEADLINE);
	alt {
	r := <-rc =>
		return r;
	<-tc =>
		kill(pid);
		return "timeout";
	}
}

# nraise a format may still make out of its cases, while decoders are
# being fixed; a format not named here may make none
maxraise(fmt: string): int
{
	return 0;
}

Fixture: adt {
	name:	string;
	fmt:	string;
	data:	array of byte;
};

fixtures(t: ref T): list of ref Fixture
{
	fd := sys->open(FIXTURES, Sys->OREAD);
	if(fd == nil)
		t.fatal(sys->sprint("cannot open %s: %r", FIXTURES));
	l: list of ref Fixture;
	for(;;){
		(n, d) := sys->dirread(fd);
		if(n <= 0)
			break;
		for(i := 0; i < n; i++){
			name := d[i].name;
			data := readfile(FIXTURES + "/" + name);
			if(data == nil || len data < 16)
				continue;
			h := data;
			if(len h > 512)
				h = h[0:512];
			fmt := imgload->format(h, name);
			if(fmt == nil || fmt == "svg")	# SVG is text, and has a test of its own
				continue;
			l = ref Fixture(name, fmt, data) :: l;
		}
	}
	return l;
}

testMutated(t: ref T)
{
	fl := fixtures(t);
	if(fl == nil)
		t.fatal("no image fixtures in " + FIXTURES);
	for(; fl != nil; fl = tl fl){
		f := hd fl;
		if(only != nil && only != f.fmt && only != f.name)
			continue;
		# the fixture itself decodes, or its mutations say nothing
		# AVIF's AV1 pictures are not decoded yet: its container is
		# parsed and the fixture refused, which its mutations go through
		r := decodeone(f.fmt, f.name, f.data);
		if(r != "ok" && !(f.fmt == "avif" && contains(r, "not implemented"))){
			t.error(sys->sprint("%s: the fixture itself: %s", f.name, r));
			continue;
		}
		nraise := 0;
		errs := 0;
		oks := 0;
		first := "";
		t0 := sys->millisec();
		for(k := 0; k < ncases; k++){
			d := mutate(f.data, k);
			r = decodeone(f.fmt, f.name, d);
			if(r == "timeout"){
				t.error(sys->sprint("%s: case %d (-x %d:%s:%d) did not end in %d ms",
					f.name, k, seed, f.name, k, DEADLINE));
				continue;
			}
			if(len r >= 5 && r[0:5] == "raise"){
				nraise++;
				if(first == nil)
					first = sys->sprint("case %d (-x %d:%s:%d): %s", k, seed, f.name, k, r);
			}else if(r == "ok")
				oks++;
			else
				errs++;
		}
		t.log(sys->sprint("%s (%s): %d cases, %d decoded, %d refused, %d raised, %d ms",
			f.name, f.fmt, ncases, oks, errs, nraise, sys->millisec() - t0));
		if(nraise > maxraise(f.fmt))
			t.error(sys->sprint("%s: %d of %d cases raised (at most %d); first %s",
				f.name, nraise, ncases, maxraise(f.fmt), first));
	}
}

# after all of it, a decode and a file read still answer
testStillAnswers(t: ref T)
{
	data := readfile(FIXTURES + "/rb.png");
	if(data == nil)
		t.skip("no rb.png");
	(im, err) := imgload->readimagedata(data, "rb.png");
	t.assert(im != nil, "a good image still decodes: " + err);
}

# -x SEED:NAME:CASE: decode one case alone, printing what it gives
one(spec: string)
{
	(n, l) := sys->tokenize(spec, ":");
	if(n != 3){
		sys->fprint(sys->fildes(2), "usage: -x seed:fixture:case\n");
		raise "fail:usage";
	}
	seed = int hd l;
	name := hd tl l;
	k := int hd tl tl l;
	data := readfile(FIXTURES + "/" + name);
	h := data;
	if(len h > 512)
		h = h[0:512];
	fmt := imgload->format(h, name);
	m := mutate(data, k);
	if(wfile != nil){
		fd := sys->create(wfile, Sys->OWRITE, 8r644);
		if(fd != nil)
			sys->write(fd, m, len m);
	}
	sys->print("%s %s case %d: %s\n", name, fmt, k, decodeone(fmt, name, m));
}

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	draw = load Draw Draw->PATH;
	bufio = load Bufio Bufio->PATH;
	testing = load Testing Testing->PATH;
	imgload = load Imgload Imgload->PATH;
	if(testing == nil || bufio == nil){
		sys->fprint(sys->fildes(2), "cannot load testing or bufio: %r\n");
		raise "fail:load";
	}
	testing->init();
	if(imgload == nil){
		sys->fprint(sys->fildes(2), "cannot load imgload: %r\n");
		raise "fail:load";
	}
	display = Display.allocate(nil);
	if(display == nil){
		sys->print("SKIP: imgdecode_hostile: no display (%r)\n");
		return;
	}
	imgload->init(display);
	x := "";
	for(a := tl args; a != nil; a = tl a){
		case hd a {
		"-v" =>	testing->verbose(1);
		"-seed" =>	a = tl a; if(a != nil) seed = int hd a;
		"-n" =>	a = tl a; if(a != nil) ncases = int hd a;
		"-f" =>	a = tl a; if(a != nil) only = hd a;
		"-x" =>	a = tl a; if(a != nil) x = hd a;
		"-w" =>	a = tl a; if(a != nil) wfile = hd a;
		}
	}
	if(x != nil){
		one(x);
		return;
	}
	run("Mutated", testMutated);
	run("StillAnswers", testStillAnswers);
	if(testing->summary(passed, failed, skipped) > 0)
		raise "fail:tests failed";
}
