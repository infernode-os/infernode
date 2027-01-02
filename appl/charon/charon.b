implement WebBrowser;

#
# charon - the web browser: Tk chrome around the engine.
#
#	charon [-h] [-m mountpoint] [-g wxh] [url]
#
# The page is a Tk canvas: one image item holding the painted viewport,
# controls and all as the page draws them; a text field being typed in
# is a Tk entry over it, and a select's options a Tk menu.  The
# session behind it (Browser) is also served as files at /mnt/charon
# (charonfs), so a script or an agent drives the window it can see.
# -h runs with no window: only the files.
#
# Network access is whatever webfs at /mnt/web gives; one is started
# if none is mounted.
#
# Button 2 is the menu; button 3 plumbs the link under it or the
# selection.  The wheel scrolls; keys (page focused): Up/Down, PgUp/PgDn, space, Home/End scroll;
# Alt-Left/Right or Backspace go back/forward; Ctrl-L the location;
# Ctrl-F find; Ctrl-R reload; Escape stop; Ctrl-Q quit.
#

include "sys.m";
	sys: Sys;
include "draw.m";
	draw: Draw;
	Display, Image, Point, Rect: import draw;
include "tk.m";
	tk: Tk;
	Toplevel: import tk;
include "tkclient.m";
	tkclient: Tkclient;
include "arg.m";
include "lucitheme.m";
include "plumbmsg.m";
	plumbmsg: Plumbmsg;
	Msg: import plumbmsg;
	lucitheme: Lucitheme;
	Theme: import lucitheme;
include "web/dom.m";
include "web/css.m";
include "web/style.m";
include "outlinefont.m";
include "web/fonts.m";
include "web/layout.m";
include "animimage.m";
include "web/page.m";
include "web/browser.m";
	browser: Browser;
	Session, Field: import browser;
include "web/charonfs.m";
	charonfs: Charonfs;

WebBrowser: module
{
	init:	fn(ctxt: ref Draw->Context, argv: list of string);
};

Command: module
{
	init:	fn(ctxt: ref Draw->Context, argv: list of string);
};

HOME: con "file:///lib/charon/start.html";
LINE: con 40;	# pixels per arrow-key scroll

stderr: ref Sys->FD;
top: ref Toplevel;
display: ref Display;
sess: ref Session;
pageimg: ref Image;
vw, vh: int;		# the viewport
scroll := 0;
scrollx := 0;	# how far across it, a page wider than the window
HBAR: con 14;	# its scroll bar's height, over the bottom of the view
hbar := 0;	# shown
hilite: Rect;		# the find match, page coordinates
hiliting := 0;
findtext := "";
editing: ref Control;	# the text field being typed into, a Tk widget over it; nil when none
scrx, scry: int;	# the canvas's origin on the screen, as of the last click
selpending: ref Field;	# a select pressed on, whose menu the release posts
selin: ref Session;	# the page it is in, the window's or a frame's, and where that is
selat: Point;
hoverurl := "";
hoverc: chan of Point;	# where the pointer is, for the page's own use of it (hovering)

# The page's text selection, a drag over it or a word double-clicked:
# where it began and ends in page coordinates, the text and where it is
# drawn.  A press is a click when the button comes up where it went
# down; moved further, it selects.
Pnone, Ppressed, Pselecting, Pword, Presizing: con iota;
pressing := Pnone;
pressat: Point;	# the press, in the canvas
selfrom, selto: Point;	# page coordinates
selwords := 0;
selall := 0;
seltext := "";
selrects: list of Rect;
menulink := "";	# the link the menu was posted over
DRAGSLOP: con 4;

# a pointing hand, its fingertip the hot spot, over a link: as wm/wm's
# own, a 16x16 white mask and the black over it
HANDCURSOR: con "cursor -5 0 16 32 06000f000f000f000fc00ff86ffeffffffff7ffe7fff3fff3ffe1ffc0ffc0ffc060009000900090009c009386926992588054802400120012002100408040ffc";
handon := 0;

# a drag held above or below the view scrolls it, a tick at a time,
# though the pointer does not move (Tk sends no motion then)
tickc: chan of int;
ticking := 0;
dragat: Point;	# the drag's last point, in the canvas
TICKMS: con 50;

# zoom, as a ratio of the display's own (its $displayscale)
zooms := array[] of {0.5, 0.67, 0.8, 0.9, 1.0, 1.1, 1.25, 1.5, 1.75, 2.0, 2.5, 3.0};
ZOOM1: con 4;
zoomi := ZOOM1;
zoombase := 1.0;

Control: adt {
	f:	ref Field;
	w:	string;	# widget path
	x, y:	int;	# page coordinates
	s:	ref Session;	# the page the field is in
};

