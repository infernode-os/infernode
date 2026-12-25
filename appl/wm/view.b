implement View;

include "sys.m";
	sys: Sys;

include "draw.m";
	draw: Draw;
	Chans, Context, Rect, Point, Display, Screen, Image: import draw;

include "bufio.m";
	bufio: Bufio;
	Iobuf: import bufio;

include "imagefile.m";
	imageremap: Imageremap;
include "imgload.m";
	imgload: Imgload;
include "wmclient.m";
	wmclient: Wmclient;
	Window: import wmclient;
include "menuhit.m";
	menuhit: Menuhit;
	Menu, Mousectl: import menuhit;
include "math.m";
	math: Math;
	pow, fabs, sqrt: import math;

include	"arg.m";

include	"plumbmsg.m";
	plumbmsg: Plumbmsg;
	Msg: import plumbmsg;

stderr: ref Sys->FD;
display: ref Display;
x := 25;
y := 25;
plumbed := 0;
background: ref Image;
menu: ref Menu;
ul: Point;  # upper left corner of image on screen

Restore, Zin, Fit, Rot, Upside, Next, Prev, Exit: con iota;

View: module
{
	init:	fn(ctxt: ref Draw->Context, argv: list of string);
};

init(ctxt: ref Draw->Context, argv: list of string)
{
	sys = load Sys Sys->PATH;
	# a group of its own, made before the spawn so realinit is in it
	# (one made in realinit left the group Lucifer had given init, and
	# Lucifer took view for ended as it opened); where init leads its
	# group already (Lucifer's) this changes nothing
	sys->pctl(Sys->NEWPGRP, nil);
	spawn realinit(ctxt, argv);
}


realinit(ctxt: ref Draw->Context, argv: list of string)
{
	if (ctxt == nil) {
		sys->fprint(sys->fildes(2), "view: no window context\n");
		raise "fail:bad context";
	}
	draw = load Draw Draw->PATH;
	wmclient = load Wmclient Wmclient->PATH;
	menuhit = load Menuhit Menuhit->PATH;
	math = load Math Math->PATH;

	menu = ref Menu(array[] of {"orig size", "zoom in", "fit window", "rotate 90", "upside down", "next", "prev", "exit"}, nil, 0);
	
	wmclient->init();

	stderr = sys->fildes(2);
	display = ctxt.display;
	background = display.color(16r222222ff);

	arg := load Arg Arg->PATH;
	if(arg == nil)
		badload(Arg->PATH);

	imageremap = load Imageremap Imageremap->PATH;
	if(imageremap == nil)
		badload(Imageremap->PATH);

	bufio = load Bufio Bufio->PATH;
	if(bufio == nil)
		badload(Bufio->PATH);

	imgload = load Imgload Imgload->PATH;
	if(imgload == nil)
		badload(Imgload->PATH);
	imgload->init(display);


	arg->init(argv);
	errdiff := 1;
	while((c := arg->opt()) != 0)
		case c {
		'f' =>
			errdiff = 0;
		'i' =>
			if(!plumbed){
				plumbmsg = load Plumbmsg Plumbmsg->PATH;
				if(plumbmsg != nil && plumbmsg->init(1, "view", 1000) >= 0)
					plumbed = 1;
			}
		}
	argv = arg->argv();
	arg = nil;
	if(argv == nil && !plumbed){
		return;
	}


	for(;;){
		file: string;
		if(argv != nil){
			file = hd argv;
			argv = tl argv;
			if(file == "-f"){
				errdiff = 0;
				continue;
			}
		}else if(plumbed){
			file = plumbfile();
			if(file == nil)
				break;
			errdiff = 1;	# set this from attributes?
		}else
			break;

		(ims, masks, err) := readimages(file, errdiff);

		if(ims == nil)
			sys->fprint(stderr, "view: can't read %s: %s\n", file, err);
		else
			spawn view(ctxt, ims, masks, file);
	}
}

