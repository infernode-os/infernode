implement Fontprobe;

#
# What tools/cmdfuzz's fonts.py asks of the font readers.  Not a test.
#
#	fontprobe brotli file	what it decodes to, in file.out
#	fontprobe woff2 file	the font it packs, in file.ttf, then used as below
#	fontprobe ttf|cff|t1 file	open it, print its glyphs, em, ascent and
#		descent and, for each character it has below 0x250, the glyph and
#		its advance in font units, then draw glyphs and shape a run
#

include "sys.m";
	sys: Sys;

include "draw.m";
	draw: Draw;
	Display, Image, Point, Rect: import draw;

include "brotli.m";

include "woff2.m";

include "outlinefont.m";
	outline: OutlineFont;
	Face: import outline;

Fontprobe: module
{
	init:	fn(nil: ref Draw->Context, args: list of string);
};

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	draw = load Draw Draw->PATH;
	args = tl args;
	if(len args != 2){
		sys->fprint(sys->fildes(2), "usage: fontprobe brotli|woff2|ttf|cff|t1 file\n");
		raise "fail:usage";
	}
	what := hd args;
	name := hd tl args;
	data := readfile(name);
	case what {
	"brotli" =>
		brotli := load Brotli Brotli->PATH;
		(out, err) := brotli->decompressmax(data, 4*1024*1024);
		if(err != nil)
			sys->print("refused: %s\n", err);
		else
			writefile(name + ".out", out);
		return;
	"woff2" =>
		woff2 := load Woff2 Woff2->PATH;
		(out, err) := woff2->decode(data);
		if(out == nil){
			sys->print("refused: %s\n", err);
			return;
		}
		writefile(name + ".ttf", out);
		data = out;
		what = "ttf";
	}
	outline = load OutlineFont OutlineFont->PATH;
	display := Display.allocate(nil);
	outline->init(display);
	(f, err) := outline->open(data, what);
	if(f == nil){
		sys->print("refused: %s\n", err);
		return;
	}
	sys->print("font %d %d %d %d\n", f.nglyphs, f.upem, f.ascent, f.descent);
	run: list of int;
	for(c := 16r20; c < 16r250; c++){
		g := f.lookup(c);
		if(g < 0)
			continue;
		if(len run < 40)
			run = g :: run;
		sys->print("%d %d %d\n", c, g, int (f.advance(g, real f.upem)));
	}
	use(f, run, display);
	axes := outline->axes(f);
	if(axes != nil){
		vals: list of (string, real);
		for(; axes != nil; axes = tl axes){
			(tag, lo, nil, hi) := hd axes;
			vals = (tag, (lo + hi) / 2.0) :: vals;
		}
		v := outline->vary(f, vals);
		if(v != nil)
			use(v, run, display);
	}
	f.close();
	sys->print("done\n");
}

use(f: ref Face, run: list of int, display: ref Display)
{
	im: ref Image;
	if(display != nil)
		im = display.newimage(((0, 0), (64, 64)), draw->GREY8, 0, draw->White);
	step := 1;
	if(f.nglyphs > 120)
		step = f.nglyphs / 120;
	for(g := -1; g <= f.nglyphs; g += step){
		f.advance(g, 12.0);
		f.vadvance(g, 12.0);
		f.ymax(g);
		f.glyphname(g);
		f.kern(g, g+1);
		f.markanchor(g, g+1);
		f.cidtogid(g);
		outline->ligwith(f, g);
		if(im != nil){
			f.drawglyph(g, 20.0, im, (10, 40), display.black);
			f.drawglyphm(g, array[] of {0.02, 0.01, -0.01, 0.02}, im, 10.0, 20.0, display.black);
		}
	}
	for(g = 16rfffe; g < 16r10001; g++)
		f.advance(g, 12.0);
	f.namedgid("A");
	f.xmetrics();
	f.sxheight();
	f.metrics(13.0);
	a := array[len run] of int;
	for(i := 0; run != nil; run = tl run)
		a[i++] = hd run;
	feats := "liga" :: "clig" :: "init" :: "calt" :: "smcp" :: "salt" :: "ccmp" :: nil;
	f.ligatures(a, feats);
	vals: list of (string, int);
	for(; feats != nil; feats = tl feats){
		f.hasfeature(hd feats);
		if(len a > 0)
			f.subst(hd feats, a[0]);
		vals = (hd feats, 1) :: vals;
	}
	f.substitute(a, vals, "latn", nil, "k");
	f.substitute(a, vals, nil, nil, "l");
}

readfile(name: string): array of byte
{
	fd := sys->open(name, Sys->OREAD);
	(nil, d) := sys->fstat(fd);
	b := array[int d.length] of byte;
	n := sys->readn(fd, b, len b);
	if(n < 0)
		n = 0;
	return b[0:n];
}

writefile(name: string, b: array of byte)
{
	fd := sys->create(name, Sys->OWRITE, 8r666);
	if(len b > 0 && sys->write(fd, b, len b) != len b)
		sys->print("write: %r\n");
}