init(ctxt: ref Draw->Context, argv: list of string)
{
	sys = load Sys Sys->PATH;
	draw = load Draw Draw->PATH;
	stderr = sys->fildes(2);
	sys->pctl(Sys->NEWPGRP|Sys->FORKNS, nil);

	headless := 0;
	mnt := "/mnt/charon";
	spec := Charonfs->SPEC;
	w := 1024;
	h := 768;
	arg := load Arg Arg->PATH;
	arg->init(argv);
	arg->setusage("web [-h] [-m mountpoint] [-n name] [-g wxh] [url]");
	while((o := arg->opt()) != 0)
		case o {
		'h' =>	headless = 1;
		'm' =>	mnt = arg->earg();
		'n' =>
			# a session of its own name, #scharon.name/fs, so a machine
			# can run several (one per task or agent) side by side
			name := arg->earg();
			for(i := 0; i < len name; i++)
				case name[i] {
				'a' to 'z' or 'A' to 'Z' or '0' to '9' or '-' or '_' =>
					;
				* =>
					arg->usage();
				}
			if(name == "")
				arg->usage();
			spec += "." + name;
		'g' =>
			(n, l) := sys->tokenize(arg->earg(), "x");
			if(n != 2)
				arg->usage();
			w = int hd l;
			h = int hd tl l;
		* =>	arg->usage();
		}
	argv = arg->argv();
	url := HOME;
	if(argv != nil)
		url = hd argv;

	browser = load Browser Browser->PATH;
	charonfs = load Charonfs Charonfs->PATH;
	if(browser == nil || charonfs == nil)
		fatal(sys->sprint("cannot load the engine: %r"));
	if((err := startwebfs()) != nil)
		sys->fprint(stderr, "web: %s; http will not work\n", err);

	if(headless) {
		display = Display.allocate(nil);
		start(w, h, mnt, spec);
		ev := sess.listen();
		nodevices();
		sess.open(url);
		for(;;)
			<-ev;
	}

	tk = load Tk Tk->PATH;
	tkclient = load Tkclient Tkclient->PATH;
	lucitheme = load Lucitheme Lucitheme->PATH;
	plumbmsg = load Plumbmsg Plumbmsg->PATH;
	if(plumbmsg != nil && plumbmsg->init(1, nil, 0) < 0)
		plumbmsg = nil;
	tkclient->init();
	if(ctxt == nil)
		ctxt = tkclient->makedrawcontext();
	if(ctxt == nil)
		fatal("no window context");
	wmctl: chan of string;
	(top, wmctl) = tkclient->toplevel(ctxt, sys->sprint("-width %d -height %d", w, h), "Charon", Tkclient->Appl);
	display = top.display;
	act := chan[16] of string;
	tickc = chan of int;
	retryc = chan[1] of int;
	animc = chan[1] of int;
	hoverc = chan[1] of Point;
	spawn hovering();
	tk->namechan(top, act, "act");
	buildui();
	themech := chan[1] of int;
	spawn themelistener(themech);
	tkclient->onscreen(top, nil);
	tkclient->startinput(top, "kbd" :: "ptr" :: nil);
	tk->cmd(top, "update");
	(vw, vh) = viewsize();
	start(vw, vh, mnt, spec);
	ev := sess.listen();
	nodevices();
	sess.open(url);

	for(;;) alt {
	c := <-wmctl or
	c = <-top.ctxt.ctl or
	c = <-top.wreq =>
		if(c == "exit")
			quit();
		tkclient->wmctl(top, c);
		if(c != nil && c[0] == '!')
			resized();
	k := <-top.ctxt.kbd =>
		key(k);
	p := <-top.ctxt.ptr =>
		tk->pointer(top, *p);
	a := <-act =>
		action(a);
	<-tickc =>
		autoscroll();
	<-retryc =>
		retrying = 0;
		redraw();
	<-animc =>
		animating = 0;
		advance();
	<-themech =>
		retheme();
	e := <-ev =>
		event(e);
	}
}

# Before the first page is fetched, and for good: no device can be
# attached by its #-name from here on, so what this process can reach is
# what its name space already names.  Everything that needs a device (the
# display, webfs, the session's post in #s) is set up by now.  The name
# space itself is the caller's to narrow (/lib/charon/confine).
nodevices()
{
	sys->pctl(Sys->NODEVS, nil);
}

start(w, h: int, mnt, spec: string)
{
	if((err := browser->init(display)) != nil || (err = charonfs->init()) != nil)
		fatal(err);
	sess = Session.new(w, h);
	zoombase = sess.zoom(0.0);
	if((err = charonfs->serve(browser, sess, display, mnt)) != nil)
		sys->fprint(stderr, "web: %s\n", err);
	# for name spaces other than this one, Veltro's included
	(nil, perr) := charonfs->post(spec);
	if(perr != nil)
		sys->fprint(stderr, "web: post: %s\n", perr);
}

startwebfs(): string
{
	if(webfsup())
		return nil;
	webfs := load Command "/dis/webfs.dis";
	if(webfs == nil)
		return sys->sprint("cannot load webfs: %r");
	# its init returns mounted; in a proc of its own, as it takes a
	# process group of its own
	done := chan of string;
	spawn runwebfs(webfs, done);
	if((e := <-done) != nil)
		return "webfs did not start: " + e;
	if(!webfsup())
		return "webfs did not start";
	return nil;
}

runwebfs(webfs: Command, done: chan of string)
{
	{
		webfs->init(nil, "webfs" :: nil);
	} exception e {
	"*" =>
		done <-= e;
		return;
	}
	done <-= nil;
}

# The browser goes, its page's realm with it. The realm is a process
# group of its own (browser.b, startrealm), so the exit's killgrp, which
# takes this group, left it running, with its scripts' timers: a page
# left open when the browser was closed held its heap and woke for ever
# (a desktop's, days after: its realm still starting timer processes,
# and the idle collector going round the heap they kept changing). Quit
# and ^Q were a bare exit, which left this group as well.
quit()
{
	if(sess != nil)
		sess.close();
	tkclient->wmctl(top, "exit");
}

fatal(s: string)
{
	sys->fprint(stderr, "web: %s\n", s);
	raise "fail:" + s;
}

# ---- the window ----

buildui()
{
	cmds := array[] of {
		# the window's size is the one asked for (-g), not what its
		# parts need: frozen before they are packed, as Tk takes it
		# when it is said, and a window manager that keeps the size a
		# window asks for (wm/wm) showed a 380x300 browser
		"pack propagate . 0",
		"frame .bar",
		"button .bar.back -text {◀} -command {send act back}",
		"button .bar.fwd -text {▶} -command {send act forward}",
		"button .bar.reload -text {⟳} -command {send act reload}",
		"entry .bar.url",
		"bind .bar.url <Key-\n> {send act go}",
		"pack .bar.back .bar.fwd .bar.reload -side left",
		"pack .bar.url -side left -fill x -expand 1",
		"frame .view",
		"scrollbar .view.sb -command {send act sb}",
		"canvas .view.c -borderwidth 0 -highlightthickness 0 -background white",
		"scrollbar .view.c.hb -orient horizontal -command {send act hb}",
		"image create bitmap page",
		".view.c create image 0 0 -anchor nw -image page -tags pageitem",
		"pack .view.sb -side left -fill y",
		"pack .view.c -side left -fill both -expand 1",
		"label .status -anchor w",
		"pack .bar -side top -fill x",
		"pack .status -side bottom -fill x",
		"pack .view -side top -fill both -expand 1",
		"bind .view.c <Button-1> {send act press %x %y %X %Y}",
		"bind .view.c <Double-Button-1> {send act word %x %y}",
		"bind .view.c <ButtonRelease-1> {send act release}",
		"bind .view.c <Motion> {send act hover %x %y}",
		"bind .view.c <Leave> {send act left}",
		"bind .view.c <ButtonPress-2> {send act menu %x %y %X %Y}",
		"bind .view.c <ButtonRelease-3> {send act look %x %y}",
		"bind .view.c <ButtonPress-4> {send act wheel -1 %x %y}",
		"bind .view.c <ButtonPress-5> {send act wheel 1 %x %y}",
		"bind .view <Configure> {send act resized}",
		"menu .ctx",
		"menu .ctx.hist",
		".ctx add command -label {Back} -command {send act back}",
		".ctx add command -label {Forward} -command {send act forward}",
		".ctx add command -label {Reload} -command {send act reload}",
		".ctx add cascade -label {History} -menu .ctx.hist",
		".ctx add command -label {Find...} -command {send act find}",
		".ctx add separator",
		".ctx add command -label {Copy} -command {send act copy}",
		".ctx add command -label {Select all} -command {send act selectall}",
		".ctx add command -label {Copy link address} -command {send act copylink}",
		".ctx add separator",
		".ctx add command -label {Zoom in} -command {send act zoom 1}",
		".ctx add command -label {Zoom out} -command {send act zoom -1}",
		".ctx add command -label {Actual size} -command {send act zoom 0}",
		".ctx add separator",
		".ctx add command -label {Load images on this page} -command {send act loadimages}",
		".ctx add checkbutton -label {Load images automatically} -variable autoimages -command {send act setting images}",
		".ctx add checkbutton -label {Web fonts} -variable webfonts -command {send act setting fonts}",
		".ctx add checkbutton -label {Shadows and filters} -variable effects -command {send act setting effects}",
		".ctx add checkbutton -label {Run scripts} -variable scripts -command {send act setting scripts}",
		".ctx add command -label {Keep these settings} -command {send act savesettings}",
		".ctx add separator",
		".ctx add command -label {Quit} -command {send act quit}",
	};
	for(i := 0; i < len cmds; i++) {
		e := tk->cmd(top, cmds[i]);
		if(e != nil && e[0] == '!')
			sys->fprint(stderr, "web: tk: %s: %s\n", cmds[i], e);
	}
	colours();
}