badload(s: string)
{
	sys->fprint(stderr, "view: can't load %s: %r\n", s);
	raise "fail:load";
}

readimages(file: string, errdiff: int) : (array of ref Image, array of ref Image, string)
{
	im := display.open(file);

	if(im != nil)
		return (array[1] of {im}, array[1] of ref Image, nil);

	fd := bufio->open(file, Sys->OREAD);
	if(fd == nil)
		return (nil, nil, sys->sprint("%r"));

	head := array[512] of byte;
	n := -1;
	if((hfd := sys->open(file, Sys->OREAD)) != nil)
		n = sys->read(hfd, head, len head);
	if(n < 0)
		return (nil, nil, sys->sprint("%r"));
	fmt := imgload->format(head[0:n], file);
	if(fmt == nil)
		return (nil, nil, "can't recognize file type");
	(mod, nil) := imgload->reader(fmt);
	if(mod == nil){
		# a format imgload reads itself (PPM): one frame, no mask
		fd.close();
		(im, err) := imgload->readimage(file);
		if(im == nil)
			return (nil, nil, err);
		return (array[1] of {im}, array[1] of ref Image, nil);
	}

	(ai, err2) := mod->readmulti(fd);
	if(ai == nil)
		return (nil, nil, err2);
	if(err2 != "")
		sys->fprint(stderr, "view: %s: %s\n", file, err2);
	ims := array[len ai] of ref Image;
	masks := array[len ai] of ref Image;
	for(i := 0; i < len ai; i++){
		masks[i] = transparency(ai[i], file);

		# if transparency is enabled, errdiff==1 is probably a mistake,
		# but there's no easy solution.
		(ims[i], err2) = imageremap->remap(ai[i], display, errdiff);
		if(ims[i] == nil)
			return(nil, nil, err2);
	}
	return (ims, masks, nil);
}

DT: con 250;

timer(dt: int, ticks, pidc: chan of int)
{
	pidc <-= sys->pctl(0, nil);
	for(;;){
		sys->sleep(dt);
		ticks <-= 1;
	}
}

