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
ul: Point;  # upper left corner of image on screen

# the menu; Next and Prev, the pictures of a file of several, are not in
# one picture's
Restore, Zin, Fit, Rot, Upside, Next, Prev, Exit: con iota;
items := array[] of {"orig size", "zoom in", "fit window", "rotate 90", "upside down", "next", "prev", "exit"};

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

view(ctxt: ref Context, ims, masks: array of ref Image, file: string)
{
	dxy, oxy, xy0: Point;
	file = lastcomponent(file);
	w := wmclient->window(ctxt, "view", Wmclient->Appl);	# Plain?

	menuhit->init(w);
	image := original(ims[0], masks[0]);
	if (image == nil)
		return;

	imno := 0;
	menu := ref Menu(items, nil, 0);
	if(len ims == 1){
		a := array[len items - 2] of string;
		a[0:] = items[0:Next];
		a[Next:] = items[Exit:];
		menu.item = a;
	}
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
				if(len ims == 1 && n == Next)
					n = Exit;
				case n {
				Exit =>
					leave();
				Rot =>
					if((tmp := rot90(image)) != nil)
						image = tmp;
					redraw(image, w.image);
				Upside =>
					if((tmp := upsidedown(image)) != nil)
						image = tmp;
					redraw(image, w.image);
				Next or Prev =>
					d := 1;
					if(n == Prev)
						d = len ims - 1;
					d = (imno + d) % len ims;
					if((tmp := original(ims[d], masks[d])) != nil){
						image = tmp;
						imno = d;
					}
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
					if((tmp := original(ims[imno], masks[imno])) != nil)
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

# turned half way round
upsidedown(im: ref Image): ref Image
{
	dx := im.r.dx();
	dy := im.r.dy();
	# the rows in the other order, then the columns
	rows := newimage(Rect((0,0), (dx, dy)), im.chans, Draw->Black);
	tmp := newimage(Rect((0,0), (dx, dy)), im.chans, Draw->Black);
	if(rows == nil || tmp == nil)
		return nil;
	for(y := 0; y < dy; y++)
		rows.drawop(Rect((0,y), (dx,y+1)), im, nil, im.r.min.add((0,dy-1-y)), Draw->S);
	for(x := 0; x < dx; x++)
		tmp.drawop(Rect((x,0), (x+1,dy)), rows, nil, (dx-1-x,0), Draw->S);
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

# Which of n samples go into each of outn, and how much of each: the
# weights of one filter's worth, in 1024ths.  Worked out once for an axis;
# worked out anew for every sample, a photograph of six megapixels took
# half a minute.  One made larger takes two or three samples to a pixel,
# since several of the filter's points fall in each.
Tap: adt
{
	i:	array of int;	# first sample
	w:	array of array of int;
};

taps(n, outn: int): ref Tap
{
	t := ref Tap(array[outn] of int, array[outn] of array of int);
	rat := real n / real outn;
	for(x := 0; x < outn; x++){
		at := array[NK] of int;
		for(k := -K2; k <= K2; k++){
			i := int (real x*rat + rat*real k/10.);
			if(i < 0)
				i = 0;
			if(i >= n)
				i = n - 1;
			at[K2+k] = i;
		}
		lo := at[0];
		hi := at[NK-1];
		v := array[hi-lo+1] of { * => 0. };
		for(k = 0; k < NK; k++)
			v[at[k]-lo] += K[k];
		w := array[len v] of int;
		left := 1024;
		most := 0;
		for(k = 0; k < len v; k++){
			w[k] = int (v[k]*1024.);
			left -= w[k];
			if(w[k] > w[most])
				most = k;
		}
		w[most] += left;		# they add up to 1024: a flat colour stays as it is
		t.i[x] = lo;
		t.w[x] = w;
	}
	return t;
}

resample(from, tgt: ref Image): ref Image
{
	for(i := -K2; i <= K2; i++)
		K[K2+i] = kaiser(real i/10., real K2/10., 4.);
	v := 0.0;
	for(i = 0; i < NK; i++)
		v += K[i];
	for(i = 0; i < NK; i++)
		K[i] /= v;

	xsize := tgt.r.dx();
	ysize := tgt.r.dy();
	dx := from.r.dx();
	dy := from.r.dy();
	nchan := from.chans.depth()/8;
	tx := taps(dx, xsize);
	ty := taps(dy, ysize);

	# each row of the original, resampled in x when first wanted and let
	# go after the last that wants it
	rows := array[dy] of array of byte;
	bpl := draw->bytesperline(from.r, from.chans.depth());
	in := array[bpl] of byte;
	n := xsize*nchan;
	sum := array[n] of int;
	out := array[draw->bytesperline(tgt.r, tgt.chans.depth())] of { * => byte 0 };
	gone := 0;
	for(y := 0; y < ysize; y++){
		w := ty.w[y];
		lo := ty.i[y];
		for(; gone < lo; gone++)
			rows[gone] = nil;
		for(i = 0; i < n; i++)
			sum[i] = 512;
		for(k := 0; k < len w; k++){
			if(w[k] == 0)
				continue;
			if((row := rows[lo+k]) == nil){
				fy := from.r.min.y+lo+k;
				if(from.readpixels(Rect((from.r.min.x, fy), (from.r.max.x, fy+1)), in) != bpl)
					sys->fprint(stderr, "view: readpixels: %r\n");
				row = resamplex(in, nchan, tx);
				rows[lo+k] = row;
			}
			wk := w[k];
			for(i = 0; i < n; i++)
				sum[i] += wk*int row[i];
		}
		for(i = 0; i < n; i++)
			out[i] = byte (sum[i]>>10);
		tgt.writepixels(Rect((0,y), (xsize, y+1)), out);
	}
	return tgt;
}

resamplex(in: array of byte, d: int, t: ref Tap): array of byte
{
	out := array[len t.i*d] of byte;
	o := 0;
	for(x := 0; x < len t.i; x++){
		w := t.w[x];
		p := t.i[x]*d;
		for(c := 0; c < d; c++){
			v := 512;
			q := p+c;
			for(k := 0; k < len w; k++){
				v += w[k]*int in[q];
				q += d;
			}
			out[o++] = byte (v>>10);
		}
	}
	return out;
}

max(a, b: int): int
{
	if(a>b)
		return a;
	else
		return b;
}