# The chrome in the theme's colours; the page keeps its own.
colours()
{
	th := theme();
	bg := col(th.bg);
	fg := col(th.text);
	tk->cmd(top, ". configure -background " + bg);
	tk->cmd(top, ".bar configure -background " + bg);
	for(l := ".bar.back" :: ".bar.fwd" :: ".bar.reload" :: nil; l != nil; l = tl l)
		tk->cmd(top, hd l + " configure -background " + bg + " -foreground " + fg + " -borderwidth 0");
	tk->cmd(top, ".bar.url configure -background " + col(th.editbg) + " -foreground " + col(th.edittext));
	tk->cmd(top, ".status configure -background " + col(th.editstatus) + " -foreground " + col(th.editstattext));
}

# A theme switch, by whoever writes /lib/lucifer/theme/current
themelistener(ch: chan of int)
{
	lt := load Lucitheme Lucitheme->PATH;
	if(lt == nil)
		return;
	c := lt->watch();
	for(;;){
		<-c;
		ch <-= 1;
	}
}

plumb(text: string)
{
	if(plumbmsg == nil) {
		status("no plumber to open " + text);
		return;
	}
	msg := ref Msg("WebBrowser", "", "", "text", "", array of byte text);
	if(msg.send() < 0)
		status(sys->sprint("cannot plumb %s: %r", text));
	else
		status("plumbed " + text);
}

retheme()
{
	# the widgets' default colours (scroll bar, menu), then ours
	tkclient->wmctl(top, "retheme");
	colours();
	tk->cmd(top, "update");
}

viewsize(): (int, int)
{
	w := int tk->cmd(top, ".view.c cget -actwidth");
	h := int tk->cmd(top, ".view.c cget -actheight");
	if(w < 50)
		w = 50;
	if(h < 50)
		h = 50;
	return (w, h);
}

resized()
{
	(w, h) := viewsize();
	if(w == vw && h == vh)
		return;
	vw = w;
	vh = h;
	endedit(1);
	sess.resize(vw, vh);
	pageimg = nil;
	redraw();
}

retrying := 0;
retryc: chan of int;
RETRYMS: con 150;

retry()
{
	sys->sleep(RETRYMS);
	retryc <-= 1;
}

# Pictures that move: after each drawing, and whenever one in view is
# due its next frame, they are brought up to date and what shows them
# drawn again.  Nothing runs while there are none.
animc: chan of int;
animating := 0;	# a process is asleep until the next

ANIMMS: con 20;	# no oftener

advance()
{
	view := Rect((scrollx, scroll), (scrollx + vw, scroll + vh));
	(r, wait) := sess.advance(view);
	if(wait >= 0 && !animating) {
		if(wait < ANIMMS)
			wait = ANIMMS;
		animating = 1;
		spawn animlater(wait);
	}
	if(r.dx() <= 0 || r.dy() <= 0 || pageimg == nil)
		return;
	if(!r.eq(view))
		pageimg.clipr = r.subpt(view.min);	# (paint keeps to it)
	drawpage();
	if(pageimg != nil)
		pageimg.clipr = pageimg.r;
}

animlater(ms: int)
{
	sys->sleep(ms);
	animc <-= 1;
}

# The page told where the pointer is, by a process of its own: its
# :hover rules may have it laid out again, and its scripts may be busy.
# Only the last place matters: one not yet taken is replaced.
hoverat(p: Point)
{
	alt {
	hoverc <-= p =>
		;
	* =>
		alt {
		<-hoverc =>
			;
		* =>
			;
		}
		alt {
		hoverc <-= p =>
			;
		* =>
			;
		}
	}
}

hovering()
{
	last := Point(-1, -1);
	for(;;) {
		p := <-hoverc;
		sys->sleep(20);
		alt {
		p = <-hoverc =>
			;
		* =>
			;
		}
		if(p.eq(last))
			continue;
		last = p;
		sess.hover(p.x, p.y);
	}
}

# Paint the viewport and put it in the canvas.  While a page's script
# holds the page the canvas keeps what it shows: putting the cleared
# image up instead blanked the page each time (the session says
# "update" when the script is done).
redraw()
{
	drawpage();
	advance();
}