view(ctxt: ref Context, ims, masks: array of ref Image, file: string)
{
	dxy, oxy, xy0: Point;
	file = lastcomponent(file);
	w := wmclient->window(ctxt, "view", Wmclient->Appl);	# Plain?

	menuhit->init(w);
	image := original(ims[0], masks[0]);
	if (image == nil)
		return;

	pid := -1;
	ticks := chan of int;
	if(len ims > 1){
		pidc := chan of int;
		spawn timer(DT, ticks, pidc);
		pid = <-pidc;
	}
	imno := 0;
	w.reshape(image.r);
	w.startinput("kbd"::"ptr"::nil);
	w.onscreen(nil);
	ul = w.image.r.min;
	redraw(image, w.image);

	for(;;) alt{
	ctl := <-w.ctl or
	ctl = <-w.ctxt.ctl =>
		if(ctl == "exit")
			leave();
		w.wmctl(ctl);
		if(ctl != nil && ctl[0] == '!'){
#	ul = w.image.r.min;
			redraw(image, w.image);
		}
	p := <-w.ctxt.ptr =>
		if(!w.pointer(*p)){
			# Button-2 (desktop middle-click) OR button-3 (touch
			# long-press synthesised by the SDL3 gesture layer — see
			# emu/port/draw-sdl3.c touch_lp_* and INFR-160/163) raises
			# the Exit/Rot/Fit context menu.
			if (p.buttons & (2|4)){
				mc := ref Mousectl(w.ctxt.ptr, p.buttons, p.xy, p.msec);
				n := menuhit->menuhit(p.buttons, mc, menu, nil);
				case n {
				Exit =>
					leave();
				Rot =>
					if((tmp := rot90(image)) != nil)
						image = tmp;
					redraw(image, w.image);
				Fit =>
					delta := real(w.image.r.dx())/real(image.r.dx());
					if(real(image.r.dy())*delta > real w.image.r.dy())
						delta = real(w.image.r.dy())/real(image.r.dy());
					if((tmp := scaled(image, delta)) != nil)
						image = tmp;
					ul = w.image.r.min;
					redraw(image, w.image);
				Zin =>
					if((tmp := scaled(image, 1.2)) != nil)
						image = tmp;
#					ul = w.image.r.min;
					redraw(image, w.image);
				Restore =>
					if((tmp := original(ims[0], masks[0])) != nil)
						image = tmp;
#					ul = w.image.r.min;
					redraw(image, w.image);
				}
			}else if (p.buttons &1){
				oxy = p.xy;
				xy0 = oxy;
				do{
					dxy = p.xy.sub(oxy);
					oxy = p.xy;
					translate(dxy, image, w.image);
					p = <-w.ctxt.ptr;
				} while(p.buttons &1);
				if(p.buttons){
					dxy = xy0.sub(oxy);
					translate(dxy, image, w.image);
				}
				#	w.image.draw(w.image.r, image, nil, p.xy);
			#	w.ctl <-= sys->sprint("!move . -1 %d %d", p.xy.x, p.xy.y);
			}else if(p.buttons &4)
				w.ctl <-= sys->sprint("!size . -1 %d %d", 0, 0);
		}
	# ctxt.kbd is unbuffered; not draining deadlocks the wm on first
	# keypress with focus and freezes the whole UI.  view requested
	# kbd input above but never read it.  Discard.
	<-w.ctxt.kbd =>
		;
	<-ticks =>
		;
#		if(masks[imno] != nil)
#			w.image.draw(image.r, image, nil, image.r.min);
#		++imno;
#		if(imno >= len ims)
#			imno = 0;
#		w.image.draw(ims[imno].r,ims[imno], masks[imno], ims[imno].r.min);
	}
}

# The images below are nil, saying why, when there is no memory for them:
# what is shown stays (a photograph zoomed a few times ended view, its
# window left dead on the screen).
newimage(r: Rect, chans: Draw->Chans, colour: int): ref Image
{
	im := display.newimage(r, chans, 0, colour);
	if(im == nil)
		sys->fprint(stderr, "view: can't create an image of %d by %d: %r\n", r.dx(), r.dy());
	return im;
}

# A copy of the image as it was read, to be scaled and turned.  resample
# works on whole bytes, each a sample: one of fewer bits a pixel came out
# black, and one of colour map indices with other colours at its edges.
original(im, mask: ref Image): ref Image
{
	chans := im.chans;
	if(chans.depth() < 8 || chans.depth() == 16 || chans.eq(Draw->CMAP8))
		chans = Draw->RGB24;
	c := newimage(im.r, chans, Draw->White);
	if(c != nil)
		c.draw(c.r, im, mask, im.r.min);
	return c;
}

scaled(im: ref Image, by: real): ref Image
{
	size := Point(max(1, int (real im.r.dx()*by)), max(1, int (real im.r.dy()*by)));
	tmp := newimage(Rect((0,0), size), im.chans, Draw->Black);
	if(tmp == nil)
		return nil;
	return resample(im, tmp);
}

# Tell the plumber the view port is gone before the group goes: it
# counts view as started from its "start" until it hears "stop", and
# sent every later image to a port nobody read (the first image
# opened, the rest did nothing).  wmclient's exit (the frame's close,
# wm/wm's Delete) is a killgrp too, so it comes through here first.
leave()
{
	if(plumbed)
		plumbmsg->shutdown();
	postnote(1, sys->pctl(0, nil), "kill");
	exit;
}

postnote(t : int, pid : int, note : string) : int
{
	fd := sys->open("#p/" + string pid + "/ctl", Sys->OWRITE);
	if (fd == nil)
		return -1;
	if (t == 1)
		note += "grp";
	sys->fprint(fd, "%s", note);
	fd = nil;
	return 0;
}

