implement Imgprobe;

#
# What tools/cmdfuzz's images.py asks of the image decoders: each file named
# is read with the decoder imgload(2) would choose and, without -n, its pixels are
# written to the file's name with .rgba added, four bytes to a pixel, for a
# model to compare; then the file is loaded as a program loads it.  A line
# for each says its size, or why it was refused.  A decoder's processes must
# go when it answers: any left are counted.  Not a test.
#
#	imgprobe [-n] file ...
#

include "sys.m";
	sys: Sys;

include "draw.m";
	draw: Draw;
	Display, Image, Rect: import draw;

include "bufio.m";
	bufio: Bufio;
	Iobuf: import bufio;

include "imagefile.m";
	Rawimage: import RImagefile;

include "imgload.m";
	imgload: Imgload;

Imgprobe: module
{
	init:	fn(nil: ref Draw->Context, args: list of string);
};

display: ref Display;

init(nil: ref Draw->Context, args: list of string)
{
	sys = load Sys Sys->PATH;
	draw = load Draw Draw->PATH;
	bufio = load Bufio Bufio->PATH;
	imgload = load Imgload Imgload->PATH;
	if(bufio == nil || imgload == nil){
		sys->fprint(sys->fildes(2), "imgprobe: cannot load: %r\n");
		raise "fail:load";
	}
	display = Display.allocate(nil);
	imgload->init(display);
	args = tl args;
	pixels := 1;
	if(args != nil && hd args == "-n"){
		pixels = 0;
		args = tl args;
	}
	# load what the decoders load, before anything is counted
	if(display == nil)
		sys->print("no display\n");
	n0 := nprog();
	for(; args != nil; args = tl args)
		probe(hd args, pixels);
	n := 0;
	for(i := 0; i < 20; i++){
		if((n = nprog()) <= n0)
			break;
		sys->sleep(50);
	}
	if(n > n0)
		sys->print("%d processes left\n", n-n0);
}

nprog(): int
{
	fd := sys->open("/prog", Sys->OREAD);
	n := 0;
	for(;;){
		(k, nil) := sys->dirread(fd);
		if(k <= 0)
			break;
		n += k;
	}
	return n;
}

probe(name: string, pixels: int)
{
	head := array[512] of byte;
	fd := sys->open(name, Sys->OREAD);
	n := sys->readn(fd, head, len head);
	if(n < 0)
		n = 0;
	fmt := imgload->format(head[0:n], name);
	if(fmt == nil){
		sys->print("%s: no format\n", name);
		return;
	}
	(rd, err) := imgload->reader(fmt);
	if(rd != nil){
		raw: ref Rawimage;
		(raw, err) = rd->read(bufio->open(name, Sys->OREAD));
		if(raw == nil)
			sys->print("%s: %s refused: %s\n", name, fmt, err);
		else{
			sys->print("%s: %s %d %d\n", name, fmt, raw.r.dx(), raw.r.dy());
			if(err != nil)
				sys->print("%s: said %s\n", name, err);
			if(pixels)
				dump(name, raw);
		}
		raw = nil;
	}
	if(display == nil)
		return;
	(im, e) := imgload->readimage(name);
	if(im == nil)
		sys->print("%s: load refused: %s\n", name, e);
	else{
		sys->print("%s: load %d %d\n", name, im.r.dx(), im.r.dy());
		if(rd == nil && pixels){
			# read by imgload itself: RGB24, blue first
			b := array[im.r.dx()*im.r.dy()*3] of byte;
			if(im.readpixels(im.r, b) != len b)
				sys->print("%s: readpixels: %r\n", name);
			out := bufio->create(name + ".rgba", Sys->OWRITE, 8r666);
			for(i := 0; i < len b; i += 3){
				out.putb(b[i+2]);
				out.putb(b[i+1]);
				out.putb(b[i]);
				out.putb(byte 255);
			}
			out.close();
		}
	}
}

dump(name: string, i: ref Rawimage)
{
	n := i.r.dx() * i.r.dy();
	for(c := 0; c < i.nchans; c++)
		if(len i.chans[c] < n){
			sys->print("%s: channel %d has %d of %d\n", name, c, len i.chans[c], n);
			return;
		}
	out := bufio->create(name + ".rgba", Sys->OWRITE, 8r666);
	for(k := 0; k < n; k++){
		p := array[4] of {* => byte 255};
		v := i.chans[0][k];
		case i.chandesc {
		RImagefile->CY =>
			p[0] = p[1] = p[2] = v;
		RImagefile->CRGB1 =>
			o := 3 * int v;
			if(o + 2 < len i.cmap)
				p[0:] = i.cmap[o:o+3];
			else
				p[0] = p[1] = p[2] = byte 0;
		* =>
			for(c = 0; c < i.nchans; c++)
				p[c] = i.chans[c][k];
		}
		if(i.transp && i.nchans == 1 && v == i.trindex)
			p = array[4] of {* => byte 0};
		out.write(p, 4);
	}
	out.close();
}