drawpage()
{
	if(pageimg == nil || pageimg.r.dx() != vw || pageimg.r.dy() != vh)
		pageimg = display.newimage(Rect((0, 0), (vw, vh)), display.image.chans, 0, Draw->White);
	if(pageimg == nil)
		return;
	pageimg.draw(pageimg.r, display.white, nil, (0, 0));
	if(!sess.paint(pageimg, Point(scrollx, scroll))) {
		# tried again shortly: a task of the page's scripts longer
		# than paint waits left the view as it was until something
		# else drew it (a scroll during one showed nothing)
		if(!retrying) {
			retrying = 1;
			spawn retry();
		}
		return;
	}
	if(hiliting) {
		r := hilite.subpt(Point(scrollx, scroll));
		y := display.color(int 16r60600060);	# premultiplied: yellow at 3/8
		pageimg.draw(r, y, nil, (0, 0));
	}
	if(selrects != nil) {
		blue := display.color(int 16r14315560);	# premultiplied: #3584E4 at 3/8
		for(l := selrects; l != nil; l = tl l)
			pageimg.draw((hd l).subpt(Point(scrollx, scroll)), blue, nil, (0, 0));
	}
	tk->putimage(top, "page", pageimg, nil);
	tk->cmd(top, ".view.c coords pageitem 0 0");
	placecontrols();
	setscrollbar();
	tk->cmd(top, "update");
}

pageheight(): int
{
	h := sess.pageheight();
	if(h < vh)
		h = vh;
	return h;
}

setscrollbar()
{
	y0 := sess.pagetop();
	h := real (pageheight() - y0);
	tk->cmd(top, sys->sprint(".view.sb set %g %g", real (scroll - y0) / h, real (scroll - y0 + vh) / h));
	# across, only while the page is wider than the view: over the
	# page's foot, not beside it, so that the page is not laid out again
	x0 := sess.pageleft();
	w := sess.pagewidth() - x0;
	if(w > vw) {
		if(!hbar)
			tk->cmd(top, ".view.c create window 0 0 -anchor nw -window .view.c.hb -tags hbar");
		tk->cmd(top, sys->sprint(".view.c itemconfigure hbar -width %d -height %d", vw, HBAR));
		tk->cmd(top, sys->sprint(".view.c coords hbar 0 %d", vh - HBAR));
		tk->cmd(top, sys->sprint(".view.c.hb set %g %g", real (scrollx - x0) / real w, real (scrollx - x0 + vw) / real w));
		tk->cmd(top, ".view.c raise hbar");
	} else if(hbar)
		tk->cmd(top, ".view.c delete hbar");
	hbar = w > vw;
}

scrollacross(x: int)
{
	max := sess.pagewidth() - vw;
	if(x > max)
		x = max;
	if(x < 0 && x < (x0 := sess.pageleft()))
		x = x0;	# (a right-to-left page goes on to the left)
	if(x == scrollx)
		return;
	scrollx = x;
	sess.viewing(scrollx, scroll);
	redraw();
}

scrollto(y: int)
{
	max := pageheight() - vh;
	if(hbar && max > 0)
		max += HBAR;	# the page's foot clear of the bar
	if(y > max)
		y = max;
	if(y < 0 && y < (y0 := sess.pagetop()))
		y = y0;	# (one whose lines begin at the bottom goes on up)
	if(y == scroll)
		return;
	scroll = y;
	sess.viewing(scrollx, y);
	redraw();
}

# ---- events from the session ----

event(e: string)
{
	(verb, rest) := split(e);
	case verb {
	"loading" =>
		status("Loading " + rest + " ...");
		tk->cmd(top, ".bar.reload configure -text {✕} -command {send act stop}");
		tk->cmd(top, "update");
	"shown" =>
		# a new page, or a new place in this one; its images still coming
		shown();
		if(sess.status != "done")
			status("Loading images ...");
	"done" =>
		tk->cmd(top, ".bar.reload configure -text {⟳} -command {send act reload}");
		redraw();
		title := sess.title;
		if(title == "")
			title = sess.url;
		status(title);
		if(sess.pg != nil && sess.pg.errors != nil)
			status(sys->sprint("%s — %d %s failed", title, len sess.pg.errors, plural(len sess.pg.errors, "resource")));
	"error" =>
		tk->cmd(top, ".bar.reload configure -text {⟳} -command {send act reload}");
		shown();
		status("Error: " + rest);	# the page shown says so too (browser.b's errorpage)
	"stopped" =>
		tk->cmd(top, ".bar.reload configure -text {⟳} -command {send act reload}");
		status("Stopped");
	"update" =>
		# laid out again (an image came): the selection may have moved
		if(selrects != nil)
			(seltext, selrects) = sess.selection(selfrom, selto, selwords, selall);
		redraw();
		(got, n) := split(rest);
		if(n != nil && got != n)
			status(sys->sprint("Loading images ... %s of %s", got, n));
		else if(sess.title != shownt && sess.title != "") {
			# a page's script set its title
			shownt = sess.title;
			tkclient->settitle(top, sess.title + " — Charon");
		}
	"url" =>
		# a page's script has given it another address (pushState)
		showurl();
	"scroll" =>
		# a page's script scrolled
		(ys, xs) := split(rest);
		scrollacross(int xs);
		scrollto(int ys);
		redraw();
	}
}

shownt: string;	# the title in the window's

# The session is showing another page, or another place in it.
shown()
{
	tk->cmd(top, ".bar.url delete 0 end");
	tk->cmd(top, ".bar.url insert 0 " + tk->quote(sess.url));
	title := sess.title;
	if(title == "")
		title = sess.url;
	tkclient->settitle(top, title + " — Charon");
	shownt = sess.title;
	hiliting = 0;
	seltext = "";
	selrects = nil;
	pressing = Pnone;
	scroll = 0;
	scrollx = 0;
	scrollacross(sess.scrollx);
	scrollto(sess.scroll);
	endedit(0);
	redraw();
}

# the page's address where it is shown, unless another is being typed there
showurl()
{
	if(tk->cmd(top, "focus") == ".bar.url")
		return;
	tk->cmd(top, ".bar.url delete 0 end");
	tk->cmd(top, ".bar.url insert 0 " + tk->quote(sess.url));
}

# ---- user actions ----