lastcomponent(path: string) : string
{
	for(k:=len path-2; k>=0; k--)
		if(path[k] == '/'){
			path = path[k+1:];
			break;
		}
	return path;
}

plumbfile(): string
{
	if(!plumbed)
		return nil;
	for(;;){
		msg := Msg.recv();
		if(msg == nil){
			sys->print("view: can't read /chan/plumb.view: %r\n");
			return nil;
		}
		if(msg.kind != "text"){
			sys->print("view: can't interpret '%s' kind of message\n", msg.kind);
			continue;
		}
		file := string msg.data;
		if(len file>0 && file[0]!='/' && len msg.dir>0){
			if(msg.dir[len msg.dir-1] == '/')
				file = msg.dir+file;
			else
				file = msg.dir+"/"+file;
		}
		return file;
	}
}

transparency(r: ref RImagefile->Rawimage, file: string): ref Image
{
	if(r.transp == 0)
		return nil;
	if(r.nchans != 1){
		sys->fprint(stderr, "view: can't do transparency for multi-channel image %s\n", file);
		return nil;
	}
	i := display.newimage(r.r, display.image.chans, 0, 0);
	if(i == nil){
		sys->fprint(stderr, "view: can't allocate mask for %s: %r\n", file);
		exit;
	}
	pic := r.chans[0];
	npic := len pic;
	mpic := array[npic] of byte;
	index := r.trindex;
	for(j:=0; j<npic; j++)
		if(pic[j] == index)
			mpic[j] = byte 0;
		else
			mpic[j] = byte 16rFF;
	i.writepixels(i.r, mpic);
	return i;
}

redraw(im: ref Image, screen: ref Image)
{
	r: Rect;
	ulrange: Rect;
	if(im == nil)
		return;
	gray := display.color(Draw->Grey);
	ulrange.max = screen.r.max;
	ulrange.min = screen.r.min.sub((im.r.dx(), im.r.dy()));
	
	ul = pclip(ul, ulrange);
	screen.drawop(screen.r, im, nil, im.r.min.sub(ul.sub(screen.r.min)), Draw->S);
	
	if(im.repl)
		return;
	
	r = im.r.addpt(ul.sub(im.r.min));
	screen.border(r, -2, display.black, (0,0));
	r.min = r.min.sub((2,2));
	r.max = r.max.add((2,2));
	
	screen.border(r, -4000, gray, (0,0));
}

#
# A draw operation that touches only the area contained in bot but not in top.
# mp and sp get aligned with bot.min.
#
gendrawdiff(dst: ref Image, bot, top: Rect, src : ref Image, sp: Point, mask: ref Image,
mp: Point, op: int)
{
	r: Rect;
	origin, delta: Point;

	if(bot.dx()*bot.dy() == 0)
		return;

	# no points in bot - top 
	if(bot.inrect(top))
		return;

	# bot - top ≡ bot 
	if(top.dx()*top.dy()==0 || bot.Xrect(top)==0){
		dst.gendrawop(bot, src, sp, mask, mp, op);
		return;
	}

	origin = bot.min;
	# split bot into rectangles that don't intersect top */
	# left side */
	if(bot.min.x < top.min.x){
		r = Rect((bot.min.x, bot.min.y), (top.min.x, bot.max.y));
		delta = r.min.sub(origin);
		dst.gendrawop(r, src, sp.add(delta), mask, mp.add(delta), op);
		bot.min.x = top.min.x;
	}

	# right side */
	if(bot.max.x > top.max.x){
		r = Rect((top.max.x, bot.min.y), (bot.max.x, bot.max.y));
		delta = r.min.sub(origin);
		dst.gendrawop(r, src, sp.add(delta), mask, mp.add(delta), op);
		bot.max.x = top.max.x;
	}

	# top */
	if(bot.min.y < top.min.y){
		r = Rect((bot.min.x, bot.min.y), (bot.max.x, top.min.y));
		delta = r.min.sub(origin);
		dst.gendrawop(r, src, sp.add(delta), mask, mp.add(delta), op);
		bot.min.y = top.min.y;
	}

	# bottom */
	if(bot.max.y > top.max.y){
		r = Rect((bot.min.x, top.max.y), (bot.max.x, bot.max.y));
		delta = r.min.sub(origin);
		dst.gendrawop(r, src, sp.add(delta), mask, mp.add(delta), op);
		bot.max.y = top.max.y;
	}
}