action(a: string)
{
	(verb, rest) := split(a);
	case verb {
	"go" =>
		u := tk->cmd(top, ".bar.url get");
		tk->cmd(top, "focus .view.c");
		sess.open(u);
	"back" =>
		report(sess.goback());
	"forward" =>
		report(sess.goforward());
	"reload" =>
		sess.reload();
	"stop" =>
		sess.stop();
	"quit" =>
		quit();
	"resized" =>
		resized();
	"look" =>
		# button 3, as Plan 9's look: the link under it, or the
		# selection, to the plumber
		# (a page with a menu of its own for it shows that)
		(x, y) := xy(rest);
		own := sess.button(1, 2, x + scrollx, y + scroll);
		sess.button(0, 2, x + scrollx, y + scroll);
		if(own)
			return;
		u := sess.linkat(x + scrollx, y + scroll);
		if(u == nil)
			u = seltext;
		if(u != nil)
			plumb(u);
	"menu" =>
		syncmenu();	# the settings may have changed from elsewhere (ctl, the file)
		(x, y) := xy(rest);
		menulink = sess.linkat(x + scrollx, y + scroll);
		histmenu();
		(nil, l) := sys->tokenize(rest, " ");
		if(len l == 4)
			tk->cmd(top, ".ctx post " + hd tl tl l + " " + hd tl tl tl l);
	"zoom" =>
		case rest {
		"1" =>
			zoomto(zoomi + 1);
		"-1" =>
			zoomto(zoomi - 1);
		* =>
			zoomto(ZOOM1);
		}
	"history" =>
		report(sess.gohistory(int rest));
	"copy" =>
		copy();
	"selectall" =>
		selectall();
	"copylink" =>
		if(menulink == "")
			status("No link there");
		else {
			tkclient->snarfput(menulink);
			status("Copied " + menulink);
		}
	"loadimages" =>
		sess.images();
	"setting" =>
		# a menu checkbutton: its variable says which way
		on := tk->cmd(top, "variable " + menuvar(rest)) == "1";
		v: string;
		case rest {
		"images" =>
			v = "click";
			if(on)
				v = "on";
		"fonts" =>
			v = "system";
			if(on)
				v = "web";
		"effects" or "scripts" =>
			v = "off";
			if(on)
				v = "on";
		}
		report(sess.configure(rest + " " + v));
		syncmenu();
	"savesettings" =>
		if((e := browser->savesettings()) != nil)
			report(e);
		else
			status("Settings kept: every page opens with them");
	"find" =>
		status("Find: ");
		findmode = 1;
		findbuf = "";
	"sb" =>
		(sv, sa) := split(rest);
		case sv {
		"moveto" =>
			y0 := sess.pagetop();
			scrollto(y0 + int (real sa * real (pageheight() - y0)));
		"scroll" =>
			(n, unit) := split(sa);
			d := int n * LINE;
			if(prefix(unit, "page"))
				d = int n * (vh - LINE);
			scrollto(scroll + d);
		}
	"hb" =>
		(sv, sa) := split(rest);
		case sv {
		"moveto" =>
			x0 := sess.pageleft();
			scrollacross(x0 + int (real sa * real (sess.pagewidth() - x0)));
		"scroll" =>
			(n, unit) := split(sa);
			d := int n * LINE;
			if(prefix(unit, "page"))
				d = int n * (vw - LINE);
			scrollacross(scrollx + d);
		}
	"press" =>
		# Tk sends the press again with each motion while the button is held
		if(pressing != Pnone)
			return;
		tk->cmd(top, "focus .view.c");
		(x, y) := xy(rest);
		(nil, l) := sys->tokenize(rest, " ");
		if(len l == 4)	# where the canvas is on the screen, for a menu posted from it
			(scrx, scry) = (int hd tl tl l - x, int hd tl tl tl l - y);
		pressat = Point(x, y);
		pressing = Ppressed;
		if(sess.oncorner(x + scrollx, y + scroll)) {
			sess.press(x + scrollx, y + scroll);
			pressing = Presizing;
		}
	"drag" =>
		(x, y) := xy(rest);
		if(pressing == Presizing)
			sess.drag(x + scrollx, y + scroll);
		if(pressing == Ppressed && (abs(x - pressat.x) > DRAGSLOP || abs(y - pressat.y) > DRAGSLOP)) {
			endedit(1);
			pressing = Pselecting;
			selfrom = pressat.add(Point(scrollx, scroll));
			selwords = 0;
		}
		if(pressing == Pselecting || pressing == Pword) {
			dragat = Point(x, y);
			selto = Point(x + scrollx, y + scroll);
			select();
			if((y < 0 || y >= vh) && !ticking) {
				ticking = 1;
				spawn ticker();
			}
		}
	"word" =>
		(x, y) := xy(rest);
		endedit(1);
		pressing = Pword;
		selfrom = selto = Point(x + scrollx, y + scroll);
		selwords = 1;
		select();
	"release" =>
		sess.press(-1, -1);
		case pressing {
		Ppressed =>
			pressing = Pnone;
			clearselection();
			action("click " + string pressat.x + " " + string pressat.y);
		Presizing =>
			pressing = Pnone;
		Pselecting or Pword =>
			pressing = Pnone;
			if(seltext != "")
				status(sys->sprint("%d characters selected   (Ctrl-C: copy)", len seltext));
		}
		if((f := selpending) != nil) {
			selpending = nil;
			postselect(selin, selat, f);
		}
	"wheel" =>
		# two lines a notch, of the box under the pointer that scrolls
		# that way, else of the page
		(ns, at) := split(rest);
		(x, y) := xy(at);
		if(!sess.wheel(x + scrollx, y + scroll, 0, int ns * 2 * LINE))
			scrollto(scroll + int ns * 2 * LINE);
	"click" =>
		(x, y) := xy(rest);
		(in, o) := sess.within(x + scrollx, y + scroll);
		n := in.nodeat(x + scrollx - o.x, y + scroll - o.y);
		endedit(1);
		if(n != 0) {
			f := fieldat(in, n);
			if(f != nil && f.disabled)
				;	# takes no click
			else if(f != nil && istext(f.kind)) {
				if(!f.readonly)
					startedit(in, o, f);
			} else if(f != nil && f.kind == "select")
				(selpending, selin, selat) = (f, in, o);	# posted when the button comes up: a menu posted on the press goes with the release
			else {
				sess.byperson();
				sess.press(x + scrollx, y + scroll);
				report(sess.clickat(x + scrollx, y + scroll));
				sess.approve(nil);
			}
		}
	"left" =>
		hoverat(Point(-1, -1));
	"hover" =>
		(x, y) := xy(rest);
		# Inferno Tk has no <B1-Motion>: a drag is motion while pressed
		if(pressing != Pnone) {
			action("drag " + rest);
			return;
		}
		hoverat(Point(x + scrollx, y + scroll));
		u := sess.linkat(x + scrollx, y + scroll);
		if((u != nil) != handon) {
			handon = u != nil;
			if(handon)
				tkclient->wmctl(top, HANDCURSOR);
			else
				tkclient->wmctl(top, "cursor");
		}
		if(u != hoverurl) {
			hoverurl = u;
			if(u != nil)
				status(u);
			else
				status(sess.title);
		}
	"submit" =>
		# Enter in a text field: what was typed, then its form
		f := editing;
		endedit(1);
		if(f != nil && f.f.form != 0) {
			sess.byperson();
			report(f.s.submit(f.f.form, 0));
			sess.approve(nil);
		}
	"cancel" =>
		endedit(0);
	"choose" =>
		# an option of a select by its place, not its text: send keeps
		# Tk's quoting, so a value came back as {Dark}
		(sn, si) := split(rest);
		if(selin != nil && (f := fieldat(selin, int sn)) != nil) {
			i := int si;
			for(o := f.options; o != nil && i > 0; o = tl o)
				i--;
			if(o != nil)
				report(selin.set(f.node, (hd o).t0));
		}
	}
}