drawdiff(dst: ref Image, bot, top: Rect, src, mask: ref Image, p: Point, op: int)
{
	gendrawdiff(dst, bot, top, src, p, mask, p, op);
}

#
# Translate the image in the window by delta.
#

translate(delta: Point, im: ref Image, screen: ref Image)
{
	u: Point;
	r, oor, ulrange: Rect;
	if(im == nil)
		return;
	gray := display.color(Draw->Grey);
	ulrange.max = screen.r.max;
	ulrange.min = screen.r.min.sub((im.r.dx(), im.r.dy()));
	u = pclip(ul.add(delta), ulrange);
	delta = u.sub(ul);
	if(delta.x == 0 && delta.y == 0)
		return;

	#
	# The upper left corner of the image is currently at ul.
	# We want to move it to u.
	#
	oor = Rect((0,0), (im.r.dx(), im.r.dy())).addpt(ul);
	r = oor.addpt(delta);

	screen.drawop(r, screen, nil, ul, Draw->S);
	ul = u;

	# fill in gray where image used to be but isn't. */
	drawdiff(screen, oor.inset(-2), r.inset(-2), gray, nil, (0,0), Draw->S);

	# fill in black border */
	drawdiff(screen, r.inset(-2), r, display.black, nil, (0,0), Draw->S);

	# fill in image where it used to be off the screen. */
	e: int;
	(oor, e) = oor.clip(screen.r);
	if(e)
		drawdiff(screen, r, oor.addpt(delta), im, nil, im.r.min, Draw->S);
	else
		screen.drawop(r, im, nil, im.r.min, Draw->S);
	display.image.flush(1);
}

pclip(p: Point, r: Rect): Point
{
	if(p.x < r.min.x)
		p.x = r.min.x;
	else if(p.x >= r.max.x)
		p.x = r.max.x-1;

	if(p.y < r.min.y)
		p.y = r.min.y;
	else if(p.y >= r.max.y)
		p.y = r.max.y-1;

	return p;
}


# rotate.c 

rot90(im: ref Image): ref Image
{
	tmp: ref Image;
	dx, dy: int;
	
	dx = im.r.dx();
	dy = im.r.dy();
	tmp = newimage(Rect((0,0), (dy, dx)), im.chans, Draw->Cyan);
	if(tmp == nil)
		return nil;
	for(j := 0; j < dx; j++) {
		for(i := 0; i < dy; i++){
			tmp.drawop(Rect((i,j), (i+1, j+1)), im, nil, Point(j, dy-(i+1)), Draw->S);
		}
	}
	return tmp;
}

K2 : con 7;
NK : con (2*K2+1);

K := array[NK] of real;

fac(L: int): real
{
	f := 1;
	for(i:=L;i>1;--i)
		f *= i;
	return real f;
}

# i0(x) is the modified Bessel function, Σ (x/2)^2L / (L!)²
# There are faster ways to calculate this, but we precompute
# into a table so let's keep it simple.
i0(x: real): real
{
	v := 1.0;
	for(L := 1; L < 10; L++)
		v += pow(x/2.,real(2*L))/pow(fac(L),real 2);
	return v;
}

kaiser(x, τ, α: real): real
{
	if(fabs(x) > τ)
		return 0.;
	return i0(α*sqrt(real 1-(x*x/(τ*τ))))/i0(α);
}