# The settings menu's checkbuttons, as the engine has them.
syncmenu()
{
	tk->cmd(top, "variable autoimages " + onoff(browser->setting("images") == "on"));
	tk->cmd(top, "variable webfonts " + onoff(browser->setting("fonts") == "web"));
	tk->cmd(top, "variable effects " + onoff(browser->setting("effects") == "on"));
	tk->cmd(top, "variable scripts " + onoff(browser->setting("scripts") == "on"));
}

menuvar(setting: string): string
{
	case setting {
	"images" =>
		return "autoimages";
	"fonts" =>
		return "webfonts";
	}
	return setting;
}

onoff(b: int): string
{
	if(b)
		return "1";
	return "0";
}

report(err: string)
{
	if(err != nil)
		status(err);
}

findmode := 0;
findbuf := "";

include "keyboard.m";

# keyboard.h's keys, as the emulator and the native kernel send them
# (they were X11 keysyms, which nothing sends: the keys did nothing)
Kup: con Keyboard->Up;
Kdown: con Keyboard->Down;
Kleft: con Keyboard->Left;
Kright: con Keyboard->Right;
Kpgup: con Keyboard->Pgup;
Kpgdown: con Keyboard->Pgdown;
Khome: con Keyboard->Home;
Kend: con Keyboard->End;
Kesc: con 27;
Kbs: con 8;

key(k: int)
{
	if(findmode) {
		findkey(k);
		return;
	}
	focus := tk->cmd(top, "focus");
	onpage := focus == "" || focus == ".view.c" || focus == ".";
	case k {
	'c' & 16r1F =>
		if(onpage)
			copy();
		else
			widgetcopy(focus, 0);
		return;
	'x' & 16r1F =>
		if(!onpage)
			widgetcopy(focus, 1);
		return;
	'v' & 16r1F =>
		if(!onpage)
			paste(focus);
		return;
	'a' & 16r1F =>
		if(onpage) {
			selectall();
			return;
		}
	'\t' =>
		# the next text field, from the one being typed into or the view
		if(onpage || editing != nil && focus == editing.w) {
			nextfield();
			return;
		}
	'q' & 16r1F =>
		quit();
	'l' & 16r1F =>
		tk->cmd(top, "focus .bar.url");
		tk->cmd(top, ".bar.url selection range 0 end");
		tk->cmd(top, "update");
		return;
	'f' & 16r1F =>
		action("find");
		return;
	'r' & 16r1F =>
		sess.reload();
		return;
	'g' & 16r1F =>
		findnext();
		return;
	}
	if(!onpage) {
		tk->keyboard(top, k);
		return;
	}
	case k {
	Kup =>		scrollto(scroll - LINE);
	Kdown =>	scrollto(scroll + LINE);
	Kpgup =>	scrollto(scroll - (vh - LINE));
	Kpgdown or ' ' =>	scrollto(scroll + (vh - LINE));
	Khome =>	scrollto(0);
	Kend =>	scrollto(pageheight());
	Kbs =>	report(sess.goback());
	Kleft =>
		if(hbar)
			scrollacross(scrollx - LINE);
		else
			report(sess.goback());
	Kright =>
		if(hbar)
			scrollacross(scrollx + LINE);
		else
			report(sess.goforward());
	Kesc =>
		if(selrects != nil)
			clearselection();
		else if(!sess.escape())
			sess.stop();
	'+' or '=' =>	zoomto(zoomi + 1);
	'-' =>	zoomto(zoomi - 1);
	'0' =>	zoomto(ZOOM1);
	* =>
		tk->keyboard(top, k);
	}
}

zoomto(i: int)
{
	if(i < 0 || i >= len zooms)
		return;
	endedit(1);
	h0 := pageheight();
	zoomi = i;
	sess.zoom(zoombase * zooms[i]);
	# the same place in the page, near enough
	scrollto(int (real scroll * real pageheight() / real h0));
	if(selrects != nil)
		(seltext, selrects) = sess.selection(selfrom, selto, selwords, selall);
	redraw();
	status(sys->sprint("Zoom %d%%", int (zooms[i] * 100.0)));
}

# Tab: the text field after the one being typed into, or the first in
# view (or after it); round to the first
nextfield()
{
	fields := sess.fields();
	after := -1;
	if(editing != nil) {
		for(i := 0; i < len fields; i++)
			if(fields[i].node == editing.f.node)
				after = i;
	}
	first, inview: ref Field;
	for(i := 0; i < len fields; i++) {
		f := fields[i];
		if(!istext(f.kind) || f.disabled || f.readonly)
			continue;
		(ok, r, nil) := fieldbox(sess, (0, 0), f.node);
		if(!ok || r.dx() == 0 || r.dy() == 0)
			continue;	# not shown
		if(first == nil)
			first = f;
		if(after >= 0) {
			if(i > after) {
				inview = f;
				break;
			}
		} else if(r.max.y > scroll) {
			inview = f;
			break;
		}
	}
	if(inview == nil)
		inview = first;
	endedit(1);
	if(inview == nil)
		return;
	(nil, r, nil) := fieldbox(sess, (0, 0), inview.node);
	if(r.min.y < scroll || r.max.y > scroll + vh)
		scrollto(r.min.y - vh/3);
	intoview(r);
	startedit(sess, (0, 0), inview);
}

findkey(k: int)
{
	case k {
	'\n' or '\r' =>
		findmode = 0;
		findtext = findbuf;
		hilite = Rect((0, 0), (0, 0));
		findnext();
	Kesc =>
		findmode = 0;
		status(sess.title);
	Kbs =>
		if(len findbuf > 0)
			findbuf = findbuf[0:len findbuf - 1];
		status("Find: " + findbuf);
	* =>
		# a character, not DEL nor a key keyboard.h gives (an arrow)
		if(k >= ' ' && k != 16r7F && !(k >= Keyboard->Spec && k <= Keyboard->Specend)) {
			findbuf[len findbuf] = k;
			status("Find: " + findbuf);
		}
	}
}

# ---- selection, copy and paste ----

select()
{
	selall = 0;
	(seltext, selrects) = sess.selection(selfrom, selto, selwords, 0);
	redraw();
}

selectall()
{
	pressing = Pnone;
	selall = 1;
	(seltext, selrects) = sess.selection((0, 0), (0, 0), 0, 1);
	status(sys->sprint("%d characters selected   (Ctrl-C: copy)", len seltext));
	redraw();
}

clearselection()
{
	if(selrects == nil && seltext == "")
		return;
	seltext = "";
	selrects = nil;
	redraw();
}

copy()
{
	if(seltext == "") {
		status("Nothing selected");
		return;
	}
	tkclient->snarfput(seltext);
	status(sys->sprint("Copied %d characters", len seltext));
}

# Ctrl-C and Ctrl-X in the address bar or a field being typed into:
# Tk's entry and text have the selection but leave the snarf buffer to
# the program
widgetcopy(w: string, cut: int)
{
	t := "";
	if(tk->cmd(top, "winfo class " + w) == "Text") {
		t = tk->cmd(top, w + " get sel.first sel.last");
		if(t != "" && t[0] == '!')
			return;
	} else {
		a := tk->cmd(top, w + " index sel.first");
		b := tk->cmd(top, w + " index sel.last");
		if(a == "" || a[0] == '!' || b == "" || b[0] == '!')
			return;
		v := tk->cmd(top, w + " get");
		(i, j) := (int a, int b);
		if(i < 0 || j > len v || i >= j)
			return;
		t = v[i:j];
	}
	if(t == "")
		return;
	tkclient->snarfput(t);
	if(cut) {
		tk->cmd(top, w + " delete sel.first sel.last");
		tk->cmd(top, "update");
	}
}

# Ctrl-V: the snarf buffer typed in at the cursor, over the selection;
# one line in an entry
paste(w: string)
{
	t := tkclient->snarfget();
	if(t == "")
		return;
	if(tk->cmd(top, "winfo class " + w) != "Text") {
		for(i := 0; i < len t; i++)
			if(t[i] == '\n' || t[i] == '\r' || t[i] == '\t')
				t[i] = ' ';
	}
	tk->cmd(top, w + " delete sel.first sel.last");
	tk->cmd(top, w + " insert insert " + tk->quote(t));
	tk->cmd(top, w + " see insert");
	tk->cmd(top, "update");
}

# The History menu: the pages back, nearest first under the furthest,
# this one (not chosen), the pages forward; as the session has them
# when the menu is posted
histmenu()
{
	m := ".ctx.hist";
	tk->cmd(top, m + " delete 0 end");
	items: list of string;
	i := -1;
	for(l := sess.back; l != nil && i >= -HISTMAX; l = tl l)
		items = histitem(m, (hd l).t0, sys->sprint("send act history %d", i--)) :: items;
	for(; items != nil; items = tl items)
		tk->cmd(top, hd items);
	if(sess.url != "")
		tk->cmd(top, histitem(m, sess.url, "") + " -state disabled");
	i = 1;
	for(l = sess.fwd; l != nil && i <= HISTMAX; l = tl l)
		tk->cmd(top, histitem(m, (hd l).t0, sys->sprint("send act history %d", i++)));
}

HISTMAX: con 15;

histitem(m, url, cmd: string): string
{
	if(len url > 70)
		url = url[0:67] + "...";
	return m + " add command -label " + tk->quote(url) + " -command {" + cmd + "}";
}

ticker()
{
	while(ticking) {
		sys->sleep(TICKMS);
		tickc <-= 1;
	}
}

# A tick while a drag is held outside the view: scrolled by how far
# outside (a line at most a tick, as a browser does), the selection
# taken to the new place.  Inside, or let go, the ticks stop.
autoscroll()
{
	if(pressing != Pselecting && pressing != Pword || dragat.y >= 0 && dragat.y < vh) {
		ticking = 0;
		return;
	}
	d := dragat.y;
	if(d >= vh)
		d -= vh - 1;
	if(d > LINE)
		d = LINE;
	if(d < -LINE)
		d = -LINE;
	s0 := scroll;
	scrollto(scroll + d);
	if(scroll == s0)
		return;	# at the top or the end
	selto = Point(dragat.x + scrollx, dragat.y + scroll);
	select();
}

abs(n: int): int
{
	if(n < 0)
		return -n;
	return n;
}

findnext()
{
	if(findtext == "") {
		action("find");
		return;
	}
	after := -1;
	if(hiliting)
		after = hilite.min.y;
	(ok, r) := sess.findat(findtext, after);
	if(!ok && after >= 0)
		(ok, r) = sess.findat(findtext, -1);	# wrap
	if(!ok) {
		hiliting = 0;
		status(findtext + ": not found");
		redraw();
		return;
	}
	hilite = r;
	hiliting = 1;
	status("Found: " + findtext + "   (Ctrl-G: next)");
	if(r.min.y < scroll || r.max.y > scroll + vh)
		scroll = r.min.y - vh/3;
	scrollto(scroll);
	intoview(r);
	redraw();
}

# what is at r brought into the view across the page
intoview(r: Rect)
{
	if(r.min.x < scrollx || r.max.x > scrollx + vw)
		scrollacross(r.min.x - vw/3);
}

# ---- form controls ----
#
# The page draws every control as its CSS has it (the engine knows the
# fonts, colours, borders and placeholders; a Tk widget over it showed
# none of them).  A click goes to the session, which checks a box,
# picks a radio, submits a form or follows a label; a select posts a
# menu of its options; a text field being typed into is a Tk widget,
# borderless, in the field's own colours, laid over its padding box
# until Enter, Escape or a click elsewhere.