resamplex(in: array of byte, off, d, inx: int, out: array of byte, outx: int)
{
	x, i, k: int;
	X, xx, v, rat : real;
	
	rat = real inx / real outx;
	for(x = 0; x < outx; x++){
		if(inx == outx){
			out[off+x*d] = in[off+x*d];
			continue;
		}
		v = 0.0;
		X = real x*rat;
		for(k=-K2; k<=K2; k++){
			xx = X + rat*real k/10.;
			i = int xx;
			if(i < 0)
				i = 0;
			if(i >= inx)
				i = inx - 1;
			v += real in[off+i*d] * K[K2+k];
		}
		out[off+x*d] = byte v;
	}
}

resampley(in: array of array of byte, off, iny: int, out: array of array of byte, outy: int)
{
	y, i, k: int;
	Y, yy, v, rat: real;
	
	rat = real iny / real outy;
	for(y = 0; y < outy; y++){
		if(iny == outy){
			out[y][off] = in[y][off];
			continue;
		}
		v = 0.0;
		Y = real y*rat;
		for(k=-K2; k<=K2; k++){
			yy = Y + rat*real k/10.;
			i = int yy;
			if(i < 0)
				i = 0;
			if(i >= iny)
				i = iny-1;
			v += real in[i][off] * K[K2+k];
		}
		out[y][off] = byte v;
	}
}

resample(from, tgt: ref Image): ref Image
{
	i, j, bpl, nchan: int;
	oscan, nscan: array of array of byte;
	tmp:= array[20] of byte;
	xsize, ysize: int;
	v: real;
	t1, t2: ref Image;
	tchan: big;
	
	for(i=-K2;i<=K2;i++){
		K[K2+i]=kaiser(real i/10., real K2/10., 4.);
	}
	
	# normalize
	v = 0.0;
	for(i=0; i<NK; i++)
		v += K[i];
	for(i=0; i<NK; i++)
		K[i] /= v;
	
	xsize = tgt.r.dx();
	ysize = tgt.r.dy();
	oscan = array[from.r.dy()] of array of byte;
	nscan = array[max(ysize, from.r.dy())] of array of byte;
	
	# unload original image into scan lines
	bpl = draw->bytesperline(from.r, from.chans.depth());
	for(i = 0; i < from.r.dy(); i++){
		oscan[i] = array[bpl] of byte;
		j = from.readpixels(Rect((from.r.min.x, from.r.min.y+i), (from.r.max.x, from.r.min.y+i+1)), oscan[i]);
		if(j != bpl)
			sys->fprint(stderr, "readpixels");
	}
	
	# allocate scan lines for destination. 
	bpl = draw->bytesperline(Rect((0,0), (xsize, from.r.dy())), from.chans.depth());
	for(i=0; i<max(ysize, from.r.dy()); i++){
		nscan[i] = array[bpl] of byte;
	}
	 
	# resample in X
	nchan = from.chans.depth()/8;
	for(i=0; i<from.r.dy(); i++){
		for(j=0; j<nchan; j++){
			if(j==0 && from.chans.eq(Draw->XRGB32))
				continue;
			resamplex(oscan[i], j, nchan, from.r.dx(), nscan[i], xsize);
		}
		oscan[i] = nscan[i];
		nscan[i] = array[bpl] of byte;
	}
	
	# resample in Y
	for(i = 0; i<xsize; i++)
		for(j=0; j<nchan; j++)
			resampley(oscan, nchan*i+j, from.r.dy(), nscan, ysize);
			
	
	#pack data into destination
	bpl = draw->bytesperline(tgt.r, tgt.chans.depth());
	for(i=0; i<ysize; i++){
		j = tgt.writepixels(Rect((0,i), (xsize, i+1)), nscan[i]);
	}
	return tgt;
}

max(a, b: int): int
{
	if(a>b)
		return a;
	else
		return b;
}