fieldat(s: ref Session, n: int): ref Field
{
	fields := s.fields();
	for(i := 0; i < len fields; i++)
		if(fields[i].node == n)
			return fields[i];
	return nil;
}

istext(kind: string): int
{
	case kind {
	"text" or "password" or "search" or "email" or "url" or "tel" or "number" or "textarea" =>
		return 1;
	}
	return 0;
}

# the node's border box in page coordinates, and the box
fieldbox(s: ref Session, o: Point, n: int): (int, Rect, ref Layout->Box)
{
	for(l := s.boxes(n); l != nil; l = tl l) {
		b := hd l;
		x := 0;
		y := 0;
		for(a := b; a != nil; a = a.parent) {
			x += a.x;
			y += a.y;
		}
		return (1, Rect((x, y), (x + b.w, y + b.h)).addpt(o), b);
	}
	return (0, Rect((0, 0), (0, 0)), nil);
}

startedit(s: ref Session, org: Point, f: ref Field)
{
	(ok, r, b) := fieldbox(s, org, f.node);
	if(!ok)
		return;
	# inside the border and padding, as the text is drawn
	cr := Rect((r.min.x + b.bl + b.pl, r.min.y + b.bt + b.pt), (r.max.x - b.br - b.pr, r.max.y - b.bb - b.pb));
	if(cr.dx() < 8 || cr.dy() < 8)
		cr = r;
	st := b.st;
	bg := "white";
	if((st.bgcolor & 255) == 255)
		bg = col(st.bgcolor);
	opts := sys->sprint(" -font %s -background %s -foreground %s -borderwidth 0 -highlightthickness 0 -relief flat",
		fontfor(st.fontsize, f.kind == "textarea"), bg, col(st.color));
	w := ".view.c.edit";
	if(f.kind == "textarea") {
		tkc("text " + w + " -wrap word" + opts);
		tkc(w + " insert 1.0 " + tk->quote(f.value));
	} else {
		show := "";
		if(f.kind == "password")
			show = " -show •";
		tkc("entry " + w + show + opts);
		tkc(w + " insert 0 " + tk->quote(f.value));
		tkc("bind " + w + " <Key-\n> {send act submit}");
	}
	tkc("bind " + w + " <Key-\u001b> {send act cancel}");
	tkc(sys->sprint(".view.c create window %d %d -anchor nw -window %s -width %d -height %d -tags edit",
		cr.min.x - scrollx, cr.min.y - scroll, w, cr.dx(), cr.dy()));
	tkc("focus " + w);
	editing = ref Control(f, w, cr.min.x, cr.min.y, s);
	if(f.kind != "textarea") {
		# the cursor at the end, the view from the start: set before
		# the widget had its width, the view scrolled the text away
		tkc("update");
		tkc(w + " icursor end");
		tkc(w + " xview 0");
	}
	redraw();
}

# Take what was typed into the page (keep) or drop it, and put the
# widget away.
endedit(keep: int)
{
	c := editing;
	if(c == nil)
		return;
	editing = nil;
	if(keep) {
		v: string;
		if(c.f.kind == "textarea") {
			v = tk->cmd(top, c.w + " get 1.0 end");
			if(len v > 0 && v[len v - 1] == '\n')
				v = v[0:len v - 1];
		} else
			v = tk->cmd(top, c.w + " get");
		if(v != c.f.value)
			report(c.s.set(c.f.node, v));
	}
	tk->cmd(top, ".view.c delete edit");
	tk->cmd(top, "destroy " + c.w);
	tk->cmd(top, "focus .view.c");
	redraw();
}

# a select's options as a menu, under it
postselect(s: ref Session, org: Point, f: ref Field)
{
	(ok, r, nil) := fieldbox(s, org, f.node);
	if(!ok)
		return;
	tk->cmd(top, "destroy .selm");
	tkc("menu .selm");
	i := 0;
	for(o := f.options; o != nil; o = tl o) {
		(nil, lab, nil) := hd o;
		tkc(sys->sprint(".selm add command -label %s -command {send act choose %d %d}",
			tk->quote(lab), f.node, i++));
	}
	tkc(sys->sprint(".selm post %d %d", scrx + r.min.x - scrollx, scry + r.max.y - scroll));
}

# The Go face nearest the field's size: Tk draws only bitmap fonts,
# and these are the sizes there are.
fontfor(px: real, mono: int): string
{
	sizes := array[] of {14, 16, 18, 20, 21, 22, 24, 27, 28, 32, 36};
	n := sizes[0];
	for(i := 0; i < len sizes; i++)
		if(real sizes[i] - px < px - real n)
			n = sizes[i];
	face := "go";
	if(mono)
		face = "gomono";
	return sys->sprint("/fonts/combined/%s.%d.font", face, n);
}

# Keep the widget being typed into over its field as the page scrolls.
placecontrols()
{
	if(editing != nil)
		tk->cmd(top, sys->sprint(".view.c coords edit %d %d", editing.x - scrollx, editing.y - scroll));
}

# ---- small things ----

tkc(c: string): string
{
	e := tk->cmd(top, c);
	if(e != nil && e[0] == '!')
		sys->fprint(stderr, "web: tk: %s: %s\n", c, e);
	return e;
}

status(s: string)
{
	tk->cmd(top, ".status configure -text " + tk->quote(s));
	tk->cmd(top, "update");
}

theme(): ref Theme
{
	th: ref Theme;
	if(lucitheme != nil)
		th = lucitheme->gettheme();
	if(th == nil)
		th = ref Theme;
	return th;
}

col(v: int): string
{
	return sys->sprint("#%06xff", (v >> 8) & 16rFFFFFF);
}

xy(s: string): (int, int)
{
	(nil, l) := sys->tokenize(s, " ");
	if(len l < 2)
		return (0, 0);
	return (int hd l, int hd tl l);
}

split(s: string): (string, string)
{
	for(i := 0; i < len s; i++)
		if(s[i] == ' ') {
			j := i;
			while(j < len s && s[j] == ' ')
				j++;
			return (s[0:i], s[j:]);
		}
	return (s, "");
}

plural(n: int, s: string): string
{
	if(n == 1)
		return s;
	return s + "s";
}

prefix(s, p: string): int
{
	return len s >= len p && s[0:len p] == p;
}

# a webfs is mounted there, not merely a file by that name
webfsup(): int
{
	(ok, d) := sys->stat("/mnt/web/clone");
	return ok >= 0 && d.dtype == 'M';
}
